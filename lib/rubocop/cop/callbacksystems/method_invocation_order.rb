# Ensures methods are ordered by invocation: callers before callees, and a
# caller's callees in the order it first invokes them (depth-first). Public
# methods are ordered before private ones. A macro, block, or lambda that names a
# method (a callback, a delegate target, a validation) calls it too, and it reads
# at the top of the class, so a method reached only that way leads its visibility
# group in the order the macros mention it (a guard before its action, since the
# guard is evaluated first). A method a real method body calls follows that caller
# instead.
#
# Public Rails controller actions lead their group in resource action order.
# The invocation walk places the remaining methods.
#
# @example
#   # bad - called method defined before caller
#   def helper
#   end
#
#   def process
#     helper
#   end
#
#   # bad - sibling callees defined out of invocation order
#   def process
#     helper_b
#     helper_a
#   end
#
#   def helper_a
#   end
#
#   def helper_b
#   end
#
#   # good - caller before callee, callees in first-invocation order
#   def process
#     helper_a
#     helper_b
#   end
#
#   def helper_a
#   end
#
#   def helper_b
#   end
#
#   # good - with private section
#   def process
#     helper
#   end
#
#   private
#     def helper
#     end
#
#   # good - a callback method leads: its macro calls it and reads at the top
#   after_commit :notify_later
#
#   def notify_later
#     NotifyJob.perform_later(self)
#   end
#
#   def process
#     compute
#   end
#
#   def compute
#   end
#
#   # good - controller actions keep their order even when a macro names one
#   rate_limit :create, to: 10, within: 30.minutes
#
#   def new
#   end
#
#   def create
#   end
#
class RuboCop::Cop::Callbacksystems::MethodInvocationOrder < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis

  extend RuboCop::Cop::AutoCorrector

  def on_class(node)
    actions = actions_of(node)
    analyze(node, direct_definitions_in(node.body, :def), macro_references: true, actions:)
    analyze(node, direct_definitions_in(node.body, :defs), macro_references: false, actions: [])
    if actions.any?
      report EnclosedActionOrder.new(node, actions:) { controller_hierarchy.instance_methods_from(node) }
    end
  end

  alias on_module on_class

  def on_sclass(node)
    analyze(node, direct_definitions_in(node.body, :def), macro_references: true, actions: [])
  end

  def on_block(node)
    analyze(node, direct_definitions_in(node.body, :def), macro_references: true, actions: []) if
      concern_class_methods_block?(node)
  end

  alias on_numblock on_block
  alias on_itblock on_block

  private
    def actions_of(node)
      if controller_hierarchy.includes_class?(node)
        RuboCop::Callbacksystems::Rails::ActionController::RESOURCE_ACTIONS
      else
        []
      end
    end

    def analyze(node, methods, macro_references:, actions:)
      report_each(InvocationOrder.new(processed_source, node, methods, macro_references:, actions:) do
        !definition_hooks.observable_for?(node)
      end)
    end

    class EnclosedActionOrder
      include RuboCop::Callbacksystems::Helpers

      MESSAGE = "Action `%<expected>s` should be defined before `%<actual>s` to keep resource action order."
      Site = Data.define(:node, :branch)

      def initialize(owner, actions:, &instance_methods)
        @owner = owner
        @actions = actions
        @instance_method_lookup = instance_methods
      end

      def offense
        if (pair = inversion)
          earlier, later = pair.map(&:node)
          RuboCop::Callbacksystems::Offense.new \
            later.loc.name, format(MESSAGE, expected: later.method_name, actual: earlier.method_name)
        end
      end

      private
        attr_reader :owner, :actions, :instance_method_lookup

        def inversion
          action_sites.combination(2).find do |earlier, later|
            enclosed_pair?(earlier, later) &&
              actions.index(earlier.node.method_name) > actions.index(later.node.method_name) &&
              publicly_visible?(earlier) && publicly_visible?(later)
          end
        end

        def action_sites
          execution.definitions.sort_by { it.source_range.begin_pos }.filter_map do |definition|
            if direct_instance_method?(definition) && actions.include?(definition.method_name)
              Site.new(definition, branch_of(definition))
            end
          end
        end

        def execution
          @execution ||= RuboCop::Callbacksystems::Execution::Immediate.new(owner.body, follow_conditions: true)
        end

        def branch_of(node)
          Branch.new(node, within: owner)
        end

        def enclosed_pair?(earlier, later)
          enclosed = [ earlier, later ].any? { direct_statements.exclude?(it.node) }
          enclosed && earlier.branch.compatible_with?(later.branch)
        end

        def direct_statements
          @direct_statements ||= Set.new.compare_by_identity.merge(statements_in(owner.body))
        end

        def publicly_visible?(action)
          publicly_declared?(action) && !shadowed?(action.node)
        end

        def publicly_declared?(action)
          visibility_changes.reduce(true) do |visible, change|
            change.affects?(action) ? change.public_for?(action, already_public: visible) : visible
          end
        end

        def visibility_changes
          @visibility_changes ||= execution.sends.select { visibility_change?(it) }
            .sort_by { it.source_range.end_pos }.map { VisibilityChange.new(it, branch_of(it)) }
        end

        def visibility_change?(call)
          LEVELS.include?(call.method_name) && call_on_self?(call) && self_preserved_between?(call, boundary: owner)
        end

        def shadowed?(definition)
          if (effective = instance_methods.dispatches[definition.method_name])
            position = instance_methods.dispatch_of(definition).position
            preceding = effective.alias_site&.position || effective.position
            preceding < position
          end
        end

        def instance_methods
          @instance_methods ||= instance_method_lookup.call
        end

        class VisibilityChange < Data.define(:node, :branch)
          include RuboCop::Callbacksystems::Helpers

          def affects?(action)
            if action.branch.compatible_with?(branch)
              if node.arguments.empty?
                node.source_range.end_pos <= action.node.source_range.begin_pos
              else
                visibility_applied_to(node, action.node) || named_after?(action.node)
              end
            end
          end

          def public_for?(action, already_public:)
            node.method?(:public) && (already_public || certainly_applied_to?(action))
          end

          private
            def named_after?(definition)
              node.source_range.begin_pos >= definition.source_range.end_pos &&
                names.include?(definition.method_name)
            end

            def names
              name_arguments_of(node).map { literal_method_name_of(it) }
            end

            def certainly_applied_to?(action)
              action_ancestors = action.node.each_ancestor.to_set(&:object_id)
              enclosing = Enumerator.produce(node, &:parent).find { action_ancestors.include?(it.object_id) }
              RuboCop::Callbacksystems::Execution::Path.new(node, within: enclosing).certain?
            end
        end

        class Branch
          def initialize(node, within:)
            @node = node
            @within = within
          end

          def compatible_with?(other)
            choices.none? { |conditional, branch| other.choices.fetch(conditional, branch) != branch }
          end

          protected
            def choices
              @choices ||= lineage.each_cons(2).filter_map do |child, parent|
                [ parent.object_id, child.object_id ] if alternative?(parent, child:)
              end.to_h
            end

          private
            attr_reader :node, :within

            def lineage
              @lineage ||= Enumerator.produce(node, &:parent).take_while { it && !it.equal?(within) }
            end

            def alternative?(parent, child:)
              if parent.rescue_type?
                (child.equal?(parent.else_branch) || handler_body?(child)) && !retried?(parent)
              else
                parent.type?(:if, :and, :or, :case, :case_match) && !parent.children.first.equal?(child)
              end
            end

            def handler_body?(child)
              child.resbody_type? && lineage.any? { it.equal?(child.body) }
            end

            def retried?(rescue_node)
              execution = RuboCop::Callbacksystems::Execution::Immediate.new(rescue_node, follow_conditions: true)
              execution.nodes_of_type(:retry).any? { it.each_ancestor(:rescue).first.equal?(rescue_node) }
            end
        end
    end

    class InvocationOrder
      include RuboCop::Callbacksystems::Helpers

      MESSAGE = "Method `%<expected>s` should be defined before `%<actual>s` to keep callers before callees."
      MOVE_LATER_MESSAGE = "Method `%<name>s` should be defined after `%<after>s` to keep callers before callees."

      def initialize(processed_source, node, methods, macro_references:, actions:, &allow_correction)
        @processed_source = processed_source
        @node = node
        @methods = methods
        @macro_references = macro_references
        @actions = actions
        @allow_correction = allow_correction
      end

      def each_offense
        yield offense if analyzable? && divergence.found?
      end

      private
        attr_reader :processed_source, :node, :methods, :macro_references, :actions, :allow_correction

        def analyzable?
          node.body && methods.size >= 2 && method_names.uniq.size == method_names.size
        end

        def method_names
          @method_names ||= methods.map(&:method_name)
        end

        def divergence
          @divergence ||= RuboCop::Callbacksystems::ClassStructure::Divergence.new(method_names, from: canonical_order)
        end

        def canonical_order
          @canonical_order ||= LEVELS.flat_map { ordered_by_visibility(it) }
        end

        def ordered_by_visibility(visibility)
          leading_first(full_order.select { visibilities[it] == visibility }, visibility:)
        end

        def leading_first(names, visibility:)
          leading = leading_order_for(visibility).select { names.include?(it) }

          leading + (names - leading)
        end

        def leading_order_for(visibility)
          visibility == :public ? [ :initialize, *actions ] : [ :initialize ]
        end

        def full_order
          @full_order ||= RuboCop::Callbacksystems::ClassStructure::ReferenceOrder.new(ordering_seeds, call_graph).to_a
        end

        def ordering_seeds
          macro_led + real_roots + method_names
        end

        def macro_led
          if macro_references
            reference_order.reject { called_methods.include?(it) }
          else
            []
          end
        end

        def reference_order
          @reference_order ||= macro_methods.select { known_method_names.include?(it) }
        end

        def macro_methods
          @macro_methods ||= RuboCop::Callbacksystems::Methods::MacroReferences.new(node.body)
        end

        def known_method_names
          @known_method_names ||= Set.new(method_names)
        end

        def called_methods
          @called_methods ||= Set.new(call_graph.values.flatten)
        end

        def call_graph
          @call_graph ||= methods.to_h { [ it.method_name, calls_from(it) ] }
        end

        def calls_from(method)
          if method.body
            calls = RuboCop::Callbacksystems::Execution::Immediate.new(method.body).sends
            calls.filter_map { it.method_name if local_call?(it, method) }.uniq
              .select { places?(method.method_name, it) }
          else
            []
          end
        end

        def local_call?(call, method)
          call_on_self?(call) && self_preserved_between?(call, boundary: method)
        end

        # A private caller places no public callee, since the public methods lead whatever reads them from below.
        def places?(caller_name, callee_name)
          known_method_names.include?(callee_name) && level_of(callee_name) >= level_of(caller_name)
        end

        def level_of(name)
          LEVELS.index(visibilities[name])
        end

        def visibilities
          @visibilities ||= methods.to_h { [ it.method_name, visibility_of(it) ] }
        end

        def real_roots
          method_names.reject { called_methods.include?(it) }
        end

        def offense
          name, message = if (move = later_move)
            [ move.name, format(MOVE_LATER_MESSAGE, name: move.name, after: move.after) ]
          else
            [ divergence.expected, format(MESSAGE, expected: divergence.expected, actual: divergence.actual) ]
          end
          RuboCop::Callbacksystems::Offense.new(methods_by_name[name], message,
            correcting: correctable?) { reorder(it) }
        end

        def later_move
          if (move = divergence.move_later)
            pair = methods_by_name.values_at(move.name, move.after)
            move if definition_runs.any? { (pair - it).empty? }
          end
        end

        def methods_by_name
          @methods_by_name ||= methods.index_by(&:method_name)
        end

        def definition_runs
          @definition_runs ||= runs_in(node.body) { methods.include?(it) }
        end

        def correctable?
          method_runs.any?(&:reorderable?) && allow_correction.call
        end

        def method_runs
          @method_runs ||= definition_runs.map { run_of(it) }
        end

        def run_of(members)
          RuboCop::Callbacksystems::ClassStructure::StatementRun.new \
            statements_of(members), order: canonical_order do |statement|
            statement.node.method_name
          end
        end

        def statements_of(members)
          members.map { RuboCop::Callbacksystems::Source::StatementWithComments.new(it, processed_source) }
        end

        def reorder(corrector)
          method_runs.each { it.rewrite(corrector) }
        end
    end
end

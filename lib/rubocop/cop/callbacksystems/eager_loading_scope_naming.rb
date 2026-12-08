# Ensures eager loading scopes follow naming conventions. A scope named for the
# associations it loads (`with_posts`) reads at the call site as what the query
# carries, while one named for the page that uses it (`with_show_data`) ties the
# model to a controller, and one named for a generic term (`with_associations`)
# says nothing about what gets loaded.
# The `with_*` prefix is reserved for eager loading. A scope that filters, orders, or otherwise changes the
# returned relation keeps that work separate from its eager loading. The stock relation and enclosing default scopes
# provide no eager loading evidence. A composed scope can count when its declaration is readable.
# - Must use `with_*` prefix for any of includes, preload, or eager_load
# - Must not contain controller action names (index, show, etc.)
# - Must not contain generic terms (associations, relations)
#
# @example
#   # bad - missing with_ prefix
#   scope :including_posts, -> { includes(:posts) }
#
#   # bad - contains controller action
#   scope :with_show_data, -> { includes(:items) }
#
#   # bad - contains generic term
#   scope :with_associations, -> { includes(:items) }
#
#   # bad - with_ promises eager loading, not a filter
#   scope :with_active, -> { where(active: true) }
#
#   # good
#   scope :with_posts, -> { includes(:posts) }
#   scope :with_line_items, -> { includes(:line_items) }
#   scope :active, -> { where(active: true) }
#
class RuboCop::Cop::Callbacksystems::EagerLoadingScopeNaming < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis

  Loading = Data.define(:component, :arguments, :association)
  Query = Data.define(:component, :prefixed)
  ModelSource = Data.define(:model, :name)
  CallerScopeChange = Data.define(:clause)
  CallerScopeRemoval = Data.define(:clause)

  def on_new_investigation
    super
    @scopes = Scopes.new(processed_source.ast, records:)
  end

  def on_send(node)
    report ScopeName.new(node, effects: scopes.effects_of(node)) if scopes.includes?(node)
  end

  alias on_csend on_send

  private
    attr_reader :scopes

    class Scopes
      include RuboCop::Callbacksystems::Helpers

      def initialize(root, records:)
        @root = root
        @records = records
      end

      def includes?(node)
        scope_definition?(node) && definitions.fetch(body_of(node), []).include?(node)
      end

      def effects_of(node)
        Expression.new(node.arguments.second, definitions.fetch(body_of(node)), records:, seen: Set[node]).effects
      end

      private
        attr_reader :root, :records

        def definitions
          @definitions ||= nodes_in(root, :class, :module).each_with_object({}.compare_by_identity) do |owner, groups|
            statements = statements_in(owner.body)
            groups[owner] = statements.select { scope_definition?(it) }
            statements.select { included_block?(it) }.each do |block|
              groups[block] = statements_in(block.body).select { scope_definition?(it) }
            end
          end
        end

        def included_block?(node)
          any_block_type?(node) && bare_send?(node.send_node) &&
            node.method?(RuboCop::Callbacksystems::Rails::Concern::INCLUDED) && node.arguments.empty?
        end

        def body_of(node)
          node.each_ancestor.find { lexical_definition?(it) || any_block_type?(it) }
        end
    end

    class ScopeName
      include RuboCop::Callbacksystems::Helpers

      PREFIX_MESSAGE = "Eager loading scopes should follow `with_*` convention. Rename `%<name>s` to " \
        "`with_%<association>s`."
      ACTION_MESSAGE = "Scope name `%<name>s` contains controller action `%<action>s`. Use a more descriptive name."
      GENERIC_MESSAGE = "Scope name `%<name>s` contains generic term `%<term>s`. Use a more specific name like " \
        "`with_%<association>s`."
      RESERVED_PREFIX_MESSAGE = "Reserve `with_*` for eager loading scopes. Rename `%<name>s` to describe its query."
      MIXED_QUERY_MESSAGE = "Separate eager loading from filtering, ordering, or other query changes in `%<name>s`."
      GENERIC_TERMS = %w[ association associations relation relations ]

      def initialize(node, effects:)
        @node = node
        @effects = effects
      end

      def offense
        if messages.any?
          RuboCop::Callbacksystems::Offense.new(node.first_argument, messages.join(" "))
        end
      end

      private
        attr_reader :node, :effects

        def messages
          if eager_loading?
            eager_loading_messages
          elsif reserved_prefix? && without_eager_loading?
            [ format(RESERVED_PREFIX_MESSAGE, name:) ]
          else
            []
          end
        end

        def eager_loading?
          loading_effects.any?
        end

        def loading_effects
          @loading_effects ||= effects.grep(Loading)
        end

        def eager_loading_messages
          if query_effects.any? || effects.any?(CallerScopeRemoval)
            [ format(MIXED_QUERY_MESSAGE, name:) ]
          elsif association.present?
            [ prefix_message, action_message, generic_message ].compact
          else
            []
          end
        end

        def query_effects
          @query_effects ||= effects.grep(Query)
        end

        def name
          node.first_argument.value.to_s
        end

        def association
          @association ||= loading_effects.flat_map { association_names_of(it) }.uniq.join("_and_")
        end

        def association_names_of(effect)
          if effect.association
            [ effect.association.to_s ]
          else
            effect.arguments.flat_map { AssociationNames.new(it).to_a }
          end
        end

        def prefix_message
          format(PREFIX_MESSAGE, name:, association:) unless reserved_prefix?
        end

        def reserved_prefix?
          name.start_with?("with_")
        end

        def action_message
          format(ACTION_MESSAGE, name:, action: controller_action) if controller_action
        end

        def controller_action
          RuboCop::Callbacksystems::Rails::ActionController::RESOURCE_ACTIONS.find { name_parts.include?(it.to_s) }
        end

        def name_parts
          @name_parts ||= name.split("_")
        end

        def generic_message
          format(GENERIC_MESSAGE, name:, term: generic_term, association:) if generic_term
        end

        def generic_term
          GENERIC_TERMS.find { name_parts.include?(it) }
        end

        def without_eager_loading?
          query_effects.any?(&:prefixed) || (known_relation? && effects.exclude?(:unknown))
        end

        def known_relation?
          query_effects.any? || effects.include?(:relation)
        end
    end

    # Only the returned relation contributes effects. Arguments to filters may contain unrelated queries.
    class Expression
      include RuboCop::Callbacksystems::Helpers

      BRANCH_TYPES = %i[ if case case_match rescue ]

      def initialize(callable, scopes, records:, seen:)
        @callable = literal_callable_of(callable)
        @scopes = scopes
        @records = records
        @seen = seen
        @case_values = {}.compare_by_identity
      end

      def effects
        callable ? callable_effects : [ :unknown ]
      end

      def effects_of_scope(name)
        declarations = scopes.select { it.first_argument.value.to_s == name.to_s }
        declaration = declarations.first if declarations.one?
        if declaration && seen.exclude?(declaration)
          self.class.new(declaration.arguments.second, scopes, records:, seen: seen | [ declaration ]).effects
        else
          [ :unknown ]
        end
      end

      def effects_in(expression, through: nil, &literal_effects)
        if (defaults = default_effects(expression))
          return defaults
        end

        case expression.type
        when :begin, :kwbegin, :ensure, *BRANCH_TYPES
          values = fallthrough_values_of(expression)
          alternative_effects(values.map { effects_in(it, through:, &literal_effects) })
        when :lvar then local_effects_of(expression, through:, &literal_effects)
        when :send, :csend, *BLOCK_NODE_TYPES
          Call.new(call_of(expression), reader: self).effects
        else literal_effects_of(expression, &literal_effects)
        end
      end

      private
        attr_reader :callable, :scopes, :records, :seen, :case_values

        def callable_effects
          exits = explicit_returns
          if exits.any?(&:redo_type?)
            [ :unknown ]
          elsif exits.empty?
            effects_in(callable.body)
          else
            values = exits.map { returned_value_of(it) } + fallthrough_values_of(callable.body)
            alternative_effects(values.map { effects_in(it) })
          end
        end

        def explicit_returns
          exits = RuboCop::Callbacksystems::Execution::Returns.exits_in(callable.body, include_next: true)
          exits.select { callable.method?(:lambda) || it.statement.type?(:next, :redo) }
            .reject { discarded_exit?(it) }.map(&:statement)
        end

        def discarded_exit?(exit)
          [ exit.statement, *exit.invocations ].any? { excluded_by_case?(it) }
        end

        def excluded_by_case?(statement)
          statement.each_ancestor(:case).take_while { callable.source_range.contains?(it.source_range) }
            .any? { case_values_for(it).excludes?(statement) }
        end

        def case_values_for(expression)
          case_values[expression] ||= RuboCop::Callbacksystems::Execution::CaseBranches.new(expression)
        end

        def returned_value_of(statement)
          statement.children.many? ? statement : statement.children.first
        end

        def fallthrough_values_of(node)
          if node.nil?
            [ nil ]
          elsif RuboCop::Callbacksystems::Execution::Returns.prevents_fallthrough?(node)
            []
          elsif node.type?(:begin, :kwbegin)
            fallthrough_values_of(node.children.last)
          elsif node.ensure_type?
            fallthrough_values_of(node.children.first)
          elsif node.type?(*BRANCH_TYPES)
            branches_of(node).flat_map { fallthrough_values_of(it) }
          else
            [ node ]
          end
        end

        def branches_of(expression)
          case expression.type
          when :if then RuboCop::Callbacksystems::Execution::ConditionalBranches.of(expression).to_a
          when :case then case_values_for(expression).values
          when :case_match then expression.branches
          else rescue_values_of(expression)
          end
        end

        def rescue_values_of(expression)
          handlers = expression.resbody_branches.map(&:body)
          if expression.else?
            if fallthrough_values_of(expression.body).empty?
              handlers
            else
              [ expression.else_branch, *handlers ]
            end
          else
            [ expression.body, *handlers ]
          end
        end

        def alternative_effects(alternatives)
          effects = alternatives.flatten.grep_v(Removal).reject { uncertain_relation_state?(it, alternatives:) }
          shared_removals = alternatives.map { it.grep(Removal).flat_map(&:components) }.reduce(:&)
          shared_removals.present? ? effects + [ Removal.new(shared_removals) ] : effects
        end

        def uncertain_relation_state?(effect, alternatives:)
          %i[ none unscoped caller_scope ].include?(effect) && alternatives.any? { it.exclude?(effect) }
        end

        def default_effects(expression)
          if expression&.const_type?
            model_effects(records.model_for(expression)) if records.active_record_class_of(expression)
          elsif lexical_relation?(expression)
            model_effects(lexical_model)
          end
        end

        def model_effects(model)
          [ :relation ].tap do |effects|
            if model
              effects << ModelSource.new(model, model.name)
              if model.name == lexical_model&.name
                effects << :caller_scope
              else
                effects << :foreign_model
                effects << :unscoped if model.without_default_scope?
              end
            end
          end
        end

        def lexical_model
          return @lexical_model if defined?(@lexical_model)

          owner = enclosing_class_or_module_of(callable)
          if owner.class_type? && records.active_record_class_of(owner.identifier)
            @lexical_model = records.model_for(owner.identifier)
          end
        end

        def lexical_relation?(expression)
          expression.nil? || expression.falsey_literal? || expression.self_type?
        end

        def local_effects_of(read, through:, &literal_effects)
          local = RuboCop::Callbacksystems::Execution::LocalValue.new(read, within: callable.body)
          value = through ? local.unmodified_expression(through:) : local.expression
          value ? effects_in(value, through:, &literal_effects) : [ :unknown ]
        end

        def literal_effects_of(expression)
          block_given? ? yield(expression) : [ :unknown ]
        end

        class Call
          include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

          QUERY_CHANGES = (RELATION_BUILDERS - EAGER_LOADING_METHODS - RELATION_SELECTIONS - %i[ all and merge or ]) |
            QUERIES | WRITES | RECORD_BUILDERS | %i[ associated missing map filter filter_map to_sql explain ]
          COMBINATIONS = %i[ and merge or ]
          BOOLEAN_COMPONENTS = FILTER_METHODS + [ :references ]
          CALLER_WHERE_REPLACEMENTS = %i[ invert_where rewhere ]
          RENAMED_COMPONENTS = {
            associated: %i[ joins where ], excluding: [ :where ], invert_where: [ :where ],
            left_joins: [ :left_outer_joins ], missing: %i[ left_outer_joins where ], not: [ :where ],
            regroup: [ :group ], reorder: %i[ order reordering ], reselect: [ :select ],
            reverse_order: [ :order ], rewhere: [ :where ], without: [ :where ], with_recursive: [ :with ]
          }

          def initialize(node, reader:)
            @node = node
            @invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node)
            @reader = reader
          end

          def effects
            if EAGER_LOADING_METHODS.include?(invocation.operation)
              prior_effects + [ Loading.new(invocation.operation, invocation.arguments, nil) ]
            elsif COMBINATIONS.include?(invocation.operation)
              combination_effects
            elsif RELATION_SELECTIONS.include?(invocation.operation)
              remaining_effects
            elsif query_change?
              query_effects
            elsif invocation.method?(:all)
              prior_effects
            else
              scope_effects
            end
          end

          private
            attr_reader :node, :reader, :invocation

            def prior_effects
              @prior_effects ||= reader.effects_in(invocation.receiver)
            end

            def combination_effects
              if invocation.method?(:merge)
                merged_effects
              else
                boolean_effects
              end
            end

            def merged_effects
              incoming = merge_effects
              receiving = prior_effects
              receiving -= [ :unscoped ] if incoming.include?(:relation) && incoming.exclude?(:unscoped)
              changes = incoming.grep(Query).map(&:component)
              effects_with(MergedLoading.new(receiving, incoming).effects, receiving:) + caller_scope_changes(changes)
            end

            def merge_effects
              reader.effects_in(invocation.first_argument, through: node) do |value|
                if value.hash_type? && prior_effects != [ :unknown ]
                  value.children.flat_map { merge_option_effects_of(it) }
                else
                  [ :unknown ]
                end
              end
            end

            def merge_option_effects_of(option)
              name = option.key.value if option.pair_type? && option.key.sym_type?
              if EAGER_LOADING_METHODS.include?(name)
                [ Loading.new(name, [ option.value ], nil) ]
              elsif name == :unscope
                removal_effects(option.value.array_type? ? option.value.children : [ option.value ])
              elsif RELATION_VALUE_KEYS.include?(name)
                [ Query.new(name, false) ]
              else
                [ :unknown ]
              end
            end

            def removal_effects(arguments)
              if arguments.all? { it.type?(:sym, :hash) }
                components = removal_components(arguments)
                effects = components.empty? ? [] : [ Removal.new(components) ]
                changes = arguments.any?(&:hash_type?) ? components | [ :where ] : components
                effects += caller_scope_changes(changes)
                effects += (changes - EAGER_LOADING_METHODS).map { CallerScopeRemoval.new(it) }
                query_removal?(arguments) ? effects + [ Query.new(:unscope, named_preload_receiver?) ] : effects
              else
                [ :unknown ]
              end
            end

            def removal_components(arguments)
              arguments.select(&:sym_type?).map { it.value == :left_joins ? :left_outer_joins : it.value }
            end

            def caller_scope_changes(components)
              (components & FILTER_METHODS).map { CallerScopeChange.new(it) }
            end

            def query_removal?(arguments)
              arguments.any? { !it.sym_type? || EAGER_LOADING_METHODS.exclude?(it.value) }
            end

            def named_preload_receiver?
              receiver_invocation&.on_self? && receiver_invocation.operation&.start_with?("with_")
            end

            def receiver_invocation
              @receiver_invocation ||= RuboCop::Callbacksystems::Methods::ReflectiveCall.of(invocation.receiver)
            end

            def effects_with(incoming, receiving: prior_effects)
              removals = incoming.grep(Removal)
              receiving.reject { |effect| removals.any? { it.removes?(effect) } } + incoming
            end

            def boolean_effects
              incoming = reader.effects_in(invocation.first_argument)
              if invocation.method?(:or) && prior_effects.include?(:none)
                incoming
              elsif invocation.method?(:or)
                disjunction_effects(incoming)
              else
                conjunction_effects(incoming)
              end
            end

            def disjunction_effects(incoming)
              disjunction = Disjunction.new(prior_effects, incoming:)
              combined = prior_effects + transferred_boolean_effects(incoming)
              combined.reject { disjunction.erases?(it) || (it == :caller_scope && incoming.exclude?(it)) } +
                disjunction.removals
            end

            def transferred_boolean_effects(incoming)
              incoming.select { it == :unknown || boolean_component?(it) }
            end

            def boolean_component?(effect)
              case effect
              when CallerScopeChange then true
              when CallerScopeRemoval then FILTER_METHODS.include?(effect.clause)
              when Query then BOOLEAN_COMPONENTS.include?(effect.component)
              end
            end

            def conjunction_effects(incoming)
              Conjunction.new(prior_effects, incoming:).retained_effects +
                transferred_boolean_effects(incoming).grep_v(CallerScopeRemoval)
            end

            def remaining_effects
              if invocation.arguments.all? { literal_removal?(it) }
                effects_after_selection
              else
                [ :unknown ]
              end
            end

            def literal_removal?(argument)
              argument.sym_type? || (invocation.method?(:unscope) && argument.hash_type?)
            end

            def effects_after_selection
              if invocation.method?(:unscope)
                effects_with(removal_effects(invocation.arguments))
              else
                selected = invocation.arguments.map(&:value)
                Selection.new(prior_effects, selected:, only: invocation.method?(:only)).effects
              end
            end

            def query_change?
              QUERY_CHANGES.include?(invocation.operation) || where_chain_operation?
            end

            def where_chain_operation?
              invocation.method?(:not) && empty_where?
            end

            def empty_where?
              receiver_invocation&.method?(:where) && receiver_invocation.arguments.empty?
            end

            def query_effects
              prefixed = named_preload_receiver?
              if unscoped_relation?
                unscoped_effects(prefixed:)
              elsif prefixed || prior_effects != [ :unknown ]
                relation_state + query_components.map { Query.new(it, prefixed) } + query_caller_scope_changes
              else
                prior_effects
              end
            end

            def unscoped_relation?
              invocation.method?(:unscoped) && invocation.arguments.empty? &&
                !invocation.with_block? && prior_effects != [ :unknown ]
            end

            def unscoped_effects(prefixed:)
              ownership = prior_effects.grep(ModelSource) + (prior_effects & [ :foreign_model ])
              ownership + [ :relation, :unscoped, Query.new(:unscoped, prefixed) ]
            end

            def relation_state
              invocation.method?(:none) ? prior_effects + [ :none ] : prior_effects
            end

            def query_components
              name = invocation.operation
              RENAMED_COMPONENTS.fetch(name) do
                [ RELATION_VALUE_KEYS.include?(name) ? name : nil ]
              end
            end

            def query_caller_scope_changes
              CALLER_WHERE_REPLACEMENTS.include?(invocation.operation) ? caller_scope_changes([ :where ]) : []
            end

            def scope_effects
              if prior_effects.include?(:foreign_model)
                prior_effects | [ :unknown ]
              elsif prior_effects == [ :unknown ]
                prior_effects
              else
                prior_effects + reader.effects_of_scope(invocation.operation)
              end
            end
        end

        class Selection
          include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

          QUERY_VALUES = RELATION_VALUE_KEYS.excluding(:unscope) - EAGER_LOADING_METHODS

          def initialize(prior, selected:, only:)
            @prior = prior
            @selected = selected
            @only = only
          end

          def effects
            retained = prior.reject do |effect|
              effect.respond_to?(:component) && effect.component && discards?(effect.component)
            end
            retained + QUERY_VALUES.filter_map { CallerScopeRemoval.new(it) if discards?(it) }
          end

          private
            attr_reader :prior, :selected, :only

            def discards?(component)
              selected.include?(component) != only
            end
        end

        class Conjunction
          include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

          def initialize(prior, incoming:)
            @prior = prior
            @incoming = incoming
          end

          def retained_effects
            prior.reject { restored?(it) || (it == :unscoped && incoming.exclude?(:unscoped)) }
          end

          private
            attr_reader :prior, :incoming

            def restored?(effect)
              if effect.is_a?(CallerScopeRemoval) && FILTER_METHODS.include?(effect.clause)
                CallerScope.new(incoming).preserves?(effect.clause)
              end
            end
        end

        class Disjunction
          include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

          def initialize(receiving, incoming:)
            @operands = [ receiving, incoming ]
          end

          def erases?(effect)
            if effect.is_a?(Query) && FILTER_METHODS.include?(effect.component)
              clause = effect.component
              shared_caller_scope = operands.all? { CallerScope.new(it).preserves?(clause) }
              operands.any? { unrestricted?(it, clause:, shared_caller_scope:) }
            end
          end

          def removals
            FILTER_METHODS.filter_map do |clause|
              if operands.any? { unrestricted?(it, clause:, shared_caller_scope: false) }
                CallerScopeRemoval.new(clause)
              end
            end
          end

          private
            attr_reader :operands

            def unrestricted?(effects, clause:, shared_caller_scope:)
              (effects.include?(:unscoped) || shared_caller_scope) &&
                effects.exclude?(:unknown) && effects.exclude?(:none) &&
                effects.grep(Query).none? { it.component.nil? || it.component == clause }
            end
        end

        class CallerScope
          def initialize(effects)
            @effects = effects
          end

          def preserves?(clause)
            effects.include?(:caller_scope) && effects.exclude?(:unknown) &&
              effects.exclude?(CallerScopeChange.new(clause)) && effects.exclude?(CallerScopeRemoval.new(clause))
          end

          private
            attr_reader :effects
        end
    end

    class MergedLoading
      def initialize(receiving, incoming)
        @receiving = receiving
        @incoming = incoming
      end

      def effects
        incoming.reject { receiver_state?(it) }.filter_map do |effect|
          if foreign_preload?(effect)
            effect.with(association: association.name) if association
          else
            effect
          end
        end
      end

      private
        attr_reader :receiving, :incoming

        def receiver_state?(effect)
          case effect
          when ModelSource, CallerScopeRemoval then true
          when Query then effect.component == :unscoped
          else %i[ unscoped foreign_model caller_scope ].include?(effect)
          end
        end

        def foreign_preload?(effect)
          effect.is_a?(Loading) && %i[ includes preload ].include?(effect.component) && foreign_models?
        end

        def foreign_models?
          if receiving_models.one? && incoming_models.one?
            receiving_models.first.name != incoming_models.first.name
          else
            incoming.include?(:foreign_model)
          end
        end

        def receiving_models
          @receiving_models ||= receiving.grep(ModelSource).uniq(&:name)
        end

        def incoming_models
          @incoming_models ||= incoming.grep(ModelSource).uniq(&:name)
        end

        def association
          if receiving_models.one? && incoming_models.one?
            receiving_models.first.model.associations.find { it.class_name == incoming_models.first.name }
          end
        end
    end

    class Removal < Data.define(:components)
      def component
        :unscope
      end

      def removes?(effect)
        effect.respond_to?(:component) && components.include?(effect.component)
      end
    end

    class AssociationNames
      include Enumerable

      def initialize(argument)
        @argument = argument
      end

      def each
        if block_given?
          @pending = [ argument ]
          until pending.empty?
            advance
            visit { yield it }
          end
        else
          to_enum(__method__)
        end
      end

      private
        attr_reader :argument, :pending, :current

        def advance
          @current = pending.pop
        end

        def visit
          if current.type?(:sym, :str)
            yield current.value.to_s
          elsif current.hash_type?
            pending.concat(current.pairs.reverse.map(&:key))
          elsif current.array_type?
            pending.concat(current.children.reverse)
          end
        end
    end
end

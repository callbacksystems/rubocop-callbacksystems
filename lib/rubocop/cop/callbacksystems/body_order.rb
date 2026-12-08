# A class body reads in one order: the mixins and the class attribute assignments that say what it is made of, then
# the values it holds, then the classes it declares in a line, then the `attr_reader`, `attribute` and
# `class_attribute` that hold its state, then the associations it stands in, then the `delegate` that reaches through
# them, then the macros that declare its behavior. Class method sections come before all standalone method definitions,
# including `initialize`. Nested classes with a body of their own come last.
#
# A constant tells values from classes by the case of its name rather than by what built it: `Naming/ConstantName` asks
# for SCREAMING_SNAKE_CASE on a plain value and only lets a name off when the value comes from a call, which is how a
# class gets built. So `COLUMNS` reads as a value and `Row` as a class, whether it came from `Data.define`, `Struct.new`
# or a method of your own.
#
# A method is never the one at fault. `MethodInvocationOrder` owns the order of those, so a nested class written above
# the methods is reported once, on the class, rather than once per method it sits over.
#
# Nothing moves over a name it reads. A value built from a nested class, or a mixin naming a module declared there, is
# read while the body loads, so the two keep the order they were written in.
#
# `Layout/ClassStructure` lists no category for constants, since putting one there would forbid declaring them in the
# private section, and it lets an `attr_reader` sit below a method, so the whole order lives here instead and that cop
# ships off. Leaving both on has them rewrite the same statement in one pass, which breaks the file.
#
# @example
#   # bad - the constant sits below the method that reads it
#   class Report
#     def total
#       COLUMNS.size
#     end
#
#     COLUMNS = [ :name, :amount ]
#   end
#
#   # good
#   class Report
#     COLUMNS = [ :name, :amount ]
#
#     def total
#       COLUMNS.size
#     end
#   end
#
#   # bad - the reader comes before the constant, and the class before both
#   class Report
#     Row = Data.define(:name)
#     attr_reader :rows
#     COLUMNS = [ :name ]
#   end
#
#   # good
#   class Report
#     COLUMNS = [ :name ]
#     Row = Data.define(:name)
#     attr_reader :rows
#   end
#
#   # bad - the nested class sits above the methods
#   class Report
#     class Row
#       def to_s = name
#     end
#
#     def rows
#       [ Row.new ]
#     end
#   end
#
#   # good
#   class Report
#     def rows
#       [ Row.new ]
#     end
#
#     class Row
#       def to_s = name
#     end
#   end
#
class RuboCop::Cop::Callbacksystems::BodyOrder < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis
  extend RuboCop::Cop::AutoCorrector

  def on_new_investigation
    super
    report_each Bodies.new(processed_source, declarations:, hooks: definition_hooks)
  end

  private
    class ClassMethodSections
      include RuboCop::Callbacksystems::Helpers

      MESSAGE = "Move this `%<section>s` above the standalone method definitions."

      def initialize(node, processed_source:, permit:, hooks:, module_functions:)
        @node = node
        @processed_source = processed_source
        @permit = permit
        @hooks = hooks
        @module_functions = module_functions
      end

      def each_offense
        if misplaced.any?
          run = ClassMethodRun.new(node, members: following_methods, processed_source:, hooks:, module_functions:)
            .statement_run
          correction = run&.correction(permit:)
          misplaced.each do |section|
            yield offense_for(section, &correction)
            correction = nil
          end
        end
      end

      private
        attr_reader :node, :processed_source, :permit, :hooks, :module_functions

        def misplaced
          @misplaced ||= following_methods.select { class_method_section?(it) }
        end

        def following_methods
          @following_methods ||= statements_in(node.body).drop_while { method_definitions_of(it).empty? }
        end

        def offense_for(statement, &correction)
          name, range = if singleton_section?(statement)
            [ "class << self", statement.loc.keyword ]
          else
            [ statement.method_name.to_s, statement.send_node.loc.selector ]
          end
          RuboCop::Callbacksystems::Offense.new(range, format(MESSAGE, section: name), &correction)
        end
    end

    # Checks the declarations the move crosses and the code that runs when the section opens.
    class ClassMethodRun
      include RuboCop::Callbacksystems::Helpers

      def initialize(owner, members:, processed_source:, hooks:, module_functions:)
        @owner = owner
        @members = members
        @processed_source = processed_source
        @hooks = hooks
        @module_functions = module_functions
      end

      def statement_run
        if movable_sections? && !definition_hooks?
          RuboCop::Callbacksystems::ClassStructure::StatementRun.new \
            statements, order: ordered_members do |statement|
            statement.node.source_range.begin_pos
          end
        end
      end

      private
        attr_reader :owner, :members, :processed_source, :hooks, :module_functions

        def movable_sections?
          last_section && singleton_precedence_kept?
        end

        def last_section
          @last_section ||= contiguous_members.rindex { class_method_section?(it) }
        end

        def contiguous_members
          @contiguous_members ||= members.take_while { statement_owns_line?(it) && declaration_only?(it) }
        end

        def declaration_only?(statement)
          if class_method_section?(statement)
            statements_in(statement.body).all? { it.def_type? || inert_visibility_modifier?(it, section: statement) }
          else
            statement.def_type? || (statement.defs_type? && statement.receiver.self_type?)
          end
        end

        def inert_visibility_modifier?(statement, section:)
          if (modifier = visibility_modifier_of(statement))
            !hooks.visibility_modifier_observable?(modifier, owner:, section:) &&
              !RuboCop::Callbacksystems::Methods::Refinements.new(statement).possibly_active?
          end
        end

        def singleton_precedence_kept?
          earlier_names = Set.new
          affected_members.all? do |statement|
            if singleton_definition?(statement)
              earlier_names.add(statement.method_name)
            else
              !singleton_section?(statement) || singleton_names_of(statement).disjoint?(earlier_names)
            end
          end
        end

        def affected_members
          @affected_members ||= contiguous_members.take(last_section.succ)
        end

        def singleton_definition?(statement)
          statement.defs_type? || copied_module_functions.include?(statement.object_id)
        end

        def copied_module_functions
          @copied_module_functions ||= module_functions.definitions.to_set(&:object_id)
        end

        def singleton_names_of(section)
          statements_in(section.body).select(&:def_type?).to_set(&:method_name)
        end

        def definition_hooks?
          hooks.observable_for?(owner) || observable_class_methods?
        end

        def observable_class_methods?
          affected_members.any? { concern_class_methods_block?(it) && hooks.observable_for?(it) }
        end

        def statements
          affected_members.map { RuboCop::Callbacksystems::Source::StatementWithComments.new(it, processed_source) }
        end

        def ordered_members
          affected_members.partition { class_method_section?(it) }.flatten.map { it.source_range.begin_pos }
        end
    end

    class Bodies
      include RuboCop::Callbacksystems::Helpers

      def initialize(processed_source, declarations:, hooks:)
        @processed_source = processed_source
        @declarations = declarations
        @hooks = hooks
        @module_functions = {}.compare_by_identity
      end

      def each_offense(&block)
        lifts.each { it.each_offense(&block) }
        sinks.each { it.each_offense(&block) }
        class_method_sections.each { it.each_offense(&block) }
      end

      private
        attr_reader :processed_source, :declarations, :hooks, :module_functions

        def lifts
          @lifts ||= sections.map { Lifts.new(it) }
        end

        def sections
          @sections ||= bodies.flat_map { sections_of(it) }
        end

        def bodies
          nodes_in(processed_source.ast, :class, :module, :sclass)
        end

        def sections_of(node)
          class_body = statements_in(node.body).each_with_object([ [] ]) do |statement, sections|
            if visibility_modifier_of(statement) || module_functions_of(node).declaration?(statement)
              sections << []
            else
              sections.last << statement
            end
          end
          class_body.map { entries_for(it, owner: node) }
        end

        def module_functions_of(node)
          module_functions[node] ||= RuboCop::Callbacksystems::Methods::ModuleFunctions.new(node, declarations:)
        end

        def entries_for(statements, owner:)
          Entries.new \
            statements, processed_source, class_declarations: declarations do
            !hooks.observable_for?(owner)
          end
        end

        def sinks
          @sinks ||= sections.map { Sinks.new(it, permit: permit) }
        end

        # A lift rewrites the span the classes sit in, and a class carries everything inside it, so one per pass.
        def permit
          @permit ||= RuboCop::Callbacksystems::Autocorrection::RewritePermit.new(granted: lifts.none?(&:rewriting?))
        end

        def class_method_sections
          bodies.reject(&:sclass_type?).map do |node|
            ClassMethodSections.new \
              node, processed_source:, permit:, hooks:, module_functions: module_functions_of(node)
          end
        end
    end

    class Entries
      include Enumerable
      include RuboCop::Callbacksystems::Helpers

      delegate :each, to: :statements

      def initialize(nodes, processed_source, class_declarations:, &allow_correction)
        @nodes = nodes
        @processed_source = processed_source
        @class_declarations = class_declarations
        @allow_correction = allow_correction
      end

      def blocker_for(declaration)
        take_while { it.begin_position < declaration.begin_position }.find { it.rank > declaration.rank }
      end

      def class_methods_read_after?(nested_class)
        concern_class_methods_module?(nested_class.node) && methods_below(nested_class).any? do |statement|
          concern_class_methods_block?(statement.node)
        end
      end

      def methods_below(nested_class)
        select { it.method? && it.begin_position > nested_class.begin_position }
      end

      def prior_declaration_reads?(nested_class)
        declarations.take_while { it.begin_position < nested_class.begin_position }
          .any? { it.reads?(nested_class.declared_name) }
      end

      def declarations
        @declarations ||= select(&:liftable?)
      end

      def method_precedence_kept?
        reordered_pairs.all?(&:precedence_kept?)
      end

      # A comment unattached to either statement divides the body into semantic sections.
      def uninterrupted?
        uninterrupted_statements?(self)
      end

      def tooling_scope_kept?
        none?(&:contains_tooling_comment?)
      end

      def reordering_allowed?
        allow_correction.call
      end

      def result_preserved?(replacement)
        RuboCop::Callbacksystems::Execution::DiscardedExpression.result_preserved? \
          statements.last.node, replacement: replacement.node
      end

      def lifted_tail
        statements.rfind(&:body?) || declarations.reverse_each.max_by(&:rank)
      end

      def anchor
        find(&:body?)
      end

      private
        attr_reader :nodes, :processed_source, :class_declarations, :allow_correction

        def reordered_pairs
          each_with_index.flat_map do |first, index|
            drop(index.next).map { ReorderedPair.new(first, it) }.select(&:order_changes?)
          end
        end

        def statements
          @statements ||= nodes.map { Statement.new(it, nodes, processed_source, declarations: class_declarations) }
        end

        class ReorderedPair < Data.define(:first, :second)
          def order_changes?
            second.liftable? && (!first.liftable? || first.rank > second.rank)
          end

          def precedence_kept?
            if first_names&.empty? || second_names&.empty?
              true
            else
              first_names && second_names && !first_names.intersect?(second_names)
            end
          end

          private
            def first_names
              first.defined_method_names
            end

            def second_names
              second.defined_method_names
            end
        end
    end

    # Statements out of place, whose first offense carries the rewrite for the whole group.
    class Misplacements
      include Enumerable

      ORDER = "a body reads what it holds, then what it does, then its nested classes."

      delegate :each, to: :misplaced

      def initialize(entries)
        @entries = entries
      end

      def each_offense
        if any?
          rewriting = correctable?
          each_with_index do |statement, index|
            yield RuboCop::Callbacksystems::Offense.new(statement.node, message_for(statement),
              correcting: rewriting && index.zero?) { rewrite(it) }
          end
        end
      end

      private
        attr_reader :entries
    end

    class Lifts < Misplacements
      MESSAGE = "Move `%<name>s` above `%<blocker>s`; #{ORDER}"

      def rewriting?
        any? && correctable?
      end

      private
        # The rewrite spans every declaration at once, so one that cannot move would be written over.
        def correctable?
          entries.uninterrupted? && entries.tooling_scope_kept? && entries.declarations.all?(&:movable?) &&
            entries.method_precedence_kept? && entries.reordering_allowed? &&
            entries.result_preserved?(entries.lifted_tail)
        end

        def misplaced
          @misplaced ||= entries.select { it.liftable? && entries.blocker_for(it) && it.movable? }
        end

        def message_for(declaration)
          format(MESSAGE, name: declaration.name, blocker: entries.blocker_for(declaration).opening_line)
        end

        def rewrite(corrector)
          Reordering.new(entries.declarations, entries.anchor, corrector).rewrite
        end
    end

    # The nested classes sitting above what the body does, which `MethodInvocationOrder` never moves.
    class Sinks < Misplacements
      MESSAGE = "Move `%<name>s` below `%<blocked>s`; #{ORDER}"

      def initialize(entries, permit:)
        super(entries)
        @permit = permit
      end

      private
        attr_reader :permit

        def correctable?
          entries.uninterrupted? && entries.tooling_scope_kept? && entries.reordering_allowed? &&
            entries.result_preserved?(misplaced.last) && permit.claim
        end

        def misplaced
          @misplaced ||= begin
            stationary = []
            entries.reverse_each.filter_map do |entry|
              if sinkable?(entry, stationary:)
                entry
              else
                stationary << entry
                nil
              end
            end.reverse
          end
        end

        def sinkable?(nested_class, stationary:)
          nested_class.nested_class? && entries.methods_below(nested_class).any? &&
            !entries.class_methods_read_after?(nested_class) &&
            !entries.prior_declaration_reads?(nested_class) &&
            stationary.none? { it.reads?(nested_class.declared_name, during_load: !it.liftable?) }
        end

        def message_for(nested_class)
          format(MESSAGE, name: nested_class.name, blocked: entries.methods_below(nested_class).first.opening_line)
        end

        def rewrite(corrector)
          Sinking.new(misplaced, entries.to_a.last, corrector).rewrite
        end
    end

    class Reordering
      include RuboCop::Callbacksystems::Helpers

      def initialize(declarations, anchor, corrector)
        @declarations = declarations
        @anchor = anchor
        @corrector = corrector
      end

      def rewrite
        leading.any? ? replace_leading_span : insert_above_anchor
        statement_removal_ranges_of(trailing.map(&:range)).each { corrector.remove(it) }
      end

      private
        attr_reader :declarations, :anchor, :corrector

        def leading
          anchor ? declarations.reject { below_anchor?(it) } : declarations
        end

        def below_anchor?(declaration)
          declaration.begin_position > anchor.begin_position
        end

        def replace_leading_span
          corrector.replace(span_of(leading.map(&:range)), ordered_source)
        end

        def ordered_source
          ordered.map(&:source).zip(separators).join
        end

        def ordered
          @ordered ||= declarations.sort_by.with_index { |declaration, index| [ declaration.rank, index ] }
        end

        def separators
          ordered.each_cons(2).map { |above, below| Neighbors.new(above:, below:, declarations:).separator } + [ "" ]
        end

        def insert_above_anchor
          corrector.insert_before(anchor.range, "#{ordered_source}\n\n")
        end

        def trailing
          declarations - leading
        end
    end

    # Two declarations landing next to each other, kept apart only by a blank line the author wrote between them.
    class Neighbors
      BLANK_LINE = /\n[ \t]*\n/

      def initialize(above:, below:, declarations:)
        @above = above
        @below = below
        @declarations = declarations
      end

      def separator
        blank_written? ? "\n\n" : "\n"
      end

      private
        attr_reader :above, :below, :declarations

        def blank_written?
          declarations.each_cons(2).any? do |first, second|
            written_span.cover?(first.begin_position) && blank_line_between?(first, second)
          end
        end

        def written_span
          earlier, later = [ above, below ].map(&:begin_position).sort
          earlier...later
        end

        def blank_line_between?(first, second)
          first.range.end.join(second.range.begin).source.match?(BLANK_LINE)
        end
    end

    class Sinking
      include RuboCop::Callbacksystems::Helpers

      def initialize(nested_classes, tail, corrector)
        @nested_classes = nested_classes
        @tail = tail
        @corrector = corrector
      end

      def rewrite
        corrector.insert_after(tail.range, "\n\n#{ordered_source}")
        statement_removal_ranges_of(nested_classes.map(&:range)).each { corrector.remove(it) }
      end

      private
        attr_reader :nested_classes, :tail, :corrector

        def ordered_source
          nested_classes.map(&:source).join("\n\n")
        end
    end

    class Statement
      include RuboCop::Callbacksystems::Helpers

      UNRESOLVED_CONSTANT = Object.new

      attr_reader :node

      delegate :range, :source, :contains_tooling_comment?, to: :block

      def initialize(node, statements, processed_source, declarations:)
        @node = node
        @statements = statements
        @processed_source = processed_source
        @declarations = declarations
      end

      def liftable?
        rank <= RuboCop::Callbacksystems::ClassStructure::StatementRank::MACRO
      end

      def rank
        @rank ||= RuboCop::Callbacksystems::ClassStructure::StatementRank.new(node, statements).to_i
      end

      def method?
        rank == RuboCop::Callbacksystems::ClassStructure::StatementRank::METHOD
      end

      def nested_class?
        rank == RuboCop::Callbacksystems::ClassStructure::StatementRank::NESTED_CLASS
      end

      def body?
        rank >= RuboCop::Callbacksystems::ClassStructure::StatementRank::METHOD
      end

      # Only a read declaration of a higher rank would sort above this one, so any other moves along with it.
      def movable?
        declarations_read_before.none? { it.rank > rank }
      end

      def reads?(constant_name, during_load: false)
        if constant_name
          names = during_load ? names_read_during_load : names_read
          names.include?(constant_name) || names.include?(UNRESOLVED_CONSTANT)
        end
      end

      def declared_name
        declared_name_for(node)
      end

      def begin_position
        node.source_range.begin_pos
      end

      def name
        node.casgn_type? ? node.name : opening_line
      end

      def opening_line
        node.source.lines.first.strip
      end

      def defined_method_names
        @defined_method_names ||= RuboCop::Callbacksystems::Methods::StatementDefinitions.new(node).names
      end

      private
        attr_reader :statements, :processed_source, :declarations

        def block
          @block ||= RuboCop::Callbacksystems::Source::StatementWithComments.new(node, processed_source)
        end

        def declarations_read_before
          statements.take_while { !it.equal?(node) }
            .select { reads?(declared_name_for(it)) }
            .map { self.class.new(it, statements, processed_source, declarations:) }
        end

        def declared_name_for(statement)
          if concern_class_methods_block?(statement)
            RuboCop::Callbacksystems::Rails::Concern::CLASS_METHODS_MODULE.to_sym
          else
            declared_name_of(statement)
          end
        end

        def names_read_during_load
          @names_read_during_load ||= names_from(
            RuboCop::Callbacksystems::Execution::Immediate.new(
              node, follow_conditions: true, class_bodies: true, follow_callables: true
            ).nodes_of_type(:const, :lvar, :send, :csend)
          )
        end

        # A `private_constant :X` reads the `X` it hides.
        def names_from(expressions)
          expressions.flat_map { Array(read_name_of(it)) }.to_set.merge(private_constant_names_of(node))
        end

        def read_name_of(descendant)
          if descendant.const_type? then descendant.short_name
          elsif descendant.lvar_type? then descendant.name
          else reflective_name_read_by(descendant) || bare_name_of(descendant)
          end
        end

        def reflective_name_read_by(call)
          if (invocation = RuboCop::Callbacksystems::ProjectIndex::Reflection.constant_lookup_of(call))
            ConstantLookup.new(invocation, owner: enclosing_class_or_module_of(node), declarations:).member_names
          end
        end

        def bare_name_of(call)
          call.method_name if bare_send?(call) && call.arguments.empty?
        end

        def names_read
          @names_read ||= names_from(node.each_node(:const, :lvar, :send, :csend))
        end

        class ConstantLookup
          include RuboCop::Callbacksystems::Helpers

          def initialize(invocation, owner:, declarations:)
            @invocation = invocation
            @owner = owner
            @declarations = declarations
          end

          def member_names
            if (name = constant_name)
              qualified_paths_for(name).filter_map { member_of(it) }
            elsif possibly_reads_owner?
              [ UNRESOLVED_CONSTANT ]
            else
              []
            end
          end

          private
            attr_reader :invocation, :owner, :declarations

            def constant_name
              unless invocation.method?(:constants)
                argument = root_lookup? ? invocation.receiver : invocation.first_argument
                RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(argument)
                  .then { literal_method_name_of(it)&.to_s }
              end
            end

            def root_lookup?
              invocation.method?(*RuboCop::Callbacksystems::ProjectIndex::Reflection::ROOT_LOOKUPS)
            end

            def qualified_paths_for(name)
              path = name.delete_prefix("::").split("::")
              if root_lookup? || name.start_with?("::")
                [ path ]
              elsif unknown_receiver?
                (0..owner_path.size).map { owner_path.take(it) + path }
              else
                relative_paths_for(path)
              end
            end

            def unknown_receiver?
              receiver_path.nil?
            end

            def receiver_path
              @receiver_path ||= if invocation.on_self?
                owner_path
              elsif framework_constant?(invocation.resolved_receiver, named: "Object", declarations:)
                []
              else
                name = declarations.namespace_name_of(invocation.resolved_receiver)
                name == "Object" ? [] : name&.split("::")
              end
            end

            def owner_path
              @owner_path ||= owner ? declarations.qualified_name_of(owner).split("::") : []
            end

            def relative_paths_for(path)
              if invocation.arguments.second&.false_type?
                [ receiver_path + path ]
              else
                [ receiver_path + path, path ]
              end
            end

            def member_of(path)
              path[owner_path.size]&.to_sym if path.take(owner_path.size) == owner_path
            end

            def possibly_reads_owner?
              root_lookup? || unknown_receiver? || receiver_path == owner_path
            end
        end
    end
end

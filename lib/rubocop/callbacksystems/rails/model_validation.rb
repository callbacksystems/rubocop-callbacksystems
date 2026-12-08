require "active_support/inflector"

# Follows local instance calls from the validation entry points across the model's readable ancestry.
class RuboCop::Callbacksystems::Rails::ModelValidation
  include RuboCop::Callbacksystems::Helpers

  ENTRY_POINTS = %i[ valid? run_validations! ]

  def initialize(owners, declarations:, class_chain:, active_record:)
    @owners = owners.map { Owner.new(it) }
    @active_record = active_record
    @instance_dispatch = InstanceDispatch.new(class_chain, declarations:)
    @history = Registrations.new(RegistrationOrder.new(class_chain, declarations:))
    @validators = Validators.new(declarations)
  end

  def includes?(owner)
    owners.any? { it.definition.equal?(owner) }
  end

  def mutations_in(owner)
    owners.select { it.definition.equal?(owner) }.flat_map do |definition|
      definition.mutations_with(callback_bodies_in(owner))
    end
  end

  def covers?(call)
    evaluated_in_validation?(call) || unresolved_validation? || cancels_destruction?(call)
  end

  def saved_outside_validation?(call)
    evaluated_in_validation?(call) && save_calls.include?(call)
  end

  def changes_errors_after_validation?(call)
    after_validation_calls.include?(call) && !late_addition_affects_result?(call)
  end

  def named_validation?(definition)
    registered_by_name?(definition.method_name) && instance_dispatch.selects?(definition)
  end

  private
    attr_reader :owners, :history, :validators, :active_record, :instance_dispatch

    def callback_bodies_in(owner)
      registrations = history.callbacks.reject(&:skip?)
        .select { enclosing_class_or_module_of(it.statement).equal?(owner) }
      registrations.flat_map(&:validation_bodies) +
        history.merged_guard_bodies.select { enclosing_class_or_module_of(it).equal?(owner) }
    end

    def evaluated_in_validation?(call)
      validation_calls.include?(call) || (late_addition_affects_result?(call) && after_validation_calls.include?(call))
    end

    def validation_calls
      @validation_calls ||= Reachability.new(validation_bodies, bodies_by_name:).calls
    end

    def validation_bodies
      ENTRY_POINTS.flat_map { bodies_by_name.fetch(it, []) } + bodies_for(validation_callbacks) +
        validator_callbacks.flat_map { validators.calls_for(it) }
    end

    def bodies_by_name
      @bodies_by_name ||= owners.flat_map(&:methods).group_by(&:method_name)
        .transform_values { Dispatch.new(it).bodies }.merge(instance_dispatch.bodies_by_name)
    end

    def bodies_for(registrations, around: :before, methods: bodies_by_name)
      registrations.flat_map do |registration|
        references = history.references_for(registration)
        bodies = references.flat_map do |reference|
          if reference.sym_type?
            methods.fetch(reference.value, [])
          else
            [ reference.body ].compact
          end
        end
        registration.around_validation? ? bodies.map { Calls.new(it, around:) } : bodies
      end
    end

    def validation_callbacks
      @validation_callbacks ||= history.active_callbacks.select { it.validation? && !it.disabled_context? }
    end

    def validator_callbacks
      @validator_callbacks ||= validation_callbacks.select { it.named_validators? || history.reaches_filter?(it) }
    end

    def late_addition_affects_result?(call)
      if active_record
        operation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call).operation
        RuboCop::Callbacksystems::Rails::Validation::ERROR_ADDITIONS.include?(operation)
      end
    end

    def after_validation_calls
      @after_validation_calls ||= Reachability.new(after_validation_bodies, bodies_by_name:).calls
    end

    def after_validation_bodies
      callbacks = history.active_callbacks.select { it.after_validation? || it.around_validation? }
      bodies_for(callbacks, around: :after)
    end

    def unresolved_validation?
      validator_callbacks.any? { it.unresolved? || validators.unresolved?(it) }
    end

    def cancels_destruction?(call)
      if call.parent.type?(:begin, :kwbegin)
        next_statement = call.right_sibling
        abort_call?(next_statement) && destruction_calls.include?(call)
      end
    end

    def abort_call?(call)
      call_on_self?(call) && call.method?(:throw) && symbol_value_of(call.first_argument) == :abort
    end

    def destruction_calls
      @destruction_calls ||= Reachability.new(destruction_bodies, bodies_by_name:).calls
    end

    def destruction_bodies
      bodies_for(history.active_callbacks.select(&:before_destroy?))
    end

    def save_calls
      @save_calls ||= begin
        methods = bodies_by_name.except(*ENTRY_POINTS, :validate, :validate!, :invalid?)
        roots = RuboCop::Callbacksystems::Rails::ActiveRecordMethods::SAVE_METHODS.flat_map { methods.fetch(it, []) }
        roots += bodies_for(history.active_callbacks.select(&:save?), methods:) if active_record
        Reachability.new(roots, bodies_by_name: methods).calls
      end
    end

    def registered_by_name?(name)
      validation_callbacks.any? do |callback|
        callback.validate_macro? && !callback.possible_forwarding? && history.reaches_named_filter?(callback, name:)
      end
    end

    class Registrations
      include RuboCop::Callbacksystems::Helpers

      attr_reader :order

      def initialize(order)
        @order = order
        @filters_by_callback = {}
      end

      def merged_guard_bodies
        @merged_guard_bodies ||= filter_skips.flat_map do |entry, skips|
          if skips && entry.active?
            entry.conditions.references(skips:).select { deferred_callable_block?(it) }.filter_map(&:body)
          else
            []
          end
        end
      end

      def references_for(callback)
        if callback.disabled_context?
          []
        elsif filters_for(callback).empty?
          callback.guard_references
        else
          filters_for(callback).select(&:active?).flat_map do |entry|
            skips = filter_skips.fetch(entry, [])
            entry.conditions.references(filter: entry.reference, skips:) if skips
          end.compact
        end
      end

      def reaches_named_filter?(callback, name:)
        filters_for(callback).any? { it.symbolic_name == name && active_filter?(it) }
      end

      def reaches_filter?(callback)
        if filters_for(callback).empty?
          callback.conditions.reaches_filter?
        else
          filters_for(callback).any? { active_filter?(it) }
        end
      end

      def active_callbacks
        @active_callbacks ||= callbacks.reject do |callback|
          resets_after(callback).any? && filters_for(callback).all?(&:reset?)
        end
      end

      def callbacks
        @callbacks ||= order.callbacks
      end

      def resets_after(callback)
        resets.fetch(callback.event, []).select do |reset|
          order.after?(reset, earlier: callback, resetting: true)
        end
      end

      def revisions_on(chain)
        revisions.fetch(chain, [])
      end

      def copies_on(chain)
        conditional_skips.fetch(chain, [])
      end

      private
        attr_reader :filters_by_callback

        def filter_skips
          @filter_skips ||= {}.tap do |states|
            order.in_order(applicable_skips).each do |skip|
              skip.filters.select(&:reference).each do |filter|
                apply_skip(skip, filter:, states:)
              end
            end
          end
        end

        def applicable_skips
          @applicable_skips ||= callbacks.select(&:applicable_skip?)
        end

        def apply_skip(skip, filter:, states:)
          if (target = matching_filters_for(skip, filter:).find { states.fetch(it, true) })
            states[target] = skip.conditional_skip? ? [ *states[target], skip.conditions ] : nil
          end
        end

        def matching_filters_for(skip, filter:)
          ordered_registrations_for(skip).flat_map do |callback|
            filters_for(callback).select { it.matches?(filter) && it.active?(before: skip) }
          end
        end

        def ordered_registrations_for(skip)
          registrations = registrations_by_chain.fetch(skip.chain, []).select do |callback|
            order.after?(skip, earlier: callback) && !callback.disabled_context?
          end
          # Each prepended filter is inserted at the front of the chain, including repeated Proc objects.
          front, back = order.in_order(registrations).partition(&:prepended?)
          front.reverse + back
        end

        def registrations_by_chain
          @registrations_by_chain ||= callbacks.reject(&:skip?).group_by(&:chain)
        end

        def filters_for(callback)
          filters_by_callback[callback] ||= callback.execution_filters
            .map { FilterLifetime.new(it, callback:, history: self) }.then do |filters|
              callback.prepended? ? filters.reverse : filters
            end
        end

        def active_filter?(entry)
          if entry.active? && (skips = filter_skips.fetch(entry, []))
            entry.conditions.reaches_filter?(skips:)
          end
        end

        def resets
          @resets ||= callbacks.select(&:reset_event).group_by(&:reset_event)
        end

        def revisions
          @revisions ||= active_callbacks.select { it.replaced_names.any? }.group_by(&:chain)
        end

        def conditional_skips
          @conditional_skips ||= applicable_skips.select(&:conditional_skip?).group_by(&:chain)
        end

        class FilterLifetime
          delegate :reference, :symbolic_name, to: :filter
          delegate :conditions, to: :callback

          def initialize(filter, callback:, history:)
            @filter = filter
            @callback = callback
            @history = history
          end

          def active?(before: nil)
            !reset?(before:) && !replaced?(before:)
          end

          def reset?(before: nil)
            history.resets_after(callback).any? do |reset|
              precedes?(reset, later: before) && !copied_before?(reset)
            end
          end

          def matches?(other)
            reference && identity == other.identity
          end

          private
            attr_reader :filter, :callback, :history

            delegate :identity, to: :filter, private: true
            delegate :order, to: :history, private: true

            def precedes?(change, later:)
              !later || order.after?(later, earlier: change)
            end

            def copied_before?(reset)
              history.copies_on(callback.chain).any? do |copy|
                copy.filters.any? { it.reference && it.identity == identity } && separate_copy?(copy, reset:)
              end
            end

            def separate_copy?(copy, reset:)
              order.after?(copy, earlier: callback) && order.after?(reset, earlier: copy) &&
                !order.after?(reset, earlier: copy, resetting: true)
            end

            def replaced?(before:)
              if (name = filter.symbolic_name)
                history.revisions_on(callback.chain).any? do |revision|
                  revision.replaced_names.include?(name) && order.after?(revision, earlier: callback) &&
                    precedes?(revision, later: before)
                end
              end
            end
        end
    end

    class RegistrationOrder
      include RuboCop::Callbacksystems::Helpers
      include RuboCop::Callbacksystems::Rails::Callbacks

      def initialize(class_chain, declarations:)
        @class_chain = class_chain
        @declarations = declarations
      end

      def in_order(entries)
        entries.sort do |first, second|
          if after?(first, earlier: second)
            1
          elsif after?(second, earlier: first)
            -1
          else
            first.position <=> second.position
          end
        end
      end

      def after?(callback, earlier:, resetting: false)
        later_in_replay = callback.position > earlier.position
        if callback.possible_forwarding?
          false
        elsif callback.conditional
          same_sequence?(callback, earlier:) && later_in_replay
        else
          Sites.new(callback.site.statement, earlier: earlier.site.statement, declarations:)
            .after?(replayed: later_in_replay, resetting:)
        end
      end

      def callbacks
        guarded_declarations.each_with_object([]) do |(guarded, site), entries|
          callback = Callback.new(guarded, site:, position: entries.size)
          entries.concat(registrations_for(callback)) if callback.registered?
        end
      end

      private
        attr_reader :class_chain, :declarations

        def same_sequence?(callback, earlier:)
          callback.site.equal?(earlier.site) && callback.same_sequence_as?(earlier)
        end

        def guarded_declarations
          @guarded_declarations ||= statements.entries.flat_map { replay.entries_from(it) }
        end

        def statements
          @statements ||= RuboCop::Callbacksystems::Rails::Concern::Statements.new(owners_in_order, declarations:)
        end

        def owners_in_order
          class_chain.reverse_each.flat_map do |owner|
            declarations.fragments_of(owner).group_by { path_of(it) }.values.flat_map do |fragments|
              fragments.sort_by { it.source_range.begin_pos }
            end
          end
        end

        def path_of(statement)
          statement.source_range.source_buffer.name
        end

        def replay
          @replay ||= RuboCop::Callbacksystems::Rails::Callbacks::HelperCalls.new \
            declarations, terminal_methods: Callback::RECOGNIZED_MACROS
        end

        def registrations_for(callback)
          if callback.validate_macro?
            dispatch = RuboCop::Callbacksystems::Rails::Validation::Dispatch.new(callback, declarations:)
            dispatch.registrations.each_with_index.map { |entry, index| callback.with_registration(entry, index:) }
          else
            [ callback ]
          end
        end

        class Sites
          include RuboCop::Callbacksystems::Helpers

          def initialize(statement, earlier:, declarations:)
            @statement = statement
            @earlier = earlier
            @declarations = declarations
          end

          def after?(replayed:, resetting:)
            ordered?(replayed:) if applies_to_registration_owner?(resetting:)
          end

          private
            attr_reader :statement, :earlier, :declarations

            def applies_to_registration_owner?(resetting:)
              !resetting || same_or_inherited_owner?
            end

            def same_or_inherited_owner?
              registered_owner = enclosing_class_or_module_of(earlier)
              declarations.hierarchy_of(enclosing_class_or_module_of(statement)).any? do |owner|
                declarations.qualified_name_of(owner) == declarations.qualified_name_of(registered_owner)
              end
            end

            def ordered?(replayed:)
              if statement.equal?(earlier)
                replayed
              elsif same_file?
                statement.source_range.begin_pos > earlier.source_range.begin_pos
              else
                load_order = declarations.relative_loads&.precedes?(earlier, later: statement)
                load_order.nil? ? replayed && inherited_site? : load_order
              end
            end

            def same_file?
              statement.source_range.source_buffer.name == earlier.source_range.source_buffer.name
            end

            def inherited_site?
              original = enclosing_class_or_module_of(earlier)
              declarations.qualified_name_of(original) !=
                declarations.qualified_name_of(enclosing_class_or_module_of(statement)) &&
                declarations.fragments_of(original).one?
            end
        end
    end

    class Dispatch
      include RuboCop::Callbacksystems::Helpers

      class << self
        def invokes_super?(definition)
          Owner.bodies_of(definition).any? do |body|
            RuboCop::Callbacksystems::Execution::Immediate.new(body, follow_conditions: true)
              .any? { it.type?(:super, :zsuper) }
          end
        end
      end

      def initialize(definitions)
        @definitions = definitions
      end

      def bodies
        effective_definitions.flat_map { Owner.bodies_of(it) }
      end

      private
        attr_reader :definitions

        def effective_definitions
          if known_class_chain?
            chain = latest_by_owner.values.reverse
            inherited = chain.each_cons(2).take_while { self.class.invokes_super?(it.first) }
            [ chain.first, *inherited.map(&:last) ]
          else
            latest_by_owner.values
          end
        end

        def known_class_chain?
          latest_by_owner.keys.all?(&:class_type?) &&
            latest_by_owner.keys.uniq { unrooted_constant_name_of(it.identifier) }.size == latest_by_owner.size
        end

        def latest_by_owner
          @latest_by_owner ||= {}.compare_by_identity.tap do |owners|
            definitions.each { owners[enclosing_class_or_module_of(it)] = it }
          end
        end
    end

    class InstanceDispatch
      def initialize(class_chain, declarations:)
        @class_chain = class_chain
        @declarations = declarations
      end

      def bodies_by_name
        method_table.dispatches.compact.transform_values { bodies_for(it) }
      end

      def selects?(definition)
        method_table.dispatches[definition.method_name]&.definition.equal?(definition)
      end

      private
        attr_reader :class_chain, :declarations

        def method_table
          @method_table ||= RuboCop::Callbacksystems::ClassStructure::InstanceMethods.new(instance_lookup)
        end

        def instance_lookup
          RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new(class_chain, declarations:)
        end

        def bodies_for(invocation)
          Enumerator.produce(invocation) { method_table.super_after(it) if Dispatch.invokes_super?(it.definition) }
            .take_while(&:itself).flat_map { Owner.bodies_of(it.definition) }
        end
    end

    class Validators
      include RuboCop::Callbacksystems::Helpers
      include RuboCop::Callbacksystems::Rails::ClassNames

      def initialize(declarations)
        @declarations = declarations
        @entries = {}.compare_by_identity
      end

      def calls_for(callback)
        entries_for(callback).compact.flat_map(&:calls)
      end

      def unresolved?(callback)
        entries_for(callback).include?(nil)
      end

      private
        attr_reader :declarations, :entries

        def entries_for(callback)
          entries[callback] ||= begin
            explicit = callback.validator_references.map { validator_of(declarations.class_of(it)) }
            named = NamedValidators.new(callback, declarations:).definitions
            explicit + named.filter_map { validator_of(it) }
          end
        end

        def validator_of(node)
          chain = declarations.hierarchy_of(node)
          bases = chain.map { validator_base_of(it.parent_class) }
          if bases.intersect?([ ACTIVE_MODEL_VALIDATOR, ACTIVE_MODEL_EACH_VALIDATOR ])
            Validator.new(chain, declarations:, each: bases.include?(ACTIVE_MODEL_EACH_VALIDATOR))
          end
        end

        def validator_base_of(parent)
          declarations.resolved_name_of(parent) || unrooted_constant_name_of(parent)
        end

        class NamedValidators
          include RuboCop::Callbacksystems::Helpers

          def initialize(callback, declarations:)
            @callback = callback
            @declarations = declarations
          end

          def definitions
            callback.validator_names.filter_map { definition_named(it) }
          end

          private
            attr_reader :callback, :declarations

            delegate :site, to: :callback, private: true

            def definition_named(name)
              paths = constant_scopes.map { "#{it}::#{name}" }
              constant = paths.push(name).find { declarations.constant_declared?(it) }
              matches = declarations.definitions_named(constant) if constant
              matches.first if matches&.one? && matches.first.class_type?
            end

            def constant_scopes
              @constant_scopes ||= [ receiver, *lookup.owners ].compact.map { declarations.qualified_name_of(it) }.uniq
            end

            def receiver
              site.owner
            end

            def lookup
              RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new \
                declarations.hierarchy_of(receiver), declarations:, before: site.statement, boundary_mixins: site.mixins
            end
        end

        class Validator
          include RuboCop::Callbacksystems::Helpers

          def initialize(chain, declarations:, each:)
            @method_table = RuboCop::Callbacksystems::ClassStructure::InstanceMethods.new \
              RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new(chain, declarations:)
            @each = each
          end

          def calls
            executions_from([ entry_binding ].compact)
          end

          private
            attr_reader :method_table, :each

            def executions_from(bindings)
              seen = Set.new
              Enumerator.new do |found|
                until bindings.empty?
                  binding = bindings.pop
                  if seen.add?(binding.identity)
                    binding.executions.each do |execution|
                      found << execution
                      bindings.concat(bindings_from(execution, binding:))
                    end
                  end
                end
              end.to_a
            end

            def bindings_from(execution, binding:)
              execution.invocations
                .select { self_preserved_between?(it, boundary: binding.definition) }.flat_map do |call|
                if call.type?(:super, :zsuper)
                  inherited_bindings_for(call, binding:, execution:)
                elsif call_on_self?(call)
                  invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
                  target = target_for(method_table.dispatches[invocation.operation])
                  explicit_bindings_for(invocation.arguments, target:, execution:)
                else
                  []
                end
              end
            end

            def inherited_bindings_for(call, binding:, execution:)
              target = inherited_target_of(binding.dispatch)
              if call.super_type?
                explicit_bindings_for(call.children, target:, execution:)
              elsif target && execution.record_argument_preserved_at?(call)
                arguments = CallArguments.forwarded(binding, parameters: target.parameters)
                arguments.filter_map do |assignment|
                  target.binding_for(assignment) if assignment.value.equal?(binding.parameter)
                end
              else
                []
              end
            end

            def inherited_target_of(dispatch)
              if (inherited = method_table.super_after(dispatch))
                target_for(inherited)
              elsif dispatch.definition.method?(:validate)
                each_target
              end
            end

            def target_for(dispatch)
              Target.new(dispatch, dispatch.definition.arguments.children, nil) if dispatch
            end

            def each_target
              if (binding = default_each_binding)
                Target.new(binding.dispatch, [ binding.parameter ], binding.positional_count)
              end
            end

            def default_each_binding
              initial_binding_of(method_table.dispatches[:validate_each], positional_count: 3) if each
            end

            def initial_binding_of(dispatch, positional_count:)
              argument = dispatch.definition.arguments.children.first if dispatch
              if argument&.type?(:arg, :optarg)
                Binding.new(dispatch:, parameter: argument, positional_count:)
              end
            end

            def explicit_bindings_for(arguments, target:, execution:)
              if target
                CallArguments.explicit(arguments, parameters: target.parameters).filter_map do |assignment|
                  target.binding_for(assignment) if execution.record_reference?(assignment.value)
                end
              else
                []
              end
            end

            def entry_binding
              if (dispatch = method_table.dispatches[:validate])
                initial_binding_of(dispatch, positional_count: 1)
              else
                default_each_binding
              end
            end

            class Target < Data.define(:dispatch, :parameters, :positional_count)
              def binding_for(assignment)
                count = positional_count || assignment.positional_count
                Binding.new(dispatch:, parameter: assignment.parameter, positional_count: count)
              end
            end

            class Binding < Data.define(:dispatch, :parameter, :positional_count)
              delegate :definition, to: :dispatch

              def identity
                [ definition.object_id, dispatch.position, parameter.object_id, positional_count ]
              end

              def executions
                Owner.bodies_of(definition).map { Calls.new(it, record_argument: parameter) }
              end
            end

            class CallArguments
              UNKNOWN_POSITIONALS = %i[ forward_arg mlhs ]

              Assignment = Data.define(:parameter, :value, :positional_count)

              class << self
                def explicit(arguments, parameters:)
                  return [] if arguments.any? { it.type?(:splat, :forwarded_args, :forwarded_restarg) }

                  arguments = arguments.reject(&:block_pass_type?)
                  hash = arguments.last
                  if RuboCop::Callbacksystems::Hashes::KeywordOptions.argument_hash?(hash, parameters:)
                    options = RuboCop::Callbacksystems::Hashes::KeywordOptions.new(hash)
                    new(arguments[0...-1], parameters:) { options.option_for(it)&.value }.bindings
                  else
                    new(arguments, parameters:).bindings
                  end
                end

                def forwarded(binding, parameters:)
                  source = binding.definition.arguments.children
                  if source.none? { it.type?(*UNKNOWN_POSITIONALS) }
                    keywords = source.select { it.type?(:kwarg, :kwoptarg) }.index_by(&:name)
                    new(forwarded_positionals(source, count: binding.positional_count), parameters:) { keywords[it] }
                      .bindings
                  else
                    []
                  end
                end

                private
                  def forwarded_positionals(source, count:)
                    positional = source.select { it.type?(:arg, :optarg, :restarg) }
                    rest_count = [ count - positional.count { !it.restarg_type? }, 0 ].max
                    positional.flat_map { it.restarg_type? ? Array.new(rest_count, it) : [ it ] }
                  end
              end

              def initialize(positionals, parameters:, &keyword_value)
                @positionals = positionals
                @parameters = parameters
                @keyword_value = keyword_value
              end

              def bindings
                if parameters.none? { it.type?(*UNKNOWN_POSITIONALS) }
                  positional_assignments + keyword_assignments
                else
                  []
                end
              end

              private
                attr_reader :positionals, :parameters, :keyword_value

                def positional_assignments
                  positional = parameters.select { it.type?(:arg, :optarg) }
                  required_count = positional.count(&:arg_type?)
                  if (required_count..(rest_index ? Float::INFINITY : positional.size)).cover?(positionals.size)
                    supplied = RuboCop::Callbacksystems::Methods::PositionalParameters.new(parameters)
                      .supplied_by(positionals.size)
                    supplied.zip(positionals).filter_map do |parameter, value|
                      assignment_for(parameter, value:) unless parameter.restarg_type?
                    end
                  else
                    []
                  end
                end

                def rest_index
                  parameters.index(&:restarg_type?)
                end

                def assignment_for(parameter, value:)
                  Assignment.new(parameter, value, positionals.size)
                end

                def keyword_assignments
                  if keyword_value
                    parameters.select { it.type?(:kwarg, :kwoptarg) }.filter_map do |parameter|
                      value = keyword_value.call(parameter.name)
                      assignment_for(parameter, value:) if value
                    end
                  else
                    []
                  end
                end
            end
        end
    end

    class Reachability
      def initialize(bodies, bodies_by_name:)
        @pending = bodies
        @bodies_by_name = bodies_by_name
        @seen = Set.new.compare_by_identity
      end

      def calls
        Set.new.compare_by_identity.tap do |calls|
          until pending.empty?
            body = pending.pop
            collect(execution_of(body), into: calls) if seen.add?(body)
          end
        end
      end

      private
        attr_reader :pending, :bodies_by_name, :seen

        def collect(execution, into:)
          execution.each do |call|
            into.add(call)
            invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
            if execution.on_model?(invocation)
              pending.concat(bodies_by_name.fetch(invocation.operation, []))
            end
          end
        end

        def execution_of(source)
          source.is_a?(Calls) ? source : Calls.new(source)
        end
    end

    class Owner
      include RuboCop::Callbacksystems::Helpers

      attr_reader :definition

      class << self
        def bodies_of(method)
          [ method.arguments, method.body ].compact
        end
      end

      def initialize(definition)
        @definition = definition
      end

      def mutations_with(callback_bodies)
        bodies = methods.flat_map { self.class.bodies_of(it) } + callback_bodies
        bodies.flat_map do |body|
          execution = Calls.new(body)
          execution.select { mutates_model_errors?(it, execution:) }
        end
      end

      def methods
        @methods ||= statements_in(definition.body).flat_map { instance_method_definitions_in(it) }
      end

      private
        def mutates_model_errors?(call, execution:)
          invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
          RuboCop::Callbacksystems::Rails::Validation::ERROR_MUTATIONS.include?(invocation.operation) &&
            execution.model_errors?(invocation.receiver)
        end
    end

    class Calls
      include Enumerable
      include RuboCop::Callbacksystems::Helpers

      delegate :each, to: :calls

      def initialize(body, around: nil, record_argument: nil)
        @body = body
        @around = around
        @record_argument = record_argument
      end

      def model_errors?(receiver)
        accessor = receiver&.lvar_type? ? local_value_of(receiver).expression : receiver
        invocation = errors_accessor_of(accessor)
        invocation && on_model?(invocation)
      end

      def on_model?(invocation)
        if record_argument
          record_reference?(invocation.receiver)
        elsif invocation.on_self?
          !attribute_validator_block?
        else
          callback_argument?(invocation.receiver)
        end
      end

      def record_reference?(receiver)
        if receiver&.lvar_type?
          reference = local_value_of(receiver).expression || receiver
          reference.lvar_type? && reference.name == record_argument.name && record_argument_preserved_at?(reference)
        end
      end

      def record_argument_preserved_at?(node)
        boundary = record_argument.parent.parent
        !name_rebound_between?(record_argument.name, node:, boundary:) &&
          nodes_in(boundary.body, :lvasgn).none? { it.name == record_argument.name }
      end

      def invocations
        immediate.nodes_of_type(:send, :csend, :super, :zsuper)
      end

      private
        attr_reader :body, :around, :record_argument

        def calls
          case around
          when :before then immediate.sends.reject { continued_before?(it) }
          when :after then immediate.sends.select { continued_before?(it) }
          else immediate.sends
          end
        end

        def immediate
          @immediate ||= RuboCop::Callbacksystems::Execution::Immediate.new \
            body, deferred_blocks: rebinding_blocks, follow_callables: around.nil?
        end

        def rebinding_blocks
          body.each_node(:any_block).select do |block|
            RuboCop::Callbacksystems::Methods::Macros::SELF_REBINDING.include?(block.method_name) &&
              !call_on_self?(block.send_node)
          end
        end

        def continued_before?(call)
          continuations.any? { earlier_in_sequence?(it, than: call) }
        end

        def continuations
          @continuations ||= immediate.nodes_of_type(:yield, :send, :csend)
            .select { it.yield_type? || continuation_call?(it) }
        end

        def continuation_call?(statement)
          continuation_reference?(call_receiver_of(statement))
        end

        def continuation_reference?(reference)
          if reference&.lvar_type? && !name_rebound_between?(reference.name, node: reference, boundary: body.parent)
            value = local_value_of(reference).expression
            value ? continuation_reference?(value) : continuation_parameter_read?(reference)
          end
        end

        def local_value_of(receiver)
          RuboCop::Callbacksystems::Execution::LocalValue.new(receiver, within: body)
        end

        def continuation_parameter_read?(reference)
          reference.name == continuation_parameter&.name && nodes_in(body, :lvasgn).none? { it.name == reference.name }
        end

        def continuation_parameter
          RuboCop::Callbacksystems::Rails::Callbacks::Continuation.new(body.parent).parameter
        end

        def call_receiver_of(statement)
          statement.receiver if statement.call_type? && statement.method?(:call)
        end

        def earlier_in_sequence?(continuation, than:)
          chain = Enumerator.produce(continuation, &:parent)
          chain.take_while { !it.equal?(body) && sequential_parent?(it) }.any? do |statement|
            statement.source_range.end_pos <= than.source_range.begin_pos &&
              statement.parent.source_range.contains?(than.source_range)
          end
        end

        def sequential_parent?(statement)
          statement.parent.type?(:begin, :kwbegin) || ensured_body?(statement) || local_assignment_value?(statement)
        end

        def ensured_body?(statement)
          statement.parent.ensure_type? && statement.parent.children.first.equal?(statement)
        end

        def local_assignment_value?(statement)
          statement.parent.lvasgn_type? && statement.parent.expression.equal?(statement)
        end

        def attribute_validator_block?
          any_block_type?(body.parent) && body.parent.method?(:validates_each)
        end

        def callback_argument?(receiver)
          receiver.lvar_type? && any_block_type?(body.parent) &&
            local_value_of(receiver).binding_block.equal?(body.parent)
        end
    end

    class Callback
      include RuboCop::Callbacksystems::Helpers
      include RuboCop::Callbacksystems::Rails::Callbacks
      include RuboCop::Callbacksystems::Rails::Validation
      include RuboCop::Callbacksystems::Rails::ActiveRecordMethods

      CLEAR_VALIDATORS = :clear_validators!
      VALIDATION_MACROS = %i[ validate validates_each before_validation ] + DECLARATIVE_VALIDATORS
      CONTEXTUAL_MACROS = VALIDATION_MACROS + [ :after_validation ]
      RECOGNIZED_MACROS = CALLBACK_MACROS | VALIDATION_MACROS |
        REGISTRATION_METHODS | [ RESET_METHOD, CLEAR_VALIDATORS ]

      attr_reader :site, :position

      delegate :statement, to: :declaration
      delegate :conditional, to: :guarded
      delegate :options, to: :declaration, prefix: :callback
      delegate :positional_arguments, :keyword_options, to: :declaration

      def initialize(guarded, site:, position:, forwarded: nil)
        @guarded = guarded
        @call = declaration.invocation
        @site = site
        @position = position
        @forwarded = forwarded
      end

      def with_registration(registration, index:)
        registration ? self.class.new(guarded, site:, position: position + index, forwarded: registration) : self
      end

      def possible_forwarding?
        forwarded && !forwarded.certain
      end

      def registered?
        declaration.on_target? && RECOGNIZED_MACROS.include?(call.operation)
      end

      def same_sequence_as?(other)
        declaration.same_sequence_as?(other.guarded.declaration)
      end

      def validation?
        VALIDATION_MACROS.include?(call.operation) || configured_validation?
      end

      def validate_macro?
        call.method?(:validate)
      end

      def around_validation?
        registered_on?(:validation, timing: :around)
      end

      def reset_event
        if clear_validators?
          :validate
        else
          reset_callback_event_of(call, through: statement, on_target: declaration.on_target?)
        end
      end

      def before_destroy?
        registered_on?(:destroy, timing: :before)
      end

      def after_validation?
        registered_on?(:validation, timing: :after)
      end

      def save?
        !call.method?(SKIP_CALLBACK) &&
          (SAVE_CALLBACK_EVENTS.include?(event) ||
            commit_callback_on_save?(call, event:, options: callback_options, through: statement))
      end

      def event
        chain.first
      end

      def chain
        if forwarded
          forwarded.chain
        elsif configured?
          callback_chain_of(call, through: statement)
        elsif attribute_validation? || call.method?(:validate)
          [ :validate, :before ]
        else
          CALLBACK_CHAINS.fetch(call.operation, [ nil, :before ])
        end
      end

      def replaced_names
        symbolic_registration? ? filters.filter_map(&:symbolic_name) : []
      end

      def filters
        @filters ||= forwarded ? forwarded.filters : callback_filters_for(call, through: statement)
      end

      def applicable_skip?
        skip? && conditions.known? && filters.none? { it.value.splat_type? }
      end

      def skip?
        call.method?(SKIP_CALLBACK)
      end

      def conditions
        @conditions ||= forwarded&.conditions || RuboCop::Callbacksystems::Rails::Callbacks::Conditions.new(
          callback_options, through: statement, leading: contexts&.predicates || {}
        )
      end

      def prepended?
        forwarded ? forwarded.prepended? :
          callback_option_value_of(callback_options.option_for(:prepend), through: statement)&.true_type?
      end

      def conditional_skip?
        conditions.specified?
      end

      def unresolved?
        !attribute_validation? && filters.any? { it.reference.nil? }
      end

      def validator_references
        call.method?(:validates_with) ? filters.map(&:value) : []
      end

      def validator_names
        named_validator_options.select(&:reachable?).map(&:name)
      end

      def validation_bodies
        return [] if disabled_context?

        references = if execution_filters.empty?
          guard_references
        else
          execution_filters.flat_map { conditions.references(filter: it.reference) }
        end
        references.uniq(&:object_id).select { any_block_type?(it) }.filter_map(&:body)
      end

      def disabled_context?
        if named_validators?
          named_validator_options.any? && named_validator_options.all?(&:disabled?)
        else
          contexts&.disabled?
        end
      end

      def named_validators?
        call.method?(:validates, :validates!)
      end

      def execution_filters
        @execution_filters ||= (attribute_validation? ? [] : filters.dup).tap do |entries|
          if !forwarded && any_block_type?(statement)
            entries << RuboCop::Callbacksystems::Rails::Callbacks::Filter.new(statement, attached: true)
          end
        end
      end

      def guard_references
        named_validators? ? named_validator_options.flat_map(&:references) : conditions.references
      end

      protected
        attr_reader :guarded

      private
        attr_reader :call, :forwarded

        delegate :declaration, to: :guarded, private: true

        def configured_validation?
          call.method?(SET_CALLBACK) &&
            ([ nil, :validate ].include?(event) || (event == :validation && !after_validation?))
        end

        def registered_on?(event, timing:)
          !call.method?(SKIP_CALLBACK) && chain == [ event, timing ]
        end

        def clear_validators?
          call.method?(CLEAR_VALIDATORS) && call.arguments.empty? && declaration.on_target?
        end

        def configured?
          REGISTRATION_METHODS.include?(call.operation)
        end

        def attribute_validation?
          call.method?(:validates_each) || DECLARATIVE_VALIDATORS.include?(call.operation)
        end

        def symbolic_registration?
          call.method?(:validate) || CALLBACK_CHAINS.key?(call.operation) ||
            (call.method?(SET_CALLBACK) && event && known_timing?)
        end

        def known_timing?
          filter_or_timing = callback_argument_list(call, through: statement).value_at(1)
          filter_or_timing.nil? || filter_or_timing.type?(:sym, *BLOCK_NODE_TYPES)
        end

        def contexts
          @contexts ||= if forwarded
            forwarded.contexts
          elsif CONTEXTUAL_MACROS.include?(call.operation)
            RuboCop::Callbacksystems::Rails::Validation::Contexts.new(callback_options, through: statement)
          end
        end

        def named_validator_options
          @named_validator_options ||= named_validators? ? NamedValidators.new(callback_options, statement).options : []
        end

        class NamedValidators
          include RuboCop::Callbacksystems::Rails::Validation

          def initialize(keywords, statement)
            @keywords = keywords
            @statement = statement
          end

          def options
            keywords.effective_elements.select(&:pair_type?).filter_map do |pair|
              if (name = name_of(pair))
                RuboCop::Callbacksystems::Rails::Validation::NamedValidator.new \
                  name, options: options_for(pair.value), through: statement
              end
            end
          end

          private
            attr_reader :keywords, :statement

            def name_of(pair)
              if pair.key.type?(:sym, :str) && !pair.value.falsey_literal?
                name = pair.key.value.to_s
                "#{ActiveSupport::Inflector.camelize(name)}Validator" if OPTIONS.exclude?(name.to_sym)
              end
            end

            def options_for(value)
              resolved = RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(value, through: statement)
              if shorthand?(resolved)
                keywords
              else
                RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats \
                  *keywords.elements, resolved, through: statement
              end
            end

            def shorthand?(value)
              (value.recursive_basic_literal? && !value.hash_type?) || value.type?(:regexp, :irange, :erange)
            end
        end
    end
end

# Replays the registrations made by a model's validate override, carrying the options passed at each call.
class RuboCop::Callbacksystems::Rails::Validation::Dispatch
  include RuboCop::Callbacksystems::Helpers

  VALIDATE_CHAIN = [ :validate, :before ]

  def initialize(callback, declarations:)
    @callback = callback
    @declarations = declarations
  end

  def registrations
    overrides.empty? ? [ nil ] : registrations_from(overrides, inputs: input, certain: true)
  end

  private
    attr_reader :callback, :declarations

    def overrides
      @overrides ||= installations.named(:validate).to_a
    end

    def installations
      RuboCop::Callbacksystems::ClassStructure::SingletonInstallations.new \
        callback.site.owner, at: callback.site.statement, declarations:
    end

    def registrations_from(remaining, inputs:, certain:)
      if (entry = remaining.first)&.candidate
        inherited = remaining.drop(1)
        registrations = Forwarding.new(entry.candidate, inputs:).effects.flat_map do |call|
          registration_for(call, continuing_in: inherited, certain: certain && entry.certain)
        end
        registrations.concat(registrations_from(inherited, inputs:, certain: false)) unless entry.certain
        registrations
      else
        registrations_at_rails(VALIDATE_CHAIN, inputs:, certain: certain && remaining.empty?, macro: true)
      end
    end

    def registration_for(call, continuing_in:, certain:)
      certain &&= call.certain? && call.inputs.certain
      if call.super?
        registrations_from(continuing_in, inputs: call.inputs, certain:)
      else
        registrations_at_rails(call.chain, inputs: call.inputs, certain:, macro: false)
      end
    end

    def registrations_at_rails(chain, inputs:, certain:, macro:)
      destination = inputs.for_rails
      if destination.filters.any?
        [ Registration.new(chain, destination, certain && destination.certain, macro) ]
      else
        []
      end
    end

    def input
      filters = callback.positional_arguments.map { initial_filter(it) }
      filters.concat(callback.execution_filters.select(&:block?))
      Inputs.new(filters:, options: Options.new(callback.keyword_options, callback.statement, {}))
    end

    def initial_filter(argument)
      PassedOptions.for(argument, through: callback.statement) { Options.from_hash(it, through: callback.statement) }
    end

    class Inputs < Data.define(:filters, :options, :at)
      def initialize(filters:, options:, at: nil)
        super
      end

      def certain
        filters.none? { it.value.equal?(at) } && options.certain_at?(at)
      end

      def for_rails
        positional = filters.rfind { !it.block? }
        if options.keywords.elements.empty? && positional.is_a?(PassedOptions)
          with(filters: filters.reject { it.equal?(positional) }, options: positional.options)
        else
          self
        end
      end
    end

    class PassedOptions < RuboCop::Callbacksystems::Rails::Callbacks::Filter
      attr_reader :options

      class << self
        def for(argument, through:)
          value = RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(argument, through:)
          value.hash_type? ? new(yield(value)) : RuboCop::Callbacksystems::Rails::Callbacks::Filter.new(argument)
        end
      end

      def initialize(options)
        @options = options
        super(RuboCop::AST::HashNode.new(:hash, []))
      end
    end

    class Options < Data.define(:keywords, :through, :origins)
      include RuboCop::Callbacksystems::Rails::Callbacks

      class << self
        def from_hash(value, through:)
          new(RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats(value, through:), through, {})
        end
      end

      def certain_at?(site)
        keywords.elements.none? { uncertain_value?(it, site:) } &&
          %i[ on except_on ].none? { computed_context?(it, site:) }
      end

      def prepended?
        option = keywords.option_for(:prepend)
        callback_option_value_of(option, through: context_of(option))&.true_type?
      end

      def context_of(option)
        origins.fetch(option, through)
      end

      private
        def uncertain_value?(element, site:)
          element.equal?(site) || (element.pair_type? && element.value.equal?(site))
        end

        def computed_context?(name, site:)
          option = keywords.option_for(name)
          if option && context_of(option).equal?(site)
            !callback_option_value_of(option, through: site).recursive_basic_literal?
          end
        end
    end

    class Registration < Data.define(:chain, :inputs, :certain, :macro)
      delegate :options, :filters, to: :inputs
      delegate :prepended?, to: :options

      def conditions
        RuboCop::Callbacksystems::Rails::Callbacks::Conditions.new \
          options.keywords, through: options.through,
          leading: contexts&.predicates || {}, option_contexts: options.origins
      end

      def contexts
        if macro
          RuboCop::Callbacksystems::Rails::Validation::Contexts.new \
            options.keywords, through: options.through, option_contexts: options.origins
        end
      end
    end

    class Forwarding
      def initialize(definition, inputs:)
        @definition = definition
        @inputs = inputs
      end

      def effects
        RuboCop::Callbacksystems::Execution::Immediate.new(definition.body, follow_conditions: true)
          .filter_map { effect_of(it) }
      end

      private
        attr_reader :definition, :inputs

        def effect_of(node)
          if node.type?(:super, :zsuper, :send, :csend)
            call = Call.new(node, definition:, inputs:)
            call if call.registration?
          end
        end

        class Call
          include RuboCop::Callbacksystems::Rails::Callbacks

          def initialize(node, definition:, inputs:)
            @node = node
            @definition = definition
            @bindings = Bindings.new(definition, inputs:, at: node)
            @invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(node)
          end

          def registration?
            super? ? definition.method?(:validate) : registers_validation?
          end

          def super?
            node.type?(:super, :zsuper)
          end

          def chain
            callback_chain_of(invocation, through: node)
          end

          def certain?
            RuboCop::Callbacksystems::Execution::Path.new(node, within: definition.body).certain?
          end

          def inputs
            @inputs ||= if node.zsuper_type?
              bindings.implicit_inputs
            else
              bindings.explicit_inputs(filter_arguments, block: block_filter, option_input: argument_list.keyword_input)
            end
          end

          def arguments
            invocation ? invocation.arguments : node.child_nodes
          end

          private
            attr_reader :node, :definition, :bindings, :invocation

            def registers_validation?
              invocation.method?(SET_CALLBACK) && invocation.could_call_on_self?(SET_CALLBACK, boundary: definition) &&
                chain.first == :validate
            end

            def filter_arguments
              values = argument_list.positional_values
              super? ? values : without_callback_chain(argument_list, contents: values)
            end

            def argument_list
              @argument_list ||= callback_argument_list(self, through: node)
            end

            def block_filter
              if attached_block
                RuboCop::Callbacksystems::Rails::Callbacks::Filter.new(attached_block, attached: true)
              elsif (pass = arguments.find(&:block_pass_type?))
                bindings.block_from(pass)
              elsif super? || arguments.any?(&:forwarded_args_type?)
                bindings.block_filter
              end
            end

            def attached_block
              node.parent if any_block_type?(node.parent) && node.parent.send_node.equal?(node)
            end
        end
    end

    # Binds each invocation separately. A wrapper can drop, reorder or replace its caller's arguments.
    class Bindings
      include RuboCop::Callbacksystems::Rails::Callbacks

      def initialize(definition, inputs:, at:)
        @definition = definition
        @inputs = inputs
        @at = at
        @changes = {}.compare_by_identity
      end

      def implicit_inputs
        forwarded_inputs(positionals.implicit, block: block_filter, keywords: implicit_options)
      end

      def block_filter
        inputs.filters.find(&:block?)
      end

      def explicit_inputs(arguments, block:, option_input:)
        filters = arguments.flat_map { positional_filters_for(it) }
        forwarded_inputs(filters, block:, keywords: options_from(option_input))
      end

      def block_from(pass)
        value = pass.children.first
        if block_parameter && original_block?(value)
          block_filter
        elsif value && !empty_block_pass?(pass)
          RuboCop::Callbacksystems::Rails::Callbacks::Filter.new(pass)
        end
      end

      private
        attr_reader :definition, :inputs, :at, :changes

        delegate :options, to: :inputs, private: true

        def forwarded_inputs(filters, block:, keywords:)
          Inputs.new(filters: [ *filters, block ].compact, options: keywords, at:)
        end

        def positionals
          @positionals ||= Positionals.new \
            parameters, filters: incoming_positionals, at:, changes: method(:changes_for) do |argument|
            PassedOptions.for(argument, through: at) { options_from(it) }
          end
        end

        def parameters
          definition.arguments.children
        end

        def incoming_positionals
          filters = inputs.filters.reject(&:block?)
          accepts_keywords? || options.keywords.elements.empty? ? filters : [ *filters, PassedOptions.new(options) ]
        end

        def accepts_keywords?
          RuboCop::Callbacksystems::Hashes::KeywordOptions.accepted_by?(parameters)
        end

        def options_from(input)
          keywords = RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats(input, through: at)
          entries = keywords.elements.flat_map { option_entries_for(it) }
          options_from_entries(entries)
        end

        def option_entries_for(element)
          if keyword_splat_of_rest?(element)
            keyword_rest_entries
          elsif (forwarded = forwarded_keywords_of(element))
            entries_of(forwarded)
          else
            [ keyword_entry(element) ]
          end
        end

        def keyword_splat_of_rest?(element)
          element.kwsplat_type? && keyword_changes.used_by?(element.children.first)
        end

        def keyword_changes
          changes_for(keyword_rest)
        end

        def changes_for(parameter)
          changes[parameter] ||= ArgumentChanges.new(parameter, at:)
        end

        def keyword_rest
          @keyword_rest ||= parameters.find(&:kwrestarg_type?)
        end

        def keyword_rest_entries
          keyword_changes.keyword_entries(entries_of(unbound_keywords))
        end

        def entries_of(elements)
          elements.map { [ it, options.context_of(it) ] }
        end

        def unbound_keywords
          options.keywords.elements.reject { named_keyword_pair?(it) }
        end

        def named_keyword_pair?(entry)
          entry.pair_type? && named_keywords.any? { it.name == symbol_value_of(entry.key) }
        end

        def named_keywords
          @named_keywords ||= parameters.select { it.type?(:kwarg, :kwoptarg) }
        end

        def forwarded_keywords_of(element)
          case element.type
          when :forwarded_args then options.keywords.elements
          when :forwarded_kwrestarg then unbound_keywords
          end
        end

        def keyword_entry(element)
          parameter = named_keywords.find { changes_for(it).used_by?(element.value) } if element.pair_type?
          if parameter && (binding = implicit_keyword(parameter))
            [ element.updated(nil, [ element.key, binding.first.value ]), binding.last ]
          else
            [ element, at ]
          end
        end

        def implicit_keyword(parameter)
          changes = changes_for(parameter)
          if (value = changes.reassignment_uncertain? ? at : changes.reassigned_value)
            [ RuboCop::Callbacksystems::Hashes::KeywordOptions.pair(parameter.name, value:), at ]
          elsif (original = options.keywords.option_for(parameter.name))
            [ original, options.context_of(original) ]
          elsif parameter.kwoptarg_type? && options.keywords.known?(parameter.name)
            [
              RuboCop::Callbacksystems::Hashes::KeywordOptions.pair(parameter.name, value: parameter.default_value),
              at
            ]
          end
        end

        def options_from_entries(entries)
          contexts = entries.each_with_object({}.compare_by_identity) { |(element, origin), map| map[element] = origin }
          Options.new(RuboCop::Callbacksystems::Hashes::KeywordOptions.new(*entries.map(&:first)), at, contexts)
        end

        def implicit_options
          if !accepts_keywords?
            options_from(nil)
          elsif named_keywords.empty? && keyword_changes.untouched?
            options
          else
            named = named_keywords.filter_map { implicit_keyword(it) }
            options_from_entries(named + keyword_rest_entries)
          end
        end

        def positional_filters_for(argument)
          if keyword_changes.used_by?(argument)
            [ PassedOptions.new(options_from_entries(keyword_rest_entries)) ]
          else
            positionals.filters_for(argument)
          end
        end

        def block_parameter
          @block_parameter ||= parameters.find(&:blockarg_type?)
        end

        def original_block?(value)
          if value
            RuboCop::Callbacksystems::Execution::LocalValue.new(value).reads_parameter?(block_parameter)
          else
            block_parameter.name.nil?
          end
        end

        class Positionals
          def initialize(parameters, filters:, at:, changes:, &filter_factory)
            @parameters = parameters
            @original = filters
            @at = at
            @changes = changes
            @filter_factory = filter_factory
          end

          def implicit
            parameters.any?(&:forward_arg_type?) ? original : slots.flat_map { filters_bound_to(it) }
          end

          def filters_for(argument)
            case argument.type
            when :forwarded_args then original
            when :forwarded_restarg then filters_bound_to(rest_parameter)
            when :splat then splatted_filters(argument.children.first)
            else
              if (parameter = filter_parameter?(argument))
                filters_bound_to(parameter)
              else
                [ as_filter(argument) ]
              end
            end
          end

          def rest_parameter
            @rest_parameter ||= slots.find(&:restarg_type?)
          end

          def filter_parameter?(argument)
            slots.find { !it.mlhs_type? && changes.call(it).used_by?(argument) }
          end

          private
            attr_reader :parameters, :original, :at, :changes, :filter_factory

            def slots
              @slots ||= parameters.select { it.type?(:arg, :optarg, :restarg, :mlhs) }
            end

            def filters_bound_to(parameter)
              bound = bindings.fetch(parameter) { default_for(parameter) }
              if parameter.mlhs_type?
                bound
              else
                changes.call(parameter).positional_filters(bound) do |value|
                  parameter.restarg_type? ? filters_in_array(value) : [ as_filter(value) ]
                end
              end
            end

            def bindings
              @bindings ||= RuboCop::Callbacksystems::Methods::PositionalParameters.new(parameters).bindings_for(original)
            end

            def default_for(parameter)
              parameter.optarg_type? ? [ as_filter(parameter.default_value) ] : []
            end

            def as_filter(argument)
              filter_factory.call(argument)
            end

            def filters_in_array(expression)
              expression.array_type? ? expression.children.flat_map { filters_for(it) } : [ as_filter(expression) ]
            end

            def splatted_filters(operand)
              if changes.call(rest_parameter).used_by?(operand)
                filters_bound_to(rest_parameter)
              else
                filters_in_array(RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(operand, through: at))
              end
            end
        end

        class ArgumentChanges
          include RuboCop::Callbacksystems::Helpers

          def initialize(parameter, at:)
            @parameter = parameter
            @at = at
          end

          def untouched?
            changes.empty? && unchanged_binding?
          end

          def positional_filters(original)
            if positional_uncertain?
              original + [ RuboCop::Callbacksystems::Rails::Callbacks::Filter.new(at) ]
            elsif (expression = positional_value)
              yield expression
            else
              original
            end
          end

          def keyword_entries(original)
            if uncertain?
              original + [ [ at, at ] ]
            else
              entries = value ? resolved_entries : original
              entries + writes
            end
          end

          def uncertain?
            changes.include?(nil) || reassignment_uncertain? || conflicts_with_assignment?
          end

          def reassignment_uncertain?
            reassigned_value.nil? && uses&.possibly_reassigned?
          end

          def reassigned_value
            RuboCop::Callbacksystems::Execution::LocalValue.reassigned_value_of(parameter, at:) if parameter
          end

          def value
            replacement || reassigned_value
          end

          def used_by?(operand)
            uses&.references?(operand) ||
              RuboCop::Callbacksystems::Execution::LocalValue.new(operand).reads_parameter?(parameter)
          end

          private
            attr_reader :parameter, :at

            def changes
              @changes ||= uses ? uses.to_a.map { change_of(it) } : []
            end

            def uses
              @uses ||= RuboCop::Callbacksystems::Execution::ParameterUses.new(parameter, before: at) if parameter
            end

            def change_of(read)
              call = read.parent
              if uses.unconditional?(call) && direct_send?(call, receiver: read)
                if call.method?(:replace) && replaces_with_literal?(call.arguments)
                  call.first_argument
                elsif parameter.kwrestarg_type? && call.method?(:[]=)
                  keyword_write_of(call)
                end
              end
            end

            def direct_send?(call, receiver:)
              call.send_type? && call.receiver.equal?(receiver)
            end

            def replaces_with_literal?(arguments)
              arguments.one? && arguments.first.type?(parameter.restarg_type? ? :array : :hash)
            end

            def keyword_write_of(call)
              key, value = call.arguments
              if call.arguments.size == 2 && key.sym_type?
                RuboCop::AST::PairNode.new(:pair, [ key, value ])
              end
            end

            def unchanged_binding?
              reassigned_value.nil? && !reassignment_uncertain?
            end

            def positional_uncertain?
              parameter.restarg_type? ? uncertain? : reassignment_uncertain?
            end

            def positional_value
              parameter.restarg_type? ? value : reassigned_value
            end

            def conflicts_with_assignment?
              !changes.empty? && !reassigned_value.nil?
            end

            def replacement
              changes.rfind { it.type?(:array, :hash) }
            end

            def resolved_entries
              RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats(value, through: at)
                .elements.map { [ it, at ] }
            end

            def writes
              changes.drop(replacement ? changes.rindex { it.equal?(replacement) } + 1 : 0).map { [ it, at ] }
            end
        end
    end
end

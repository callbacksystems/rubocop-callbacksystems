# A call that visibly invokes a literal proc or lambda, including Ruby's reflective dispatch.
class RuboCop::Callbacksystems::Execution::CallableInvocation
  include RuboCop::Callbacksystems::Helpers

  attr_reader :call
  delegate :receiver, to: :dispatch
  delegate :argument_bindings, to: :dispatch, allow_nil: true
  delegate :body, to: :callable
  delegate :executable?, :defaults, :guaranteed_defaults, to: :inputs
  delegate :arguments_with_defaults, :forwarding_arguments, :positional_rest, to: :inputs

  class << self
    def of(call, bindings: nil)
      if call&.call_type? && RuboCop::Callbacksystems::Methods::ReflectiveCall::REFLECTIVE_INVOCATIONS.include?(call.method_name)
        dispatch = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call, argument_bindings: bindings)
        if dispatch.method?(*RuboCop::Callbacksystems::Methods::ReflectiveCall::METHOD_INVOCATIONS)
          invocation = new(call, dispatch:)
          invocation if invocation.callable
        end
      end
    end

    def return_consumed?(statement, by:)
      by.method?(:lambda) && return_scope_of(statement).equal?(by)
    end

    def return_scope_of(statement)
      statement.each_ancestor.find { it.any_def_type? || lambda_literal?(it) }
    end

    private
      def lambda_literal?(node)
        RuboCop::Callbacksystems::Helpers.deferred_callable_block?(node) && node.method?(:lambda)
      end
  end

  def initialize(call, dispatch:, definition: nil, arguments: nil)
    @call = call
    @dispatch = dispatch
    @definition = definition
    @passed_arguments = arguments
  end

  def first_argument
    arguments.first
  end

  def arguments
    passed_arguments || dispatch.arguments
  end

  def visible?
    argument_callable.present? || RuboCop::Callbacksystems::Execution::LocalCallable.new(callable).visible_at?(call)
  end

  def callable
    @callable ||= definition || literal_callable_of(ungrouped(dispatch.resolved_receiver)) || argument_callable
  end

  def parameters
    @parameters ||= callable.type?(:block, :def, :defs) ? callable.arguments.children : callable.argument_list
  end

  def expressions
    [ *defaults, body ].compact if executable?
  end

  def bindings_over(outer)
    Bindings.new(self, outer:)
  end

  def argument_value_of(read)
    ParameterRead.new(read).value_in(self) if read&.lvar_type?
  end

  def value_of(parameter)
    if ParameterWrites.new(parameter.name).absent_from?(defaults)
      inputs.value_of(parameter)
    end
  end

  def consumes_exit?(statement)
    statement.type?(*RuboCop::Callbacksystems::Execution::Returns::BLOCK_EXITS) || consumes_return?(statement)
  end

  def consumes_return?(statement)
    self.class.return_consumed?(statement, by: callable)
  end

  def strict_arguments?
    callable.any_def_type? || lambda?
  end

  def lambda?
    callable.method?(:lambda)
  end

  private
    attr_reader :dispatch, :definition, :passed_arguments

    def argument_callable
      @argument_callable ||= if argument_bindings.respond_to?(:callable_receiver_at)
        argument_bindings.callable_receiver_at(call, receiver: dispatch.receiver)
      end
    end

    def ungrouped(value)
      if value&.type?(:begin, :kwbegin) && value.children.one?
        ungrouped(value.children.first)
      else
        value
      end
    end

    def inputs
      @inputs ||= Inputs.new(self)
    end

    class Bindings
      def initialize(invocation, outer:)
        @invocation = invocation
        @outer = outer
      end

      def cache_key
        @cache_key ||= [ outer&.cache_key, invocation.callable.object_id, invocation.arguments.map(&:object_id) ]
      end

      def value_of(node, through: nil)
        local = RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(node, through:)
        if local&.lvar_type?
          bound_value_of(ArgumentRead.new(local, through: through || node))
        else
          local
        end
      end

      def literal_arguments
        values = invocation.parameters.reject { it.type?(:blockarg, :kwnilarg) }.map do |parameter|
          if RuboCop::Callbacksystems::Helpers.parameter_node?(parameter) && (argument = invocation.value_of(parameter))
            value = evaluated_argument(argument)
            value if value.basic_literal? && value.immutable_literal?
          end
        end
        values if values.all?
      end

      def invocation_at(node)
        if callable.equal?(node.each_ancestor(:any_def).first)
          invocation
        elsif outer.respond_to?(:invocation_at)
          outer.invocation_at(node)
        end
      end

      def callable_receiver_at(call, receiver:)
        if receiver&.lvar_type?
          read = ArgumentRead.new(receiver, through: call)
          if (argument = invocation.argument_value_of(read.origin))
            RuboCop::Callbacksystems::Helpers.literal_callable_of(stable_argument_value(argument, read:))
          elsif outer.respond_to?(:callable_receiver_at)
            outer.callable_receiver_at(call, receiver:)
          end
        end
      end

      private
        attr_reader :invocation, :outer
        delegate :callable, to: :invocation, private: true

        def bound_value_of(read)
          if (argument = invocation.argument_value_of(read.origin))
            stable_argument_value(argument, read:)
          else
            outer&.value_of(read.reference, through: read.through) || read.reference
          end
        end

        def stable_argument_value(argument, read:)
          value = evaluated_argument(argument)
          if mutable_argument?(value) && !read.unmodified_in?(callable)
            read.reference
          else
            value
          end
        end

        def evaluated_argument(argument)
          if invocation.defaults.any? { it.equal?(argument) }
            value_of(argument)
          else
            RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable \
              argument, bindings: invocation.argument_bindings || outer
          end
        end

        def mutable_argument?(value)
          value.type?(:str, :array, :hash) || RuboCop::Callbacksystems::Helpers.deferred_callable_block?(value)
        end

        class ArgumentRead
          attr_reader :reference, :through

          def initialize(reference, through:)
            @reference = reference
            @through = through
          end

          def unmodified_in?(callable)
            RuboCop::Callbacksystems::Execution::LocalValue.original_read_of(reference, through:).equal?(origin) &&
              RuboCop::Callbacksystems::Execution::LocalValue.new(origin, within: callable)
                .unobserved_since?(callable, from: callable.source_range.begin_pos, through:)
          end

          def origin
            @origin ||= RuboCop::Callbacksystems::Execution::LocalValue.original_read_of(reference)
          end
        end
    end

    class ParameterRead
      include RuboCop::Callbacksystems::Helpers

      def initialize(read)
        @read = read
      end

      def value_in(invocation)
        if scope.equal?(invocation.callable) && unassigned?(scope)
          invocation.value_of(parameter_of(scope))
        end
      end

      private
        attr_reader :read

        def scope
          block || read.each_ancestor.find { lexical_definition?(it) }
        end

        def block
          @block ||= read.each_ancestor.take_while { !lexical_definition?(it) }.find do |ancestor|
            any_block_type?(ancestor) && parameter_of(ancestor)
          end
        end

        def parameter_of(scope)
          arguments = scope.any_def_type? ? scope.arguments.children : scope.argument_list
          arguments.find { it.respond_to?(:name) && it.name == read.name }
        end

        def unassigned?(scope)
          parameter_of(scope) && ParameterWrites.new(read.name).absent_from?([ scope.body ], before: read)
        end
    end

    class ParameterWrites
      include RuboCop::Callbacksystems::Helpers

      def initialize(name)
        @name = name
      end

      def absent_from?(expressions, before: nil)
        expressions.none? do |expression|
          local_writes_in(expression, name:).any? do |assignment|
            !necessarily_later?(assignment, read: before, within: expression)
          end
        end
      end

      private
        attr_reader :name

        def necessarily_later?(assignment, read:, within:)
          if read && within.type?(:begin, :kwbegin)
            path = read.each_ancestor.take_while { !it.equal?(within) }
            if path.none? { repeated_execution_scope?(it) || lexical_definition?(it) }
              later_statements = within.children.drop_while { !it.equal?(path.last || read) }.drop(1)
              later_statements.any? { it.equal?(assignment) || it.source_range.contains?(assignment.source_range) }
            end
          end
        end
    end

    # A Ruby call evaluates its selected defaults after arguments and before entering the callable body.
    class Inputs
      POSITIONAL_PARAMETERS = %i[ arg mlhs optarg restarg ]
      REQUIRED_POSITIONALS = %i[ arg mlhs ]
      KEYWORD_PARAMETERS = %i[ kwarg kwoptarg ]
      FORWARDED_ARGUMENTS = %i[ splat forwarded_args forwarded_restarg forwarded_kwrestarg ]

      def initialize(invocation)
        @invocation = invocation
      end

      def executable?
        positional_arity_possible? && keywords_possible?
      end

      def arguments_with_defaults
        if defaults_known? && positional_modes_known?(positionals)
          [ *positionals_with_defaults, keywords_with_defaults ].compact
        end
      end

      def forwarding_arguments
        normalized_arguments if positional_modes_known?(positionals)
      end

      def guaranteed_defaults
        defaults.select do |default|
          parameter = default.parent
          parameter.optarg_type? ? !positional_count.nil? : keywords.known?(parameter.name)
        end
      end

      def defaults
        @defaults ||= RuboCop::Callbacksystems::Methods::ParameterDefaults.new(parameters)
          .evaluated_by(positional_count:, keywords:)
      end

      def positional_rest
        if (rest = positional_parameters.find(&:restarg_type?)) && positional_count
          positional_bindings.fetch(rest, [])
        end
      end

      def value_of(parameter)
        case parameter.type
        when :arg, :optarg then positional_value_of(parameter)
        when :restarg then positional_rest_value
        when :kwarg, :kwoptarg then keyword_value_of(parameter)
        when :kwrestarg then keyword_rest_value
        end
      end

      private
        attr_reader :invocation
        delegate :callable, :call, :parameters, :strict_arguments?, to: :invocation, private: true

        def positional_arity_possible?
          count = positional_count
          if strict_arguments? && count
            required = positional_parameters.count { it.type?(*REQUIRED_POSITIONALS) }
            count >= required && (positionals_with_rest? || count <= positional_parameters.size)
          else
            true
          end
        end

        def positional_count
          positionals.size if positional_modes_known?(positionals) && fixed_positional_count?
        end

        def positional_modes_known?(values)
          values.none? { RuboCop::Callbacksystems::Hashes::KeywordOptions.bare_hash?(it) }
        end

        def positionals
          @positionals ||= begin
            inputs = normalized_arguments.reject { it.equal?(keyword_argument) }
            if auto_destructures?(inputs) && (array = destructurable_array_of(inputs.first))
              RuboCop::Callbacksystems::Execution::PositionalSplats.new(
                array.children, through: call, bindings: invocation.argument_bindings
              ).expanded
            else
              inputs
            end
          end
        end

        def normalized_arguments
          @normalized_arguments ||= arguments.map { it.equal?(keyword_argument) ? it : positional_input(it) }
        end

        def arguments
          @arguments ||= passed_inputs.reject do |argument|
            RuboCop::Callbacksystems::Hashes::KeywordOptions.empty_keyword_rest?(argument, through: call,
              bindings: invocation.argument_bindings)
          end
        end

        def passed_inputs
          @passed_inputs ||= invocation.arguments.reject(&:block_pass_type?)
        end

        def keyword_argument
          argument = arguments.last
          argument if RuboCop::Callbacksystems::Hashes::KeywordOptions.argument_hash?(argument, parameters:)
        end

        def positional_input(argument)
          options = RuboCop::Callbacksystems::Hashes::KeywordOptions
          if options.bare_hash?(argument) && definite_positional_hash?(argument)
            options.positional_value(argument)
          else
            argument
          end
        end

        def definite_positional_hash?(argument)
          !legacy_keyword_rest? && RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats(
            argument, through: call, bindings: invocation.argument_bindings
          ).elements.any?(&:pair_type?)
        end

        def legacy_keyword_rest?
          positional_parameters.any?(&:restarg_type?) &&
            RuboCop::Callbacksystems::Methods::LegacyKeywordForwarding.new(callable, at: call).possible?
        end

        def positional_parameters
          @positional_parameters ||= parameters.select { it.type?(*POSITIONAL_PARAMETERS) }
        end

        def auto_destructures?(arguments)
          if arguments.one? && !strict_arguments?
            positional_signature.destructures_single_block_input? &&
              !RuboCop::Callbacksystems::Hashes::KeywordOptions.argument_hash?(passed_inputs.last, parameters:)
          end
        end

        def positional_signature
          @positional_signature ||= RuboCop::Callbacksystems::Methods::PositionalParameters.new(parameters)
        end

        def destructurable_array_of(argument)
          value = RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable \
            argument, through: call, bindings: invocation.argument_bindings
          value if value.array_type?
        end

        def fixed_positional_count?
          positionals.none? { it.type?(*FORWARDED_ARGUMENTS) } && !opaque_destructuring?
        end

        def opaque_destructuring?
          if auto_destructures?(arguments.reject { it.equal?(keyword_argument) })
            !destructurable_array_of(arguments.first) && !arguments.first.recursive_basic_literal?
          end
        end

        def positionals_with_rest?
          parameters.any? { it.type?(:restarg, :forward_arg) }
        end

        def keywords_possible?
          required_keywords_present? && accepted_keyword_names?
        end

        def required_keywords_present?
          parameters.select(&:kwarg_type?).none? do |parameter|
            keywords.known?(parameter.name) && keywords.explicit_options_for(parameter.name).empty?
          end
        end

        def keywords
          @keywords ||= RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats \
            keyword_argument || arguments.find(&:forwarded_args_type?), through: call,
            bindings: invocation.argument_bindings
        end

        def accepted_keyword_names?
          parameters.any? { it.type?(:kwrestarg, :forward_arg) } ||
            known_keyword_names.all? { keyword_names.include?(it) }
        end

        def known_keyword_names
          keywords.elements.filter_map do |element|
            element.key.value if element.pair_type? && element.key.type?(:sym, :str)
          end
        end

        def keyword_names
          parameters.select { it.type?(*KEYWORD_PARAMETERS) }.map(&:name)
        end

        def defaults_known?
          defaults == guaranteed_defaults && defaults.all?(&:recursive_basic_literal?)
        end

        def positionals_with_defaults
          omitted = defaults.select { it.parent.optarg_type? }.index_by(&:parent)
          if omitted.any?
            positional_parameters.flat_map do |parameter|
              positional_bindings.fetch(parameter) { [ omitted[parameter] ].compact }
            end
          else
            positionals
          end
        end

        def positional_bindings
          @positional_bindings ||= positional_signature.bindings_for(positionals)
        end

        def keywords_with_defaults
          omitted = defaults.select { it.parent.kwoptarg_type? }.map do |value|
            RuboCop::Callbacksystems::Hashes::KeywordOptions.pair(value.parent.name, value:)
          end
          RuboCop::Callbacksystems::Hashes::KeywordOptions.new(*keywords.elements, *omitted).argument
        end

        def positional_value_of(parameter)
          positional_bindings[parameter]&.first || parameter.default_value if positional_count
        end

        def positional_rest_value
          if (values = positional_rest)
            RuboCop::AST::ArrayNode.new(:array, values)
          end
        end

        def keyword_value_of(parameter)
          keywords.option_for(parameter.name)&.value || parameter.default_value if keywords.known?(parameter.name)
        end

        def keyword_rest_value
          elements = keywords.effective_elements.reject do |element|
            element.pair_type? && element.key.sym_type? && keyword_names.include?(element.key.value)
          end
          RuboCop::AST::HashNode.new(:hash, elements)
        end
    end
end

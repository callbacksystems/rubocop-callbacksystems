# Expands Ruby's anonymous argument forwarding using the invocation of its enclosing method.
class RuboCop::Callbacksystems::Execution::ForwardedArguments
  def initialize(invocation, through:, bindings:)
    @invocation = invocation
    @through = through
    @bindings = bindings
  end

  def expand(arguments)
    parts = arguments.flat_map { parts_of(it) }
    parts if parts.none?(&:nil?)
  end

  private
    attr_reader :invocation, :through, :bindings
    delegate :parameters, to: :invocation, private: true

    def parts_of(argument)
      case argument.type
      when :forwarded_args then all_arguments if invocation
      when :forwarded_restarg then invocation&.positional_rest
      when :hash then keyword_parts_of(argument)
      else [ argument ]
      end
    end

    def all_arguments
      first_forwarded = parameters.index(&:forward_arg_type?)
      if first_forwarded && invocation.defaults == invocation.guaranteed_defaults
        known_positional_tail(first_forwarded - omitted_positionals)
      end
    end

    def known_positional_tail(prefix_count)
      arguments = invocation.arguments.reject(&:block_pass_type?)
      prefix = arguments.take(prefix_count)
      if prefix.none? { it.type?(:splat, :forwarded_args, :forwarded_restarg) }
        arguments.drop(prefix_count)
      end
    end

    def omitted_positionals
      invocation.defaults.count { it.parent.optarg_type? }
    end

    def keyword_parts_of(argument)
      if argument.children.any?(&:forwarded_kwrestarg_type?)
        [ forwarding_keyword_rest_in(argument) ].compact if invocation
      else
        [ argument ]
      end
    end

    def forwarding_keyword_rest_in(argument)
      rest = invocation.value_of(parameters.find(&:kwrestarg_type?))
      entries = argument.children.flat_map { it.forwarded_kwrestarg_type? ? rest.children : [ it ] }
      options = RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats(*entries, through:, bindings:)
      argument.braces? ? argument.updated(nil, options.effective_elements) : options.argument(preserve_empty: true)
    end
end

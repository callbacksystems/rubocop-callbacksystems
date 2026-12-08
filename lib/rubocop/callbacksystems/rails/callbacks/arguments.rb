# The arguments Rails sees after Ruby expands a callback call's positional splats.
class RuboCop::Callbacksystems::Rails::Callbacks::Arguments
  include RuboCop::Callbacksystems::Rails::Callbacks

  def initialize(invocation, through: nil)
    @invocation = invocation
    @through = through
  end

  def filter_values
    values.reject { it.equal?(last_positional) && option_value.hash_type? }
  end

  def values
    @values ||= expanded_values_of(arguments).reject { it.block_pass_type? && empty_block_pass?(it) }
  end

  def option_entries
    resolved_entries(option_input)
  end

  def option_input
    if invocation.method?(OPTIONS_METHOD)
      value_at(0)
    else
      option_value unless non_option_argument?
    end
  end

  def value_at(index)
    value_of(values[index])
  end

  def keyword_options
    RuboCop::Callbacksystems::Hashes::KeywordOptions.new(*resolved_entries(keyword_input))
  end

  def keyword_input
    value = last_positional
    value if RuboCop::Callbacksystems::Hashes::KeywordOptions.bare_hash?(value) || forwarded_keywords?(value)
  end

  def positional_values
    values.reject { it.block_pass_type? || keyword_only?(it) }
  end

  private
    attr_reader :invocation, :through

    def expanded_values_of(nodes)
      RuboCop::Callbacksystems::Execution::PositionalSplats.new(nodes, through:, bindings:).expanded
    end

    def bindings
      invocation.argument_bindings if invocation.respond_to?(:argument_bindings)
    end

    def arguments
      invocation.arguments.reject do |argument|
        RuboCop::Callbacksystems::Hashes::KeywordOptions.empty_keyword_rest?(argument, through:, bindings:)
      end
    end

    def last_positional
      values.rfind { !it.block_pass_type? }
    end

    def option_value
      @option_value ||= value_of(last_positional)
    end

    def value_of(argument)
      RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(argument, through:, bindings:)
    end

    def resolved_entries(input)
      options = RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats(input, through:, bindings:)
      bindings ? options.elements.map { resolved_entry(it) } : options.elements
    end

    def resolved_entry(entry)
      if entry.pair_type?
        entry.updated(nil, [ value_of(entry.key), option_argument_value(entry.value) ])
      else
        entry
      end
    end

    def option_argument_value(argument)
      value = value_of(argument)
      if value.array_type?
        value.updated(nil, expanded_values_of(value.children).map { value_of(it) })
      else
        value
      end
    end

    def non_option_argument?
      value = option_value
      value.nil? || value.array_type? || (value.literal? && !value.hash_type?) || literal_callable_of(value)
    end

    def forwarded_keywords?(value)
      value&.type?(:forwarded_args, :forwarded_kwrestarg)
    end

    def keyword_only?(value)
      value.equal?(keyword_input) && !value.forwarded_args_type?
    end
end

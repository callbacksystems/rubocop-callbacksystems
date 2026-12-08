# Expands positional splats backed by known arrays, symbols, and nil without guessing at dynamic coercions.
class RuboCop::Callbacksystems::Execution::PositionalSplats
  def initialize(values, through: nil, bindings: nil)
    @values = values
    @through = through
    @bindings = bindings
  end

  def resolved
    expanded.map do |argument|
      value = resolve(argument)
      argument.equal?(value) ? argument : RuboCop::Callbacksystems::Hashes::KeywordOptions.positional_value(value)
    end
  end

  def expanded
    expand(values)
  end

  private
    attr_reader :values, :through, :bindings

    def expand(nodes)
      nodes.flat_map { it.splat_type? ? expansion_of(it) : [ it ] }
    end

    def expansion_of(splat)
      value = resolve(splat.children.first)
      case value.type
      when :array then expand(value.children)
      when :sym then [ value ]
      when :nil then []
      else [ splat ]
      end
    end

    def resolve(node)
      RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(node, through:, bindings:)
    end
end

# Ruby inspects a method used with defined?, but may execute its receiver to do so.
class RuboCop::Callbacksystems::Execution::DefinedQuery
  def initialize(operand)
    @operand = operand
  end

  def inputs
    case operand.type
    when :send, :csend
      inputs_of(operand.arguments) + [ operand.receiver ].compact
    when :const
      [ operand.namespace ].compact
    when :begin, :kwbegin
      operand.children.one? ? inputs_of(operand.child_nodes) : []
    when :array, :hash, :pair, :splat, :kwsplat
      inputs_of(operand.child_nodes)
    else
      []
    end
  end

  private
    attr_reader :operand

    def inputs_of(nodes)
      nodes.flat_map { self.class.new(it).inputs }
    end
end

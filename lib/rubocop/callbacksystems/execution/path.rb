# Whether a subtree reaches a particular expression on every path through its visible control flow.
class RuboCop::Callbacksystems::Execution::Path
  def initialize(node, within:)
    @node = node
    @within = within
  end

  def certain?
    Enumerator.produce(node, &:parent).take_while { it && !it.equal?(within) }.all? do |child|
      entered?(child) && uninterrupted_before?(child)
    end
  end

  private
    attr_reader :node, :within

    def entered?(child)
      parent = child.parent
      if parent.type?(:begin, :kwbegin, :return, :lvasgn, :ivasgn, :cvasgn, :gvasgn)
        true
      elsif (branches = RuboCop::Callbacksystems::Execution::ConditionalBranches.of(parent))
        branch_entered?(child, branches:)
      end
    end

    def branch_entered?(child, branches:)
      if child.equal?(branches.condition)
        true
      elsif branches.known?
        branches.to_a.any? { it.equal?(child) }
      end
    end

    def uninterrupted_before?(child)
      RuboCop::Callbacksystems::Execution::PrecedingExpressions.new(child).to_a.none? do |expression|
        RuboCop::Callbacksystems::Execution::Returns.possible?(expression)
      end
    end
end

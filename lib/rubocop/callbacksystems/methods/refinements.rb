# Finds activations in the lexical scopes and statements that precede an explicit call.
class RuboCop::Callbacksystems::Methods::Refinements
  include RuboCop::Callbacksystems::Helpers

  def initialize(node)
    @node = node
  end

  def possibly_active?
    [ node, *node.each_ancestor ].any? do |scope|
      RuboCop::Callbacksystems::Execution::PrecedingExpressions.new(scope).to_a.any? { activates_refinements?(it) }
    end
  end

  private
    attr_reader :node

    def activates_refinements?(statement)
      RuboCop::Callbacksystems::Execution::Immediate.new(statement).sends.any? do |call|
        RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
          .could_call_on_self?(:using, boundary: statement.parent)
      end
    end
end

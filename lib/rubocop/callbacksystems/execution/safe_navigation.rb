# The receiver is evaluated before a safely navigated call or operator assignment can proceed.
class RuboCop::Callbacksystems::Execution::SafeNavigation
  delegate :receiver, to: :target

  class << self
    def of(node, bindings: nil)
      if node.csend_type?
        new(node, target: node, bindings:)
      elsif node.type?(:op_asgn, :and_asgn, :or_asgn) && node.children.first.csend_type?
        new(node, target: node.children.first, bindings:)
      end
    end
  end

  def initialize(node, target:, bindings: nil)
    @node = node
    @target = target
    @bindings = bindings
  end

  def skipped?
    value.nil_type?
  end

  def guaranteed_inputs
    if definitely_called?
      node.type?(:and_asgn, :or_asgn) ? [ target ] : node.child_nodes
    else
      [ receiver ]
    end
  end

  private
    attr_reader :node, :target, :bindings

    def value
      @value ||= RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(receiver, bindings:)
    end

    def definitely_called?
      value.recursive_basic_literal? && !skipped?
    end
end

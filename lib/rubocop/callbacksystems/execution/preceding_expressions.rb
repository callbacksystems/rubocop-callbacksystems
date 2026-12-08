# Expressions in a surrounding statement that Ruby can execute before reaching a child.
class RuboCop::Callbacksystems::Execution::PrecedingExpressions
  include RuboCop::Callbacksystems::Helpers

  Entry = Data.define(:expression, :optional?)

  def initialize(node)
    @node = node
  end

  def last_matching(&match)
    if (expression = to_a.rfind(&match))
      Entry.new(expression, optional_match?(expression))
    end
  end

  def to_a
    if any_block_type?(parent)
      block_expressions
    elsif parent&.type?(:class, :sclass, :defs)
      immediate_inputs_of(parent).reject { it.equal?(node) }
    elsif parent&.type?(:when, :in_pattern, :resbody, :ensure, :send, :csend, :array, :hash, :pair)
      preceding_children
    else
      controlling_expressions
    end
  end

  private
    attr_reader :node

    delegate :parent, to: :node, private: true

    def block_expressions
      node.equal?(parent.body) ? [ *preceding_children, node ] : preceding_children
    end

    def preceding_children
      parent.each_child_node.take_while { !it.equal?(node) }
    end

    def controlling_expressions
      case parent&.type
      when :if, :and, :or then [ parent.children.first ].reject { it.equal?(node) }
      when :while, :until, :while_post, :until_post then parent.each_child_node.to_a
      when :for then for_inputs
      when :case, :case_match then preceding_headers
      when :rescue then preceding_rescue_expressions
      else statements_before(node)
      end
    end

    def for_inputs
      assignment, collection, body = parent.children
      if node.equal?(body)
        [ collection, assignment, body ]
      else
        [ collection ].reject { it.equal?(node) }
      end
    end

    def preceding_headers
      preceding_children.flat_map do |child|
        child.type?(:when, :in_pattern, :resbody) ? child.children[0...-1].compact : [ child ]
      end
    end

    def preceding_rescue_expressions
      if node.equal?(parent.children.last)
        [ parent.children.first ].compact
      else
        preceding_headers
      end
    end

    def optional_match?(expression)
      parent.when_type? && node.equal?(parent.body) && !expression.equal?(parent.conditions.first)
    end
end

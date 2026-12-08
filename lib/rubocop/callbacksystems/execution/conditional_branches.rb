# Reads the possible results of a conditional without evaluating Ruby code.
class RuboCop::Callbacksystems::Execution::ConditionalBranches
  attr_reader :condition

  class << self
    def of(node, bindings: nil, conditions: nil)
      case node.type
      when :if
        new(node.condition, truthy: node.children.second, falsey: node.children.third, bindings:, conditions:)
      when :and then new(node.lhs, truthy: node.rhs, falsey: nil, bindings:, conditions:)
      when :or then new(node.lhs, truthy: nil, falsey: node.rhs, bindings:, conditions:)
      when :case
        if node.condition
          branches = RuboCop::Callbacksystems::Execution::CaseBranches.new(node, bindings:)
          branches if branches.known?
        end
      end
    end
  end

  def initialize(condition, truthy:, falsey:, bindings: nil, conditions: nil)
    @condition = condition
    @truthy = truthy
    @falsey = falsey
    @bindings = bindings
    @conditions = conditions
  end

  def to_a
    case truthiness
    when true then [ truthy ]
    when false then [ falsey ]
    else [ truthy, falsey ]
    end
  end

  def known?
    !truthiness.nil?
  end

  def truthiness_of_branch(node)
    if truthy.equal?(node)
      true
    elsif falsey.equal?(node)
      false
    end
  end

  private
    attr_reader :truthy, :falsey, :bindings, :conditions

    def truthiness
      if value.recursive_basic_literal?
        !value.falsey_literal?
      else
        conditions&.truthiness_of(condition)
      end
    end

    def value
      @value ||= comparison_value || resolved(condition)
    end

    def comparison_value
      if comparison?
        equality = RuboCop::Callbacksystems::Execution::LiteralEquality.new(condition)
        matches = equality.matches?(resolved(condition.receiver), right: resolved(condition.first_argument))
        RuboCop::AST::Node.new((matches == condition.method?(:==)).to_s.to_sym) unless matches.nil?
      end
    end

    def comparison?
      condition.send_type? && condition.receiver &&
        %i[ == != ].include?(condition.method_name) && condition.arguments.one?
    end

    def resolved(expression)
      RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(expression, bindings:)
    end
end

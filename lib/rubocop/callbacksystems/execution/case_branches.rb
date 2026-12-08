# Possible case results after matching Ruby's scalar literals without invoking a custom matcher.
class RuboCop::Callbacksystems::Execution::CaseBranches
  delegate :condition, to: :expression
  delegate :values, :known?, to: :evaluation

  alias to_a values

  def initialize(expression, bindings: nil)
    @expression = expression
    @bindings = bindings
  end

  def excludes?(statement)
    expression.branches.compact.any? do |branch|
      values.none? { it.equal?(branch) } && includes_statement?(branch, statement:)
    end
  end

  private
    attr_reader :expression, :bindings

    def evaluation
      @evaluation ||= Evaluation.new.tap do |result|
        expression.when_branches.find do |branch|
          result.consider(branch, matches: branch.conditions.map { condition_matches?(it) })
        end
        result.finish(else_branch: expression.else_branch)
      end
    end

    def condition_matches?(test)
      value = resolve(test)
      if condition
        equality.matches?(value, right: subject)
      elsif value.recursive_basic_literal?
        !value.falsey_literal?
      end
    end

    def resolve(value)
      RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(value, bindings:)
    end

    def equality
      @equality ||= RuboCop::Callbacksystems::Execution::LiteralEquality.new(expression)
    end

    def subject
      @subject ||= resolve(condition)
    end

    def includes_statement?(branch, statement:)
      branch.equal?(statement) || branch.source_range.contains?(statement.source_range)
    end

    class Evaluation
      attr_reader :values

      def initialize
        @known = true
        @values = []
      end

      def consider(branch, matches:)
        unknown = matches.include?(nil)
        matches.include?(true).tap do |matched|
          @known &&= !unknown
          if matched
            @matched = branch
          elsif unknown
            values << branch.body
          end
        end
      end

      def finish(else_branch:)
        values << (matched ? matched.body : else_branch)
      end

      def known?
        known
      end

      private
        attr_reader :known, :matched
    end
end

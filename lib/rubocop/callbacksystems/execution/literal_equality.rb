# Compares scalar literals only when a refinement cannot change the comparison.
class RuboCop::Callbacksystems::Execution::LiteralEquality
  COMPARABLE_LITERALS = %i[ sym str true false nil int ]

  def initialize(expression)
    @expression = expression
  end

  def matches?(left, right:)
    left == right if comparable?(left, right:) && !refinements_possible?
  end

  private
    attr_reader :expression

    def comparable?(left, right:)
      left.type?(*COMPARABLE_LITERALS) && right.type?(*COMPARABLE_LITERALS)
    end

    def refinements_possible?
      return @refinements_possible if defined?(@refinements_possible)

      @refinements_possible = RuboCop::Callbacksystems::Methods::Refinements.new(expression).possibly_active?
    end
end

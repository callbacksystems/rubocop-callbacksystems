# Statements written together with nothing between them, rewritten into the order given when every one has a place in
# it. The block names each statement the way the order does. A statement supplies its AST node, range and source.
class RuboCop::Callbacksystems::ClassStructure::StatementRun
  include RuboCop::Callbacksystems::Helpers

  def initialize(statements, order:, &name_of)
    @statements = statements
    @order = order
    @name_of = name_of
  end

  def rewrite(corrector)
    corrector.replace(range, ordered_source) if reorderable?
  end

  def reorderable?
    ordered != statements && preserves_result? && uninterrupted_statements?(statements) &&
      statements.none?(&:contains_tooling_comment?)
  end

  def correction(permit:)
    method(:rewrite) if reorderable? && permit.claim
  end

  private
    attr_reader :statements, :order, :name_of

    def ordered
      @ordered ||= placed? ? statements.sort_by { positions.fetch(name_of.call(it)) } : statements
    end

    def placed?
      statements.all? { positions.key?(name_of.call(it)) }
    end

    def positions
      @positions ||= order.each_with_index.reverse_each.to_h
    end

    def preserves_result?
      RuboCop::Callbacksystems::Execution::DiscardedExpression.result_preserved? \
        statements.last.node, replacement: ordered.last.node
    end

    def range
      span_of(statements.map(&:range))
    end

    def ordered_source
      ordered.map(&:source).join("\n\n")
    end
end

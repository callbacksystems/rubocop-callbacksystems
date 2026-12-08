# Identifies lazy transformation blocks in a result whose caller discards the value.
class RuboCop::Callbacksystems::Execution::LazyEnumerators
  include RuboCop::Callbacksystems::Helpers

  TRANSFORMATIONS = %i[ collect collect_concat filter filter_map flat_map grep grep_v map reject select take_while ]

  def initialize(body)
    @body = body
  end

  def unconsumed_blocks
    pipeline = Enumerator.produce(final_value, &:receiver).take_while { transformation?(it) }
    lazy_array?(pipeline.last&.receiver) ? pipeline : []
  end

  private
    attr_reader :body

    def final_value
      statement = statements_in(body).last
      statement&.type?(:lvasgn, :ivasgn) ? statement.expression : statement
    end

    def transformation?(node)
      any_block_type?(node) && TRANSFORMATIONS.include?(node.method_name)
    end

    def lazy_array?(node)
      node&.call_type? && node.method?(:lazy) && node.receiver&.array_type?
    end
end

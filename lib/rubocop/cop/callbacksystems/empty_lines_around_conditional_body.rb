# Keep the opening and closing keywords next to the contents of each conditional branch.
#
# @example
#   # bad
#   if ready?
#
#     prepare
#
#   else
#
#     wait
#   end
#
#   # good
#   if ready?
#     prepare
#   else
#     wait
#   end
class RuboCop::Cop::Callbacksystems::EmptyLinesAroundConditionalBody < RuboCop::Cop::Callbacksystems::Base
  extend RuboCop::Cop::AutoCorrector

  def on_new_investigation
    super
    @heredocs = nil
  end

  def on_if(node)
    report_each Conditional.new(node, processed_source, heredocs:) if node.loc?(:end)
  end

  private
    def heredocs
      @heredocs ||= RuboCop::Callbacksystems::Source::Heredocs.new(processed_source.ast)
    end

    class Conditional
      include RuboCop::Callbacksystems::Helpers

      def initialize(node, source, heredocs:)
        @node = node
        @source = source
        @heredocs = heredocs
      end

      def each_offense
        branches.each do |branch|
          branch.each_offense { yield it }
        end
      end

      private
        attr_reader :node, :source, :heredocs

        def branches
          primary_branches.tap do |items|
            items << alternative_after(items.last) if clauses.last.else?
          end
        end

        def primary_branches
          opening_floor = node.first_line
          clauses.map do |clause|
            branch_of(clause, opening_floor:).tap { opening_floor = it.last_content_line }
          end
        end

        def clauses
          @clauses ||= Enumerator.produce(node) { it.else_branch if it.elsif_conditional? }.take_while(&:itself)
        end

        def branch_of(clause, opening_floor:)
          opening = [ opening_floor, condition_end(clause) ].max
          Branch.new(clause.if_branch, source:, opening:, closing: (clause.loc.else || node.loc.end).first_line)
        end

        def condition_end(clause)
          lines = [ clause.condition.last_line, clause.loc.begin&.last_line ].compact
          [ range_through_heredocs(clause.condition).last_line, *lines.map { heredocs.closing_line_from(it) } ].max
        end

        def alternative_after(branch)
          opening = [ branch.last_content_line, heredocs.closing_line_from(clauses.last.loc.else.last_line) ].max
          Branch.new(clauses.last.else_branch, source:, opening:, closing: node.loc.end.first_line)
        end
    end

    class Branch
      include RuboCop::Callbacksystems::Helpers

      MESSAGE = "Remove blank lines at the edge of this conditional branch."

      def initialize(body, source:, opening:, closing:)
        @body = body
        @source = source
        @opening = opening
        @closing = closing
      end

      def each_offense
        if body
          [ leading_lines, trailing_lines ].reject(&:empty?).each do |lines|
            yield offense_for(lines)
          end
        end
      end

      def last_content_line
        @last_content_line ||= body ? [ opening, range_through_heredocs(body).last_line ].max : opening
      end

      private
        attr_reader :body, :source, :opening, :closing

        def leading_lines
          ((opening + 1)...body.first_line).take_while { blank_line?(source.buffer, it) }
        end

        def trailing_lines
          ((last_content_line + 1)...closing).reverse_each.take_while { blank_line?(source.buffer, it) }.reverse
        end

        def offense_for(lines)
          range = source.buffer.line_range(lines.first).join(source.buffer.line_range(lines.last))
          RuboCop::Callbacksystems::Offense.new \
            range, MESSAGE, correcting: !continuation_on?(lines.first - 1) do |corrector|
            corrector.remove(line_removal_range_of(range))
          end
        end

        def continuation_on?(line)
          source.buffer.source_line(line).end_with?("\\") &&
            !RuboCop::Callbacksystems::Source::Comments.for(source).any_on_lines?(line..line)
        end
    end
end

# Physical line boundaries for heredocs whose bodies can lie outside their AST expression ranges.
class RuboCop::Callbacksystems::Source::Heredocs
  include RuboCop::Callbacksystems::Helpers

  def initialize(root)
    @closing_by_opening = heredoc_nodes_in(root).group_by(&:first_line)
      .transform_values { |nodes| nodes.map { it.loc.heredoc_end.last_line }.max }
  end

  def closing_line_from(line)
    closing_by_opening.fetch(line, line)
  end

  private
    attr_reader :closing_by_opening
end

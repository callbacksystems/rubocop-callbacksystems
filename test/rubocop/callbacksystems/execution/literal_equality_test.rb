require "test_helper"

class RuboCop::Callbacksystems::Execution::LiteralEqualityTest < HelpersTestCase
  test "matches? compares supported scalar literals" do
    expression = processed_source(":ready == :ready").ast
    equality = RuboCop::Callbacksystems::Execution::LiteralEquality.new(expression)

    assert equality.matches?(expression.receiver, right: expression.first_argument)
    assert_not equality.matches?(expression.receiver, right: processed_source(":draft").ast)
  end

  test "matches? leaves dynamic values and refined comparisons unknown" do
    expression = processed_source("using MatchPolicy; :ready == :draft").ast.children.last
    equality = RuboCop::Callbacksystems::Execution::LiteralEquality.new(expression)
    dynamic = processed_source("status").ast

    assert_nil equality.matches?(dynamic, right: expression.first_argument)
    assert_nil equality.matches?(expression.receiver, right: dynamic)
    assert_nil equality.matches?(expression.receiver, right: expression.first_argument)
  end
end

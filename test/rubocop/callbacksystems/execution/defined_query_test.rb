require "test_helper"

class RuboCop::Callbacksystems::Execution::DefinedQueryTest < HelpersTestCase
  test "inputs lists receivers Ruby evaluates while probing nested arguments and constants" do
    source = processed_source("defined?(factory.result([ first.lookup, **{ value: second.lookup } ], *third.lookup))")
    query = RuboCop::Callbacksystems::Execution::DefinedQuery

    assert_equal %w[ first second third factory ], query.new(source.ast.children.first).inputs.map(&:source)
    assert_equal [ "factory" ], query.new(processed_source("factory::Result").ast).inputs.map(&:source)
  end

  test "inputs handles parentheses, safe navigation, and expressions Ruby only inspects" do
    query = RuboCop::Callbacksystems::Execution::DefinedQuery

    optional = processed_source("(factory&.result(&callback.lookup))").ast

    assert_equal [ "factory" ], query.new(optional).inputs.map(&:source)
    assert_empty query.new(processed_source("(first.lookup; second.lookup)").ast).inputs
    assert_empty query.new(processed_source("factory.result { callback.lookup }").ast).inputs
  end
end

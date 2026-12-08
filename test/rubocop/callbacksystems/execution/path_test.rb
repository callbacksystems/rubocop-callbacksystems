require "test_helper"

class RuboCop::Callbacksystems::Execution::PathTest < HelpersTestCase
  test "certain? distinguishes possible early returns from unreachable ones" do
    sources = {
      "return if disabled?; forward" => false,
      "return if false; forward" => true,
      "prepare; result = (true && (return forward))" => true
    }

    sources.each do |source, expected|
      body = processed_source(source).ast
      forwarding = body.each_node(:send).find { it.method?(:forward) }

      assert_equal expected, RuboCop::Callbacksystems::Execution::Path.new(forwarding, within: body).certain?
    end
  end

  test "certain? distinguishes a conditional expression from its unconditionally evaluated test" do
    body = processed_source("if enabled?; forward; end").ast
    path = RuboCop::Callbacksystems::Execution::Path

    assert path.new(body.condition, within: body).certain?
    assert_not path.new(body.if_branch, within: body).certain?
    disabled = processed_source("if false; forward; end").ast

    assert_not path.new(disabled.if_branch, within: disabled).certain?
  end
end

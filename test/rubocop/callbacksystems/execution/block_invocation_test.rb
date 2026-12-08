require "test_helper"

class RuboCop::Callbacksystems::Execution::BlockInvocationTest < HelpersTestCase
  test "arguments_at expands splats at yield and explicit block calls" do
    yielded, called = processed_source("yield(*[:ready]); callback.call(*[:ready])").ast.children

    [ yielded, called ].each do |site|
      arguments = RuboCop::Callbacksystems::Execution::BlockInvocation.arguments_at(site, bindings: nil)

      assert_equal [ :ready ], arguments.map(&:value)
    end
  end

  test "arguments expands positional splats at yield and explicit block calls" do
    block, yielded, called = processed_source(<<~RUBY).ast.children
      callback = ->(value) { value }
      yield(*[:ready])
      callback.call(*[:ready])
    RUBY

    [ yielded, called ].each do |site|
      invocation = RuboCop::Callbacksystems::Execution::BlockInvocation.new \
        site, definition: block.expression, bindings: nil

      assert_equal [ :ready ], invocation.arguments.map(&:value)
    end
  end

  test "arguments accepts an adjusted input list for a converted method" do
    statement, definition = processed_source("yield self, false; def apply(value) = value").ast.children
    invocation = RuboCop::Callbacksystems::Execution::BlockInvocation.new \
      statement, definition:, bindings: nil, arguments: statement.arguments.drop(1)

    assert_predicate invocation.first_argument, :false_type?
  end

  test "value_of resolves a yielded argument in the caller and preserves the block default" do
    ast = processed_source(<<~RUBY).ast
      captured = true
      callback = ->(value, other = captured, &handler) { value || other }
      def invoke(choice) = yield choice
      invoke(false)
    RUBY
    _, block, method, called = ast.children
    dispatch = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(called)
    invocation = RuboCop::Callbacksystems::Execution::CallableInvocation.new(called, dispatch:, definition: method)
    bindings = invocation.bindings_over(nil)
    yielded = RuboCop::Callbacksystems::Execution::BlockInvocation.new \
      method.body, bindings:, definition: block.expression
    value, other, handler = block.expression.argument_list

    assert_same bindings, yielded.argument_bindings
    assert_predicate yielded.value_of(value), :false_type?
    assert_same other.default_value, yielded.value_of(other)
    assert_nil yielded.value_of(handler)
  end
end

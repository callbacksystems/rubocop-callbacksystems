require "test_helper"

class RuboCop::Callbacksystems::Execution::ForwardedArgumentsTest < HelpersTestCase
  test "expand preserves the forwarded positional tail and its keyword mode" do
    definition, call = processed_source(<<~RUBY).ast.children
      def relay(label, ...)
        execute(...)
      end
      relay(:audit, false, dry_run: true)
    RUBY
    dispatch = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
    invocation = RuboCop::Callbacksystems::Execution::CallableInvocation.new(call, dispatch:, definition:)
    body = definition.body
    arguments = RuboCop::Callbacksystems::Execution::ForwardedArguments.new \
      invocation, through: body, bindings: invocation.bindings_over(nil)

    assert_equal [ "false", "dry_run: true" ], arguments.expand(body.arguments).map(&:source)
  end

  test "expand leaves anonymous forwarding opaque without an invocation" do
    body = method_body("def relay(...); execute(...); end")
    arguments = RuboCop::Callbacksystems::Execution::ForwardedArguments.new(nil, through: body, bindings: nil)

    assert_nil arguments.expand(body.arguments)
  end
end

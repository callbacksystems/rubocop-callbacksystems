require "test_helper"

class RuboCop::Callbacksystems::Execution::LiteralArrayInvocationTest < HelpersTestCase
  test "at supplies one normalized argument per element passed to a literal callable" do
    source = "visit = ->(entry) { publish(entry) }; [1, *[2, 3]].public_send(:each, &visit)"
    invocations = invocations_for(source)

    assert_equal %w[ 1 2 3 ], invocations.map { it.first_argument.source }
    assert_equal [ "publish(entry)" ], invocations.map { it.callable.body.source }.uniq
    assert invocations.all?(&:visible?)
  end

  test "at leaves an unproven iterator, receiver, or block opaque" do
    target = "visit = ->(entry) {}; [1].each(&visit)"

    assert_nil invocations_for(target.sub("[1].each", "items.each"))
    assert_nil invocations_for(target.sub("[1].each", "[1].lazy.map"))
    assert_nil invocations_for(target.sub("each", "take_while"))
    assert_nil invocations_for(target.sub("&visit", "&unknown"))
    assert_nil invocations_for(target.sub("[1]", "[*unknown]"))
  end

  test "at retains an empty literal iterator and rejects methods with active refinements" do
    target = "visit = ->(entry) {}; [].each(&visit)"

    assert_nil RuboCop::Callbacksystems::Execution::LiteralArrayInvocation.at(nil)
    assert_nil invocations_for(target.sub("[].each", "each"))
    assert_empty invocations_for(target)
    assert_nil invocations_for("using IteratorPolicy; #{target.sub("[]", "[1]")}")
  end

  test "at leaves proc blocks unresolved because their jumps can leave the iterator" do
    source = "visit = proc { |entry| break entry }; [1, 2].each(&visit)"

    assert_nil invocations_for(source)
  end

  test "attached_to supplies the receiver's literal inputs to its block" do
    block = processed_source("[false, true].each { |value| record(value) }").ast
    invocations = RuboCop::Callbacksystems::Execution::LiteralArrayInvocation.attached_to(block)

    assert_equal %i[ false true ], invocations.map { it.first_argument.type }
    assert invocations.all? { it.visible? && it.callable.equal?(block) }
  end

  test "attached_to leaves unknown arrays and unsupported iterator arguments opaque" do
    invocations = RuboCop::Callbacksystems::Execution::LiteralArrayInvocation

    assert_nil invocations.attached_to(processed_source("values.each { record }").ast)
    assert_nil invocations.attached_to(processed_source("[*values].each { record }").ast)
    assert_nil invocations.attached_to(processed_source("[1].each(:unexpected) { record }").ast)
    assert_nil invocations.attached_to(processed_source("[1].each").ast)
    assert_nil invocations.attached_to(method_body("def record; super { finish }; end"))
  end

  test "arguments provides the current element as the block's only input" do
    yielded = invocations_for("visit = ->(entry) {}; [:first, :second].each(&visit)")

    assert_equal [ %w[ :first ], %w[ :second ] ], yielded.map { it.arguments.map(&:source) }
  end

  test "callable locates the literal block passed to the array" do
    invocations = invocations_for("visit = ->(entry) { publish(entry) }; [1].map(&visit)")

    assert_equal "publish(entry)", invocations.first.callable.body.source
  end

  test "visible? recognizes an attached block and requires a passed lambda to stay visible" do
    block = processed_source("[false].each { |value| record(value) }").ast
    attached = RuboCop::Callbacksystems::Execution::LiteralArrayInvocation.attached_to(block)
    escaped = invocations_for("visit = ->(entry) {}; store(visit); [1].each(&visit)")

    assert attached.first.visible?
    assert_not escaped.first.visible?
  end

  private
    def invocations_for(source)
      root = processed_source(source).ast
      RuboCop::Callbacksystems::Execution::LiteralArrayInvocation.at(root.children.last)
    end
end

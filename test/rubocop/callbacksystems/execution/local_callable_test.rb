require "test_helper"

class RuboCop::Callbacksystems::Execution::LocalCallableTest < HelpersTestCase
  test "arguments captures the first argument of each known invocation" do
    ast = processed_source("invoke = ->(receiver) {}; invoke.call(First); invoke.call(Second)").ast
    block = ast.each_descendant(:block).first

    assert_equal %w[ First Second ], RuboCop::Callbacksystems::Execution::LocalCallable.new(block).arguments.map(&:source)
  end

  test "arguments skips the reflective selector and follows exact bound calls" do
    ast = processed_source(<<~RUBY).ast
      invoke = ->(receiver) {}
      invoke.public_send(:call, First)
      invoke.__send__(:[], Second)
      target = invoke.method(:call)
      target[Third]
    RUBY
    block = ast.each_descendant(:block).first
    uses = RuboCop::Callbacksystems::Execution::LocalCallable.new(block)

    assert_equal %w[ First Second Third ], uses.arguments.map(&:source)
    assert_equal %i[ public_send __send__ [] ], uses.calls.map(&:method_name)
  end

  test "arguments leaves escaped callables without a known invocation" do
    block = processed_source("proc { audit }").ast
    uses = RuboCop::Callbacksystems::Execution::LocalCallable.new(block)

    assert_nil uses.arguments
  end

  test "calls recognizes a directly invoked literal block" do
    ast = processed_source("(-> { audit }).call").ast
    block = ast.each_descendant(:block).first

    assert_equal [ ast ], RuboCop::Callbacksystems::Execution::LocalCallable.new(block).calls
  end

  test "calls follows a local block invoked under different direct method names" do
    ast = processed_source(<<~RUBY).ast
      invoke = -> { audit }
      invoke.call
      invoke[]
      invoke === nil
    RUBY
    block = ast.each_descendant(:block).first

    assert_equal ast.children.drop(1), RuboCop::Callbacksystems::Execution::LocalCallable.new(block).calls
  end

  test "calls leaves escaping or replaced blocks unresolved" do
    expressions = [ "invoke = -> {}; register(invoke)", "invoke = -> {}; invoke = replacement; invoke.call" ]

    expressions.each do |source|
      block = processed_source(source).ast.each_descendant(:block).first

      assert_nil RuboCop::Callbacksystems::Execution::LocalCallable.new(block).calls
    end
  end

  test "calls leaves a bound method that is never invoked unresolved" do
    block = processed_source("(proc { audit }).public_method(:call)").ast.each_descendant(:block).first

    assert_nil RuboCop::Callbacksystems::Execution::LocalCallable.new(block).calls
  end

  test "calls distinguishes literal eager consumption from unsupported consumers and other callables" do
    sources = [
      "invoke = ->(item) {}; items.each(&invoke)",
      "invoke = ->(item) {}; invoke = ->(item) { work }; [1].each(&invoke)"
    ]

    sources.each do |source|
      block = processed_source(source).ast.each_descendant(:block).first

      assert_nil RuboCop::Callbacksystems::Execution::LocalCallable.new(block).calls
    end
  end

  test "visible_at? proves a call preceding an escape in the same one-shot statement list" do
    ast = processed_source(<<~RUBY).ast
      invoke = -> { deliver }
      result = invoke.call
      @recorded = invoke
      invoke.call
    RUBY
    block = ast.children.first.expression
    uses = RuboCop::Callbacksystems::Execution::LocalCallable.new(block)

    assert uses.visible_at?(ast.children.second.expression)
    assert_not uses.visible_at?(ast.children.last)
    assert_nil uses.calls
  end

  test "visible_at? retains earlier iteration escapes and recognizes a later bound method store" do
    ast = processed_source(<<~RUBY).ast
      invoke = -> { deliver }
      bound = invoke.method(:call)
      bound.call
      @recorded = bound
    RUBY
    looped = processed_source("items.each do\n#{ast.source}\nend").ast.body

    assert RuboCop::Callbacksystems::Execution::LocalCallable.new(ast.children.first.expression)
      .visible_at?(ast.children.third)
    assert_not RuboCop::Callbacksystems::Execution::LocalCallable.new(looped.children.first.expression)
      .visible_at?(looped.children.third)
  end
end

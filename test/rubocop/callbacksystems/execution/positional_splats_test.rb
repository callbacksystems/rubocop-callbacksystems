require "test_helper"

class RuboCop::Callbacksystems::Execution::PositionalSplatsTest < HelpersTestCase
  test "resolved keeps an explicit keyword hash separate from a hash read from a positional expression" do
    ast = processed_source("options = { flag: true }; register(options, flag: false)").ast
    call = ast.children.last
    splats = RuboCop::Callbacksystems::Execution::PositionalSplats.new(call.arguments, through: call)
    positional, keyword = splats.resolved
    options = RuboCop::Callbacksystems::Hashes::KeywordOptions

    assert_not options.bare_hash?(positional)
    assert_equal "{ flag: true }", positional.source
    assert options.bare_hash?(keyword)
  end

  test "expanded expands arrays and nil while preserving unresolved operands" do
    ast = processed_source(<<~RUBY).ast
      filters = [ :first, *[:second] ]
      register(*filters, *nil, *dynamic, :last)
    RUBY
    call = ast.children.last
    splats = RuboCop::Callbacksystems::Execution::PositionalSplats.new(call.arguments, through: call)

    assert_equal [ ":first", ":second", "*dynamic", ":last" ], splats.expanded.map(&:source)
  end

  test "expanded treats literal and local symbols as single arguments" do
    ast = processed_source("second = :second; register(*:first, *second)").ast
    call = ast.children.last
    splats = RuboCop::Callbacksystems::Execution::PositionalSplats.new(call.arguments, through: call)

    assert_equal [ ":first", ":second" ], splats.expanded.map(&:source)
  end
end

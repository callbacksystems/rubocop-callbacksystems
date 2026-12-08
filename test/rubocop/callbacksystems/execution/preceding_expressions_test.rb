require "test_helper"

class RuboCop::Callbacksystems::Execution::PrecedingExpressionsTest < HelpersTestCase
  test "last_matching distinguishes later when alternatives from expressions already evaluated" do
    branch = processed_source("case subject; when first, second, third; selected; end").ast.when_branches.first
    first, second, third = branch.conditions
    expressions = RuboCop::Callbacksystems::Execution::PrecedingExpressions.new(branch.body)

    assert_not expressions.last_matching { it.equal?(first) }.optional?
    assert expressions.last_matching { it.equal?(second) }.optional?
    assert_nil expressions.last_matching { it.equal?(branch.body) }
    assert_not RuboCop::Callbacksystems::Execution::PrecedingExpressions.new(third)
      .last_matching { it.equal?(second) }.optional?
  end

  test "to_a reads tests of prior clauses without entering their bodies" do
    ast = processed_source(<<~RUBY).ast
      case subject
      when first, second then skipped
      when third then selected
      else fallback
      end
    RUBY
    first, second = ast.when_branches

    assert_empty preceding(ast.children.first)
    assert_equal %w[ first ], preceding(first.conditions.last)
    assert_equal %w[ first second ], preceding(first.body)
    assert_equal %w[ subject first second ], preceding(second)
    assert_equal %w[ subject first second third ], preceding(ast.else_branch)
  end

  test "to_a reads pattern guards and omits the body of a prior match" do
    ast = processed_source("case subject; in nil if guard; skipped; else fallback; end").ast
    clause = ast.in_pattern_branches.first

    assert_equal %w[ nil if\ guard ], preceding(clause.body)
    assert_equal %w[ subject nil if\ guard ], preceding(ast.else_branch)
  end

  test "to_a considers the protected body and the appropriate rescue headers" do
    ast = processed_source(<<~RUBY).ast.children.first
      begin
        prepare
      rescue First, Second
        skipped
      rescue Third
        handle
      else
        finish
      ensure
        clean
      end
    RUBY
    rescue_statement, cleanup = ast.children
    _, first, second, success = rescue_statement.children

    assert_equal [ "First, Second" ], preceding(first.body)
    assert_equal [ "prepare", "First, Second" ], preceding(second)
    assert_equal [ "prepare" ], preceding(success)
    assert_equal [ rescue_statement.source ], preceding(cleanup)
  end

  test "to_a considers loop conditions that can execute before a later iteration" do
    pretest = processed_source("while ready?; work; end").ast
    posttest = processed_source("begin; work; end until finished?").ast
    iteration = processed_source("for entry in entries; work; end").ast

    assert_equal %w[ ready? work ], preceding(pretest.children.last)
    assert_equal [ "finished?", "begin; work; end" ], preceding(posttest.children.last)
    assert_equal [ "finished?", "begin; work; end" ], preceding(posttest.children.first)
    assert_equal %w[ entries entry work ], preceding(iteration.children.last)
    assert_equal [ "entries" ], preceding(iteration.children.first)
  end

  test "to_a follows the call before a block body with implicit parameters" do
    block = processed_source("items.each(using(Visibility)) { _1.read }").ast

    assert_equal [ "items.each(using(Visibility))", "_1.read" ], preceding(block.body)
    assert_empty preceding(block.send_node)
  end

  test "to_a reads the superclass expression before the class body" do
    ast = processed_source("class Order < (using(Visibility); Object); def compare = title; end").ast

    assert_equal [ "Order", "(using(Visibility); Object)" ], preceding(ast.body)
  end

  test "to_a reads preceding expressions in an array or hash" do
    array, hash = processed_source("[prepare, read]; { first: prepare, second: read }").ast.children

    assert_equal [ "prepare" ], preceding(array.values.last)
    assert_equal [ "first: prepare" ], preceding(hash.pairs.last)
    assert_equal [ "second" ], preceding(hash.pairs.last.value)
  end

  private
    def preceding(node)
      RuboCop::Callbacksystems::Execution::PrecedingExpressions.new(node).to_a.map(&:source)
    end
end

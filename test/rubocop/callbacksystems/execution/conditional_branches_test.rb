require "test_helper"

class RuboCop::Callbacksystems::Execution::ConditionalBranchesTest < HelpersTestCase
  test "of separates the condition from the branches of conditionals and short circuits" do
    conditional = RuboCop::Callbacksystems::Execution::ConditionalBranches
    ast = processed_source("if true then run else skip end; false && skip; false || run; plain").ast
    full, conjunction, disjunction, plain = ast.children.map { conditional.of(it) }

    assert_predicate full.condition, :true_type?
    assert_equal [ "run" ], full.to_a.map(&:source)
    assert_equal [ nil ], conjunction.to_a
    assert_equal [ "run" ], disjunction.to_a.map(&:source)
    assert_nil plain
  end

  test "of only specializes a case with predictable literal comparisons" do
    conditional = RuboCop::Callbacksystems::Execution::ConditionalBranches
    expression = processed_source("case :draft; when :finished then publish; else save; end").ast
    opaque = processed_source("case :draft; when approved then publish; else save; end").ast
    conditionless = processed_source("case; when ready? then publish; end").ast

    assert_equal %w[ save ], conditional.of(expression).to_a.map(&:source)
    assert_nil conditional.of(opaque)
    assert_nil conditional.of(conditionless)
  end

  test "to_a selects the live branch for known conditions and keeps both when unknown" do
    assert_equal [ :truthy ], branches_for("true").to_a
    assert_equal [ :falsey ], branches_for("false").to_a
    assert_equal [ :truthy, :falsey ], branches_for("enabled?").to_a
  end

  test "known? distinguishes a literal from an unknown condition" do
    assert branches_for("false").known?
    assert_not branches_for("enabled?").known?
  end

  test "known? compares literal equality and inequality without guessing dynamic operands" do
    assert_equal [ :truthy ], branches_for(":track == :track").to_a
    assert_equal [ :falsey ], branches_for(":track == :discard").to_a
    assert_equal [ :truthy ], branches_for(":track != :discard").to_a
    assert_equal [ :truthy, :falsey ], branches_for(":track == action_name").to_a
  end

  test "truthiness_of_branch distinguishes a branch from the condition itself" do
    node = processed_source("if enabled? then work else skip end").ast
    branches = RuboCop::Callbacksystems::Execution::ConditionalBranches.of(node)

    assert branches.truthiness_of_branch(node.if_branch)
    assert_equal false, branches.truthiness_of_branch(node.else_branch)
    assert_nil branches.truthiness_of_branch(node.condition)
  end

  private
    def branches_for(condition)
      RuboCop::Callbacksystems::Execution::ConditionalBranches.new \
        processed_source(condition).ast, truthy: :truthy, falsey: :falsey
    end
end

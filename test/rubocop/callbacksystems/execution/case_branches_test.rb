require "test_helper"

class RuboCop::Callbacksystems::Execution::CaseBranchesTest < HelpersTestCase
  test "condition keeps the original subject when comparing its value" do
    root = processed_source("label = :ready; case label; when :ready then publish; end").ast
    branches = RuboCop::Callbacksystems::Execution::CaseBranches.new(root.children.last)

    assert_equal "label", branches.condition.source
    assert_equal [ "publish" ], branches.values.map(&:source)
  end

  test "excludes? distinguishes statements in unreachable branches from possible work" do
    expression = processed_source("case :ready; when :ready then publish(entry); else discard(entry); end").ast
    branches = RuboCop::Callbacksystems::Execution::CaseBranches.new(expression)

    assert branches.excludes?(expression.else_branch)
    assert branches.excludes?(expression.else_branch.first_argument)
    assert_not branches.excludes?(expression.when_branches.first.body)
  end

  test "values retains unknown matches before a definite match in source order" do
    source = "case :ready; when external then tentative; when :ready then publish; else discard; end"
    branches = RuboCop::Callbacksystems::Execution::CaseBranches.new(processed_source(source).ast)

    assert_equal %w[ tentative publish ], branches.values.map(&:source)
    assert_not branches.known?
  end

  test "values preserves an empty matched branch and a possible fallthrough" do
    match = RuboCop::Callbacksystems::Execution::CaseBranches.new \
      processed_source("case nil; when nil; else fallback; end").ast
    unmatched = RuboCop::Callbacksystems::Execution::CaseBranches.new \
      processed_source("case external; when :ready then publish; end").ast

    assert_equal [ nil ], match.to_a
    assert_equal [ "publish", nil ], unmatched.values.map { it&.source }
  end

  test "known? tracks uncertain comparisons without entering a later unmatched branch" do
    source = "case 3; when 3 then publish; when external then work; end"
    branches = RuboCop::Callbacksystems::Execution::CaseBranches.new(processed_source(source).ast)

    assert branches.known?
    assert_equal %w[ publish ], branches.values.map(&:source)
    assert_not RuboCop::Callbacksystems::Execution::CaseBranches.new(
      processed_source("case; when opaque then work; end").ast
    ).known?
  end

  test "known? leaves case equality uncertain in the presence of lexical refinements" do
    root = processed_source("using MatchPolicy; case :ready; when :draft then publish; else discard; end").ast
    branches = RuboCop::Callbacksystems::Execution::CaseBranches.new(root.children.last)

    assert_not branches.known?
    assert_equal %w[ publish discard ], branches.values.map(&:source)
  end
end

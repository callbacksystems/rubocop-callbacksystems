require "test_helper"

class RuboCop::Callbacksystems::Execution::GuardedConditionsTest < HelpersTestCase
  test "truthiness_of recognizes both branches of a local condition" do
    scope = method_body("def check(flag); return if flag; return unless flag; visit if flag; end")
    positive, negative, later = scope.children
    conditions = RuboCop::Callbacksystems::Execution::GuardedConditions

    assert conditions.new(positive.if_branch, within: scope).truthiness_of(later.condition)
    assert_equal false, conditions.new(negative.if_branch, within: scope).truthiness_of(later.condition)
  end

  test "truthiness_of leaves reassigned and shadowed locals unknown" do
    scope = method_body(<<~RUBY)
      def check(flag, other)
        return if flag
        flag = other
        visit if flag
        items.each { |flag| visit if flag }
        visit if other
        visit if ready?
      end
    RUBY
    guarded, _, reassigned, shadowed, different, dynamic = scope.children
    conditions = RuboCop::Callbacksystems::Execution::GuardedConditions.new(guarded.if_branch, within: scope)

    [ reassigned, shadowed.body, different, dynamic ].each { assert_nil conditions.truthiness_of(it.condition) }
  end

  test "empty? leaves unguarded expressions and calls used as conditions unknown" do
    scope = method_body("def check; return if ready?; work; end")
    guarded, unguarded = scope.children
    conditions = RuboCop::Callbacksystems::Execution::GuardedConditions

    assert_predicate conditions.new(guarded.if_branch, within: scope), :empty?
    assert_predicate conditions.new(unguarded, within: scope), :empty?
  end

  test "empty? leaves a read used as the condition itself unrestricted" do
    conditional = method_body("def check(flag); work if flag; end")
    conditions = RuboCop::Callbacksystems::Execution::GuardedConditions.new(conditional.condition, within: conditional)

    assert_predicate conditions, :empty?
  end
end

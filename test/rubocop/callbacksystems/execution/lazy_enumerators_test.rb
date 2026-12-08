require "test_helper"

class RuboCop::Callbacksystems::Execution::LazyEnumeratorsTest < HelpersTestCase
  test "unconsumed_blocks reads every deferred transformation in a saved literal array pipeline" do
    body = processed_source("@result = [message].lazy.map { work }.select { accept }").ast
    blocks = RuboCop::Callbacksystems::Execution::LazyEnumerators.new(body).unconsumed_blocks

    assert_equal %i[ select map ], blocks.map(&:method_name)
  end

  test "unconsumed_blocks leaves eager calls and consumed lazy pipelines alone" do
    [ "[message].map { work }", "[message].lazy.map { work }.force", "lazy.map { work }" ].each do |source|
      body = processed_source(source).ast

      assert_empty RuboCop::Callbacksystems::Execution::LazyEnumerators.new(body).unconsumed_blocks
    end
  end

  test "unconsumed_blocks handles an empty callback" do
    assert_empty RuboCop::Callbacksystems::Execution::LazyEnumerators.new(nil).unconsumed_blocks
  end
end

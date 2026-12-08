require "test_helper"

class RuboCop::Callbacksystems::Rails::Callbacks::FilterTest < HelpersTestCase
  test "identity separates a symbol filter from the Proc that invokes it" do
    named, passed = processed_source("before_action :check, &:check").ast.arguments
    proc_filter = filter_for(passed)

    assert_equal :check, filter_for(named).identity
    assert_equal proc_filter.reference.object_id, proc_filter.identity
  end

  test "symbolic_name returns the symbol used as a filter identity" do
    named, passed = processed_source("before_action :check, &:check").ast.arguments

    assert_equal :check, filter_for(named).symbolic_name
    assert_nil filter_for(passed).symbolic_name
  end

  test "value resolves the local symbol supplied through a block pass" do
    source = processed_source("name = :check; before_action(&name)").ast

    assert_equal :check, filter_for(source.children.last.first_argument).value.value
  end

  test "reference finds named methods, literal callables and attached callback blocks" do
    source = processed_source("before_action :check, &-> { audit }").ast
    attached = processed_source("before_action { audit }").ast
    unknown = processed_source("before_action opaque_filter").ast.first_argument

    assert_equal :check, filter_for(source.first_argument).reference.value
    assert_predicate filter_for(source.last_argument).reference, :block_type?
    assert_same attached, RuboCop::Callbacksystems::Rails::Callbacks::Filter.new(attached, attached: true).reference
    assert_nil filter_for(unknown).reference
  end

  test "block? distinguishes attached and passed blocks from positional filters" do
    type = RuboCop::Callbacksystems::Rails::Callbacks::Filter
    block = processed_source("register { check }").ast
    references = processed_source("register(:check, &:check)").ast.arguments

    assert type.new(block, attached: true).block?
    assert type.new(references.last).block?
    assert_not type.new(references.first).block?
  end

  private
    def filter_for(argument)
      RuboCop::Callbacksystems::Rails::Callbacks::Filter.new(argument)
    end
end

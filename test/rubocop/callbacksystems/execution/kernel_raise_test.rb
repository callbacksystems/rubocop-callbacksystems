require "test_helper"

class RuboCop::Callbacksystems::Execution::KernelRaiseTest < HelpersTestCase
  test "certain? recognizes an unshadowed raise and the explicit Kernel receiver" do
    reader = RuboCop::Callbacksystems::Execution::KernelRaise

    assert reader.new(processed_source("raise Error").ast).certain?
    assert reader.new(processed_source("::Kernel.fail Error").ast).certain?
    assert_not reader.new(processed_source("reporter.raise Error").ast).certain?
  end

  test "certain? preserves local overrides and refinement contexts" do
    reader = RuboCop::Callbacksystems::Execution::KernelRaise
    explicit = processed_source("module Custom; Kernel = Object; Kernel.raise Error; end").ast
    implicit = processed_source("def raise(error); end; raise Error").ast
    refined = processed_source("using Custom; Kernel.raise Error").ast

    assert_not reader.new(explicit.body.children.last).certain?
    assert_not reader.new(implicit.children.last).certain?
    assert_not reader.new(refined.children.last).certain?
  end

  test "certain? preserves an aliased or dynamically defined raise" do
    reader = RuboCop::Callbacksystems::Execution::KernelRaise
    keyword_alias = processed_source("alias raise log_error; raise Error").ast
    macro_alias = processed_source("alias_method :raise, :log_error; raise Error").ast
    method_definition = processed_source("define_method(:raise) { |error| log_error(error) }; raise Error").ast
    other_definition = processed_source("define_method(:notify) { }; raise Error").ast

    assert_not reader.new(keyword_alias.children.last).certain?
    assert_not reader.new(macro_alias.children.last).certain?
    assert_not reader.new(method_definition.children.last).certain?
    assert reader.new(other_definition.children.last).certain?
  end
end

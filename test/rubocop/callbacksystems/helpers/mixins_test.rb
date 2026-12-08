require "test_helper"

class RuboCop::Callbacksystems::Helpers::MixinsTest < HelpersTestCase
  test "mixin_macro? returns true for a receiver-less mixin macro" do
    node = processed_source("include Enumerable").ast

    assert Helpers.mixin_macro?(node)
  end

  test "mixin_macro? returns false for other receiver-less calls" do
    node = processed_source("delegate :size, to: :node").ast

    assert_not Helpers.mixin_macro?(node)
  end

  test "mixin_macro? returns false when the macro has a receiver" do
    node = processed_source("other.include Enumerable").ast

    assert_not Helpers.mixin_macro?(node)
  end

  test "instance_mixin_invocation_of only recognizes includes and prepends" do
    assert Helpers.instance_mixin_invocation_of(processed_source("public_send(:include, Feature)").ast)
    assert Helpers.instance_mixin_invocation_of(processed_source("prepend Feature").ast)
    assert_nil Helpers.instance_mixin_invocation_of(processed_source("extend Feature").ast)
  end

  test "mixin_invocation_of reads literal or reflective mixins on self" do
    direct = Helpers.mixin_invocation_of(processed_source("self.include Feature").ast)
    reflected = Helpers.mixin_invocation_of(processed_source("method(:prepend).call(Feature)").ast)

    assert_equal :include, direct.operation
    assert_equal :prepend, reflected.operation
    assert_equal "Feature", reflected.first_argument.source
    assert_nil Helpers.mixin_invocation_of(processed_source("other.include Feature").ast)
    assert_nil Helpers.mixin_invocation_of(nil)
  end

  test "singleton_class_invocation_of resolves a local alias of a reflective singleton receiver" do
    source = <<~RUBY
      target = Owner.public_send(:singleton_class)
      target
      Owner.singleton_class(:argument)
    RUBY
    _, reference, unsupported = processed_source(source).ast.children

    assert_equal "Owner", Helpers.singleton_class_invocation_of(reference).receiver.source
    assert_nil Helpers.singleton_class_invocation_of(unsupported)
  end
end

module RuboCop::Callbacksystems::Helpers::Mixins
  def mixin_macro?(node)
    bare_send?(node) && RuboCop::Callbacksystems::Methods::Macros::MIXINS.include?(node.method_name)
  end

  def instance_mixin_invocation_of(node)
    invocation = mixin_invocation_of(node)
    invocation if RuboCop::Callbacksystems::Methods::Macros::INSTANCE_MIXINS.include?(invocation&.operation)
  end

  def mixin_invocation_of(node)
    invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(node)
    if invocation&.on_self? && RuboCop::Callbacksystems::Methods::Macros::MIXINS.include?(invocation.operation)
      invocation
    end
  end

  def singleton_class_invocation_of(node)
    invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.of \
      RuboCop::Callbacksystems::Execution::LocalValue.resolve(node)
    invocation if invocation&.method?(:singleton_class) && invocation.arguments.empty?
  end
end

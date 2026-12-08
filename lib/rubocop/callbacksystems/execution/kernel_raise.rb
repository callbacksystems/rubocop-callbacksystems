# Identifies an exception raised directly through Ruby's Kernel API.
class RuboCop::Callbacksystems::Execution::KernelRaise
  include RuboCop::Callbacksystems::Helpers

  EXCEPTION_METHODS = %i[ raise fail ]

  def initialize(call)
    @call = call
  end

  def certain?
    if call.send_type? && EXCEPTION_METHODS.include?(call.method_name)
      if call.receiver
        framework_constant?(call.receiver, named: "Kernel", declarations:) &&
          !RuboCop::Callbacksystems::Methods::Refinements.new(call).possibly_active?
      else
        !shadowed_method?
      end
    end
  end

  private
    attr_reader :call

    def declarations
      @declarations ||= RuboCop::Callbacksystems::ClassStructure::Declarations.new(source, project_index: nil)
    end

    def source
      @source ||= call.each_ancestor.to_a.last || call
    end

    def shadowed_method?
      source.each_node(:any_def, :alias, :send, :csend).any? { installs_override?(it) } ||
        RuboCop::Callbacksystems::Methods::Refinements.new(call).possibly_active?
    end

    def installs_override?(node)
      if node.any_def_type?
        node.method?(call.method_name)
      elsif node.alias_type?
        literal_method_name_of(method_alias_arguments_of(node).first) == call.method_name
      else
        defines_method?(node)
      end
    end

    def defines_method?(node)
      macros = RuboCop::Callbacksystems::Methods::Macros
      if (macros::METHOD_INSTALLATION | macros::REFLECTIVE_DISPATCH).include?(node.method_name)
        invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node)
        invocation.method?(*macros::METHOD_INSTALLATION) &&
          invocation.selector_can_name?([ call.method_name ], argument: invocation.first_argument)
      end
    end
end

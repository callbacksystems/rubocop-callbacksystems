module RuboCop::Callbacksystems::Helpers::Variables
  def literal_callable_of(argument)
    callable = argument&.block_pass_type? ? argument.children.first : argument
    callable = RuboCop::Callbacksystems::Execution::LocalValue.resolve(callable)
    callable if deferred_callable_block?(callable)
  end

  def deferred_callable_block?(node)
    if any_block_type?(node)
      call = call_of(node)
      dispatch = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)

      kernel_callable?(call, dispatch:) || proc_constructor?(dispatch)
    else
      false
    end
  end

  def method_definition_block?(node)
    if any_block_type?(node)
      invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node.send_node)
      invocation.method?(*RuboCop::Callbacksystems::Methods::Macros::DYNAMIC_DEFINITIONS)
    end
  end

  def block_body_contains?(block, node)
    block.source_range.contains?(node.source_range) && !block.send_node.source_range.contains?(node.source_range)
  end

  def zero_arity_block?(block)
    block.argument_list.none? { it.type?(:arg, :lvar, :mlhs, :restarg, :kwarg) }
  end

  def block_supplied?(call)
    call.block_literal? || forwarded_block?(call.last_argument)
  end

  def empty_block_pass?(argument)
    RuboCop::Callbacksystems::Execution::LocalValue.resolve(argument.children.first)&.nil_type?
  end

  def local_writes_in(tree, name:)
    nodes_in(tree, :lvasgn, :match_var, :match_with_lvasgn).select do |assignment|
      if assignment.match_with_lvasgn_type?
        regexp_capture_names_of(assignment).include?(name)
      else
        variable_name_of(assignment) == name
      end
    end
  end

  def regexp_capture_names_of(match)
    match.children.first.to_regexp.named_captures.keys.map(&:to_sym)
  end

  def variable_name_of(node)
    node.match_var_type? ? node.children.first : node.name
  end

  def conditional_return_of_block_argument?(return_node, block:)
    value = return_node.children.first

    return_node.parent.if_type? && value&.lvar_type? && block.argument_list.any? { it.name == value.name } &&
      !name_rebound_between?(value.name, node: return_node, boundary: block)
  end

  def name_rebound_between?(name, node:, boundary:)
    node.each_ancestor(:any_block).take_while { !it.equal?(boundary) }.any? do |block|
      block.argument_list.any? { it.respond_to?(:name) && it.name.to_s == name.to_s }
    end
  end

  def local_variable_scope_of(node)
    node.each_ancestor(:any_def, :class, :module, :sclass).find do |scope|
      immediate_inputs_of(scope).none? { it.equal?(node) || it.source_range.contains?(node.source_range) }
    end || node.each_ancestor.to_a.last
  end

  private
    def kernel_callable?(call, dispatch:)
      if call.method?(:lambda) || dispatch.method?(:proc)
        receiver = dispatch.receiver
        if receiver.nil?
          !call.method?(:public_send)
        else
          core_callable_class?(receiver, named: :Kernel)
        end
      end
    end

    def core_callable_class?(constant, named:)
      if core_constant?(constant) && constant.short_name == named
        root = constant.each_ancestor.to_a.last || constant
        declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
        framework_constant?(constant, named: named.to_s, declarations:)
      end
    end

    def proc_constructor?(dispatch)
      dispatch.method?(:new) && core_callable_class?(dispatch.receiver, named: :Proc)
    end

    def forwarded_block?(argument)
      argument&.block_pass_type? && !empty_block_pass?(argument)
    end
end

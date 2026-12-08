module RuboCop::Callbacksystems::Helpers::Methods
  PARAMETER_TYPES = %i[ arg optarg kwarg kwoptarg ]

  BUILDER_METHODS = %i[
    new
    create build update
    assign_attributes update_attribute update_column update_columns
    find find_by find_sole_by
    find_or_create_by find_or_initialize_by create_or_find_by
    destroy_by delete_by
    permit expect
  ].to_set

  def self_receiver?(receiver)
    receiver.nil? || receiver.self_type?
  end

  def builder_method?(node)
    BUILDER_METHODS.include?(node.method_name)
  end

  def parameter_names_of(method_node)
    parameter_nodes_of(method_node).map { it.children.first.to_s }
  end

  def parameter_nodes_of(method_node)
    method_node.arguments.children.select { parameter_node?(it) }
  end

  def parameter_node?(node)
    node&.type?(*PARAMETER_TYPES)
  end

  def inside_initialize?(node)
    node.each_ancestor(:any_def).any? { it.method?(:initialize) }
  end

  def direct_instance_method?(node)
    direct_method_definition?(node) && RuboCop::Callbacksystems::Methods::Domain.new(node).scope == :instance
  end

  # A definition below another method or a block may belong to a receiver established only at runtime. Attribute only
  # definitions whose path to the nearest named class or module crosses neither boundary.
  def direct_method_definition?(node)
    enclosing_class_or_module_of(node)&.then do |owner|
      node.each_ancestor.take_while { !it.equal?(owner) }
        .none? { it.any_def_type? || any_block_type?(it) }
    end || false
  end

  def class_method_definition?(node)
    RuboCop::Callbacksystems::Methods::Domain.new(node).identity == [ :self ]
  end

  def class_method_section?(node)
    singleton_section?(node) || concern_class_methods_block?(node)
  end

  def module_function_definitions_in(owner, declarations: nil)
    RuboCop::Callbacksystems::Methods::ModuleFunctions.new(owner, declarations:).definitions
  end

  def instance_method_definitions_in(statement)
    method_definitions_of(statement).select(&:def_type?)
  end

  def method_definitions_of(statement)
    if statement.type?(:def, :defs)
      [ statement ]
    elsif statement.send_type?
      statement.arguments.select { visibility_applied_to(statement, it) }
    else
      []
    end
  end

  def module_function_declaration?(statement)
    RuboCop::Callbacksystems::Methods::ModuleFunctions.new(enclosing_class_or_module_of(statement)).declaration?(statement)
  end

  def method_alias_arguments_of(statement, &receiver)
    if statement.alias_type?
      statement.children
    elsif statement.call_type? && alias_selector?(statement.method_name)
      invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(statement)
      invocation.arguments if alias_invocation?(invocation, &receiver) && invocation.arguments.size == 2
    end
  end

  def literal_method_name_of(node)
    node.value.to_sym if node&.type?(:str, :sym)
  rescue EncodingError
    nil
  end

  def single_send_private_non_predicate?(method_node)
    method_node.body&.send_type? && private_method?(method_node) && !method_node.predicate_method?
  end

  private
    def alias_selector?(name)
      name == :alias_method || RuboCop::Callbacksystems::Methods::ReflectiveCall::REFLECTIVE_INVOCATIONS.include?(name)
    end

    def alias_invocation?(invocation)
      invocation.method?(:alias_method) && (block_given? ? yield(invocation) : invocation.on_self?)
    end
end

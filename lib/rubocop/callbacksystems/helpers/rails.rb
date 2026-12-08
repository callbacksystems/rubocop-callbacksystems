module RuboCop::Callbacksystems::Helpers::Rails
  def concern_class_method_sections_in(owner)
    statements_in(owner.body).select do |statement|
      concern_class_methods_block?(statement) || (concern_class_methods_module?(statement) && concern_module?(owner))
    end
  end

  def concern_class_methods_block?(node)
    any_block_type?(node) && class_methods_macro?(node.send_node) && direct_concern_block?(node)
  end

  def concern_class_methods_module?(node)
    node.module_type? && constant_name_of(node.identifier) == RuboCop::Callbacksystems::Rails::Concern::CLASS_METHODS_MODULE
  end

  def concern_module?(node)
    node&.module_type? && statements_in(node.body).any? { concern_extension?(it) }
  end

  def concern_instance_hook?(node)
    any_block_type?(node) && call_on_self?(node.send_node) &&
      RuboCop::Callbacksystems::Rails::Concern::INSTANCE_BLOCKS.include?(node.method_name)
  end

  def framework_concern_definition?(definition)
    File.expand_path(definition.source_range.source_buffer.name) ==
      File.join(Gem.loaded_specs.fetch("activesupport").full_gem_path, "lib/active_support/concern.rb")
  end

  def top_level_model?(node)
    node&.class_type? && active_record_base?(node.parent_class) && core_constant?(node.identifier) &&
      enclosing_class_or_module_of(node).nil?
  end

  def active_record_base?(node)
    RuboCop::Callbacksystems::Rails::ClassNames::ACTIVE_RECORD_BASES.include?(unrooted_constant_name_of(node))
  end

  def versioned_rails_class_name_of(node)
    base = node.receiver if node&.call_type? && node.method?(:[])
    unrooted_constant_name_of(base || node)
  end

  def rails_engine_class?(definition, declarations:)
    rails_descendant_of?(definition, named: RuboCop::Callbacksystems::Rails::ClassNames::RAILS_ENGINE, declarations:)
  end

  def rails_application_class?(definition, declarations:)
    rails_descendant_of? \
      definition, named: RuboCop::Callbacksystems::Rails::ClassNames::RAILS_APPLICATION, declarations:
  end

  def framework_constant?(constant, named:, declarations:)
    if unrooted_constant_name_of(constant) == named
      resolved = declarations.resolved_name_of(constant)
      resolved ? resolved == named : framework_path_unshadowed?(constant, declarations:)
    end
  end

  def rails_application?(node)
    node&.call_type? && node.method?(:application) && unrooted_constant_name_of(node.receiver) == "Rails"
  end

  def scope_definition?(node)
    call_on_self?(node) && node.method?(RuboCop::Callbacksystems::Rails::ActiveRecordMethods::SCOPE_MACRO) &&
      node.first_argument&.type?(:sym, :str)
  end

  def rails_test_base_class?(superclass_node)
    RuboCop::Callbacksystems::Rails::ClassNames::TEST_BASES.include?(unrooted_constant_name_of(superclass_node))
  end

  def routes_file?(path)
    path.present? && (path.include?("config/routes") || path.end_with?("routes.rb"))
  end

  def model_file?(path)
    path.present? && path.tr("\\", "/").match?(%r{(?:\A|/)app/models/})
  end

  def errors_accessor_of(node)
    invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(node)
    invocation if invocation&.method?(:errors) && invocation.arguments.empty?
  end

  def test_file?(path)
    path.present? && path.end_with?("_test.rb")
  end

  private
    def class_methods_macro?(call)
      call_on_self?(call) && call.method?(RuboCop::Callbacksystems::Rails::Concern::CLASS_METHODS) &&
        call.arguments.empty?
    end

    def direct_concern_block?(node)
      owner = enclosing_class_or_module_of(node)
      concern_module?(owner) && statements_in(owner.body).include?(node)
    end

    def concern_extension?(statement)
      statement.send_type? && call_on_self?(statement) && statement.method?(:extend) &&
        statement.arguments.any? { unrooted_constant_name_of(it) == RuboCop::Callbacksystems::Rails::Concern::NAME }
    end

    def rails_descendant_of?(definition, named:, declarations:)
      declarations.hierarchy_of(definition).any? do |owner|
        framework_constant?(declarations.superclass_reference_of(owner), named:, declarations:)
      end
    end

    def framework_path_unshadowed?(constant, declarations:)
      Enumerator.produce(constant, &:namespace).take_while { it&.const_type? }.none? do |prefix|
        reference = RuboCop::Callbacksystems::ClassStructure::Declarations::LocalReference.new(prefix)
        binding = reference.candidate_names.find { declarations.constant_declared?(it) }
        binding && binding != unrooted_constant_name_of(prefix)
      end
    end
end

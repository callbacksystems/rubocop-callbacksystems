# Definition hooks can observe the order of method and constant declarations.
class RuboCop::Callbacksystems::ClassStructure::DefinitionHooks
  include RuboCop::Callbacksystems::Helpers

  def initialize(declarations, project_index:, root:, project_unresolved: false)
    @declarations = declarations
    @project_index = project_index
    @root = root
    @project_unresolved = project_unresolved
    @observed = {}.compare_by_identity
  end

  def observable_for?(node)
    owner = owner_of(node)
    project_unresolved || core_hooks_changed? ||
      observed.fetch(owner) { observed[owner] = Observation.new(owner, declarations:, project_index:).observable? } ||
      (concern_class_methods_block?(node) && class_methods_observable?(owner, invocation: node.send_node))
  end

  def class_methods_observable?(owner, invocation: nil)
    refined_at?(invocation) || class_methods_overridden?(owner) || module_factory_observable? ||
      observable_class_methods_module?(class_methods_namespace(owner))
  end

  def visibility_modifier_observable?(name, owner:, section: nil)
    if concern_class_methods_block?(section)
      core_changes.changes?(name) || declarations.definitions_named(class_methods_namespace(owner)).any? do |fragment|
        declarations.singleton_method_customized?(name, owner: fragment)
      end
    else
      visibility_dispatch.customized?(name, owner:)
    end
  end

  private
    attr_reader :declarations, :project_index, :root, :project_unresolved, :observed

    def owner_of(node)
      node.type?(:class, :module) ? node : enclosing_class_or_module_of(node)
    end

    def core_hooks_changed?
      return @core_hooks_changed if defined?(@core_hooks_changed)

      @core_hooks_changed = core_changes.changes?(*RuboCop::Callbacksystems::Methods::ImplicitInvocations::DEFINITION_HOOKS)
    end

    def core_changes
      @core_changes ||= RuboCop::Callbacksystems::ClassStructure::CoreMethodChanges.new(declarations)
    end

    def refined_at?(invocation)
      invocation && RuboCop::Callbacksystems::Methods::Refinements.new(invocation).possibly_active?
    end

    def class_methods_overridden?(owner)
      operations = RuboCop::Callbacksystems::Rails::Concern::CLASS_METHODS_DISPATCH
      evaluator = RuboCop::Callbacksystems::Rails::Concern::CLASS_METHODS_EVALUATOR
      core_changes.changes?(*operations, evaluator) ||
        declarations.singleton_method_customized?(*operations, owner:, except: framework_concern_ranges)
    end

    def framework_concern_ranges
      @framework_concern_ranges ||= declarations.definitions_named(RuboCop::Callbacksystems::Rails::Concern::NAME)
        .select { framework_concern_definition?(it) }
        .map { RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(it.source_range) }
    end

    def module_factory_observable?
      operation = RuboCop::Callbacksystems::Rails::Concern::MODULE_FACTORY
      core_changes.changes?(operation) ||
        declarations.singleton_method_customized?(operation, receiver: "Module", except: framework_concern_ranges)
    end

    def observable_class_methods_module?(name)
      !reflection.bindings_known?([ name ], except: framework_concern_ranges) ||
        observable_class_methods_fragments?(name)
    end

    def reflection
      @reflection ||= if project_index
        RuboCop::Callbacksystems::ProjectIndex::Reflection.for(project_index)
      else
        RuboCop::Callbacksystems::ProjectIndex::Reflection.new(nil, root:)
      end
    end

    def observable_class_methods_fragments?(name)
      fragments = declarations.definitions_named(name)
      if fragments.empty?
        declarations.constant_declared?(name)
      else
        fragments.any? { observable_for?(it) || class_methods_evaluator_observable?(it) }
      end
    end

    def class_methods_evaluator_observable?(owner)
      declarations.singleton_method_customized? \
        RuboCop::Callbacksystems::Rails::Concern::CLASS_METHODS_EVALUATOR, owner:, except: framework_concern_ranges
    end

    def class_methods_namespace(owner)
      "#{declarations.qualified_name_of(owner)}::#{RuboCop::Callbacksystems::Rails::Concern::CLASS_METHODS_MODULE}"
    end

    def visibility_dispatch
      @visibility_dispatch ||= RuboCop::Callbacksystems::ClassStructure::Visibility::Dispatch.new \
        declarations, project_index:, root:, core_changes:
    end

    class Observation
      include RuboCop::Callbacksystems::Helpers

      def initialize(owner, declarations:, project_index:)
        @owner = owner
        @declarations = declarations
        @project_index = project_index
      end

      def observable?
        indexed_hook? || local_owners.any? { defines_hook?(it) }
      end

      private
        attr_reader :owner, :declarations, :project_index

        def indexed_hook?
          if project_index
            indexed_owners.any? do |namespace|
              hook_names.any? { indexed_definition_of?(it, in_namespace: namespace) }
            end || unindexed_hook?
          end
        end

        def indexed_owners
          framework = project_index[owner&.module_type? ? "Module" : "Class"]
          [ framework, *singleton_owners ].compact.flat_map { it.ancestors.to_a }.uniq(&:name)
        end

        def singleton_owners
          if owner && (declaration = declarations.indexed_declaration_of(owner.identifier)).is_a?(Rubydex::Namespace)
            declaration.ancestors.filter_map(&:singleton_class)
          else
            []
          end
        end

        def hook_names
          RuboCop::Callbacksystems::Methods::ImplicitInvocations::DEFINITION_HOOKS
        end

        def indexed_definition_of?(name, in_namespace:)
          in_namespace.member("#{name}()")&.definitions&.any? do |definition|
            definition.location.uri.start_with?(RuboCop::Cop::ProjectIndexHelp::FILE_URI_PREFIX)
          end
        end

        def unindexed_hook?
          !RuboCop::Callbacksystems::ProjectIndex::Reflection.for(project_index)
            .singleton_ancestry_known?(owner_names) || mutated_hook?
        end

        def owner_names
          @owner_names ||= indexed_owners.to_set(&:name) | local_owners.to_set { declarations.qualified_name_of(it) }
        end

        def local_owners
          owner&.class_type? ? declarations.hierarchy_of(owner) : [ owner ].compact
        end

        def mutated_hook?
          mutations = RuboCop::Callbacksystems::ProjectIndex::MethodMutations.for(project_index)
          hook_names.any? { mutations.possibly_defines?(it, owners: owner_names) }
        end

        def defines_hook?(definition)
          definition.each_descendant(:def, :defs).any? { hook_names.include?(it.method_name) } ||
            declarations.singleton_method_customized?(*hook_names, owner: definition) ||
            concern_installs_hook?(definition)
        end

        def concern_installs_hook?(definition)
          declarations.concern_applications_of(definition).hook_statements.any? do |statement|
            HookBody.new(statement, names: hook_names).installs_hook?
          end
        end
    end

    class HookBody
      include RuboCop::Callbacksystems::Helpers

      def initialize(statement, names:)
        @statement = statement
        @names = names
      end

      def installs_hook?
        execution.definitions.any? { defines_hook?(it) } || execution.sends.any? { installs_singleton_hook?(it) }
      end

      private
        attr_reader :statement, :names

        def execution
          @execution ||= RuboCop::Callbacksystems::Execution::Immediate.new \
            statement, follow_conditions: true, class_bodies: true
        end

        def defines_hook?(definition)
          if names.include?(definition.method_name) && class_method_definition?(definition)
            target = definition.defs_type? ? definition : definition.each_ancestor(:sclass).first
            same_self?(target)
          end
        end

        def same_self?(node)
          self_preserved_between?(node, boundary: statement.parent)
        end

        def installs_singleton_hook?(call)
          installation = RuboCop::Callbacksystems::Methods::ReflectiveCall.singleton_definition_of(call)
          if installation && same_self?(call)
            self_receiver?(installation.resolved_receiver) &&
              installation.selector_can_name?(names, argument: installation.first_argument)
          end
        end
    end
end

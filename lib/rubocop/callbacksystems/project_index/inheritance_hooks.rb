# Calls to `inherited` made by Ruby when a class is created.
class RuboCop::Callbacksystems::ProjectIndex::InheritanceHooks
  extend RuboCop::Callbacksystems::ProjectIndex::Cache

  METHOD = :inherited

  def initialize(project_index)
    @project_index = project_index
  end

  def observes_definition_of?(node)
    node.class_type? && (dynamic_superclass?(node) || observable?(superclass_name_of(node)))
  end

  def observable?(superclass_name = "Object")
    class_method_dispatch.customized?(METHOD, receiver: superclass_name, public_call: false)
  end

  private
    attr_reader :project_index

    def dynamic_superclass?(node)
      node.parent_class && !node.parent_class.const_type?
    end

    def class_method_dispatch
      RuboCop::Callbacksystems::ProjectIndex::ClassMethodDispatch.for(project_index)
    end

    def superclass_name_of(node)
      if node.parent_class
        RuboCop::Callbacksystems::ProjectIndex::MutationOwners.new(project_index).names_for(node.parent_class).first ||
          node.parent_class.const_name
      else
        "Object"
      end
    end
end

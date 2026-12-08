# Shares one declaration reader for the analyses a cop uses in a source investigation.
module RuboCop::Callbacksystems::ClassStructure::SourceAnalysis
  include RuboCop::Callbacksystems::ProjectIndex::Support

  def on_new_investigation
    super
    @declarations = @controller_hierarchy = @records = @definition_hooks = nil
    @source_project_index = index_for_source
  end

  private
    attr_reader :source_project_index

    def index_for_source
      if project_index_current?
        project_index
      elsif project_index && RuboCop::Callbacksystems::ProjectIndex::Freshness.reliable?(project_index)
        RuboCop::Callbacksystems::ProjectIndex::SourceView.for(project_index, source: processed_source)
      end
    end

    def records
      @records ||= RuboCop::Callbacksystems::ClassStructure::RecordReferences.new(declarations)
    end

    def declarations
      @declarations ||= RuboCop::Callbacksystems::ClassStructure::Declarations.new \
        processed_source.ast, project_index: source_project_index
    end

    def definition_hooks
      @definition_hooks ||= RuboCop::Callbacksystems::ClassStructure::DefinitionHooks.new \
        declarations, project_index: source_project_index, root: processed_source.ast,
        project_unresolved: project_unresolved?
    end

    def project_unresolved?
      project_index && !source_project_index
    end

    def source_project_index_complete?
      source_project_index && RuboCop::Callbacksystems::ProjectIndex::Reading.for(source_project_index).complete?
    end

    def controller_code?(node)
      controller_owner?(enclosing_class_or_module_of(node))
    end

    def controller_owner?(owner)
      controller_hierarchy.includes_class?(owner) || controller_hierarchy.includes_mixin?(owner)
    end

    def controller_hierarchy
      @controller_hierarchy ||= RuboCop::Callbacksystems::ClassStructure::ControllerHierarchy.new(declarations)
    end
end

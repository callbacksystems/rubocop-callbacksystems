module RuboCop::Callbacksystems::ProjectIndex::Support
  include RuboCop::Cop::ProjectIndexHelp

  def external_dependency_checksum
    RuboCop::Callbacksystems::ProjectIndex::Reading.for(project_index).checksum if project_index
  end

  private
    def project_index_complete?
      project_index_current? && RuboCop::Callbacksystems::ProjectIndex::Reading.for(project_index).complete?
    end

    def project_index_current?
      project_index && RuboCop::Callbacksystems::ProjectIndex::Freshness.reliable?(project_index) &&
        source_matches_index?
    end

    def source_matches_index?
      if RuboCop::Callbacksystems::ProjectIndex::Freshness.source_for(project_index, processed_source.file_path)
        RuboCop::Callbacksystems::ProjectIndex::Freshness.current_source?(project_index, processed_source)
      else
        source_matches_disk?
      end
    end

    def source_matches_disk?
      RuboCop::Callbacksystems::ProjectIndex::SourceFile::Match.for(processed_source)
    end

    def confined_declaration_of(nested_class)
      resolve_constant_in_index(nested_class.identifier).then do |declaration|
        declaration if confined_to_current_file?(declaration, nested_class:)
      end
    end

    def confined_to_current_file?(declaration, nested_class:)
      declaration.is_a?(Rubydex::Class) && project_declaration_reliable?(declaration) &&
        definitions_in_other_files(declaration.definitions).empty? && declaration.definitions.one? &&
        project_reflection.class_uses_known?(declaration) &&
        RuboCop::Callbacksystems::ProjectIndex::ConfinementCache
          .for(nested_class, declaration:, project_index:).confined?
    end

    def project_declaration_reliable?(declaration)
      !project_index_diagnostics.within_definitions?(
        declaration.definitions,
        named: [ "InvalidMethodVisibility" ]
      )
    end

    def project_index_diagnostics
      RuboCop::Callbacksystems::ProjectIndex::Diagnostics.for(project_index)
    end

    def project_reflection
      RuboCop::Callbacksystems::ProjectIndex::Reflection.for(project_index)
    end

    def project_inheritance_hooks
      RuboCop::Callbacksystems::ProjectIndex::InheritanceHooks.for(project_index)
    end
end

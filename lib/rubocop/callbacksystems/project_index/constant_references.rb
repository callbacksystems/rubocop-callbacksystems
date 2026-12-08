# Resolved constant references from Rubydex, indexed once by their exact source location so AST readers can ask which
# declaration a constant names without rebuilding or walking the project graph.
class RuboCop::Callbacksystems::ProjectIndex::ConstantReferences
  extend RuboCop::Callbacksystems::ProjectIndex::Cache

  def within(processed_source)
    Source.new \
      project_index,
      references_by_location,
      RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(processed_source.file_path).uri
  end

  private
    attr_reader :project_index

    def initialize(project_index)
      @project_index = project_index
    end

    def references_by_location
      @references_by_location ||= project_index.constant_references.grep(Rubydex::ResolvedConstantReference)
        .group_by { RuboCop::Callbacksystems::ProjectIndex::Location.for_rubydex(it.location) }
    end

    # The references and resolver belonging to one source file.
    class Source
      include RuboCop::Cop::ProjectIndexHelp

      def initialize(project_index, references_by_location, uri)
        @project_index = project_index
        @references_by_location = references_by_location
        @uri = uri
      end

      def referenced_declaration_for(constant_node)
        if singleton_scope_at?(constant_node)
          declaration_named(constant_node.source, beside: constant_node)
        else
          declarations_at(constant_node.loc.name).grep_v(Rubydex::SingletonClass)
            .uniq(&:name).then { it.first if it.one? }
        end
      end

      def declaration_named(name, beside:)
        name = name.to_s
        query = if name.start_with?("::")
          Resolution.new(name, [])
        elsif (scopes = scopes_open_at(beside)).any?(&:sclass_type?)
          ScopedResolution.new(name, declarations_of(scopes))
        else
          Resolution.new(name, lexical_nesting_of(beside))
        end

        resolutions.fetch(query) { resolutions[query] = query.declaration_in(project_index) }
      end

      def lexical_declarations_at(node)
        declarations_of(scopes_open_at(node))
      end

      private
        attr_reader :project_index, :references_by_location, :uri

        def singleton_scope_at?(node)
          scopes_open_at(node).any?(&:sclass_type?)
        end

        def scopes_open_at(node)
          node.each_ancestor(:class, :module, :sclass).select do |scope|
            scope.body&.then { it.equal?(node) || it.source_range.contains?(node.source_range) }
          end
        end

        def declarations_of(scopes)
          scopes.map do |scope|
            if scope.sclass_type?
              singleton_opened_by(scope)
            else
              declaration_named(scope.identifier.source, beside: scope.identifier)
            end
          end
        end

        def singleton_opened_by(scope)
          RuboCop::Callbacksystems::ProjectIndex::Ancestry.for(project_index).singleton_opened_at \
            RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(scope.source_range, uri:)
        end

        def resolutions
          @resolutions ||= {}
        end

        def declarations_at(range)
          location = RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(range, uri:)
          references_by_location.fetch(location) { [] }.map(&:declaration)
        end

        class Resolution < Data.define(:name, :nesting)
          def declaration_in(project_index)
            segments.drop(1).reduce(first_segment_in(project_index)) do |declaration, segment|
              declaration.find_member(segment) if declaration.is_a?(Rubydex::Namespace)
            end
          rescue
            nil
          end

          private
            def segments
              name.delete_prefix("::").split("::")
            end

            def first_segment_in(project_index)
              project_index.resolve_constant(segments.first, nesting)
            end
        end

        class ScopedResolution < Resolution
          private
            def first_segment_in(_project_index)
              if nesting.all?
                nesting.find { it.member(segments.first) }&.member(segments.first) ||
                  nesting.first.find_member(segments.first)
              end
            end
        end
    end
end

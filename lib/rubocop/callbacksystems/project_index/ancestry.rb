# Resolves indexed ancestry links, retaining the full constant spelling when the index leaves a link unresolved.
class RuboCop::Callbacksystems::ProjectIndex::Ancestry
  extend RuboCop::Callbacksystems::ProjectIndex::Cache
  include RuboCop::Callbacksystems::Helpers

  def initialize(project_index)
    @project_index = project_index
    @constants_by_uri = {}
  end

  def resolved?(ancestors)
    ancestors.all? do |ancestor|
      ancestor.definitions.all? do |definition|
        references_of(definition).all? do |reference|
          !reference.is_a?(Rubydex::UnresolvedConstantReference) || (block_given? && yield(name_of(reference)))
        end
      end
    end
  end

  def indexes_mixins?(arguments)
    arguments.all? do |argument|
      indexed_mixin_locations.include?(RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(argument.source_range))
    end
  end

  def indexes_superclass?(location)
    indexed_superclass_locations.include?(location)
  end

  def singleton_opened_at(location)
    singletons_by_location[location]
  end

  private
    attr_reader :project_index, :constants_by_uri

    def references_of(definition)
      mixin_references_of(definition) + superclass_references_of(definition)
    end

    def mixin_references_of(definition)
      definition.respond_to?(:mixins) ? definition.mixins.map(&:constant_reference) : []
    end

    def superclass_references_of(definition)
      definition.is_a?(Rubydex::ClassDefinition) ? [ definition.superclass ] : []
    end

    def name_of(reference)
      location = reference.location
      constants_by_uri[location.uri] ||= names_at(location)
      constants_by_uri.fetch(location.uri)[RuboCop::Callbacksystems::ProjectIndex::Location.for_rubydex(location)]
    end

    def names_at(location)
      if location.uri.start_with?(RuboCop::Cop::ProjectIndexHelp::FILE_URI_PREFIX)
        ast = RuboCop::Callbacksystems::Source::FileAst.ast \
          location.to_file_path, project_index:, ruby_version: RUBY_VERSION.to_f
        nodes_in(ast, :const).to_h do |node|
          [
            RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(node.source_range, uri: location.uri),
            unrooted_constant_name_of(node)
          ]
        end
      else
        {}
      end
    end

    def indexed_mixin_locations
      @indexed_mixin_locations ||= definitions.flat_map { mixin_references_of(it) }
        .to_set { RuboCop::Callbacksystems::ProjectIndex::Location.for_rubydex(it.location) }
    end

    def definitions
      project_index.declarations.lazy.grep(Rubydex::Namespace).flat_map { it.definitions.to_a }
    end

    def indexed_superclass_locations
      @indexed_superclass_locations ||= definitions.flat_map { superclass_references_of(it) }.compact
        .to_set { RuboCop::Callbacksystems::ProjectIndex::Location.for_rubydex(it.location) }
    end

    def singletons_by_location
      @singletons_by_location ||= project_index.declarations.grep(Rubydex::SingletonClass)
        .each_with_object({}) do |singleton, locations|
        singleton.definitions.each do |definition|
          locations[RuboCop::Callbacksystems::ProjectIndex::Location.for_rubydex(definition.location)] = singleton
        end
      end
    end
end

# Application changes that can replace the visibility modifiers called on a singleton class.
class RuboCop::Callbacksystems::ClassStructure::Visibility::Dispatch
  include RuboCop::Callbacksystems::Helpers

  EIGENCLASS_MUTATIONS = %i[ define_singleton_method extend ]

  def initialize(declarations, project_index:, root:, core_changes:)
    @declarations = declarations
    @project_index = project_index
    @root = root
    @core_changes = core_changes
  end

  def customized?(name, owner:)
    core_changes.changes?(name) || declarations.hierarchy_of(owner).any? { customized_for_owner?(name, owner: it) } ||
      indexed_dispatch?(name)
  end

  private
    attr_reader :declarations, :project_index, :root, :core_changes
    delegate :effects_in, to: RuboCop::Callbacksystems::Methods::EvaluatedDefinitions, private: true

    def customized_for_owner?(name, owner:)
      effects_by_owner.fetch(declarations.qualified_name_of(owner), []).any? { it.unqualified_change_to?([ name ]) }
    end

    def effects_by_owner
      @effects_by_owner ||= receiver_effects.group_by(&:first).transform_values { it.flat_map(&:last) }
    end

    def receiver_effects
      sites.filter_map do |site|
        if (owner = receiver_name_of(site))
          [ owner, effects_of(site) ]
        end
      end
    end

    def sites
      local = nodes_in(root, :sclass, :defs, :send, :csend)
      project_index ? local + IndexedSites.for(project_index).sites : local
    end

    def receiver_name_of(site)
      case site.type
      when :sclass then eigenclass_owner_of(site.identifier, at: site)
      when :defs then eigenclass_owner_of(site.receiver, at: site)
      else
        invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(site)
        eigenclass_owner_of(invocation.resolved_receiver, at: site) if invocation.method?(*EIGENCLASS_MUTATIONS)
      end
    end

    def eigenclass_owner_of(reference, at:)
      if (target = singleton_class_invocation_of(reference))
        RuboCop::Callbacksystems::ClassStructure::ClassReceiver
          .new(target.resolved_receiver, at: reference, declarations:).name
      elsif self_receiver?(reference)
        lexical_eigenclass_owner_of(reference || at, at:)
      end
    end

    def lexical_eigenclass_owner_of(origin, at:)
      section = at.each_ancestor(:sclass).first
      if section && self_preserved_between?(origin, boundary: section)
        RuboCop::Callbacksystems::ClassStructure::ClassReceiver.new(section.identifier, at: section, declarations:).name
      end
    end

    def effects_of(site)
      if site.sclass_type?
        effects_in(site.body)
      elsif (call = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(site))&.method?(:extend)
        extension_effects_of(call)
      else
        effects_in(site).map { it.with(receiver: nil) }
      end
    end

    def extension_effects_of(call)
      call.arguments.flat_map do |argument|
        mixins = declarations.definitions_of(argument).select(&:module_type?)
        if mixins.empty?
          [ RuboCop::Callbacksystems::Methods::EvaluatedDefinitions::Effect::OPAQUE ]
        else
          declarations.instance_owners_of(mixins, reopenings: true).flat_map { effects_in(it.body) }
        end
      end
    end

    def indexed_dispatch?(name)
      if project_index
        RuboCop::Callbacksystems::ProjectIndex::ClassMethodDispatch.for(project_index)
          .customized?(name, receiver: "Class", public_call: false)
      end
    end

    class IndexedSites
      extend RuboCop::Callbacksystems::ProjectIndex::Cache
      include RuboCop::Callbacksystems::Helpers

      MUTATION_REFERENCES = %i[ singleton_class define_singleton_method ]
      MUTATION_CALLS = EIGENCLASS_MUTATIONS | RuboCop::Callbacksystems::Methods::ReflectiveCall::REFLECTIVE_INVOCATIONS

      def initialize(project_index)
        @project_index = project_index
      end

      def sites
        @sites ||= source_paths.flat_map { sites_in(it) }
      end

      private
        attr_reader :project_index

        def source_paths
          (explicit_paths + lexical_paths).uniq
        end

        def explicit_paths
          project_index.method_references.filter_map do |reference|
            location = reference.location
            if MUTATION_REFERENCES.include?(method_name_of(reference)) && file_uri?(location.uri)
              location.to_file_path
            end
          end
        end

        def method_name_of(entry)
          entry.name.delete_suffix("()").to_sym
        end

        def file_uri?(uri)
          uri.start_with?(RuboCop::Cop::ProjectIndexHelp::FILE_URI_PREFIX)
        end

        def lexical_paths
          project_index.documents.filter_map do |document|
            if file_uri?(document.uri) && document.definitions.any?(Rubydex::SingletonClassDefinition)
              RuboCop::Callbacksystems::ProjectIndex::SourceFile.for_document(document).path
            end
          end
        end

        def sites_in(path)
          ast = RuboCop::Callbacksystems::Source::FileAst.ast(path, ruby_version: RUBY_VERSION.to_f, project_index:)
          nodes_in(ast, :sclass, :defs, :send, :csend).select do |node|
            !node.call_type? || MUTATION_CALLS.include?(node.method_name)
          end
        end
    end
end

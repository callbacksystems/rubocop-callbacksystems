# Explicit method changes contribute evidence by name and receiver. Read the source of index references because the
# index does not expose their arguments.
class RuboCop::Callbacksystems::ProjectIndex::MethodMutations
  extend RuboCop::Callbacksystems::ProjectIndex::Cache

  MUTATING_CALLS = RuboCop::Callbacksystems::Methods::Macros::METHOD_CHANGES.keys |
    RuboCop::Callbacksystems::Methods::Macros::EVALUATORS |
    RuboCop::Callbacksystems::Methods::Macros::REFLECTIVE_DISPATCH
  SOURCE_CALLS = MUTATING_CALLS | RuboCop::Callbacksystems::Methods::Macros::BOUND_METHOD_LOOKUPS

  def initialize(project_index)
    @project_index = project_index
    @owners = RuboCop::Callbacksystems::ProjectIndex::MutationOwners.new(project_index)
  end

  def possibly_defines?(name, owners:)
    effects_for(name, owners:).any? { it.kind == :installation }
  end

  def possibly_changes?(name, owners:, visibility: true, include_deferred_unbound: true)
    effects_for(name, owners:).any? do |entry|
      (visibility || entry.kind != :visibility) && (include_deferred_unbound || !entry.deferred_unbound)
    end
  end

  private
    Entry = Data.define(:name, :owner, :kind, :deferred_unbound)

    attr_reader :project_index, :owners

    def effects_for(name, owners:)
      mutations.lazy.select do |mutation|
        (mutation.name.nil? || mutation.name == name) && (mutation.owner.nil? || owners.include?(mutation.owner))
      end
    end

    def mutations
      @mutations ||= mutation_locations.uniq(&:uri).flat_map { mutations_in(it.to_file_path) }
    end

    def mutation_locations
      calls = project_index.method_references.filter_map do |reference|
        reference.location if SOURCE_CALLS.include?(reference.name.delete_suffix("()").to_sym)
      end
      definitions = project_index.diagnostics.filter_map do |diagnostic|
        diagnostic.location if diagnostic.rule.rule_name == "DynamicSingletonDefinition"
      end
      (calls + definitions).select { mutation_source?(it) }
    end

    def mutation_source?(location)
      location.uri.start_with?(RuboCop::Cop::ProjectIndexHelp::FILE_URI_PREFIX) &&
        !RuboCop::Callbacksystems::Rails::FrameworkMethods.installed&.source?(location)
    end

    def mutations_in(path)
      if (ast = RuboCop::Callbacksystems::Source::FileAst.ast(path, ruby_version: RUBY_VERSION.to_f, project_index:))
        ast.each_node(:send, :csend, :defs).select { relevant_node?(it) }.to_a.flat_map do |node|
          Mutation.new(node, owners:) { indexed_eval_source(it) }.entries
        end
      else
        [ Entry.new(nil, nil, :installation, false) ]
      end
    end

    def relevant_node?(node)
      if node.defs_type?
        !node.receiver.type?(:const, :self)
      else
        MUTATING_CALLS.include?(node.method_name) ||
          RuboCop::Callbacksystems::Methods::ReflectiveCall::METHOD_INVOCATIONS.include?(node.method_name)
      end
    end

    def indexed_eval_source(path)
      file = RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(path)
      if indexed_uris.include?(file.uri)
        RuboCop::Callbacksystems::ProjectIndex::Freshness.source_for(project_index, file.path) || file.source
      end
    end

    def indexed_uris
      @indexed_uris ||= project_index.documents.to_set(&:uri)
    end

    class Mutation
      include RuboCop::Callbacksystems::Helpers

      def initialize(node, owners:, &source_reader)
        @node = node
        @owners = owners
        @source_reader = source_reader
      end

      def entries
        if owned_by_evaluation?
          []
        elsif node.defs_type?
          entries_for(node.method_name, owner_names: owners.names_for(node.receiver))
        else
          call_entries
        end
      end

      private
        attr_reader :node, :owners, :source_reader

        def owned_by_evaluation?
          [ node, *node.each_ancestor.take_while { !lexical_definition?(it) } ].each_cons(2).any? do |child, ancestor|
            evaluated_body?(ancestor, child:)
          end
        end

        def evaluated_body?(ancestor, child:)
          any_block_type?(ancestor) && ancestor.body.equal?(child) &&
            RuboCop::Callbacksystems::Methods::Macros::EVALUATORS.include?(RuboCop::Callbacksystems::Methods::ReflectiveCall.new(ancestor.send_node).operation)
        end

        def entries_for(name, owner_names:, kind: :installation)
          owner_names.filter_map do |owner|
            if installation_possible?(name, owner:)
              Entry.new(name, owner, kind, !name && !owner && deferred_block?)
            end
          end
        end

        def installation_possible?(name, owner:)
          name || owner || enclosing_method_of(node).nil?
        end

        def deferred_block?
          node.each_ancestor(:any_block).any?
        end

        def call_entries
          if RuboCop::Callbacksystems::Methods::Macros::EVALUATORS.include?(invocation.operation)
            evaluation_entries
          elsif (kind = change_kind)
            entries_of_kind(kind, owner_names: receiver_names)
          elsif possible_reflective_change?
            possible_change_entries
          else
            []
          end
        end

        def invocation
          @invocation ||= RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node)
        end

        def evaluation_entries
          source = RuboCop::Callbacksystems::Methods::EvaluationSource.new(node, &source_reader).source
          RuboCop::Callbacksystems::Methods::EvaluatedDefinitions.new(node, source:).effects.flat_map do |effect|
            entries_for(effect.name, owner_names: evaluation_owners_of(effect), kind: effect.kind)
          end
        end

        def evaluation_owners_of(effect)
          receiver = effect.receiver
          if receiver
            node.block_literal? || absolute_constant?(receiver) ? owners.names_for(receiver) : [ nil ]
          else
            evaluation_receiver_names
          end
        end

        def absolute_constant?(receiver)
          receiver.const_type? && receiver.absolute?
        end

        def evaluation_receiver_names
          invocation.operation == :eval && explicit_binding? ? [ nil ] : receiver_names
        end

        def explicit_binding?
          invocation.arguments.second&.then { !it.nil_type? }
        end

        def receiver_names
          @receiver_names ||= owner_names_of(invocation.receiver)
        end

        def owner_names_of(receiver)
          if self_receiver?(receiver) || singleton_class_on_self?(receiver)
            implicit_receivers
          else
            owners.names_for(receiver)
          end
        end

        def implicit_receivers
          if (method = enclosing_method_of(node))
            receiver = singleton_receiver_of(method)
            receiver ? owners.names_for(receiver) : owners.callers_of(method)
          else
            owners.names_for(lexical_owner_identifier)
          end
        end

        def singleton_receiver_of(method)
          if method.defs_type? && !method.receiver.self_type?
            method.receiver
          elsif RuboCop::Callbacksystems::Methods::Domain.new(method).singleton?
            lexical_owner_identifier
          end
        end

        def lexical_owner_identifier
          container = enclosing_class_or_module_of(node)
          singleton = node.each_ancestor(:sclass, :class, :module).take_while { !it.equal?(container) }
            .find { !it.identifier.self_type? }

          (singleton || container)&.identifier
        end

        def change_kind
          RuboCop::Callbacksystems::Methods::Macros::METHOD_CHANGES[invocation.operation]
        end

        def entries_of_kind(kind, owner_names:)
          names = if kind == :installation
            [ invocation.installed_name ]
          else
            invocation.arguments.map { literal_method_name_of(it) }
          end
          names.flat_map { entries_for(it, owner_names:, kind:) }
        end

        def possible_reflective_change?
          invocation.operation.nil? ||
            RuboCop::Callbacksystems::Methods::ReflectiveCall::METHOD_INVOCATIONS.include?(node.method_name)
        end

        def possible_change_entries
          boundary = node.each_ancestor(:any_def, :sclass, :class, :module).first
          RuboCop::Callbacksystems::Methods::Macros::METHOD_CHANGES.flat_map do |operation, kind|
            receivers = invocation.possible_receivers_for(operation, boundary:)
            entries_of_kind(kind, owner_names: receivers.flat_map { owner_names_of(it) })
          end.uniq
        end
    end
end

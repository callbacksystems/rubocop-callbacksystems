# Writes and reflective uses missing from the index's ordinary constant references.
class RuboCop::Callbacksystems::ProjectIndex::Reflection
  extend RuboCop::Callbacksystems::ProjectIndex::Cache
  include RuboCop::Callbacksystems::Helpers

  WRITES = %i[ const_set remove_const autoload ]
  NAMED_LOOKUPS = %i[ const_get const_defined? ]
  ROOT_LOOKUPS = %i[ constantize safe_constantize ]
  LOOKUPS = NAMED_LOOKUPS | ROOT_LOOKUPS | [ :constants ]
  ENUMERATIONS = %i[ descendants subclasses each_object ]
  OBJECT_LOADERS = %i[ load restore unsafe_load unsafe_load_file ]
  LOOKUP_ACCESSORS = %i[ method public_method ]
  ALIASED_WRITES = WRITES | RuboCop::Callbacksystems::Methods::Macros::EVALUATORS |
    RuboCop::Callbacksystems::Methods::Macros::REFLECTIVE_DISPATCH
  OPERATIONS = WRITES | LOOKUPS | ENUMERATIONS | OBJECT_LOADERS | LOOKUP_ACCESSORS |
    RuboCop::Callbacksystems::Methods::Macros::EVALUATORS |
    RuboCop::Callbacksystems::Methods::Macros::REFLECTIVE_DISPATCH |
    RuboCop::Callbacksystems::Methods::Macros::MIXIN_OPERATIONS

  class << self
    def constant_lookup_of(call)
      invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(call)
      invocation if invocation&.method?(*LOOKUPS)
    end
  end

  def initialize(project_index, root: nil)
    @project_index = project_index
    @root = root
    @owners = RuboCop::Callbacksystems::ProjectIndex::MutationOwners.new(project_index)
  end

  def class_uses_known?(declaration)
    effects.none? { it.could_use?(declaration) }
  end

  # A load outside the index leaves the dependencies unknown even when the indexed effects are empty.
  def dependency_evidence(nodes, source:, names: [])
    uri = RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(source.file_path).uri
    ranges = nodes.map { RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(it.source_range, uri:) }
    if effects.any? { |effect| ranges.any? { effect.inside?(it) } }
      :reflection
    else
      external_dependency_evidence(nodes, names:)
    end
  end

  def lookup_known?(names, scopes:, first_components:)
    if scopes.all?
      ancestors = (scopes.first || project_index["Object"]).ancestors.to_a
      ancestry_known?(ancestors, scopes:) &&
        bindings_known?(names + first_components + names_in(scopes + ancestors, components: first_components))
    end
  end

  def bindings_known?(names, except: [])
    effects.none? do |effect|
      effect.write? && names.any? { effect.target.contains?(it) } &&
        !effect.located_in?(except)
    end
  end

  def singleton_ancestry_known?(owners, except: [], include_deferred_unbound: true)
    effects.none? do |effect|
      effect.singleton_ancestry_of?(owners, include_deferred_unbound:) && !effect.located_in?(except)
    end
  end

  def instance_ancestry_known?(ancestors)
    effects.none? { it.ancestry_of?(ancestors) }
  end

  private
    attr_reader :project_index, :root, :owners

    def effects
      @effects ||= root ? root_effects : indexed_effects
    end

    def root_effects
      expressions_in(root, uri: root_uri, dynamic_ancestors: Set.new)
    end

    def expressions_in(root, uri:, dynamic_ancestors:)
      nodes_in(root, :send, :csend, :const, :casgn, :class, :alias).flat_map do |node|
        Expression.new(node, uri:, owners:, dynamic_ancestors:).effects
      end
    end

    def root_uri
      RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(root.source_range.source_buffer.name).uri
    end

    def indexed_effects
      project_index.documents.select { it.uri.start_with?(RuboCop::Cop::ProjectIndexHelp::FILE_URI_PREFIX) }
        .flat_map { effects_in(it) }
    end

    def effects_in(document)
      file = RuboCop::Callbacksystems::ProjectIndex::SourceFile.for_document(document)
      source = RuboCop::Callbacksystems::ProjectIndex::Freshness.source_for(project_index, file.path) ||
        File.binread(file.path)
      if dynamic_references.include?(document.uri) || operation_pattern.match?(source)
        effects_at(file, source:)
      else
        []
      end
    rescue SystemCallError, EncodingError
      [ Effect.new(:unknown, Target.new(nil, nil), nil) ]
    end

    def dynamic_references
      @dynamic_references ||= diagnostics.named("DynamicAncestor", "DynamicConstantReference")
        .to_set { it.location.uri }
    end

    def diagnostics
      RuboCop::Callbacksystems::ProjectIndex::Diagnostics.for(project_index)
    end

    def operation_pattern
      @operation_pattern ||= /(?<!\w)#{Regexp.union(*OPERATIONS.map(&:to_s), /alias(?:_method)?/)}(?!\w)/
    end

    def effects_at(file, source:)
      parsed = RuboCop::AST::ProcessedSource.new(source.dup.force_encoding("UTF-8"), RUBY_VERSION.to_f, file.path)
      if parsed.valid_syntax?
        expressions_in(parsed.ast, uri: file.uri, dynamic_ancestors: dynamic_ancestors.fetch(file.uri, Set.new))
      else
        [ Effect.new(:unknown, Target.new(nil, nil), nil) ]
      end
    end

    def dynamic_ancestors
      @dynamic_ancestors ||= diagnostics.named("DynamicAncestor").group_by { it.location.uri }
        .transform_values { |entries| entries.to_set { RuboCop::Callbacksystems::ProjectIndex::Location.for_rubydex(it.location) } }
    end

    def external_dependency_evidence(nodes, names:)
      relevant = effects.select { |effect| names.any? { effect.target.contains?(it) } }
      load_invocations.from(nodes).lazy.filter_map do |invocation|
        if invocation.unresolved_load?
          :unresolved_load
        elsif invocation.reaches?(relevant)
          :reflection
        end
      end.first || :known
    end

    def load_invocations
      @load_invocations ||= LoadInvocations.new(project_index, autoload_names:, owners:)
    end

    def autoload_names
      effects.select { it.kind == :autoload }.to_set { it.target.name }
    end

    def ancestry_known?(ancestors, scopes:)
      singletons = (scopes + ancestors).grep(Rubydex::SingletonClass).map(&:attached_class)
      instance_ancestry_known?(ancestors + singletons) &&
        (singletons.empty? || singleton_ancestry_known?(singletons.to_set(&:name)))
    end

    def names_in(namespaces, components:)
      namespaces.reject { it.name == "Object" }.flat_map do |namespace|
        components.map { "#{namespace.name}::#{it}" }
      end
    end

    # Follows method calls and Ruby source loads reachable from a class body.
    class LoadInvocations
      LoadedFile = Data.define(:locations, :calls)

      def initialize(project_index, autoload_names:, owners:)
        @project_index = project_index
        @autoload_names = autoload_names
        @owners = owners
        @ranges_by_selector = {}
        @calls_by_range = {}
        @files_by_path = {}
      end

      def from(nodes)
        pending = nodes.flat_map { calls_in(execution_of(it)) }
        seen = Set.new
        Enumerator.new do |invocations|
          until pending.empty?
            if (invocation = invocation_of(pending.pop, seen:))
              invocations << invocation
              pending.concat(calls_after(invocation))
            end
          end
        end
      end

      private
        attr_reader :project_index, :autoload_names, :owners, :ranges_by_selector, :calls_by_range, :files_by_path

        def calls_in(nodes)
          nodes.flat_map do |node|
            if node.call_type?
              calls_at(node)
            elsif node.const_type? && autoloaded_name?(node.short_name.to_s)
              [ autoload_call ]
            else
              []
            end
          end
        end

        def calls_at(node)
          invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node)
          call = Call.new(selector: invocation.operation, kernel_load_kind: kernel_load_kind_of(invocation))
          call = call.with(path: relative_loads.literal_required_path(node)) if call.require?
          [ call ].tap do |calls|
            calls << Call.new(selector: :call) if node.last_argument&.block_pass_type? && invocation.with_block?
          end
        end

        def kernel_load_kind_of(invocation)
          RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.kind_of(invocation, owners:)
        end

        def relative_loads
          RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(project_index)
        end

        def autoloaded_name?(name)
          autoload_names.include?(nil) || autoload_names.include?(name)
        end

        def autoload_call
          Call.new(selector: :autoload, autoloading: true)
        end

        def execution_of(node)
          RuboCop::Callbacksystems::Execution::Immediate.new \
            node, follow_conditions: true, class_bodies: true, follow_callables: true
        end

        def invocation_of(call, seen:)
          if seen.add?(call)
            Invocation.new(call, ranges_for(call.selector), loaded_file_at(call.path))
          end
        end

        def ranges_for(selector)
          ranges_by_selector[selector] ||= methods_by_selector.fetch(selector, []).flat_map do |method|
            method.definitions.map { RuboCop::Callbacksystems::ProjectIndex::Location.for_rubydex(it.location) }
          end
        end

        def methods_by_selector
          @methods_by_selector ||= project_index.declarations.grep(Rubydex::Method).group_by do |method|
            method.name.rpartition("#").last.delete_suffix("()").to_sym
          end
        end

        def loaded_file_at(path)
          if path
            files_by_path.fetch(path) { files_by_path[path] = read_file_at(path) }
          end
        end

        def read_file_at(path)
          source = source_at(path)
          if source&.valid_syntax?
            nodes = execution_of(source.ast).to_a
            LoadedFile.new(locations_of(nodes, path:), calls_in(nodes))
          end
        end

        def source_at(path)
          RuboCop::Callbacksystems::Source::FileAst.processed_source \
            path, ruby_version: RUBY_VERSION.to_f, project_index:
        end

        def locations_of(nodes, path:)
          uri = RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(path).uri
          nodes.to_set { RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(it.source_range, uri:) }
        end

        def calls_after(invocation)
          invocation.implicit_calls + invocation.ranges.flat_map { calls_within(it) }
        end

        def calls_within(range)
          calls_by_range[range] ||= method_calls_within(range).tap do |calls|
            calls << autoload_call if autoload_within?(range)
          end
        end

        def method_calls_within(range)
          references_by_file.fetch(range.uri, []).filter_map do |reference|
            if range.covers?(RuboCop::Callbacksystems::ProjectIndex::Location.for_rubydex(reference.location))
              Call.new(selector: reference.name.delete_suffix("()").to_sym)
            end
          end.uniq
        end

        def references_by_file
          @references_by_file ||= project_index.method_references.group_by { it.location.uri }
        end

        def autoload_within?(range)
          !autoload_names.empty? && autoload_reads_by_file.fetch(range.uri, []).any? do |reference|
            range.covers?(RuboCop::Callbacksystems::ProjectIndex::Location.for_rubydex(reference.location))
          end
        end

        def autoload_reads_by_file
          @autoload_reads_by_file ||= project_index.constant_references.select { autoloaded_name?(short_name_of(it)) }
            .group_by { it.location.uri }
        end

        def short_name_of(reference)
          name = reference.is_a?(Rubydex::ResolvedConstantReference) ? reference.declaration.name : reference.name
          name.split("::").last
        end

        class Call < Data.define(:selector, :path, :kernel_load_kind, :autoloading)
          def initialize(selector:, path: nil, kernel_load_kind: possible_load_kind_for(selector), autoloading: false)
            super
          end

          def file_load?
            autoloading || kernel_load_kind.present?
          end

          def require?
            kernel_load_kind == :require
          end

          private
            def possible_load_kind_for(selector)
              RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.kind_for(selector, kernel_receiver: true)
            end
        end

        class Invocation < Data.define(:call, :ranges, :loaded_file)
          INDIRECT_SELECTORS = RuboCop::Callbacksystems::Methods::ReflectiveCall::REFLECTIVE_INVOCATIONS |
            RuboCop::Callbacksystems::Methods::Macros::MIXIN_OPERATIONS |
            RuboCop::Callbacksystems::Methods::Macros::EVALUATORS

          def reaches?(effects)
            effects.any? { reaches_effect?(it) }
          end

          def unresolved_load?
            call.file_load? && loaded_file.nil?
          end

          def implicit_calls
            if loaded_file
              loaded_file.calls
            elsif call.selector == :new
              [ Call.new(selector: :initialize) ]
            else
              []
            end
          end

          private
            def reaches_effect?(effect)
              file_effect?(effect) || (indirect? && effect.deferred) || ranges.any? { effect.inside?(it) }
            end

            def file_effect?(effect)
              loaded_file&.then { it.locations.include?(effect.location) }
            end

            def indirect?
              call.selector.nil? || INDIRECT_SELECTORS.include?(call.selector)
            end
        end
    end

    # A target has an optional receiver namespace and an optional constant suffix. The empty namespace denotes Object.
    class Target < Data.define(:owner, :name)
      class << self
        def in_namespace(owner, name:)
          new(owner == "Object" ? "" : owner, name)
        end
      end

      def contains?(qualified_name)
        if owner
          within_namespace?(qualified_name)
        else
          name.nil? || "::#{qualified_name}::".include?("::#{name}::")
        end
      end

      private
        def within_namespace?(qualified_name)
          prefix = [ owner.presence, name ].compact.join("::")
          prefix.empty? || qualified_name == prefix || qualified_name.start_with?("#{prefix}::")
        end
    end

    class Effect < Data.define(:kind, :target, :location, :deferred)
      def initialize(kind:, target:, location:, deferred: false)
        super
      end

      def write?
        %i[ write autoload unknown ].include?(kind)
      end

      def could_use?(declaration)
        case kind
        when :ancestry, :singleton_ancestry then false
        when :descendants then declaration.ancestors.any? { target.contains?(it.name) }
        else target.contains?(declaration.name)
        end
      end

      def ancestry_of?(ancestors)
        kind == :ancestry && ancestors.any? { target.name.nil? || target.name == it.name }
      end

      def singleton_ancestry_of?(owners, include_deferred_unbound:)
        if kind == :singleton_ancestry
          target.name.nil? ? include_deferred_unbound || !deferred : owners.include?(target.name)
        end
      end

      def located_in?(ranges)
        location && ranges.any? { it.covers?(location) }
      end

      def inside?(range)
        !location || range.covers?(location)
      end
    end

    class Expression
      include RuboCop::Callbacksystems::Helpers

      def initialize(node, uri:, owners:, dynamic_ancestors:)
        @node = node
        @uri = uri
        @owners = owners
        @dynamic_ancestors = dynamic_ancestors
      end

      def effects
        found = if (aliasing = alias_effect)
          [ aliasing ]
        elsif node.call_type?
          call_effects
        elsif node.type?(:const, :casgn)
          dynamic_reference
        elsif node.class_type?
          dynamic_parent
        else
          []
        end
        found.map do |effect|
          node.each_ancestor(:any_def, :any_block).any? ? effect.with(deferred: true) : effect
        end
      end

      private
        attr_reader :node, :uri, :owners, :dynamic_ancestors

        def alias_effect
          arguments = method_alias_arguments_of(node) { true }
          if arguments && !arguments.first.gvar_type?
            selectors = RuboCop::Callbacksystems::Methods::ReflectiveCall.selectors_in \
              ALIASED_WRITES | LOOKUPS, argument: arguments.last
            kind = alias_effect_kind(selectors)
            Effect.new(kind, Target.new(nil, nil), location_of(node)) if kind
          end
        end

        def alias_effect_kind(selectors)
          if selectors.intersect?(ALIASED_WRITES)
            :write
          elsif selectors.any?
            :use
          end
        end

        def location_of(node)
          RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(node.source_range, uri:)
        end

        def call_effects
          if OPERATIONS.include?(node.method_name) ||
              RuboCop::Callbacksystems::Methods::ReflectiveCall::METHOD_INVOCATIONS.include?(node.method_name)
            CallEffects.new(node, owners:, location: location_of(node)).effects
          else
            []
          end
        end

        def dynamic_reference
          namespace = node.children.first
          if namespace && !namespace.type?(:const, :cbase)
            name = node.children.second.to_s
            if node.casgn_type? || definition_identifier?(node)
              owners.names_for(namespace).map { Effect.new(:write, Target.in_namespace(it, name:), location_of(node)) }
            else
              [ Effect.new(:use, Target.new(nil, name), location_of(node)) ]
            end
          else
            []
          end
        end

        def dynamic_parent
          if node.parent_class
            parent = CallEffects.new(node.parent_class, owners:, location: location_of(node.parent_class))
            parent_effects(parent)
          else
            []
          end
        end

        def parent_effects(parent)
          uses = parent_uses(parent)
          uncertain_parent?(parent) ? uses + ancestry_effects(parent.location) : uses
        end

        def parent_uses(parent)
          if parent.constant_lookup?
            parent.effects
          elsif dynamic_ancestors.include?(parent.location)
            [ unknown_parent_at(parent.location) ]
          else
            []
          end
        end

        def unknown_parent_at(location)
          Effect.new(:use, Target.new(nil, nil), location)
        end

        def uncertain_parent?(parent)
          dynamic_ancestors.include?(parent.location) ||
            (parent.constant_lookup? && !owners.indexes_superclass?(parent.location))
        end

        def ancestry_effects(location)
          owners.names_for(node.identifier).map { Effect.new(:ancestry, Target.new("", it), location) }
        end
    end

    class CallEffects
      include RuboCop::Callbacksystems::Helpers

      attr_reader :location

      def initialize(node, owners:, location:)
        @node = node
        @owners = owners
        @location = location
        @invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node) if node.call_type?
      end

      def effects
        case operation
        when :autoload then named_effects(:autoload)
        when *WRITES then named_effects(:write)
        when *NAMED_LOOKUPS then lookup_effects
        when :constants then enumeration_effects
        when *ROOT_LOOKUPS then [ effect(:use, Target.new("", literal_path(invocation.resolved_receiver))) ]
        else runtime_effects
        end
      end

      def constant_lookup?
        operation == :const_get || ROOT_LOOKUPS.include?(operation)
      end

      private
        attr_reader :node, :owners, :invocation

        def operation
          invocation&.operation
        end

        def named_effects(kind)
          name = literal_path(invocation.first_argument)
          receiver_names.map { effect(kind, Target.in_namespace(it, name:)) }
        end

        def literal_path(argument)
          if argument&.type?(:sym, :str)
            name = argument.value.to_s.delete_prefix("::")
            name if name.match?(/\A[A-Z]\w*(?:::[A-Z]\w*)*\z/)
          end
        rescue ArgumentError
          nil
        end

        def receiver_names
          if invocation.on_self?
            implicit_receiver_names
          else
            owners.names_for(invocation.receiver)
          end
        end

        def implicit_receiver_names
          if enclosing_method_of(node)
            [ nil ]
          elsif evaluation_block
            owners.names_for(evaluation_block.receiver)
          else
            lexical_receiver_names
          end
        end

        def evaluation_block
          node.each_ancestor(:any_block).find { RuboCop::Callbacksystems::Methods::Macros::SELF_REBINDING.include?(it.method_name) }
        end

        def lexical_receiver_names
          owner = enclosing_class_or_module_of(node)
          owner ? owners.names_for(owner.identifier) : [ "Object" ]
        end

        def effect(kind, target = Target.new(nil, nil))
          Effect.new(kind, target, location)
        end

        def lookup_effects
          argument = invocation.first_argument
          if rooted?(argument)
            [ effect(:use, Target.new("", literal_path(argument))) ]
          elsif invocation.arguments.second&.false_type?
            named_effects(:use)
          else
            [ effect(:use, Target.new(nil, literal_path(argument))) ]
          end
        end

        def rooted?(argument)
          argument&.type?(:str, :sym) && argument.value.to_s.start_with?("::")
        end

        def enumeration_effects
          invocation.first_argument&.false_type? ? namespace_effects(:use) : [ effect(:use) ]
        end

        def namespace_effects(kind)
          receiver_names.map { effect(kind, Target.in_namespace(it, name: nil)) }
        end

        def runtime_effects
          case operation
          when :descendants, :subclasses then namespace_effects(:descendants)
          when :each_object then [ effect(:use) ]
          when *OBJECT_LOADERS then loader_effects
          when *RuboCop::Callbacksystems::Methods::Macros::MIXIN_OPERATIONS then mixin_operation_effects(operation)
          when *RuboCop::Callbacksystems::Methods::Macros::EVALUATORS then evaluation_effects
          else indirect_effects
          end
        end

        def loader_effects
          if %i[ unsafe_load unsafe_load_file ].include?(operation) || marshal_receiver?
            [ effect(:unknown) ]
          else
            []
          end
        end

        def marshal_receiver?
          marshal_name?(node.receiver) || receiver_names.include?("Marshal")
        end

        def marshal_name?(receiver)
          unrooted_constant_name_of(RuboCop::Callbacksystems::Execution::LocalValue.resolve(receiver)) == "Marshal"
        end

        def mixin_operation_effects(selector)
          case selector
          when :extend then extension_effects
          when *RuboCop::Callbacksystems::Methods::Macros::INSTANCE_MIXINS then mixin_effects
          else mixin_hook_effects(extension: selector == RuboCop::Callbacksystems::Methods::Macros::EXTENSION_HOOK)
          end
        end

        def extension_effects
          indexed_mixin? ? [] : singleton_ancestry_effects
        end

        def indexed_mixin?
          direct_mixin_call? && owners.indexes_mixins?(invocation.arguments)
        end

        def direct_mixin_call?
          if direct_selector? && invocation.on_self?
            scope = node.each_ancestor(:class, :module, :sclass).first
            self_preserved_between?(node, boundary: scope)
          end
        end

        def direct_selector?
          operation && node.method?(operation)
        end

        def singleton_ancestry_effects(names = receiver_names)
          names.map { effect(:singleton_ancestry, Target.new("", it)) }
        end

        def mixin_effects
          singleton = SingletonMixin.new(node, invocation:, owners:, indexed: indexed_mixin?)
          if singleton.present?
            singleton_ancestry_effects(singleton.unindexed_names { receiver_names })
          elsif indexed_mixin?
            []
          else
            instance_ancestry_effects(receiver_names)
          end
        end

        def instance_ancestry_effects(names)
          names.map { effect(:ancestry, Target.new("", it)) }
        end

        def mixin_hook_effects(extension:)
          target = invocation.first_argument
          names = owners.names_for(target)
          if extension || singleton_class_invocation_of(target)
            singleton_ancestry_effects(names)
          elsif names.include?(nil)
            instance_ancestry_effects(names) + singleton_ancestry_effects(names)
          else
            instance_ancestry_effects(names)
          end
        end

        def evaluation_effects
          simple_evaluation? ? namespace_effects(:use) : [ effect(:unknown) ]
        end

        def simple_evaluation?
          node.block_literal? && statements_in(node.parent.body).all? do |statement|
            statement.type?(:def, :alias) || (statement.defs_type? && statement.receiver.self_type?)
          end
        end

        def indirect_effects
          if operation.nil?
            unresolved_dispatch_effects
          elsif LOOKUP_ACCESSORS.include?(operation)
            accessor_effects
          else
            []
          end
        end

        def unresolved_dispatch_effects
          selectors = invocation.selectors_in(OPERATIONS)
          mixins = possible_mixins_in(selectors)
          mixins.flat_map { mixin_operation_effects(it) } + remaining_dispatch_effects(selectors - mixins)
        end

        def possible_mixins_in(selectors)
          invocation.arguments.empty? ? [] : selectors & RuboCop::Callbacksystems::Methods::Macros::MIXIN_OPERATIONS
        end

        def remaining_dispatch_effects(selectors)
          (selectors - WRITES - NAMED_LOOKUPS).any? ? [ effect(:unknown) ] : constant_dispatch_effects(selectors)
        end

        def constant_dispatch_effects(selectors)
          writes = selectors.intersect?(WRITES) ? named_effects(:write) : []
          reads = selectors.intersect?(NAMED_LOOKUPS) ? lookup_effects : []
          writes + reads
        end

        def accessor_effects
          selectors = invocation.selectors_in(OPERATIONS, argument: invocation.first_argument)
          if selectors.excluding(:extend).any?
            [ effect(:unknown) ]
          elsif selectors.include?(:extend)
            singleton_ancestry_effects
          else
            []
          end
        end

        # Separates singleton mixins Ruby can resolve from attachments the index can prove.
        class SingletonMixin
          include RuboCop::Callbacksystems::Helpers

          def initialize(node, invocation:, owners:, indexed:)
            @node = node
            @invocation = invocation
            @owners = owners
            @indexed = indexed
          end

          def present?
            invocation.on_self? ? singleton_scope.present? : singleton_class_receiver?
          end

          def unindexed_names
            if indexed?
              []
            elsif (identifier = explicit_attachment)
              identifier.const_type? ? [ owners.declared_name_for(identifier) ] : owners.names_for(identifier)
            else
              yield
            end
          end

          private
            attr_reader :node, :invocation, :owners, :indexed

            def singleton_scope
              scope = node.each_ancestor(:class, :module, :sclass).first
              scope if scope&.sclass_type? && self_preserved_between?(node, boundary: scope)
            end

            def singleton_class_receiver?
              singleton_class_invocation_of(invocation.receiver)
            end

            def indexed?
              invocation.on_self? && indexed && indexed_attachment?
            end

            def indexed_attachment?
              attachment = singleton_scope.identifier
              attachment.self_type? || (attachment.const_type? && owners.declared_name_for(attachment))
            end

            def explicit_attachment
              attachment = singleton_scope.identifier if invocation.on_self?
              attachment if attachment && !attachment.self_type?
            end
        end
    end
end

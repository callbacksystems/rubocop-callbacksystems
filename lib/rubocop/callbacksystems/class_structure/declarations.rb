# Finds class and module declarations of literal constants in the current source and in the project index.
class RuboCop::Callbacksystems::ClassStructure::Declarations
  include RuboCop::Callbacksystems::Helpers
  include RuboCop::Cop::ProjectIndexHelp

  delegate :indexed_definitions_of, :indexed_definitions_complete?, to: :indexed_definitions
  delegate :singleton_method_customized?, to: :singleton_dispatch
  delegate :concerns_of, :concern_applications_of, to: :concerns
  delegate :definitions, to: :local, prefix: true

  def initialize(root, project_index:)
    @root = root
    @project_index = project_index
    @local = LocalDeclarations.new(root)
    @indexed_definitions = IndexedDefinitions.new(project_index) { source_at(it) }
    @singleton_dispatch = SingletonDispatch.new(root, declarations: self, project_index:)
    @concerns = Concerns.new(self)
  end

  def namespace_declared_in_source_directory?(name)
    local.namespace?(name) || indexed_namespace_in_source_directory?(name)
  end

  def constant_declared?(name)
    local.declared?(name) || indexed_constant_declared?(name)
  end

  def active_record_class_of(constant)
    active_record_hierarchy_of(constant).first
  end

  def active_record_hierarchy_of(constant)
    record_classes.hierarchy_of(constant) { active_record_parent?(it) }
  end

  def class_of(constant)
    definitions = definitions_of(constant)
    definitions.find(&:parent_class) || definitions.first if definitions.all?(&:class_type?)
  end

  def definitions_of(constant)
    if constant&.const_type?
      definitions_for(LocalReference.new(constant))
    else
      []
    end
  end

  def definition_of(constant)
    definitions_of(constant).then { it.first if it.one? }
  end

  def definitions_named(name)
    if project_index && (declaration = project_index[name])
      indexed_definitions_of(declaration)
    else
      local.named(name)
    end
  end

  def inherits_from?(node, framework:, convention:)
    node&.class_type? && hierarchy_of(node).any? do |owner|
      framework_parent?(owner, framework:, convention:)
    end
  end

  def hierarchy_of(node, &superclass)
    seen = Set.new.compare_by_identity
    Enumerator.produce(node, &superclass || method(:superclass_of)).take_while { it && seen.add?(it) }
  end

  def superclass_reference_of(owner)
    Superclass.new(owner, declarations: self).reference
  end

  def resolved_name_of(constant)
    if (declaration = indexed_declaration_of(constant))
      declaration.name
    else
      local.first_named(LocalReference.new(constant)).first&.then { qualified_name_of(it) }
    end
  end

  def indexed_declaration_of(constant)
    resolve_constant_in_index(constant) if project_index && constant_name_of(constant).present?
  end

  def qualified_name_of(definition)
    node = definition.is_a?(RuboCop::Callbacksystems::ClassStructure::BuilderAssignment) ? definition.node : definition
    QualifiedName.new(node).to_s
  end

  def namespace_name_of(constant)
    project_index ? mutation_owners.declared_name_for(constant) : local.namespace_name_for(LocalReference.new(constant))
  end

  def indexed_class_consumers_of(definition)
    indexed_definitions.class_consumers_of(qualified_name_of(definition))
  end

  def singleton_method_definitions_of(owner)
    SingletonMethods.new(owner, declarations: self).to_a
  end

  def singleton_method_definition_of(owner, name:, at:, include_deferred_unbound: true)
    singleton_installation_of(owner, name:, at:, include_deferred_unbound:)&.definition if owner
  end

  def singleton_installation_of(owner, name:, at:, ancestor: nil, include_deferred_unbound: true)
    SingletonMethods.new(owner, declarations: self).entry_at(SingletonMethods::Site.new(name, at, ancestor)) do |nodes|
      indexed_definitions.singleton_dispatch_known?(name, receiver: qualified_name_of(owner), methods: nodes,
        include_deferred_unbound:)
    end
  end

  def singleton_method_named?(owner, names, &ignore)
    SingletonMethods.new(owner, declarations: self).named?(names, &ignore)
  end

  def instance_owners_of(owners, reopenings: false)
    pending = owners.dup
    Set.new.compare_by_identity.tap do |members|
      until pending.empty?
        owner = pending.pop
        if members.add?(owner)
          pending.concat(RuboCop::Callbacksystems::Rails::Concern::Statements.mixins_for(owner, declarations: self))
          pending.concat(fragments_of(owner)) if reopenings
        end
      end
    end
  end

  def fragments_of(definition)
    if definition.is_a?(RuboCop::Callbacksystems::ClassStructure::BuilderAssignment)
      [ definition ]
    else
      name = qualified_name_of(definition)
      fragments = project_index ? indexed_definitions_of(project_index[name]) : local.named(name)
      [ definition, *fragments ].uniq(&:object_id)
    end
  end

  def included_modules_of(owner)
    instance_mixins_in(owner.body).flat_map(&:last)
  end

  def instance_mixins_in(body)
    statements_in(body).filter_map do |statement|
      invocation = instance_mixin_invocation_of(statement) if !block_given? || yield(statement)
      [ invocation.operation, mixins_of(invocation) ] if invocation
    end
  end

  def mixins_of(invocation)
    invocation.arguments.flat_map { definitions_of(it) }.select(&:module_type?)
  end

  def precedes?(statement, later:, ancestor: nil)
    first = statement.source_range
    second = later.source_range
    if first.source_buffer.equal?(second.source_buffer)
      first.end_pos <= second.begin_pos
    elsif (order = relative_loads&.precedes?(statement, later:)).nil? && ancestor
      true if fragments_of(ancestor).one?
    else
      order
    end
  end

  def relative_loads
    RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(project_index) if project_index
  end

  private
    attr_reader :root, :project_index, :local, :indexed_definitions, :singleton_dispatch, :concerns

    def source_at(path)
      root && same_file?(root.source_range.source_buffer.name, path) ? root :
        RuboCop::Callbacksystems::Source::FileAst.ast(path, ruby_version: RUBY_VERSION.to_f, project_index:)
    end

    def indexed_namespace_in_source_directory?(name)
      if root && project_index
        declaration = project_index[name]
        indexed_definitions.file_definitions_of(declaration).any? do |definition|
          same_file?(File.dirname(definition.location.to_file_path), source_directory)
        end
      end
    end

    def source_directory
      @source_directory ||= File.dirname(root.source_range.source_buffer.name)
    end

    def indexed_constant_declared?(name)
      project_index&.[](name)&.then { it.definitions.any? }
    end

    def record_classes
      @record_classes ||= RecordClasses.new(local.assignments, declarations: self) { source_at(it) }
    end

    def active_record_parent?(owner)
      framework_parent? \
        owner, framework: [ RuboCop::Callbacksystems::Rails::ClassNames::ACTIVE_RECORD_BASE ],
        convention: RuboCop::Callbacksystems::Rails::ClassNames::APPLICATION_RECORD
    end

    def framework_parent?(owner, framework:, convention:)
      Superclass.new(owner, declarations: self).matches?(framework:, convention:)
    end

    def definitions_for(reference)
      declaration = indexed_declaration_of(reference.constant)
      declaration ? indexed_definitions_of(declaration) : local.first_named(reference)
    end

    def mutation_owners
      @mutation_owners ||= RuboCop::Callbacksystems::ProjectIndex::MutationOwners.new(project_index)
    end

    def superclass_of(node)
      class_of(superclass_reference_of(node))
    end

    class LocalDeclarations
      include RuboCop::Callbacksystems::Helpers

      def initialize(root)
        @root = root
      end

      def definitions
        @definitions ||= definitions_in(root)
      end

      def first_named(reference)
        reference.candidate_names.lazy.map { named(it) }.find(&:any?) || []
      end

      def named(name)
        definitions_by_name.fetch(name, [])
      end

      def namespace_name_for(reference)
        name = reference.candidate_names.find { declared?(it) }
        name unless assignments.key?(name)
      end

      def declared?(name)
        namespace?(name) || assignments.key?(name)
      end

      def namespace?(name)
        definitions_by_name.key?(name)
      end

      def assignments
        @assignments ||= nodes_in(root, :casgn).select { constant_assignment?(it) }
          .group_by { QualifiedName.new(it).to_s }
      end

      private
        attr_reader :root

        def definitions_in(body)
          top_level_definitions_in(body).flat_map { [ it, *definitions_in(it.body) ] }
        end

        def definitions_by_name
          @definitions_by_name ||= definitions.group_by { QualifiedName.new(it).to_s }
        end

        def constant_assignment?(assignment)
          scope = assignment.children.first
          scope.nil? || constant_name_of(scope)
        end
    end

    class Concerns
      include RuboCop::Callbacksystems::Helpers

      def initialize(declarations)
        @declarations = declarations
        @applications = {}.compare_by_identity
      end

      def concerns_of(owner)
        declarations.instance_owners_of([ owner ], reopenings: true)
          .merge(concern_applications_of(owner).included_mixins)
          .grep(RuboCop::AST::ModuleNode).select { concern_module?(it) }
      end

      def concern_applications_of(owner)
        applications[owner] ||= RuboCop::Callbacksystems::Rails::Concern::Statements::Applications.new \
          declarations.fragments_of(owner), declarations:
      end

      private
        attr_reader :declarations, :applications
    end

    class IndexedDefinitions
      include RuboCop::Callbacksystems::Helpers

      def initialize(project_index, &source)
        @project_index = project_index
        @source = source
        @definitions_by_uri = {}
      end

      def singleton_dispatch_known?(name, receiver:, methods:, include_deferred_unbound:)
        if project_index
          declaration = project_index[receiver]
          declaration.is_a?(Rubydex::Class) && indexed_definitions_complete?(declaration) &&
            matching_singleton_definitions?(declaration.singleton_class&.member("#{name}()"), methods:) &&
            !RuboCop::Callbacksystems::ProjectIndex::ClassMethodDispatch.for(project_index)
              .uncertain?(name, receiver:, include_deferred_unbound:)
        else
          true
        end
      end

      def indexed_definitions_complete?(declaration)
        indexed_definitions_of(declaration).size == file_definitions_of(declaration).size
      end

      def indexed_definitions_of(declaration)
        file_definitions_of(declaration).filter_map { indexed_definition_at(it.name_location) }
      end

      def file_definitions_of(namespace)
        definitions = namespace.is_a?(Rubydex::Namespace) ? namespace.definitions : []
        definitions.select do |definition|
          definition.location.uri.start_with?(RuboCop::Cop::ProjectIndexHelp::FILE_URI_PREFIX) &&
            [ Rubydex::ClassDefinition, Rubydex::ModuleDefinition ].any? { definition.is_a?(it) }
        end
      end

      def class_consumers_of(name)
        if project_index && (declaration = project_index[name]).is_a?(Rubydex::Namespace)
          declaration.descendants.grep(Rubydex::Class).reject { it.name == name }
            .flat_map { indexed_definitions_of(it) }
        else
          []
        end
      end

      private
        attr_reader :project_index, :source, :definitions_by_uri

        def indexed_definition_at(location)
          definitions_at(location)[RuboCop::Callbacksystems::ProjectIndex::Location.for_rubydex(location)]
        end

        def definitions_at(location)
          definitions_by_uri[location.uri] ||= nodes_in(source.call(location.to_file_path), :class, :module)
            .index_by { RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(it.identifier.loc.name) }
        end

        def matching_singleton_definitions?(member, methods:)
          locations = methods.to_set { RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(it.loc.name) }
          member.nil? || member.definitions.all? do |definition|
            locations.include?(RuboCop::Callbacksystems::ProjectIndex::Location.for_rubydex(definition.name_location))
          end
        end
    end

    class Superclass
      include RuboCop::Callbacksystems::Helpers

      def initialize(owner, declarations:)
        @owner = owner
        @declarations = declarations
      end

      def matches?(framework:, convention:)
        name = unrooted_constant_name_of(reference)
        case name
        when *framework then framework_constant?(reference, named: name, declarations:)
        when convention then resolved_name.nil?
        else false
        end
      end

      def reference
        if owner.is_a?(RuboCop::AST::Node)
          class_reference
        else
          owner.parent_class
        end
      end

      private
        attr_reader :owner, :declarations

        def class_reference
          references = declarations.fragments_of(owner).select(&:class_type?).filter_map(&:parent_class)
          references.first if references.uniq { declarations.resolved_name_of(it) || it }.one?
        end

        def resolved_name
          declarations.resolved_name_of(reference)
        end
    end

    # Reads model ancestry across named classes and class factories in the same source snapshot.
    class RecordClasses
      include RuboCop::Callbacksystems::Helpers

      def initialize(local_assignments, declarations:, &source)
        @local_assignments = local_assignments
        @declarations = declarations
        @source = source
        @by_uri = {}
      end

      def hierarchy_of(constant, &framework_parent)
        ancestors = declarations.hierarchy_of(candidate_of(constant)) do |owner|
          candidate_of(declarations.superclass_reference_of(owner))
        end
        ancestors.any?(&framework_parent) ? ancestors : []
      end

      private
        attr_reader :local_assignments, :declarations, :source, :by_uri

        def candidate_of(constant)
          if constant&.const_type?
            declarations.class_of(constant) || builder_for(LocalReference.new(constant))
          end
        end

        def builder_for(reference)
          declaration = declarations.indexed_declaration_of(reference.constant)
          declaration ? indexed_builder_of(declaration) : local_builder_for(reference.candidate_names)
        end

        def indexed_builder_of(declaration)
          if declaration.is_a?(Rubydex::Class) && declaration.definitions.one?
            location = declaration.definitions.first.name_location
            if location&.uri&.start_with?(RuboCop::Cop::ProjectIndexHelp::FILE_URI_PREFIX)
              builders_in(location)[RuboCop::Callbacksystems::ProjectIndex::Location.for_rubydex(location)]
            end
          end
        end

        def builders_in(location)
          by_uri[location.uri] ||= assignments_in(location).each_with_object({}) do |node, builders|
            if (builder = builder_from(node))
              range = RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(node.source_range, uri: location.uri)
              builders[range] = builder
            end
          end
        end

        def assignments_in(location)
          nodes_in(source.call(location.to_file_path), :casgn)
        end

        def builder_from(assignment)
          builder = RuboCop::Callbacksystems::ClassStructure::BuilderAssignment.new(assignment)
          builder if builder.parent_class && core_class_builder?(call_of(assignment.expression).receiver)
        end

        def core_class_builder?(receiver)
          [ nil, "Class" ].include?(declarations.resolved_name_of(receiver)) &&
            LocalReference.new(receiver).candidate_names.none? { local_assignments.key?(it) }
        end

        def local_builder_for(names)
          local_builders[names.find { local_assignments.key?(it) }]
        end

        def local_builders
          @local_builders ||= local_assignments.transform_values do |assignments|
            builder_from(assignments.first) if assignments.one?
          end
        end
    end

    class QualifiedName
      include RuboCop::Callbacksystems::Helpers

      def initialize(definition)
        @definition = definition
      end

      def to_s
        if owner && !name.start_with?("::")
          "#{self.class.new(owner)}::#{name}"
        else
          name.delete_prefix("::")
        end
      end

      private
        attr_reader :definition

        def owner
          enclosing_class_or_module_of(definition)
        end

        def name
          definition.casgn_type? ? assignment_name : constant_name_of(definition.identifier).to_s
        end

        def assignment_name
          scope, name = definition.children
          scope ? "#{constant_name_of(scope)}::#{name}" : name.to_s
        end
    end

    class SingletonDispatch
      include RuboCop::Callbacksystems::Helpers

      def initialize(root, declarations:, project_index:)
        @root = root
        @declarations = declarations
        @project_index = project_index
      end

      def singleton_method_customized?(*names, owner: nil, receiver: nil, except: [], include_deferred_unbound: true)
        selector = Selector.new(names, except:, include_deferred_unbound:)
        namespace = receiver || declarations.qualified_name_of(owner)
        definitions = owner ? [ owner ] : declarations.definitions_named(namespace)
        definitions.any? { selector.changed_in?(it, declarations:) } ||
          sites_by_owner.fetch(namespace, []).any? { selector.changed_at?(it) } ||
          selector.indexed_change?(indexed_dispatch, receiver: namespace)
      end

      private
        attr_reader :root, :declarations, :project_index

        def sites_by_owner
          @sites_by_owner ||= nodes_in(root, :sclass, :defs, :send, :csend).each_with_object({}) do |site, owners|
            receiver = receiver_of(site)
            if receiver&.const_type?
              owner = declarations.resolved_name_of(receiver) || unrooted_constant_name_of(receiver)
              (owners[owner] ||= []) << site
            end
          end
        end

        def receiver_of(site)
          case site.type
          when :sclass then site.identifier
          when :defs then site.receiver
          else RuboCop::Callbacksystems::Methods::ReflectiveCall.singleton_definition_of(site)&.resolved_receiver
          end
        end

        def indexed_dispatch
          RuboCop::Callbacksystems::ProjectIndex::ClassMethodDispatch.for(project_index) if project_index
        end

        class Selector
          def initialize(names, except:, include_deferred_unbound:)
            @names = names
            @except = except
            @include_deferred_unbound = include_deferred_unbound
          end

          def changed_in?(definition, declarations:)
            declarations.singleton_method_named?(definition, names) { ignored_definition?(it) }
          end

          def changed_at?(site)
            if site.sclass_type?
              RuboCop::Callbacksystems::Methods::EvaluatedDefinitions.effects_in(site.body)
                .any? { it.unqualified_change_to?(names) }
            elsif site.defs_type?
              names.include?(site.method_name)
            else
              call = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(site)
              call.selector_can_name?(names, argument: call.first_argument)
            end
          end

          def indexed_change?(dispatch, receiver:)
            names.any? { dispatch.customized?(it, receiver:, except:, include_deferred_unbound:) } if dispatch
          end

          private
            attr_reader :names, :except, :include_deferred_unbound

            def ignored_definition?(definition)
              except.any? { it.covers?(RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(definition.source_range)) }
            end
        end
    end

    class SingletonMethods
      include RuboCop::Callbacksystems::Helpers

      Site = Data.define(:name, :statement, :ancestor)

      def initialize(owner, declarations:)
        @owner = owner
        @declarations = declarations
      end

      def named?(names, &ignore)
        definitions = to_a + possible_direct_methods
        definitions = definitions.reject(&ignore) if ignore
        definitions.any? { names.include?(it.method_name) } || installation_named?(names)
      end

      def to_a
        direct_methods + concern_methods + extension_methods
      end

      def entry_at(site, &known_dispatch)
        possible = possible_direct_methods.find do |candidate|
          candidate.method?(site.name) &&
            declarations.precedes?(candidate, later: site.statement, ancestor: site.ancestor) != false
        end
        if literal_aliases.any? { it.name == site.name }
          alias_history.entry_at(site)
        elsif possible
          Entry.new(candidate: nil, statement: possible)
        elsif (definition = definition_named(site.name, at: site.statement, &known_dispatch))
          Entry.new(candidate: definition, statement: definition)
        else
          indirect_entry_at(site, &known_dispatch)
        end
      end

      def definition_named(name, at:)
        matches = direct_methods.select { it.method?(name) }
        if matches.any? && !indirect_method_named?(name)
          if !RuboCop::Callbacksystems::Methods::Refinements.new(at).possibly_active? && yield(matches)
            primary = matches.first
            matches.one? && defined_in_primary_body?(primary) ? primary : latest_loaded_definition(matches, at:)
          end
        end
      end

      private
        attr_reader :owner, :declarations

        def direct_methods
          @direct_methods ||= fragments.flat_map do |fragment|
            direct_method_nodes_in(fragment.body).select { class_method_definition?(it) }
          end
        end

        def fragments
          @fragments ||= declarations.fragments_of(owner)
        end

        def concern_methods
          concern_sections.flat_map { instance_methods_in(it) }
        end

        def concern_sections
          @concern_sections ||= declarations.concerns_of(owner).flat_map { concern_class_method_sections_in(it) }
        end

        def instance_methods_in(section)
          execution_in(section).definitions.select do |method|
            method.def_type? && self_preserved_between?(method, boundary: section)
          end
        end

        def execution_in(section)
          RuboCop::Callbacksystems::Execution::Immediate.new(section.body, follow_conditions: true)
        end

        def extension_methods
          extension_owners.flat_map { instance_methods_in(it) }
        end

        def extension_owners
          @extension_owners ||= declarations.instance_owners_of(extensions, reopenings: true)
        end

        def extensions
          direct_extensions + singleton_mixins
        end

        def direct_extensions
          extended_mixins_in(fragments) { extension_invocation_of(it) }
        end

        def extended_mixins_in(sections, &filter)
          sections.flat_map { extension_calls_in(it, &filter) }
            .flat_map { declarations.mixins_of(it) }
        end

        def extension_calls_in(section)
          execution_in(section).sends.filter_map do |call|
            yield call if self_preserved_between?(call, boundary: section)
          end
        end

        def extension_invocation_of(call)
          invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
          if invocation.on_self?
            invocation if invocation.method?(:extend)
          elsif singleton_class_on_self?(invocation.resolved_receiver)
            invocation if invocation.method?(*RuboCop::Callbacksystems::Methods::Macros::INSTANCE_MIXINS)
          end
        end

        def singleton_mixins
          extended_mixins_in(singleton_sections) { instance_mixin_invocation_of(it) }
        end

        def singleton_sections
          @singleton_sections ||= fragments.flat_map { statements_in(it.body).select { singleton_section?(it) } }
        end

        def possible_direct_methods
          @possible_direct_methods ||= fragments.flat_map do |fragment|
            execution = RuboCop::Callbacksystems::Execution::Immediate.new \
              fragment.body, follow_conditions: true, class_bodies: true
            execution.definitions.select do |method|
              enclosing_class_or_module_of(method).equal?(fragment) &&
                direct_method_definition?(method) && class_method_definition?(method)
            end
          end - direct_methods
        end

        def installation_named?(names)
          installations_for(names).any?
        end

        def installations_for(names)
          fragments.flat_map { installations_in(it, names:, instance_side: false) } +
            (singleton_sections + concern_sections + extension_owners.to_a).flat_map do |section|
              installations_in(section, names:, instance_side: true)
            end
        end

        def installations_in(owner, names:, instance_side:)
          execution_in(owner).nodes_of_type(:send, :csend, :alias).select do |statement|
            self_preserved_between?(statement, boundary: owner) &&
              Installation.new(statement, owner:, instance_side:).named?(names)
          end
        end

        def literal_aliases
          @literal_aliases ||= fragments.flat_map { RuboCop::Callbacksystems::Methods::SingletonAliases.new(it).direct }
        end

        def alias_history
          AliasHistory.new(direct_methods, aliases: literal_aliases, declarations:) do |site, after|
            prepends.could_dispatch?(site) || later_installation?(site, after:)
          end
        end

        def prepends
          @prepends ||= Prepends.new(fragments, singleton_sections:, declarations:)
        end

        def later_installation?(site, after:)
          possible_installations_of(site.name).any? do |statement|
            !statement.equal?(after) && declarations.precedes?(after, later: statement) != false &&
              declarations.precedes?(statement, later: site.statement) != false
          end
        end

        def possible_installations_of(name)
          possible_direct_methods.select { it.method?(name) } + installations_for([ name ])
        end

        def indirect_method_named?(name)
          (concern_methods + extension_methods).any? { it.method?(name) } || installation_named?([ name ])
        end

        def defined_in_primary_body?(method)
          method.equal?(owner.body) || method.each_ancestor.any? { it.equal?(owner.body) }
        end

        def latest_loaded_definition(matches, at:)
          matches.find do |candidate|
            declarations.precedes?(candidate, later: at) && matches.all? do |other|
              other.equal?(candidate) || declarations.precedes?(other, later: candidate)
            end
          end
        end

        def indirect_entry_at(site)
          candidates = direct_methods.select { it.method?(site.name) } + possible_installations_of(site.name)
          lookup = IndirectEntry.new(site, candidates:, extensions: extension_methods, fragments:, declarations:)
          lookup.resolve(concern_methods) { !prepends.could_dispatch?(site) && yield(it) }
        end

        class IndirectEntry
          include RuboCop::Callbacksystems::Helpers

          def initialize(site, candidates:, extensions:, fragments:, declarations:)
            @site = site
            @candidates = candidates
            @extensions = extensions
            @fragments = fragments
            @declarations = declarations
          end

          def resolve(methods, &known_dispatch)
            concern_entry(methods, &known_dispatch) || unresolved_entry
          end

          private
            attr_reader :site, :candidates, :extensions, :fragments, :declarations

            def concern_entry(methods)
              matches = methods.filter_map { concern_method_at(it) }
              if matches.one? && !uncertain_dispatch?
                matches.first.entry_at(site) if yield(matches.map(&:definition))
              end
            end

            def concern_method_at(definition)
              if definition.method?(site.name)
                method = ConcernMethod.new(definition, fragments:, declarations:)
                method if method.possibly_installed_at?(site)
              end
            end

            def uncertain_dispatch?
              RuboCop::Callbacksystems::Methods::Refinements.new(site.statement).possibly_active? ||
                competing_definitions.any? { precedes_site?(it) }
            end

            def competing_definitions
              candidates + extensions.select { it.method?(site.name) }
            end

            def precedes_site?(statement)
              declarations.precedes?(statement, later: site.statement) != false
            end

            def unresolved_entry
              if (statement = competing_definitions.find { precedes_site?(it) })
                Entry.new(candidate: nil, statement:)
              end
            end
        end

        class ConcernMethod
          include RuboCop::Callbacksystems::Helpers

          attr_reader :definition

          def initialize(definition, fragments:, declarations:)
            @definition = definition
            @fragments = fragments
            @declarations = declarations
          end

          def possibly_installed_at?(site)
            inclusions.empty? || inclusions.any? { declarations.precedes?(it, later: site.statement) != false }
          end

          def entry_at(site)
            placements = placements_before(site)
            certain_site = placements.find { reached_within?(it, enclosing_class_or_module_of(it).body) }
            if (placement = certain_site || placements.first)
              Entry.new \
                candidate: definition, statement: placement, certain: certain_site.present? && definition_reached?
            end
          end

          private
            attr_reader :fragments, :declarations

            def inclusions
              @inclusions ||= fragments.flat_map do |fragment|
                execution = RuboCop::Callbacksystems::Execution::Immediate.new(fragment.body, follow_conditions: true)
                execution.sends.select { includes_concern?(it, fragment:) }
              end
            end

            def includes_concern?(statement, fragment:)
              if self_preserved_between?(statement, boundary: fragment)
                invocation = instance_mixin_invocation_of(statement)
                invocation&.method?(:include) && declarations.mixins_of(invocation).include?(concern)
              end
            end

            def concern
              @concern ||= definition.each_ancestor(:module).find { concern_module?(it) }
            end

            def placements_before(site)
              inclusions.select do |statement|
                declarations.precedes?(definition, later: statement, ancestor: concern) &&
                  declarations.precedes?(statement, later: site.statement, ancestor: site.ancestor)
              end
            end

            def reached_within?(statement, body)
              RuboCop::Callbacksystems::Execution::Path.new(statement, within: body).certain?
            end

            def definition_reached?
              section = definition.each_ancestor.find do |node|
                concern_class_methods_block?(node) || concern_class_methods_module?(node)
              end
              reached_within?(definition, section.body)
            end
        end

        class Entry < Data.define(:candidate, :statement, :certain)
          def initialize(candidate:, statement:, certain: true)
            super
          end

          def definition
            candidate if certain
          end
        end

        class Prepends
          include RuboCop::Callbacksystems::Helpers

          Attachment = Data.define(:statement, :invocation, :side)

          def initialize(fragments, singleton_sections:, declarations:)
            @fragments = fragments
            @singleton_sections = singleton_sections
            @declarations = declarations
          end

          def could_dispatch?(site)
            attachments.any? do |attachment|
              if declarations.precedes?(attachment.statement, later: site.statement) != false
                attachment.invocation.arguments.any? { competes_with?(site.name, through: it, side: attachment.side) }
              end
            end
          end

          private
            attr_reader :fragments, :singleton_sections, :declarations

            def attachments
              @attachments ||= attachments_in(singleton_sections) { :singleton if it.on_self? } +
                attachments_in(fragments) { side_of(it) }
            end

            def attachments_in(owners)
              owners.flat_map do |owner|
                execution = RuboCop::Callbacksystems::Execution::Immediate.new(owner.body, follow_conditions: true)
                execution.sends.filter_map do |statement|
                  invocation = prepend_at(statement, owner:)
                  if invocation && (side = yield(invocation))
                    Attachment.new(statement, invocation, side)
                  end
                end
              end
            end

            def prepend_at(statement, owner:)
              invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(statement)
              invocation if invocation.method?(:prepend) && self_preserved_between?(statement, boundary: owner)
            end

            def side_of(invocation)
              if invocation.on_self?
                :concern
              elsif singleton_class_on_self?(invocation.resolved_receiver)
                :singleton
              end
            end

            def competes_with?(name, through:, side:)
              modules = declarations.definitions_of(through).select(&:module_type?)
              modules.empty? || method_owners_of(modules, side:).any? { defines?(name, on: it) }
            end

            def method_owners_of(modules, side:)
              owners = declarations.instance_owners_of(modules, reopenings: true)
              side == :concern ? owners.flat_map { concern_class_method_sections_in(it) } : owners
            end

            def defines?(name, on:)
              execution = RuboCop::Callbacksystems::Execution::Immediate.new \
                on.body, follow_conditions: true, definitions: true
              execution.nodes_of_type(:def, :alias, :send, :csend).any? do |statement|
                if self_preserved_between?(statement, boundary: on)
                  statement.def_type? ? statement.method?(name) :
                    Installation.new(statement, owner: on, instance_side: true).named?([ name ])
                end
              end
            end
        end

        class AliasHistory
          def initialize(definitions, aliases:, declarations:, &mutation_after)
            @definitions = definitions
            @aliases = aliases
            @declarations = declarations
            @mutation_after = mutation_after
          end

          def entry_at(site)
            if (entry = installation_at(site))
              Entry.new(candidate: definition_at(site, from: entry), statement: source_of(entry))
            elsif (possible = visible_installations(site).first)
              Entry.new(candidate: nil, statement: source_of(possible))
            end
          end

          private
            attr_reader :definitions, :aliases, :declarations, :mutation_after

            def installation_at(site)
              visible = visible_installations(site)
              visible.find do |candidate|
                location = source_of(candidate)
                loaded_at?(location, site:) && visible.all? do |other|
                  candidate.equal?(other) || declarations.precedes?(source_of(other), later: location)
                end
              end
            end

            def visible_installations(site)
              named_installations(site.name).reject do |entry|
                declarations.precedes?(source_of(entry), later: site.statement) == false
              end
            end

            def named_installations(name)
              definitions.select { it.method?(name) } + aliases.select { it.name == name }
            end

            def source_of(installation)
              singleton_alias?(installation) ? installation.statement : installation
            end

            def singleton_alias?(installation)
              installation.is_a?(RuboCop::Callbacksystems::Methods::SingletonAliases::Site)
            end

            def loaded_at?(location, site:)
              declarations.precedes?(location, later: site.statement, ancestor: site.ancestor)
            end

            def definition_at(site, from:)
              unless mutation_after.call(site, source_of(from))
                if singleton_alias?(from)
                  original = Site.new(from.original, from.statement, nil)
                  target = installation_at(original)
                  definition_at(original, from: target) if target
                else
                  from
                end
              end
            end
        end

        class Installation
          include RuboCop::Callbacksystems::Helpers

          INSTANCE_OPERATIONS = RuboCop::Callbacksystems::Methods::Macros::METHOD_INSTALLATION
            .excluding(RuboCop::Callbacksystems::Methods::Macros::SINGLETON_DEFINITION)

          def initialize(call, owner:, instance_side:)
            @call = call
            @owner = owner
            @instance_side = instance_side
          end

          def named?(names)
            if call.alias_type?
              instance_side && names.include?(symbol_value_of(call.children.first))
            elsif call.call_type? && invocation.selector_can_name?(names, argument: invocation.first_argument)
              possible_installation?
            end
          end

          private
            attr_reader :call, :owner, :instance_side

            def invocation
              @invocation ||= RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
            end

            def possible_installation?
              macro = RuboCop::Callbacksystems::Methods::Macros::SINGLETON_DEFINITION
              instance_installation? || (!instance_side && invocation.could_call_on_self?(macro, boundary: owner))
            end

            def instance_installation?
              INSTANCE_OPERATIONS.any? do |operation|
                invocation.possible_receivers_for(operation, boundary: owner).any? { instance_receiver?(it) }
              end
            end

            def instance_receiver?(receiver)
              instance_side ? self_receiver?(receiver) : singleton_class_on_self?(receiver)
            end
        end
    end

    class LocalReference
      include RuboCop::Callbacksystems::Helpers

      attr_reader :constant

      def initialize(constant)
        @constant = constant
      end

      def candidate_names
        if name.nil?
          []
        elsif name.start_with?("::")
          [ name.delete_prefix("::") ]
        else
          lexical_scopes.map { "#{QualifiedName.new(it)}::#{name}" }.push(name)
        end
      end

      private
        def name
          constant_name_of(constant)
        end

        def lexical_scopes
          constant.each_ancestor(:class, :module).select { it.body&.source_range&.contains?(constant.source_range) }
        end
    end
end

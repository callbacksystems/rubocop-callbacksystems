# Prohibits bang methods (ending with `!`) unless a non-bang counterpart exists.
# The `!` suffix promises a version without it that is safer, so a lone bang is a
# name that raises a question it never answers.
#
# Instance and singleton methods answer for themselves. A `def self.reload` is no
# counterpart to the `reload!` of an instance, so each side is read against the
# methods that land where it does: the body's own defs, what a `class << self` or a
# `class_methods do` adds to the class, and what an `included do` adds to
# instances.
#
# Counterparts in ancestors, mixins and reopenings count where the index can
# establish their ownership. Dynamic definitions keep a counterpart possible
# when they can affect its name and owner.
# Active Record supplies inherited and generated methods through the installed
# framework, the Ruby schema dumps, and model declarations.
#
# @example
#   # bad - no non-bang counterpart
#   def process!
#     # ...
#   end
#
#   # good - has non-bang counterpart
#   def save
#     # safe version
#   end
#
#   def save!
#     save || raise(RecordNotSaved)
#   end
#
#   # good - no bang needed
#   def process
#     # ...
#   end
#
class RuboCop::Cop::Callbacksystems::NoBangMethodWithoutCounterpart < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ProjectIndex::Support

  def external_dependency_checksum
    if project_index
      [
        super,
        RuboCop::Callbacksystems::Rails::ModelSchema.for(project_index).checksum,
        Gem.loaded_specs["activerecord"]&.version
      ].join(":")
    end
  end

  def on_new_investigation
    @project_index_available = project_index_complete?
    @definitions = Definitions.new(processed_source.ast, project_index:)
    @counterparts_by_namespace = {}
  end

  def on_class(node)
    namespace_for(node)&.then do |namespace|
      report_each OrphanBangMethods.new(definitions.for_node(node)) { counterparts_for(namespace) }
    end
  end

  alias on_module on_class

  private
    attr_reader :definitions, :counterparts_by_namespace, :project_index_available

    def namespace_for(container)
      return unless project_index_available && constant_name_of(container.identifier)

      resolve_constant_in_index(container.identifier).then { it if it.is_a?(Rubydex::Namespace) }
    rescue
      nil
    end

    def counterparts_for(namespace)
      counterparts_by_namespace[namespace.name] ||= Counterparts.new \
        namespace, definitions:, project_index:, model_methods: definitions.model_methods_for(namespace)
    end

    # Method definitions classified by the side of the container where Ruby installs them.
    class Definitions
      delegate :indexed_definitions_complete?, to: :declarations

      def initialize(ast, project_index:)
        @project_index = project_index
        @declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index:)
        @definitions_by_node = {}.compare_by_identity
        @containers_by_namespace = {}
        @possibilities = {}
      end

      def model_methods_for(namespace)
        model_methods if containers_for(namespace).any? { declarations.active_record_class_of(it.identifier) }
      end

      def possibly_defines?(namespace, name, domain:, framework:)
        query = Query.new(namespace.name, name, Scope.new(domain, framework))

        possibilities.fetch(query) do
          possibilities[query] = containers_for(namespace).any? do |node|
            for_node(node).possibly_defines?(name, scope: query.scope)
          end
        end
      end

      def for_node(node)
        definitions_by_node[node] ||= ContainerDefinitions.new(node, declarations:)
      end

      private
        Query = Data.define(:namespace_name, :name, :scope)
        Scope = Data.define(:domain, :framework)

        attr_reader :declarations, :definitions_by_node, :containers_by_namespace, :possibilities, :project_index

        def containers_for(namespace)
          containers_by_namespace[namespace.name] ||= declarations.indexed_definitions_of(namespace)
        end

        def model_methods
          @model_methods ||= model_methods_from(RuboCop::Callbacksystems::Rails::FrameworkMethods.installed)
        end

        def model_methods_from(framework)
          if framework&.available?
            RuboCop::Callbacksystems::Rails::ModelMethods.new \
              framework, schema: RuboCop::Callbacksystems::Rails::ModelSchema.for(project_index)
          end
        end

        # Definitions that belong to one lexical class or module body.
        class ContainerDefinitions
          include RuboCop::Callbacksystems::Helpers

          UNKNOWN_NAME = Object.new
          Definition = Data.define(:node, :domain)

          def initialize(container, declarations:)
            @container = container
            @declarations = declarations
            @runtime_names_by_scope = {}
          end

          def possibly_defines?(name, scope:)
            by_domain.fetch(scope.domain, []).any? { it.method?(name) } ||
              copied_module_functions(scope).any? { it.method?(name) } ||
              runtime_names(scope).intersect?([ name.to_s, UNKNOWN_NAME ])
          end

          def by_domain
            @by_domain ||= definitions.group_by(&:domain).transform_values { it.map(&:node) }
          end

          private
            attr_reader :container, :declarations, :runtime_names_by_scope

            def definitions
              @definitions ||= method_definitions + macro_definitions
            end

            def method_definitions
              direct_method_nodes_in(container.body).filter_map do |definition|
                if definition.def_type? || definition.receiver.self_type?
                  Definition.new(definition, RuboCop::Callbacksystems::Methods::Domain.new(definition).identity)
                end
              end
            end

            def macro_definitions
              RuboCop::Callbacksystems::Rails::Concern::INSTANCE_BLOCKS.flat_map do |macro|
                definitions_in_macro(macro, domain: [])
              end + definitions_in_macro(RuboCop::Callbacksystems::Rails::Concern::CLASS_METHODS, domain: [ :self ])
            end

            def definitions_in_macro(macro, domain:)
              statements_in(container.body).flat_map do |statement|
                if macro_block?(statement, macro:)
                  direct_definitions_in(statement.body, :def).map { Definition.new(it, domain) }
                else
                  []
                end
              end
            end

            def macro_block?(statement, macro:)
              if any_block_type?(statement)
                call_on_self?(call_of(statement)) && statement.method?(macro)
              else
                false
              end
            end

            def copied_module_functions(scope)
              scope.domain == [ :self ] && container.module_type? ? functions_copied_by_mode : []
            end

            def functions_copied_by_mode
              @functions_copied_by_mode ||= module_function_definitions_in(container, declarations:)
            end

            def runtime_names(scope)
              runtime_names_by_scope[scope] ||= runtime_names_from_calls(scope).to_set |
                (ambiguous_definition? ? Set[UNKNOWN_NAME] : Set.new)
            end

            def runtime_names_from_calls(scope)
              scoped_calls.flat_map { DeclarationNames.new(it, scope:).names }
            end

            def scoped_calls
              @scoped_calls ||= nodes_in(container.body, :send, :csend).select { belongs_to_container?(it) }
            end

            def belongs_to_container?(node)
              enclosing_class_or_module_of(node).equal?(container) && enclosing_method_of(node).nil?
            end

            def ambiguous_definition?
              scoped_definitions.any? do |definition|
                owner = RuboCop::Callbacksystems::Methods::Domain.new(definition).container

                !owner.equal?(container) && !direct_concern_definition?(definition, owner:)
              end
            end

            def scoped_definitions
              @scoped_definitions ||= nodes_in(container.body, :def, :defs).select { belongs_to_container?(it) }
            end

            def direct_concern_definition?(definition, owner:)
              any_block_type?(owner) && call_on_self?(call_of(owner)) &&
                RuboCop::Callbacksystems::Rails::Concern::DEFINITION_BLOCKS.include?(owner.method_name) &&
                direct_definitions_in(owner.body, :def).include?(definition)
            end

            class DeclarationNames
              include RuboCop::Callbacksystems::Helpers

              ALWAYS_UNCERTAIN_CALLS = %i[ delegate_missing_to ] |
                RuboCop::Callbacksystems::Rails::ActiveRecordMethods::SECURE_ATTRIBUTE_MACROS
              NON_DECLARATIVE_CALLS = RuboCop::Callbacksystems::Methods::Macros::MIXINS | LEVELS | [ :using ]

              def initialize(call, scope:)
                @call = call
                @scope = scope
              end

              def names
                rails_names || generic_names
              end

              private
                attr_reader :call, :scope

                def rails_names
                  if scope.framework
                    declaration = RuboCop::Callbacksystems::Rails::ModelDeclaration.new \
                      call, framework: scope.framework
                    if declaration.recognized?
                      declaration.names(singleton: scope.domain.present?).map { it || UNKNOWN_NAME }
                    end
                  end
                end

                def generic_names
                  if always_uncertain? || indexed_names.nil?
                    [ UNKNOWN_NAME ]
                  elsif indexed_names.any?
                    indexed_names.map(&:to_s)
                  elsif declarative_call?
                    call.arguments.map { it.type?(:sym, :str) ? it.value.to_s : UNKNOWN_NAME }
                  else
                    []
                  end
                end

                def always_uncertain?
                  ALWAYS_UNCERTAIN_CALLS.include?(call.method_name)
                end

                def indexed_names
                  @indexed_names ||= RuboCop::Callbacksystems::Methods::StatementDefinitions.new(call).names
                end

                def declarative_call?
                  call_on_self?(call) && NON_DECLARATIVE_CALLS.exclude?(call.method_name)
                end
            end
        end
    end

    # Names that might answer a bang method, with absence trusted only across complete ancestry.
    class Counterparts
      SINGLETON_DOMAIN = [ :self ]
      DYNAMIC_DISPATCH_METHODS = %i[ method_missing respond_to_missing? ]
      Query = Data.define(:name, :domain)

      attr_reader :namespace, :definitions, :project_index, :model_methods

      def initialize(namespace, definitions:, project_index:, model_methods:)
        @namespace = namespace
        @definitions = definitions
        @project_index = project_index
        @model_methods = model_methods
        @absences = {}
        @complete_domains = {}
      end

      def absent?(name, domain:)
        query = Query.new(name, domain)

        absences.fetch(query) { absences[it] = CounterpartSearch.new(it, context: self).absent? }
      end

      def complete?(indexed_domain, domain:)
        complete_domains.fetch(domain) do
          ancestors = (ancestors_outside_framework(namespace) + ancestors_outside_framework(indexed_domain))
            .uniq(&:name)

          complete_domains[domain] = resolved_ancestry?(ancestors) &&
            !dynamic_ancestry?(ancestors) &&
            ancestors.map { named_namespace_of(it) }.uniq(&:name).all? { definitions.indexed_definitions_complete?(it) }
        end
      rescue
        false
      end

      def ancestors_outside_framework(indexed_domain)
        indexed_domain.ancestors.reject { framework_namespace?(it) }
      end

      private
        attr_reader :absences, :complete_domains

        def framework_namespace?(ancestor)
          if model_methods
            owner = named_namespace_of(ancestor)
            owner.definitions.any? && owner.definitions.all? { model_methods.framework.source?(it.location) }
          end
        end

        def named_namespace_of(ancestor)
          Enumerator.produce(ancestor, &:owner).find { !it.is_a?(Rubydex::SingletonClass) }
        end

        def resolved_ancestry?(ancestors)
          RuboCop::Callbacksystems::ProjectIndex::Ancestry.for(project_index).resolved?(ancestors) do |name|
            model_methods&.resolves?(name)
          end
        end

        def dynamic_ancestry?(ancestors)
          RuboCop::Callbacksystems::ProjectIndex::Diagnostics.for(project_index)
            .within_definitions?(ancestors.flat_map { it.definitions.to_a }, named: [ "DynamicAncestor" ])
        end

        class CounterpartSearch
          def initialize(query, context:)
            @query = query
            @context = context
          end

          def absent?
            if query.domain.all? { it == :self } && indexed_domain
              !counterpart_possible? && !dynamic_dispatch_possible? && !runtime_definition_possible? &&
                context.complete?(indexed_domain, domain: query.domain)
            else
              false
            end
          rescue
            false
          end

          private
            attr_reader :query, :context
            delegate :namespace, to: :context, private: true

            def indexed_domain
              @indexed_domain ||= query.domain.inject(namespace) { |owner, _| owner&.singleton_class }
            end

            def counterpart_possible?
              context.model_methods&.possibly_defines?(query.name, singleton: query.domain.present?) ||
                indexed_name_possible?(query.name, namespaces: context.ancestors_outside_framework(indexed_domain)) ||
                concern_name_possible?(query.name)
            end

            def indexed_name_possible?(name, namespaces:, local_domain: nil, project_only: false)
              namespaces.any? do |indexed_namespace|
                NamespaceMember.new(indexed_namespace, name:, context:, local_domain:, project_only:).possible?
              end
            end

            def concern_name_possible?(name, project_only: false)
              query.domain == SINGLETON_DOMAIN && indexed_name_possible?(
                name, namespaces: context.ancestors_outside_framework(namespace),
                local_domain: SINGLETON_DOMAIN, project_only:
              )
            end

            def dynamic_dispatch_possible?
              DYNAMIC_DISPATCH_METHODS.any? do |method_name|
                indexed_name_possible?(
                  method_name, namespaces: context.ancestors_outside_framework(indexed_domain), project_only: true
                ) ||
                  concern_name_possible?(method_name, project_only: true)
              end
            end

            def runtime_definition_possible?
              owners = (namespace.ancestors.to_a + indexed_domain.ancestors.to_a).to_set(&:name)
              RuboCop::Callbacksystems::ProjectIndex::MethodMutations.for(context.project_index)
                .possibly_defines?(query.name, owners:)
            end
        end

        class NamespaceMember
          def initialize(indexed_namespace, name:, context:, local_domain:, project_only:)
            @indexed_namespace = indexed_namespace
            @name = name
            @context = context
            @local_domain = local_domain
            @project_only = project_only
          end

          def possible?
            locally_possible? || indexed_declaration_possible?
          rescue
            true
          end

          private
            attr_reader :indexed_namespace, :name, :context, :local_domain, :project_only

            def locally_possible?
              namespace = indexed_namespace
              domain = []

              while namespace.is_a?(Rubydex::SingletonClass)
                domain << :self
                namespace = namespace.owner
              end

              context.definitions.possibly_defines? \
                namespace, name, domain: local_domain || domain, framework: context.model_methods&.framework
            end

            def indexed_declaration_possible?
              if declaration.is_a?(Rubydex::Method)
                project_scope_allows? && readable? && usable?
              else
                false
              end
            end

            def declaration
              @declaration ||= indexed_namespace.member("#{name}()")
            end

            def project_scope_allows?
              !project_only || definitions.any? do |definition|
                definition.location.uri.start_with?(RuboCop::Cop::ProjectIndexHelp::FILE_URI_PREFIX)
              end
            end

            def definitions
              @definitions ||= declaration.definitions.to_a
            end

            # Rubydex 0.4 indexes an `attr_writer :name` member as `name()`, although Ruby only defines `name=`.
            def readable?
              definitions.empty? || definitions.any? { it.class.name != "Rubydex::AttrWriterDefinition" }
            end

            def usable?
              definitions.empty? || indexed_namespace.is_a?(Rubydex::SingletonClass) || definitions.any? do |definition|
                !definition.location.uri.start_with?(RuboCop::Cop::ProjectIndexHelp::FILE_URI_PREFIX) ||
                  !definition.is_a?(Rubydex::MethodDefinition)
              end
            end
        end
    end

    # The bang methods of one body with no plain counterpart within reach of where they land.
    class OrphanBangMethods
      include RuboCop::Callbacksystems::Helpers

      MESSAGE = "Method `%<method>s` has no non-bang counterpart. Only use `!` when a version without `!` exists."

      def initialize(container_definitions, &counterpart_lookup)
        @container_definitions = container_definitions
        @counterpart_lookup = counterpart_lookup
      end

      def each_offense
        container_definitions.by_domain.flat_map { |domain, definitions| orphans_among(definitions, domain:) }
          .each { yield offense_for(it) }
      end

      private
        attr_reader :container_definitions, :counterpart_lookup

        def orphans_among(definitions, domain:)
          definitions.select do |definition|
            conventional_bang_method?(definition) && counterparts.absent?(plain_name_of(definition), domain:)
          end
        end

        def conventional_bang_method?(definition)
          definition.bang_method? && !definition.method?(:!)
        end

        def counterparts
          @counterparts ||= counterpart_lookup.call
        end

        def plain_name_of(definition)
          definition.method_name.to_s.chomp("!").to_sym
        end

        def offense_for(definition)
          RuboCop::Callbacksystems::Offense.new(definition, format(MESSAGE, method: definition.method_name))
        end
    end
end

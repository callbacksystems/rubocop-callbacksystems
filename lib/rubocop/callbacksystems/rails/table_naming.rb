# Finds the classes which receive table naming settings in source files and Rails configuration.
class RuboCop::Callbacksystems::Rails::TableNaming
  include RuboCop::Callbacksystems::Helpers
  include RuboCop::Callbacksystems::Rails::ClassNames

  TABLE_NAME_WRITER = :table_name=
  NAMING_METHODS = %i[
    compute_table_name model_name pluralize_table_names table_name table_name_prefix table_name_suffix
  ] + [ TABLE_NAME_WRITER ]
  INHERITED_NAMING_METHODS = NAMING_METHODS + [ RuboCop::Callbacksystems::ProjectIndex::InheritanceHooks::METHOD ]
  SETTINGS = %i[ pluralize_table_names= table_name_prefix= table_name_suffix= ]
  ABSTRACT_CLASS_WRITER = :abstract_class=
  ABSTRACT_CLASS_MACRO = :primary_abstract_class
  SETTERS = SETTINGS + [ ABSTRACT_CLASS_WRITER ]
  LOAD_HOOK_METHOD = :on_load

  class << self
    def abstract_class_write?(invocation)
      invocation.method?(ABSTRACT_CLASS_WRITER) && invocation.arguments.one?
    end
  end

  def initialize(root, project_index:, ruby_version:)
    @root = root
    @project_index = project_index
    @ruby_version = ruby_version
  end

  def receivers
    @receivers ||= written_receivers | override_receivers | indexed_receivers
  end

  def concrete_receivers
    @concrete_receivers ||= written_settings.filter_map(&:external_concrete_receiver).to_set |
      indexed_settings&.concrete_receivers.to_a
  end

  def inflections_customized?
    return @inflections_customized if defined?(@inflections_customized)

    @inflections_customized = Inflections.new(root, project_index:).customized? ||
      indexed_settings&.inflections_customized?
  end

  private
    attr_reader :root, :project_index, :ruby_version

    def written_receivers
      written_settings.select(&:naming_setting?).filter_map(&:receiver_name).to_set
    end

    def written_settings
      @written_settings ||= nodes_in(root, :send, :csend).filter_map do |call|
        if SETTERS.include?(call.method_name) ||
            RuboCop::Callbacksystems::Methods::ReflectiveCall::REFLECTIVE_INVOCATIONS.include?(call.method_name)
          invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call)
          Setting.new(call, invocation:, declarations:) if invocation.method?(*SETTERS)
        end
      end
    end

    def declarations
      @declarations ||= RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index:)
    end

    def override_receivers
      if !framework_source? && base_overridden?
        [ ACTIVE_RECORD_BASE ]
      else
        []
      end
    end

    def framework_source?
      if root
        RuboCop::Callbacksystems::Rails::FrameworkMethods.source_path?(root.source_range.source_buffer.name)
      end
    end

    def base_overridden?
      local_declarations.singleton_method_customized?(*INHERITED_NAMING_METHODS, receiver: ACTIVE_RECORD_BASE) ||
        nodes_in(root, :defs, :sclass, :send, :csend).any? { HookInstallation.new(it).customizes_naming? }
    end

    def local_declarations
      @local_declarations ||= RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    end

    def indexed_receivers
      indexed_settings&.receivers.to_a
    end

    def indexed_settings
      ProjectSettings.for(project_index).settings_for(ruby_version:) if project_index
    end

    class Inflections
      include RuboCop::Callbacksystems::Helpers

      MUTATIONS = %i[ acronym clear irregular plural singular uncountable ]
      INFLECTOR = "ActiveSupport::Inflector"

      def initialize(root, project_index:)
        @root = root
        @owners = RuboCop::Callbacksystems::ProjectIndex::MutationOwners.new(project_index) if project_index
      end

      def customized?
        nodes_in(root, :send, :csend).any? { MUTATIONS.include?(it.method_name) && registered_receiver?(it.receiver) }
      end

      private
        attr_reader :root, :owners

        def registered_receiver?(receiver)
          if receiver&.lvar_type?
            value = RuboCop::Callbacksystems::Execution::LocalValue.new(receiver)
            value.expression ? registered_receiver?(value.expression) : registration?(value.binding_call)
          else
            registration?(receiver)
          end
        end

        def registration?(call)
          invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(call)
          if invocation&.method?(:inflections) && inflector?(invocation.resolved_receiver)
            locale = invocation.first_argument
            !locale&.sym_type? || locale.value == :en
          end
        end

        def inflector?(receiver, seen: Set.new.compare_by_identity)
          if (name = unrooted_constant_name_of(receiver)) && seen.add?(receiver)
            name == INFLECTOR || owners&.declared_name_for(receiver) == INFLECTOR ||
              alias_targets_of(receiver).any? { inflector?(it, seen:) }
          end
        end

        def alias_targets_of(receiver)
          reference = RuboCop::Callbacksystems::ClassStructure::Declarations::LocalReference.new(receiver)
          name = reference.candidate_names.find { local_declarations.declared?(it) }
          local_declarations.assignments.fetch(name, []).map(&:expression)
        end

        def local_declarations
          @local_declarations ||= RuboCop::Callbacksystems::ClassStructure::Declarations::LocalDeclarations.new(root)
        end
    end

    class Setting
      include RuboCop::Callbacksystems::Helpers

      def initialize(call, invocation:, declarations:)
        @call = call
        @invocation = invocation
        @declarations = declarations
      end

      def naming_setting?
        invocation.method?(*SETTINGS)
      end

      def external_concrete_receiver
        if RuboCop::Callbacksystems::Rails::TableNaming.abstract_class_write?(invocation) &&
            !invocation.first_argument.true_type?
          name = receiver_name
          owner = enclosing_class_or_module_of(call)
          name if owner.nil? || declarations.qualified_name_of(owner) != name
        end
      end

      def receiver_name
        if LoadHook.new(call, receiver: invocation.receiver).base_receiver? || application_setting?
          RuboCop::Callbacksystems::Rails::ClassNames::ACTIVE_RECORD_BASE
        else
          explicit_receiver_name
        end
      end

      private
        attr_reader :call, :invocation, :declarations

        delegate :resolved_receiver, to: :invocation, private: true

        def application_setting?
          resolved_receiver.call_type? && resolved_receiver.method?(:active_record) &&
            configuration?(resolved_receiver.receiver)
        end

        def configuration?(configuration)
          configuration&.call_type? && configuration.method?(:config) &&
            (call_on_self?(configuration) || rails_application?(configuration.receiver))
        end

        def explicit_receiver_name
          RuboCop::Callbacksystems::ClassStructure::ClassReceiver.new(resolved_receiver, at: call, declarations:).name
        end
    end

    # A singleton definition in an Active Record load hook can alter the default table name.
    class HookInstallation
      def initialize(node)
        @node = node
      end

      def customizes_naming?
        case node.type
        when :defs then INHERITED_NAMING_METHODS.include?(node.method_name) && on_active_record?(node.receiver)
        when :sclass then singleton_body_change? && on_active_record?(node.identifier)
        else dynamic_naming_method?
        end
      end

      private
        attr_reader :node

        def on_active_record?(receiver)
          LoadHook.new(node, receiver:).base_receiver?
        end

        def singleton_body_change?
          RuboCop::Callbacksystems::Methods::EvaluatedDefinitions.effects_in(node.body)
            .any? { it.unqualified_change_to?(INHERITED_NAMING_METHODS) }
        end

        def dynamic_naming_method?
          invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.singleton_definition_of(node)
          if invocation&.selector_can_name?(INHERITED_NAMING_METHODS, argument: invocation.first_argument)
            on_active_record?(invocation.receiver)
          end
        end
    end

    # Active Support evaluates load hooks on the loaded class, or yields it to the block on request.
    class LoadHook
      include RuboCop::Callbacksystems::Helpers

      def initialize(site, receiver:)
        @site = site
        @receiver = receiver
      end

      def base_receiver?
        if self_receiver?(resolved_receiver)
          self_on_base?
        elsif receiver.lvar_type?
          hook && yielded_base?(receiver)
        end
      end

      private
        attr_reader :site, :receiver

        def resolved_receiver
          RuboCop::Callbacksystems::Execution::LocalValue.resolve(receiver) || receiver
        end

        def self_on_base?
          origin = resolved_receiver || site
          hook && inside_hook?(origin, hook) && evaluated_on_base? && self_preserved_between?(origin, boundary: hook)
        end

        def hook
          @hook ||= site.each_ancestor(:any_block).find { active_record_hook?(it) }
        end

        def active_record_hook?(block)
          registration = block.send_node
          inside_hook?(site, block) && registration.method?(LOAD_HOOK_METHOD) &&
            unrooted_constant_name_of(registration.receiver) == "ActiveSupport" &&
            symbol_value_of(registration.first_argument) == :active_record
        end

        def inside_hook?(node, block)
          node.equal?(block.body) || node.each_ancestor.any? { it.equal?(block.body) }
        end

        def evaluated_on_base?
          options = hook.send_node.arguments.second
          if options&.hash_type?
            keywords = RuboCop::Callbacksystems::Hashes::KeywordOptions.new(options)
            !keywords.known?(:yield) || !literal_truthy?(keywords.option_for(:yield)&.value)
          else
            true
          end
        end

        def literal_truthy?(value)
          value&.recursive_basic_literal? && !value.falsey_literal?
        end

        def yielded_base?(receiver)
          value = RuboCop::Callbacksystems::Execution::LocalValue.new(receiver)
          if (expression = value.expression)
            expression.lvar_type? && yielded_base?(expression)
          else
            value.binding_block.equal?(hook)
          end
        end
    end

    # RuboCop can exclude Rails boot files from its project index while the application still loads them.
    class Configuration
      delegate :receivers, :concrete_receivers, :inflections_customized?, to: :settings
      delegate :uncertain?, to: :boot_sources

      def initialize(root, ruby_version:)
        @ruby_version = ruby_version
        @boot_sources = RuboCop::Callbacksystems::Rails::BootSources.new(root, ruby_version:)
      end

      def checksum
        @checksum ||= RuboCop::Callbacksystems::Source::FilesChecksum.for_paths(boot_sources.paths)
      end

      private
        attr_reader :boot_sources, :ruby_version

        def settings
          @settings ||= FileSettings.new(boot_sources.source_trees, ruby_version:)
        end
    end

    class ProjectSettings
      extend RuboCop::Callbacksystems::ProjectIndex::Cache

      SETTINGS_REFERENCES = SETTERS | [ :inflections, LOAD_HOOK_METHOD ] |
        RuboCop::Callbacksystems::Methods::Macros::DYNAMIC_DEFINITIONS |
        RuboCop::Callbacksystems::Methods::Macros::REFLECTIVE_DISPATCH |
        RuboCop::Callbacksystems::Methods::Macros::BOUND_METHOD_LOOKUPS

      def initialize(project_index)
        @project_index = project_index
        @settings = {}
      end

      def settings_for(ruby_version:)
        settings[ruby_version] ||= FileSettings.new(
          source_paths.map { source_at(it, ruby_version:) }, project_index:, ruby_version:
        )
      end

      private
        attr_reader :project_index, :settings

        def source_paths
          @source_paths ||= (setting_paths + base_definition_paths).uniq
        end

        def setting_paths
          project_index.method_references.filter_map do |reference|
            source_path_of(reference.location) if naming_reference?(reference)
          end
        end

        def naming_reference?(reference)
          SETTINGS_REFERENCES.include?(reference.name.delete_suffix("()").to_sym)
        end

        def source_path_of(location)
          location.to_file_path if location.uri.start_with?(RuboCop::Cop::ProjectIndexHelp::FILE_URI_PREFIX)
        end

        def base_definition_paths
          project_index[RuboCop::Callbacksystems::Rails::ClassNames::ACTIVE_RECORD_BASE]&.definitions.to_a
            .filter_map { source_path_of(it.location) }
        end

        def source_at(path, ruby_version:)
          RuboCop::Callbacksystems::Source::FileAst.ast(path, ruby_version:, project_index:)
        end
    end

    class FileSettings
      def initialize(roots, ruby_version:, project_index: nil)
        @roots = roots
        @ruby_version = ruby_version
        @project_index = project_index
      end

      def receivers
        @receivers ||= sources.flat_map { it.receivers.to_a }.to_set
      end

      def concrete_receivers
        @concrete_receivers ||= sources.flat_map { it.concrete_receivers.to_a }.to_set
      end

      def inflections_customized?
        roots.any? { Inflections.new(it, project_index:).customized? }
      end

      private
        attr_reader :roots, :ruby_version, :project_index

        def sources
          @sources ||= roots.map { RuboCop::Callbacksystems::Rails::TableNaming.new(it, project_index: nil, ruby_version:) }
        end
    end
end

# Adjacent verb routes for the same collection can read as one declaration of the resource.
#
# @example
#   # bad
#   get "/orders", to: "orders#index"
#   post "/orders", to: "orders#create"
#
#   # good
#   resources :orders, only: %i[ index create ]
class RuboCop::Cop::Callbacksystems::PreferResourcefulRoutes < RuboCop::Cop::Callbacksystems::Base
  include RuboCop::Callbacksystems::ClassStructure::SourceAnalysis

  MESSAGE = "Declare these collection routes together with resources instead of listing HTTP verbs."
  ROUTE_FILES = [ "routes.rb", "routes/**/*.rb" ]
  ROUTE_PATH = %r{(?:\A|/)config/(?:routes\.rb|routes/.+\.rb)\z}
  FRAGMENT_PATH = %r{(?:\A|/)config/routes/(.+)\.rb\z}

  def external_dependency_checksum
    [ super, routing_checksum ].join(":")
  end

  def on_new_investigation
    super
    @route_contexts = RouteContexts.new \
      processed_source, files: routing_files, project_index: source_project_index, declarations: declarations
    @standard_inflections = nil
    if collection_fragment? && standard_inflections_known?
      report_each Collection.new(processed_source.ast)
    end
  end

  def on_block(node)
    report_each Collection.new(node.body) if routing_block?(node) && standard_inflections_known?
  end

  alias on_numblock on_block
  alias on_itblock on_block

  private
    attr_reader :route_contexts

    def routing_checksum
      paths = ROUTE_FILES.map { "config/#{it}" }
      projects = routing_projects(project_index:)
      checksums = projects.roots.map { RuboCop::Callbacksystems::Source::FilesChecksum.for(paths, root: it) }
      checksums.append(RuboCop::Callbacksystems::Source::FilesChecksum.for_paths(projects.paths)).join(":")
    end

    def routing_projects(project_index:, ruby_version: config.target_ruby_version, additional_roots: [])
      RuboCop::Callbacksystems::Rails::BootSources::Projects.new \
        routing_roots | additional_roots, project_index:, ruby_version:
    end

    def routing_roots
      [ project_root, *ConfigurationRoots.new(project_root).paths, *included_routing_roots ].uniq.sort
    end

    def included_routing_roots
      includes = Array(cop_config["Include"]).grep(String)
      Dir.glob(includes, base: project_root).filter_map do |path|
        routing_root_of(File.expand_path(path, project_root))
      end
    end

    def routing_root_of(path)
      if (route = ROUTE_PATH.match(path))
        route.pre_match.presence || File::SEPARATOR
      end
    end

    def routing_files
      projects = routing_projects \
        project_index: source_project_index, ruby_version: processed_source.ruby_version,
        additional_roots: [ routing_root ]
      RoutingFiles.new(source_path, root: routing_root, projects:)
    end

    def routing_root
      routing_root_of(source_path) || project_root
    end

    def source_path
      File.expand_path(processed_source.file_path).tr("\\", "/")
    end

    def collection_fragment?
      FRAGMENT_PATH.match?(source_path) && !route_contexts.unsafe_grouping_at?
    end

    def standard_inflections_known?
      if @standard_inflections.nil?
        @standard_inflections = (!project_index || source_project_index_complete?) &&
          route_contexts.standard_boot_inflections? && source_inflections? != true
      end
      @standard_inflections
    end

    def source_inflections?
      RuboCop::Callbacksystems::Rails::TableNaming
        .new(processed_source.ast, project_index: source_project_index, ruby_version: processed_source.ruby_version)
        .inflections_customized?
    end

    def routing_block?(node)
      node.each_ancestor(:any_def).none? && route_scope?(node.send_node) && !route_contexts.unsafe_grouping_at?(node)
    end

    def route_scope?(call)
      if call_on_self?(call)
        %i[ concern constraints controller defaults namespace resource resources scope ].include?(call.method_name)
      elsif call.method?(:draw)
        call.receiver.call_type? && call.receiver.method?(:routes)
      end
    end

    class ConfigurationRoots
      def initialize(root)
        @pending = [ root ]
        @visited = Set.new
        @configurations = []
      end

      def paths
        visit(pending.pop) until pending.empty?
        configurations
      end

      private
        attr_reader :pending, :visited, :configurations

        def visit(workspace)
          if visited.add?(File.realpath(workspace))
            Dir.glob("**/*/", base: workspace).each do |directory|
              path = File.expand_path(directory, workspace)
              configurations << File.dirname(path) if File.basename(path) == "config"
              pending << path if File.symlink?(path)
            end
          end
        rescue SystemCallError
          nil
        end
    end

    class RoutingFiles
      Entry = Data.define(:path, :root, :name)

      delegate :roots, :boot_sources_for, to: :projects

      def initialize(source, root:, projects:)
        @source = source
        @root = root
        @projects = projects
      end

      def source_path
        @source_path ||= RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(source).path
      end

      def draw_destinations(name)
        name ? destinations.fetch(draw_name(File.expand_path("routes/#{name}.rb", "/config")), []) :
          destinations.values.flatten.uniq
      end

      def linked_roots(connections)
        neighbors = roots.index_with { [] }
        (connections + shared_roots).each do |origin, destination|
          neighbors.fetch(origin) << destination
          neighbors.fetch(destination) << origin
        end
        connected_to_root(neighbors)
      end

      def paths
        paths_to_roots.keys
      end

      def roots_for(paths)
        paths.flat_map { paths_to_roots.fetch(it) }.uniq
      end

      def paths_in(roots)
        roots.flat_map { paths_by_root.fetch(it).map(&:path) }.uniq
      end

      def root_containing(path)
        directory = RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(path).path
        physical_roots[physical_roots.keys.select { directory.start_with?(File.join(it, "")) }.max_by(&:length)]
      end

      private
        attr_reader :source, :root, :projects

        def destinations
          @destinations ||= entries.select(&:name).group_by(&:name).transform_values { it.map(&:path).uniq }
        end

        def entries
          @entries ||= paths_by_root.values.flatten
        end

        def paths_by_root
          @paths_by_root ||= roots.to_h { [ it, entries_in(it) ] }.tap do |entries|
            entries.fetch(root) << Entry.new(source_path, root, draw_name(source))
          end
        end

        def entries_in(root)
          config = File.join(root, "config")
          Dir.glob(ROUTE_FILES, base: config).map do |file|
            path = File.join(config, file)
            Entry.new(RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(path).path, root, draw_name(path))
          end
        end

        def draw_name(path)
          FRAGMENT_PATH.match(path)&.[](1)
        end

        def shared_roots
          @shared_roots ||= paths_to_roots.values.uniq.flat_map { it.combination(2).to_a }
        end

        def paths_to_roots
          @paths_to_roots ||= entries.group_by(&:path).transform_values { it.map(&:root).uniq }
        end

        def connected_to_root(neighbors)
          pending = [ root ]
          Set.new.tap do |visited|
            until pending.empty?
              candidate = pending.pop
              pending.concat(neighbors.fetch(candidate)) if visited.add?(candidate)
            end
          end
        end

        def physical_roots
          @physical_roots ||= roots.index_by { RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(it).path }
        end
    end

    class RouteContexts
      include RuboCop::Callbacksystems::Helpers

      CUSTOM_HELPER_SCOPES = %i[ resource member collection new ]
      RESOURCE_SCOPES = CUSTOM_HELPER_SCOPES + %i[ resources concern ]

      Scope = Data.define(:kind, :name)
      CUSTOM_HELPER = Scope.new(:custom_helper, nil)
      DESTINATION_OVERRIDE = Scope.new(:destination_override, nil)
      PLURAL = Scope.new(:resources, nil)
      UNKNOWN_CONCERN = Scope.new(:concern, nil)

      def initialize(source, files:, project_index:, declarations:)
        @source = source
        @files = files
        @project_index = project_index
        @declarations = declarations
        @references_by_path = {}
      end

      def unsafe_grouping_at?(node = nil)
        site = site_at(node)
        helper_changes.affects?(site.helper_scope) || destination_changes.affects?(site.destination_scope)
      end

      def standard_boot_inflections?
        configuration_roots.all? { standard_inflections_at?(it) }
      end

      private
        attr_reader :source, :files, :project_index, :declarations, :references_by_path

        delegate :source_path, :boot_sources_for, to: :files, private: true

        def site_at(node, path: source_path)
          Site.new(node, path:) { reference_for(it) }
        end

        def reference_for(call)
          Reference.new(call, files:)
        end

        def helper_changes
          @helper_changes ||= reachability_from(CUSTOM_HELPER, &:invoked_helper_scope)
        end

        def reachability_from(origin)
          edges = related_paths.each_with_object({}) do |path, children|
            references_at(path).each do |reference|
              if (targets = reference.child_scopes).any?
                parent = yield(site_at(reference.call, path:))
                (children[parent] ||= []).concat(targets)
              end
            end
          end
          Reachability.new(origin, edges:)
        end

        def related_paths
          @related_paths ||= files.paths_in(files.linked_roots(draw_connections))
        end

        def draw_connections
          @draw_connections ||= root_connections do |path|
            files.roots_for(references_at(path).flat_map(&:draw_paths))
          end
        end

        def root_connections
          files.paths.flat_map do |path|
            files.roots_for([ path ]).product(yield(path))
          end
        end

        def references_at(path)
          references_by_path[path] ||= nodes_in(source_at(path), :send, :csend)
            .map { reference_for(it) }.select(&:routing?)
        end

        def source_at(path)
          if path == source_path
            source.ast
          else
            RuboCop::Callbacksystems::Source::FileAst.ast(path, ruby_version: source.ruby_version, project_index:)
          end
        end

        def destination_changes
          @destination_changes ||= reachability_from(DESTINATION_OVERRIDE, &:destination_scope)
        end

        def configuration_roots
          @configuration_roots ||= files.linked_roots(draw_connections + mount_connections + boot_connections)
        end

        def mount_connections
          root_connections do |path|
            references_at(path).filter_map(&:mounted_constant).flat_map { engine_roots_for(it) }
          end
        end

        def engine_roots_for(constant)
          declarations.definitions_of(constant).filter_map { engine_root_of(it) }
        end

        def engine_root_of(definition)
          if rails_engine_class?(definition, declarations:)
            files.root_containing(definition.source_range.source_buffer.name)
          end
        end

        def boot_connections
          files.roots.flat_map do |root|
            boot_sources_for(root).dependency_roots.map { [ root, it ] }
          end
        end

        def standard_inflections_at?(root)
          boot = boot_sources_for(root)
          !boot.uncertain? && !RuboCop::Callbacksystems::Rails::TableNaming::FileSettings
            .new(boot.source_trees, project_index:, ruby_version: source.ruby_version).inflections_customized?
        end

        class Site
          include RuboCop::Callbacksystems::Helpers

          def initialize(node, path:, &reference_for)
            @node = node
            @path = path
            @reference_for = reference_for
          end

          def invoked_helper_scope
            case node.method_name
            when :resource then CUSTOM_HELPER
            when :resources then PLURAL
            else helper_scope
            end
          end

          def helper_scope
            scope = enclosing_scopes.find { RESOURCE_SCOPES.include?(it.method_name) && it.routing? }
            case scope&.method_name
            when *CUSTOM_HELPER_SCOPES then CUSTOM_HELPER
            when :resources then PLURAL
            when :concern then concern_scope(scope)
            else file_scope
            end
          end

          def destination_scope
            scope = enclosing_scopes.find { it.destination_override? || it.concern_definition? }
            if scope&.destination_override?
              DESTINATION_OVERRIDE
            elsif scope
              concern_scope(scope)
            else
              file_scope
            end
          end

          private
            attr_reader :node, :path, :reference_for

            def enclosing_scopes
              @enclosing_scopes ||= [ node, *node&.each_ancestor(:any_block) ].filter_map do |block|
                reference_for.call(block.send_node) if any_block_type?(block)
              end
            end

            def concern_scope(reference)
              Scope.new(:concern, Reference.name_of(reference.call.first_argument))
            end

            def file_scope
              Scope.new(:file, path)
            end
        end

        class Reachability
          def initialize(origin, edges:)
            @origin = origin
            @edges = edges
          end

          def affects?(scope)
            affected_scopes.include?(scope) || possible_concern?(scope)
          end

          private
            attr_reader :origin, :edges

            def affected_scopes
              @affected_scopes ||= Set.new.tap do |seen|
                pending = [ origin ]
                until pending.empty?
                  scope = pending.pop
                  pending.concat(children_of(scope)) if seen.add?(scope)
                end
              end
            end

            def children_of(scope)
              if scope == UNKNOWN_CONCERN
                edges.keys.select { it.kind == :concern } + edges.fetch(scope, [])
              elsif scope.kind == :concern
                edges.fetch(scope, []) + edges.fetch(UNKNOWN_CONCERN, [])
              else
                edges.fetch(scope, [])
              end
            end

            def possible_concern?(scope)
              if scope == UNKNOWN_CONCERN
                affected_scopes.any? { it.kind == :concern }
              elsif scope.kind == :concern
                affected_scopes.include?(UNKNOWN_CONCERN)
              end
            end
        end

        class Reference
          include RuboCop::Callbacksystems::Helpers

          ROUTE_REFERENCES = RESOURCE_SCOPES + %i[ concerns draw mount ]
          DESTINATION_OPTIONS = %i[ to action ]

          attr_reader :call
          delegate :method_name, to: :call

          class << self
            def name_of(node, through: nil)
              value = RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(node, through:)
              value.value if value&.type?(:str, :sym)
            end
          end

          def initialize(call, files:)
            @call = call
            @files = files
          end

          def child_scopes
            if fragment_draw?
              draw_paths.map { Scope.new(:file, it) }
            else
              concern_names.map { Scope.new(:concern, it) }
            end
          end

          def draw_paths
            @draw_paths ||= fragment_draw? ? files.draw_destinations(self.class.name_of(call.first_argument)) : []
          end

          def destination_override?
            if call.method?(:scope) || call.method?(:namespace)
              declaration.on_target? && DESTINATION_OPTIONS.any? { possible_option?(it) }
            end
          end

          def concern_definition?
            call.method?(:concern) && routing?
          end

          def routing?
            ROUTE_REFERENCES.include?(call.method_name) && call.each_ancestor(:any_def).none? && declaration.on_target?
          end

          def mounted_constant
            if call.method?(:mount)
              argument = RuboCop::Callbacksystems::Execution::LocalValue
                .resolve_stable(call.first_argument, through: call)
              case argument&.type
              when :const then argument
              when :hash then argument.keys.find(&:const_type?)
              end
            end
          end

          private
            attr_reader :files

            def fragment_draw?
              call.method?(:draw) && call.arguments.one? && !call.block_literal?
            end

            def concern_names
              if call.method?(:concerns)
                concern_names_in(declaration.positional_arguments)
              elsif call.method?(:resource) || call.method?(:resources)
                concern_option_names
              else
                []
              end
            end

            def concern_names_in(nodes)
              splats = RuboCop::Callbacksystems::Execution::PositionalSplats.new(nodes, through: call)
              splats.expanded.flat_map do |node|
                value = RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(node, through: call)
                if value.array_type?
                  concern_names_in(value.children)
                elsif value.falsey_literal?
                  []
                else
                  [ self.class.name_of(value, through: call) ]
                end
              end
            end

            def declaration
              @declaration ||= RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_lexical_scope(call)
            end

            def concern_option_names
              if routing_options.known?(:concerns)
                concern_names_in([ routing_options.option_for(:concerns)&.value ].compact)
              else
                [ nil ]
              end
            end

            def routing_options
              @routing_options ||= RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats \
                *declaration.keyword_options.elements, positional_options, through: call
            end

            def positional_options
              value = RuboCop::Callbacksystems::Execution::LocalValue
                .resolve_stable(declaration.positional_arguments.last, through: call)
              value if possible_options?(value)
            end

            def possible_options?(value)
              value && (value.hash_type? || !value.recursive_basic_literal?)
            end

            def possible_option?(name)
              option = routing_options.option_for(name)
              !routing_options.known?(name) || (option && !option.value.nil_type?)
            end
        end
    end

    class Collection
      include RuboCop::Callbacksystems::Helpers

      def initialize(body)
        @body = body
      end

      def each_offense
        statements_in(body).each_cons(2) do |first, second|
          if same_collection?(first, second)
            yield RuboCop::Callbacksystems::Offense.new(first.loc.selector, MESSAGE)
          end
        end
      end

      private
        attr_reader :body

        def same_collection?(first, second)
          Route.new(first).collection_with?(Route.new(second))
        end

        class Route
          include RuboCop::Callbacksystems::Helpers

          attr_reader :node

          def initialize(node)
            @node = node
          end

          def collection_with?(other)
            path && path == other.path && !node.method?(other.node.method_name)
          end

          def path
            if collection_call?
              resource = node.first_argument.value.delete_prefix("/")
              resource if resource.singularize != resource && collection_destination?(resource)
            end
          end

          private
            def collection_call?
              bare_send?(node) && collection_action && route_arguments?
            end

            def collection_action
              RuboCop::Callbacksystems::Rails::ActionController::COLLECTION_ACTIONS_BY_VERB[node.method_name]
            end

            def route_arguments?
              node.arguments.size == 2 && valid_path? && node.last_argument.hash_type?
            end

            def valid_path?
              node.first_argument.str_type? && node.first_argument.value.match?(%r{\A/?[a-z][a-z_]*\z})
            end

            def collection_destination?(resource)
              elements = node.last_argument.children
              elements.one? && elements.first.pair_type? && destination?(elements.first, resource:)
            end

            def destination?(pair, resource:)
              pair.key.sym_type? && pair.key.value == :to && pair.value.str_type? &&
                pair.value.value == "#{resource}##{collection_action}"
            end
        end
    end
end

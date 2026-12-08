# Reads Rails configuration files and the Ruby sources they load during boot.
class RuboCop::Callbacksystems::Rails::BootSources
  INITIALIZER_FILES = "config/initializers/**/*.rb"

  Entry = Data.define(:path, :root, :environment)

  def initialize(root, ruby_version:, project_index: nil)
    @root = root
    @ruby_version = ruby_version
    @pending = boot_entries_for(root, files: [ "config/application.rb" ], package_root: root)
    @loaded = {}
    @project_index = project_index
    @configuration_roots = ConfigurationRoots.new(root, project_index:)
    @configured_paths = ConfiguredPaths.new(configuration_roots)
    @bundle_selection = BundleSelection.new(root)
    @ambiguous_requirements = Set.new
    @relative_loads = if project_index
      RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.for(project_index)
    else
      RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.new(nil)
    end
  end

  def paths
    sources.keys.map(&:path) | @bundle&.manifest_paths.to_a | ambiguous_requirements.to_a
  end

  def dependency_roots
    sources
    configuration_roots.owners.map(&:package_root).uniq.excluding(root)
  end

  def source_trees
    sources.values
  end

  def uncertain?
    sources
    ambiguous_requirements.any? || configuration_roots.uncertain? || uncertain_configuration?
  end

  private
    attr_reader :root, :ruby_version, :pending, :loaded, :project_index, :configuration_roots,
      :configured_paths, :bundle_selection, :relative_loads, :ambiguous_requirements

    def boot_entries_for(directory, files:, package_root:)
      Dir.glob(files, base: directory).map { Entry.new(File.join(directory, it), package_root, nil) }
    end

    def sources
      @sources ||= begin
        loop do
          pending.shift(pending.size).each { read_source(it) }
          pending.concat(environment_entries)
          pending.concat(initializer_entries) if pending.empty?
          break if pending.empty?
        end
        loaded
      end
    end

    def read_source(entry)
      unless loaded.key?(entry)
        loaded[entry] = source_at(entry.path)
        process_configuration(entry)
      end
    end

    def source_at(path)
      RuboCop::Callbacksystems::Source::FileAst.ast(path, ruby_version:, project_index:)
    end

    def process_configuration(entry)
      source = loaded.fetch(entry)
      execution_of(source).each do |node|
        next if !@bundle && bundle_selection.record(node)

        if node.class_type?
          configuration_roots.record(node, source:)
        elsif node.call_type?
          process_call(node, entry:)
        end
      end
    end

    def execution_of(root)
      RuboCop::Callbacksystems::Execution::Immediate.new \
        root, follow_conditions: true, class_bodies: true, follow_callables: true
    end

    def process_call(call, entry:)
      if BundledGems.require?(call)
        bundle.entrypoints.each { read_source(it.with(environment: entry.environment)) }
      elsif bundle_setup?(call)
        bundle
      elsif (path = required_path_of(call))
        read_source(entry.with(path:))
      elsif call.method?(:root=)
        configuration_roots.record_assignment(call, entry:)
      else
        configured_paths.record(call, entry:)
      end
    end

    def bundle
      @bundle ||= BundledGems.new(bundle_selection) { source_at(it) }
    end

    def bundle_setup?(call)
      BundledGems.setup?(call) ||
        (!@bundle && relative_loads.literal_requirement?(call, feature: "bundler/setup.rb"))
    end

    def required_path_of(call)
      candidates = relative_loads.literal_required_paths(call, load_paths: @bundle&.load_paths.to_a)
      if candidates.many?
        ambiguous_requirements.merge(candidates)
        nil
      elsif candidates.empty?
        @bundle&.record_requirement(relative_loads.literal_required_feature(call))
        nil
      else
        candidates.first
      end
    end

    def environment_entries
      configuration_roots.owners.flat_map { configured_paths.environment_entries(it) }.reject { loaded.key?(it) }
    end

    def initializer_entries
      defaults = configuration_roots.owners.flat_map do |owner|
        owner.directories.flat_map do |directory|
          boot_entries_for(directory, files: INITIALIZER_FILES, package_root: owner.package_root)
        end
      end
      (defaults | configured_paths.initializer_entries).reject { loaded.key?(it) }
    end

    def uncertain_configuration?
      configured_paths.uncertain? || (@bundle.present? && @bundle.uncertain?)
    end

    class Projects
      def initialize(roots, project_index:, ruby_version:)
        @pending = roots.dup
        @sources = {}
        @project_index = project_index
        @ruby_version = ruby_version
      end

      def roots
        inventory.keys.sort
      end

      def paths
        inventory.values.flat_map(&:paths)
      end

      def boot_sources_for(root)
        inventory.fetch(root)
      end

      private
        attr_reader :pending, :sources, :project_index, :ruby_version

        def inventory
          until pending.empty?
            root = pending.pop
            unless sources.key?(root)
              sources[root] = RuboCop::Callbacksystems::Rails::BootSources.new(root, project_index:, ruby_version:)
              pending.concat(sources.fetch(root).dependency_roots)
            end
          end
          sources
        end
    end

    class ConfigurationRoots
      include RuboCop::Callbacksystems::Helpers

      def initialize(root, project_index:)
        @application = Owner.new(root)
        @project_index = project_index
        @declarations = {}.compare_by_identity
        @owners_by_class = {}.compare_by_identity
        @owners_by_name = {}
        @unresolved_assignments = []
      end

      def uncertain?
        owners.any?(&:uncertain?) || unresolved_assignments.any?
      end

      def owners
        [ application, *owners_by_class.values ].uniq
      end

      def record(definition, source:)
        declarations = declarations_for(source)
        name = declarations.qualified_name_of(definition)
        if (owner = declared_owner(definition, declarations:, name:))
          owners_by_class[definition] = owner
          owners_by_name[name] = owner
        end
      end

      def record_assignment(call, entry:)
        if (configuration = configuration_of(call.receiver))
          owner = owner_of(configuration, package_root: entry.root)
          if owner
            owner.record(call, certain: AssignmentSite.new(call).direct?, environment: entry.environment)
          else
            unresolved_assignments << call
          end
        end
      end

      def configuration_of(node)
        value = RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(node)
        value if value&.call_type? && value.method?(:config)
      end

      def owner_of(configuration, package_root:)
        receiver = RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(configuration.receiver)
        if self_receiver?(receiver)
          if (definition = configuration.each_ancestor(:class).first)
            owners_by_class[definition]
          else
            owners.find { it.package_root == package_root }
          end
        elsif rails_application?(receiver)
          application
        elsif receiver.const_type?
          owners_by_name[owner_name_of(receiver)]
        end
      end

      private
        attr_reader :application, :project_index, :declarations, :owners_by_class, :owners_by_name,
          :unresolved_assignments

        def declarations_for(source)
          declarations[source] ||= RuboCop::Callbacksystems::ClassStructure::Declarations.new(source, project_index:)
        end

        def declared_owner(definition, declarations:, name:)
          if rails_application_class?(definition, declarations:)
            application
          elsif owners_by_name.key?(name)
            owners_by_name[name]
          elsif rails_engine_class?(definition, declarations:) &&
              (root = library_root_of(definition.source_range.source_buffer.name))
            Owner.new(root)
          end
        end

        def library_root_of(path)
          Pathname.new(path).dirname.ascend.lazy.filter_map do |directory|
            RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(directory.to_s).path if directory.join("lib").exist?
          end.first
        end

        def owner_name_of(receiver)
          declarations = declarations_for(receiver.each_ancestor.to_a.last || receiver)
          declarations.namespace_name_of(receiver) || begin
            reference = RuboCop::Callbacksystems::ClassStructure::Declarations::LocalReference.new(receiver)
            reference.candidate_names.find { owners_by_name.key?(it) || declarations.constant_declared?(it) }
          end
        end

        class Owner
          include RuboCop::Callbacksystems::Helpers

          attr_reader :package_root

          def initialize(package_root)
            @package_root = package_root
            @configured_root = package_root
            @environment_roots = {}
          end

          def directories
            [ directory, *environment_roots.values.compact ].uniq
          end

          def directory
            configured_root || package_root
          end

          def directory_in(environment)
            environment_roots[environment] || directory
          end

          def uncertain?
            configured_root.nil? || environment_roots.any? { |_, root| root != directory }
          end

          def record(assignment, certain:, environment:)
            root = LiteralPath.new(assignment.first_argument).path if certain
            if environment
              environment_roots[environment] = root
            else
              @configured_root = root
            end
          end

          private
            attr_reader :configured_root, :environment_roots
        end
    end

    class AssignmentSite
      include RuboCop::Callbacksystems::Helpers

      def initialize(node)
        @node = node
      end

      def direct?
        statements_in(scope).include?(node)
      end

      private
        attr_reader :node

        def scope
          definition = node.each_ancestor(:class, :module, :sclass).first
          definition ? definition.body : (node.each_ancestor.to_a.last || node)
        end
    end

    class LiteralPath
      include RuboCop::Callbacksystems::Helpers

      def initialize(expression, base: nil)
        @expression = expression
        @base = base
      end

      def path
        if (path = absolute_path)
          RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(path).path
        end
      end

      private
        attr_reader :expression, :base

        def absolute_path
          if literal_path?
            File.expand_path(value.value, base)
          elsif file_expansion?
            expanded_path
          end
        end

        def literal_path?
          value&.str_type? && (base || File.absolute_path?(value.value))
        end

        def value
          @value ||= RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(expression)
        end

        def file_expansion?
          value&.call_type? && value.method?(:expand_path) && %w[ File ::File ].include?(value.receiver&.source)
        end

        def expanded_path
          path, directory = value.arguments
          if value.arguments.size.between?(1, 2) && path.str_type?
            if File.absolute_path?(path.value)
              File.expand_path(path.value)
            elsif source_directory?(directory)
              File.expand_path(path.value, File.dirname(value.source_range.source_buffer.name))
            end
          end
        end

        def source_directory?(node)
          call_on_self?(node) && node.method?(:__dir__)
        end
    end

    class ConfiguredPaths
      include RuboCop::Callbacksystems::Helpers

      INITIALIZERS = "config/initializers"
      ENVIRONMENTS = "config/environments"
      KEYS = [ INITIALIZERS, ENVIRONMENTS ]
      ADDITIONS = %i[ << push unshift concat ]
      Change = Data.define(:owner, :key, :paths, :environment, :replacement)

      def initialize(configuration_roots)
        @configuration_roots = configuration_roots
        @changes = []
        @uncertain = false
      end

      def record(call, entry:)
        registration = Registration.new(call, configuration_roots:)
        if registration.configuration && registration.key
          record_change(registration, entry:)
        end
      end

      def environment_entries(owner)
        environment_paths(owner).flat_map do |path|
          files_at(path).filter_map do |file|
            if File.file?(file)
              environment = File.basename(file, ".rb") unless file == path
              Entry.new(file, owner.package_root, environment)
            end
          end
        end
      end

      def initializer_entries
        changes.filter { it.key == INITIALIZERS && it.owner }.flat_map do |change|
          change.paths.flat_map { initializer_entries_in(it, change:) }
        end
      end

      def uncertain?
        uncertain || changes.any? { it.owner.nil? }
      end

      private
        attr_reader :configuration_roots, :changes, :uncertain

        def record_change(registration, entry:)
          paths = registration.arguments.flat_map { literal_paths(it, through: registration.assignment) }
          @uncertain = true if paths.any?(&:nil?)
          replacement = paths.none?(&:nil?) && replaces_paths?(registration.assignment, environment: entry.environment)
          if replacement || paths.compact.any?
            owner = configuration_roots.owner_of(registration.configuration, package_root: entry.root)
            changes << Change.new(owner, registration.key, paths.compact, entry.environment, replacement)
          end
        end

        def literal_paths(argument, through:)
          value = RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(argument, through:)
          case value&.type
          when :str then [ value.value ]
          when :array then value.children.flat_map { literal_paths(it, through:) }
          else [ nil ]
          end
        end

        def replaces_paths?(assignment, environment:)
          if environment.nil? && %i[ []= add ].include?(assignment.method_name)
            AssignmentSite.new(assignment).direct?
          end
        end

        def environment_paths(owner)
          paths = [ File.join(owner.directory, ENVIRONMENTS) ]
          changes_for(owner, key: ENVIRONMENTS).reduce(paths) do |configured, change|
            incoming = change.paths.map { File.expand_path(it, owner.directory) }
            change.replacement ? incoming : configured | incoming
          end
        end

        def changes_for(owner, key:)
          changes.select { it.key == key && it.owner.equal?(owner) && it.environment.nil? }
        end

        def files_at(path)
          if File.directory?(path)
            Dir.glob("**/*.rb", base: path).map { File.join(path, it) }
          else
            [ path ]
          end
        end

        def initializer_entries_in(path, change:)
          location = File.expand_path(path, change.owner.directory_in(change.environment))
          files_at(location).map { Entry.new(it, change.owner.package_root, change.environment) }
        end

        class Registration
          attr_reader :assignment

          def initialize(assignment, configuration_roots:)
            @assignment = assignment
            @configuration_roots = configuration_roots
          end

          def configuration
            @configuration ||= if paths&.call_type? && paths.method?(:paths)
              configuration_roots.configuration_of(paths.receiver)
            end
          end

          def key
            value = stable_value(key_argument)
            value.value if value&.str_type? && KEYS.include?(value.value)
          end

          def arguments
            if appends?
              assignment.arguments
            else
              replacement_paths
            end
          end

          private
            attr_reader :configuration_roots

            def paths
              appends? ? stable_value(path_lookup&.receiver) : receiver
            end

            def appends?
              ADDITIONS.include?(assignment.method_name)
            end

            def stable_value(node)
              RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(node)
            end

            def path_lookup
              receiver if receiver&.call_type? && receiver.method?(:[])
            end

            def receiver
              @receiver ||= stable_value(assignment.receiver)
            end

            def key_argument
              appends? ? path_lookup.first_argument : assignment.first_argument
            end

            def replacement_paths
              case assignment.method_name
              when :[]= then assignment.arguments.drop(1)
              when :add then added_paths
              else []
              end
            end

            def added_paths
              options = RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats \
                *assignment.arguments.drop(1), through: assignment
              if %i[ with glob ].all? { options.known?(it) } && !options.option_for(:glob)
                [ options.option_for(:with)&.value || assignment.first_argument ]
              else
                [ nil ]
              end
            end
        end
    end

    class BundleSelection
      include RuboCop::Callbacksystems::Helpers

      ALTERNATE_MANIFEST = "gems.rb"

      def initialize(root)
        alternate_path = File.join(root, ALTERNATE_MANIFEST)
        @default_path = File.file?(alternate_path) ? alternate_path : File.join(root, "Gemfile")
        @selected_path = default_path
        @explicit = false
      end

      def lockfile
        File.basename(path) == ALTERNATE_MANIFEST ? File.join(File.dirname(path), "gems.locked") : "#{path}.lock"
      end

      def path
        selected_path || default_path
      end

      def uncertain?
        selected_path.nil?
      end

      def record(node)
        if (value = assigned_path(node))
          record_path(node, value:) unless node.or_asgn_type? && explicit
          true
        end
      end

      private
        attr_reader :default_path, :selected_path, :explicit

        def assigned_path(node)
          if node.or_asgn_type?
            node.rhs if environment_entry?(node.lhs, method: :[])
          elsif environment_entry?(node, method: :[]=)
            node.last_argument
          end
        end

        def environment_entry?(node, method:)
          node.call_type? && node.method?(method) && unrooted_constant_name_of(node.receiver) == "ENV" &&
            (node.first_argument in [ :str, "BUNDLE_GEMFILE" ])
        end

        def record_path(node, value:)
          @explicit = true
          @selected_path = if AssignmentSite.new(node).direct?
            LiteralPath.new(value, base: File.dirname(default_path)).path
          end
        end
    end

    class BundledGems
      include RuboCop::Callbacksystems::Helpers

      Manifest = Data.define(:path, :path_scope)

      class << self
        def require?(call)
          call.method?(:require) && bundler_receiver?(call)
        end

        def setup?(call)
          call.method?(:setup) && bundler_receiver?(call)
        end

        private
          def bundler_receiver?(call)
            call.receiver&.const_type? && call.receiver.const_name == "Bundler"
          end
      end

      def initialize(selection, &source_at)
        @selection = selection
        @source_at = source_at
        @manifests = Set.new
        @visited = Set.new
        @unresolved_manifests = Set.new
        @unresolved_requirements = Set.new
      end

      def manifest_paths
        specifications = dependencies.flat_map(&:specification_paths)
        [ *manifests, selection.lockfile, *specifications ]
      end

      def entrypoints
        dependencies.flat_map(&:entrypoints)
      end

      def load_paths
        @load_paths ||= dependencies.flat_map(&:library_paths).uniq
      end

      def uncertain?
        selection.uncertain? || dependencies.any?(&:uncertain?) ||
          unresolved_manifests.any? || unresolved_requirements.any?
      end

      def record_requirement(feature)
        if feature && dependencies.any? { it.unknown_provider_of?(feature.delete_suffix(".rb")) }
          unresolved_requirements.add(feature)
        end
      end

      private
        attr_reader :selection, :source_at, :manifests, :visited, :unresolved_manifests, :unresolved_requirements

        def dependencies
          @dependencies ||= dependencies_in(Manifest.new(selection.path, nil))
        end

        def dependencies_in(manifest)
          manifests.add(manifest.path)
          if visited.add?(visit_key(manifest))
            source = source_at.call(manifest.path)
            RuboCop::Callbacksystems::Execution::Immediate.new(source, follow_conditions: true)
              .sends.flat_map { dependencies_from(it, inherited_path: manifest.path_scope) }
          else
            []
          end
        end

        def visit_key(manifest)
          if (range = manifest.path_scope&.source_range)
            [ manifest.path, range.source_buffer.name, range.begin_pos ]
          else
            [ manifest.path ]
          end
        end

        def dependencies_from(declaration, inherited_path:)
          if call_on_self?(declaration) && declaration.method?(:gem)
            [ Dependency.new(declaration, path_scope: path_scope_of(declaration) || inherited_path, source_at:) ]
          elsif call_on_self?(declaration) && declaration.method?(:eval_gemfile)
            included_dependencies(declaration, path_scope: path_scope_of(declaration) || inherited_path)
          else
            []
          end
        end

        def path_scope_of(declaration)
          declaration.each_ancestor(:any_block).map(&:send_node).find { call_on_self?(it) && it.method?(:path) }
        end

        def included_dependencies(declaration, path_scope:)
          manifest = declaration.source_range.source_buffer.name
          included = LiteralPath.new(declaration.first_argument, base: File.dirname(manifest)).path
          if declaration.arguments.one? && File.file?(included.to_s)
            dependencies_in(Manifest.new(included, path_scope))
          else
            manifests.add(included) if included
            unresolved_manifests.add(manifest)
            []
          end
        end

        class Dependency
          include RuboCop::Callbacksystems::Helpers

          def initialize(call, path_scope:, source_at:)
            @call = call
            @path_scope = path_scope
            @source_at = source_at
          end

          def entrypoints
            if package_root && features
              features.flat_map { files_for(it) }.map { Entry.new(it, package_root, nil) }
            else
              []
            end
          end

          def library_paths
            if package_root
              specification.directories.to_a.map { File.expand_path(it, package_root) }
            else
              []
            end
          end

          def specification_paths
            package_root ? specification.paths : []
          end

          def uncertain?
            if directory
              !features || unknown_library_paths?
            else
              !options.known?(:path)
            end
          end

          def unknown_provider_of?(feature)
            if directory && !package_root
              default_features.to_a.any? { feature == it || feature.start_with?("#{it}/") }
            end
          end

          private
            attr_reader :call, :path_scope, :source_at

            def package_root
              @package_root ||= LiteralPath.new(directory, base: directory_base).path
            end

            def directory
              @directory ||= literal_of(path_option&.value || path_scope&.first_argument)
            end

            def literal_of(node)
              RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(node, through: call)
            end

            def path_option
              options.option_for(:path)
            end

            def options
              @options ||= RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats \
                (call.last_argument if call.last_argument&.hash_type?), through: call
            end

            def directory_base
              origin = path_option ? call : (path_scope || call)
              File.dirname(origin.source_range.source_buffer.name)
            end

            def features
              @features ||= features_for(literal_of(options.option_for(:require)&.value)) if options.known?(:require)
            end

            def features_for(required)
              if required.nil? || required.true_type?
                default_features
              elsif required.falsey_literal?
                []
              elsif required.str_type?
                [ required.value ]
              elsif required.array_type?
                literal_features(required.children)
              end
            end

            def default_features
              [ gem_name, gem_name.tr("-", "/") ].uniq if gem_name
            end

            def gem_name
              value = literal_of(call.first_argument)
              value.value if value&.str_type?
            end

            def literal_features(nodes)
              values = nodes.map { literal_of(it) }
              values.map(&:value) if values.all?(&:str_type?)
            end

            def files_for(feature)
              filename = "#{feature.delete_suffix(".rb")}.rb"
              candidate = library_paths.lazy.map { File.expand_path(filename, it) }.find { File.file?(it) }
              if candidate
                [ candidate ]
              elsif specification.paths.empty?
                Dir.glob("**/*.rb", base: package_root).filter_map do |path|
                  File.join(package_root, path) if path == filename || path.end_with?("/#{filename}")
                end
              else
                []
              end
            end

            def specification
              @specification ||= Specification.new(package_root, name: gem_name, source_at:)
            end

            def unknown_library_paths?
              if package_root
                specification.directories.nil?
              else
                features.any?
              end
            end
        end

        class Specification
          include RuboCop::Callbacksystems::Helpers

          PATH_WRITERS = %i[ require_paths= require_path= ]
          PATH_REFERENCES = [ :require_paths, *PATH_WRITERS ]

          def initialize(root, name:, source_at:)
            @root = root
            @name = name
            @source_at = source_at
          end

          def directories
            @directories ||= if paths.empty?
              [ "lib" ]
            elsif paths.one? && (definition = specification_block)
              declared_directories(definition)
            end
          end

          def paths
            @paths ||= begin
              named = File.join(root, "#{name}.gemspec")
              File.file?(named) ? [ named ] : Dir.glob(File.join(root, "*.gemspec"))
            end
          end

          private
            attr_reader :root, :name, :source_at

            def specification_block
              blocks = nodes_in(source_at.call(paths.first), :any_block).select { specification_block?(it) }
              blocks.first if blocks.one?
            end

            def specification_block?(block)
              call = block.send_node
              call.method?(:new) && unrooted_constant_name_of(call.receiver) == "Gem::Specification"
            end

            def declared_directories(definition)
              references = path_references_in(definition)
              if references.empty?
                [ "lib" ]
              elsif references.all? { direct_assignment?(it, definition:) }
                literal_directories(references.last)
              end
            end

            def path_references_in(definition)
              parameter = definition.argument_list.first
              RuboCop::Callbacksystems::Execution::Immediate.new(definition.body, follow_conditions: true)
                .sends.select do |call|
                  PATH_REFERENCES.include?(call.method_name) &&
                    RuboCop::Callbacksystems::Execution::LocalValue.new(call.receiver).reads_parameter?(parameter)
                end
            end

            def direct_assignment?(call, definition:)
              PATH_WRITERS.include?(call.method_name) && statements_in(definition.body).include?(call)
            end

            def literal_directories(call)
              value = RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(call.first_argument)
              if call.method?(:require_path=)
                [ value.value ] if value.str_type?
              elsif value.array_type? && value.children.all?(&:str_type?)
                value.children.map(&:value)
              end
            end
        end
    end
end

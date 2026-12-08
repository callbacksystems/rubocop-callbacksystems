# Replays literal top-level loads from the entry files visible in the project snapshot.
class RuboCop::Callbacksystems::ProjectIndex::RelativeLoads
  extend RuboCop::Callbacksystems::ProjectIndex::Cache
  include RuboCop::Callbacksystems::Helpers
  include RuboCop::Cop::ProjectIndexHelp

  LOAD_KINDS = { require: :require, require_relative: :require, load: :load }
  LOAD_REFERENCES = LOAD_KINDS.keys | RuboCop::Callbacksystems::Methods::Macros::REFLECTIVE_DISPATCH |
    RuboCop::Callbacksystems::Methods::Macros::BOUND_METHOD_LOOKUPS

  class << self
    def kind_of(invocation, owners:)
      if (selector = invocation&.operation) && LOAD_KINDS.key?(selector)
        kernel_receiver = if owners
          invocation.possible_kernel_receiver? { owners.declared_name_for(it) }
        else
          invocation.possible_kernel_receiver?
        end
        kind_for(selector, kernel_receiver:)
      end
    end

    def kind_for(selector, kernel_receiver:)
      LOAD_KINDS[selector] if kernel_receiver
    end
  end

  def initialize(project_index)
    @project_index = project_index
    @owners = RuboCop::Callbacksystems::ProjectIndex::MutationOwners.new(project_index) if project_index
    @statements_by_path = {}
    @orders_by_paths = {}
    @canonical_paths = {}
  end

  def precedes?(statement, later:)
    positions = orders_for([ path_of(statement), path_of(later) ]).filter_map do |order|
      last = position_of(later, in_order: order)
      [ position_of(statement, in_order: order), last ] if last
    end
    comparisons = positions.map { |first, last| first < last if first }.uniq
    comparisons.first if comparisons.size == 1
  end

  def orders_for(paths)
    key = paths.map { canonical_path_of(it) }.freeze
    orders_by_paths[key] ||= resolved_orders_for(key)
  end

  def literal_required_path(statement, indexed_only: true)
    load = Load.new(statement, owners:)
    required_path_of(load, from: path_of(statement), indexed_only:) if load.require?
  end

  def literal_required_paths(statement, load_paths:)
    load = Load.new(statement, owners:)
    if load.require?
      if (path = load.path_from(path_of(statement)))
        [ path ]
      else
        load.paths_on(load_paths)
      end
    else
      []
    end
  end

  def literal_requirement?(statement, feature:)
    literal_required_feature(statement) == feature
  end

  def literal_required_feature(statement)
    load = Load.new(statement, owners:)
    load.search_feature if load.require?
  end

  private
    attr_reader :project_index, :owners, :statements_by_path, :orders_by_paths, :canonical_paths

    def canonical_path_of(path)
      canonical_paths[path] ||= RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(path).path
    end

    def resolved_orders_for(paths)
      orders = entry_paths_for(paths).map do |path|
        statements_loaded_from(path, loaded: Set.new, methods: TopLevelMethods.new(owners))
      end
      orders.any? { uncertain_order?(it, paths:) } ? [] : orders
    end

    def entry_paths_for(paths)
      seen = Set.new
      pending = paths.to_a.reverse
      until pending.empty?
        path = pending.pop
        pending.concat(callers_of(path)) if seen.add?(path)
      end
      seen.select { callers_of(it).empty? }
    end

    def callers_of(path)
      callers_by_path.fetch(path, [])
    end

    def callers_by_path
      @callers_by_path ||= requiring_paths.flat_map { edges_from(it) }.group_by(&:first)
        .transform_values { it.map(&:last) }
    end

    def requiring_paths
      project_index.method_references.filter_map do |reference|
        location = reference.location
        if LOAD_REFERENCES.include?(reference.name.delete_suffix("()").to_sym) &&
            location.uri.start_with?(FILE_URI_PREFIX)
          canonical_path_of(location.to_file_path)
        end
      end.uniq
    end

    def edges_from(path)
      methods = TopLevelMethods.new(owners)
      statements_at(path).filter_map do |statement|
        methods.record(statement)
        if (feature = required_path_of(methods.unshadowed_load_of(statement), from: path))
          [ feature, path ]
        end
      end
    end

    def statements_at(path)
      statements_by_path[path] ||= begin
        root = RuboCop::Callbacksystems::Source::FileAst.ast(path, ruby_version: RUBY_VERSION.to_f, project_index:)
        RuboCop::Callbacksystems::Execution::Returns.through(statements_in(root))
          .reject { it.return_type? && it.child_nodes.empty? }
      end
    end

    def required_path_of(load, from:, indexed_only: true)
      if (path = load&.path_from(from))
        path if !indexed_only || indexed_paths.include?(path)
      end
    end

    def indexed_paths
      @indexed_paths ||= project_index.documents.filter_map do |document|
        next unless document.uri.start_with?(FILE_URI_PREFIX)

        RuboCop::Callbacksystems::ProjectIndex::SourceFile.for_document(document).path
      end.to_set
    end

    def statements_loaded_from(path, loaded:, methods:)
      if loaded.add?(path)
        statements_at(path).flat_map do |statement|
          methods.record(statement)
          load = methods.unshadowed_load_of(statement)
          feature = required_path_of(load, from: path) if load&.require?
          feature ? statements_loaded_from(feature, loaded:, methods:) : [ statement ]
        end
      else
        []
      end
    end

    def uncertain_order?(order, paths:)
      Preloads.new(order, paths:, owners:) { path_of(it) }.possible?
    end

    def path_of(node)
      canonical_path_of(node.source_range.source_buffer.name)
    end

    def position_of(node, in_order:)
      uri = RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(path_of(node)).uri
      location = RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(node.source_range, uri:)
      in_order.index do |statement|
        if path_of(statement) == path_of(node)
          RuboCop::Callbacksystems::ProjectIndex::Location.for_ast(statement.source_range, uri:).covers?(location)
        end
      end
    end

    class TopLevelMethods
      include RuboCop::Callbacksystems::Helpers

      def initialize(owners)
        @owners = owners
        @instance_definitions = {}
        @singleton_definitions = {}
        @singleton_namespaces = {}.compare_by_identity
      end

      def unshadowed_load_of(statement)
        load = Load.new(statement, owners:)
        load unless definition_for(load)
      end

      def definition_for(load)
        if load.implicit?
          namespace = implicit_namespace_at(load.statement)
          singleton_definitions[[ namespace, load.name ]] || instance_definitions[load.name]
        elsif (namespace = load.receiver_namespace)
          singleton_definitions[[ namespace, load.name ]]
        end
      end

      def record(statement, namespace: nil)
        if statement.type?(:class, :module)
          if (owner = namespace_of(statement))
            statements_in(statement.body).each { record(it, namespace: owner) }
          end
        elsif singleton_section?(statement)
          statements_in(statement.body).flat_map { instance_method_definitions_in(it) }
            .each { record_singleton(it, namespace:) }
        else
          method_definitions_of(statement).each { record_definition(it, namespace:) }
        end
      end

      private
        attr_reader :owners, :instance_definitions, :singleton_definitions, :singleton_namespaces

        def implicit_namespace_at(statement)
          definition = enclosing_method_of(statement)
          singleton_namespaces.fetch(definition) do
            if (owner = enclosing_class_or_module_of(statement))
              namespace_of(owner)
            end
          end
        end

        def namespace_of(owner)
          reference = owner.identifier
          owners.declared_name_for(reference) if constant_name_of(reference)
        end

        def record_singleton(definition, namespace:)
          singleton_definitions[[ namespace, definition.method_name ]] = definition
          singleton_namespaces[definition] = namespace
        end

        def record_definition(definition, namespace:)
          if definition.def_type?
            instance_definitions[definition.method_name] = definition if namespace.nil?
          elsif definition.receiver.self_type?
            record_singleton(definition, namespace:)
          elsif constant_name_of(definition.receiver) && (receiver = owners.declared_name_for(definition.receiver))
            record_singleton(definition, namespace: receiver)
          end
        end
    end

    # Top-level methods become available at their definition and can load a file when invoked later.
    class Preloads
      include RuboCop::Callbacksystems::Helpers

      def initialize(order, paths:, owners:, &source_path)
        @order = order
        @paths = paths
        @owners = owners
        @source_path = source_path
        @methods = TopLevelMethods.new(owners)
      end

      def possible?
        order.any? do |statement|
          methods.record(statement)
          loads_from?(Frame.new(statement, {}), seen: Set.new)
        end
      end

      private
        attr_reader :order, :paths, :owners, :source_path, :methods

        def loads_from?(frame, seen:)
          execution = RuboCop::Callbacksystems::Execution::Immediate.new \
            frame.body, follow_conditions: true, class_bodies: true, follow_callables: true
          execution.sends.any? do |call|
            load = Load.new(call, owners:) { frame.literal_of(it, through: call) }
            load.repeatable? || load.could_load?(paths, from: source_path.call(frame.body)) ||
              helper_loads_from?(load, seen:)
          end
        end

        def helper_loads_from?(load, seen:)
          if (definition = methods.definition_for(load))
            Arguments.new(load, definition:).execution_frames.any? do |frame|
              seen.add?(frame) && loads_from?(frame, seen:)
            end
          end
        end

        class Frame < Data.define(:body, :bindings)
          def literal_of(argument, through:)
            value = RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(argument, through:)
            if value.str_type?
              value
            else
              bound_string(argument)
            end
          end

          private
            def bound_string(argument)
              if argument.call_type?
                keyword_rest_value(argument)
              elsif (value = bound_value(argument))&.str_type?
                value
              end
            end

            def keyword_rest_value(argument)
              if %i[ [] fetch ].include?(argument.method_name) && argument.arguments.one?
                rest = bound_value(argument.receiver)
                rest[argument.first_argument.value] if rest.is_a?(Hash) && argument.first_argument.sym_type?
              end
            end

            def bound_value(argument)
              read = RuboCop::Callbacksystems::Execution::LocalValue.new(argument)
              bindings.find { |parameter, _| read.reads_parameter?(parameter) }&.last
            end
        end

        class Arguments
          include RuboCop::Callbacksystems::Helpers

          def initialize(load, definition:)
            @load = load
            @definition = definition
            @parameters = definition.arguments.children
            @bindings = {}
          end

          def execution_frames
            @execution_frames ||= begin
              bind_parameters
              [ *defaults, definition.body ].compact.map { Frame.new(it, bindings) }
            end
          end

          private
            attr_reader :load, :definition, :parameters, :bindings

            def bind_parameters
              parameters.each do |parameter|
                value = bound_value_of(parameter)
                bindings[parameter] = value if value
              end
            end

            def bound_value_of(parameter)
              case parameter.type
              when :arg, :optarg then literal_or_default(parameter, input: positional_bindings[parameter]&.first)
              when :kwarg, :kwoptarg then keyword_value_of(parameter)
              when :kwrestarg then unbound_keywords
              end
            end

            def literal_or_default(parameter, input:)
              if input
                literal(input)
              elsif (default = parameter.default_value)
                Frame.new(default, bindings).literal_of(default, through: default)
              end
            end

            def literal(value)
              literal = load.literal_of(value) if value
              literal if literal&.str_type?
            end

            def positional_bindings
              @positional_bindings ||= RuboCop::Callbacksystems::Methods::PositionalParameters.new(parameters)
                .bindings_for(positionals)
            end

            def positionals
              @positionals ||= keyword_hash ? load.arguments[0...-1] : load.arguments
            end

            def keyword_hash
              hash = load.last_argument
              hash if RuboCop::Callbacksystems::Hashes::KeywordOptions.argument_hash?(hash, parameters:)
            end

            def keyword_value_of(parameter)
              if keywords.known?(parameter.name)
                literal_or_default(parameter, input: keywords.option_for(parameter.name)&.value)
              end
            end

            def keywords
              @keywords ||= RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats \
                keyword_hash, through: load.statement
            end

            def unbound_keywords
              keywords.effective_elements.each_with_object({}) do |entry, result|
                if (name = symbol_value_of(entry.key) if entry.pair_type?) && free_keyword?(name)
                  value = literal(keywords.option_for(name)&.value)
                  result[name] = value if value
                end
              end
            end

            def free_keyword?(name)
              parameters.none? { it.type?(:kwarg, :kwoptarg) && it.name == name }
            end

            def defaults
              RuboCop::Callbacksystems::Methods::ParameterDefaults.new(parameters)
                .evaluated_by(positional_count:, keywords:)
            end

            def positional_count
              positionals.size unless positionals.any? { it.type?(:splat, :forwarded_args, :forwarded_restarg) }
            end
        end
    end

    class Load
      include RuboCop::Callbacksystems::Helpers

      RUBY_EXTENSION = ".rb"
      NATIVE_EXTENSIONS = %w[ .so .o ] + RbConfig::CONFIG.values_at("DLEXT", "DLEXT2").compact.map { ".#{it}" }

      attr_reader :statement

      def initialize(statement, owners:, &resolve_literal)
        @statement = statement
        @invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(statement)
        @owners = owners
        @resolve_literal = resolve_literal
      end

      def could_load?(paths, from:)
        if (path = path_from(from))
          paths.include?(path)
        elsif (literal = ruby_feature)
          paths.any? { it.end_with?("/#{literal.delete_prefix("./")}") }
        end
      end

      def path_from(file)
        if (literal = ruby_feature) && (path = explicit_path_of(literal, from: file))
          RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(path).path
        end
      rescue ArgumentError
        nil
      end

      def paths_on(directories)
        if (literal = search_feature)
          directories.filter_map { candidate_path_of(literal, directory: it) }.uniq
        else
          []
        end
      end

      def search_feature
        literal = ruby_feature
        literal if literal && feature_on_load_path?(literal)
      end

      def require?
        kind == :require
      end

      def repeatable?
        kind == :load
      end

      def name
        @name ||= invocation.operation
      end

      def implicit?
        invocation&.on_self?
      end

      def receiver_namespace
        receiver = invocation&.resolved_receiver
        owners.declared_name_for(receiver) if constant_name_of(receiver)
      end

      def literal_of(argument)
        resolve_literal&.call(argument) || argument
      end

      def last_argument
        arguments.last
      end

      def arguments
        @arguments ||= invocation.arguments.reject(&:block_pass_type?)
      end

      private
        attr_reader :invocation, :owners, :resolve_literal

        def ruby_feature
          literal = feature
          if repeatable?
            literal
          elsif literal && !literal.end_with?(*NATIVE_EXTENSIONS)
            literal.end_with?(RUBY_EXTENSION) ? literal : "#{literal}#{RUBY_EXTENSION}"
          end
        end

        def feature
          if valid_arity?
            argument = literal_of(invocation.first_argument)
            argument.value if argument.str_type?
          end
        end

        def valid_arity?
          if require?
            invocation.arguments.one?
          elsif repeatable?
            arguments.size.between?(1, 2)
          end
        end

        def explicit_path_of(literal, from:)
          if relative?
            File.expand_path(literal, File.dirname(from))
          elsif File.absolute_path?(literal)
            literal
          end
        end

        def relative?
          name == :require_relative
        end

        def feature_on_load_path?(literal)
          !relative? && !literal.start_with?("./", "../", "~", "/")
        end

        def candidate_path_of(literal, directory:)
          path = File.expand_path(literal, directory)
          if path.start_with?("#{directory}/") && File.file?(path)
            RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(path).path
          end
        rescue ArgumentError
          nil
        end

        def kind
          @kind ||= RuboCop::Callbacksystems::ProjectIndex::RelativeLoads.kind_of(invocation, owners:)
        end
    end
end

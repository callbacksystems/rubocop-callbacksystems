# The effective instance method table, including visibility and aliases captured when they were declared.
class RuboCop::Callbacksystems::ClassStructure::InstanceMethods
  include RuboCop::Callbacksystems::Helpers

  Dispatch = Data.define(:definition, :position, :alias_site)
  AliasSite = Data.define(:statement, :position, :level)
  Capture = Data.define(:site, :prepended)

  def initialize(lookup)
    @lookup = lookup
    @method_changes = MethodChanges.new(lookup)
    @definitions_by_owner = {}.compare_by_identity
    @definitions_by_fragment = {}.compare_by_identity
    @aliases_in_progress = Set.new.compare_by_identity
  end

  def public_methods_named(names)
    names.filter_map do |name|
      if (dispatch = dispatch_named(name))
        method = PublicMethod.new(name, dispatch)
        method if method.public?(lookup)
      end
    end
  end

  def definitions
    @definitions ||= dispatches.transform_values { it&.definition }
  end

  def dispatches
    @dispatches ||= method_names_in(lookup.owners).index_with { dispatch_named(it) }
  end

  def dispatch_of(definition)
    Dispatch.new(definition, owner_position_of(definition), nil)
  end

  def possibly_defined?(selector, after: -1, &include_change)
    lookup.owners.drop(after + 1).any?(&declaration_of(selector, &include_change))
  end

  def super_after(dispatch)
    if dispatch.position
      super_dispatch(dispatch)
    end
  end

  private
    attr_reader :lookup, :method_changes, :definitions_by_owner, :definitions_by_fragment, :aliases_in_progress

    def dispatch_named(name)
      position = position_of_name(name)
      dispatch_at(name, position:) if position
    end

    def position_of_name(name, after: -1)
      declares_method = declaration_of(name)
      position = ((after + 1)...lookup.owners.size).find do |index|
        declares_method.call(lookup.owners[index])
      end
      if position
        known = lookup.dispatch_order_known_at?(position, after:, &declares_method)
        position if known
      end
    end

    def declaration_of(selector, &include_change)
      ->(owner) do
        definitions_in(owner).key?(selector) || method_changes.possible_in?(owner, name: selector, &include_change)
      end
    end

    def dispatch_at(name, position:)
      owner = lookup.owners[position]
      if (entry = definitions_in(owner)[name]) && ambiguous_mixins.fetch(name, []).exclude?(owner)
        replaced = method_changes.possible_in?(owner, name:) do |change|
          lookup.precedes?(change, later: entry.statement) != true
        end
        unless replaced
          entry.dispatch(origin_position_of(entry, installed_at: position), installed_position: position)
        end
      end
    end

    def definitions_in(owner)
      definitions_by_owner[owner] ||= method_table_of(owner, history: lookup)
    end

    def method_table_of(owner, history:, except: nil)
      ordered = history.fragment_order_known?(owner)
      history.fragments_of(owner).reject { it.equal?(except) }.each_with_object({}) do |fragment, methods|
        definitions_of_fragment(fragment).each do |name, definition|
          previous = methods[name]
          methods[name] = if methods.key?(name) && ambiguous_reopening?(previous, definition, ordered:)
            nil
          else
            definition
          end
        end
      end
    end

    def definitions_of_fragment(fragment)
      definitions_by_fragment[fragment] ||= statements_in(fragment.body).each_with_object({}) do |statement, table|
        instance_method_definitions_in(statement).each do |definition|
          name = definition.method_name
          table[name] = table.key?(name) ? nil : MethodEntry.new(definition, definition, nil, nil)
        end
        if (names = method_alias_arguments_of(statement))
          name, original = names.map { literal_method_name_of(it) }
          table[name] = alias_entry(original, at: statement, local: table) if name
        end
      end
    end

    def alias_entry(name, at:, local:)
      if name && aliases_in_progress.add?(at)
        begin
          AliasTarget.new(name, at:, lookup:, method_changes:, local:) do |owner, history, except|
            method_table_of(owner, history:, except:)
          end.entry
        ensure
          aliases_in_progress.delete(at)
        end
      end
    end

    def ambiguous_reopening?(first, second, ordered:)
      !ordered && !first&.same_source?(second)
    end

    def ambiguous_mixins
      @ambiguous_mixins ||= lookup.unordered_mixins.each_with_object({}) do |groups, ambiguous|
        owners_by_name(groups).each do |name, owners|
          ambiguous[name] = (ambiguous[name] || []) | owners
        end
      end
    end

    def owners_by_name(groups)
      names_in_multiple_groups(groups).to_h do |name|
        [ name, groups.flatten.uniq.select { definitions_in(it).key?(name) } ]
      end
    end

    def names_in_multiple_groups(groups)
      groups.flat_map { method_names_in(it) }.tally
        .filter_map { |name, count| name if count > 1 }
    end

    def method_names_in(owners)
      owners.flat_map { definitions_in(it).keys }.uniq
    end

    def origin_position_of(entry, installed_at:)
      if entry.capture
        anchors = positions_of_owner(entry.capture.site)
        if (limit = anchors.rfind { it <= installed_at })
          positions = positions_of_owner(entry.definition)
          entry.capture.prepended ? positions.rfind { it < limit } : positions.find { it > limit }
        end
      else
        installed_at
      end
    end

    def positions_of_owner(statement)
      lookup.positions_of_fragment(enclosing_class_or_module_of(statement))
    end

    def owner_position_of(method)
      positions_of_owner(method).first
    end

    def super_dispatch(dispatch)
      name = dispatch.definition.method_name
      position = position_of_name(name, after: dispatch.position)
      dispatch_at(name, position:) if position
    end

    class PublicMethod < Data.define(:name, :dispatch)
      delegate :definition, to: :dispatch

      def declaration
        dispatch.alias_site&.statement || definition
      end

      def public?(lookup)
        position = dispatch.alias_site&.position || dispatch.position
        RuboCop::Callbacksystems::ClassStructure::InstanceVisibility
          .new(definition, lookup:, position:, name:, alias_site: dispatch.alias_site).public?
      end
    end

    class MethodEntry < Data.define(:definition, :statement, :capture, :alias_level)
      def dispatch(position, installed_position:)
        site = AliasSite.new(statement, installed_position, alias_level) if alias_level
        Dispatch.new(definition, position, site)
      end

      def same_source?(other)
        other && statement.source_range.source_buffer.equal?(other.statement.source_range.source_buffer)
      end
    end

    # A plain definition can be the alias target only when every higher-priority method table is understood.
    class AliasTarget
      include RuboCop::Callbacksystems::Helpers

      def initialize(name, at:, lookup:, method_changes:, local:, &definitions)
        @name = name
        @statement = at
        @lookup = lookup
        @method_changes = method_changes
        @local = local
        @definitions = definitions
      end

      def entry
        if (target = original_entry)
          target.with(statement:, alias_level: alias_level_of(target))
        end
      end

      private
        attr_reader :name, :statement, :lookup, :method_changes, :local, :definitions

        def original_entry
          if target_position && historical_lookup.dispatch_order_known_at?(target_position) { declares_target?(it) }
            candidate
          end
        end

        def target_position
          @target_position ||= historical_lookup.owners.find_index { declares_target?(it) }
        end

        def historical_lookup
          @historical_lookup ||= lookup.at(statement)
        end

        def declares_target?(owner)
          possible_method_change?(owner) || methods_in(owner).key?(name)
        end

        def possible_method_change?(owner)
          method_changes.possible_in?(owner, name:) { lookup.precedes?(it, later: statement) != false }
        end

        def methods_in(owner)
          if owner.equal?(alias_owner)
            definitions.call(owner, historical_lookup, alias_owner).merge(local)
          else
            definitions.call(owner, historical_lookup, nil)
          end
        end

        def alias_owner
          enclosing_class_or_module_of(statement)
        end

        def candidate
          unless possible_method_change?(target_owner)
            entry = methods_in(target_owner)[name]
            target_owner.equal?(alias_owner) ? entry : captured_entry(entry)
          end
        end

        def target_owner
          historical_lookup.owners[target_position]
        end

        def captured_entry(entry)
          if entry && available_at_capture?(entry.statement)
            entry.with(capture: entry.capture || Capture.new(statement, target_position < owner_position))
          end
        end

        def available_at_capture?(installation)
          order = lookup.precedes?(installation, later: statement)
          order.nil? ? loaded_by_ancestry?(installation) : order
        end

        def loaded_by_ancestry?(installation)
          target_position > owner_position && primary_fragment?(installation)
        end

        def owner_position
          @owner_position ||= historical_lookup.owners.index(alias_owner)
        end

        def primary_fragment?(installation)
          lookup.fragments_of(target_owner).one? && enclosing_class_or_module_of(installation).equal?(target_owner)
        end

        def alias_level_of(entry)
          higher_priority_level || original_level_of(entry)
        end

        def higher_priority_level
          historical_lookup.owners.take(target_position).lazy
            .flat_map { historical_lookup.fragments_of(it).reverse }
            .filter_map { assigned_level_in(it) }.first
        end

        def assigned_level_in(fragment, start: 0)
          boundary = local_boundary_for(fragment)&.then { it.source_range.begin_pos }
          RuboCop::Callbacksystems::ClassStructure::Visibility.for(fragment.body)
            .assignment_for(name, singleton: false, span: start...boundary)&.level
        end

        def local_boundary_for(node)
          statement if node.source_range.source_buffer.equal?(statement.source_range.source_buffer)
        end

        def original_level_of(entry)
          assigned_level_after(entry.statement) || entry.alias_level ||
            RuboCop::Callbacksystems::ClassStructure::NodeVisibility
              .new(entry.definition, before: local_boundary_for(entry.statement)).effective_level
        end

        def assigned_level_after(installation)
          owner = enclosing_class_or_module_of(installation)
          fragments = historical_lookup.fragments_of(target_owner).drop_while { !it.equal?(owner) }.drop(1)
          fragments.reverse_each.lazy.filter_map { assigned_level_in(it) }.first ||
            assigned_level_in(owner, start: installation.source_range.end_pos)
        end
    end

    # A dynamic installation can hide a definition in either the current or a historical method table.
    class MethodChanges
      UNTRACKED_METHOD_CHANGES = [ :define_method ] + RuboCop::Callbacksystems::Methods::Macros::METHOD_REMOVAL +
        RuboCop::Callbacksystems::Methods::Macros::ACCESSORS

      def initialize(lookup)
        @lookup = lookup
        @changes = {}.compare_by_identity
      end

      def possible_in?(owner, name:)
        lookup.fragments_of(owner).any? do |fragment|
          changes_in(fragment).any? do |change|
            change.matches?(name) && (!block_given? || yield(change.call))
          end
        end
      end

      private
        attr_reader :lookup, :changes

        def changes_in(fragment)
          changes[fragment] ||= RuboCop::Callbacksystems::Execution::Immediate.new(fragment.body)
            .nodes_of_type(:send, :csend, :undef)
            .filter_map do |call|
              change = Change.new(call, fragment:)
              change if change.possible?
            end
        end

        class Change
          include RuboCop::Callbacksystems::Helpers

          attr_reader :call

          def initialize(call, fragment:)
            @call = call
            @fragment = fragment
            @invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.of(call)
          end

          def possible?
            if call.undef_type?
              self_preserved_between?(call, boundary: fragment)
            else
              candidate_operations.any? { invocation.could_call_on_self?(it, boundary: fragment) }
            end
          end

          def matches?(name)
            if call.undef_type?
              undefined_name?(name)
            else
              invocation.operation.nil? || possible_changed_name?(name)
            end
          end

          private
            attr_reader :fragment, :invocation

            def candidate_operations
              resolved = invocation.operation
              resolved ? UNTRACKED_METHOD_CHANGES.intersection([ resolved ]) : UNTRACKED_METHOD_CHANGES
            end

            def undefined_name?(name)
              call.children.any? do |argument|
                RuboCop::Callbacksystems::Methods::ReflectiveCall.selectors_in([ name ], argument:).any?
              end
            end

            def possible_changed_name?(name)
              if invocation.method?(*RuboCop::Callbacksystems::Methods::Macros::ACCESSORS)
                names = RuboCop::Callbacksystems::Methods::StatementDefinitions.accessor_names_of(invocation)
                names.nil? || names.include?(name)
              else
                arguments = invocation.method?(:define_method) ? invocation.arguments.take(1) : invocation.arguments
                arguments.any? { invocation.selector_can_name?([ name ], argument: it) }
              end
            end
        end
    end
end

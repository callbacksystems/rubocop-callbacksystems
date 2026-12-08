# Finds ruby2_keywords annotations that can change how a particular callable forwards its rest arguments.
class RuboCop::Callbacksystems::Methods::LegacyKeywordForwarding
  include RuboCop::Callbacksystems::Helpers
  include RuboCop::Callbacksystems::Methods::Macros

  SELECTORS = REFLECTIVE_DISPATCH + [ LEGACY_KEYWORD_FORWARDING ]

  def initialize(callable, at: nil)
    @callable = callable
    @at = at
  end

  def possible?
    source.each_node(:send, :csend).any? { relevant_marker?(it) }
  end

  private
    attr_reader :callable, :at

    def source
      @source ||= callable.each_ancestor.to_a.last || callable
    end

    def relevant_marker?(statement)
      if SELECTORS.include?(statement.method_name) && visible_to_call?(statement)
        invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(statement)
        invocation.method?(LEGACY_KEYWORD_FORWARDING) && targets_callable?(invocation, at: statement)
      end
    end

    def visible_to_call?(statement)
      if at && Installation.direct?(at)
        !Installation.direct?(statement) || declarations.precedes?(statement, later: at) != false
      else
        true
      end
    end

    def declarations
      @declarations ||= RuboCop::Callbacksystems::ClassStructure::Declarations.new(source, project_index: nil)
    end

    def targets_callable?(invocation, at:)
      if callable.any_def_type?
        Target.new(at, declarations:).of(invocation) == owner && invocation.arguments.any? { selects_method?(it, at:) }
      else
        literal_callable_of(invocation.resolved_receiver).equal?(callable)
      end
    end

    def owner
      @owner ||= Target.new(callable, declarations:).definition_owner
    end

    def selects_method?(argument, at:)
      value = RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(argument)
      name = value.any_def_type? ? value.method_name : literal_method_name_of(value)
      history.captures?(name, at:)
    end

    def history
      @history ||= History.new(callable, installations:, declarations:)
    end

    def installations
      source.each_node(:def, :defs, :alias, :send, :csend).filter_map { installation_of(it) }
    end

    def installation_of(statement)
      if statement.any_def_type?
        if Target.new(statement, declarations:).definition_owner == owner
          Installation.new(statement.method_name, statement, nil)
        end
      elsif (names = alias_of(statement))
        Installation.new(names.first, statement, names.last)
      end
    end

    def alias_of(statement)
      target = Target.new(statement, declarations:)
      arguments = if statement.alias_type?
        statement.children if target.lexical == owner
      else
        method_alias_arguments_of(statement) { target.of(it) == owner }
      end
      names = arguments&.filter_map { literal_method_name_of(it) }
      names if names&.size == 2
    end

    class Installation < Data.define(:name, :statement, :original)
      class << self
        def direct?(statement)
          statement.each_ancestor.all? { it.type?(:begin, :kwbegin, :class, :module, :sclass) }
        end
      end
    end

    class History
      def initialize(callable, installations:, declarations:)
        @callable = callable
        @by_name = installations.group_by(&:name)
        @declarations = declarations
      end

      def captures?(name, at:)
        if at.each_ancestor(:any_def).any?
          name.nil? || possible_names.include?(name)
        else
          names = name ? [ name ] : by_name.keys
          names.any? do |selected|
            installations_at(by_name.fetch(selected, []), at:).any? { captures_through?(it) }
          end
        end
      end

      private
        attr_reader :callable, :by_name, :declarations

        def possible_names
          @possible_names ||= RuboCop::Callbacksystems::ClassStructure::ReferenceOrder
            .new([ callable.method_name ], alias_links).to_a
        end

        def alias_links
          aliases = by_name.values.flatten.select(&:original).group_by(&:original)
          by_name.keys.index_with { aliases.fetch(it, []).map(&:name) }
        end

        def installations_at(entries, at:)
          visible = entries.reverse_each.select { loaded_at?(it.statement, at:) }
          visible.slice_after { Installation.direct?(it.statement) }.first || []
        end

        def loaded_at?(statement, at:)
          declarations.precedes?(statement, later: at) || at.child_nodes.any? { it.equal?(statement) }
        end

        def captures_through?(installation)
          if installation.original
            captures?(installation.original, at: installation.statement)
          else
            installation.statement.equal?(callable)
          end
        end
    end

    class Target
      include RuboCop::Callbacksystems::Helpers

      def initialize(statement, declarations:)
        @statement = statement
        @domain = RuboCop::Callbacksystems::Methods::Domain.new(statement)
        @declarations = declarations
      end

      def definition_owner
        if statement.defs_type?
          singleton_owner_of(statement.receiver, within: lexical, fallback: domain.identity.last)
        else
          lexical
        end
      end

      def lexical
        @lexical ||= domain.lexical_singleton_classes.zip(domain.lexical_identity)
          .reduce([ namespace, [] ]) do |owner, (section, fallback)|
            singleton_owner_of(section.identifier, within: owner, fallback:)
          end
      end

      def of(invocation)
        if invocation.on_self?
          lexical
        else
          receiver_owner_of(invocation.resolved_receiver, within: lexical)
        end
      end

      private
        attr_reader :statement, :domain, :declarations
        delegate :container, to: :domain, private: true

        def singleton_owner_of(receiver, within:, fallback:)
          if (owner = receiver_owner_of(receiver, within:))
            singleton_of(owner, identity: :self)
          else
            singleton_of(within, identity: fallback)
          end
        end

        def receiver_owner_of(reference, within:)
          if self_receiver?(reference)
            within
          elsif (singleton = singleton_class_invocation_of(reference))
            owner = receiver_owner_of(singleton.resolved_receiver, within:)
            singleton_of(owner, identity: :self) if owner
          else
            constant_target_of(reference)
          end
        end

        def singleton_of(owner, identity:)
          [ owner.first, [ *owner.last, identity ] ]
        end

        def constant_target_of(reference)
          if reference.const_type? && (name = declarations.resolved_name_of(reference))
            [ name, [] ]
          end
        end

        def namespace
          if container&.type?(:class, :module)
            declarations.qualified_name_of(container)
          else
            container&.object_id
          end
        end
    end
end

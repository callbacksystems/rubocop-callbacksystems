# Replays the class-body statements registered by ActiveSupport::Concern at literal mixin sites.
class RuboCop::Callbacksystems::Rails::Concern::Statements
  include RuboCop::Callbacksystems::Helpers

  Entry = Data.define(:statement, :site)

  class << self
    def mixins_for(owner, declarations:)
      declarations.included_modules_of(owner) | new([ owner ], declarations:).included_mixins
    end
  end

  def initialize(owners, declarations:)
    @owners = owners
    @declarations = declarations
    @applied = {}
  end

  def to_a
    @to_a ||= entries.map(&:statement)
  end

  def entries
    @entries ||= owners.flat_map { statements_in(it.body).flat_map { expand(it) } }
  end

  def included_mixins
    entries
    applied.values
  end

  def site_of(statement)
    parents = Set.new.compare_by_identity
    parents.merge([ statement, *statement.each_ancestor ])
    entries.find { parents.include?(it.statement) }&.site
  end

  private
    attr_reader :owners, :declarations, :applied

    def expand(statement)
      if (invocation = instance_mixin_invocation_of(statement))
        Inclusion.new(invocation, declarations:, applied:, site: statement).entries
      else
        [ Entry.new(statement, Site.new(statement, [])) ]
      end
    end

    # Each reachable site can run its hook, even when the exact order depends on a guard.
    class Applications
      include RuboCop::Callbacksystems::Helpers

      Replay = Data.define(:statements, :mixins)

      def initialize(owners, declarations:)
        @owners = owners
        @declarations = declarations
      end

      def hook_statements
        replays.flat_map(&:statements)
      end

      def included_mixins
        replays.flat_map(&:mixins)
      end

      private
        attr_reader :owners, :declarations

        def replays
          @replays ||= owners.flat_map { replays_in(it) }
        end

        def replays_in(owner)
          mixin_calls_in(owner.body, boundary: owner).map { |call, invocation| replay_at(call, invocation:) }
        end

        def mixin_calls_in(body, boundary:)
          execution = RuboCop::Callbacksystems::Execution::Immediate.new(body, follow_conditions: true)
          execution.sends.filter_map do |call|
            if self_preserved_between?(call, boundary:) && (invocation = instance_mixin_invocation_of(call))
              [ call, invocation ]
            end
          end
        end

        def replay_at(call, invocation:)
          applied = {}
          inclusion = Inclusion.new(invocation, declarations:, applied:, site: call) do |statement|
            mixin_calls_in(statement, boundary: statement.parent).map(&:last)
          end
          Replay.new(inclusion.entries.map(&:statement), applied.values)
        end
    end

    class Inclusion
      include RuboCop::Callbacksystems::Helpers

      def initialize(invocation, declarations:, applied:, site:, attached: [], &nested_mixins)
        @invocation = invocation
        @declarations = declarations
        @applied = applied
        @site = site
        @attached = attached
        @nested_mixins = nested_mixins
      end

      def entries
        declarations.mixins_of(invocation).reverse_each.flat_map { entries_for(it) }
      end

      private
        attr_reader :invocation, :declarations, :applied, :site, :attached, :nested_mixins

        def entries_for(mixin)
          key = application_key(mixin)
          if applied.key?(key)
            []
          else
            applied[key] = mixin
            concern = Concern.new(declarations.fragments_of(mixin), mixin_method: invocation.operation, declarations:)
            dependencies = concern.dependencies.flat_map { entries_for(it) }
            attached.unshift(mixin)
            dependencies + concern.hook_statements.flat_map { hook_entries_for(it) }
          end
        end

        def application_key(mixin)
          name = declarations.qualified_name_of(mixin)
          nested_mixins ? [ name, invocation.operation ] : name
        end

        def hook_entries_for(hook_statement)
          if nested_mixins
            [ hook_entry_for(hook_statement), *nested_mixins.call(hook_statement).flat_map { nested_entries(it) } ]
          elsif (hook_invocation = instance_mixin_invocation_of(hook_statement))
            nested_entries(hook_invocation)
          else
            [ hook_entry_for(hook_statement) ]
          end
        end

        def hook_entry_for(statement)
          Entry.new(statement, Site.new(site, attached.dup))
        end

        def nested_entries(hook_invocation)
          self.class.new(hook_invocation, declarations:, applied:, site:, attached:, &nested_mixins).entries
        end
    end

    class Concern
      include RuboCop::Callbacksystems::Helpers

      def initialize(fragments, mixin_method:, declarations:)
        @fragments = fragments
        @mixin_method = mixin_method
        @declarations = declarations
      end

      def dependencies
        body_statements.each_with_object([]) do |statement, list|
          if (invocation = instance_mixin_invocation_of(statement))
            mixins = declarations.mixins_of(invocation)
            invocation.method?(:prepend) ? list.unshift(*mixins) : list.concat(mixins.reverse)
          end
        end
      end

      def hook_statements
        hook_blocks.flat_map { statements_in(it.body) }
      end

      private
        attr_reader :fragments, :mixin_method, :declarations

        def body_statements
          @body_statements ||= if fragments.any? { concern_module?(it) }
            fragments.flat_map { statements_in(it.body) }
          else
            []
          end
        end

        def hook_blocks
          name = mixin_method == :prepend ? :prepended : :included
          body_statements.select { concern_instance_hook?(it) && it.method?(name) }
        end
    end
end

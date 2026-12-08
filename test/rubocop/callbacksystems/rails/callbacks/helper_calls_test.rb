require "test_helper"

class RuboCop::Callbacksystems::Rails::Callbacks::HelperCallsTest < HelpersTestCase
  test "entries_from keeps the consumer and the guard for an inherited registration helper" do
    root = processed_source(<<~RUBY).ast
      class ParentController
        def self.configure
          before_action :audit
        end
      end

      class ArticlesController < ParentController
        configure if enabled?
      end
    RUBY
    owner = root.children.last
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    statements = RuboCop::Callbacksystems::Rails::Concern::Statements.new([ owner ], declarations:)
    replay = RuboCop::Callbacksystems::Rails::Callbacks::HelperCalls.new \
      declarations, terminal_methods: [ :before_action ]
    guarded, site = replay.entries_from(statements.entries.first).last

    assert guarded.conditional
    assert_equal :before_action, guarded.declaration.invocation.operation
    assert_same owner, site.owner
  end

  test "entries_from applies separate positional and keyword inputs before replaying a registration helper" do
    names = callback_names(<<~RUBY)
      class ArticlesController
        def self.configure(filter, disabled: false)
          return if disabled
          install(filter)
        end

        def self.install(filter)
          before_action filter
        end

        configure :audit, disabled: true
        configure :track
        configure
      end
    RUBY

    assert_equal [ :track ], names
  end

  test "entries_from stops nested guarded declarations at a return" do
    names = callback_names(<<~RUBY)
      class ArticlesController
        def self.configure(disabled)
          if disabled
            before_action :notify
            return
            before_action :unreachable
          end

          before_action :track
        end

        configure(true)
        configure(false)
      end
    RUBY

    assert_equal %i[ notify track ], names
  end

  test "entries_from leaves both branches unreachable when evaluating their condition returns" do
    names = callback_names(<<~RUBY)
      class ArticlesController
        def self.configure(disabled)
          if (return if disabled)
            before_action :unreachable_in_branch
          else
            before_action :unreachable_in_alternative
          end

          before_action :unreachable_after_branch
        end

        configure(true)
      end
    RUBY

    assert_empty names
  end

  test "entries_from evaluates defaults before the helper body and only when omitted" do
    names = callback_names(<<~RUBY)
      class ArticlesController
        def self.configure(enabled = (before_action :audit), filter: (before_action :track))
          before_action :publish
        end

        configure false, filter: false
        configure
      end
    RUBY

    assert_equal %i[ publish audit track publish ], names
  end

  test "entries_from makes a possible default and any body it may prevent conditional" do
    source = <<~RUBY
      class ArticlesController
        def self.configure(filter = (before_action(:audit); yield))
          before_action :track
        end

        configure(*names_from_registry) { break }
        configure(:track)
        configure { break }
      end
    RUBY
    registrations = callback_registrations(source).map do |guarded|
      [ guarded.declaration.invocation.first_argument.value, guarded.conditional ]
    end

    assert_equal [ [ :audit, true ], [ :track, true ], [ :track, false ], [ :audit, false ] ], registrations
  end

  test "entries_from stops at a break in the block a helper invokes and continues after next" do
    names = callback_names(<<~RUBY)
      class ArticlesController
        def self.configure
          yield :audit if block_given?
          before_action :track
        end

        configure do |filter|
          before_action filter
          break
        end
        configure { next }
        configure
      end
    RUBY

    assert_equal %i[ audit track track ], names
  end

  test "entries_from replays a block passed through a helper parameter or called by a helper" do
    names = callback_names(<<~RUBY)
      class ArticlesController
        def self.configure(&block)
          install(&block)
          block.call(:publish)
        end

        def self.install
          yield :audit
          before_action :track
        end

        def self.forward(&)
          install(&)
        end

        configure(&->(filter) { before_action filter })
        forward { |filter| before_action filter }
        install
      end
    RUBY

    assert_equal %i[ audit track publish audit track ], names
  end

  test "entries_from sends a forwarded block break to the call receiving the original block" do
    source = <<~RUBY
      class ArticlesController
        def self.configure(&handler)
          install(&handler)
          before_action :unreachable_in_configure
        end

        def self.install
          before_action :track
          yield
          before_action :unreachable_in_install
        end

        configure do
          before_action :audit
          break
        end
        before_action :publish
      end
    RUBY

    assert_equal %i[ track audit publish ], callback_names(source)
    assert_equal %i[ track audit publish ], callback_names(source.gsub("&handler", "&"))
    assert_equal %i[ track audit publish ], callback_names(source.gsub("&handler", "..."))
  end

  test "entries_from propagates a block return to its defining method" do
    source = <<~RUBY
      class ArticlesController
        def self.configure
          install { return }
          before_action :from_helper
        end

        def self.install(&handler)
          forward(&handler)
          before_action :from_install
        end

        def self.forward
          yield
          before_action :from_forward
        end

        configure
        before_action :from_class
      end
    RUBY

    assert_equal [ :from_class ], callback_names(source)
    assert_equal %i[ from_forward from_install from_helper from_class ],
      callback_names(source.sub("install { return }", "install(&-> { return })"))
  end

  test "entries_from keeps later registrations after a local or uncertain forwarded break" do
    source = <<~RUBY
      class ArticlesController
        def self.local
          install { break }
          before_action :local
        end

        def self.configure(&handler)
          install(&handler)
          before_action :from_helper
        end

        def self.install
          yield
        end

        local
        configure { break if enabled? }
        before_action :from_class
      end
    RUBY
    registrations = callback_registrations(source).map do |guarded|
      [ guarded.declaration.invocation.first_argument.value, guarded.conditional ]
    end

    assert_equal [ [ :local, false ], [ :from_helper, true ], [ :from_class, false ] ], registrations
  end

  test "entries_from leaves a break inside with_options local to that block" do
    names = callback_names(<<~RUBY)
      class ArticlesController
        def self.configure
          yield
          before_action :from_helper
        end

        configure do
          with_options(only: :show) do
            break
            before_action :unreachable
          end

          before_action :from_block
        end
      end
    RUBY

    assert_equal %i[ from_block from_helper ], names
  end

  test "entries_from treats an opaque block as possible and an explicit nil block as absent" do
    names = callback_names(<<~RUBY)
      class ArticlesController
        def self.configure_from_registry
          configure(&callback_from_registry)
        end

        def self.configure(&callback)
          call if format_available?
          yield if block_given?
          before_action :audit
        end

        def self.call = nil

        configure(&callback_from_registry)
        configure(&nil)
        configure_from_registry
      end
    RUBY

    assert_equal %i[ audit audit audit ], names
  end

  private
    def callback_names(source)
      callback_registrations(source).map { it.declaration.invocation.first_argument.value }
    end

    def callback_registrations(source)
      replayed_entries(processed_source(source).ast).map(&:first).select do |guarded|
        guarded.declaration.invocation&.method?(:before_action)
      end
    end

    def replayed_entries(owner)
      declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(owner, project_index: nil)
      statements = RuboCop::Callbacksystems::Rails::Concern::Statements.new([ owner ], declarations:)
      replay = RuboCop::Callbacksystems::Rails::Callbacks::HelperCalls.new \
        declarations, terminal_methods: [ :before_action ]
      statements.entries.flat_map { replay.entries_from(it) }
    end
end

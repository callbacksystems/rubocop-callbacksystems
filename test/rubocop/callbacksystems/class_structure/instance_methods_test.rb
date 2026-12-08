require "test_helper"

class RuboCop::Callbacksystems::ClassStructure::InstanceMethodsTest < HelpersTestCase
  test "public_methods_named returns visible methods in the requested order" do
    lookup = methods_for(<<~RUBY)
      class Report
        def title = :title
        def summary = :summary
        private def internal = :internal
      end
    RUBY

    assert_equal %i[ summary title ], lookup.public_methods_named(%i[ summary internal missing title ]).map(&:name)
  end

  test "definitions includes aliases that capture private methods" do
    lookup = methods_for(<<~RUBY)
      class Report
        private def render = :report
        alias deliver render
      end
    RUBY

    assert_equal :report, lookup.definitions.fetch(:deliver).body.value
    assert_empty lookup.public_methods_named([ :deliver ])
  end

  test "dispatches chooses the instance definition with higher precedence" do
    lookup = methods_for(<<~RUBY)
      module Labels
        def title = :preferred
      end

      class Report
        prepend Labels
        def title = :fallback
      end
    RUBY

    assert_equal :preferred, lookup.dispatches.fetch(:title).definition.body.value
  end

  test "dispatch_of preserves the position of a definition provided by the caller" do
    lookup = methods_for("class Report; def title = :visible; end")
    method = lookup.definitions.fetch(:title)

    assert_equal lookup.dispatches.fetch(:title), lookup.dispatch_of(method)
  end

  test "possibly_defined? sees dynamic installations at the requested lookup positions" do
    lookup = methods_for(<<~RUBY)
      class Parent
        define_method(:record) { :parent }
      end

      class Report < Parent
        def record = super
      end
    RUBY
    dispatch = lookup.dispatches.fetch(:record)

    assert lookup.possibly_defined?(:record, after: dispatch.position)
    assert_not lookup.possibly_defined?(:record, after: dispatch.position + 1)
  end

  test "possibly_defined? can exclude known dynamic installations without losing ordinary definitions" do
    lookup = methods_for(<<~RUBY)
      class Report
        attr_reader :title, :status
        define_method(:status) { :known }
        def category = :general
      end
    RUBY
    unknown_change = ->(statement) { !statement.method?(:attr_reader) }

    assert lookup.possibly_defined?(:title)
    assert_not lookup.possibly_defined?(:title, &unknown_change)
    assert lookup.possibly_defined?(:status, &unknown_change)
    assert lookup.possibly_defined?(:category, &unknown_change)
  end

  test "super_after follows the next method with the same name" do
    lookup = methods_for(<<~RUBY)
      class Parent
        def deliver = :parent
      end

      class Report < Parent
        def deliver = super
      end
    RUBY

    assert_equal :parent, lookup.super_after(lookup.dispatches.fetch(:deliver)).definition.body.value
  end

  private
    def methods_for(code)
      root = processed_source(code).ast
      declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
      lookup = RuboCop::Callbacksystems::ClassStructure::InstanceLookup.new \
        declarations.hierarchy_of(declarations.local_definitions.last), declarations: declarations
      RuboCop::Callbacksystems::ClassStructure::InstanceMethods.new(lookup)
    end
end

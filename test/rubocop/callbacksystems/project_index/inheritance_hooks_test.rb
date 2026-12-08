require "test_helper"

class RuboCop::Callbacksystems::ProjectIndex::InheritanceHooksTest < ActiveSupport::TestCase
  include TemporaryProject

  test "observes_definition_of? handles explicit implicit and dynamic parents" do
    source = <<~RUBY
      class Base
        def self.inherited(subclass)
          record(subclass)
        end
      end
      class Child < Base; end
      class Configured < registry.base_class; end
      module Helper; end
    RUBY
    hooks = hooks_for(source)
    _, child, configured, helper = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f).ast.children

    assert hooks.observes_definition_of?(child)
    assert hooks.observes_definition_of?(configured)
    assert_not hooks.observes_definition_of?(helper)
  end

  test "observable? scopes a direct hook to the superclass and its descendants" do
    hooks = hooks_for(<<~RUBY)
      class Base
        def self.inherited(subclass)
          record(subclass.name)
        end
      end
      class Existing < Base; end
      class Other; end
    RUBY

    assert hooks.observable?("Base")
    assert hooks.observable?("Existing")
    assert hooks.observable?("Existing")
    assert_not hooks.observable?("Other")
    assert_not hooks.observable?
  end

  test "observable? checks dynamically installed hooks and defaults to Object for an unindexed superclass" do
    hooks = hooks_for(<<~RUBY)
      Object.class_eval do
        def self.inherited(subclass)
          record(subclass.name)
        end
      end
    RUBY

    assert hooks.observable?
    assert hooks.observable?("UnindexedSuperclass")
  end

  test "observable? reads inherited hooks on extended modules and bounds reflective extensions to their receivers" do
    hooks = hooks_for(<<~RUBY)
      module Tracking
        def inherited(subclass)
          record(subclass.name)
        end
      end

      class Direct
        extend Tracking
      end

      class Reflected; end
      Reflected.method(:extend).call(Tracking)
      class Unrelated; end
    RUBY

    assert hooks.observable?("Direct")
    assert hooks.observable?("Reflected")
    assert_not hooks.observable?("Unrelated")
  end

  private
    def hooks_for(source)
      path = create_file("lib/hooks.rb", source)
      flunk("Expected Rubydex to be available") unless RuboCop::ProjectIndexLoader.available?
      index = RuboCop::ProjectIndexLoader.build_index([ path ])
      RuboCop::Callbacksystems::ProjectIndex::InheritanceHooks.for(index)
    end
end

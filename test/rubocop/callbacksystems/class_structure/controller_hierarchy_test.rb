require "test_helper"

class RuboCop::Callbacksystems::ClassStructure::ControllerHierarchyTest < HelpersTestCase
  test "includes_mixin? follows instance includes and prepends through module dependencies" do
    root = processed_source(<<~RUBY).ast
      module Shared; end
      module Extension; end
      module Conditional; end
      module Wrapper
        include Shared
      end
      class Orders < ApplicationController
        self.prepend Wrapper
        include Shared
        extend Extension
        include Conditional if false
      end
    RUBY
    declarations = declarations_for(root)
    controller_hierarchy = RuboCop::Callbacksystems::ClassStructure::ControllerHierarchy.new(declarations)

    assert_equal %i[ Shared Wrapper ],
      declarations.local_definitions.select { controller_hierarchy.includes_mixin?(it) }
        .map { it.identifier.short_name }
    assert_not controller_hierarchy.includes_mixin?(nil)
  end

  test "application_controller? requires the conventional class name and Rails ancestry" do
    root = processed_source(<<~RUBY).ast
      class ApplicationController; end
      class Admin::ApplicationController < ActionController::API; end
      class OrdersController < ActionController::Base; end
      module Authentication; end
    RUBY
    declarations = declarations_for(root)
    hierarchy = RuboCop::Callbacksystems::ClassStructure::ControllerHierarchy.new(declarations)
    plain, application_controller, orders, mixin = declarations.local_definitions

    assert hierarchy.application_controller?(application_controller)
    assert_not hierarchy.application_controller?(plain)
    assert_not hierarchy.application_controller?(orders)
    assert_not hierarchy.application_controller?(mixin)
  end

  test "includes_class? follows lexical inheritance and disregards the controller suffix" do
    root = processed_source(<<~RUBY).ast
      class Base < ::ActionController::API; end
      class Health < ActionController::Metal; end

      module Admin
        class Base; end
        class OrdersController < Base; end
        class Readings < ::Base; end
        class ReportsController < MissingController; end
        class Edits < ApplicationController; end
      end
      module Workflow
        module ActionController
          class API; end
        end
        class Custom < ActionController::API; end
        class ApplicationController; end
        class Drafts < ApplicationController; end
      end
    RUBY
    declarations = declarations_for(root)
    controller_hierarchy = RuboCop::Callbacksystems::ClassStructure::ControllerHierarchy.new(declarations)

    assert_equal %i[ Base Health Readings Edits ],
      declarations.local_definitions.select { controller_hierarchy.includes_class?(it) }
        .map { it.identifier.short_name }
    assert_not controller_hierarchy.includes_class?(nil)
  end

  test "public_get_actions_from respects named visibility changes along the controller hierarchy" do
    root = processed_source(<<~RUBY).ast
      class Parent < ApplicationController
        def show = head(:ok)
        def index = head(:ok)
        def create = head(:ok)
        protected def edit = head(:ok)
      end

      class Child < Parent
        private :show
        public :edit
      end

      class Grandchild < Child; end
    RUBY
    declarations = declarations_for(root)
    hierarchy = RuboCop::Callbacksystems::ClassStructure::ControllerHierarchy.new(declarations)
    parent, child, grandchild = declarations.local_definitions

    assert_equal %i[ index show ], hierarchy.public_get_actions_from(parent).map(&:name)
    assert_equal %i[ index edit ], hierarchy.public_get_actions_from(child).map(&:name)
    assert_equal hierarchy.public_get_actions_from(child).map(&:definition),
      hierarchy.public_get_actions_from(grandchild).map(&:definition)
  end

  test "instance_methods_from resolves overrides and masks definitions with ambiguous replacements" do
    root = processed_source(<<~RUBY).ast
      class Parent < ApplicationController
        def show = head(:ok)
        def index = head(:ok)
        def edit = head(:ok)
      end

      class Child < Parent
        private def show = head(:gone)
        def index = head(:gone)
        def index = head(:ok)
      end
    RUBY
    declarations = declarations_for(root)
    hierarchy = RuboCop::Callbacksystems::ClassStructure::ControllerHierarchy.new(declarations)
    parent, child = declarations.local_definitions
    methods = hierarchy.instance_methods_from(child).definitions

    assert_same child, methods.fetch(:show).each_ancestor(:class).first
    assert_same parent, methods.fetch(:edit).each_ancestor(:class).first
    assert_nil methods[:index]
  end

  test "instance_methods_from snapshots both local and inherited alias targets" do
    root = processed_source(<<~RUBY).ast
      class Parent < ApplicationController
        def refresh = write
        def discard = write
        def external = response
      end

      class Child < Parent
        def snapshot = head(:ok)
        alias stable snapshot
        public_send(:alias_method, :refresh, :stable)
        alias_method :discard, :external
        def snapshot = head(:gone)
      end
    RUBY
    declarations = declarations_for(root)
    hierarchy = RuboCop::Callbacksystems::ClassStructure::ControllerHierarchy.new(declarations)
    methods = hierarchy.instance_methods_from(declarations.local_definitions.last).definitions

    assert_equal "head(:ok)", methods.fetch(:refresh).body.source
    assert_equal "response", methods.fetch(:discard).body.source
  end

  test "instance_methods_from cannot follow super from a module outside the lookup" do
    root = processed_source(<<~RUBY).ast
      module Detached
        def show = super
      end
      class ArticlesController < ApplicationController
        def show = head(:ok)
      end
    RUBY
    declarations = declarations_for(root)
    hierarchy = RuboCop::Callbacksystems::ClassStructure::ControllerHierarchy.new(declarations)
    detached, controller = declarations.local_definitions
    methods = hierarchy.instance_methods_from(controller)

    assert_nil methods.super_after(methods.dispatch_of(detached.body))
  end

  test "callback_sites_using retrieves the same registrations through a controller and its mixin" do
    root = processed_source(<<~RUBY).ast
      module Tracking
        extend ActiveSupport::Concern
        included { before_action { Audit.record } }
      end

      class ArticlesController < ApplicationController
        include Tracking
      end

      class Article; end
    RUBY
    declarations = declarations_for(root)
    hierarchy = RuboCop::Callbacksystems::ClassStructure::ControllerHierarchy.new(declarations)
    mixin, controller, unrelated = declarations.local_definitions

    assert_equal [ :before_action ], hierarchy.callback_sites_using(mixin).map { it.declaration.invocation.operation }
    assert_equal hierarchy.callback_sites_using(controller), hierarchy.callback_sites_using(mixin)
    assert_empty hierarchy.callback_sites_using(unrelated)
    assert_empty hierarchy.callback_sites_using(nil)
  end

  test "callback_plan_from applies included declarations at the mixin site" do
    root = processed_source(<<~RUBY).ast
      module SkipTracking
        extend ActiveSupport::Concern
        included do
          skip_before_action :record_view
        end
      end
      class BaseController < ApplicationController
        before_action :record_view
      end
      class ArticlesController < BaseController
        include SkipTracking
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    hierarchy = RuboCop::Callbacksystems::ClassStructure::ControllerHierarchy.new(declarations)

    assert_equal %i[ before_action skip_before_action ],
      hierarchy.callback_plan_from(declarations.local_definitions.last).ordered.map { it.statement.method_name }
  end

  test "class_chain_from stops at a cyclic or nonclass reference" do
    root = processed_source(<<~RUBY).ast
      class First < Second; end
      class Second < First; end
      module Mixin; end
      class Third < Mixin; end
    RUBY
    declarations = declarations_for(root)
    controller_hierarchy = RuboCop::Callbacksystems::ClassStructure::ControllerHierarchy.new(declarations)
    first, second, _mixin, third = declarations.local_definitions

    assert_equal [ first, second ], controller_hierarchy.class_chain_from(first)
    assert_equal [ third ], controller_hierarchy.class_chain_from(third)
    assert_empty controller_hierarchy.class_chain_from(nil)
  end

  test "owns_method? recognizes a controller method defined in another fragment of the same class" do
    root = processed_source(<<~RUBY).ast
      class Parent < ApplicationController; end
      class Parent
        def show = head(:ok)
      end
      class Child < Parent; end
      module Actions
        def index = head(:ok)
      end
    RUBY
    declarations = declarations_for(root)
    hierarchy = RuboCop::Callbacksystems::ClassStructure::ControllerHierarchy.new(declarations)
    parent, _, child = declarations.local_definitions
    show, index = root.each_node(:def).to_a

    assert hierarchy.owns_method?(show, in_controller: parent)
    assert_not hierarchy.owns_method?(show, in_controller: child)
    assert_not hierarchy.owns_method?(index, in_controller: parent)
  end

  private
    def declarations_for(root)
      RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    end
end

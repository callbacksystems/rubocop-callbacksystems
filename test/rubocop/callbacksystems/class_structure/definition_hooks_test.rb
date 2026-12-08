require "test_helper"

class RuboCop::Callbacksystems::ClassStructure::DefinitionHooksTest < HelpersTestCase
  include TemporaryProject

  test "observable_for? keeps definitions in place when project evidence is unavailable" do
    root = processed_source("class Ledger; end").ast
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    hooks = RuboCop::Callbacksystems::ClassStructure::DefinitionHooks.new \
      declarations, project_index: nil, root:, project_unresolved: true

    assert hooks.observable_for?(root)
  end

  test "observable_for? finds hooks through local inheritance and skips unrelated owners" do
    root = processed_source(<<~RUBY).ast
      class Base
        def self.method_added(name)
          track name
        end
      end

      class Observed < Base
        class << self
          def test
          end
        end
      end

      module Independent
      end
    RUBY
    _, observed, independent = root.children
    hooks = hooks_for(root)

    assert hooks.observable_for?(observed)
    assert hooks.observable_for?(observed.body)
    assert_not hooks.observable_for?(independent)
  end

  test "observable_for? finds hooks installed by singleton mixins without a project index" do
    root = processed_source(<<~RUBY).ast
      module Extension
        def method_added(name)
          observe name
        end
      end

      class Extended
        extend Extension
      end

      class Prepended
        class << self
          prepend Extension
        end
      end

      class ExplicitSingleton
        singleton_class.prepend Extension
      end

      class Included
        include Extension
      end
    RUBY
    _, extended, prepended, explicit_singleton, included = root.children
    hooks = hooks_for(root)

    assert hooks.observable_for?(extended)
    assert hooks.observable_for?(prepended)
    assert hooks.observable_for?(explicit_singleton)
    assert_not hooks.observable_for?(included)
  end

  test "observable_for? recognizes conditional singleton extensions without a project index" do
    root = processed_source(<<~RUBY).ast
      module Tracking
        def method_added(name)
          track name
        end
      end

      class Observed
        public_send(:extend, Tracking) if enabled?
      end

      class Independent
        extend Tracking if false
        Other.extend(Tracking)
        Other.instance_eval { extend Tracking }
      end
    RUBY
    _, observed, independent = root.children
    hooks = hooks_for(root)

    assert hooks.observable_for?(observed)
    assert_not hooks.observable_for?(independent)
  end

  test "observable_for? reads singleton definitions installed by replayed concern hooks" do
    root = processed_source(<<~RUBY).ast
      module Tracking
        extend ActiveSupport::Concern

        prepended do
          if enabled?
            singleton_class.define_method(:singleton_method_added) { |name| track name }
          end
        end

        included do
          def method_added(name) = track(name)
          Other.define_singleton_method(:method_added) { |name| track name }
          Other.instance_eval { def self.method_added(name) = track(name) }
        end
      end

      module FactoryTracking
        extend ActiveSupport::Concern

        included do
          class << self
            def method_added(name) = track(name)
          end
        end
      end

      class Observed
        prepend Tracking
      end

      class AlsoObserved
        include FactoryTracking
      end

      class Independent
        include Tracking
      end
    RUBY
    _, _, observed, also_observed, independent = root.children
    hooks = hooks_for(root)

    assert hooks.observable_for?(observed)
    assert hooks.observable_for?(also_observed)
    assert_not hooks.observable_for?(independent)
  end

  test "observable_for? finds a hook added to Class in a different source file" do
    source = create_file "lib/owner.rb", "class Example; end"
    initializer = create_file "lib/hooks.rb", <<~RUBY
      class Class
        def method_added(name)
          register name
        end
      end
    RUBY
    flunk "Rubydex is required" unless RuboCop::ProjectIndexLoader.available?

    index = RuboCop::ProjectIndexLoader.build_index([ source, initializer ])
    root = RuboCop::ProcessedSource.new(File.read(source), RUBY_VERSION.to_f, source).ast
    singleton = processed_source("class << self; end").ast

    assert hooks_for(root, project_index: index).observable_for?(root)
    assert hooks_for(singleton, project_index: index).observable_for?(singleton)
  end

  test "observable_for? detects local reflective installations without a project index" do
    root = processed_source(<<~RUBY).ast
      class Observed
        self.singleton_class.send(:alias_method, :method_added, :record)
      end
      class Singleton
        define_singleton_method(:singleton_method_added) { |name| record(name) }
      end
      class Independent
        define_method(:method_added) { |name| record(name) }
        singleton_class.define_method(:normal_method) {}
      end
    RUBY
    observed, singleton, independent = root.children
    hooks = hooks_for(root)

    assert hooks.observable_for?(observed)
    assert hooks.observable_for?(singleton)
    assert_not hooks.observable_for?(independent)
  end

  test "observable_for? finds a hook aliased in a singleton class opened outside its named class" do
    root = processed_source(<<~RUBY).ast
      class Observed
        def self.record(name) = track(name)
      end
      class Independent
      end

      class << Observed
        alias singleton_method_added record
      end
    RUBY
    observed, independent, = root.children
    hooks = hooks_for(root)

    assert hooks.observable_for?(observed)
    assert_not hooks.observable_for?(independent)
  end

  test "observable_for? scopes indexed method installation to the affected class" do
    owners = create_file "lib/owners.rb", "class Observed; end; class Independent; end"
    extension = create_file "lib/extension.rb", "Observed.singleton_class.define_method(:method_added) {}"
    flunk "Rubydex is required" unless RuboCop::ProjectIndexLoader.available?

    index = RuboCop::ProjectIndexLoader.build_index([ owners, extension ])
    root = RuboCop::ProcessedSource.new(File.read(owners), RUBY_VERSION.to_f, owners).ast
    observed, independent = root.children
    hooks = hooks_for(root, project_index: index)

    assert hooks.observable_for?(observed)
    assert_not hooks.observable_for?(independent)
  end

  test "observable_for? uses an indexed singleton hook whose source file cannot be read" do
    source = create_file "lib/owner.rb", "class Observed < Base; end"
    index = RuboCop::ProjectIndexLoader.build_index([ source ])
    index.index_source "file://#{project.path_of("lib/generated.rb")}", <<~RUBY, "ruby"
      class Base
        def self.singleton_method_added(name) = track(name)
      end
    RUBY
    index.resolve
    root = RuboCop::ProcessedSource.new(File.read(source), RUBY_VERSION.to_f, source).ast
    singleton = processed_source("class << self; end").ast

    assert hooks_for(root, project_index: index).observable_for?(root)
    assert_not hooks_for(singleton, project_index: index).observable_for?(singleton)
  end

  test "class_methods_observable? trusts the installed Rails macro and finds extensions that replace it" do
    owners = create_file "lib/owners.rb", <<~RUBY
      module Override
        def class_methods(&block) = super
      end
      module DefaultConcern
        extend ActiveSupport::Concern
      end
      module CustomConcern
        extend ActiveSupport::Concern
        extend Override
      end
    RUBY
    framework = File.join(Gem.loaded_specs.fetch("activesupport").full_gem_path, "lib/active_support/concern.rb")
    flunk "Rubydex is required" unless RuboCop::ProjectIndexLoader.available?

    index = RuboCop::ProjectIndexLoader.build_index([ owners, framework ])
    root = RuboCop::ProcessedSource.new(File.read(owners), RUBY_VERSION.to_f, owners).ast
    _, standard, custom = root.children
    hooks = hooks_for(root, project_index: index)

    assert_not hooks.class_methods_observable?(standard)
    assert hooks.class_methods_observable?(custom)
  end

  test "class_methods_observable? checks reopened class methods modules and opaque constant assignments" do
    root = processed_source(<<~RUBY).ast
      module Catalog
        module ClassMethods
          def title = "Catalog"
        end
      end
      module Catalog
        module ClassMethods
          def self.method_added(name) = track(name)
        end
      end
      module Catalog; end
      module Plain
        module ClassMethods
          def title = "Plain"
        end
      end
      module Dynamic
        ClassMethods = build_module
      end
    RUBY
    _, _, catalog, plain, dynamic = root.children
    hooks = hooks_for(root)

    assert hooks.class_methods_observable?(catalog)
    assert_not hooks.class_methods_observable?(plain)
    assert hooks.class_methods_observable?(dynamic)
  end

  test "class_methods_observable? recognizes customized constant operations called by the concern" do
    root = processed_source(<<~RUBY).ast
      module ChecksConstants
        def self.const_defined?(name, inherit) = super
      end
      module ReadsConstants
        def self.const_get(name) = super
      end
      module InstallsConstants
        def self.const_set(name, value) = super
      end
      module Independent
      end
    RUBY
    checking, reading, installing, independent = root.children
    hooks = hooks_for(root)

    assert hooks.class_methods_observable?(checking)
    assert hooks.class_methods_observable?(reading)
    assert hooks.class_methods_observable?(installing)
    assert_not hooks.class_methods_observable?(independent)
  end

  test "class_methods_observable? finds modifications to Module constant operations" do
    root = processed_source(<<~RUBY).ast
      class Module
        def const_get(name) = super
      end
      module Catalog
        extend ActiveSupport::Concern
      end
    RUBY

    assert hooks_for(root).class_methods_observable?(root.children.last)
  end

  test "class_methods_observable? checks the evaluator on the concern's class methods module" do
    root = processed_source(<<~RUBY).ast
      module Catalog
        module ClassMethods
          def self.module_eval(&block)
            register(Catalog.instance_methods(false))
            super
          end
        end
      end
      module Plain
        module ClassMethods
          def title = "Plain"
        end
      end
    RUBY
    catalog, plain = root.children
    hooks = hooks_for(root)

    assert hooks.class_methods_observable?(catalog)
    assert_not hooks.class_methods_observable?(plain)
  end

  test "class_methods_observable? finds a customized core module factory" do
    root = processed_source(<<~RUBY).ast
      class << Module
        def new(...) = super
      end
      module Catalog
        extend ActiveSupport::Concern
      end
    RUBY

    assert hooks_for(root).class_methods_observable?(root.children.last)
  end

  test "visibility_modifier_observable? finds local Module overrides without suppressing other modifiers" do
    root = processed_source("class Module; alias private observe; end").ast
    hooks = hooks_for(root)

    assert hooks.visibility_modifier_observable?(:private, owner: root)
    assert_not hooks.visibility_modifier_observable?(:protected, owner: root)
  end

  test "visibility_modifier_observable? finds Class overrides declared in another file" do
    source = create_file "lib/order.rb", "class Order; end"
    extension = create_file "lib/visibility.rb", "class Class; def private(*names) = super; end"
    index = RuboCop::ProjectIndexLoader.build_index([ source, extension ])
    root = RuboCop::ProcessedSource.new(File.read(source), RUBY_VERSION.to_f, source).ast
    hooks = hooks_for(root, project_index: index)

    assert hooks.visibility_modifier_observable?(:private, owner: root)
    assert_not hooks.visibility_modifier_observable?(:protected, owner: root)
  end

  private
    def hooks_for(root, project_index: nil)
      declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index:)
      RuboCop::Callbacksystems::ClassStructure::DefinitionHooks.new(declarations, project_index:, root:)
    end
end

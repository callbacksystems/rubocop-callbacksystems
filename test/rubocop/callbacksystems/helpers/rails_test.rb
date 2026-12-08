require "test_helper"

class RuboCop::Callbacksystems::Helpers::RailsTest < HelpersTestCase
  test "concern_class_method_sections_in reads either way a concern defines class methods" do
    concern = <<~RUBY
      module Workflow
        extend ActiveSupport::Concern
        class_methods { def register = true }
        module ClassMethods
          def publish = true
        end
      end
    RUBY
    ordinary = concern.sub("extend ActiveSupport::Concern", "")

    assert_equal %i[ block module ], Helpers.concern_class_method_sections_in(processed_source(concern).ast).map(&:type)
    assert_empty Helpers.concern_class_method_sections_in(processed_source(ordinary).ast)
  end

  test "concern_class_methods_block? matches a direct class methods declaration in a concern" do
    source = processed_source <<~RUBY
      module Exportable
        extend ::ActiveSupport::Concern
        self.class_methods { def export = nil }
      end
    RUBY

    assert Helpers.concern_class_methods_block?(source.ast.each_descendant(:block).first)
    assert_not Helpers.concern_class_methods_block?(processed_source("class_methods { }").ast)
  end

  test "concern_class_methods_block? distinguishes block parameters from macro arguments" do
    source = processed_source <<~RUBY
      module Exportable
        extend ActiveSupport::Concern
        class_methods { |owner| owner.attr_reader :format }
        class_methods(other) { def export = nil }
      end
    RUBY
    direct, with_positional_argument = source.ast.each_descendant(:block).to_a

    assert Helpers.concern_class_methods_block?(direct)
    assert_not Helpers.concern_class_methods_block?(with_positional_argument)
  end

  test "concern_class_methods_module? recognizes the unqualified legacy ClassMethods module" do
    assert Helpers.concern_class_methods_module?(processed_source("module ClassMethods; end").ast)
    assert_not Helpers.concern_class_methods_module?(processed_source("module Other::ClassMethods; end").ast)
    assert_not Helpers.concern_class_methods_module?(processed_source("class ClassMethods; end").ast)
  end

  test "concern_module? matches only an explicitly extended module" do
    assert Helpers.concern_module?(processed_source("module Exportable; extend ActiveSupport::Concern; end").ast)
    assert Helpers.concern_module?(processed_source("module Exportable; self.extend ActiveSupport::Concern; end").ast)
    assert_not Helpers.concern_module?(processed_source("module Exportable; end").ast)
    assert_not Helpers.concern_module?(processed_source("module Exportable; extend framework(); end").ast)
    assert_not Helpers.concern_module?(nil)
  end

  test "concern_instance_hook? recognizes include and prepend hooks on the current receiver" do
    assert Helpers.concern_instance_hook?(processed_source("self.included { configure }").ast)
    assert Helpers.concern_instance_hook?(processed_source("prepended { configure }").ast)
    assert_not Helpers.concern_instance_hook?(processed_source("other.included { configure }").ast)
    assert_not Helpers.concern_instance_hook?(processed_source("class_methods { configure }").ast)
    assert_not Helpers.concern_instance_hook?(processed_source("included").ast)
  end

  test "framework_concern_definition? distinguishes the bundled implementation from application hooks" do
    path = File.join(Gem.loaded_specs.fetch("activesupport").full_gem_path, "lib/active_support/concern.rb")
    framework = RuboCop::ProcessedSource.from_file(path, RUBY_VERSION.to_f)
    hook = framework.ast.each_node(:def).find { it.method?(:append_features) }
    application = processed_source("def append_features(base); super; end").ast

    assert Helpers.framework_concern_definition?(hook)
    assert_not Helpers.framework_concern_definition?(application)
  end

  test "top_level_model? distinguishes top-level direct models from namespaced or unrelated declarations" do
    assert Helpers.top_level_model?(processed_source("class Order < ApplicationRecord; end").ast)
    assert_not Helpers.top_level_model?(processed_source("class Admin::Order < ApplicationRecord; end").ast)
    assert_not Helpers.top_level_model?(processed_source("class Order < RootRecord; end").ast)
    assert_not Helpers.top_level_model?(processed_source("module Orders; end").ast)
    assert_not Helpers.top_level_model?(nil)
  end

  test "active_record_base? recognizes standard model bases" do
    assert Helpers.active_record_base?(processed_source("::ActiveRecord::Base").ast)
    assert Helpers.active_record_base?(processed_source("ApplicationRecord").ast)
    assert_not Helpers.active_record_base?(processed_source("Other::Record").ast)
  end

  test "versioned_rails_class_name_of unwraps the version lookup and preserves the qualified name" do
    assert_equal "ActiveRecord::Schema", Helpers.versioned_rails_class_name_of(processed_source("::ActiveRecord::Schema[8.1]").ast)
    assert_equal "ActiveRecord::Migration", Helpers.versioned_rails_class_name_of(processed_source("ActiveRecord::Migration").ast)
    assert_nil Helpers.versioned_rails_class_name_of(processed_source("builder.schema").ast)
  end

  test "rails_engine_class? recognizes inherited framework bases and rejects a namesake" do
    root = processed_source(<<~RUBY).ast
      class Foundation < Rails::Engine; end
      class Catalog < Foundation; end
      module Foreign
        module Rails
          class Engine; end
        end
        class Local < Rails::Engine; end
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    _, engine, _, namesake = root.each_node(:class).to_a

    assert Helpers.rails_engine_class?(engine, declarations:)
    assert_not Helpers.rails_engine_class?(namesake, declarations:)
  end

  test "rails_application_class? recognizes applications through an intermediate class" do
    root = processed_source(<<~RUBY).ast
      class Foundation < Rails::Application; end
      class Main < Foundation; end
      class Catalog < Rails::Engine; end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    _, application, engine = root.children

    assert Helpers.rails_application_class?(application, declarations:)
    assert_not Helpers.rails_application_class?(engine, declarations:)
  end

  test "framework_constant? allows an external constant and rejects a resolved namesake" do
    root = processed_source(<<~RUBY).ast
      module Imports
        module ActiveRecord
          class Base; end
        end

        def custom_base = ActiveRecord::Base
        def framework_base = ::ActiveRecord::Base
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    custom, framework = root.each_node(:def).map(&:body)

    assert_not Helpers.framework_constant?(custom, named: "ActiveRecord::Base", declarations:)
    assert Helpers.framework_constant?(framework, named: "ActiveRecord::Base", declarations:)
  end

  test "rails_application? recognizes Rails.application on the framework constant" do
    assert Helpers.rails_application?(processed_source("Rails.application").ast)
    assert Helpers.rails_application?(processed_source("::Rails.application").ast)
    assert_not Helpers.rails_application?(processed_source("Other.application").ast)
    assert_not Helpers.rails_application?(processed_source("Rails.root").ast)
    assert_not Helpers.rails_application?(nil)
  end

  test "scope_definition? returns true for a scope on the current class with a literal name" do
    assert Helpers.scope_definition?(processed_source("scope :active, -> { where(active: true) }").ast)
    assert Helpers.scope_definition?(processed_source("self.scope :active, -> { where(active: true) }").ast)
    assert Helpers.scope_definition?(processed_source('scope "active", -> { where(active: true) }').ast)
  end

  test "scope_definition? returns false for a scope on another receiver, another macro, or a dynamic name" do
    assert_not Helpers.scope_definition?(processed_source("other.scope :active").ast)
    assert_not Helpers.scope_definition?(processed_source("validates :active").ast)
    assert_not Helpers.scope_definition?(processed_source("scope scope_name").ast)
    assert_not Helpers.scope_definition?(processed_source("scope").ast)
  end

  test "rails_test_base_class? matches ActiveSupport::TestCase" do
    superclass = processed_source("ActiveSupport::TestCase").ast

    assert Helpers.rails_test_base_class?(superclass)
  end

  test "rails_test_base_class? matches ActionDispatch::IntegrationTest" do
    superclass = processed_source("ActionDispatch::IntegrationTest").ast

    assert Helpers.rails_test_base_class?(superclass)
  end

  test "rails_test_base_class? matches an explicitly top-level test base" do
    superclass = processed_source("::ActiveSupport::TestCase").ast

    assert Helpers.rails_test_base_class?(superclass)
  end

  test "rails_test_base_class? does not match unrelated classes" do
    superclass = processed_source("ApplicationController").ast

    assert_not Helpers.rails_test_base_class?(superclass)
  end

  test "rails_test_base_class? does not match subclasses of test bases" do
    superclass = processed_source("ActionDispatch::SystemTestCase").ast

    assert_not Helpers.rails_test_base_class?(superclass)
  end

  test "routes_file? matches the main routes file" do
    assert Helpers.routes_file?("config/routes.rb")
  end

  test "routes_file? matches files under config/routes" do
    assert Helpers.routes_file?("config/routes/admin.rb")
  end

  test "routes_file? does not match unrelated files" do
    assert_not Helpers.routes_file?("app/models/user.rb")
  end

  test "routes_file? returns falsy for nil" do
    assert_not Helpers.routes_file?(nil)
  end

  test "model_file? recognizes models and concerns in apps and engines" do
    assert Helpers.model_file?("app/models/order.rb")
    assert Helpers.model_file?("/project/app/models/concerns/searchable.rb")
    assert Helpers.model_file?("engines/admin/app/models/order.rb")
    assert Helpers.model_file?("C:\\project\\app\\models\\order.rb")
  end

  test "model_file? rejects similarly named paths and a missing one" do
    assert_not Helpers.model_file?("lib/app_models/order.rb")
    assert_not Helpers.model_file?("app/models_archive/order.rb")
    assert_not Helpers.model_file?("test/models/order_test.rb")
    assert_not Helpers.model_file?(nil)
  end

  test "errors_accessor_of returns a direct or reflective zero argument errors call" do
    assert Helpers.errors_accessor_of(processed_source("other.errors").ast)
    assert Helpers.errors_accessor_of(processed_source("self&.errors").ast)

    accessor = Helpers.errors_accessor_of(processed_source("other.public_method(:errors).call").ast)

    assert_equal "other", accessor.receiver.source
  end

  test "errors_accessor_of skips other calls or errors calls with arguments" do
    assert_nil Helpers.errors_accessor_of(processed_source("errors(:base)").ast)
    assert_nil Helpers.errors_accessor_of(processed_source("problem").ast)
    assert_nil Helpers.errors_accessor_of(nil)
  end

  test "test_file? matches a file named as a test" do
    assert Helpers.test_file?("test/models/order_test.rb")
    assert_not Helpers.test_file?("app/models/order.rb")
    assert_not Helpers.test_file?(nil)
  end
end

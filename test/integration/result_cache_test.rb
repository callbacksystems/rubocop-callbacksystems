require "test_helper"

class ResultCacheIntegrationTest < ActiveSupport::TestCase
  include TemporaryProject

  setup { create_configuration }

  test "cache follows the test source read by PublicMethodsMustHaveTests" do
    create_file "example.gemspec", gemspec_source
    source = create_file "lib/widget.rb", widget_source

    first_output, first_error, first_status = inspect(source, with: "Callbacksystems/PublicMethodsMustHaveTests")
    create_file "test/widget_test.rb", "test \"render returns the widget\" do\nend\n"
    second_output, second_error, second_status = inspect(source, with: "Callbacksystems/PublicMethodsMustHaveTests")

    assert_not_predicate first_status, :success?, "#{first_output}\n#{first_error}"
    assert_predicate second_status, :success?, "#{second_output}\n#{second_error}"
  end

  test "cache follows whether a lib project has a gemspec" do
    source = create_file "lib/widget.rb", widget_source

    first_output, first_error, first_status = inspect(source, with: "Callbacksystems/PublicMethodsMustHaveTests")
    create_file "example.gemspec", gemspec_source
    second_output, second_error, second_status = inspect(source, with: "Callbacksystems/PublicMethodsMustHaveTests")

    assert_predicate first_status, :success?, "#{first_output}\n#{first_error}"
    assert_not_predicate second_status, :success?, "#{second_output}\n#{second_error}"
  end

  test "cache follows fixture files used to identify fixture accessors" do
    source = create_file "test/models/widget_test.rb", <<~RUBY
      test "reads the widget" do
        widget = widgets(:one)
        assert widget
      end
    RUBY

    first_output, first_error, first_status = inspect(source, with: "Callbacksystems/SingleUseFixtureVariable")
    create_file "test/fixtures/widgets.yml", "one:\n  name: Example\n"
    second_output, second_error, second_status = inspect(source, with: "Callbacksystems/SingleUseFixtureVariable")

    assert_predicate first_status, :success?, "#{first_output}\n#{first_error}"
    assert_not_predicate second_status, :success?, "#{second_output}\n#{second_error}"
  end

  test "cache follows production source used to order tests" do
    source = create_file "test/models/widget_test.rb", <<~RUBY
      test "name reads the name" do
      end

      test "render returns the widget" do
      end
    RUBY
    create_file "app/models/widget.rb", <<~RUBY
      class Widget
        def render; end
        def name; end
      end
    RUBY

    first_output, first_error, first_status = inspect(source, with: "Callbacksystems/TestMethodOrder")
    create_file "app/models/widget.rb", <<~RUBY
      class Widget
        def name; end
        def render; end
      end
    RUBY
    second_output, second_error, second_status = inspect(source, with: "Callbacksystems/TestMethodOrder")

    assert_not_predicate first_status, :success?, "#{first_output}\n#{first_error}"
    assert_predicate second_status, :success?, "#{second_output}\n#{second_error}"
  end

  test "cache keeps naming offenses when only an inherited default starts preloading" do
    create_file "app/models/application_record.rb", "class ApplicationRecord < ActiveRecord::Base; end"
    source = create_file "app/models/user.rb", <<~RUBY
      class User < ApplicationRecord
        scope :with_active, -> { where(active: true) }
      end
    RUBY

    first_output, first_error, first_status = inspect(source, with: "Callbacksystems/EagerLoadingScopeNaming")
    create_file "app/models/application_record.rb", <<~RUBY
      class ApplicationRecord < ActiveRecord::Base
        default_scope { includes(:posts) }
      end
    RUBY
    second_output, second_error, second_status = inspect(source, with: "Callbacksystems/EagerLoadingScopeNaming")

    assert_not_predicate first_status, :success?, "#{first_output}\n#{first_error}"
    assert_includes first_output, "Reserve with_* for eager loading scopes."
    assert_not_predicate second_status, :success?, "#{second_output}\n#{second_error}"
  end

  test "cache follows the controller that starts including a module" do
    source = create_file "app/controllers/concerns/localized.rb", <<~RUBY
      module Localized
        def process_action(...)
          super
        end
      end
    RUBY
    create_file "app/controllers/orders_controller.rb", "class OrdersController < ApplicationController; end"
    first_output, first_error, first_status = inspect(source, with: "Callbacksystems/NoProcessActionOverride")
    create_file "app/controllers/orders_controller.rb", <<~RUBY
      class OrdersController < ApplicationController
        include Localized
      end
    RUBY
    second_output, second_error, second_status = inspect(source, with: "Callbacksystems/NoProcessActionOverride")

    assert_predicate first_status, :success?, "#{first_output}\n#{first_error}"
    assert_equal 1, second_status.exitstatus, "#{second_output}\n#{second_error}"
    assert_includes second_output, "controller middleware for work that must run before callbacks"
  end

  test "cache follows table settings in an initializer excluded from linting" do
    create_file "app/models/application_record.rb", <<~RUBY
      class ApplicationRecord < ActiveRecord::Base
        primary_abstract_class
      end
    RUBY
    source = create_file "app/models/order.rb", <<~RUBY
      class Order < ApplicationRecord
        self.table_name = "orders"
      end
    RUBY
    cop = "Callbacksystems/RedundantTableNameAssignment"

    first_output, first_error, first_status = inspect(source, with: cop)
    create_file "config/initializers/tables.rb", 'ApplicationRecord.table_name_prefix = "tenant_"'
    second_output, second_error, second_status = inspect(source, with: cop)

    assert_equal 1, first_status.exitstatus, "#{first_output}\n#{first_error}"
    assert_predicate second_status, :success?, "#{second_output}\n#{second_error}"
  end

  test "cache follows table naming inflections required by an initializer" do
    configuration = project.path_of(".rubocop.yml")
    File.write(configuration, "    - \"lib/order_inflections.rb\"\n", mode: "a")
    create_file "config/initializers/inflections.rb", 'require_relative "../../lib/order_inflections"'
    create_file "lib/order_inflections.rb"
    source = create_file "app/models/order.rb", <<~RUBY
      class Order < ActiveRecord::Base
        self.table_name = "orders"
      end
    RUBY
    cop = "Callbacksystems/RedundantTableNameAssignment"
    before = inspect(source, with: cop)

    create_file "lib/order_inflections.rb", 'ActiveSupport::Inflector.inflections { it.irregular "order", "orderses" }'
    after = inspect(source, with: cop)

    assert_equal 1, before.last.exitstatus, before.join("\n")
    assert_predicate after.last, :success?, after.join("\n")
  end

  test "cache follows table inflections in a bundled sibling engine" do
    Dir.mktmpdir("catalog", File.dirname(project.path)) do |directory|
      engine = ProjectDirectory.new(directory)
      engine.create_file "lib/catalog.rb", 'require "catalog/engine"'
      engine.create_file "runtime/catalog/engine.rb", "class CatalogEngine < Rails::Engine; end"
      engine.create_file "fallback/catalog/engine.rb", "module Catalog; end"
      specification = <<~RUBY
        Gem::Specification.new do |spec|
          spec.require_paths = ["lib", "runtime"]
        end
      RUBY
      engine.create_file "catalog.gemspec", specification
      create_file "config/application.rb", "Bundler.require(*Rails.groups)"
      create_file "Gemfile", <<~RUBY
        gem "catalog", path: "../#{File.basename(directory)}"
      RUBY
      source = create_file "app/models/person.rb", <<~RUBY
        class Person < ActiveRecord::Base
          self.table_name = "people"
        end
      RUBY
      cop = "Callbacksystems/RedundantTableNameAssignment"
      before = inspect(source, with: cop)

      engine.create_file "config/initializers/inflections.rb",
        'ActiveSupport::Inflector.inflections { it.irregular "person", "persons" }'
      after = inspect(source, with: cop)

      assert_equal 1, before.last.exitstatus, before.join("\n")
      assert_predicate after.last, :success?, after.join("\n")

      engine.create_file "catalog.gemspec", specification.sub('"runtime"', '"fallback"')
      changed = inspect(source, with: cop)

      assert_equal 1, changed.last.exitstatus, changed.join("\n")
    end
  end

  test "cache follows Rails boot requires parsed with the project Ruby target" do
    create_file ".ruby-version", "4.1.0\n"
    create_file ".rubocop.yml", <<~YAML
      inherit_gem: { rubocop-callbacksystems: rubocop.yml }
      AllCops:
        Exclude:
          - "lib/inflections.rb"
    YAML
    create_file "config/initializers/inflections.rb", <<~RUBY
      def configure(value,); value; end
      require_relative "../../lib/inflections"
    RUBY
    create_file "lib/inflections.rb"
    model = create_file "app/models/person.rb", <<~RUBY
      class Person < ActiveRecord::Base
        self.table_name = "people"
      end
    RUBY
    sources = {
      "Callbacksystems/PreferResourcefulRoutes" => create_order_routes,
      "Callbacksystems/RedundantTableNameAssignment" => model
    }
    before = sources.map { |cop, path| inspect(path, with: cop) }

    create_file "lib/inflections.rb", <<~RUBY
      ActiveSupport::Inflector.inflections do
        it.uncountable "orders"
        it.irregular "person", "persons"
      end
    RUBY
    after = sources.map { |cop, path| inspect(path, with: cop) }

    before.each { assert_equal 1, it.last.exitstatus, it.join("\n") }
    after.each { assert_predicate it.last, :success?, it.join("\n") }
  end

  test "cache follows the resource that draws an unchanged route fragment" do
    configuration = project.path_of(".rubocop.yml")
    File.write(configuration, "  UseProjectIndex: false\n", mode: "a")
    source = create_file "config/routes/orders.rb", <<~RUBY
      get "orders", to: "orders#index"
      post "orders", to: "orders#create"
    RUBY
    routes = "Rails.application.routes.draw do\n  draw :orders\nend\n"
    create_file "config/routes.rb", routes
    cop = "Callbacksystems/PreferResourcefulRoutes"

    first_output, first_error, first_status = inspect(source, with: cop)
    create_file "config/routes.rb", routes.sub("draw :orders", "resource(:account) { draw :orders }")
    second_output, second_error, second_status = inspect(source, with: cop)

    assert_equal 1, first_status.exitstatus, "#{first_output}\n#{first_error}"
    assert_predicate second_status, :success?, "#{second_output}\n#{second_error}"
  end

  test "cache follows excluded routing files in a nested Rails application" do
    assert_route_cache_follows_context("shop")
  end

  test "cache follows excluded routing files behind a symlinked workspace" do
    Dir.mktmpdir do |directory|
      File.symlink(directory, project.path_of("workspace"))

      assert_route_cache_follows_context("workspace/apps/shop")
    end
  end

  test "cache follows a host draw that reaches an engine fragment through a symlink" do
    Dir.mktmpdir do |directory|
      File.symlink(directory, project.path_of("workspace"))
      create_route_cache_configuration(".")
      source = create_file "workspace/engines/shop/config/routes/billing/orders.rb", <<~RUBY
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      RUBY
      create_main_routes(".", draw: 'draw "billing/orders"')
      before = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

      create_main_routes(".", draw: 'resource(:account) { draw "billing/orders" }')
      after = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

      assert_equal 1, before.last.exitstatus, before.join("\n")
      assert_predicate after.last, :success?, after.join("\n")
    end
  end

  test "routing concerns stay separate across roots without a possible draw between them" do
    create_route_cache_configuration(".")
    create_main_routes ".", draw: "resource :account, concerns: :history"
    source = create_file "other/config/routes/pages.rb", <<~RUBY
      concern :history do
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY

    result = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    assert_equal 1, result.last.exitstatus, result.join("\n")
  end

  test "cache follows inflection changes in the nested host that draws an engine fragment" do
    create_route_cache_configuration("apps/shop")
    create_main_routes "apps/shop", draw: "draw :orders"
    source = create_file "engines/accounts/config/routes/orders.rb", <<~RUBY
      get "orders", to: "orders#index"
      post "orders", to: "orders#create"
    RUBY
    inflections = 'ActiveSupport::Inflector.inflections { it.uncountable "orders" }'
    create_file "apps/unrelated/config/initializers/inflections.rb", inflections
    before = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    create_file "apps/shop/config/initializers/inflections.rb", inflections
    after = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    assert_equal 1, before.last.exitstatus, before.join("\n")
    assert_predicate after.last, :success?, after.join("\n")
  end

  test "cache follows inflections loaded when a mounted Rails engine boots" do
    create_file ".rubocop.yml", <<~YAML
      inherit_gem: { rubocop-callbacksystems: rubocop.yml }
      AllCops:
        Exclude:
          - "**/config/initializers/**/*"
    YAML
    create_file "engines/catalog/lib/catalog/engine.rb", <<~RUBY
      module Catalog
        class Engine < Rails::Engine
        end
      end
    RUBY
    create_file "apps/status/lib/status.rb", <<~RUBY
      class Status
        def self.call(_environment) = [200, {}, ["ready"]]
      end
    RUBY
    inflections = 'ActiveSupport::Inflector.inflections { it.uncountable "orders" }'
    create_file "apps/status/config/initializers/inflections.rb", inflections
    source = create_file "config/routes.rb", <<~RUBY
      Rails.application.routes.draw do
        mount Status, at: "/status"
        mount Catalog::Engine => "/catalog"
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY
    before = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    create_file "engines/catalog/config/initializers/inflections.rb", inflections
    after = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    assert_equal 1, before.last.exitstatus, before.join("\n")
    assert_predicate after.last, :success?, after.join("\n")
  end

  test "cache follows the boot file that loads an unmounted Rails engine" do
    create_file ".rubocop.yml", <<~YAML
      inherit_gem: { rubocop-callbacksystems: rubocop.yml }
      AllCops:
        Exclude:
          - "config/engines.rb"
          - "**/config/initializers/**/*"
    YAML
    create_file "config/application.rb", 'require_relative "engines"'
    create_file "config/engines.rb"
    create_file "engines/catalog/lib/catalog/engine.rb", <<~RUBY
      module Catalog
        class Engine < Rails::Engine
        end
      end
    RUBY
    inflections = 'ActiveSupport::Inflector.inflections { it.uncountable "orders" }'
    create_file "engines/catalog/config/initializers/inflections.rb", inflections
    source = create_file "config/routes.rb", <<~RUBY
      Rails.application.routes.draw do
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY
    before = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    create_file "config/engines.rb", 'require_relative "../engines/catalog/lib/catalog/engine"'
    after = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    assert_equal 1, before.last.exitstatus, before.join("\n")
    assert_predicate after.last, :success?, after.join("\n")
  end

  test "cache follows a local engine enabled in an excluded Gemfile include" do
    create_file ".rubocop.yml", <<~YAML
      inherit_gem: { rubocop-callbacksystems: rubocop.yml }
      AllCops:
        Exclude:
          - "Gemfile"
          - "bundle/engines"
          - "**/config/initializers/**/*"
    YAML
    create_file "config/application.rb", "Bundler.require(*Rails.groups)"
    create_file "Gemfile", 'eval_gemfile "bundle/engines"'
    create_file "bundle/engines", 'gem "catalog", path: "../engines/catalog", require: false'
    create_file "engines/catalog/lib/catalog.rb", "class CatalogEngine < Rails::Engine; end"
    inflections = 'ActiveSupport::Inflector.inflections { it.uncountable "orders" }'
    create_file "engines/catalog/config/initializers/inflections.rb", inflections
    source = create_order_routes
    before = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    create_file "bundle/engines", 'gem "catalog", path: "../engines/catalog"'
    after = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    assert_equal 1, before.last.exitstatus, before.join("\n")
    assert_predicate after.last, :success?, after.join("\n")
  end

  test "cache follows inflections added to a configured initializer directory" do
    create_file ".rubocop.yml", <<~YAML
      inherit_gem: { rubocop-callbacksystems: rubocop.yml }
      AllCops:
        Exclude:
          - "config/extensions/**/*"
    YAML
    create_file "config/application.rb", <<~RUBY
      config.paths["config/initializers"] << "config/extensions"
    RUBY
    source = create_order_routes
    before = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    inflections = 'ActiveSupport::Inflector.inflections { it.uncountable "orders" }'
    create_file "config/extensions/inflections.rb", inflections
    after = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    assert_equal 1, before.last.exitstatus, before.join("\n")
    assert_predicate after.last, :success?, after.join("\n")
  end

  test "cache follows the boot initializers of a bundled sibling engine" do
    Dir.mktmpdir("catalog", File.dirname(project.path)) do |directory|
      engine = ProjectDirectory.new(directory)
      engine.create_file "lib/catalog.rb", "class CatalogEngine < Rails::Engine; end"
      create_file "config/application.rb", "Bundler.require(*Rails.groups)"
      create_file "Gemfile", <<~RUBY
        gem "catalog", path: "../#{File.basename(directory)}"
      RUBY
      source = create_order_routes
      before = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

      engine.create_file "config/initializers/inflections.rb",
        'ActiveSupport::Inflector.inflections { it.uncountable "orders" }'
      after = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

      assert_equal 1, before.last.exitstatus, before.join("\n")
      assert_predicate after.last, :success?, after.join("\n")
    end
  end

  test "cache follows an engine's own configured initializer directory" do
    create_file ".rubocop.yml", <<~YAML
      inherit_gem: { rubocop-callbacksystems: rubocop.yml }
      AllCops:
        Exclude:
          - "**/config/extensions/**/*"
    YAML
    create_file "config/application.rb", "Bundler.require(*Rails.groups)"
    create_file "Gemfile", 'gem "catalog", path: "engines/catalog"'
    create_file "engines/catalog/lib/catalog.rb", <<~RUBY
      class CatalogEngine < Rails::Engine
        config.root = File.expand_path("../isolated", __dir__)
        config.paths["config/initializers"] << "config/extensions"
      end
    RUBY
    inflections = 'ActiveSupport::Inflector.inflections { it.uncountable "orders" }'
    create_file "config/extensions/inflections.rb", inflections
    source = create_order_routes
    before = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    create_file "engines/catalog/isolated/config/extensions/inflections.rb", inflections
    after = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    assert_equal 1, before.last.exitstatus, before.join("\n")
    assert_predicate after.last, :success?, after.join("\n")
  end

  test "cache follows an initializer directory of an engine loaded with require_relative" do
    create_file ".rubocop.yml", <<~YAML
      inherit_gem: { rubocop-callbacksystems: rubocop.yml }
      AllCops:
        Exclude:
          - "**/config/extensions/**/*"
    YAML
    create_file "config/application.rb", 'require_relative "../engines/catalog/lib/catalog"'
    create_file "engines/catalog/lib/catalog.rb", <<~RUBY
      class CatalogEngine < Rails::Engine
        config.paths["config/initializers"] << "config/extensions"
      end
    RUBY
    inflections = 'ActiveSupport::Inflector.inflections { it.uncountable "orders" }'
    create_file "config/extensions/inflections.rb", inflections
    source = create_order_routes
    before = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    create_file "engines/catalog/config/extensions/inflections.rb", inflections
    after = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    assert_equal 1, before.last.exitstatus, before.join("\n")
    assert_predicate after.last, :success?, after.join("\n")
  end

  test "cache follows initializer paths added through an explicit Rails engine receiver" do
    create_file ".rubocop.yml", <<~YAML
      inherit_gem: { rubocop-callbacksystems: rubocop.yml }
      AllCops:
        Exclude:
          - "**/config/extensions/**/*"
    YAML
    create_file "config/application.rb", <<~RUBY
      require_relative "../engines/catalog/lib/catalog"
      Catalog.config.paths["config/initializers"] << "config/extensions"
    RUBY
    create_file "engines/catalog/lib/catalog.rb", "class Catalog < Rails::Engine; end"
    source = create_order_routes
    before = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    create_file "engines/catalog/config/extensions/inflections.rb",
      'ActiveSupport::Inflector.inflections { it.uncountable "orders" }'
    after = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    assert_equal 1, before.last.exitstatus, before.join("\n")
    assert_predicate after.last, :success?, after.join("\n")
  end

  test "cache follows the host manifest when an engine invokes Bundler" do
    create_file ".rubocop.yml", <<~YAML
      inherit_gem: { rubocop-callbacksystems: rubocop.yml }
      AllCops:
        Exclude:
          - "Gemfile"
          - "**/config/initializers/**/*"
    YAML
    create_file "config/application.rb", 'require_relative "../engines/loader/lib/loader"'
    create_file "engines/loader/lib/loader.rb", <<~RUBY
      class Loader < Rails::Engine; end
      Bundler.require(*Rails.groups)
    RUBY
    create_file "Gemfile", 'gem "catalog", path: "engines/catalog", require: false'
    create_file "engines/catalog/lib/catalog.rb", "class Catalog < Rails::Engine; end"
    create_file "engines/catalog/config/initializers/inflections.rb",
      'ActiveSupport::Inflector.inflections { it.uncountable "orders" }'
    source = create_order_routes
    before = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    create_file "Gemfile", 'gem "catalog", path: "engines/catalog"'
    after = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

    assert_equal 1, before.last.exitstatus, before.join("\n")
    assert_predicate after.last, :success?, after.join("\n")
  end

  private
    def create_configuration
      create_file ".rubocop.yml", <<~YAML
        plugins:
          - rubocop-callbacksystems

        AllCops:
          NewCops: enable
          SuggestExtensions: false
          Exclude:
            - "config/initializers/**/*"
      YAML
    end

    def gemspec_source
      <<~RUBY
        Gem::Specification.new do |spec|
          spec.required_ruby_version = ">= 4.0"
        end
      RUBY
    end

    def widget_source
      <<~RUBY
        class Widget
          def render
            build_widget
          end
        end
      RUBY
    end

    def create_order_routes
      create_file "config/routes.rb", <<~RUBY
        Rails.application.routes.draw do
          get "orders", to: "orders#index"
          post "orders", to: "orders#create"
        end
      RUBY
    end

    def assert_route_cache_follows_context(application)
      create_route_cache_configuration(application)
      source = create_file "#{application}/config/routes/orders.rb", <<~RUBY
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      RUBY
      create_main_routes(application, draw: "draw :orders")
      before = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

      create_main_routes(application, draw: "resource(:account) { draw :orders }")
      after = inspect(source, with: "Callbacksystems/PreferResourcefulRoutes")

      assert_equal 1, before.last.exitstatus, before.join("\n")
      assert_predicate after.last, :success?, after.join("\n")
    end

    def create_route_cache_configuration(application)
      create_file ".rubocop.yml", <<~YAML
        plugins:
          - rubocop-callbacksystems

        AllCops:
          NewCops: enable
          SuggestExtensions: false
          Exclude:
            - "#{application}/config/routes.rb"
            - "**/config/initializers/**/*"

        Callbacksystems/PreferResourcefulRoutes:
          Include:
            - "**/config/routes/**/*.rb"
      YAML
    end

    def create_main_routes(application, draw:)
      create_file "#{application}/config/routes.rb", <<~RUBY
        Rails.application.routes.draw do
          #{draw}
        end
      RUBY
    end

    def inspect(source, with:)
      RuboCopCommand.new(project).run \
        "--config", project.path_of(".rubocop.yml"),
        "--only", with,
        "--cache", "true",
        "--cache-root", project.path_of("cache"),
        "--format", "simple",
        source
    end
end

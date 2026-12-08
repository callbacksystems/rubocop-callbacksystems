require_relative "../../../test_helper"

class PreferResourcefulRoutesTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::PreferResourcefulRoutes

  test "external_dependency_checksum changes when a route file changes" do
    config = RuboCop::Config.new({}, project.path_of(".rubocop.yml"))
    cop = self.class.cop_class.new(config)
    original = cop.external_dependency_checksum

    create_file "config/routes.rb", "Rails.application.routes.draw { draw :orders }"

    assert_not_equal original, cop.external_dependency_checksum
  end

  test "external_dependency_checksum tolerates a configuration root that does not exist yet" do
    config = RuboCop::Config.new({}, project.path_of("shop/.rubocop.yml"))
    cop = self.class.cop_class.new(config)
    original = cop.external_dependency_checksum

    create_file "shop/config/routes.rb", "Rails.application.routes.draw { draw :orders }"

    assert_not_equal original, cop.external_dependency_checksum
  end

  test "external_dependency_checksum changes when routing inflections change" do
    config = RuboCop::Config.new({}, project.path_of(".rubocop.yml"))
    cop = self.class.cop_class.new(config)
    original = cop.external_dependency_checksum

    inflections = 'ActiveSupport::Inflector.inflections { it.uncountable "analytics" }'
    create_file "config/initializers/inflections.rb", inflections

    assert_not_equal original, cop.external_dependency_checksum
  end

  test "external_dependency_checksum follows an included application through a symlink" do
    examples = {
      "shop" => [ "config", "**/config/routes/**/*.rb" ],
      "shared" => [ "shop/config", "shared/shop/config/routes/**/*.rb" ],
      "workspace" => [ "apps/shop/config", "**/config/routes/**/*.rb" ]
    }

    examples.each do |link, (config_path, include_pattern)|
      settings = { "Callbacksystems/PreferResourcefulRoutes" => { "Include" => [ include_pattern ] } }
      config = RuboCop::Config.new(settings, project.path_of(".rubocop.yml"))
      cop = self.class.cop_class.new(config)

      Dir.mktmpdir do |directory|
        application = ProjectDirectory.new(directory)
        application.create_file "#{config_path}/routes/orders.rb", 'get "orders", to: "orders#index"'
        File.symlink(directory, project.path_of(link))
        File.symlink(project.path, application.path_of("project"))
        original = cop.external_dependency_checksum

        application.create_file "#{config_path}/routes.rb", "Rails.application.routes.draw { draw :orders }"

        assert_not_equal original, cop.external_dependency_checksum
      end
    end
  end

  test "reports adjacent collection routes for the same resource" do
    assert_offense <<~RUBY, count: 1
      Rails.application.routes.draw do
        get "/orders", to: "orders#index"
        post "/orders", to: "orders#create"
      end
    RUBY
  end

  test "keeps verb routes whose collection helper would gain an index suffix" do
    assert_no_offense <<~RUBY
      Rails.application.routes.draw do
        get "/news", to: "news#index"
        post "/news", to: "news#create"

        get "/equipment", to: "equipment#index"
        post "/equipment", to: "equipment#create"
      end
    RUBY
  end

  test "keeps collection routes when Rails boot files customize inflections outside the index" do
    source = <<~RUBY
      Rails.application.routes.draw do
        get "analytics", to: "analytics#index"
        post "analytics", to: "analytics#create"
      end
    RUBY
    path = create_file "config/routes.rb", source

    assert_offense source, count: 1, file: path
    inflections = 'ActiveSupport::Inflector.inflections(:en) { |inflect| inflect.uncountable "analytics" }'
    create_file "config/initializers/inflections.rb", inflections

    assert_no_offense source, file: path
    assert_no_offense source, file: "config/routes.rb", project_sources: {}
  end

  test "keeps collection routes for inflections required by a Rails initializer outside the index" do
    source = <<~RUBY
      Rails.application.routes.draw do
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY
    create_file "lib/order_inflections.rb", 'ActiveSupport::Inflector.inflections { it.uncountable "orders" }'

    assert_offense source, count: 1, file: "config/routes.rb", project_sources: {}

    create_file "config/initializers/inflections.rb", 'require_relative "../../lib/order_inflections"'

    assert_no_offense source, file: "config/routes.rb", project_sources: {}
  end

  test "keeps collection routes when Rails can load an unresolved initializer directory" do
    create_file "config/application.rb", 'config.paths["config/initializers"] << ENV.fetch("INITIALIZERS")'

    assert_no_offense <<~RUBY, file: "config/routes.rb", project_sources: {}
      Rails.application.routes.draw do
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY
  end

  test "keeps collection routes for boot inflections in a mounted engine" do
    sources = {
      "engines/catalog/config/routes.rb" => "Catalog::Engine.routes.draw {}",
      "engines/catalog/lib/catalog/engine.rb" => "module Catalog; class Engine < Rails::Engine; end; end",
      "lib/status.rb" => "class Status; end"
    }
    inflections = 'ActiveSupport::Inflector.inflections { it.uncountable "orders" }'
    create_file "engines/catalog/config/initializers/inflections.rb", inflections
    config = {
      "Callbacksystems/PreferResourcefulRoutes" => {
        "Include" => [ project.path_of("engines/catalog/config/routes.rb") ]
      }
    }
    routes = <<~RUBY
      Rails.application.routes.draw do
        mount Status, at: "/status"
        mount Catalog::Engine => "/catalog"
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY

    assert_no_offense routes, file: "config/routes.rb", config:, project_sources: sources
    assert_offense routes.sub('mount Catalog::Engine => "/catalog"', ""), count: 1,
      file: "config/routes.rb", config:, project_sources: sources
  end

  test "keeps collection routes for boot inflections in a conditional engine loaded without a mount" do
    engine = <<~RUBY
      if defined?(Rails::Engine)
        module Catalog
          class Engine < Rails::Engine
          end
        end
      end
    RUBY
    sources = {
      "engines/catalog/config/routes.rb" => "Catalog::Engine.routes.draw {}",
      "engines/catalog/lib/catalog/engine.rb" => engine
    }
    inflections = 'ActiveSupport::Inflector.inflections { it.uncountable "orders" }'
    create_file "engines/catalog/config/initializers/inflections.rb", inflections
    config = {
      "Callbacksystems/PreferResourcefulRoutes" => {
        "Include" => [ project.path_of("engines/catalog/config/routes.rb") ]
      }
    }
    routes = <<~RUBY
      Rails.application.routes.draw do
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY

    assert_offense routes, count: 1, file: "config/routes.rb", config:, project_sources: sources

    create_file "config/application.rb", 'require_relative "engines"'
    create_file "config/engines.rb", <<~RUBY
      require_relative "application"
      require_relative "../engines/catalog/lib/catalog/engine"
    RUBY

    assert_no_offense routes, file: "config/routes.rb", config:, project_sources: sources
  end

  test "keeps collection routes for inflections read in indexed source outside Rails boot files" do
    source = <<~RUBY
      Rails.application.routes.draw do
        get "analytics", to: "analytics#index"
        post "analytics", to: "analytics#create"
      end
    RUBY
    inflections = 'ActiveSupport::Inflector.inflections(:en) { |inflect| inflect.uncountable "analytics" }'

    assert_no_offense source, file: "config/routes.rb", project_sources: { "lib/inflections.rb" => inflections }
    assert_no_offense "#{inflections}\n#{source}", file: "config/routes.rb"
  end

  test "keeps collection routes when the buffer loses access to indexed inflection evidence" do
    routes = "# encoding: ASCII-8BIT\n# \xFF\n".b + <<~RUBY
      Rails.application.routes.draw do
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY
    inflections = 'ActiveSupport::Inflector.inflections { it.uncountable "orders" }'

    assert_no_offense routes, file: "config/routes.rb", project_sources: { "lib/inflections.rb" => inflections }
  end

  test "keeps verb routes whose helper changes under a singular resource" do
    assert_no_offense <<~RUBY
      Rails.application.routes.draw do
        resource :account, only: [] do
          get "orders", to: "orders#index"
          post "orders", to: "orders#create"
          constraints format: :json do
            get "tickets", to: "tickets#index"
            post "tickets", to: "tickets#create"
          end
        end
      end
    RUBY
  end

  test "reports a collection inside the nearest plural resource even with a singular ancestor" do
    assert_offense <<~RUBY, count: 1
      Rails.application.routes.draw do
        resource :account, only: [] do
          resources :shops, only: [] do
            get "orders", to: "orders#index"
            post "orders", to: "orders#create"
          end
        end
      end
    RUBY
  end

  test "keeps explicit route destinations in scopes that can override a resource's actions" do
    source = <<~RUBY
      Rails.application.routes.draw do
        scope to: "catalog#show" do
          get "orders", to: "orders#index"
          post "orders", to: "orders#create"
        end
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub('scope to: "catalog#show"', "namespace :shop, action: :show")
    assert_no_offense source.sub('scope to: "catalog#show"', "scope **configured_options")
    assert_offense source.sub('scope to: "catalog#show"', "scope to: nil"), count: 1
  end

  test "checks destinations in the calling scope of a routing concern" do
    source = <<~RUBY
      Rails.application.routes.draw do
        scope to: "catalog#show" do
          concern :history do
            get "orders", to: "orders#index"
            post "orders", to: "orders#create"
          end
        end

        concerns :history
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("  concerns :history", "  scope(action: :show) { concerns :history }")
  end

  test "handles a mount declaration that has no target yet" do
    assert_offense <<~RUBY, count: 1
      Rails.application.routes.draw do
        mount
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY
  end

  test "keeps helper names in member collection and new scopes" do
    %w[ member collection new ].each do |context|
      assert_no_offense <<~RUBY
        Rails.application.routes.draw do
          resources :accounts, only: [] do
            #{context} do
              scope do
                get "orders", to: "orders#index"
                post "orders", to: "orders#create"
              end
            end
          end
        end
      RUBY
    end
  end

  test "keeps routes in a named concern used by a singular resource" do
    source = <<~RUBY
      Rails.application.routes.draw do
        concern :history do
          get "orders", to: "orders#index"
          post "orders", to: "orders#create"
        end
        concern :customer_pages do
          concerns :history
        end
        resource :account, concerns: [:customer_pages, :history]
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub("resource :account, concerns: [:customer_pages, :history]", <<~RUBY.strip)
      resource :account do
        concerns :customer_pages
      end
    RUBY
    assert_offense source.sub("resource :account", "resources :accounts"), count: 1
  end

  test "detects concerns passed through a positional resource options hash" do
    source = <<~RUBY
      Rails.application.routes.draw do
        concern :history do
          get "orders", to: "orders#index"
          post "orders", to: "orders#create"
        end

        options = { concerns: :history }
        resource :account, options
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub("resource :account, options", "resource :account, options, only: []")
    assert_offense source.sub("concerns: :history", "concerns: nil"), count: 1
  end

  test "retains the suggestion for concerns used outside singular resource scopes" do
    source = <<~RUBY
      Rails.application.routes.draw do
        concern :history do
          get "orders", to: "orders#index"
          post "orders", to: "orders#create"
        end
        resource :account, only: []
        concerns :history
      end
    RUBY

    assert_offense source, count: 1
    assert_offense source.sub("concerns :history", "resources(:shops) { concerns :history }"), count: 1
    assert_offense source.sub("resource :account, only: []", "resource :account"), count: 1
  end

  test "follows concern options on Rails option proxies and respects explicit overrides" do
    source = <<~RUBY
      Rails.application.routes.draw do
        concern :history do
          get "orders", to: "orders#index"
          post "orders", to: "orders#create"
        end

        with_options concerns: :history do |routing|
          routing.resource :account, only: []
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("routing.resource", "resource"), count: 1
    assert_no_offense source.sub(" do |routing|", " do").sub("routing.resource", "resource")
    assert_offense source.sub(":account, only: []", ":account, concerns: nil"), count: 1
    assert_offense source.sub("with_options", "another_mapper.with_options"), count: 1
  end

  test "follows proxy defaults through local options and route fragments" do
    fragment = <<~RUBY
      concern :history do
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY
    routes = <<~RUBY
      Rails.application.routes.draw do
        draw :common
        routing = with_options concerns: [:history]
        routing.resource :account, only: []
      end
    RUBY

    assert_no_offense fragment, file: "config/routes/common.rb", project_sources: { "config/routes.rb" => routes }
  end

  test "uses the resource scope of a declaration routed through an options proxy" do
    source = <<~RUBY
      Rails.application.routes.draw do
        with_options only: [] do |routing|
          routing.resource :account do
            scope do
              get "orders", to: "orders#index"
              post "orders", to: "orders#create"
            end
          end
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("routing.resource :account", "routing.resources :accounts"), count: 1
  end

  test "follows resolved arrays of routing concerns through options and splats" do
    source = <<~RUBY
      Rails.application.routes.draw do
        concern :history do
          get "orders", to: "orders#index"
          post "orders", to: "orders#create"
        end
        pages = [[:history]]
        resource :account, only: [], concerns: pages
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub("resource :account, only: [], concerns: pages", <<~RUBY.strip)
      resource :account, only: [] do
        concerns(*pages, sortable: false)
      end
    RUBY
    assert_offense source.sub("resource :account", "resources :accounts"), count: 1
  end

  test "keeps concerns that could be used by a resource through unknown names" do
    source = <<~RUBY
      Rails.application.routes.draw do
        concern :history do
          get "orders", to: "orders#index"
          post "orders", to: "orders#create"
        end
        resource :account, only: [], concerns: pages
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub("concerns: pages", "**routing_options")

    unnamed_concern = source.sub("concern :history", "concern history_name")

    assert_no_offense unnamed_concern.sub("concerns: pages", "concerns: :history")
    assert_offense unnamed_concern.sub("concerns: pages", "concerns: []"), count: 1
    assert_offense source.sub("concerns: pages", "concerns: false"), count: 1
  end

  test "follows fragments drawn from a concern that could run under a resource" do
    fragment = <<~RUBY
      get "orders", to: "orders#index"
      post "orders", to: "orders#create"
    RUBY
    files = {
      "config/routes.rb" => "Rails.application.routes.draw { draw :common; resource :account, concerns: :history }",
      "config/routes/common.rb" => "concern(history_name) { draw :orders }"
    }

    assert_no_offense fragment, file: "config/routes/orders.rb", project_sources: files
    assert_no_offense fragment, file: "config/routes/orders.rb", project_sources: files.merge(
      "config/routes.rb" => "Rails.application.routes.draw { draw :common; resource :account, concerns: names }"
    )
  end

  test "allows separate resources routes with options custom URLs and intervening routes" do
    assert_no_offense <<~RUBY
      Rails.application.routes.draw do
        resources :orders, only: %i[index create]
        get "invoices", to: "invoices#index"
        post "invoices", to: "invoices#create", constraints: inbound
        get "orders", to: "orders#index"
        get "up", to: "health#show"
        post "orders", to: "orders#create"
        get "receipts", to: "receipts#index"
        post "archive", to: "receipts#create"
      end
    RUBY
  end

  test "keeps route options passed through keyword splats" do
    assert_no_offense <<~RUBY
      Rails.application.routes.draw do
        get "/orders", to: "orders#index", **{ as: :pending_orders }
        post "/orders", to: "orders#create", **{ as: :submit_order }
      end
    RUBY
  end

  test "ignores method bodies and unrelated block names" do
    assert_no_offense <<~RUBY
      def example
        draw do
          get "orders", to: "orders#index"
          post "orders", to: "orders#create"
        end
      end

      Rails.application.routes.draw do
        arbitrary do
          get "orders", to: "orders#index"
          post "orders", to: "orders#create"
        end
      end
    RUBY
  end
  test "reports adjacent collection routes at the root of a route fragment" do
    assert_offense <<~RUBY, count: 1, file: "config/routes/orders.rb"
      post "orders", to: "orders#create"
      get "orders", to: "orders#index"
    RUBY
  end

  test "preserves helpers in a fragment drawn under a singular resource across files" do
    app_routes = <<~RUBY
      Rails.application.routes.draw do
        resource :account, only: [] do
          draw :account_pages
        end
        resource :profile, only: [] do
          draw :account_pages
        end
      end
    RUBY
    account_pages = 'draw "billing/order_pages"'
    files = { "config/routes.rb" => app_routes, "config/routes/account_pages.rb" => account_pages }
    path = "config/routes/billing/order_pages.rb"
    fragment = <<~RUBY
      constraints format: :json do
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY

    assert_no_offense fragment, file: path, project_sources: files
    assert_offense fragment, count: 1, file: path, project_sources: files.merge(
      "config/routes/account_pages.rb" => "resources(:shops) { #{account_pages} }"
    )
  end

  test "preserves explicit destinations inside a nested resource drawn from an overriding scope" do
    app_routes = <<~RUBY
      Rails.application.routes.draw do
        scope(action: :show) { draw :orders }
      end
    RUBY
    fragment = <<~RUBY
      resources :shops do
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY

    assert_no_offense fragment, file: "config/routes/orders.rb", project_sources: { "config/routes.rb" => app_routes }
    assert_offense fragment, count: 1, file: "config/routes/orders.rb",
      project_sources: { "config/routes.rb" => app_routes.sub("scope(action: :show) { draw :orders }", "draw :orders") }
  end

  test "keeps fragment routes when a dynamic draw can load the file in a singular resource" do
    create_file "config/routes.rb", <<~RUBY
      Rails.application.routes.draw do
        resource(:account) { draw fragment_name }
      end
    RUBY
    path = create_file "config/routes/orders.rb", <<~RUBY
      get "orders", to: "orders#index"
      post "orders", to: "orders#create"
    RUBY

    assert_no_offense File.read(path), file: path
  end

  test "keeps helpers in a routing concern defined in another file" do
    routes = <<~RUBY
      Rails.application.routes.draw do
        draw :common
        resource :account, only: [], concerns: :history
      end
    RUBY
    fragment = <<~RUBY
      concern :history do
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY
    path = "config/routes/common.rb"

    assert_no_offense fragment, file: path, project_sources: { "config/routes.rb" => routes }
    assert_no_offense fragment, file: project.path_of(path)
    assert_offense fragment, count: 1, file: path, project_sources: {
      "config/routes.rb" => routes.sub("resource :account", "resources :accounts")
    }

    assert_no_offense fragment, file: path, project_sources: {
      "config/routes.rb" => routes.sub("draw :common", "draw :shared").sub("concerns: :history", "concerns: :accounts"),
      "config/routes/shared.rb" => "concern(:accounts) { draw :common; concerns :history }"
    }
  end

  test "reports adjacent routes in Rails routing concerns and constraint blocks" do
    assert_offense <<~RUBY, count: 1
      Rails.application.routes.draw do
        concern :billing do
          constraints ->(request) { request.ssl? } do
            get "orders", to: "orders#index"
            post "orders", to: "orders#create"
          end
        end
      end
    RUBY
  end

  test "handles an incomplete concern while the route file is being edited" do
    assert_no_offense <<~RUBY
      Rails.application.routes.draw do
        concern do
        end
      end
    RUBY
  end

  test "ignores a draw call on an unrelated receiver" do
    assert_no_offense <<~RUBY
      diagram.draw do
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
      diagram.scope do
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY
  end
end

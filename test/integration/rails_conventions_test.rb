require "test_helper"
require "json"

class RailsConventionsTest < ActiveSupport::TestCase
  include TemporaryProject

  test "the shipped configuration checks eager loading everywhere outside models" do
    create_file ".rubocop.yml", <<~YAML
      plugins:
        - rubocop-callbacksystems

      AllCops:
        NewCops: enable
        SuggestExtensions: false
    YAML
    create_sources
    output, error, status = RuboCopCommand.new(project).run \
      "--only", "Callbacksystems/NoDirectEagerLoading", "--cache", "false", "--format", "json"

    assert_equal 1, status.exitstatus, "#{output}\n#{error}"
    assert_equal forbidden_paths.sort, offending_paths_in(output).sort
  end

  test "the shared preset inspects data changes and raw SQL across migration directories" do
    create_file ".rubocop.yml", "inherit_gem: { rubocop-callbacksystems: rubocop.yml }"
    create_file "config/database.yml", <<~YAML
      development:
        primary:
          adapter: sqlite3
          migrations_paths: db/changes
      test:
        adapter: mysql2
    YAML
    create_file "db/migrate/20260101000000_backfill_orders.rb", <<~RUBY
      class BackfillOrders < ActiveRecord::Migration[8.1]
        Order = Class.new(ActiveRecord::Base)

        def up
          execute <<~SQL.squish
            WITH affected AS (SELECT id FROM orders)
            UPDATE orders SET status = 'open' WHERE id IN (SELECT id FROM affected)
          SQL
          Order.where(status: nil).update_all(status: "open")
        end
      end
    RUBY
    create_file "app/models/customer.rb", "class Customer < ActiveRecord::Base; end"
    create_file "db/changes/20260101000000_backfill_customers.rb", <<~RUBY
      class BackfillCustomers < ActiveRecord::Migration[8.1]
        def up
          Customer.find(1).update!(open: true)
        end
      end
    RUBY
    create_file "db/migrate/archive/20260102000000_inspect_orders.rb", <<~RUBY
      class InspectOrders < ActiveRecord::Migration[8.1]
        def up
          execute "SELECT 1 # Example of an inline comment"
        end
      end
    RUBY
    output, error, status = RuboCopCommand.new(project).run \
      "--only", "Callbacksystems/NoDataChangesInSchemaMigrations", "--cache", "false", "--fail-level", "error"

    assert_equal 1, status.exitstatus, "#{output}\n#{error}"
    assert_empty error
    assert_equal 4, output.scan("bin/rails generate script NAME").size, output
    assert_equal 2, output.scan("This schema migration executes raw SQL").size, output
    assert_match(%r{db/changes/.*db/migrate/archive/}m, output)
  end

  test "controller action ordering converges without reordering ordinary classes in the same directory" do
    create_file ".rubocop.yml", "inherit_gem: { rubocop-callbacksystems: rubocop.yml }"
    controller = create_file "app/controllers/orders_controller.rb", <<~RUBY
      class OrdersController < ApplicationController
        def create
        end

        def index
        end
      end
    RUBY
    workflow = <<~RUBY
      class WorkflowController
        def create
          index
        end

        def index
        end
      end
    RUBY
    other = create_file("app/controllers/workflow_controller.rb", workflow)
    output, error, status = RuboCopCommand.new(project).run "-A", "--cache", "false", "--fail-level", "fatal"

    assert_predicate status, :success?, "#{output}\n#{error}"
    assert_no_match(%r{Rails/ActionOrder}, output)
    assert_equal workflow, File.read(other)
    assert_match(/def index\s+end\s+def create/, File.read(controller))
  end

  test "retains an explicit table name when an entry point loads the model before its base becomes abstract" do
    boot = create_file "boot.rb", <<~RUBY
      require "active_record"
      Kernel.load(File.join(__dir__, "app/models/order.rb"))
      puts Order.table_name
      require_relative "app/models/abstract_base"
      require_relative "app/models/order"
    RUBY
    create_file "app/models/order.rb", <<~RUBY
      require_relative "application_record"

      class Order < ApplicationRecord
        self.table_name = "orders"
      end
    RUBY
    base = create_file "app/models/application_record.rb", "class ApplicationRecord < ActiveRecord::Base; end\n"
    abstract = create_file "app/models/abstract_base.rb", "class ApplicationRecord; self.abstract_class = true; end\n"
    semantics = AutocorrectSemantics.for_file \
      RuboCop::Cop::Callbacksystems::RedundantTableNameAssignment, project, file: "app/models/order.rb",
      dependencies: [ boot, base, abstract ], entry: "boot.rb"
    failure = semantics.failure \
      expected: :no_offense, observation: AutocorrectSemantics::RubyFile::Result.new(0, "orders\n", "")

    assert_nil failure, failure
  end

  test "uses live route inflections in stdin and retains inflections from other files" do
    create_file ".rubocop.yml", "inherit_gem: { rubocop-callbacksystems: rubocop.yml }"
    create_file "Gemfile", "source \"https://rubygems.org\"\n"
    inflections = <<~RUBY
      ActiveSupport::Inflector.inflections { |inflect| inflect.irregular "order", "order_records" }
    RUBY
    routes = <<~RUBY
      Rails.application.routes.draw do
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY
    path = create_file "config/routes.rb", inflections + routes
    command = RuboCopCommand.new(project)
    options = [ "--only", "Callbacksystems/PreferResourcefulRoutes", "--cache", "false", "--stdin", path ]
    local = command.run(*options, stdin_data: routes)
    create_file "lib/custom_inflections.rb", inflections
    external = command.run(*options, stdin_data: routes)

    assert_equal 1, local.last.exitstatus, local.join("\n")
    assert_includes local.first, "Declare these collection routes together"
    assert_predicate external.last, :success?, external.join("\n")
  end

  test "keeps routes when the project index omits a valid Ruby file that customizes inflections" do
    create_file ".rubocop.yml", "inherit_gem: { rubocop-callbacksystems: rubocop.yml }"
    create_file "config/application.rb", 'require_relative "../lib/custom_inflections"'
    create_file "lib/custom_inflections.rb", <<~RUBY.b
      # encoding: ASCII-8BIT
      # \xFF
      ActiveSupport::Inflector.inflections { |inflect| inflect.uncountable "orders" }
    RUBY
    routes = <<~RUBY
      Rails.application.routes.draw do
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY
    path = create_file "config/routes.rb", routes
    command = RuboCopCommand.new(project)
    options = [ "--only", "Callbacksystems/PreferResourcefulRoutes", "--cache", "false" ]
    current = command.run(*options, path)
    dirty = command.run(*options, "--stdin", path, stdin_data: "#{routes}# editing\n")

    assert_predicate current.last, :success?, current.join("\n")
    assert_predicate dirty.last, :success?, dirty.join("\n")
  end

  test "retains external inflections for both saved routes and an unsaved buffer with a legacy encoding" do
    create_file ".rubocop.yml", "inherit_gem: { rubocop-callbacksystems: rubocop.yml }"
    create_file "lib/custom_inflections.rb", 'ActiveSupport::Inflector.inflections { it.uncountable "orders" }'
    routes = "# encoding: ISO-8859-1\n# caf\xE9\n".b + <<~RUBY
      Rails.application.routes.draw do
        get "orders", to: "orders#index"
        post "orders", to: "orders#create"
      end
    RUBY
    path = create_file "config/routes.rb", routes
    command = RuboCopCommand.new(project)
    options = [ "--only", "Callbacksystems/PreferResourcefulRoutes", "--cache", "false" ]
    saved = command.run(*options, path)
    buffer = command.run(*options, "--stdin", path, stdin_data: "#{routes}# unsaved\n")

    assert_predicate saved.last, :success?, saved.join("\n")
    assert_predicate buffer.last, :success?, buffer.join("\n")
  end

  private
    def create_sources
      forbidden_paths.each { create_file it, "User.includes(:posts).preload(:account).eager_load(:profile)\n" }
      create_file "app/models/user.rb", "scope :with_posts, -> { includes(:posts) }\n"
      create_file "engines/billing/app/models/concerns/billable.rb", "scope :with_account, -> { preload(:account) }\n"
    end

    def forbidden_paths
      %w[
        app/controllers/users_controller.rb
        app/helpers/users_helper.rb
        app/jobs/export_users_job.rb
        app/tools/user_export.rb
        arbitrary/nested/user_query.rb
        lib/user_query.rb
      ]
    end

    def offending_paths_in(output)
      JSON.parse(output).fetch("files").filter_map do |file|
        offenses = file.fetch("offenses")
        if offenses.any?
          assert_equal 3, offenses.size
          assert_equal [ "error" ], offenses.map { it.fetch("severity") }.uniq

          file.fetch("path")
        end
      end
    end
end

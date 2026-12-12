require_relative "../../../test_helper"

class NoDataChangesInSchemaMigrationsTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::NoDataChangesInSchemaMigrations

  test "leaves a class method that overrides migration execute with a service operation alone" do
    assert_no_offense <<~RUBY
      class AddStatus < ActiveRecord::Migration[8.1]
        def self.execute(operation)
          ExternalService.new.publish(operation)
        end

        def self.notify_migration
          migration = self
          migration.execute(:refresh_status)
        end
      end
    RUBY
  end

  test "leaves a connection on a record instance and on a namespaced alias alone" do
    assert_no_offense <<~RUBY, project_sources: {}
      class Delivery < ApplicationRecord
        def connection = ExternalService.new
      end

      module ImportService
        class Base
          def self.connection = ExternalService.new
        end
      end

      module Imports
        ActiveRecord = ImportService

        class AddStatus < ::ActiveRecord::Migration[8.1]
          def change
            ActiveRecord::Base.connection.execute(:refresh_status)
            Delivery.first.connection.execute(:refresh_status)
          end
        end
      end
    RUBY
  end

  test "leaves a namespaced class called ActiveRecord Base with a non database connection alone" do
    assert_no_offense <<~RUBY, project_sources: {}
      module Imports
        module ActiveRecord
          class Base
            def self.connection = ExternalService.new
          end
        end

        class AddStatus < ::ActiveRecord::Migration[8.1]
          def change
            ActiveRecord::Base.connection.execute(:refresh_status)
          end
        end
      end
    RUBY
  end

  test "reports batch writes passed as symbols and leaves in-memory array changes alone" do
    assert_offense <<~RUBY, count: 4
      class Order < ActiveRecord::Base; end

      class PurgeOrders < ActiveRecord::Migration[8.1]
        def up
          Order.find_each(&:destroy!)
          Order.in_batches(&:delete_all)
          Order.find_in_batches(&:clear)
          Order.in_batches.each_record(&:destroy!)
          Order.in_batches.each(&:delete_all)
        end
      end
    RUBY
  end

  test "reports prepared SQL on proven native adapters" do
    offenses = assert_offense <<~RUBY, count: 1
      class MarkPaid < ActiveRecord::Migration[8.1]
        def up
          adapter = connection.raw_connection
          adapter.prepare("UPDATE orders SET status = ?") { |statement| statement.execute("paid") }
          renderer.prepare("invoice")
        end
      end
    RUBY

    assert_equal "prepare", offenses.first.highlighted_area.source
    assert_includes offenses.first.message, "executes raw SQL"
  end

  test "reports writes after reflective record and connection selection" do
    assert_offense <<~RUBY, count: 4
      class Order < ActiveRecord::Base
        has_many :items
      end

      class BackfillOrders < ActiveRecord::Migration[8.1]
        def up
          Order.public_send(:find, 1).update!(active: true)
          Order.method(:where).call(active: true).update_all(active: false)
          Order.method(:first).call.public_send(:items).clear
          public_send(:connection).method(:pool).call.checkout.execute(statement)
          Order.public_send(:new).items = []
          Order.public_send(:find, [1, 2]).delete(other)
        end
      end
    RUBY
  end

  test "attributes implicit SQL only where the migration remains the receiver" do
    offenses = assert_offense <<~RUBY, count: 3
      module Inventory
        class BackfillOrders < ActiveRecord::Migration[8.1]
          def up
            adapter = connection
            renderer.instance_eval do
              execute("preview")
              connection.execute("preview")
              connection.raw_connection.exec("preview")
              ActiveRecord::Base.lease_connection.execute("SELECT 1")
              adapter.execute("SELECT 2")
            end

            [1].each { execute("SELECT 3") }
          end
        end
      end
    RUBY

    assert_equal %w[ execute execute execute ], offenses.map { it.highlighted_area.source }
  end

  test "allows list edits on arrays returned by record lookups" do
    assert_no_offense <<~RUBY
      class Order < ActiveRecord::Base; end

      class PlanOrders < ActiveRecord::Migration[8.1]
        def up
          orders = Order.find(Order.ids)
          orders.delete(Order.new)
        end
      end
    RUBY
  end

  test "allows a migration wrapper after its selector is changed by a capture or string mutation" do
    assert_no_offense <<~RUBY
      class Order < ActiveRecord::Base
        def self.preview = :preview
      end

      class PreviewOrder < ActiveRecord::Migration[8.1]
        def up
          selector = :create!
          /(?<selector>preview)/ =~ "preview"
          Order.public_send(selector)

          name = "create!"
          name.replace("preview")
          Order.public_send(name)
        end
      end
    RUBY
  end

  test "uses the value of a mutable selector when the migration lambda runs" do
    assert_no_offense <<~RUBY
      class Order < ActiveRecord::Base
        def self.preview = :preview
      end

      class PreviewOrder < ActiveRecord::Migration[8.1]
        def up
          selector = "create!"
          run = -> { Order.public_send(selector) }
          selector.replace("preview")
          run.call
        end
      end
    RUBY
  end

  test "distinguishes known new records from records that may have been persisted through an alias" do
    offenses = assert_offense <<~RUBY, count: 2
      class Order < ActiveRecord::Base
        has_many :items
      end

      class BackfillOrders < ActiveRecord::Migration[8.1]
        def change
          Order.new.items = []
          draft = Order.build
          draft.items = []

          order = Order.new
          saved = order
          order.save!
          saved.items = items
        end
      end
    RUBY

    assert_equal %w[ save! items ], offenses.map { it.location.source }
  end

  test "reports collection assignments and single-record finds with composite keys" do
    sources = { "app/models/order.rb" => <<~RUBY }
      class Order < ActiveRecord::Base
        self.primary_key = %i[ shop_id order_id ]
        has_many :items
      end
    RUBY

    offenses = assert_offense <<~RUBY, count: 3, project_sources: sources
      class BackfillOrders < ActiveRecord::Migration[8.1]
        def change
          key = [1, 2]
          keys = [[1, 2], [3, 4]]
          other_key = [3, 4]
          aliased_keys = [key, other_key]
          Order.find(key).delete
          Order.where(open: true).find(key).items = items
          Order.find(key).item_ids = ids
          Order.find(keys).delete(other)
          Order.find(aliased_keys).delete(other)
          Order.first.label = "temporary"
        end
      end
    RUBY

    assert_equal %w[ delete items item_ids ], offenses.map { it.highlighted_area.source }
  end

  test "recommends a Rails script for literal SQL and a bulk model operation" do
    offenses = assert_offense <<~RUBY, count: 2
      class Order < ApplicationRecord; end

      class BackfillOrders < ActiveRecord::Migration[8.1]
        def up
          execute <<~SQL
            UPDATE orders SET status = 'open'
          SQL
          Order.where(status: nil).update_all(status: "open")
        end
      end
    RUBY

    assert_includes offenses.first.message, "This schema migration executes raw SQL."
    assert_includes offenses.last.message, "This schema migration changes stored data."
    offenses.each do |offense|
      assert_includes offense.message, "bin/rails generate script NAME"
    end
  end

  test "reports raw SQL heredocs and dynamically generated statements" do
    offenses = assert_offense <<~RUBY, count: 4
      class BackfillOrders < ActiveRecord::Migration[8.1]
        def up
          execute <<~SQL
            WITH open_orders AS (SELECT id FROM orders WHERE status = 'open')
            UPDATE orders SET status = 'closed' WHERE id IN (SELECT id FROM open_orders)
          SQL
          execute <<~SQL.squish
            UPDATE orders
            SET status = 'closed'
          SQL
          execute <<~SQL
            WITH open_orders AS (SELECT id FROM orders WHERE status = 'open')
            SELECT id FROM open_orders
          SQL
          execute structure_statement.squish
        end
      end
    RUBY

    assert_equal [ 3, 7, 11, 15 ], offenses.map { it.location.line }
  end

  test "reports writes through Class.new model definitions and their associations" do
    assert_offense <<~RUBY, count: 2, project_sources: {}
      class BackfillOrders < ActiveRecord::Migration[8.1]
        Order = Class.new(ActiveRecord::Base) do
          self.table_name = "orders"
          has_many :lines
        end
        ArchivedOrder = ::Class.new(Order)

        def up
          ArchivedOrder.where(status: "open").update_all(status: "closed")
          ArchivedOrder.find(2).lines.clear
        end
      end
    RUBY
  end

  test "follows a record through a value yielding block" do
    assert_offense <<~RUBY, count: 2
      class Order < ApplicationRecord; end

      class BackfillOrders < ActiveRecord::Migration[8.1]
        def up
          Order.find(1).tap { |order| order.update!(open: true) }
          Order.find(1).then { |order| order.touch }
        end
      end
    RUBY
  end

  test "reports raw read queries and internal adapter and persistence writes" do
    offenses = assert_offense <<~RUBY, count: 5
      class Order < ApplicationRecord; end

      class BackfillOrders < ActiveRecord::Migration[8.1]
        def up
          connection.exec_insert_all("INSERT INTO orders (open) VALUES (TRUE)", "Backfill")
          connection.internal_exec_query("UPDATE orders SET open = TRUE")
          connection.raw_exec_query("DELETE FROM orders WHERE open = FALSE")
          connection.raw_exec_query("SELECT open FROM orders")
          Order._delete_record(id: stale_id)
        end
      end
    RUBY

    assert_equal %w[ exec_insert_all internal_exec_query raw_exec_query raw_exec_query _delete_record ],
      offenses.map { it.highlighted_area.source }
  end

  test "reports writes to individual records class operations and batches" do
    assert_offense <<~RUBY, count: 14
      class BackfillOrders < ::ActiveRecord::Migration[8.1]
        class Order < ActiveRecord::Base
          has_many :lines
        end

        def up
          order = Order.find(42)
          order.save!
          order&.update_attribute!(:status, "open")
          order.touch
          order.lines << Line.new
          order.lines.clear
          Order.create!(status: "open")
          Order.find_or_create_by!(number: 42)
          Order.insert!(number: 43)
          Order.upsert(number: 44)
          Order.where.missing(:lines).delete_by(status: "old")
          Order.find_each { |row| row.destroy! }
          Order.in_batches { |batch| batch.touch_all }
          Order.in_batches.delete_all
          Order.in_batches.each_record { |row| row.update_column(:status, "new") }
        end
      end
    RUBY
  end

  test "reports writes through an indexed model and Rails connection pool" do
    files = { "app/models/order.rb" => "class Order < ActiveRecord::Base; end" }

    assert_offense <<~RUBY, count: 7, file: "db/migrate/20261101000000_backfill_orders.rb", project_sources: files
      class BackfillOrders < ActiveRecord::Migration[8.1]
        def up
          Order.update(1, status: "open")
          connection.exec_update(statement, "Backfill")
          Order.connection.execute("/* backfill */ DELETE FROM orders")
          ActiveRecord::Base.with_connection do |adapter|
            adapter.exec_query("WITH old AS (SELECT id FROM orders) UPDATE orders SET status = 'open'")
          end
          ActiveRecord::Base.connection_pool.with_connection do |adapter|
            adapter.truncate(:drafts)
          end
          connection_pool.with_connection do |adapter|
            adapter.execute(Arel.sql("SELECT 1; INSERT INTO orders DEFAULT VALUES"))
          end
          truncate_tables(:drafts)
        end
      end
    RUBY
  end

  test "reports a record write through enum scopes on an indexed association" do
    sources = {
      "app/models/catalog.rb" => <<~RUBY,
        class Catalog < ApplicationRecord
          has_many :entries
        end
      RUBY
      "app/models/entry.rb" => <<~RUBY
        class Entry < ApplicationRecord
          FORMATS = { print: 0, digital: 1 }
          enum :format, FORMATS
          enum :audience, { public: 0, internal: 1 }
        end
      RUBY
    }

    offenses = assert_offense <<~RUBY, count: 1, project_sources: sources
      class SetEntryTitle < ActiveRecord::Migration[8.1]
        def up
          if (catalog = Catalog.find_by(title: "Science"))
            entry = catalog.entries.digital.internal.where(title: nil).first
            entry&.update_column(:title, "Untitled")
          end
        end
      end
    RUBY

    assert_equal "update_column", offenses.first.highlighted_area.source
  end

  test "reports a bulk write through a private migration helper and a model class method" do
    sources = {
      "app/models/book.rb" => <<~RUBY,
        class Book < ApplicationRecord
          class << self
            def available
              where.not(published_on: nil)
            end
          end
        end
      RUBY
      "test/support/rendering.rb" => <<~RUBY
        callback do
          destination.public_send(operation, argument)
        end
      RUBY
    }

    offenses = assert_offense <<~RUBY, count: 1, project_sources: sources
      class UpdateBookVisibility < ActiveRecord::Migration[8.1]
        def up
          say_with_time("Update books") { selected_books.update_all featured: true }
        end

        private
          def selected_books
            books = if genres
              Book.available.where(genre: genres)
            elsif include_every_genre?
              Book.available
            else
              Book.available.none
            end
            books
          end
      end
    RUBY

    assert_equal "update_all", offenses.first.highlighted_area.source
  end

  test "leaves writes on ambiguous helper results and on a rebound receiver alone" do
    assert_no_offense <<~RUBY
      class Book < ApplicationRecord
        has_many :chapters

        def self.unpublished = new

        def self.available
          return listing if offline?

          all
        end
      end

      class UpdateBookVisibility < ActiveRecord::Migration[8.1]
        def up
          unknown_books.update_all featured: true
          recursive_books.update_all featured: true
          Book.available.update_all featured: true
          Book.unpublished.chapters = []
          Book.all.to_a.available.update_all featured: true
          Book.first.chapters(importer).update_all featured: true
          importer.instance_exec { database_books.update_all featured: true }
        end

        private
          def unknown_books
            offline? ? listing : Book.all
          end

          def recursive_books
            selective? ? Book.all : recursive_books
          end

          def database_books
            Book.all
          end
      end
    RUBY
  end

  test "detects raw SQL on leased Rails connections and distinguishes unrelated adapters" do
    assert_offense <<~RUBY, count: 3
      class BackfillOrders < ActiveRecord::Migration[8.1]
        def up
          ActiveRecord::Base.lease_connection.execute("UPDATE orders SET closed = TRUE")

          adapter = ActiveRecord::Base.connection_pool.lease_connection
          adapter.exec_update("UPDATE orders SET closed = TRUE")

          Destination.lease_connection.execute("UPDATE orders SET closed = TRUE")
          ActiveRecord::Base.lease_connection.execute("SELECT * FROM orders")
        end
      end
    RUBY
  end

  test "allows reads in migrations and methods on other objects with matching names" do
    assert_no_offense <<~RUBY
      class Order < ApplicationRecord; end
      class BackfillOrders < ActiveRecord::Migration[8.1]
        def up
          Order.find(1)
          Order.find_or_initialize_by(number: 1)
          Order.new(status: "open")
          Order.find_each do |order|
            order.assign_attributes(status: "open")
            order.increment(:attempts)
          end
          Order.find([1, 2]).delete(other)
          Order.first(2).delete(other)
          OtherData.save!
          OtherData.find_by_sql("SELECT * FROM orders")
          other_connection.execute("DELETE FROM orders")
          other_connection.with_connection { |adapter| adapter.truncate(:orders) }
          with_connection { |unverified| unverified.truncate(:orders) }
          ActiveRecord::Base.with_connection do |adapter|
            adapter = other_connection
            adapter.truncate(:orders)
          end
        end
      end
    RUBY
  end

  test "checks statically assigned adapter and SQL aliases in a migration using a custom base" do
    assert_offense <<~RUBY, count: 1
      class ProjectMigration < ActiveRecord::Migration[8.0]; end

      class BackfillOrders < ProjectMigration
        def up
          adapter = connection
          sql = "SELECT 'UPDATE'; DELETE FROM orders WHERE id < 10"
          adapter.execute(sql)
        end
      end
    RUBY
  end

  test "reports writes via singular associations and Active Storage attachments" do
    assert_offense <<~RUBY, count: 3
      class BackfillInvoices < ActiveRecord::Migration[8.1]
        class Order < ActiveRecord::Base
          belongs_to :customer
          has_one_attached :invoice
        end

        def up
          order = Order.first
          order.customer.update!(status: "open")
          order.invoice.attach(blob)
          order.invoice.purge_later
          order.invoice.attached?
          order.title.detach
        end
      end
    RUBY
  end

  test "allows schema DSL operations and reports direct execution of DDL" do
    offenses = assert_offense <<~RUBY, count: 1
      class AddStatus < ActiveRecord::Migration[8.1]
        def change
          execute "ALTER TABLE orders ADD COLUMN status VARCHAR(32)"
          add_column :orders, :status, :string
          add_check_constraint :orders, "price >= 0"
        end
      end

      class Cleanup
        def run
          Order.delete_all
        end
      end
    RUBY

    assert_equal "execute", offenses.first.highlighted_area.source
    assert_includes offenses.first.message, "Use the Rails schema DSL"
  end

  test "allows SQL outside a migration and unrelated methods with matching names" do
    assert_no_offense <<~RUBY
      execute "UPDATE table SET status = 'pending'"

      class AddStatus < ActiveRecord::Migration[8.1]
        def change
          execute
          select([input])
          query(:status)
          ruby_helper.delete_all
          delete_all
        end

        def execute = nil
        def query(column) = column
      end

      class Standalone
        def update
          execute "DELETE FROM orders"
        end
      end

      module SQL
        execute "INSERT INTO logs VALUES (1)"
      end

      module LocalTool
        module ActiveRecord
          class Migration; end
        end

        class Job < ActiveRecord::Migration
          def up
            execute "a local command"
          end
        end
      end
    RUBY
  end

  test "leaves an execute call that resolves to an alias of a Ruby method" do
    source = <<~RUBY
      class AddStatus < ActiveRecord::Migration[8.1]
        def announce(command)
          say command
        end

        alias execute announce

        def change
          execute "ALTER TABLE orders ADD COLUMN status VARCHAR(32)"
        end
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_offense source.sub("alias execute announce", "alias announce_change announce"), count: 1
  end

  test "leaves execution routed to a dynamically defined instance method alone" do
    assert_no_offense <<~RUBY, project_sources: {}
      class AddStatus < ActiveRecord::Migration[8.1]
        define_method(:execute) do |step|
          @monitoring_note = step
        end

        def change
          execute "publish completion to maintenance"
        end
      end
    RUBY
  end

  test "leaves operations dispatched to a custom non-adapter connection or migration strategy alone" do
    assert_no_offense <<~RUBY, project_sources: {}
      class PlanRecorder
        def execute(step) = step.to_sym
        def exec(step) = step.to_sym
        def raw_connection = self
      end

      class PlanMigration < ActiveRecord::Migration[8.1]
        def connection = PlanRecorder.new

        def execute(step) = super(step)

        def change
          execute("announce the plan")
          connection.execute("capture the plan")
          connection.raw_connection.exec("publish the plan")
        end
      end

      class CaptureMigration < ActiveRecord::Migration[8.1]
        def execution_strategy = PlanRecorder.new
        def change = execute("capture the plan")
      end

      class ConfigurationMigration < ActiveRecord::Migration[8.1]
        def self.connection = PlanRecorder.new
        def self.capture = connection.execute("capture the configuration")
      end
    RUBY
  end

  test "preserves adapter provenance when connection returns super through wrappers" do
    source = <<~RUBY
      class PlanMigration < LoggedMigration
        include ConnectionObserver

        def change
          execute("ALTER TABLE orders ADD COLUMN status VARCHAR(32)")
          connection.execute("ALTER TABLE orders ADD COLUMN reference VARCHAR(32)")
        end
      end
    RUBY
    wrappers = <<~RUBY
      class LoggedMigration < ActiveRecord::Migration[8.1]
        def connection
          return super()
        end
      end

      module ConnectionObserver
        def connection
          @connection_reads = (@connection_reads || 0) + 1
          super
        end
      end
    RUBY
    offenses = assert_offense source, count: 2, project_sources: { "lib/migration_wrappers.rb" => wrappers }

    assert_equal %w[ execute execute ], offenses.map { it.highlighted_area.source }
    assert_no_offense source, project_sources: {
      "lib/migration_wrappers.rb" => wrappers.sub("return super()", "return capture_plan if preview?; super()")
    }
  end

  test "preserves an adapter result across ensure and respects a return from cleanup" do
    source = <<~RUBY
      class PlanMigration < ActiveRecord::Migration[8.1]
        def connection
          super
        ensure
          @connection_reads = (@connection_reads || 0) + 1
        end

        def change
          connection.execute("ALTER TABLE orders ADD COLUMN status VARCHAR(32)")
        end
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("@connection_reads = (@connection_reads || 0) + 1", "return plan_recorder")
    assert_no_offense source.sub("@connection_reads = (@connection_reads || 0) + 1", "return")
    assert_offense source.sub("    super\n", "    plan_recorder\n")
      .sub("@connection_reads = (@connection_reads || 0) + 1", "return super()"), count: 1
  end

  test "resolves arguments passed through mixin super calls before attributing SQL to the adapter" do
    source = <<~RUBY
      module PreviewSQL
        def execute(statement, dry_run: false)
          return :preview if dry_run

          super(statement)
        end
      end

      module ExecutionOptions
        def execute(statement, preview: false)
          super(statement, dry_run: preview)
        end
      end

      class PlanMigration < ActiveRecord::Migration[8.1]
        include PreviewSQL
        prepend ExecutionOptions

        def change
          execute("ALTER TABLE orders ADD COLUMN status VARCHAR(32)", preview: true)
        end
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_offense source.sub("preview: true", "preview: false"), count: 1, project_sources: {}
    rebound = "preview_object.instance_eval { super(statement) }"

    assert_no_offense source.sub("super(statement, dry_run: preview)", rebound), project_sources: {}
    assert_no_offense source.sub("super(statement, dry_run: preview)", "statement = preview_statement; super"),
      project_sources: {}
  end

  test "does not assume an adapter through connection overrides without a proven returned super" do
    source = <<~RUBY
      class PlanMigration < ActiveRecord::Migration[8.1]
        CONNECTION_DEFINITION

        def change
          execute("publish the plan")
        end
      end
    RUBY
    [
      "def connection; end",
      "def connection(role) = super",
      "def connection(role = :writer) = super",
      "def connection = super(:writer)",
      "def connection; super; PlanRecorder.new; end"
    ].each do |definition|
      assert_no_offense source.sub("CONNECTION_DEFINITION", definition), project_sources: {}
    end
  end

  test "preserves a preview keyword through anonymous super forwarding" do
    source = <<~RUBY
      module PreviewSQL
        def execute(statement, dry_run: false)
          return :preview if dry_run

          super(statement)
        end
      end

      module TransparentSQL
        def execute(*, **)
          super(*, **)
        end
      end

      class PlanMigration < ActiveRecord::Migration[8.1]
        include PreviewSQL
        prepend TransparentSQL

        def change
          execute("ALTER TABLE orders ADD COLUMN status VARCHAR(32)", dry_run: true)
        end
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_offense source.sub("dry_run: true", "dry_run: false"), count: 1, project_sources: {}
  end

  test "preserves the statement through named rest forwarding between migration overrides" do
    source = <<~RUBY
      module PreviewSQL
        def execute(statement, dry_run: false)
          return :preview if statement == :preview
          return :preview if dry_run

          super(statement)
        end
      end

      module TransparentSQL
        def execute(*arguments, **options)
          super(*arguments, **options)
        end
      end

      class AddStatus < ActiveRecord::Migration[8.1]
        prepend PreviewSQL
        prepend TransparentSQL

        def change
          execute(:preview)
        end
      end
    RUBY
    sql = source.sub("execute(:preview)", 'execute("ALTER TABLE orders ADD COLUMN status VARCHAR(32)", dry_run: false)')

    assert_no_offense source, project_sources: {}
    assert_no_offense sql.sub('VARCHAR(32)", dry_run: false)', 'VARCHAR(32)", dry_run: true)'), project_sources: {}
    assert_offense sql, count: 1, project_sources: {}
  end

  test "reports SQL delegated by included or prepended methods through the effective migration lookup" do
    source = <<~RUBY
      class AddStatus < ActiveRecord::Migration[8.1]
        include Instrumentation
        prepend QuietMode

        def change
          execute("ALTER TABLE orders ADD COLUMN status VARCHAR(32)")
        end
      end
    RUBY
    modules = <<~RUBY
      module Instrumentation
        def execute(statement)
          suppress_messages { super(statement) }
        end
      end

      module QuietMode
        def execute(statement) = super
      end
    RUBY
    project_sources = { "lib/migration_wrappers.rb" => modules }
    offenses = assert_offense source, project_sources:, count: 1

    assert_equal "execute", offenses.first.highlighted_area.source
    assert_no_offense source, project_sources: {
      "lib/migration_wrappers.rb" => modules.sub("super(statement)", "statement")
    }
  end

  test "reports a migration method forwarding raw SQL or data edits to the adapter with super" do
    offenses = assert_offense <<~RUBY, count: 2, project_sources: {}
      class AddStatus < ActiveRecord::Migration[8.1]
        def execute(statement)
          suppress_messages { super }
        end

        def truncate(table_name)
          super(table_name)
        end

        def change
          execute "ALTER TABLE orders ADD COLUMN status VARCHAR(32)"
          truncate :orders
        end
      end
    RUBY

    assert_equal %w[ super super ], offenses.map { it.highlighted_area.source }
    assert_includes offenses.first.message, "executes raw SQL"
    assert_includes offenses.last.message, "changes stored data"
  end

  test "leaves super dispatch to another Ruby method and to a class superclass method alone" do
    assert_no_offense <<~RUBY, project_sources: {}
      class LocalTool
        def execute(operation)
          super(operation)
        end
      end

      class QuietMigration < ActiveRecord::Migration[8.1]
        def execute(statement)
          @monitoring_note = statement
        end
      end

      class AddStatus < QuietMigration
        def execute(statement)
          super(statement)
        end

        def self.execute(statement)
          super(statement)
        end

        def change
          execute "publish completion to maintenance"
        end
      end
    RUBY
  end

  test "leaves a Kernel select, explicit argument-free super and unproven dynamic receiver alone" do
    assert_no_offense <<~RUBY, project_sources: {}
      class QuietMigration < ActiveRecord::Migration[8.1]
        define_method(:receive) { super }

        def select(sockets) = super(sockets)
        def execute = super()
        def insert(&operation) = super

        def raw_execute(statement)
          command_executor.instance_eval { super(statement) }
        end
      end
    RUBY
  end

  test "reports raw SQL through checked-out adapters and native clients" do
    offenses = assert_offense <<~RUBY, count: 3
      class BackfillOrders < ActiveRecord::Migration[8.1]
        def up
          pool = ActiveRecord::Base.connection_pool
          adapter = pool.checkout(1)
          adapter.execute(statement)
          connection.raw_connection.exec(statement)
          driver = adapter.raw_connection
          driver.exec_params(statement, values)
          connector.raw_connection.exec(statement)
          frontend.connection_pool.checkout.execute(command)
          adapter.exec(command)
          exec(command)
        end
      end
    RUBY

    assert_equal %w[ execute exec exec_params ], offenses.map { it.highlighted_area.source }
  end

  test "reports SQL through reflective calls and pools read from adapters" do
    offenses = assert_offense <<~RUBY, count: 4
      class BackfillOrders < ActiveRecord::Migration[8.1]
        def up
          selector = :execute
          connection.public_send(selector, statement)
          execute = connection.method(:execute)
          execute.call(statement)
          adapter = connection.pool.checkout
          adapter.execute(statement)
          adapter.raw_connection.method(:exec).call(statement)
          utility.public_send(:execute, statement)
          utility.pool.checkout.execute(statement)
        end
      end
    RUBY

    assert offenses.all? { it.message.include?("executes raw SQL") }
  end

  test "reports direct SQL through Rails model finders and connection query methods" do
    offenses = assert_offense <<~'RUBY', count: 7
      class Order < ActiveRecord::Base; end

      class BackfillOrders < ActiveRecord::Migration[8.1]
        def up
          Order.find_by_sql(statement)
          Order.async_count_by_sql(statement)
          connection.select_all(statement)
          connection.query(statement)
          connection.raw_execute(statement)
          connection.explain(statement)
          execute "#{command} orders"
        end
      end

      class Generated < factory.current_migration
        execute "UPDATE table SET changed = TRUE"
      end
    RUBY

    assert_equal %w[ find_by_sql async_count_by_sql select_all query raw_execute explain execute ],
      offenses.map { it.highlighted_area.source }
  end
end

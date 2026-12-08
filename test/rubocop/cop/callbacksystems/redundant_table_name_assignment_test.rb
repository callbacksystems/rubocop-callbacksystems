require_relative "../../../test_helper"

class RedundantTableNameAssignmentTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::RedundantTableNameAssignment

  test "external_dependency_checksum changes when an initializer is added or edited" do
    config = RuboCop::Config.new({}, project.path_of(".rubocop.yml"))
    original = self.class.cop_class.new(config).external_dependency_checksum

    create_file "config/initializers/tables.rb", 'ActiveRecord::Base.table_name_prefix = "tenant_"'
    with_prefix = self.class.cop_class.new(config).external_dependency_checksum

    create_file "config/initializers/tables.rb", 'ActiveRecord::Base.table_name_prefix = "audit_"'

    assert_not_equal original, with_prefix
    assert_not_equal with_prefix, self.class.cop_class.new(config).external_dependency_checksum
  end

  test "resolves naming methods in an indexed concern" do
    concern = <<~RUBY
      module Billing
        extend ActiveSupport::Concern

        class_methods do
          def table_name_prefix = "billing_"
        end
      end
    RUBY

    assert_no_offense <<~RUBY, project_sources: { "app/models/concerns/billing.rb" => concern }
      class Document < ApplicationRecord
        include Billing
        self.table_name = "documents"
      end
    RUBY
  end

  test "allows a table override when a concern or extension customizes the inferred name" do
    assert_no_offense <<~RUBY
      module BillingTableNames
        extend ActiveSupport::Concern

        class_methods do
          def table_name_prefix = "billing_"
        end
      end

      module AuditTableNames
        def table_name_suffix = "_audit"
      end

      module LegacyTableNames
        extend ActiveSupport::Concern

        included do
          self.table_name_prefix = "legacy_"
        end
      end

      class Document < ActiveRecord::Base
        include BillingTableNames
        self.table_name = "documents"
      end

      class Account < ActiveRecord::Base
        extend AuditTableNames
        self.table_name = "accounts"
      end

      class Report < ActiveRecord::Base
        include LegacyTableNames
        self.table_name = "reports"
      end
    RUBY
  end

  test "reports an inferred table on a root model" do
    assert_offense <<~RUBY, count: 1
      class Order < ApplicationRecord
        self.table_name = "orders"
      end
    RUBY
  end

  test "keeps explicit tables on abstract classes while checking concrete models" do
    offenses = assert_offense <<~RUBY, count: 1
      class EventsRecord < ActiveRecord::Base
        self.abstract_class = true
        self.table_name = "events_records"
      end

      class Import < EventsRecord
      end

      class ApplicationRecord < ActiveRecord::Base
        primary_abstract_class
        self.table_name = "application_records"
      end

      class ConcreteRecord < ActiveRecord::Base
        self.abstract_class = false
        self.table_name = "concrete_records"
      end
    RUBY

    assert_equal 'self.table_name = "concrete_records"', offenses.first.highlighted_area.source
  end

  test "keeps the table name when a custom model name changes the inferred table" do
    assert_no_offense <<~RUBY
      class Order < ActiveRecord::Base
        def self.model_name = ActiveModel::Name.new(self, nil, "ImportedOrder")
        self.table_name = "orders"
      end
    RUBY
  end

  test "keeps an assignment that invokes a customized table name writer" do
    assert_no_offense <<~RUBY
      class Order < ActiveRecord::Base
        def self.table_name=(name)
          TableRegistry.register(self, name)
          super
        end

        self.table_name = "orders"
      end
    RUBY
  end

  test "keeps explicit table names when app code changes the framework naming method" do
    source = <<~RUBY
      class Order < ActiveRecord::Base
        self.table_name = "orders"
      end
    RUBY
    hook = <<~RUBY
      ActiveSupport.on_load(:active_record) do
        def self.table_name_prefix = "tenant_"
      end
    RUBY
    reopening = <<~RUBY
      class ActiveRecord::Base
        def self.table_name_suffix = "_historical"
      end
    RUBY

    assert_no_offense "#{hook}\n#{source}"
    assert_no_offense source, project_sources: { "lib/tenant_tables.rb" => hook }
    assert_no_offense source, project_sources: { "lib/framework_tables.rb" => reopening }
    assert_offense source, count: 1, project_sources: {}
  end

  test "keeps a table name when a singleton method changes the prefix" do
    assert_no_offense <<~RUBY, project_sources: {}
      class Document < ActiveRecord::Base
        define_singleton_method(:table_name_prefix) { "billing_" }
        self.table_name = "documents"
      end
    RUBY
  end

  test "keeps a table name when a guarded singleton definition can change its prefix" do
    source = <<~RUBY
      class Document < ActiveRecord::Base
        if account_partition?
          def self.table_name_prefix = "billing_"
        end

        self.table_name = "documents"
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_offense source.sub("account_partition?", "false"), count: 1, project_sources: {}
  end

  test "allows a table override when a mixin in the singleton class customizes the inferred name" do
    assert_no_offense <<~RUBY
      module TableNames
        def table_name_prefix = "billing_"
      end

      class Document < ActiveRecord::Base
        class << self
          include TableNames
        end

        self.table_name = "documents"
      end
    RUBY
  end

  test "allows explicit legacy names and nested inflections" do
    assert_no_offense <<~RUBY
      class Order < ApplicationRecord
        self.table_name = "historic_orders"
      end

      class Billing::Order < ApplicationRecord
        self.table_name = "orders"
      end

      class ImportedRows
        self.table_name = "imported_rows"
      end
    RUBY
  end

  test "leaves implicit receivers short names and names computed at runtime alone" do
    assert_no_offense <<~RUBY
      class Order < ApplicationRecord
        table_name "orders"
        self.table_name = registry.name_for(self)
      end
    RUBY
  end

  test "keeps explicit names when Rails table naming has been overridden" do
    files = { "app/models/application_record.rb" => <<~RUBY }
      class ApplicationRecord < ActiveRecord::Base
        primary_abstract_class

        def self.table_name_prefix = "audited_"
      end
    RUBY

    assert_no_offense <<~RUBY, project_sources: files
      class Order < ApplicationRecord
        self.table_name = "orders"
      end

      class Ticket < ActiveRecord::Base
        self.pluralize_table_names = false
        self.table_name = "tickets"
      end
    RUBY
  end

  test "keeps repeated assignments and explicit names inherited from parent models" do
    assert_no_offense <<~RUBY
      class ApplicationRecord < ActiveRecord::Base
        self.table_name = "events"
      end

      class Order < ApplicationRecord
        self.table_name = "orders"
      end

      class Ticket < ActiveRecord::Base
        self.table_name = "legacy_tickets"
        self.table_name = "tickets"
      end
    RUBY
  end

  test "keeps an explicit STI table when the application base is concrete" do
    assert_no_offense <<~RUBY
      class ApplicationRecord < ActiveRecord::Base
      end

      class Order < ApplicationRecord
        self.table_name = "orders"
      end
    RUBY
  end

  test "keeps an explicit table when the Rails base is configured outside the class" do
    assert_no_offense <<~RUBY
      ActiveRecord::Base.table_name_prefix = "tenant_"

      class Order < ActiveRecord::Base
        self.table_name = "orders"
      end
    RUBY
  end

  test "reads global table naming settings from indexed initializers" do
    sources = {
      "config/initializers/table_names.rb" => 'Rails.application.config.active_record.table_name_suffix = "_audit"'
    }

    assert_no_offense <<~RUBY, project_sources: sources
      class Order < ApplicationRecord
        self.table_name = "orders"
      end
    RUBY
  end

  test "applies external naming settings only to the configured model's hierarchy" do
    sources = {
      "app/models/application_record.rb" => "class ApplicationRecord < ActiveRecord::Base; primary_abstract_class; end",
      "config/initializers/tables.rb" => 'ApplicationRecord.table_name_prefix = "tenant_"'
    }

    offenses = assert_offense <<~RUBY, count: 1, project_sources: sources
      class Order < ApplicationRecord
        self.table_name = "orders"
      end

      class Ticket < ActiveRecord::Base
        self.table_name = "tickets"
      end
    RUBY

    assert_equal 'self.table_name = "tickets"', offenses.first.highlighted_area.source
  end

  test "keeps a table name when an excluded initializer reopens the abstract model" do
    sources = {
      "app/models/application_record.rb" => "class ApplicationRecord < ActiveRecord::Base; primary_abstract_class; end",
      "config/initializers/tables.rb" => <<~RUBY
        class ApplicationRecord
          self.table_name_prefix = "tenant_"
        end
      RUBY
    }

    offenses = assert_offense <<~RUBY, count: 1, project_sources: sources
      class Order < ApplicationRecord
        self.table_name = "orders"
      end

      class Ticket < ActiveRecord::Base
        self.table_name = "tickets"
      end
    RUBY

    assert_equal 'self.table_name = "tickets"', offenses.first.highlighted_area.source
  end

  test "respects table inflections registered in an excluded initializer" do
    sources = {
      "config/initializers/inflections.rb" => <<~RUBY
        Inflector = ::ActiveSupport::Inflector
        Inflector.inflections(:en) do |inflect|
          inflect.irregular "person", "peeps"
        end
      RUBY
    }

    assert_no_offense <<~RUBY, project_sources: sources
      class Person < ActiveRecord::Base
        self.table_name = "people"
      end
    RUBY
  end

  test "keeps an explicit table when the abstract application base inherits a concrete table" do
    assert_no_offense <<~RUBY
      class LegacyRecord < ActiveRecord::Base
      end

      class ApplicationRecord < LegacyRecord
        primary_abstract_class
      end

      class Order < ApplicationRecord
        self.table_name = "orders"
      end
    RUBY
  end

  test "uses the abstract base only if it is already abstract when the model loads" do
    assert_no_offense <<~RUBY
      class ApplicationRecord < ActiveRecord::Base
      end

      class Order < ApplicationRecord
        self.table_name = "orders"
      end

      class ApplicationRecord
        self.abstract_class = true
      end
    RUBY

    assert_offense <<~RUBY, count: 1
      class ApplicationRecord < ActiveRecord::Base
        self.abstract_class = true
      end

      class Order < ApplicationRecord
        self.table_name = "orders"
      end
    RUBY
  end

  test "reports an inferred table when its indexed superclass declares itself abstract" do
    sources = {
      "app/models/application_record.rb" => "class ApplicationRecord < ActiveRecord::Base; primary_abstract_class; end"
    }

    assert_offense <<~RUBY, count: 1, project_sources: sources
      class Order < ApplicationRecord
        self.table_name = "orders"
      end
    RUBY
  end

  test "keeps the explicit table when a reachable write makes the application base concrete" do
    source = <<~RUBY
      class ApplicationRecord < ActiveRecord::Base
        self.abstract_class = true
        self.abstract_class = false if flag
      end

      class Order < ApplicationRecord
        self.table_name = "orders"
      end
    RUBY

    assert_no_offense source.sub("if flag", "if true"), project_sources: {}
    assert_no_offense source, project_sources: {}
    assert_offense source.sub("if flag", "if false"), count: 1, project_sources: {}
  end

  test "resolves named and aliased receivers when a write makes the base concrete" do
    source = <<~RUBY
      class ApplicationRecord < ActiveRecord::Base
        self.abstract_class = true
        target = ApplicationRecord
        target.abstract_class = false
      end

      class SpecialEvent < ApplicationRecord
        self.table_name = "special_events"
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_no_offense source.sub("target.abstract_class", "ApplicationRecord.abstract_class"), project_sources: {}
    assert_offense source.sub("target = ApplicationRecord", "target = OtherRecord"), count: 1, project_sources: {}
  end

  test "keeps a table assignment when a local alias changes the table prefix" do
    assert_no_offense <<~RUBY, project_sources: {}
      class Order < ActiveRecord::Base
        record = self
        record.table_name_prefix = "historical_"
        self.table_name = "orders"
      end
    RUBY
  end

  test "keeps a table assignment when a Rails load hook changes the prefix through a self alias" do
    sources = {
      "config/initializers/legacy_tables.rb" => <<~RUBY
        ActiveSupport.on_load(:active_record) do
          base = self
          base.table_name_prefix = "historical_"
        end
      RUBY
    }

    assert_no_offense <<~RUBY, file: "app/models/order.rb", project_sources: sources
      class Order < ActiveRecord::Base
        self.table_name = "orders"
      end
    RUBY
  end

  test "keeps the explicit table when an external write makes the application base concrete" do
    sources = {
      "app/models/application_record.rb" => <<~RUBY,
        class ApplicationRecord < ActiveRecord::Base
          self.abstract_class = true
        end
      RUBY
      "lib/concrete_record.rb" => "ApplicationRecord.abstract_class = false"
    }

    assert_no_offense <<~RUBY, file: "app/models/special_event.rb", project_sources: sources
      require_relative "application_record"
      require_relative "../../lib/concrete_record"

      class SpecialEvent < ApplicationRecord
        self.table_name = "special_events"
      end
    RUBY
  end

  test "follows explicit load order when a reopening declares the base abstract" do
    sources = {
      "app/models/application_record.rb" => "class ApplicationRecord < ActiveRecord::Base; end",
      "app/models/abstract_base.rb" => "class ApplicationRecord; self.abstract_class = true; end"
    }
    file = "app/models/order.rb"
    model = <<~RUBY
      class Order < ApplicationRecord
        self.table_name = "orders"
      end
    RUBY

    assert_no_offense <<~RUBY, file:, project_sources: sources
      require_relative "application_record"
      #{model}
      require_relative "abstract_base"
    RUBY

    assert_offense <<~RUBY, count: 1, file:, project_sources: sources
      require_relative "application_record"
      require_relative "abstract_base"
      #{model}
    RUBY
  end

  test "keeps the explicit table when boot can load the model before a reopening" do
    sources = {
      "app/models/application_record.rb" => "class ApplicationRecord < ActiveRecord::Base; end",
      "app/models/abstract_base.rb" => "class ApplicationRecord; self.abstract_class = true; end",
      "boot.rb" => <<~RUBY
        Loader = ::Kernel
        Loader.load(File.join(__dir__, "app/models/order.rb"))
        require_relative "app/models/abstract_base"
        require_relative "app/models/order"
      RUBY
    }

    assert_no_offense <<~RUBY, file: "app/models/order.rb", project_sources: sources
      require_relative "application_record"

      class Order < ApplicationRecord
        self.table_name = "orders"
      end
    RUBY
  end

  test "keeps the explicit table when boot invokes a qualified preloader before a reopening" do
    sources = {
      "app/models/application_record.rb" => "class ApplicationRecord < ActiveRecord::Base; end",
      "app/models/abstract_base.rb" => "class ApplicationRecord; self.abstract_class = true; end",
      "boot.rb" => <<~RUBY
        module EarlyLoader
          def self.read(file)
            Kernel.load(file)
          end
        end
        EarlyLoader.read(File.join(__dir__, "app/models/order.rb"))
        require_relative "app/models/abstract_base"
        require_relative "app/models/order"
      RUBY
    }

    assert_no_offense <<~RUBY, file: "app/models/order.rb", project_sources: sources
      require_relative "application_record"

      class Order < ApplicationRecord
        self.table_name = "orders"
      end
    RUBY
  end

  test "keeps the explicit name when the abstract parent customizes model inheritance" do
    base = <<~RUBY
      class ApplicationRecord < ActiveRecord::Base
        primary_abstract_class

        def self.inherited(subclass)
          super
          subclass.table_name_prefix = "tenant_"
        end
      end
    RUBY
    model = <<~RUBY
      class Order < ApplicationRecord
        self.table_name = "orders"
      end
    RUBY

    assert_no_offense base + model
    assert_no_offense model, project_sources: { "app/models/application_record.rb" => base }
    assert_offense base.sub("self.inherited", "self.customize") + model, count: 1
  end

  test "only considers a model's own inherited hook for its descendants" do
    assert_offense <<~RUBY, count: 1
      class Order < ActiveRecord::Base
        self.table_name = "orders"

        def self.inherited(subclass)
          super
          subclass.table_name_prefix = "tenant_"
        end
      end
    RUBY
  end

  test "keeps the explicit name when another assignment can run before it" do
    source = <<~RUBY
      class Order < ActiveRecord::Base
        self.table_name = "archived_orders" if archive_enabled?
        self.table_name = "orders"
      end
    RUBY
    writer = 'self.table_name = "archived_orders"'
    rebound = source.sub(writer, "Other.instance_eval { #{writer} }")

    assert_no_offense source, project_sources: {}
    assert_no_offense source.sub("self.table_name = \"archived", "Order.table_name = \"archived")
    assert_offense source.sub("if archive_enabled?", "if false"), count: 1
    assert_offense source.sub("self.table_name = \"archived", "Other.table_name = \"archived"), count: 1
    assert_offense rebound, count: 1
  end

  test "keeps explicit naming when a guarded singleton mixin can alter the default" do
    source = <<~RUBY
      module TenantNames
        def table_name_prefix = "tenant_"
      end

      class Order < ActiveRecord::Base
        class << self
          prepend TenantNames if archive_enabled?
        end
        self.table_name = "orders"
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_no_offense source.sub("prepend TenantNames", "public_send(:prepend, TenantNames)")
    assert_offense source.sub("if archive_enabled?", "if false"), count: 1
    assert_offense source.sub("prepend TenantNames", "other.prepend(TenantNames)"), count: 1
  end
end

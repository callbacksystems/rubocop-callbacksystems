require "test_helper"

class RuboCop::Callbacksystems::Rails::TableNamingTest < HelpersTestCase
  include TemporaryProject

  test "abstract_class_write? identifies a class attribute writer with an argument" do
    source = processed_source("self.abstract_class = false; public_send(:abstract_class=); private").ast
    invocations = source.children.map { RuboCop::Callbacksystems::Methods::ReflectiveCall.new(it) }
    naming = RuboCop::Callbacksystems::Rails::TableNaming

    assert_equal [ true, false, false ], invocations.map { naming.abstract_class_write?(it) }
  end

  test "receivers reads assignments to the Rails base and to application configuration" do
    assert customization_in?('::ActiveRecord::Base.table_name_prefix = "tenant_"')
    assert customization_in?('class ActiveRecord::Base; self.table_name_suffix = "_audit"; end')
    assert customization_in?("Rails.application.config.active_record.pluralize_table_names = false")
    assert customization_in?('config.active_record.table_name_suffix = "_audit"')
  end

  test "receivers keeps ordinary models separate from the Rails base" do
    assert_not customization_in?('Order.table_name_prefix = "historic_"')
    assert_not customization_in?('class Order; self.table_name_suffix = "_audit"; end')
    assert_not customization_in?('tool.application.config.active_record.table_name_suffix = "_audit"')
    assert_not customization_in?('active_record.table_name_suffix = "_audit"')
    assert_not customization_in?('self.table_name_suffix = "_audit"')
  end

  test "receivers names the application model with an external setting" do
    source = processed_source('ApplicationRecord.table_name_prefix = "tenant_"').ast
    reader = table_naming_at(source)

    assert_equal Set["ApplicationRecord"], reader.receivers
  end

  test "receivers tracks the class body and skips assignments to a rebound self" do
    source = processed_source <<~RUBY
      class ApplicationRecord
        self.table_name_prefix = "tenant_"
      end

      class Invoice
        def change_prefix
          self.table_name_prefix = "temporary_"
        end

        class << self
          self.table_name_prefix = "singleton_"
        end
      end
    RUBY
    reader = table_naming_at(source.ast)

    assert_equal Set["ApplicationRecord"], reader.receivers
  end

  test "receivers follows the receiver established by Active Record load hooks" do
    assert customization_in?('ActiveSupport.on_load(:active_record) { self.table_name_prefix = "tenant_" }')
    assert customization_in? <<~RUBY
      ActiveSupport.on_load(:active_record, yield: true) do |record|
        base = record
        base.table_name_suffix = "_audit"
      end
    RUBY
    assert customization_in?("ActiveSupport.on_load(:active_record, **settings) { self.pluralize_table_names = false }")
    assert customization_in? <<~RUBY
      ActiveSupport.on_load(:active_record, yield: false) do |base|
        base.table_name_prefix = "tenant_"
      end
    RUBY
    assert customization_in? <<~RUBY
      ActiveSupport.on_load(:active_record, yield: false) { self.table_name_suffix = "_audit" }
    RUBY
  end

  test "receivers identifies naming methods installed by an Active Record load hook" do
    assert customization_in? <<~RUBY
      ActiveSupport.on_load(:active_record) do
        def self.table_name_prefix = "tenant_"
      end
    RUBY
    assert customization_in? <<~RUBY
      ActiveSupport.on_load(:active_record, yield: true) do |base|
        def base.table_name_prefix = "tenant_"
      end
    RUBY
    assert customization_in? <<~RUBY
      ActiveSupport.on_load(:active_record) do
        class << self
          def table_name_prefix = "tenant_"
        end
      end
    RUBY
    assert_not customization_in? <<~RUBY
      ActiveSupport.on_load(:active_record, yield: true) do
        def self.table_name_prefix = "tools_"
      end
    RUBY
    assert_not customization_in? <<~RUBY
      ActiveSupport.on_load(:action_controller) do
        class << self
          def table_name_prefix = "tools_"
        end
      end
    RUBY
  end

  test "receivers identifies dynamic naming methods installed by an Active Record load hook" do
    source = <<~RUBY
      ActiveSupport.on_load(:active_record) do
        define_singleton_method(:table_name_prefix) { "tenant_" }
      end
    RUBY

    assert customization_in?(source)
    assert customization_in?(source.sub("define_singleton_method(", "send(:define_singleton_method, "))
    assert_not customization_in?(source.sub(":table_name_prefix", ":other_prefix"))
    assert_not customization_in?(source.sub("  define_singleton_method", "  config.define_singleton_method"))
    assert_not customization_in?(source.sub(":active_record", ":action_controller"))
  end

  test "receivers traces naming methods defined directly on the class's singleton class" do
    assert customization_in? <<~RUBY
      ActiveSupport.on_load(:active_record) do
        singleton_class.define_method(:table_name_prefix) { "tenant_" }
      end
    RUBY
    assert customization_in? <<~RUBY
      ActiveSupport.on_load(:active_record, yield: true) do |base|
        target = base.singleton_class
        target.public_send(:define_method, :table_name_suffix) { "_tenant" }
      end
    RUBY
    assert_not customization_in? <<~RUBY
      ActiveSupport.on_load(:active_record) do
        config.singleton_class.define_method(:table_name_prefix) { "tenant_" }
      end
    RUBY
  end

  test "receivers ignores method defaults supplied by the Rails gem itself" do
    source = "class ActiveRecord::Base; def self.table_name_prefix = 'tenant_'; end"
    path = File.join(Gem.loaded_specs.fetch("activerecord").full_gem_path, "lib/active_record/base.rb")
    framework = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f, path).ast

    assert_empty table_naming_at(framework).receivers
    assert_empty table_naming_at(nil).receivers
    assert customization_in?(source)
  end

  test "receivers keeps the default class receiver when a hook has other options" do
    assert customization_in? <<~RUBY
      ActiveSupport.on_load(:active_record, run_once: true) { self.table_name_suffix = "_audit" }
    RUBY
  end

  test "receivers ignores unrelated hooks and receivers that their blocks rebind" do
    assert_not customization_in?('ActiveSupport.on_load(:action_controller) { self.table_name_prefix = "tenant_" }')
    assert_not customization_in? <<~RUBY
      ActiveSupport.on_load(:active_record, yield: true) do |base|
        self.table_name_suffix = "_audit"
      end
    RUBY
    assert_not customization_in? <<~RUBY
      ActiveSupport.on_load(:active_record) do
        other.instance_eval { self.table_name_prefix = "tenant_" }
      end
    RUBY
  end

  test "receivers reuses indexed settings across source investigations" do
    flunk "Rubydex is required" unless RuboCop::ProjectIndexLoader.available?

    path = create_file "lib/setup.rb", 'ActiveRecord::Base.table_name_prefix = "tenant_"'
    index = RuboCop::ProjectIndexLoader.build_index([ path ])

    assert customization_in?("class Order; end", project_index: index)
    assert customization_in?("class Account; end", project_index: index)
  end

  test "receivers skips indexed definitions without a filesystem path" do
    flunk "Rubydex is required" unless RuboCop::ProjectIndexLoader.available?

    index = Rubydex::Graph.new
    index.index_source "untitled:rails.rb", <<~RUBY, "ruby"
      class ActiveRecord::Base
        def self.table_name_prefix = "tenant_"
      end
    RUBY
    index.resolve
    reader = table_naming_at(processed_source("class Order; end").ast, project_index: index)

    assert_empty reader.receivers
  end

  test "receivers resolves local aliases of the class and its constant" do
    root = processed_source(<<~RUBY).ast
      class Order
        record = self
        record.table_name_prefix = "historical_"
      end
      record = Invoice
      record.public_send(:table_name_suffix=, "_archived")
      record.public_send(:refresh)
    RUBY
    settings = table_naming_at(root)

    assert_equal Set["Order", "Invoice"], settings.receivers
  end

  test "concrete_receivers names classes set to concrete from another scope" do
    root = processed_source(<<~RUBY).ast
      class Order
        self.abstract_class = false
      end
      Invoice.abstract_class = false
      Statement.abstract_class = true
      module Configuration
        Report.abstract_class = setting
      end
    RUBY
    settings = table_naming_at(root)

    assert_equal Set["Invoice", "Report"], settings.concrete_receivers
  end

  test "inflections_customized? reads English mutations and skips other inflection blocks" do
    assert inflections_customized?('ActiveSupport::Inflector.inflections.irregular("person", "peeps")')
    assert_not inflections_customized?('ActiveSupport::Inflector.inflections(:es).irregular("person", "peeps")')
    assert_not inflections_customized? <<~RUBY
      ActiveSupport::Inflector.inflections(:en) { |inflect| inflect.human(:name, :Name) }
    RUBY
    assert_not inflections_customized?("clear")
  end

  test "inflections_customized? follows local references to the inflector" do
    assert inflections_customized? <<~RUBY
      ActiveSupport::Inflector.inflections(:en) do |inflect|
        dictionary = inflect
        dictionary.irregular "person", "peeps"
      end
    RUBY
    assert inflections_customized? <<~RUBY
      inflect = ActiveSupport::Inflector.inflections(:en)
      inflect.uncountable "news"
    RUBY
  end

  test "inflections_customized? follows qualified constant aliases in unindexed source" do
    aliases = <<~RUBY
      Inflector = ::ActiveSupport::Inflector
      module Configuration
        LanguageRules = ::Inflector
      end
    RUBY
    registration = <<~RUBY
      Configuration::LanguageRules.public_send(:inflections, :en) do |inflect|
        inflect.irregular "order", "order_records"
      end
    RUBY

    assert inflections_customized?(aliases + registration)
    assert_not inflections_customized?(aliases + registration.sub(":en", ":es"))
    assert_not inflections_customized?(aliases.sub("::ActiveSupport::Inflector", "Other") + registration)
    cycle = aliases.sub("::ActiveSupport::Inflector", "::Configuration::LanguageRules")

    assert_not inflections_customized?(cycle + registration)
    assert_not inflections_customized?("tool.inflections.irregular('order', 'order_records')")
  end

  test "inflections_customized? resolves an alias declared in another indexed file" do
    alias_file = create_file "lib/inflector_alias.rb", "Rules = ::ActiveSupport::Inflector"
    framework = create_file "lib/framework.rb", "module ActiveSupport; module Inflector; end; end"
    source = "Rules.inflections(:en).irregular('order', 'order_records')"
    path = create_file "lib/custom_inflections.rb", source
    index = RuboCop::ProjectIndexLoader.build_index([ alias_file, framework, path ])
    root = processed_source("class Order; end").ast
    settings = table_naming_at(root, project_index: index)

    assert settings.inflections_customized?
  end

  private
    def customization_in?(source, project_index: nil)
      table_naming_at(processed_source(source).ast, project_index:).receivers.include?("ActiveRecord::Base")
    end

    def table_naming_at(root, project_index: nil)
      RuboCop::Callbacksystems::Rails::TableNaming.new(root, project_index:, ruby_version: RUBY_VERSION.to_f)
    end

    def inflections_customized?(source)
      table_naming_at(processed_source(source).ast).inflections_customized?
    end
end

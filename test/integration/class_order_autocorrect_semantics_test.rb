require "test_helper"

class ClassOrderAutocorrectSemanticsTest < ActiveSupport::TestCase
  include TemporaryProject

  BODY_SOURCE = <<~RUBY
    require_relative "observer"

    class Ledger
      extend DefinitionObserver

      def status = :ready

      class << self
        def build = :built
      end
    end

    p [Ledger.new.status, Ledger.build, DefinitionObserver.events]
  RUBY

  NESTED_SOURCE = <<~RUBY
    require_relative "observer"

    module Workbook
      extend DefinitionObserver

      class Item
        def label = :item
      end

      class Catalog
        require_relative "setup"

        def item = Item.new
      end
    end

    p [Workbook::Catalog.new.item.label, DefinitionObserver.events]
  RUBY

  QUIET_OBSERVER = <<~RUBY
    module DefinitionObserver
      EVENTS = []

      def self.events = EVENTS
    end
  RUBY

  METHOD_OBSERVER = <<~RUBY
    module DefinitionObserver
      EVENTS = []

      def self.events = EVENTS

      def method_added(name)
        EVENTS << [name, respond_to?(:build)]
      end
    end
  RUBY

  CONSTANT_OBSERVER = <<~RUBY
    module DefinitionObserver
      EVENTS = []

      def self.events = EVENTS

      def const_added(name)
        EVENTS << name
      end
    end
  RUBY

  test "BodyOrder moves a singleton section when the loaded extension has no definition hook" do
    create_file "ledger.rb", BODY_SOURCE
    observer = create_file "observer.rb", QUIET_OBSERVER

    assert_semantics body_order("ledger.rb", dependencies: [ observer ]), :corrected, output: "[:ready, :built, []]\n"
  end

  test "BodyOrder reports without moving methods when an extension observes when they are defined" do
    create_file "ledger.rb", BODY_SOURCE
    observer = create_file "observer.rb", METHOD_OBSERVER

    assert_semantics body_order("ledger.rb", dependencies: [ observer ]), :uncorrectable,
      output: "[:ready, :built, [[:status, false]]]\n"
  end

  test "BodyOrder retains external hooks while autocorrecting an unsaved buffer" do
    create_file ".rubocop.yml", "inherit_gem: { rubocop-callbacksystems: rubocop.yml }\n"
    create_file "observer.rb", METHOD_OBSERVER
    path = create_file "ledger.rb", BODY_SOURCE.sub(":ready", ":waiting")
    command = RuboCopCommand.new(project)
    output, errors, status = command.run \
      "--only", "Callbacksystems/BodyOrder", "-A", "--cache", "false", "--stdin", path, stdin_data: BODY_SOURCE

    assert_equal 1, status.exitstatus, output + errors
    assert_includes output, "Callbacksystems/BodyOrder"
    assert_includes output, BODY_SOURCE
    assert_not_includes output, "[Corrected]"
  end

  test "BodyOrder finds a load-time constant read through a namespace alias" do
    create_file "catalog.rb", <<~RUBY
      module Workbook
      end

      Catalog = Workbook

      module Workbook
        class Item
          def label = :item
        end

        CHECKED_CLASS = Catalog.const_get(:Item, false)
      end

      puts Workbook::CHECKED_CLASS.name
    RUBY

    assert_semantics body_order("catalog.rb"), :no_offense, output: "Workbook::Item\n"
  end

  test "BodyOrder follows an alias of Object for a top-level constant lookup" do
    create_file "catalog.rb", <<~RUBY
      RootNamespace = Object

      module Workbook
        class Item
          def label = :item
        end

        CHECKED_CLASS = RootNamespace.const_get("Workbook::Item", false)
      end

      puts Workbook::CHECKED_CLASS.name
    RUBY

    assert_semantics body_order("catalog.rb"), :no_offense, output: "Workbook::Item\n"
  end

  test "BodyOrder keeps nested classes in place when the body enumerates its constants" do
    create_file "catalog.rb", <<~RUBY
      module Workbook
        class Item
          def label = :item
        end

        KNOWN_CONSTANTS = constants(false)

        def initialize
        end
      end

      p Workbook::KNOWN_CONSTANTS
    RUBY

    assert_semantics body_order("catalog.rb"), :no_offense, output: "[:Item]\n"
  end

  test "BodyOrder keeps a nested class in place when it is a method definition receiver" do
    create_file "catalog.rb", <<~RUBY
      module Workbook
        class Item
          def label = :item
        end

        def Item.public_name
          name
        end
      end

      puts Workbook::Item.public_name
    RUBY

    assert_semantics body_order("catalog.rb"), :no_offense, output: "Workbook::Item\n"
  end

  test "BodyOrder protects a nested class read by a callable stored before it" do
    create_file "catalog.rb", <<~RUBY
      class Report
        LOOKUP_ROW = -> { puts Row.name }

        class Row
          def label = :row
        end

        def total = 0

        LOOKUP_ROW.call
      end
    RUBY

    assert_semantics body_order("catalog.rb"), :no_offense, output: "Report::Row\n"
  end

  test "NestedClassOrder reorders nested definitions when the required source does not need them" do
    create_file "workbook.rb", NESTED_SOURCE
    observer = create_file "observer.rb", QUIET_OBSERVER
    setup = create_file "setup.rb", "nil\n"

    assert_semantics nested_class_order([ observer, setup ]), :corrected, output: "[:item, []]\n"
  end

  test "NestedClassOrder reports without reordering definitions observed by a hook" do
    create_file "workbook.rb", NESTED_SOURCE
    observer = create_file "observer.rb", CONSTANT_OBSERVER
    setup = create_file "setup.rb", "nil\n"

    assert_semantics nested_class_order([ observer, setup ]), :uncorrectable, output: "[:item, [:Item, :Catalog]]\n"
  end

  test "NestedClassOrder leaves definitions in place when the loaded source reads the earlier constant" do
    create_file "workbook.rb", NESTED_SOURCE
    observer = create_file "observer.rb", QUIET_OBSERVER
    setup = create_file "setup.rb", "puts Workbook.const_get(:Item, false).name\n"
    output = "Workbook::Item\n[:item, []]\n"

    assert_semantics(nested_class_order([ observer, setup ]), :no_offense, output:)
    assert_semantics(nested_class_order([ observer ]), :no_offense, output:)
  end

  test "NestedClassOrder follows a symlink to the runtime source directory" do
    create_file "physical/workbook.rb", NESTED_SOURCE
    File.symlink("physical/workbook.rb", project.path_of("workbook.rb"))
    observer = create_file "physical/observer.rb", QUIET_OBSERVER
    setup = create_file "physical/setup.rb", "puts Workbook.const_get(:Item, false).name\n"
    fallback = create_file "setup.rb", "raise 'Ruby loads relative to the resolved source path'\n"

    assert_semantics nested_class_order([ observer, setup, fallback ]), :no_offense,
      output: "Workbook::Item\n[:item, []]\n"
  end

  private
    def assert_semantics(semantics, expected, output:)
      failure = semantics.failure(expected:, observation: AutocorrectSemantics::RubyFile::Result.new(0, output, ""))

      assert_nil failure, failure
    end

    def body_order(file, dependencies: [])
      AutocorrectSemantics.for_file RuboCop::Cop::Callbacksystems::BodyOrder, project, file:, dependencies:
    end

    def nested_class_order(dependencies)
      AutocorrectSemantics.for_file \
        RuboCop::Cop::Callbacksystems::NestedClassOrder, project, file: "workbook.rb", dependencies:
    end
end

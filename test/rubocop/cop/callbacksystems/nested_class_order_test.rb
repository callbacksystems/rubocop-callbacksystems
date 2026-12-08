require "test_helper"
require "open3"

class RuboCop::Cop::Callbacksystems::NestedClassOrderTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::NestedClassOrder
  self.project_indexed = true

  test "reports without changing the order observed by superclass inherited hooks" do
    source = <<~RUBY
      class Registered
        REGISTRY = []

        def self.inherited(descendant)
          const_get(:REGISTRY) << descendant.name
        end
      end

      class Report
        class Detail < Registered
          def name = :detail
        end

        class Summary < Registered
          def detail = Detail.new
        end
      end
    RUBY

    assert_offense source
    assert_no_correction source
  end

  test "reports a reorder without changing a consumed class result" do
    assert_uncorrectable_offense <<~RUBY
      VALUE = class Report
        class Cell
          def value = :cell
        end

        class Row
          def cell = Cell.new
        end
      end
    RUBY
  end

  test "preserves the load order when a helper used by a nested body looks up another class" do
    source = <<~RUBY
      module Outer
        def self.lookup(name) = const_get(name)
        def self.register(name) = lookup(name)

        class Entry
          def label = :entry
        end

        class Editor
          Outer.register(:Entry)

          def owner = Entry
        end
      end
      announce_loaded
    RUBY

    assert_no_offense source
    assert_offense source.sub("Outer.register(:Entry)", "announce_editor"), count: 1
  end

  test "preserves a dependency looked up by an inclusion hook during a nested declaration" do
    concern = <<~RUBY
      require "active_support/concern"

      module GatherCells
        extend ActiveSupport::Concern

        included do
          Outer.const_get(:Cell, false)
        end
      end

      module Outer
        class Cell
          def value = :cell
        end

        class Row
          include GatherCells

          def cell = Cell.new
        end
      end

      Outer::Row.new.cell.value
    RUBY
    ruby_hook = concern.sub("  extend ActiveSupport::Concern\n\n  included do", "  def self.included(base)")

    [ concern, ruby_hook ].each do |source|
      investigation = cop_investigation(source)

      assert_empty investigation.offenses
      assert_equal :cell, Module.new.module_eval(investigation.corrected_source)
    end
  end

  test "preserves load order when a nested body invokes a callable that looks up a sibling" do
    source = <<~RUBY
      module Outer
        CHECK_CELL = -> { Outer.const_get(:Cell, false) }

        class Cell
          def value = :cell
        end

        class Row
          CHECK_CELL.call

          def cell = Cell.new
        end
      end

      Outer::Row.new.cell.value
    RUBY
    investigation = cop_investigation(source)

    assert_empty investigation.offenses
    assert_equal :cell, Module.new.module_eval(investigation.corrected_source)
  end

  test "preserves a dependency in an external callable passed to a load-time helper" do
    source = <<~RUBY
      module Outer
        READ_CELL = -> { Outer.const_get(:Cell, false) }

        def self.register = yield

        class Cell
          def value = :cell
        end

        class Row
          Outer.register(&READ_CELL)

          def cell = Cell.new
        end
      end

      Outer::Row.new.cell.value
    RUBY
    investigation = cop_investigation(source)

    assert_empty investigation.offenses
    assert_equal :cell, Module.new.module_eval(investigation.corrected_source)
  end

  test "preserves require_relative dependencies that need a preceding nested class" do
    source = <<~RUBY
      module Workbook
        class Item
          def label = :item
        end

        class Catalog
          require_relative "setup"

          def item = Item.new
        end
      end
    RUBY
    sources = {
      "lib/setup" => "raise 'Ruby does not require the extensionless feature'",
      "lib/setup.rb" => "puts Workbook.const_get(:Item, false).name\n"
    }
    manual_load = source.sub('require_relative "setup"', 'load File.join(__dir__, "setup.rb")')

    [ source, manual_load ].each do |code|
      investigation = cop_investigation(code, file: "lib/workbook.rb", project_sources: sources)
      path = create_file("lib/workbook.rb", investigation.corrected_source)
      output, error, status = Open3.capture3(RbConfig.ruby, path)

      assert_empty investigation.offenses
      assert status.success?, error
      assert_equal "Workbook::Item\n", output
    end
  end

  test "preserves dependencies loaded by an invoked local lambda" do
    source = <<~RUBY
      module Workbook
        class Item
          def label = :item
        end

        class Catalog
          setup = -> { require_relative "setup" }
          setup.call

          def item = Item.new
        end
      end
    RUBY
    sources = { "lib/setup.rb" => "puts Workbook.const_get(:Item, false).name\n" }
    investigation = cop_investigation(source, file: "lib/workbook.rb", project_sources: sources)
    path = create_file("lib/workbook.rb", investigation.corrected_source)
    output, error, status = Open3.capture3(RbConfig.ruby, path)

    assert_empty investigation.offenses
    assert status.success?, error
    assert_equal "Workbook::Item\n", output
  end

  test "preserves dependencies loaded relative to a symlinked source file's target" do
    source = <<~RUBY
      module Workbook
        class Item
          def label = :item
        end

        class Catalog
          require_relative "setup"

          def item = Item.new
        end
      end
    RUBY
    target = create_file("actual/workbook.rb", source)
    entry = project.path_of("workbook.rb")
    File.symlink(target, entry)
    sources = {
      "actual/setup.rb" => "puts Workbook.const_get(:Item, false).name\n",
      "setup.rb" => "raise 'Require resolves relative to the symlink target'"
    }
    investigation = cop_investigation(source, file: "workbook.rb", project_sources: sources)
    File.write(entry, investigation.corrected_source)
    output, error, status = Open3.capture3(RbConfig.ruby, entry)

    assert_empty investigation.offenses
    assert status.success?, error
    assert_equal "Workbook::Item\n", output
  end

  test "preserves an autoloaded file that needs the preceding nested class" do
    source = <<~RUBY
      module Workbook
        autoload :Setup, File.join(__dir__, "setup.rb")

        class Item
          def label = :item
        end

        class Catalog
          Setup

          def item = Item.new
        end
      end
    RUBY
    sources = { "lib/setup.rb" => "Workbook::Setup = Workbook.const_get(:Item, false)\nputs Workbook::Setup.name\n" }
    investigation = cop_investigation(source, file: "lib/workbook.rb", project_sources: sources)
    path = create_file("lib/workbook.rb", investigation.corrected_source)
    output, error, status = Open3.capture3(RbConfig.ruby, path)

    assert_empty investigation.offenses
    assert status.success?, error
    assert_equal "Workbook::Item\n", output
  end

  test "reports a reorder without correcting constants observed by a definition hook" do
    assert_uncorrectable_offense <<~RUBY
      class Example
        def self.const_added(name)
          register name
        end

        class Details
          def render
          end
        end

        class Report
          def render
            Details.new.render
          end
        end
      end
    RUBY
  end

  test "reports without changing the order observed by a reflectively prepended definition hook" do
    sources = {
      "lib/setup.rb" => <<~RUBY
        module Hooks
          def const_added(name) = track(name)
        end

        class Report; end

        Report.singleton_class.public_send(:prepend, Hooks)
      RUBY
    }

    assert_uncorrectable_offense <<~RUBY, file: "lib/report.rb", project_sources: sources
      require_relative "setup"

      class Report
        class Cell
          def value = :ok
        end

        class Row
          def cell = Cell.new
        end
      end
    RUBY
  end

  test "orders classes across an unrelated lookup and skips a rebound dependency" do
    source = <<~RUBY
      class Report
        class Cell
          def value; end
        end

        class Row
          def cells
            [ Cell.new ]
          end
        end
      end
    RUBY

    unrelated = "module Other; end\nOther.const_set(:Cell, value)\n"

    assert_offense source, project_sources: { "lib/unrelated.rb" => unrelated }
    assert_no_offense source, project_sources: { "lib/related.rb" => "Report.const_set(:Cell, value)\n" }
    assert_no_offense source, project_sources: { "lib/shadow.rb" => "Report::Row.const_set(:Cell, value)\n" }
  end

  test "registers offense when a class sits before the one that names it" do
    offenses = assert_offense <<~RUBY
      class Report
        class Cell
          def value
          end
        end

        class Row
          def cells
            [ Cell.new ]
          end
        end
      end
    RUBY

    assert_includes offenses.first.message, "Class `Row` should be defined before `Cell`"
  end

  test "orders a dependency named with an absolute constant path" do
    assert_offense <<~RUBY
      class Report
        class Cell
          def value; end
        end

        class Row
          def cells
            [ ::Report::Cell.new ]
          end
        end
      end
    RUBY
  end

  test "registers offense for a nested module naming another" do
    assert_offense <<~RUBY
      module Wrapper
        module Formatting
          def format
          end
        end

        module Rendering
          def render
            Formatting.format
          end
        end
      end
    RUBY
  end

  test "allows a class written before the ones it names" do
    assert_no_offense <<~RUBY
      class Report
        class Row
          def cells
            [ Cell.new ]
          end
        end

        class Cell
          def value
          end
        end
      end
    RUBY
  end

  test "allows classes that name nothing of each other" do
    assert_no_offense <<~RUBY
      class Report
        class Row
          def name
          end
        end

        class Cell
          def value
          end
        end
      end
    RUBY
  end

  test "allows a qualified reference to a different class carrying the same short name" do
    project_sources = {
      "app/models/other.rb" => <<~RUBY
        class Other
          class Cell
          end
        end
      RUBY
    }

    assert_no_offense <<~RUBY, project_sources:
      class Report
        class Cell
          def value
          end
        end

        class Row
          def cells
            [ Other::Cell.new ]
          end
        end
      end
    RUBY
  end

  test "does not infer reference identity without the project index" do
    assert_no_offense <<~RUBY, project_sources: false
      class Report
        class Cell
          def value
          end
        end

        class Row
          def cells
            [ Cell.new ]
          end
        end
      end
    RUBY
  end

  test "allows a base class written before the ones inheriting from it" do
    assert_no_offense <<~RUBY
      class Report
        class Base
          def render
          end
        end

        class Detailed < Base
          def render
            super
          end
        end
      end
    RUBY
  end

  test "allows a class reading another outside a method, which the body reads while it loads" do
    assert_no_offense <<~RUBY
      class Report
        class Cell
          def value
          end
        end

        class Row
          HEADER = Cell.new

          def cells
          end
        end
      end
    RUBY
  end

  test "allows a run whose reference order would place a class before the one it inherits from" do
    assert_no_offense <<~RUBY
      class Report
        class Base
          def render
          end
        end

        class Row < Base
          def cells
            Base.new
          end
        end
      end
    RUBY
  end

  test "allows a single nested class" do
    assert_no_offense <<~RUBY
      class Report
        class Row
          def cells
            Row.new
          end
        end
      end
    RUBY
  end

  test "allows classes a method definition keeps apart" do
    assert_no_offense <<~RUBY
      class Report
        class Cell
          def value
          end
        end

        def rows
        end

        class Row
          def cells
            [ Cell.new ]
          end
        end
      end
    RUBY
  end

  test "allows a constant built in a line, which BodyOrder reads with the values" do
    assert_no_offense <<~RUBY
      class Report
        Cell = Data.define(:value)

        class Row
          def cells
            [ Cell.new(1) ]
          end
        end
      end
    RUBY
  end

  test "reorders the run so each class reads before the ones it names" do
    original = <<~RUBY
      class Report
        class Cell
          def value
          end
        end

        class Row
          def cells
            [ Cell.new ]
          end
        end
      end
    RUBY

    corrected = <<~RUBY
      class Report
        class Row
          def cells
            [ Cell.new ]
          end
        end

        class Cell
          def value
          end
        end
      end
    RUBY

    assert_correction original, corrected
  end

  test "carries the comments written above a class it moves" do
    original = <<~RUBY
      class Report
        # One cell of a row.
        class Cell
          def value
          end
        end

        # One row of the report.
        class Row
          def cells
            [ Cell.new ]
          end
        end
      end
    RUBY

    corrected = <<~RUBY
      class Report
        # One row of the report.
        class Row
          def cells
            [ Cell.new ]
          end
        end

        # One cell of a row.
        class Cell
          def value
          end
        end
      end
    RUBY

    assert_correction original, corrected
  end

  test "reports without moving a class whose tooling directive would change scope" do
    assert_uncorrectable_offense <<~RUBY
      class Report
        class Cell
          def value
          end
        end

        # :nocov:
        class Row
          def cells
            [ Cell.new ]
          end
        end
        # :nocov:
      end
    RUBY
  end

  test "reads a chain of three classes depth first" do
    original = <<~RUBY
      class Report
        class Cell
          def value
          end
        end

        class Row
          def cells
            [ Cell.new ]
          end
        end

        class Table
          def rows
            [ Row.new ]
          end
        end
      end
    RUBY

    corrected = <<~RUBY
      class Report
        class Table
          def rows
            [ Row.new ]
          end
        end

        class Row
          def cells
            [ Cell.new ]
          end
        end

        class Cell
          def value
          end
        end
      end
    RUBY

    assert_correction original, corrected
  end

  test "leaves a run whose classes name each other in a cycle" do
    assert_no_offense <<~RUBY
      class Report
        class Row
          def cells
            [ Cell.new ]
          end
        end

        class Cell
          def row
            Row.new
          end
        end
      end
    RUBY
  end

  test "leaves reopened nested classes in their written order" do
    source = <<~RUBY
      class Report
        class Cell
          def value
          end
        end

        class Row
          def cells
            [ Cell.new ]
          end
        end

        class Cell
          def row
            Row.new
          end
        end
      end
    RUBY

    assert_no_offense source
    assert_no_correction source
  end

  test "reports without ordering nested classes across an independent comment" do
    assert_uncorrectable_offense <<~RUBY
      class Report
        class Cell
          def value
          end
        end

        # Rows compose cells.

        class Row
          def cells
            [ Cell.new ]
          end
        end
      end
    RUBY
  end

  test "allows a constant built from a builder with a block, which another cop asks to be a class" do
    assert_no_offense <<~RUBY
      class Report
        Cell = Class.new do
          def value
          end
        end

        class Row
          def cells
            [ Cell.new ]
          end
        end
      end
    RUBY
  end

  test "allows a Struct built with a block beside a class naming it" do
    assert_no_offense <<~RUBY
      class Report
        Cell = Struct.new(:value) do
          def to_s
            value.to_s
          end
        end

        class Row
          def cells
            [ Cell.new(1) ]
          end
        end
      end
    RUBY
  end
end

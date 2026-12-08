require "test_helper"

class RuboCop::Cop::Callbacksystems::NoArelTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::NoArel

  test "prohibits Arel.sql and marks qualified constant paths once" do
    offenses = assert_offense <<~RUBY, count: 5
      Book.order(Arel.sql("title"))
      ::Arel::Nodes::Equality.new(left, right)
      Object::Arel::Table.new(:books)
      ::Object::Arel.star
      QueryTree = Arel
    RUBY

    assert_equal [ "Arel", "::Arel", "Object::Arel", "::Object::Arel", "Arel" ],
      offenses.map { it.highlighted_area.source }
  end

  test "prohibits reopening the root Arel namespace" do
    assert_uncorrectable_offense <<~RUBY
      module Arel
        class BookNode
        end
      end
    RUBY
  end

  test "allows a local namespace with a distinct Arel constant" do
    assert_no_offense <<~RUBY
      module ReportBuilder
        module Arel
          LABEL = "Arel"
        end

        Arel::LABEL
      end

      ReportBuilder::Arel::LABEL
      ReportBuilder::Object::Arel
      ArelReader.new
      log("Arel")
    RUBY
  end

  test "honors a distinct namespace resolved through the project index" do
    sources = { "lib/report_builder.rb" => "module ReportBuilder; class Arel; end; end" }

    assert_no_offense <<~RUBY, project_sources: sources
      module ReportBuilder
        def label
          Arel.to_s
        end
      end
    RUBY
  end

  test "allows constants and loaders under shadowed Object and Kernel namespaces" do
    assert_no_offense <<~RUBY
      module ReportBuilder
        module Object
          Arel = :catalog
        end
        module Kernel
        end

        Object::Arel
        Object.const_get(:Arel, false)
        Kernel.require("arel")
      end
    RUBY
  end

  test "allows a lookup on an expression whose namespace is unknown" do
    assert_no_offense <<~RUBY
      namespace = report_namespace
      namespace::Arel
    RUBY
  end

  test "prohibits Arel accessors on relations models and implicit receivers" do
    offenses = assert_offense <<~RUBY, count: 5
      Book.arel_table[:published].eq(true)
      Book.where(published: true).arel
      scope&.arel_columns([ :title ])
      arel_table
      self.build_arel(aliases)
    RUBY

    assert_equal %w[ arel_table arel arel_columns arel_table build_arel ], offenses.map { it.highlighted_area.source }
  end

  test "prohibits method reflection when the selector is literal" do
    assert_offense <<~RUBY, count: 5
      Book.send(:arel_table)
      scope&.public_send("arel")
      scope.__send__(:build_arel, aliases)
      scope.method(:arel).call
      Book.public_send(:public_method, "arel_table").call
    RUBY
  end

  test "prohibits Arel selectors converted into blocks" do
    assert_offense <<~RUBY, count: 2
      scopes.map(&:arel)
      :arel_table.to_proc
    RUBY
  end

  test "prohibits capturing a bound Arel method named by a local variable" do
    offenses = assert_offense <<~RUBY, count: 1
      selector = :arel
      Book.all.method(selector).call
      selector = :count
      Book.all.public_method(selector).call
    RUBY

    assert_equal "selector", offenses.first.highlighted_area.source
  end

  test "allows method capture after a mutable selector changes through an alias" do
    assert_no_offense <<~RUBY
      selector = "arel"
      captured = selector
      selector.replace("count")
      Book.all.method(captured)
    RUBY
  end

  test "allows deferred method capture when the selector changes before the lambda runs" do
    assert_no_offense <<~RUBY
      selector = "arel"
      capture = -> { Book.all.method(selector) }
      selector.replace("count")
      capture.call
    RUBY
  end

  test "allows method capture invoked from a block that can run after the selector changes" do
    assert_no_offense <<~RUBY
      def retain(&callback)
        @callback = callback
      end

      selector = "arel"
      capture = -> { Book.all.method(selector) }
      retain { capture.call }
      selector.replace("count")
      @callback.call
    RUBY
  end

  test "allows method capture after a previous iteration changes the selector" do
    assert_no_offense <<~RUBY
      selector = "arel"
      iteration = 0
      while iteration < 2
        Book.all.method(selector) if iteration == 1
        selector.replace("count")
        iteration += 1
      end
    RUBY
  end

  test "allows method capture after retry changes the selector" do
    assert_no_offense <<~RUBY
      attempts = 0
      selector = "arel"
      begin
        attempts += 1
        raise "retry once" if attempts == 1

        Book.all.method(selector)
      rescue RuntimeError
        selector.replace("count")
        retry
      end
    RUBY
  end

  test "prohibits aliasing accessors under other names" do
    assert_offense <<~RUBY, count: 2
      class Book < ApplicationRecord
        class << self
          alias query_table arel_table
          alias_method :query_tree, "arel"
          alias_method :book_title, :title
        end
      end
    RUBY
  end

  test "prohibits explicitly fetching the root Arel constant by name" do
    assert_offense <<~RUBY, count: 7
      Object.const_get(:Arel)
      ::Object.send(:const_get, "Arel::Table")
      Object.public_method(:const_get).call(:Arel)
      finder = Object.method(:const_get)
      finder.call(*["Arel::Table"])
      Other.const_get("::Arel::Nodes")
      "Object::Arel::Table".constantize
      "::Arel".safe_constantize
    RUBY
  end

  test "prohibits requiring the Arel library" do
    assert_offense <<~RUBY, count: 3
      require "arel"
      Kernel.require "arel.rb"
      ::Kernel.public_send(:require, "arel/nodes")
    RUBY
  end

  test "handles reflective calls with missing arguments" do
    assert_no_offense <<~RUBY
      book.method
      Object.const_get
      require
    RUBY
  end

  test "allows Active Record querying and unrelated method and constant names" do
    assert_no_offense <<~RUBY
      Book.where(published: true).order(:title).to_sql
      load_fixture.arel_table_name
      book.send(:title)
      book.send(selector)
      book.method(:title)
      book.method(selector)
      books.map(&:title)
      books.map(&name)
      callable.to_proc
      to_proc
      :title.to_proc
      "ReportBuilder::Arel".constantize
      name.constantize
      Object.const_get(constant_name)
      ReportBuilder.const_get(:Arel, false)
      require "arel_extensions"
      require library_name
      feature_loader.require("arel")

      def reader(&)
        Book.all.map(&)
      end
    RUBY
  end
end

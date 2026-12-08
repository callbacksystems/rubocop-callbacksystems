require_relative "../../../test_helper"

class ConcernMethodCountTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::ConcernMethodCount

  test "counts private and class methods in a concern" do
    assert_offense <<~RUBY, count: 1, config: configuration_with_count(3)
      module Exportable
        extend ActiveSupport::Concern

        def export = true
        private def document = true

        class_methods do
          def export_all = true
          private def builds_document = true
        end
      end
    RUBY
  end

  test "counts a module included in its enclosing class" do
    assert_offense <<~RUBY, count: 1, config: configuration_with_count(1)
      class Order
        module Printing
          def print = true
          def preview = true
        end

        include Printing
      end
    RUBY
  end

  test "leaves namespaces and methods defined inside nested classes alone" do
    assert_no_offense <<~RUBY, config: configuration_with_count(1)
      module Namespace
        def one = true
        def two = true
      end

      module Exportable
        extend ActiveSupport::Concern

        class Document
          def one = true
          def two = true
        end

        def export = true

        included do
          has_many :items
        end
      end
    RUBY
  end

  test "counts a plain mixin included by its indexed owner" do
    sources = { "app/models/order.rb" => <<~RUBY }
      class Order < ApplicationRecord
        include Exporting
      end
    RUBY

    configuration = configuration_with_count(1)

    assert_offense <<~RUBY, count: 1, config: configuration, project_sources: sources
      module Order::Exporting
        def export = true
        def preview = false
      end
    RUBY
  end

  test "counts old style Rails class methods without entering unrelated nested modules" do
    assert_offense <<~RUBY, count: 1, config: configuration_with_count(1)
      module Exportable
        extend ActiveSupport::Concern

        module Configuration
          def kind = :local
        end

        module ClassMethods
          def export_all = true
          def preview = false
        end
      end
    RUBY
  end
  test "leaves a top level module without a known owner alone when indexing" do
    assert_no_offense <<~RUBY, project_sources: {}
      module Formatting
        def newline = "\n"
      end
    RUBY
  end

  test "follows qualified mixin references without counting namesakes" do
    configuration = configuration_with_count(1)

    assert_offense <<~RUBY, count: 1, config: configuration
      class Order
        module Export
          def print = true
          def preview = false
        end

        module Preview
          def print = true
          def preview = false
        end

        self.include Order::Export
        include Document::Preview
      end
    RUBY
  end
  test "allows exactly the configured method count" do
    assert_no_offense <<~RUBY, config: configuration_with_count(1)
      module Printable
        extend ActiveSupport::Concern

        def print = true
      end
    RUBY
  end

  private
    def configuration_with_count(count)
      { "Callbacksystems/ConcernMethodCount" => { "Count" => count } }
    end
end

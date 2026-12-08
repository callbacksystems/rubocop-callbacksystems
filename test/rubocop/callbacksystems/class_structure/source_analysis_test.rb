require "test_helper"

class RuboCop::Callbacksystems::ClassStructure::SourceAnalysisTest < HelpersTestCase
  include TemporaryProject

  test "on_new_investigation reads external hook evidence using the current buffer" do
    observer = create_file "observer.rb", <<~RUBY
      module Observer
        def method_added(name) = track(name)
      end
    RUBY
    buffer = <<~RUBY
      require_relative "observer"

      class Order
        extend Observer

        def available? = true

        class << self
          def build = new
        end
      end
    RUBY
    path = create_file "order.rb", buffer.sub("true", "false")
    index = RuboCop::ProjectIndexLoader.build_index([ path, observer ])
    investigation = CopTestCase::CopInvestigation.new \
      RuboCop::Cop::Callbacksystems::BodyOrder, buffer, path, nil, index

    assert_equal [ :unsupported ], investigation.offenses.map(&:status)
  end

  test "on_new_investigation replaces the controller analysis when the cop is reused" do
    cop = RuboCop::Cop::Callbacksystems::NoProcessActionOverride.new
    commissioner = RuboCop::Cop::Commissioner.new([ cop ], [], raise_error: true)
    controller = processed_source("class Orders < ApplicationController; def process_action = super; end")
    plain_class = processed_source("class Orders; def process_action = :work; end")

    assert_equal 1, commissioner.investigate(controller).offenses.size
    assert_empty commissioner.investigate(plain_class).offenses
  end

  test "on_new_investigation replaces the record analysis when the cop is reused" do
    cop = RuboCop::Cop::Callbacksystems::NoLowLevelPersistenceInControllers.new
    commissioner = RuboCop::Cop::Commissioner.new([ cop ], [], raise_error: true)
    controller = <<~RUBY
      class OrdersController < ApplicationController
        def update
          Order.insert!(number: 1)
        end
      end
    RUBY

    model = processed_source("class Order < ApplicationRecord; end\n#{controller}")

    assert_equal 1, commissioner.investigate(model).offenses.size
    assert_empty commissioner.investigate(processed_source("class Order; end\n#{controller}")).offenses
  end

  test "on_new_investigation keeps known record evidence in a partial buffer view" do
    controller = <<~RUBY
      class OrdersController < ApplicationController
        def update
          Order.insert!(number: 1)
        end
      end
    RUBY
    path = create_file "orders_controller.rb", controller
    model = create_file "order.rb", "class Order < ApplicationRecord; end"
    omitted = create_file "binary.rb", "# encoding: ASCII-8BIT\n# \xFF\n"
    index = RuboCop::ProjectIndexLoader.build_index([ path, model, omitted ])
    investigation = CopTestCase::CopInvestigation.new \
      RuboCop::Cop::Callbacksystems::NoLowLevelPersistenceInControllers, "#{controller}# editing\n", path, nil, index

    assert_not RuboCop::Callbacksystems::ProjectIndex::Coverage.complete?(index)
    assert_equal 1, investigation.offenses.size
  end
end

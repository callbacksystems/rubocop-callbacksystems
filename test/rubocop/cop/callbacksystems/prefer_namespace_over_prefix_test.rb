require "test_helper"

class RuboCop::Cop::Callbacksystems::PreferNamespaceOverPrefixTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::PreferNamespaceOverPrefix

  test "reports a prefixed class when its namespace is already declared" do
    offenses = assert_uncorrectable_offense <<~RUBY
      class Order
      end

      class OrderLine
      end
    RUBY

    assert_equal "OrderLine", offenses.first.highlighted_area.source
    assert_includes offenses.first.message, "Order::Line"
  end

  test "uses the longest existing sibling name and preserves the suffix spelling" do
    offenses = assert_offense <<~RUBY, count: 2
      module Payments
        module Card
        end

        module CardAPI
        end

        class CardAPIClient
        end
      end
    RUBY

    assert_includes offenses.last.message, "Payments::CardAPI::Client"
  end

  test "recognizes both expanded and qualified declarations in the same namespace" do
    offenses = assert_offense <<~RUBY
      module Billing
        class Order
        end
      end

      module ::Billing::OrderEvents
      end
    RUBY

    assert_includes offenses.first.message, "Billing::Order::Events"
  end

  test "accepts capitalization boundaries between acronyms" do
    offenses = assert_offense <<~RUBY
      module JSON
      end

      class JSONAPIClient
      end
    RUBY

    assert_includes offenses.first.message, "JSON::APIClient"
  end

  test "reports a name that repeats the enclosing namespace" do
    offenses = assert_offense <<~RUBY
      module Billing
        module Order
          class OrderLine
          end
        end
      end
    RUBY

    assert_includes offenses.first.message, "Billing::Order::Line"
  end

  test "allows an already namespaced class and similar names without a valid split" do
    assert_no_offense <<~RUBY
      class Order
      end

      class Order::Line
      end

      class Orders
      end

      class Order2
      end

      class Order_Line
      end

      class X
      end
    RUBY
  end

  test "does not recommend a replacement occupied by a class or a value" do
    assert_no_offense <<~RUBY
      class Order
        class Line
        end
      end

      Order::Policy = Data.define(:rule)

      class OrderLine
      end

      class OrderPolicy
      end
    RUBY
  end

  test "checks indexed collisions even when the destination is in another directory" do
    sources = { "lib/order.rb" => "class Order; end", "lib/order/line.rb" => "class Order::Line; end" }

    assert_no_offense "class OrderLine; end", file: "lib/order_line.rb", project_sources: sources
  end

  test "requires a declared class or module in the same namespace" do
    assert_no_offense <<~RUBY, project_sources: {}
      module Billing
        class Order
        end
      end

      Order = Billing::Order

      class OrderLine
      end

      class StringBuffer
      end

      class factory::OrderLine
      end

      module Shipping
        class OrderReceipt
        end
      end
    RUBY
  end

  test "allows framework test names and still checks ordinary classes in test files" do
    offenses = assert_offense <<~RUBY, file: "test/order_test.rb"
      class Order
      end

      class OrderTest < ActiveSupport::TestCase
      end

      class OrderFixture
      end
    RUBY

    assert_equal "OrderFixture", offenses.first.highlighted_area.source
  end

  test "keeps registered cop identifiers while checking ordinary classes in the same namespace" do
    offenses = assert_offense <<~RUBY
      class RuboCop::Cop::Example::Base < RuboCop::Cop::Base
      end

      class RuboCop::Cop::Example::PreferValue < RuboCop::Cop::Example::Base
      end

      class RuboCop::Cop::Example::PreferValueForKey < RuboCop::Cop::Example::Base
      end

      class RuboCop::Cop::Example::PreferValueReader
      end
    RUBY

    assert_equal "RuboCop::Cop::Example::PreferValueReader", offenses.first.highlighted_area.source
  end
end

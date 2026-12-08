require "test_helper"

class ProjectIndexIntegrationTest < ActiveSupport::TestCase
  include TemporaryProject

  test "plugin configuration gives RuboCop a project index" do
    assert_project_index_with <<~YAML
      plugins:
        - rubocop-callbacksystems

      AllCops:
        NewCops: enable
    YAML
  end

  test "inherited style gives RuboCop a project index" do
    assert_project_index_with <<~YAML
      inherit_gem:
        rubocop-callbacksystems: rubocop.yml
    YAML
  end

  test "checks prefixes declared in another file in the same directory" do
    create_file ".rubocop.yml", "inherit_gem: { rubocop-callbacksystems: rubocop.yml }"
    create_file "lib/billing/order.rb", "module Billing; class Order; end; end"
    create_file "lib/billing/order_line.rb", "class Billing::OrderLine; end"

    output, error, status = RuboCopCommand.new(project).run \
      "--only", "Callbacksystems/PreferNamespaceOverPrefix",
      "--format", "simple",
      "lib/billing/order_line.rb"

    assert_equal 1, status.exitstatus, error
    assert_includes output, "Use Billing::Order::Line for Billing::OrderLine"
    assert_empty error
  end

  test "allows matching prefixes declared in a different directory under the same namespace" do
    create_file ".rubocop.yml", "inherit_gem: { rubocop-callbacksystems: rubocop.yml }"
    create_file "lib/billing/order.rb", "module Billing; class Order; end; end"
    create_file "lib/billing/receipts/order_receipt.rb", "class Billing::OrderReceipt; end"
    create_file "lib/payments/order_line.rb", "class Billing::OrderLine; end"

    output, error, status = RuboCopCommand.new(project).run \
      "--only", "Callbacksystems/PreferNamespaceOverPrefix", "--format", "simple", "lib"

    assert_predicate status, :success?, "#{output}\n#{error}"
    assert_includes output, "3 files inspected, no offenses detected"
    assert_empty error
  end

  test "uses the namespace in stdin when the indexed file still sees an Active Record model" do
    create_file ".rubocop.yml", "inherit_gem: { rubocop-callbacksystems: rubocop.yml }"
    create_file "app/models/order.rb", "class Order < ApplicationRecord; end"
    source = <<~RUBY
      module Shop
        class OrdersController < ApplicationController
          def update
            Order.insert!(number: 1)
          end
        end
      end
    RUBY
    path = create_file "app/controllers/shop/orders_controller.rb", source
    local_order = source.sub("module Shop\n", <<~RUBY)
      module Shop
        class Order
          def self.insert!(number:) = number
        end
    RUBY
    command = RuboCopCommand.new(project)
    options = [ "--only", "Callbacksystems/NoLowLevelPersistenceInControllers", "--cache", "false" ]
    indexed = command.run(*options, path)
    unsaved = command.run(*options, "--stdin", path, stdin_data: local_order)

    assert_equal 1, indexed.last.exitstatus, indexed.join("\n")
    assert_predicate unsaved.last, :success?, unsaved.join("\n")
  end

  private
    def assert_project_index_with(configuration)
      create_file ".rubocop.yml", configuration
      create_file "lib/widget.rb", <<~RUBY
        class Widget
          def render
          end
        end
      RUBY
      create_file "lib/widget_extension.rb", <<~RUBY
        class Widget
          def render
          end
        end
      RUBY

      output, error, status = inspect_project

      assert_not status.success?, "Expected RuboCop to find the cross-file duplicate.\n#{output}\n#{error}"
      assert_includes output, "Lint/DuplicateMethods", error
      assert_includes output, "is defined at both", error
      assert_empty error
    end

    def inspect_project
      RuboCopCommand.new(project).run \
        "--config", project.path_of(".rubocop.yml"),
        "--only", "Lint/DuplicateMethods",
        "--format", "simple",
        project.path_of("lib")
    end
end

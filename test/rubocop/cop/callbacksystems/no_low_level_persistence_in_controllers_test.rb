require_relative "../../../test_helper"

class NoLowLevelPersistenceInControllersTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::NoLowLevelPersistenceInControllers

  test "reports low level writes on a relation and a single assigned record" do
    assert_offense <<~RUBY, count: 2
      class Order < ApplicationRecord
      end

      class OrdersController < ApplicationController
        def update
          order = Order.find(params[:id])
          order&.update_columns(status: "closed")
          Order.where(owner: Current.user).delete_all
        end
      end
    RUBY
  end

  test "reports low level writes on a record assigned to a controller instance variable" do
    assert_offense <<~RUBY, count: 1
      class Order < ActiveRecord::Base; end

      class OrdersController < ApplicationController
        def update(id)
          @order = Order.find(id)
          @order.update_columns(status: "paid")
        end
      end
    RUBY
  end

  test "reports low level writes through reflective calls on recognized records" do
    assert_offense <<~RUBY, count: 2
      class Order < ActiveRecord::Base; end

      class OrdersController < ApplicationController
        def update
          Order.where(open: true).public_send(:update_all, open: false)
          Order.first.method(:save).call(validate: false)
          Order.first.method(:save).call(validate: true)
        end
      end
    RUBY
  end

  test "leaves an array returned by find with a list of IDs alone" do
    assert_no_offense <<~RUBY
      class Order < ActiveRecord::Base; end

      class OrdersController < ApplicationController
        def update
          orders = Order.find(Order.ids)
          orders.delete(Order.new)
        end
      end
    RUBY
  end

  test "allows editing the array returned by create with local attributes" do
    assert_no_offense <<~RUBY
      class Order < ApplicationRecord; end

      class OrdersController < ApplicationController
        def create
          attributes = [{ status: "open" }]
          created = Order.create!(attributes)
          created.delete(created.first)
        end
      end
    RUBY
  end

  test "reports low level writes passed to batches and leaves other operations alone" do
    offenses = assert_offense <<~RUBY, count: 3
      class Order < ApplicationRecord; end

      class OrdersController < ApplicationController
        def update
          Order.in_batches(&:delete_all)
          Order.in_batches.each(&:delete_all)
          Order.in_batches.each_record(&:delete)
          Order.find_each(&:destroy!)
          Order.find_in_batches(&:clear)
          items.each(&:delete_all)
        end
      end
    RUBY

    assert_equal %w[ in_batches each each_record ], offenses.map { it.highlighted_area.source }
  end

  test "allows normal CRUD unknown receiver and a reassigned variable" do
    assert_no_offense <<~RUBY
      class Order < ApplicationRecord
      end

      class OrdersController < ApplicationController
        def update
          Order.find(params[:id]).update!(status: "closed")
          order = Order.first
          order = gateway.document
          order.update_columns(status: "closed")
          gateway.response.delete_all
        end
      end

      class Maintenance
        def clean
          Order.delete_all
        end
      end
    RUBY
  end

  test "finds a model through the project index" do
    assert_offense <<~RUBY, count: 1, project_sources: { "app/models/order.rb" => "class Order < ActiveRecord::Base; end" }
      class OrdersController < ApplicationController
        def update
          Order.where(ready: true).update_all(status: :closed)
        end
      end
    RUBY
  end

  test "leaves indexed nonmodels and reassigned block variables alone" do
    assert_no_offense <<~RUBY, project_sources: { "app/models/order.rb" => "class Order < ActiveRecord::Base; end", "app/models/reports.rb" => "module Reports; end" }
      class OrdersController < ApplicationController
        def update
          order = Order.find(1)
          records.each do |order|
            order.update_columns(status: :closed)
          end
          Reports.update_all(status: :closed)
          Missing.where(ready: true).update_all(status: :closed)
        end
      end
    RUBY
  end

  test "reports a low level write from an included controller module" do
    sources = {
      "app/controllers/orders_controller.rb" => "class OrdersController < ApplicationController; include Pruning; end"
    }

    assert_offense <<~RUBY, count: 1, file: "app/controllers/concerns/pruning.rb", project_sources: sources
      class Order < ApplicationRecord; end

      module Pruning
        def clean
          Order.delete_all
        end
      end
    RUBY
  end

  test "leaves a model concern and a non Rails controller namesake alone" do
    assert_no_offense <<~RUBY, file: "app/controllers/concerns/pruning.rb"
      module Pruning
        extend ActiveSupport::Concern

        def clean
          Order.delete_all
        end
      end

      class Order < ApplicationRecord
        include Pruning
      end

      class DeviceController; end

      class Device < DeviceController
        def clean
          Order.delete_all
        end
      end

      Order.delete_all
    RUBY
  end

  test "reports writes in attached and passed controller callbacks" do
    assert_offense <<~RUBY, count: 3
      class Order < ApplicationRecord; end

      class OrdersController < ApplicationController
        before_action do
          Order.update_all(archived: true)
        end

        with_options only: :archive do |callbacks|
          callbacks.prepend_before_action { Order.delete_all }
        end

        refresh = -> { Order.touch_all }
        set_callback(:process_action, :after, &refresh)
      end
    RUBY
  end

  test "reports a callback block installed by a controller concern in a separate file" do
    sources = {
      "app/controllers/orders_controller.rb" => "class OrdersController < ApplicationController; include Pruning; end"
    }

    assert_offense <<~RUBY, count: 1, file: "app/controllers/concerns/pruning.rb", project_sources: sources
      class Order < ApplicationRecord; end

      module Pruning
        extend ActiveSupport::Concern

        included do
          after_action { Order.update_all(archived: true) }
        end
      end
    RUBY
  end

  test "leaves deferred blocks and unrelated callback chains outside controller methods alone" do
    assert_no_offense <<~RUBY
      class Order < ApplicationRecord; end

      class OrdersController < ApplicationController
        store_for_maintenance { Order.delete_all }
        other.before_action { Order.delete_all }
        set_callback(:refresh, :before) { Order.touch_all }
      end
    RUBY
  end

  test "reports callback bypasses and single row inserts while allowing callback friendly CRUD" do
    assert_offense <<~RUBY, count: 7
      class Order < ApplicationRecord; end
      class OrdersController < ApplicationController
        def update
          order = Order.find(params[:id])
          order.update_attribute!(:status, "closed")
          order.increment!(:attempts)
          Order.upsert(number: 42)
          Order.where.missing(:entries).delete_by(status: "old")
          Order.in_batches { |batch| batch.touch_all }
          order.save(validate: false)
          order.save!(context: :sync, validate: false)
          order.save!(validate: true)
          order.save!(validate: false, **request_options)
          order.save!(touch: false)
          order.save!
          order.destroy!
          order.touch
        end
      end
    RUBY
  end

  test "reports save with a known validation bypass inside a local keyword splat" do
    offenses = assert_offense <<~RUBY, count: 2
      class Order < ApplicationRecord; end
      class OrdersController < ApplicationController
        def update
          order = Order.find(params[:id])
          validate = false
          direct = { validate: validate }
          overriding = { validate: false }
          order.save!(**direct)
          order.save(validate: true, **overriding)
        end
      end
    RUBY

    assert_equal %w[ save! save ], offenses.map { it.location.source }
  end

  test "honors overrides and leaves mutated or unknown keyword hashes unresolved" do
    assert_no_offense <<~RUBY
      class Order < ApplicationRecord; end
      class OrdersController < ApplicationController
        def update
          order = Order.find(params[:id])
          defaults = { validate: false }
          modified = { validate: false }
          modified[:validate] = true
          order.save!(**defaults, validate: true)
          order.save!(**modified)
          order.save!(validate: false, **request_options)
        end
      end
    RUBY
  end

  test "reports a validation bypass followed by an empty nil keyword expansion" do
    assert_offense <<~RUBY, count: 1
      class Order < ApplicationRecord; end
      class OrdersController < ApplicationController
        def update
          extra = nil
          Order.first.save!(validate: false, **extra)
        end
      end
    RUBY
  end

  test "reports a validation bypass even when an expanded hash contains the string key" do
    assert_offense <<~RUBY, count: 1
      class Order < ApplicationRecord; end
      class OrdersController < ApplicationController
        def update
          extra = { "validate" => true }
          Order.first.save!(validate: false, **extra)
        end
      end
    RUBY
  end

  test "does not assume a later when alternative has assigned the receiver" do
    source = <<~RUBY
      class Order < ApplicationRecord; end

      class OrdersController < ApplicationController
        def update
          @order = Preview.new
          case 1
          when 1, @order = Order.first
            @order.update_columns(status: :closed)
          end
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("when 1, @order = Order.first", "when @order = Order.first, 1"), count: 1
  end
end

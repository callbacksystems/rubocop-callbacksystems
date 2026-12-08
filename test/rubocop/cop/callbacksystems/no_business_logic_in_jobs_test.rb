require_relative "../../../test_helper"

class NoBusinessLogicInJobsTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::NoBusinessLogicInJobs

  test "reports record selection and state changes implemented in perform" do
    assert_offense <<~RUBY, count: 2
      class Order < ApplicationRecord
      end

      class CloseOrdersJob < ApplicationJob
        def perform
          Order.where(status: "pending").find_each(&:close)
          Order.find(1).update!(status: "closed")
        end
      end
    RUBY
  end

  test "checks persistence operations in a callable invoked by perform" do
    source = <<~RUBY
      class Order < ApplicationRecord; end

      class CloseOrdersJob < ApplicationJob
        def perform
          close = -> { Order.where(open: true).update_all(open: false) }
          close.call
        end
      end
    RUBY

    assert_offense source, count: 2
    assert_no_offense source.sub("close.call", "queue(close)")
  end

  test "reports batch writes passed as symbols in perform" do
    assert_offense <<~RUBY, count: 2
      class Order < ApplicationRecord; end

      class PurgeOrdersJob < ApplicationJob
        def perform
          Order.find_each(&:destroy!)
          batches = Order.in_batches
          batches.each(&:delete_all)
        end
      end
    RUBY
  end

  test "allows named operations custom receivers scheduling and deferred blocks" do
    assert_no_offense <<~RUBY
      class Order < ApplicationRecord
      end

      class CloseOrdersJob < ApplicationJob
        retry_on IOError

        def perform
          Order.pending_closures.find_each(&:close)
          gateway.where(status: "pending")
          -> { Order.where(status: "pending") }
        end

        def preview
          Order.where(status: "pending")
        end
      end
    RUBY
  end

  test "checks perform when its definition is wrapped in a visibility modifier" do
    assert_offense <<~RUBY, count: 2
      class Order < ApplicationRecord; end

      class CloseOrdersJob < ApplicationJob
        private def perform
          Order.where(status: "pending").update_all(status: "closed")
        end
      end
    RUBY
  end

  test "reports association and attachment writes without confusing ordinary collections" do
    offenses = assert_offense <<~RUBY, count: 2
      class Order < ApplicationRecord
        has_many :lines
        has_one_attached :invoice
      end

      class CloseOrdersJob < ApplicationJob
        def perform
          Order.find(1).lines.clear
          Order.find(1).invoice.purge
          [].clear
          gateway.purge
        end
      end
    RUBY

    assert_equal %w[ clear purge ], offenses.map { it.highlighted_area.source }
  end

  test "leaves perform methods on other objects and on the singleton side alone" do
    assert_no_offense <<~RUBY
      class Order < ActiveRecord::Base
      end

      def perform
        Order.where(active: true)
      end

      class Preview
        def perform
          Order.where(active: true)
        end
      end

      class CloseOrdersJob < ApplicationJob
        class << self
          def perform
            Order.where(active: true)
          end
        end
      end
    RUBY
  end

  test "recognizes inherited jobs and Rails persistence APIs across files" do
    files = { "app/jobs/base_job.rb" => "class BaseJob < ActiveJob::Base; end" }

    assert_offense <<~RUBY, count: 4, project_sources: files
      class Order < ApplicationRecord; end
      class BackfillJob < BaseJob
        def perform
          Order.with(eligible: Order.all).upsert(number: 4)
          Order.where.associated(:lines).touch_all
        end
      end
    RUBY
  end
end

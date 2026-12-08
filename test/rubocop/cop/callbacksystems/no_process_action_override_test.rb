require_relative "../../../test_helper"

class NoProcessActionOverrideTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::NoProcessActionOverride

  test "reports an instance dispatcher in a controller and a plain controller concern" do
    assert_offense <<~RUBY, count: 2, file: "app/controllers/concerns/localized.rb"
      module Localized
        def process_action(...) = super
      end

      class OrdersController < ApplicationController
        include Localized

        private
          def process_action(...) = super
      end
    RUBY
  end

  test "leaves a callback unrelated classes and singleton definitions alone" do
    assert_no_offense <<~RUBY
      def process_action = true

      class Workflow
        def process_action = true
      end

      class OrdersController < ApplicationController
        around_action :localize

        class << self
          def process_action = true
        end
      end
    RUBY
  end

  test "reports named installations through define_method and aliases on controller instances" do
    offenses = assert_offense <<~RUBY, count: 4
      class OrdersController < ApplicationController
        define_method(:process_action) { |*arguments| super(*arguments) }
        alias process_action local_dispatch
        send(:alias_method, :process_action, :local_dispatch)
      end

      OrdersController.define_method(:process_action, override)
    RUBY

    assert_equal [ ":process_action", "process_action", ":process_action", ":process_action" ],
      offenses.map { it.highlighted_area.source }
  end

  test "leaves installations on singleton classes and rebound receivers alone" do
    assert_no_offense <<~RUBY
      class Workflow; end

      class OrdersController < ApplicationController
        define_singleton_method(:process_action) { :metadata }
        define_method(:custom_dispatch) { :metadata }
        alias local_dispatch custom_dispatch

        class << self
          define_method(:process_action) { :metadata }
          alias process_action status
        end

        Workflow.define_method(:process_action) { :work }
        factory.class_eval { define_method(:process_action) { :work } }
      end
    RUBY
  end

  test "reports installations through local aliases of the controller class" do
    assert_offense <<~RUBY, count: 3
      class OrdersController < ApplicationController
        target = self
        target.define_method(:process_action) { |*arguments| super(*arguments) }
        target.send(:alias_method, :process_action, :custom_dispatch)

        def custom_dispatch(...) = super
      end

      controller = OrdersController
      controller.define_method(:process_action) { |*arguments| super(*arguments) }
    RUBY
  end

  test "reports instance dispatch defined in class evaluations or installed on captured controller self" do
    assert_offense <<~RUBY, count: 2, project_sources: {}
      class OrdersController < ApplicationController
        target = self
        Object.new.instance_eval do
          target.define_method(:process_action) { |*arguments| :replaced }
        end
      end

      OrdersController.class_eval do
        def process_action(...) = super
      end

      Object.class_eval do
        def process_action = true
      end
    RUBY
  end

  test "leaves definitions inside a custom class evaluator whose block retains its original receiver alone" do
    assert_no_offense <<~RUBY, project_sources: {}
      class OrdersController < ApplicationController
        def self.class_eval(&operation)
          operation.call
        end
      end

      OrdersController.class_eval do
        def process_action(...) = super
      end
    RUBY
  end

  test "keeps the instance API and method syntax distinct inside instance_eval" do
    assert_offense <<~RUBY, count: 1, project_sources: {}
      class OrdersController < ApplicationController
      end

      OrdersController.instance_eval do
        def process_action(...) = super
      end

      OrdersController.instance_eval do
        define_method(*[:process_action]) { :replacement }
      end
    RUBY
  end

  test "leaves definitions alone when the evaluator was overridden outside the owner body" do
    [
      "def OrdersController.class_eval(&operation) = operation.call",
      "OrdersController.define_singleton_method(:class_eval) { |&operation| operation.call }",
      "class << OrdersController; def class_eval(&operation) = operation.call; end"
    ].each do |override|
      assert_no_offense <<~RUBY
        class OrdersController < ApplicationController
        end

        #{override}

        OrdersController.class_eval do
          def process_action(...) = super
        end
      RUBY
    end
  end

  test "uses a module's singleton dispatcher for evaluators defined in another file" do
    sources = {
      "app/controllers/concerns/auditable.rb" => <<~RUBY
        module Auditable
        end
        def Auditable.class_eval(&operation) = operation.call
      RUBY
    }

    assert_no_offense <<~RUBY, file: "app/controllers/orders_controller.rb", project_sources: sources
      require_relative "concerns/auditable"

      class OrdersController < ApplicationController
        include Auditable
      end

      Auditable.class_eval do
        def process_action(...) = super
      end
    RUBY
  end

  test "leaves an ordinary locale callback alone" do
    assert_no_offense <<~RUBY, file: "app/controllers/concerns/localized.rb"
      module Localized
        extend ActiveSupport::Concern

        included { around_action :switch_locale }

        def switch_locale(&action)
          I18n.with_locale(locale_for_request, &action)
        end
      end
    RUBY
  end

  test "finds an included module and the controller ancestry across files" do
    sources = {
      "app/controllers/admin/orders_controller.rb" => <<~RUBY,
        module Admin
          class OrdersController < Gateway
            prepend Localized
          end
        end
      RUBY
      "app/controllers/admin/gateway.rb" => "class Admin::Gateway < ActionController::API; end"
    }

    assert_offense <<~RUBY, count: 1, file: "app/controllers/concerns/admin/localized.rb", project_sources: sources
      module Admin::Localized
        extend ActiveSupport::Concern

        def process_action(...) = super

        class Strategy
          def process_action = :work
        end
      end
    RUBY
  end

  test "leaves a concern without a static controller inclusion alone" do
    sources = {
      "app/controllers/orders_controller.rb" => <<~RUBY,
        class OrdersController < ApplicationController
          extend Localized
          include Localized if false
        end
      RUBY
      "app/models/order.rb" => "class Order < ApplicationRecord; include Localized; end"
    }

    assert_no_offense <<~RUBY, file: "app/controllers/concerns/localized.rb", project_sources: sources
      module Localized
        extend ActiveSupport::Concern

        def process_action = :work
      end
    RUBY
  end

  test "reports instance dispatchers when the controller and its base are reopened" do
    sources = { "app/controllers/application_controller.rb" => "class ApplicationController < ActionController::Base; end" }

    assert_offense <<~RUBY, count: 1, file: "app/controllers/orders_controller.rb", project_sources: sources
      class ApplicationController
        def default_title = "Orders"
      end

      class OrdersController < ApplicationController
      end

      class OrdersController
        def process_action(...) = super
      end
    RUBY
  end
end

require "test_helper"

class RuboCop::Cop::Callbacksystems::NoWritesInGetActionsTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::NoWritesInGetActions

  test "uses the exposed alias name for GET dispatch visibility and callbacks" do
    offenses = assert_offense <<~RUBY, count: 2
      class OrdersController < ApplicationController
        before_action :refresh_visit, only: :show

        def render_and_refresh
          RefreshJob.perform_later
        end

        alias_method :show, :render_and_refresh
        alias index render_and_refresh
        private :index, :render_and_refresh

        def refresh_visit
          VisitJob.perform_later
        end
      end
    RUBY

    assert offenses.all? { it.message.include?("`show` serves GET") }
  end

  test "honors visibility captured at the alias and public exposure after it" do
    assert_offense <<~RUBY, count: 1
      class OrdersController < ApplicationController
        private def refresh = RefreshJob.perform_later

        alias edit refresh
        alias_method :show, :edit
        public :show
      end
    RUBY
  end

  test "names all public actions that reach the same write through aliases" do
    offenses = assert_offense <<~RUBY, count: 1
      class OrdersController < ApplicationController
        def render_and_refresh = RefreshJob.perform_later

        alias_method :show, :render_and_refresh
        alias index render_and_refresh
      end
    RUBY

    assert_includes offenses.first.message, "`show` serves GET"
    assert_includes offenses.first.message, "`index` serves GET"
  end

  test "follows GET aliases to methods in a superclass and an included module" do
    assert_offense <<~RUBY, count: 2, project_sources: {}
      class BaseController < ApplicationController
        def snapshot = SnapshotJob.perform_later
      end

      module Refreshes
        def refresh = RefreshJob.perform_later
      end

      class OrdersController < BaseController
        include Refreshes
        alias show snapshot
        alias_method(*[:index, :refresh])
      end
    RUBY
  end

  test "follows super from the definition an included alias captures" do
    assert_offense <<~RUBY, count: 1
      module Refreshes
        def refresh = super
      end

      class BaseController < ApplicationController
        def refresh = RefreshJob.perform_later
      end

      class OrdersController < BaseController
        include Refreshes
        alias show refresh
      end
    RUBY
  end

  test "applies a prior ancestor reopening to the implementation and visibility an alias captures" do
    source = <<~RUBY
      module NoTracking
        def refresh = head(:ok)
      end

      class BaseController < ApplicationController
        def refresh = RefreshJob.perform_later
      end

      class BaseController
        prepend NoTracking
      end

      class OrdersController < BaseController
        alias show refresh
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_no_offense source.sub("prepend NoTracking", "private :refresh"), project_sources: {}
  end

  test "reports an aliased write even when an ancestor replaces the method later" do
    assert_offense <<~RUBY, count: 1, project_sources: {}
      class BaseController < ApplicationController
        def refresh = RefreshJob.perform_later
      end

      class OrdersController < BaseController
        alias show refresh
      end

      class BaseController
        def refresh = head(:ok)
        private :refresh
      end
    RUBY
  end

  test "checks a controller when a separate entry point loads only an ancestor reopening" do
    sources = {
      "app/controllers/base_controller.rb" => "class BaseController < ApplicationController; def audit = nil; end",
      "app/controllers/audit_patch.rb" => "class BaseController; def audit = Audit.create!; end",
      "app/controllers/boot.rb" => 'require_relative "orders_controller"',
      "app/controllers/preload.rb" => 'require_relative "audit_patch"'
    }

    assert_no_offense <<~RUBY, file: "app/controllers/orders_controller.rb", project_sources: sources
      require_relative "base_controller"
      require_relative "audit_patch"

      class OrdersController < BaseController
        def show = audit
      end
    RUBY
  end

  test "captures visibility from the receiving controller before aliasing an autoloaded method" do
    source = <<~RUBY
      class OrdersController < BaseController
        private :refresh
        alias show refresh
      end
    RUBY
    file = "app/controllers/orders_controller.rb"
    parents = {
      "app/controllers/base_controller.rb" => <<~RUBY
        class BaseController < ApplicationController
          def refresh = RefreshJob.perform_later
        end
      RUBY
    }

    assert_no_offense source, file:, project_sources: parents
    assert_offense source.sub("private :refresh", "public :refresh"), file:, project_sources: parents
  end

  test "retains the visibility assigned to a captured alias from a separate file" do
    source = <<~RUBY
      require_relative "refreshes"

      class OrdersController < ApplicationController
        prepend Refreshes
        alias show refresh
      end
    RUBY
    mixin = <<~RUBY
      module Refreshes
        private def perform_refresh = RefreshJob.perform_later

        alias refresh perform_refresh
        public :refresh
      end
    RUBY
    file = "app/controllers/orders_controller.rb"
    mixin_path = "app/controllers/refreshes.rb"

    offenses = assert_offense source, count: 1, file:, project_sources: { mixin_path => mixin }

    assert_equal "alias show refresh", offenses.first.highlighted_area.source
    assert_no_offense source, file:, project_sources: { mixin_path => mixin.sub("  public :refresh\n", "") }
  end

  test "registers offense for update! in show" do
    assert_offense <<~RUBY, file: "app/controllers/messages_controller.rb"
      class MessagesController < ApplicationController
        def show
          @message = Message.find(params[:id])
          @message.update!(read_at: Time.current)
        end
      end
    RUBY
  end

  test "registers offense for touch in show" do
    assert_offense <<~RUBY, file: "app/controllers/messages_controller.rb"
      class MessagesController < ApplicationController
        def show
          @message.touch
        end
      end
    RUBY
  end

  test "registers offense for create in new action" do
    assert_offense <<~RUBY, file: "app/controllers/users_controller.rb"
      class UsersController < ApplicationController
        def new
          @user = User.create
        end
      end
    RUBY
  end

  test "registers offense for destroy_all in index" do
    assert_offense <<~RUBY, file: "app/controllers/sessions_controller.rb"
      class SessionsController < ApplicationController
        def index
          Session.expired.destroy_all
        end
      end
    RUBY
  end

  test "registers offense for find_or_create_by in edit" do
    assert_offense <<~RUBY, file: "app/controllers/settings_controller.rb"
      class SettingsController < ApplicationController
        def edit
          @setting = Setting.find_or_create_by(user: current_user)
        end
      end
    RUBY
  end

  test "registers offense for perform_later in show" do
    assert_offense <<~RUBY, file: "app/controllers/messages_controller.rb"
      class MessagesController < ApplicationController
        def show
          ReadReceiptJob.perform_later(params[:id])
        end
      end
    RUBY
  end

  test "registers offense for deliver_later in show" do
    assert_offense <<~RUBY, file: "app/controllers/messages_controller.rb"
      class MessagesController < ApplicationController
        def show
          MessageMailer.opened(@message).deliver_later
        end
      end
    RUBY
  end

  test "registers offense for any method ending in _later" do
    assert_offense <<~RUBY, file: "app/controllers/boards_controller.rb"
      class BoardsController < ApplicationController
        def show
          @board.refresh_later
        end
      end
    RUBY
  end

  test "registers offense for deliver_now in show" do
    assert_offense <<~RUBY, file: "app/controllers/messages_controller.rb"
      class MessagesController < ApplicationController
        def show
          MessageMailer.opened(@message).deliver_now
        end
      end
    RUBY
  end

  test "registers offense for write inside a block in the action" do
    assert_offense <<~RUBY, file: "app/controllers/messages_controller.rb"
      class MessagesController < ApplicationController
        def show
          respond_to do |format|
            format.html { @message.touch }
          end
        end
      end
    RUBY
  end

  test "registers offense for safe navigation write" do
    assert_offense <<~RUBY, file: "app/controllers/messages_controller.rb"
      class MessagesController < ApplicationController
        def show
          @message&.touch
        end
      end
    RUBY
  end

  test "allows writes in create" do
    assert_no_offense <<~RUBY, file: "app/controllers/users_controller.rb"
      class UsersController < ApplicationController
        def create
          @user = User.create!(user_params)
        end
      end
    RUBY
  end

  test "allows writes in update" do
    assert_no_offense <<~RUBY, file: "app/controllers/users_controller.rb"
      class UsersController < ApplicationController
        def update
          @user.update!(user_params)
        end
      end
    RUBY
  end

  test "allows writes in destroy" do
    assert_no_offense <<~RUBY, file: "app/controllers/users_controller.rb"
      class UsersController < ApplicationController
        def destroy
          @user.destroy!
        end
      end
    RUBY
  end

  test "allows writes in class methods written in a singleton section" do
    assert_no_offense <<~RUBY, file: "app/controllers/users_controller.rb"
      class UsersController < ApplicationController
        class << self
          def show
            User.update_all(active: true)
          end
        end
      end
    RUBY
  end

  test "allows writes in a method owned by an anonymous class inside a controller" do
    assert_no_offense <<~RUBY, file: "app/controllers/users_controller.rb"
      class UsersController < ApplicationController
        Handler = Class.new do
          def show
            User.update_all(active: true)
          end
        end
      end
    RUBY
  end

  test "allows reads in GET actions" do
    assert_no_offense <<~RUBY, file: "app/controllers/users_controller.rb"
      class UsersController < ApplicationController
        def index
          @users = User.active.order(:name)
        end

        def show
          @user = User.find(params[:id])
        end
      end
    RUBY
  end

  test "allows building an unsaved record in new" do
    assert_no_offense <<~RUBY, file: "app/controllers/users_controller.rb"
      class UsersController < ApplicationController
        def new
          @user = User.new
        end
      end
    RUBY
  end

  test "allows request state updates in GET actions" do
    assert_no_offense <<~RUBY, file: "app/controllers/sessions_controller.rb"
      class SessionsController < ApplicationController
        def new
          session.update(return_to: request.referer)
        end
      end
    RUBY
  end

  test "allows in-memory collection edits in the action and in a model class method it calls" do
    assert_no_offense <<~RUBY
      class Report < ApplicationRecord
        def self.metadata
          { label: "old" }.update(label: "new")
        end
      end

      class ReportsController < ApplicationController
        def show
          values = ["old"]
          values.delete("old")
          Report.metadata
        end
      end
    RUBY
  end

  test "allows helpers to edit their bound in-memory and request-state receivers" do
    source = <<~RUBY
      class ReportsController < ApplicationController
        def show
          redact({ token: :secret })
          redact([:token])
          redact(session)
          rename({ label: "old" })
        end

        private
          def redact(values)
            values.delete(:token)
          end

          def rename(values)
            values.update(label: "new")
          end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("redact([:token])", "redact(access_token)"), count: 1
    assert_offense source.sub('rename({ label: "old" })', "rename(report)"), count: 1
  end

  test "retains writes to records yielded by opaque iterators in both actions and callback blocks" do
    assert_offense <<~RUBY, count: 2
      class ReportsController < ApplicationController
        before_action do
          Report.find_each { |record| record.delete }
        end

        def show
          Report.where(archived: true).each { |record| record.delete }
        end
      end
    RUBY
  end

  test "allows request state changes through captured methods and reflective receiver hops" do
    offenses = assert_offense <<~RUBY, count: 1
      class FiltersController < ApplicationController
        def show
          method(:params).call.public_send(:delete, :state)
          method(:params).call.public_send(:require, :filter).delete(:state)
          method(:account).call.public_send(:delete)
        end
      end
    RUBY

    assert_equal "method(:account).call.public_send(:delete)", offenses.first.highlighted_area.source
  end

  test "allows updates through a request state chain" do
    assert_no_offense <<~RUBY, file: "app/controllers/sessions_controller.rb"
      class SessionsController < ApplicationController
        def show
          response.headers.update("X-Frame-Options" => "DENY")
        end
      end
    RUBY
  end

  test "allows updates through a safely navigated request state chain" do
    assert_no_offense <<~RUBY, file: "app/controllers/sessions_controller.rb"
      class SessionsController < ApplicationController
        def show
          response&.headers&.update("X-Frame-Options" => "DENY")
        end
      end
    RUBY
  end

  test "allows updates through explicitly self-qualified and parenthesized request state" do
    assert_no_offense <<~RUBY, file: "app/controllers/sessions_controller.rb"
      class SessionsController < ApplicationController
        def show
          self.response.headers.update("X-Frame-Options" => "DENY")
          (session).update(return_to: request.referer)
        end
      end
    RUBY
  end

  test "recognizes a request-state chain deeper than Ruby's call stack" do
    response = RuboCop::AST::SendNode.new(:send, [ nil, :response ])
    receiver = 5_000.times.reduce(response) do |chain, _|
      RuboCop::AST::SendNode.new(:send, [ chain, :headers ])
    end

    request_state = RuboCop::Cop::Callbacksystems::NoWritesInGetActions::GetAction::RequestStateReceiver.new(receiver)
    receiver_path = RuboCop::Cop::Callbacksystems::NoWritesInGetActions::GetAction::RequestStateReceiver::ReceiverPath

    assert request_state.request_state?
    assert_equal 5_001, receiver_path.new(receiver).each.count
  end

  test "recognizes positional and keyword request state passed to local callables" do
    source = <<~RUBY
      class ReportsController < ApplicationController
        def show
          clear = ->(state) { state.delete(:notice) }
          clear.call(session)
          update = ->(state: flash) { state.update(ready: true) }
          update.call(state: response.headers)
          update.call
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("clear.call(session)", "clear.call(record)"), count: 1
    assert_offense source.sub("update.call(state: response.headers)", "update.call(state: record)"), count: 1
  end

  test "reports a job from an omitted callable default or a reflectively invoked bound method" do
    source = <<~RUBY
      class ReportsController < ApplicationController
        def show
          visit = ->(receipt: AuditJob.perform_later) { receipt }
          invoke = visit.public_method(:call)
          invoke.public_send(:call)
        end
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("invoke.public_send(:call)", "invoke.public_send(:call, receipt: nil)")
    assert_no_offense source.sub("invoke.public_send(:call)", "invoke.public_send(:call, invalid: nil)")
  end

  test "reports writes through callables that receive forwarded positionals and keywords" do
    assert_offense <<~RUBY, count: 1
      class ReportsController < ApplicationController
        def show
          relay("status", label: :today)
        end

        def relay(...)
          visit = ->(page, label:) { AuditJob.perform_later(page, label) }
          visit.call(...)
        end
      end
    RUBY
  end

  test "visits a gated callable only when its input permits the job" do
    source = <<~RUBY
      class ReportsController < ApplicationController
        def show
          visit = ->(publish: true) { AuditJob.perform_later if publish }
          visit.call(publish: false)
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("publish: false", "publish: true"), count: 1
  end

  test "does not report a statement after a lambda's break or skip the caller's continuation" do
    source = <<~RUBY
      class ReportsController < ApplicationController
        def show
          process = -> do
            break :skipped
            AuditJob.perform_later
          end
          process.call
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("process.call", "process.call\n    DeliveryJob.perform_later"), count: 1
    assert_offense source.sub("break :skipped", "items.each { break :skipped }"), count: 1
  end

  test "uses a callable's concrete argument to select matching case branches" do
    source = <<~RUBY
      class ReportsController < ApplicationController
        def show
          process = ->(mode) do
            case mode
            when :publish then AuditJob.perform_later
            else :discarded
            end
          end
          process.call(:skip)
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("process.call(:skip)", "process.call(:publish)"), count: 1
  end

  test "does not exclude a case branch based on the original value of a mutated argument" do
    source = <<~RUBY
      class ReportsController < ApplicationController
        def show
          process = ->(mode) do
            mode.replace("publish")
            case mode
            when "publish" then AuditJob.perform_later
            else :discarded
            end
          end
          process.call("skip")
        end
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub('mode.replace("publish")', "nil")
  end

  test "retains cases that might match through a refinement" do
    assert_offense <<~RUBY, count: 1
      module Policy
        refine Symbol do
          def ===(other) = self == :publish && other == :skipped
        end
      end

      using Policy

      class ReportsController < ApplicationController
        def show
          case :skipped
          when :publish then AuditJob.perform_later
          else :discarded
          end
        end
      end
    RUBY
  end

  test "does not assume a caller value survives a default that reassigns it" do
    source = <<~RUBY
      class ReportsController < ApplicationController
        def show
          visit = ->(enabled, prepare = (enabled = true)) { AuditJob.perform_later if enabled }
          visit.call(false)
        end
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("visit.call(false)", "visit.call(false, false)")
  end

  test "observes immediate nonlocal returns even if the callable is stored later" do
    source = <<~RUBY
      class ReportsController < ApplicationController
        def show
          stop = proc { return :done }
          stop.call
          @stop = stop
          AuditJob.perform_later
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("stop.call\n    @stop = stop", "@stop = stop\n    stop.call"), count: 1
  end

  test "allows a write captured in a callable that the action does not execute" do
    assert_no_offense <<~RUBY, file: "app/controllers/messages_controller.rb"
      class MessagesController < ApplicationController
        def show
          -> { Message.delete_all }
        end
      end
    RUBY
  end

  test "allows a write captured in a Proc constructor that the action does not execute" do
    assert_no_offense <<~RUBY, file: "app/controllers/messages_controller.rb"
      class MessagesController < ApplicationController
        def show
          operation = Proc.new { Message.delete_all }
          render json: operation
        end
      end
    RUBY
  end

  test "allows a write in a nested instance method definition" do
    assert_no_offense <<~RUBY, file: "app/controllers/messages_controller.rb"
      class MessagesController < ApplicationController
        def show
          def delete_all
            Message.delete_all
          end
        end
      end
    RUBY
  end

  test "allows a write in a nested singleton method definition" do
    assert_no_offense <<~RUBY, file: "app/controllers/messages_controller.rb"
      class MessagesController < ApplicationController
        def show
          def self.delete_all
            Message.delete_all
          end
        end
      end
    RUBY
  end

  test "reports a write while opening a singleton class and leaves its nested methods alone" do
    offenses = assert_offense <<~RUBY, count: 1
      class OrdersController < ApplicationController
        def show
          class << Object.new
            AuditJob.perform_later

            def later = OtherJob.perform_later
          end
        end
      end
    RUBY

    assert_equal "AuditJob.perform_later", offenses.first.highlighted_area.source
  end

  test "traces writes in singleton class bodies from controller and model helpers" do
    offenses = assert_offense <<~RUBY, count: 2
      class Order < ApplicationRecord
        def self.record_view
          class << Object.new
            ModelAuditJob.perform_later
          end
        end
      end

      class OrdersController < ApplicationController
        def show
          record_visit
          Order.record_view
        end

        private
          def record_visit
            class << Object.new
              ControllerAuditJob.perform_later
            end
          end
      end
    RUBY

    assert_equal %w[ record_visit record_view ], offenses.map { it.highlighted_area.source }
  end

  test "registers offense for update_all in index" do
    assert_offense <<~RUBY, file: "app/controllers/messages_controller.rb"
      class MessagesController < ApplicationController
        def index
          Message.unread.update_all(read_at: Time.current)
        end
      end
    RUBY
  end

  test "allows writes in methods pushed to the model" do
    assert_no_offense <<~RUBY, file: "app/controllers/messages_controller.rb"
      class MessagesController < ApplicationController
        def show
          @message.mark_as_read
        end
      end
    RUBY
  end

  test "does not apply to non-controller classes" do
    assert_no_offense <<~RUBY, file: "app/models/message.rb"
      class Message < ApplicationRecord
        def show
          touch
        end
      end
    RUBY
  end

  test "allows a method written at the top level, outside any controller" do
    assert_no_offense <<~RUBY
      def show
        Post.create!(title: "one")
      end
    RUBY
  end

  test "registers offense for a write called without a receiver" do
    assert_offense <<~RUBY, count: 2, file: "app/controllers/widgets_controller.rb"
      class WidgetsController < ApplicationController
        def show
          update(status: "seen")
          update!(status: "seen")
        end
      end
    RUBY
  end

  test "reports a path through a helper inherited in the same file" do
    assert_offense <<~RUBY, count: 1
      class BaseController < ApplicationController
        private
          def mark_read
            persist_receipt
          end

          def persist_receipt
            receipt.update!(read: true)
          end
      end

      class MessagesController < BaseController
        def show
          self.mark_read
        end
      end
    RUBY
  end

  test "terminates cycles and reports a write through a helper regardless of its model name" do
    assert_offense <<~RUBY, count: 1
      class MessagesController < ApplicationController
        def show
          record_access
          message.mark_as_read
          cycle
        end

        private
          def record_access
            AdminAuditLog.create!(action: "viewed")
          end

          def cycle
            again
          end

          def again
            cycle
          end
      end
    RUBY
  end

  test "reports an inherited helper resolved from an indexed base controller" do
    sources = { "app/controllers/base_controller.rb" => <<~RUBY }
      class BaseController < ApplicationController
        def close_old_orders
          Order.where(expired: true).update_all(status: :closed)
        end
      end
    RUBY

    assert_offense <<~RUBY, count: 1, project_sources: sources
      class OrdersController < BaseController
        def index
          close_old_orders
        end
      end
    RUBY
  end

  test "follows only reachable branches when tracing writes through a helper" do
    source = <<~RUBY
      class OrdersController < ApplicationController
        def show = record_visit

        private
          def record_visit
            AuditJob.perform_later if false
            :safe
          end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("if false", "if true"), count: 1
    assert_no_offense source.sub("AuditJob.perform_later if false", "return :safe\n    AuditJob.perform_later")
  end

  test "uses the actual arguments of a controller helper to prune branches" do
    source = <<~RUBY
      class OrdersController < ApplicationController
        def show = refresh(write: false)

        private
          def refresh(write: true)
            should_write = write
            return unless should_write

            AuditJob.perform_later
          end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("write: false", "write: true"), count: 1
    assert_offense source.sub("refresh(write: false)", "refresh"), count: 1
  end

  test "passes the actual invocation frame to helpers called in lambdas and array blocks" do
    source = <<~RUBY
      class OrdersController < ApplicationController
        def show
          visit = ->(enabled) { refresh(enabled) }
          visit.call(false)
          [false].each { |enabled| refresh(enabled) }
        end

        private
          def refresh(write)
            AuditJob.perform_later if write
          end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("visit.call(false)", "visit.call(true)"), count: 1
    assert_offense source.sub("[false].each", "[false, true].each"), count: 1
  end

  test "distinguishes break, next and return while following literal array blocks" do
    source = <<~RUBY
      class OrdersController < ApplicationController
        def show
          [false, true].each do |enabled|
            break unless enabled

            refresh(enabled)
          end
        end

        private
          def refresh(write)
            AuditJob.perform_later if write
          end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("break unless enabled", "next unless enabled"), count: 1
    after_loop = source.sub("    end\n  end", "    end\n    SummaryJob.perform_later\n  end")

    assert_offense after_loop, count: 1
    assert_no_offense after_loop.sub("break unless enabled", "return unless enabled")
  end

  test "carries helper arguments across subsequent calls and implicit super" do
    source = <<~RUBY
      class BaseController < ApplicationController
        private
          def refresh(write:)
            AuditJob.perform_later if write
          end
      end

      class OrdersController < BaseController
        def show = record_visit(false)

        private
          def record_visit(enabled) = refresh(write: enabled)
          def refresh(write:) = super
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("record_visit(false)", "record_visit(true)"), count: 1
  end

  test "does not enter a helper that rejects the call arguments" do
    source = <<~RUBY
      class OrdersController < ApplicationController
        def show
          refresh(archive: true)
        rescue ArgumentError
          nil
        end

        private
          def refresh(write: true)
            AuditJob.perform_later if write
          end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("archive: true", "write: true"), count: 1
  end

  test "revisits recursive helper calls with different known arguments" do
    source = <<~RUBY
      class OrdersController < ApplicationController
        def show = refresh(true, write: false)

        private
          def refresh(again, write:)
            AuditJob.perform_later if write
            refresh(false, write: true) if again
          end
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("refresh(true, write: false)", "refresh(false, write: false)")
  end

  test "traces used positional and keyword defaults through a controller helper" do
    source = <<~RUBY
      class OrdersController < ApplicationController
        def show = record_visit

        private
          def record_visit(entry = ViewJob.perform_later, receipt: AuditJob.perform_later)
            [ entry, receipt ]
          end
      end
    RUBY

    assert_offense source, count: 1
    assert_offense source.sub("def show = record_visit", "def show = public_send(:record_visit, :entry)"), count: 1
    assert_no_offense source.sub("def show = record_visit", "def show = record_visit(:entry, receipt: :receipt)")
    assert_no_offense source.sub("def show = record_visit", "def show = record_visit(*arguments, **keywords)")
  end

  test "considers actual arguments to a model helper" do
    source = <<~RUBY
      class Order < ApplicationRecord
        def self.record_view(entry = ViewJob.perform_later)
          entry
        end
      end

      class OrdersController < ApplicationController
        def show = Order.record_view(**{})
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("**{}", "reason: :viewed")
  end

  test "uses bindings of a model helper to prune branches" do
    source = <<~RUBY
      class Order < ApplicationRecord
        def self.record_view(write)
          AuditJob.perform_later if write
        end
      end

      class OrdersController < ApplicationController
        def show = Order.record_view(false)
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("record_view(false)", "record_view(true)"), count: 1
  end

  test "does not enter the helper body after an evaluated default returns" do
    source = <<~RUBY
      class OrdersController < ApplicationController
        def show = record_visit

        private
          def record_visit(entry = ((return :skipped) if true))
            AuditJob.perform_later
          end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("def show = record_visit", "def show = record_visit(:entry)"), count: 1
  end

  test "uses explicit super arguments to determine whether a helper default runs" do
    source = <<~RUBY
      class BaseController < ApplicationController
        private
          def record_view(entry = ViewJob.perform_later) = entry
      end

      class OrdersController < BaseController
        def show = record_view

        private
          def record_view(entry = :given) = super()
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("super()", "super")
  end

  test "uses zero arguments forwarded by a parameterless helper" do
    source = <<~RUBY
      class BaseController < ApplicationController
        private
          def record_view(entry = ViewJob.perform_later) = entry
      end

      class OrdersController < BaseController
        def show = record_view

        private
          def record_view = super
      end
    RUBY

    assert_offense source, count: 1
    assert_offense source.sub("def record_view = super", "def record_view(&block) = super"), count: 1
    assert_no_offense source.sub("def record_view = super", "def record_view(entry = :given) = super")
  end

  test "traces an inherited helper with unresolved arguments and bounds its recursion" do
    source = <<~RUBY
      class BaseController < ApplicationController
        private
          def refresh(write)
            retry_refresh if write
          end
      end

      class OrdersController < BaseController
        def show = refresh(true)

        private
          def refresh(write)
            write = retry_required?
            super
          end

          def retry_refresh = refresh(false)
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("retry_refresh if write", "AuditJob.perform_later if write"), count: 1
  end

  test "only traces writes evaluated while testing defined?" do
    source = <<~RUBY
      class OrdersController < ApplicationController
        def show = defined?(AuditJob.perform_later)
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("perform_later)", "perform_later.wait)"), count: 1
  end

  test "leaves the active helper uncertain when a reflective require can preload a reopening" do
    sources = {
      "app/controllers/base_controller.rb" => "class BaseController < ApplicationController; end",
      "app/controllers/recording.rb" => "class BaseController; private def record_view = Audit.create!; end",
      "app/controllers/read_only.rb" => "class BaseController; private def record_view = :safe; end",
      "app/controllers/boot.rb" => <<~RUBY
        require_relative "base_controller"
        Kernel.public_send(:require, "recording")
        require_relative "orders_controller"
      RUBY
    }
    source = <<~RUBY
      require_relative "base_controller"
      require_relative "read_only"
      require_relative "recording"

      class OrdersController < BaseController
        def show = record_view
      end
    RUBY

    assert_no_offense source, file: "app/controllers/orders_controller.rb", project_sources: sources
    indirect = sources.transform_values do |body|
      body.sub('Kernel.public_send(:require, "recording")', 'def preload = require("recording"); preload')
    end

    assert_no_offense source, file: "app/controllers/orders_controller.rb", project_sources: indirect
    assert_offense source, count: 1, file: "app/controllers/orders_controller.rb",
      project_sources: sources.except("app/controllers/boot.rb")
  end

  test "declines duplicate helper definitions and does not trace blocks that rebind self" do
    assert_no_offense <<~RUBY
      class BaseController < ApplicationController
        def close_old_orders
          Order.where(expired: true).update_all(status: :closed)
        end
      end

      class OrdersController < BaseController
        def index
          close_old_orders
          proxy.instance_eval { save_request }
        end

        def close_old_orders = true
        def close_old_orders = false

        def save_request
          record.save!
        end
      end
    RUBY
  end
  test "reports a write without an explicit receiver reached through a helper" do
    assert_offense <<~RUBY
      class OrdersController < ApplicationController
        def show
          ensure_order
        end

        private
          def ensure_order
            create!
          end
      end
    RUBY
  end
  test "reports a matching before action and a direct write in a model class method" do
    assert_offense <<~RUBY, count: 2
      class Order < ApplicationRecord
        class << self
          def close_stale
            where(stale: true).update_all(status: :closed)
          end

          def latest
            order(:created_at).first
          end
        end

        def close_stale
          update!(status: :closed)
        end
      end

      class OrdersController < ApplicationController
        before_action :ensure_order, only: :update
        before_action :ensure_order, except: :show
        before_action :ensure_order, if: :authorized?
        before_action :ensure_order, only: action_names
        before_action :ensure_order, **options
        before_action :ensure_order, *callbacks
        before_action :ensure_order, only: [ :show, :edit ]
        before_action :missing_callback
        before_action :set_title

        def show
          Order.close_stale
          Order.latest
          Order.gateway_receipt
        end

        private
          def set_title
            @title = "Orders"
          end

          def ensure_order
            Order.create!
          end
      end
    RUBY
  end

  test "leaves a skipped callback and a callback with dynamic options alone" do
    assert_no_offense <<~RUBY
      class BaseController < ApplicationController
        before_action :write_to_order, only: configured_actions

        def write_to_order
          Order.create!
        end
      end

      class OrdersController < BaseController
        skip_before_action :write_to_order

        def show
          Order.find(params[:id])
        end
      end
    RUBY
  end

  test "checks after and around callbacks and applies skips per callback and action" do
    assert_offense <<~RUBY, count: 3
      class OrdersController < ApplicationController
        prepend_before_action :prepare
        append_after_action :notify
        around_action :around_read, only: "show"
        skip_before_action :prepare, only: :show
        skip_after_action :notify, only: :edit

        def show
          OrderMailer.opened.deliver_later!
        end

        private
          def prepare
            Order.create!
          end

          def notify
            OrderMailer.opened.deliver_now!
          end

          def around_read
            yield
            Order.where(active: true).touch_all
          end
      end
    RUBY
  end

  test "checks inline callback bodies and their helpers with the same action filters as named callbacks" do
    offenses = assert_offense <<~RUBY, count: 2
      class ReportsController < ApplicationController
        before_action only: :show do
          View.create!
        end

        after_action except: :show do
          record_index
        end

        before_action only: :create do
          View.create!
        end

        def index = head(:ok)
        def show = head(:ok)

        private
          def record_index
            View.create!
          end
      end
    RUBY

    by_callback = offenses.index_by { it.highlighted_area.source }

    assert_includes by_callback.fetch("before_action").message, "`show` serves GET requests"
    assert_includes by_callback.fetch("after_action").message, "`index` serves GET requests"
  end

  test "follows literal callback lambdas and procs with action filters" do
    offenses = assert_offense <<~RUBY, count: 2
      class ReportsController < ApplicationController
        before_action -> { View.create! }, only: :show
        after_action proc { self.record_index }, except: :show
        before_action -> { View.create! }, only: :create

        def index = head(:ok)
        def show = head(:ok)

        private
          def record_index
            View.create!
          end
      end
    RUBY
    by_callback = offenses.index_by { it.highlighted_area.source }

    assert_includes by_callback.fetch("before_action").message, "`show` serves GET requests"
    assert_includes by_callback.fetch("after_action").message, "`index` serves GET requests"
  end

  test "follows a forwarded literal lambda only for its matching action" do
    offenses = assert_offense <<~RUBY, count: 1
      class ReportsController < ApplicationController
        before_action(only: :show, &-> { View.create! })
        before_action(only: :update, &-> { View.create! })

        def index = head(:ok)
        def show = head(:ok)
      end
    RUBY

    assert_equal "before_action", offenses.first.highlighted_area.source
    assert_includes offenses.first.message, "`show` serves GET requests"
  end

  test "keeps callbacks potentially reachable through contextual or unknown skips" do
    offenses = assert_offense <<~RUBY, count: 2
      class ArticlesController < ApplicationController
        before_action :record_view, :record_access, :record_visit
        skip_before_action :record_view, only: :show, if: :crawler?
        skip_before_action :record_access, unless: :signed_in?
        skip_before_action :record_visit, **skip_options

        def show
          render plain: "article"
        end

        private
          def record_view
            Article.create!
          end

          def record_access
            Article.create!
          end

          def record_visit
            Article.create!
          end
      end
    RUBY

    assert_equal %w[ :record_access :record_visit ], offenses.map { it.highlighted_area.source }
  end

  test "honors the action filter when a skip declares raise false" do
    offenses = assert_offense <<~RUBY, count: 1
      class OrdersController < ApplicationController
        before_action :record_access
        before_action :remember_account
        skip_before_action :record_access, only: :edit, raise: false
        skip_before_action :remember_account, only: :show, raise: false

        def show
        end

        private
          def record_access
            Order.create!
          end

          def remember_account
            Account.create!
          end
      end
    RUBY

    assert_equal ":record_access", offenses.first.highlighted_area.source
  end

  test "a subclass can replace an inherited callback for a different action" do
    assert_no_offense <<~RUBY
      class BaseController < ApplicationController
        after_action :record_access

        def record_access
          Order.create!
        end
      end

      class OrdersController < BaseController
        append_after_action :record_access, only: :create

        def index
          Order.all
        end
      end
    RUBY
  end

  test "allows an inherited action replaced by an included module" do
    sources = { "app/controllers/concerns/safe_read.rb" => "module SafeRead; def show = head(:ok); end" }

    assert_no_offense <<~RUBY, project_sources: sources
      class BaseController < ApplicationController
        def show = prepare
        private def prepare = nil
      end

      class ArticlesController < BaseController
        include SafeRead

        private def prepare = Article.create!
      end
    RUBY
  end

  test "allows a writing action shadowed by a prepended module" do
    assert_no_offense <<~RUBY
      module SafeRead
        def show = head(:ok)
      end

      class ArticlesController < ApplicationController
        prepend SafeRead

        def show = Article.create!
      end
    RUBY
  end

  test "checks the effective GET action defined by a prepended module" do
    assert_offense <<~RUBY, count: 1
      module Tracking
        def show = record_view
      end

      class ArticlesController < ApplicationController
        prepend Tracking

        def show = head(:ok)

        private def record_view = View.create!
      end
    RUBY
  end

  test "checks the implementation reached through super from a module action" do
    offenses = assert_offense <<~RUBY, count: 1
      module Logging
        def show
          super
        end
      end

      class ArticlesController < ApplicationController
        prepend Logging

        def show = View.create!
      end
    RUBY

    assert_equal "super", offenses.first.highlighted_area.source
  end

  test "follows super across both occurrences of an included and prepended module" do
    offenses = assert_offense <<~RUBY, count: 1
      module Guard
        def show = super
      end

      class ParentController < ApplicationController
        def show = record_view
        private def record_view = head(:ok)
      end

      class MiddleController < ParentController
        include Guard
      end

      class ArticlesController < MiddleController
        prepend Guard
        private def record_view = View.create!
      end
    RUBY

    assert_includes offenses.first.message, "`super` reaches `create!`"
  end

  test "leaves super with no readable or uniquely defined target alone" do
    assert_no_offense <<~RUBY
      module Guard
        def show = super
        def index = super
      end

      module Readable
        def show = head(:ok)
        def show = head(:accepted)
      end

      class ArticlesController < ApplicationController
        include Readable
        prepend Guard
      end
    RUBY
  end

  test "reads the last method in a reopened action module" do
    assert_no_offense <<~RUBY, project_sources: {}
      module Readable
        def show = record_view
      end

      module Readable
        def show = head(:ok)
      end

      class ArticlesController < ApplicationController
        include Readable
        private def record_view = View.create!
      end
    RUBY
  end

  test "uses the last helper definition in the reopened parent controller" do
    assert_no_offense <<~RUBY
      class BaseController < ApplicationController
        private def record_view = View.create!
      end

      class BaseController
        private def record_view = :safe
      end

      class ArticlesController < BaseController
        def show = record_view
      end
    RUBY
  end

  test "uses literal loads to order controller reopenings across files" do
    sources = {
      "app/controllers/base_controller.rb" => <<~RUBY,
        class BaseController < ApplicationController
          private def record_view = :safe
        end
      RUBY
      "app/controllers/recording.rb" => <<~RUBY
        class BaseController
          private def record_view = View.create!
        end
      RUBY
    }

    assert_offense <<~RUBY, count: 1, file: "app/controllers/articles_controller.rb", project_sources: sources
      require_relative "base_controller"
      require_relative "recording"

      class ArticlesController < BaseController
        def show = record_view
      end
    RUBY
  end

  test "treats undef as a dispatch barrier until a later definition" do
    sources = {
      "app/controllers/base_controller.rb" => <<~RUBY
        class BaseController < ApplicationController
          def record_view = View.create!
        end

        class AnotherController < BaseController; end
      RUBY
    }
    controller = <<~RUBY
      class ArticlesController < BaseController
        undef record_view

        def show = record_view
        def method_missing(name, ...) = name == :record_view ? head(:ok) : super
      end
    RUBY

    assert_no_offense controller, project_sources: sources
    assert_offense controller.sub("undef record_view", "undef record_view\n  def record_view = View.create!"),
      count: 1, project_sources: sources
    assert_offense controller.sub("undef record_view", "AnotherController.class_eval { undef record_view }"),
      count: 1, project_sources: sources
  end

  test "only inspects the effective public action across controller reopenings" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        def show = View.create!
      end

      class ArticlesController
        private :show
      end
    RUBY
  end

  test "respects a callback skipped for the GET action in a controller reopening" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        before_action :record_view
        def show = head(:ok)
        private def record_view = View.create!
      end

      class ArticlesController
        skip_before_action :record_view, only: :show
      end
    RUBY
  end

  test "clears an inherited process action callback and follows registrations after the reset" do
    offenses = assert_offense <<~RUBY, count: 1
      class ParentController < ApplicationController
        before_action :record_view
        private def record_view = View.create!
      end

      class ArticlesController < ParentController
        reset_callbacks :process_action
        after_action :audit_view

        def show = head(:ok)
        private def audit_view = Audit.create!
      end
    RUBY

    assert_equal ":audit_view", offenses.first.highlighted_area.source
  end

  test "follows callbacks registered and skipped through the process action chain" do
    offenses = assert_offense <<~RUBY, count: 2
      class ArticlesController < ApplicationController
        before_action :first_write
        skip_callback :process_action, :before, :first_write
        set_callback :process_action, :after, :second_write
        set_callback :process_action, :third_write
        set_callback :archive, :before, :other_write

        def show = head(:ok)

        private
          def first_write = View.create!
          def second_write = Audit.create!
          def third_write = View.create!
          def other_write = View.create!
      end
    RUBY

    assert_equal %w[ :second_write :third_write ], offenses.map { it.highlighted_area.source }
  end

  test "a controller skip macro removes a callback registered through set callback" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        set_callback :process_action, :before, :write_view
        skip_before_action :write_view, only: :show

        def show = head(:ok)
        private def write_view = View.create!
      end
    RUBY
  end

  test "keeps a callback when a reset targets a different event" do
    assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        before_action :record_view
        reset_callbacks :other_event
        def show = head(:ok)
        private def record_view = View.create!
      end
    RUBY
  end

  test "honors a callback reset with a locally expanded event" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        before_action :audit
        events = [ :process_action ]
        reset_callbacks(*events)

        def show = head(:ok)
        def audit = Audit.create!
      end
    RUBY
  end

  test "uses literal callback conditions for registrations and skips" do
    offenses = assert_offense <<~RUBY, count: 3
      class ParentController < ApplicationController
        before_action :skipped_if, :skipped_unless, :skipped_array, :skipped_despite_only, :retained, :retained_empty

        private
          def skipped_if = Audit.create!
          def skipped_unless = Audit.create!
          def skipped_array = Audit.create!
          def skipped_despite_only = Audit.create!
          def retained = Audit.create!
          def retained_empty = Audit.create!
      end

      class ArticlesController < ParentController
        def self.action_names = [:create]

        skip_before_action :skipped_if, only: :show, if: :preview?
        skip_callback :process_action, :before, :skipped_unless, unless: [ -> { false }, -> { nil } ]
        skip_before_action :skipped_array, if: [ -> { true }, :preview? ]
        skip_before_action :skipped_despite_only, only: action_names, if: -> { true }
        skip_before_action :retained, only: action_names, if: [ -> { false }, -> { nil } ]
        skip_before_action :retained_empty, if: []
        after_action :follows, only: :show, if: -> { "always" }
        after_action :ignored, unless: -> { true }

        def show = head(:ok)
        def create = head(:ok)

        private
          def preview? = request.headers["X-Preview"] == "true"
          def follows = Audit.create!
          def ignored = Audit.create!
      end
    RUBY

    assert_equal %w[ :retained :retained_empty :follows ], offenses.map { it.highlighted_area.source }
  end

  test "an ancestor reset leaves the descendant copy made by a conditional skip" do
    offenses = assert_offense <<~RUBY, count: 2
      class ParentController < ApplicationController
        before_action :audit, :track
        private def audit = Audit.create!
        private def track = Audit.create!
      end

      class ArticlesController < ParentController
        skip_before_action :audit, only: :index
        skip_before_action :missing, only: :index, raise: false
        skip_before_action :track, only: :index, if: :preview?

        def index = head(:ok)
        def show = head(:ok)

        private def preview? = request.headers["X-Preview"] == "true"
      end

      class ParentController
        reset_callbacks :process_action
      end
    RUBY

    assert_equal %w[ :audit :track ], offenses.map { it.highlighted_area.source }
    assert offenses.all? { it.message.include?("show") }
  end

  test "ignores nil and false action filters on registrations and skips but applies empty only" do
    offenses = assert_offense <<~RUBY, count: 2
      class ArticlesController < ApplicationController
        before_action :skipped_without_only, :skipped_without_except, :retained_with_empty_only
        before_action :runs_without_filters, only: nil, except: false
        before_action :runs_nowhere, only: []

        skip_before_action :skipped_without_only, only: nil
        skip_before_action :skipped_without_except, except: false
        skip_before_action :retained_with_empty_only, only: []

        def show = head(:ok)

        private
          def skipped_without_only = Audit.create!
          def skipped_without_except = Audit.create!
          def retained_with_empty_only = Audit.create!
          def runs_without_filters = Audit.create!
          def runs_nowhere = Audit.create!
      end
    RUBY

    assert_equal %w[ :retained_with_empty_only :runs_without_filters ], offenses.map { it.highlighted_area.source }
  end

  test "an ancestor reset keeps the callbacks installed by a descendant concern" do
    offenses = assert_offense <<~RUBY, count: 1
      module RecordsViews
        extend ActiveSupport::Concern
        included { before_action :record_view }
        def record_view = View.create!
      end

      class ParentController < ApplicationController
        before_action :audit
        private def audit = Audit.create!
      end

      class ArticlesController < ParentController
        include RecordsViews
        def show = head(:ok)
      end

      class ParentController
        reset_callbacks :process_action
      end
    RUBY

    assert_equal ":record_view", offenses.first.highlighted_area.source
  end

  test "an ancestor conditional skip keeps a callback installed by a descendant" do
    offenses = assert_offense <<~RUBY, count: 1
      class ParentController < ApplicationController
        def show = head(:ok)
      end

      class ArticlesController < ParentController
        before_action :audit
        def audit = Audit.create!
      end

      class ParentController
        skip_before_action :audit, if: nil, raise: false
      end
    RUBY

    assert_equal ":audit", offenses.first.highlighted_area.source
  end

  test "respects a skip registered by a controller class helper at its call site" do
    source = <<~RUBY
      class ArticlesController < ApplicationController
        def self.skip_tracking
          skip_before_action :record_view
        end

        before_action :record_view
        skip_tracking

        def show = head(:ok)
        def record_view = AuditJob.perform_later
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_offense source.sub("  skip_tracking\n", ""), count: 1
  end

  test "honors a controller class method that overrides callback registration" do
    source = <<~RUBY
      class ArticlesController < ActionController::Base
        def self.before_action(name, ...)
          super unless name == :track
        end

        before_action :track, only: :show

        def show = head(:ok)
        def edit = head(:ok)

        private
          def track = AuditJob.perform_later
      end
    RUBY

    assert_no_offense source, project_sources: {}
    offenses = assert_offense source.sub("name == :track", "name == :ignore"), count: 1, project_sources: {}
    assert_includes offenses.first.message, "`show` serves GET"
  end

  test "uses the known branch when a registration override checks the callback name with case" do
    source = <<~RUBY
      class ArticlesController < ActionController::Base
        def self.before_action(name, ...)
          case name
          when :track
            super(name, ...)
          end
        end

        before_action :track

        def show = head(:ok)
        def track = AuditJob.perform_later
      end
    RUBY

    assert_offense source, count: 1, project_sources: {}
    assert_no_offense source.sub("when :track", "when :ignore"), project_sources: {}
  end

  test "passes options supplied by with_options through a before_action override" do
    source = <<~RUBY
      class ArticlesController < ActionController::Base
        def self.before_action(...)
          super(...)
        end

        with_options(only: :edit) { |options| options.before_action :track }

        def show = head(:ok)
        def edit = head(:ok)
        def track = AuditJob.perform_later
      end
    RUBY

    explicit = source.sub("options.before_action :track", "options.before_action :track, only: :show")
    named_keyword = source.sub \
      "def self.before_action(...)\n    super(...)", "def self.before_action(name, only:)\n    super(name, only: only)"

    assert_matching_only :edit, in_source: source
    assert_matching_only :show, in_source: explicit
    assert_matching_only :edit, in_source: named_keyword
  end

  test "forwards anonymous and named rest arguments through a before_action override" do
    source = <<~RUBY
      class ArticlesController < ActionController::Base
        def self.before_action(*, **)
          super(*, **)
        end

        before_action :track, only: :edit

        def show = head(:ok)
        def edit = head(:ok)
        def track = AuditJob.perform_later
      end
    RUBY

    assert_matching_only :edit, in_source: source
    assert_no_offense source.sub("only: :edit", "only: :create"), project_sources: {}

    named = source.sub("before_action(*, **)", "before_action(*callbacks, **options)")
      .sub("super(*, **)", "super(*callbacks, **options)")

    assert_matching_only :edit, in_source: named
    assert_no_offense named.sub("only: :edit", "only: :create"), project_sources: {}
  end

  test "keeps a positional hash positional through a before_action override" do
    source = <<~RUBY
      class BaseController < ActionController::Base
        def self.before_action(*filters, disabled: false)
          return if disabled

          super(:track)
        end
      end

      class ArticlesController < BaseController
        def self.before_action(*arguments)
          super
        end

        before_action :track, disabled: true

        def show = head(:ok)
        def track = AuditJob.perform_later
      end
    RUBY
    explicit = source.sub("def self.before_action(*arguments)\n    super", <<~RUBY.chomp)
      def self.before_action(name, options)
          super(name, options)
    RUBY
    keywords = source.sub("*arguments)", "*arguments, **options)")

    assert_matching_only :show, in_source: source
    assert_matching_only :show, in_source: explicit
    assert_no_offense keywords, project_sources: {}

    unrelated = "class WebhookRelay; ruby2_keywords def forward(*arguments); deliver(*arguments); end; end\n"
    late_marker = source.sub("  def show", "  singleton_class.send(:ruby2_keywords, :before_action)\n\n  def show")

    assert_matching_only :show, in_source: "#{unrelated}#{source}"
    assert_matching_only :show, in_source: late_marker
  end

  test "finds a callback through a replacement that an earlier marked alias did not capture" do
    source = <<~RUBY
      class BaseController < ActionController::Base
        def self.before_action(*filters, disabled: false)
          super(:track) unless disabled
        end
      end

      class ArticlesController < BaseController
        class << self
          def before_action(*) = super
          alias legacy_before_action before_action
          ruby2_keywords :legacy_before_action

          def before_action(*) = super
        end

        before_action :track, disabled: true

        def show = head(:ok)
        def track = AuditJob.perform_later
      end
    RUBY

    assert_matching_only :show, in_source: source
  end

  test "honors a legacy keyword marker in the singleton class of a named controller" do
    source = <<~RUBY
      class BaseController < ActionController::Base
        def self.before_action(*filters, disabled: false)
          super(:track) unless disabled
        end
      end

      class ArticlesController < BaseController
        def self.before_action(*) = super

        class << ArticlesController
          ruby2_keywords :before_action
        end

        before_action :track, disabled: true

        def show = head(:ok)
        def track = AuditJob.perform_later
      end
    RUBY
    ordinary = source.sub("ruby2_keywords :before_action", "")

    assert_no_offense source, project_sources: {}
    assert_matching_only :show, in_source: ordinary
  end

  test "reaches a callback registered through the defaults of a before_action override" do
    source = <<~RUBY
      class ArticlesController < ActionController::Base
        def self.before_action(name = :track, only: :show)
          super
        end

        before_action

        def show = head(:ok)
        def edit = head(:ok)
        def track = AuditJob.perform_later
      end
    RUBY

    assert_matching_only :show, in_source: source
    assert_matching_only :edit, in_source: source.sub("only: :show", "only: :edit")
  end

  test "reaches registrations in a block passed through a helper to with_options" do
    source = <<~RUBY
      class ArticlesController < ActionController::Base
        def self.configure(&handler)
          with_options(only: :edit, &handler)
        end

        configure { |options| options.before_action :track }

        def show = head(:ok)
        def edit = head(:ok)
        def track = AuditJob.perform_later
      end
    RUBY

    assert_matching_only :edit, in_source: source
    assert_matching_only :edit, in_source: source.gsub("&handler", "&")
    assert_no_offense \
      source.sub("configure { |options| options.before_action :track }", "configure(&nil)"), project_sources: {}
  end

  test "checks a callback block passed through a controller class helper" do
    source = <<~RUBY
      class ArticlesController < ActionController::Base
        def self.configure(&handler)
          before_action(only: :show, &handler)
        end

        configure { AuditJob.perform_later }

        def show = head(:ok)
        def edit = head(:ok)
      end
    RUBY

    offenses = assert_offense source, count: 1, project_sources: {}
    assert_includes offenses.first.message, "`show` serves GET"
    assert_no_offense source.sub("only: :show", "only: :index"), project_sources: {}
    assert_no_offense source.sub("configure { AuditJob.perform_later }", "configure(&nil)"), project_sources: {}
  end

  test "uses an explicit proc in the helper when the block parameter points elsewhere" do
    assert_offense <<~RUBY, count: 1, project_sources: {}
      class ArticlesController < ActionController::Base
        def self.configure(&handler)
          before_action(only: :show, &-> { AuditJob.perform_later })
        end

        configure { head(:ok) }

        def show = head(:ok)
      end
    RUBY
  end

  test "does not assume the framework implementation when either of two overrides may run" do
    source = <<~RUBY
      class ArticlesController < ActionController::Base
        if disabled?
          def self.before_action(...) = nil
        else
          def self.before_action(...) = super
        end

        before_action :track

        def show = head(:ok)
        def track = AuditJob.perform_later
      end
    RUBY

    assert_no_offense source, project_sources: {}
  end

  test "does not assume a Rails registration when a singleton prepend intercepts it" do
    source = <<~RUBY
      module SkipsCallbacks
        def before_action(*) = nil
      end

      class ArticlesController < ActionController::Base
        singleton_class.prepend SkipsCallbacks

        before_action :track

        def show = head(:ok)
        def track = AuditJob.perform_later
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_offense source.sub("  singleton_class.prepend SkipsCallbacks\n", ""), count: 1, project_sources: {}
  end

  test "reaches the Rails registration through an ancestor override and forwards the block" do
    source = <<~RUBY
      class PublishingController < ActionController::Base
        def self.before_action(...)
          super(...)
        end
      end

      class ArticlesController < PublishingController
        def self.before_action(name, ...)
          super(name, ...)
        end

        before_action(:track, only: :show) { AuditJob.perform_later }

        def show = head(:ok)
        def edit = head(:ok)
        def track = nil
      end
    RUBY

    offenses = assert_offense source, count: 1, project_sources: {}
    assert_includes offenses.first.message, "`show` serves GET"
    assert_equal "super", offenses.first.highlighted_area.source
    assert_no_offense source.sub("only: :show", "only: :index"), project_sources: {}
    assert_no_offense source.sub("def track = nil", "def track = head(:ok)"), project_sources: {}
  end

  test "reports a callback installed by a block on super" do
    assert_offense <<~RUBY, count: 1, project_sources: {}
      class ArticlesController < ActionController::Base
        def self.before_action(...)
          super(only: :show) { AuditJob.perform_later }
        end

        before_action { head(:ok) }

        def show = head(:ok)
      end
    RUBY
  end

  test "super keeps an explicitly passed symbol block separate from a named callback" do
    source = <<~RUBY
      class ArticlesController < ActionController::Base
        def self.before_action(&handler)
          super(only: :show, &handler)
        end

        before_action(&:track)
        skip_before_action :track, raise: false

        def show = head(:ok)
        def track = AuditJob.perform_later
      end
    RUBY

    assert_offense source, count: 1, project_sources: {}
    assert_no_offense source.sub("&:track", "&nil"), project_sources: {}
  end

  test "super forwards keyword options after an omitted leading positional parameter" do
    source = <<~RUBY
      class ArticlesController < ActionController::Base
        def self.before_action(_label = :empty, ...)
          super(...)
        end

        before_action(only: :show) { AuditJob.perform_later }

        def show = head(:ok)
        def edit = head(:ok)
      end
    RUBY

    offenses = assert_offense source, count: 1, project_sources: {}
    assert_includes offenses.first.message, "`show` serves GET"
    assert_no_offense source.sub("before_action(only: :show)", "before_action(*settings)"), project_sources: {}
  end

  test "keeps block presence unknown when super forwards a dynamic block" do
    source = <<~RUBY
      class PublishingController < ActionController::Base
        def self.before_action(...)
          super(:track) unless block_given?
        end
      end

      class ArticlesController < PublishingController
        def self.before_action(...)
          super(...)
        end

        before_action(&dynamic_callback)

        def show = head(:ok)
        def track = AuditJob.perform_later
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_offense source.sub("&dynamic_callback", "&nil"), count: 1, project_sources: {}
  end

  test "leaves implicit super arguments unknown when a wrapper may change them" do
    source = <<~RUBY
      class ArticlesController < ActionController::Base
        def self.before_action(name, **options)
          options[:only] = :index
          super
        end

        before_action :track, only: :show

        def show = head(:ok)

        private
          def track = AuditJob.perform_later
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_no_offense source.sub("options[:only] = :index", "name = :untracked"), project_sources: {}
    assert_offense source.sub("    options[:only] = :index\n", ""), count: 1, project_sources: {}
  end

  test "leaves implicit super arguments unknown when a wrapper changes its rest parameter" do
    assert_no_offense <<~RUBY, project_sources: {}
      class ArticlesController < ActionController::Base
        def self.before_action(*filters)
          filters.replace([:untracked])
          super
        end

        before_action :track

        def show = head(:ok)
        def track = AuditJob.perform_later
      end
    RUBY
  end

  test "resolves action filters and options passed to a callback helper" do
    cases = [
      [ "action = :show", "skip_before_action :record_view, only: action", "configure" ],
      [ "action:", "skip_before_action :record_view, only: [action]", "configure(action: :show)" ],
      [ "options", "skip_before_action :record_view, **options", "configure({ only: :show })" ],
      [ "**options", "skip_before_action :record_view, **options", "configure(only: :show)" ],
      [ "label:, **options", "skip_before_action :record_view, **options", "configure(label: :entry, only: :show)" ],
      [ "action:", "with_options(only: action) { skip_before_action :record_view }", "configure(action: :show)" ]
    ]

    cases.each do |parameters, registration, call|
      source = <<~RUBY
        class ArticlesController < ApplicationController
          before_action :record_view

          def self.configure(#{parameters})
            #{registration}
          end

          #{call}

          def show = head(:ok)
          def record_view = AuditJob.perform_later
        end
      RUBY

      assert_no_offense source, project_sources: {}
      assert_offense source.sub(":show", ":index"), count: 1, project_sources: {}
    end
  end

  test "resolves keyword splats passed through two callback helpers" do
    source = <<~RUBY
      class ArticlesController < ApplicationController
        before_action :record_view

        def self.configure(**options)
          skip_tracking(**options)
        end

        def self.skip_tracking(only:)
          skip_before_action :record_view, only: only
        end

        configure(only: :show)

        def show = head(:ok)
        def record_view = AuditJob.perform_later
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_offense source.sub(":show", ":index"), count: 1, project_sources: {}
  end

  test "distinguishes string insertions from Active Record writes" do
    offenses = assert_offense <<~RUBY, count: 1
      class Report < ApplicationRecord; end

      class ReportsController < ApplicationController
        def show
          heading = +"Report"
          heading.insert(0, "Weekly ")
          Report.insert({ title: heading })
        end
      end
    RUBY

    assert_equal "Report.insert({ title: heading })", offenses.first.highlighted_area.source
  end

  test "follows positional arrays passed from an action to a proc in its helper" do
    source = <<~RUBY
      class ReportsController < ApplicationController
        def show
          check([false, :draft])
        end

        private
          def check(pair)
            operation = proc { |enabled, label| AuditJob.perform_later if enabled }
            operation.call(pair)
          end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("[false, :draft]", "[true, :draft]"), count: 1
  end

  test "expands nested splats before assigning a destructured proc argument" do
    source = <<~RUBY
      class ReportsController < ApplicationController
        def show
          callback = proc { |enabled, label| AuditJob.perform_later if enabled }
          callback.call([*[], *[false, :draft]])
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("[false, :draft]", "[true, :draft]"), count: 1
  end

  test "follows an unchanged proc received by a controller helper" do
    source = <<~RUBY
      class ReportsController < ApplicationController
        def show
          execute(-> { AuditJob.perform_later })
        end

        private
          def execute(operation)
            operation.call
          end
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("operation.call", "register(operation)\n      operation.call")
    assert_offense source.sub("operation.call", "runner = -> { operation.call }\n      runner.call"), count: 1
  end

  test "follows an implicit receiver call to a controller method named call" do
    assert_offense <<~RUBY, count: 1
      class ReportsController < ApplicationController
        def show = call

        private
          def call = AuditJob.perform_later
      end
    RUBY
  end

  test "preserves arguments forwarded through ordinary controller helpers" do
    source = <<~RUBY
      class ReportsController < ApplicationController
        def show
          relay(false)
        end

        private
          def relay(...)
            execute(...)
          end

          def execute(enabled)
            AuditJob.perform_later if enabled
          end
      end
    RUBY

    [ source, source.sub("execute(...)", "runner = -> { execute(...) }\n      runner.call") ].each do |code|
      assert_no_offense code
      assert_offense code.sub("relay(false)", "relay(true)"), count: 1
    end
  end

  test "keeps a forwarded tail opaque when a splat can cross its leading parameter" do
    assert_offense <<~RUBY, count: 1
      class ReportsController < ApplicationController
        def show
          relay(*optional_prefix, false, true)
        end

        private
          def optional_prefix = []
          def relay(_prefix, ...) = execute(...)

          def execute(enabled, _extra = nil)
            AuditJob.perform_later if enabled
          end
      end
    RUBY
  end

  test "retains empty anonymous keywords before deciding whether a proc destructures an array" do
    assert_offense <<~RUBY, count: 1
      class ReportsController < ApplicationController
        def show = relay(**{})

        private
          def relay(**)
            callback = proc { |enabled, label, active: true| AuditJob.perform_later if enabled }
            callback.call([false, :draft], **)
          end
      end
    RUBY
  end

  test "recognizes a model or connection passed to an insert helper" do
    source = <<~RUBY
      class Report < ActiveRecord::Base; end

      class ReportsController < ApplicationController
        def show
          persist(Report)
        end

        private
          def persist(model)
            model.insert({ title: "Monthly" })
          end
      end
    RUBY

    assert_offense source, count: 1
    assert_offense source.sub("persist(Report)", "persist(Report.connection)"), count: 1
    assert_no_offense source.sub("persist(Report)", 'persist(+"Monthly")').sub('{ title: "Monthly" }', '0, "Weekly "')
  end

  test "does not report a callback that an unordered reopening may have cleared" do
    sources = {
      "app/controllers/article_callbacks.rb" => "class ArticlesController; reset_callbacks :process_action; end"
    }

    assert_no_offense <<~RUBY, file: "app/controllers/articles_controller.rb", project_sources: sources
      class ArticlesController < ApplicationController
        before_action :record_view
        def show = head(:ok)
        private def record_view = View.create!
      end
    RUBY
  end

  test "reports a superclass registration that executes after a subclass skips the callback" do
    assert_offense <<~RUBY, count: 1
      class BaseController < ApplicationController
        private def record_view = View.create!
      end

      class ArticlesController < BaseController
        skip_before_action :record_view, only: :show, raise: false
        def show = head(:ok)
      end

      class BaseController
        before_action :record_view
      end
    RUBY
  end

  test "uses ordered callback reopenings and keeps unrelated callbacks when their order is unknown" do
    sources = { "app/controllers/callback_patch.rb" => <<~RUBY }
      class ArticlesController
        skip_before_action :record_view, only: :show
        skip_after_action :audit_view, only: :edit
        def helper = :ok
      end
    RUBY
    controller = <<~RUBY
      class ArticlesController < ApplicationController
        before_action :record_view
        after_action :audit_view
        def show = head(:ok)
        private def record_view = View.create!
        private def audit_view = Audit.create!
      end
    RUBY
    file = "app/controllers/articles_controller.rb"

    assert_offense <<~RUBY, count: 1, file:, project_sources: sources
      #{controller}
      require_relative "callback_patch"
    RUBY

    unknown_order = assert_offense(controller, count: 1, file:, project_sources: sources)
    assert_equal ":audit_view", unknown_order.first.highlighted_area.source
  end

  test "reports a write through a callback local and anchors it to the registration" do
    offenses = assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        audit = -> { Audit.public_send(:create!) }
        always = -> { true }
        before_action audit, if: always, only: :show

        def show = head(:ok)
      end
    RUBY

    assert_equal "before_action", offenses.first.highlighted_area.source
    assert_includes offenses.first.message, "create!"
  end

  test "follows reflective calls to controller helpers" do
    offenses = assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        def show
          public_send(params[:operation])
          send(:audit)
        end

        private
          def audit = Audit.create!
      end
    RUBY

    assert_includes offenses.first.message, "`audit` reaches `create!`"
  end

  test "reports each applicable registration of the same Proc" do
    offenses = assert_offense <<~RUBY, count: 2
      class ArticlesController < ApplicationController
        audit = -> { Audit.create! }
        before_action audit, only: :show
        before_action audit, only: :edit

        def show = head(:ok)
        def edit = head(:ok)
      end
    RUBY

    assert_equal [ 3, 4 ], offenses.map { it.location.line }
  end

  test "honors reflective callback registration skip and reset" do
    offenses = assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        before_action :discarded
        public_send(:reset_callbacks, :process_action)
        method(:before_action).call(:retained)
        public_send(:before_action, :skipped)
        method(:skip_before_action).call(:skipped)

        def show = head(:ok)

        private
          def discarded = Audit.create!
          def retained = Audit.create!
          def skipped = Audit.create!
      end
    RUBY

    assert_equal ":retained", offenses.first.location.source
  end

  test "reports reachable callback predicates and honors action gates and short circuits" do
    offenses = assert_offense <<~RUBY, count: 3
      class ArticlesController < ApplicationController
        before_action :prepare, only: :show, if: :track_visit
        before_action :read, only: :edit, if: :track_edit
        before_action :fetch, if: [ -> { false }, :unreachable ]
        before_action :remember, except: :show, if: -> { AuditJob.perform_later }
        before_action :render, if: :skipped_visit
        skip_before_action :render, only: :show

        def show = head(:ok)

        private
          def track_visit = AuditJob.perform_later
          def track_edit = AuditJob.perform_later
          def unreachable = AuditJob.perform_later
          def skipped_visit = AuditJob.perform_later
      end
    RUBY

    assert_equal [ ":track_visit", "before_action", ":skipped_visit" ], offenses.map { it.location.source }
  end

  test "checks writes in splatted callback predicates and action filters" do
    offenses = assert_offense <<~RUBY, count: 2
      class ArticlesController < ApplicationController
        before_action :prepare, if: [*[:gate]]
        before_action :audit, only: [*[:show]]

        def show = head(:ok)
        def prepare = nil
        def gate = AuditJob.perform_later
        def audit = Audit.create!
      end
    RUBY

    assert offenses.any? { it.message.include?("`gate` reaches `perform_later`") }
    assert offenses.any? { it.message.include?("`audit` reaches `create!`") }
  end

  test "interprets stable action names in skip options after empty keyword splats" do
    [ "only: [target]", "{ only: :show }, **nil", "{ only: [target] }, **{}" ].each do |options|
      assert_no_offense <<~RUBY
        class ArticlesController < ApplicationController
          target = :show
          before_action :audit
          skip_before_action :audit, #{options}

          def show = head(:ok)
          def audit = AuditJob.perform_later
        end
      RUBY
    end
  end

  test "recognizes callback removals with splatted selectors and symbols" do
    removals = [ "public_send(*[:skip_before_action, :audit])", "skip_before_action(*:audit)",
      "name = :audit; skip_before_action(*name)" ]

    removals.each do |removal|
      assert_no_offense <<~RUBY
        class ArticlesController < ApplicationController
          before_action :audit
          #{removal}

          def show = head(:ok)
          def audit = AuditJob.perform_later
        end
      RUBY
    end
  end

  test "honors callback removal and reset with string event names" do
    [ 'skip_callback "process_action", :before, :audit', 'reset_callbacks "process_action"' ].each do |change|
      assert_no_offense <<~RUBY
        class ArticlesController < ApplicationController
          before_action :audit
          #{change}

          def show = head(:ok)
          def audit = AuditJob.perform_later
        end
      RUBY
    end
  end

  test "distinguishes known, unreachable, and uncertain guards on inherited callback removals" do
    sources = {
      "app/controllers/base_controller.rb" => <<~RUBY
        class BaseController < ApplicationController
          before_action :audit
          def audit = AuditJob.perform_later
        end
      RUBY
    }
    controller = <<~RUBY
      class ArticlesController < BaseController
        skip_before_action :audit if enabled?
        def show = head(:ok)
      end
    RUBY

    assert_no_offense controller, project_sources: sources
    assert_no_offense controller.sub("if enabled?", "if true"), project_sources: sources
    assert_offense controller.sub("if enabled?", "if false"), count: 1, project_sources: sources
  end

  test "recognizes callback removals on the named controller and skips other receivers" do
    source = <<~RUBY
      class OtherController < ApplicationController; end

      class ArticlesController < ApplicationController
        before_action :audit
        ArticlesController.skip_before_action :audit

        def show = head(:ok)
        def audit = AuditJob.perform_later
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("ArticlesController.skip", "OtherController.skip"), count: 1
  end

  test "honors short-circuit guards on callback removal" do
    controller = <<~RUBY
      class ArticlesController < ApplicationController
        before_action :audit
        true && skip_before_action(:audit)

        def show = head(:ok)
        def audit = AuditJob.perform_later
      end
    RUBY

    assert_no_offense controller
    assert_no_offense controller.sub("true &&", "false ||")
    assert_no_offense controller.sub("true &&", "enabled? &&")
    assert_offense controller.sub("true &&", "false &&"), count: 1
  end

  test "reports the persistent operation performed by batches in GET actions and callbacks" do
    offenses = assert_offense <<~RUBY, count: 2
      class Order < ApplicationRecord; end

      class OrdersController < ApplicationController
        before_action :purge

        def show
          Order.in_batches(&:delete_all)
          Order.find_in_batches(&:clear)
          Order.find(Order.ids).delete(Order.new)
        end

        private def purge = Order.in_batches.each_record(&:destroy!)
      end
    RUBY

    assert_equal [ "Order.in_batches(&:delete_all)", ":purge" ], offenses.map { it.highlighted_area.source }
    assert_includes offenses.first.message, "`delete_all`"
    assert_includes offenses.last.message, "`destroy!`"
  end

  test "keeps the symbol block callback after skipping the named callback" do
    offenses = assert_offense <<~RUBY, count: 1
      class ActivitiesController < ApplicationController
        before_action :track_visit
        before_action(&:track_visit)
        skip_before_action :track_visit

        def show = head(:ok)

        def track_visit = TrackVisitJob.perform_later
      end
    RUBY

    assert_includes offenses.first.message, "`track_visit` reaches `perform_later`"
  end

  test "reports a callback when an explicit predicate replaces an opaque option" do
    assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        with_options(if: :dynamic) { before_action :audit, if: -> { true } }

        def show = head(:ok)
        def audit = AuditJob.perform_later
      end
    RUBY
  end

  test "follows a controller alias past a definition with an unrelated stable local name" do
    assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        def snapshot = AuditJob.perform_later
        alias_method :refresh, :snapshot

        target = :unrelated
        public_send(:define_method, target) { nil }

        def show = refresh
      end
    RUBY
  end

  test "follows the model class method in the reopening loaded before the controller" do
    file = "app/controllers/articles_controller.rb"
    controller = <<~RUBY
      require_relative "../../lib/article_snapshot"

      class ArticlesController < ApplicationController
        def show = Article.snapshot
      end
    RUBY
    original = "class Article < ApplicationRecord; def self.snapshot = create!; end"
    reopening = <<~RUBY
      require_relative "../app/models/article"

      class Article
        def self.snapshot = :ok
      end
    RUBY
    sources = { "app/models/article.rb" => original, "lib/article_snapshot.rb" => reopening }

    assert_no_offense controller, file:, project_sources: sources
    assert_no_offense controller.lines.drop(1).join, file:, project_sources: sources

    assert_offense controller, count: 1, file:, project_sources: {
      "app/models/article.rb" => original.sub("create!", ":ok"),
      "lib/article_snapshot.rb" => reopening.sub(":ok", "create!")
    }
  end

  test "ignores a model reopening after a file-level return in a required file" do
    sources = {
      "app/models/article.rb" => "class Article < ApplicationRecord; def self.snapshot = :ok; end",
      "app/models/article_override.rb" => "return; class Article; def self.snapshot = create!; end"
    }

    assert_no_offense <<~RUBY, file: "app/controllers/articles_controller.rb", project_sources: sources
      require_relative "../models/article"
      require_relative "../models/article_override"

      class ArticlesController < ApplicationController
        def show = Article.snapshot
      end
    RUBY
  end

  test "does not report a model class method that another file replaces directly on the constant" do
    sources = {
      "app/models/article.rb" => "class Article < ApplicationRecord; def self.snapshot = create!; end",
      "lib/article_snapshot.rb" => "def Article.snapshot = :ok"
    }

    assert_no_offense <<~RUBY, project_sources: sources
      class ArticlesController < ApplicationController
        def show = Article.snapshot
      end
    RUBY
  end

  test "reads the model method only where no refinement is active at the call site" do
    sources = { "app/models/article.rb" => "class Article < ApplicationRecord; def self.snapshot = create!; end" }
    source = <<~RUBY
      module ReadOnly
        refine Article.singleton_class do
          def snapshot = :ok
        end
      end

      using ReadOnly

      class ArticlesController < ApplicationController
        def show = Article.snapshot
      end
    RUBY

    assert_no_offense source, project_sources: sources
    assert_no_offense source.sub("using ReadOnly\n\n", "if using ReadOnly\n").concat("end\n"), project_sources: sources
    assert_offense source.sub("using ReadOnly\n", ""), count: 1, project_sources: sources
  end

  test "resolves a literal alias that replaces an inherited write" do
    sources = {
      "app/controllers/base_controller.rb" => <<~RUBY
        class BaseController < ApplicationController
          def refresh = Audit.create!
        end
      RUBY
    }

    assert_no_offense <<~RUBY, project_sources: sources
      class ArticlesController < BaseController
        def snapshot = head(:ok)
        alias_method :refresh, :snapshot

        def show = refresh
      end
    RUBY
  end

  test "reports just the expected actions for skipped callbacks inside with_options" do
    offenses = assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        before_action :track_visit
        before_action :track_access

        with_options only: :show do |callbacks|
          callbacks.skip_before_action :track_visit
          skip_before_action :track_access
        end

        def show = head(:ok)
        def edit = head(:ok)

        private
          def track_visit = AuditJob.perform_later
          def track_access = AuditJob.perform_later
      end
    RUBY

    assert_includes offenses.first.message, "`edit` serves GET"
  end

  test "honors with_options when a yielded proxy is assigned to another local" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        before_action :audit
        with_options only: :show do |callbacks|
          proxy = callbacks
          proxy.skip_before_action :audit
        end

        def show = head(:ok)
        def audit = Audit.create!
      end
    RUBY
  end

  test "honors the implicit with_options proxy when a block parameter is optional" do
    offenses = assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        before_action :audit
        with_options(only: :show) { |proxy = nil| skip_before_action :audit }

        def show = head(:ok)
        def edit = head(:ok)
        def audit = Audit.create!
      end
    RUBY

    assert_includes offenses.first.message, "`edit` serves GET"
  end

  test "honors a skip inside a lambda passed to with_options" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        before_action :audit
        configure = ->(proxy) { proxy.skip_before_action :audit }
        with_options({ only: :show }, &configure)

        def show = head(:ok)
        def audit = Audit.create!
      end
    RUBY
  end

  test "uses the lexical self of a forwarded lambda for a bare skip" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        before_action :audit
        configure = ->(_proxy) { skip_before_action :audit }
        with_options(only: :show) { with_options({ only: :edit }, &configure) }

        def show = head(:ok)
        def edit = head(:ok)
        def audit = Audit.create!
      end
    RUBY
  end

  test "uses invocation options when a forwarded lambda calls its explicit proxy" do
    offenses = assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        before_action :audit
        configure = ->(proxy) { proxy.skip_before_action :audit }
        with_options(only: :show) { with_options({ only: :edit }, &configure) }

        def show = head(:ok)
        def edit = head(:ok)
        def audit = Audit.create!
      end
    RUBY

    assert_includes offenses.first.message, "`show` serves GET"
  end

  test "recognizes a proxy returned from with_options with a nil block pass" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        before_action :audit
        with_options(only: :show, &nil).skip_before_action :audit

        def show = head(:ok)
        def audit = Audit.create!
      end
    RUBY
  end

  test "honors skips targeting locally named events and timings" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        before_action :before_audit
        after_action :after_audit
        event = :process_action
        timing = :after
        skip_callback event, :before, :before_audit
        skip_callback :process_action, timing, :after_audit

        def show = head(:ok)
        def before_audit = Audit.create!
        def after_audit = Audit.create!
      end
    RUBY
  end

  test "honors skips registered through a local alias of the controller" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        before_action :audit
        controller = self
        controller.skip_before_action :audit

        def show = head(:ok)
        def audit = WriteAuditJob.perform_later
      end
    RUBY
  end

  test "retains writes outside a skip scoped with a local options hash" do
    offenses = assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        settings = { only: :index }
        before_action :audit

        with_options(settings) do |callbacks|
          callbacks.skip_before_action :audit
        end

        def index = head(:ok)
        def show = head(:ok)
        def audit = AuditJob.perform_later
      end
    RUBY

    assert_includes offenses.first.message, "`show` serves GET"
  end

  test "retains a potentially reachable callback when the with_options hash is opaque" do
    assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        settings = action_options
        before_action :audit
        with_options(settings) { |callbacks| callbacks.skip_before_action :audit }

        def show = head(:ok)
        def audit = AuditJob.perform_later
      end
    RUBY
  end

  test "honors callback options supplied as a local hash or a keyword splat" do
    [ "settings", "**settings" ].each do |arguments|
      offenses = assert_offense <<~RUBY, count: 1
        class ArticlesController < ApplicationController
          settings = { only: :show }
          before_action :audit
          skip_before_action :audit, #{arguments}

          def show = head(:ok)
          def edit = head(:ok)

          def audit = AuditJob.perform_later
        end
      RUBY

      assert_includes offenses.first.message, "`edit` serves GET"
    end
  end

  test "honors filters supplied in positional splats at registration and removal" do
    offenses = assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        before_action(*[:audit])
        filters = [ :audit, { only: :show } ]
        skip_before_action(*filters, &nil)

        def show = head(:ok)
        def edit = head(:ok)
        def audit = AuditJob.perform_later
      end
    RUBY

    assert_includes offenses.first.message, "`edit` serves GET"
  end

  test "runs callbacks registered or skipped with explicit falsey conditions" do
    offenses = assert_offense <<~RUBY, count: 2
      class ArticlesController < ApplicationController
        before_action :audit_show, only: :show, if: nil
        before_action :audit_edit, only: :edit, unless: false
        skip_before_action :audit_show, if: nil
        skip_before_action :audit_edit, unless: false

        def show = head(:ok)
        def edit = head(:ok)
        def audit_show = AuditJob.perform_later
        def audit_edit = AuditJob.perform_later
      end
    RUBY

    assert_equal %w[ edit show ], offenses.map { it.message[/`(\w+)` serves GET/, 1] }.sort
  end

  test "honors skips on a proxy returned by with_options" do
    offenses = assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        before_action :audit
        with_options(only: :show).skip_before_action :audit
        callbacks = with_options(only: :edit)
        callbacks.skip_before_action :audit

        def show = head(:ok)
        def edit = head(:ok)
        def index = head(:ok)

        def audit = AuditJob.perform_later
      end
    RUBY

    assert_includes offenses.first.message, "`index` serves GET"
  end

  test "uses action filters assigned before the callback operations" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        actions = [ :show ]
        before_action :audit
        skip_before_action :audit, only: actions
        excluded = :show
        before_action :record_visit, except: excluded
        before_action :remember_access, except: excluded

        def show = head(:ok)
        def audit = AuditJob.perform_later
        def record_visit = AuditJob.perform_later
        def remember_access = AuditJob.perform_later
      end
    RUBY
  end

  test "reports a writing predicate in a local condition array" do
    offenses = assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        checks = [ :track_visit ]
        before_action :prepare, if: checks

        def show = head(:ok)

        private
          def prepare = nil
          def track_visit = AuditJob.perform_later
      end
    RUBY

    assert_equal "before_action", offenses.first.location.source
  end

  test "allows a predicate removed from an options array before the callback is registered" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        checks = [ :track_visit ]
        with_options if: checks do |callbacks|
          checks.clear
          callbacks.before_action :prepare
        end

        def show = head(:ok)

        private
          def prepare = nil
          def track_visit = AuditJob.perform_later
      end
    RUBY
  end

  test "honors the prepend option on callbacks" do
    offenses = assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        audit = -> { Audit.create! }
        before_action audit, only: :show
        before_action audit, only: :edit, prepend: true
        skip_before_action audit

        def show = head(:ok)
        def edit = head(:ok)
      end
    RUBY

    assert_includes offenses.first.message, "`show` serves GET"
  end

  test "a controller alias captures the prepended implementation in effect at its declaration" do
    offenses = assert_offense <<~RUBY, count: 1
      module ReadOnly
        def snapshot = head(:ok)
      end

      class ArticlesController < ApplicationController
        def snapshot = Audit.create!
        alias_method :original, :snapshot
        public_send(:prepend, ReadOnly)
        alias_method :refresh, :snapshot

        def show = refresh
        def edit = original
      end
    RUBY

    assert_includes offenses.first.message, "`edit` serves GET"
  end

  test "masks an alias that could capture an implementation from an unknown prepend" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        def snapshot = Audit.create!
        prepend runtime_mixin
        alias_method :refresh, :snapshot

        def show = refresh
      end
    RUBY
  end

  test "does not fall through a method installed dynamically in a prepended module" do
    [
      "define_method(:snapshot) { head(:ok) }",
      "public_send(:define_method, :snapshot) { head(:ok) }",
      "method(:define_method).call(:snapshot) { head(:ok) }",
      "attr_reader :snapshot"
    ].each do |installation|
      assert_no_offense <<~RUBY
        module ReadOnly
          #{installation}
        end

        class ArticlesController < ApplicationController
          def snapshot = Audit.create!
          prepend ReadOnly
          alias_method :refresh, :snapshot

          def show = refresh
        end
      RUBY
    end
  end

  test "keeps aliases to a different method when a prepended module installs an accessor" do
    assert_offense <<~RUBY, count: 1
      module ReadOnly
        attr_writer :snapshot
        define_method(:another_method) { head(:ok) }
      end

      class ArticlesController < ApplicationController
        def snapshot = Audit.create!
        prepend ReadOnly
        alias_method :refresh, :snapshot

        def show = refresh
      end
    RUBY
  end

  test "does not fall through an alias to a dynamically installed writer" do
    assert_no_offense <<~RUBY
      module ReadOnly
        attr_writer :snapshot
      end

      class ArticlesController < ApplicationController
        def snapshot=(value)
          Audit.create!(data: value)
        end
        prepend ReadOnly
        alias_method :refresh, :snapshot=

        def show = refresh(params[:snapshot])
      end
    RUBY
  end

  test "does not trace an alias to a plain definition replaced on the controller itself" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        def snapshot = Audit.create!
        public_send(:define_method, :snapshot) { head(:ok) }
        alias_method :refresh, :snapshot

        def show = refresh
      end
    RUBY
  end

  test "does not trace an alias replaced after it was installed" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        def snapshot = Audit.create!
        alias_method :refresh, :snapshot
        public_send(:define_method, :refresh) { head(:ok) }

        def show = refresh
      end
    RUBY
  end

  test "does not trace an alias whose destination may be replaced by a reflective macro" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        def snapshot = Audit.create!
        alias_method :refresh, :snapshot
        operation = ENV.fetch("CONTROLLER_SETUP", "define_method")
        public_send(operation, :refresh) { head(:ok) }

        def show = refresh
      end
    RUBY
  end

  test "still traces an alias when a known reflective macro merely makes it private" do
    assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        def snapshot = Audit.create!
        alias_method :refresh, :snapshot
        visibility = :private
        send(visibility, :refresh)

        def show = refresh
      end
    RUBY
  end

  test "does not trace an alias when an accessor may replace its name" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        def snapshot = Audit.create!
        alias_method :refresh, :snapshot
        attr_reader(*ENV.fetch("CONTROLLER_READERS", "refresh").split(","))

        def show = refresh
      end
    RUBY
  end

  test "still traces an alias installed after a dynamic method of the same name" do
    assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        define_method(:refresh) { head(:ok) }
        def snapshot = Audit.create!
        alias_method :refresh, :snapshot

        def show = refresh
      end
    RUBY
  end

  test "does not fall back to an inherited method replaced dynamically on a subclass" do
    assert_no_offense <<~RUBY
      class BaseController < ApplicationController
        def refresh = Audit.create!
      end

      class ArticlesController < BaseController
        define_method(:refresh) { head(:ok) }

        def show = refresh
      end
    RUBY
  end

  test "uses the occurrence of a prepended module captured by an alias when following super" do
    source = <<~RUBY
      module SnapshotHook
        def snapshot = super
      end

      class BaseController < ApplicationController
        def snapshot = BASE_OPERATION
        prepend SnapshotHook
        alias_method :refresh, :snapshot
      end

      class ArticlesController < BaseController
        def snapshot = CHILD_OPERATION
        prepend SnapshotHook

        def show = refresh
      end
    RUBY
    reading = source.sub("BASE_OPERATION", "head(:ok)").sub("CHILD_OPERATION", "Audit.create!")
    writing = source.sub("BASE_OPERATION", "Audit.create!").sub("CHILD_OPERATION", "head(:ok)")

    assert_no_offense reading
    assert_offense writing, count: 1
  end

  test "does not trace an alias with an unresolved source method" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        def snapshot = Audit.create!
        alias_method :refresh, snapshot_method

        def show = refresh
      end
    RUBY
  end

  test "does not choose between an unresolved alias and a definition in unordered reopenings" do
    sources = {
      "app/controllers/articles_extension.rb" => <<~RUBY
        class ArticlesController < ApplicationController
          def refresh = Audit.create!
        end
      RUBY
    }

    assert_no_offense <<~RUBY, file: "app/controllers/articles_controller.rb", project_sources: sources
      class ArticlesController < ApplicationController
        alias_method :refresh, runtime_method_name

        def show = refresh
      end
    RUBY
  end

  test "ignores an alias with an unresolved destination" do
    assert_no_offense <<~RUBY
      class ArticlesController < ApplicationController
        def snapshot = Audit.create!
        alias_method snapshot_alias, :snapshot

        def show = head(:ok)
      end
    RUBY
  end

  test "does not trace an alias to a removed method in a prepended module" do
    assert_no_offense <<~RUBY
      module ReadOnly
        def snapshot = Audit.create!
        private :snapshot
        remove_method :snapshot
      end

      class ArticlesController < ApplicationController
        def snapshot = head(:ok)
        prepend ReadOnly
        alias_method :refresh, :snapshot

        def show = refresh
      end
    RUBY
  end

  test "checks nested mixins in effect at alias time" do
    assert_no_offense <<~RUBY
      module AuditHook
        def snapshot = Audit.create!
      end

      module Wrapper
      end

      class ArticlesController < ApplicationController
        def snapshot = head(:ok)
        prepend Wrapper
        alias_method :refresh, :snapshot

        def show = refresh
      end

      module Wrapper
        include AuditHook
      end
    RUBY
  end

  test "follows a nested mixin attached before the alias" do
    assert_offense <<~RUBY, count: 1
      module AuditHook
        def snapshot = Audit.create!
      end

      module Wrapper
        include AuditHook
      end

      class ArticlesController < ApplicationController
        def snapshot = head(:ok)
        prepend Wrapper
        alias_method :refresh, :snapshot

        def show = refresh
      end
    RUBY
  end

  test "does not fall through a conditional prepend inside a prepended module" do
    assert_no_offense <<~RUBY
      module ReadOnly
        def snapshot = head(:ok)
      end

      module Wrapper
        prepend ReadOnly if ActiveRecord.version
      end

      class ArticlesController < ApplicationController
        def snapshot = Audit.create!
        prepend Wrapper
        alias_method :refresh, :snapshot

        def show = refresh
      end
    RUBY
  end

  test "leaves only the targets of a conditional prepend unresolved" do
    offenses = assert_offense <<~RUBY, count: 1
      module Recording
        def snapshot = Audit.create!
      end

      module ReadOnly
        def snapshot = head(:ok)
      end

      class ArticlesController < ApplicationController
        prepend Recording
        prepend ReadOnly unless ancestors.include?(ReadOnly)

        def show = snapshot
        def edit = Audit.create!
      end
    RUBY

    assert_includes offenses.first.message, "`edit` serves GET"
  end

  test "keeps a subclass method ahead of an unknown prepend on an ancestor" do
    offenses = assert_offense <<~RUBY, count: 1
      class ParentController < ApplicationController
        prepend runtime_extension

        def snapshot = Audit.create!
      end

      class ArticlesController < ParentController
        def show = snapshot
        def edit = Audit.create!
      end
    RUBY

    assert_includes offenses.first.message, "`edit` serves GET"
  end

  test "keeps a class method ahead of a conditional include but masks affected inherited methods" do
    offenses = assert_offense <<~RUBY, count: 1
      module ReadOnly
        def snapshot = head(:ok)
        def edit = head(:ok)
      end

      class ParentController < ApplicationController
        def snapshot = Audit.create!
      end

      class ArticlesController < ParentController
        include ReadOnly unless ancestors.include?(ReadOnly)

        def show = snapshot
        def edit = Audit.create!
      end
    RUBY

    assert_includes offenses.first.message, "`edit` serves GET"
  end

  test "does not assume a literal mixin runs when its attachment hook controls insertion" do
    { prepend: :prepend_features, include: :append_features }.each do |mixin, hook|
      assert_no_offense <<~RUBY
        module Recording
          def self.#{hook}(controller)
            super unless controller.name == "ArticlesController"
          end

          def snapshot = Audit.create!
        end

        class ParentController < ApplicationController
          def snapshot = head(:ok)
        end

        class ArticlesController < ParentController
          #{mixin} Recording

          def show = snapshot
        end
      RUBY
    end
  end

  test "follows a prepended alias from another file when its load order is known" do
    sources = {
      "app/controllers/audit_hook.rb" => <<~RUBY
        module AuditHook
          def snapshot = Audit.create!
        end
      RUBY
    }
    source = <<~RUBY
      class ArticlesController < ApplicationController
        def snapshot = head(:ok)
        prepend AuditHook
        alias_method :refresh, :snapshot

        def show = refresh
      end
    RUBY

    assert_offense "require_relative \"audit_hook\"\n#{source}", count: 1,
      file: "app/controllers/articles_controller.rb", project_sources: sources
    assert_no_offense source, file: "app/controllers/articles_controller.rb", project_sources: sources
  end

  test "skips the first matching Proc in chain order and keeps its conditional replacement" do
    offenses = assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        audit = -> { Audit.create! }
        before_action audit, only: :show
        prepend_before_action audit, only: :edit
        skip_before_action audit, only: :edit
        skip_before_action audit

        def show = head(:ok)
        def edit = head(:ok)
      end
    RUBY

    assert_equal 3, offenses.first.location.line
  end

  test "anchors a symbolic callback alias to its registration" do
    offenses = assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        callback = :audit
        before_action callback, only: :show

        def show = head(:ok)

        private
          def audit = Audit.create!
      end
    RUBY

    assert_equal "before_action", offenses.first.highlighted_area.source
  end

  test "still reports an action introduced in a reopening" do
    assert_offense <<~RUBY, count: 1
      module Readable
        def show = head(:ok)
      end

      module Readable
        def show = View.create!
      end

      class ArticlesController < ApplicationController
        include Readable
      end
    RUBY
  end

  test "honors named visibility applied in a later reopening" do
    assert_no_offense <<~RUBY
      module Readable
        def show = View.create!
      end

      module Readable
        private :show
      end

      class ArticlesController < ApplicationController
        include Readable
      end
    RUBY
  end

  test "leaves duplicate module methods across files alone when their load order is unknown" do
    sources = { "app/controllers/concerns/readable.rb" => "module Readable; def show = View.create!; end" }

    assert_no_offense <<~RUBY, project_sources: sources
      module Readable
        def show = head(:ok)
      end

      class ArticlesController < ApplicationController
        include Readable
      end
    RUBY
  end

  test "honors a concern that skips an inherited callback and registers another" do
    offenses = assert_offense <<~RUBY, count: 1, project_sources: {}
      module TrackingPolicy
        extend ActiveSupport::Concern
        included do
          skip_before_action :record_view
          after_action :record_visit
        end

        def record_visit = Visit.create!
      end

      class BaseController < ApplicationController
        before_action :record_view
        def record_view = View.create!
      end

      class ArticlesController < BaseController
        include TrackingPolicy
        def show = head(:ok)
      end
    RUBY

    assert_equal ":record_visit", offenses.first.highlighted_area.source
  end

  test "uses literal load order for mixins in reopenings across files" do
    assert_no_offense <<~RUBY, file: "app/controllers/articles_controller.rb", project_sources: reopened_mixins
      require_relative "concerns/writing_fragment"
      require_relative "concerns/safe_fragment.rb"

      class ArticlesController < ApplicationController
        include Readable
      end
    RUBY

    assert_offense <<~RUBY, count: 1, file: "app/controllers/articles_controller.rb", project_sources: reopened_mixins
      require_relative "concerns/safe_fragment.rb"
      require_relative "concerns/writing_fragment"

      class ArticlesController < ApplicationController
        include Readable
      end
    RUBY
  end

  test "accounts for a fragment already loaded by the entry point" do
    sources = reopened_mixins.merge("boot.rb" => <<~RUBY)
      require_relative "app/controllers/concerns/writing_fragment"
      require_relative "app/controllers/articles_controller"
    RUBY

    assert_no_offense <<~RUBY, file: "app/controllers/articles_controller.rb", project_sources: sources
      require_relative "concerns/safe_fragment"
      require_relative "concerns/writing_fragment"

      class ArticlesController < ApplicationController
        include Readable
      end
    RUBY
  end

  test "keeps unique actions when two entry points load mixins in different orders" do
    file = "app/controllers/articles_controller.rb"
    preload = <<~RUBY
      require_relative "app/controllers/concerns/writing_fragment"
      require_relative #{file.inspect}
    RUBY
    sources = reopened_mixins.merge("preloaded.rb" => preload, "direct.rb" => "require_relative #{file.inspect}")

    offenses = assert_offense <<~RUBY, count: 1, file:, project_sources: sources
      require_relative "concerns/safe_fragment"
      require_relative "concerns/writing_fragment"

      class ArticlesController < ApplicationController
        include Readable

        def index = View.create!
      end
    RUBY

    assert_includes offenses.first.message, "`index`"
  end

  test "leaves collisions with unknown mixin order unresolved and still checks unique methods" do
    sources = reopened_mixins.merge("app/controllers/concerns/extra.rb" => <<~RUBY)
      module Writing
        def index = View.create!
      end
    RUBY
    file = "app/controllers/articles_controller.rb"

    offenses = assert_offense <<~RUBY, count: 1, file:, project_sources: sources
      class ArticlesController < ApplicationController
        include Readable
      end
    RUBY

    assert_includes offenses.first.message, "`index`"
  end

  test "reports callbacks newly applied to an inherited GET action once" do
    offenses = assert_offense <<~RUBY, count: 1
      class BaseController < ApplicationController
        def show = head(:ok)
      end

      class ArticlesController < BaseController
        before_action :record_view

        private
          def record_view
            View.create!
          end
      end

      class ArchivedArticlesController < ArticlesController
      end
    RUBY

    assert_equal ":record_view", offenses.first.highlighted_area.source
  end

  test "anchors callbacks from another file to the locally defined GET action" do
    sources = { "app/controllers/base_controller.rb" => <<~RUBY }
      class BaseController < ApplicationController
        def actions = []

        before_action :record_view
        after_action :notify

        private
          def record_view
            View.create!
          end

          def notify
            ViewJob.perform_later
          end
      end
    RUBY

    offenses = assert_offense <<~RUBY, count: 1, project_sources: sources
      class ArticlesController < BaseController
        def show = head(:ok)
      end
    RUBY

    assert_equal "show", offenses.first.highlighted_area.source
    assert_equal 2, offenses.first.location.line
    assert_includes offenses.first.message, "`record_view` reaches `create!`"
    assert_includes offenses.first.message, "`notify` reaches `perform_later`"
  end

  test "anchors an inherited callback that starts writing in the subclass to its local write" do
    sources = { "app/controllers/base_controller.rb" => <<~RUBY }
      class BaseController < ApplicationController
        before_action :record_view

        def show = head(:ok)

        private
          def record_view
            View.count
          end
      end
    RUBY

    offenses = assert_offense <<~RUBY, count: 1, project_sources: sources
      class ArticlesController < BaseController
        private
          def record_view
            View.create!
          end
      end
    RUBY

    assert_equal "View.create!", offenses.first.highlighted_area.source
    assert_equal 4, offenses.first.location.line
  end

  test "anchors a newly public action with a write in another file to the subclass" do
    sources = { "app/controllers/base_controller.rb" => <<~RUBY }
      class BaseController < ApplicationController
        protected
          def show
            View.create!
          end
      end
    RUBY

    offenses = assert_offense <<~RUBY, count: 1, project_sources: sources
      class ArticlesController < BaseController
        public :show
      end
    RUBY

    assert_equal "ArticlesController", offenses.first.highlighted_area.source
    assert_equal 1, offenses.first.location.line
  end

  test "allows a subclass callback with an inherited action made private" do
    assert_no_offense <<~RUBY
      class BaseController < ApplicationController
        def show = head(:ok)
      end

      class ArticlesController < BaseController
        before_action :record_view
        private :show

        private
          def record_view
            View.create!
          end
      end
    RUBY
  end

  test "leaves a model query and a controller base with no declared parent alone" do
    assert_no_offense <<~RUBY, project_sources: {}
      class ApplicationController
        before_action :set_title

        def set_title
          @title = "Orders"
        end
      end

      class Order < ApplicationRecord
      end

      class OrdersController < ApplicationController
        def show
          Order.find(params[:id])
        end
      end
    RUBY
  end

  test "checks only the reachable writes in an aliased action, including default arguments" do
    source = <<~RUBY
      class ReportsController < ApplicationController
        def report(task = AuditJob.perform_later)
          return :safe if true
          OtherJob.perform_later
        end

        alias show report
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("task = AuditJob.perform_later", "task = nil")
  end

  test "reports a write after a nil receiver skips an operator assignment containing a return" do
    assert_offense <<~RUBY, count: 1
      class ReportsController < ApplicationController
        def show
          marker = nil
          marker&.count += (true && (return :early))
          AuditJob.perform_later
        end
      end
    RUBY
  end

  test "reports a write when a GET action invokes a local callable" do
    source = <<~RUBY
      class ArticlesController < ApplicationController
        def show
          enqueue = -> { AuditJob.perform_later }
          enqueue.call
        end
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("enqueue.call", "defer(enqueue)")
  end

  test "stops at a before action that always responds and ignores after actions on the halted request" do
    source = <<~RUBY
      class ArticlesController < ApplicationController
        after_action :record_response
        before_action :record_attempt
        before_action :discontinued, only: :show
        before_action :record_opening

        def show = AuditJob.perform_later

        private
          def record_attempt = AttemptJob.perform_later
          def record_opening = OpeningJob.perform_later
          def record_response = ResponseJob.perform_later
          def discontinued
            return head(:gone)
          end
      end
    RUBY

    offenses = assert_offense source, count: 1
    assert_equal ":record_attempt", offenses.first.location.source
    assert_no_offense source.sub("before_action :discontinued", "prepend_before_action :discontinued")
  end

  test "uses before action defaults to decide whether the action can run" do
    source = <<~RUBY
      class ArticlesController < ApplicationController
        before_action :require_account

        def show = AuditJob.perform_later

        private
          def require_account(allowed: false)
            head :forbidden unless allowed
          end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("allowed: false", "allowed: true"), count: 1
    assert_no_offense source.sub("head :forbidden unless allowed", "return if allowed\n      head :forbidden")
  end

  test "an around action that skips its continuation leaves only the outer callbacks reachable" do
    source = <<~RUBY
      class ArticlesController < ApplicationController
        after_action :record_response
        around_action :discontinued, only: :show
        before_action :record_opening
        after_action :record_completion

        def show = AuditJob.perform_later

        private
          def discontinued = head(:gone)
          def record_opening = OpeningJob.perform_later
          def record_completion = CompletionJob.perform_later
          def record_response = ResponseJob.perform_later
      end
    RUBY

    offenses = assert_offense source, count: 1
    assert_equal ":record_response", offenses.first.location.source
    assert_no_offense source.sub("after_action :record_response", "")
    assert_offense source.sub("head(:gone)", "track; head(:gone)").sub(
      "def record_opening",
      "def track = TrackingJob.perform_later\n    def record_opening"
    ), count: 2
    assert_offense source.sub("only: :show", "if: :deprecated?"), count: 4
  end

  test "an around action can invoke or pass its continuation" do
    source = <<~RUBY
      class ArticlesController < ApplicationController
        around_action :wrap
        before_action :record_opening

        def show = head(:ok)
        def record_opening = OpeningJob.perform_later
        def wrap = head(:gone)
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("def wrap = head(:gone)", "def wrap; yield; end"), count: 1
    assert_offense source.sub("def wrap = head(:gone)", "def wrap(&action) = dispatch(&action)"), count: 1
  end

  test "an around action block can receive the continuation as its second argument" do
    source = <<~RUBY
      class ArticlesController < ApplicationController
        around_action do |controller, action|
          controller.head :gone
        end
        before_action :record_opening

        def show = head(:ok)
        def record_opening = OpeningJob.perform_later
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("controller.head :gone", "action.call"), count: 1
    assert_offense source.sub("|controller, action|", "|*args|")
      .sub("controller.head :gone", "args.last.call"), count: 1
    assert_offense source.sub("do |controller, action|", "do").sub("controller.head :gone", "_2.call"), count: 1
  end

  test "keeps later callbacks when a response is conditional or uses a custom response method" do
    source = <<~RUBY
      class ArticlesController < ApplicationController
        before_action :discontinued
        before_action :track_opening

        def show = head(:ok)

        private
          def discontinued
            head :gone if deprecated?
          end
          def track_opening = AuditJob.perform_later
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("head :gone if deprecated?", "head :gone if true")
    assert_offense source.sub("head :gone if deprecated?", "return if deprecated?\n    head :gone"), count: 1
    assert_offense source.sub("head :gone if deprecated?", "other.head :gone"), count: 1
    overridden = source.sub("def show = head(:ok)", "def show = head(:ok)\n\n  def head(*) = nil")

    assert_offense overridden.sub("head :gone if deprecated?", "head :gone"), count: 1
  end

  test "reaches later callbacks when a before action exits without performing a response" do
    source = <<~RUBY
      class ArticlesController < ApplicationController
        before_action do
          next if enabled?
          head :gone
        end
        before_action :track_opening

        def show = head(:ok)
        def track_opening = AuditJob.perform_later
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("next if enabled?", "next head(:gone)")
    assert_offense source.sub("next if enabled?\n    head :gone", "head :gone if (true && (next))"), count: 1
    assert_offense source.sub("next if enabled?\n    head :gone", "head(true && (next))"), count: 1
    assert_offense source.sub("next if enabled?\n    head :gone", "if ready? then head(:gone) else next end"), count: 1
  end

  test "retains later callbacks when the before action clears its response" do
    assert_offense <<~RUBY, count: 1
      class ArticlesController < ApplicationController
        before_action :discontinued
        before_action :track_opening

        def show = head(:ok)
        def track_opening = AuditJob.perform_later

        private
          def discontinued
            head :gone
            self.response_body = nil
          end
      end
    RUBY
  end

  private
    def assert_matching_only(action, in_source:)
      offenses = assert_offense in_source, count: 1, project_sources: {}

      assert_equal [ action.to_s ], offenses.first.message.scan(/`(\w+)` serves GET/).flatten
    end

    def reopened_mixins
      {
        "app/controllers/concerns/safe_fragment.rb" => <<~RUBY,
          module Safe
            def show = head(:ok)
          end
          module Readable
            include Safe
          end
        RUBY
        "app/controllers/concerns/writing_fragment.rb" => <<~RUBY
          # Leading text changes the offset of Readable in this file.

          module Writing
            def show = View.create!
          end
          module Readable
            include Writing
          end
        RUBY
      }
    end
end

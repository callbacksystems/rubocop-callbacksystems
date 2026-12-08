require_relative "../../../test_helper"

class NoRepeatedQueriesInStreamCallbacksTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::NoRepeatedQueriesInStreamCallbacks

  test "reports an active record query in the delivery block" do
    assert_offense <<~RUBY, count: 1
      class Account < ApplicationRecord
      end

      class AccountChannel < ApplicationCable::Channel
        def subscribed
          stream_from "account" do |message|
            transmit(message) if Account.find(1).active?
          end
        end
      end
    RUBY
  end

  test "reports queries in a callable invoked at delivery time" do
    source = <<~RUBY
      class Account < ApplicationRecord; end

      class ActivityChannel < ApplicationCable::Channel
        def subscribed
          stream_from("activity") do
            count_accounts = -> { Account.count }
            transmit(count_accounts.call)
          end
        end
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("transmit(count_accounts.call)", "defer(count_accounts)")
  end

  test "reports queries in a bound instance method passed as a callback or block" do
    source = <<~RUBY
      class Account < ApplicationRecord
      end

      class AccountChannel < ApplicationCable::Channel
        def subscribed
          deliver = method(:deliver)
          stream_from("account", deliver)
        end

        private
          def deliver(message)
            transmit(message) if Account.count.positive?
          end
      end
    RUBY

    assert_offense source, count: 1
    assert_offense source.sub("\"account\", deliver", "\"account\", &deliver"), count: 1
    assert_no_offense source.sub("deliver = method(:deliver)", "deliver = worker.method(:deliver)")
    assert_no_offense source.sub("method(:deliver)", "method(handler_name)")
    assert_no_offense source.sub("def subscribed", "def self.subscribed")
  end

  test "anchors an inherited delivery method's queries at the local callback reference" do
    sources = { "app/channels/parent_channel.rb" => <<~RUBY }
      class Account < ApplicationRecord
      end

      class ParentChannel < ApplicationCable::Channel
        private
          def deliver(message)
            Account.count
            Account.exists?
            transmit(message)
          end
      end
    RUBY

    offenses = assert_offense <<~RUBY, count: 1, project_sources: sources
      class AccountChannel < ParentChannel
        def subscribed
          stream_from("account", method(:deliver))
        end
      end
    RUBY

    assert_equal "method(:deliver)", offenses.first.highlighted_area.source
  end

  test "reports default argument queries evaluated on delivery and skips the supplied argument" do
    source = <<~RUBY
      class Account < ApplicationRecord
      end

      class AccountChannel < ApplicationCable::Channel
        def subscribed = stream_from("account", method(:deliver))

        private
          def deliver(message = Account.first, count = Account.count, ready: Account.exists?)
            transmit([ message, count, ready ])
          end
      end
    RUBY
    offenses = assert_offense source, count: 2

    assert_equal %w[ count exists? ], offenses.map { it.highlighted_area.source }
    with_rest = source.sub("message = Account.first, count = Account.count", "count = Account.count, *rest, message")

    assert_offense with_rest, count: 2
  end

  test "allows subscription time lookups and unrelated methods" do
    assert_no_offense <<~RUBY
      class Account < ApplicationRecord
      end

      class AccountChannel < ApplicationCable::Channel
        def subscribed
          account = Account.find(1)
          stream_for(account)
          stream_from "account" do |message|
            transmit(message) if gate.find(message)
          end
          other.stream_from "account" do
            Account.find(1)
          end
        end
      end
    RUBY
  end

  test "reports a lazy query only when the delivery consumes the stored enumerable" do
    source = <<~RUBY
      class Order < ApplicationRecord
      end

      class AlertsChannel < ActionCable::Channel::Base
        def subscribed
          stream_from("alerts") do |message|
            @replay = [message].lazy.map { Order.count }
          end
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("{ Order.count }", "{ Order.count }.force"), count: 1
  end

  test "reports Rails async queries in callback arguments and blocks with keyword options" do
    files = { "app/channels/base_channel.rb" => "class BaseChannel < ActionCable::Channel::Base; end" }

    assert_offense <<~RUBY, count: 4, project_sources: files
      class Account < ApplicationRecord; end

      class AccountChannel < BaseChannel
        def subscribed
          stream_from "accounts", ->(message) { transmit(Account.async_count.value) }
          stream_for group, nil, coder: ActiveSupport::JSON do |message|
            transmit(Account.where(id: message).pick(:name))
          end
          stream_from "snapshot", coder: ActiveSupport::JSON do |message|
            transmit(Account.load_async)
          end
          stream_from "counts", &->(*) { transmit(Account.async_count.value) }
          stream_from "plain", ->(*) { transmit("no query") } do
            Account.count
          end
        end
      end
    RUBY
  end

  test "follows the assigned callback through aliases and reports reflective queries inside it" do
    offenses = assert_offense <<~RUBY, count: 2
      class Article < ActiveRecord::Base; end

      class NewsChannel < ActionCable::Channel::Base
        def subscribed
          deliver = -> { Article.public_send(:find, article_id) }
          captured = deliver
          deliver = -> { transmit(:ok) }
          public_send(:stream_from, "news", captured)
          stream_from "quiet", deliver
          count = -> { Article.method(:where).call(active: true).method(:count).call }
          public_method(:stream_for).call(article, coder: ActiveSupport::JSON, &count)
        end
      end
    RUBY

    assert_equal %w[ public_send call ], offenses.map { it.highlighted_area.source }
  end

  test "allows a similarly named callback DSL outside Action Cable" do
    assert_no_offense <<~RUBY
      class Account < ApplicationRecord; end

      class Program
        def start
          stream_from "accounts" do
            Account.count
          end
        end
      end
    RUBY
  end

  test "allows reading a loaded relation and an unconsumed enumerator" do
    assert_no_offense <<~RUBY
      class Account < ApplicationRecord; end

      class AccountChannel < ApplicationCable::Channel
        def subscribed
          accounts = Account.all.load
          stream_from "count" do
            transmit(accounts.size)
            transmit(accounts.ids)
            transmit(accounts.take)
          end
          stream_from "batch" do
            Account.in_batches
          end
        end
      end
    RUBY
  end

  test "reports async ids even when the captured relation is loaded" do
    offenses = assert_offense <<~RUBY, count: 1
      class Account < ApplicationRecord; end

      class AccountChannel < ApplicationCable::Channel
        def subscribed
          accounts = Account.all.load
          stream_from("accounts") { transmit(accounts.async_ids.value) }
        end
      end
    RUBY

    assert_equal "async_ids", offenses.first.highlighted_area.source
  end

  test "allows a relation and batch enumerator created with nil block forwarding" do
    assert_no_offense <<~RUBY
      class Account < ApplicationRecord; end

      class AccountChannel < ApplicationCable::Channel
        def subscribed
          stream_from "accounts" do
            disabled = nil
            Account.select(:id, &nil)
            Account.in_batches(&disabled)
          end
        end
      end
    RUBY
  end

  test "reports missing positional defaults in lambdas and keyword defaults in ordinary blocks" do
    source = <<~RUBY
      class Account < ApplicationRecord
      end

      class AccountChannel < ApplicationCable::Channel
        def subscribed
          stream_from("lambda", ->(message = Account.first, count = Account.count) { transmit(count) })
          stream_from("raw", coder: nil) { |message = Account.first, count = Account.count| transmit(count) }
          stream_from("coded", coder: JSON) { |message, count = Account.count, ready: Account.exists?| transmit(ready) }
          stream_from("array", proc { |message, count = Account.count| transmit(count) })
        end
      end
    RUBY
    offenses = assert_offense source, count: 2

    assert_equal %w[ count exists? ], offenses.map { it.highlighted_area.source }
    coded_lambda = source.sub("transmit(count) })", "transmit(count) }, coder: JSON)")

    assert_offense coded_lambda, count: 2
  end

  test "only reports queries reachable after the evaluated callback defaults" do
    source = <<~RUBY
      class Account < ApplicationRecord
      end

      class AccountChannel < ApplicationCable::Channel
        def subscribed
          stream_from("plain") do |message|
            next transmit(message)
            Account.count
          end

          stream_from("bound", method(:deliver))
        end

        private
          def deliver(message, entry = ((return transmit(message)) if true))
            Account.exists?
          end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("next transmit(message)", "transmit(message)"), count: 1
    assert_offense source.sub("if true", "if false"), count: 1
  end

  test "ignores a query in a safely navigated argument with a known nil receiver" do
    source = <<~RUBY
      class Account < ApplicationRecord
      end

      class AccountChannel < ApplicationCable::Channel
        def subscribed
          stream_from("status") do
            player = nil
            player&.transmit(Account.count)
          end
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("player = nil", "player = false"), count: 1
  end

  test "reports queries evaluated in the defaults of a called callable" do
    source = <<~RUBY
      class Account < ApplicationRecord
      end

      class AccountChannel < ApplicationCable::Channel
        def subscribed
          stream_from("status") do
            total = ->(count: Account.count) { count }
            transmit(total.call)
          end
        end
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("total.call", "total.call(count: cached_count)")
  end

  test "ignores a reflectively constructed proc unless the callback invokes it" do
    source = <<~RUBY
      class Account < ApplicationRecord
      end

      class AccountChannel < ApplicationCable::Channel
        def subscribed
          stream_from("status") do
            total = Kernel.public_send(:proc) { Account.count }
            transmit(total.lambda?)
          end
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("total.lambda?", "total.call"), count: 1
  end

  test "reads a block passed to an eager literal array iterator" do
    source = <<~RUBY
      class Account < ApplicationRecord
      end

      class AccountChannel < ApplicationCable::Channel
        def subscribed
          stream_from("status") do
            query = ->(identifier) { Account.find(identifier) }
            [1, 2].each(&query)
          end
        end
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("[1, 2].each", "[].each")
    assert_no_offense source.sub("[1, 2].each", "[1, 2].lazy.map")
  end

  test "does not defer a block passed to a lexical Kernel lookalike" do
    source = <<~RUBY
      class Account < ApplicationRecord
      end

      module Streaming
        module Kernel
          def self.proc = yield
        end

        class AuditChannel < ApplicationCable::Channel
          def subscribed
            stream_from("audit") do
              Kernel.public_send(:proc) { Account.count }
            end
          end
        end
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("Kernel.public_send", "::Kernel.public_send")
  end
end

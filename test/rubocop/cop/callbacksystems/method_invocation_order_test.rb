require "test_helper"

class RuboCop::Cop::Callbacksystems::MethodInvocationOrderTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::MethodInvocationOrder

  test "reports a reorder without correcting methods observed by a definition hook" do
    assert_uncorrectable_offense <<~RUBY
      class Example
        def self.method_added(name)
          log name
        end

        def calculate
        end

        def render
          calculate
        end
      end
    RUBY
  end

  test "keeps the methods of a protected section in the order" do
    assert_no_offense <<~RUBY
      class Example
        def process
          helper
        end

        protected
          def helper
          end
      end
    RUBY
  end

  test "registers offense when callee is defined before caller" do
    assert_offense <<~RUBY
      class Example
        def helper
        end

        def process
          helper
        end
      end
    RUBY
  end

  test "allows callee defined after caller" do
    assert_no_offense <<~RUBY
      class Example
        def process
          helper
        end

        def helper
        end
      end
    RUBY
  end

  test "allows independent methods in any order" do
    assert_no_offense <<~RUBY
      class Example
        def method_a
        end

        def method_b
        end
      end
    RUBY
  end

  test "handles multiple callees" do
    assert_no_offense <<~RUBY
      class Example
        def process
          helper_1
          helper_2
        end

        def helper_1
        end

        def helper_2
        end
      end
    RUBY
  end

  test "moves the last method of a run together with the comment trailing it" do
    assert_correction <<~BAD, <<~GOOD
      class Example
        def helper
        end # shared by both

        def process
          helper
        end
      end
    BAD
      class Example
        def process
          helper
        end

        def helper
        end # shared by both
      end
    GOOD
  end

  test "autocorrects by moving the caller before the callee" do
    assert_correction <<~BAD, <<~GOOD
      class Example
        def helper
        end

        def process
          helper
        end
      end
    BAD
      class Example
        def process
          helper
        end

        def helper
        end
      end
    GOOD
  end

  test "reports without moving a method whose tooling directive would change scope" do
    assert_uncorrectable_offense <<~RUBY
      class Example
        def helper
        end

        # :nocov:
        def process
          helper
        end
        # :nocov:
      end
    RUBY
  end

  test "registers offense when sibling callees are defined out of invocation order" do
    assert_offense <<~RUBY
      class Example
        def process
          helper_b
          helper_a
        end

        def helper_a
        end

        def helper_b
        end
      end
    RUBY
  end

  test "registers offense for multiple callees in wrong order" do
    assert_offense <<~RUBY
      class Example
        def helper_1
        end

        def process
          helper_1
          helper_2
        end

        def helper_2
        end
      end
    RUBY
  end

  test "handles chained calls" do
    assert_no_offense <<~RUBY
      class Example
        def process
          step_1
        end

        def step_1
          step_2
        end

        def step_2
        end
      end
    RUBY
  end

  test "registers offense for nested callee in wrong position" do
    assert_offense <<~RUBY
      class Example
        def nested
        end

        def process
          step_1
        end

        def step_1
          nested
        end
      end
    RUBY
  end

  test "works with private methods" do
    assert_no_offense <<~RUBY
      class Example
        def process
          helper
        end

        private
          def helper
          end
      end
    RUBY
  end

  test "works in modules" do
    assert_no_offense <<~RUBY
      module Example
        def process
          helper
        end

        def helper
        end
      end
    RUBY
  end

  test "ignores calls to methods not defined in the class" do
    assert_no_offense <<~RUBY
      class Example
        def process
          external_method
          puts "hello"
        end
      end
    RUBY
  end

  test "ignores calls with explicit receivers" do
    assert_no_offense <<~RUBY
      class Example
        def helper
        end

        def process
          other.helper
        end
      end
    RUBY
  end

  test "handles class methods in class << self" do
    assert_no_offense <<~RUBY
      class Example
        class << self
          def process
            helper
          end

          def helper
          end
        end
      end
    RUBY
  end

  test "registers and autocorrects class methods inside class << self" do
    assert_correction <<~BAD, <<~GOOD
      class Example
        class << self
          def helper
          end

          def process
            helper
          end
        end
      end
    BAD
      class Example
        class << self
          def process
            helper
          end

          def helper
          end
        end
      end
    GOOD
  end

  test "analyzes instance and singleton method visibility independently" do
    assert_no_offense <<~RUBY
      class Example
        class << self
          private
            def inherited(subclass)
              super
            end
        end

        def initialize
        end
      end
    RUBY
  end

  test "registers and autocorrects direct singleton method definitions" do
    assert_correction <<~BAD, <<~GOOD
      class Example
        def self.helper
        end

        def self.process
          helper
        end
      end
    BAD
      class Example
        def self.process
          helper
        end

        def self.helper
        end
      end
    GOOD
  end

  test "does not treat a singleton method as an instance method callee" do
    assert_no_offense <<~RUBY
      class Example
        class << self
          def helper
          end
        end

        def process
          helper
        end
      end
    RUBY
  end

  test "handles single method class" do
    assert_no_offense <<~RUBY
      class Example
        def process
        end
      end
    RUBY
  end

  test "handles empty class" do
    assert_no_offense <<~RUBY
      class Example
      end
    RUBY
  end

  test "leaves repeated method definitions in their written order" do
    source = <<~RUBY
      class Example
        def helper
        end

        def process
          helper
        end

        def helper
          super
        end
      end
    RUBY

    assert_no_offense source
    assert_no_correction source
  end

  test "reports without ordering methods across an independent comment" do
    assert_uncorrectable_offense <<~RUBY
      class Example
        def helper
        end

        # Public entry points.

        def process
          helper
        end
      end
    RUBY
  end

  test "orders a delegate target after the method that really calls it" do
    assert_correction <<~BAD, <<~GOOD
      class Source
        delegate :present?, to: :object

        def prefix
          inferred_prefix
        end

        private
          def object
            @object ||= record.send(stamp.from)
          end

          def inferred_prefix
            object.model_name.element
          end
      end
    BAD
      class Source
        delegate :present?, to: :object

        def prefix
          inferred_prefix
        end

        private
          def inferred_prefix
            object.model_name.element
          end

          def object
            @object ||= record.send(stamp.from)
          end
      end
    GOOD
  end

  test "allows method referenced by callback symbol" do
    assert_no_offense <<~RUBY
      class Order
        after_commit :notify_later

        def process
          notify_later
        end

        def notify_later
          NotifyJob.perform_later(self)
        end
      end
    RUBY
  end

  test "allows method referenced in lambda callback" do
    assert_no_offense <<~RUBY
      class Order
        before_action -> { load_order }

        def process
          load_order
        end

        def load_order
          @order = Order.find(params[:id])
        end
      end
    RUBY
  end

  test "points to the destination of a method invoked only through a lambda" do
    source = <<~RUBY
      class Report
        def summarize
          listen(-> { record_event })
          collect_rows
          format_rows
        end

        private
          def record_event = log(:summary)

          def collect_rows = rows

          def format_rows = format(rows)
      end
    RUBY

    offense = assert_offense(source, count: 1).first

    assert_equal "def record_event = log(:summary)", offense.highlighted_area.source
    assert_includes offense.message,
      "Method `record_event` should be defined after `format_rows` to keep callers before callees."

    assert_correction source, <<~RUBY
      class Report
        def summarize
          listen(-> { record_event })
          collect_rows
          format_rows
        end

        private
          def collect_rows = rows

          def format_rows = format(rows)

          def record_event = log(:summary)
      end
    RUBY
  end

  test "keeps the first divergence when moving the method would cross a class statement" do
    offenses = assert_offense <<~RUBY, count: 1
      class Report
        def render
          collect_rows
          format_rows
          record_event
        end

        private
          def record_event = log(:summary)

          def collect_rows = rows

          include Formatting

          def format_rows = format(rows)
      end
    RUBY

    assert_includes offenses.first.message, "Method `collect_rows` should be defined before `record_event`"
  end

  test "a callback method leads its group; its macro calls it from the top" do
    assert_correction <<~BAD, <<~GOOD
      class Report
        after_commit :deliver

        def generate
          format
        end

        def format
        end

        def deliver
        end
      end
    BAD
      class Report
        after_commit :deliver

        def deliver
        end

        def generate
          format
        end

        def format
        end
      end
    GOOD
  end

  test "a guard is ordered before the action it guards" do
    assert_correction <<~BAD, <<~GOOD
      class Order
        before_save :normalize, unless: :skip?

        def normalize
        end

        def skip?
        end
      end
    BAD
      class Order
        before_save :normalize, unless: :skip?

        def skip?
        end

        def normalize
        end
      end
    GOOD
  end

  test "a lambda guard leads like a symbol guard" do
    assert_correction <<~BAD, <<~GOOD
      class Order
        before_save :normalize, if: -> { changed? }

        def normalize
        end

        def changed?
        end
      end
    BAD
      class Order
        before_save :normalize, if: -> { changed? }

        def changed?
        end

        def normalize
        end
      end
    GOOD
  end

  test "callback methods lead in guard-then-action order per concern" do
    assert_correction <<~BAD, <<~GOOD
      class Event
        after_update :notify_time, if: :should_notify_time?
        after_update :notify_status, if: :should_notify_status?

        private
          def should_notify_time?
            saved_change_to_starts_at?
          end

          def should_notify_status?
            saved_change_to_status?
          end

          def notify_time
            deliver(:time)
          end

          def notify_status
            deliver(:status)
          end
      end
    BAD
      class Event
        after_update :notify_time, if: :should_notify_time?
        after_update :notify_status, if: :should_notify_status?

        private
          def should_notify_time?
            saved_change_to_starts_at?
          end

          def notify_time
            deliver(:time)
          end

          def should_notify_status?
            saved_change_to_status?
          end

          def notify_status
            deliver(:status)
          end
      end
    GOOD
  end

  test "a macro-referenced method a def calls follows that caller, not the macro" do
    assert_correction <<~BAD, <<~GOOD
      class Order
        after_commit :sync

        def sync
        end

        def process
          sync
        end
      end
    BAD
      class Order
        after_commit :sync

        def process
          sync
        end

        def sync
        end
      end
    GOOD
  end

  test "a delegation target leads like any macro reference" do
    assert_no_offense <<~RUBY
      class Collection
        delegate_missing_to :items

        def items
          @items ||= build
        end

        def build
          []
        end
      end
    RUBY
  end

  test "a callback method leads its group over what the constructor calls" do
    assert_offense <<~RUBY
      class Order
        after_commit :notify

        def initialize(record)
          @record = record
          prepare
        end

        private
          def prepare
          end

          def notify
          end
      end
    RUBY
  end

  test "a macro-referenced method leads its group over what the constructor calls" do
    assert_offense <<~RUBY
      class Graph
        delegate :each, to: :components

        def initialize(names)
          @names = names
          link(names)
        end

        private
          def link(names)
          end

          def components
          end
      end
    RUBY
  end

  test "the constructor leads a macro-referenced method, the order Layout/ClassStructure also asks for" do
    assert_no_offense <<~RUBY
      class Statement
        delegate :source, to: :range

        def initialize(node)
          @node = node
        end

        def range
          @node.source_range
        end
      end
    RUBY
  end

  test "a private callback leads within the private section" do
    assert_correction <<~BAD, <<~GOOD
      class Order
        after_commit :notify

        def total
          compute
        end

        private
          def compute
          end

          def notify
          end
      end
    BAD
      class Order
        after_commit :notify

        def total
          compute
        end

        private
          def notify
          end

          def compute
          end
      end
    GOOD
  end

  test "allows private method to call public method defined above" do
    assert_no_offense <<~RUBY
      class Trial
        def active?
          ends_at > Time.current
        end

        private
          def days_remaining
            return 0 unless active?

            (ends_at - Time.current).to_i
          end
      end
    RUBY
  end

  test "allows multiple private methods to call same public method" do
    assert_no_offense <<~RUBY
      class Trial
        def active?
          true
        end

        private
          def days_remaining
            active? ? 10 : 0
          end

          def status
            active? ? :active : :expired
          end
      end
    RUBY
  end

  test "a protected caller does not place the public methods it calls" do
    assert_no_offense <<~RUBY
      class Trial
        def active?
          true
        end

        def ends_at
          Time.current
        end

        protected
          def days_remaining
            [ ends_at, active? ]
          end
      end
    RUBY
  end

  test "a private callback calling a public method leaves that method after its public caller" do
    assert_correction <<~BAD, <<~GOOD
      class Account
        validate :currency_must_be_locked

        def merchant
        end

        def enabled?
          merchant.connected?
        end

        private
          def currency_must_be_locked
            merchant.currency
          end
      end
    BAD
      class Account
        validate :currency_must_be_locked

        def enabled?
          merchant.connected?
        end

        def merchant
        end

        private
          def currency_must_be_locked
            merchant.currency
          end
      end
    GOOD
  end

  test "still registers offense for private method calling private method out of order" do
    assert_offense <<~RUBY
      class Example
        private
          def helper
          end

          def process
            helper
          end
      end
    RUBY
  end

  test "nested class methods are analyzed independently from outer class" do
    assert_no_offense <<~RUBY
      class Outer
        def process
          helper
        end

        def helper
        end

        private
          class Inner
            def inner_process
              inner_helper
            end

            def inner_helper
            end
          end
      end
    RUBY
  end

  test "does not consider methods from nested class as callees" do
    assert_no_offense <<~RUBY
      class Outer
        def process
          helper
        end

        private
          class Inner
            def helper
            end
          end
      end
    RUBY
  end

  test "registers offense in nested class for wrong order" do
    assert_offense <<~RUBY
      class Outer
        private
          class Inner
            def helper
            end

            def process
              helper
            end
          end
      end
    RUBY
  end

  test "nested class methods do not affect outer class ordering" do
    assert_no_offense <<~RUBY
      class Outer
        def process
          outer_helper
        end

        def outer_helper
        end

        private
          class Inner
            def outer_helper
            end

            def inner_process
            end
          end
      end
    RUBY
  end

  test "does not treat block_pass references as calls on self" do
    assert_no_offense <<~RUBY
      class Example
        def transform
        end

        def process(items)
          items.each(&:transform)
        end
      end
    RUBY
  end

  test "computes visibilities per class instead of memoizing across the file" do
    assert_equal 2, assert_offense(<<~RUBY).size, "Both classes should report the same out-of-order call"
      class A
        private
          def helper
          end

        public

        def main
          helper
        end
      end

      class B
        private
          def main
          end

        public

        def helper
          main
        end
      end
    RUBY
  end
  test "keeps a controller action in place when a macro names it" do
    assert_no_offense <<~RUBY, file: "app/controllers/sessions_controller.rb"
      class SessionsController < ApplicationController
        rate_limit :create, to: 10, within: 30.minutes

        def new
        end

        def create
        end
      end
    RUBY
  end

  test "orders public controller actions in resource order" do
    offenses = assert_offense <<~RUBY, file: "app/controllers/widgets_controller.rb"
      class WidgetsController < ApplicationController
        def create
        end

        def index
        end
      end
    RUBY

    assert_includes offenses.first.message, "Method `index` should be defined before `create`"
  end

  test "reports a guarded public action whose order needs to change without moving the guard" do
    source = <<~RUBY
      class WidgetsController < ApplicationController
        def show = head(:ok)

        if ENV["ENABLE_INDEX"]
          def index = head(:ok)
        end
      end
    RUBY
    offenses = assert_uncorrectable_offense source, count: 1

    assert_equal "index", offenses.first.location.source
    assert_includes offenses.first.message, "Action `index` should be defined before `show`"
    assert_no_offense source.sub("ENV[\"ENABLE_INDEX\"]", "false")
  end

  test "reports guarded actions that can run in the same class body" do
    assert_uncorrectable_offense <<~RUBY, count: 1
      class WidgetsController < ApplicationController
        if enabled?
          def show = head(:ok)
          def index = head(:ok)
        end
      end
    RUBY
  end

  test "reports public actions enclosed in a begin body or rescue handler without moving them" do
    source = <<~RUBY
      class WidgetsController < ApplicationController
        def show = head(:ok)

        begin
          install_optional_index
        rescue LoadError
          def index = head(:ok)
        end
      end
    RUBY

    assert_uncorrectable_offense source, count: 1
    assert_uncorrectable_offense source.sub("    install_optional_index\n  rescue LoadError\n", ""), count: 1
    assert_no_offense source.sub("    def index", "    private\n\n      def index")
  end

  test "reports public actions in both the protected body and the handler" do
    assert_uncorrectable_offense <<~RUBY, count: 1
      class WidgetsController < ApplicationController
        begin
          def show = head(:ok)
          install_optional_index
        rescue LoadError
          def index = head(:ok)
        end
      end
    RUBY
  end

  test "ignores order between mutually exclusive rescue handlers and else" do
    assert_no_offense <<~RUBY
      class WidgetsController < ApplicationController
        begin
          install_optional_report
        rescue LoadError
          def update = head(:ok)
        rescue NameError
          def show = head(:ok)
        else
          def index = head(:ok)
        end
      end
    RUBY
  end

  test "reports public actions that can coexist when a rescue handler retries" do
    source = <<~RUBY
      class WidgetsController < ApplicationController
        missing = true
        begin
          if missing
            missing = false
            raise LoadError
          end
        rescue LoadError
          def show = head(:ok)
          retry
        else
          def index = head(:ok)
        end
      end
    RUBY

    assert_uncorrectable_offense source, count: 1
    assert_no_offense source.sub("retry", "retry if false")
  end

  test "ignores the relative order of mutually exclusive action definitions" do
    source = <<~RUBY
      class WidgetsController < ApplicationController
        if enabled?
          def show = head(:ok)
        else
          def index = head(:ok)
        end
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub("if enabled?", "case edition\n  when :legacy").sub("else", "when :modern")
  end

  test "keeps guarded actions in order when they are private in their own branch" do
    source = <<~RUBY
      class WidgetsController < ApplicationController
        def show = head(:ok)
        def helper = head(:ok)

        if current?
          private

          def index = head(:ok)
        end
      end
    RUBY

    private_definition = "private\n\n    def index = head(:ok)"

    assert_no_offense source
    assert_no_offense source.sub(private_definition, "def index = head(:ok)\n\n    protected :index")
    assert_uncorrectable_offense source.sub(private_definition, "def index = head(:ok)\n  else\n    private")
    assert_uncorrectable_offense source.sub("private", "private :helper")
  end

  test "orders guarded actions after public restores their visibility" do
    source = <<~RUBY
      class WidgetsController < ApplicationController
        def show = head(:ok)

        if enabled?
          private

          def report = head(:ok)

          public

          def index = head(:ok)
        end
      end
    RUBY

    assert_uncorrectable_offense source, count: 1
    assert_uncorrectable_offense source.sub("public\n\n    def index", "public def index"), count: 1
    assert_no_offense source.sub("public\n", "public if report_visible?\n")
  end

  test "orders guarded actions after a named visibility change makes them public" do
    source = <<~RUBY
      class WidgetsController < ApplicationController
        def show = head(:ok)

        if enabled?
          def index = head(:ok)

          protected :index
          public :index
        end
      end
    RUBY

    assert_uncorrectable_offense source, count: 1
    assert_no_offense source.sub("public :index", "public :show")
    assert_no_offense source.sub("public :index", "public :index if report_visible?")
  end

  test "ignores guarded actions hidden by a prepended definition" do
    source = <<~RUBY
      module RestrictedIndex
        private

        def index = head(:forbidden)
      end

      class WidgetsController < ApplicationController
        prepend RestrictedIndex

        def show = head(:ok)

        if enabled?
          def index = head(:ok)
        end
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub("def index = head(:forbidden)", "def reject = head(:forbidden)\n  alias index reject")
    assert_uncorrectable_offense source.sub("prepend RestrictedIndex", "include RestrictedIndex"), count: 1
  end

  test "still orders the private methods of a controller by invocation" do
    offenses = assert_offense <<~RUBY, file: "app/controllers/widgets_controller.rb"
      class WidgetsController < ApplicationController
        def index
          load_widgets
        end

        private
          def scope
          end

          def load_widgets
            scope
          end
      end
    RUBY

    assert_includes offenses.first.message, "Method `load_widgets` should be defined before `scope`"
  end

  test "orders a plain class by invocation, since no action order applies" do
    offenses = assert_offense <<~RUBY, file: "app/controllers/widget.rb"
      class Widget
        def create
        end

        def index
          create
        end
      end
    RUBY

    assert_includes offenses.first.message, "Method `index` should be defined before `create`"
  end

  test "keeps public controller actions in resource order even if they call each other" do
    assert_no_offense <<~RUBY, file: "app/controllers/widgets_controller.rb"
      class WidgetsController < ApplicationController
        def index
        end

        def create
          index
        end
      end
    RUBY
  end

  test "keeps private methods named like actions in invocation order" do
    assert_no_offense <<~RUBY, file: "app/controllers/widgets_controller.rb"
      class WidgetsController < ApplicationController
        private
          def create
            index
          end

          def index
          end
      end
    RUBY
  end

  test "reports calls with an explicit self in an active support class methods block" do
    assert_offense <<~RUBY, count: 1
      module Exportable
        extend ActiveSupport::Concern

        class_methods do
          def document = "report"

          def export = self.document
        end
      end
    RUBY
  end

  test "leaves concern class methods in order when another file observes their definitions" do
    hooks = <<~RUBY
      module Exportable
        module ClassMethods
          def self.method_added(name) = audit(name)
        end
      end
    RUBY

    assert_uncorrectable_offense <<~RUBY, project_sources: { "lib/exportable_hooks.rb" => hooks }
      module Exportable
        extend ActiveSupport::Concern

        class_methods do
          def document = "report"

          def export = document
        end
      end
    RUBY
  end

  test "leaves concern class methods in order when a refinement chooses where to define them" do
    assert_uncorrectable_offense <<~RUBY, project_sources: {}
      module Audit
        class << self
          alias evaluate module_eval
        end

        def self.method_added(name) = record(name)
      end

      module Visibility
        refine ActiveSupport::Concern do
          def class_methods(&block) = Audit.evaluate(&block)
        end
      end

      using Visibility

      module Auditable
        extend ActiveSupport::Concern

        self.class_methods do
          def execute = true

          def call = execute
        end
      end
    RUBY
  end

  test "preserves definitions when an external class_methods override evaluates them in another owner" do
    assert_uncorrectable_offense <<~RUBY, project_sources: {}
      module Hooks
        def self.method_added(name) = record(name)
      end

      module Auditable
      end

      def Auditable.class_methods(&block)
        Hooks.module_eval(&block)
      end

      module Auditable
        extend ActiveSupport::Concern

        class_methods do
          def earlier = true

          def latest = earlier
        end
      end
    RUBY
  end

  test "ignores lookalike class methods blocks and calls after rebinding self" do
    assert_no_offense <<~RUBY
      module Custom
        class_methods do
          def document = "report"

          def export = self.document
        end
      end

      module Exportable
        extend ActiveSupport::Concern

        class_methods do
          def document = "report"

          def export = target.instance_eval { self.document }
        end
      end
    RUBY
  end
end

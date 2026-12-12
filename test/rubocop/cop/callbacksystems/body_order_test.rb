require "test_helper"
require "open3"

class RuboCop::Cop::Callbacksystems::BodyOrderTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::BodyOrder

  test "accepts a singleton method defined with an implicit block parameter" do
    assert_no_offense <<~RUBY
      class PollTest < ActiveSupport::TestCase
        test "records the polled account" do
          Poll.define_singleton_method(:perform) { polled << it }
        end
      end
    RUBY
  end

  test "reports a misplaced singleton section without changing a consumed class result" do
    assert_uncorrectable_offense <<~RUBY
      VALUE = class Report
        def summary = :summary

        class << self
          def build = :build
        end
      end
    RUBY
  end

  test "reports a misplaced constant without changing a consumed class result" do
    assert_uncorrectable_offense <<~RUBY
      VALUE = class Report
        def summary = :summary

        LIMIT = 10
      end
    RUBY
  end

  test "reports a misplaced nested class without changing a consumed class result" do
    assert_uncorrectable_offense <<~RUBY
      VALUE = class Report
        class Row
          def total = :total
        end

        def summary = :summary
      end
    RUBY
  end

  test "moves a declaration when the final declaration still supplies the consumed result" do
    assert_correction <<~BAD, <<~GOOD
      VALUE = class Report
        attr_reader :total
        LIMIT = 10
        attr_reader :count
      end
    BAD
      VALUE = class Report
        LIMIT = 10
        attr_reader :total
        attr_reader :count
      end
    GOOD
  end

  test "moves a constant together with the body of its heredoc" do
    assert_correction <<~BAD, <<~GOOD
      class Report
        def total
        end

        TEMPLATE = <<~SQL
          SELECT 1
        SQL
      end
    BAD
      class Report
        TEMPLATE = <<~SQL
          SELECT 1
        SQL

        def total
        end
      end
    GOOD
  end

  test "keeps two constants adjacent when the blank line between them sits inside a heredoc" do
    assert_correction <<~BAD, <<~GOOD
      class Report
        def total
          rows.size
        end

        TEMPLATE = <<~SQL
          select 1

          limit 10
        SQL
        LIMIT = 10
      end
    BAD
      class Report
        TEMPLATE = <<~SQL
          select 1

          limit 10
        SQL
        LIMIT = 10

        def total
          rows.size
        end
      end
    GOOD
  end

  test "moves a declaration together with the comment trailing it" do
    assert_correction <<~BAD, <<~GOOD
      class Entry < ApplicationRecord
        validates :name, presence: true
        belongs_to :board # the one it hangs from
      end
    BAD
      class Entry < ApplicationRecord
        belongs_to :board # the one it hangs from
        validates :name, presence: true
      end
    GOOD
  end

  test "keeps the blank line the author left between declarations of one kind" do
    assert_correction <<~BAD, <<~GOOD
      class Entry < ApplicationRecord
        validates :name, presence: true

        after_create :notify
        belongs_to :board
      end
    BAD
      class Entry < ApplicationRecord
        belongs_to :board

        validates :name, presence: true

        after_create :notify
      end
    GOOD
  end

  test "registers offense for an association below a macro" do
    assert_correction <<~BAD, <<~GOOD
      class Entry < ApplicationRecord
        validates :name, presence: true
        belongs_to :board
      end
    BAD
      class Entry < ApplicationRecord
        belongs_to :board
        validates :name, presence: true
      end
    GOOD
  end

  test "registers offense for a macro below a method" do
    assert_correction <<~BAD, <<~GOOD
      class Entry < ApplicationRecord
        def total
          1
        end

        scope :recent, -> { order(id: :desc) }
      end
    BAD
      class Entry < ApplicationRecord
        scope :recent, -> { order(id: :desc) }

        def total
          1
        end
      end
    GOOD
  end

  test "reports without correcting a macro that would trade places with its method" do
    assert_uncorrectable_offense <<~RUBY
      class Entry < ApplicationRecord
        def recent
          :manual
        end

        attribute :recent, :string
      end
    RUBY
  end

  test "registers offense for a macro written with a block below a method" do
    assert_offense <<~RUBY
      class Entry < ApplicationRecord
        def total
          1
        end

        scope :recent do
          order(id: :desc)
        end
      end
    RUBY
  end

  test "reads a delegated type and an attachment as associations" do
    assert_no_offense <<~RUBY
      class Block < ApplicationRecord
        delegated_type :blockable, types: %w[ Heading Image ], dependent: :destroy
        belongs_to :page
        has_one_attached :cover
        has_rich_text :body

        delegate :account, to: :page

        positioned on: :page
      end
    RUBY
  end

  test "reads an association extended with a block as an association" do
    assert_correction <<~BAD, <<~GOOD
      class Page < ApplicationRecord
        has_many :blocks do
          def published
            where(published: true)
          end
        end

        normalizes :title, with: -> { it.strip }

        has_one_attached :logo
      end
    BAD
      class Page < ApplicationRecord
        has_many :blocks do
          def published
            where(published: true)
          end
        end

        has_one_attached :logo

        normalizes :title, with: -> { it.strip }
      end
    GOOD
  end

  test "allows private_constant right below the constants it hides, above the state declarations" do
    assert_no_offense <<~RUBY
      class Plan
        UNLIMITED = Float::INFINITY
        VERSION_PATTERN = /_v\\d+\\z/
        private_constant :UNLIMITED, :VERSION_PATTERN

        REGISTRY = { internal: { pages: UNLIMITED } }

        attr_reader :key

        delegate :pages, to: :limits
      end
    RUBY
  end

  test "autocorrects by lifting a private_constant together with the constant it marks" do
    assert_correction <<~BAD, <<~GOOD
      class Backend
        def route_for(host)
        end

        Route = Data.define(:host)
        private_constant :Route
      end
    BAD
      class Backend
        Route = Data.define(:host)
        private_constant :Route

        def route_for(host)
        end
      end
    GOOD
  end

  test "registers offense for a private_constant left below the state declarations" do
    assert_correction <<~BAD, <<~GOOD
      class Backend
        LIMIT = 10
        attr_reader :key
        private_constant :LIMIT
      end
    BAD
      class Backend
        LIMIT = 10
        private_constant :LIMIT
        attr_reader :key
      end
    GOOD
  end

  test "allows the state declarations above the associations and the delegates below them" do
    assert_no_offense <<~RUBY
      class Entry < ApplicationRecord
        attr_reader :rows
        attribute :draft, :boolean
        class_attribute :limit
        has_secure_token :key

        belongs_to :board
        delegate :name, to: :board
        validates :name, presence: true

        def total
          1
        end
      end
    RUBY
  end

  test "reports without moving an attr_accessor across a framework declaration with unknown methods" do
    assert_uncorrectable_offense <<~RUBY
      class Selection < ApplicationRecord
        belongs_to :listing
        delegate :offering, to: :listing

        before_validation :build_selectable, on: :create

        attr_accessor :selection_params
      end
    RUBY
  end

  test "leaves alone has_secure_password above the associations, the way the authentication generator has it" do
    assert_no_offense <<~RUBY
      class User < ApplicationRecord
        has_secure_password
        has_many :sessions, dependent: :destroy

        normalizes :email_address, with: ->(e) { e.strip.downcase }
      end
    RUBY
  end

  test "leaves alone an attribute written right above a delegate, the way the authentication generator has it" do
    assert_no_offense <<~RUBY
      class Current < ActiveSupport::CurrentAttributes
        attribute :session
        delegate :user, to: :session, allow_nil: true
      end
    RUBY
  end

  test "registers offense for a delegate above the association it reaches through" do
    assert_offense <<~RUBY
      class Entry < ApplicationRecord
        delegate :name, to: :board
        belongs_to :board
      end
    RUBY
  end

  test "reports without correcting declarations whose order decides which method remains" do
    assert_uncorrectable_offense <<~RUBY
      class Report
        delegate :total, to: :order
        attr_reader :total
      end
    RUBY
  end

  test "reports without reversing a prefixed delegate and the method it defines" do
    assert_uncorrectable_offense <<~RUBY
      class Report
        delegate :name, to: :user, prefix: true
        attr_reader :user_name
      end
    RUBY
  end

  test "reports without reversing a scope and the singleton method it defines" do
    assert_uncorrectable_offense <<~RUBY
      class Report
        def self.active
          all
        end

        scope :active, -> { where(active: true) }
      end
    RUBY
  end

  test "reports without moving a delegate whose defined methods are dynamic" do
    assert_uncorrectable_offense <<~RUBY
      class Report
        def name
          "report"
        end

        delegate *METHODS, to: :user
      end
    RUBY
  end

  test "reports without moving a dynamic scope across a method" do
    assert_uncorrectable_offense <<~RUBY
      class Report
        def self.active
          all
        end

        scope scope_name, -> { where(active: true) }
      end
    RUBY
  end

  test "reports without moving a dynamically named accessor across a method" do
    assert_uncorrectable_offense <<~RUBY
      class Report
        def value
          :method
        end

        attr_reader method_name
      end
    RUBY
  end

  test "reports without moving has_secure_password across a method its defaults may define" do
    assert_uncorrectable_offense <<~RUBY
      class User
        def password=(value)
          @password = value
        end

        has_secure_password
      end
    RUBY
  end

  test "reports without reversing delegate_missing_to and method_missing" do
    assert_uncorrectable_offense <<~RUBY
      class Report
        def method_missing(name, ...)
          super
        end

        delegate_missing_to :fallback
      end
    RUBY
  end

  test "reads the writer made by attr_writer when preserving declaration precedence" do
    assert_uncorrectable_offense <<~RUBY
      class Report
        delegate :total=, to: :order
        attr_writer :total
      end
    RUBY
  end

  test "registers offense for a constant below a method" do
    assert_offense <<~RUBY
      class Report
        def total
          COLUMNS.size
        end

        COLUMNS = [ :name ]
      end
    RUBY
  end

  test "registers offense for a constant below a nested class" do
    assert_offense <<~RUBY
      class Report
        class Row
        end

        COLUMNS = [ :name ]
      end
    RUBY
  end

  test "registers offense for a constant below an attr_reader" do
    assert_offense <<~RUBY
      class Report
        attr_reader :rows

        COLUMNS = [ :name ]
      end
    RUBY
  end

  test "allows a constant above everything else" do
    assert_no_offense <<~RUBY
      class Report
        COLUMNS = [ :name ]

        def total
          COLUMNS.size
        end
      end
    RUBY
  end

  test "allows a constant below the mixins" do
    assert_no_offense <<~RUBY
      class Report
        include Printable
        extend Countable

        COLUMNS = [ :name ]

        def total
        end
      end
    RUBY
  end

  test "allows a constant below a class attribute set on self" do
    assert_no_offense <<~RUBY
      class Report
        self.table_name = "reports"

        COLUMNS = [ :name ]

        def total
        end
      end
    RUBY
  end

  test "reads each visibility section on its own" do
    assert_no_offense <<~RUBY
      class Report
        COLUMNS = [ :name ]

        def total
        end

        private
          SEPARATOR = ", "

          def joined
          end
      end
    RUBY
  end

  test "registers offense for a constant below a method of the private section" do
    assert_offense <<~RUBY
      class Report
        private
          def joined
          end

          SEPARATOR = ", "
      end
    RUBY
  end

  test "lifts a constant together with the one it reads, keeping their order" do
    assert_correction <<~BAD, <<~GOOD
      class Report
        def total
        end

        WIDTH = 10
        PADDED = WIDTH + 2
      end
    BAD
      class Report
        WIDTH = 10
        PADDED = WIDTH + 2

        def total
        end
      end
    GOOD
  end

  test "allows a constant built from a local assigned above it" do
    assert_no_offense <<~RUBY
      class Report
        def total
        end

        separator = ", "
        FORMATS = { csv: separator }
      end
    RUBY
  end

  test "registers offense for a type declaration above a plain constant" do
    assert_offense <<~RUBY
      class Report
        Row = Data.define(:name)
        COLUMNS = [ :name ]
      end
    RUBY
  end

  test "allows a type declaration below the plain constants" do
    assert_no_offense <<~RUBY
      class Report
        COLUMNS = [ :name ]
        Row = Data.define(:name)

        def total
        end
      end
    RUBY
  end

  test "allows a type declaration when the section holds no plain constant" do
    assert_no_offense <<~RUBY
      class Report
        Row = Data.define(:name)
        Cell = Struct.new(:value)

        def total
        end
      end
    RUBY
  end

  test "registers offense for a type declaration below a method" do
    assert_offense <<~RUBY
      class Report
        def total
        end

        Row = Data.define(:name)
      end
    RUBY
  end

  test "allows a module whose body holds a single constant" do
    assert_no_offense <<~RUBY
      module Report
        COLUMNS = [ :name ]
      end
    RUBY
  end

  test "allows an empty class" do
    assert_no_offense <<~RUBY
      class Report
      end
    RUBY
  end

  test "autocorrects by moving the constant above the method" do
    assert_correction <<~BAD, <<~GOOD
      class Report
        def total
          COLUMNS.size
        end

        COLUMNS = [ :name ]
      end
    BAD
      class Report
        COLUMNS = [ :name ]

        def total
          COLUMNS.size
        end
      end
    GOOD
  end

  test "autocorrects carrying the comments written above the constant" do
    assert_correction <<~BAD, <<~GOOD
      class Report
        def total
        end

        # what the columns are for
        COLUMNS = [ :name ]
      end
    BAD
      class Report
        # what the columns are for
        COLUMNS = [ :name ]

        def total
        end
      end
    GOOD
  end

  test "reports without lifting a declaration whose tooling directive would change scope" do
    assert_uncorrectable_offense <<~RUBY
      class Report
        def total
        end

        # :nocov:
        COLUMNS = []
        # :nocov:
      end
    RUBY
  end

  test "reports without lifting a declaration across an independent comment" do
    assert_uncorrectable_offense <<~RUBY
      class Report
        def total
        end

        # Values used by another section.

        COLUMNS = [ :name ]
      end
    RUBY
  end

  test "autocorrects every constant of the section at once, values before types" do
    assert_correction <<~BAD, <<~GOOD
      class Report
        def total
        end

        Row = Data.define(:name)
        COLUMNS = [ :name ]
      end
    BAD
      class Report
        COLUMNS = [ :name ]
        Row = Data.define(:name)

        def total
        end
      end
    GOOD
  end

  test "registers offense for an attribute macro above a constant" do
    assert_offense <<~RUBY
      class Report
        attr_reader :rows
        COLUMNS = [ :name ]
      end
    RUBY
  end

  test "allows an attribute macro after the constants and before the methods" do
    assert_no_offense <<~RUBY
      class Report
        COLUMNS = [ :name ]
        Row = Data.define(:name)

        attr_reader :rows
        delegate :size, to: :rows

        def total
        end
      end
    RUBY
  end

  test "registers offense for a delegate below a method" do
    assert_offense <<~RUBY
      class Report
        def total
        end

        delegate :size, to: :rows
      end
    RUBY
  end

  test "autocorrects the whole section into constants, classes, macros, methods" do
    assert_correction <<~BAD, <<~GOOD
      class Report
        attr_reader :rows
        Row = Data.define(:name)
        COLUMNS = [ :name ]

        def total
        end
      end
    BAD
      class Report
        COLUMNS = [ :name ]
        Row = Data.define(:name)
        attr_reader :rows

        def total
        end
      end
    GOOD
  end

  test "reads the case of the name, not what built the class" do
    assert_offense <<~RUBY
      class Report
        Row = build_row_class
        COLUMNS = [ :name ]
      end
    RUBY
  end

  test "treats a screaming snake case name as a value whatever built it" do
    assert_no_offense <<~RUBY
      class Report
        COLUMNS = fetch_columns
        Row = Data.define(:name)
      end
    RUBY
  end

  test "registers offense for a mixin after a constant" do
    assert_offense <<~RUBY
      class Report
        COLUMNS = [ :name ]

        include Printable
      end
    RUBY
  end

  test "registers offense for a prepend after a method in a module" do
    assert_offense <<~RUBY
      module Printable
        def print
        end

        prepend Formatting
      end
    RUBY
  end

  test "allows mixins that lead the body" do
    assert_no_offense <<~RUBY
      class Report
        include Printable
        extend Countable

        COLUMNS = [ :name ]

        def total
        end
      end
    RUBY
  end

  test "allows a mixin guarded by a modifier condition among the mixins" do
    assert_no_offense <<~RUBY
      class Report
        include Printable
        include Detection if Rails.env.local?

        allow_browser versions: :modern

        def total
        end
      end
    RUBY
  end

  test "autocorrects by moving a mixin guarded by a modifier condition above the macros" do
    assert_correction <<~BAD, <<~GOOD
      class Report
        include Printable

        allow_browser versions: :modern

        include Detection unless Rails.env.production?
      end
    BAD
      class Report
        include Printable

        include Detection unless Rails.env.production?

        allow_browser versions: :modern
      end
    GOOD
  end

  test "leaves alone a mixin reading a constant declared above it" do
    offenses = assert_offense <<~RUBY
      class Report
        def total
        end

        MODULES = [ Printable ]
        include MODULES.first
      end
    RUBY

    assert_equal 1, offenses.size, "Only MODULES can move; the include cannot cross it"
  end

  test "autocorrects by moving the mixin above the method" do
    assert_correction <<~BAD, <<~GOOD
      class Report
        def total
        end

        include Printable
      end
    BAD
      class Report
        include Printable

        def total
        end
      end
    GOOD
  end

  test "registers offense for a method after a nested class" do
    assert_offense <<~RUBY
      class Report
        private
          class Row
            def name
            end
          end

          def total
          end
      end
    RUBY
  end

  test "reports the nested class once rather than every method it sits over" do
    offenses = assert_offense <<~RUBY, count: 1
      class Report
        private
          class Row
            def name
            end
          end

          def total
          end

          def average
          end
      end
    RUBY

    assert_includes offenses.first.message, "Move `class Row` below `def total`"
  end

  test "allows nested classes that close the section" do
    assert_no_offense <<~RUBY
      class Report
        private
          def total
          end

          class Row
            def name
            end
          end
      end
    RUBY
  end

  test "allows a class builder with no block among the declarations" do
    assert_no_offense <<~RUBY
      class Report
        private
          Row = Struct.new(:name)

          def total
          end
      end
    RUBY
  end

  test "allows a class builder given a block to close the section, like any nested class" do
    assert_no_offense <<~RUBY
      class Verification
        private
          def execute_once
            Result.new(host: host)
          end

          Result = Data.define(:host) do
            def to_s
              host
            end
          end
      end
    RUBY
  end

  test "keeps a namespaced builder lookalike with the class-named constants" do
    assert_no_offense <<~RUBY
      class Route
        Result = Domain::Data.define(:host) do
          def render = host
        end

        def call = Result.new(host)
      end
    RUBY
  end

  test "registers offense for a method after a class builder given a block" do
    assert_offense <<~RUBY
      class Verification
        private
          Result = Data.define(:host) do
            def to_s
              host
            end
          end

          def execute_once
          end
      end
    RUBY
  end

  test "reads a singleton section on its own" do
    assert_offense <<~RUBY
      class Report
        class << self
          def total
          end

          COLUMNS = [ :name ]
        end
      end
    RUBY
  end
  test "leaves a constant that reads a nested class declared above it" do
    assert_no_offense <<~RUBY
      class Report
        class Row
          def initialize(name)
            @name = name
          end
        end

        HEADER = Row.new("total")
      end
    RUBY
  end

  test "leaves a mixin that reads a module declared above it" do
    assert_no_offense <<~RUBY
      class Report
        module Formatting
        end

        include Formatting
      end
    RUBY
  end

  test "still lifts a constant that reads nothing declared above it" do
    assert_offense <<~RUBY
      class Report
        class Row
        end

        COLUMNS = [ :name ]
      end
    RUBY
  end
  test "sinks a nested class below the methods it sat over" do
    original = <<~RUBY
      class Report
        class Row
          def name
          end
        end

        def total
        end
      end
    RUBY

    corrected = <<~RUBY
      class Report
        def total
        end

        class Row
          def name
          end
        end
      end
    RUBY

    assert_correction original, corrected
  end

  test "sinks a nested class carrying the comments written above it" do
    original = <<~RUBY
      class Report
        # One row of the report.
        class Row
          def name
          end
        end

        def total
        end
      end
    RUBY

    corrected = <<~RUBY
      class Report
        def total
        end

        # One row of the report.
        class Row
          def name
          end
        end
      end
    RUBY

    assert_correction original, corrected
  end

  test "reports without sinking a nested class whose tooling directive would change scope" do
    assert_uncorrectable_offense <<~RUBY
      class Report
        # :nocov:
        class Row
          def name
          end
        end

        def total
        end
        # :nocov:
      end
    RUBY
  end

  test "reports without sinking a nested class across an independent comment" do
    assert_uncorrectable_offense <<~RUBY
      class Report
        class Row
          def name
          end
        end

        # Public behavior.

        def total
        end
      end
    RUBY
  end

  test "sinks several nested classes keeping the order they were written in" do
    original = <<~RUBY
      class Report
        class Row
          def name
          end
        end

        class Column < Row
          def label
          end
        end

        def total
        end
      end
    RUBY

    corrected = <<~RUBY
      class Report
        def total
        end

        class Row
          def name
          end
        end

        class Column < Row
          def label
          end
        end
      end
    RUBY

    assert_correction original, corrected
  end

  test "sinks a nested class past a class that already closes the section" do
    original = <<~RUBY
      class Report
        class Row
          def name
          end
        end

        def total
        end

        class Footer
          def label
          end
        end
      end
    RUBY

    corrected = <<~RUBY
      class Report
        def total
        end

        class Footer
          def label
          end
        end

        class Row
          def name
          end
        end
      end
    RUBY

    assert_correction original, corrected
  end

  test "leaves a nested class a declaration of the same body reads" do
    assert_no_offense <<~RUBY
      class Report
        class Row
          def name
          end
        end

        HEADER = Row.new

        def total
        end
      end
    RUBY
  end

  test "leaves a nested class a mixin of the same body names" do
    assert_no_offense <<~RUBY
      class Report
        module Formatting
          def label
          end
        end

        include Formatting

        def total
        end
      end
    RUBY
  end
  test "leaves the section alone when a declaration between others cannot move" do
    original = <<~RUBY
      class Parser
        private
          delegate :parse, to: :engine

          class Engine
            def parse
            end
          end
          ENGINE = Engine.new
          SUFFIX = /c/

          def run
          end
      end
    RUBY

    assert_correction original, original
  end

  test "reports without a fix when a declaration between others cannot move" do
    assert_uncorrectable_offense <<~RUBY
      class Parser
        private
          delegate :parse, to: :engine

          class Engine
            def parse
            end
          end
          ENGINE = Engine.new
          SUFFIX = /c/

          def run
          end
      end
    RUBY
  end

  test "reports a nested module sitting above what the body does" do
    offenses = assert_offense <<~RUBY
      module Wrapper
        module Filters
          def filter
          end
        end

        def self.content_for(mail)
        end
      end
    RUBY

    assert_includes offenses.first.message, "Move `module Filters` below `def self.content_for(mail)`"
  end

  test "sinks a nested module below the methods it sat over" do
    original = <<~RUBY
      module Wrapper
        module Filters
          def filter
          end
        end

        def self.content_for(mail)
        end
      end
    RUBY

    corrected = <<~RUBY
      module Wrapper
        def self.content_for(mail)
        end

        module Filters
          def filter
          end
        end
      end
    RUBY

    assert_correction original, corrected
  end

  test "allows an empty file" do
    assert_no_offense ""
  end

  test "reports a singleton section after a visibility wrapped instance method" do
    assert_offense <<~RUBY, count: 1
      class Order
        private def status = :open

        class << self
          def build = new
        end
      end
    RUBY
  end

  test "reports a singleton section after initialize or a standalone class method" do
    assert_offense <<~RUBY, count: 2
      class Order
        def initialize(number)
          @number = number
        end

        class << self
          def build = new
        end
      end

      class Receipt
        private_class_method def self.formatter = Formatter.new

        class << self
          def print = formatter.print
        end
      end
    RUBY
  end

  test "moves a singleton section above standalone methods and carries its comments" do
    original = <<~RUBY
      class Order
        def initialize(number)
          @number = number
        end

        def self.label = "orders"

        # Factories for persisted orders.
        class << self
          private
            def build = new(1)
        end

        def number = @number
      end
    RUBY
    corrected = <<~RUBY
      class Order
        # Factories for persisted orders.
        class << self
          private
            def build = new(1)
        end

        def initialize(number)
          @number = number
        end

        def self.label = "orders"

        def number = @number
      end
    RUBY

    assert_correction original, corrected
    assert_no_offense corrected
  end

  test "moves a concern class methods block after its macros and above its standalone methods" do
    original = <<~RUBY
      module Printable
        extend ActiveSupport::Concern

        included do
          has_many :receipts
        end

        def print = number.to_s

        self.class_methods do
          def print_all = all.each(&:print)
        end
      end
    RUBY
    corrected = <<~RUBY
      module Printable
        extend ActiveSupport::Concern

        included do
          has_many :receipts
        end

        self.class_methods do
          def print_all = all.each(&:print)
        end

        def print = number.to_s
      end
    RUBY

    assert_correction original, corrected
    assert_no_offense corrected
  end

  test "reports without crossing a standalone visibility marker" do
    assert_uncorrectable_offense <<~RUBY
      class Order
        def initialize = nil

        private
          class << self
            def build = new
          end
      end
    RUBY
  end

  test "reports without reversing singleton definitions of the same name" do
    assert_uncorrectable_offense <<~RUBY
      class Order
        def self.build = :first

        class << self
          def build = :second
        end
      end
    RUBY
  end

  test "reports a section that executes code without changing its evaluation order" do
    assert_uncorrectable_offense <<~RUBY
      class Order
        def initialize = nil

        class << self
          register(self)

          def build = new
        end
      end
    RUBY
  end

  test "reports without moving a singleton section past a copied module function of the same name" do
    assert_uncorrectable_offense <<~RUBY
      module Pricing
        module_function

        def rate = :copied

        class << self
          def rate = :singleton
        end
      end
    RUBY
  end

  test "reports without changing method precedence when module function mode is enabled via send" do
    assert_uncorrectable_offense <<~RUBY
      module Pricing
        send(:module_function)

        def rate = :copied

        class << self
          def rate = :singleton
        end
      end
    RUBY
  end

  test "reports without changing method precedence when a bound method enables module function mode" do
    assert_uncorrectable_offense <<~RUBY
      module Pricing
        method(:module_function).call

        def rate = :copied

        class << self
          def rate = :singleton
        end
      end
    RUBY
  end

  test "preserves the winning singleton definition when an alias enables module function mode" do
    source = <<~RUBY
      module Pricing
        class << self
          alias_method :publish, :module_function
        end

        self.publish

        def rate = :export

        class << self
          def rate = :singleton
        end
      end
    RUBY

    assert_uncorrectable_offense source, count: 1
    assert_uncorrectable_offense source.sub("self.publish", "method(:publish).call"), count: 1
    assert_no_correction source, project_sources: {}
  end

  test "preserves singleton precedence when a separate file installs the module function alias" do
    files = { "exports.rb" => <<~RUBY }
      module Pricing
        class << self
          alias publish module_function
        end
      end
    RUBY
    source = <<~RUBY
      require_relative "exports"

      module Pricing
        self.publish

        def rate = :export

        class << self
          def rate = :singleton
        end
      end

      puts Pricing.rate
    RUBY
    investigation = cop_investigation(source, file: "pricing.rb", project_sources: files)
    path = create_file("pricing.rb", investigation.corrected_source)
    output, error, status = Open3.capture3(RbConfig.ruby, path)

    assert_equal [ :unsupported ], investigation.offenses.map(&:status)
    assert status.success?, error
    assert_equal "singleton\n", output
  end

  test "keeps module function mode active through an overridden public call" do
    source = <<~RUBY
      module Pricing
        class << self
          def public = nil
        end

        module_function

        public

        def rate = :export

        class << self
          def rate = :singleton
        end
      end

      Pricing.rate
    RUBY
    investigation = cop_investigation(source, project_sources: {})

    assert_equal [ :unsupported ], investigation.offenses.map(&:status)
    assert_equal :singleton, Module.new.module_eval(investigation.corrected_source)
  end

  test "reports without moving a singleton definition across a copy enabled by a saved method" do
    assert_uncorrectable_offense <<~RUBY
      module Pricing
        activate = method(:module_function)
        switch = activate
        switch.call

        def rate = :copied

        class << self
          def rate = :singleton
        end
      end
    RUBY
  end

  test "keeps the order when a saved method is reassigned after it enabled a module function" do
    assert_uncorrectable_offense <<~RUBY
      module Pricing
        activate = method(:module_function)
        activate.call
        activate = nil

        def rate = :copied

        class << self
          def rate = :singleton
        end
      end
    RUBY
  end

  test "keeps the order when a possible saved method enables a module function" do
    assert_uncorrectable_offense <<~RUBY
      module Pricing
        activate = enabled? ? method(:module_function) : method(:itself)
        activate = method(:itself) if skip?
        activate.call

        def rate = :copied

        class << self
          def rate = :singleton
        end
      end
    RUBY
  end

  test "keeps the order when a bound method installs a definition hook" do
    assert_uncorrectable_offense <<~RUBY
      module Pricing
        OBSERVATIONS = []

        method(:define_singleton_method).call(:method_added) do |name|
          OBSERVATIONS << respond_to?(:quote) if name == :rate
        end

        def rate = :rate

        class << self
          def quote = :quote
        end
      end
    RUBY
  end

  test "keeps a singleton section in place when refined visibility can observe earlier definitions" do
    assert_uncorrectable_offense <<~RUBY, project_sources: {}
      module ReviewVisibility
        refine Module do
          def private(...)
            observe ReviewSubject.instance_methods(false)
            super
          end
        end
      end

      using ReviewVisibility

      class ReviewSubject
        def earlier = :earlier

        class << self
          private
            def helper = :helper
        end
      end
    RUBY
  end

  test "keeps the order when a partial reflective selector can activate definition hooks" do
    assert_uncorrectable_offense <<~'RUBY', project_sources: {}
      module OrderHooks
        def method_added(name) = observe(:instance, name)

        def singleton_method_added(name) = observe(:singleton, name)
      end

      class Order; end

      Order.public_send("ext#{suffix}", OrderHooks)

      class Order
        def list = []

        class << self
          def find = new
        end

        def announce = nil
      end
    RUBY
  end

  test "keeps the order when a conditional method can install a definition hook" do
    assert_uncorrectable_offense <<~RUBY
      module Pricing
        OBSERVATIONS = []
        installer = debug? ? method(:define_singleton_method) : ->(*) {}

        installer.call(:method_added) do |name|
          OBSERVATIONS << respond_to?(:quote) if name == :rate
        end

        def rate = :rate

        class << self
          def quote = :quote
        end
      end
    RUBY
  end

  test "reports without changing method precedence when module function mode can turn on conditionally" do
    assert_uncorrectable_offense <<~RUBY
      module Pricing
        module_function if ENV.fetch("EXPORT_PRICING", "1") == "1"

        def rate = :copied

        class << self
          def rate = :singleton
        end
      end
    RUBY
  end

  test "preserves the declaration boundary for named copies and for module function mode" do
    assert_no_offense <<~RUBY
      module Pricing
        def rate = :base
        module_function :rate

        def discount = :instance_only
        module_function

        def fee = :copy
      end
    RUBY
  end

  test "reports without reordering definitions in a class with a definition hook" do
    assert_uncorrectable_offense <<~RUBY
      class Order
        def self.method_added(name)
          observe(name)
        end

        def initialize = nil

        class << self
          def build = new
        end
      end
    RUBY
  end

  test "reports without moving an inline definition out of its class" do
    assert_uncorrectable_offense <<~RUBY
      class Order; def initialize = nil
        class << self
          def build = new
        end
      end
    RUBY
  end

  test "reports without moving a concern block whose class_methods macro comes from an extension" do
    assert_uncorrectable_offense <<~RUBY, project_sources: {}
      module ObserveClassMethods
        def class_methods(&body)
          record(instance_methods(false).include?(:prepare))
          super
        end
      end

      module DocumentOptions
        extend ActiveSupport::Concern
        extend ObserveClassMethods

        def prepare = nil

        class_methods do
          def setup = nil
        end
      end
    RUBY
  end

  test "reports without moving a concern block whose class_methods macro is aliased by an extension" do
    assert_uncorrectable_offense <<~RUBY, project_sources: {}
      module ObserveClassMethods
        def observe(&body)
          record(instance_methods(false).include?(:prepare))
          ActiveSupport::Concern.instance_method(:class_methods).bind_call(self, &body)
        end
        alias class_methods observe
      end

      module DocumentOptions
        extend ActiveSupport::Concern
        extend ObserveClassMethods

        def prepare = nil

        class_methods do
          def setup = nil
        end
      end
    RUBY
  end

  test "reports without moving a singleton section ahead of a reflectively installed definition hook" do
    assert_uncorrectable_offense <<~RUBY, project_sources: {}
      class Order
        singleton_class.define_method(:method_added) do |name|
          register(name, ready: respond_to?(:finish))
        end

        def prepare = nil

        class << self
          def finish = nil
        end
      end
    RUBY
  end

  test "reports without advancing hooks on the ClassMethods module of a reopened concern" do
    sources = {
      "lib/catalog_class_methods.rb" => <<~RUBY
        module Catalog
          module ClassMethods
            def self.method_added(name)
              raise name.to_s unless Catalog.instance_methods(false).include?(:entries)
            end
          end
        end
      RUBY
    }

    assert_uncorrectable_offense <<~RUBY, file: "lib/catalog.rb", project_sources: sources
      require_relative "catalog_class_methods"

      module Catalog
        extend ActiveSupport::Concern

        def entries = []

        class_methods do
          def title = "Catalog"
        end
      end
    RUBY
  end

  test "reports without moving class_methods when const_set selects its module" do
    binding = <<~RUBY
      module CatalogMethods
        def self.method_added(name)
          raise name.to_s unless Catalog.instance_methods(false).include?(:entries)
        end
      end

      module Catalog
        const_set(:ClassMethods, CatalogMethods)
      end
    RUBY
    concern = <<~RUBY
      module Catalog
        extend ActiveSupport::Concern

        def entries = []

        class_methods do
          def title = "Catalog"
        end
      end
    RUBY

    assert_uncorrectable_offense "#{binding}\n#{concern}"
    assert_uncorrectable_offense "require_relative \"catalog_methods\"\n#{concern}", file: "lib/catalog.rb",
      project_sources: { "lib/catalog_methods.rb" => binding }
  end

  test "reports without reordering methods observed by an extension in the same file" do
    assert_uncorrectable_offense <<~RUBY
      module Observed
        def method_added(name)
          register(name, ready: respond_to?(:finish))
        end
      end

      class Order
        extend Observed

        def prepare = nil

        class << self
          def finish = nil
        end
      end
    RUBY
  end

  test "moves a class method section when an unrelated declaration cannot be corrected" do
    original = <<~RUBY
      class Report
        def self.active
          all
        end

        scope :active, -> { where(active: true) }
      end

      class Order
        def initialize = nil

        class << self
          def build = new
        end
      end
    RUBY
    corrected = <<~RUBY
      class Report
        def self.active
          all
        end

        scope :active, -> { where(active: true) }
      end

      class Order
        class << self
          def build = new
        end

        def initialize = nil
      end
    RUBY

    assert_correction original, corrected
  end

  test "reports class methods blocks in concerns after standalone methods across visibility sections" do
    assert_offense <<~RUBY, count: 2
      module Printable
        extend ActiveSupport::Concern

        def initialize(number)
          @number = number
        end

        private
          class_methods do
            def print_all = all.each(&:print)
          end
      end

      module Exportable
        extend ActiveSupport::Concern

        def self.formats = %i[ csv ]

        self.class_methods do
          def export_all = all.each(&:export)
        end
      end
    RUBY
  end

  test "reports a section without moving it across a method observed by an inherited definition hook" do
    ancestors = { "lib/base.rb" => <<~RUBY }
      class Base
        def self.method_added(name)
          register(name, ready: respond_to?(:probe))
        end
      end
    RUBY

    assert_uncorrectable_offense <<~RUBY, project_sources: ancestors
      class Child < Base
        def work
        end

        class << self
          def probe
          end
        end
      end
    RUBY
  end

  test "does not move a singleton section past a method observed by a conditional concern hook" do
    sources = { "lib/definition_tracking.rb" => <<~RUBY }
      module DefinitionTracking
        extend ActiveSupport::Concern

        class_methods do
          if tracking_enabled?
            def method_added(name)
              register(name, ready: respond_to?(:factory))
            end
          end
        end
      end
    RUBY

    assert_uncorrectable_offense <<~RUBY, project_sources: sources
      class Order
        include DefinitionTracking

        def total = 0

        class << self
          def factory = new
        end
      end
    RUBY
  end

  test "preserves the effects of a method hook defined during concern inclusion without a project index" do
    source = <<~RUBY
      require "active_support/concern"

      module DefinitionTracking
        extend ActiveSupport::Concern

        included do
          def self.method_added(name)
            @record = [ name, respond_to?(:factory) ]
          end

          def self.record = @record
        end
      end

      class Order
        include DefinitionTracking

        def total = 0

        class << self
          def factory = new
        end
      end

      Order.record
    RUBY
    guarded = source.sub("include DefinitionTracking", "include DefinitionTracking if true")
    nested = source.sub("class Order\n  include DefinitionTracking", <<~RUBY.chomp)
      module TrackingWrapper
        extend ActiveSupport::Concern
        included { include DefinitionTracking if true }
      end

      class Order
        include TrackingWrapper
    RUBY

    [ source, guarded, nested ].each do |code|
      investigation = cop_investigation(code)

      assert_equal [ :unsupported ], investigation.offenses.map(&:status)
      assert_equal [ :total, false ], Module.new.module_eval(investigation.corrected_source)
    end
  end

  test "reports a constant without lifting it across a method when their definition order is observable" do
    assert_uncorrectable_offense <<~RUBY
      class Example
        def self.method_added(name)
          track(name, ready: const_defined?(:LIMIT, false))
        end

        def threshold
        end

        LIMIT = 4
      end
    RUBY
  end

  test "allows class methods blocks after concern macros and before standalone methods" do
    assert_no_offense <<~RUBY
      module Printable
        extend ActiveSupport::Concern

        included do
          has_many :receipts
        end

        class_methods do
          def print_all = all.each(&:print)
        end

        def self.formats = %i[ text ]

        def print = number.to_s
      end
    RUBY
  end

  test "reports concern macros placed below class methods blocks" do
    assert_offense <<~RUBY, count: 1
      module Printable
        extend ActiveSupport::Concern

        class_methods do
          def print_all = all.each(&:print)
        end

        included do
          has_many :receipts
        end
      end
    RUBY
  end

  test "keeps a macro after the class methods block that creates the constant it reads" do
    assert_no_offense <<~RUBY
      module Catalog
        extend ActiveSupport::Concern

        class_methods do
          def entries = []
        end

        register(ClassMethods)
      end
    RUBY
  end

  test "keeps reflective reads after the class methods block that creates their constant" do
    source = <<~RUBY
      module Catalog
        extend ActiveSupport::Concern

        class_methods do
          def entries = []
        end

        register(const_get(:ClassMethods, false))
      end
    RUBY

    assert_no_offense source
    assert_no_offense \
      source.sub("const_get(:ClassMethods, false)", 'method(:const_get).call("ClassMethods::Entry", false)')
    assert_no_offense source.sub("register(const_get(:ClassMethods, false))", "const_defined?(:ClassMethods, false)")
    assert_offense "module Other; end\n#{source.sub("const_get", "Other.const_get")}", count: 1
    assert_offense source.sub(":ClassMethods", '"::ClassMethods"'), count: 1
  end

  test "keeps a dynamic constant lookup after a class methods definition it may read" do
    source = <<~RUBY
      module Catalog
        extend ActiveSupport::Concern

        class_methods do
          def entries = []
        end

        register(const_get(selected_name, false))
      end
    RUBY

    assert_no_offense source
    assert_offense "module Registry; end\n#{source.sub("const_get", "Registry.const_get")}", count: 1
  end

  test "keeps constant lookups on a named lexical owner after its class methods block" do
    source = <<~RUBY
      module Store
        module Catalog
          extend ActiveSupport::Concern

          class_methods do
            def entries = []
          end

          register(Store::Catalog.const_get(:ClassMethods, false))
        end
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub("Store::Catalog.const_get", "Catalog.const_get")
    assert_no_offense source.sub("Store::Catalog.const_get", "selected_catalog.const_get")
    separate_catalog = source.sub("Store::Catalog.const_get", "Other::Catalog.const_get")

    assert_offense "module Other; module Catalog; end; end\n#{separate_catalog}", count: 1
  end

  test "keeps qualified and rooted constant lookups after the concern member they read" do
    source = <<~RUBY
      module Store
        module Catalog
          extend ActiveSupport::Concern

          class_methods do
            def entries = []
          end

          register(Object.const_get("Store::Catalog::ClassMethods"))
        end
      end
    RUBY

    lookup = 'Object.const_get("Store::Catalog::ClassMethods")'

    assert_no_offense source
    assert_no_offense source.sub(lookup, 'Store.const_get("Catalog::ClassMethods", false)')
    assert_no_offense source.sub(lookup, 'const_get("::Store::Catalog::ClassMethods", false)')
    assert_no_offense source.sub(lookup, 'registry.const_defined?("Catalog::ClassMethods", false)')
    assert_offense source.sub("Store::Catalog::ClassMethods", "Registry::Catalog::ClassMethods"), count: 1
  end

  test "retains ordering suggestions when a lookup reads the owner itself" do
    assert_offense <<~RUBY, count: 1
      module Catalog
        extend ActiveSupport::Concern

        class_methods do
          def entries = []
        end

        register(const_get("::Catalog"))
      end
    RUBY
  end

  test "keeps inflector lookups after the concern member they resolve" do
    source = <<~RUBY
      require "active_support/concern"
      require "active_support/core_ext/string/inflections"

      module Catalog
        extend ActiveSupport::Concern

        class_methods do
          def entries = []
        end

        puts "Catalog::ClassMethods".constantize.instance_methods(false).inspect
      end
    RUBY
    investigation = cop_investigation(source, project_sources: {})
    output, error, status = Open3.capture3(RbConfig.ruby, "-e", investigation.corrected_source)

    assert_empty investigation.offenses
    assert status.success?, error
    assert_equal "[:entries]\n", output
    assert_no_offense source.sub(".constantize", ".safe_constantize")
  end

  test "keeps dynamically resolved inflector reads after possible concern members" do
    assert_no_offense <<~RUBY
      module Catalog
        extend ActiveSupport::Concern

        class_methods do
          def entries = []
        end

        register(catalog_name.safe_constantize)
      end
    RUBY
  end

  test "retains ordering for a lookup in a top-level singleton class" do
    assert_offense <<~RUBY, count: 1
      class << self
        LIMIT = 10

        def display = LIMIT

        register(const_get(:LIMIT))
      end
    RUBY
  end

  test "leaves singleton sections before instance methods and other receivers alone" do
    assert_no_offense <<~RUBY
      class Order
        class << self
          def build = new
        end

        def status = :open

        class << builder
          def build = new
        end
      end
    RUBY
  end

  test "preserves a singleton section whose order a refinement activated in a case subject can observe" do
    assert_uncorrectable_offense <<~RUBY
      module Visibility
        refine Module do
          def private
            track(Order.instance_methods(false))
            super
          end
        end
      end

      case using Visibility
      when nil
      else
        class Order
          def earlier = :earlier

          class << self
            private

            def helper = :helper
          end

          def later = :later
        end
      end
    RUBY
  end

  test "reports a singleton section after an instance method in a module" do
    assert_offense <<~RUBY, count: 1
      module Reporting
        def summary = title

        class << self
          def label = "summary"
        end
      end
    RUBY
  end

  test "preserves singleton sections after a case selector, a pattern guard or a rescued body activates refinements" do
    surroundings = [
      [ "case nil\nwhen using(Visibility)\nelse", "end" ],
      [ "case nil\nin nil if (using(Visibility); false)\nelse", "end" ],
      [ "begin\n  using Visibility\nrescue StandardError\nelse", "end" ],
      [ "current = self\ncurrent.send(:using, Visibility)", "" ]
    ]

    surroundings.each do |opening, closing|
      assert_uncorrectable_offense <<~RUBY
        module Visibility
          refine Module do
            def private
              track(Order.instance_methods(false))
              super
            end
          end
        end

        #{opening}
          class Order
            def earlier = :earlier

            class << self
              private

              def helper = :helper
            end

            def later = :later
          end
        #{closing}
      RUBY
    end
  end

  test "preserves singleton sections when a project redefines private" do
    sources = {
      "lib/visibility.rb" => <<~RUBY
        class Module
          def private(*names)
            track(Order.instance_methods(false))
            super
          end
        end
      RUBY
    }

    assert_uncorrectable_offense <<~RUBY, project_sources: sources
      class Order
        def earlier = :earlier

        class << self
          private

          def helper = :helper
        end

        def later = :later
      end
    RUBY
  end

  test "preserves singleton sections when loop or block inputs activate a refinement" do
    inputs = [
      "while (using(Visibility); active?)",
      "for entry in (using(Visibility); entries)",
      "walk(using(Visibility)) do"
    ]

    inputs.each do |opening|
      assert_uncorrectable_offense <<~RUBY
        module Visibility
          refine Module do
            def private
              track(Order.instance_methods(false))
              super
            end
          end
        end

        #{opening}
          class Order
            def earlier = :earlier

            class << self
              private

              def helper = :helper
            end

            def later = :later
          end
        end
      RUBY
    end
  end

  test "preserves singleton sections when a prior iteration can activate a refinement" do
    assert_uncorrectable_offense <<~RUBY
      module Visibility
        refine Module do
          def private
            track(Order.instance_methods(false))
            super
          end
        end
      end

      2.times do |iteration|
        if iteration.positive?
          class Order
            def earlier = :earlier

            class << self
              private

              def helper = :helper
            end

            def later = :later
          end
        end
        using Visibility
      end
    RUBY
  end

  test "preserves sections whose visibility call can invoke an inherited or concern class method" do
    assert_uncorrectable_offense <<~RUBY, project_sources: {}
      class Base
      end

      Base.singleton_class.define_singleton_method(:private) { observe(Order.instance_methods(false)); super() }

      class Order < Base
        def earlier = true

        class << self
          private

          def latest = true
        end
      end
    RUBY

    assert_uncorrectable_offense <<~RUBY, project_sources: {}
      module Auditable
        extend ActiveSupport::Concern

        module ClassMethods
          def self.private
            observe(Auditable.instance_methods(false))
            super
          end
        end

        def earlier = true

        self.class_methods do
          private

          def latest = true
        end

        def later = true
      end
    RUBY
  end

  test "preserves a concern block when a refinement can observe its dispatch" do
    assert_uncorrectable_offense <<~RUBY, project_sources: {}
      module Visibility
        refine ActiveSupport::Concern do
          def class_methods(&block)
            observe(instance_methods(false))
            super
          end
        end
      end
      using Visibility

      module Auditable
        extend ActiveSupport::Concern

        def earlier = true

        self.class_methods do
          def latest = true
        end
      end
    RUBY
  end

  test "preserves the concern body when a singleton method defined outside it replaces class_methods" do
    assert_uncorrectable_offense <<~RUBY, project_sources: {}
      module Auditable
      end

      def Auditable.class_methods(&block)
        observe(instance_methods(false))
        super
      end

      module Auditable
        extend ActiveSupport::Concern

        def earlier = true

        class_methods do
          def latest = true
        end
      end
    RUBY
  end

  test "preserves singleton sections when a global hook is installed through an alias" do
    assert_uncorrectable_offense <<~RUBY
      class Module
        def track_definition(name)
          track(name, methods: Order.instance_methods(false))
        end
        alias singleton_method_added track_definition
      end

      class Order
        def earlier = :earlier

        class << self
          def helper = :helper
        end

        def later = :later
      end
    RUBY
  end

  test "preserves singleton sections when a separate file redefines private on the exact receiver" do
    sources = {
      "lib/order_visibility.rb" => <<~RUBY
        class << Order.singleton_class
          def private
            track(Order.instance_methods(false))
            super
          end
        end
      RUBY
    }

    assert_uncorrectable_offense <<~RUBY, project_sources: sources
      class Order
        def earlier = :earlier

        class << self
          private

          def helper = :helper
        end

        def later = :later
      end
    RUBY
  end

  test "preserves singleton sections when lexical self has a custom visibility modifier" do
    sources = {
      "lib/order_visibility.rb" => <<~RUBY
        class Order
          class << self
            def self.private
              track(Order.instance_methods(false))
            end
          end
        end
      RUBY
    }

    assert_uncorrectable_offense <<~RUBY, project_sources: sources
      class Order
        def earlier = :earlier

        class << self
          private

          def helper = :helper
        end

        def later = :later
      end
    RUBY
  end

  test "preserves a concern class methods block when constant installation observes the methods already defined" do
    assert_uncorrectable_offense <<~RUBY
      module Auditable
        extend ActiveSupport::Concern

        def self.const_set(name, value)
          track(instance_methods(false))
          super
        end
      end

      module Auditable
        extend ActiveSupport::Concern

        def earlier = true

        class_methods do
          def latest = true
        end

        def later = true
      end
    RUBY
  end

  test "preserves a concern class methods block when its module evaluator observes preceding methods" do
    assert_uncorrectable_offense <<~RUBY
      module Auditable
        extend ActiveSupport::Concern

        module ClassMethods
          def self.module_eval(&block)
            track(Auditable.instance_methods(false))
            super
          end
        end
      end

      module Auditable
        extend ActiveSupport::Concern

        def earlier = true

        class_methods do
          def latest = true
        end

        def later = true
      end
    RUBY
  end

  test "preserves a concern class methods block when Module.new observes preceding methods" do
    assert_uncorrectable_offense <<~RUBY
      class << Module
        def new(...)
          track(Auditable.instance_methods(false))
          super
        end
      end

      module Auditable
        extend ActiveSupport::Concern

        def earlier = true

        class_methods do
          def latest = true
        end

        def later = true
      end
    RUBY
  end

  test "preserves singleton sections whose visibility comes from an extension of the eigenclass" do
    assert_uncorrectable_offense <<~RUBY
      module CustomVisibility
        def private
          track(Order.instance_methods(false))
        end
      end

      class Order
        class << self
          extend CustomVisibility
        end
      end

      class Order
        def earlier = :earlier

        class << self
          private

          def helper = :helper
        end

        def later = :later
      end
    RUBY
  end

  test "preserves singleton sections when an alias outside the class observes its method additions" do
    assert_uncorrectable_offense <<~RUBY
      class Order
        def self.observe(name)
          track(name, instance_methods(false))
        end
      end

      class << Order
        alias singleton_method_added observe
      end

      class Order
        def earlier = :earlier

        class << self
          def helper = :helper
        end

        def later = :later
      end
    RUBY
  end
end

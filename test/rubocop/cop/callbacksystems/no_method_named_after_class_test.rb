require "test_helper"

class RuboCop::Cop::Callbacksystems::NoMethodNamedAfterClassTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::NoMethodNamedAfterClass

  test "reports a public instance method repeating the short class name" do
    offenses = assert_offense <<~RUBY
      class Catalog::Report
        def report(format)
          render(format)
        end
      end
    RUBY

    assert_equal "report", offenses.first.highlighted_area.source
    assert_includes offenses.first.message, "Public method `report` repeats the class name `Report`."
  end

  test "reports a public predicate matching an acronym class name in snake case" do
    offenses = assert_offense <<~RUBY
      class Catalog::URLPolicy
        def url_policy?
          enabled?
        end
      end
    RUBY

    assert_equal "url_policy?", offenses.first.highlighted_area.source
  end

  test "reports a public definition inside a class nested below an outer private modifier" do
    assert_uncorrectable_offense <<~RUBY
      class Invitation
        private
          class Recipient
            def recipient; end
          end
      end
    RUBY
  end

  test "allows private and protected instance methods" do
    assert_no_offense <<~RUBY
      class AuditEntry
        private
          def audit_entry; end
      end

      class Report
        protected
          def report?; end
      end

      class Receipt
        private def receipt; end
      end
    RUBY
  end

  test "follows the last named visibility modifier even for a wrapped definition" do
    offenses = assert_offense <<~RUBY
      class Parcel
        private def parcel; end
        public :parcel
      end

      class AuditEntry
        public def audit_entry; end
        protected :audit_entry
      end

      class Report
        def report; end
        private :report
      end
    RUBY

    assert_equal [ "parcel" ], offenses.map { it.highlighted_area.source }
  end

  test "honors visibility changes and replacement definitions in later reopenings" do
    assert_no_offense <<~RUBY
      class Stamp
        def stamp = self
      end

      class Stamp
        private :stamp
      end

      class Signature
        def signature = self
      end

      class Signature
        protected def signature = self
      end
    RUBY
  end

  test "reads visibility across required reopenings and preserves uncertainty without the require" do
    sources = { "lib/parcel_visibility.rb" => "class Parcel; protected :parcel; end" }
    source = <<~RUBY
      class Parcel
        def parcel = self
      end

      require_relative "parcel_visibility"
    RUBY

    assert_no_offense source, file: "lib/parcel.rb", project_sources: sources
    assert_no_offense source.sub('require_relative "parcel_visibility"', ""), file: "lib/parcel.rb",
      project_sources: sources
  end

  test "reads visibility modifiers sent explicitly to self" do
    offenses = assert_offense <<~RUBY
      class Parcel
        self.private
        def parcel; end
      end

      class Report
        self.protected def report; end
      end

      class AuditEntry
        def audit_entry; end
        self.private :audit_entry
      end

      class Receipt
        private
          self.public def receipt; end
      end
    RUBY

    assert_equal [ "receipt" ], offenses.map { it.highlighted_area.source }
  end

  test "allows implicitly private hooks unless promoted to public" do
    offenses = assert_offense <<~RUBY
      class Initialize
        def initialize; end
      end

      class InitializeCopy
        public def initialize_copy(source); end
      end
    RUBY

    assert_equal [ "initialize_copy" ], offenses.map { it.highlighted_area.source }
  end

  test "allows a different name and suffixes other than the predicate marker" do
    assert_no_offense <<~RUBY
      class Parcel
        def insured_parcel; end
        def parcel!; end
        def parcel=(value); end
      end
    RUBY
  end

  test "allows class methods and methods on other objects" do
    assert_no_offense <<~RUBY
      class Parcel
        def self.parcel; end

        class << self
          def parcel?; end
        end

        class << decorator
          def parcel; end
        end
      end
    RUBY
  end

  test "allows definitions outside a class" do
    assert_no_offense <<~RUBY
      def parcel; end

      module Catalog
        def catalog; end
      end
    RUBY
  end

  test "allows definitions whose receiver depends on where a block or method runs" do
    assert_no_offense <<~RUBY
      class Parcel
        configure do
          def parcel; end
        end

        def install
          def parcel?; end
        end
      end
    RUBY
  end
end

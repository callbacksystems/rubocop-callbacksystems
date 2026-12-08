require_relative "../../../test_helper"

class NoModelErrorsOutsideValidationTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::NoModelErrorsOutsideValidation

  test "reports errors collected by a form save and its unregistered helpers" do
    offenses = assert_uncorrectable_offense <<~RUBY, count: 3
      class EnrollmentForm
        include ActiveModel::Model

        def save
          errors.clear
          normalize_dates
          persist if errors.empty?
        rescue ArgumentError
          errors.add(:base, :invalid)
        end

        private
          def normalize_dates
            self.errors.add(:date, :invalid) unless date_known?
          end
      end
    RUBY

    assert_equal [ "errors.clear", "errors.add(:base, :invalid)", "self.errors.add(:date, :invalid)" ],
      offenses.map { it.location.source }
  end

  test "reports mutating methods on an Active Record model while allowing readers" do
    assert_offense <<~RUBY, count: 4
      class Enrollment < ::ActiveRecord::Base
        def synchronize_errors(form)
          errors.import(form.errors.first)
          errors&.merge!(form.errors)
          errors.copy!(form.errors)
          errors.delete(:base)
          errors.details
        end
      end
    RUBY
  end

  test "follows the model errors object through a local assignment" do
    assert_offense <<~RUBY, count: 3
      class Enrollment < ApplicationRecord
        def prepare
          validation_errors = public_send(:errors)
          validation_errors.add(:start, :invalid)
          validation_errors.public_send(:add, :start, :invalid)
          public_method(:errors).call.add(:start, :invalid)

          foreign_errors = form.errors
          foreign_errors.add(:base, :blank)
          form.public_method(:errors).call.add(:base, :blank)
          add(:unrelated)
        end
      end
    RUBY
  end

  test "allows forwarding rejected records while flagging new errors in the same rescue" do
    assert_offense <<~RUBY, count: 1
      class Enrollment
        include ActiveModel::Model

        def save
          member.save!
        rescue ::ActiveRecord::RecordInvalid => failure
          errors.merge!(failure.record.errors)
          errors.public_send(:merge!, failure.record.errors)
          failure.record.errors.full_messages.each { errors.add(:base, it) }
          failure.record.errors.each { |error| errors.add(:base, error.message) }
          errors.import(failure.record.errors.first)
          public_send(:errors).import(failure.public_send(:record).public_method(:errors).call.public_send(:first))
          failure.record.errors.public_send(:each) { |error| errors.add(:base, error.public_send(:message)) }
          errors.add(:base, :new_error)
          return false
        end
      end
    RUBY
  end

  test "only allows forwarding from a rescue whose false value leaves the method" do
    source = <<~RUBY
      class Enrollment
        include ActiveModel::Model

        def save
          begin
            member.save!
          rescue ActiveRecord::RecordInvalid => failure
            errors.merge!(failure.record.errors)
            false
          ensure
            record_attempt
          end
        end
      end
    RUBY
    continued = source.sub("    end\n  end", "    end\n    true\n  end")

    assert_no_offense source
    assert_offense continued, count: 1
    assert_no_offense continued.sub("      false", "      return false")
    assert_offense source.sub("record_attempt", "return true"), count: 1
    assert_offense source.sub("      false", "      return false, true"), count: 1
  end

  test "preserves the rescue result through an assignment or a single return value" do
    source = <<~RUBY
      class Enrollment
        include ActiveModel::Model

        def save
          result = begin
            member.save!
          rescue ActiveRecord::RecordInvalid => failure
            errors.merge!(failure.record.errors)
            false
          end
        end
      end
    RUBY
    returned = source.sub("result = begin", "return (begin").sub("    end\n  end", "    end)\n  end")
    condition = source.sub("result = begin", "if begin").sub("    end\n  end", "    end\n      true\n    end\n  end")

    assert_no_offense source
    assert_no_offense returned
    assert_offense returned.sub("end)", "end), true"), count: 1
    assert_offense condition, count: 1
  end

  test "rejects multiple return values on competing exits from rescue or ensure" do
    source = <<~RUBY
      class Enrollment
        include ActiveModel::Model

        def save
          member.save!
        rescue ActiveRecord::RecordInvalid => failure
          errors.merge!(failure.record.errors)
          return false, :retry if retryable?

          false
        ensure
          record_attempt
        end
      end
    RUBY
    scalar = source.sub(", :retry", "")
    cleanup = scalar.sub("record_attempt", "return false, :retry if retryable?")

    assert_offense source, count: 1
    assert_no_offense scalar
    assert_offense cleanup, count: 1
    assert_no_offense cleanup.sub(", :retry", "")
  end

  test "only returns the failed save result when a rescue else does not replace it" do
    source = <<~RUBY
      class Enrollment
        include ActiveModel::Model

        def save(member)
          return true if member.save

          errors.merge!(member.errors)
          false
        rescue ArgumentError
          raise
        end
      end
    RUBY
    replaced = source.sub("    raise\n", "    raise\n  else\n    true\n")

    assert_no_offense source
    assert_offense replaced, count: 1
  end

  test "allows forwarding errors from the same record after a nonbang save returns false" do
    assert_no_offense <<~RUBY, project_sources: {}
      class Enrollment
        include ActiveModel::Model
        attr_accessor :applicant

        def save
          return true if applicant.save

          audit_failure
          errors.merge!(self.applicant.errors)
          false
        end

        def register(member)
          if member.save
            true
          else
            errors.import(member.errors.first)
            false
          end
        end

        def persist
          if !@applicant.save
            errors.merge!(@applicant.errors)
            return false
          end

          true
        end

        def guarded_save
          return true unless !applicant.save

          errors.merge!(applicant.errors)
          false
        end
      end
    RUBY
  end

  test "allows forwarding rejected errors on a local false return before a later retry" do
    source = <<~RUBY
      class Enrollment
        include ActiveModel::Model
        attr_accessor :applicant

        def save
          return true if applicant.save

          if applicant.errors.of_kind?(:name, :blank)
            errors.merge!(applicant.errors)
            return false if retry_disabled?
            return false
          end

          retry_with_defaults
        end
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_offense source.sub("return false if", "return true if"), count: 1, project_sources: {}
    assert_offense source.sub("return false if", "return if"), count: 1, project_sources: {}
  end

  test "treats declared accessors, stable ivar readers or Rails associations as the same record" do
    source = enrollment_without_reader

    %w[ @applicant @current_applicant ].each do |storage|
      assert_no_offense "#{source}class Enrollment; def applicant = #{storage}; end", project_sources: {}
    end
    association = source.sub("class Enrollment", "class Enrollment < ActiveRecord::Base")
    memoized = "#{source}class Enrollment; def applicant = @applicant ||= Applicant.new; end"

    assert_no_offense memoized, project_sources: {}
    assert_no_offense "#{source}class Enrollment; attr_reader :applicant; end", project_sources: {}
    assert_no_offense "#{association}class Enrollment; belongs_to :applicant; end", project_sources: {}
  end

  test "rejects readers that can replace the record or whose installation is unknown" do
    source = enrollment_without_reader

    [
      "def applicant = Applicant.new",
      "def applicant; end",
      "attr_reader selected_attribute",
      "def applicant(value = (@applicant = Applicant.new)) = @applicant"
    ].each do |reader|
      assert_offense "#{source}class Enrollment; #{reader}; end", count: 1, project_sources: {}
    end
  end

  test "rejects changes to the record through storage or a reopening" do
    source = enrollment_without_reader
    replaced = source.sub("errors.merge!", "@applicant = Applicant.new\n    errors.merge!")
    reopened = <<~RUBY
      class Enrollment
        attr_accessor :applicant
      end
      class Enrollment
        define_method(:applicant) { Applicant.new }
      end
    RUBY

    assert_offense "#{replaced}class Enrollment; def applicant = @applicant ||= Applicant.new; end",
      count: 1, project_sources: {}
    assert_offense "#{source}#{reopened}", count: 1, project_sources: {}
  end

  test "rejects a helper chain that resets the applicant and preserves an audit that does not" do
    source = enrollment_without_reader.sub("errors.merge!", "audit_failure\n    errors.merge!")
    readers = <<~RUBY
      class Enrollment
        def applicant = @applicant ||= Applicant.new

        def audit_failure
          record_failure
        end

        def record_failure
          @applicant = nil
        end
      end
    RUBY
    reads_errors = readers.sub("@applicant = nil", "@last_failure = applicant.errors")

    assert_offense "#{source}#{readers}", count: 1, project_sources: {}
    assert_no_offense "#{source}#{readers.sub("@applicant = nil", "@audit_recorded = true")}", project_sources: {}
    assert_no_offense "#{source}#{reads_errors}", project_sources: {}
  end

  test "uses effective instance dispatch and follows super in a helper after a failed save" do
    source = enrollment_without_reader.sub("class Enrollment", "class Enrollment < EnrollmentBase")
      .sub("errors.merge!", "reset_applicant\n    errors.merge!")
    parent = <<~RUBY
      class EnrollmentBase < ActiveRecord::Base
        def reset_applicant = @applicant = nil
      end
    RUBY
    child = <<~RUBY
      class Enrollment
        def applicant = @applicant ||= Applicant.new
        def reset_applicant = super
      end
    RUBY
    known_source = source.sub("  include ActiveModel::Model\n", "")
    harmless = child.sub("def reset_applicant = super", "def reset_applicant = @audit = true")

    assert_offense "#{parent}#{source}#{child}", count: 1, project_sources: {}
    assert_offense "#{parent}#{known_source}#{child}", count: 1, project_sources: {}
    assert_no_offense "#{parent}#{known_source}#{harmless}", project_sources: {}
  end

  test "follows the arguments inherited or supplied by super in a record storage helper" do
    parent = <<~RUBY
      class EnrollmentBase
        include ActiveModel::Model

        def audit_failure(reset:)
          @applicant = nil if reset
        end
      end
    RUBY
    child = enrollment_without_reader.sub("class Enrollment", "class Enrollment < EnrollmentBase")
      .sub("  include ActiveModel::Model", "  def applicant = @applicant ||= Applicant.new")
      .sub("  def save", "  OVERRIDE\n\n  def save")
      .sub("errors.merge!", "audit_failure(reset: false)\n    errors.merge!")
    source = "#{parent}#{child}"

    [ "def audit_failure(...) = super", "def audit_failure(reset:) = super(reset: reset)",
      "def audit_failure(**options) = super(**options)",
      "def audit_failure(reset:) = (-> { super }).call" ].each do |definition|
      overridden = source.sub("OVERRIDE", definition)

      assert_no_offense overridden, project_sources: {}
      assert_offense overridden.sub("audit_failure(reset: false)", "audit_failure(reset: true)"), count: 1,
        project_sources: {}
    end

    reassigned = "def audit_failure(reset:); reset = true; super; end"

    assert_offense source.sub("OVERRIDE", reassigned), count: 1, project_sources: {}
  end

  test "resolves super in the persistence method when its arguments are known without a caller" do
    parent = <<~RUBY
      class EnrollmentBase
        include ActiveModel::Model

        def save(reset: false)
          @applicant = nil if reset
        end
      end
    RUBY
    child = enrollment_without_reader.sub("class Enrollment", "class Enrollment < EnrollmentBase")
      .sub("  include ActiveModel::Model", "  def applicant = @applicant ||= Applicant.new")
      .sub("errors.merge!", "super\n    errors.merge!")
    source = "#{parent}#{child}"

    assert_no_offense source, project_sources: {}
    assert_no_offense source.sub("    super\n", "    super(reset: false)\n"), project_sources: {}
    assert_offense source.sub("    super\n", "    super(reset: true)\n"), count: 1, project_sources: {}
  end

  test "only traces a literal or passed super block when the overridden helper yields" do
    source = enrollment_without_reader.sub("class Enrollment", "class Enrollment < ReportingForm")
      .sub("  include ActiveModel::Model", "  def applicant = @applicant ||= Applicant.new")
      .sub("errors.merge!", "audit_failure\n    errors.merge!")
    helper = <<~RUBY
      class ReportingForm
        include ActiveModel::Model

        def audit_failure
          yield
        end
      end
    RUBY
    source = "#{helper}#{source}class Enrollment; def audit_failure; super { @applicant = nil }; end; end"

    assert_offense source, count: 1, project_sources: {}
    assert_offense source.sub("super { @applicant = nil }", "super(&-> { @applicant = nil })"),
      count: 1, project_sources: {}
    assert_offense source.sub("super { @applicant = nil }", "clear = -> { @applicant = nil }; super(&clear)"),
      count: 1, project_sources: {}
    assert_no_offense source.sub("yield", "@audit_recorded = true"), project_sources: {}
    guarded = source.sub("def audit_failure\n    yield", "def audit_failure(skip: true)\n    yield unless skip")

    assert_no_offense guarded, project_sources: {}
  end

  test "distinguishes known, absent and unresolved blocks at a guarded yield" do
    source = enrollment_without_reader.sub("errors.merge!", "audit_failure { @applicant = nil }\n    errors.merge!")
    helper = <<~RUBY
      class Enrollment
        def applicant = @applicant ||= Applicant.new
        def audit_failure
          yield if block_given?
        end
      end
    RUBY
    source = "#{source}#{helper}"

    assert_offense source, count: 1, project_sources: {}
    assert_no_offense source.sub("audit_failure { @applicant = nil }", "audit_failure(&nil)"), project_sources: {}
    assert_no_offense source.sub("audit_failure { @applicant = nil }", "audit_failure(&external)"), project_sources: {}
  end

  test "follows a known block through a helper parameter or forwarding without eagerly entering it" do
    source = enrollment_without_reader.sub("errors.merge!", "audit_failure { @applicant = nil }\n    errors.merge!")
    helper = <<~RUBY
      class Enrollment
        def applicant = @applicant ||= Applicant.new
        def audit_failure(&handler) = record_failure(&handler)
        def record_failure(&handler) = handler.call
      end
    RUBY
    source = "#{source}#{helper}"

    assert_offense source, count: 1, project_sources: {}
    assert_offense source.gsub("record_failure", "call"), count: 1, project_sources: {}
    assert_no_offense source.sub("handler.call", "@audit_recorded = true"), project_sources: {}
    assert_no_offense source.sub("handler.call", "yield unless block_given?"), project_sources: {}
  end

  test "uses the values from the yielding helper to trace writes in a passed block" do
    block = "audit_failure(reset: false) { |reset| @applicant = nil if reset }"
    source = enrollment_without_reader.sub("errors.merge!", "#{block}\n    errors.merge!")
    helper = <<~RUBY
      class Enrollment
        def applicant = @applicant ||= Applicant.new
        def audit_failure(reset:) = yield reset
      end
    RUBY
    source = "#{source}#{helper}"

    assert_no_offense source, project_sources: {}
    assert_offense source.sub("reset: false", "reset: true"), count: 1, project_sources: {}
  end

  test "traces a bound method only when the helper invokes it on the form" do
    source = bound_method_block_source

    assert_offense source, count: 1, project_sources: {}
    assert_offense source.sub("audit_failure(&method(:reset_applicant))",
      "reset = method(:reset_applicant)\n    audit_failure(&reset)"), count: 1, project_sources: {}
    assert_no_offense source.sub("handler.call(true)", "handler.call(false)"), project_sources: {}
    assert_no_offense source.sub("handler.call(true)", "@audit_recorded = true"), project_sources: {}
  end

  test "uses the bound method lookup's receiver and visibility when converting a block" do
    source = bound_method_block_source

    assert_no_offense source.sub("&method(:reset_applicant)", "&other.method(:reset_applicant)"), project_sources: {}
    assert_no_offense source.sub("&method(:reset_applicant)", "&public_method(:reset_applicant)"), project_sources: {}
    public_method = source.sub("private def reset_applicant", "def reset_applicant")
      .sub("&method(:reset_applicant)", "&public_method(:reset_applicant)")

    assert_offense public_method, count: 1, project_sources: {}
    assert_no_offense source.sub("def audit_failure", "def method(_selector) = ->(_value) {}\n  def audit_failure"),
      project_sources: {}
  end

  test "defers an attached block until the converted method invokes it" do
    source = nested_method_block_source
    consuming = source.sub("@audit_recorded = true", "yield if block_given?")
    ordinary = source.sub("handler.call { @applicant = nil }", "run { @applicant = nil }")
      .sub("def audit_only", "def run = yield\n  def audit_only")

    assert_no_offense source, project_sources: {}
    assert_offense consuming, count: 1, project_sources: {}
    assert_no_offense consuming.sub("handler.call { @applicant = nil }", "handler.call"), project_sources: {}
    assert_offense ordinary, count: 1, project_sources: {}
  end

  test "follows an explicit block pass when the converted method invokes it" do
    source = nested_method_block_source.sub \
      "handler.call { @applicant = nil }", "handler.call(&method(:clear_applicant))"

    assert_no_offense source, project_sources: {}
    assert_offense source.sub("@audit_recorded = true", "yield if block_given?"), count: 1, project_sources: {}
  end

  test "uses the attached block's lexical bindings when invoking a converted symbol" do
    call = "audit_failure(reset: false, &:audit_only)"
    source = nested_method_block_source.sub("audit_failure(&method(:audit_only))", call)
      .sub("def audit_failure(&handler)", "def audit_failure(reset:, &handler)")
      .sub("handler.call { @applicant = nil }", "handler.call(self) { @applicant = nil if reset }")
      .sub("@audit_recorded = true", "yield if block_given?")

    assert_no_offense source, project_sources: {}
    assert_offense source.sub("reset: false", "reset: true"), count: 1, project_sources: {}
  end

  test "traces a symbol block when the yielded receiver is the form and the method is public" do
    source = symbol_method_block_source

    assert_offense source, count: 1, project_sources: {}
    assert_no_offense source.sub("yield record, true", "yield record, false"), project_sources: {}
    assert_no_offense source.sub("yield record, true", "yield Applicant.new, true"), project_sources: {}
    assert_no_offense source.sub("yield record, true", "@audit_recorded = true"), project_sources: {}
    assert_no_offense source.sub("def reset_applicant", "private def reset_applicant"), project_sources: {}
  end

  test "leaves a rescued symbol block without a yielded receiver alone" do
    source = symbol_method_block_source.sub \
      "yield record, true if block_given?", "yield\n  rescue ArgumentError\n    @audit_recorded = true"

    assert_no_offense source, project_sources: {}
  end

  test "resolves arguments and follows reachable local callable bodies after a failed save" do
    source = enrollment_without_reader.sub("def save\n", "def save\n    reset = -> { @applicant = nil }\n")
      .sub("errors.merge!", "reset_applicant(enabled: false)\n    errors.merge!")
    readers = <<~RUBY
      class Enrollment
        def applicant = @applicant ||= Applicant.new

        def reset_applicant(enabled:)
          return unless enabled

          @applicant = nil
        end
      end
    RUBY
    local_call = source.sub("reset_applicant(enabled: false)", "reset.call")

    assert_no_offense "#{source}#{readers}", project_sources: {}
    assert_offense "#{source.sub("enabled: false", "enabled: true")}#{readers}", count: 1, project_sources: {}
    assert_offense "#{local_call}#{readers}", count: 1, project_sources: {}
  end

  test "sees reflective writes and unresolved self dispatch without rejecting an unrelated receiver" do
    source = enrollment_without_reader.sub("errors.merge!", "AUDIT_CALL\n    errors.merge!")
    source = "#{source}class Enrollment; def applicant = @applicant ||= Applicant.new; end"

    assert_offense source.sub("AUDIT_CALL", "instance_variable_set(:@applicant, nil)"), count: 1, project_sources: {}
    assert_offense source.sub("AUDIT_CALL", "remove_instance_variable(selected_storage)"), count: 1, project_sources: {}
    assert_offense source.sub("AUDIT_CALL", "public_send(audit_method)"), count: 1, project_sources: {}
    assert_no_offense source.sub("AUDIT_CALL", "instance_variable_set(:@audit_recorded, true)"), project_sources: {}
    assert_no_offense source.sub("AUDIT_CALL", "tracker.instance_eval { @applicant = nil }"), project_sources: {}
  end

  test "does not assume the storage is unchanged through opaque evaluation or recursion" do
    source = enrollment_without_reader.sub("errors.merge!", "AUDIT_CALL\n    errors.merge!")
    helper = <<~RUBY
      class Enrollment
        def applicant = @applicant ||= Applicant.new

        def reset_applicant(reset: false)
          return @applicant = nil if reset

          reset_applicant(reset: true)
        end
      end
    RUBY
    source = "#{source}#{helper}"

    assert_offense source.sub("AUDIT_CALL", "eval(audit_code)"), count: 1, project_sources: {}
    assert_offense source.sub("AUDIT_CALL", "reset_applicant"), count: 1, project_sources: {}
  end

  test "follows finite recursion when the arguments select a different path" do
    source = recursive_audit_source

    assert_no_offense source, project_sources: {}
    assert_no_offense source.sub("    audit_failure\n", "    audit_failure(revisit: false)\n"), project_sources: {}
    assert_offense source.sub("    audit_failure\n", "    audit_failure(reset: true)\n"), count: 1, project_sources: {}
    assert_offense source.sub("revisit: false, reset: reset", "revisit: false, reset: true"), count: 1,
      project_sources: {}
  end

  test "bounds effective recursion cycles and calls with opaque arguments" do
    source = recursive_audit_source

    assert_offense source.sub("revisit: false, reset: reset", "revisit: true, reset: reset"), count: 1,
      project_sources: {}
    assert_offense source.sub("revisit: false, reset: reset", "revisit: remaining?, reset: reset"), count: 1,
      project_sources: {}
    assert_offense source.sub("    audit_failure\n", "    audit_failure(revisit: remaining?)\n"), count: 1,
      project_sources: {}
  end

  test "does not enter a recursive call whose invalid arguments are rescued" do
    source = recursive_audit_source.sub \
      "audit_failure(revisit: false, reset: reset) if revisit",
      "audit_failure(false) if revisit\n  rescue ArgumentError\n    @audit_recorded = true"

    assert_no_offense source, project_sources: {}
  end

  test "keeps a record captured in a local variable even when a helper resets the original accessor" do
    failed_save = "record = applicant\n    return true if record.save"
    source = enrollment_without_reader.sub("return true if applicant.save", failed_save)
      .sub("errors.merge!(applicant.errors)", "reset_applicant\n    errors.merge!(record.errors)")

    assert_no_offense "#{source}#{memoized_reader_with_reset}", project_sources: {}
  end

  test "compares the storage at each actual read when only the save or error copy uses a local record" do
    captured = "record = applicant\n    return true if applicant.save"
    source = enrollment_without_reader.sub("return true if applicant.save", captured)
      .sub("errors.merge!(applicant.errors)", "reset_applicant\n    errors.merge!(record.errors)")
    source = "#{source}#{memoized_reader_with_reset}"
    reset_before_save = "record = applicant\n    reset_applicant\n    return true if applicant.save"

    assert_no_offense source, project_sources: {}
    assert_offense source.sub(captured, reset_before_save), count: 1, project_sources: {}
    assert_offense source.sub("if applicant.save", "if record.save")
      .sub("merge!(record.errors)", "merge!(applicant.errors)"), count: 1, project_sources: {}
  end

  test "does not confuse a failed local record with a shadowing block parameter" do
    assert_offense <<~RUBY, count: 1, project_sources: {}
      class Enrollment
        include ActiveModel::Model

        def save(member, alternatives)
          return true if member.save

          alternatives.each { |member| errors.merge!(member.errors) }
          false
        end
      end
    RUBY
  end

  test "rejects an accessor whose method can be replaced by a guarded definition" do
    reopened = <<~RUBY
      class Enrollment
        attr_reader :applicant

        if fresh_reader?
          def applicant = Applicant.new
        end
      end
    RUBY
    source = "#{enrollment_without_reader}#{reopened}"

    assert_offense source, count: 1, project_sources: {}
    assert_no_offense source.sub("fresh_reader?", "false"), project_sources: {}
  end

  test "does not allow forwarding when ensure replaces the method's false result" do
    source = <<~RUBY
      class Enrollment
        include ActiveModel::Model
        attr_accessor :applicant

        def save
          return true if applicant.save

          errors.merge!(applicant.errors)
          return false
        ensure
          record_attempt
        end
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_no_offense source.sub("return false", "false"), project_sources: {}
    assert_offense source.sub("record_attempt", "return true"), count: 1, project_sources: {}
    assert_offense source.sub("    errors.merge!(applicant.errors)\n    return false", "    prepare")
      .sub("record_attempt", "errors.merge!(applicant.errors)\n    return false"), count: 1, project_sources: {}
  end

  test "allows forwarding when the failed save and false return both occur inside ensure" do
    source = <<~RUBY
      class Enrollment
        include ActiveModel::Model
        attr_reader :applicant

        def save
          record_attempt
        ensure
          unless applicant.save
            errors.merge!(applicant.errors)
            return false
          end
        end
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_offense source.sub("return false", "false"), count: 1, project_sources: {}
  end

  test "does not allow forwarding on a successful save or from an unrelated or replaced record" do
    assert_offense <<~RUBY, count: 15, project_sources: {}
      class Enrollment
        include ActiveModel::Model
        attr_accessor :applicant

        def save
          return true if applicant.save

          errors.add(:base, :custom)
          errors.merge!(other.errors)
          errors.merge!(errors)
          false
        end

        def replace(member)
          return true if member.save
          member = replacement if swap?
          errors.merge!(member.errors)
          false
        end

        def replace_after_save
          saved = applicant.save
          self.applicant = replacement
          return true if saved
          errors.merge!(applicant.errors)
          false
        end

        def register
          if applicant.save
            errors.merge!(applicant.errors)
            false
          end
        end

        def persist(member)
          return true if member.save
          errors.merge!(member.errors)
          true
        end

        def audit
          unless applicant.save
            audit_failure
          end

          errors.merge!(applicant.errors)
          false
        end

        def inspect_record
          return true if applicant.valid?

          errors.merge!(applicant.errors)
          false
        end

        def guarded_by_an_unrelated_value(enabled)
          return true if enabled

          errors.merge!(applicant.errors)
          false
        end

        def success_despite_errors
          if applicant.save
            true
          else
            errors.merge!(applicant.errors)
            false
          end
          true
        end

        def write_errors_inside_an_iterator
          applicants.each do |member|
            if member.save
              true
            else
              errors.merge!(member.errors)
              false
            end
          end
        end

        def local_return
          transaction = -> do
            return true if applicant.save

            errors.merge!(applicant.errors)
            return false
          end
          transaction.call
          true
        end

        def replace_new_applicant
          return true if build_applicant(:new).save

          errors.merge!(build_applicant(:new).errors)
          false
        end

        def copy_from_an_instance_variable
          return true if applicant.save

          errors.merge!(@other.errors)
          false
        end
      end
    RUBY
  end

  test "does not attribute a handled error to a shadowed exception or a successful operation" do
    assert_offense <<~RUBY, count: 3
      class Enrollment
        include ActiveModel::Model

        def save
          member.save!
        rescue ActiveRecord::RecordInvalid => failure
          forms.each { |failure| errors.merge!(failure.record.errors) }
          false
        end

        def update
          member.update!
        rescue ActiveRecord::RecordInvalid => failure
          errors.merge!(failure.record.errors)
          true
        end

        def clear
          member.destroy!
        rescue
          errors.clear
          false
        end
      end
    RUBY
  end

  test "only accepts errors originating with the actual rejected record" do
    assert_offense <<~RUBY, count: 8
      class Enrollment
        include ActiveModel::Model

        def save(note)
          member.save!
        rescue ActiveRecord::RecordInvalid => failure
          errors.clear
          errors.add(:base, note)
          errors.add(:base, message)
          errors.merge!(errors)
          errors.merge!(record.errors)
          failure = fallback
          errors.merge!(failure.record.errors)
          false
        end

        def replace(failure)
          member.save!
        rescue ActiveRecord::RecordInvalid
          errors.merge!(failure.record.errors)
          false
        end

        def update
          member.save!
        rescue ActiveRecord::RecordInvalid => failure
          errors.merge!(failure.record.errors)
          return
        end
      end
    RUBY
  end

  test "allows validation hooks helpers and valid overrides" do
    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        validate :check_start, on: :create
        before_validation :normalize

        def valid?(context = nil)
          super
          copy_errors
          errors.empty?
        end

        private
          def check_start
            self.check_dates
          end

          def check_dates
            errors.add(:start, :invalid) unless starts_on
          end

          def normalize
            errors.merge!(dates.errors)
          end

          def copy_errors
            errors.import(parent.errors.first)
          end
      end
    RUBY
  end

  test "accepts reflective registrations and options while flagging a skipped validation" do
    offenses = assert_offense <<~RUBY, count: 1
      class Enrollment
        include ActiveModel::Model

        public_send(:validate, :check_start)
        method(:set_callback).call(:validate, :before, :check_end)
        public_send(:skip_callback, :validate, :before, :check_end)
        public_send(:with_options, if: :active?) do |model|
          model.public_send(:validate, :check_date)
        end

        def check_start = errors.add(:start, :missing)
        def check_end = errors.add(:end, :missing)
        def check_date = errors.add(:date, :missing)
      end
    RUBY

    assert_equal "errors.add(:end, :missing)", offenses.first.location.source
  end

  test "allows errors added by predicates listed in a local array" do
    assert_no_offense <<~RUBY
      class Enrollment
        include ActiveModel::Model

        checks = [ :check_postal_code ]
        validate :check_format, if: checks

        def check_postal_code
          errors.add(:postal_code, :blank)
          false
        end

        def check_format; end
      end
    RUBY
  end

  test "reports errors in a validator with an empty context array supplied by a local variable" do
    assert_offense <<~RUBY, count: 1
      class Enrollment
        include ActiveModel::Model

        contexts = []
        validate :check_name, on: contexts

        def check_name
          errors.add(:name, :blank)
        end
      end
    RUBY
  end

  test "reports a validator called again as a save helper but allows saving through valid" do
    assert_offense <<~RUBY, count: 1
      class Enrollment < ApplicationRecord
        validate :check_balance

        def save
          return false unless valid?

          prepare
          persist
        end

        private
          def prepare
            check_balance
          end

          def check_balance
            errors.add(:balance, :invalid)
          end
      end
    RUBY

    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        def save
          valid? && persist
        end

        def valid?
          check_balance
          errors.empty?
        end

        private
          def check_balance
            errors.add(:balance, :invalid)
          end
      end
    RUBY
  end

  test "reports a late hook and a method named validate that Rails never calls" do
    assert_offense <<~RUBY, count: 3
      class Enrollment
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks

        after_validation do |enrollment|
          enrollment.errors.add(:name, :invalid)
        end

        before_save -> { errors.add(:name, :blank) }

        def validate
          errors.add(:name, :taken)
        end
      end
    RUBY
  end

  test "reports helpers reached both during and after validation" do
    offenses = assert_offense <<~RUBY, count: 3
      class Enrollment
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks

        validate :check_dates, :check_country, :check_region, on: :create
        after_validation :check_dates, on: :update
        set_callback :validation, :after, :check_country
        set_callback :validation, :around do |record, proceed|
          proceed.call
          record.check_region
        end

        def check_dates
          check_start
        end

        def check_start
          errors.add(:start, :invalid)
        end

        def check_country
          errors.add(:country, :invalid)
        end

        def check_region
          errors.add(:region, :invalid)
        end
      end
    RUBY

    assert offenses.all? { it.message.include?("after the validation checks return") }
  end

  test "allows a validator after Rails removes the late callback from the chain" do
    assert_no_offense <<~RUBY
      class Enrollment
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks

        validate :check_dates, :check_country
        after_validation :check_dates, :check_country
        skip_callback :validation, :after, :check_dates
        reset_callbacks :validation

        def check_dates
          errors.add(:start, :invalid)
        end

        def check_country
          errors.add(:country, :invalid)
        end
      end
    RUBY
  end

  test "allows a validator when the late filter is disabled but still checks its preceding guards" do
    offenses = assert_offense <<~RUBY, count: 1
      class Enrollment
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks

        validate :check_name, :check_country, :check_region
        after_validation :check_country, if: [ :check_name, -> { false }, :check_region ]

        def check_name
          errors.add(:name, :invalid)
        end

        def check_country
          errors.add(:country, :invalid)
        end

        def check_region
          errors.add(:region, :invalid)
        end
      end
    RUBY

    assert_equal "errors.add(:name, :invalid)", offenses.first.highlighted_area.source
  end

  test "skips validation hooks and guards when their context is empty" do
    assert_no_offense <<~RUBY
      class Enrollment
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks

        validate :check_name, :check_address
        with_options on: [] do |validation|
          validation.after_validation :check_address, if: :check_name
        end
        after_validation :check_name, on: nil

        def check_name = errors.add(:name, :invalid)
        def check_address = errors.add(:address, :invalid)
      end
    RUBY
  end

  test "allows errors that Active Record sees after the validation callback chain" do
    assert_no_offense <<~RUBY
      class Enrollment < ActiveRecord::Base
        validate :check_name, on: :create
        after_validation :check_name, on: :update
        set_callback :validation, :after, :import_errors

        def check_name = errors.add(:name, :invalid)

        def import_errors
          errors.import(report.error)
          errors.merge!(report.errors)
        end
      end
    RUBY
  end

  test "reports when an Active Record late hook removes an error or is also called directly by save" do
    offenses = assert_offense <<~RUBY, count: 2
      class Enrollment < ActiveRecord::Base
        after_validation :check_address, :remove_error

        def save(**options)
          check_address
          super
        end

        def check_address = errors.add(:address, :invalid)
        def remove_error = errors.clear
      end
    RUBY

    assert_includes offenses.first.message, "on a save path outside `valid?`"
    assert_includes offenses.last.message, "after the validation checks return"
  end

  test "reports a validator also reached by active callbacks in the save chain" do
    offenses = assert_offense <<~RUBY, count: 3
      class Enrollment < ActiveRecord::Base
        validate :check_name, :check_address, :check_status, on: :create
        before_save :check_name
        set_callback :update, :after, :check_address
        around_create do |enrollment, persist|
          persist.call
          enrollment.check_status
        end

        def check_name = errors.add(:name, :invalid)
        def check_address = errors.add(:address, :invalid)
        def check_status = errors.add(:status, :invalid)
      end
    RUBY

    assert offenses.all? { it.message.include?("on a save path outside `valid?`") }
  end

  test "allows validators when the save callbacks that called them have been skipped or replaced" do
    assert_no_offense <<~RUBY
      class Enrollment < ActiveRecord::Base
        validate :check_address, :check_name, :check_status
        before_save :check_address
        skip_callback :save, :before, :check_address
        after_update :check_name
        set_callback :update, :after, :check_name, if: -> { false }
        after_create :check_status
        reset_callbacks :create

        def check_address = errors.add(:address, :invalid)
        def check_name = errors.add(:name, :invalid)
        def check_status = errors.add(:status, :invalid)
      end
    RUBY
  end

  test "keeps errors inside valid? when a callback uses it as a condition" do
    assert_no_offense <<~RUBY
      class Enrollment < ActiveRecord::Base
        before_save :refresh_cache, if: :valid?

        def valid?(context = nil)
          super
          errors.add(:address, :invalid) if context == :audit
          errors.empty?
        end

        def refresh_cache = nil
      end
    RUBY
  end

  test "reports validators reached by commit callbacks on a save but leaves destroy-only hooks alone" do
    offenses = assert_offense <<~RUBY, count: 4
      class Enrollment < ActiveRecord::Base
        validate :check_name, :check_address, :check_status, :check_code, :check_note, :check_region, :check_owner
        after_commit :check_name
        after_save_commit :check_address
        before_commit :check_status, on: %i[ update destroy ]
        set_callback :commit, :after, :check_code
        after_destroy_commit :check_note
        after_commit :check_region, on: :destroy
        after_commit :check_owner, on: []

        def check_name = errors.add(:name, :invalid)
        def check_address = errors.add(:address, :invalid)
        def check_status = errors.add(:status, :invalid)
        def check_code = errors.add(:code, :invalid)
        def check_note = errors.add(:note, :invalid)
        def check_region = errors.add(:region, :invalid)
        def check_owner = errors.add(:owner, :invalid)
      end
    RUBY

    assert offenses.all? { it.message.include?("on a save path outside `valid?`") }
  end

  test "keeps a possible validation guard when a dynamic option can replace it" do
    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        validate :check_name, if: :check_country, on: :update, **validation_options

        def check_name
          errors.add(:name, :invalid)
        end

        def check_country
          errors.add(:country, :invalid)
        end
      end
    RUBY
  end

  test "allows errors in known validation blocks and calls on their yielded instance" do
    assert_no_offense <<~RUBY
      class Enrollment
        include ::ActiveModel::API

        validate do |enrollment|
          enrollment.check_dates
          errors.add(:base, :invalid) if archived?
        end

        validate ->(enrollment) { enrollment.check_name }
        validate(&:check_status)

        def check_dates
          errors.add(:start, :invalid) unless starts_on
        end

        def check_name
          errors.add(:name, :blank) if name.blank?
        end

        def check_status
          errors.add(:status, :invalid) if suspended?
        end
      end
    RUBY
  end

  test "follows a registered validator from another file into the model without hiding unrelated errors" do
    validators = { "app/validators/zip_validator.rb" => <<~RUBY }
      class ZipValidator < ActiveModel::Validator
        def validate(record)
          record.check_zip
        end
      end
    RUBY

    offenses = assert_offense <<~RUBY, count: 1, project_sources: validators, file: "app/models/order_form.rb"
      class OrderForm
        include ActiveModel::Model
        validates_with ZipValidator

        def check_zip
          errors.add(:zip, :blank)
        end

        def process
          errors.add(:base, :invalid)
        end
      end
    RUBY

    assert_equal "errors.add(:base, :invalid)", offenses.first.highlighted_area.source
  end

  test "keeps the validator selected by a superclass registration despite a subclass namesake" do
    offenses = assert_offense <<~RUBY, count: 1, project_sources: {}
      class UrlValidator < ActiveModel::EachValidator
        def validate_each(record, _attribute, _value)
          record.check_url
        end
      end

      class BaseForm
        include ActiveModel::Model
        validates :a, url: true
      end

      class ChildForm < BaseForm
        class UrlValidator < ActiveModel::EachValidator
          def validate_each(record, _attribute, _value)
            record.check_unused
          end
        end

        def check_url
          errors.add(:a, :invalid)
        end

        def check_unused
          errors.add(:base, :invalid)
        end
      end
    RUBY

    assert_equal "errors.add(:base, :invalid)", offenses.first.highlighted_area.source
  end

  test "resolves a named validator from an included module before the top-level constant" do
    offenses = assert_offense <<~RUBY, count: 1, project_sources: {}
      class UrlValidator < ActiveModel::EachValidator
        def validate_each(record, _attribute, _value)
          record.check_unused
        end
      end

      module UrlValidation
        class UrlValidator < ActiveModel::EachValidator
          def validate_each(record, _attribute, _value)
            record.check_url
          end
        end
      end

      class Form
        include ActiveModel::Model
        include UrlValidation
        validates :a, url: true

        def check_url
          errors.add(:a, :invalid)
        end

        def check_unused
          errors.add(:base, :invalid)
        end
      end
    RUBY

    assert_equal "errors.add(:base, :invalid)", offenses.first.highlighted_area.source
  end

  test "uses earlier but not later class reopenings to resolve the named validator" do
    offenses = assert_offense <<~RUBY, count: 1, project_sources: {}
      class ZipValidator < ActiveModel::EachValidator
        def validate_each(*) = nil
      end

      module OriginalValidation
        class ZipValidator < ActiveModel::EachValidator
          def validate_each(record, *) = record.check_zip
        end
      end

      module LaterValidation
        class ZipValidator < ActiveModel::EachValidator
          def validate_each(record, *) = record.check_other
        end
      end

      class Form
        include ActiveModel::Model
        include OriginalValidation
        attr_accessor :zip

        def check_zip = errors.add(:zip, :invalid)
        def check_other = errors.add(:base, :unrelated)
      end

      class Form
        validates :zip, zip: true
      end

      class Form
        include LaterValidation
      end
    RUBY

    assert_equal "errors.add(:base, :unrelated)", offenses.first.highlighted_area.source
  end

  test "uses a class opening loaded before registration even with an independent reopening in the index" do
    original = <<~RUBY
      module OriginalValidation
        class ZipValidator < ActiveModel::EachValidator
          def validate_each(record, *) = record.check_zip
        end
      end

      class Form
        include ActiveModel::Model
        include OriginalValidation
        attr_accessor :zip
      end
    RUBY
    sources = {
      "app/models/form_base.rb" => original,
      "lib/optional_form_patch.rb" => "class Form; def report = :available; end"
    }

    assert_no_offense <<~RUBY, file: "app/models/form.rb", project_sources: sources
      require_relative "form_base"

      class Form
        validates :zip, zip: true
        def check_zip = errors.add(:zip, :invalid)
      end
    RUBY
  end

  test "ignores a mixin that was included after the named validator was registered" do
    offenses = assert_offense <<~RUBY, count: 1
      class UrlValidator < ActiveModel::EachValidator
        def validate_each(record, _attribute, _value)
          record.check_url
        end
      end

      module UrlValidation
        class UrlValidator < ActiveModel::EachValidator
          def validate_each(record, _attribute, _value)
            record.check_unused
          end
        end
      end

      class Form
        include ActiveModel::Model
        validates :a, url: true
        include UrlValidation

        def check_url
          errors.add(:a, :invalid)
        end

        def check_unused
          errors.add(:base, :invalid)
        end
      end
    RUBY

    assert_equal "errors.add(:base, :invalid)", offenses.first.highlighted_area.source
  end

  test "looks for a validator on the registering class before its prepended modules" do
    assert_no_offense <<~RUBY
      module UrlValidation
        class UrlValidator < ActiveModel::EachValidator
          def validate_each(*) = nil
        end
      end

      class Form
        include ActiveModel::Model
        prepend UrlValidation

        class UrlValidator < ActiveModel::EachValidator
          def validate_each(record, _attribute, _value)
            record.check_url
          end
        end

        validates :a, url: true

        def check_url
          errors.add(:a, :invalid)
        end
      end
    RUBY
  end

  test "keeps the consumer that installed a concern registration when the model is inherited" do
    assert_no_offense <<~RUBY
      module ValidatesUrl
        extend ActiveSupport::Concern
        included do
          validates :a, url: true
        end
      end

      class BaseForm
        include ActiveModel::Model

        class UrlValidator < ActiveModel::EachValidator
          def validate_each(record, _attribute, _value)
            record.check_url
          end
        end

        include ValidatesUrl
      end

      class ChildForm < BaseForm
        def check_url
          errors.add(:a, :invalid)
        end
      end
    RUBY
  end

  test "resolves the validator before later mixins in the same include or concern dependency" do
    offenses = assert_offense <<~RUBY, count: 1, project_sources: {}
      class ZipValidator < ActiveModel::EachValidator
        def validate_each(record, *) = record.check_zip
      end

      module ValidateZip
        extend ActiveSupport::Concern

        included do
          validates :zip, zip: true
        end
      end

      module Wrapper
        extend ActiveSupport::Concern
        include ValidateZip

        class ZipValidator < ActiveModel::EachValidator
          def validate_each(record, *) = record.check_other
        end
      end

      module AlternateZip
        class ZipValidator < ActiveModel::EachValidator
          def validate_each(record, *) = record.check_other
        end
      end

      class Form
        include ActiveModel::Model
        include AlternateZip, Wrapper
        attr_accessor :zip

        def check_zip = errors.add(:zip, :invalid)
        def check_other = errors.add(:base, :unrelated)
      end
    RUBY

    assert_equal "errors.add(:base, :unrelated)", offenses.first.highlighted_area.source
  end

  test "uses only validator registrations in the concern hook applied by the consumer" do
    offenses = assert_offense <<~RUBY, count: 1
      class ZipValidator < ActiveModel::EachValidator
        def validate_each(record, *) = record.check_zip
      end

      module ZipValidation
        extend ActiveSupport::Concern

        prepended do
          validates :zip, zip: true
        end
      end

      class IncludedForm
        include ActiveModel::Model
        include ZipValidation
        attr_accessor :zip
        def check_zip = errors.add(:zip, :unregistered)
      end

      class PrependedForm
        include ActiveModel::Model
        prepend ZipValidation
        attr_accessor :zip
        def check_zip = errors.add(:zip, :invalid)
      end
    RUBY

    assert_equal "errors.add(:zip, :unregistered)", offenses.first.highlighted_area.source
  end

  test "follows record arguments through private validator helpers and recursive calls" do
    offenses = assert_offense <<~RUBY, count: 1, project_sources: {}
      class UrlValidator < ActiveModel::EachValidator
        def validate_each(record, _attribute, _value)
          check(record)
        end

        private
          def check(context = nil, item)
            finish(context, model: item)
          end

          def finish(context, model:, audit: nil)
            check(model) if context
            model.reject_url
            audit&.inspect
          end
      end

      class Form
        include ActiveModel::Model
        validates_with UrlValidator, attributes: [ :a ]

        def reject_url
          errors.add(:a, :invalid)
        end

        def check_unrelated
          errors.add(:base, :invalid)
        end
      end
    RUBY

    assert_equal "errors.add(:base, :invalid)", offenses.first.highlighted_area.source
  end

  test "follows a validator helper whose last positional argument is an unbraced hash" do
    assert_no_offense <<~RUBY
      class ZipValidator < ActiveModel::Validator
        def validate(record)
          check(record, audit: true)
        end

        private
          def check(record, options)
            record.check_zip if options[:audit]
          end
      end

      class Form
        include ActiveModel::Model
        validates_with ZipValidator
        def check_zip = errors.add(:zip, :invalid)
      end
    RUBY
  end

  test "follows a literal splat to a validator helper and leaves opaque argument lists unresolved" do
    source = <<~RUBY
      class ZipValidator < ActiveModel::Validator
        def validate(record) = check(*[record])

        private
          def check(item) = item&.check_zip

          def unrelated_arguments(_record) = [nil]
      end

      class Form
        include ActiveModel::Model
        validates_with ZipValidator
        def check_zip = errors.add(:zip, :invalid)
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("*[record]", "*unrelated_arguments(record)"), count: 1
  end

  test "follows implicit and explicit super from validator helpers with the same record" do
    offenses = assert_offense <<~RUBY, count: 1
      class ParentValidator < ActiveModel::EachValidator
        private
          def check(_context = nil, item:)
            item.reject_url
          end

          def check_other(item:)
            item.reject_other
          end
      end

      class MiddleValidator < ParentValidator
        private
          def check(context = nil, item:)
            super
          end
      end

      class UrlValidator < MiddleValidator
        def validate_each(record, _attribute, _value)
          check(record)
          check_other(record)
          warn("checked")
        end

        private
          def check(record)
            super(item: record)
          end

          def check_other(record)
            super(item: Object.new)
          end
      end

      class Form
        include ActiveModel::Model
        validates_with UrlValidator, attributes: [ :a ]

        def reject_url
          errors.add(:a, :invalid)
        end

        def reject_other
          errors.add(:base, :invalid)
        end
      end
    RUBY

    assert_equal "errors.add(:base, :invalid)", offenses.first.highlighted_area.source
  end

  test "follows the validator after a helper checks for an optional super implementation" do
    assert_no_offense <<~RUBY
      class ZipValidator < ActiveModel::Validator
        def validate(record)
          check(record)
        end

        def check(record)
          super if defined?(super)
          record.reject_zip
        end
      end

      class Form
        include ActiveModel::Model
        validates_with ZipValidator
        def reject_zip = errors.add(:zip, :invalid)
      end
    RUBY
  end

  test "does not attribute unrelated errors to validator bodies supplied by mixins" do
    assert_offense <<~RUBY, count: 1
      module ValidatesAddress
        def validate(record) = record.normalize_address
      end

      module ValidatesZip
        def validate_each(record, _attribute, _value) = record.normalize_address
      end

      class AddressValidator < ActiveModel::Validator
        include ValidatesAddress
      end

      class ZipValidator < ActiveModel::EachValidator
        include ValidatesZip
        def validate(record) = super
      end

      class Form
        include ActiveModel::Model
        attr_accessor :zip
        validates_with AddressValidator
        validates :zip, zip: true
        def normalize_address = zip.strip
        def review = errors.add(:base, :invalid)
      end
    RUBY
  end

  test "follows validates_each and custom validate_each methods registered through either Rails macro" do
    assert_no_offense <<~RUBY
      class UrlValidator < ActiveModel::EachValidator
        def validate_each(record, attribute, value)
          url_owner = record
          url_owner.check_url(attribute, value)
        end
      end

      class OrderForm
        include ActiveModel::Model
        validates :a, url: true
        validates_each :city do |record, attribute, value|
          record.check_city(attribute, value)
        end

        def check_url(attribute, value)
          errors.add(attribute, :invalid) unless value
        end

        def check_city(attribute, value)
          errors.add(attribute, :blank) unless value
        end
      end

      class ShippingForm
        include ActiveModel::Model
        validates_with UrlValidator, attributes: [ :a ]

        def check_url(attribute, value)
          errors.add(attribute, :invalid) unless value
        end
      end
    RUBY
  end

  test "checks a validate_each helper also invoked from save and skips disabled validators" do
    offenses = assert_offense <<~RUBY, count: 2
      class OrderForm
        include ActiveModel::Model

        class ZipValidator < ActiveModel::EachValidator
          def validate_each(record, _attribute, _value)
            record.check_zip
          end
        end

        class CityValidator < ActiveModel::EachValidator
          def validate_each(record, _attribute, _value)
            record.check_city
          end
        end

        validates :zip, zip: true
        validates :city, city: false

        def save
          check_zip
        end

        def check_zip
          errors.add(:zip, :blank)
        end

        def check_city
          errors.add(:city, :blank)
        end
      end
    RUBY

    assert_includes offenses.first.message, "also changes model errors on a save path"
    assert_includes offenses.last.message, "outside the checks that determine"
  end

  test "checks which validate_each methods are reached when a custom validator overrides validate" do
    offenses = assert_offense <<~RUBY, count: 1
      class ParentZipValidator < ActiveModel::EachValidator
        def validate(record, *) = super
      end

      class ZipValidator < ParentZipValidator
        def validate(record, *) = super
        def validate_each(record, _attribute, _value)
          record.check_zip
        end
      end

      class CityValidator < ActiveModel::EachValidator
        def validate(record)
          record.city
        end

        def validate_each(record, _attribute, _value)
          record.check_city
        end
      end

      class OrderForm
        include ActiveModel::Model
        validates :zip, zip: true
        validates :city, city: true

        def check_zip
          errors.add(:zip, :blank)
        end

        def check_city
          errors.add(:city, :blank)
        end
      end
    RUBY

    assert_equal "errors.add(:city, :blank)", offenses.first.highlighted_area.source
  end

  test "only follows validate and validate_each when the override passes along the model" do
    offenses = assert_offense <<~RUBY, count: 2
      class ParentValidator < ActiveModel::Validator
        def validate(record) = record.check_address
      end

      class AddressValidator < ParentValidator
        def validate(record) = super(record.address)
      end

      class ReboundValidator < ParentValidator
        def validate(record)
          record = record.address
          super
        end
      end

      class ZipValidator < ActiveModel::EachValidator
        def validate(record)
          validate_each(record.address, :zip, nil)
          validate_each(*[ record.address, :zip, nil ])
        end

        def validate_each(record, *) = record.check_zip
      end

      class RegionValidator < ActiveModel::EachValidator
        def validate(record) = super(record)
        def validate_each(record, *) = record.check_region
      end

      class CityValidator < ActiveModel::EachValidator
        def validate(record) = validate_each(record, :city, nil)
        def validate_each(record, *) = record.check_city
      end

      class Form
        include ActiveModel::Model
        attr_accessor :address, :zip, :region, :city
        validates_with AddressValidator, ReboundValidator
        validates :zip, zip: true
        validates :region, region: true
        validates :city, city: true

        def check_address = errors.add(:address, :invalid)
        def check_zip = errors.add(:zip, :invalid)
        def check_region = errors.add(:region, :invalid)
        def check_city = errors.add(:city, :invalid)
      end
    RUBY

    assert_equal [ "errors.add(:address, :invalid)", "errors.add(:zip, :invalid)" ],
      offenses.map { it.highlighted_area.source }
  end

  test "ordinary validators and validator-local calls do not hide unrelated model errors" do
    offenses = assert_offense <<~RUBY, count: 1
      class LocalValidator < ActiveModel::EachValidator
        def validate_each(record, _attribute, _value)
          label
          record.zip
        end

        def label = :validator
      end

      class PassiveValidator < ActiveModel::Validator
        def validate(*) = nil
      end

      class OrderForm
        include ActiveModel::Model
        validates_with PassiveValidator
        validates :zip, local: true, presence: true, allow_nil: true

        def label
          errors.add(:zip, :invalid)
        end
      end
    RUBY

    assert_equal "errors.add(:zip, :invalid)", offenses.first.highlighted_area.source
  end

  test "leaves an explicit validator without readable source unresolved" do
    assert_no_offense <<~RUBY
      class OrderForm
        include ActiveModel::Model
        validates_with ExternalValidator

        def check
          errors.add(:zip, :invalid)
        end
      end
    RUBY
  end

  test "allows manual validation callbacks and conditional callbacks" do
    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        set_callback :validate, :after, :check_dates
        set_callback :validation, :check_address
        validate :check_owner, if: [ :check_country, -> { check_terms } ]

        def check_dates
          errors.add(:date, :invalid)
        end

        def check_address
          errors.add(:address, :invalid)
        end

        def check_owner
          errors.add(:owner, :invalid)
        end

        def check_country
          errors.add(:country, :invalid)
        end

        def check_terms
          errors.add(:terms, :invalid)
        end
      end
    RUBY
  end

  test "reports errors added too late by a configured callback" do
    assert_offense <<~RUBY, count: 2
      class Enrollment
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks
        define_callbacks :save

        set_callback :validation, :after, :check_dates
        set_callback :save, :before do
          errors.add(:name, :invalid)
        end

        def check_dates
          errors.add(:start, :invalid)
        end
      end
    RUBY
  end

  test "recognizes when around validation has already computed the result" do
    offenses = assert_offense <<~RUBY, count: 3
      class Enrollment
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks

        set_callback :validation, :around, :check_dates
        set_callback :validation, :around, :check_status
        set_callback :validation, :around do |enrollment, proceed|
          enrollment.check_address
          proceed.call
          enrollment.errors.add(:late_address, :invalid)
        end
        set_callback :validate, :around, :check_during_validate

        def check_dates
          calculator = date_calculator
          calculator.call
          errors.add(:start, :invalid)
          yield
          errors.add(:late_start, :invalid)
        end

        def check_status(&proceed)
          proceed.call
          errors.add(:late_status, :invalid)
        end

        def check_address
          errors.add(:address, :invalid)
        end

        def check_during_validate
          yield
          errors.add(:inside_validate, :invalid)
        end
      end
    RUBY

    assert_equal [
      "enrollment.errors.add(:late_address, :invalid)", "errors.add(:late_start, :invalid)",
      "errors.add(:late_status, :invalid)"
    ].sort, offenses.map { it.location.source }.sort
  end

  test "does not mistake a different callable for the validation continuation" do
    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        set_callback :validation, :around, :check_dates

        def check_dates(&proceed)
          original = proceed
          proceed = -> { audit }
          proceed.call
          call
          errors.add(:start, :invalid)
          original.call
        end
      end
    RUBY
  end

  test "honors condition hashes supplied as arguments or keyword splats" do
    [ "settings", "**settings" ].each do |arguments|
      assert_offense <<~RUBY, count: 1
        class Enrollment < ApplicationRecord
          settings = { if: -> { false } }
          validate :check_dates, #{arguments}

          def check_dates
            errors.add(:base, :invalid)
          end
        end
      RUBY
    end
  end

  test "checks validation errors in filters removed through a positional splat" do
    assert_offense <<~RUBY, count: 1
      class Enrollment < ApplicationRecord
        validate :check_dates
        filters = [ :validate, :before, :check_dates ]
        skip_callback(*filters)

        def check_dates
          errors.add(:base, :invalid)
        end
      end
    RUBY
  end

  test "checks validation errors after a skip with a locally named event" do
    assert_offense <<~RUBY, count: 1
      class Enrollment < ApplicationRecord
        validate :check_dates
        event = :validate
        skip_callback event, :before, :check_dates

        def check_dates
          errors.add(:base, :invalid)
        end
      end
    RUBY
  end

  test "checks errors in validations removed through splatted dispatch and filter names" do
    [ "send(*[:skip_callback, :validate, :check_dates])", "skip_callback :validate, *:check_dates" ].each do |removal|
      assert_offense <<~RUBY, count: 1
        class Enrollment < ApplicationRecord
          validate :check_dates
          #{removal}

          def check_dates
            errors.add(:base, :invalid)
          end
        end
      RUBY
    end
  end

  test "checks errors in validation filters removed using a string event name" do
    assert_offense <<~RUBY, count: 1
      class Enrollment < ApplicationRecord
        validate :check_dates
        skip_callback "validate", :check_dates

        def check_dates
          errors.add(:base, :invalid)
        end
      end
    RUBY
  end

  test "recognizes a registration that names its own model explicitly" do
    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        Enrollment.validate :check_dates

        def check_dates
          errors.add(:base, :invalid)
        end
      end
    RUBY
  end

  test "checks errors when the registration disables an inherited validator option" do
    assert_offense <<~RUBY, count: 1
      class UrlValidator < ActiveModel::EachValidator
        def validate_each(record, _attribute, _value) = record.check_site
      end

      class Article
        include ActiveModel::Model
        attr_accessor :site

        with_options(url: true) { validates :site, url: false }

        def check_site
          errors.add(:site, :invalid)
        end
      end
    RUBY
  end

  test "recognizes a predicate expanded from an array in a validation option" do
    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        predicates = [ :check_dates ]
        validate :check_owner, if: [*predicates]

        def check_dates
          errors.add(:base, :invalid)
          true
        end

        def check_owner = nil
      end
    RUBY
  end

  test "checks errors in a validation registered with an effectively empty context array" do
    assert_offense <<~RUBY, count: 1
      class Enrollment < ApplicationRecord
        validate :check_dates, on: [*[]]

        def check_dates
          errors.add(:base, :invalid)
        end
      end
    RUBY
  end

  test "honors a disabled validation whose positional options precede an empty keyword splat" do
    assert_offense <<~RUBY, count: 1
      class Enrollment < ApplicationRecord
        validate :check_dates, { if: -> { false } }, **nil

        def check_dates
          errors.add(:base, :invalid)
        end
      end
    RUBY
  end

  test "keeps a validation also registered only for commits on destroy in the validation lifecycle" do
    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        action = :destroy
        validate :check_dates
        after_commit :check_dates, on: [action]

        def check_dates
          errors.add(:base, :invalid)
        end
      end
    RUBY
  end

  test "checks a validation method removed by a reset with a splatted event" do
    assert_offense <<~RUBY, count: 1
      class Enrollment < ApplicationRecord
        validate :check_dates
        reset_callbacks(*[:validate])

        def check_dates
          errors.add(:base, :invalid)
        end
      end
    RUBY
  end

  test "recognizes a validation registered through an alias of the yielded options proxy" do
    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        with_options on: :create do |callbacks|
          proxy = callbacks
          proxy.validate :check_dates
        end

        def check_dates
          errors.add(:base, :invalid)
        end
      end
    RUBY
  end

  test "honors false conditions inherited through a zero-arity options block" do
    assert_offense <<~RUBY, count: 1
      class Enrollment < ApplicationRecord
        with_options(if: -> { false }) { |proxy = nil| validate :check_dates }

        def check_dates
          errors.add(:base, :invalid)
        end
      end
    RUBY
  end

  test "recognizes validations registered in a Proc passed to with_options" do
    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        with_options({ on: :create }, &proc { validate :check_dates })

        def check_dates
          errors.add(:base, :invalid)
        end
      end
    RUBY
  end

  test "does not count validation filters that except_on excludes in every enabled context" do
    offenses = assert_offense <<~RUBY, count: 2
      class Booking
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks

        with_options on: [ :checkout, :review ] do
          validate :excluded, except_on: [ :checkout, :review, :import ], if: :before_exclusion
          validate :retained, except_on: :checkout
          before_validation :excluded_hook, except_on: [ :checkout, :review ]
        end

        def excluded = errors.add(:base, :excluded)
        def excluded_hook = errors.add(:base, :excluded_hook)
        def retained = errors.add(:base, :retained)
        def before_exclusion = errors.add(:base, :before_exclusion)
      end
    RUBY

    assert_equal [ "errors.add(:base, :excluded)", "errors.add(:base, :excluded_hook)" ],
      offenses.map { it.highlighted_area.source }
  end

  test "examines skip conditions according to whether Rails evaluates them before or after except_on" do
    offenses = assert_offense <<~RUBY, count: 1
      class Booking
        include ActiveModel::Model
        validate :check, on: :checkout, except_on: :checkout, unless: :unreachable
        skip_callback :validate, :check, unless: :before_exclusion

        def check = true
        def unreachable = errors.add(:base, :unreachable)
        def before_exclusion = errors.add(:base, :before_exclusion)
      end
    RUBY

    assert_equal "errors.add(:base, :unreachable)", offenses.first.highlighted_area.source
  end

  test "retains custom validators whose own options override excluded contexts" do
    assert_no_offense <<~RUBY
      class UrlValidator < ActiveModel::EachValidator
        def validate_each(record, attribute, value)
          record.errors.add(attribute, :invalid) unless value.start_with?("https://")
        end
      end

      class Booking
        include ActiveModel::Model
        validates :url, url: { except_on: :preview }, on: :checkout, except_on: :checkout
      end
    RUBY
  end

  test "ignores validator bodies if callback conditions block them" do
    offenses = assert_offense <<~RUBY, count: 2
      class BookingValidator < ActiveModel::Validator
        def validate(record) = record.check_dates
      end

      class AccessValidator < ActiveModel::EachValidator
        def validate_each(record, _attribute, _value) = record.check_access
      end

      class Booking
        include ActiveModel::Model
        validates_with BookingValidator, if: -> { false }
        validates :access_code, access: { unless: -> { true } }

        def check_dates = errors.add(:base, :underage)
        def check_access = errors.add(:base, :inaccessible)
      end
    RUBY

    assert_equal [ "errors.add(:base, :underage)", "errors.add(:base, :inaccessible)" ],
      offenses.map { it.highlighted_area.source }
  end

  test "retains a custom validator whose condition overrides a disabled default" do
    source = <<~RUBY
      class AccessValidator < ActiveModel::EachValidator
        def validate_each(record, _attribute, _value) = record.check_access
      end

      class Booking
        include ActiveModel::Model
        validates :access_code, access: { if: -> { true } }, if: -> { false }

        def check_access = errors.add(:base, :inaccessible)
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub \
      "validates :access_code, access: { if: -> { true } }",
      "def self.override = { if: -> { true } }\n  validates :access_code, access: override"
  end

  test "follows guards on individual validators even when their callbacks are blocked" do
    assert_no_offense <<~RUBY
      class Booking
        include ActiveModel::Model
        validates :email, presence: { if: :check_limit, on: :checkout, except_on: :checkout }

        def check_limit
          errors.add(:email, :invalid)
          true
        end
      end
    RUBY
  end

  test "uses each validator's context overrides independently" do
    offenses = assert_offense <<~RUBY, count: 1
      class AccessValidator < ActiveModel::EachValidator
        def validate_each(record, _attribute, _value) = record.check_access
      end

      class ExternalLinkValidator < ActiveModel::EachValidator
        def validate_each(record, _attribute, _value) = record.check_link
      end

      class Booking
        include ActiveModel::Model
        validates :value, access: true, external_link: { except_on: :preview }, on: :checkout, except_on: :checkout

        def check_access = errors.add(:base, :access)
        def check_link = errors.add(:base, :link)
      end
    RUBY

    assert_equal "errors.add(:base, :access)", offenses.first.highlighted_area.source
  end

  test "distinguishes a validation override from a wrapper that calls Rails" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model

        def self.validate(name)
          register_workflow(name)
        end

        validate :check
        def check = errors.add(:base, :underage)
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("register_workflow(name)", "super")
    assert_no_offense source.sub("register_workflow(name)", "set_callback(:validate, :before, name)")
    assert_offense source.sub("register_workflow(name)", "set_callback(:save, :before, name)"), count: 1
    assert_no_offense source.sub("  validate :check\n", "")
      .sub("  def self.validate", "  validate :check\n\n  def self.validate")
  end

  test "identifies a wrapper that replaces the filter or never executes the registration" do
    [
      "set_callback(:validate, :before, :record_visit)",
      "set_callback(:validate, :before, name) if false",
      "super(:record_visit)",
      "super()"
    ].each do |body|
      assert_offense <<~RUBY, count: 1
        class Booking
          include ActiveModel::Model

          def self.validate(name)
            #{body}
          end

          validate :check
          def check = errors.add(:email, :blank)
          def record_visit = true
        end
      RUBY
    end
  end

  test "recognizes the incoming filter through a local or a positional rest argument" do
    assert_no_offense <<~RUBY
      class Booking
        include ActiveModel::Model

        def self.validate(name)
          filter = name
          set_callback(:validate, :before, filter)
        end

        validate :check
        def check = errors.add(:email, :blank)
      end

      class Order
        include ActiveModel::Model

        def self.validate(*names)
          set_callback(:validate, :before, *names)
        end

        validate :check
        def check = errors.add(:total, :blank)
      end
    RUBY
  end

  test "does not treat a block ignored by a parameterless validate override as registered" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model

        def self.validate = set_callback(:validate, :before, :record_visit)

        validate { check }
        def check = errors.add(:email, :blank)
        def record_visit = true
      end
    RUBY

    wrapper = "validate = set_callback(:validate, :before, :record_visit)"

    assert_offense source, count: 1
    assert_no_offense source.sub(wrapper, "validate = super()")
    assert_offense source.sub(wrapper, "validate = super(&nil)"), count: 1
    assert_no_offense source.sub(wrapper, "validate(&block) = super(&block)")
    assert_no_offense source.sub(wrapper, "validate(&) = super(&)")
  end

  test "recognizes both forms of Ruby argument forwarding to Rails" do
    [ "super(...)", "set_callback(:validate, :before, ...)" ].each do |body|
      assert_no_offense <<~RUBY
        class Booking
          include ActiveModel::Model

          def self.validate(...)
            #{body}
          end

          validate :check
          def check = errors.add(:email, :blank)
        end
      RUBY
    end
  end

  test "recognizes the incoming filter when super adds and splats callbacks" do
    assert_no_offense <<~RUBY
      class Booking
        include ActiveModel::Model

        def self.validate(name) = super(*[:record_visit, name])

        validate :check
        def check = errors.add(:email, :blank)
        def record_visit = true
      end
    RUBY
  end

  test "uses the options actually passed to explicit super through successive overrides" do
    source = <<~RUBY
      class BaseBooking
        include ActiveModel::Model

        def self.validate(name, **options) = super(name, **options)
      end

      class Booking < BaseBooking
        def self.validate(name, **options) = super(name)

        validate :check, if: -> { false }
        def check = errors.add(:email, :blank)
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("= super(name)\n", "= super(name, **options)\n"), count: 1
    assert_offense source.sub("= super(name)\n", "= super(name, on: [])\n"), count: 1
    assert_offense source.sub("= super(name)\n", "= super(name, unless: -> { true })\n"), count: 1
  end

  test "uses the last registration for a filter and keeps registrations at a different timing" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model

        def self.validate(name)
          set_callback(:validate, :before, name, if: -> { false })
          set_callback(:validate, :before, name)
        end

        validate :check
        def check = errors.add(:email, :blank)
      end
    RUBY

    inactive = "set_callback(:validate, :before, name, if: -> { false })"
    active = "set_callback(:validate, :before, name)"

    assert_no_offense source
    assert_offense source.sub("#{inactive}\n    #{active}", "#{active}\n    #{inactive}"), count: 1
    assert_no_offense source.sub("#{inactive}\n    #{active}", "#{active}\n    #{inactive.sub(":before", ":after")}")
    assert_no_offense source.sub("#{inactive}\n    #{active}", "#{active}\n    #{inactive} if configurable?")
  end

  test "follows only the filter arguments a validate wrapper sends to Rails" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model

        def self.validate(first, second) = super(first)

        validate :check_email, :check_name
        def check_email = errors.add(:email, :blank)
        def check_name = errors.add(:name, :blank)
      end
    RUBY
    first = assert_offense source, count: 1
    second = assert_offense source.sub("super(first)", "set_callback(:validate, :before, second)"), count: 1

    assert_equal "errors.add(:name, :blank)", first.first.highlighted_area.source
    assert_equal "errors.add(:email, :blank)", second.first.highlighted_area.source
  end

  test "uses the named keyword argument supplied to the validation wrapper" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model

        def self.validate(name, on: []) = super(name, on: on)

        validate :check_email
        def check_email = errors.add(:email, :blank)
      end
    RUBY
    original = "def self.validate(name, on: []) = super(name, on: on)"

    assert_offense source, count: 1
    assert_no_offense source.sub("validate :check_email", "validate :check_email, on: :signup")
    assert_no_offense source.sub("validate :check_email", <<~RUBY.chomp)
      def self.registration_options = { on: :signup }
      validate :check_email, **registration_options
    RUBY
    assert_offense source.sub(original, "def self.validate(name, on: []) = super"), count: 1
  end

  test "uses the value of a parameter reassigned before implicit super" do
    [
      "(name, on: :signup); on = []; super; end",
      "(name); name = :other_check; super; end",
      "(name, **options); options = { on: [] }; super; end"
    ].each do |body|
      assert_offense <<~RUBY, count: 1
        class Booking
          include ActiveModel::Model

          def self.validate#{body}

          validate :check_email
          def check_email = errors.add(:email, :blank)
          def other_check = true
        end
      RUBY
    end
  end

  test "uses the block registered by the override when it replaces the caller's filter" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model

        def self.validate(*) = set_callback(:validate) { check_email }

        validate :check_email
        def check_email = errors.add(:email, :blank)
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub("set_callback(:validate) { check_email }", "super(&-> { check_email })")
    assert_offense source.sub(" { check_email }", ""), count: 1
  end

  test "ignores registrations after returning and respects a later direct validate definition" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model

        class << self
          def register_workflow(name) = set_callback(:validate, :before, name)
          alias validate register_workflow

          def validate(name)
            return super(name, if: -> { false })

            set_callback(:validate, :before, name)
          end
        end

        validate :check
        def check = errors.add(:email, :blank)
      end
    RUBY

    assert_offense source, count: 1, project_sources: {}
    assert_no_offense source.sub("if: -> { false }", "if: -> { true }"), project_sources: {}
  end

  test "follows a validation macro through an alias without using a later redefinition of its target" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model

        class << self
          def configure_workflow(name) = @workflow_check = name
          alias dispatch_check configure_workflow
          alias_method :validate, :dispatch_check
          def configure_workflow(name) = set_callback(:validate, :before, name)
        end

        validate :check
        def check = errors.add(:email, :blank)
      end
    RUBY

    assert_offense source, count: 1, project_sources: {}
    assert_no_offense source.sub("@workflow_check = name", "set_callback(:validate, :before, name)"),
      project_sources: {}
  end

  test "uses the subclass registration when it bypasses a parent's custom validate macro" do
    source = <<~RUBY
      class BaseBooking
        include ActiveModel::Model

        def self.validate(name) = register_workflow(name)
      end

      class Booking < BaseBooking
        def self.validate(name) = set_callback(:validate, :before, name)

        validate :check
        def check = errors.add(:email, :invalid)
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("set_callback(:validate, :before, name)", "super"), count: 1
  end

  test "recognizes a concern registration helper before a later concern installs the same name" do
    source = <<~RUBY
      module ChecksEmail
        extend ActiveSupport::Concern

        class_methods do
          def configure
            validate :check_email
          end
        end
      end

      module SeparateWorkflow
        extend ActiveSupport::Concern

        class_methods do
          def configure = nil
        end
      end

      class Contact
        include ActiveModel::Model
        include ChecksEmail
        configure
        include SeparateWorkflow

        def check_email
          errors.add(:email, :blank)
        end
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_offense source.sub("  configure\n", ""), count: 1, project_sources: {}
    assert_no_offense source.sub("include ChecksEmail", "enabled = true\n  include ChecksEmail if enabled"),
      project_sources: {}
  end

  test "recognizes possible registrations from a conditional concern helper" do
    assert_no_offense <<~RUBY, project_sources: {}
      module ChecksEmail
        extend ActiveSupport::Concern

        class_methods do
          if ENV["EMAIL_CHECKS"]
            def configure
              validate :check_email
            end
          end
        end
      end

      class Contact
        include ActiveModel::Model
        include ChecksEmail
        configure if ENV["EMAIL_CHECKS"]

        def check_email = errors.add(:email, :invalid)
      end
    RUBY
  end

  test "retains Rails validation when a concern override may be absent" do
    source = <<~RUBY
      module ExternalWorkflow
        extend ActiveSupport::Concern

        class_methods do
          if ENV["EXTERNAL_WORKFLOW"]
            def validate(name)
              @check = name
            end
          end
        end
      end

      class Contact
        include ActiveModel::Model
        include ExternalWorkflow
        validate :check_email

        def check_email
          errors.add(:email, :invalid)
        end
      end
    RUBY
    unconditional = source.sub('ENV["EXTERNAL_WORKFLOW"]', "true")
    conditional_include = unconditional.sub("include ExternalWorkflow", "include ExternalWorkflow if enabled?")
    skipped_include = conditional_include.sub("if enabled?", "if false")

    assert_no_offense source, project_sources: {}
    assert_offense unconditional, count: 1, project_sources: {}
    assert_no_offense conditional_include, project_sources: {}
    assert_no_offense skipped_include, project_sources: {}
  end

  test "keeps both registrations possible when a concern conditionally replaces validate" do
    assert_no_offense <<~RUBY, project_sources: {}
      module ChecksDomain
        extend ActiveSupport::Concern

        class_methods do
          if domain_checks_enabled?
            def validate(_name)
              set_callback :validate, :before, :check_domain
            end
          end
        end
      end

      class Contact
        include ActiveModel::Model
        include ChecksDomain
        validate :check_email

        def check_email = errors.add(:email, :invalid)
        def check_domain = errors.add(:domain, :invalid)
      end
    RUBY
  end

  test "uses guards declared by a custom validate wrapper" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model

        def self.validate(name) = set_callback(:validate, :before, name, if: -> { false })

        validate :check
        def check = errors.add(:email, :invalid)
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("if: -> { false }", "if: -> { true }")
  end

  test "uses only guards passed through a custom validate wrapper" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model

        def self.validate(name, **options) = set_callback(:validate, :before, name)

        validate :check, if: -> { false }, on: []
        def check = errors.add(:email, :invalid)
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub(":before, name)", ":before, name, -> { true })")
    assert_offense source.sub(":before, name)", ":before, name, **options)"), count: 1
  end

  test "uses Ruby's keyword precedence when a custom validate wrapper supplies a default or an override" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model

        def self.validate(name, **options) = set_callback(:validate, :before, name, if: -> { false }, **options)

        enabled = -> { true }
        validate :check, if: enabled
        def check = errors.add(:email, :invalid)
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("if: -> { false }, **options", "**options, if: -> { false }"), count: 1
    assert_offense source.sub("validate :check, if: enabled", "validate :check"), count: 1
  end

  test "follows anonymous forwarding into a custom validate registration" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model

        def self.validate(...) = set_callback(:validate, :before, ...)

        validate :check, if: -> { false }
        def check = errors.add(:email, :invalid)
      end
    RUBY

    assert_offense source, count: 1
    assert_offense source.sub("self.validate(...)", "self.validate(name, **)")
      .sub(":before, ...)", ":before, name, **)"), count: 1
    assert_offense source.sub("self.validate(...)", "self.validate(*arguments)")
      .sub(":before, ...)", ":before, *arguments)"), count: 1
  end

  test "does not substitute the caller options for a different keyword splat" do
    assert_no_offense <<~RUBY
      class Booking
        include ActiveModel::Model

        def self.validate(name, ignored = {}) = set_callback(:validate, :before, name, **registered_options)
        def self.registered_options = {}

        validate :check, if: -> { false }
        def check = errors.add(:email, :invalid)
      end
    RUBY
  end

  test "retains validations skipped with a falsey condition" do
    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        validate :check_dates, if: nil
        skip_callback :validate, :before, :check_dates, unless: false

        def check_dates
          errors.add(:base, :invalid)
        end
      end
    RUBY
  end

  test "recognizes validation registrations on proxies returned by with_options" do
    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        with_options(on: :create).validate :check_dates
        contexts = with_options(on: :update)
        contexts.validate :check_owner

        def check_dates
          errors.add(:base, :invalid)
        end

        def check_owner
          errors.add(:base, :invalid)
        end
      end
    RUBY
  end

  test "recognizes validation registrations nested under with_options or an if" do
    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        if check_enabled?
          with_options if: :check_context do
            validate :check_dates

            with_options on: :create do |creation|
              creation.validate :check_owner
            end
          end
        else
          validate :check_region
        end

        def check_context
          errors.add(:base, :invalid) if context_required?
        end

        def check_dates
          errors.add(:start, :invalid)
        end

        def check_owner
          errors.add(:owner, :invalid)
        end

        def check_region
          errors.add(:region, :invalid)
        end
      end
    RUBY
  end

  test "follows literal callback lists and reflective helper calls without masking unrelated errors" do
    assert_offense <<~RUBY, count: 1
      class Enrollment < ApplicationRecord
        callbacks = [ :check_dates ]
        validate(*callbacks)
        validate(&nil)

        def check_dates
          send(:check_start)
        end

        def check_start
          errors.add(:start, :invalid)
        end

        def save
          errors.add(:region, :invalid)
        end
      end
    RUBY
  end

  test "allows registrations inside case branches and follows validates_each record callbacks" do
    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        case pricing_context
        when :internal
          validate :check_dates
        end

        validates_each :region do |enrollment, attribute, value|
          enrollment.check_availability(attribute, value)
        end

        def check_dates
          errors.add(:start, :invalid)
        end

        def check_availability(attribute, value)
          errors.add(attribute, :invalid) unless available?(value)
        end
      end
    RUBY
  end

  test "recognizes unconditional callback removal and preserves remaining or reinstalled registrations" do
    offenses = assert_offense <<~RUBY, count: 1
      class Enrollment < ApplicationRecord
        validate :check_start, :check_end, :check_region
        skip_callback :validate, :before, :check_start, :check_region
        skip_callback :validate, :before, :check_end, if: :importing?
        validate :check_region

        def check_start
          errors.add(:start, :invalid)
        end

        def check_end
          errors.add(:end, :invalid)
        end

        def check_region
          errors.add(:region, :invalid)
        end
      end
    RUBY

    assert_equal "errors.add(:start, :invalid)", offenses.first.location.source
  end

  test "reports errors added by the guard of a replaced symbolic validation" do
    offenses = assert_offense <<~RUBY, count: 1
      class ReviewForm
        include ActiveModel::Model
        validate :check, if: :previously_enabled?
        validate :check, unless: :disabled?

        def submit
          previously_enabled?
          valid?
        end

        def previously_enabled?
          errors.add(:base, :legacy_error)
          true
        end

        def disabled?
          errors.add(:base, :invalid)
          false
        end

        def check = nil
      end
    RUBY

    assert_equal "errors.add(:base, :legacy_error)", offenses.first.highlighted_area.source
  end

  test "keeps the guard if another registered filter still uses it" do
    assert_no_offense <<~RUBY
      class ReviewForm
        include ActiveModel::Model
        validate :check, :check_second, if: :enabled?
        validate :check

        def enabled?
          errors.add(:base, :invalid)
          true
        end

        def check = nil
        def check_second = nil
      end
    RUBY
  end

  test "keeps guards from mutually exclusive registrations" do
    assert_no_offense <<~RUBY
      class ReviewForm
        include ActiveModel::Model

        if ENV["REVIEW_ENABLED"]
          validate :check, if: :enabled?
        else
          validate :check, if: :disabled?
        end

        def enabled?
          errors.add(:name, :invalid)
          true
        end

        def disabled? = true
        def check = nil
      end
    RUBY
  end

  test "reports errors added after an around validation continuation assigned to a local variable" do
    offenses = assert_offense <<~RUBY, count: 2
      class ReviewForm
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks
        set_callback :validation, :around, :check, :callback

        def check(timer = -> {})
          timer.call
          errors.add(:name, :before)
          result = yield
          errors.add(:name, :after_yield)
          result
        end

        def callback(&proceed)
          continuation = proceed
          result = continuation.call
          errors.add(:name, :after_call)
          result
        end
      end
    RUBY

    assert_equal [ "errors.add(:name, :after_yield)", "errors.add(:name, :after_call)" ],
      offenses.map { it.highlighted_area.source }
  end

  test "reports errors added in ensure after continuing an around validation" do
    offenses = assert_offense <<~RUBY, count: 1
      class ReviewForm
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks
        set_callback :validation, :around, :check

        def check
          errors.add(:name, :before)
          yield
        ensure
          errors.add(:name, :after)
        end
      end
    RUBY

    assert_equal "errors.add(:name, :after)", offenses.first.highlighted_area.source
  end

  test "a conditional subclass skip preserves its copy across a superclass reset" do
    offenses = assert_offense <<~RUBY, count: 2
      class BaseForm
        include ActiveModel::Model
        validate :copied, :cleared, :disabled
      end

      class ReviewForm < BaseForm
        skip_callback :validate, :before, :copied, if: -> { false }
        skip_callback :validate, :before, :disabled, if: -> { true }

        def copied = errors.add(:name, :invalid)
        def cleared = errors.add(:email, :invalid)
        def disabled = errors.add(:base, :invalid)
      end

      class BaseForm
        reset_callbacks :validate
      end
    RUBY

    assert_equal [ "errors.add(:email, :invalid)", "errors.add(:base, :invalid)" ],
      offenses.map { it.highlighted_area.source }
  end

  test "recognizes validation registered by a concern included from another concern hook" do
    assert_no_offense <<~RUBY
      module AddressChecks
        extend ActiveSupport::Concern
        included { validate :check_address }
      end

      module AddressValidation
        extend ActiveSupport::Concern
        included { include AddressChecks }
      end

      class ReviewForm
        include ActiveModel::Model
        include AddressValidation

        def check_address = errors.add(:address, :invalid)
      end
    RUBY
  end

  test "reports errors added after continuing inside an around validation branch" do
    offenses = assert_offense <<~RUBY, count: 1
      class ReviewForm
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks
        set_callback :validation, :around, :check

        def check(&validation)
          if enabled?
            errors.add(:name, :invalid)
            validation.call
            errors.add(:name, :too_late)
          else
            errors.add(:base, :invalid)
            validation.call
          end
        end
      end
    RUBY

    assert_equal "errors.add(:name, :too_late)", offenses.first.highlighted_area.source
  end

  test "clears all validate filters before a subsequent validation registration" do
    offenses = assert_offense <<~RUBY, count: 3
      class ReviewForm
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks

        validate :cleared
        validates_each(:name) { |record| record.errors.add(:name, :invalid) }
        clear_validators!

        validate :reset
        reset_callbacks :validate

        before_validation :retained
        validate :restored

        def cleared = errors.add(:name, :cleared)
        def reset = errors.add(:name, :reset)
        def retained = errors.add(:name, :retained)
        def restored = errors.add(:name, :restored)
      end
    RUBY

    assert_equal [
      "errors.add(:name, :cleared)", "errors.add(:name, :reset)", "record.errors.add(:name, :invalid)"
    ], offenses.map { it.highlighted_area.source }
  end

  test "keeps a validation registration when a conditional reset might not run" do
    assert_no_offense <<~RUBY
      class ReviewForm
        include ActiveModel::Model

        validate :check
        clear_validators! if ENV["CLEAR_VALIDATIONS"]

        def check = errors.add(:name, :invalid)
      end
    RUBY
  end

  test "applies a guarded reset when its condition guarantees execution" do
    assert_offense <<~RUBY, count: 1
      class ReviewForm
        include ActiveModel::Model

        validate :check
        true && clear_validators!

        def check = errors.add(:name, :invalid)
      end
    RUBY
  end

  test "applies a conditional reset in the same branch as its registration" do
    assert_offense <<~RUBY, count: 1
      class ReviewForm
        include ActiveModel::Model

        if enabled?
          validate :check
          clear_validators!
        end

        def check = errors.add(:name, :invalid)
      end
    RUBY
  end

  test "requires registrations to be reachable under literal guards and short circuits" do
    offenses = assert_offense <<~RUBY, count: 2
      class ReviewForm
        include ActiveModel::Model

        validate :unreachable if false
        true || validate(:short_circuited)
        false || validate(:registered)
        validate :conditional if enabled?

        def unreachable = errors.add(:name, :unreachable)
        def short_circuited = errors.add(:name, :short_circuited)
        def registered = errors.add(:name, :registered)
        def conditional = errors.add(:name, :conditional)
      end
    RUBY

    assert_equal [ "errors.add(:name, :unreachable)", "errors.add(:name, :short_circuited)" ],
      offenses.map { it.highlighted_area.source }
  end

  test "a superclass reset leaves callbacks that belong to its subclass" do
    assert_no_offense <<~RUBY, project_sources: {}
      class BaseForm
        include ActiveModel::Model
      end

      class ReviewForm < BaseForm
        validate :check
        def check = errors.add(:name, :invalid)
      end

      class BaseForm
        reset_callbacks :validate
      end
    RUBY
  end

  test "a subclass reset removes inherited validators only for that subclass" do
    offenses = assert_offense <<~RUBY, count: 1
      class BaseForm
        include ActiveModel::Model
        validate :check
        def check = errors.add(:name, :base)
      end

      class DraftForm < BaseForm
        clear_validators!
        def check = errors.add(:name, :unregistered)
      end
    RUBY

    assert_equal "errors.add(:name, :unregistered)", offenses.first.highlighted_area.source
  end

  test "replaces a before validation filter registered through set callback" do
    assert_offense <<~RUBY, count: 1
      class ReviewForm
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks
        before_validation :check, if: :previously_enabled?
        set_callback :validation, :before, :check

        def previously_enabled?
          errors.add(:base, :legacy_error)
          true
        end

        def check = nil
      end
    RUBY
  end

  test "applies inherited callback removals only to the descendants that skip a registration" do
    offenses = assert_offense <<~RUBY, count: 1
      class BaseForm
        include ActiveModel::Model
        validate :check_zip

        def check_zip = errors.add(:zip, :base)
      end

      class ChildForm < BaseForm
        skip_callback :validate, :before, :check_zip

        def check_zip = errors.add(:zip, :unregistered)
      end

      class RestoredForm < ChildForm
        validate :check_zip

        def check_zip = errors.add(:zip, :restored)
      end

      class SiblingForm < BaseForm
        skip_callback :validate, :before, :check_zip, if: :external?

        def check_zip = errors.add(:zip, :conditional)
        def external? = false
      end

      class GuardedForm < BaseForm
        skip_callback :validate, :before, :check_zip if ENV["SKIP_ZIP"]

        def check_zip = errors.add(:zip, :guarded)
      end
    RUBY

    assert_equal "errors.add(:zip, :unregistered)", offenses.first.highlighted_area.source
  end

  test "keeps callbacks registered by a superclass reopening after the subclass skips them" do
    assert_no_offense <<~RUBY, project_sources: {}
      class BaseForm
        include ActiveModel::Model
        def check_zip = errors.add(:zip, :invalid)
      end

      class ChildForm < BaseForm
        skip_callback :validate, :before, :check_zip, raise: false
        def check_zip = errors.add(:zip, :child)
      end

      class BaseForm
        validate :check_zip
      end
    RUBY
  end

  test "uses literal require order when the superclass registration is in another file" do
    sources = {
      "app/models/base_form.rb" => "class BaseForm; include ActiveModel::Model; end",
      "app/models/registration.rb" => "class BaseForm; validate :check_zip; end"
    }
    file = "app/models/child_form.rb"
    child = <<~RUBY
      class ChildForm < BaseForm
        skip_callback :validate, :before, :check_zip, raise: false
        def check_zip = errors.add(:zip, :child)
      end
    RUBY

    assert_no_offense <<~RUBY, file:, project_sources: sources
      require_relative "base_form"
      #{child}
      require_relative "registration"
    RUBY

    assert_offense <<~RUBY, count: 1, file:, project_sources: sources
      require_relative "base_form"
      require_relative "registration"
      #{child}
    RUBY
  end

  test "uses the callback order inside a single concern inclusion" do
    assert_offense <<~RUBY, count: 1
      module ChecksZip
        extend ActiveSupport::Concern
        included { validate :check_zip }
      end

      module SkipsZip
        extend ActiveSupport::Concern
        include ChecksZip
        included { skip_callback :validate, :before, :check_zip }
      end

      class Form
        include ActiveModel::Model
        include SkipsZip
        def check_zip = errors.add(:zip, :unregistered)
      end
    RUBY
  end

  test "applies a subclass skip to the single inherited registration without literal requires" do
    sources = { "app/models/base_form.rb" => <<~RUBY }
      class BaseForm
        include ActiveModel::Model
        validate :check_zip
      end
    RUBY

    assert_offense <<~RUBY, count: 1, file: "app/models/form.rb", project_sources: sources
      class Form < BaseForm
        skip_callback :validate, :before, :check_zip
        def check_zip = errors.add(:zip, :unregistered)
      end
    RUBY
  end

  test "keeps validation callbacks whose removal has unknown conditions" do
    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        validate :check_region
        skip_callback :validate, :before, :check_region, **skip_options
        skip_callback :validate, :before, :check_region, *options

        def check_region
          errors.add(:region, :invalid)
        end
      end
    RUBY
  end

  test "treats removed validation hooks as distinct from destroy and later registrations" do
    assert_offense <<~RUBY, count: 2
      class Enrollment < ApplicationRecord
        before_validation :check_start, if: :check_state
        before_destroy :check_deletion
        skip_callback :validation, :before, :check_start
        skip_callback :destroy, :before, :check_deletion

        def check_start
          errors.add(:start, :invalid)
        end

        def check_deletion
          errors.add(:base, :protected)
          throw :abort
        end

        def check_state
          archived?
        end
      end
    RUBY
  end

  test "does not mistake an unrelated options proxy for a model registration" do
    assert_offense <<~RUBY, count: 2
      class Enrollment < ApplicationRecord
        auditor.with_options on: :create do |options|
          options.validate :check_dates
        end

        with_options on: :create do |options|
          auditor.validate :check_owner
        end

        def check_dates
          errors.add(:start, :invalid)
        end

        def check_owner
          errors.add(:owner, :invalid)
        end
      end
    RUBY
  end

  test "allows an error accompanying a canceled destruction" do
    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        before_destroy :check_deletion

        def check_deletion
          if protected?
            errors.add(:base, :protected)
            throw :abort
          end
        end
      end
    RUBY
  end

  test "reports a destruction error without cancellation and an abort in an unrelated operation" do
    assert_offense <<~RUBY, count: 2
      class Enrollment < ApplicationRecord
        set_callback :destroy, :before, :check_deletion

        def check_deletion
          errors.add(:base, :protected)
          throw :abort if protected?
        end

        def checkout
          errors.add(:base, :invalid)
          throw :abort
        end
      end
    RUBY
  end

  test "leaves unknown callback targets alone while ignoring unrelated callback declarations" do
    assert_no_offense <<~RUBY
      class Enrollment
        include ActiveModel::Validations

        validate(*validation_names)

        def check_dates
          errors.add(:start, :invalid)
        end
      end
    RUBY

    assert_offense <<~RUBY, count: 1
      class Enrollment < ApplicationRecord
        auditor.validate :check_dates
        after_save :check_dates

        def check_dates
          errors.add(:start, :invalid)
        end
      end
    RUBY
  end

  test "ignores non-models validators inherited namespaces and other receivers" do
    assert_no_offense <<~RUBY
      class Import
        def save
          errors.add(:file)
        end
      end

      class Enrollment < ApplicationRecord
        def save
          external.errors.add(:file)
          errors(:external).add(:file)
          external.instance_exec { errors.add(:file) }
        end

        def self.save
          errors.add(:file)
        end

        class Input
          def parse
            errors.add(:file)
          end
        end
      end

      class EnrollmentValidator < ActiveModel::Validator
        def validate(record)
          record.errors.add(:file)
        end
      end
    RUBY
  end

  test "does not mistake a shadowed ActiveModel constant for Rails" do
    assert_no_offense <<~RUBY
      module External
        module ActiveModel
          module Model
          end
        end

        class Enrollment
          include ActiveModel::Model

          def build
            errors.add(:external, :invalid)
          end
        end
      end
    RUBY
  end

  test "uses registrations inherited from another file" do
    base = <<~RUBY
      class EnrollmentBase < ApplicationRecord
        validate :check_dates
      end
    RUBY

    assert_no_offense <<~RUBY, file: "app/models/enrollment.rb", project_sources: { "app/models/base.rb" => base }
      class Enrollment < EnrollmentBase
        def check_dates
          errors.add(:start, :invalid)
        end
      end
    RUBY
  end

  test "uses the model and its callbacks across reopened class definitions" do
    assert_offense <<~RUBY, count: 1
      class Enrollment
        include ActiveModel::Model
        validate :check_dates
      end

      class Enrollment
        def check_dates
          errors.add(:start, :invalid)
        end

        def save
          errors.add(:region, :invalid)
        end
      end
    RUBY
  end

  test "follows superclass ancestry across reopened bases and keeps the derived override" do
    assert_offense <<~RUBY, count: 1
      class Registration < ApplicationRecord
        def check_start
          errors.add(:start, :invalid)
        end
      end

      class Registration
      end

      class Signup < Registration
        validate :check_start
      end

      class Signup
        def check_start
          errors.add(:base, :invalid)
        end
      end
    RUBY
  end

  test "recognizes an inherited helper registered by a model in another file" do
    model = <<~RUBY
      class AdultEnrollment < Enrollment
        validate :check_birthdate
      end
    RUBY

    assert_no_offense <<~RUBY, file: "app/models/enrollment.rb", project_sources: { "app/models/adult.rb" => model }
      class Enrollment < ApplicationRecord
        def check_birthdate
          errors.add(:birthdate, :invalid)
        end
      end
    RUBY
  end

  test "only sees a shadowed inherited validator when its override calls super" do
    assert_offense <<~RUBY, count: 1
      class Enrollment < ApplicationRecord
        def check_region
          errors.add(:region, :invalid)
        end
      end

      class LocalEnrollment < Enrollment
        validate :check_region

        def check_region
          audit
        end
      end
    RUBY

    assert_no_offense <<~RUBY
      class Enrollment < ApplicationRecord
        def check_region
          errors.add(:region, :invalid)
        end
      end

      class LocalEnrollment < Enrollment
        validate :check_region

        def check_region
          super
          audit
        end
      end
    RUBY
  end

  test "recognizes models and validation callbacks declared through concerns" do
    assert_offense <<~RUBY, count: 1
      module ModelBehavior
        extend ActiveSupport::Concern
        include ActiveModel::Validations

        included do
          validate :check_dates
        end

        def check_dates
          errors.add(:start, :invalid)
        end

        def checkout
          errors.add(:base, :invalid)
        end
      end

      class Enrollment
        include ModelBehavior
      end
    RUBY
  end

  test "uses the installed hook and its class as the receiver for concern callbacks" do
    offenses = assert_offense <<~RUBY, count: 1
      module BookingValidation
        extend ActiveSupport::Concern
        included { Booking.validate :check }
        def check = errors.add(:base, :underage)
      end

      module DraftValidation
        extend ActiveSupport::Concern
        included { validate :check }
        def check = errors.add(:base, :unchecked)
      end

      class Booking
        include ActiveModel::Model
        include BookingValidation
      end

      class DraftBooking
        include ActiveModel::Model
        prepend DraftValidation
      end
    RUBY

    assert_equal "errors.add(:base, :unchecked)", offenses.first.highlighted_area.source
  end

  test "applies clear_validators with an explicit reference to the current model" do
    assert_offense <<~RUBY, count: 1
      class CanceledBooking
        include ActiveModel::Model
        validate :check
        CanceledBooking.clear_validators!

        def check = errors.add(:base, :underage)
      end
    RUBY
  end

  test "keeps the Proc callback when a skip only removes its named counterpart" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model

        validate :check
        validate(&:check)
        skip_callback :validate, :check

        def check = errors.add(:base, :underage)
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("skip_callback :validate, :check", "reset_callbacks :validate"), count: 1
  end

  test "matches a skipped Proc by identity and removes only its first registration" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model
        filter = -> { check }
        unrelated = -> { check }
        validate filter
        skip_callback :validate, filter, raise: false

        def check = errors.add(:base, :underage)
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("validate filter", "validate filter, filter")
    assert_no_offense source.sub("skip_callback :validate, filter", "skip_callback :validate, unrelated")
    assert_offense source.sub("validate filter", "validate filter, filter")
      .sub("skip_callback :validate, filter", "skip_callback :validate, filter, filter"), count: 1
  end

  test "skips a prepended Proc before an earlier registration of the same Proc" do
    assert_offense <<~RUBY, count: 1
      class Booking
        include ActiveModel::Model
        filter = -> { check }
        validate filter, if: -> { false }
        validate filter, prepend: true
        skip_callback :validate, filter

        def check = errors.add(:base, :underage)
      end
    RUBY
  end

  test "evaluates conditional skip guards in validation only while their callback is installed" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model
        validate :check
        skip_callback :validate, :check, if: :add_error, raise: false

        def check = true
        def add_error = errors.add(:base, :underage)
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("validate :check\n", ""), count: 1
    assert_offense source.sub("validate :check", "validate :check, if: -> { false }"), count: 1
    assert_offense source.sub("def check = true", "reset_callbacks :validate\n\n  def check = true"), count: 1
    assert_offense source.sub("def check = true", "validate :check\n\n  def check = true"), count: 1
  end

  test "checks an inline skip guard only if a matching callback can evaluate it" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model
        set_callback :save, :before, :check
        skip_callback :save, :check, if: -> { errors.add(:base, :underage) }, raise: false

        def check = true
      end
    RUBY

    assert_offense source, count: 1
    assert_no_offense source.sub("set_callback :save, :before, :check\n", "")
    assert_no_offense source.sub("set_callback :save, :before, :check", "validate :check")
    assert_no_offense source.gsub(":save", ":validate")
    assert_no_offense source.sub("def check = true", "skip_callback :save, :check\n\n  def check = true")
  end

  test "evaluates inverted skip conditions in Rails order and stops before a blocked filter" do
    offenses = assert_offense <<~RUBY, count: 1
      class Booking
        include ActiveModel::Model
        validate :check, unless: :registration_guard
        skip_callback :validate, :check, unless: :skip_guard
        skip_callback :validate, :check, if: -> { true }

        def registration_guard = errors.add(:base, :guarded)
        def skip_guard = errors.add(:base, :skipped)
        def check = errors.add(:base, :underage)
      end
    RUBY

    assert_equal "errors.add(:base, :underage)", offenses.first.highlighted_area.source
  end

  test "uses source order for a superclass skip declared after a subclass skip" do
    offenses = assert_offense <<~RUBY, count: 1
      class BaseForm
        include ActiveModel::Model
        validate :check

        def later_guard = errors.add(:base, :after_skip)
        def check = true
      end

      class ReviewForm < BaseForm
        skip_callback :validate, :check, if: [ :earlier_guard, -> { true } ]

        def earlier_guard = errors.add(:base, :before_skip)
        def later_guard = errors.add(:base, :after_skip)
      end

      class BaseForm
        skip_callback :validate, :check, if: :later_guard
      end
    RUBY

    assert_equal "errors.add(:base, :after_skip)", offenses.first.highlighted_area.source
    assert_equal 13, offenses.first.line
  end

  test "retains conditional guards when the order between two model reopenings is unspecified" do
    sources = {
      "app/models/first_registration.rb" => <<~RUBY,
        require_relative "booking"
        class Booking
          skip_callback :validate, :check, if: :first
        end
      RUBY
      "app/models/second_registration.rb" => <<~RUBY
        require_relative "booking"
        class Booking
          skip_callback :validate, :check, unless: :second
        end
      RUBY
    }

    assert_no_offense <<~RUBY, file: "app/models/booking.rb", project_sources: sources
      class Booking
        include ActiveModel::Model
        validate :check

        def first = errors.add(:base, :first)
        def second = errors.add(:base, :second)
        def check = true
      end
    RUBY
  end

  test "recognizes validation registered through a local alias of the model" do
    assert_no_offense <<~RUBY
      class Booking
        include ActiveModel::Model
        target = self
        target.validate :check

        def check = errors.add(:base, :underage)
      end
    RUBY
  end

  test "compares separate registrations installed by reusing the same option block" do
    source = <<~RUBY
      class Booking
        include ActiveModel::Model

        configure = ->(scope) { scope.validate :check }
        with_options({ if: -> { true } }, &configure)
        with_options({ if: -> { false } }, &configure)

        def check = errors.add(:base, :underage)
      end
    RUBY

    last_registration = "with_options({ if: -> { false } }, &configure)"

    assert_offense source, count: 1
    assert_offense source.sub(last_registration, "clear_validators!\n  #{last_registration}"), count: 1
    assert_no_offense source.sub("if: -> { false }", "if: -> { true }")
  end

  test "finds a mutation through a captured method on model errors" do
    offenses = assert_offense <<~RUBY, count: 1
      class Booking
        include ActiveModel::Model
        validate :check

        def reject = errors.method(:add).call(:base, :rejected)
        def check = errors.method(:add).call(:base, :invalid)
      end
    RUBY

    assert_equal "errors.method(:add).call(:base, :rejected)", offenses.first.highlighted_area.source
  end

  test "finds late error changes in a concern callback registered on its consuming model" do
    offenses = assert_offense <<~RUBY, count: 1
      module StatusValidation
        extend ActiveSupport::Concern

        included do
          Booking.after_validation { errors.add(:base, :late) }
        end
      end

      class Booking
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks
        include StatusValidation
      end
    RUBY

    assert_includes offenses.first.message, "after the validation checks return"
  end

  test "follows a callback registered by the indexed consumer of a concern" do
    model = <<~RUBY
      class Enrollment < ApplicationRecord
        include Schedulable
        validate :check_dates
      end
    RUBY

    assert_offense <<~RUBY, count: 1, file: "lib/schedulable.rb", project_sources: { "app/models/model.rb" => model }
      module Schedulable
        def check_dates
          check_start
        end

        def check_start
          errors.add(:start, :invalid)
        end

        def checkout
          errors.add(:base, :invalid)
        end
      end
    RUBY
  end

  test "uses replaced rest arguments and mutated keyword options at implicit super" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.validate(*names, **options)
          names.replace([ :replacement ])
          options.replace({ on: :create })
          options[:on] = []
          super
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank)
        end

        def replacement
          errors.add(:name, :blank)
        end
      end
    RUBY

    offenses = assert_offense source, count: 2

    assert_equal [ "errors.add(:email, :blank)", "errors.add(:name, :blank)" ],
      offenses.map { it.highlighted_area.source }

    enabled = source.sub("options[:on] = []", "options[:on] = :create")

    assert_equal "errors.add(:email, :blank)", assert_offense(enabled, count: 1).first.highlighted_area.source
  end

  test "uses the modified rest arguments and keyword options passed to explicit super" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.validate(*names, **options)
          names.replace([ :replacement ])
          options[:on] = []
          super(*names, **options)
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank)
        end

        def replacement
          errors.add(:name, :blank)
        end
      end
    RUBY

    assert_offense source, count: 2

    enabled = source.sub("options[:on] = []", "options[:on] = :create")
    offense = assert_offense(enabled, count: 1).first

    assert_equal "errors.add(:email, :blank)", offense.highlighted_area.source
  end

  test "ignores a callback registration after a return inside an assignment" do
    assert_offense <<~RUBY, count: 1
      class Contact
        include ActiveModel::Model

        def self.validate(name)
          result = (true && (return super(name, on: [])))
          set_callback(:validate, :before, name)
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank)
        end
      end
    RUBY
  end

  test "extracts validation options from the last positional argument after forwarding" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.validate(*names)
          names.replace([ :check_email, { on: [] } ])
          super
        end

        validate :check_email, on: :create

        def check_email
          errors.add(:email, :blank)
        end
      end
    RUBY

    assert_offense source, count: 1
    assert_offense source.sub("super", "super(*names)"), count: 1
    assert_no_offense source.sub(", { on: [] }", "").sub("on: :create", "on: []")
  end

  test "uses the modified keyword rest when the wrapper passes it as a positional hash" do
    assert_offense <<~RUBY, count: 1
      class Contact
        include ActiveModel::Model

        def self.validate(name, **options)
          options[:on] = []
          super(name, options)
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank)
        end
      end
    RUBY
  end

  test "binds an original positional options hash through wrappers with positional and keyword parameters" do
    source = <<~RUBY
      class ContactValidation
        include ActiveModel::Model

        def self.validate(name, context = {}, **options)
          super(name, context)
        end
      end

      class Contact < ContactValidation
        def self.validate(*arguments, **options)
          super
        end

        settings = { on: [] }
        REGISTRATION

        def check_email
          errors.add(:email, :blank)
        end
      end
    RUBY
    [
      "validate :check_email, { on: [] }",
      "validate :check_email, settings",
      "validate(*[:check_email, on: []])"
    ].each do |registration|
      assert_offense source.sub("REGISTRATION", registration), count: 1
    end

    assert_no_offense source.sub("REGISTRATION", "validate :check_email, on: []")
  end

  test "recognizes a validation helper called from an invoked local lambda" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model
        validate :check

        def check
          finish = -> { check_email }
          finish.call
        end

        def check_email
          errors.add(:email, :blank)
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("finish.call", "defer(finish)"), count: 1
  end

  test "observes an outer proc's return when a called lambda invokes it" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.validate(name)
          guard = proc { return }
          runner = -> { guard.call }
          runner.call
          super
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank)
        end
      end
    RUBY
    assert_offense source, count: 1
    assert_no_offense source.sub("proc { return }", "-> { return }")
  end

  test "replays validation registrations on the class helper's call site" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.configure
          validate :check_email
        end

        configure

        def check_email
          errors.add(:email, :invalid)
        end
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_offense source.sub("  configure\n", ""), count: 1
    assert_offense source.sub("  configure\n", "  configure\n  clear_validators!\n"), count: 1
    assert_no_offense source.sub("  configure\n", "  clear_validators!\n  configure\n")
  end

  test "replays a registration through a class method installed by a concern" do
    source = <<~RUBY
      module EmailChecks
        extend ActiveSupport::Concern

        class_methods do
          def configure
            validate :check_email
          end
        end
      end

      class Contact
        include ActiveModel::Model
        include EmailChecks
        configure

        def check_email
          errors.add(:email, :invalid)
        end
      end
    RUBY
    overridden = source.sub("  configure\n", "  def self.configure = nil\n  configure\n")

    assert_no_offense source, project_sources: {}
    assert_no_offense source.sub("class_methods do", "module ClassMethods")
    assert_offense source.sub("  configure\n", ""), count: 1
    assert_offense overridden, count: 1
  end

  test "replays an inherited registration helper with the child as its receiver" do
    base = <<~RUBY
      class BaseContact
        include ActiveModel::Model

        def self.configure
          validate :check_email
        end
      end
    RUBY
    child = <<~RUBY
      class Contact < BaseContact
        configure

        def check_email
          errors.add(:email, :invalid)
        end
      end
    RUBY
    overridden = child.sub("  configure\n", "  def self.configure = nil\n  configure\n")

    assert_no_offense base + child
    assert_no_offense child, project_sources: { "app/models/base_contact.rb" => base }
    assert_offense base + overridden, count: 1
    assert_offense base + child.sub("  configure\n", "  configure\n  clear_validators!\n"), count: 1
  end

  test "follows conditional singleton helpers once per call chain without entering a cycle" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.configure
          install_email_checks
        end

        def self.install_email_checks
          validate :check_email
          configure if retry_registration?
        end

        configure if enabled?

        def check_email
          errors.add(:email, :invalid)
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("configure if enabled?", "other.configure"), count: 1
    assert_offense source.sub("configure if enabled?", "configure if false"), count: 1
  end

  test "recognizes the instance method body captured by a validation alias" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def check_email
          errors.add(:email, :captured)
        end

        alias check_email_on_save check_email

        def check_email
          errors.add(:email, :replacement)
        end

        validate :check_email_on_save
      end
    RUBY
    offenses = assert_offense source, count: 1, project_sources: {}

    assert_equal "errors.add(:email, :replacement)", offenses.first.highlighted_area.source
  end

  test "follows super using the original method name under a validation alias" do
    source = <<~RUBY
      class Notification
        include ActiveModel::Model

        def check_recipient
          errors.add(:email, :invalid)
        end
      end

      class Reminder < Notification
        def check_recipient = super

        alias check_reminder check_recipient
        validate :check_reminder
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("def check_recipient = super", "def check_recipient = nil"), count: 1
    assert_offense source.sub("validate :check_reminder", "def check_reminder = nil\n  validate :check_reminder"),
      count: 1
  end

  test "resolves aliases for both Rails validator entry methods" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model
        attr_accessor :email

        class EmailValidator < ActiveModel::EachValidator
          def check(record, _attribute, _value)
            record.report_email_error
          end

          alias validate_each check
        end

        validates :email, email: true

        def report_email_error
          errors.add(:email, :invalid)
        end
      end
    RUBY
    record_validator = source.sub("ActiveModel::EachValidator", "ActiveModel::Validator")
      .sub("record, _attribute, _value", "record").sub("alias validate_each", "alias validate")

    assert_no_offense source, project_sources: {}
    assert_no_offense record_validator
    assert_offense source.sub("record.report_email_error", "other.report_email_error"), count: 1
  end

  test "tracks errors added by evaluated callable defaults inside and outside validations" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def check_email
          report = ->(problem: errors.add(:email, :blank)) { problem }
          report.call
        end
      end
    RUBY
    callback = "include ActiveModel::Model\n  validate :check_email"

    assert_offense source, count: 1
    assert_no_offense source.sub("include ActiveModel::Model", callback)
    assert_no_offense source.sub("report.call", "report.call(problem: nil)")
  end

  private
    def bound_method_block_source
      call = "audit_failure(&method(:reset_applicant))"
      source = enrollment_without_reader.sub("errors.merge!", "#{call}\n    errors.merge!")
      source + <<~RUBY
        class Enrollment
          def applicant = @applicant ||= Applicant.new
          def audit_failure(&handler) = handler.call(true)
          private def reset_applicant(reset)
            @applicant = nil if reset
          end
        end
      RUBY
    end

    def enrollment_without_reader
      <<~RUBY
        class Enrollment
          include ActiveModel::Model

          def save
            return true if applicant.save

            errors.merge!(applicant.errors)
            false
          end
        end
      RUBY
    end

    def nested_method_block_source
      source = enrollment_without_reader.sub("errors.merge!", "audit_failure(&method(:audit_only))\n    errors.merge!")
      source + <<~RUBY
        class Enrollment
          def applicant = @applicant ||= Applicant.new
          def audit_failure(&handler)
            handler.call { @applicant = nil }
          end
          def audit_only
            @audit_recorded = true
          end
          def clear_applicant
            @applicant = nil
          end
        end
      RUBY
    end

    def symbol_method_block_source
      source = enrollment_without_reader.sub("errors.merge!", "audit_failure(&:reset_applicant)\n    errors.merge!")
      source + <<~RUBY
        class Enrollment
          def applicant = @applicant ||= Applicant.new
          def audit_failure(record: self)
            yield record, true if block_given?
          end
          def reset_applicant(reset)
            @applicant = nil if reset
          end
        end
      RUBY
    end

    def recursive_audit_source
      source = enrollment_without_reader.sub("errors.merge!", "audit_failure\n    errors.merge!")
      source + <<~RUBY
        class Enrollment
          def applicant = @applicant ||= Applicant.new
          def audit_failure(revisit: true, reset: false)
            @applicant = nil if reset
            audit_failure(revisit: false, reset: reset) if revisit
          end
        end
      RUBY
    end

    def memoized_reader_with_reset
      <<~RUBY
        class Enrollment
          def applicant = @applicant ||= Applicant.new
          def reset_applicant = @applicant = nil
        end
      RUBY
    end
end

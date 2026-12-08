require "test_helper"

class RuboCop::Callbacksystems::Rails::ModelValidationTest < HelpersTestCase
  test "includes? tests the identity of each analyzed owner" do
    owner = processed_source("class Account; end").ast
    other_owner = processed_source("class Account; end").ast
    validation = validation_for(owner)

    assert validation.includes?(owner)
    assert_not validation.includes?(other_owner)
  end

  test "mutations_in includes instance methods and installed inline callbacks for the given owner" do
    source = processed_source <<~RUBY
      class Account
        Account.validate { errors.add(:name, :invalid) }
        def check = errors.add(:base, :invalid)
      end
    RUBY
    validation = validation_for(source.ast)

    assert_equal [ "errors.add(:base, :invalid)", "errors.add(:name, :invalid)" ],
      validation.mutations_in(source.ast).map(&:source)
  end

  test "covers? follows directly registered checks across helpers with recursive calls" do
    source = processed_source <<~RUBY
      class Account
        validate :enforce_limits

        def enforce_limits
          errors.add(:name, :blank)
          check_children
        end

        def check_children
          enforce_limits if should_continue?
        end

        def deactivate
          errors.add(:base, :inactive)
        end
      end
    RUBY
    validation = validation_for(source.ast)
    registered, unrelated = source.ast.each_descendant(:send).select { it.method?(:add) }

    assert validation.covers?(registered)
    assert_not validation.covers?(unrelated)
  end

  test "saved_outside_validation? identifies a helper invoked from both paths" do
    source = processed_source <<~RUBY
      class Account
        validate :check_balance

        def save
          check_balance
        end

        def check_balance
          errors.add(:balance, :invalid)
        end
      end
    RUBY
    validation = validation_for(source.ast)
    mutation = source.ast.each_descendant(:send).find { it.method?(:add) }

    assert validation.saved_outside_validation?(mutation)
  end

  test "changes_errors_after_validation? follows only active late hooks" do
    source = processed_source <<~RUBY
      class Account
        after_validation :active, :skipped
        skip_callback :validation, :after, :skipped

        def active
          errors.add(:name, :invalid)
        end

        def skipped
          errors.add(:address, :invalid)
        end
      end
    RUBY
    validation = validation_for(source.ast)
    active, skipped = source.ast.each_descendant(:send).select { it.method?(:add) }

    assert validation.changes_errors_after_validation?(active)
    assert_not validation.changes_errors_after_validation?(skipped)
  end

  test "named_validation? distinguishes installed filters from guards, skips and blocked validations" do
    source = processed_source(<<~RUBY)
      class Account
        validate :active, if: :guard
        validate :removed, :disabled
        validate :disabled, on: :checkout, except_on: :checkout
        skip_callback :validate, :removed

        def active = nil
        def guard = nil
        def removed = nil
        def disabled = nil
      end
    RUBY
    validation = validation_for(source.ast)
    active, guard, removed, disabled = source.ast.each_descendant(:def).to_a

    assert validation.named_validation?(active)
    assert_not validation.named_validation?(guard)
    assert_not validation.named_validation?(removed)
    assert_not validation.named_validation?(disabled)
  end

  test "named_validation? does not select a registered method that may have been undefined" do
    source = processed_source <<~RUBY
      class Account
        validate :check

        def check = errors.add(:name, :invalid)

        undef_method :check if validate_elsewhere?
      end
    RUBY

    assert_not validation_for(source.ast).named_validation?(source.ast.each_descendant(:def).first)
  end

  test "leaves helper parameters unresolved for opaque signatures and calls with invalid arity" do
    source = processed_source <<~RUBY
      def delegate(record, ...); end
      def validate(record, attribute); end
      validate(entry)
    RUBY
    delegate, validate, invocation = source.ast.children
    arguments = validator_class::CallArguments
    dispatch = RuboCop::Callbacksystems::ClassStructure::InstanceMethods::Dispatch.new(delegate, nil, nil)
    binding = validator_class::Binding.new(dispatch:, parameter: delegate.arguments.children.first, positional_count: 1)

    assert_empty arguments.explicit(invocation.arguments, parameters: delegate.arguments.children)
    assert_empty arguments.explicit(invocation.arguments, parameters: validate.arguments.children)
    assert_empty arguments.forwarded(binding, parameters: validate.arguments.children)
  end

  test "keeps record bindings unknown for abstract validators and anonymous arguments" do
    root = processed_source(<<~RUBY).ast
      class AbstractValidator < ActiveModel::Validator
      end

      class DeferredValidator < ActiveModel::EachValidator
        def validate(record)
          super if checks_required?(record)
        end
      end

      class PassiveValidator < ActiveModel::EachValidator
        def validate_each(*)
          nil
        end
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(root, project_index: nil)
    abstract, deferred, passive = root.children
    validator = validator_class.new([ deferred ], declarations:, each: true)

    assert_empty validator_class.new([ abstract ], declarations:, each: false).calls
    assert_empty validator_class.new([ passive ], declarations:, each: true).calls
    assert_includes validator.calls.flat_map(&:invocations).map(&:source), "super"
  end

  private
    def validation_for(model)
      declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(model, project_index: nil)
      RuboCop::Callbacksystems::Rails::ModelValidation.new([ model ], declarations:, class_chain: [ model ],
        active_record: false)
    end

    def validator_class
      RuboCop::Callbacksystems::Rails::ModelValidation::Validators::Validator
    end
end

require_relative "../../../test_helper"

class PreferDeclarativeValidationsTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::PreferDeclarativeValidations

  test "reports simple presence length format and inclusion validations" do
    assert_offense <<~RUBY, count: 4
      class Contact < ApplicationRecord
        attribute :role, :string
        validate :check_details

        private
          def check_details
            errors.add(:email, :blank) if email.blank?
            errors.add(:name, :too_long) if name.length > 40
            errors.add(:code, :invalid) unless code.match?(/A/)
            errors.add(:role, :inclusion) unless %w[guest owner].include?(role)
          end
      end
    RUBY
  end

  test "allows cross record checks unrelated methods and custom errors" do
    assert_no_offense <<~RUBY
      class Contact < ApplicationRecord
        validate :check_details

        def check_details
          errors.add(:base, :invalid) if account.suspended?
          errors.add(:email, :unavailable) if email.blank?
          errors.add(:owner, :blank) if account.owner.blank?
        end

        def form
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY
  end

  test "reports a declarative validation expressed through a reflective errors call" do
    assert_offense <<~RUBY, count: 1
      class Contact < ApplicationRecord
        public_send(:validate, :check_details)

        def check_details
          public_method(:errors).call.public_send(:add, :email, :blank) if email.blank?
          account.public_send(:errors).add(:email, :blank) if email.blank?
        end
      end
    RUBY
  end

  test "keeps manual checks for associations that may contain records marked for destruction" do
    assert_no_offense <<~RUBY, project_sources: {}
      class BaseOrder < ActiveRecord::Base
        has_many :items
      end

      class Order < BaseOrder
        accepts_nested_attributes_for :items, allow_destroy: true
        validate :check_items

        def check_items
          errors.add(:items, :blank) if items.blank?
        end
      end
    RUBY
  end

  test "recognizes minimum length and leaves unrelated conditions and singleton callbacks alone" do
    assert_offense <<~RUBY, count: 1
      class Contact < ApplicationRecord
        validate :check_details

        def check_details
          errors.add(:name, :too_short) if name.length < 3
          errors.add(:name, :too_long) if name.length > length_limit
          errors.add(:email, :invalid) unless match?(email)
          errors.add(:role, :inclusion) unless include?(role)
          errors.add(:name, :blank) if true
          if name.blank?
          end
        end

        class << self
          def check_details
            errors.add(:email, :blank) if email.blank?
          end
        end
      end

      def form
        errors.add(:email, :blank) if email.blank?
      end
    RUBY
  end

  test "recognizes standard absence and exclusion checks with matching errors" do
    assert_offense <<~RUBY, count: 2
      class Contact < ApplicationRecord
        attribute :name, :string
        validate :check_details

        def check_details
          errors.add(:alias, :present) if self.alias.present?
          errors.add(:name, :exclusion) if %w[admin root].include?(name)
          errors.add(:tag, :reserved) if %w[admin root].include?(tag)
        end
      end
    RUBY
  end

  test "preserves inclusion and exclusion checks without a proven scalar attribute" do
    source = <<~RUBY
      class Contact < ApplicationRecord
        attribute :colors, :string, array: true
        validate :check_colors

        def check_colors
          errors.add(:colors, :inclusion) unless [ :red, :blue ].include?(colors)
          errors.add(:colors, :exclusion) if [ :orange, :purple ].include?(colors)
        end
      end
    RUBY

    assert_no_offense source
    form = source.sub("class Contact < ApplicationRecord", "class Contact\n  include ActiveModel::Model")

    assert_no_offense form.sub("attribute :colors, :string, array: true", "attr_accessor :colors")
    assert_offense form.sub("attribute :colors, :string, array: true",
      "include ActiveModel::Attributes\n  attribute :colors, :string, default: 'red'"), count: 2
  end

  test "preserves inclusion checks when a concern replaces a typed attribute" do
    source = <<~RUBY
      module Freeform
        extend ActiveSupport::Concern

        included do
          attribute :colors, ActiveModel::Type::Value.new
        end
      end

      class Contact
        include ActiveModel::Model
        include ActiveModel::Attributes
        attribute :colors, :string
        include Freeform
        validate :check_colors

        def check_colors
          errors.add(:colors, :inclusion) unless [ :red, :blue ].include?(colors)
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("  include Freeform\n", ""), count: 1
  end

  test "preserves conditional checks that differ from standard validators" do
    assert_no_offense <<~RUBY
      class Contact < ApplicationRecord
        validate :check_details

        def check_details
          errors.add(:name, :blank) if name&.blank?
          errors.add(:name, :blank) if name.blank?(:strict)
          errors.add(:name, :too_long) if name.length(:characters) > 40
          errors.add(:name, :too_long) if name.length > -1
          errors.add(:code, :inclusion) unless [resolve_code].include?(code)
          errors.add(:code, :inclusion) unless %w[ US CA ].include?(code, region)
        end
      end
    RUBY
  end

  test "ignores conditional returns and methods named add on unrelated objects" do
    assert_no_offense <<~RUBY
      class Contact < ApplicationRecord
        validate :check_details

        def check_details
          return if owner.blank?
          audit.add(:email, :blank) if email.blank?
        end
      end
    RUBY
  end

  test "leaves a custom validate macro that does not provide Rails validations alone" do
    assert_no_offense <<~RUBY
      class Step
        def self.validate(name)
          @check = name
        end

        validate :check_email

        def errors = @errors ||= ActiveModel::Errors.new(self)

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY
  end

  test "leaves a validation declaration whose singleton macro can be replaced conditionally" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        if external_validation?
          def self.validate(filter)
            @workflow_check = filter
          end
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_offense source.sub("external_validation?", "false"), count: 1, project_sources: {}
  end

  test "reads effective Rails registrations through option proxies and skips" do
    offenses = assert_offense <<~RUBY, count: 1
      class Contact
        include ActiveModel::Model

        with_options on: :checkout do |validation|
          validation.validate :check_email
          validation.validate :check_name
        end
        skip_callback :validate, :check_name

        def check_email
          errors.add(:email, :blank) if email.blank?
        end

        def check_name
          errors.add(:name, :blank) if name.blank?
        end
      end
    RUBY

    assert_equal "errors.add(:email, :blank)", offenses.first.highlighted_area.source
  end

  test "leaves a model macro that replaces Rails validate without delegating" do
    assert_no_offense <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.validate(name)
          @workflow_check = name
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY
  end

  test "leaves a validation declaration whose alias points to a different macro" do
    assert_no_offense <<~RUBY, project_sources: {}
      class Contact
        include ActiveModel::Model

        class << self
          def configure_workflow(name) = @workflow_check = name
          alias validate configure_workflow
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY
  end

  test "uses the indexed superclass validate override before a subclass registration" do
    parent = <<~RUBY
      class ContactRecord
        include ActiveModel::Model

        def self.validate(name)
          @workflow_check = name
        end
      end
    RUBY
    source = <<~RUBY
      class Contact < ContactRecord
        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY
    sources = { "app/models/contact_record.rb" => parent }

    assert_no_offense source, project_sources: sources
    forwarding = sources.transform_values { it.sub("@workflow_check = name", "super") }

    assert_offense source, count: 1, project_sources: forwarding

    aliased = parent.sub("def self.validate(name)", "def self.register(name)")
      .sub(/end\n\z/, "  singleton_class.alias_method :validate, :register\nend\n")

    assert_no_offense source, project_sources: { "app/models/contact_record.rb" => aliased }
  end

  test "keeps the active validation override uncertain across unordered superclass reopenings" do
    source = <<~RUBY
      class Contact < ContactRecord
        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY
    parent = <<~RUBY
      class ContactRecord
        include ActiveModel::Model

        def self.validate(name)
          super
        end
      end
    RUBY
    reopening = <<~RUBY
      class ContactRecord
        def self.validate(name) = @workflow_check = name
      end
    RUBY
    sources = { "app/models/contact_record.rb" => parent, "lib/contact_reopening.rb" => reopening }

    assert_no_offense source, project_sources: sources

    aliased = reopening.sub("def self.validate(name) = @workflow_check = name", <<~RUBY.strip)
      def self.configure(name) = @workflow_check = name
      singleton_class.alias_method :validate, :configure
    RUBY

    assert_no_offense source, project_sources: sources.merge("lib/contact_reopening.rb" => aliased)
  end

  test "accounts for a dynamic replacement installed after a named alias" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        class << self
          def register(name) = set_callback(:validate, :before, name)
          alias validate register
          define_method(:validate) { |name| @workflow_check = name }
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY

    assert_no_offense source, project_sources: {}
    earlier = source.sub(/(    alias validate register\n)(    define_method.*\n)/, '\2\1')

    assert_offense earlier, count: 1, project_sources: {}
    assert_no_offense earlier.sub("define_method(:validate)", "define_method(:register)"), project_sources: {}
  end

  test "does not infer unchanged forwarding when a helper can modify the argument" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.validate(name, **options)
          configure(options)
          super
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY

    assert_no_offense source.sub("configure(options)", 'options[ENV.fetch("KEY")] = []')
    assert_no_offense source.sub("configure(options)", "options.replace(defaults)")
    assert_no_offense source.sub("configure(options)", "options[:on] = []; options = defaults")
    assert_no_offense source.sub("name, **options", "*options")
    assert_offense source.sub("configure(options)", "options[:on] = :create"), count: 1
  end

  test "does not assume forwarding preserves inputs when a parameter is conditionally reassigned" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.validate(name, **options)
          options = { on: [] } if disabled?
          super
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub("super", "super(name, **options)")
    assert_no_offense source.sub("options = { on: [] }", "name = :other")

    named = source.sub("**options", "on: nil").sub("options = { on: [] }", "on = []")

    assert_no_offense named
    assert_no_offense named.sub("super", "super(name, on: on)")
  end

  test "does not assume registration after a possible early return" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.validate(name)
          return if disabled?
          super
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("disabled?", "false"), count: 1
    assert_offense source.sub("return if disabled?\n    super", "result = (true && (return super(name)))"), count: 1
  end

  test "does not assume a validation context computed by an override enables its callback" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.validate(name, **options)
          options[:on] = chosen_context
          super
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("chosen_context", ":create"), count: 1
  end

  test "does not assume registration after a local proc can return from the override" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.validate(name)
          guard = proc { return if disabled? }
          guard.call
          super
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub("return if disabled?", "return")
    assert_offense source.sub("guard.call
", ""), count: 1
    assert_offense source.sub("guard = proc", "guard = lambda"), count: 1
  end

  test "keeps positional context hashes separate from keywords until Rails receives them" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.validate(name, context = {}, **options)
          super(name, context)
        end

        validate :check_email, { on: [] }

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY
    assert_no_offense source
    assert_offense source.sub("{ on: [] }", "on: []"), count: 1
    assert_offense source.sub("{ on: [] }", "{ on: :create }"), count: 1

    using_proxy = source.sub "validate :check_email, { on: [] }", <<~RUBY.chomp
      with_options(if: :ready?) { |proxy| proxy.validate :check_email, { on: [] } }
    RUBY

    assert_offense using_proxy, count: 1
  end

  test "keeps conditional nonlocal returns from a called lambda when forwarding validation" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.validate(name)
          guard = proc { return if disabled? }
          runner = -> { guard.call }
          runner.call
          super
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY
    assert_no_offense source
    assert_offense source.sub("proc { return if disabled? }", "-> { return if disabled? }"), count: 1
  end

  test "does not assume a validation alias wins over a prepended module" do
    source = <<~RUBY
      module Workflow
        def validate(name) = @workflow_check = name
      end

      class Contact
        include ActiveModel::Model

        class << self
          prepend Workflow

          def register(name) = set_callback(:validate, :before, name)
          alias validate register
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub("def validate(name) = @workflow_check = name", "define_method(:validate) {}")
    assert_offense source.sub("prepend Workflow", "include Workflow"), count: 1
    assert_offense source.sub("prepend Workflow", "other.prepend(Workflow)"), count: 1
    assert_offense source.sub("def validate(name)", "def record(name)"), count: 1
  end

  test "does not promote a validation shadowed by a possibly executed prepend" do
    source = <<~RUBY
      module Workflow
        def validate(name) = @workflow_check = name
      end

      class Contact
        include ActiveModel::Model

        class << self
          def register(name) = set_callback(:validate, :before, name)
          alias validate register
          prepend Workflow if configured?
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY

    implementation = "def validate(name) = @workflow_check = name"
    guarded_method = "if available?\n    #{implementation}\n  end"

    assert_no_offense source
    assert_no_offense source.sub(implementation, guarded_method)
    assert_offense source.sub("if configured?", "if false"), count: 1
    assert_offense source.sub("prepend Workflow if configured?", "Other.class_eval { prepend Workflow }"), count: 1
    assert_offense source.sub(implementation, "Other.class_eval { #{implementation} }"), count: 1
  end

  test "only promotes the instance method selected by the registered callback" do
    source = <<~RUBY
      module Workflow
        def check_email = true
      end

      class Contact
        include ActiveModel::Model
        prepend Workflow
        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY

    assert_no_offense source, project_sources: {}
    assert_no_offense source.sub("prepend Workflow", "prepend customization")
    assert_offense source.sub("prepend Workflow", "include Workflow"), count: 1
    assert_offense source.sub("def check_email = true", "def check_address = true"), count: 1
  end

  test "lets a validation read an attribute independently of Rails' validation reader" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model
        attr_accessor :email
        validate :check_email

        def read_attribute_for_validation(attribute)
          attribute == :email ? fallback_email : super
        end

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("def read_attribute_for_validation", "def read_raw_attribute"), count: 1
  end

  test "preserves a direct check when Rails delegates the validation reader to another record" do
    assert_no_offense <<~RUBY, project_sources: {}
      class Contact
        include ActiveModel::Model
        attr_accessor :email
        delegate :read_attribute_for_validation, to: :snapshot
        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY
  end

  test "does not change validation through a class method from a prepended concern" do
    source = <<~RUBY
      module Workflow
        extend ActiveSupport::Concern

        class_methods do
          def validate(name) = @workflow_check = name
        end
      end

      class Contact
        include ActiveModel::Model
        prepend Workflow

        class << self
          def register(name) = set_callback(:validate, :before, name)
          alias validate register
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub("class_methods do", "module ClassMethods")
    assert_offense source.sub("prepend Workflow", "include Workflow"), count: 1
    assert_offense source.sub("extend ActiveSupport::Concern", ""), count: 1
    assert_offense source.sub("prepend Workflow", "other.prepend(Workflow)"), count: 1
  end

  test "accounts for a possible return when a locally bound proc has also escaped" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.validate(name)
          guard = proc { return }
          observe(guard)
          guard.call
          super
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("guard = proc", "guard = lambda"), count: 1
  end

  test "keeps a validation wrapper that returns through a reflective callable invocation" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.validate(name)
          guard = proc { return }
          guard.public_send(:call)
          super
        end

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub("guard.public_send(:call)", "guard.public_method(:call).call")
    assert_offense source.sub("guard = proc", "guard = lambda"), count: 1
  end

  test "keeps a validation wrapper that passes a proc with a nonlocal return to another method" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.validate(name)
          invoke(proc { return })
          super
        end

        def self.invoke(handler) = handler.call

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY

    assert_no_offense source
    assert_offense source.sub("invoke(proc", "invoke(lambda"), count: 1
  end

  test "keeps a wrapper whose passed lambda invokes a nonlocal proc received through a keyword" do
    source = <<~RUBY
      class Contact
        include ActiveModel::Model

        def self.validate(name)
          stop = proc { return }
          invoke(handler: -> { stop.call })
          super
        end

        def self.invoke(handler:) = handler.call

        validate :check_email

        def check_email
          errors.add(:email, :blank) if email.blank?
        end
      end
    RUBY

    assert_no_offense source
    assert_no_offense source.sub("handler: -> { stop.call }", "**{ handler: stop }")
    assert_no_offense source.sub("handler: -> { stop.call }", "handler: stop, **opaque_options")
    assert_offense source.sub("handler: -> { stop.call }", "handler: -> { return }"), count: 1
  end
end

require "test_helper"

class RuboCop::Callbacksystems::Rails::Validation::DispatchTest < HelpersTestCase
  Site = Data.define(:owner, :statement)
  Callback = Data.define(:site, :statement, :execution_filters, :positional_arguments, :keyword_options)

  test "registrations preserves the original framework macro when there is no override" do
    assert_equal [ nil ], registrations_for("class Contact; validate :check; end")
  end

  test "registrations keeps the timing and conditions of each forwarded registration" do
    before, after = registrations_for(<<~RUBY)
      class Contact
        def self.validate(name)
          set_callback(:validate, :before, name, if: -> { false })
          set_callback(:validate, :after, name, prepend: true)
        end
        validate :check
      end
    RUBY

    assert_equal [ :validate, :before ], before.chain
    assert_not before.conditions.reaches_filter?
    assert_equal [ :validate, :after ], after.chain
    assert after.conditions.reaches_filter?
    assert_predicate after, :prepended?
  end

  test "registrations treats a filter installed inside a user block as possible" do
    registrations = registrations_for(<<~RUBY)
      class Contact
        def self.validate(name)
          within_context { set_callback(:validate, :before, name) }
        end
        validate :check
      end
    RUBY

    assert_equal 1, registrations.size
    assert_not registrations.first.certain
  end

  test "registrations binds the supplied or default filter to each form of super" do
    cases = {
      "def self.validate(*) = super" => [ :incoming ],
      "def self.validate(*) = super(*)" => [ :incoming ],
      "def self.validate(...) = super" => [ :incoming ],
      "def self.validate((name)) = super" => [ :incoming ],
      "def self.validate(*names) = (names = [:replacement]; super)" => [ :replacement ],
      "def self.validate(*names) = (names = :replacement; super)" => [ :replacement ],
      "def self.validate(*names) = (names = []; super)" => [],
      "def self.validate(*names) = super(*other_filters)" => [ nil ]
    }

    cases.each do |definition, names|
      assert_equal names, registrations_for(<<~RUBY).flat_map { it.filters.map(&:symbolic_name) }, definition
        class Contact
          #{definition}
          def self.other_filters = [:incoming]
          validate :incoming
        end
      RUBY
    end

    assert_equal [ :default_check ], registrations_for(<<~RUBY).first.filters.map(&:symbolic_name)
      class Contact
        def self.validate(name = :default_check) = super(name)
        validate
      end
    RUBY

    assert_empty registrations_for("class Contact; def self.validate(*) = super; validate; end")
  end

  private
    def registrations_for(code)
      owner = processed_source(code).ast
      declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(owner, project_index: nil)
      RuboCop::Callbacksystems::Rails::Validation::Dispatch.new(callback_for(owner), declarations:).registrations
    end

    def callback_for(owner)
      statement = owner.body.each_node(:send).find { it.method?(:validate) }
      declaration = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.new(statement)
      Callback.new \
        Site.new(owner, statement), statement, callbacks.callback_filters_for(declaration.invocation),
        declaration.positional_arguments, declaration.keyword_options
    end

    def callbacks
      @callbacks ||= Object.new.extend(RuboCop::Callbacksystems::Rails::Callbacks)
    end
end

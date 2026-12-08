require "test_helper"

class RuboCop::Callbacksystems::Rails::CallbacksTest < HelpersTestCase
  test "callback_invocation_of reads literal blocks and reflective declarations" do
    call = invocation("method(:set_callback).call(:save, :before) { normalize }")

    assert call.method?(:set_callback)
    assert call.with_block?
    assert_nil invocation("def normalize; end")
  end

  test "callback_reference_of finds a local symbol or a literal callable" do
    ast = processed_source("callback = :normalize; set_callback :save, callback, -> { audit }").ast
    _, reference, callable = ast.children.last.arguments

    assert_equal :normalize, callbacks.callback_reference_of(reference).value
    assert_predicate callbacks.callback_reference_of(callable), :block_type?
    assert_nil callbacks.callback_reference_of(nil)
  end

  test "callback_options_for combines the effective arguments of nested registrations" do
    outer = invocation("public_send(:with_options, if: :active?)")
    inner = invocation("method(:validate).call(:audit, if: :ready?)")
    options = callbacks.callback_options_for(outer, inner)

    assert_equal :ready?, options.option_for(:if).value.value
  end

  test "callback_options_for resolves a local with_options hash and retains an opaque one" do
    root = processed_source("settings = { only: :index }; with_options(settings); with_options(other)").ast
    literal, opaque = root.children.last(2).map { callbacks.callback_invocation_of(it) }

    assert_equal :index, callbacks.callback_options_for(literal).option_for(:only).value.value
    assert_not callbacks.callback_options_for(opaque).known?(:only)
  end

  test "callback_options_for reads a trailing options hash before the block argument" do
    root = processed_source(<<~RUBY).ast
      settings = { only: :show }
      before_action :audit, settings, &tracker
    RUBY
    registration = callbacks.callback_invocation_of(root.children.last)

    assert_equal :show, callbacks.callback_options_for(registration).option_for(:only).value.value
  end

  test "callback_options_for applies keyword splats and explicit keys in Ruby order" do
    root = processed_source(<<~RUBY).ast
      settings = { only: :show, unless: :ready? }
      skip_before_action :audit, **settings, only: :edit
    RUBY
    registration = callbacks.callback_invocation_of(root.children.last)
    options = callbacks.callback_options_for(registration)

    assert_equal :edit, options.option_for(:only).value.value
    assert_equal :ready?, options.option_for(:unless).value.value
  end

  test "callback_options_for keeps a splatted hash opaque after a mutation" do
    root = processed_source(<<~RUBY).ast
      settings = { only: :show }
      settings.clear
      skip_before_action :audit, **settings
    RUBY
    registration = callbacks.callback_invocation_of(root.children.last)

    assert_not callbacks.callback_options_for(registration).known?(:only)
  end

  test "callback_filters_for keeps the distinct representations of a named filter and a symbol block" do
    registration = invocation("before_action :audit, only: :show, &:audit")
    named, passed = callbacks.callback_filters_for(registration)

    assert_equal :audit, named.symbolic_name
    assert_equal :audit, passed.reference.value
    assert_not_equal named.identity, passed.identity
  end

  test "callback_filters_of drops the resolved options and keeps the block pass" do
    root = processed_source(<<~RUBY).ast
      settings = { only: :show }
      before_action :audit, settings, &tracker
    RUBY
    registration = callbacks.callback_invocation_of(root.children.last)

    assert_equal [ ":audit", "&tracker" ], callbacks.callback_filters_of(registration).map(&:source)
  end

  test "callback_filters_of expands the event timing and filter before dropping the chain" do
    root = processed_source(<<~RUBY).ast
      settings = { if: :active? }
      arguments = [ :validation, :after, :check, settings ]
      set_callback(*arguments)
    RUBY
    registration = callbacks.callback_invocation_of(root.children.last)

    assert_equal [ ":check" ], callbacks.callback_filters_of(registration).map(&:source)
    assert_equal %i[ validation after ], callbacks.callback_chain_of(registration)
    assert_equal :active?, callbacks.callback_options_for(registration).option_for(:if).value.value
  end

  test "reset_callback_event_of reads only a literal reset on self" do
    assert_equal :validate, callbacks.reset_callback_event_of(invocation("reset_callbacks :validate"))
    assert_nil callbacks.reset_callback_event_of(invocation("form.reset_callbacks :validate"))
    assert_nil callbacks.reset_callback_event_of(invocation("reset_callbacks event"))
    assert_nil callbacks.reset_callback_event_of(invocation("reset_callbacks"))
    assert_nil callbacks.reset_callback_event_of(nil)
  end

  test "reset_callback_event_of reads the effective event from a local splat" do
    ast = processed_source("events = [:validate]; reset_callbacks(*events)").ast
    registration = callbacks.callback_invocation_of(ast.children.last)

    assert_equal :validate, callbacks.reset_callback_event_of(registration)
  end

  test "reset_callback_event_of normalizes an unchanged string name" do
    ast = processed_source('event = "validate"; reset_callbacks(event)').ast
    registration = callbacks.callback_invocation_of(ast.children.last)

    assert_equal :validate, callbacks.reset_callback_event_of(registration)
  end

  test "callback_arguments_of preserves filters and options with or without an explicit timing" do
    %w[ skip_callback set_callback ].each do |method|
      explicit = invocation("#{method} :validation, :before, :check, if: :active?")
      implicit = invocation("#{method} :validation, :check, if: :active?")

      assert_equal [ ":check", "if: :active?" ], callbacks.callback_arguments_of(explicit).map(&:source)
      assert_equal callbacks.callback_arguments_of(explicit).map(&:source),
        callbacks.callback_arguments_of(implicit).map(&:source)
    end
  end

  test "callback_timing_of reads only the three callback timings" do
    explicit = invocation("set_callback :validation, :around, :check")
    implicit = invocation("set_callback :validation, :check")

    assert_equal :around, callbacks.callback_timing_of(explicit)
    assert_nil callbacks.callback_timing_of(implicit)
  end

  test "callback_chain_of returns the event and defaults to before when timing is implicit" do
    explicit = invocation("skip_callback :save, :after, :audit")
    implicit = invocation("set_callback :process_action, :audit")

    assert_equal %i[ save after ], callbacks.callback_chain_of(explicit)
    assert_equal %i[ process_action before ], callbacks.callback_chain_of(implicit)
  end

  test "callback_chain_of resolves local operands before classifying and removing the chain prefix" do
    ast = processed_source("event = :validate; order = :after; skip_callback(event, order, :check)").ast
    registration = callbacks.callback_invocation_of(ast.children.last)

    assert_equal %i[ validate after ], callbacks.callback_chain_of(registration)
    assert_equal :after, callbacks.callback_timing_of(registration)
    assert_equal [ ":check" ], callbacks.callback_arguments_of(registration).map(&:source)
    assert_equal [ ":check" ], callbacks.callback_filters_of(registration).map(&:source)
  end

  test "callback_chain_of accepts string event names while keeping the moment and filter separate" do
    registration = invocation('skip_callback "process_action", :after, :audit')

    assert_equal %i[ process_action after ], callbacks.callback_chain_of(registration)
    assert_equal [ ":audit" ], callbacks.callback_filters_of(registration).map(&:source)
  end

  test "commit_callback_on_save? honors Active Record transaction options and macro defaults" do
    destroy = invocation("after_commit :audit, on: :destroy")
    mixed = invocation("after_commit :audit, on: [ :update, context ]")
    forced = invocation("after_update_commit :audit, on: :destroy")
    manual = invocation("set_callback :commit, :after, :audit, on: :destroy")

    assert_not callbacks.commit_callback_on_save?(destroy, event: :commit,
      options: RuboCop::Callbacksystems::Hashes::KeywordOptions.new(destroy.last_argument))
    [ mixed, forced, manual ].each do |call|
      assert callbacks.commit_callback_on_save?(call, event: :commit,
        options: RuboCop::Callbacksystems::Hashes::KeywordOptions.new(call.last_argument))
    end
  end

  test "commit_callback_on_save? expands arrays of transaction actions" do
    callback = invocation("after_commit :audit, on: [*[:destroy]]")
    options = callbacks.callback_options_for(callback)

    assert_not callbacks.commit_callback_on_save?(callback, event: :commit, options:)
  end

  test "commit_callback_on_save? uses a stable local member of the actions array" do
    root = processed_source("action = :destroy; after_commit :audit, on: [action]").ast
    registration = root.children.last
    callback = callbacks.callback_invocation_of(registration)
    options = callbacks.callback_options_for(callback, through: registration)

    assert_not callbacks.commit_callback_on_save?(callback, event: :commit, options:, through: registration)
  end

  test "literal_callback_matches keeps known conditions alongside unknown ones" do
    positive = processed_source("configure(if: [-> { true }, -> { false }, :dynamic?])").ast
    negative = processed_source("configure(unless: [-> { nil }, -> { 1 }])").ast.last_argument.children.first

    assert_equal [ true, false, nil ], callbacks.literal_callback_matches(positive.last_argument.children.first)
    assert_equal [ true, false ], callbacks.literal_callback_matches(negative)
  end

  test "callback_condition_arguments_of keeps the order of array conditions and wraps a single condition" do
    array = processed_source("configure(if: [:ready?, :enabled?])").ast.last_argument.children.first
    single = processed_source("configure(unless: :paused?)").ast.last_argument.children.first

    assert_equal %i[ ready? enabled? ], callbacks.callback_condition_arguments_of(array).map(&:value)
    assert_equal [ :paused? ], callbacks.callback_condition_arguments_of(single).map(&:value)
  end

  test "callback_condition_arguments_of treats a falsey condition as an empty list" do
    %w[ nil false ].each do |value|
      pair = processed_source("configure(if: #{value})").ast.last_argument.children.first

      assert_empty callbacks.callback_condition_arguments_of(pair)
    end
  end

  test "callback_condition_arguments_of expands a known local array and keeps a used array opaque" do
    ast = processed_source(<<~RUBY).ast
      checks = [ :ready?, :enabled? ]
      configure(if: checks)
      other = [ :retired? ]
      other.clear
      configure(unless: other)
    RUBY
    first, second = ast.each_node(:send).select { it.method?(:configure) }.map { it.last_argument.children.first }

    assert_equal %i[ ready? enabled? ], callbacks.callback_condition_arguments_of(first).map(&:value)
    assert_equal [ "other" ], callbacks.callback_condition_arguments_of(second).map(&:source)
  end

  test "callback_condition_arguments_of expands the known splats inside a condition array" do
    ast = processed_source("checks = [ :ready? ]; validate(:check, if: [*checks, *runtime, :last?])").ast
    pair = ast.children.last.last_argument.children.first

    assert_equal [ ":ready?", "*runtime", ":last?" ], callbacks.callback_condition_arguments_of(pair).map(&:source)
  end

  test "callback_option_value_of resolves an unmodified local option up to registration" do
    root = processed_source("contexts = []; validate :check, on: contexts").ast
    registration = root.children.last
    pair = registration.last_argument.children.first

    assert_predicate callbacks.callback_option_value_of(pair, through: registration), :array_type?
    assert_nil callbacks.callback_option_value_of(nil)
  end

  private
    def invocation(source)
      callbacks.callback_invocation_of(processed_source(source).ast)
    end

    def callbacks
      @callbacks ||= Object.new.extend(RuboCop::Callbacksystems::Rails::Callbacks)
    end
end

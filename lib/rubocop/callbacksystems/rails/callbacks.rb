# Literal event and timing arguments shared by the Active Support callback APIs.
module RuboCop::Callbacksystems::Rails::Callbacks
  include RuboCop::Callbacksystems::Helpers

  SET_CALLBACK = :set_callback
  SKIP_CALLBACK = :skip_callback
  REGISTRATION_METHODS = [ SET_CALLBACK, SKIP_CALLBACK ]
  TIMINGS = %i[ before around after ]
  CONDITION_OPTIONS = %i[ if unless ]
  RESET_METHOD = :reset_callbacks
  OPTIONS_METHOD = :with_options

  def callback_invocation_of(statement)
    RuboCop::Callbacksystems::Methods::ReflectiveCall.of(call_of(statement))
  end

  def callback_reference_of(argument, bindings: nil)
    RuboCop::Callbacksystems::Rails::Callbacks::Filter.new(argument, bindings:).reference
  end

  def callback_options_for(*invocations, through: nil)
    entries = invocations.flat_map { callback_argument_list(it, through:).option_entries }
    RuboCop::Callbacksystems::Hashes::KeywordOptions.new(*entries)
  end

  def callback_filters_for(call, through: nil)
    callback_filters_of(call, through:).map do |argument|
      RuboCop::Callbacksystems::Rails::Callbacks::Filter.new(argument, bindings: call.argument_bindings)
    end
  end

  def callback_filters_of(call, through: nil)
    arguments = callback_argument_list(call, through:)
    filters = arguments.filter_values
    call.method?(*REGISTRATION_METHODS) ? without_callback_chain(arguments, contents: filters) : filters
  end

  def reset_callback_event_of(call, through: nil, on_target: call&.on_self?)
    if on_target && call.method?(RESET_METHOD)
      arguments = callback_argument_list(call, through:)
      event_name_of(arguments) if arguments.values.one?
    end
  end

  def callback_arguments_of(call, through: nil)
    without_callback_chain(callback_argument_list(call, through:))
  end

  def callback_timing_of(call)
    timing_in(callback_argument_list(call))
  end

  def callback_chain_of(call, through: nil)
    arguments = callback_argument_list(call, through:)
    [ event_name_of(arguments), timing_in(arguments) || :before ]
  end

  def commit_callback_on_save?(call, event:, options:, through: nil)
    if RuboCop::Callbacksystems::Rails::ActiveRecordMethods::COMMIT_CALLBACK_EVENTS.include?(event)
      actions = RuboCop::Callbacksystems::Rails::ActiveRecordMethods::COMMIT_MACRO_ACTIONS.fetch(call.operation) do
        unless call.method?(SET_CALLBACK)
          transaction_actions_of(options.option_for(:on), through:)
        end
      end
      actions.nil? || actions.intersect?(RuboCop::Callbacksystems::Rails::ActiveRecordMethods::SAVE_CALLBACK_EVENTS)
    end
  end

  def literal_callback_matches(option, through: nil)
    negated = option.key.value == :unless
    callback_condition_arguments_of(option, through:).map { predicate_matches?(it, negated:) }
  end

  def callback_condition_arguments_of(option, through: nil)
    value = callback_option_value_of(option, through:)
    value.falsey_literal? ? [] : callback_option_members(value, through:)
  end

  def callback_option_value_of(option, through: nil)
    RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(option.value, through:) if option
  end

  private
    def callback_argument_list(call, through: nil)
      RuboCop::Callbacksystems::Rails::Callbacks::Arguments.new(call, through:)
    end

    def without_callback_chain(arguments, contents: arguments.values)
      contents.drop(timing_in(arguments) ? 2 : 1)
    end

    def timing_in(arguments)
      timing = symbol_value_of(arguments.value_at(1))
      timing if TIMINGS.include?(timing)
    end

    def event_name_of(arguments)
      literal_method_name_of(arguments.value_at(0))
    end

    def transaction_actions_of(option, through:)
      if (value = callback_option_value_of(option, through:))
        members = callback_option_members(value, through:)
        members.map(&:value) if members.all?(&:sym_type?)
      end
    end

    def callback_option_members(value, through:)
      if value.array_type?
        RuboCop::Callbacksystems::Execution::PositionalSplats.new(value.children, through:).expanded.map do |member|
          RuboCop::Callbacksystems::Execution::LocalValue.resolve_stable(member, through:)
        end
      else
        [ value ]
      end
    end

    def predicate_matches?(argument, negated:)
      value = literal_callable_of(argument)&.body
      value.falsey_literal? == negated if value&.recursive_basic_literal?
    end
end

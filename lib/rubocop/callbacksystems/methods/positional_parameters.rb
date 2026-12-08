# Ruby reserves required parameters before assigning optional parameters and the rest argument.
class RuboCop::Callbacksystems::Methods::PositionalParameters
  def initialize(parameters)
    @parameters = parameters.select { it.type?(:arg, :optarg, :restarg, :mlhs) }
  end

  def bindings_for(arguments)
    supplied_by(arguments.size).zip(arguments).group_by(&:first).transform_values { it.map(&:last) }
  end

  def supplied_by(count)
    fixed = supplied_fixed(count)
    if (rest = parameters.find(&:restarg_type?))
      with_rest(fixed, rest:, count:)
    else
      fixed
    end
  end

  def destructures_single_block_input?
    case parameters.size
    when 1 then trailing_comma?(parameters.first)
    when 2 then !parameters.first.optarg_type? || !parameters.last.restarg_type?
    else parameters.many?
    end
  end

  private
    attr_reader :parameters

    def supplied_fixed(count)
      optional = parameters.select(&:optarg_type?).take([ count - required_count, 0 ].max)
      parameters.select { it.type?(:arg, :mlhs) || optional.include?(it) }.take(count)
    end

    def required_count
      parameters.count { it.type?(:arg, :mlhs) }
    end

    def with_rest(fixed, rest:, count:)
      before, after = fixed.partition { it.source_range.begin_pos < rest.source_range.begin_pos }
      before + Array.new([ count - fixed.size, 0 ].max, rest) + after
    end

    def trailing_comma?(parameter)
      arguments = parameter.parent
      if parameter.arg_type? && arguments&.args_type?
        if arguments.children.reject(&:shadowarg_type?).one?
          suffix = arguments.source_range.with(begin_pos: parameter.source_range.end_pos).source
          suffix.gsub(/#[^\n]*/, "").lstrip.start_with?(",")
        end
      end
    end
end

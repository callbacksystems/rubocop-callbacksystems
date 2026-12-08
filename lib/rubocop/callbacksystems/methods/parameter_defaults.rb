# Defaults that Ruby may evaluate when the caller leaves a parameter unsupplied.
class RuboCop::Callbacksystems::Methods::ParameterDefaults
  def initialize(parameters)
    @parameters = parameters
    @positional = RuboCop::Callbacksystems::Methods::PositionalParameters.new(parameters)
  end

  def evaluated_by(positional_count:, keywords: nil)
    supplied = positional_count ? positional.supplied_by(positional_count) : []
    parameters.filter_map do |parameter|
      parameter.default_value if omitted_default?(parameter, supplied:, keywords:)
    end
  end

  private
    attr_reader :parameters, :positional

    def omitted_default?(parameter, supplied:, keywords:)
      case parameter.type
      when :optarg then supplied.exclude?(parameter)
      when :kwoptarg then !keywords&.explicit_options_for(parameter.name)&.any?
      end
    end
end

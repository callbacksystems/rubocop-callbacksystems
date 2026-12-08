# Pairs the inherited Active Record API with the method names produced by a model's schema.
class RuboCop::Callbacksystems::Rails::ModelMethods
  attr_reader :framework

  def initialize(framework, schema:)
    @framework = framework
    @schema = schema
  end

  def possibly_defines?(name, singleton:)
    framework.possibly_defines?(RuboCop::Callbacksystems::Rails::ClassNames::ACTIVE_RECORD_BASE, name, singleton:) ||
      generated_method?(name.to_s, singleton:)
  end

  def resolves?(name)
    RuboCop::Callbacksystems::Rails::FrameworkMethods::NAMESPACES.include?(name)
  end

  private
    attr_reader :schema

    def generated_method?(name, singleton:)
      if singleton
        name.start_with?("find_by_")
      else
        attribute_methods.nil? || attribute_methods.include?(name)
      end
    end

    def attribute_methods
      return @attribute_methods if defined?(@attribute_methods)

      @attribute_methods = schema.columns&.flat_map { framework.attribute_method_names_for(it) }&.to_set
    end
end

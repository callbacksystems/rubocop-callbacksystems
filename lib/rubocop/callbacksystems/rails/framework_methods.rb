require "json"
require "open3"
require "rbconfig"

# Reads the installed Active Record API in a separate Ruby process without loading the application or its database.
class RuboCop::Callbacksystems::Rails::FrameworkMethods
  GEMS = %w[ activerecord activemodel activesupport ]
  SOURCE_GEMS = GEMS + [ "actionpack" ]
  NAMESPACES = [
    RuboCop::Callbacksystems::Rails::ClassNames::ACTIVE_RECORD_BASE, RuboCop::Callbacksystems::Rails::Concern::NAME
  ]

  class << self
    def installed
      return @installed if defined?(@installed)

      @installed = new if GEMS.all? { Gem.loaded_specs.key?(it) }
    end

    def source_path?(path)
      absolute = File.expand_path(path)
      SOURCE_GEMS.any? do |name|
        specification = Gem.loaded_specs[name]
        specification && absolute.start_with?("#{specification.full_gem_path}/")
      end
    end
  end

  def available?
    !catalog.nil?
  end

  def possibly_defines?(namespace, name, singleton:)
    catalog.fetch(namespace).fetch(singleton ? "singleton" : "instance").include?(name.to_s)
  end

  def attribute_method_names_for(attribute)
    catalog.fetch("attribute_patterns").map { |prefix, suffix| "#{prefix}#{attribute}#{suffix}" }
  end

  def source?(location)
    location.uri.start_with?(RuboCop::Cop::ProjectIndexHelp::FILE_URI_PREFIX) &&
      self.class.source_path?(location.to_file_path)
  end

  private
    INVENTORY = <<~RUBY
      require "bundler/setup"
      require "active_record"
      require "json"

      def method_names(owner)
        (owner.instance_methods | owner.private_instance_methods | owner.protected_instance_methods).sort
      end

      owners = ARGV.map { Object.const_get(it) }
      inventory = owners.to_h do |owner|
        [owner.name, { instance: method_names(owner), singleton: method_names(owner.singleton_class) }]
      end
      inventory[:attribute_patterns] = owners.first.send(:attribute_method_patterns).map do |pattern|
        [pattern.prefix, pattern.suffix]
      end
      puts JSON.generate(inventory)
    RUBY

    def catalog
      return @catalog if defined?(@catalog)

      @catalog = read_catalog
    end

    def read_catalog
      output, _, status = Open3.capture3(RbConfig.ruby, "-e", INVENTORY, *NAMESPACES)
      JSON.parse(output) if status.success?
    rescue SystemCallError, JSON::ParserError
      nil
    end
end

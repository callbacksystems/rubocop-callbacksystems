require "rbconfig"

# Includes Ruby sources from default gems that bundled dependencies require directly.
class RuboCop::Callbacksystems::ProjectIndex::LibrarySources
  REQUIRE = %r{^\s*require\s*\(?\s*['"]([a-zA-Z_][a-zA-Z_0-9/-]*)['"]}

  def initialize(bundled_paths, library: RbConfig::CONFIG.fetch("rubylibdir"))
    @bundled_paths = bundled_paths
    @library = library
    @bundled_features = bundled_paths.to_set { it.rpartition("/lib/").last.delete_suffix(".rb") }
  end

  def required_paths
    Discovery.new(bundled_paths, library:, bundled_features:).paths
  end

  private
    attr_reader :bundled_paths, :library, :bundled_features

    class Discovery
      def initialize(paths, library:, bundled_features:)
        @pending = paths.dup
        @library = library
        @seen_features = bundled_features.dup
        @found = []
        @default_features = Gem::Specification.default_stubs.to_set { it.name.tr("-", "/") }
      end

      def paths
        features_in(pending.pop).each { include_feature(it) } until pending.empty?
        found
      end

      private
        attr_reader :pending, :library, :seen_features, :found, :default_features

        def features_in(path)
          File.read(path).scan(REQUIRE).flatten
        rescue SystemCallError, ArgumentError
          []
        end

        def include_feature(feature)
          if default_feature?(feature) && seen_features.add?(feature)
            path = File.join(library, "#{feature}.rb")
            if File.file?(path)
              found << path
              pending << path
            end
          end
        end

        def default_feature?(feature)
          default_features.any? { feature == it || feature.start_with?("#{it}/") }
        end
    end
end

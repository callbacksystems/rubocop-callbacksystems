module RuboCop::Callbacksystems::ProjectIndex::Loader
  def bundled_gem_source_files
    paths = super.reject { generator_template?(it) }
    paths | RuboCop::Callbacksystems::ProjectIndex::LibrarySources.new(paths).required_paths
  end

  def build_index(paths)
    super.tap do |project_index|
      if project_index
        RuboCop::Callbacksystems::ProjectIndex::Coverage.register(project_index, paths:)
      end
    end
  end

  private
    def generator_template?(path)
      if path.match?(%r{(?:\A|/)generators/.*/templates/})
        source = File.read(path)
        source.include?("<%") && Prism.parse(source).failure?
      end
    rescue SystemCallError
      false
    end
end

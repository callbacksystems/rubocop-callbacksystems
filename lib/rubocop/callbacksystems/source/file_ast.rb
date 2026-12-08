module RuboCop::Callbacksystems::Source::FileAst
  extend self

  def ast(path, ruby_version:, project_index: nil)
    processed_source(path, ruby_version:, project_index:)&.ast
  end

  def processed_source(path, ruby_version:, project_index: nil)
    return unless path

    source = indexed_revision(path, project_index:) || File.read(path)
    RuboCop::AST::ProcessedSource.new(source, ruby_version, path)
  rescue SystemCallError, EncodingError
    nil
  end

  private
    def indexed_revision(path, project_index:)
      if project_index
        RuboCop::Callbacksystems::ProjectIndex::Freshness.source_for(project_index, path)&.then do |source|
          source.dup.force_encoding(Encoding::UTF_8)
        end
      end
    end
end

# Gives an editor buffer a Ruby graph without changing the project's shared disk index.
class RuboCop::Callbacksystems::ProjectIndex::SourceView
  class << self
    def for(project_index, source:)
      LOCK.synchronize do
        generation = RuboCop::Callbacksystems::ProjectIndex::Freshness.generation(project_index)
        unless VIEWS[source]&.current_for?(project_index, generation:)
          VIEWS[source] = View.new(project_index, generation, new(project_index, source:).graph)
        end
        VIEWS[source].graph
      end
    end

    private
      LOCK = Mutex.new
      VIEWS = ObjectSpace::WeakKeyMap.new
  end

  def initialize(project_index, source:)
    @project_index = project_index
    @source = source
    @file = RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(source.file_path)
  end

  def graph
    if source.valid_syntax?
      index = Rubydex::Graph.new
      index.index_all(disk_files.map(&:path))
      revisions.each { |document, contents| index.index_source(document.uri, document.source(contents:), "ruby") }
      index.resolve
      register_view(index) if known_files_preserved_in?(index)
    end
  rescue Rubydex::Error, SystemCallError, EncodingError, Parser::UnknownEncodingInMagicComment
    nil
  end

  private
    attr_reader :project_index, :source, :file

    def disk_files
      files.reject { revisions.key?(it) }
    end

    def files
      @files ||= RuboCop::Callbacksystems::ProjectIndex::SourceFile.indexed_in(project_index).add(file)
    end

    def revisions
      @revisions ||= files.each_with_object({ file => source.raw_source }) do |document, contents|
        unless document.eql?(file)
          if (revision = RuboCop::Callbacksystems::ProjectIndex::Freshness.source_for(project_index, document.path))
            contents[document] = revision
          end
        end
      end
    end

    def known_files_preserved_in?(index)
      RuboCop::Callbacksystems::ProjectIndex::Coverage.new(index, paths: files.map(&:path)).complete?
    end

    def register_view(index)
      RuboCop::Callbacksystems::ProjectIndex::Coverage.register_view(index, based_on: project_index, files:)
      RuboCop::Callbacksystems::ProjectIndex::Freshness.register_source_view(index, revisions:)
      index
    end

    class View < Data.define(:project_index, :generation, :graph)
      def current_for?(index, generation:)
        project_index.equal?(index) && self.generation == generation
      end
    end
end

require "uri"

class RuboCop::Callbacksystems::ProjectIndex::SourceFile
  attr_reader :path

  delegate :hash, to: :identity

  class << self
    def indexed_in(project_index)
      project_index.documents.filter_map do |document|
        if document.uri.start_with?(RuboCop::Cop::ProjectIndexHelp::FILE_URI_PREFIX)
          for_document(document)
        end
      end.to_set
    end

    def for_document(document)
      Rubydex::Location.new(uri: document.uri, start_line: 0, start_column: 0, end_line: 0, end_column: 0)
        .then { new(it.to_file_path) }
    end
  end

  def initialize(path)
    @path = canonical_path_of(path.to_s)
    @windows = Gem.win_platform?
  end

  def eql?(other)
    other.is_a?(self.class) && identity == other.identity
  end

  def source(contents: File.binread(path))
    Parser::Source::Buffer.new(path, source: contents.dup.force_encoding(Encoding::UTF_8)).source.encode(Encoding::UTF_8)
  end

  def uri
    "file://#{URI::DEFAULT_PARSER.escape(uri_path)}"
  end

  protected
    def identity
      @identity ||= normalized_path.then { windows ? it.downcase : it }
    end

  private
    attr_reader :windows

    def canonical_path_of(path)
      File.realpath(path)
    rescue SystemCallError
      File.expand_path(path)
    end

    def normalized_path
      @normalized_path ||= path.tr("\\", "/")
    end

    def uri_path
      if windows && !normalized_path.start_with?("/")
        "/#{normalized_path}"
      else
        normalized_path
      end
    end
end

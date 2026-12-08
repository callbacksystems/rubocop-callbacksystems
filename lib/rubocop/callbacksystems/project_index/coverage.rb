class RuboCop::Callbacksystems::ProjectIndex::Coverage
  attr_reader :expected_files

  class << self
    def register(project_index, paths:)
      coverage = new(project_index, paths:)
      LOCK.synchronize { RECORDS[project_index] = Record.new(coverage.expected_files, coverage.complete?) }
    rescue
      LOCK.synchronize { RECORDS.delete(project_index) }
    end

    def register_view(project_index, based_on:, files:)
      LOCK.synchronize do
        if (basis = RECORDS[based_on])
          expected = (basis.expected_files | files).freeze
          RECORDS[project_index] = Record.new(expected, expected == files)
        end
      end
    end

    def complete?(project_index)
      LOCK.synchronize { RECORDS[project_index]&.complete? || false }
    end

    private
      LOCK = Mutex.new
      RECORDS = ObjectSpace::WeakKeyMap.new
      Record = Data.define(:expected_files, :complete?)
  end

  def initialize(project_index, paths:)
    @project_index = project_index
    @expected_files = paths.to_set { RuboCop::Callbacksystems::ProjectIndex::SourceFile.new(it) }.freeze
    @complete = missing_files.empty? || (supplemented? && indexed_files == expected_files)
  end

  def complete?
    complete
  end

  private
    attr_reader :project_index, :complete

    def missing_files
      @missing_files ||= expected_files - indexed_files
    end

    def indexed_files
      RuboCop::Callbacksystems::ProjectIndex::SourceFile.indexed_in(project_index)
    end

    def supplemented?
      missing_files.map { index_file(it) }.all?.tap { project_index.resolve }
    rescue
      false
    end

    def index_file(file)
      project_index.index_source(file.uri, file.source, "ruby")
      true
    rescue
      false
    end
end

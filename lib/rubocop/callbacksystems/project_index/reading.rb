require "digest"

class RuboCop::Callbacksystems::ProjectIndex::Reading
  extend RuboCop::Callbacksystems::ProjectIndex::Cache

  def initialize(project_index)
    @project_index = project_index
  end

  def checksum
    @checksum ||= DocumentsChecksum.new(project_index).to_s
  end

  def complete?
    return @complete if defined?(@complete)

    @complete = RuboCop::Callbacksystems::ProjectIndex::Coverage.complete?(project_index) &&
      !RuboCop::Callbacksystems::ProjectIndex::Diagnostics.for(project_index).any_named?("ParseError")
  end

  private
    attr_reader :project_index

    class DocumentsChecksum
      def initialize(project_index)
        @project_index = project_index
      end

      def to_s
        Digest::SHA256.new.tap do |digest|
          digest << RuboCop::Callbacksystems::ProjectIndex::Coverage.complete?(project_index).to_s << "\0"
          documents.each do |document|
            digest << document.uri << "\0" << checksum_for(document) << "\0"
          end
        end.hexdigest
      end

      private
        attr_reader :project_index

        def documents
          project_index.documents.select { it.uri.start_with?(RuboCop::Cop::ProjectIndexHelp::FILE_URI_PREFIX) }
            .sort_by(&:uri)
        end

        def checksum_for(document)
          Digest::SHA256.file(path_for(document)).hexdigest
        rescue SystemCallError => error
          error.class.name
        end

        def path_for(document)
          RuboCop::Callbacksystems::ProjectIndex::SourceFile.for_document(document).path
        end
    end
end

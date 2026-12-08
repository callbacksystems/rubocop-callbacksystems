require "digest"
require "rubocop/rails/schema_loader/schema"

# Treats every column in the project's checked-in Ruby schemas as a possible model attribute.
class RuboCop::Callbacksystems::Rails::ModelSchema
  extend RuboCop::Callbacksystems::ProjectIndex::Cache
  include RuboCop::Callbacksystems::Helpers

  MODEL_PATH = %r{\A(.+)/app/models/}

  def initialize(project_index)
    @project_index = project_index
  end

  def columns
    return @columns if defined?(@columns)

    @columns = schema_columns
  end

  def checksum
    @checksum ||= Digest::SHA256.hexdigest(schema_paths.flat_map { [ it, checksum_of(it) ] }.join("\0"))
  end

  private
    attr_reader :project_index

    def schema_columns
      if schema_paths.any? && model_roots.all? { ruby_schema_at?(it) }
        dumps = schema_paths.map { columns_in(it) }
        dumps.flatten.to_set if dumps.all?
      end
    rescue SystemCallError, ArgumentError, NoMethodError, RuntimeError
      nil
    end

    def schema_paths
      @schema_paths ||= model_roots.flat_map do |root|
        Dir.glob(File.join(root, "db", "{schema.rb,*_schema.rb,*structure.sql}"))
      end.sort
    end

    def model_roots
      @model_roots ||= project_index.documents.filter_map do |document|
        if document.uri.start_with?(RuboCop::Cop::ProjectIndexHelp::FILE_URI_PREFIX) && document.uri.match?(MODEL_PATH)
          RuboCop::Callbacksystems::ProjectIndex::SourceFile.for_document(document).path.tr("\\", "/")[MODEL_PATH, 1]
        end
      end.uniq
    end

    def ruby_schema_at?(root)
      File.file?(File.join(root, "db/schema.rb")) && Dir.glob(File.join(root, "db", "*structure.sql")).empty?
    end

    def columns_in(path)
      ast = RuboCop::Callbacksystems::Source::FileAst.ast(path, ruby_version: RUBY_VERSION.to_f)
      if schema_dump?(ast)
        RuboCop::Rails::SchemaLoader::Schema.new(ast).tables.flat_map do |table|
          table.columns.flat_map { column_names_of(it) }
        end
      end
    end

    def schema_dump?(node)
      node&.block_type? && node.method?(:define) &&
        versioned_rails_class_name_of(node.receiver) == RuboCop::Callbacksystems::Rails::ClassNames::ACTIVE_RECORD_SCHEMA
    end

    def column_names_of(column)
      if %i[ references belongs_to ].include?(column.type)
        [ "#{column.name}_id", "#{column.name}_type" ]
      else
        [ column.name ]
      end
    end

    def checksum_of(path)
      Digest::SHA256.file(path).hexdigest
    rescue SystemCallError
      path
    end
end

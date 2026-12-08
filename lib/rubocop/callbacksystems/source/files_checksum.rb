require "digest"

module RuboCop::Callbacksystems::Source::FilesChecksum
  extend self

  def for(patterns, root: Dir.pwd, include_contents: true)
    directory = File.expand_path(root)
    paths = Array(patterns).flat_map { Dir.glob(File.join(directory, it)) }
    Contents.new(paths, root: directory, include_contents:).checksum
  end

  def for_paths(paths)
    Contents.new(paths, root: Dir.pwd, include_contents: true).checksum
  end

  private
    class Contents
      def initialize(paths, root:, include_contents:)
        @paths = paths
        @root = root
        @include_contents = include_contents
      end

      def checksum
        files = paths.select { File.file?(it) }.uniq.sort
        Digest::SHA256.new.tap { |digest| files.each { append(it, to: digest) } }.hexdigest
      end

      private
        attr_reader :paths, :root, :include_contents

        def append(path, to:)
          to << relative_path_for(path) << "\0"
          to.file(path) if include_contents?
          to << "\0"
        end

        def relative_path_for(path)
          path.delete_prefix("#{root}/")
        end

        def include_contents?
          include_contents
        end
    end
end

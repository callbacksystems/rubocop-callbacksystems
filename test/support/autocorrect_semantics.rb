require "fileutils"
require "open3"
require "stringio"
require "tmpdir"

class AutocorrectSemantics
  class << self
    def for_file(cop_class, project, file:, dependencies:, entry: file)
      execution = RubyFile.new(project, file:, dependencies:, entry:)
      new(execution.investigation_for(cop_class), source: execution.source, execution:)
    end
  end

  def initialize(investigation, source:, execution:)
    @investigation = investigation
    @source = source
    @execution = execution
  end

  def failure(expected:, observation: nil)
    if disposition != expected
      "Expected #{expected}, received #{disposition} with #{investigation.offenses.map(&:status).inspect}."
    elsif observation && original_result != observation
      "Expected the original program to produce #{observation.inspect}, received #{original_result.inspect}."
    elsif original_result != corrected_result
      "Changed runtime behavior.\nOriginal #{original_result.inspect}\nCorrected #{corrected_result.inspect}"
    end
  end

  private
    attr_reader :investigation, :source, :execution

    def disposition
      if investigation.offenses.empty?
        :no_offense
      elsif corrected_source != source
        :corrected
      elsif investigation.offenses.all? { it.status == :unsupported }
        :uncorrectable
      else
        :unapplied
      end
    end

    def corrected_source
      @corrected_source ||= investigation.corrected_source
    end

    def original_result
      results.first
    end

    def results
      @results ||= execution.results_for(source, corrected: corrected_source)
    end

    def corrected_result
      results.last
    end

    class Evaluation
      Result = Data.define(:value, :output, :error)

      def results_for(source, corrected:)
        [ source, corrected ].map { result(it) }
      end

      private
        def result(source)
          previous_output = $stdout
          output = StringIO.new
          $stdout = output

          Result.new(Module.new.module_eval(source, "(autocorrect scenario)", 1), output.string, nil)
        rescue => error
          Result.new(nil, output.string, [ error.class.name, error.message ])
        ensure
          $stdout = previous_output
        end
    end

    class RubyFile
      Result = Data.define(:exit_code, :output, :error)

      def initialize(project, file:, dependencies:, entry:)
        @project = project
        @file = file
        @dependencies = dependencies
        @entry = entry
      end

      def investigation_for(cop_class)
        CopTestCase::CopInvestigation.new(cop_class, source, path, nil, project_index)
      end

      def source
        @source ||= File.binread(path)
      end

      def results_for(source, corrected:)
        Dir.mktmpdir do |directory|
          sandbox = File.join(directory, "project")
          [ source, corrected ].map { result(it, sandbox:) }
        end
      end

      private
        attr_reader :project, :file, :dependencies, :entry

        def path
          project.path_of(file)
        end

        def project_index
          RuboCop::ProjectIndexLoader.build_index([ path, *dependencies ]) ||
            raise("Failed to index the fixtures for #{file}.")
        end

        def result(source, sandbox:)
          FileUtils.rm_rf sandbox
          FileUtils.cp_r project.path, sandbox
          File.binwrite(source_path_in(sandbox), source)
          output, error, status = Open3.capture3(RbConfig.ruby, entry, chdir: sandbox)

          Result.new(status.exitstatus || -status.termsig, output, error)
        end

        def source_path_in(sandbox)
          target = File.realpath(File.join(sandbox, file))
          if target.start_with?("#{File.realpath(sandbox)}/")
            target
          else
            raise "The fixture source must resolve inside its copied project."
          end
        end
    end
end

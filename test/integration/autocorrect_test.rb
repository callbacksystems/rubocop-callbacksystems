require "test_helper"

class AutocorrectIntegrationTest < ActiveSupport::TestCase
  include TemporaryProject

  setup do
    create_file ".rubocop.yml", <<~YAML
      plugins:
        - rubocop-callbacksystems

      AllCops:
        NewCops: enable
        SuggestExtensions: false
    YAML
    @source = create_file "example.rb", <<~RUBY
      class Example
        attr_reader :record
        def name; end
        private
          delegate :title, to: :record
      end
      class Marker; end
    RUBY
  end

  test "safe mode corrects only safe cops" do
    _output, error, _status = autocorrect(@source, "-a")

    assert_empty error
    assert_equal safely_corrected_source, File.binread(@source)
  end

  test "all mode corrects safe and unsafe cops together" do
    output, error, status = autocorrect(@source, "-A")

    assert_predicate status, :success?, "#{output}\n#{error}"
    assert_equal fully_corrected_source, File.binread(@source)
  end

  test "all mode reaches a fixed point" do
    first_output, first_error, first_status = autocorrect(@source, "-A")
    corrected = File.binread(@source)
    second_output, second_error, second_status = autocorrect(@source, "-A")

    assert_predicate first_status, :success?, "#{first_output}\n#{first_error}"
    assert_predicate second_status, :success?, "#{second_output}\n#{second_error}"
    assert_equal corrected, File.binread(@source)
  end

  test "falls back to Ruby 4.0 and detects Ruby 4.1 in either installation mode" do
    file = create_file("dispatch.rb", "def dispatch(value,)\n  value\nend\n")
    options = [ "--only", "Lint/Syntax", "--cache", "false", file ]
    output, error, status = rubocop.run(*options)

    assert_equal 1, status.exitstatus, error
    assert_includes output, "Using Ruby 4.0 parser"

    create_file ".ruby-version", "4.1.0\n"
    output, error, status = rubocop.run(*options)

    assert_predicate status, :success?, "#{output}\n#{error}"

    create_file ".rubocop.yml", "inherit_gem: { rubocop-callbacksystems: rubocop.yml }"
    output, error, status = rubocop.run(*options)

    assert_predicate status, :success?, "#{output}\n#{error}"
  end

  test "a correction does not leave project-index diagnostics one run behind" do
    source = create_file "lib/container.rb", <<~RUBY
      class Container
        VALUE = 1
        def process
          Worker.new.run
          nil
        end

        private
          class Worker
            def run
            end

            private
              def unused
              end
          end
      end
    RUBY

    output, error, _status = rubocop.run \
      "--config", project.path_of(".rubocop.yml"),
      "--only", project_index_cops,
      "--cache", "false",
      "-a",
      source

    assert_empty error
    second_output, second_error, _second_status = rubocop.run \
      "--config", project.path_of(".rubocop.yml"),
      "--only", project_index_cops,
      "--cache", "false",
      source

    assert_empty second_error
    assert_includes second_output, "Callbacksystems/UnusedPrivateMethodInNestedClass"
    assert_includes output, "Callbacksystems/UnusedPrivateMethodInNestedClass"
  end

  test "class method sections converge with declaration and method invocation ordering" do
    source = create_file "ordered.rb", <<~RUBY
      class Ordered
        def finish
          :done
        end

        def start
          finish
        end

        class << self
          def build
            new
          end
        end

        VALUE = 42
      end
    RUBY
    cops = "Callbacksystems/BodyOrder,Callbacksystems/MethodInvocationOrder"
    output, error, status = rubocop.run "-A", "--only", cops, "--cache", "false", source
    corrected = <<~RUBY
      class Ordered
        VALUE = 42

        class << self
          def build
            new
          end
        end

        def start
          finish
        end

        def finish
          :done
        end
      end
    RUBY

    assert_predicate status, :success?, "#{output}\n#{error}"
    assert_equal corrected, File.read(source)
  end

  private
    def autocorrect(source, mode)
      rubocop.run \
        "--config", project.path_of(".rubocop.yml"),
        "--only", correcting_cops,
        "--cache", "false",
        mode,
        source
    end

    def rubocop
      @rubocop ||= RuboCopCommand.new(project)
    end

    def correcting_cops
      %w[
        Callbacksystems/DelegateRequiresPrivateOption
        Callbacksystems/EmptyLineBeforeMethod
        Callbacksystems/ExpandedEmptyClassOrModule
      ].join(",")
    end

    def safely_corrected_source
      <<~RUBY
        class Example
          attr_reader :record

          def name; end
          private
            delegate :title, to: :record
        end
        class Marker
        end
      RUBY
    end

    def fully_corrected_source
      <<~RUBY
        class Example
          attr_reader :record

          def name; end
          private
            delegate :title, to: :record, private: true
        end
        class Marker
        end
      RUBY
    end

    def project_index_cops
      %w[
        Callbacksystems/EmptyLineBeforeMethod
        Callbacksystems/UnusedPrivateMethodInNestedClass
      ].join(",")
    end
end

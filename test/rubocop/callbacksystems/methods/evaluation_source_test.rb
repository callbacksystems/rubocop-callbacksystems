require "test_helper"

class RuboCop::Callbacksystems::Methods::EvaluationSourceTest < HelpersTestCase
  include TemporaryProject

  test "source reads literal Ruby input and declines computed input" do
    assert_equal "def publish; end", evaluated_source("Target.send(:class_eval, 'def publish; end')")
    assert_nil evaluated_source("Target.class_eval(generated_code)")
  end

  test "source reads a literal file compiled by RubyVM" do
    create_file("fixture.rb", "def publish; end")
    source = 'RubyVM::InstructionSequence.compile_file(File.expand_path("../fixture.rb", __FILE__)).eval'
    path = create_file("loader.rb", source)

    assert_equal "def publish; end", evaluated_source(source, path:)
    assert_nil evaluated_source(source.sub("fixture.rb", "missing.rb"), path:)
  end

  test "source leaves an unresolved path or unrecognized compiler opaque" do
    assert_nil evaluated_source("RubyVM::InstructionSequence.compile_file(path).eval")
    assert_nil evaluated_source('Compiler.compile_file(File.expand_path("fixture.rb", __FILE__)).eval')
    assert_nil evaluated_source("RubyVM::InstructionSequence.compile_file(File.expand_path(path, __FILE__)).eval")
    source = 'RubyVM::InstructionSequence.compile_file(File.expand_path("fixture.rb", directory)).eval'

    assert_nil evaluated_source(source)
  end

  test "source requires both the literal path and an anchored base directory" do
    assert_nil evaluated_source("eval")
    assert_nil evaluated_source("RubyVM::InstructionSequence.compile_file.eval")
    assert_nil evaluated_source("RubyVM::InstructionSequence.compile_file(File.expand_path).eval")
    assert_nil evaluated_source('RubyVM::InstructionSequence.compile_file(File.expand_path("fixture.rb")).eval')
  end

  private
    def evaluated_source(source, path: "example.rb")
      node = RuboCop::AST::ProcessedSource.new(source, RUBY_VERSION.to_f, path).ast

      RuboCop::Callbacksystems::Methods::EvaluationSource.new(node).source
    end
end

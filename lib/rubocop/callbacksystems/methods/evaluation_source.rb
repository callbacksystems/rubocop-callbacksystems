# Finds the Ruby input of evaluation calls whose source is already visible on disk or in the AST.
class RuboCop::Callbacksystems::Methods::EvaluationSource
  include RuboCop::Callbacksystems::Helpers

  COMPILERS = %i[ compile_file compile_file_prism ]

  def initialize(node, &source_reader)
    @node = node
    @call = RuboCop::Callbacksystems::Methods::ReflectiveCall.new(node)
    @source_reader = source_reader || File.method(:read)
  end

  def source
    argument = call.first_argument
    if argument&.str_type?
      argument.value
    elsif literal_compiled_file?
      source_reader.call(compiled_file_path)
    end
  rescue SystemCallError, EncodingError
    nil
  end

  private
    attr_reader :node, :call, :source_reader

    def literal_compiled_file?
      call.operation == :eval && call.arguments.empty? && instruction_sequence_compiler? && file_expression?
    end

    def instruction_sequence_compiler?
      compiler&.call_type? && COMPILERS.include?(compiler.method_name) &&
        unrooted_constant_name_of(compiler.receiver) == "RubyVM::InstructionSequence"
    end

    def compiler
      node.receiver
    end

    def file_expression?
      file = compiler.first_argument
      expands_path?(file) && file.first_argument&.str_type? && file.arguments.second&.source == "__FILE__"
    end

    def expands_path?(file)
      file&.call_type? && file.method?(:expand_path) && unrooted_constant_name_of(file.receiver) == "File"
    end

    def compiled_file_path
      File.expand_path(compiler.first_argument.first_argument.value, node.source_range.source_buffer.name)
    end
end

# The method names one class-body statement defines. A missing result means the statement does define methods, but their
# complete names cannot be proven without executing the file.
class RuboCop::Callbacksystems::Methods::StatementDefinitions
  include RuboCop::Callbacksystems::Helpers

  class << self
    def accessor_names_of(invocation)
      if invocation.arguments.all? { it.type?(:sym, :str) }
        readers = invocation.arguments.to_set { it.value.to_sym }

        if invocation.method?(:attr_reader)
          readers
        else
          writers = readers.to_set { :"#{it}=" }
          invocation.method?(:attr_writer) ? writers : readers | writers
        end
      end
    end
  end

  def initialize(statement)
    @statement = statement
  end

  def names
    @names ||= explicit_definition_names || macro_definition_names
  end

  private
    attr_reader :statement

    def explicit_definition_names
      Set[statement.method_name] if statement.type?(:def, :defs)
    end

    def macro_definition_names
      if delegate_macro?(macro)
        RuboCop::Callbacksystems::Methods::DelegateMacro.new(macro).defined_method_names&.to_set
      elsif scope_macro?
        scope_names
      elsif ruby_accessor_macro?
        self.class.accessor_names_of(macro)
      elsif attribute_macro?(macro) || association_macro?(macro)
        nil
      else
        Set.new
      end
    end

    def macro
      @macro ||= call_of(statement)
    end

    def scope_macro?
      bare_send?(macro) && macro.method?(RuboCop::Callbacksystems::Rails::ActiveRecordMethods::SCOPE_MACRO)
    end

    def scope_names
      name = macro.first_argument

      name&.type?(:sym, :str) ? Set[name.value.to_sym] : nil
    end

    def ruby_accessor_macro?
      bare_send?(macro) && RuboCop::Callbacksystems::Methods::Macros::ACCESSORS.include?(macro.method_name)
    end
end

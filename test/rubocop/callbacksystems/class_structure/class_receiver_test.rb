require "test_helper"

class RuboCop::Callbacksystems::ClassStructure::ClassReceiverTest < HelpersTestCase
  test "name uses local declarations and falls back to the spelling of an external constant" do
    ast = processed_source("module Admin; class Order; end; Order; ::ActiveRecord::Base; nil; end").ast
    _, local, external, other = ast.body.children
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)

    assert_equal "Admin::Order", target_for(local, at: local, declarations:).name
    assert_equal "ActiveRecord::Base", target_for(external, at: external, declarations:).name
    assert_nil target_for(other, at: other, declarations:).name
    assert_equal "Admin", target_for(nil, at: local, declarations:).name
  end

  test "definitions finds the class of a captured self and the class opened by an evaluator" do
    ast = processed_source(<<~RUBY).ast
      class Order
        receiver = self
        Object.new.instance_eval { receiver.define_method(:check) {} }
      end

      Order.class_eval { def check = true }
    RUBY
    owner, evaluation = ast.children
    read = owner.each_descendant(:lvar).first
    captured = RuboCop::Callbacksystems::Execution::LocalValue.resolve(read)
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)

    assert_equal [ owner ], target_for(captured, at: read, declarations:).definitions
    assert_equal [ owner ], target_for(nil, at: evaluation.body, declarations:).definitions
  end

  test "definitions leaves singleton scopes, methods, unknown blocks and top level self alone" do
    ast = processed_source(<<~RUBY).ast
      class Order
        class << self
          def check = true
        end

        def find
          inspect_self
        end

        service.configure { inspect_self }
      end
      inspect_self
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)
    nodes = ast.each_node(:send).select { it.method?(:inspect_self) } + [ ast.each_node(:def).first ]

    assert nodes.all? { target_for(nil, at: it, declarations:).definitions.empty? }
  end

  test "instance_definition_owners distinguishes class and instance evaluation" do
    ast = processed_source(<<~RUBY).ast
      class Order
      end

      Order.class_eval { def check = true }
      Order.instance_eval { def check = true }
    RUBY
    owner, class_evaluation, instance_evaluation = ast.children
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)
    instance_receiver = target_for(nil, at: instance_evaluation.body, declarations:)

    assert_equal [ owner ], target_for(nil, at: class_evaluation.body, declarations:).instance_definition_owners
    assert_equal [ owner ], instance_receiver.definitions
    assert_empty instance_receiver.instance_definition_owners
  end

  private
    def target_for(reference, at:, declarations:)
      RuboCop::Callbacksystems::ClassStructure::ClassReceiver.new(reference, at:, declarations:)
    end
end

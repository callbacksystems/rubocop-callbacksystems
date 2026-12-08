require "test_helper"

class RuboCop::Callbacksystems::Execution::ParameterUsesTest < HelpersTestCase
  test "to_a reads the parameter before the observation and skips shadowed names" do
    definition = processed_source(<<~RUBY).ast
      def register(**options)
        inspect_options(options)
        items.each { |options| ignore(options) }
        def nested(options) = ignore(options)
        super
        ignore(options)
      end
    RUBY
    forwarding = definition.body.each_child_node(:zsuper).first
    parameter = definition.arguments.children.first
    uses = RuboCop::Callbacksystems::Execution::ParameterUses.new(parameter, before: forwarding)

    assert_equal [ :inspect_options ], uses.to_a.map { it.parent.method_name }
  end

  test "references? recognizes the same binding even after it has been reassigned" do
    definition = processed_source("def register(options); options = {}; relay(options); end").ast
    call = definition.body.children.last
    parameter = definition.arguments.children.first
    uses = RuboCop::Callbacksystems::Execution::ParameterUses.new(parameter, before: call)

    assert uses.references?(call.first_argument)
    assert_not uses.references?(call)
  end

  test "possibly_reassigned? recognizes a conditional write and ignores anonymous forwarding" do
    definition = processed_source("def register(*, **options); options = {} if enabled?; super; end").ast
    forwarding = definition.body.children.last
    rest, keywords = definition.arguments.children
    uses = RuboCop::Callbacksystems::Execution::ParameterUses

    assert uses.new(keywords, before: forwarding).possibly_reassigned?
    assert_not uses.new(rest, before: forwarding).possibly_reassigned?
  end

  test "unconditional? distinguishes direct uses from conditional ones" do
    definition = processed_source("def register(*names); names.clear; names.reverse! if enabled?; super; end").ast
    direct, guarded, forwarding = definition.body.child_nodes
    parameter = definition.arguments.children.first
    uses = RuboCop::Callbacksystems::Execution::ParameterUses.new(parameter, before: forwarding)

    assert uses.unconditional?(direct)
    assert_not uses.unconditional?(guarded.if_branch)
  end
end

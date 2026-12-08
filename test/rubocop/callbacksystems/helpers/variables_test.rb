require "test_helper"

class RuboCop::Callbacksystems::Helpers::VariablesTest < HelpersTestCase
  test "literal_callable_of reads a direct or forwarded callable and leaves symbolic blocks alone" do
    literal = processed_source("-> { work }").ast
    forwarded = processed_source("register(&proc { work })").ast.first_argument
    symbolic = processed_source("register(&:work)").ast.first_argument

    assert_same literal, Helpers.literal_callable_of(literal)
    assert_same forwarded.children.first, Helpers.literal_callable_of(forwarded)
    assert_nil Helpers.literal_callable_of(symbolic)
  end

  test "deferred_callable_block? recognizes Kernel callables and Proc construction" do
    sources = [ "-> { work }", "lambda { work }", "proc { work }", "Kernel.proc { work }", "Proc.new { work }" ]

    assert sources.all? { Helpers.deferred_callable_block?(processed_source(it).ast) }
  end

  test "deferred_callable_block? rejects an ordinary block or namespaced lookalikes" do
    sources = [
      "items.each { work }", "factory.proc { work }", "Foo::Kernel.lambda { work }", "Foo::Proc.new { work }"
    ]

    assert sources.none? { Helpers.deferred_callable_block?(processed_source(it).ast) }
  end

  test "deferred_callable_block? recognizes reflective proc construction without treating lambda as reflective" do
    deferred = [ "Kernel.public_send(:proc) { work }", "Proc.public_method(:new).call { work }",
      "send(:proc) { work }" ]
    other = [ "Kernel.public_send(:lambda) { work }", "Other::Kernel.public_send(:proc) { work }",
      "public_send(:proc) { work }" ]

    assert deferred.all? { Helpers.deferred_callable_block?(processed_source(it).ast) }
    assert other.none? { Helpers.deferred_callable_block?(processed_source(it).ast) }
  end

  test "deferred_callable_block? distinguishes lexical constructor names from the Ruby core constants" do
    root = processed_source(<<~RUBY).ast
      module Streaming
        module Kernel; end
        Proc = StreamingConstructor

        Kernel.public_send(:proc) { work }
        Proc.public_send(:new) { work }
        ::Kernel.public_send(:proc) { work }
      end
    RUBY
    shadowed_kernel, shadowed_proc, core = root.each_descendant(:block).to_a

    assert_not Helpers.deferred_callable_block?(shadowed_kernel)
    assert_not Helpers.deferred_callable_block?(shadowed_proc)
    assert Helpers.deferred_callable_block?(core)
  end

  test "method_definition_block? recognizes instance and singleton method definitions" do
    assert Helpers.method_definition_block?(processed_source("define_method(:run) { work }").ast)
    assert Helpers.method_definition_block?(processed_source("object.define_singleton_method(:run) { work }").ast)
    assert_not Helpers.method_definition_block?(processed_source("items.each { work }").ast)
  end

  test "block_body_contains? distinguishes the body from the send and other statements" do
    ast = processed_source("register(key) { work }; cleanup").ast
    block, cleanup = ast.children

    assert Helpers.block_body_contains?(block, block.body)
    assert_not Helpers.block_body_contains?(block, block.send_node.first_argument)
    assert_not Helpers.block_body_contains?(block, cleanup)
  end

  test "zero_arity_block? accepts optional positional and keyword parameters" do
    forms = [ "", "|proxy = nil|", "|option: nil, **extra|", "|&delegated|", "|; temporary|" ]

    assert forms.all? { Helpers.zero_arity_block?(processed_source("setup { #{it} work }").ast) }
  end

  test "zero_arity_block? rejects required and rest parameters and implicit arguments" do
    forms = [ "|proxy| work", "|(first, second)| work", "|*extra| work", "|option:| work", "_2", "it" ]

    assert forms.none? { Helpers.zero_arity_block?(processed_source("setup { #{it} }").ast) }
  end
  test "block_supplied? distinguishes literal blocks and forwarded blocks from bare calls" do
    literal = processed_source("records.select { |record| record.enabled? }").ast.send_node
    forwarded = processed_source("records.select(&:enabled?)").ast
    bare = processed_source("records.select").ast

    assert Helpers.block_supplied?(literal)
    assert Helpers.block_supplied?(forwarded)
    assert_not Helpers.block_supplied?(bare)
  end

  test "block_supplied? treats a nil block pass like an omitted block" do
    ast = processed_source("disabled = nil; lookup(&nil); lookup(&disabled); lookup(&custom)").ast
    literal, local, unknown = ast.children.last(3)

    assert_not Helpers.block_supplied?(literal)
    assert_not Helpers.block_supplied?(local)
    assert Helpers.block_supplied?(unknown)
  end

  test "empty_block_pass? leaves anonymous block forwarding unresolved" do
    ast = processed_source("def relay(&); lookup(&); end").ast

    assert_not Helpers.empty_block_pass?(ast.body.last_argument)
  end

  test "local_writes_in includes assignments and both forms of pattern bindings for the name" do
    tree = processed_source(<<~RUBY).ast
      code = input
      /(?<code>abc)/ =~ source
      value => { code: }
      amount = 100
    RUBY

    assert_equal %i[ lvasgn match_with_lvasgn match_var ], Helpers.local_writes_in(tree, name: :code).map(&:type)
    assert_empty Helpers.local_writes_in(tree, name: :unknown)
  end

  test "regexp_capture_names_of returns only names bound by a regexp match" do
    ast = processed_source("/(?<code>abc)(?<amount>123)/ =~ text").ast

    assert_equal %i[ code amount ], Helpers.regexp_capture_names_of(ast)
  end

  test "variable_name_of reads ordinary assignments and pattern bindings" do
    source = processed_source("local = value; case payload; in { name: bound }; end")

    assert_equal :local, Helpers.variable_name_of(source.ast.each_node(:lvasgn).first)
    assert_equal :bound, Helpers.variable_name_of(source.ast.each_node(:match_var).first)
  end

  test "conditional_return_of_block_argument? recognizes only an immediate block argument" do
    block = processed_source(<<~RUBY).ast
      items.each do |item|
        return item if item.valid?
      end
    RUBY

    assert Helpers.conditional_return_of_block_argument?(block.body.if_branch, block: block)
  end

  test "conditional_return_of_block_argument? rejects transformed, empty, and rebound returns" do
    block = processed_source(<<~RUBY).ast
      items.each do |item|
        return decorate(item) if item.valid?
        return if item.missing?
        candidates.then do |item|
          return item if item.ready?
        end
      end
    RUBY
    returns = block.each_descendant(:return).to_a

    assert returns.none? { Helpers.conditional_return_of_block_argument?(it, block: block) }
  end

  test "name_rebound_between? is true when an inner block binds the name again" do
    method = method_named("def run(node); items.each { |node| use(node) }; end", :run)
    read = method.each_descendant(:lvar).find { it.name == :node }

    assert Helpers.name_rebound_between?(:node, node: read, boundary: method)
  end

  test "name_rebound_between? is false when an intervening block captures the existing name" do
    method = method_named("def run(node); items.each { use(node) }; end", :run)
    read = method.each_descendant(:lvar).find { it.name == :node }

    assert_not Helpers.name_rebound_between?(:node, node: read, boundary: method)
  end

  test "name_rebound_between? leaves the boundary's own binding out" do
    block = processed_source("items.each { |item| use(item) }").ast
    read = block.each_descendant(:lvar).first

    assert_not Helpers.name_rebound_between?(:item, node: read, boundary: block)
  end

  test "local_variable_scope_of finds the named scope or file body around a local" do
    tree = processed_source("source = nil; consume(source); def work(source); consume(source); end").ast
    file_local, method_local = tree.each_node(:lvar).to_a

    assert_same tree, Helpers.local_variable_scope_of(file_local)
    assert_equal :def, Helpers.local_variable_scope_of(method_local).type
  end

  test "local_variable_scope_of reads the superclass in the surrounding scope" do
    tree = processed_source("parent = Object; class Child < parent; end").ast
    superclass = tree.each_node(:lvar).first

    assert_same tree, Helpers.local_variable_scope_of(superclass)
  end
end

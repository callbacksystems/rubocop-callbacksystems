require "test_helper"

class RuboCop::Callbacksystems::Execution::SuperArgumentsTest < HelpersTestCase
  test "possibly_supplied_by? uses the definition for an implicit super and the operands for an explicit one" do
    implicit = processed_source("def run(value); super; end").ast
    explicit = processed_source("def run(value); super(); end").ast
    arguments = RuboCop::Callbacksystems::Execution::SuperArguments

    assert arguments.possibly_supplied_by?(implicit.body, definition: implicit)
    assert_not arguments.possibly_supplied_by?(explicit.body, definition: explicit)
  end

  test "arguments resolves the inputs explicitly passed to super" do
    source = "def run(value); super(value, dry_run: true); end; run(:ready)"

    assert_equal [ ":ready", "dry_run: true" ], arguments_from(source).map(&:source)
  end

  test "arguments resolves explicit values and empty implicit inputs without an incoming invocation" do
    explicit = "def run; flags = [:ready]; super(*flags); end"

    assert_equal [ :ready ], arguments_without_invocation(explicit).map(&:value)
    assert_empty arguments_without_invocation("def run(&block); super; end")
    [ "def run(flag); super; end", "def run(...); super(...); end", "def run(*); super(*); end",
      "def run(**); super(**); end", "super" ].each do |definition|
      assert_nil arguments_without_invocation(definition)
    end
  end

  test "arguments retains unchanged inputs to implicit super" do
    source = "def run(value, &block); super; end; run(:ready, &nil)"

    assert_equal [ ":ready" ], arguments_from(source).map(&:source)
    assert_equal [ ":ready" ], arguments_from("def run(*); super; end; run(:ready)").map(&:source)
    assert_equal [ ":ready" ], arguments_from("def run(*values); super; end; run(:ready)").map(&:source)
  end

  test "arguments preserve the mode in which a hash is passed to the next method" do
    reader = RuboCop::Callbacksystems::Hashes::KeywordOptions
    [ "def run(*values); super; end", "def run(*values); super(*values); end",
      "def run(options = nil); super; end", "def run(options); super(options); end",
      "def run(**options); super(options); end" ].each do |definition|
      hash, = arguments_from("#{definition}; run(only: :edit)")

      assert_not reader.bare_hash?(hash)
      assert_equal :edit, reader.new(hash).option_for(:only).value.value
    end

    assert reader.bare_hash?(arguments_from("def run(**options); super; end; run(only: :edit)").first)
  end

  test "arguments leave the mode of a possible legacy keyword rest opaque" do
    source = "def run(*values); super; end; MARKER; run(only: :edit)"

    assert_nil arguments_from(source.sub("MARKER", "ruby2_keywords :run"))
    assert_nil arguments_from(source.sub("MARKER", "send(:ruby2_keywords, :run)"))
    assert_equal "only: :edit", arguments_from(source.sub("MARKER", "send(:other, :run)")).first.source
  end

  test "arguments leaves implicit super opaque after reassignment or exposure of mutable inputs" do
    source = "def run(value); audit(value); super; end; run('ready')"

    assert_nil arguments_from(source)
    assert_nil arguments_from(source.sub("audit(value)", "value = :different"))
    assert_nil arguments_from("def run(value = next_value); super; end; run")
  end

  test "arguments include defaults only when the caller leaves the slots empty" do
    source = "def run(first = :initial, *, last, flag: :default, **); super; end; run(:final, other: :provided)"
    first, last, keywords = arguments_from(source)
    options = RuboCop::Callbacksystems::Hashes::KeywordOptions.new(keywords)

    assert_equal [ :initial, :final ], [ first.value, last.value ]
    assert_equal :default, options.option_for(:flag).value.value
    assert_equal :provided, options.option_for(:other).value.value
    assert_nil arguments_from(source.sub(":final, other: :provided", "*values, **options"))
  end

  test "arguments resolve anonymous rest slots without passing already bound inputs again" do
    source = "def run(first, *, last, flag:, **); super(*, flag: :selected, **); end"
    value, keywords = arguments_from("#{source}; run(:first, :extra, :last, flag: :discarded, other: :provided)")
    options = RuboCop::Callbacksystems::Hashes::KeywordOptions.new(keywords)

    assert_equal :extra, value.value
    assert_equal :selected, options.option_for(:flag).value.value
    assert_equal :provided, options.option_for(:other).value.value
    empty, = arguments_from("def run(*, **); super(*, **); end; run")

    assert RuboCop::Callbacksystems::Hashes::KeywordOptions.empty_keyword_rest?(empty)
    assert_nil arguments_from("def run(*, **); super(*, **); end; run(*opaque)")
  end

  test "arguments expand a named rest without including the fixed positional or keyword arguments" do
    source = "def run(first, *values, last, flag:, **options); super(*values, **options); end"
    forwarding = forwarding_from("#{source}; run(:start, :extra, :finish, flag: :discarded, only: :edit)")
    value, keywords = forwarding.arguments
    options = RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats \
      keywords, bindings: forwarding.argument_bindings

    assert_equal :extra, value.value
    assert_equal :edit, options.option_for(:only).value.value
    assert_nil options.option_for(:flag)
    assert_empty arguments_from("def run(*values); super(*values); end; run")
  end

  test "arguments keep a named splat opaque when its array may have changed or its length is unknown" do
    [ "def run(*values); change(values); super(*values); end; run(:ready)",
      "def run(*values); values = replacement; super(*values); end; run(:ready)",
      "def run(*values); super(*values); end; run(*opaque)",
      "def run(*values); super(*values); end; run(**opaque)" ].each do |source|
      assert_equal [ :splat ], arguments_from(source).map(&:type)
    end
  end

  test "arguments and their bindings let the next method ignore an empty forwarded keyword splat" do
    source = "def run(*values, **options); super(*values, **options); end; run(:ready)"
    forwarding = forwarding_from(source)
    _, options = forwarding.arguments
    definition = processed_source("def run(status) = status").ast
    invocation = invocation_for(options.parent, definition:, dispatch: forwarding)

    assert_predicate invocation, :executable?
    assert_equal :ready, invocation.argument_value_of(definition.body).value
  end

  test "arguments expand anonymous keywords in their original order" do
    source = "def run(**); super(first: :explicit, **, second: :explicit); end"
    keywords, = arguments_from("#{source}; run(first: :forwarded, second: :forwarded)")
    options = RuboCop::Callbacksystems::Hashes::KeywordOptions.new(keywords)

    assert_equal :forwarded, options.option_for(:first).value.value
    assert_equal :explicit, options.option_for(:second).value.value
  end

  test "arguments keep a braced hash positional when it receives anonymous keywords" do
    hash, = arguments_from("def run(**); super({ ** }); end; run(only: :edit)")
    empty, = arguments_from("def run(**); super({ ** }); end; run")
    options = RuboCop::Callbacksystems::Hashes::KeywordOptions

    assert_not options.bare_hash?(hash)
    assert_equal :edit, options.new(hash).option_for(:only).value.value
    assert_empty empty.children
  end

  test "arguments preserves only the forwarded argument tail and accounts for omitted positional defaults" do
    source = "def run(option = :default, ...); super(...); end; run(status: :ready)"

    assert_equal [ "status: :ready" ], arguments_from(source).map(&:source)
    assert_equal [ "status: :ready" ], arguments_from(source.sub("run(status:", "run(:provided, status:")).map(&:source)
    assert_nil arguments_from(source.sub("run(status: :ready)", "run(*options)"))
  end

  private
    def arguments_from(source)
      forwarding_from(source).arguments
    end

    def forwarding_from(source)
      ast = processed_source(source).ast
      definition = ast.each_node(:def).first
      invocation = invocation_for(ast.children.last, definition:)
      RuboCop::Callbacksystems::Execution::SuperArguments.new \
        super_call_of(definition), invocation:, bindings: invocation.bindings_over(nil)
    end

    def invocation_for(call, definition:, dispatch: RuboCop::Callbacksystems::Methods::ReflectiveCall.new(call))
      RuboCop::Callbacksystems::Execution::CallableInvocation.new(call, dispatch:, definition:)
    end

    def super_call_of(definition)
      definition.each_node(:super, :zsuper).first
    end

    def arguments_without_invocation(source)
      call = super_call_of(processed_source(source).ast)
      RuboCop::Callbacksystems::Execution::SuperArguments.new(call, invocation: nil, bindings: nil).arguments
    end
end

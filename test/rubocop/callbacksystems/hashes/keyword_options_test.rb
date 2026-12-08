require "test_helper"

class RuboCop::Callbacksystems::Hashes::KeywordOptionsTest < ActiveSupport::TestCase
  include SourceParsing

  test "pair represents a named keyword with its original value" do
    value = processed_source(":ready").ast
    keyword = RuboCop::Callbacksystems::Hashes::KeywordOptions.pair(:status, value:)

    assert_equal :status, keyword.key.value
    assert_same value, keyword.value
  end

  test "empty_keyword_rest? distinguishes a proven empty expansion from a positional hash or dynamic keywords" do
    reader = RuboCop::Callbacksystems::Hashes::KeywordOptions

    assert reader.empty_keyword_rest?(processed_source("register(**nil)").ast.first_argument)
    assert reader.empty_keyword_rest?(processed_source("register(**{ **{} })").ast.first_argument)
    assert_not reader.empty_keyword_rest?(processed_source("register({ **nil })").ast.first_argument)
    assert_not reader.empty_keyword_rest?(processed_source("register(**options)").ast.first_argument)
    assert_not reader.empty_keyword_rest?(processed_source("register(flag: false, **nil)").ast.first_argument)
  end

  test "bare_hash? recognizes a Ruby call's keyword hash and keeps a splatted array's hash positional" do
    reader = RuboCop::Callbacksystems::Hashes::KeywordOptions
    invocation = processed_source("validate(:check, on: :create)").ast
    expanded = processed_source("validate(*[:check, on: :create])").ast.first_argument.children.first
    empty = processed_source("def validate; super(**nil); end").ast.body.children.first

    assert reader.bare_hash?(invocation.last_argument)
    assert_not reader.bare_hash?(expanded.children.last)
    assert reader.bare_hash?(empty)
    detached = RuboCop::AST::HashNode.new(:hash, [], location: invocation.last_argument.loc)

    assert_not reader.bare_hash?(detached)
    assert_not reader.bare_hash?(RuboCop::AST::HashNode.new(:hash, []))
  end

  test "resolving_splats reads unchanged hashes in order and preserves opaque input" do
    ast = processed_source(<<~RUBY).ast
      defaults = { only: :show, except: :edit }
      route(**defaults, only: :edit, **request_options, if: :active?)
    RUBY
    call = ast.children.last
    options = RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats(call.last_argument, through: call)

    assert_equal [ "only: :show", "except: :edit", "only: :edit", "**request_options", "if: :active?" ],
      options.elements.map(&:source)
    assert_nil options.option_for(:only)
    assert_equal :active?, options.option_for(:if).value.value
  end

  test "resolving_splats treats nil in a local as an empty keyword expansion" do
    ast = processed_source("extra = nil; save(validate: false, **extra)").ast
    options = RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats(ast.children.last.last_argument)

    assert_predicate options.option_for(:validate).value, :false_type?
  end

  test "resolving_splats preserves anonymous keyword forwarding as an unknown input" do
    call = processed_source("def register(**) = save(validate: false, **)").ast.body
    options = RuboCop::Callbacksystems::Hashes::KeywordOptions.resolving_splats(call.last_argument)

    assert_equal [ "validate: false", "**" ], options.elements.map(&:source)
    assert_not options.known?(:validate)
  end

  test "argument_hash? distinguishes keyword arguments from a positional hash" do
    reader = RuboCop::Callbacksystems::Hashes::KeywordOptions
    implicit = processed_source("register(flag: false)").ast.last_argument
    explicit = processed_source("register({ flag: false })").ast.last_argument
    keywords = processed_source("def register(flag:); end").ast.arguments.children
    positional = processed_source("def register(options); end").ast.arguments.children

    assert reader.argument_hash?(implicit, parameters: keywords)
    assert_not reader.argument_hash?(implicit, parameters: positional)
    assert_not reader.argument_hash?(explicit, parameters: keywords)
    assert_not reader.argument_hash?(nil, parameters: keywords)
  end

  test "accepted_by? recognizes formals that preserve Ruby keyword separation" do
    reader = RuboCop::Callbacksystems::Hashes::KeywordOptions
    keyword = processed_source("def validate(**options); end").ast.arguments.children
    positional = processed_source("def validate(*arguments); end").ast.arguments.children

    assert reader.accepted_by?(keyword)
    assert_not reader.accepted_by?(positional)
  end

  test "positional_value preserves a hash's contents and source after removing the keyword mode" do
    reader = RuboCop::Callbacksystems::Hashes::KeywordOptions
    original = processed_source("register(flag: false)").ast.last_argument
    positional = reader.positional_value(original)
    synthetic = reader.new(original).argument

    assert_not reader.bare_hash?(positional)
    assert_not reader.bare_hash?(reader.positional_value(synthetic))
    assert_equal original.source, positional.source
    assert_same original.pairs.first, positional.pairs.first
    assert_same positional, reader.positional_value(positional)
  end

  test "known? knows a missing option when no keyword splat is present" do
    assert options_for("route only: :show").known?(:on)
  end

  test "known? cannot know a missing option when a keyword splat is present" do
    assert_not options_for("route **defaults").known?(:on)
  end

  test "known? treats literal nil as an empty keyword expansion without local resolution" do
    options = options_for("route only: :show, **nil")

    assert options.known?(:on)
    assert_equal :show, options.option_for(:only).value.value
  end

  test "known? cannot know a missing option when a dynamic key is present" do
    assert_not options_for("route option_name => :member").known?(:on)
  end

  test "option_for returns the last explicit option" do
    options = options_for("route on: :collection, on: :member")

    assert_equal "on: :member", options.option_for(:on).source
  end

  test "option_for returns nothing when a later keyword splat can replace the option" do
    options = options_for("route on: :member, **defaults")

    assert_nil options.option_for(:on)
  end

  test "option_for returns nothing when an opaque hash follows an explicit option" do
    arguments = processed_source("configure({ on: :create }, defaults)").ast.arguments
    options = RuboCop::Callbacksystems::Hashes::KeywordOptions.new(*arguments)

    assert_nil options.option_for(:on)
    assert_not options.known?(:on)
  end

  test "option_for returns an explicit option that follows a keyword splat" do
    options = options_for("route **defaults, on: :member")

    assert_equal "on: :member", options.option_for(:on).source
  end

  test "option_for returns nothing when a later dynamic key can replace the option" do
    options = options_for("route on: :member, option_name => :collection")

    assert_nil options.option_for(:on)
  end

  test "option_for keeps the symbol when a later key is a string" do
    options = options_for('route(on: :member, **{ "on" => :collection })')

    assert_equal "on: :member", options.option_for(:on).source
    assert options.known?(:if)
  end

  test "option_for returns an explicit option that follows a dynamic key" do
    options = options_for("route option_name => :collection, on: :member")

    assert_equal "on: :member", options.option_for(:on).source
  end

  test "explicit_options_for ignores dynamic keys" do
    options = options_for("route option_name => :collection, on: :member")

    assert_equal [ "on: :member" ], options.explicit_options_for(:on).map(&:source)
  end

  test "argument preserves merged options as keywords even without a source position" do
    reader = RuboCop::Callbacksystems::Hashes::KeywordOptions
    options = options_for("route({ only: :show }, { only: :edit })")

    assert reader.bare_hash?(options.argument)
    assert_equal [ "only: :edit" ], options.argument.children.map(&:source)
    assert_nil reader.new.argument
  end

  test "effective_elements drops overwritten literal keys while preserving opaque inputs" do
    options = options_for('route({ if: :old, "if" => :text }, { **defaults, if: :current })')

    assert_equal [ '"if" => :text', "**defaults", "if: :current" ], options.effective_elements.map(&:source)
  end

  test "elements retain evaluation order across separate hashes" do
    send_node = processed_source("route({ on: :collection }, { **defaults, on: :member })").ast
    options = RuboCop::Callbacksystems::Hashes::KeywordOptions.new(*send_node.arguments.select(&:hash_type?))

    assert_equal [ "on: :collection", "**defaults", "on: :member" ], options.elements.map(&:source)
    assert_equal "on: :member", options.option_for(:on).source
  end

  private
    def options_for(source)
      send_node = processed_source(source).ast

      RuboCop::Callbacksystems::Hashes::KeywordOptions.new(*send_node.arguments.select(&:hash_type?))
    end
end

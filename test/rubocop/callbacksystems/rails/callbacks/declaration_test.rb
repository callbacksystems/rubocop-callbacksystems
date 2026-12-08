require "test_helper"

class RuboCop::Callbacksystems::Rails::Callbacks::DeclarationTest < HelpersTestCase
  test "in_body expands nested options on their actual proxies" do
    ast = processed_source(<<~RUBY).ast
      with_options only: :show do |page|
        page.with_options if: :active? do |active|
          active.skip_before_action :audit
        end
      end
    RUBY
    declaration, = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast)

    assert declaration.on_target?
    assert_equal :show, declaration.options.option_for(:only).value.value
    assert_equal :active?, declaration.options.option_for(:if).value.value
  end

  test "in_body resolves a local alias of the proxy yielded by with_options" do
    ast = processed_source(<<~RUBY).ast
      with_options only: :show do |page|
        proxy = page
        proxy.skip_before_action :audit
      end
    RUBY
    declaration = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast).last

    assert declaration.on_target?
    assert_equal :show, declaration.options.option_for(:only).value.value
  end

  test "in_body applies options through the implicit receiver of a zero-arity block" do
    ast = processed_source("with_options(only: :show) { |proxy = nil| skip_before_action :audit }").ast
    declaration = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast).last

    assert_equal :show, declaration.options.option_for(:only).value.value
  end

  test "in_body expands a local lambda passed to with_options" do
    ast = processed_source(<<~RUBY).ast
      configure = ->(proxy = nil) { proxy.skip_before_action :audit }
      with_options({ only: :show }, &configure)
    RUBY
    registration = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast).last

    assert registration.on_target?
    assert_equal :show, registration.options.option_for(:only).value.value
  end

  test "in_body distinguishes lambda arity from an optional parameter on a regular block" do
    ast = processed_source("with_options({ only: :show }, &->(proxy = nil) { before_action :audit })").ast
    registration, = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast)

    assert registration.invocation.method?(:before_action)
    assert_nil registration.options.option_for(:only)
  end

  test "in_body stops expanding a block passed recursively to with_options" do
    ast = processed_source(<<~RUBY).ast
      configure = proc { with_options({ if: :active? }, &configure) }
      with_options({ only: :show }, &configure)
    RUBY
    _, registration = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast)

    assert registration.invocation.method?(:with_options)
    assert_equal :show, registration.options.option_for(:only).value.value
  end

  test "in_lexical_scope resolves option proxies across nested control flow" do
    ast = processed_source(<<~RUBY).ast
      with_options only: :show do |page|
        page.with_options if: :active? do |active|
          if enabled?
            active.before_action :audit
          end
        end
      end
    RUBY
    call = ast.each_descendant(:send).find { it.method?(:before_action) }
    declaration = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_lexical_scope(call)

    assert declaration.on_target?
    assert_equal :show, declaration.keyword_options.option_for(:only).value.value
    assert_equal :active?, declaration.keyword_options.option_for(:if).value.value
  end

  test "in_lexical_scope excludes an option scope from the evaluation of its own call" do
    ast = processed_source("with_options(if: callback_options) { before_action :audit }").ast
    call = ast.each_descendant(:send).find { it.method?(:callback_options) }
    declaration = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_lexical_scope(call)

    assert_nil declaration.keyword_options.option_for(:if)
  end

  test "in_lexical_scope leaves other receivers and method bodies outside the proxy" do
    ast = processed_source(<<~RUBY).ast
      other.with_options only: :show do |proxy|
        proxy.before_action :audit
      end

      with_options only: :show do
        def install
          before_action :refresh
        end
      end
    RUBY
    external, local = ast.each_descendant(:send).select { it.method?(:before_action) }
    declarations = RuboCop::Callbacksystems::Rails::Callbacks::Declaration

    assert_not declarations.in_lexical_scope(external).on_target?
    assert_nil declarations.in_lexical_scope(local).keyword_options.option_for(:only)
  end

  test "guarded_in uses the model installing a concern as the callback target" do
    ast = processed_source(<<~RUBY).ast
      module Checks
        extend ActiveSupport::Concern
        included { Booking.validate :check }
      end

      class Booking
        include Checks
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)
    entries = RuboCop::Callbacksystems::Rails::Concern::Statements.new([ ast.children.last ], declarations:).entries
    guards = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.guarded_in(entries.first, declarations:)

    assert guards.first.declaration.on_target?
  end

  test "guarded_at replays a named target's options around a short circuit" do
    ast = processed_source(<<~RUBY).ast
      class ReviewForm
        ReviewForm.with_options(on: :create) { true && validate(:check) }
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)
    target = RuboCop::Callbacksystems::Rails::Callbacks::Declaration::Target.new(ast, declarations:)
    guarded = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.guarded_at(ast.body, target:).last

    assert guarded.declaration.on_target?
    assert_not guarded.conditional
    assert_equal :check, guarded.declaration.invocation.first_argument.value
    assert_equal :create, guarded.declaration.options.option_for(:on).value.value
  end

  test "with_invocation keeps the lexical option scopes when replacing a dispatch" do
    ast = processed_source("with_options(only: :show) { before_action :audit }").ast
    call = ast.body
    declaration = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_lexical_scope(call)
    invocation = RuboCop::Callbacksystems::Methods::ReflectiveCall.new \
      processed_source("prepend_before_action :track").ast
    replacement = declaration.with_invocation(invocation)

    assert_same call, replacement.statement
    assert_equal :prepend_before_action, replacement.invocation.operation
    assert_equal :show, replacement.options.option_for(:only).value.value
  end

  test "expanded leaves blocks on unrelated receivers alone" do
    ast = processed_source("other.with_options if: :active? do |proxy| proxy.before_action :audit; end").ast
    declaration = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.new(ast)

    assert_equal [ declaration ], declaration.expanded
  end

  test "expanded keeps calls without a readable block as declarations" do
    [
      "with_options", "with_options(only: :show)", "with_options({ only: :show }, &unspecified)",
      "with_options({ only: :show }, &:configure)"
    ].each do |source|
      ast = processed_source(source).ast
      declaration = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.new(ast)

      assert_equal [ declaration ], declaration.expanded
    end
  end

  test "within keeps the current scopes while following a caller-selected branch" do
    ast = processed_source("with_options if: :active? do; if ready?; validate :check; end; end").ast
    conditional, = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast)
    registration, = conditional.within(conditional.statement.if_branch)

    assert_equal :active?, registration.options.option_for(:if).value.value
  end

  test "guarded follows known branches and marks either possible branch as conditional" do
    ast = processed_source(<<~RUBY).ast
      with_options only: :show do
        skip_before_action :first unless true
        skip_before_action :second if true
        if enabled?
          skip_before_action :third unless false
        else
          skip_before_action :fourth
        end
      end
    RUBY
    guards = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast).flat_map(&:guarded)
      .select { it.declaration.invocation&.method?(:skip_before_action) }

    assert_equal %i[ second third fourth ], guards.map { it.declaration.invocation.first_argument.value }
    assert_equal [ false, true, true ], guards.map(&:conditional)
    assert guards.all? { it.declaration.options.option_for(:only).value.value == :show }
  end

  test "guarded follows short circuits in evaluation order and keeps case branches conditional" do
    ast = processed_source(<<~RUBY).ast
      false && validate(:never)
      true && validate(:second)
      true || validate(:never)
      false || validate(:fourth)
      validate(:fifth) && validate(:sixth)
      if validate(:seventh)
        validate(:eighth)
      end
      case state
      when :ready then validate(:ninth)
      else validate(:last)
      end
      case state
      in :ready then validate(:matched)
      end
    RUBY
    guards = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast).flat_map(&:guarded)
      .select { it.declaration.invocation&.method?(:validate) }

    assert_equal %i[ second fourth fifth sixth seventh eighth ninth last matched ],
      guards.map { it.declaration.invocation.first_argument.value }
    assert_equal [ false, false, false, true, false, true, true, true, true ], guards.map(&:conditional)
  end

  test "same_sequence_as? distinguishes repeated executions of one option block" do
    ast = processed_source(<<~RUBY).ast
      setup = ->(model) { model.validate :check; model.validate :audit }
      with_options({ on: :create }, &setup)
      with_options({ on: :update }, &setup)
    RUBY
    _, first, second, repeated, = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast)

    assert first.same_sequence_as?(second)
    assert_same first.statement, repeated.statement
    assert_not first.same_sequence_as?(repeated)
  end

  test "on_target? rejects methods on a lookalike proxy and standalone definitions" do
    ast = processed_source("other.before_action :audit; def show; end").ast
    declarations = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast)

    assert_empty declarations.select(&:on_target?)
  end

  test "on_target? resolves local aliases of the current class and its constant" do
    ast = processed_source(<<~RUBY).ast
      class Booking
        target = self
        target.validate :first
        target = Booking
        target.validate :second
        target = Other
        target.validate :third
      end
    RUBY
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)
    target = RuboCop::Callbacksystems::Rails::Callbacks::Declaration::Target.new(ast, declarations:)
    entries = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast.body, target:)

    assert_equal %i[ first second ], entries.select(&:on_target?).map { it.invocation.first_argument.value }
  end

  test "on_target? rejects proxies returned by other objects or by a block" do
    ast = processed_source(<<~RUBY).ast
      other.with_options(only: :show).before_action :audit
      with_options(only: :show) { other }.before_action :audit
    RUBY
    declarations = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast)

    assert_empty declarations.select(&:on_target?)
  end

  test "on_target? rejects a secondary parameter and a non-call assigned to a receiver" do
    ast = processed_source(<<~RUBY).ast
      with_options only: :show do |proxy, other|
        other.before_action :audit
        interceptor = nil
        interceptor.before_action :audit
      end
    RUBY
    declarations = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast)

    assert_empty declarations.select(&:on_target?)
  end

  test "keyword_options preserves only Ruby keywords unless an options proxy merges them" do
    ast = processed_source(<<~RUBY).ast
      validate(:direct, { on: :create }, if: :active?)
      with_options(if: :active?) { |proxy| proxy.validate(:proxied, { on: :save }) }
    RUBY
    direct, proxied = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast)

    assert_equal :active?, direct.keyword_options.option_for(:if).value.value
    assert_nil direct.keyword_options.option_for(:on)
    assert_equal :save, proxied.keyword_options.option_for(:on).value.value
    assert_equal :active?, proxied.keyword_options.option_for(:if).value.value
  end

  test "options defaults to self for bare calls within a parameterized block" do
    ast = processed_source("with_options only: :show do |page| before_action :audit; end").ast
    declaration, = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast)

    assert_nil declaration.options.option_for(:only)
  end

  test "options resolves self in the scope where each local alias was assigned" do
    ast = processed_source(<<~RUBY).ast
      controller = self
      with_options only: :show do
        proxy = self
        proxy.skip_before_action :audit
        controller.skip_before_action :log
      end
    RUBY
    _, _, through_proxy, through_controller = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast)

    assert through_proxy.on_target?
    assert_equal :show, through_proxy.options.option_for(:only).value.value
    assert through_controller.on_target?
    assert_nil through_controller.options.option_for(:only)
  end

  test "options keeps defaults from inline chained proxies and their local aliases" do
    ast = processed_source(<<~RUBY).ast
      proxy = with_options(only: :show).with_options(if: :ready?)
      selected = proxy
      selected.skip_before_action :audit, unless: :paused?
    RUBY
    declaration = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast).last

    assert declaration.on_target?
    assert_equal :show, declaration.options.option_for(:only).value.value
    assert_equal :ready?, declaration.options.option_for(:if).value.value
    assert_equal :paused?, declaration.options.option_for(:unless).value.value
  end

  test "options does not apply the scope of a caller to a proxy created outside it" do
    ast = processed_source(<<~RUBY).ast
      proxy = with_options(only: :show)
      with_options if: :ready? do
        proxy.skip_before_action :audit
      end
    RUBY
    declaration = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast).last

    assert_equal :show, declaration.options.option_for(:only).value.value
    assert_nil declaration.options.option_for(:if)
  end

  test "proxied_arguments uses the merged keywords and carries the original block pass" do
    ast = processed_source(<<~RUBY).ast
      validate(:direct, { on: :create })
      with_options(on: :create) { |proxy| proxy.validate(:check, { on: :save }, &tracker) }
      with_options({}) { |proxy| proxy.validate(:no_options) }
    RUBY
    direct, proxied, empty = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast)
    filter, options, block_pass = proxied.proxied_arguments
    reader = RuboCop::Callbacksystems::Hashes::KeywordOptions

    assert_nil direct.proxied_arguments
    assert_equal :check, filter.value
    assert_equal :save, reader.new(options).option_for(:on).value.value
    assert_equal "&tracker", block_pass.source
    assert_equal [ :no_options ], empty.proxied_arguments.map(&:value)
  end

  test "positional_arguments preserves a braced hash unless an options proxy consumes it" do
    ast = processed_source(<<~RUBY).ast
      validate(:direct, { on: :create }, &tracker)
      with_options(on: :create) { |proxy| proxy.validate(:proxied, { on: :save }, &tracker) }
    RUBY
    direct, proxied = RuboCop::Callbacksystems::Rails::Callbacks::Declaration.in_body(ast)

    assert_equal [ ":direct", "{ on: :create }" ], direct.positional_arguments.map(&:source)
    assert_equal [ ":proxied" ], proxied.positional_arguments.map(&:source)
  end

  test "matches? resolves a named target and ignores a missing receiver" do
    ast = processed_source("class Article; Article.validate :check; end").ast
    declarations = RuboCop::Callbacksystems::ClassStructure::Declarations.new(ast, project_index: nil)
    target = RuboCop::Callbacksystems::Rails::Callbacks::Declaration::Target.new(ast, declarations:)

    assert target.matches?(ast.body.receiver)
    assert_not target.matches?(nil)
  end
end

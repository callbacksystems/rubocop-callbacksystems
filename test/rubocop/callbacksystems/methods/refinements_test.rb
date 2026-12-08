require "test_helper"

class RuboCop::Callbacksystems::Methods::RefinementsTest < HelpersTestCase
  test "possibly_active? follows earlier activations in enclosing lexical scopes" do
    ast = processed_source(<<~RUBY).ast
      module Outside
        using Unrelated
      end

      module Owner
        def first = Article.snapshot

        if enabled?
          send(:using, ReadOnly)
        end

        class Inner
          def second = Article.snapshot
        end
      end

      def third = Article.snapshot
    RUBY
    first, second, third = ast.each_node(:def).map(&:body)

    assert_not RuboCop::Callbacksystems::Methods::Refinements.new(first).possibly_active?
    assert RuboCop::Callbacksystems::Methods::Refinements.new(second).possibly_active?
    assert_not RuboCop::Callbacksystems::Methods::Refinements.new(third).possibly_active?
  end

  test "possibly_active? sees the evaluated condition and left operand before their bodies" do
    ast = processed_source(<<~RUBY).ast
      module First
        if using(ReadOnly)
          Article.first
        end
      end
      module Second
        Article.second && using(ReadOnly)
      end
      module Third
        using(ReadOnly) && Article.third
      end
    RUBY
    first, second, third = ast.each_node(:send).select { it.receiver&.const_type? }

    assert RuboCop::Callbacksystems::Methods::Refinements.new(first).possibly_active?
    assert_not RuboCop::Callbacksystems::Methods::Refinements.new(second).possibly_active?
    assert RuboCop::Callbacksystems::Methods::Refinements.new(third).possibly_active?
  end

  test "possibly_active? sees case subjects from the branch but not from the subject itself" do
    ast = processed_source(<<~RUBY).ast
      module WithSubject
        case (Article.first; using(ReadOnly))
        when :ready then Article.second
        end
      end

      module Pattern
        case using(ReadOnly)
        in :ready then Article.third
        end
      end

      module WithoutSubject
        case
        when ready? then Article.fourth
        end
      end
    RUBY
    first, second, third, fourth = ast.each_node(:send).select { it.receiver&.const_type? }

    assert_not RuboCop::Callbacksystems::Methods::Refinements.new(first).possibly_active?
    assert RuboCop::Callbacksystems::Methods::Refinements.new(second).possibly_active?
    assert RuboCop::Callbacksystems::Methods::Refinements.new(third).possibly_active?
    assert_not RuboCop::Callbacksystems::Methods::Refinements.new(fourth).possibly_active?
  end
end

require "test_helper"

class RuboCop::Cop::Callbacksystems::RedundantConstantNamespaceTest < CopTestCase
  self.cop_class = RuboCop::Cop::Callbacksystems::RedundantConstantNamespace
  self.project_indexed = true

  test "checks constant writes in the scopes that participate in lookup" do
    source = <<~RUBY
      module Outer
        class Target; end

        def self.target
          Outer::Target
        end
      end
    RUBY

    unrelated = "module Other; end\nOther.const_set(:Target, value)\n"

    assert_offense source, project_sources: { "lib/unrelated.rb" => unrelated }
    assert_no_offense source, project_sources: { "lib/related.rb" => "Outer.const_set(:Target, value)\n" }
  end

  test "keeps qualification when an aliased writer or evaluator can change the lookup" do
    source = <<~RUBY
      module Shadow
        class Listings
          VALUE = :shadow
        end
      end

      module Catalog
        class Listings
          VALUE = :actual

          def self.value = Catalog::Listings::VALUE
        end
      end

      class << Catalog::Listings
        alias install_local const_set
      end

      Catalog::Listings.install_local(:Catalog, Shadow)
      Catalog::Listings.value
    RUBY
    reflected = source.sub("alias install_local const_set", "alias_method :install_local, :const_set")
    evaluated = source.sub("install_local const_set", "install_local class_eval")
      .sub("install_local(:Catalog, Shadow)", 'install_local("Catalog = Shadow")')

    [ source, reflected, evaluated ].each do |code|
      investigation = cop_investigation(code)

      assert_empty investigation.offenses
      assert_equal :shadow, Module.new.module_eval(investigation.corrected_source)
    end
  end

  test "keeps qualification when another file attaches a mixin through a computed receiver" do
    sources = {
      "lib/configure.rb" => <<~RUBY
        module Shadow
          module Outer
            module Inner
              VALUE = :shadow
            end
          end
        end
        Outer.const_get(:Inner).include(Shadow)
      RUBY
    }

    assert_no_offense <<~RUBY, file: "lib/read.rb", project_sources: sources
      module Outer
        class Inner
          VALUE = :correct

          def self.value
            Outer::Inner::VALUE
          end
        end
      end
    RUBY
  end

  test "keeps qualification when Rubydex omits a reflective superclass" do
    assert_no_offense <<~RUBY
      module Shadow
        module Outer
          class Inner
            VALUE = :shadow
          end
        end
      end

      class ParentForShadow
        include Shadow
      end

      module Outer
        class Inner < Object.const_get(:ParentForShadow)
          VALUE = :correct

          def self.value = Outer::Inner::VALUE
        end
      end
    RUBY
  end

  test "keeps qualification under indexed and reflective singleton mixins" do
    source = <<~RUBY
      module Shadow
        module Outer
          class Inner
            VALUE = :shadow
          end
        end
      end

      module Outer
        class Inner
          VALUE = :correct

          class << self
            def value = Outer::Inner::VALUE
          end
        end
      end
    RUBY

    assert_correction source, source.sub("def value = Outer::Inner::VALUE", "def value = VALUE")
    assert_no_offense source.sub("class << self\n", "class << self\n      include Shadow\n")
    assert_no_offense "#{source}Outer.const_get(:Inner).singleton_class.include(Shadow)\n"
    assert_no_offense "#{source}Shadow.send(:extend_object, Outer::Inner)\n"
    assert_no_offense "#{source}Shadow.send(:append_features, Outer::Inner.singleton_class)\n"
  end

  test "keeps qualification when a low-level hook installs a mixin on an ordinary class" do
    source = <<~RUBY
      module Shadow
        module Outer
          class Inner
            VALUE = :shadow
          end
        end
      end

      module Outer
        class Inner
          VALUE = :correct

          def self.value = Outer::Inner::VALUE
        end
      end
    RUBY

    %i[ append_features prepend_features ].each do |hook|
      assert_no_offense "#{source}Shadow.send(:#{hook}, Outer::Inner)\n"
    end
  end

  test "allows a constant that stands alone in the file" do
    assert_no_offense <<~RUBY
      Foo
    RUBY
  end

  test "registers offense for a prefix naming the enclosing scope" do
    project_sources = {
      "app/models/pg_box.rb" => <<~RUBY
        module PgBox
          class Configuration
            class Validator
            end
          end
        end
      RUBY
    }

    source = <<~RUBY
      class PgBox::Configuration
        def validator
          PgBox::Configuration::Validator
        end
      end
    RUBY
    offenses = assert_offense source, project_sources: project_sources

    assert_includes offenses.first.message, "PgBox::Configuration"
  end

  test "registers offense inside nested definitions" do
    assert_offense <<~RUBY
      module Outer
        class Inner
          class Target
          end

          def target
            Outer::Inner::Target
          end
        end
      end
    RUBY
  end

  test "allows a reference beneath a namespace Rubydex only inferred" do
    assert_no_offense <<~RUBY
      class PgBox::Configuration
        class Validator
        end

        def validator
          PgBox::Configuration::Validator
        end
      end
    RUBY
  end

  test "allows an inferred target even when both spellings reach its placeholder" do
    project_sources = { "app/models/child.rb" => "class Outer::Inner::Missing::Child; end\n" }

    assert_no_offense <<~RUBY, project_sources:
      module Outer
        class Inner
          def target
            Outer::Inner::Missing
          end
        end
      end
    RUBY
  end

  test "does not infer equivalent resolution without the project index" do
    assert_no_offense <<~RUBY, project_sources: false
      module Outer
        class Inner
          class Target
          end

          def target
            Outer::Inner::Target
          end
        end
      end
    RUBY
  end

  test "allows a prefix that is not a lexical scope" do
    assert_no_offense <<~RUBY
      class PgBox::Configuration
        def secrets
          PgBox::Secrets
        end
      end
    RUBY
  end

  test "allows a prefix naming an outer scope that could be shadowed" do
    assert_no_offense <<~RUBY
      module Outer
        class Inner
          def target
            Outer::Target
          end
        end
      end
    RUBY
  end

  test "registers offense in a subclass when both spellings resolve to the inherited constant" do
    assert_offense <<~RUBY
      module Outer
        class Base
          class Target
          end
        end

        class Inner < Base
          def target
            Outer::Inner::Target
          end
        end
      end
    RUBY
  end

  test "allows a qualified lookup in a subclass when an outer lexical constant wins unqualified" do
    assert_no_offense <<~RUBY
      module Outer
        class Target
        end

        class Base
          class Target
          end
        end

        class Inner < Base
          def target
            Outer::Inner::Target
          end
        end
      end
    RUBY
  end

  test "allows a top-level constant reference" do
    assert_no_offense <<~RUBY
      class PgBox::Configuration
        def validator
          ::PgBox::Configuration::Validator
        end
      end
    RUBY
  end

  test "allows the constant a nested definition names" do
    assert_no_offense <<~RUBY
      class PgBox::Configuration
        class PgBox::Configuration::Validator
        end
      end
    RUBY
  end

  test "allows a reference to the enclosing scope itself" do
    assert_no_offense <<~RUBY
      class PgBox::Configuration
        def itself
          PgBox::Configuration
        end
      end
    RUBY
  end

  test "allows an unresolved member of a declared namespace" do
    assert_no_offense <<~RUBY
      module Example
        def result
          Example::Missing
        end
      end
    RUBY
  end

  test "autocorrects by dropping the prefix" do
    project_sources = {
      "app/models/pg_box.rb" => <<~RUBY
        module PgBox
          class Configuration
            class Validator
              class Rules
              end
            end
          end
        end
      RUBY
    }

    original = <<~RUBY
      class PgBox::Configuration
        def validator
          PgBox::Configuration::Validator::Rules
        end
      end
    RUBY
    corrected = <<~RUBY
      class PgBox::Configuration
        def validator
          Validator::Rules
        end
      end
    RUBY

    assert_correction original, corrected, project_sources: project_sources
  end
end

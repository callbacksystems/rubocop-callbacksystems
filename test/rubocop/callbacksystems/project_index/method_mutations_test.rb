require "test_helper"

class RuboCop::Callbacksystems::ProjectIndex::MethodMutationsTest < ActiveSupport::TestCase
  include TemporaryProject

  test "possibly_defines? follows a bound installer to its actual owner across files" do
    flunk "Rubydex is required" unless RuboCop::ProjectIndexLoader.available?

    path = create_file "lib/target.rb", "class Target; end; class Unrelated; end"
    installer = create_file "lib/setup.rb", <<~RUBY
      install = Target.method(:define_singleton_method)
      install.call(:method_added) { |name| track(name) }
      conditional = enabled? ? Target.method(:define_singleton_method) : ->(*) {}
      conditional.call(:singleton_method_added) { |name| track(name) }
    RUBY
    index = RuboCop::ProjectIndexLoader.build_index([ path, installer ])
    mutations = RuboCop::Callbacksystems::ProjectIndex::MethodMutations.for(index)

    assert mutations.possibly_defines?(:method_added, owners: Set["Target"])
    assert_not mutations.possibly_defines?(:method_added, owners: Set["Unrelated"])
    assert mutations.possibly_defines?(:singleton_method_added, owners: Set["Target"])
    assert_not mutations.possibly_defines?(:singleton_method_added, owners: Set["Unrelated"])
  end

  test "possibly_defines? bounds evaluation by the names installed and their owners" do
    evidence = mutations_of <<~RUBY
      class Invoice; end
      class Receipt; end

      target = Invoice
      target.class_eval do
        def save; end
        Receipt.send(:define_method, :export) {}
      end
      [Invoice, Receipt].each { |item| item.class_eval('def archive; end') }
    RUBY

    assert evidence.possibly_defines?(:save, owners: Set["Invoice"])
    assert evidence.possibly_defines?(:export, owners: Set["Receipt"])
    assert evidence.possibly_defines?(:archive, owners: Set["Receipt"])
    assert_not evidence.possibly_defines?(:save, owners: Set["Receipt"])
    assert_not evidence.possibly_defines?(:reconcile, owners: Set["Invoice"])
  end

  test "possibly_defines? includes possible interpolated selectors in direct reflective calls" do
    evidence = mutations_of <<~'RUBY'
      class Receipt; end
      class Invoice; end

      class << Receipt
        suffix = :method
        __send__(:"define_#{suffix}", :archive) { :done }
        __send__(:"read_#{suffix}", :report)
      end
    RUBY

    assert evidence.possibly_defines?(:archive, owners: Set["Receipt"])
    assert_not evidence.possibly_defines?(:archive, owners: Set["Invoice"])
    assert_not evidence.possibly_defines?(:report, owners: Set["Receipt"])
  end

  test "possibly_defines? keeps opaque evaluation at a known target" do
    evidence = mutations_of <<~RUBY
      class Invoice; end
      class Receipt; end
      Receipt.class_eval(generated_code)
    RUBY

    assert evidence.possibly_defines?(:archive, owners: Set["Receipt"])
    assert_not evidence.possibly_defines?(:archive, owners: Set["Invoice"])
  end

  test "possibly_defines? scopes a method installed on another object's singleton class" do
    evidence = mutations_of <<~RUBY
      class Receipt; end

      class Invoice
        class << Receipt
          define_method(:archive) {}
        end
      end
    RUBY

    assert evidence.possibly_defines?(:archive, owners: Set["Receipt"])
    assert_not evidence.possibly_defines?(:archive, owners: Set["Invoice"])
  end

  test "possibly_defines? leaves the target open when a literal eval uses an explicit binding" do
    evidence = mutations_of <<~RUBY
      class Invoice
        eval("def reconcile; end", context)
      end

      class Receipt; end
    RUBY

    assert evidence.possibly_defines?(:reconcile, owners: Set["Receipt"])
    assert_not evidence.possibly_defines?(:close, owners: Set["Receipt"])
  end

  test "possibly_defines? respects absolute targets in strings and preserves ambiguous relative names" do
    evidence = mutations_of <<~RUBY
      class Invoice; end
      class Receipt; end
      Receipt.class_eval('::Invoice.define_singleton_method(:persist) {}')
      Receipt.class_eval('def Relative.export; end')
    RUBY

    assert evidence.possibly_defines?(:persist, owners: Set["Invoice"])
    assert_not evidence.possibly_defines?(:persist, owners: Set["Receipt"])
    assert evidence.possibly_defines?(:export, owners: Set["Receipt"])
  end

  test "possibly_defines? attributes self in singleton methods to the declared receiver" do
    evidence = mutations_of <<~RUBY
      class Installer
        def configure(input)
          self.class_eval(input)
        end

        def self.configure(input)
          self.class_eval(input)
        end
      end

      class Extension
        def Installer.attach(input)
          self.class_eval(input)
        end
      end
    RUBY

    assert evidence.possibly_defines?(:publish, owners: Set["Installer"])
    assert_not evidence.possibly_defines?(:publish, owners: Set["Extension"])
  end

  test "possibly_defines? does not treat an instance method's runtime self as its lexical owner" do
    evidence = mutations_of <<~RUBY
      class Module
        def configure(input)
          self.class_eval(input)
        end
      end
    RUBY

    assert_not evidence.possibly_defines?(:publish, owners: Set["Module"])
  end

  test "possibly_defines? follows a visible invocation of an installer with an opaque name" do
    evidence = mutations_of <<~RUBY
      class Module
        def configure(input)
          self.class_eval(input)
        end
      end

      class Invoice; end
      class Receipt; end
      Invoice.configure(generated_code)
    RUBY

    assert evidence.possibly_defines?(:publish, owners: Set["Invoice"])
    assert_not evidence.possibly_defines?(:publish, owners: Set["Receipt"])
  end

  test "possibly_defines? reads a compiled file only when its source is tracked by the index" do
    path = create_file("lib/definitions.rb", "def installed; end")
    source = 'RubyVM::InstructionSequence.compile_file(File.expand_path("../definitions.rb", __FILE__)).eval'
    tracked = mutations_of(source, additional_paths: [ path ])
    untracked = mutations_of(source)

    assert tracked.possibly_defines?(:installed, owners: Set["Object"])
    assert_not tracked.possibly_defines?(:unrelated, owners: Set["Object"])
    assert untracked.possibly_defines?(:unrelated, owners: Set["Object"])
  end

  test "possibly_changes? distinguishes direct and evaluated removals from method definitions" do
    evidence = mutations_of(<<~RUBY)
      class << Class
        undef_method :new
      end
      Class.singleton_class.class_eval("remove_method :factory")
    RUBY

    assert evidence.possibly_changes?(:new, owners: Set["Class"])
    assert evidence.possibly_changes?(:factory, owners: Set["Class"])
    assert_not evidence.possibly_defines?(:new, owners: Set["Class"])
    assert_not evidence.possibly_changes?(:new, owners: Set["Other"])
  end

  test "possibly_changes? records named visibility changes without claiming a method was installed" do
    evidence = mutations_of(<<~RUBY)
      class << Class
        send(:private, :new)
      end
      Class.singleton_class.class_eval("protected :factory")
    RUBY

    assert evidence.possibly_changes?(:new, owners: Set["Class"])
    assert evidence.possibly_changes?(:factory, owners: Set["Class"])
    assert_not evidence.possibly_changes?(:new, owners: Set["Class"], visibility: false)
    assert_not evidence.possibly_defines?(:new, owners: Set["Class"])
  end

  test "possibly_changes? keeps the kind, receiver and names of changes with interpolated selectors" do
    evidence = mutations_of <<~'RUBY'
      class Receipt; end

      class << Class
        suffix = :ate
        __send__(:"priv#{suffix}", :new, :factory)
        __send__(:"undef_#{operation}", :archive)
      end
    RUBY

    %i[ new factory ].each { assert evidence.possibly_changes?(it, owners: Set["Class"]) }

    assert_not evidence.possibly_changes?(:factory, owners: Set["Class"], visibility: false)
    assert_not evidence.possibly_defines?(:new, owners: Set["Class"])
    assert evidence.possibly_changes?(:archive, owners: Set["Class"], visibility: false)
    assert_not evidence.possibly_changes?(:new, owners: Set["Receipt"])
  end

  test "possibly_changes? can disregard deferred mutations without a method name or receiver" do
    evidence = mutations_of <<~RUBY
      class Receipt; end

      callback do
        destination.public_send(operation, argument)
        destination.define_singleton_method(:publish) {}
        Receipt.define_singleton_method(method_name) {}
      end
    RUBY

    assert evidence.possibly_changes?(:archive, owners: Set["Invoice"])
    assert_not evidence.possibly_changes?(:archive, owners: Set["Invoice"], include_deferred_unbound: false)
    assert evidence.possibly_changes?(:publish, owners: Set["Invoice"], include_deferred_unbound: false)
    assert evidence.possibly_changes?(:archive, owners: Set["Receipt"], include_deferred_unbound: false)
  end

  private
    def mutations_of(source, additional_paths: [])
      path = create_file("lib/example.rb", source)
      flunk("Expected Rubydex to be available") unless RuboCop::ProjectIndexLoader.available?

      index = RuboCop::ProjectIndexLoader.build_index([ path, *additional_paths ])
      RuboCop::Callbacksystems::ProjectIndex::MethodMutations.new(index)
    end
end

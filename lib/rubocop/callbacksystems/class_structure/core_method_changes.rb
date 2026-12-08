# Reads application changes to the instance methods of Ruby's Class and Module.
class RuboCop::Callbacksystems::ClassStructure::CoreMethodChanges
  def initialize(declarations)
    @declarations = declarations
  end

  def changes?(*names)
    effects.any? { it.unqualified_change_to?(names) }
  end

  private
    attr_reader :declarations

    def effects
      @effects ||= %w[ Class Module ].flat_map { declarations.definitions_named(it) }.flat_map do |owner|
        declarations.instance_owners_of([ owner ], reopenings: true).flat_map do |fragment|
          RuboCop::Callbacksystems::Methods::EvaluatedDefinitions.effects_in(fragment.body)
        end
      end
    end
end

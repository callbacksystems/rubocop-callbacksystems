# Singleton method definitions and aliases visible to a class at a particular point in its loading sequence.
class RuboCop::Callbacksystems::ClassStructure::SingletonInstallations
  def initialize(owner, at:, declarations:)
    @owner = owner
    @at = at
    @declarations = declarations
  end

  def named(name)
    declarations.hierarchy_of(owner).lazy.filter_map { installation_in(it, name:) }
  end

  private
    attr_reader :owner, :at, :declarations

    def installation_in(definition, name:)
      ancestor = definition unless definition.equal?(owner)
      installation = declarations.singleton_installation_of(definition, name:, at:, ancestor:)
      if installation
        case declarations.precedes?(installation.statement, later: at, ancestor:)
        when true then installation
        when nil then installation.with(certain: false)
        end
      end
    end
end

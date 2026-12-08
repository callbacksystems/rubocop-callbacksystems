require "test_helper"

class RuboCop::Callbacksystems::Rails::ModelDeclarationTest < HelpersTestCase
  test "recognized? distinguishes declarations on the model from calls to other objects" do
    assert declaration("self.validates :name, presence: true").recognized?
    assert_not declaration("other.validates :name, presence: true").recognized?
    assert_not declaration("unrecognized :name").recognized?
  end

  test "names keeps the scope on the class and the attribute on instances" do
    scope = declaration("scope :recent, -> { all }")
    attribute = declaration("alias_attribute :nickname, :name")

    assert_equal [ "recent" ], scope.names(singleton: true)
    assert_empty scope.names(singleton: false)
    assert_includes attribute.names(singleton: false), "nickname_before_type_cast"
    assert_empty attribute.names(singleton: true)
  end

  test "names identifies association readers, collection IDs, and attachment scopes" do
    record = declaration("belongs_to :author")
    collection = declaration("has_many :entries")
    attachment = declaration("has_many_attached :photos")

    assert_includes record.names(singleton: false), "build_author"
    assert_includes collection.names(singleton: false), "entry_ids"
    assert_equal [ "with_attached_photos" ], attachment.names(singleton: true)
  end

  test "names includes generated attachment members and nested attribute writers" do
    files = declaration("has_many_attached :files")
    avatar = declaration("has_one_attached :avatar")
    nested = declaration("accepts_nested_attributes_for :entries, reject_if: :all_blank")

    assert_includes files.names(singleton: false), "files_blobs"
    assert_includes avatar.names(singleton: false), "avatar_attachment"
    assert_equal [ "entries_attributes=" ], nested.names(singleton: false)
  end

  test "names preserves uncertainty for computed names and custom validators" do
    assert_equal [ nil ], declaration("belongs_to association_name").names(singleton: false)
    assert_equal [ nil ], declaration("attribute attribute_name").names(singleton: false)
    assert_equal [ nil ], declaration("has_one_attached attachment_name").names(singleton: true)
    assert_equal [ nil ], declaration("validates :name, custom: true").names(singleton: true)
  end

  test "names preserves uncertainty when declarations lack literal inputs" do
    assert_equal [ nil ], declaration("scope").names(singleton: true)
    assert_equal [ nil ], declaration("validates").names(singleton: false)
    assert_equal [ nil ], declaration("validates_acceptance_of consent_attribute").names(singleton: false)
    assert_equal [ nil ], declaration("accepts_nested_attributes_for relation").names(singleton: false)
  end

  test "names identifies generated confirmation and acceptance attributes" do
    check = declaration("validates :email, confirmation: true")
    acceptance = declaration("validates_acceptance_of :agreement")

    assert_equal %w[ email_confirmation email_confirmation= ], check.names(singleton: false)
    assert_equal %w[ agreement agreement= ], acceptance.names(singleton: false)
    assert_empty check.names(singleton: true)
  end

  test "names leaves framework settings and ordinary validations without generated methods" do
    assert_empty declaration("attr_readonly :email").names(singleton: false)
    assert_empty declaration("validates :email, length: { maximum: 80 }").names(singleton: false)
  end

  private
    def declaration(source)
      node = call_node(source)

      RuboCop::Callbacksystems::Rails::ModelDeclaration.new(node, framework: RuboCop::Callbacksystems::Rails::FrameworkMethods.installed)
    end

    def call_node(source)
      ast = processed_source(source).ast
      ast.block_type? ? ast.send_node : ast
    end
end

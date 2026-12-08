require "test_helper"

class RuboCop::Callbacksystems::Rails::Concern::Statements::SiteTest < HelpersTestCase
  test "owner identifies the class executing the installation statement" do
    ast = processed_source("class Booking; prepend Checks; end").ast
    site = RuboCop::Callbacksystems::Rails::Concern::Statements::Site.new(ast.body, [])

    assert_same ast, site.owner
  end
end

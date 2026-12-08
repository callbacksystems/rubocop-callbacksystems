# Framework base classes and the corresponding names generated in Rails applications.
module RuboCop::Callbacksystems::Rails::ClassNames
  AREL = "Arel"
  RAILS_ENGINE = "Rails::Engine"
  RAILS_APPLICATION = "Rails::Application"

  ACTIVE_RECORD_BASE = "ActiveRecord::Base"
  APPLICATION_RECORD = "ApplicationRecord"
  ACTIVE_RECORD_BASES = [ ACTIVE_RECORD_BASE, APPLICATION_RECORD ]
  ACTIVE_RECORD_MIGRATION = "ActiveRecord::Migration"
  ACTIVE_RECORD_SCHEMA = "ActiveRecord::Schema"
  RECORD_INVALID = "ActiveRecord::RecordInvalid"
  ACTIVE_MODEL_VALIDATIONS = %w[ ActiveModel::API ActiveModel::Model ActiveModel::Validations ]
  ACTIVE_MODEL_ATTRIBUTES = "ActiveModel::Attributes"
  ACTIVE_MODEL_VALIDATOR = "ActiveModel::Validator"
  ACTIVE_MODEL_EACH_VALIDATOR = "ActiveModel::EachValidator"

  ACTION_CONTROLLER_BASES = %w[ ActionController::Base ActionController::API ActionController::Metal ]
  APPLICATION_CONTROLLER = "ApplicationController"

  ACTIVE_JOB_BASE = "ActiveJob::Base"
  APPLICATION_JOB = "ApplicationJob"

  ACTION_CABLE_CHANNEL_BASE = "ActionCable::Channel::Base"
  APPLICATION_CABLE_CHANNEL = "ApplicationCable::Channel"

  TEST_BASES = %w[
    ActiveSupport::TestCase
    ActionDispatch::IntegrationTest
    ActionController::TestCase
    ActionMailer::TestCase
    ActionView::TestCase
    ActiveJob::TestCase
    ActionCable::TestCase
    ActionCable::Channel::TestCase
  ]
end

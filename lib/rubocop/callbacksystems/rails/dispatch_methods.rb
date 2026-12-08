# Active Job and Action Mailer entry points that run or enqueue work.
module RuboCop::Callbacksystems::Rails::DispatchMethods
  IMMEDIATE = %i[ deliver_now deliver_now! perform_now ]
  DEFERRED_SUFFIX = "_later"
  DEFERRED_WITH_BANG = %i[ deliver_later! ]
end

# Changes RuboCop's last-resort Ruby version for this plugin's configurations.
module RuboCop::Callbacksystems::TargetRubyDefault
  private
    def find_version
      @config.key?("Callbacksystems") ? 4.0 : super
    end
end

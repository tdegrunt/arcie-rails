class ApplicationController < ActionController::Base
  before_action :set_current_user

  # The demo app has no sign in, everyone is the first user
  def current_user
    @current_user ||= User.order(:created_at).first
  end
  helper_method :current_user

  private

  def set_current_user
    Current.user = current_user
  end
end

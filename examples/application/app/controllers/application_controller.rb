# rbs_inline: enabled

class ApplicationController < ActionController::Base
  protect_from_forgery with: :exception

  rescue_from SolidObjects::Unauthorized do
    head :forbidden
  end
end

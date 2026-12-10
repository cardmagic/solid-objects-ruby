# rbs_inline: enabled

class ApplicationController < ActionController::Base
  rescue_from SolidObjects::Unauthorized do
    head :forbidden
  end
end

# frozen_string_literal: true

ENV["RAILS_ENV"] = "test"

require "minitest"
require "active_support/testing/autorun"
require "solid_objects"

class ActiveSupport::TestCase
  setup do
    SolidObjects.reset!
    SolidObjects.configuration.authorize_message = ->(**) { true }
    SolidObjects.configuration.authorize_query = ->(**) { true }
    SolidObjects.configuration.authorize_destroy = ->(**) { true }
  end

  private

  # Prefer the bundle this process was launched with so CI jobs that set
  # BUNDLE_GEMFILE also exercise that bundle in child processes. Expand the
  # path because some children change directories.
  def bundle_gemfile
    selected = ENV["BUNDLE_GEMFILE"]
    return File.expand_path(selected) unless selected.nil? || selected.empty?

    File.expand_path("../Gemfile", __dir__)
  end
end

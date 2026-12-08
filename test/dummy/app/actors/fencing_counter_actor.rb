# frozen_string_literal: true
# rbs_inline: enabled

class FencingCounterActor < SolidObjects::Actor
  attribute :count, default: 0

  # @rbs () -> Integer
  def increment
    self.count += 1
  end
end

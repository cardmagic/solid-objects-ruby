# rbs_inline: enabled

class RoomTurnSweepJob < ApplicationJob
  def perform
    Room.turn_due(Time.current).find_each(&:skip_turn)
  end
end

# rbs_inline: enabled

class Room < ApplicationRecord
  TURN_DURATION = 60.seconds

  scope :turn_due, ->(now) { where(turn_deadline: ..now) }

  def advance_turn!
    update!(turn_number: turn_number + 1, turn_deadline: TURN_DURATION.from_now)
  end

  def skip_turn
    advance_turn!
    true
  rescue ActiveRecord::StaleObjectError
    false
  end
end

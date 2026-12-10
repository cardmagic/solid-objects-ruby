# rbs_inline: enabled

class ChatSession < SolidObjects::Actor
  FOLLOW_UP_AFTER = 10.minutes

  attribute :turns, default: -> { [] }
  attribute :follow_ups, default: -> { [] }

  def say(turn_id:, text:)
    return turn_id if turns.any? { |turn| turn.fetch("turn_id") == turn_id }

    self.turns = turns + [ { "turn_id" => turn_id, "text" => text, "reply" => nil } ]
    emit(:generate_reply, turn_id:, text:, on_success: :apply_reply)
    schedule(at: FOLLOW_UP_AFTER.from_now).follow_up(turn_id:)
    turn_id
  end

  def apply_reply(effect_id:, arguments:, result:)
    return unless arguments.fetch("turn_id") == latest_turn_id

    self.turns = turns[0...-1] + [ turns.last.merge("reply" => result.fetch("text")) ]
  end

  def follow_up(turn_id:)
    return unless turn_id == latest_turn_id

    self.follow_ups = follow_ups + [ turn_id ]
  end

  private

  def latest_turn_id
    turns.last&.fetch("turn_id")
  end
end

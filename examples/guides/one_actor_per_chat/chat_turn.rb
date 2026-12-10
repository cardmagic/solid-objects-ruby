# rbs_inline: enabled

class ChatTurn
  def self.submit(user:, chat_id:, turn_id:, text:)
    ChatSession.ref(chat_id)
      .async(idempotency_key: "turn:#{turn_id}", authorization_context: user)
      .say(turn_id:, text:)
  end
end

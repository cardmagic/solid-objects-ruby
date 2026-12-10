# rbs_inline: enabled

ChatUser = Data.define(:user_id) do
  def owns_chat?(chat_id)
    Chat.exists?(id: chat_id, user_id:)
  end
end

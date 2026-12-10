# rbs_inline: enabled

SolidObjects.register_effect(:generate_reply) do |arguments, context|
  reply = ChatReply.find_or_create_by!(effect_id: context.id) do |new_reply|
    new_reply.text = StandInModel.reply_to(arguments.fetch("text"))
  end
  { "text" => reply.text }
end

SolidObjects.configure do |configuration|
  chat_owner = lambda do |actor_type:, actor_id:, authorization_context:, **|
    return false unless authorization_context.is_a?(ChatUser)
    return false unless actor_type == "ChatSession"

    authorization_context.owns_chat?(actor_id)
  end

  configuration.authorize_message = lambda do |operation:, **request|
    operation == "say" && chat_owner.call(**request)
  end
  configuration.authorize_query = chat_owner
end

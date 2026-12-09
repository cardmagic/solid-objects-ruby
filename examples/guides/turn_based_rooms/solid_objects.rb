# rbs_inline: enabled

SolidObjects.configure do |configuration|
  room_member = lambda do |actor_type:, actor_id:, authorization_context:, **|
    actor_type == "GameRoom" &&
      authorization_context.is_a?(RoomPlayer) &&
      authorization_context.member_of?(actor_id)
  end

  configuration.authorize_message = lambda do |operation:, arguments:, authorization_context:, **request|
    return false unless room_member.call(authorization_context:, **request)

    player_arguments = arguments.symbolize_keys
    return Array(player_arguments[:players]).include?(authorization_context.player_id) if operation == "start"
    return false unless operation == "play"

    player_arguments[:player_id] == authorization_context.player_id
  end
  configuration.authorize_query = room_member
end

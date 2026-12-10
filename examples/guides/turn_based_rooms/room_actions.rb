# rbs_inline: enabled

module RoomActions
  def self.start(player:, room_id:, players:)
    GameRoom.ref(room_id).sync(authorization_context: player).start(players:)
  end

  def self.play(player:, room_id:, move:, turn_number:)
    GameRoom.ref(room_id)
      .async(authorization_context: player)
      .play(player_id: player.player_id, move:, turn_number:)
  end

  def self.reconnect(player:, room_id:, last_seen_turn_number:)
    room = GameRoom.ref(room_id).snapshot(authorization_context: player)
    return nil unless room.players.include?(player.player_id)

    { room:, changed: room.turn_number != last_seen_turn_number }
  end
end

# rbs_inline: enabled

RoomPlayer = Data.define(:player_id, :room_ids) do
  def member_of?(room_id)
    room_ids.include?(room_id)
  end
end

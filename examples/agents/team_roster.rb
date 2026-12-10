# rbs_inline: enabled

class TeamRoster < SolidObjects::Actor
  MAX_MEMBERS = 3

  attribute :members, default: -> { [] }

  def add_members(player_ids:)
    player_ids.each do |player_id|
      next if members.include?(player_id)
      reject(:team_full, "The team is full") if members.size >= MAX_MEMBERS

      self.members = members + [ player_id ]
      send_to(PlayerTeams.ref(player_id)).joined(team_id: actor_id)
    end
    members
  end
end

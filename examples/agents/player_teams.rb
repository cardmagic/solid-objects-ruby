# rbs_inline: enabled

class PlayerTeams < SolidObjects::Actor
  attribute :team_ids, default: -> { [] }

  query :teams do
    team_ids
  end

  def joined(team_id:)
    return team_ids if team_ids.include?(team_id)

    self.team_ids = team_ids + [ team_id ]
  end
end

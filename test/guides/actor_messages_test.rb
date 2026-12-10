# frozen_string_literal: true

require_relative "guide_test_helper"
require_relative "../../examples/agents/player_teams"
require_relative "../../examples/agents/team_roster"

class ActorMessagesGuideTest < ActiveSupport::TestCase
  include SolidObjects::TestHelper

  ROOT = File.expand_path("../..", __dir__)
  SEND_TO_FORM = "`send_to(Other.ref(id)).operation(...)`"

  class WaitingTeamRoster < SolidObjects::Actor
    actor_type "agent-guide-waiting-team-roster"

    def add_member(player_id:)
      PlayerTeams.ref(player_id).joined(team_id: actor_id)
    end

    def add_member_with_sync(player_id:)
      PlayerTeams.ref(player_id).sync.joined(team_id: actor_id)
    end
  end

  setup do
    PlayerTeams.ensure_registered!
    TeamRoster.ensure_registered!
    WaitingTeamRoster.ensure_registered!
  end

  test "the target receives the message only after the source turn commits" do
    members = TeamRoster.ref("team-commit").add_members(player_ids: [ "ada", "grace" ])

    assert_equal [ "ada", "grace" ], members
    assert_equal [], PlayerTeams.ref("ada").teams

    drain_solid_objects(roles: [ :effects, :actors ])

    assert_equal [ "team-commit" ], PlayerTeams.ref("ada").teams
    assert_equal [ "team-commit" ], PlayerTeams.ref("grace").teams
  end

  test "a repeated message changes the target once" do
    TeamRoster.ref("team-repeat").add_members(player_ids: [ "ada" ])
    drain_solid_objects(roles: [ :effects, :actors ])

    PlayerTeams.ref("ada").joined(team_id: "team-repeat")

    assert_equal [ "team-repeat" ], PlayerTeams.ref("ada").teams
  end

  test "the target receives no message when the source turn rolls back" do
    team = TeamRoster.ref("team-full")
    team.add_members(player_ids: [ "ada", "grace" ])
    drain_solid_objects(roles: [ :effects, :actors ])

    rejection = assert_raises(SolidObjects::Rejected) do
      team.add_members(player_ids: [ "hopper", "lovelace" ])
    end
    drain_solid_objects(roles: [ :effects, :actors ])

    assert_equal "team_full", rejection.code
    assert_equal [], PlayerTeams.ref("hopper").teams
    assert_equal [ "ada", "grace" ], SolidObjects::Instance.find_by!(actor_id: "team-full").state.fetch("members")
  end

  test "a synchronous call from actor code to another actor fails with ActorCallCycle" do
    SolidObjects.configuration.max_attempts = 1
    team = WaitingTeamRoster.ref("team-waiting")

    errors = [
      assert_raises(SolidObjects::MessageFailed) { team.add_member(player_id: "ada") },
      assert_raises(SolidObjects::MessageFailed) { team.add_member_with_sync(player_id: "grace") }
    ]

    assert_equal [ "SolidObjects::ActorCallCycle" ] * 2, errors.map { |error| error.details.fetch("class") }
    assert_empty SolidObjects::Message.where(actor_type: PlayerTeams.actor_type)
  end

  test "with the default retries, a direct caller sees SyncTimeout and the message records ActorCallCycle" do
    assert_raises(SolidObjects::SyncTimeout) do
      WaitingTeamRoster.ref("team-timeout").sync(timeout: 0.5).add_member(player_id: "ada")
    end

    message = SolidObjects::Message.find_by!(actor_id: "team-timeout")
    assert_equal "SolidObjects::ActorCallCycle", message.error.fetch("class")
    refute message.dead?
  end

  test "the turn retries ActorCallCycle until the message is a dead letter" do
    SolidObjects.configuration.retry_delay = ->(_attempt) { 0 }
    message_reference = WaitingTeamRoster.ref("team-dead").async.add_member(player_id: "ada")

    drain_solid_objects(roles: [ :actors ])

    message = SolidObjects::Message.find(message_reference.id)
    assert message.dead?
    assert_equal SolidObjects.configuration.max_attempts, message.attempt_count
    assert_equal "SolidObjects::ActorCallCycle", message.error.fetch("class")
  end

  test "the agent guide names ActorCallCycle and the send_to form in its mistakes and troubleshooting tables" do
    [ mistakes_table, troubleshooting_table ].each do |table|
      assert_includes actor_call_cycle_row(table), SEND_TO_FORM
    end
  end

  test "the troubleshooting row names what a caller of the failed turn sees" do
    row = actor_call_cycle_row(troubleshooting_table)

    [ "`SolidObjects::SyncTimeout`", "`SolidObjects::MessageFailed`", "dead letter" ].each do |symptom|
      assert_includes row, symptom
    end
  end

  private

  def agent_guide
    File.read(File.join(ROOT, "docs/agents.md"))
  end

  def mistakes_table
    agent_guide[/^Avoid these mistakes:\n(.*?)\n\n/m, 1] || flunk("docs/agents.md has no mistakes table")
  end

  def troubleshooting_table
    agent_guide[/^## 10\. Troubleshooting\n(.*?)(?=^## )/m, 1] || flunk("docs/agents.md has no troubleshooting section")
  end

  def actor_call_cycle_row(table)
    table.lines.find { |line| line.include?("SolidObjects::ActorCallCycle") } ||
      flunk("a table in docs/agents.md does not name SolidObjects::ActorCallCycle")
  end
end

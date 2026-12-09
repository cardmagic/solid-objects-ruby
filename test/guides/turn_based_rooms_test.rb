# frozen_string_literal: true

require_relative "guide_test_helper"
require_relative "../../examples/guides/turn_based_rooms/memory_rooms"
require_relative "../../examples/guides/turn_based_rooms/room"
require_relative "../../examples/guides/turn_based_rooms/room_turn_sweep_job"
require_relative "../../examples/compare/game_room/game_room"
require_relative "../../examples/guides/turn_based_rooms/room_player"
require_relative "../../examples/guides/turn_based_rooms/room_actions"

class TurnBasedRoomsGuideTest < ActiveSupport::TestCase
  include SolidObjects::TestHelper

  WAIT_SECONDS = 15

  setup do
    GuideSchema.reset
    load File.expand_path("../../examples/guides/turn_based_rooms/solid_objects.rb", __dir__)
    GameRoom.ensure_registered!
    @alice = RoomPlayer.new(player_id: "alice", room_ids: [ "room-1", "room-2" ])
    @bob = RoomPlayer.new(player_id: "bob", room_ids: [ "room-1", "room-2" ])
    @carol = RoomPlayer.new(player_id: "carol", room_ids: [ "room-1" ])
    @mallory = RoomPlayer.new(player_id: "mallory", room_ids: [])
  end

  test "a new instance of the in-memory rooms has no room and no timer after a restart" do
    before_restart = MemoryRooms.new
    before_restart.start(room_id: "room-1", players: [ "alice", "bob" ])
    assert_equal({ players: [ "alice", "bob" ], turn_number: 0 }, before_restart.room("room-1"))
    assert_equal 1, before_restart.pending_timers

    before_restart.close
    after_restart = MemoryRooms.new

    assert_nil after_restart.room("room-1")
    assert_equal 0, after_restart.pending_timers
  ensure
    before_restart&.close
    after_restart&.close
  end

  test "a room row survives a reopen of the database" do
    room = Room.create!(players: [ "alice", "bob" ], turn_deadline: Room::TURN_DURATION.from_now)

    ActiveRecord::Base.connection_pool.disconnect!
    reopened = Room.find(room.id)

    assert_equal [ "alice", "bob" ], reopened.players
    assert_equal 0, reopened.turn_number
    assert_in_delta room.turn_deadline, reopened.turn_deadline, 1
  end

  test "a write from a stale lock_version fails, so two sweeps skip a turn once" do
    room = Room.create!(players: [ "alice", "bob" ], turn_deadline: 1.second.ago)
    first_sweep = Room.find(room.id)
    second_sweep = Room.find(room.id)
    stale_move = Room.find(room.id)

    assert first_sweep.skip_turn
    refute second_sweep.skip_turn
    assert_raises(ActiveRecord::StaleObjectError) { stale_move.advance_turn! }
    assert_equal 1, room.reload.turn_number
  end

  test "the sweep job finds the due room and skips its turn" do
    due = Room.create!(players: [ "alice", "bob" ], turn_deadline: 1.second.ago)
    waiting = Room.create!(players: [ "carol", "dave" ], turn_deadline: Room::TURN_DURATION.from_now)
    assert_equal [ due.id ], Room.turn_due(Time.current).ids

    RoomTurnSweepJob.perform_now

    assert_equal 1, due.reload.turn_number
    assert_operator due.turn_deadline, :>, Time.current
    assert_equal 0, waiting.reload.turn_number
    assert_empty Room.turn_due(Time.current)
  end

  test "moves for one room apply in arrival order, one room holds one timer, and a second room keeps its own state" do
    start_room("room-1")
    start_room("room-2")
    [ [ @alice, "e4", 0 ], [ @bob, "e5", 1 ], [ @alice, "Nf3", 2 ] ].each do |player, move, turn_number|
      RoomActions.play(player:, room_id: "room-1", move:, turn_number:)
    end
    RoomActions.play(player: @alice, room_id: "room-2", move: "d4", turn_number: 0)

    drain_solid_objects(roles: [ :actors ])

    assert_equal [ "e4", "e5", "Nf3" ], moves("room-1")
    assert_equal 3, room("room-1").turn_number
    assert_equal [ "d4" ], moves("room-2")
    assert_equal 1, room("room-2").turn_number
    assert_equal 1, turn_timers("room-1").count
    assert_equal 1, turn_timers("room-2").count
  end

  test "a stale or out-of-turn move is rejected and changes nothing" do
    start_room("room-1")
    RoomActions.play(player: @alice, room_id: "room-1", move: "e4", turn_number: 0)
    drain_solid_objects(roles: [ :actors ])

    out_of_turn = RoomActions.play(player: @alice, room_id: "room-1", move: "d4", turn_number: 1)
    stale = RoomActions.play(player: @bob, room_id: "room-1", move: "e5", turn_number: 0)
    drain_solid_objects(roles: [ :actors ])

    assert_equal "not_your_turn", rejection_code(out_of_turn, @alice)
    assert_equal "stale_turn", rejection_code(stale, @bob)
    assert_equal [ "e4" ], moves("room-1")
    assert_equal 1, room("room-1").turn_number
  end

  test "a due turn timeout runs once after a graceful restart on the same database and skips the turn" do
    runtime = start_runtime
    start_room("room-1")
    runtime.stop
    assert_empty room("room-1").skipped_turns

    turn_timers("room-1").update_all(next_run_at: 1.minute.ago)
    runtime = start_runtime
    wait_for("the timeout of turn 0") { room("room-1").turn_number == 1 }
    runtime.stop

    assert_equal [ 0 ], room("room-1").skipped_turns
    assert_equal 1, room("room-1").turn_number
    assert_equal 1, turn_timers("room-1").count
    assert_operator turn_timers("room-1").first.next_run_at, :>, Time.current
    assert_equal 0, drain_solid_objects
  ensure
    runtime&.stop
  end

  test "a timeout that arrives after a move leaves the turn unchanged and records no skip" do
    start_room("room-1")
    RoomActions.play(player: @alice, room_id: "room-1", move: "e4", turn_number: 0)

    assert_equal 1, run_due_reminders(now: (GameRoom::TURN_DURATION + 1.second).from_now)
    drain_solid_objects(roles: [ :actors ])

    assert_equal 1, room("room-1").turn_number
    assert_empty room("room-1").skipped_turns
    assert_equal 1, turn_timers("room-1").count
  end

  test "a player's async move, its status, and its result are allowed with the same context" do
    start_room("room-1")

    move = RoomActions.play(player: @alice, room_id: "room-1", move: "e4", turn_number: 0)
    assert_equal "ready", move.status(authorization_context: @alice)
    drain_solid_objects(roles: [ :actors ])

    assert_equal "completed", move.status(authorization_context: @alice)
    assert_equal 1, move.result(authorization_context: @alice)
  end

  test "a caller who submits a move for another player is not authorized" do
    start_room("room-1")

    assert_raises(SolidObjects::Unauthorized) do
      GameRoom.ref("room-1").async(authorization_context: @bob).play(player_id: "alice", move: "e4", turn_number: 0)
    end
    assert_raises(SolidObjects::Unauthorized) do
      GameRoom.ref("room-1").sync(authorization_context: @bob).play(player_id: "alice", move: "e4", turn_number: 0)
    end
    assert_empty moves("room-1")
  end

  test "a caller cannot run the turn timeout" do
    start_room("room-1")

    assert_raises(SolidObjects::Unauthorized) do
      GameRoom.ref("room-1").async(authorization_context: @alice).turn_timeout(turn_number: 0)
    end
    assert_raises(SolidObjects::Unauthorized) do
      GameRoom.ref("room-1").sync(authorization_context: @alice).turn_timeout(turn_number: 0)
    end
    assert_raises(SolidObjects::Unauthorized) do
      GameRoom.ref("room-1").async(authorization_context: @alice).turn_timeout(turn_number: 0, player_id: "alice")
    end
    assert_equal 0, room("room-1").turn_number
    assert_empty room("room-1").skipped_turns
  end

  test "a member of the room who is not in the player list cannot start it" do
    assert_raises(SolidObjects::Unauthorized) do
      RoomActions.start(player: @carol, room_id: "room-1", players: [ "alice", "bob" ])
    end
    assert_equal 0, SolidObjects::Message.where(actor_id: "room-1").count

    start_room("room-1")

    assert_equal [ "alice", "bob" ], room("room-1").players
  end

  test "a caller outside the room cannot start it, move in it, or read it" do
    start_room("room-1")

    assert_raises(SolidObjects::Unauthorized) do
      RoomActions.start(player: @mallory, room_id: "room-3", players: [ "mallory", "eve" ])
    end
    assert_raises(SolidObjects::Unauthorized) do
      RoomActions.play(player: @mallory, room_id: "room-1", move: "e4", turn_number: 0)
    end
    assert_raises(SolidObjects::Unauthorized) do
      RoomActions.reconnect(player: @mallory, room_id: "room-1", last_seen_turn_number: 0)
    end
    assert_equal 0, SolidObjects::Message.where(actor_id: "room-3").count
    assert_empty moves("room-1")
  end

  test "after a restart, a room member reconnects to the current room and a player who is not in the game gets nothing" do
    runtime = start_runtime
    start_room("room-1")
    RoomActions.play(player: @alice, room_id: "room-1", move: "e4", turn_number: 0)
    wait_for("the move of turn 0") { room("room-1").turn_number == 1 }
    runtime.stop
    runtime = start_runtime

    reconnected = RoomActions.reconnect(player: @bob, room_id: "room-1", last_seen_turn_number: 0)
    current = RoomActions.reconnect(player: @bob, room_id: "room-1", last_seen_turn_number: 1)

    assert reconnected.fetch(:room).players.include?("bob")
    refute reconnected.fetch(:room).players.include?("carol")
    assert_equal [ "e4" ], reconnected.fetch(:room).moves.map { |entry| entry.fetch("move") }
    assert_equal 1, reconnected.fetch(:room).turn_number
    assert reconnected.fetch(:changed)
    refute current.fetch(:changed)
    assert_nil RoomActions.reconnect(player: @carol, room_id: "room-1", last_seen_turn_number: 0)
  ensure
    runtime&.stop
  end

  private

  def start_room(room_id)
    RoomActions.start(player: @alice, room_id:, players: [ "alice", "bob" ])
  end

  def room(room_id)
    GameRoom.ref(room_id).snapshot(authorization_context: @alice)
  end

  def moves(room_id)
    room(room_id).moves.map { |entry| entry.fetch("move") }
  end

  def turn_timers(room_id)
    SolidObjects::Reminder.where(actor_id: room_id, operation: "turn_timeout")
  end

  def rejection_code(move, player)
    assert_raises(SolidObjects::Rejected) { move.result(authorization_context: player) }.code
  end

  def start_runtime
    SolidObjects::Supervisor.new.tap(&:start)
  end

  def wait_for(description)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + WAIT_SECONDS
    until yield
      if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        flunk "#{description} did not arrive within #{WAIT_SECONDS} seconds"
      end
      sleep 0.05
    end
  end
end

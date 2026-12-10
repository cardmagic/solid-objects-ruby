# Keep turn-based room state through restarts in Rails

A board game, a draft, or an auction round runs in turns. Many Rails apps keep each room and its turn timer in process memory. A restart loses both. This guide shows the failure, then the plain Rails fix, then one Solid Objects actor (from the `solid_objects` gem) for each room. Each claim has a test in [`test/guides/turn_based_rooms_test.rb`](../../test/guides/turn_based_rooms_test.rb).

## 1. The failure: the room and its timer in process memory

```ruby
class MemoryRooms
  TURN_DURATION = 60.seconds

  def initialize
    @rooms = {}
    @timers = {}
    @lock = Mutex.new
  end

  def start(room_id:, players:)
    @lock.synchronize do
      @rooms[room_id] = { players:, turn_number: 0 }
      start_turn_timer(room_id)
    end
  end

  def room(room_id)
    @lock.synchronize { @rooms[room_id] }
  end

  def pending_timers
    @lock.synchronize { @timers.count { |_room_id, timer| timer.pending? } }
  end

  def close
    @lock.synchronize do
      @timers.each_value(&:cancel)
      @timers.clear
    end
  end

  private

  def start_turn_timer(room_id)
    @timers[room_id]&.cancel
    @timers[room_id] = Concurrent::ScheduledTask.execute(TURN_DURATION.to_i) { skip_turn(room_id) }
  end

  def skip_turn(room_id)
    @lock.synchronize do
      room = @rooms.fetch(room_id)
      @rooms[room_id] = room.merge(turn_number: room.fetch(:turn_number) + 1)
      start_turn_timer(room_id)
    end
  end
end
```

The Ruby hash holds the room state in one process. The scheduled task holds the turn timer in a thread pool of that process. Neither survives a restart. A deploy or a crash loses both. A second Puma or Sidekiq process has its own memory, so it cannot read the room or cancel the timer.

The test "a new instance of the in-memory rooms has no room and no timer after a restart" starts a room and sees one pending timer. Then it calls `close`, as a process exit does, and makes a new `MemoryRooms`. The new instance has no room and no timer.

## 2. The plain Rails fix: one row for each room

Store each room in a row. Keep the turn number and the turn deadline in the row. Add a `lock_version` column, so that Rails uses optimistic locking.

```ruby
class CreateRooms < ActiveRecord::Migration[7.1]
  def change
    create_table :rooms do |table|
      table.json :players, null: false
      table.integer :turn_number, null: false, default: 0
      table.datetime :turn_deadline
      table.integer :lock_version, null: false, default: 0
      table.timestamps
    end
    add_index :rooms, :turn_deadline
  end
end
```

```ruby
class Room < ApplicationRecord
  TURN_DURATION = 60.seconds

  scope :turn_due, ->(now) { where(turn_deadline: ..now) }

  def advance_turn!
    update!(turn_number: turn_number + 1, turn_deadline: TURN_DURATION.from_now)
  end

  def skip_turn
    advance_turn!
    true
  rescue ActiveRecord::StaleObjectError
    false
  end
end
```

```ruby
class RoomTurnSweepJob < ApplicationJob
  def perform
    Room.turn_due(Time.current).find_each(&:skip_turn)
  end
end
```

- The row survives a restart because the database keeps it.
- `lock_version` makes a save from an old copy of the row fail with `ActiveRecord::StaleObjectError`. An old copy cannot replace a newer one.
- `turn_deadline` keeps the timer in the database. `RoomTurnSweepJob` finds the rooms whose deadline has passed and skips their turns.
- `skip_turn` returns `false` when another write changed the row first. The sweep then leaves that room alone, because a move or a second sweep already moved the turn.

The application still owns these parts:

- The retry on a stale write. A move that raises `ActiveRecord::StaleObjectError` must reload the row, check the turn again, and save again or refuse.
- The sweep. Something must run `RoomTurnSweepJob` often, for example a recurring job.
- The rule that only one process applies each timeout. Here `lock_version` makes the second write fail. Every write to the row must go through Active Record, so that Rails checks `lock_version`.

The tests:

- "a room row survives a reopen of the database" closes every database connection and reads the room again.
- "a write from a stale lock_version fails, so two sweeps skip a turn once" loads one row three times. The first sweep skips the turn. The second sweep and the stale move fail.
- "the sweep job finds the due room and skips its turn" runs the job with one due room and one room that is not due.

## 3. One actor for each room

The actor below is the tested room in this repository. The [Temporal comparison](../compare/temporal.md) uses the same file, so there is one tested room.

```ruby
class GameRoom < SolidObjects::Actor
  TURN_DURATION = 60.seconds

  attribute :players, default: -> { [] }
  attribute :turn_number, default: 0
  attribute :moves, default: -> { [] }
  attribute :skipped_turns, default: -> { [] }

  def start(players:)
    return turn_number if self.players.any?
    reject(:not_enough_players, "The game needs two players") if players.uniq.size < 2

    self.players = players.uniq
    start_turn_timer
    turn_number
  end

  def play(player_id:, move:, turn_number:)
    reject(:not_started, "The game has not started") if players.empty?
    reject(:stale_turn, "That turn already ended") unless turn_number == self.turn_number
    reject(:not_your_turn, "It is not your turn") unless player_id == current_player

    self.moves = moves + [ { "player_id" => player_id, "move" => move, "turn_number" => turn_number } ]
    next_turn
  end

  def turn_timeout(turn_number:)
    return self.turn_number unless turn_number == self.turn_number

    self.skipped_turns = skipped_turns + [ turn_number ]
    next_turn
  end

  private

  def current_player
    players[turn_number % players.size]
  end

  def next_turn
    self.turn_number += 1
    start_turn_timer
    turn_number
  end

  def start_turn_timer
    schedule(at: TURN_DURATION.from_now).turn_timeout(turn_number:)
  end
end
```

Each room is one `GameRoom` actor. The actor ID is the room ID.

- `start` seats the players and starts the turn timer. A second `start` changes nothing.
- `play` takes the turn number that the client saw. A move for an old turn is rejected with `stale_turn`. A move from the wrong player is rejected with `not_your_turn`. A rejected move changes nothing.
- The moves for one room apply one at a time, in the order that they arrived. Two rooms do not share a mailbox, so each room keeps its own state.
- `schedule(at: TURN_DURATION.from_now).turn_timeout(turn_number:)` stores the timer in the database in the same commit as the move. The reminder has no `key:`, so its name is the operation. Each room holds one turn timer, and each move moves it. See [reminders](../reminders.md).
- `turn_timeout` compares its turn number with the current turn. A timeout for a turn that already ended changes nothing, so a late timer cannot skip a turn that already moved.

The tests:

- "moves for one room apply in arrival order, one room holds one timer, and a second room keeps its own state" queues three moves for one room and one move for a second room before a worker runs.
- "a stale or out-of-turn move is rejected and changes nothing" sends a move out of turn and a move for an old turn.
- "a timeout that arrives after a move leaves the turn unchanged and records no skip" delivers the timer for turn 0 after the move for turn 0.

## A timeout that survives a restart

A due timeout runs once after the runtime is stopped gracefully and started again on the same database. The test "a due turn timeout runs once after a graceful restart on the same database and skips the turn" does these steps:

1. It starts the runtime and starts a room. The turn timer is a row in the database.
2. It stops the runtime gracefully.
3. It moves the due time of the timer into the past. This stands in for a stop that lasts longer than `TURN_DURATION`.
4. It starts a new runtime on the same database and waits for the turn to change.
5. It stops the runtime. Turn 0 is skipped once, the room is on turn 1, the room holds one timer for turn 1, and no work remains.

The tests start and stop `SolidObjects::Supervisor` in the test process. `bundle exec solid_objects start` runs the same supervisor, and SIGTERM calls the same `stop`. In production, run `bundle exec solid_objects start`. A timer that falls due while the process is stopped stays in the database and runs after the process starts again.

## 4. Who may play

The generated policies deny every call. The application passes the authenticated player as `authorization_context:` on each call.

```ruby
RoomPlayer = Data.define(:player_id, :room_ids) do
  def member_of?(room_id)
    room_ids.include?(room_id)
  end
end
```

The controller makes a `RoomPlayer` from the signed-in user. Room membership comes from the application's own data: `room_ids` lists the rooms that the user joined, from the application's own tables. The `players` list for `start` also comes from the application's seat data, not from the client. Solid Objects does not keep room membership for you.

```ruby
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
```

The policy does these checks:

1. It denies an actor type other than `GameRoom`, a context that is not a `RoomPlayer`, and a player who is not a member of the room.
2. It allows `start` only when the `players` argument includes the authenticated player. A member of the room cannot start a game in which that member has no seat.
3. It allows `play` only when the `player_id` argument is the authenticated player. One player cannot move for another.
4. It denies every other operation. A caller cannot run `turn_timeout`. Only the runtime runs it, from the reminder, and a reminder delivery does not go through the policy.
5. It allows a snapshot for a member of the room.

The player policy reads `player_id` from `arguments` with either key type, for example `arguments.symbolize_keys[:player_id]` or `arguments.with_indifferent_access`. The `async` call passes symbol keys. A later `status` or `result` call checks the policy again with the stored arguments, which have string keys. See [authorization policies](../authorization.md).

The controller sends each call through `RoomActions`:

```ruby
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
```

The tests:

- "a player's async move, its status, and its result are allowed with the same context" calls `async`, then `status` and `result` with the same context.
- "a caller who submits a move for another player is not authorized" expects `SolidObjects::Unauthorized` from `async` and from `sync`.
- "a caller cannot run the turn timeout" expects `SolidObjects::Unauthorized`, also when the caller adds its own `player_id`.
- "a member of the room who is not in the player list cannot start it" expects `SolidObjects::Unauthorized` and no message for the room.
- "a caller outside the room cannot start it, move in it, or read it" expects `SolidObjects::Unauthorized` for each call.

## Reconnect: send the current room

After a reconnect or a server restart, the client asks for the room again. `RoomActions.reconnect` reads the room with `reference.snapshot(authorization_context:)`. A snapshot reads the committed state. It does not need a running worker.

- The policy refuses a caller outside the room with `SolidObjects::Unauthorized`.
- The application checks membership itself with `snapshot.players.include?(player_id)`. A user who joined the room in the application's data but has no seat in the game, for example after the game started, gets `nil`.
- For a player in the game, `reconnect` compares `turn_number` with the turn that the client last saw. A different value shows that the room changed and the client missed a move or a timeout.

Ruby snapshots carry no revision. The guide uses `turn_number` as the last-seen marker. In `GameRoom`, every change after `start` moves `turn_number`, so the marker is enough for this room.

The test "after a restart, a room member reconnects to the current room and a player who is not in the game gets nothing" plays a move, stops the runtime gracefully, and starts it again. Then the member gets the room with the move and `changed: true`, and a player with no seat gets `nil`.

## Run the tests

From a clone of the gem:

```bash
bundle install
bundle exec ruby -Itest test/guides/turn_based_rooms_test.rb
```

The tests use a temporary SQLite database and need no other service. `bundle exec rake test` runs them with the rest of the suite.

## What the tests prove

- The in-memory room and its timer are gone after a restart.
- The room row survives a reopen, a write from a stale `lock_version` fails, and the sweep finds the due room.
- The moves for one room apply in arrival order. A stale or out-of-turn move is rejected and changes nothing. A second room keeps its own state. One room holds one timer.
- A due timeout runs once after the runtime is stopped gracefully and started again on the same database, and it skips the turn.
- A timeout that arrives after a move cannot skip the next turn.
- A player cannot move for another player, and a caller cannot run the timeout.
- After a restart, a member reads the current room, and a player with no seat gets nothing.

## What the tests do not prove

- The tests do not stop a process in the middle of a turn. They show recovery after a graceful restart only.
- Solid Objects does not give exactly-once delivery. A timeout can arrive more than once, so `turn_timeout` checks the turn number before it changes anything.
- The restart tests run the supervisor in the test process, not in a separate `solid_objects start` process.
- The tests do not include a WebSocket server. The application owns the transport, authentication, and the display of the room.

## Limits

- Delivery is at least once. Each operation must be safe to run again.
- One room runs one write at a time. This fits turn-based play. It does not fit a fast game loop or real-time physics.
- There are no transactions across two rooms. A move that changes two rooms needs its own design.
- Solid Objects requires Ruby 3.3 or newer and Rails 7.1 or newer.

## More information

- [The example files](../../examples/guides/turn_based_rooms/)
- [The tests for this guide](../../test/guides/turn_based_rooms_test.rb)
- [Correctness and delivery semantics](../correctness.md)
- [Expiring reservations](expiring-reservations.md)
- [Virtual actors in Ruby on Rails](../virtual-actors.md)

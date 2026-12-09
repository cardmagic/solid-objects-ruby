# One actor per chat in Rails

A chat feature needs four things for each conversation:

1. The turns apply in the order that the user sent them.
2. The reply comes from a slow call outside the turn, and a new turn does not wait for it.
3. The chat wakes up later, for example to follow up when the user is quiet.
4. A retried request does not apply a turn two times.

This guide puts one Solid Objects actor, from the `solid_objects` gem, in front of each chat. It tests each of the four parts. The model is a deterministic stand-in, so the tests make no network call.

## The plain Rails version

In plain Rails, each part is a separate piece:

- A job for each turn, with a lock or a concurrency limit for each chat, so that two turns of one chat do not apply at the same time or out of order.
- A second job for the reply, and a check that the reply still belongs to the latest turn.
- A recurring job that looks for quiet chats.
- A unique index for the turn ID and for the reply, because a job can run again.

The actor below keeps these pieces in one class, with one actor for each chat.

## The example

A chat belongs to a user. The `chat_replies` table keeps each reply that the model returned, with a unique index on the effect ID.

```ruby
class CreateChatTables < ActiveRecord::Migration[7.1]
  def change
    create_table :chats do |table|
      table.references :user, null: false
      table.timestamps
    end

    create_table :chat_replies do |table|
      table.string :effect_id, null: false
      table.text :text, null: false
      table.timestamps
    end
    add_index :chat_replies, :effect_id, unique: true
  end
end
```

```ruby
class Chat < ApplicationRecord
end
```

```ruby
class ChatReply < ApplicationRecord
end
```

A `ChatUser` is the caller. The controller makes it from the signed-in user.

```ruby
ChatUser = Data.define(:user_id) do
  def owns_chat?(chat_id)
    Chat.exists?(id: chat_id, user_id:)
  end
end
```

The actor ID is the chat ID. Each chat gets its own actor, its own mailbox, and its own state.

```ruby
class ChatSession < SolidObjects::Actor
  FOLLOW_UP_AFTER = 10.minutes

  attribute :turns, default: -> { [] }
  attribute :follow_ups, default: -> { [] }

  def say(turn_id:, text:)
    return turn_id if turns.any? { |turn| turn.fetch("turn_id") == turn_id }

    self.turns = turns + [ { "turn_id" => turn_id, "text" => text, "reply" => nil } ]
    emit(:generate_reply, turn_id:, text:, on_success: :apply_reply)
    schedule(at: FOLLOW_UP_AFTER.from_now).follow_up(turn_id:)
    turn_id
  end

  def apply_reply(effect_id:, arguments:, result:)
    return unless arguments.fetch("turn_id") == latest_turn_id

    self.turns = turns[0...-1] + [ turns.last.merge("reply" => result.fetch("text")) ]
  end

  def follow_up(turn_id:)
    return unless turn_id == latest_turn_id

    self.follow_ups = follow_ups + [ turn_id ]
  end

  private

  def latest_turn_id
    turns.last&.fetch("turn_id")
  end
end
```

The stand-in model returns the same reply for the same text. The initializer registers the effect handler and the authorization policy.

```ruby
module StandInModel
  def self.reply_to(text)
    "Stand-in reply to: #{text}"
  end
end
```

```ruby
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
```

The controller sends each turn through `ChatTurn.submit`.

```ruby
class ChatTurn
  def self.submit(user:, chat_id:, turn_id:, text:)
    ChatSession.ref(chat_id)
      .async(idempotency_key: "turn:#{turn_id}", authorization_context: user)
      .say(turn_id:, text:)
  end
end
```

## 1. Turns apply in order

`ChatTurn.submit` calls `async`. The call returns when the turn is in the mailbox of the chat. It does not wait for a worker. A worker applies the turns of one chat one at a time, in the order that the caller sent them. A turn that arrives while no worker runs stays in the database until a worker starts.

Two chats do not share a mailbox. Each chat keeps its own turns and its own order.

The test "turns queued while no worker runs apply in send order, and each chat keeps its own turns" sends two turns to each of two chats before a worker runs. Then it runs the worker and reads each transcript.

## 2. The reply comes from an effect

`say` records the turn and calls `emit(:generate_reply, ...)`. The effect row commits in the same transaction as the turn. Then the turn ends. It does not wait for the model, so the next turn of the chat can apply at once.

After the commit, an effect worker calls the `generate_reply` handler outside the actor transaction. The handler returns the reply text. `on_success: :apply_reply` sends the result back to the chat as a normal message, in mailbox order.

`apply_reply` applies the reply only if its turn is still the latest turn. If the user sent a new turn before the reply arrived, the reply answers an old version of the conversation, and the chat ignores it. The reply to the new turn arrives later.

The stand-in reads only the text of the turn. A real handler usually needs the earlier turns too. Put what the model needs in the effect arguments.

The tests:

- "the turn ends before its reply, and an effect applies the reply after the turn" runs only the actor worker first. The turn is recorded with no reply, and the effect is pending. Then it runs the effect worker, and the reply is applied.
- "a reply for an older turn is ignored" sends a second turn before the reply to the first turn arrives. The chat ignores the first reply and applies the second.

## 3. A wake-up that survives a restart

`say` also calls `schedule(at: FOLLOW_UP_AFTER.from_now).follow_up(turn_id:)`. The reminder row commits with the turn. Without a `key:`, the name of the reminder is the operation, so each chat holds one follow-up reminder, and each new turn moves it. See [reminders](../reminders.md).

When the reminder is due, the reminder scheduler sends `follow_up` to the chat. `follow_up` records a follow-up only if its turn is still the latest turn. A follow-up for an older turn changes nothing.

The reminder is a database row, so it does not depend on a running process. The test "a wake-up that falls due while the runtime is stopped runs once after a restart" does these steps:

1. It starts the runtime, sends a turn, and waits for the reply.
2. It stops the runtime gracefully.
3. It moves the due time of the reminder into the past. This stands in for a stop that lasts longer than `FOLLOW_UP_AFTER`.
4. It starts a new runtime on the same database and waits for the follow-up.
5. It stops the runtime and checks for one follow-up, a reminder with the status `completed` and one occurrence, and no remaining work.

In production, run `bundle exec solid_objects start`. The test starts `SolidObjects::Supervisor` in the test process instead. `solid_objects start` runs the same supervisor, and SIGTERM calls the same `stop` method that the test calls.

The test "a wake-up for an older turn changes nothing" fires the reminder of the first turn after a second turn is queued. The chat ignores the old follow-up and records the follow-up of the second turn when it is due.

## 4. A retry applies once

Delivery is at least once in two places. The app makes each one safe.

- The turn. The client makes a turn ID once for each message and sends the same ID on a retry. `ChatTurn.submit` puts it in the idempotency key. While the first message row exists, a repeated `async` call returns the existing message and enqueues nothing. Message rows stay for `message_retention`, 30 days by default. After that, a repeated call enqueues a new message, and the turn ID check at the start of `say` drops it. See [operations](../operations.md).
- The reply. An effect can run more than once with the same `context.id`, for example when a worker stops after the handler and before it records the result. The handler stores each reply in `chat_replies` under `context.id`. A delivery that finds a stored reply uses it and does not call the model. The unique index keeps one reply row for each effect. It does not keep one model call:
  - If a worker stops after the model call and before the reply row commits, the next delivery calls the model again.
  - If two deliveries overlap, both call the model, and the unique index keeps one reply row.

  If your model provider accepts an idempotency key, send `context.id` as that key. Then the provider can identify a repeated call.

The tests:

- "the same turn ID sent twice changes the chat once" sends a turn two times. Then it prunes the message rows, as retention does after 30 days, and sends the turn a third time.
- "the same effect delivered twice records one reply" makes the first delivery fail after the handler stored the reply. The second delivery has the same `context.id`. The model runs once, and the chat records one reply.

## Authorization

The generated policies deny every call. `ChatTurn.submit` passes the user as `authorization_context:` on each `async` call. The policy in the initializer does these checks:

1. It denies a context that is not a `ChatUser`.
2. It denies an actor type other than `ChatSession`.
3. It allows a query or a snapshot only when the user owns the chat.
4. It allows a message only for `say`, and only when the user owns the chat.

The effect worker sends `apply_reply`, and the reminder scheduler sends `follow_up`. These deliveries do not go through the policy, so the policy can deny both operations to every caller, and a user cannot send a forged reply. This policy covers only `ChatSession`. An app with more actor types must combine it with its other rules. See [authorization policies](../authorization.md).

The test "a caller who does not own the chat is not authorized" expects `SolidObjects::Unauthorized` for a turn and a snapshot from a user who does not own the chat. It also expects it for an `apply_reply` call from the owner.

## Run the tests

From a clone of the gem:

```bash
bundle install
bundle exec ruby -Itest test/guides/one_actor_per_chat_test.rb
```

The tests use a temporary SQLite database and need no other service. `bundle exec rake test` runs them with the rest of the suite.

## What the tests prove

- The turns of one chat apply in send order, also when the caller sent them before a worker ran. A second chat keeps its own turns and order.
- A turn ends before its reply. An effect applies the reply after the turn. A reply for an older turn is ignored.
- A wake-up that falls due while the runtime is stopped runs once after a graceful restart on the same database.
- The app makes at-least-once delivery safe. The same turn ID changes the chat once. When an effect runs again after its first delivery stored the reply, the chat records one reply and the model runs once.
- A caller who does not own the chat gets `SolidObjects::Unauthorized`.

## What the tests do not prove

- The tests do not use a model provider, a network call, streaming, or a timeout. The model is a deterministic stand-in.
- Solid Objects does not give exactly-once delivery. An effect can run more than once, so the handler must deduplicate with `context.id`.
- The tests do not show one model call for each effect. A worker that stops before the reply row commits, or two deliveries that overlap, call the model again. The unique index keeps one reply row only. See the [crash matrix](../correctness.md#crash-matrix).
- The tests do not stop a process in the middle of a turn. They show recovery after a graceful restart only. For a worker that stops during an effect, `bundle exec rake at_least_once` runs the existing proof. See [handler idempotency](../correctness.md#handler-idempotency).
- The restart test runs the supervisor in the test process, not in a separate `solid_objects start` process.

## Limits

- The actor keeps the whole transcript in its state. Solid Objects warns when state grows above `warn_state_bytes`, 64 KB by default. A long chat can keep its recent turns in the actor and its older turns in an application table.
- One chat applies one turn at a time. A slow turn delays the next turn of the same chat, so keep slow work in effects.
- Solid Objects requires Ruby 3.3 or newer and Rails 7.1 or newer.

## Run it in production

- Run `bundle exec solid_objects start`. Turns sent with `async`, effects, and reminders run only while this process runs. The database keeps pending work while the process is stopped.
- Register the effect handler and the policy in an initializer.
- Make the turn ID in the client, once for each message, and send the same ID on each retry.

## More information

- [The example files](../../examples/guides/one_actor_per_chat/chat_session.rb)
- [The tests for this guide](../../test/guides/one_actor_per_chat_test.rb)
- [Correctness and delivery semantics](../correctness.md)
- [Save state and queue work together](transactional-outbox.md)
- [Expiring reservations](expiring-reservations.md)

# Re-dispatch stored inbox rows after a crash

An application often stores each inbound item in its own table first, and then sends the item to an actor. A webhook call and an event from a stream are two examples. If the process stops after the store and before the actor message is in the database, the item stays in the table and nothing delivers it. This guide shows a loop that finds these rows and dispatches them again. The loop uses only public calls of Solid Objects (the `solid_objects` gem). Copy it into your application. The gem does not supply it.

## Terms

- **Inbox row.** A row in a table that your application owns. It records one inbound item, and your application writes it in its own transaction when the item arrives. It names the target actor type and ID, the operation, and the arguments. It has a stable ID, and it records when the application dispatched it. Solid Objects does not create this table, its model, or its migration.
- **Dispatch.** One call to `async` that enqueues one actor message for the row. The call uses an idempotency key made from the row ID, for example `"inbox:#{id}"`.
- **Pending row.** A stored row that the application has not marked as dispatched. A crash between the store and the dispatch leaves a pending row. A crash between the dispatch and the mark also leaves a pending row.

## The table and the actor

```ruby
class CreateInboxItems < ActiveRecord::Migration[7.1]
  def change
    create_table :inbox_items do |table|
      table.string :actor_type, null: false
      table.string :actor_id, null: false
      table.string :operation, null: false
      table.json :arguments, null: false
      table.datetime :dispatched_at
      table.timestamps
    end
    add_index :inbox_items, [ :dispatched_at, :id ]
  end
end
```

```ruby
class CustomerBalance < SolidObjects::Actor
  attribute :balance_cents, default: 0
  attribute :payment_count, default: 0
  attribute :last_payment_id, default: nil

  def record_payment(payment_id:, amount_cents:)
    self.balance_cents += amount_cents
    self.payment_count += 1
    self.last_payment_id = payment_id
    balance_cents
  end
end
```

The migration is yours. Run it with your other application migrations. A `NULL` in `dispatched_at` marks a pending row. The index lets the loop find pending rows in ID order.

`CustomerBalance#record_payment` does not check for a second delivery. The tests use it to show that the idempotency key alone stops a second application.

If the sender can deliver the same item again, store the item ID from the sender in a column with a unique index. Then a second delivery cannot add a second row. The receiver that stores the item is not part of this recipe.

## The loop

```ruby
class InboxItem < ApplicationRecord
  OPERATIONS = { [ "CustomerBalance", "record_payment" ] => CustomerBalance }.freeze

  scope :pending, -> { where(dispatched_at: nil) }

  def self.store_and_dispatch!(actor_type:, actor_id:, operation:, arguments:, authorization_context:)
    item = create!(actor_type:, actor_id:, operation:, arguments:)
    item.dispatch(authorization_context:)
    item
  end

  def self.redispatch_pending(authorization_context:, batch_size: 100)
    pending.find_each(batch_size:) { |item| item.dispatch(authorization_context:) }
  end

  def dispatch(authorization_context:)
    OPERATIONS.fetch([ actor_type, operation ]).ref(actor_id)
      .async(idempotency_key: "inbox:#{id}", authorization_context:)
      .public_send(operation, **arguments.symbolize_keys)
    update!(dispatched_at: Time.current)
  end
end
```

- `store_and_dispatch!` is the normal path. It stores the row and then dispatches it.
- `redispatch_pending` is the recovery loop. `find_each` reads pending rows in ID order, in batches of `batch_size`, and dispatches each row.
- `dispatch` calls `async` with the key `inbox:<row ID>`. Then it marks the row.
- `OPERATIONS` lists each pair of actor type and operation that a row can name. A row that names a different pair raises `KeyError` before any actor call.

Call `InboxItem.redispatch_pending(authorization_context:)` when your application chooses. For example:

1. Call it at boot, after the database is available.
2. Call it from your own scheduled job, for example every five minutes.

Solid Objects does not run the loop for you. More than one process can run the loop at the same time.

Pass an authorization context that your message policy allows for each pair in `OPERATIONS`. The generated policies deny every call. See [authorization policies](../authorization.md) for a policy that a service caller can use. Pass the context to `async(authorization_context:)`, as the loop does.

When a dispatch raises, the loop stops, and the row stays pending. `SolidObjects::MailboxFull` and `SolidObjects::Unauthorized` are two examples. See [Limits](#limits) for a MySQL case. The next run tries the row again. Correct the cause before that run.

## The two crash points

1. **Store, then crash.** The process stores the row and stops before `async`. The row is pending, and no message exists for it. The next run of the loop dispatches the row and marks it.
2. **Dispatch, then crash before the mark.** The message exists, but the row is still pending. The next run of the loop calls `async` again with the same key. Solid Objects finds the message that has this key for this actor and returns it. It adds no second message, so the actor applies the item once. Then the loop marks the row.

The same key protects a row when two loops dispatch it at the same time, and when the loop and `store_and_dispatch!` dispatch it at the same time.

The key also checks the call. A second `async` with the same key and a different operation or different arguments raises `SolidObjects::IdempotencyConflict`. Do not change the arguments of a stored row.

## The idempotency window

A second dispatch is harmless only while the first message row exists.

- The message prune removes a message row only after the message finishes and `message_retention` passes. `message_retention` is 30 days by default. `message_retention_by_actor_type` can set a different value for one actor type. A message that waits or runs is never pruned.
- After the prune, `async` with the same key adds a new message, and the actor applies the item a second time.
- Deleting the actor also deletes its messages, through cascading foreign keys, whatever `message_retention` says. The `solid_objects prune_instances --execute` command deletes an idle actor whose actor type sets `instance_retention_by_actor_type`. Instance expiration is off for an actor type that sets no value. `reference.destroy` deletes the actor at once. After either deletion, `async` with the same key adds a new message, and the actor applies the item a second time.
- `retained_idempotency_keys` does not make this window longer. Each actor remembers the keys of its last 64 finished turns by default, within `retained_idempotency_keys_bytes` (16 KB by default). With this memory, `find_by(idempotency_key:)` raises `SolidObjects::MessagePruned` for a pruned message, and returns `nil` for a key that no caller sent. `async` does not read this memory.

Do these steps when a row can stay pending longer than the window:

1. Run the loop much more frequently than `message_retention`.
2. Monitor the age of the oldest pending row, `InboxItem.pending.minimum(:created_at)`. Send an alert before it gets near the window.
3. If you need a longer window, keep your own record that the actor applied each item. For example, the operation writes the inbox row ID through `commit_action` into a table with a unique index. The operation returns early when the ID is already in that table. [Run jobs in order for each customer](ordered-jobs.md) shows this pattern with `LedgerEntry`. Your record stays as long as you keep it, so a late second message changes nothing.
4. Alternatively, set a longer `message_retention_by_actor_type` for the target actor type.

## What this recipe does not cover

- **A failed message.** Solid Objects accepted the message, and the actor raised on each attempt. The message is a dead letter. Use [dead-letter retry and redrive](../operations.md#dead-letters-retry-and-redrive).
- **A rejected message.** The actor called `reject`. That is a business decision, not a crash. Do not dispatch it again.
- **An item that the application did not store.** The process stopped before the store. The sender must deliver the item again.
- **Order.** A dispatched item can get to the actor after an item that arrived later. Make the operation correct in any order, or check the order in the actor.

The loop does not see a failed or a rejected message. The first dispatch succeeded, so the row is already marked.

Dead-letter redrive is different. Redrive moves dead-letter rows that Solid Objects owns, for messages that the runtime accepted and could not process, and an operator starts it. A pending inbox row belongs to your application. Solid Objects has no record of it, because no message exists for it. Redrive cannot see it.

## What the tests prove

- A crash after the store leaves two pending rows and no message. After one run of the loop, each row has one message with the expected actor, operation, and arguments, and each row is marked.
- A crash after the dispatch and before the mark leaves one message and a pending row. The actor processes the message, and then the loop runs. The actor still has one message, its state shows one payment, and the row is marked.
- Two runs of the loop, and a third run after the test clears every mark, add no second message.
- Two loops dispatch the same rows at the same time, row by row. Each row has one message, and each actor applies each payment once.
- After the message prune, `find_by(idempotency_key:)` raises `SolidObjects::MessagePruned`, and the loop adds a second message. The actor applies the payment two times. This test shows the end of the window.
- A row that names an operation outside `OPERATIONS` raises `KeyError`. It adds no message and stays pending.
- Each test passes the authorization context to a policy that allows only that context, the `CustomerBalance` type, and `record_payment`.

## Limits

- Delivery is at least once. Inside the window, the key gives one message for each row. Outside the window, a row can get a second message.
- The concurrent test runs two loops in two threads of one process. Each thread uses its own database connection.
- On MySQL, a dispatch inside a caller transaction can raise `ActiveRecord::RecordNotUnique` when another dispatch of the same row runs at the same time. No second message is stored. The row stays pending, and the next run of the loop marks it. The loop in this guide does not open a transaction around `async`.
- The loop adds no public API. It uses `ref`, `async`, and Active Record calls only.

## More information

- [The example files](../../examples/guides/inbox_redispatch/inbox_item.rb)
- [The tests for this guide](../../test/guides/inbox_redispatch_test.rb)
- [Save state and queue work together](transactional-outbox.md)
- [Correctness and delivery semantics](../correctness.md)
- [Operations: retention and pruning](../operations.md)

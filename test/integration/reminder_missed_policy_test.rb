# frozen_string_literal: true

require "database_test_helper"

# Covers the skip missed-run policy, the run history on ReminderStatus, and
# the pause of a reminder whose operation is unknown when it fires. Each test
# passes the scheduler an explicit now, so the lateness of an occurrence is
# exact rather than a race with the wall clock.
class ReminderMissedPolicyTest < ActiveSupport::TestCase
  SCHEDULED_AT = Time.utc(2030, 1, 1, 12)
  INTERVAL = 60

  class TickActor < SolidObjects::Actor
    actor_type "reminder-tick"

    attribute :ticks, default: 0
    attribute :seen, default: nil

    def arm(at:, every: INTERVAL, missed: "latest", key: nil)
      schedule(at: Time.at(at).utc, every:, missed:, key:).tick
    end

    def arm_explode(at:)
      schedule(at: Time.at(at).utc, every: INTERVAL).explode
    end

    def rearm_and_read(at:)
      schedule(at: Time.at(at).utc, every: INTERVAL, missed: "skip").tick
      read
    end

    def read(key: nil)
      self.seen = describe(reminder(:tick, key:))
    end

    def tick
      self.ticks += 1
    end

    def explode
      raise "the operation failed"
    end

    private

    def describe(status)
      return unless status

      {
        "missed_policy" => status.missed_policy,
        "next_run_at" => status.next_run_at.to_i,
        "occurrence" => status.occurrence,
        "last_run_at" => status.last_run_at&.to_i,
        "error_class" => status.error_class,
        "status" => status.status
      }
    end
  end

  def at(offset)
    SCHEDULED_AT + offset
  end

  def drain
    worker = SolidObjects::Worker.new
    worker.run_until_idle
  ensure
    worker&.stop
  end

  def fire(now)
    scheduler = SolidObjects::ReminderScheduler.new
    scheduler.run_once(now:)
  ensure
    scheduler&.stop
  end

  def arm(missed: "latest", every: INTERVAL, key: nil, actor_id: "one")
    TickActor.ref(actor_id).async.arm(at: SCHEDULED_AT.to_i, every:, missed:, key:)
    drain
    SolidObjects::Reminder.find_by!(actor_type: "reminder-tick", actor_id:, name: key ? "tick:#{key}" : "tick")
  end

  def seen(actor_id: "one")
    TickActor.ref(actor_id).async.read
    drain
    SolidObjects::Instance.find_by!(actor_type: "reminder-tick", actor_id:).state.fetch("seen")
  end

  # Reminder occurrences only, not the turns that armed or read them.
  def messages
    SolidObjects::Message.where(actor_type: "reminder-tick", delivery_mode: "internal")
  end

  def direct_actor
    TickActor.new(actor_id: "direct", state: SolidObjects::State.new(TickActor.definition.state_definition))
  end

  # 1. Create

  test "missed defaults to latest and accepts skip as a symbol or a string" do
    actor = direct_actor
    actor.schedule(at: SCHEDULED_AT).tick
    actor.schedule(at: SCHEDULED_AT, every: INTERVAL, missed: :skip, key: "symbol").tick
    actor.schedule(at: SCHEDULED_AT, every: INTERVAL, missed: "skip", key: "string").tick

    assert_equal "latest", actor.reminder(:tick).missed_policy
    assert_equal "skip", actor.reminder(:tick, key: "symbol").missed_policy
    assert_equal "skip", actor.reminder(:tick, key: "string").missed_policy
  end

  test "each missed policy persists and round-trips on the reminder status" do
    %w[latest all skip].each { |policy| arm(missed: policy, key: policy) }

    assert_equal %w[all latest skip],
      SolidObjects::Reminder.where(actor_type: "reminder-tick").order(:missed_policy).pluck(:missed_policy)
    %w[latest all skip].each do |policy|
      TickActor.ref("one").async.read(key: policy)
      drain
      assert_equal policy,
        SolidObjects::Instance.find_by!(actor_type: "reminder-tick").state.fetch("seen").fetch("missed_policy")
    end
  end

  test "an unknown missed policy and a non-positive interval are still refused" do
    actor = direct_actor

    error = assert_raises(ArgumentError) { actor.schedule(at: SCHEDULED_AT, missed: :never) }
    assert_match(/skip/, error.message)
    assert_raises(ArgumentError) { actor.schedule(at: SCHEDULED_AT, every: 0) }
  end

  test "the database refuses a missed policy the runtime does not know" do
    reminder = arm

    assert_raises(ActiveRecord::StatementInvalid) { reminder.update_column(:missed_policy, "never") }
  end

  # 6. Run history before any enqueue

  test "a first schedule reports no run history" do
    arm(missed: "skip")

    seen = seen()
    assert_nil seen.fetch("last_run_at")
    assert_equal 0, seen.fetch("occurrence")
    assert_nil seen.fetch("error_class")
    assert_equal "scheduled", seen.fetch("status")
  end

  # 5. Missed-run policies

  test "skip enqueues an occurrence that is late inside its own slot" do
    reminder = arm(missed: "skip")

    assert fire(at(30))

    assert_equal 1, messages.count
    reminder.reload
    assert_equal 1, reminder.occurrence
    assert_equal at(30).to_i, reminder.last_run_at.to_i
    assert_equal at(INTERVAL).to_i, reminder.next_run_at.to_i
    assert_equal "scheduled", reminder.status
    assert_nil reminder.claimed_by
    seen = seen()
    assert_equal at(30).to_i, seen.fetch("last_run_at")
    assert_equal 1, seen.fetch("occurrence")
  end

  test "skip drops a missed window and waits for the next scheduled time" do
    reminder = arm(missed: "skip")
    now = at(INTERVAL * 2.5)

    assert fire(now), "a skipped window is still scheduler work"

    assert_empty messages
    reminder.reload
    assert_equal 0, reminder.occurrence
    assert_nil reminder.last_run_at
    assert_equal at(INTERVAL * 3).to_i, reminder.next_run_at.to_i
    assert_operator reminder.next_run_at, :>, now
    assert_equal "scheduled", reminder.status
    assert_nil reminder.claimed_by
    assert_not fire(now), "the reminder must not stay due in the past"

    assert fire(at(INTERVAL * 3 + 5))
    assert_equal 1, messages.count
    assert_equal at(INTERVAL * 4).to_i, reminder.reload.next_run_at.to_i
  end

  test "skip treats the next aligned time itself as missed" do
    reminder = arm(missed: "skip")

    assert fire(at(INTERVAL))

    assert_empty messages
    assert_equal at(INTERVAL * 2).to_i, reminder.reload.next_run_at.to_i
  end

  test "a one-shot skip reminder still fires and completes" do
    reminder = arm(missed: "skip", every: nil)

    assert fire(at(INTERVAL * 10))

    assert_equal 1, messages.count
    reminder.reload
    assert_equal "completed", reminder.status
    assert_equal SCHEDULED_AT.to_i, reminder.next_run_at.to_i
    assert_nil seen
  end

  test "latest enqueues a missed window once and jumps past now" do
    reminder = arm(missed: "latest")

    assert fire(at(INTERVAL * 2.5))

    assert_equal 1, messages.count
    assert_equal 1, reminder.reload.occurrence
    assert_equal at(INTERVAL * 3).to_i, reminder.next_run_at.to_i
  end

  test "all enqueues every missed occurrence, one interval per pass" do
    reminder = arm(missed: "all")
    now = at(INTERVAL * 2.5)

    assert fire(now)
    assert_equal at(INTERVAL).to_i, reminder.reload.next_run_at.to_i,
      "all arms the next aligned time even when it is still in the past"
    assert fire(now)
    assert fire(now)
    assert_not fire(now)

    assert_equal 3, reminder.reload.occurrence
    assert_equal at(INTERVAL * 3).to_i, reminder.next_run_at.to_i
    assert_equal (0..2).map { |occurrence| "reminder:#{reminder.id}:#{occurrence}" },
      messages.order(:id).pluck(:idempotency_key)
  end

  # 6. Pause on an unknown operation at fire

  test "an unknown operation at fire pauses the reminder" do
    reminder = arm
    assert fire(at(10))
    reminder.reload.update!(operation: "vanished")

    assert fire(at(INTERVAL + 10)), "pausing is scheduler work, not an error that stops the loop"

    reminder.reload
    assert_equal "paused", reminder.status
    assert_equal "SolidObjects::UnknownMessage", reminder.error_class
    assert_equal 1, reminder.occurrence
    assert_equal at(10).to_i, reminder.last_run_at.to_i
    assert_nil reminder.claimed_by
    assert_equal 1, messages.count, "the paused attempt enqueues nothing"
    assert_not fire(at(INTERVAL * 100)), "a paused reminder is not claimed again"
    seen = seen()
    assert_equal "paused", seen.fetch("status")
    assert_equal "SolidObjects::UnknownMessage", seen.fetch("error_class")
  end

  # 2. Replace

  test "a replace keeps the run history and clears the error" do
    reminder = arm
    assert fire(at(10))
    reminder.reload.update!(operation: "vanished")
    fire(at(INTERVAL + 10))
    moved = at(INTERVAL * 10)

    TickActor.ref("one").async.rearm_and_read(at: moved.to_i)
    drain

    in_turn = SolidObjects::Instance.find_by!(actor_type: "reminder-tick").state.fetch("seen")
    committed = seen
    [ in_turn, committed ].each do |status|
      assert_equal "scheduled", status.fetch("status")
      assert_nil status.fetch("error_class")
      assert_equal 1, status.fetch("occurrence")
      assert_equal at(10).to_i, status.fetch("last_run_at")
      assert_equal moved.to_i, status.fetch("next_run_at")
      assert_equal "skip", status.fetch("missed_policy")
    end
    assert_equal 1, SolidObjects::Reminder.where(actor_type: "reminder-tick").count
  end

  # The row of a fired one-shot is reused when its name is scheduled again, so
  # the in-turn read must show the history the commit will keep.
  test "rearming a fired one-shot reads the same history in the turn and after it" do
    arm(every: nil)
    assert fire(at(10))
    assert_nil seen, "a completed one-shot is not reported"
    moved = at(INTERVAL * 10)

    TickActor.ref("one").async.rearm_and_read(at: moved.to_i)
    drain

    in_turn = SolidObjects::Instance.find_by!(actor_type: "reminder-tick").state.fetch("seen")
    assert_equal seen, in_turn
    assert_equal 1, in_turn.fetch("occurrence")
    assert_equal at(10).to_i, in_turn.fetch("last_run_at")
    assert_equal "scheduled", in_turn.fetch("status")
  end

  test "a mailbox failure of an enqueued occurrence does not pause the reminder" do
    SolidObjects.configuration.max_attempts = 1
    TickActor.ref("one").async.arm_explode(at: SCHEDULED_AT.to_i)
    drain

    assert fire(at(10))
    drain

    assert_equal 1, SolidObjects::DeadLetter.where(actor_type: "reminder-tick").count
    reminder = SolidObjects::Reminder.find_by!(actor_type: "reminder-tick")
    assert_equal "scheduled", reminder.status
    assert_nil reminder.error_class
    assert_equal 1, reminder.occurrence
  end

  # 7. Restart recovery

  test "a due reminder whose claim owner is gone still fires" do
    reminder = arm
    abandoned = SolidObjects::ReminderScheduler.new
    assert abandoned.send(:claim_next, now: at(10))
    stale = SolidObjects.database_adapter.database_now - SolidObjects.configuration.process_alive_threshold - 1
    reminder.reload.update!(claimed_at: stale)

    assert fire(at(10))

    assert_equal 1, messages.count
    assert_equal 1, reminder.reload.occurrence
  ensure
    abandoned&.stop
  end

  # 8. Fire authorization

  test "a fired reminder runs when authorize_message refuses external enqueues" do
    arm
    SolidObjects.configuration.authorize_message = ->(**) { false }

    assert fire(at(10))
    drain

    assert_equal 1, SolidObjects::Instance.find_by!(actor_type: "reminder-tick").state.fetch("ticks")
    assert_raises(SolidObjects::Unauthorized) { TickActor.ref("one").async.tick }
    assert_equal 1, messages.count
  end

  # 9. Duplicate delivery

  test "an occurrence the scheduler sees twice is delivered once" do
    reminder = arm
    assert fire(at(10))
    reminder.reload.update!(occurrence: 0, next_run_at: SCHEDULED_AT)

    assert fire(at(10))

    assert_equal 1, messages.count
    assert_equal "reminder:#{reminder.id}:0", messages.sole.idempotency_key
  end
end

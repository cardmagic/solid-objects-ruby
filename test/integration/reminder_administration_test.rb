# frozen_string_literal: true

require "database_test_helper"

class ReminderAdministrationTest < ActiveSupport::TestCase
  # An operator-facing reminders API mirrors the JS runtime: list the
  # reminder rows and re-arm what the scheduler paused. A reminder is
  # paused through the real scheduler path by making its stored operation
  # unknown, then repaired the way a deploy restores it: the operation is
  # declared again and an operator resumes the row.
  class ReminderAdminActor < SolidObjects::Actor
    actor_type "reminder-admin"

    attribute :ticks, default: 0

    def arm
      schedule(at: 1.hour.from_now).tick
    end

    def tick
      self.ticks += 1
    end
  end

  class BackupReminderActor < SolidObjects::Actor
    actor_type "backup-reminder"

    def arm
      schedule(at: 1.hour.from_now).ping
    end

    def ping
      nil
    end
  end

  # Counts wake-up signals so a test can prove the schedulers were or were
  # not woken. The default adapter's signal is unobservable in tests, so a
  # dropped signal guard would pass silently without this counter.
  class CountingWakeUpAdapter
    attr_reader :signals

    def initialize
      @signals = 0
    end

    def signal
      @signals += 1
      true
    end
  end

  setup do
    SolidObjects.configuration.authorize_administration = ->(**) { true }
  end

  teardown do
    @scheduler&.stop
    @worker&.stop
  end

  test "lists every reminder ordered by id as frozen records" do
    first = schedule_reminder("one")
    schedule_reminder("two")

    records = SolidObjects.reminders.all(authorization_context: "operator")

    assert_equal %w[one two], records.map { |record| record[:actor_id] }
    assert_equal({
      id: first.id,
      actor_type: "reminder-admin",
      actor_id: "one",
      name: "tick",
      operation: "tick",
      next_run_at: first.next_run_at,
      status: "scheduled",
      error_class: nil
    }, records.first)
    assert_predicate records.first, :frozen?
  end

  test "limits the listing" do
    schedule_reminder("one")
    schedule_reminder("two")
    schedule_reminder("three")

    records = SolidObjects.reminders.all(limit: 2, authorization_context: "operator")

    assert_equal %w[one two], records.map { |record| record[:actor_id] }
  end

  test "filters reminders by status" do
    schedule_reminder("one")
    pause_reminder("two")

    paused = SolidObjects.reminders.all(status: "paused", authorization_context: "operator")
    assert_equal %w[two], paused.map { |record| record[:actor_id] }
    assert_equal "SolidObjects::UnknownMessage", paused.first[:error_class]

    scheduled = SolidObjects.reminders.all(status: "scheduled", authorization_context: "operator")
    assert_equal %w[one], scheduled.map { |record| record[:actor_id] }
  end

  test "filters reminders by actor type" do
    schedule_reminder("one")
    BackupReminderActor.ref("two").async.arm
    worker.run_until_idle

    records = SolidObjects.reminders.all(actor_type: "backup-reminder", authorization_context: "operator")

    assert_equal %w[two], records.map { |record| record[:actor_id] }
  end

  test "rejects a status outside the reminder lifecycle" do
    assert_raises(ArgumentError) do
      SolidObjects.reminders.all(status: "running", authorization_context: "operator")
    end
  end

  test "resumes a paused reminder and it fires on the next scheduler pass" do
    reminder = pause_reminder("one")

    # The actor declares the operation again, the way a deploy restores it.
    reminder.update!(operation: "tick")

    # next_run_at is stamped from the database clock, so bracket the resume
    # with database clock reads. Comparing against the application clock
    # would fail spuriously wherever the database clock runs ahead of it.
    before_resume = SolidObjects.database_adapter.database_now
    record = with_counting_wake_up do |wake_up|
      resumed = SolidObjects.reminders.resume(reminder.id, authorization_context: "operator")
      assert_equal 1, wake_up.signals, "resuming a paused reminder wakes the schedulers once"
      resumed
    end
    after_resume = SolidObjects.database_adapter.database_now

    assert_equal "scheduled", record[:status]
    assert_nil record[:error_class]
    assert_operator record[:next_run_at], :>=, before_resume
    assert_operator record[:next_run_at], :<=, after_resume
    assert_equal 1, SolidObjects::AdministrationEvent.where(action: "reminder.resume").count

    event = SolidObjects::AdministrationEvent.find_by!(action: "reminder.resume")
    assert_equal "reminder", event.kind
    assert_equal reminder.id.to_s, event.subject_id
    assert_equal "operator", event.actor

    assert scheduler.run_once, "the resumed reminder is due again"
    worker.run_until_idle

    reminder.reload
    assert_equal "completed", reminder.status
    assert_equal 1, reminder.occurrence
    assert_equal 1, SolidObjects::Instance.find_by!(
      actor_type: "reminder-admin", actor_id: "one"
    ).state.fetch("ticks")
  end

  test "resume with run_at moves the next run time" do
    reminder = pause_reminder("one")
    reminder.update!(operation: "tick")
    run_at = (Time.current + 2.hours).utc.change(usec: 0)

    record = SolidObjects.reminders.resume(reminder.id, run_at:, authorization_context: "operator")

    assert_equal run_at.to_i, record[:next_run_at].to_i
    assert_equal "scheduled", reminder.reload.status
  end

  test "resuming a scheduled reminder is a no-op" do
    reminder = schedule_reminder("one")

    with_counting_wake_up do |wake_up|
      record = SolidObjects.reminders.resume(reminder.id, authorization_context: "operator")

      assert_equal "scheduled", record[:status]
      assert_equal reminder.next_run_at.to_i, record[:next_run_at].to_i
      assert_equal 0, SolidObjects::AdministrationEvent.where(action: "reminder.resume").count
      assert_equal 0, wake_up.signals, "resuming a scheduled reminder must not wake the schedulers"
    end
  end

  test "resuming a completed reminder raises ReminderNotPaused" do
    reminder = schedule_reminder("one")
    reminder.update!(next_run_at: 1.second.ago)
    assert scheduler.run_once
    reminder.reload
    assert_equal "completed", reminder.status

    assert_raises(SolidObjects::ReminderNotPaused) do
      SolidObjects.reminders.resume(reminder.id, authorization_context: "operator")
    end
  end

  test "resuming an unknown reminder raises UnknownReminder" do
    assert_raises(SolidObjects::UnknownReminder) do
      SolidObjects.reminders.resume(999_999, authorization_context: "operator")
    end
  end

  test "administration is denied by default" do
    SolidObjects.configuration.authorize_administration = ->(**) { false }

    assert_raises(SolidObjects::Unauthorized) do
      SolidObjects.reminders.all(authorization_context: "operator")
    end
    assert_raises(SolidObjects::Unauthorized) do
      SolidObjects.reminders.resume(1, authorization_context: "operator")
    end
  end

  private

  def worker
    @worker ||= SolidObjects::Worker.new
  end

  def scheduler
    @scheduler ||= SolidObjects::ReminderScheduler.new
  end

  def schedule_reminder(actor_id)
    actor = ReminderAdminActor.ref(actor_id)
    actor.async.arm
    worker.run_until_idle
    SolidObjects::Reminder.find_by!(actor_type: "reminder-admin", actor_id:)
  end

  # Pauses a reminder through the real scheduler path: the row is due and
  # its stored operation is unknown, so the scheduler claims it and pauses
  # it with SolidObjects::UnknownMessage.
  def pause_reminder(actor_id)
    reminder = schedule_reminder(actor_id)
    reminder.update!(next_run_at: 1.second.ago, operation: "vanished")

    assert scheduler.run_once, "the scheduler claims and pauses the due reminder"
    reminder.reload
    assert_equal "paused", reminder.status
    assert_equal "SolidObjects::UnknownMessage", reminder.error_class
    reminder
  end

  # Runs the block with a counting wake-up adapter installed so the block
  # can prove whether the schedulers were signalled, then restores the
  # previously configured adapter.
  def with_counting_wake_up
    counting = CountingWakeUpAdapter.new
    previous = SolidObjects.configuration.wake_up_adapter
    SolidObjects.configuration.wake_up_adapter = counting
    SolidObjects.reset_wake_up!
    yield counting
  ensure
    SolidObjects.configuration.wake_up_adapter = previous
    SolidObjects.reset_wake_up!
  end
end

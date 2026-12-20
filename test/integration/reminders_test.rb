# frozen_string_literal: true

require "database_test_helper"

class RemindersTest < ActiveSupport::TestCase
  class ExpiringActor < SolidObjects::Actor
    actor_type "expiring"

    attribute :status, default: "active"

    def configure_expiration
      schedule(at: 1.hour.from_now).expire
    end

    def schedule_recurring
      schedule(at: 1.minute.ago, every: 60).expire
    end

    def expire
      self.status = "expired"
    end
  end

  # Float::INFINITY is positive, so the interval check accepts it and the
  # reminder is stored with it, and ReminderScheduler#run_once then raises
  # FloatDomainError when the reminder comes due. schedule must refuse a
  # non-finite interval before it stages anything. The interval is computed
  # here rather than passed as an argument, because message arguments cannot
  # carry non-finite numbers.
  class IntervalProbeActor < SolidObjects::Actor
    actor_type "interval-probe"

    attribute :result, default: nil

    def arm_infinite
      schedule(at: 1.hour.from_now, every: Float::INFINITY).expire
      self.result = "armed"
    rescue ArgumentError
      self.result = "refused"
    end

    def expire
    end
  end

  # JS refuses a reminder time that is not valid at the schedule call. Ruby
  # staged nil or another value and failed at the commit, when the turn had
  # already done its work, with a database error instead of a clear argument
  # error at the call. schedule must refuse a time that is not time-like
  # before it stages anything.
  class ReminderTimeProbeActor < SolidObjects::Actor
    actor_type "reminder-time-probe"

    attribute :result, default: nil

    def arm_missing_time
      schedule(at: nil).expire
      self.result = "armed"
    rescue ArgumentError => e
      self.result = e.message
    end

    def expire
    end
  end

  class QueueActor < SolidObjects::Actor
    actor_type "reminder-queue"

    attribute :entries, default: -> { [] }

    def add(wait_until:)
      self.entries = entries + [ wait_until ]
      schedule(at: Time.at(wait_until).utc).deliver
    end

    def add_keyed(item:, wait_until:)
      self.entries = entries + [ wait_until ]
      schedule(at: Time.at(wait_until).utc, key: item).deliver
    end

    def arm(name:, wait_until:)
      schedule(at: Time.at(wait_until).utc).public_send(name.to_sym)
    end

    def deliver
      self.entries = []
    end

    def sweep
    end
  end

  # The pattern the reminders guide recommends instead of one alarm per item.
  # It is documented, so it is executed here rather than only read.
  class QueueDrainActor < SolidObjects::Actor
    actor_type "reminder-drain"

    attribute :entries, default: -> { [] }
    attribute :delivered, default: -> { [] }

    def add(wait_until:)
      self.entries = (entries + [ wait_until ]).sort
      arm_next
    end

    def deliver
      now = Time.now.to_i
      due, pending = entries.partition { |wait_until| wait_until <= now }
      self.delivered = delivered + due
      self.entries = pending
      arm_next
    end

    private

    def arm_next
      earliest = entries.first
      return unless earliest

      schedule(at: Time.at(earliest).utc).deliver
    end
  end

  test "one alarm drains every due item and arms the next" do
    reference = QueueDrainActor.ref("table")
    due = 10.seconds.ago.to_i
    later = 1.hour.from_now.to_i
    reference.async.add(wait_until: due)
    reference.async.add(wait_until: later)
    worker = SolidObjects::Worker.new
    worker.run_until_idle
    scheduler = SolidObjects::ReminderScheduler.new

    assert scheduler.run_once, "the earliest item should have armed the alarm"
    worker.run_until_idle

    state = SolidObjects::Instance.find_by!(actor_type: "reminder-drain").state
    assert_equal [ due ], state.fetch("delivered")
    assert_equal [ later ], state.fetch("entries")
    reminder = SolidObjects::Reminder.find_by!(actor_type: "reminder-drain")
    assert_equal later, reminder.next_run_at.to_i,
      "the handler should have armed the next item before finishing"
  ensure
    scheduler&.stop
    worker&.stop
  end

  test "persists a reminder in the actor commit" do
    message_reference = ExpiringActor.ref("one").async.configure_expiration
    worker = SolidObjects::Worker.new
    worker.run_until_idle

    reminder = SolidObjects::Reminder.find_by!(instance: SolidObjects::Message.find(message_reference.id).instance)
    assert_equal "expire", reminder.name
    assert_equal "expire", reminder.operation
    assert_equal "scheduled", reminder.status
    assert_operator reminder.next_run_at, :>, Time.current
  ensure
    worker&.stop
  end

  test "converts a due reminder into an ordinary mailbox message" do
    ExpiringActor.ref("one").async.configure_expiration
    worker = SolidObjects::Worker.new
    worker.run_until_idle
    reminder = SolidObjects::Reminder.first
    reminder.update!(next_run_at: 1.second.ago)
    scheduler = SolidObjects::ReminderScheduler.new

    assert scheduler.run_once
    assert_equal "completed", reminder.reload.status

    worker.run_until_idle

    assert_equal({ "status" => "expired" }, reminder.instance.reload.state)
  ensure
    scheduler&.stop
    worker&.stop
  end

  test "advances a recurring reminder after enqueueing its callback" do
    ExpiringActor.ref("one").async.schedule_recurring
    worker = SolidObjects::Worker.new
    worker.run_until_idle
    scheduler = SolidObjects::ReminderScheduler.new

    assert scheduler.run_once

    reminder = SolidObjects::Reminder.first
    assert_equal "scheduled", reminder.status
    assert_equal 1, reminder.occurrence
    assert_operator reminder.next_run_at, :>, Time.current
  ensure
    scheduler&.stop
    worker&.stop
  end

  test "does not expose the old reminder DSL" do
    actor = SolidObjects::State.new(ExpiringActor.definition.state_definition).then do |state|
      ExpiringActor.new(actor_id: "one", state:)
    end

    assert_not actor.respond_to?(:remind, true)
  end

  test "a non-finite reminder interval is refused before it can be stored" do
    IntervalProbeActor.ref("infinite").async.arm_infinite
    SolidObjects::Worker.new.run_until_idle

    state = SolidObjects::Instance.find_by!(actor_type: "interval-probe", actor_id: "infinite").state
    assert_equal "refused", state.fetch("result"),
      "Float::INFINITY must not pass the interval check"
    assert_empty SolidObjects::Reminder.where(actor_type: "interval-probe"),
      "a refused interval must not leave a reminder behind"
  end

  test "non-positive and non-finite intervals are refused and finite ones accepted" do
    actor = SolidObjects::State.new(IntervalProbeActor.definition.state_definition).then do |state|
      IntervalProbeActor.new(actor_id: "direct", state:)
    end

    [ 0, -5, Float::NAN, -Float::INFINITY ].each do |interval|
      assert_raises(ArgumentError) { actor.schedule(at: 1.hour.from_now, every: interval).expire }
    end

    actor.schedule(at: 1.hour.from_now, every: 60).expire
    assert_equal 60.0, actor.reminder(:expire).interval_seconds

    actor.schedule(at: 1.hour.from_now, every: 1.minute, key: "minute").expire
    assert_equal 60.0, actor.reminder(:expire, key: "minute").interval_seconds
  end

  test "a missing or non-time reminder time is refused before it can be stored" do
    actor = SolidObjects::State.new(ReminderTimeProbeActor.definition.state_definition).then do |state|
      ReminderTimeProbeActor.new(actor_id: "direct", state:)
    end

    [ nil, 12_345, "2026-01-01", 1.5 ].each do |value|
      error = assert_raises(ArgumentError, "schedule(at: #{value.inspect})") do
        actor.schedule(at: value).expire
      end
      assert_match(/reminder time must be a time/, error.message)
    end
    assert_empty actor.reminders(:expire), "a refused time must not stage a reminder"

    now = Time.now
    actor.schedule(at: now).expire
    assert_equal now, actor.reminder(:expire).next_run_at

    past = 1.minute.ago
    actor.schedule(at: past).expire
    assert_equal past, actor.reminder(:expire).next_run_at,
      "a past reminder is due immediately and stays valid"

    datetime = DateTime.now
    actor.schedule(at: datetime).expire
    assert_equal datetime, actor.reminder(:expire).next_run_at

    date = Date.today
    actor.schedule(at: date).expire
    assert_equal date, actor.reminder(:expire).next_run_at

    time_with_zone = ActiveSupport::TimeWithZone.new(now, ActiveSupport::TimeZone["UTC"])
    actor.schedule(at: time_with_zone).expire
    assert_equal time_with_zone, actor.reminder(:expire).next_run_at

    actor.schedule(at: Time.current).expire
    actor.schedule(at: 1.hour.from_now).expire
    assert_equal 1, actor.reminders(:expire).length
  end

  test "a missing reminder time is refused at the schedule call, not at the commit" do
    ReminderTimeProbeActor.ref("missing").async.arm_missing_time
    SolidObjects::Worker.new.run_until_idle

    state = SolidObjects::Instance.find_by!(actor_type: "reminder-time-probe", actor_id: "missing").state
    assert_equal "reminder time must be a time", state["result"],
      "schedule(at: nil) must raise ArgumentError at the call, not fail the commit"
    assert_empty SolidObjects::Reminder.where(actor_type: "reminder-time-probe"),
      "a refused time must not leave a reminder behind"
  end

  # A reminder is one named alarm per actor, so a second schedule with the same
  # name moves the existing alarm rather than adding one. An actor that arms a
  # reminder per queued item therefore keeps only the last, which is silent
  # data loss if the caller expected an alarm each.
  test "a key gives each queued item its own reminder" do
    reference = QueueActor.ref("keyed")
    first = 1.hour.from_now.to_i
    second = 2.hours.from_now.to_i
    reference.async.add_keyed(item: "a", wait_until: first)
    reference.async.add_keyed(item: "b", wait_until: second)
    SolidObjects::Worker.new.run_until_idle

    reminders = SolidObjects::Reminder.where(actor_type: "reminder-queue").order(:next_run_at)
    assert_equal 2, reminders.count, "each key is its own alarm"
    assert_equal [ first, second ], reminders.map { |reminder| reminder.next_run_at.to_i }
  end

  test "a keyed reminder still runs the operation it was scheduled with" do
    reference = QueueActor.ref("keyed-operation")
    reference.async.add_keyed(item: "a", wait_until: 1.hour.from_now.to_i)
    SolidObjects::Worker.new.run_until_idle

    reminder = SolidObjects::Reminder.where(actor_type: "reminder-queue").sole
    assert_equal "deliver", reminder.operation
    assert_equal "deliver:a", reminder.name
  end

  test "scheduling the same key again moves that item's reminder" do
    reference = QueueActor.ref("keyed-move")
    reference.async.add_keyed(item: "a", wait_until: 1.hour.from_now.to_i)
    moved = 3.hours.from_now.to_i
    reference.async.add_keyed(item: "a", wait_until: moved)
    SolidObjects::Worker.new.run_until_idle

    reminders = SolidObjects::Reminder.where(actor_type: "reminder-queue")
    assert_equal 1, reminders.count, "the same key is the same alarm"
    assert_equal moved, reminders.sole.next_run_at.to_i
  end

  test "a keyed reminder delivers to its actor" do
    reference = QueueActor.ref("keyed-delivery")
    reference.async.add_keyed(item: "a", wait_until: 2.seconds.ago.to_i)
    worker = SolidObjects::Worker.new
    worker.run_until_idle
    scheduler = SolidObjects::ReminderScheduler.new

    assert scheduler.run_once, "the keyed alarm should have come due"
    worker.run_until_idle

    state = SolidObjects::Instance.find_by!(actor_type: "reminder-queue", actor_id: "keyed-delivery").state
    assert_empty state.fetch("entries")
  ensure
    scheduler&.stop
    worker&.stop
  end

  test "a second schedule with the same name moves the existing reminder" do
    reference = QueueActor.ref("table")
    first = 1.hour.from_now.to_i
    second = 2.hours.from_now.to_i
    reference.async.add(wait_until: first)
    reference.async.add(wait_until: second)
    worker = SolidObjects::Worker.new
    worker.run_until_idle

    reminders = SolidObjects::Reminder.where(actor_type: "reminder-queue")
    assert_equal 1, reminders.count,
      "two entries but one named reminder, which is the whole hazard"
    assert_equal second, reminders.sole.next_run_at.to_i
  end

  test "reminders with different names on one actor coexist" do
    reference = QueueActor.ref("table")
    reference.async.arm(name: "deliver", wait_until: 1.hour.from_now.to_i)
    reference.async.arm(name: "sweep", wait_until: 2.hours.from_now.to_i)
    worker = SolidObjects::Worker.new
    worker.run_until_idle

    assert_equal %w[deliver sweep],
      SolidObjects::Reminder.where(actor_type: "reminder-queue").order(:name).pluck(:name)
  end

  test "the same reminder name on another actor is a separate reminder" do
    QueueActor.ref("one").async.add(wait_until: 1.hour.from_now.to_i)
    QueueActor.ref("two").async.add(wait_until: 2.hours.from_now.to_i)
    worker = SolidObjects::Worker.new
    worker.run_until_idle

    assert_equal 2, SolidObjects::Reminder.where(actor_type: "reminder-queue").count
  end

  # The replacement is otherwise invisible, and finding it in production means
  # finding it by noticing something never happened.
  test "moving a reminder is instrumented" do
    events = []
    subscription = ActiveSupport::Notifications.subscribe("solid_objects.reminder.replaced") do |event|
      events << event.payload
    end
    reference = QueueActor.ref("table")
    reference.async.add(wait_until: 1.hour.from_now.to_i)
    reference.async.add(wait_until: 2.hours.from_now.to_i)
    worker = SolidObjects::Worker.new
    worker.run_until_idle

    assert_equal 1, events.length, "only the replacement should report"
    assert_equal "reminder-queue", events.sole.fetch(:actor_type)
    assert_equal "table", events.sole.fetch(:actor_id)
    assert_equal "deliver", events.sole.fetch(:name)
    refute_equal events.sole.fetch(:previous_run_at), events.sole.fetch(:next_run_at)
  ensure
    ActiveSupport::Notifications.unsubscribe(subscription) if subscription
    worker&.stop
  end

  test "scheduling reports moves to its caller rather than announcing them" do
    executor = SolidObjects::Executor.allocate
    instance = SolidObjects::Instance.create!(
      actor_type: "reminder-queue",
      actor_id: "unit",
      state: {},
      state_version: 1
    )
    intent = SolidObjects::Actor::ReminderIntent.new(
      name: "deliver",
      operation: "deliver",
      at: 1.hour.from_now,
      arguments: {},
      interval_seconds: nil,
      missed_policy: "latest"
    )
    later = SolidObjects::Actor::ReminderIntent.new(
      name: "deliver",
      operation: "deliver",
      at: 2.hours.from_now,
      arguments: {},
      interval_seconds: nil,
      missed_policy: "latest"
    )
    events = []
    subscription = ActiveSupport::Notifications.subscribe("solid_objects.reminder.replaced") do |event|
      events << event.payload
    end

    assert_empty executor.send(:schedule_reminders, instance, [ intent ]),
      "a first schedule moves nothing"
    moves = executor.send(:schedule_reminders, instance, [ later ])

    assert_equal 1, moves.length, "the move should be returned to the caller"
    assert_equal "deliver", moves.sole.fetch(:name)
    assert_empty events,
      "scheduling must not announce a move that the enclosing turn may roll back"
  ensure
    ActiveSupport::Notifications.unsubscribe(subscription) if subscription
  end

  test "rescheduling to the same time reports nothing" do
    events = []
    subscription = ActiveSupport::Notifications.subscribe("solid_objects.reminder.replaced") do |event|
      events << event.payload
    end
    wait_until = 1.hour.from_now.to_i
    reference = QueueActor.ref("table")
    reference.async.add(wait_until:)
    reference.async.add(wait_until:)
    worker = SolidObjects::Worker.new
    worker.run_until_idle

    assert_empty events,
      "a reschedule that moves nothing is not the hazard worth reporting"
  ensure
    ActiveSupport::Notifications.unsubscribe(subscription) if subscription
    worker&.stop
  end
end

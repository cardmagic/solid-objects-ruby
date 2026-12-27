# frozen_string_literal: true

require "database_test_helper"
require "solid_objects/test_helper"

# SolidObjects.administration.pause/resume is the audited counterpart of the
# dashboard's pause button: one actor instance, one deny-by-default policy
# decision, one administration event, callable from an application, a rake
# task, or a console.
class InstanceAdministrationTest < ActiveSupport::TestCase
  include SolidObjects::TestHelper

  class InstanceAdminActor < SolidObjects::Actor
    actor_type "instance-admin"

    attribute :log, default: []

    def note(value:)
      self.log += [ value ]
    end

    def arm
      schedule(at: 1.minute.from_now).note(value: "reminder")
    end
  end

  setup do
    SolidObjects.configuration.authorize_administration = ->(**) { true }
  end

  test "pause holds queued messages and a due reminder, and resume releases them in order" do
    counter = InstanceAdminActor.ref("a")
    counter.async.arm
    assert_equal 1, drain_solid_objects(roles: [ :actors ])

    counter.async.note(value: "first")
    counter.async.note(value: "second")

    paused = SolidObjects.administration.pause(
      actor_type: "instance-admin",
      actor_id: "a",
      authorization_context: "operator"
    )
    assert_equal({ actor_type: "instance-admin", actor_id: "a", paused: true, changed: true }, paused)
    assert_predicate paused, :frozen?

    instance = SolidObjects::Instance.find_by!(actor_type: "instance-admin", actor_id: "a")
    assert_not_nil instance.reload.paused_at
    assert_equal 2, SolidObjects::ReadyMessage.where(instance_id: instance.id).count

    # The worker claims nothing while the instance is paused.
    assert_equal 0, drain_solid_objects(roles: [ :actors ])
    assert_empty instance.reload.state.fetch("log")
    assert_equal 2, SolidObjects::ReadyMessage.where(instance_id: instance.id).count

    # A reminder that comes due still fires; its message is held like any other.
    assert_equal 1, run_due_reminders(now: 2.minutes.from_now)
    assert_equal 0, drain_solid_objects(roles: [ :actors ])
    assert_empty instance.reload.state.fetch("log")
    assert_equal 3, SolidObjects::ReadyMessage.where(instance_id: instance.id).count

    resumed = SolidObjects.administration.resume(
      actor_type: "instance-admin",
      actor_id: "a",
      authorization_context: "operator"
    )
    assert_equal({ actor_type: "instance-admin", actor_id: "a", paused: false, changed: true }, resumed)
    assert_predicate resumed, :frozen?
    assert_nil instance.reload.paused_at

    # Resume releases the held messages in the order they were enqueued.
    assert_equal 3, drain_solid_objects(roles: [ :actors ])
    assert_equal [ "first", "second", "reminder" ], instance.reload.state.fetch("log")

    events = SolidObjects::AdministrationEvent.order(:id).to_a
    assert_equal [ "instance.pause", "instance.resume" ], events.map(&:action)
    pause_event = events.first
    resume_event = events.last
    assert_equal "instance", pause_event.kind
    assert_equal instance.id.to_s, pause_event.subject_id
    assert_equal "operator", pause_event.actor
    assert_equal "instance", resume_event.kind
    assert_equal instance.id.to_s, resume_event.subject_id
    assert_equal "operator", resume_event.actor
  end

  test "repeated pause and resume are no-ops that write no second event" do
    counter = InstanceAdminActor.ref("a")
    counter.async.note(value: "first")
    drain_solid_objects(roles: [ :actors ])

    pause = SolidObjects.administration.pause(
      actor_type: "instance-admin",
      actor_id: "a",
      authorization_context: "operator"
    )
    assert_equal true, pause.fetch(:changed)

    repeated = SolidObjects.administration.pause(
      actor_type: "instance-admin",
      actor_id: "a",
      authorization_context: "operator"
    )
    assert_equal({ actor_type: "instance-admin", actor_id: "a", paused: true, changed: false }, repeated)

    resume = SolidObjects.administration.resume(
      actor_type: "instance-admin",
      actor_id: "a",
      authorization_context: "operator"
    )
    assert_equal({ actor_type: "instance-admin", actor_id: "a", paused: false, changed: true }, resume)

    repeated = SolidObjects.administration.resume(
      actor_type: "instance-admin",
      actor_id: "a",
      authorization_context: "operator"
    )
    assert_equal({ actor_type: "instance-admin", actor_id: "a", paused: false, changed: false }, repeated)

    assert_equal 1, SolidObjects::AdministrationEvent.where(action: "instance.pause").count
    assert_equal 1, SolidObjects::AdministrationEvent.where(action: "instance.resume").count
  end

  test "a denied policy raises Unauthorized and changes nothing" do
    counter = InstanceAdminActor.ref("a")
    counter.async.arm
    drain_solid_objects(roles: [ :actors ])

    SolidObjects.configuration.authorize_administration = ->(**) { false }

    assert_raises(SolidObjects::Unauthorized) do
      SolidObjects.administration.pause(
        actor_type: "instance-admin",
        actor_id: "a",
        authorization_context: "operator"
      )
    end
    assert_raises(SolidObjects::Unauthorized) do
      SolidObjects.administration.resume(
        actor_type: "instance-admin",
        actor_id: "a",
        authorization_context: "operator"
      )
    end

    instance = SolidObjects::Instance.find_by!(actor_type: "instance-admin", actor_id: "a")
    assert_nil instance.reload.paused_at
    assert_equal 0, SolidObjects::AdministrationEvent.count

    # The instance still runs its held message: the denial changed nothing.
    counter.async.note(value: "first")
    assert_equal 1, drain_solid_objects(roles: [ :actors ])
    assert_equal [ "first" ], instance.reload.state.fetch("log")
  end

  test "pausing or resuming an unknown instance raises UnknownInstance" do
    assert_raises(SolidObjects::UnknownInstance) do
      SolidObjects.administration.pause(
        actor_type: "instance-admin",
        actor_id: "nobody",
        authorization_context: "operator"
      )
    end
    assert_raises(SolidObjects::UnknownInstance) do
      SolidObjects.administration.resume(
        actor_type: "instance-admin",
        actor_id: "nobody",
        authorization_context: "operator"
      )
    end
  end

  test "normalizes actor type and id the way references do" do
    counter = InstanceAdminActor.ref(1)
    counter.async.note(value: "first")
    drain_solid_objects(roles: [ :actors ])

    record = SolidObjects.administration.pause(
      actor_type: "instance-admin",
      actor_id: 1,
      authorization_context: "operator"
    )
    assert_equal({ actor_type: "instance-admin", actor_id: "1", paused: true, changed: true }, record)
  end
end

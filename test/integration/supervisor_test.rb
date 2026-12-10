# frozen_string_literal: true

require "database_test_helper"

class SupervisorTest < ActiveSupport::TestCase
  test "registers every process kind and stops them gracefully" do
    supervisor = SolidObjects::Supervisor.new(
      worker_count: 1,
      effect_worker_count: 1,
      broadcast_worker_count: 1,
      reminder_scheduler_count: 1
    )

    supervisor.start

    assert_equal(
      %w[broadcast effect reminder worker],
      SolidObjects::Process.order(:kind).pluck(:kind)
    )

    supervisor.stop

    assert_equal [ "stopped" ], SolidObjects::Process.distinct.pluck(:shutdown_state)
    assert SolidObjects::Process.all.all?(&:stopped_at)
  ensure
    supervisor&.stop
  end

  test "an idle supervisor with no roles runs until it is stopped" do
    SolidObjects.configuration.allow_idle_supervisor = true
    started = Thread::Queue.new
    subscriber = ActiveSupport::Notifications.subscribe("solid_objects.supervisor.started") { started << true }
    supervisor = supervisor_without_roles

    runner = Thread.new { supervisor.run }

    assert started.pop(timeout: 5), "the idle supervisor did not start"
    assert_nil runner.join(0.5), "an idle supervisor returned from run before it was stopped"
    supervisor.stop
    assert runner.join(SolidObjects.configuration.shutdown_timeout),
      "an idle supervisor did not return from run after it was stopped"
    assert_equal 0, SolidObjects::Process.count, "an idle supervisor registers no process record"
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    supervisor&.stop
    runner&.kill
  end

  test "a supervisor with no roles and no idle opt-in still returns from run at once" do
    supervisor = supervisor_without_roles

    runner = Thread.new { supervisor.run }

    assert runner.join(5), "a supervisor without the idle opt-in waited with no roles"
  ensure
    runner&.kill
  end

  private

  def supervisor_without_roles
    SolidObjects::Supervisor.new(
      worker_count: 0,
      effect_worker_count: 0,
      broadcast_worker_count: 0,
      reminder_scheduler_count: 0
    )
  end
end

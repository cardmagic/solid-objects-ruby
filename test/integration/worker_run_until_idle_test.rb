# frozen_string_literal: true

require "database_test_helper"

class WorkerRunUntilIdleTest < ActiveSupport::TestCase
  class CounterActor < SolidObjects::Actor
    actor_type "worker-run-until-idle"

    attribute :count, default: 0

    def increment
      self.count += 1
    end
  end

  test "refuses a max_passes that is not a positive integer" do
    worker = SolidObjects::Worker.new

    [ 0, -1, nil, 1.5, "2" ].each do |invalid_max_passes|
      error = assert_raises(ArgumentError) do
        worker.run_until_idle(max_passes: invalid_max_passes)
      end
      assert_match(/max_passes must be a positive integer/, error.message)
    end
  ensure
    worker&.stop
  end

  test "processes queued messages with the default max_passes" do
    reference = CounterActor.ref("alice").async.increment
    worker = SolidObjects::Worker.new

    assert_equal 1, worker.run_until_idle

    assert_equal "completed", reference.status
    assert_equal(
      { "count" => 1 },
      SolidObjects::Instance.find_by!(actor_type: "worker-run-until-idle", actor_id: "alice").state
    )
  ensure
    worker&.stop
  end

  test "processes queued messages with max_passes: 1" do
    reference = CounterActor.ref("bob").async.increment
    worker = SolidObjects::Worker.new

    assert_equal 1, worker.run_until_idle(max_passes: 1)

    assert_equal "completed", reference.status
  ensure
    worker&.stop
  end
end

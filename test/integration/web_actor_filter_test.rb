# frozen_string_literal: true

require "web_test_helper"

# The Dead letters, Effects, Broadcasts, and Reminders pages filter by actor
# type and exact actor id, and the Effects and Broadcasts lists name the
# actor. Effects and broadcasts carry no actor columns of their own, so those
# filters join instances the way DeadLetterScope#all does. Unlike the
# Instances page, which matches an actor id as a substring, these pages match
# exactly: filtering for a1 must not match a11.
class WebActorFilterTest < WebTestCase
  ALPHA = "web-filter-alpha"
  BETA = "web-filter-beta"

  # Registered so the retry redirect test can enqueue through the real
  # mailbox, which refuses actors the registry does not know.
  class FilterRetryActor < SolidObjects::Actor
    actor_type "web-filter-retry"

    def run
    end
  end

  # a1 and a11 share a prefix on purpose: the actor id filter is exact.
  # Every actor id is seeded on all four pages, so one setup drives the
  # whole matrix.
  ACTOR_IDS = { ALPHA => %w[a1 a11], BETA => [ "b1" ] }.freeze
  # One status is shared by two actors on purpose: the status + actor
  # combination tests only prove both filters apply when the status alone
  # would match more than one actor.
  EFFECT_STATUSES = { "a1" => "pending", "a11" => "dead", "b1" => "dead" }.freeze
  BROADCAST_STATUSES = { "a1" => "pending", "a11" => "delivered", "b1" => "delivered" }.freeze
  REMINDER_STATUSES = { "a1" => "scheduled", "a11" => "paused", "b1" => "paused" }.freeze
  # Dead letters list the newest failure first: a1, then a11, then b1.
  FAILED_AGO_SECONDS = { "a1" => 0, "a11" => 3600, "b1" => 7200 }.freeze

  setup do
    # test_helper resets SolidObjects before every test, so the retry actor
    # has to re-register itself for the retry redirect test.
    SolidObjects.register_actor("web-filter-retry", FilterRetryActor)
    @now = SolidObjects.database_adapter.database_now
    @instances = {}
    ACTOR_IDS.each do |actor_type, actor_ids|
      actor_ids.each do |actor_id|
        @instances[actor_id] = create_instance(actor_type:, actor_id:)
      end
    end
    seed_rows
  end

  test "filters dead letters by actor type" do
    response = get("/dead_letters", "actor_type" => ALPHA)

    assert_equal 200, response.status
    assert_includes response.body, "1&ndash;2 of 2"
    assert_includes response.body, "<td>filter-dead-a1</td>"
    assert_includes response.body, "<td>filter-dead-a11</td>"
    refute_includes response.body, "<td>filter-dead-b1</td>"
  end

  test "filters dead letters by exact actor id" do
    response = get("/dead_letters", "actor_id" => "a1")

    assert_equal 200, response.status
    assert_includes response.body, "1&ndash;1 of 1"
    assert_includes response.body, "<td>filter-dead-a1</td>"
    refute_includes response.body, "<td>filter-dead-a11</td>"
    refute_includes response.body, "<td>filter-dead-b1</td>"

    both = get("/dead_letters", "actor_type" => ALPHA, "actor_id" => "a11")

    assert_includes both.body, "1&ndash;1 of 1"
    assert_includes both.body, "<td>filter-dead-a11</td>"
    refute_includes both.body, "<td>filter-dead-a1</td>"
    refute_includes both.body, "<td>filter-dead-b1</td>"
  end

  test "shows no dead letters when no message matches the actor filter" do
    response = get("/dead_letters", "actor_id" => "missing")

    assert_equal 200, response.status
    assert_includes response.body, "No message has exhausted its attempts."
    assert_includes response.body, "No rows"
  end

  test "prefills and escapes the dead letter actor filter form" do
    response = get(
      "/dead_letters",
      "actor_type" => ALPHA,
      "actor_id" => "<script>alert(1)</script>"
    )

    assert_equal 200, response.status
    assert_includes response.body, %(method="get" action="/solid_objects/dead_letters")
    assert_includes response.body, %(name="actor_type" value="web-filter-alpha")
    assert_includes response.body, %(value="&lt;script&gt;alert(1)&lt;/script&gt;")
    refute_match(%r{<script>alert}, response.body)
  end

  test "keeps dead letter actor filters across pages" do
    response = get("/dead_letters", "actor_type" => ALPHA, "per_page" => "1")

    assert_equal 200, response.status
    assert_includes response.body, "1&ndash;1 of 2"
    assert_includes response.body,
      %(href="/solid_objects/dead_letters?actor_type=web-filter-alpha&amp;per_page=1&amp;page=2")

    second = get("/dead_letters", "actor_type" => ALPHA, "per_page" => "1", "page" => "2")

    assert_includes second.body, "2&ndash;2 of 2"
    assert_includes second.body, "<td>filter-dead-a11</td>"
  end

  test "keeps dead letter actor filters through the retry redirect" do
    instance = create_instance(actor_type: "web-filter-retry", actor_id: "r1")
    message = create_message(instance, operation: "run")
    dead_letter = SolidObjects::DeadLetter.create!(
      message:,
      instance:,
      actor_type: "web-filter-retry",
      actor_id: "r1",
      operation: "run",
      arguments: message.arguments,
      attempts: 1,
      exception_class: "RuntimeError",
      exception_message: "retry probe",
      backtrace: [],
      first_failed_at: @now,
      last_failed_at: @now
    )

    # The rendered retry form carries the current filters, so pressing the
    # button returns to the same slice the operator filtered to. The filter
    # excludes the retry dead letter above, so the assertion targets the
    # seeded row the filtered page actually renders.
    list = get("/dead_letters", "actor_type" => ALPHA, "actor_id" => "a1")
    visible = SolidObjects::DeadLetter.where(actor_type: ALPHA, actor_id: "a1").first
    assert_includes list.body,
      "/dead_letters/#{visible.id}/retry?actor_type=#{ALPHA}&amp;actor_id=a1"

    response = post(
      "/dead_letters/#{dead_letter.id}/retry",
      "actor_type" => ALPHA,
      "actor_id" => "a1"
    )

    assert_equal 302, response.status
    assert_equal "/solid_objects/dead_letters?actor_type=web-filter-alpha&actor_id=a1",
      response.headers["location"]
  end

  test "filters effects by actor type through the instance" do
    response = get("/effects", "actor_type" => ALPHA)

    assert_equal 200, response.status
    assert_includes response.body, "1&ndash;2 of 2"
    assert_includes response.body, "<td>filter-effect-a1</td>"
    assert_includes response.body, "<td>filter-effect-a11</td>"
    refute_includes response.body, "<td>filter-effect-b1</td>"
  end

  test "filters effects by exact actor id" do
    response = get("/effects", "actor_id" => "a1")

    assert_equal 200, response.status
    assert_includes response.body, "1&ndash;1 of 1"
    assert_includes response.body, "<td>filter-effect-a1</td>"
    refute_includes response.body, "<td>filter-effect-a11</td>"
    refute_includes response.body, "<td>filter-effect-b1</td>"

    both = get("/effects", "actor_type" => BETA, "actor_id" => "b1")

    assert_includes both.body, "1&ndash;1 of 1"
    assert_includes both.body, "<td>filter-effect-b1</td>"
    refute_includes both.body, "<td>filter-effect-a1</td>"
  end

  test "combines the effect actor filter with the status filter" do
    response = get("/effects", "actor_type" => BETA, "status" => "dead")

    assert_equal 200, response.status
    assert_includes response.body, "1&ndash;1 of 1"
    assert_includes response.body, "<td>filter-effect-b1</td>"
    refute_includes response.body, "<td>filter-effect-a11</td>"

    none = get("/effects", "actor_type" => BETA, "status" => "pending")

    assert_includes none.body, "No effect matches this filter."
    assert_includes none.body, "No rows"
  end

  test "shows the actor on the effects list" do
    response = get("/effects", "actor_type" => ALPHA)

    assert_equal 200, response.status
    assert_includes response.body, "web-filter-alpha / a1</a>"
    assert_includes response.body, "web-filter-alpha / a11</a>"
    assert_includes response.body, %(href="/solid_objects/instances/#{@instances["a1"].id}")
    refute_match(/instance \d+/, response.body)
  end

  test "prefills and escapes the effect actor filter form and keeps the status" do
    response = get("/effects", "actor_id" => "a1", "status" => "dead")

    assert_equal 200, response.status
    assert_includes response.body, %(name="actor_id" value="a1")
    assert_includes response.body, %(name="status" value="dead")
    assert_includes response.body, "exact match"
  end

  test "keeps effect actor filters across pages" do
    response = get("/effects", "actor_type" => ALPHA, "per_page" => "1")

    assert_equal 200, response.status
    assert_includes response.body, "1&ndash;1 of 2"
    assert_includes response.body,
      %(href="/solid_objects/effects?actor_type=web-filter-alpha&amp;per_page=1&amp;page=2")

    # Effects list newest first, so page two carries the older a1 effect.
    second = get("/effects", "actor_type" => ALPHA, "per_page" => "1", "page" => "2")

    assert_includes second.body, "2&ndash;2 of 2"
    assert_includes second.body, "<td>filter-effect-a1</td>"
  end

  test "filters broadcasts by actor type through the instance" do
    response = get("/broadcasts", "actor_type" => ALPHA)

    assert_equal 200, response.status
    assert_includes response.body, "1&ndash;2 of 2"
    assert_includes response.body, "<td>filter-broadcast-a1</td>"
    assert_includes response.body, "<td>filter-broadcast-a11</td>"
    refute_includes response.body, "<td>filter-broadcast-b1</td>"
  end

  test "filters broadcasts by exact actor id" do
    response = get("/broadcasts", "actor_id" => "a1")

    assert_equal 200, response.status
    assert_includes response.body, "1&ndash;1 of 1"
    assert_includes response.body, "<td>filter-broadcast-a1</td>"
    refute_includes response.body, "<td>filter-broadcast-a11</td>"
    refute_includes response.body, "<td>filter-broadcast-b1</td>"

    both = get("/broadcasts", "actor_type" => BETA, "actor_id" => "b1")

    assert_includes both.body, "1&ndash;1 of 1"
    assert_includes both.body, "<td>filter-broadcast-b1</td>"
    refute_includes both.body, "<td>filter-broadcast-a1</td>"
  end

  test "combines the broadcast actor filter with the status filter" do
    response = get("/broadcasts", "actor_type" => BETA, "status" => "delivered")

    assert_equal 200, response.status
    assert_includes response.body, "1&ndash;1 of 1"
    assert_includes response.body, "<td>filter-broadcast-b1</td>"
    refute_includes response.body, "<td>filter-broadcast-a11</td>"

    none = get("/broadcasts", "actor_type" => BETA, "status" => "pending")

    assert_includes none.body, "No broadcast matches this filter."
    assert_includes none.body, "No rows"
  end

  test "shows the actor on the broadcasts list" do
    response = get("/broadcasts", "actor_type" => ALPHA)

    assert_equal 200, response.status
    assert_includes response.body, "web-filter-alpha / a1</a>"
    assert_includes response.body, "web-filter-alpha / a11</a>"
    assert_includes response.body, %(href="/solid_objects/instances/#{@instances["a1"].id}")
    refute_match(/instance \d+/, response.body)
  end

  test "prefills and escapes the broadcast actor filter form and keeps the status" do
    response = get("/broadcasts", "actor_id" => "a1", "status" => "delivered")

    assert_equal 200, response.status
    assert_includes response.body, %(name="actor_id" value="a1")
    assert_includes response.body, %(name="status" value="delivered")
    assert_includes response.body, "exact match"
  end

  test "keeps broadcast actor filters across pages" do
    response = get("/broadcasts", "actor_type" => ALPHA, "per_page" => "1")

    assert_equal 200, response.status
    assert_includes response.body, "1&ndash;1 of 2"
    assert_includes response.body,
      %(href="/solid_objects/broadcasts?actor_type=web-filter-alpha&amp;per_page=1&amp;page=2")

    # Broadcasts list newest first, so page two carries the older a1 row.
    second = get("/broadcasts", "actor_type" => ALPHA, "per_page" => "1", "page" => "2")

    assert_includes second.body, "2&ndash;2 of 2"
    assert_includes second.body, "<td>filter-broadcast-a1</td>"
  end

  test "filters reminders by actor type" do
    response = get("/reminders", "actor_type" => ALPHA)

    assert_equal 200, response.status
    assert_includes response.body, "1&ndash;2 of 2"
    assert_includes response.body, "<td>filter-reminder-a1</td>"
    assert_includes response.body, "<td>filter-reminder-a11</td>"
    refute_includes response.body, "<td>filter-reminder-b1</td>"
  end

  test "filters reminders by exact actor id" do
    response = get("/reminders", "actor_id" => "a1")

    assert_equal 200, response.status
    assert_includes response.body, "1&ndash;1 of 1"
    assert_includes response.body, "<td>filter-reminder-a1</td>"
    refute_includes response.body, "<td>filter-reminder-a11</td>"
    refute_includes response.body, "<td>filter-reminder-b1</td>"

    both = get("/reminders", "actor_type" => ALPHA, "actor_id" => "a11")

    assert_includes both.body, "1&ndash;1 of 1"
    assert_includes both.body, "<td>filter-reminder-a11</td>"
    refute_includes both.body, "<td>filter-reminder-a1</td>"
    refute_includes both.body, "<td>filter-reminder-b1</td>"
  end

  test "combines the reminder actor filter with the status filter" do
    response = get("/reminders", "actor_type" => BETA, "status" => "paused")

    assert_equal 200, response.status
    assert_includes response.body, "1&ndash;1 of 1"
    assert_includes response.body, "<td>filter-reminder-b1</td>"
    refute_includes response.body, "<td>filter-reminder-a11</td>"

    none = get("/reminders", "actor_type" => BETA, "status" => "scheduled")

    assert_includes none.body, "No reminder matches this filter."
    assert_includes none.body, "No rows"
  end

  test "prefills and escapes the reminder actor filter form and keeps the status" do
    response = get("/reminders", "actor_id" => "a1", "status" => "paused")

    assert_equal 200, response.status
    assert_includes response.body, %(name="actor_id" value="a1")
    assert_includes response.body, %(name="status" value="paused")
    assert_includes response.body, "exact match"
  end

  test "keeps reminder actor filters across pages" do
    response = get("/reminders", "actor_type" => ALPHA, "per_page" => "1")

    assert_equal 200, response.status
    assert_includes response.body, "1&ndash;1 of 2"
    assert_includes response.body,
      %(href="/solid_objects/reminders?actor_type=web-filter-alpha&amp;per_page=1&amp;page=2")

    # Reminders list the next run first, so page two carries the a11 row.
    second = get("/reminders", "actor_type" => ALPHA, "per_page" => "1", "page" => "2")

    assert_includes second.body, "2&ndash;2 of 2"
    assert_includes second.body, "<td>filter-reminder-a11</td>"
  end

  test "treats blank actor filters as no filter on every page" do
    [ [ "/dead_letters", "filter-dead" ], [ "/effects", "filter-effect" ],
      [ "/broadcasts", "filter-broadcast" ], [ "/reminders", "filter-reminder" ] ].each do |path, prefix|
      response = get(path, "actor_type" => "  ", "actor_id" => "")

      assert_equal 200, response.status, path
      assert_includes response.body, "1&ndash;3 of 3", path
      ACTOR_IDS.values.flatten.each do |actor_id|
        assert_includes response.body, "<td>#{prefix}-#{actor_id}</td>", path
      end
    end
  end

  test "treats array-valued actor filters as no filter on every page" do
    [ [ "/dead_letters", "filter-dead" ], [ "/effects", "filter-effect" ],
      [ "/broadcasts", "filter-broadcast" ], [ "/reminders", "filter-reminder" ] ].each do |path, prefix|
      response = get(path, "actor_type[]" => ALPHA, "actor_id[]" => "a1")

      assert_equal 200, response.status, path
      assert_includes response.body, "1&ndash;3 of 3", path
      ACTOR_IDS.values.flatten.each do |actor_id|
        assert_includes response.body, "<td>#{prefix}-#{actor_id}</td>", path
      end
    end
  end

  test "still denies every page when the actor filter is present and the policy denies" do
    SolidObjects.configuration.authorize_administration = ->(**) { false }

    %w[/dead_letters /effects /broadcasts /reminders].each do |path|
      response = get(path, "actor_type" => ALPHA)

      assert_equal 403, response.status, "#{path} must deny by default"
    end
  end

  private

  def seed_rows
    ACTOR_IDS.each do |actor_type, actor_ids|
      actor_ids.each do |actor_id|
        seed_row(actor_type, actor_id)
      end
    end
  end

  def seed_row(actor_type, actor_id)
    instance = @instances[actor_id]
    failed_at = @now - FAILED_AGO_SECONDS[actor_id]
    dead_message = create_message(instance)
    SolidObjects::DeadLetter.create!(
      message: dead_message,
      instance:,
      actor_type:,
      actor_id:,
      operation: "filter-dead-#{actor_id}",
      arguments: dead_message.arguments,
      attempts: 1,
      exception_class: "RuntimeError",
      exception_message: "filter probe #{actor_id}",
      backtrace: [],
      first_failed_at: failed_at,
      last_failed_at: failed_at
    )
    effect_message = create_message(instance)
    SolidObjects::Effect.create!(
      instance:,
      message: effect_message,
      effect_id: SecureRandom.uuid,
      name: "filter-effect-#{actor_id}",
      arguments: {},
      max_attempts: 1,
      available_at: @now,
      status: EFFECT_STATUSES[actor_id]
    )
    broadcast_message = create_message(instance)
    SolidObjects::Broadcast.create!(
      instance:,
      message: broadcast_message,
      broadcast_id: SecureRandom.uuid,
      observable_name: "filter-broadcast-#{actor_id}",
      value: {},
      state_version: 1,
      activation_generation: 1,
      available_at: @now,
      status: BROADCAST_STATUSES[actor_id]
    )
    SolidObjects::Reminder.create!(
      instance:,
      actor_type:,
      actor_id:,
      name: "filter-reminder-#{actor_id}",
      operation: "noop",
      arguments: {},
      next_run_at: @now,
      status: REMINDER_STATUSES[actor_id]
    )
  end
end

# frozen_string_literal: true

require "web_test_helper"

# The instance page carries a confirmed Destroy form, parity with the JS
# dashboard destroy: the route authorizes action destroy on instances through
# the administration policy, an unchecked confirmation re-renders the page with
# 422, a confirmed POST destroys the instance through SolidObjects.client — so
# authorize_destroy still runs with the request as the authorization context —
# and answers 303 to /instances, a CSRF-less POST is rejected with 403, and a
# dashboard the policy denies destroy never shows the form and rejects the POST
# with 403.
class WebInstanceDestroyTest < WebTestCase
  ACTOR_TYPE = "web-instance-destroy"

  # Registered so the confirmed POST can destroy through the real client,
  # which refuses actors the registry does not know. test_helper resets
  # SolidObjects before every test, so the actor re-registers in setup.
  class DestroyActor < SolidObjects::Actor
    actor_type "web-instance-destroy"

    def run
    end
  end

  setup do
    SolidObjects.register_actor(ACTOR_TYPE, DestroyActor)
    @instance = create_instance(actor_type: ACTOR_TYPE, actor_id: "destroy-me")
  end

  test "the instance page carries a confirmed destroy form" do
    response = get("/instances/#{@instance.id}")

    assert_equal 200, response.status
    assert_includes response.body, %(action="/solid_objects/instances/#{@instance.id}/destroy")
    assert_includes response.body, %(name="confirm" value="destroy" required)
    assert_includes response.body, "Confirm destruction"
    assert_includes response.body, "Destroy instance"
    refute_nil SolidObjects::Instance.find_by(id: @instance.id)
  end

  test "destroys the instance on a confirmed post and redirects 303" do
    SolidObjects.configuration.authorize_destroy = ->(**) { true }

    response = post("/instances/#{@instance.id}/destroy", "confirm" => "destroy")

    assert_equal 303, response.status
    assert_equal "/solid_objects/instances", response.headers["location"]
    assert_nil SolidObjects::Instance.find_by(id: @instance.id)
  end

  test "re-renders the page with 422 when the confirmation is missing" do
    response = post("/instances/#{@instance.id}/destroy")

    assert_equal 422, response.status
    assert_includes response.body, "Confirm the destruction to destroy this instance"
    # The re-rendered page carries the form again, so the operator can check
    # the box and try once more.
    assert_includes response.body, %(action="/solid_objects/instances/#{@instance.id}/destroy")
    refute_nil SolidObjects::Instance.find_by(id: @instance.id)
  end

  test "re-renders the page with 422 when the confirmation is not the exact value" do
    response = post("/instances/#{@instance.id}/destroy", "confirm" => "yes")

    assert_equal 422, response.status
    refute_nil SolidObjects::Instance.find_by(id: @instance.id)
  end

  test "re-renders the instance panels so the refused page matches the detail page" do
    mark_ready(create_message(@instance, operation: "panel-operation"))
    now = SolidObjects.database_adapter.database_now
    SolidObjects::Reminder.create!(
      instance: @instance,
      actor_type: @instance.actor_type,
      actor_id: @instance.actor_id,
      name: "panel-reminder",
      operation: "tick",
      arguments: {},
      next_run_at: now
    )

    detail = get("/instances/#{@instance.id}").body
    response = post("/instances/#{@instance.id}/destroy")

    assert_equal 422, response.status
    # The refused re-render and the detail page show the same panels. A panel
    # present on one render path and missing from the other is the drift the
    # shared loader exists to prevent.
    assert_includes response.body, "panel-operation"
    assert_includes response.body, "panel-reminder"
    assert_includes detail, "panel-operation"
    assert_includes detail, "panel-reminder"
  end

  test "rejects a post without the csrf token and keeps the instance" do
    response = post_without_csrf_token("/instances/#{@instance.id}/destroy", "confirm" => "destroy")

    assert_equal 403, response.status
    refute_nil SolidObjects::Instance.find_by(id: @instance.id)
  end

  test "hides the form and rejects the post when administration denies destroy" do
    SolidObjects.configuration.authorize_administration = ->(**kwargs) { kwargs[:action] != "destroy" }

    page = get("/instances/#{@instance.id}")

    assert_equal 200, page.status
    refute_includes page.body, "/destroy"

    response = post("/instances/#{@instance.id}/destroy", "confirm" => "destroy")

    assert_equal 403, response.status
    refute_nil SolidObjects::Instance.find_by(id: @instance.id)
  end

  test "runs authorize_destroy with the stored identity and the request as context" do
    seen = []
    SolidObjects.configuration.authorize_destroy = ->(actor_type:, actor_id:, authorization_context:) do
      seen << [ actor_type, actor_id, authorization_context ]
      true
    end

    response = post("/instances/#{@instance.id}/destroy", "confirm" => "destroy")

    assert_equal 303, response.status
    assert_equal 1, seen.size
    actor_type, actor_id, context = seen.first
    assert_equal ACTOR_TYPE, actor_type
    assert_equal "destroy-me", actor_id
    assert_kind_of SolidObjects::Web::Action, context
  end

  test "keeps the instance when the authorize_destroy hook denies" do
    SolidObjects.configuration.authorize_destroy = ->(**) { false }

    response = post("/instances/#{@instance.id}/destroy", "confirm" => "destroy")

    assert_equal 403, response.status
    refute_nil SolidObjects::Instance.find_by(id: @instance.id)
  end

  test "answers 404 for an unknown instance and destroys nothing" do
    response = post("/instances/999999/destroy", "confirm" => "destroy")

    assert_equal 404, response.status
    refute_nil SolidObjects::Instance.find_by(id: @instance.id)
  end

  test "re-renders the page with 422 when the actor type is no longer registered" do
    stale = create_instance(actor_type: "web-instance-destroy-gone", actor_id: "stale")

    response = post("/instances/#{stale.id}/destroy", "confirm" => "destroy")

    assert_equal 422, response.status
    assert_includes response.body, "UnknownActorType"
    refute_nil SolidObjects::Instance.find_by(id: stale.id)
  end
end

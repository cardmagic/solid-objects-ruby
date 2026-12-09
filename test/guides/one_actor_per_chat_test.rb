# frozen_string_literal: true

require_relative "guide_test_helper"
require_relative "../../examples/guides/one_actor_per_chat/chat"
require_relative "../../examples/guides/one_actor_per_chat/chat_reply"
require_relative "../../examples/guides/one_actor_per_chat/chat_user"
require_relative "../../examples/guides/one_actor_per_chat/stand_in_model"
require_relative "../../examples/guides/one_actor_per_chat/chat_session"
require_relative "../../examples/guides/one_actor_per_chat/chat_turn"

class OneActorPerChatGuideTest < ActiveSupport::TestCase
  include SolidObjects::TestHelper
  include GuideTestSupport

  class WorkerStopped < StandardError; end

  WAIT_SECONDS = 15

  setup do
    GuideSchema.reset
    SolidObjects.configuration.retry_delay = ->(_attempt) { 0 }
    load File.expand_path("../../examples/guides/one_actor_per_chat/solid_objects.rb", __dir__)
    ChatSession.ensure_registered!
    @owner = ChatUser.new(user_id: 1)
    @stranger = ChatUser.new(user_id: 2)
  end

  test "turns queued while no worker runs apply in send order, and each chat keeps its own turns" do
    first_chat = new_chat
    second_chat = new_chat

    ChatTurn.submit(user: @owner, chat_id: first_chat, turn_id: "a-1", text: "hello")
    ChatTurn.submit(user: @owner, chat_id: second_chat, turn_id: "b-1", text: "good morning")
    ChatTurn.submit(user: @owner, chat_id: first_chat, turn_id: "a-2", text: "how are you")
    ChatTurn.submit(user: @owner, chat_id: second_chat, turn_id: "b-2", text: "is it raining")
    assert_equal [], turn_ids(first_chat)

    drain_solid_objects(roles: [ :actors ])

    assert_equal [ "a-1", "a-2" ], turn_ids(first_chat)
    assert_equal [ "b-1", "b-2" ], turn_ids(second_chat)
  end

  test "the turn ends before its reply, and an effect applies the reply after the turn" do
    chat_id = new_chat
    ChatTurn.submit(user: @owner, chat_id:, turn_id: "turn-1", text: "hello")

    drain_solid_objects(roles: [ :actors ])

    assert_equal [ { "turn_id" => "turn-1", "text" => "hello", "reply" => nil } ], turns(chat_id)
    assert_equal [ "pending" ], SolidObjects::Effect.pluck(:status)

    drain_solid_objects(roles: [ :effects, :actors ])

    assert_equal [ "Stand-in reply to: hello" ], replies(chat_id)
  end

  test "a reply for an older turn is ignored" do
    chat_id = new_chat
    ChatTurn.submit(user: @owner, chat_id:, turn_id: "turn-1", text: "hello")
    drain_solid_objects(roles: [ :actors ])
    ChatTurn.submit(user: @owner, chat_id:, turn_id: "turn-2", text: "are you there")

    drain_solid_objects(roles: [ :effects ])
    drain_solid_objects(roles: [ :actors ])

    assert_equal [ nil, nil ], replies(chat_id)

    drain_solid_objects(roles: [ :effects, :actors ])

    assert_equal 2, ChatReply.count
    assert_equal [ nil, "Stand-in reply to: are you there" ], replies(chat_id)
  end

  test "the same effect delivered twice records one reply" do
    deliveries = lose_first_result_of(:generate_reply)
    model_calls = count_model_calls
    chat_id = new_chat
    ChatTurn.submit(user: @owner, chat_id:, turn_id: "turn-1", text: "hello")

    drain_solid_objects(roles: [ :actors, :effects ])

    assert_equal [ 1, 2 ], deliveries.map(&:attempt)
    assert_equal 1, deliveries.map(&:id).uniq.length
    assert_equal [ "hello" ], model_calls
    assert_equal 1, ChatReply.count
    assert_equal [ "Stand-in reply to: hello" ], replies(chat_id)
  ensure
    restore_model
  end

  test "the same turn ID sent twice changes the chat once" do
    chat_id = new_chat
    first = ChatTurn.submit(user: @owner, chat_id:, turn_id: "turn-1", text: "hello")
    second = ChatTurn.submit(user: @owner, chat_id:, turn_id: "turn-1", text: "hello")
    drain_solid_objects(roles: [ :actors, :effects ])
    SolidObjects::MessagePruner.new(now: 31.days.from_now).prune

    after_retention = ChatTurn.submit(user: @owner, chat_id:, turn_id: "turn-1", text: "hello")
    drain_solid_objects(roles: [ :actors, :effects ])

    assert_equal first.id, second.id
    refute_equal first.id, after_retention.id
    assert_equal [ "turn-1" ], turn_ids(chat_id)
    assert_equal 1, ChatReply.count
  end

  test "a wake-up that falls due while the runtime is stopped runs once after a restart" do
    chat_id = new_chat
    runtime = start_runtime
    ChatTurn.submit(user: @owner, chat_id:, turn_id: "turn-1", text: "hello")
    wait_for("the reply to turn-1") { replies(chat_id) == [ "Stand-in reply to: hello" ] }
    runtime.stop
    assert_equal [], follow_ups(chat_id)

    pass_follow_up_deadline(chat_id)
    runtime = start_runtime
    wait_for("the follow-up for turn-1") { follow_ups(chat_id).any? }
    runtime.stop

    assert_equal [ "turn-1" ], follow_ups(chat_id)
    assert_equal [ [ "completed", 1 ] ], SolidObjects::Reminder.where(actor_id: chat_id).pluck(:status, :occurrence)
    assert_equal 0, drain_solid_objects
  ensure
    runtime&.stop
  end

  test "a wake-up for an older turn changes nothing" do
    chat_id = new_chat
    ChatTurn.submit(user: @owner, chat_id:, turn_id: "turn-1", text: "hello")
    drain_solid_objects(roles: [ :actors ])
    ChatTurn.submit(user: @owner, chat_id:, turn_id: "turn-2", text: "are you there")

    assert_equal 1, run_due_reminders(now: 11.minutes.from_now)
    drain_solid_objects(roles: [ :actors ])
    assert_equal [], follow_ups(chat_id)

    assert_equal 1, run_due_reminders(now: 21.minutes.from_now)
    drain_solid_objects(roles: [ :actors ])
    assert_equal [ "turn-2" ], follow_ups(chat_id)
  end

  test "a caller who does not own the chat is not authorized" do
    chat_id = new_chat

    assert_raises(SolidObjects::Unauthorized) do
      ChatTurn.submit(user: @stranger, chat_id:, turn_id: "turn-1", text: "hello")
    end
    assert_raises(SolidObjects::Unauthorized) do
      ChatSession.ref(chat_id).snapshot(authorization_context: @stranger)
    end
    assert_raises(SolidObjects::Unauthorized) do
      ChatSession.ref(chat_id).async(authorization_context: @owner)
        .apply_reply(effect_id: "forged", arguments: { "turn_id" => "turn-1" }, result: { "text" => "forged" })
    end
    assert_equal 0, SolidObjects::Message.count
    assert_equal [], turn_ids(chat_id)
  end

  private

  def new_chat
    Chat.create!(user_id: @owner.user_id).id.to_s
  end

  def turns(chat_id)
    ChatSession.ref(chat_id).snapshot(authorization_context: @owner).turns
  end

  def turn_ids(chat_id)
    turns(chat_id).map { |turn| turn.fetch("turn_id") }
  end

  def replies(chat_id)
    turns(chat_id).map { |turn| turn.fetch("reply") }
  end

  def follow_ups(chat_id)
    ChatSession.ref(chat_id).snapshot(authorization_context: @owner).follow_ups
  end

  def start_runtime
    SolidObjects::Supervisor.new.tap(&:start)
  end

  def wait_for(description)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + WAIT_SECONDS
    until yield
      if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        flunk "#{description} did not arrive within #{WAIT_SECONDS} seconds"
      end
      sleep 0.05
    end
  end

  def pass_follow_up_deadline(chat_id)
    SolidObjects::Reminder.where(actor_id: chat_id, operation: "follow_up").update_all(next_run_at: 1.minute.ago)
  end

  def lose_first_result_of(effect_name)
    handler = SolidObjects.effect_registry.fetch(effect_name)
    deliveries = []
    SolidObjects.register_effect(effect_name) do |arguments, context|
      deliveries << context
      result = handler.call(arguments, context)
      raise WorkerStopped, "the worker stopped before it recorded the result" if context.attempt == 1

      result
    end
    deliveries
  end

  def count_model_calls
    @original_reply_to = StandInModel.method(:reply_to)
    original = @original_reply_to
    calls = []
    StandInModel.define_singleton_method(:reply_to) do |text|
      calls << text
      original.call(text)
    end
    calls
  end

  def restore_model
    StandInModel.define_singleton_method(:reply_to, @original_reply_to) if @original_reply_to
  end
end

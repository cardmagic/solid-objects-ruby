# frozen_string_literal: true

ENV["RAILS_ENV"] = "test"

require_relative "config/environment"
require "action_dispatch/testing/integration"
require "json"
require "solid_objects/schema_bootstrap"

ActiveRecord::Migration.verbose = false
SolidObjects::SchemaBootstrap.install
ActionController::Base.allow_forgery_protection = false

EXAMPLE = File.expand_path("../../examples/application", __dir__)

User = Data.define(:id, :chat_room_ids)
USERS = {
  "alice" => User.new(id: 1, chat_room_ids: [ "book-club" ]),
  "bob" => User.new(id: 2, chat_room_ids: [ "bob-room" ])
}.freeze

ChatRoomPolicy = Data.define(:user) do
  def access?(chat_room_id) = user.chat_room_ids.include?(chat_room_id)
end

require File.join(EXAMPLE, "app/actors/chat_room_actor")
require File.join(EXAMPLE, "app/actors/shopping_cart_actor")
require File.join(EXAMPLE, "app/controllers/application_controller")

class ApplicationController
  def current_user
    USERS[session[:user_name]]
  end
end

class SessionsController < ActionController::Base
  def create
    session[:user_name] = params.require(:user_name)
    head :no_content
  end
end

require File.join(EXAMPLE, "app/controllers/cart_controller")
require File.join(EXAMPLE, "app/controllers/chat_rooms_controller")
load File.join(EXAMPLE, "config/initializers/solid_objects.rb")

Rails.application.routes.append { post "session", to: "sessions#create" }
load File.join(EXAMPLE, "config/routes.rb")

browser = ActionDispatch::Integration::Session.new(Rails.application)

def report(name, browser, state)
  puts "#{name}_status=#{browser.response.status}"
  puts "#{name}_location=#{browser.response.location}"
  puts "#{name}_state=#{JSON.generate(state.call)}"
end

def cart(user_name)
  ShoppingCartActor.ref(USERS.fetch(user_name).id).snapshot(authorization_context: USERS.fetch(user_name))
end

def chat_room(chat_room_id, user_name)
  ChatRoomActor.ref(chat_room_id).snapshot(authorization_context: USERS.fetch(user_name))
end

ChatRoomActor.ref("bob-room").sync(authorization_context: USERS.fetch("bob")).join(user_id: "2")

browser.post("/session", params: { user_name: "alice" })
puts "sign_in_status=#{browser.response.status}"

browser.post("/cart/add_item", params: { product_id: "shirt", unit_price_cents: 2500, quantity: 2 })
report("add_item", browser, -> { cart("alice").items })

browser.post("/cart/add_item", params: { product_id: "hat", unit_price_cents: 1500 })
browser.post("/cart/change_quantity", params: { product_id: "shirt", quantity: 3 })
report("change_quantity", browser, -> { cart("alice").items })

browser.post("/cart/remove_item", params: { product_id: "hat" })
report("remove_item", browser, -> { cart("alice").items })

browser.post("/cart/checkout")
report("checkout", browser, -> { cart("alice").checkout_status })

browser.post("/chat_rooms/book-club/join")
report("join", browser, -> { chat_room("book-club", "alice").members })

browser.post("/chat_rooms/book-club/create_message", params: { body: "Hello" })
report("create_message", browser, -> { chat_room("book-club", "alice").recent_messages.map { |message| message.fetch("body") } })

browser.post("/chat_rooms/book-club/leave")
report("leave", browser, -> { chat_room("book-club", "alice").members })

browser.post("/chat_rooms/bob-room/join")
report("denied_join", browser, -> { chat_room("bob-room", "bob").members })

browser.post("/chat_rooms/bob-room/create_message", params: { body: "Hello" })
report("denied_create_message", browser, -> { chat_room("bob-room", "bob").recent_messages })

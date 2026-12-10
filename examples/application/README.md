# Example application source

This directory contains the host-application pieces for the shopping cart and
chat room examples. Copy them into a Rails application that has run
`bin/rails generate solid_objects:install`, mount the engine for administration,
and start the runtime with `bundle exec solid_objects start`. Add the
`rescue_from` in `app/controllers/application_controller.rb` to your own
`ApplicationController`. Do not replace your controller with this file.

The payment adapter receives the durable effect ID as its provider idempotency
key. The chat actor also gives every submitted chat message a caller-generated
message ID and checks that ID in durable actor state, because actor handlers may
be redelivered.

The views demonstrate explicit `broadcast: :value` scalar replacement and a
default invalidation-only chat-message ERB component. The chat component
receives `recent_messages` as an ordinary Ruby array, rerenders its `<ol>` after
committed changes, and refreshes through the authenticated host request
context. Turbo append intents remain roadmap work.

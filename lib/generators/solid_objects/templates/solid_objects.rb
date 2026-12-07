# rbs_inline: enabled

SolidObjects.configure do |configuration|
  configuration.worker_count = 1
  configuration.effect_worker_count = 1
  configuration.broadcast_worker_count = 1
  configuration.reminder_scheduler_count = 1
  configuration.message_retention = 30.days
  configuration.process_retention = 7.days
  configuration.prune_batch_size = 1_000

  # Override message retention only for actor types with different audit or
  # privacy requirements:
  #
  # configuration.message_retention_by_actor_type = {
  #   "AuditActor" => 365.days,
  #   "EphemeralCounter" => 1.day
  # }
  #
  # Actor instances never expire unless their type is listed here. Expiration
  # removes idle state and completed history, so start with the preview command:
  #
  # configuration.instance_retention_by_actor_type = {
  #   "EphemeralCounter" => 30.days
  # }
  #
  #   bundle exec solid_objects prune_instances

  # Every policy denies by default, so a fresh installation is intentionally
  # inert. Replace these policies before invoking actors.
  #
  # Message and query policies gate direct calls, sync, async, and state reads.
  # Destroy removes an actor and all of its durable work. Subscription gates
  # Action Cable streams. Administration gates engine pages, pruning, and
  # operational commands. Keep the last three denied until their callers are
  # authenticated.
  #
  # Prefer policies that bind actor_type and actor_id to a trusted
  # authorization_context. See:
  # https://github.com/cardmagic/solid-objects-ruby/blob/main/docs/authorization.md
  # and run:
  #
  #   bin/rails solid_objects:doctor
  #
  # after configuring the application.
  configuration.authorize_message = ->(**) { false }
  configuration.authorize_query = ->(**) { false }
  configuration.authorize_destroy = ->(**) { false }
  configuration.authorize_subscription = ->(**) { false }
  configuration.authorize_administration = ->(**) { false }

  # The caller chooses the actor ID. A policy that decides on the actor type or
  # a service name alone lets that caller act on every actor. Bind actor_type
  # and actor_id to the principal that each call passes as
  # authorization_context. With the ServicePrincipal class from
  # https://github.com/cardmagic/solid-objects-ruby/blob/main/docs/authorization.md#a-service-or-background-job-policy
  # a job or a service sends only the operations that it was given, and only to
  # an account that its tenant owns:
  #
  # service_policy = lambda do |actor_type:, actor_id:, operation:, authorization_context:, **|
  #   principal = authorization_context
  #   return false unless principal.is_a?(ServicePrincipal)
  #   return false unless actor_type == "LedgerAccount"
  #
  #   principal.may?(operation) && principal.owns_account?(actor_id)
  # end
  # configuration.authorize_message = service_policy
  # configuration.authorize_query = service_policy

  # The engine route POST /solid_objects/transmit ingests transmit envelopes
  # from another Solid Objects runtime. It stays denied until its callers are
  # authenticated, because the ingest skips authorize_message by design:
  #
  # configuration.authorize_transmission = lambda do |envelope:, authorization_context:|
  #   ActiveSupport::SecurityUtils.secure_compare(
  #     authorization_context.request.headers["Authorization"].to_s,
  #     "Bearer #{Rails.application.credentials.transmit_token}"
  #   )
  # end
  #
  # When the sending runtime names actor types differently, map them here:
  #
  # configuration.transmission_actor_type_resolver = ->(actor_type) { actor_type.sub("browser-", "server-") }
  configuration.authorize_transmission = ->(**) { false }

  # Configure component_authorization_context to return the authenticated
  # principal used for reactive component refreshes.

  # Payloads are delivered over Action Cable, so without a resolver the payload
  # block and authorize_query receive the Cable connection while a controller
  # render passes an application object. Resolve both to the same type and the
  # authorization hook stops having to tell them apart:
  #
  # configuration.component_authorization_context = ->(controller:) { controller.current_account }
  # configuration.payload_authorization_context = ->(connection:) { connection.current_account }

  # On hosts where shell access is already an authenticated administrative
  # boundary, this enables only gem commands that pass the CLI context:
  #
  # configuration.authorize_administration = lambda do |authorization_context:, **|
  #   authorization_context.is_a?(Hash) && authorization_context[:source] == "cli"
  # end

  # Runtime roles poll for work and are woken early by an in-process signal,
  # which cannot reach another process. On PostgreSQL, notifications remove that
  # delay. This opens a connection per waiting thread outside the pool and does
  # not work through a transaction-pooling proxy such as PgBouncer, so it is
  # opt-in:
  #
  # configuration.wake_up_adapter = SolidObjects::WakeUpAdapters.for
end

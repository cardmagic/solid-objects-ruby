# rbs_inline: enabled

module SolidObjects
  module CommitActionEnqueueWarning
    STORAGE_KEY = :solid_objects_commit_action_enqueue_watch
    ENQUEUE_EVENTS = /\Aenqueue(?:_at|_all)?\.active_job\z/
    STATEMENT_EVENT = "sql.active_record"

    class Watch
      # @rbs @commit_action_name: String
      # @rbs @connection: untyped
      # @rbs @turn_writes: Integer
      # @rbs @enqueue_starts: Array[Integer]

      attr_reader :commit_action_name

      # @rbs (commit_action_name: String, connection: untyped) -> void
      def initialize(commit_action_name:, connection:)
        @commit_action_name = commit_action_name
        @connection = connection
        @turn_writes = 0
        @enqueue_starts = []
      end

      # @rbs () -> void
      def start_enqueue
        @enqueue_starts.push(@turn_writes)
      end

      # @rbs () -> bool
      def finish_enqueue_outside_turn?
        started = @enqueue_starts.pop
        return false if started.nil?

        @turn_writes == started
      end

      # @rbs (Hash[Symbol, untyped]) -> void
      def record_statement(payload)
        return if @enqueue_starts.empty?
        return if payload[:exception]
        return unless payload[:connection].equal?(@connection)
        return unless @connection.write_query?(payload[:sql])

        @turn_writes += 1
      end
    end

    module EnqueueListener
      class << self
        # @rbs (String, String, Hash[Symbol, untyped]) -> void
        def start(_name, _id, _payload)
          CommitActionEnqueueWarning.current&.start_enqueue
        rescue
          nil
        end

        # @rbs (String, String, Hash[Symbol, untyped]) -> void
        def finish(_name, _id, payload)
          watch = CommitActionEnqueueWarning.current
          return unless watch
          return unless watch.finish_enqueue_outside_turn?

          Array(payload[:jobs] || payload[:job])
            .select(&:successfully_enqueued?)
            .each { |job| CommitActionEnqueueWarning.report(commit_action_name: watch.commit_action_name, job_class: job.class) }
        rescue
          nil
        end
      end
    end

    module StatementListener
      class << self
        # @rbs (String, String, Hash[Symbol, untyped]) -> void
        def start(_name, _id, _payload)
        end

        # @rbs (String, String, Hash[Symbol, untyped]) -> void
        def finish(_name, _id, payload)
          CommitActionEnqueueWarning.current&.record_statement(payload)
        rescue
          nil
        end
      end
    end

    @mutex = Mutex.new
    @installed = false
    @reported = Set.new

    class << self
      # @rbs (commit_action_name: String, connection: untyped) { () -> untyped } -> untyped
      def watch(commit_action_name:, connection:)
        install
        previous = current
        ActiveSupport::IsolatedExecutionState[STORAGE_KEY] = Watch.new(commit_action_name:, connection:)
        yield
      ensure
        ActiveSupport::IsolatedExecutionState[STORAGE_KEY] = previous
      end

      # @rbs () -> Watch?
      def current
        ActiveSupport::IsolatedExecutionState[STORAGE_KEY]
      end

      # @rbs (commit_action_name: String, job_class: Class) -> void
      def report(commit_action_name:, job_class:)
        return unless first_report?([ commit_action_name, job_class.name ])

        SolidObjects.configuration.logger.warn(
          "Solid Objects commit action #{commit_action_name.inspect} enqueued #{job_class.name}, " \
            "and the queue did not write the job through the turn's database connection. " \
            "The job is not part of the turn's transaction: a turn that rolls back and runs again " \
            "can leave the job queued, and a turn that commits can lose the job. " \
            "Use emit with an idempotent effect consumer, or a queue in the database " \
            "that Solid Objects shares with ActiveRecord::Base. " \
            "Solid Objects reports this once for each commit action and job class."
        )
      rescue
        nil
      end

      # @rbs () -> void
      def reset!
        @mutex.synchronize { @reported = Set.new }
      end

      private

      # @rbs () -> void
      def install
        return if @installed

        @mutex.synchronize do
          next if @installed

          ActiveSupport::Notifications.subscribe(ENQUEUE_EVENTS, EnqueueListener)
          ActiveSupport::Notifications.subscribe(STATEMENT_EVENT, StatementListener)
          @installed = true
        end
      end

      # @rbs (Array[String?]) -> bool
      def first_report?(key)
        @mutex.synchronize { !@reported.add?(key).nil? }
      end
    end
  end
end

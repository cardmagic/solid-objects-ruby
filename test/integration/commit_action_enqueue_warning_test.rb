# frozen_string_literal: true

require "database_test_helper"
require "active_job"
require "fileutils"
require "tmpdir"

ActiveJob::Base.logger = Logger.new(nil)

class CommitActionEnqueueWarningTest < ActiveSupport::TestCase
  class QueueDatabaseRecord < ActiveRecord::Base
    self.abstract_class = true
  end

  class SeparateQueueRow < QueueDatabaseRecord
    self.table_name = "separate_queue_rows"
  end

  class SharedQueueRow < ActiveRecord::Base
    self.table_name = "commit_action_shared_queue_rows"
  end

  class TableQueueAdapter
    attr_reader :rows

    def initialize(rows)
      @rows = rows
    end

    def enqueue_after_transaction_commit?
      false
    end

    def enqueue(job)
      rows.create!(job_class: job.class.name)
    end

    def enqueue_at(job, _timestamp)
      enqueue(job)
    end

    def enqueue_all(jobs)
      jobs.each do |job|
        enqueue(job)
        job.successfully_enqueued = true
      end
      jobs.length
    end
  end

  class SeparateQueueJob < ActiveJob::Base
    self.queue_adapter = TableQueueAdapter.new(SeparateQueueRow)

    def perform(*)
    end
  end

  class SharedQueueJob < ActiveJob::Base
    self.queue_adapter = TableQueueAdapter.new(SharedQueueRow)

    def perform(*)
    end
  end

  class DeferredSeparateQueueJob < ActiveJob::Base
    self.queue_adapter = TableQueueAdapter.new(SeparateQueueRow)
    if respond_to?(:enqueue_after_transaction_commit=)
      self.enqueue_after_transaction_commit = (ActiveJob.version < Gem::Version.new("8.0")) ? :always : true
    end

    def perform(*)
    end
  end

  class MemoryQueueJob < ActiveJob::Base
    self.queue_adapter = :test

    def perform(*)
    end
  end

  class ReadingSeparateQueueJob < ActiveJob::Base
    self.queue_adapter = TableQueueAdapter.new(SeparateQueueRow)

    before_enqueue { SolidObjectsTestDomainRecord.count }

    def perform(*)
    end
  end

  class EnqueueingActor < SolidObjects::Actor
    actor_type "commit-action-enqueue"

    attribute :turns, default: 0

    def run(action:)
      self.turns = turns + 1
      commit_action action
    end
  end

  class RecordingLogger < Logger
    attr_reader :warnings

    def initialize
      super(nil)
      @warnings = []
    end

    def warn(message = nil)
      warnings << message
      true
    end
  end

  class RaisingLogger < Logger
    def initialize
      super(nil)
    end

    def warn(*)
      raise "logger failed"
    end
  end

  setup do
    ActiveRecord::Base.connection.create_table(:commit_action_shared_queue_rows, if_not_exists: true) do |table|
      table.string :job_class, null: false
    end
    @queue_directory = Dir.mktmpdir
    QueueDatabaseRecord.establish_connection(
      adapter: "sqlite3",
      database: File.join(@queue_directory, "queue.sqlite3"),
      pool: 5,
      timeout: 5_000
    )
    QueueDatabaseRecord.connection.create_table(:separate_queue_rows) do |table|
      table.string :job_class, null: false
    end
    @logger = RecordingLogger.new
    SolidObjects.configuration.logger = @logger
    SolidObjects.configuration.max_attempts = 1
    SolidObjects.register_commit_action(:enqueue_separate) { SeparateQueueJob.perform_later("order-1") }
    SolidObjects.register_commit_action(:enqueue_shared) { SharedQueueJob.perform_later("order-1") }
  end

  teardown do
    ActiveRecord::Base.connection.drop_table(:commit_action_shared_queue_rows, if_exists: true)
    QueueDatabaseRecord.connection_pool.disconnect!
    QueueDatabaseRecord.remove_connection
    FileUtils.remove_entry(@queue_directory)
  end

  test "a job enqueued to a queue in another database is reported and still enqueued" do
    EnqueueingActor.ref("separate").run(action: "enqueue_separate")

    assert_equal 1, @logger.warnings.length
    warning = @logger.warnings.sole
    assert_includes warning, "\"enqueue_separate\""
    assert_includes warning, SeparateQueueJob.name
    assert_includes warning, "is not part of the turn's transaction"
    assert_includes warning, "the turn and the job can commit or fail separately"
    assert_includes warning, "emit"
    assert_equal 1, turns_committed("separate")
    assert_equal [ SeparateQueueJob.name ], SeparateQueueRow.pluck(:job_class)
  end

  test "a job enqueued to a queue in the shared database is not reported" do
    EnqueueingActor.ref("shared").run(action: "enqueue_shared")

    assert_empty @logger.warnings
    assert_equal 1, turns_committed("shared")
    assert_equal [ SharedQueueJob.name ], SharedQueueRow.pluck(:job_class)
  end

  test "a job enqueued to an in-memory queue is reported and still enqueued" do
    SolidObjects.register_commit_action(:enqueue_memory) { MemoryQueueJob.perform_later("order-1") }

    EnqueueingActor.ref("memory").run(action: "enqueue_memory")

    assert_equal 1, @logger.warnings.length
    assert_includes @logger.warnings.sole, MemoryQueueJob.name
    assert_equal 1, turns_committed("memory")
    assert_equal [ MemoryQueueJob ], MemoryQueueJob.queue_adapter.enqueued_jobs.map { |job| job.fetch(:job) }
  end

  test "a job that Rails defers until after the commit is reported once the turn commits" do
    skip "Active Job #{ActiveJob.version} cannot defer an enqueue" unless DeferredSeparateQueueJob.respond_to?(:enqueue_after_transaction_commit=)
    SolidObjects.register_commit_action(:enqueue_deferred) { DeferredSeparateQueueJob.perform_later("order-1") }

    EnqueueingActor.ref("deferred").run(action: "enqueue_deferred")

    assert_equal 1, @logger.warnings.length
    assert_includes @logger.warnings.sole, DeferredSeparateQueueJob.name
    assert_includes @logger.warnings.sole, "the turn and the job can commit or fail separately"
    assert_equal 1, turns_committed("deferred")
    assert_equal [ DeferredSeparateQueueJob.name ], SeparateQueueRow.pluck(:job_class)
  end

  test "a commit action that enqueues nothing is not reported" do
    SolidObjects.register_commit_action(:write_record) { SolidObjectsTestDomainRecord.create!(name: "written") }

    EnqueueingActor.ref("plain").run(action: "write_record")

    assert_empty @logger.warnings
    assert_equal 1, turns_committed("plain")
    assert_equal [ "written" ], SolidObjectsTestDomainRecord.pluck(:name)
  end

  test "a job enqueued outside a commit action is not reported" do
    SeparateQueueJob.perform_later("order-1")

    assert_empty @logger.warnings
    assert_equal [ SeparateQueueJob.name ], SeparateQueueRow.pluck(:job_class)
  end

  test "each commit action and job class is reported once per process" do
    SolidObjects.register_commit_action(:enqueue_separate_again) { SeparateQueueJob.perform_later("order-2") }

    3.times { EnqueueingActor.ref("busy").run(action: "enqueue_separate") }
    2.times { EnqueueingActor.ref("busy").run(action: "enqueue_separate_again") }

    assert_equal 2, @logger.warnings.length
    assert_equal 1, @logger.warnings.count { |warning| warning.include?("\"enqueue_separate\"") }
    assert_equal 1, @logger.warnings.count { |warning| warning.include?("\"enqueue_separate_again\"") }
    assert_equal 5, turns_committed("busy")
    assert_equal 5, SeparateQueueRow.count
  end

  test "a scheduled job and a bulk enqueue to another database are reported" do
    SolidObjects.register_commit_action(:schedule_separate) do
      SeparateQueueJob.set(wait: 5.minutes).perform_later("order-1")
    end
    SolidObjects.register_commit_action(:enqueue_all_separate) do
      ActiveJob.perform_all_later(SeparateQueueJob.new("order-1"), SeparateQueueJob.new("order-2"))
    end

    EnqueueingActor.ref("scheduled").run(action: "schedule_separate")
    EnqueueingActor.ref("bulk").run(action: "enqueue_all_separate")

    assert_equal 2, @logger.warnings.length
    assert_includes @logger.warnings.first, "\"schedule_separate\""
    assert_includes @logger.warnings.last, "\"enqueue_all_separate\""
    assert_equal 3, SeparateQueueRow.count
  end

  test "a write through the turn connection outside the enqueue does not hide the report" do
    SolidObjects.register_commit_action(:write_and_enqueue_separate) do
      SolidObjectsTestDomainRecord.create!(name: "written")
      SeparateQueueJob.perform_later("order-1")
    end

    EnqueueingActor.ref("mixed").run(action: "write_and_enqueue_separate")

    assert_equal 1, @logger.warnings.length
    assert_equal [ "written" ], SolidObjectsTestDomainRecord.pluck(:name)
  end

  test "a read through the turn connection during the enqueue does not hide the report" do
    SolidObjects.register_commit_action(:read_and_enqueue_separate) { ReadingSeparateQueueJob.perform_later("order-1") }

    EnqueueingActor.ref("reading").run(action: "read_and_enqueue_separate")

    assert_equal 1, @logger.warnings.length
    assert_includes @logger.warnings.sole, ReadingSeparateQueueJob.name
  end

  test "a logger that raises does not disturb the turn or the enqueue" do
    SolidObjects.configuration.logger = RaisingLogger.new

    EnqueueingActor.ref("hostile").run(action: "enqueue_separate")

    assert_equal 1, turns_committed("hostile")
    assert_equal [ SeparateQueueJob.name ], SeparateQueueRow.pluck(:job_class)
  end

  private

  def turns_committed(actor_id)
    SolidObjects::Instance
      .find_by!(actor_type: "commit-action-enqueue", actor_id:)
      .state
      .fetch("turns")
  end
end

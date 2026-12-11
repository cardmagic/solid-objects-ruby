# rbs_inline: enabled

require "database_test_helper"
require "timeout"

class ProcessRegistrationLockTest < ActiveSupport::TestCase
  LockHolder = Struct.new(:thread, :release_signal) do
    def release
      return unless thread.alive?

      release_signal << true
      thread.join(5)
    end
  end

  setup do
    @lock_retry_attempts = SolidObjects.configuration.lock_retry_attempts
    @process_heartbeat_interval = SolidObjects.configuration.process_heartbeat_interval
  end

  teardown do
    SolidObjects.configuration.lock_retry_attempts = @lock_retry_attempts
    SolidObjects.configuration.process_heartbeat_interval = @process_heartbeat_interval
  end

  test "registration waits for another writer to release the SQLite lock" do
    skip "SQLite write locks" unless database_family == :sqlite

    holder = hold_sqlite_write_lock
    retries = record_busy_retries { holder.release }

    process_record = with_immediate_sqlite_lock_failure { SolidObjects::ProcessRegistry.new.register }

    assert process_record.persisted?
    assert_equal [ 1 ], retries
  ensure
    holder&.release
    remove_busy_retry_recorder
  end

  test "registration gives up on a lock that is still held after every retry" do
    skip "SQLite write locks" unless database_family == :sqlite

    SolidObjects.configuration.lock_retry_attempts = 2
    holder = hold_sqlite_write_lock
    retries = record_busy_retries

    error = assert_raises(ActiveRecord::ActiveRecordError) do
      with_immediate_sqlite_lock_failure { SolidObjects::ProcessRegistry.new.register }
    end

    assert_match(/locked/, error.message)
    assert_equal [ 1, 2 ], retries
  ensure
    holder&.release
    remove_busy_retry_recorder
  end

  test "heartbeat waits for another writer to release the SQLite lock" do
    skip "SQLite write locks" unless database_family == :sqlite

    registry = registered_process_with_heartbeat_due
    holder = hold_sqlite_write_lock
    retries = record_busy_retries { holder.release }

    heartbeat = with_immediate_sqlite_lock_failure { registry.heartbeat }

    assert heartbeat
    assert_equal [ 1 ], retries
  ensure
    holder&.release
    remove_busy_retry_recorder
  end

  test "heartbeat gives up on a lock that is still held after every retry" do
    skip "SQLite write locks" unless database_family == :sqlite

    SolidObjects.configuration.lock_retry_attempts = 2
    registry = registered_process_with_heartbeat_due
    holder = hold_sqlite_write_lock
    retries = record_busy_retries

    error = assert_raises(ActiveRecord::ActiveRecordError) do
      with_immediate_sqlite_lock_failure { registry.heartbeat }
    end

    assert_match(/locked/, error.message)
    assert_equal [ 1, 2 ], retries
  ensure
    holder&.release
    remove_busy_retry_recorder
  end

  private

  def registered_process_with_heartbeat_due
    SolidObjects.configuration.process_heartbeat_interval = 0
    SolidObjects::ProcessRegistry.new.tap(&:register)
  end

  def hold_sqlite_write_lock
    locked = Queue.new
    release_signal = Queue.new
    thread = Thread.new do
      SolidObjects::Record.connection_pool.with_connection do
        SolidObjects::Record.transaction do
          SolidObjectsTestDomainRecord.create!(name: "lock holder")
          locked << true
          release_signal.pop
        end
      end
    end
    holder = LockHolder.new(thread, release_signal)
    Timeout.timeout(5) { locked.pop }
    holder
  rescue Timeout::Error
    holder&.release
    raise
  end

  def record_busy_retries(&on_retry)
    retries = []
    SolidObjects.database_adapter.define_singleton_method(:wait_before_busy_retry) do |attempts|
      retries << attempts
      on_retry&.call
    end
    retries
  end

  def remove_busy_retry_recorder
    singleton = SolidObjects.database_adapter.singleton_class
    return unless singleton.method_defined?(:wait_before_busy_retry, false)

    singleton.send(:remove_method, :wait_before_busy_retry)
  end
end

# rbs_inline: enabled

# An executable proof for effect recovery coordination: an effect whose
# worker was SIGKILLed mid-handler stays deferred while the dead owner's
# heartbeat is still fresh, is retired through on_recovery and on_status
# once that heartbeat is stale, and reports already_retired on a later
# check. Run with:
#
#   bundle exec ruby examples/effect_recovery/demo.rb
#
# The integration test requires this file in a child process and asserts
# it prints nothing, so every executable line sits behind the script guard.

if __FILE__ == $PROGRAM_NAME
  require_relative "boot"
  require "fileutils"
  require "json"
  require "rbconfig"
  require "tmpdir"

  # Mirrors the actor in docs/effect-recovery.md. The status callback
  # accepts the retired payload's extra keys and the observation payload's
  # missing ones, the way every Ruby actor operation receives keywords.
  class ReportExport < SolidObjects::Actor
    actor_type "report-export"

    attribute :effect_handle, default: nil
    attribute :notifications, default: -> { [] }

    def start
      self.effect_handle = emit(
        :build_report,
        revision: 1,
        on_recovery: :recover,
        on_status: :checked,
        on_success: :finished
      )
      nil
    end

    def check
      request_effect_recovery(effect_handle)
      nil
    end

    # Only a new retirement invokes this callback. The payload carries the
    # effect's original arguments, so a replacement can guard on them.
    def recover(effect_id:, arguments:, outcome:)
      self.notifications += [ { "kind" => "recovery", "outcome" => outcome, "arguments" => arguments } ]
      nil
    end

    def checked(effect_id:, outcome:, arguments: nil, result: nil)
      self.notifications += [ { "kind" => "status", "outcome" => outcome } ]
      nil
    end

    # Never fires here: the worker is killed before the effect completes.
    def finished(effect_id:, arguments:, result:)
      self.notifications += [ { "kind" => "success", "arguments" => arguments, "result" => result } ]
      nil
    end
  end

  # @rbs (String message) -> void
  def prove(message)
    raise "proof failed: #{message}" unless yield
  end

  # @rbs () -> Array[[String, Integer]]
  def effect_rows
    SolidObjects::Effect.order(:effect_id).pluck(:status, :attempt_count)
  end

  # @rbs () -> Array[Hash[String, untyped]]
  def notifications
    SolidObjects::Instance.find_by!(actor_type: "report-export", actor_id: "export-1").state.fetch("notifications")
  end

  # @rbs () -> void
  def drain
    worker = SolidObjects::Worker.new
    begin
      worker.run_until_idle
    ensure
      worker.stop
    end
  end

  directory = Dir.mktmpdir("solid_objects_effect_recovery_")
  begin
    database_path = File.join(directory, "state.sqlite3")
    EffectRecoveryBoot.call(database_path)

    ref = ReportExport.ref("export-1")
    ref.async.start
    drain
    staged_rows = effect_rows
    prove("start stages one pending effect") { staged_rows == [ [ "pending", 0 ] ] }
    prove("nothing is reported before a check") { notifications.empty? }

    # The child claims the effect, announces it through the inherited pipe,
    # then blocks inside the handler. SIGKILL leaves the claim and the
    # fresh heartbeat behind, exactly like a crash mid-handler.
    reader, writer = IO.pipe
    pid = Process.spawn(
      RbConfig.ruby, File.expand_path("effect_worker.rb", __dir__), database_path,
      chdir: EffectRecoveryBoot::ROOT,
      out: writer
    )
    writer.close
    started = reader.gets
    unless started == "effect.started\n"
      _, worker_status = Process.wait2(pid)
      raise "the effect worker never announced its claim (exit #{worker_status.exitstatus.inspect})"
    end
    Process.kill("KILL", pid)
    _, kill_status = Process.wait2(pid)
    reader.close
    prove("the demo SIGKILLed the effect worker") do
      kill_status.signaled? && kill_status.termsig == Signal.list.fetch("KILL")
    end
    killed_rows = effect_rows
    prove("the killed worker left its effect processing") { killed_rows == [ [ "processing", 1 ] ] }

    # A check while the dead owner's heartbeat is still fresh defers: the
    # library does not retire work its owner might still be finishing.
    # Outcomes are compared with the public EffectRecoveryOutcome constants.
    ref.async.check
    drain
    deferred_rows = effect_rows
    prove("a fresh owner defers the check") do
      notifications == [ { "kind" => "status", "outcome" => SolidObjects::EffectRecoveryOutcome::DEFERRED } ] &&
        deferred_rows == [ [ "processing", 1 ] ]
    end

    # Age every heartbeat, so the owner is now unreachable. This stands in
    # for waiting past process_alive_threshold. The check retires the
    # effect and notifies recovery and status. Retirement
    # fences library state; it does not cancel external work. The killed
    # handler cannot be stopped from here, which is why real effects must
    # stay idempotent across retries and replacements.
    SolidObjects::Process.update_all(last_heartbeat_at: Time.at(0))
    ref.async.check
    drain
    retired_rows = effect_rows
    prove("a stale owner retires the effect once") do
      notifications == [
        { "kind" => "status", "outcome" => SolidObjects::EffectRecoveryOutcome::DEFERRED },
        { "kind" => "recovery", "outcome" => SolidObjects::EffectRecoveryOutcome::RETIRED, "arguments" => { "revision" => 1 } },
        { "kind" => "status", "outcome" => SolidObjects::EffectRecoveryOutcome::RETIRED }
      ] && retired_rows == [ [ "completed", 1 ] ]
    end

    # A later check on the same handle reports the earlier retirement
    # instead of retiring again, and the success callback never fired.
    ref.async.check
    drain
    later_rows = effect_rows
    prove("a later check reports already_retired") do
      notifications.last == { "kind" => "status", "outcome" => SolidObjects::EffectRecoveryOutcome::ALREADY_RETIRED } &&
        notifications.none? { |notification| notification["kind"] == "success" } &&
        later_rows == [ [ "completed", 1 ] ]
    end

    puts JSON.generate(
      "signaled" => kill_status.signaled?,
      "termsig" => kill_status.termsig,
      "effect_rows" => {
        "staged" => staged_rows,
        "killed" => killed_rows,
        "deferred" => deferred_rows,
        "retired" => retired_rows,
        "later" => later_rows
      },
      "notifications" => notifications
    )
  ensure
    FileUtils.remove_entry(directory) if directory
  end
end

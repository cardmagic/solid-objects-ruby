# rbs_inline: enabled

require_relative "boot"

database_path = ARGV[0]
raise ArgumentError, "usage: effect_worker.rb DATABASE" unless database_path

EffectRecoveryBoot.call(database_path)

# The handler announces the claim through the inherited pipe, then blocks
# forever inside the effect: the demo SIGKILLs this worker mid-handler,
# the exact state a crash leaves behind. A real handler does external work
# here; recovery cannot cancel it, so it must stay idempotent across
# retries.
SolidObjects.register_effect(:build_report) do |_arguments, _context|
  puts "effect.started"
  $stdout.flush
  sleep
end

effect_executor = SolidObjects::EffectExecutor.new
begin
  worked = effect_executor.run_once
  raise "no effect became claimable" unless worked
ensure
  effect_executor.stop
end

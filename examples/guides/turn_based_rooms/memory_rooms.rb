# rbs_inline: enabled

class MemoryRooms
  TURN_DURATION = 60.seconds

  def initialize
    @rooms = {}
    @timers = {}
    @lock = Mutex.new
  end

  def start(room_id:, players:)
    @lock.synchronize do
      @rooms[room_id] = { players:, turn_number: 0 }
      start_turn_timer(room_id)
    end
  end

  def room(room_id)
    @lock.synchronize { @rooms[room_id] }
  end

  def pending_timers
    @lock.synchronize { @timers.count { |_room_id, timer| timer.pending? } }
  end

  def close
    @lock.synchronize do
      @timers.each_value(&:cancel)
      @timers.clear
    end
  end

  private

  def start_turn_timer(room_id)
    @timers[room_id]&.cancel
    @timers[room_id] = Concurrent::ScheduledTask.execute(TURN_DURATION.to_i) { skip_turn(room_id) }
  end

  def skip_turn(room_id)
    @lock.synchronize do
      room = @rooms.fetch(room_id)
      @rooms[room_id] = room.merge(turn_number: room.fetch(:turn_number) + 1)
      start_turn_timer(room_id)
    end
  end
end

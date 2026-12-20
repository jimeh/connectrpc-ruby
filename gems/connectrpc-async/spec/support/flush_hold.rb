# frozen_string_literal: true

module FlushHold
  # Holds the next frame the block selects once it is flushed, while its
  # writer still holds the frame guard. The reader is not held: its next
  # buffer refill finds no pending output to flush.
  def hold_after_flush(connection, &select)
    gate = Data.define(:started, :release).new(Async::Queue.new, Async::Queue.new)
    armed = true
    engine_probe(connection).after_flush do |frame|
      next unless armed && select.call(frame)

      armed = false
      gate.started.enqueue(true)
      gate.release.dequeue
    end
    gate
  end
end

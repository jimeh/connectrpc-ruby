# frozen_string_literal: true

require "delegate"

class FrameGate < SimpleDelegator
  attr_accessor :armed
  attr_reader :started, :release, :writer

  # Holds a write inside the first frame that matches, after the frames before it
  # in the same write. With `whole`, the held write first reaches the socket in full, so the
  # peer can answer the frame while its writer is still inside the write.
  # `flags` holds only frames carrying every given flag bit. An exception
  # enqueued on `release` fails the held write with it, as a socket would.
  def initialize(socket, frame_type: nil, stream_id: nil, flags: nil, whole: false)
    super(socket)
    @whole = whole
    @flags = flags
    @started = Async::Queue.new
    @release = Async::Queue.new
    @armed = false
    @frame_type = frame_type
    @stream_id = stream_id
  end

  def write(buffer)
    bytes = buffer.to_s
    offset = matching_frame(bytes) if @armed
    return super unless offset

    @armed = false
    @writer = Async::Task.current
    held = offset + 5
    __getobj__.write(@whole ? bytes : bytes.byteslice(0, held))
    @started.enqueue(true)
    released = @release.dequeue
    raise released if released.is_a?(Exception)

    __getobj__.write(bytes.byteslice(held..)) unless @whole
    @written = true
    bytes.bytesize
  end

  # Whether the held write reached the socket in full rather than being cut.
  def written? = !!@written

  private

  # Where the first frame that matches starts.
  def matching_frame(bytes)
    offset = 0
    while offset.zero? || offset + 9 <= bytes.bytesize
      return offset if matches?(bytes.byteslice(offset, 9))

      offset += 9 + bytes.byteslice(offset, 3).rjust(4, "\0").unpack1("N")
    end
  end

  def matches?(header)
    (!@frame_type || header.getbyte(3) == @frame_type) && (!@flags || header.getbyte(4)&.allbits?(@flags)) &&
      (!@stream_id || (header.byteslice(5, 4).unpack1("N") & 0x7fff_ffff) == @stream_id)
  end
end

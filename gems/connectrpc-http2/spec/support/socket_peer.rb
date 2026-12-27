# frozen_string_literal: true

require_relative "peer_frames"

# The client's end of a connection, over a real socket in the same reactor.
class SocketPeer
  include PeerFrames

  PREFACE = Protocol::HTTP2::CONNECTION_PREFACE

  attr_reader :io, :encoder, :decoder

  def initialize(io)
    @io = io
    @stream = IO::Stream(io)
    @framer = Protocol::HTTP2::Framer.new(@stream)
    @encoder = Protocol::HPACK::Context.new
    @decoder = Protocol::HPACK::Context.new
  end

  def bytes(string)
    @stream.write(string)
    @stream.flush
  end

  # Sends several frames in one write.
  def together
    sent = String.new.b
    define_singleton_method(:bytes) { |string| sent << string }
    yield
  ensure
    singleton_class.remove_method(:bytes)
    bytes(sent)
  end

  # Returns the server's frames up to its SETTINGS ACK.
  def handshake(settings = {})
    together do
      bytes(PREFACE)
      self.settings(settings)
    end
    frames = take(:settings_ack)
    settings_ack
    frames
  end

  # The next frame, or nil at the end.
  def take_one
    return if @stream.eof?

    describe(@framer.read_frame(16_777_215))
  end

  # The frames up to and including the first one called `name`.
  def take(name)
    frames = []
    loop do
      frame = take_one or raise "The connection ended before #{name}: #{frames.inspect}"
      frames << frame
      return frames if frame.first == name
    end
  end

  def take_last(name) = take(name).last

  # Everything up to the end. Sends no more once the server said that it is
  # done, as it waits a while for that.
  def rest
    frames = []
    while (frame = take_one)
      frames << frame
      leave if frame.first == :goaway && frame[1] < 0x7fff_ffff
    end
    frames
  end

  # Ends only our side. A TLS end without close_notify is an error, not an end.
  def leave
    unless @left
      # Sends close_notify and does not wait for the peer's.
      @io.send(:stop) if @io.is_a?(OpenSSL::SSL::SSLSocket)
      @io.to_io.shutdown(Socket::SHUT_WR)
    end
    @left = true
  end

  # Sends `content` within the windows of a new connection and stream. Expects
  # only WINDOW_UPDATE frames meanwhile.
  def upload(id, content, end_stream: true)
    windows = { 0 => 65_535, id => 65_535 }
    offset = 0
    while offset < content.bytesize
      size = [16_384, content.bytesize - offset, *windows.values].min
      if size.zero?
        _, stream, increment = take(:window_update).last
        windows[stream] += increment
        next
      end
      data(id, content.byteslice(offset, size))
      offset += size
      windows.transform_values! { |window| window - size }
    end
    data(id, "", end_stream: true) if end_stream
  end

  # The content of `id`, with its window kept open, until END_STREAM. Returns it
  # with the trailers, if there were any.
  def body(id)
    content = String.new.b
    loop do
      case frame = take_one
      in [:data, ^id, bytes, ended]
        content << bytes
        return [content, nil] if ended

        window_update(0, bytes.bytesize)
        window_update(id, bytes.bytesize)
      in [:headers, ^id, fields, true] then return [content, fields]
      in [:window_update, *] then next
      in nil then raise "The connection ended before the end of stream #{id}"
      else raise "Unexpected #{frame.inspect}"
      end
    end
  end

  def close = closed? || @stream.close
  def closed? = @io.closed?

  # Closes so that the server gets a TCP reset.
  def abort
    raw = @io.to_io
    raw.setsockopt(Socket::SOL_SOCKET, Socket::SO_LINGER, [1, 0].pack("ii"))
    raw.close
  end
end

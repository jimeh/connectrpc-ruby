# frozen_string_literal: true

require "stringio"

# Drives a Model::Connection as its peer. Frames go in as bytes through the
# real Framer, and frames come out as short arrays, with field blocks decoded
# by protocol-hpack's own Decompressor.
class ModelPeer
  H2 = ConnectRPC::HTTP2
  REQUEST = [%w[:method POST], %w[:scheme https], %w[:path /], %w[:authority example.test]].freeze
  CONNECT = [%w[:method CONNECT], %w[:authority example.test:443]].freeze
  OK = [%w[:status 200]].freeze

  # Records each sink call, then runs its handler. Only what `admit` and
  # `reject` return means something to the model, so the others return an
  # object that breaks whatever uses it.
  class Sink
    USELESS = Object.new.freeze

    attr_reader :events, :handlers

    def initialize
      @events = []
      @handlers = { admit: ->(_) { true } }
    end

    %i[admit reject interim headers data remote_ended stream_reset stream_closed ping ping_acknowledged goaway
       writable queued ended].each do |name|
      define_method(name) do |*arguments|
        @events << [name, *arguments.map { |value| value.is_a?(H2::Model::Stream) ? value.id : value }]
        result = @handlers[name]&.call(*arguments)
        %i[admit reject].include?(name) ? result : USELESS
      end
    end
  end

  attr_reader :model, :sink, :streams, :encoder, :decoder

  def initialize(role: :server, settings: H2::Settings::DEFAULT, limits: H2::Limits.new, handshake: true)
    @sink = Sink.new
    @streams = {}
    @sink.handlers[:admit] = lambda do |stream|
      @streams[stream.id] = stream
      true
    end
    @model = H2::Model::Connection.new(role: role, settings: settings, limits: limits, sink: @sink)
    @encoder = Protocol::HPACK::Context.new
    @decoder = Protocol::HPACK::Context.new
    handshake! if handshake
  end

  def handshake!
    drain
    settings
    drain
    settings_ack
    @sink.events.clear
  end

  def raw(type, flags, id, payload = "")
    bytes([payload.bytesize >> 16, payload.bytesize & 0xffff, type, flags, id].pack("CnCCN") + payload.b)
  end

  def bytes(string)
    frame = read(string)
    @model.receive(frame) if frame
  end

  # Keeps the header of the frame that `read_frame` fails on.
  class Framer < Protocol::HTTP2::Framer
    attr_reader :header

    def read_header = @header = super
  end

  def read(string)
    framer = Framer.new(StringIO.new(string))
    framer.read_frame(@model.receive_frame_size)
  rescue StandardError => e
    _, type, _, id = framer.header
    @model.receive_error(e, type: type, stream_id: id)
    nil
  end

  def block(fields) = Protocol::HPACK::Compressor.new(String.new.b, @encoder).encode(fields)

  def headers(id, fields = REQUEST, end_stream: false)
    raw(0x1, 0x4 | (end_stream ? 0x1 : 0), id, block(fields))
    @streams[id]
  end

  def data(id, content = "", end_stream: false, padding: nil)
    flags = (end_stream ? 0x1 : 0) | (padding ? 0x8 : 0)
    content = [padding].pack("C") + content + ("\0" * padding) if padding
    raw(0x0, flags, id, content)
  end

  def rst_stream(id, code = 0x8) = raw(0x3, 0, id, [code].pack("N"))
  def window_update(id, increment) = raw(0x8, 0, id, [increment].pack("N"))
  def settings(pairs = {}) = raw(0x4, 0, 0, pairs.to_a.flatten.pack("nN" * pairs.size))
  def settings_ack = raw(0x4, 0x1, 0)
  def ping(payload, ack: false) = raw(0x6, ack ? 1 : 0, 0, payload)
  def goaway(last_id, code = 0, debug = "") = raw(0x7, 0, 0, [last_id, code].pack("NN") + debug)

  # Publishes and completes every control frame that is due.
  def drain
    frames = []
    while (frame = @model.publish)
      frames << describe(frame)
      @model.complete(frame)
    end
    frames
  end

  def describe(frame)
    case frame
    when Protocol::HTTP2::SettingsFrame then frame.acknowledgement? ? [:settings_ack] : [:settings, frame.unpack.to_h]
    when Protocol::HTTP2::WindowUpdateFrame then [:window_update, frame.stream_id, frame.unpack]
    when Protocol::HTTP2::ResetStreamFrame then [:rst_stream, frame.stream_id, frame.unpack]
    when Protocol::HTTP2::GoawayFrame then [:goaway, *frame.unpack]
    when Protocol::HTTP2::PingFrame then [frame.acknowledgement? ? :ping_ack : :ping, frame.unpack]
    when Protocol::HTTP2::HeadersFrame then [:headers, frame.stream_id, decode(frame), frame.end_stream?]
    when Protocol::HTTP2::DataFrame then [:data, frame.stream_id, frame.payload, frame.end_stream?]
    end
  end

  def decode(frame) = Protocol::HPACK::Decompressor.new(frame.unpack, @decoder, table_size_limit: 4_096).decode([])

  # A client stream whose request head was written.
  def request(fields = REQUEST, end_stream: false)
    stream = @model.reserve
    frame = @model.commit_headers(stream, fields, end_stream: end_stream)
    describe(frame)
    @model.complete(frame)
    @streams[stream.id] = stream
  end

  # Hands a frame of the model to its peer: described, then completed.
  def write(frame)
    described = frame && describe(frame)
    @model.complete(frame) if frame
    described
  end

  def events(*names) = @sink.events.select { |event| names.include?(event.first) }

  # The events since the last call, without the wake-ups.
  def take_events
    taken = @sink.events.reject { |event| %i[writable queued].include?(event.first) }
    @sink.events.clear
    taken
  end
end

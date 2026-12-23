# frozen_string_literal: true

require "stringio"
require_relative "peer_frames"

# Drives a Model::Connection as its peer. Frames go in as bytes through the
# real Framer, and frames come out as short arrays, with field blocks decoded
# by protocol-hpack's own Decompressor.
class ModelPeer
  include PeerFrames

  H2 = ConnectRPC::HTTP2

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

    %i[admit reject interim headers data remote_ended stream_reset stream_closed stream_settled ping ping_acknowledged
       goaway writable queued ended].each do |name|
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

  # `headers` returns the stream it opened.
  def headers(id, ...)
    super
    @streams[id]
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

  # Publishes and completes every control frame that is due.
  def drain
    frames = []
    while (frame = @model.publish)
      frames << describe(frame)
      @model.complete(frame)
    end
    frames
  end

  # A client stream whose request head was written.
  def request(fields = REQUEST, end_stream: false)
    stream = @model.reserve
    frame = @model.commit_headers(stream, fields, end_stream: end_stream)
    describe(frame)
    @model.complete(frame)
    @streams[stream.id] = stream
  end

  # Hands a frame of the model, or the frames of one write, to its peer:
  # described, then completed.
  def write(frame)
    described = frame.is_a?(Array) ? frame.map { |one| describe(one) } : frame && describe(frame)
    @model.complete(frame) if frame
    described
  end

  def events(*names) = @sink.events.select { |event| names.include?(event.first) }

  # The events since the last call, without the wake-ups.
  def take_events
    taken = @sink.events.reject { |event| %i[writable queued stream_settled].include?(event.first) }
    @sink.events.clear
    taken
  end
end

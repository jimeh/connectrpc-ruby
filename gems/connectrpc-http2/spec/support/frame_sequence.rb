# frozen_string_literal: true

require "protocol/hpack"
require "protocol/http2/framer"

# Generates operations, applies them to ConnectRPC::HTTP2::Model and to
# ReferenceModel, and compares what each did after every step.
module FrameSequence
  MAX_STREAMS = 3
  # So low that short sequences use them up. The second is a constant of the
  # engine, which the spec replaces.
  BUDGETS = { stream_errors: 6, early_resets: 3 }.freeze
  SETTINGS = ConnectRPC::HTTP2::Settings::DEFAULT.with(max_concurrent_streams: MAX_STREAMS, max_header_list_size: 400)
  SHAPES = { server: %i[get get post post head connect malformed oversized trailers interim undecodable bad_padding],
             client: %i[interim final final final trailers malformed oversized undecodable bad_padding] }.freeze
  KINDS = { server: %i[idle live complete local peer skipped], client: %i[idle live complete local peer] }.freeze

  # Adapts Model::Connection to the operations. Its peer half encodes and
  # decodes HPACK with its own contexts, so any block the model fails to
  # decode, or encodes out of order, breaks the next one.
  class Driver # rubocop:disable Metrics/ClassLength
    FRAMES = ::Protocol::HTTP2
    # Each field fits the list limit, because a single larger one would be a
    # compression error instead.
    OVERSIZED = Array.new(3) { |index| ["x-large-#{index}", "a" * 150] }.freeze

    # An index of 0, a literal over the header list limit, and a block that
    # ends inside an integer.
    UNDECODABLE = ["\x80".b, "\x40\x7f\xf5\x03".b + ("a" * 628) + "\x00".b, "\xff".b].freeze

    CAUSES = { "Too many stream errors" => :stream_errors,
               "Too many streams reset before they were accepted" => :early_resets }.freeze

    attr_reader :events, :streams

    def initialize(role, covered)
      @role = role
      @covered = covered
      @events = []
      @streams = {}
      @reserved = []
      @encoder = ::Protocol::HPACK::Context.new
      @decoder = ::Protocol::HPACK::Context.new
      # Table sizes: those the model published and we have not acknowledged,
      # ours that the model has not acknowledged, and the updates we owe.
      @published_tables = []
      @sent_tables = []
      @table_updates = []
      limits = ConnectRPC::HTTP2::Limits.new(stream_errors: BUDGETS[:stream_errors])
      @model = ConnectRPC::HTTP2::Model::Connection.new(role: role, settings: SETTINGS, limits: limits, sink: self)
    end

    def phase = @model.state
    def code = @model.error&.code
    def cause = CAUSES[@model.error&.message]

    def facts
      @streams.values.map do |stream|
        outcome = stream.outcome
        [stream.id, stream.state, outcome.result, outcome.code, outcome.early?, outcome.headers_received?,
         stream.remote_ended?, outcome.unprocessed?, !stream.incoming.error.nil?]
      end
    end

    # Runs one operation on the model, with the reference's view of publishing.
    #
    # `[:within, at, others, headers]` decodes the block of `headers` in pieces, and
    # yields each of the others after `at` of them, or at the latest before the
    # frame is applied.
    def apply(operation, credit, &)
      return within(*operation.drop(1), credit, &) if operation.first == :within

      @events.clear
      name, *arguments = operation
      @reaction = (arguments.pop[:reaction] if arguments.last.is_a?(Hash) && arguments.last.key?(:reaction))
      return publish(credit) if name == :publish

      send(name, *arguments)
    rescue ConnectRPC::HTTP2::StateError, ConnectRPC::HTTP2::UnavailableError, ArgumentError
      # Nothing a peer sends may raise.
      raise if name.start_with?("receive")

      :raised
    end

    # -- Sink. Only `admit` and `reject` may have an effect by what they return.

    def admit(stream)
      @streams[stream.id] = stream
      @events << [:admit, stream.id]
      react(stream) if @admit
      @admit
    end

    def reject(_rejection) = @reply ? [[":status", "400"]] : nil
    def interim(stream, _fields) = @events << [:interim, stream.id]

    def headers(stream)
      @events << [:headers, stream.id]
      react(stream)
    end

    def data(stream, bytes)
      @events << [:data, stream.id, bytes.bytesize]
      react(stream)
    end

    def remote_ended(stream) = @events << [:remote_ended, stream.id]
    def stream_reset(stream, _code) = @events << [:stream_reset, stream.id]
    def stream_closed(stream) = @events << [:stream_closed, stream.id]
    def ping(_payload) = @events << [:ping]
    def ping_acknowledged(_payload) = @events << [:ping_acknowledged]
    def goaway(*) = @events << [:goaway]
    def ended(_error) = @events << [:ended]
    def stream_settled = :ignored
    def writable = :ignored
    def queued = :ignored

    private

    def within(at, others, headers, credit, &)
      @interruption = lambda do
        @interruption = nil
        kept = @reaction
        others.each(&)
        @reaction = kept
        @events.clear
      end
      @interrupt_at = at
      apply(headers, credit)
    end

    # What a caller may do from inside an event.
    def react(stream)
      reaction = @reaction
      @reaction = nil
      case reaction
      when :finish then finish_sending(stream)
      when :reset then @model.reset(stream, 0)
      when :release then @model.release(stream)
      end
    end

    def finish_sending(stream)
      if @role == :server && stream.outgoing.phase == :head
        respond(stream.id, 200, true)
      else
        send_data(stream.id, 0, true)
      end
    rescue ConnectRPC::HTTP2::StateError
      nil
    end

    def receive(type, id, payload = nil, flags: 0)
      frame = type.new(id, flags)
      yield frame if block_given?
      frame.payload = payload if payload
      frame.length = frame.payload.bytesize
      @model.receive(frame, *([decode_in_pieces(frame)] if @interruption))
      nil
    end

    def decode_in_pieces(frame)
      pieces = 0
      @model.arrive(frame)
      fields = @model.decode(frame) { interrupt_decode if (pieces += 1) == @interrupt_at }
      @interruption&.call
      fields
    end

    # Only a connection that is still there decodes.
    def interrupt_decode
      @interruption.call
      @covered[:within] += 1
      @covered[:ended_within] += 1 if @model.ended?
    end

    def receive_settings(values)
      pairs = values.fetch(:tables, []).map { |size| [1, size] }
      @sent_tables << values[:tables]
      values.fetch(:windows, []).each { |size| pairs << [4, size] }
      pairs << [3, values[:max_streams]] if values.key?(:max_streams)
      pairs << [5, values[:frame]] if values.key?(:frame)
      receive(FRAMES::SettingsFrame, 0) { |frame| frame.pack(pairs) }
    end

    # Our encoder follows the model's table size once we acknowledged it.
    def receive_settings_ack
      receive(FRAMES::SettingsFrame, 0, "", flags: FRAMES::ACKNOWLEDGEMENT)
      size = @published_tables.shift
      return if size.nil? || (@table_updates.empty? && size == @encoder.table_size)

      @table_updates = [[*@table_updates, size].min, size].uniq
    end

    def receive_ping(payload) = receive(FRAMES::PingFrame, 0, payload)
    def receive_ping_ack(payload) = receive(FRAMES::PingFrame, 0, payload, flags: FRAMES::ACKNOWLEDGEMENT)
    def receive_push_promise(id) = receive(FRAMES::PushPromiseFrame, id, "\0\0\0\2", flags: FRAMES::END_HEADERS)
    def receive_continuation(id) = receive(FRAMES::ContinuationFrame, id, "", flags: FRAMES::END_HEADERS)
    def receive_window_update(id, increment) = receive(FRAMES::WindowUpdateFrame, id, [increment].pack("N"))
    def receive_reset(id, code) = receive(FRAMES::ResetStreamFrame, id, [code].pack("N"))

    def receive_goaway(last, code, id) = receive(FRAMES::GoawayFrame, id, [last, code].pack("NN"))

    def receive_priority(id, size) = receive_plain(2, id, "\0" * size)
    def receive_unknown(id) = receive_plain(0x42, id, "unknown")

    def receive_plain(type, id, payload)
      @model.receive(FRAMES::Frame.new(id, 0, type, payload.bytesize, payload))
      nil
    end

    def receive_data(id, size, padding, end_stream)
      receive(FRAMES::DataFrame, id, flags: end_stream ? FRAMES::END_STREAM : 0) do |frame|
        frame.pack("d" * size, padding_size: padding)
      end
    end

    def receive_headers(id, shape, end_stream, details = {})
      @admit = details.fetch(:admit, true)
      @reply = details[:reply]
      flags = FRAMES::END_HEADERS | (end_stream ? FRAMES::END_STREAM : 0)
      case shape
      when :undecodable then receive(FRAMES::HeadersFrame, id, UNDECODABLE.fetch(details[:flaw] % 3), flags: flags)
      when :bad_padding then receive(FRAMES::HeadersFrame, id, "\xff".b, flags: flags | FRAMES::PADDED)
      else
        fields = @role == :server ? request(shape, details) : response(shape, details)
        receive(FRAMES::HeadersFrame, id, encode(fields), flags: flags)
      end
    end

    def encode(fields)
      compressor = ::Protocol::HPACK::Compressor.new(String.new.b, @encoder)
      @table_updates.each { |size| compressor.write_header(@encoder.change_table_size(size)) }
      @table_updates = []
      compressor.encode(fields)
    end

    # A field that varies keeps the dynamic table changing.
    def request(shape, details)
      base = [[":method", shape.to_s.upcase], [":scheme", "http"], [":path", "/#{details[:length]}"]]
      case shape
      when :connect then [[":method", "CONNECT"], [":authority", "example.com:443"]]
      when :malformed
        [[*base.first(2), %w[x-no-path 1]], [*base.first(2), [":path", "/a\tb"]],
         [*base, %w[te gzip]]].fetch(details[:flaw] % 3)
      when :oversized then [[":method", "GET"], *base.drop(1), *OVERSIZED]
      when :trailers then details[:flaw].zero? ? [] : [%w[x-checksum 1]]
      when :interim then [[":status", "103"]]
      else [*base, *length(details)]
      end
    end

    def response(shape, details)
      case shape
      when :interim then [[":status", "103"], ["link", "</a>"]]
      when :final then [[":status", details.fetch(:status).to_s], *length(details)]
      when :trailers then details[:flaw].zero? ? [] : [%w[x-checksum 1]]
      when :malformed
        [[%w[Upper 1]], [[":status", "200"], %w[te trailers]],
         [[":status", "200"], %w[connection close]]].fetch(details[:flaw] % 3)
      when :oversized then [[":status", "200"], *OVERSIZED]
      end
    end

    def length(details) = details[:length] ? [["content-length", details[:length].to_s]] : []

    def reserve
      @reserved << @model.reserve
      :ok
    end

    def open_locally(method, end_stream)
      stream = @reserved.shift
      return unless stream

      target = if method == :connect
                 [[":authority", "example.com:443"]]
               else
                 [[":scheme", "http"], [":path", "/"]]
               end
      frame = @model.commit_headers(stream, [[":method", method.to_s.upcase], *target], end_stream: end_stream)
      @streams[stream.id] = stream
      check_block(frame, ":method", method.to_s.upcase)
    rescue ConnectRPC::HTTP2::UnavailableError, ConnectRPC::HTTP2::StateError
      # What the engine does with a reservation it could not use.
      @model.reset(stream, 8)
      raise
    end

    def respond(id, status, end_stream)
      with(id) do |stream|
        frame = @model.commit_headers(stream, [[":status", status.to_s]], end_stream: end_stream)
        check_block(frame, ":status", status.to_s)
      end
    end

    def send_trailers(id, empty)
      with(id) do |stream|
        frame = @model.commit_trailers(stream, empty ? [] : [["x-sum", id.to_s]])
        next check_block(frame, "x-sum", id.to_s) unless empty

        # Either frame may end the stream without trailers.
        decode(frame) if frame.is_a?(FRAMES::HeadersFrame)
        @model.complete(frame)
        frame.end_stream? ? :ok : "did not end the stream"
      end
    end

    def check_block(frame, name, value)
      fields = decode(frame)
      @model.complete(frame)
      fields.first == [name, value] ? :ok : "encoded #{fields.inspect}"
    end

    # Section 4.3.1: a smaller table applies from the first block after its ACK.
    def decode(frame)
      fields = ::Protocol::HPACK::Decompressor.new(frame.unpack, @decoder).decode
      raise "the table is larger than allowed" if @table_limit && @decoder.table_size > @table_limit

      fields
    end

    # As a host, which only gets streams that are still open, each once.
    def accept(id) = quietly(id) { |stream| @model.accept(stream) unless stream.closed? || stream.accepted? }
    def consume(id, bytes) = quietly(id) { |stream| @model.consume(stream, bytes) }
    def discard(id) = quietly(id) { |stream| @model.discard(stream) }
    def release(id) = quietly(id) { |stream| @model.release(stream) }

    def quietly(id, &)
      with(id, &)
      nil
    end

    def change_settings(values)
      @model.change_settings(SETTINGS.with(initial_window_size: values[:window], header_table_size: values[:table]))
      nil
    end

    def send_data(id, size, end_stream)
      with(id) do |stream|
        frame = @model.commit_data(stream, "d" * size, end_stream: end_stream)
        next :blocked unless frame

        @model.complete(frame)
        [frame.unpack.to_s.bytesize, frame.end_stream?]
      end
    end

    # The first write of a head, content and an end that are given together.
    def deliver(id, status, size, ending)
      with(id) do |stream|
        head = [[":status", status.to_s]] if status
        trailers = [["x-sum", id.to_s]] if ending == :trailers
        delivery = @model.deliver(stream, "d" * size, head: head, trailers: trailers, end_stream: ending == :end)
        frames = @model.commit_delivery(stream, delivery)
        next :blocked unless frames

        written = frames.map { |frame| frame.is_a?(FRAMES::HeadersFrame) ? decode(frame) : frame.unpack.to_s.bytesize }
        @model.complete(frames)
        [written, frames.map(&:end_stream?)]
      end
    end

    def reset(id, code) = with(id) { |stream| @model.reset(stream, code) }
    def send_goaway(code) = %i[failing closed].include?(phase) ? nil : @model.goaway(code, "")

    def abort(code)
      @model.abort(code, "") unless %i[failing closed].include?(phase)
      nil
    end

    def with(id)
      stream = @streams[id]
      yield stream if stream
    end

    # Published WINDOW_UPDATEs go to `credit`; the next other frame is returned.
    def publish(credit)
      while (frame = @model.publish)
        @model.complete(frame)
        return describe(frame) unless frame.is_a?(FRAMES::WindowUpdateFrame)

        problem = credit.call(frame.stream_id, frame.unpack)
        return problem if problem
      end
    end

    def describe(frame)
      case frame
      when FRAMES::SettingsFrame then describe_settings(frame)
      when FRAMES::PingFrame then [:ping_ack, frame.unpack]
      when FRAMES::ResetStreamFrame then [:reset, frame.stream_id, frame.unpack]
      when FRAMES::GoawayFrame then [:goaway, frame.unpack[1], frame.unpack[0]]
      when FRAMES::HeadersFrame
        decode(frame)
        [:reply, frame.stream_id]
      else "unexpected #{frame.inspect}"
      end
    end

    def describe_settings(frame)
      if frame.acknowledgement?
        @table_limit = @sent_tables.shift&.last || @table_limit
        return [:settings_ack]
      end

      @published_tables << (@table = frame.unpack.to_h[1] || @table || 4096)
      [:settings]
    end
  end

  # Chooses operations by what the reference model says would be interesting.
  class Generator # rubocop:disable Metrics/ClassLength
    FATAL = %i[receive_headers receive_data receive_reset receive_window_update receive_settings
               receive_settings_ack receive_priority receive_goaway].freeze
    SMALL_WINDOWS = [[:change_settings, { window: 400, table: 4096 }], *[[:publish]] * 3,
                     [:receive_settings_ack], [:receive_settings_ack]].freeze

    def initialize(role, random)
      @role = role
      @random = random
      @reference = FrameSequence.reference(role)
      # Repeats what uses up one of the budgets, which chance alone does too rarely.
      @abuse = one(*BUDGETS.keys) if role == :server && chance?(0.1)
      @fatal = { early_resets: :receive_reset, stream_errors: :receive_headers }[@abuse] || one(*FATAL)
      # Runs the connection window dry, because its credit stays unwritten.
      @flood = @fatal == :receive_data && chance?(0.5)
      # Keeps our stream windows so small that a change can leave one at zero.
      @small = !@flood && chance?(0.1)
    end

    def sequence(covered)
      start = [chance?(0.97) ? [:receive_settings, settings] : receive]
      start += SMALL_WINDOWS if @small
      start.each { |operation| record(operation, covered) }
      start + Array.new(@random.rand(10..80)) { chance?(0.05) ? within(covered) : record(survivable, covered) }
    end

    private

    def record(operation, covered)
      covered[[operation.first, @reference.kind(operation[1])]] += 1 if operation[1].is_a?(Integer) && operation[1] != 0
      @reference.apply(operation)
      covered[@reference.cause] += 1 if @reference.cause
      covered[:short_end] += 1 if @reference.streams.values.any?(&:short)
      operation
    end

    # Operations that end the connection are kept rarely, so that sequences get
    # deep enough to combine the other rules. Each sequence keeps those of one
    # kind more often, so that the unlikely ones are reached as well.
    def survivable
      loop do
        operation = pick
        return operation if @reference.phase == :failing || chance?(operation.first == @fatal ? 0.5 : 0.01)

        trial = Marshal.load(Marshal.dump(@reference))
        trial.apply(operation)
        return operation unless trial.phase == :failing
      end
    end

    # HEADERS, with what the application and the writers do while their block is
    # decoded. That must have the effect it has before the frame.
    def within(covered)
      others = Array.new(@random.rand(1..3)) { record(chance?(0.5) ? [:publish] : call, covered) }
      # Chance alone ends the connection here in too few sequences.
      others << record([:abort, 2], covered) if chance?(0.03)
      [:within, @random.rand(1..4), others, record(receive_headers, covered)]
    end

    def chance?(probability) = @random.rand < probability
    def one(*values) = values.sample(random: @random)

    def pick
      return [:publish] if chance?(@flood ? 0.02 : 0.3)
      return abuse if @abuse && chance?(0.5)

      @random.rand < 0.45 ? call : receive
    end

    def abuse
      return [:receive_headers, fresh_id, :malformed, chance?(0.5), { flaw: 0 }] if @abuse == :stream_errors

      open = @reference.live.reject(&:accepted)
      open.any? ? [:receive_reset, one(*open).id, 8] : [:receive_headers, fresh_id, :get, false, {}]
    end

    def call
      known = @reference.streams.keys
      id = chance?(0.8) ? one(*@reference.live.map(&:id)) : one(*known)
      return open unless id && chance?(@role == :client ? 0.7 : 1)
      return [chance?(0.9) ? :send_goaway : :abort, one(0, 2)] if chance?(0.06)
      return [:change_settings, { window: window, table: one(0, 99, 4096) }] if chance?(@small ? 0.15 : 0.06)
      return [:accept, id] if @role == :server && chance?(0.15)
      return take(id) if chance?(@small ? 0.5 : 0.25)

      case @random.rand(12)
      when 0..3 then [:respond, id, one(103, 200, 200, 204, 304, 404), chance?(0.2)]
      when 4..6 then fix_empty([:send_data, id, one(0, 1, 10, 20_000, 60_000), chance?(0.4)])
      when 7 then [:send_trailers, id, chance?(0.3)]
      when 8..9 then delivery(id)
      else [:reset, id, one(0, 8, 2, 7)]
      end.then { |operation| @role == :client && operation.first == :respond ? open : operation }
    end

    # As with `fix_empty`, it has something to send.
    def delivery(id)
      status = one(nil, 103, 200, 200, 200, 204, 304)
      size = one(0, 1, 10, 20_000, 60_000)
      [:deliver, id, status, size, status || size.positive? ? one(nil, :end, :trailers) : one(:end, :trailers)]
    end

    def window = @small ? one(0, 8, 400) : one(0, 8, 400, 65_535, 100_000)

    def take(id)
      unread = @reference.streams.fetch(id).unread
      case @random.rand(10)
      when 0 then [:discard, id]
      when 1 then [:release, id]
      else [:consume, id, one(unread, unread, unread / 8, unread + 1)]
      end
    end

    # Empty DATA without END_STREAM is an argument error, not a protocol rule.
    def fix_empty(operation) = operation[2].zero? ? [*operation.first(3), true] : operation

    def open
      return [:publish] if @role == :server

      @reference.reserved.any? ? [:open_locally, one(:get, :post, :head, :connect), chance?(0.5)] : [:reserve]
    end

    def receive
      credited = @reference.live.any? { |stream| stream.send_window > @reference.peer_window }
      return [:receive_settings, { windows: [(2**31) - 1, one(0, (2**31) - 1)] }] if credited && chance?(0.4)

      case @random.rand(100)
      when 0..34 then receive_headers
      when 35..64 then [:receive_data, id, *content, *reaction]
      when 65..74 then [:receive_reset, id, one(0, 8, 7)]
      when 75..82 then [:receive_window_update, chance?(0.3) ? 0 : id, one(1, 1000, 70_000, 70_000, 0, (2**31) - 1)]
      when 83..87 then [:receive_settings, settings]
      when 88..90 then [:receive_settings_ack]
      when 91..92 then [:receive_ping, "12345678"]
      when 93 then [:receive_ping_ack, "12345678"]
      when 94..95 then [:receive_priority, id, one(5, 5, 4)]
      when 96 then [:receive_unknown, id]
      when 97 then one([:receive_push_promise, id], [:receive_continuation, id])
      else [:receive_goaway, one(0, 1, 3, 5, (2**31) - 1), one(0, 2), chance?(0.95) ? 0 : 1]
      end
    end

    def settings
      values = {}
      values[:windows] = Array.new(one(1, 1, 2)) { one(0, 10, 30_000, 65_535, 1_000_000, (2**31) - 1) } if chance?(0.4)
      values[:max_streams] = one(0, 1, 2, 100) if chance?(0.3)
      values[:frame] = one(16_384, 20_000, 50_000, (2**24) - 1) if chance?(0.3)
      values[:tables] = Array.new(@random.rand(1..3)) { one(0, 100, 4096, 10_000) } if chance?(0.3)
      values
    end

    # What the application does from inside the event the frame causes.
    def reaction = chance?(0.15) ? [{ reaction: one(:finish, :finish, :reset, :release) }] : []

    def content
      size = if @flood then 16_384
             elsif @small then one(0, 5, 10, 50)
             else one(0, 1, 5, 10, 3000, 16_384)
             end
      [size, one(nil, nil, 0, 20), chance?(@small ? 0.1 : 0.3)]
    end

    def receive_headers
      details = { flaw: @random.rand(6) }
      details[:length] = one(0, 5, 10) if chance?(0.3)
      details[:status] = one(200, 200, 204, 304, 404)
      details[:admit] = false if chance?(0.05)
      details[:reply] = true if chance?(0.5)
      shape = one(*SHAPES.fetch(@role))
      ended = chance?(0.35) || (shape == :trailers && chance?(0.8))
      [:receive_headers, headers_id, shape, ended, details, *reaction]
    end

    # HEADERS on a skipped id end the connection, so few of them are kept. `id`
    # alone would leave none in about one run of 150.
    def headers_id
      return id if @role == :client
      return fresh_id if chance?(0.5)

      (skipped if chance?(0.1)) || id
    end

    def fresh_id = (@reference.highest.zero? ? -1 : @reference.highest) + (chance?(0.15) ? 4 : 2)

    # Mostly streams that exist; also skipped, never opened, even and zero ids.
    def id
      known = @reference.streams.keys
      case @random.rand(100)
      when 0..69 then one(*@reference.live.map(&:id)) || one(*known) || 1
      when 70..93 then one(*known) || 1
      when 94..96 then skipped || one(*known) || 1
      when 97..98 then one(2, 99)
      else 0
      end
    end

    def skipped = one(*(1.step(@reference.highest, 2).to_a - @reference.streams.keys))
  end

  def self.reference(role) = ReferenceModel.new(role, max_streams: MAX_STREAMS, **BUDGETS)

  def self.generate(role, random, covered) = Generator.new(role, random).sequence(covered)

  # Describes the first step after which the two models differ, or nil.
  # `covered` counts the decodes that something interrupted, or ended.
  def self.difference(role, sequence, covered = Hash.new(0))
    reference = self.reference(role)
    driver = Driver.new(role, covered)
    sequence.each_with_index do |operation, index|
      found = compare(reference, driver, operation) and return "Step #{index + 1}, #{found}"
    end
    # What is still owed shows once everything is written and acknowledged.
    while (operation = reference.unsettled)
      found = compare(reference, driver, operation) and return "Afterwards, #{found}"
    end
    "Afterwards, nothing is queued, but #{reference.stuck}" if reference.stuck
  rescue StandardError => e
    "#{e.class}: #{e.message}\n  #{e.backtrace.first(4).join("\n  ")}"
  end

  def self.compare(reference, driver, operation)
    reference.arrived(operation) if operation.first == :within
    inner = nil
    actual = driver.apply(operation, reference.method(:credit)) { |other| inner ||= compare(reference, driver, other) }
    return "within #{operation.inspect}, #{inner}" if inner

    operation = operation.last if operation.first == :within
    expected = reference.apply(operation)
    want = { returned: expected, phase: reference.phase, code: reference.code, cause: reference.cause,
             events: by_stream(reference.events), streams: facts(reference) }
    got = { returned: actual, phase: driver.phase, code: driver.code, cause: driver.cause,
            events: by_stream(driver.events), streams: driver.facts.sort }
    want[:returned] = got[:returned] = nil if operation.first.start_with?("receive")
    return if want == got

    keys = want.keys.reject { |key| want[key] == got[key] }
    lines = keys.map { |key| "  #{key}:\n    RFC #{want[key].inspect}\n    got #{got[key].inspect}" }
    ["#{operation.inspect}:", *lines].join("\n")
  end

  # The order of events matters within a stream. No rule orders two streams.
  def self.by_stream(events)
    events.group_by { |name, id| id.is_a?(Integer) ? id : name }.sort_by { |key, _| key.to_s }
  end

  def self.facts(reference) = reference.streams.values.select(&:handed).map(&:facts).sort

  # Drops every operation the difference does not need, one at a time.
  def self.shrink(role, sequence)
    loop do
      index = sequence.each_index.find { |at| difference(role, without(sequence, at)) }
      return sequence unless index

      sequence = without(sequence, index)
    end
  end

  def self.without(sequence, index) = sequence[0...index] + sequence[(index + 1)..]

  # Frame types and stream kinds the generator should have met, but did not.
  # Also, on a server, each budget used up, and content that ended short of its
  # content-length: about 1% of sequences have some. A client gets fewer than 0.5%, too few to
  # require, so messages_spec.rb covers its rule.
  def self.unreached(role, covered)
    kinds = %i[receive_headers receive_data receive_reset receive_window_update].product(KINDS.fetch(role))
    [*kinds, *([:short_end, *BUDGETS.keys, %i[deliver live], %i[accept live]] if role == :server),
     :within, :ended_within] - covered.keys
  end
end

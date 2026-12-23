# frozen_string_literal: true

# What RFC 9113 and the tables in docs/plans/http2-engine.md (D3) say one
# endpoint must do, for abstract operations rather than frames. Written from
# those texts, not from ConnectRPC::HTTP2::Model, so that the two can disagree:
# settle a difference from the RFC, never by copying one into the other.
#
# Receive windows follow the WINDOW_UPDATEs the model published, because a peer
# may only use credit it was given. When to give it is policy: `credit` checks
# that it is safe, and `stuck` that none is missing once nothing is queued.
class ReferenceModel # rubocop:disable Metrics/ClassLength
  NO_ERROR = 0
  PROTOCOL = 1
  FLOW = 3
  STREAM_CLOSED = 5
  FRAME_SIZE = 6
  REFUSED = 7
  COMPRESSION = 9
  CALM = 11
  MAX_WINDOW = (2**31) - 1
  # The most DATA in one frame, whatever more the peer allows. Policy, see D4.
  # The sequences do not reach it, so flow_control_spec.rb covers it.
  DATA = 262_144

  Stream = Struct.new(:id, :verb, :state, :sent, :received, :result, :code, :early, :peer_headers, :remote_ended,
                      :send_window, :receive_window, :expected, :got, :bodiless, :handed, :by,
                      :silent, :accepted, :reset_unwritten, :unread, :discarding, :released, :end_told, :short,
                      keyword_init: true) do
    def live? = %i[open half_closed_local half_closed_remote].include?(state)
    # Whether anyone can still ask for its outcome.
    def held? = live? || !released

    def unprocessed? = %i[refused unsent].include?(result) && !peer_headers

    def facts
      [id, state, result, code, !early.nil? && early, !peer_headers.nil?, !remote_ended.nil?, unprocessed?, !short.nil?]
    end
  end

  attr_reader :streams, :reserved, :events, :highest, :state, :code, :queue, :connection_receive, :connection_send,
              :peer_window, :next_id, :cause

  # `stream_errors` and `early_resets` are how many of each a server allows (D5).
  def initialize(role, max_streams:, stream_errors:, early_resets:, window: 65_535)
    @role = role
    @max_streams = max_streams
    @budgets = { stream_errors: stream_errors, early_resets: early_resets }
    @used = { stream_errors: 0, early_resets: 0 }
    @window = window
    @published_windows = []
    @state = :preface
    @streams = {}
    @reserved = []
    @queue = [[:settings, window]]
    @highest = @processed = 0
    @next_id = 1
    @connection_receive = @connection_send = @peer_window = 65_535
    # Section 6.5.2.
    @peer_frame = 16_384
    @events = []
    @answered = []
  end

  def server? = @role == :server
  def dead? = %i[failing closed].include?(@state)
  def peer_id?(id) = id.odd? && (server? || id < @next_id)
  def live = @streams.values.select(&:live?)

  # Section 5.1.2 as the peer counts: a stream is open until it sees the reset.
  # A server only has to hold its own count for requests it refused.
  def holding = live.size + @streams.values.count(&:reset_unwritten)

  # The peer may use any window it has been told about, and the old one until
  # it acknowledged a newer one.
  def window = [@window, *@published_windows].max

  def phase
    return @state if dead? || @state == :preface
    return :draining if @cutoff

    @goaway ? :goaway_received : :open
  end

  # Runs one operation and returns what the caller sees: a value or :raised.
  def apply(operation)
    @events = []
    @drained = operation == [:publish] && @queue.empty?
    name, *arguments = operation
    @reaction = (arguments.pop[:reaction] if arguments.last.is_a?(Hash) && arguments.last.key?(:reaction))
    return if name.start_with?("receive") && dead?

    note_headers(arguments.first) if name == :receive_headers
    return fail!(PROTOCOL) if name.start_with?("receive") && @state == :preface && name != :receive_settings

    result = send(name, *arguments)
    enforce_budgets if name.start_with?("receive") && server? && !dead?
    result
  end

  # -- Frames from the peer

  # The HEADERS of a `[:within, at, others, headers]` arrived, and apply later.
  # From here on they are evidence that the server began to respond.
  def arrived(operation) = dead? || note_headers(operation.last[1])

  def receive_settings(values)
    @state = :open if @state == :preface
    # Section 6.5.3: in the order they appear.
    values.fetch(:windows, []).each do |window|
      change = window - @peer_window
      @peer_window = window
      return fail!(FLOW) if live.any? { |stream| stream.send_window + change > MAX_WINDOW }

      live.each { |stream| stream.send_window += change }
    end
    @peer_streams = values[:max_streams] if values.key?(:max_streams)
    @peer_frame = values[:frame] if values.key?(:frame)
    @queue << [:settings_ack]
  end

  def receive_settings_ack
    return fail!(PROTOCOL) if @published_windows.empty?

    # Section 6.5.3: from here on the peer knows our stream limit.
    @limit_known = true
    change_window { @window = @published_windows.shift }
  end

  def receive_ping(payload)
    @queue << [:ping_ack, payload]
    @events << [:ping]
  end

  def receive_ping_ack(_payload) = @events << [:ping_acknowledged]
  def receive_unknown(_id) = nil
  def receive_push_promise(_id) = fail!(PROTOCOL)
  def receive_continuation(_id) = fail!(PROTOCOL)

  def receive_priority(id, size)
    return fail!(PROTOCOL) if id.zero?
    return if size == 5
    return fail!(FRAME_SIZE) if kind(id) == :idle

    stream = @streams[id]
    violation(stream, FRAME_SIZE) if stream&.live?
  end

  def receive_goaway(last, _code, id)
    return fail!(PROTOCOL) unless id.zero?

    @goaway = [last, @goaway].compact.min
    @events << [:goaway]
    return if server?

    live.select { |stream| stream.id > @goaway }.each do |stream|
      close(stream, :refused, by: :local)
    end
  end

  def receive_window_update(id, increment)
    if id.zero?
      return fail!(PROTOCOL) if increment.zero?
      return fail!(FLOW) if @connection_send + increment > MAX_WINDOW

      return @connection_send += increment
    end
    case kind(id)
    when :idle then return fail!(PROTOCOL)
    when :live then nil
    else return
    end

    stream = @streams.fetch(id)
    return violation(stream, PROTOCOL) if increment.zero?
    return violation(stream, FLOW) if stream.send_window + increment > MAX_WINDOW

    stream.send_window += increment
  end

  def receive_reset(id, code)
    return fail!(PROTOCOL) if id.zero?

    stream = @streams[id]
    case kind(id)
    when :idle then fail!(PROTOCOL)
    when :live
      stream.code = code unless stream.result
      @used[:early_resets] += 1 unless stream.accepted
      notify_reset(stream)
      # Section 8.7: only a server can refuse a request.
      close(stream, code == REFUSED && !server? ? :refused : :peer_reset, by: :peer)
    when :complete
      notify_reset(stream)
      stream.by = :peer
    when :local, :skipped
      drop_reset(id)
    end
  end

  def receive_data(id, size, padding, end_stream)
    total = size + (padding ? padding + 1 : 0)
    return fail!(PROTOCOL) if id.zero?
    return fail!(FLOW) if total > @connection_receive

    @connection_receive -= total
    stream = @streams[id]
    case kind(id)
    when :idle then return fail!(PROTOCOL)
    when :complete, :peer, :skipped then return server? && answer_once(id)
    when :local then return
    end

    return violation(stream, STREAM_CLOSED) if stream.remote_ended
    # Section 6.9.1: empty frames need no credit, also when SETTINGS made the
    # window negative.
    return violation(stream, FLOW) if total.positive? && total > stream.receive_window

    stream.receive_window -= total
    return violation(stream, PROTOCOL) if stream.received == :head || (stream.bodiless && size.positive?)

    stream.got += size
    return violation(stream, PROTOCOL) if over_length?(stream)

    stream.unread += size unless stream.discarding
    remote_end(stream, end_stream) do
      size.positive? && !stream.discarding && tell(stream, :data, size)
    end
  end

  # `shape`: :get, :post, :connect, :malformed, :oversized, :interim, :final,
  # :trailers, :undecodable, :bad_padding. `details`: length, status, admit,
  # reply, and others that change nothing here.
  def receive_headers(id, shape, end_stream, details = {})
    stream = @streams[id]
    return fail!(PROTOCOL) if id.zero? || shape == :bad_padding
    return fail!(COMPRESSION) if shape == :undecodable

    case kind(id)
    when :idle then server? && id.odd? ? open_remotely(id, shape, end_stream, details) : fail!(PROTOCOL)
    when :skipped then fail!(PROTOCOL)
    # Go's client drops these, so ours does too.
    when :complete, :peer then fail!(STREAM_CLOSED) if server?
    when :live then next_block(stream, shape, end_stream, details)
    end
  end

  # -- Calls from this side

  def reserve
    limit = @peer_streams && holding + @reserved.size >= @peer_streams
    return :raised if dead? || @goaway || @cutoff || limit

    @reserved << Stream.new(state: :idle, sent: :head, received: :head, got: 0, unread: 0, handed: true)
    :ok
  end

  def open_locally(method, end_stream)
    stream = @reserved.shift
    return unless stream

    if dead? || @goaway || @cutoff || (@peer_streams && holding >= @peer_streams)
      close(stream, :unsent, by: :local) unless stream.state == :closed
      return :raised
    end

    stream.id = @next_id
    @next_id += 2
    stream.verb = method
    stream.state = :open
    stream.sent = method == :connect ? :tunnel : :content
    stream.send_window = @peer_window
    stream.receive_window = window
    @streams[stream.id] = stream
    local_end(stream) if end_stream
    :ok
  end

  def respond(id, status, end_stream)
    stream = @streams[id]
    return unless stream&.handed
    return :raised unless stream.live? && stream.sent == :head && !(status < 200 && end_stream)

    unless status < 200
      stream.sent = stream.verb == :connect && status < 300 ? :tunnel : :content
      stream.silent = stream.sent != :tunnel && (stream.verb == :head || [204, 304].include?(status))
      local_end(stream) if end_stream
    end
    :ok
  end

  def send_data(id, size, end_stream)
    stream = @streams[id]
    return unless stream&.handed
    return :raised unless stream.live? && %i[content tunnel].include?(stream.sent)
    return :raised if size.positive? && stream.silent

    count = size.zero? ? 0 : [size, stream.send_window, @connection_send, @peer_frame, DATA].min
    return :blocked if size.positive? && !count.positive?

    if size.positive?
      stream.send_window -= count
      @connection_send -= count
    end
    local_end(stream) if end_stream && count == size
    [count, end_stream && count == size]
  end

  def send_trailers(id, _empty)
    stream = @streams[id]
    return unless stream&.handed
    return :raised unless stream.live? && stream.sent == :content

    local_end(stream)
    :ok
  end

  # Section 8.1: a final head, content and trailers, of which one write has what
  # flow control allows. Only DATA needs credit (section 5.2.1), so the head goes
  # out in any case, and the trailers once the content did. Only the last frame
  # may end the stream. A tunnel has no trailers (section 8.5).
  def deliver(id, status, size, ending)
    stream = @streams[id]
    return unless stream&.handed
    return :raised unless deliverable?(stream, status, size, ending)

    count = [size, stream.send_window, @connection_send, @peer_frame, DATA].min
    count = 0 if count.negative?
    return :blocked if !status && size.positive? && count.zero?

    ended = !ending.nil? && count == size
    written = status ? [[[":status", status.to_s]]] : []
    written << count if count.positive? || (ended && ending == :end && !status)
    written << [["x-sum", id.to_s]] if ended && ending == :trailers
    respond(id, status, false) if status
    stream.send_window -= count
    @connection_send -= count
    local_end(stream) if ended
    [written, written.each_index.map { |index| ended && index == written.size - 1 }]
  end

  def deliverable?(stream, status, size, ending)
    return false unless stream.live?
    return false if status ? stream.sent != :head || status < 200 : !%i[content tunnel].include?(stream.sent)

    tunnel = status ? stream.verb == :connect && status < 300 : stream.sent == :tunnel
    return ending != :trailers if tunnel

    silent = status ? stream.verb == :head || [204, 304].include?(status) : stream.silent
    !(silent && size.positive?)
  end

  # The application starts on a request, so it can no longer say that it did not
  # (section 8.7), and a reset no longer finds it unprocessed.
  def accept(id)
    stream = @streams[id]
    return unless stream&.handed && stream.live? && !stream.accepted

    stream.accepted = true
    @used[:early_resets] = [@used[:early_resets] - 1, 0].max
    nil
  end

  def reset(id, code)
    stream = @streams[id]
    return unless stream&.handed
    return :raised if code == REFUSED && stream.accepted
    return false unless stream.live?

    # Section 8.7: from a server this code says that it did not act on the request.
    server? && code == REFUSED ? refuse(stream, false) : reset_locally(stream, code)
    true
  end

  def consume(id, bytes)
    stream = @streams[id]
    return unless stream&.handed && !stream.discarding
    return :raised if bytes > stream.unread

    stream.unread -= bytes
    nil
  end

  def discard(id)
    stream = @streams[id]
    return unless stream&.handed

    stream.discarding = true
    stream.unread = 0
    nil
  end

  # D9: nothing but the end of the stream is reported after `close`.
  def release(id)
    discard(id)
    @streams[id].released = true if @streams[id]&.handed
    nil
  end

  def change_settings(values)
    @queue << [:settings, values[:window]] unless dead?
    nil
  end

  def send_goaway(code)
    return if dead?

    @cutoff = [@cutoff, @highest].compact.min
    @queue << [:goaway, code]
    @cutoff
  end

  def abort(code)
    fail!(code) unless dead?
  end

  # The next control frame other than WINDOW_UPDATE. A reset of a stream the
  # peer reset meanwhile was already dropped.
  def publish
    while (entry = @queue.shift)&.first == :obsolete
      @streams[entry[1]]&.reset_unwritten = false
    end
    return unless entry

    case entry.first
    when :settings
      change_window { @published_windows << entry[1] }
      entry = [:settings]
    when :goaway then entry = [:goaway, entry[1], @final || @cutoff]
    when :reset
      @streams[entry[1]]&.reset_unwritten = false
    end
    entry
  end

  # A WINDOW_UPDATE the model published. Returns what is wrong with it, if
  # anything: credit beyond what was used, or on a stream that cannot receive.
  def credit(id, increment)
    if id.zero?
      @connection_receive += increment
      return "connection credit above its window" if @connection_receive > 65_535
    else
      stream = @streams[id]
      return "stream credit after its end" unless stream&.live? && !stream.remote_ended

      stream.receive_window += increment
      # Section 6.9: content that nobody read yet still occupies the window.
      return "stream credit above its window" if stream.receive_window + stream.unread > window
    end
    nil
  end

  # What a quiet peer still waits for: our frames, then its own ACK of them.
  # WINDOW_UPDATEs are not in `queue`, so it ends with one `publish` that finds
  # nothing else.
  def unsettled
    return [:publish] if @queue.any? || !@drained
    return if dead? || @state == :preface

    [:receive_settings_ack] if @published_windows.any?
  end

  # With nothing left to write, a peer that may send must have credit, unless
  # content waits to be read. Nothing else would give it any.
  def stuck
    return if dead?
    return "no connection credit" unless @connection_receive.positive?

    waiting = live.reject(&:remote_ended).select { |stream| stream.unread.zero? && !stream.receive_window.positive? }
    "no credit on #{waiting.map(&:id)}" if window.positive? && waiting.any?
  end

  def kind(id)
    stream = @streams[id]
    return stream.live? ? :live : stream.by if stream
    return id.even? || id >= @next_id ? :idle : :skipped unless server?

    id.even? || id > @highest ? :idle : :skipped
  end

  private

  # After the frame had its effect.
  def enforce_budgets
    @cause = @budgets.keys.find { |name| @used[name] > @budgets[name] }
    fail!(CALM) if @cause
  end

  # Section 5.4.2: the peer broke a rule on one stream.
  def violation(stream, code)
    @used[:stream_errors] += 1
    reset_locally(stream, code)
  end

  # Section 8.7: whatever is in the frame, and whenever it comes, the peer
  # answered.
  def note_headers(id)
    stream = @streams[id]
    stream.peer_headers = true if stream&.held? && !server?
  end

  # Section 6.9.2, for our own window.
  def change_window
    before = window
    yield
    live.each { |stream| stream.receive_window += window - before }
    nil
  end

  # An event of the stream's caller, which may call back at once.
  def tell(stream, name, *details)
    return if !stream.handed || stream.released

    @events << [name, stream.id, *details]
    return unless %i[admit headers data].include?(name)

    reaction = @reaction
    @reaction = nil
    case reaction
    when :finish then finish_sending(stream)
    when :reset then reset(stream.id, NO_ERROR)
    when :release then release(stream.id)
    end
  end

  def finish_sending(stream)
    stream.sent == :head ? respond(stream.id, 200, true) : send_data(stream.id, 0, true)
  end

  # DATA after the peer ended the stream, or never opened it: one
  # STREAM_CLOSED for each id, as net/http sends. Go's clients drop it instead.
  def answer_once(id)
    return if @answered.include?(id)

    @answered << id
    # Some clients send DATA after their own reset in normal use.
    @used[:stream_errors] += 1 unless @streams[id]&.by == :peer
    @queue << [:reset, id, STREAM_CLOSED]
  end

  def open_remotely(id, shape, end_stream, details)
    @highest = id
    stream = Stream.new(id: id, verb: shape, state: :open, sent: :head, received: :content, got: 0,
                        unread: 0, send_window: @peer_window, receive_window: window, expected: details[:length])
    counted = holding
    others = live.size
    @streams[id] = stream
    if (@cutoff && id > @cutoff) || counted >= @max_streams
      # Section 5.1.2: the peer opened too many only if it knew the limit, and to
      # itself a stream that it reset before our refusal went out is closed.
      @used[:stream_errors] += 1 if !@cutoff && @limit_known && others >= @max_streams
      return refuse(stream, end_stream)
    end

    # A list over the limit is turned away before anything looks at its fields.
    @processed = id unless shape == :oversized
    bad = %i[malformed oversized trailers interim final].include?(shape) ||
          (shape != :connect && end_stream && details[:length].to_i.positive?)
    return reject(stream, shape, end_stream, details) if bad

    stream.received = :tunnel if shape == :connect
    stream.handed = true
    if details[:admit] == false
      @events << [:admit, id]
      return refuse(stream, end_stream)
    end
    remote_end(stream, end_stream) { tell(stream, :admit) }
  end

  def refuse(stream, end_stream)
    stream.remote_ended = true if end_stream
    reset_locally(stream, REFUSED, :refused)
    stream.reset_unwritten = true
  end

  # Section 8.1.1: a response may precede closing or resetting the stream.
  def reject(stream, shape, end_stream, details)
    stream.remote_ended = true if end_stream
    code = shape == :oversized ? CALM : PROTOCOL
    # Section 10.5.1 lets a server turn away a large list, so sending one is no error.
    @used[:stream_errors] += 1 unless shape == :oversized
    if details[:reply]
      @queue << [:reply, stream.id]
      code = NO_ERROR if shape == :oversized
      return close(stream, :complete, by: :complete) if end_stream
    end
    reset_locally(stream, code)
  end

  def next_block(stream, shape, end_stream, details)
    return violation(stream, STREAM_CLOSED) if stream.remote_ended
    return reset_locally(stream, CALM) if shape == :oversized
    return response_head(stream, shape, end_stream, details) if stream.received == :head

    valid = shape == :trailers && end_stream && stream.received == :content
    valid ? remote_end(stream, true) : violation(stream, PROTOCOL)
  end

  def response_head(stream, shape, end_stream, details)
    return violation(stream, PROTOCOL) unless shape == :final || (shape == :interim && !end_stream)
    return tell(stream, :interim) if shape == :interim

    status = details.fetch(:status)
    stream.received = stream.verb == :connect && status < 300 ? :tunnel : :content
    # RFC 9110 section 9.3.6: any 2xx response to CONNECT, 204 included.
    stream.bodiless = stream.received != :tunnel && (stream.verb == :head || [204, 304].include?(status))
    stream.expected = details[:length]
    # A head that ends the message before its content-length stays malformed.
    return violation(stream, PROTOCOL) if end_stream && short?(stream)

    remote_end(stream, end_stream) { tell(stream, :headers) }
  end

  # Section 8.1.1 calls content that does not match its content-length
  # malformed. The excess is, as soon as it arrives. Content that ends short
  # is Go's concession: no reset, and reading it fails after its last byte.
  def over_length?(stream) = length_checked?(stream) && stream.got > stream.expected
  def short?(stream) = length_checked?(stream) && stream.got < stream.expected

  def length_checked?(stream)
    !stream.expected.nil? && !stream.bodiless && stream.received != :tunnel
  end

  # Both directions are tunnels after a 2xx response to CONNECT.
  def tunnel?(stream) = server? ? stream.sent == :tunnel : stream.received == :tunnel

  # Applies a frame's END_STREAM if it has one, then reports the frame in the
  # block, then the end: a caller that is told of content sees the state after
  # the whole frame.
  def remote_end(stream, ended)
    return yield unless ended

    tunnel = tunnel?(stream)
    stream.remote_ended = true
    stream.short = true if short?(stream)
    decide(stream, stream.state == :open) if !server? && !tunnel
    closes = stream.state == :half_closed_local
    stream.state = closes ? :closed : :half_closed_remote
    stream.by = :complete if closes
    stream.result ||= :complete if closes
    yield if block_given?
    # A caller that reset the stream meanwhile wants no more of it.
    tell_end(stream) if closes || stream.live?
    @events << [:stream_closed, stream.id] if closes && stream.handed
  end

  def tell_end(stream)
    tell(stream, :remote_ended) unless stream.end_told
    stream.end_told = true
  end

  def local_end(stream)
    tunnel = stream.sent == :tunnel
    stream.sent = :done
    decide(stream, stream.state == :open) if server? && !tunnel
    return stream.state = :half_closed_local unless stream.state == :half_closed_remote

    tell_end(stream)
    close(stream, :complete, by: :complete)
  end

  def decide(stream, early)
    return if stream.result

    stream.result = :complete
    stream.early = early
  end

  def reset_locally(stream, code, result = :local_reset)
    stream.code = code unless stream.result
    @queue << [:reset, stream.id, code]
    stream.reset_unwritten = true unless server?
    close(stream, result, by: :local)
  end

  def close(stream, result, by:)
    stream.result ||= result
    stream.state = :closed
    stream.by = by
    @events << [:stream_closed, stream.id] if stream.handed
  end

  def notify_reset(stream)
    drop_reset(stream.id)
    tell(stream, :stream_reset)
  end

  # Section 6.4: no RST_STREAM in answer to one, so a queued one is obsolete,
  # and so is a reply on a stream that is closed. It keeps its place, and the
  # stream its slot, until it would be sent.
  def drop_reset(id)
    @queue.map! { |entry| %i[reset reply].include?(entry.first) && entry[1] == id ? [:obsolete, id] : entry }
  end

  def fail!(code)
    @code = code
    @state = :failing
    @final = @cutoff || @processed
    live.each { |stream| close(stream, :connection_lost, by: :local) }
    @reserved.each { |stream| close(stream, :unsent, by: :local) }
    @events << [:ended]
    @queue << [:goaway, code]
    nil
  end
end

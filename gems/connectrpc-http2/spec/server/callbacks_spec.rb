# frozen_string_literal: true

RSpec.describe ConnectRPC::HTTP2::ServerConnection, "callbacks" do
  http2 = ConnectRPC::HTTP2
  codes = http2::ErrorCode

  # Runs a connection through every event, and returns it with the names of the
  # callbacks that ran and the frames it sent. `raising` names the callback that
  # raises `error`, the first time it runs. A stream has two of each callback.
  def every_event(raising: nil, error: RuntimeError.new("from a callback"))
    log = []
    call = lambda do |name, result = nil|
      raise error if log.push(name).count(name) == 1 && name == raising

      result
    end
    options = { observer: logging_observer(call), admit: logging_admit(call),
                reject: ->(_) { call.call(:reject, [%w[:status 431], %w[x-reply rejected]]) } }
    reactor do
      pair = connect(peer_settings: { 4 => 0 }, **options) do |stream|
        stream.write_headers([*PeerFrames::OK, ["x-id", stream.id.to_s]])
        stream.read
        begin
          stream.write("x", timeout: 0)
        rescue ConnectRPC::HTTP2::TimeoutError
          stream.close_write
        end
      end
      pair.connection.ping("12345678")
      send_every_event(pair.peer)
      frames = pair.peer.rest
      pair.running.wait
      [pair.connection, log, frames]
    end
  end

  def logging_observer(call)
    RuntimeHelpers::Events.new.tap do |events|
      ConnectRPC::HTTP2::Observer.public_instance_methods(false).each do |name|
        events.handlers[name] = ->(*) { call.call(name) }
      end
    end
  end

  def logging_admit(call)
    lambda do |stream|
      %i[on_end on_reset on_close].product(["", "_again"]) do |event, suffix|
        stream.public_send(event) { call.call(:"#{event}#{suffix}") }
      end
      call.call(:admit, true)
    end
  end

  def send_every_event(peer)
    peer.ping("87654321")
    peer.ping("12345678", ack: true)
    peer.headers(1)
    peer.data(1, "", end_stream: true)
    peer.headers(3, [%w[:method GET]])
    peer.headers(5)
    peer.rst_stream(5)
    peer.goaway(0)
  rescue SystemCallError
    nil # The connection ended before the peer sent everything.
  end

  names = http2::Observer.public_instance_methods(false) + %i[admit reject on_end on_reset on_close]

  it "reports every event, with `ended` last and once" do
    connection, log, frames = every_event
    expect(log).to include(*names, :on_end_again, :on_reset_again, :on_close_again)
    expect([log.last, log.count(:ended)]).to eq([:ended, 1])
    expect(connection.error).to be_nil
    expect(frames.last).to eq([:goaway, 5, codes::NO_ERROR, ""])
  end

  (names - [:ended]).each do |name|
    it "fails the connection once, and runs the others, when #{name} raises" do
      raised = RuntimeError.new("from #{name}")
      connection, log, frames = every_event(raising: name, error: raised)
      expect(connection.error).to have_attributes(code: codes::INTERNAL_ERROR, remote?: false, cause: raised)
      goaways = frames.select { |frame| frame.first == :goaway }
      expect(goaways.map { |frame| frame[2] }).to eq([codes::INTERNAL_ERROR])
      expect(frames.last).to eq(goaways.first)
      expect([log.last, log.count(:ended)]).to eq([:ended, 1])
      expect(log).to include(:"#{name}_again") if name.start_with?("on_")
    end
  end

  it "reports what the end itself caused before `ended`" do
    reactor do
      events = RuntimeHelpers::Events.new
      pair = connect(observer: events)
      open_stream(pair)
      pair.connection.abort(codes::NO_ERROR)
      expect(events.seen.last(2)).to eq([[:capacity_changed, 0], [:ended, pair.connection.error]])
    end
  end

  it "warns of an exception after the end, which changes nothing" do
    connection = frames = nil
    expect { connection, _, frames = every_event(raising: :ended) }
      .to output(/a callback raised after the connection ended: from a callback \(RuntimeError\)/).to_stderr
    expect([connection.error, frames.last]).to eq([nil, [:goaway, 5, codes::NO_ERROR, ""]])
  end

  it "passes on an exception that is not a StandardError once the others ran" do
    stop = Class.new(Exception) # rubocop:disable Lint/InheritException -- the point of the example
    reactor do
      pair = connect
      stream = open_stream(pair)
      seen = []
      stream.on_close { raise stop }
      stream.on_close { seen << :second }
      expect { stream.reset }.to raise_error(stop)
      expect([seen, pair.connection.open?]).to eq([[:second], true])
    end
  end

  it "lets a callback leave with `throw` only once the others ran, with `ended`" do
    reactor do
      events = RuntimeHelpers::Events.new
      pair = connect(observer: events)
      stream = open_stream(pair)
      seen = []
      3.times { |index| stream.on_close { throw :halt, seen.push(index).last } }
      expect(catch(:halt) { pair.connection.abort(codes::NO_ERROR) }).to eq(2)
      expect([seen, events.seen.last]).to eq([[0, 1, 2], [:ended, pair.connection.error]])
    end
  end

  it "reports every RST_STREAM before it is applied, whatever became of its stream" do
    reactor do
      events = RuntimeHelpers::Events.new
      pair = connect(observer: events)
      stream = open_stream(pair)
      outcomes = []
      events.handlers[:reset_received] = ->(*) { outcomes << stream.outcome.result }
      2.times { pair.peer.rst_stream(1, codes::NO_ERROR) }
      # Never opened, which ends the connection.
      pair.peer.rst_stream(3, 0xffff_ffff)
      expect(pair.peer.take_last(:goaway)[2]).to eq(codes::PROTOCOL_ERROR)
      reports = events.named(:frame_received, :reset_received).last(6)
      expect(reports).to eq([[1, codes::NO_ERROR], [1, codes::NO_ERROR], [3, 0xffff_ffff]].flat_map do |id, code|
        [[:frame_received, 3, id, 4], [:reset_received, id, code]]
      end)
      expect(outcomes).to eq([nil, :peer_reset, :peer_reset])
    end
  end

  it "reports each wait for credit: none with some, and another if a sibling took it before the write's turn" do
    reactor do |task|
      events = RuntimeHelpers::Events.new
      pair = connect(observer: events, peer_settings: { 4 => 1 }, buffer: 16_384, limits: { frame_write_timeout: nil })
      open_windows(pair)
      stream = open_stream(pair)
      blocking = open_stream(pair, 3)
      waits = -> { events.named(:credit_waiting).count { |_, waiting| waiting.equal?(stream) } }
      stream.write("a")
      expect(waits.call).to eq(0)
      writers = %w[b c].map { |content| task.async(finished: false) { stream.write(content) } }
      expect(waits.call).to eq(2)
      pair.peer.window_update(3, 400_000)
      blocked = block_writer(pair, blocking)
      pair.peer.window_update(1, 1)
      eventually("both to wait for their turn") { pair.connection.writers.size == 3 }
      pair.peer.take_one while blocked.running?
      eventually("one to write") { writers.one?(&:finished?) }
      eventually("the other to wait again") { pair.connection.writers.empty? }
      expect(waits.call).to eq(3)
      pair.peer.window_update(1, 1)
      writers.each(&:wait)
      expect(waits.call).to eq(3)
    end
  end

  describe "stream_writing" do
    it "cancels only its own writer, also when others run callbacks before the frame is written" do
      reactor do |task|
        events = RuntimeHelpers::Events.new
        pair = connect(observer: events, buffer: 4_096, peer_settings: { 5 => 1_000_000 })
        stream = open_stream(pair)
        events.handlers[:stream_writing] = ->(*) { raise Async::Cancel }
        result = nil
        writer = task.async do
          stream.write_trailers([["x-large", "x" * 400_000]])
        rescue Async::Cancel
          result = :cancelled
        end
        await_blocked_write(pair)
        expect { pair.connection.ping("12345678") }.not_to raise_error
        expect(pair.peer.take_one.first).to eq(:headers)
        writer.wait
        expect([result, pair.connection.open?]).to eq([:cancelled, true])
      end
    end

    ends = { "resets" => :reset.to_proc, "closes" => :close.to_proc }
    ends.to_a.product(%w[its another]).each do |(verb, ending), whose|
      it "runs on_close after the frame when it #{verb} #{whose} stream" do
        reactor do
          events = RuntimeHelpers::Events.new
          pair = connect(observer: events)
          pair.peer.headers(1)
          stream = pair.connection.accept
          ended = whose == "its" ? stream : open_stream(pair, 3)
          log = []
          ended.on_close do
            arrived = pair.peer.io.recv_nonblock(1, Socket::MSG_PEEK, exception: false)
            log << (arrived == :wait_readable ? :before : :after)
          end
          events.handlers[:stream_writing] = lambda do |*|
            ending.call(ended)
            log << :frame
          end
          stream.write_headers(PeerFrames::OK)
          expect(log).to eq(%i[frame after])
          expect(Array.new(2) { pair.peer.take_one }).to eq([[:headers, 1, PeerFrames::OK, false],
                                                             [:rst_stream, ended.id, codes::CANCEL]])
        end
      end
    end
  end

  # A raise comes from the frame's own writer, or from the reader's task while
  # the frame is blocked in the socket.
  %i[stream_writing on_close ping_received].each do |name|
    it "hands over the whole frame that is being written when #{name} raises" do
      reactor do |task|
        events = RuntimeHelpers::Events.new
        pair = connect(observer: events, buffer: 16_384, peer_settings: { 5 => 1_000_000 })
        pair.peer.headers(1, end_stream: true)
        stream = pair.connection.accept
        raising = ->(*) { raise name.to_s }
        name == :on_close ? stream.on_close(&raising) : events.handlers[name] = raising
        fields = [*PeerFrames::OK, ["x-large", "x" * 400_000]]
        writer = task.async { stream.write_headers(fields, end_stream: true) }
        await_blocked_write(pair)
        pair.peer.ping("12345678")
        eventually("the callback's exception") { pair.connection.error } unless name == :stream_writing
        expect(writer).to be_running
        frames = pair.peer.take(:goaway).reject { |frame| frame.first == :ping_ack }
        expect(frames).to eq([[:headers, 1, fields, true], [:goaway, 1, codes::INTERNAL_ERROR, ""]])
        expect(pair.connection.error.cause.message).to eq(name.to_s)
      end
    end
  end

  describe "after a write" do
    def engine(pair) = pair.connection.instance_variable_get(:@engine)

    # Holds every frame until the promise resolves. Then it fails with `error`,
    # if there is one.
    def hold_writes(pair, error = nil)
      held = Async::Promise.new
      engine(pair).instance_variable_get(:@transport).define_singleton_method(:write) do |frame|
        held.wait
        raise error if error

        super(frame)
      end
      held
    end

    # What `on_close` finds: the task that runs it, whether the connection is
    # open, and whether `waiter` knows what became of the frame.
    def watch_close(pair, stream, waiter)
      seen = []
      stream.on_close { seen << [Async::Task.current, pair.connection.open?, waiter.finished?] }
      seen
    end

    # A write of each stream's whole response, in a task that catches :halt.
    def respond_to(task, streams)
      streams.map do |stream|
        task.async(finished: false) do
          catch(:halt) { stream.write_headers(PeerFrames::OK, end_stream: true) }
        rescue ConnectRPC::HTTP2::ConnectionError
          :lost
        end
      end
    end

    { "succeeded" => [nil, true, nil], "failed" => [Errno::EPIPE, false, :lost] }.each do |how, (error, written, other)|
      it "runs them in the writing task once it #{how}, before the next writer and a waiter go on" do
        reactor do |task|
          pair = connect
          [1, 3].each { |id| pair.peer.headers(id, end_stream: true) }
          streams = Array.new(2) { pair.connection.accept }
          waiter = task.async { streams.first.wait.end_written? }
          seen = watch_close(pair, streams.first, waiter)
          streams.first.on_close { throw :halt, :thrown }
          held = hold_writes(pair, error)
          writers = respond_to(task, streams)
          expect([pair.connection.writers, seen]).to eq([writers, []])
          held.resolve(true)
          expect(writers.map(&:wait)).to eq([:thrown, other])
          expect([seen, waiter.wait]).to eq([[[writers.first, written, false]], written])
        end
      end
    end

    it "cancels the writer once the frame is written, whatever they throw, and the next one goes on" do
      reactor do |task|
        pair = connect
        [1, 3].each { |id| pair.peer.headers(id, end_stream: true) }
        streams = Array.new(2) { pair.connection.accept }
        streams.first.on_close { throw :halt, :thrown }
        held = hold_writes(pair)
        writers = respond_to(task, streams)
        writers.first.cancel
        held.resolve(true)
        expect(writers.map(&:wait)).to eq([nil, nil])
        expect(writers.map(&:status)).to eq(%i[cancelled completed])
        expect(streams.map { |stream| stream.wait.end_written? }).to eq([true, true])
      end
    end

    it "does so for a control frame, whatever they raise" do
      reactor do |task|
        pair = connect
        stream = open_stream(pair)
        held = hold_writes(pair, Errno::EPIPE)
        control = engine(pair).instance_variable_get(:@control)
        pair.connection.ping("12345678")
        waiter = task.async { pair.connection.flush }
        seen = watch_close(pair, stream, waiter)
        stream.on_close { raise "from a callback" }
        expect(seen).to eq([])
        expect do
          held.resolve(true)
          waiter.wait
        end.to output(/a callback raised after the connection ended: from a callback/).to_stderr
        expect([seen, waiter.wait]).to eq([[[control, false, false]], false])
      end
    end

    it "does so for a cancelled write that others wait behind" do
      reactor do |task|
        pair = connect(peer_settings: { 4 => 1_000_000 }, buffer: 16_384)
        open_windows(pair)
        stream = open_stream(pair)
        other = open_stream(pair, 3)
        writer = block_writer(pair, stream)
        others = Array.new(2) do
          task.async do
            other.write("x")
          rescue http2::ConnectionError
            :lost
          end
        end
        waiter = task.async { stream.wait.result }
        seen = watch_close(pair, stream, waiter)
        2.times { writer.cancel }
        writer.wait
        expect([seen, waiter.wait]).to eq([[[writer, false, false]], :connection_lost])
        expect(others.map(&:wait)).to eq(%i[lost lost])
      end
    end
  end

  it "refuses the stream when admit returns false or raises" do
    [->(_) { false }, ->(_) { raise "no" }].each_with_index do |admit, index|
      reactor do
        events = RuntimeHelpers::Events.new
        pair = connect(admit: admit, observer: events)
        pair.peer.headers(1)
        expect(pair.peer.take_one).to eq([:rst_stream, 1, codes::REFUSED_STREAM])
        expect([events.named(:stream_opened), pair.connection.open?]).to eq([[], index.zero?])
      end
    end
  end

  it "leaves the reset of a stream by admit as it is" do
    reactor do
      pair = connect(admit: ->(stream) { stream.reset(codes::ENHANCE_YOUR_CALM) })
      pair.peer.headers(1)
      pair.peer.ping("12345678")
      expect(pair.peer.take(:ping_ack)).to eq([[:rst_stream, 1, codes::ENHANCE_YOUR_CALM], [:ping_ack, "12345678"]])
    end
  end

  it "counts an invalid reply from reject as a raise" do
    reactor do
      pair = connect(reject: ->(_) { [%w[:status 103]] })
      pair.peer.headers(1, [%w[:method GET]])
      expect(pair.peer.take(:goaway)).to eq([[:rst_stream, 1, codes::PROTOCOL_ERROR],
                                             [:goaway, 1, codes::INTERNAL_ERROR, ""]])
      expect(pair.connection.error.cause).to be_a(ArgumentError)
    end
  end

  it "gives reject the reason and the fields" do
    requests = {
      malformed: [%w[:method GET]],
      extended_connect: [*PeerFrames::CONNECT, %w[:scheme https], %w[:path /], %w[:protocol websocket]],
      header_list_size: [*PeerFrames::REQUEST, *Array.new(10) { |index| ["x-#{index}", "x" * 100] }]
    }
    requests.each do |reason, fields|
      reactor do
        seen = []
        pair = connect(reject: ->(rejection) { seen.push(rejection) && nil }, settings: { max_header_list_size: 1_000 })
        pair.peer.headers(1, fields)
        pair.peer.take(:rst_stream)
        expect(seen.map(&:reason)).to eq([reason])
        expect(seen.first.headers.first).to eq(fields.first)
      end
    end
  end

  it "gives reject the first content-type of the whole block, also past the header list limit" do
    pads = Array.new(10) { |index| ["x-#{index}", "x" * 100] }
    late = [%w[content-type text/plain], %w[content-type text/html]]
    { [*PeerFrames::REQUEST, *late, *pads] => ["text/plain", true],
      [*PeerFrames::REQUEST, *pads, *late] => ["text/plain", false],
      [*PeerFrames::REQUEST, *pads] => [nil, false] }.each do |fields, (type, kept)|
      reactor do
        seen = []
        pair = connect(reject: ->(rejection) { seen.push(rejection) && nil }, settings: { max_header_list_size: 1_000 })
        pair.peer.headers(1, fields)
        pair.peer.take(:rst_stream)
        expect(seen.map(&:content_type)).to eq([type])
        expect(seen.first.content_type).to be_frozen
        expect(seen.first.headers.assoc("content-type")).to eq(kept ? late.first : nil)
      end
    end
  end

  it "runs callbacks in the order of their events, also for a nested one" do
    reactor do
      pair = connect
      stream = open_stream(pair)
      log = []
      stream.on_close do |outcome|
        log << [:close, outcome.result]
        stream.on_close { log << :registered_inside }
        pair.connection.abort(codes::NO_ERROR)
        log << :after_abort
      end
      other = open_stream(pair, 3)
      other.on_close { log << :other }
      stream.on_close { log << :second }
      stream.reset
      expect(log).to eq([%i[close local_reset], :after_abort, :second, :registered_inside, :other])
    end
  end

  it "runs a callback at once when its event already happened" do
    reactor do
      pair = connect
      pair.peer.headers(1, end_stream: true)
      stream = pair.connection.accept
      log = []
      stream.on_end { log << :end }
      stream.on_close { |outcome| log << outcome.result }
      stream.on_reset { |code| log << code }
      expect(log).to eq([:end])
      stream.write_headers(PeerFrames::OK, end_stream: true)
      expect(log).to eq(%i[end complete])
      # After the stream ended normally.
      pair.peer.rst_stream(1, codes::CANCEL)
      eventually("the reset") { log.size == 3 }
      stream.on_reset { |code| log << code }
      stream.on_close { |outcome| log << outcome.end_written? }
      expect(log).to eq([:end, :complete, codes::CANCEL, codes::CANCEL, true])
      expect { stream.on_end }.to raise_error(ArgumentError)
    end
  end

  it "shares no string with the callers, the observer or the reply of reject" do
    reply = [[+":status", +"431"], [+"x-reply", +"before"]]
    events = RuntimeHelpers::Events.new
    reactor do
      pair = connect(observer: events, reject: ->(_) { reply })
      %i[ping_received ping_acknowledged goaway_received].each do |name|
        events.handlers[name] = ->(*arguments) { expect(arguments.grep(String)).to all(be_frozen) }
      end
      payload = +"12345678"
      debug = +"reason"
      pair.connection.ping(payload)
      pair.connection.goaway_notice(debug: debug)
      payload.replace("changed!")
      debug.replace("changed")
      expect(Array.new(2) { pair.peer.take_one }).to eq([[:ping, "12345678"], [:goaway, 0x7fff_ffff, 0, "reason"]])
      # Both frames are applied before the reply is written.
      events.handlers[:ping_received] = ->(_) { reply.last.last.replace("after") }
      pair.peer.together do
        pair.peer.headers(1, [%w[:method GET]], end_stream: true)
        pair.peer.ping("received")
        pair.peer.goaway(0, 0, "bye")
      end
      expect(pair.peer.take_one).to eq([:headers, 1, [%w[:status 431], %w[x-reply before]], true])
      expect(pair.peer.take_one).to eq([:ping_ack, "received"])
      expect(events.named(:ping_received, :goaway_received)).to eq([[:ping_received, "received"],
                                                                    [:goaway_received, 0, 0, "bye"]])
    end
  end
end

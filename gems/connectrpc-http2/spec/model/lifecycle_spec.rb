# frozen_string_literal: true

# Connection states, loss and failed writes, and the outcomes they leave.
RSpec.describe ConnectRPC::HTTP2::Model::Connection, "lifecycle" do
  codes = ConnectRPC::HTTP2::ErrorCode
  ok = ModelPeer::OK

  it "orders its states: open, goaway_received, draining, preface, failing, closed" do
    peer = client(handshake: false)
    states = [peer.model.state]
    peer.settings
    states << peer.model.state
    peer.goaway(0)
    states << peer.model.state
    peer.model.goaway
    states << peer.model.state
    peer.model.abort(codes::INTERNAL_ERROR)
    states << peer.model.state
    peer.model.lose(nil)
    expect([*states, peer.model.state]).to eq(%i[preface open goaway_received draining failing closed])

    peer = client(handshake: false)
    peer.model.goaway
    expect(peer.model.state).to eq(:preface)
  end

  it "refuses an unknown role" do
    expect { ModelPeer.new(role: :peer) }.to raise_error(ArgumentError)
  end

  it "ends once: later frames, errors and calls change nothing" do
    peer = client
    stream = peer.request
    peer.model.lose(nil)
    expect([peer.model.state, peer.model.error]).to eq([:closed, nil])
    expect([stream.outcome.result, stream.outcome.error.code]).to eq([:connection_lost, nil])
    expect(peer.take_events).to eq([[:stream_closed, 1], [:ended, nil]])

    peer.headers(1, ok)
    peer.model.receive_error(EOFError.new)
    peer.model.lose(IOError.new)
    peer.model.abort(codes::INTERNAL_ERROR)
    peer.model.goaway_notice
    peer.model.change_settings(local(max_concurrent_streams: 3))
    expect([peer.model.goaway, peer.model.reset(stream, codes::CANCEL), peer.drain]).to eq([0, false, []])
    expect([peer.model.state, peer.model.error, peer.take_events]).to eq([:closed, nil, []])
    expect { peer.model.reserve }.to raise_error(ConnectRPC::HTTP2::UnavailableError)
  end

  it "keeps no stream once it ended, while a stream that is held keeps what it got" do
    peer = server
    weak = ObjectSpace::WeakMap.new
    held = peer.headers(1)
    peer.data(1, "x", end_stream: true)
    100.times { |index| weak[peer.headers((2 * index) + 3)] = true }
    peer.model.lose(nil)
    peer.sink.events.clear
    peer.streams.clear
    3.times { GC.start }
    # The stack can still refer to a few.
    expect(weak.size).to be < 10
    expect([held.outcome.result, held.remote_ended?]).to eq([:connection_lost, true])
  end

  it "returns the last stream id from goaway also after it ended without one" do
    ends = [->(peer) { peer.model.lose(nil) }, ->(peer) { 2.times { peer.ping("12345678") } }]
    ends.each do |ending|
      peer = server(limits: ConnectRPC::HTTP2::Limits.new(control_frames: 1))
      [1, 5].each { |id| peer.headers(id) }
      ending.call(peer)
      expect([peer.model.ended?, peer.model.cutoff, peer.model.goaway]).to eq([true, nil, 5])
    end
  end

  it "keeps its error, and drops what is queued, when a failing connection is lost" do
    peer = server
    peer.model.abort(codes::INTERNAL_ERROR, "why")
    error = peer.model.error
    expect([error.code, error.remote?]).to eq([codes::INTERNAL_ERROR, false])
    peer.model.lose(IOError.new)
    expect([peer.model.state, peer.model.error, peer.model.publish]).to eq([:closed, error, nil])
    expect(peer.model.settled).to eq(peer.model.queued)
    expect(peer.events(:ended).size).to eq(1)
  end

  it "maps an exception from the framer: EOF and IO errors lose the connection without a GOAWAY" do
    [EOFError.new("end"), Errno::ECONNRESET.new, IOError.new("closed stream")].each do |error|
      peer = server
      peer.model.receive_error(error)
      expect([peer.model.state, peer.model.error.code, peer.model.error.cause,
              peer.drain]).to eq([:closed, nil, error, []])
    end
  end

  it "gives the peer's GOAWAY code as the reason when the connection is lost after it" do
    peer = client
    stream = peer.request
    peer.goaway(1, codes::ENHANCE_YOUR_CALM, "too_many_pings")
    expect(stream.state).to eq(:open)
    peer.model.receive_error(EOFError.new)
    expect([peer.model.error.code, peer.model.error.remote?]).to eq([codes::ENHANCE_YOUR_CALM, true])
    expect(stream.outcome.error).to equal(peer.model.error)
  end

  it "gives it also when the connection is closed in order, but not a GOAWAY without an error" do
    [codes::ENHANCE_YOUR_CALM, codes::NO_ERROR].each do |code|
      peer = server
      peer.goaway(0, code)
      peer.model.lose(nil)
      expect(peer.model.error&.code).to eq(code.positive? ? code : nil)
      expect(peer.events(:ended)).to eq([[:ended, peer.model.error]])
    end
  end

  describe "GOAWAY received" do
    it "refuses more streams when a later one lowers the last id, and treats a higher one as the previous" do
      peer = client
      streams = Array.new(3) { peer.request }
      last = [5, 3, 0x7fff_ffff, 1].map do |id|
        peer.goaway(id)
        [peer.events(:goaway).last[1], streams.map { |stream| stream.outcome.result }]
      end
      expect(last).to eq([[5, [nil, nil, nil]], [3, [nil, nil, :refused]], [3, [nil, nil, :refused]],
                          [1, [nil, :refused, :refused]]])
      expect([peer.model.reusable?, peer.model.available?]).to eq([false, false])
    end

    it "leaves a server serving open and new streams" do
      peer = server
      stream = peer.headers(1)
      peer.goaway(0, codes::NO_ERROR, "bye")
      expect(peer.take_events.last).to eq([:goaway, 0, 0, "bye"])
      expect([peer.model.state, stream.state, peer.headers(3).state]).to eq(%i[goaway_received open open])
    end

    it "does not refuse a stream that the peer reset before it, nor one that is complete" do
      peer = client
      reset = peer.request
      complete = peer.request
      peer.rst_stream(1, codes::INTERNAL_ERROR)
      peer.headers(3, ok, end_stream: true)
      peer.goaway(0)
      expect([reset, complete].map { |stream| stream.outcome.result }).to eq(%i[peer_reset complete])
      expect(complete.state).to eq(:closed)
    end
  end

  describe "a failed write" do
    failure = Errno::EPIPE.new

    # A client whose request head is being written.
    def writing
      peer = client
      stream = peer.model.reserve
      frame = peer.model.commit_headers(stream, ModelPeer::REQUEST)
      [peer, stream, frame]
    end

    def outcome(stream) = stream.outcome.then { |known| [known.result, known.code, known.unprocessed?] }

    it "loses the connection and its streams" do
      peer, stream, frame = writing
      other = peer.model.reserve
      peer.model.commit_headers(other, ModelPeer::REQUEST)
      peer.model.write_failed(frame, failure)
      expect([peer.model.state, peer.model.error.cause]).to eq([:closed, failure])
      expect([stream, other].map { |each| outcome(each) }).to eq([[:connection_lost, nil, false]] * 2)
      expect(stream.outcome.error.cause).to equal(failure)
    end

    it "of a request head replaces a peer reset that came before response HEADERS" do
      [codes::CANCEL, codes::REFUSED_STREAM].each do |code|
        peer, stream, frame = writing
        peer.rst_stream(1, code)
        peer.model.write_failed(frame, failure)
        expect(outcome(stream)).to eq([:connection_lost, nil, false])
        expect(stream.outcome.error.cause).to equal(failure)
      end
    end

    it "of a request head does not replace a reset after response HEADERS, our own reset, or a complete response" do
      peer, stream, frame = writing
      peer.headers(1, ok)
      peer.rst_stream(1, codes::CANCEL)
      peer.model.write_failed(frame, failure)
      expect(outcome(stream)).to eq([:peer_reset, codes::CANCEL, false])

      peer, stream, frame = writing
      peer.model.reset(stream, codes::CANCEL)
      peer.model.write_failed(frame, failure)
      expect([outcome(stream), stream.outcome.error.code]).to eq([[:local_reset, codes::CANCEL, false], codes::CANCEL])

      peer, stream, frame = writing
      peer.headers(1, ok, end_stream: true)
      peer.model.write_failed(frame, failure)
      expect([outcome(stream), stream.outcome.error.cause]).to eq([[:complete, nil, false], failure])
    end

    it "of a request head leaves a refusal by GOAWAY, and shows the failed write" do
      peer, stream, frame = writing
      peer.goaway(0)
      peer.model.write_failed(frame, failure)
      expect(outcome(stream)).to eq([:refused, nil, true])
      expect(stream.outcome.error.cause).to equal(failure)
    end

    it "after a GOAWAY that accepts the stream proves nothing" do
      peer, stream, frame = writing
      peer.goaway(1)
      peer.model.write_failed(frame, failure)
      expect(outcome(stream)).to eq([:connection_lost, nil, false])
    end

    it "of a later frame leaves a peer reset alone" do
      peer = client
      stream = peer.request
      data = peer.model.commit_data(stream, "x")
      peer.rst_stream(1, codes::REFUSED_STREAM)
      peer.model.write_failed(data, failure)
      expect(outcome(stream)).to eq([:refused, codes::REFUSED_STREAM, true])
    end

    it "of the response's end leaves the server's stream complete, with the end unwritten and the error" do
      peer = server
      stream = peer.headers(1, end_stream: true)
      frame = peer.model.commit_headers(stream, ok, end_stream: true)
      peer.model.write_failed(frame, failure)
      expect([outcome(stream), stream.outcome.end_written?]).to eq([[:complete, nil, false], false])
      expect(stream.outcome.error.cause).to equal(failure)
    end

    it "of a control frame settles it as dropped" do
      peer = server
      stream = peer.headers(1)
      peer.model.reset(stream, codes::CANCEL)
      peer.model.write_failed(peer.model.publish, failure)
      peer.model.settle_failed
      expect([peer.model.state, stream.outcome.reset_written?]).to eq([:closed, false])
      expect(peer.model.settled).to eq(peer.model.queued)
    end

    it "loses the connection at once, and settles the frame, or its stream's last one, only when told" do
      peer = server
      peer.ping("12345678")
      peer.model.write_failed(peer.model.publish, failure)
      unsettled = -> { peer.model.queued - peer.model.settled }
      expect([peer.model.state, unsettled.call]).to eq([:closed, 1])
      2.times { peer.model.settle_failed }
      expect(unsettled.call).to eq(0)

      peer = server
      stream = peer.headers(1, end_stream: true)
      peer.model.write_failed(peer.model.commit_headers(stream, ok, end_stream: true), failure)
      expect([peer.model.state, stream.closed?, stream.settled?]).to eq([:closed, true, false])
      peer.model.settle_failed
      expect(stream).to be_settled
    end

    # The writer can see that the peer left before the reader has read what the
    # peer sent. A cutoff that was sent stands.
    it "leaves the last stream id to follow what the peer still opened, without a cutoff" do
      { nil => 5, 1 => 1 }.each do |cutoff, last|
        peer = server
        peer.headers(1)
        peer.model.goaway if cutoff
        peer.ping("12345678")
        peer.model.write_failed(peer.model.publish, failure)
        expect(peer.model.goaway).to eq(1)
        [5, 3].each { |id| peer.headers(id) }
        expect(peer.model.goaway).to eq(last)
        expect([peer.model.stream_count, peer.events(:admit).size]).to eq([0, 1])
      end
    end
  end

  it "records END_STREAM as written when its frame completes" do
    peer = server
    stream = peer.headers(1)
    head = peer.model.commit_headers(stream, ok)
    data = peer.model.commit_data(stream, "x", end_stream: true)
    written = [head, data].map do |frame|
      peer.model.complete(frame)
      stream.outcome.end_written?
    end
    expect(written).to eq([false, true])
    # After release the frame has no record to update.
    peer.headers(1, [], end_stream: true)
    peer.model.release(stream)
    expect { peer.model.complete(data) }.not_to raise_error
    peer.model.write_failed(data, IOError.new)
    expect(peer.model.state).to eq(:closed)
  end

  it "tells a server's refusal from a client's reset with the same code" do
    peer = client
    stream = peer.request
    peer.model.reset(stream, codes::REFUSED_STREAM)
    expect([stream.outcome.result, stream.outcome.unprocessed?]).to eq([:local_reset, false])

    peer = server
    refused = peer.headers(1)
    peer.model.reset(refused, codes::REFUSED_STREAM)
    reset = peer.headers(3)
    peer.rst_stream(3, codes::REFUSED_STREAM)
    expect([refused, reset].map { |each| each.outcome.result }).to eq(%i[refused peer_reset])
    expect(reset.outcome.error).to be_remote
  end

  it "releases an unfinished stream: only stream_closed still reaches the caller, and credit returns" do
    peer = client(settings: local(initial_window_size: 400))
    stream = peer.request
    peer.headers(1, ok)
    peer.data(1, "x" * 100)
    peer.take_events
    peer.model.release(stream)
    expect(peer.drain).to eq([[:window_update, 1, 100]])
    peer.data(1, "y" * 100)
    expect(peer.drain).to eq([[:window_update, 1, 100]])
    peer.headers(1, [%w[x-a b]], end_stream: true)
    expect([peer.take_events, stream.state]).to eq([[], :half_closed_remote])
    peer.rst_stream(1)
    expect(peer.take_events).to eq([[:stream_closed, 1]])

    stream = peer.request
    peer.model.release(stream)
    peer.headers(3, [%w[:status 103]])
    peer.headers(3, ok)
    expect(peer.take_events).to eq([])
  end

  describe "a sink that calls back or raises" do
    it "may reset the stream it is told about" do
      { admit: ->(peer) { peer.headers(1, end_stream: true) },
        data: ->(peer) { peer.headers(1) && peer.data(1, "x", end_stream: true) } }.each do |event, send|
        peer = server
        peer.sink.handlers[event] = lambda do |stream, *|
          peer.streams[1] = stream
          peer.model.reset(stream, codes::CANCEL)
        end
        peer.sink.handlers[:admit] = ->(stream) { peer.streams[1] = stream } if event == :data
        send.call(peer)
        expect(peer.streams[1].outcome.result).to eq(:local_reset)
        expect(peer.take_events.map(&:first)).to eq([:admit, *([:data] if event == :data), :stream_closed])
        expect(peer.drain).to eq([[:rst_stream, 1, codes::CANCEL]])
      end
    end

    # Each callback that comes with the peer's END_STREAM ends our side, which
    # completes the stream.
    [%i[server admit], %i[server data], %i[client headers], %i[client data],
     %i[server remote_ended], %i[client remote_ended]].each do |role, event|
      finish = lambda do |peer, stream|
        next peer.model.commit_headers(stream, ok, end_stream: true) if role == :server

        peer.model.commit_data(stream, "", end_stream: true)
      end
      # What arrives, with END_STREAM on the frame that causes `event`.
      arrive = lambda do |peer|
        content = event == :data
        peer.request if role == :client
        peer.headers(1, role == :server ? ModelPeer::REQUEST : ok, end_stream: !content)
        peer.data(1, "x", end_stream: true) if content
      end

      it "gets remote_ended once, before stream_closed, when it ends our side from #{event} (#{role})" do
        peer = role == :server ? server : client
        closed = []
        peer.sink.handlers[event] = lambda do |stream, *|
          finish.call(peer, stream)
          closed << [stream.state, stream.outcome.result]
          true
        end
        arrive.call(peer)
        expect(closed).to eq([%i[closed complete]])
        before = [role == :server ? :admit : :headers, *([:data] if event == :data)]
        expect(peer.take_events.map(&:first)).to eq([*before, :remote_ended, :stream_closed])
        expect(peer.model.stream_count).to eq(0)
      end

      next if event == :remote_ended

      it "gets only stream_closed when it releases the stream and ends our side from #{event} (#{role})" do
        peer = role == :server ? server : client
        peer.sink.handlers[event] = lambda do |stream, *|
          peer.model.release(stream)
          finish.call(peer, stream)
          true
        end
        arrive.call(peer)
        expect(peer.take_events.map(&:first).last(2)).to eq([event, :stream_closed])
      end
    end

    it "may fail the connection from admit" do
      peer = server
      peer.sink.handlers[:admit] = ->(_) { peer.model.abort(codes::INTERNAL_ERROR) }
      peer.headers(1, end_stream: true)
      expect(peer.events(:admit, :remote_ended, :stream_closed,
                         :ended).map(&:first)).to eq(%i[admit stream_closed ended])
      expect_connection_error(peer, codes::INTERNAL_ERROR)
    end

    it "sees a closed stream in stream_closed, and leaves a consistent state when it raises" do
      peer = server
      stream = peer.headers(1)
      states = []
      peer.sink.handlers[:stream_closed] = lambda do |closed|
        states << [closed.state, closed.outcome.result, peer.model.stream_count]
        raise "sink"
      end
      expect { peer.model.reset(stream, codes::CANCEL) }.to raise_error(RuntimeError, "sink")
      expect([states, peer.model.state]).to eq([[[:closed, :local_reset, 0]], :open])
      expect(peer.drain).to eq([[:rst_stream, 1, codes::CANCEL]])
    end

    it "does not lose window accounting when data raises" do
      peer = server
      stream = peer.headers(1)
      peer.sink.handlers[:data] = ->(*) { raise "sink" }
      expect { peer.data(1, "x" * 16_384) }.to raise_error(RuntimeError, "sink")
      peer.sink.handlers.delete(:data)
      expect(stream.receive_window).to eq(65_535 - 16_384)
      peer.data(1, "x")
      expect(peer.drain).to eq([[:window_update, 0, 16_385]])
    end
  end
end

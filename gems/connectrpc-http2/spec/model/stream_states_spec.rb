# frozen_string_literal: true

# RFC 9113 sections 5.1 and 5.4, and the stream transitions of the engine plan.
RSpec.describe ConnectRPC::HTTP2::Model::Connection, "stream states" do
  codes = ConnectRPC::HTTP2::ErrorCode
  unavailable = ConnectRPC::HTTP2::UnavailableError
  state_error = ConnectRPC::HTTP2::StateError

  describe "transitions" do
    it "opens a server stream on HEADERS, half-closed (remote) with END_STREAM" do
      peer = server
      expect(peer.headers(1).state).to eq(:open)
      stream = peer.headers(3, end_stream: true)
      expect([stream.state, stream.headers_only?, stream.remote_ended?]).to eq([:half_closed_remote, true, true])
      expect(stream.headers).to eq(ModelPeer::REQUEST)
      expect(peer.events(:admit, :remote_ended)).to eq([[:admit, 1], [:admit, 3], [:remote_ended, 3]])
    end

    it "opens a client stream when its head is committed, half-closed (local) with END_STREAM" do
      peer = client
      stream = peer.model.reserve
      expect([stream.state, stream.id]).to eq([:idle, nil])
      peer.model.commit_headers(stream, ModelPeer::REQUEST)
      expect([stream.state, stream.id]).to eq([:open, 1])

      stream = peer.model.reserve
      peer.model.commit_headers(stream, ModelPeer::REQUEST, end_stream: true)
      expect([stream.state, stream.id]).to eq([:half_closed_local, 3])
    end

    it "half-closes (local), then completes, when END_STREAM is committed before it is received" do
      peer = server
      stream = peer.headers(1)
      frame = peer.model.commit_headers(stream, ModelPeer::OK, end_stream: true)
      expect([stream.state, frame.end_stream?, stream.remote_ended?]).to eq([:half_closed_local, true, false])
      peer.data(1, "late", end_stream: true)
      expect([stream.state, stream.outcome.result]).to eq(%i[closed complete])
      expect(peer.take_events.last(3)).to eq([[:data, 1, "late"], [:remote_ended, 1], [:stream_closed, 1]])
    end

    it "half-closes (remote), then completes, when END_STREAM is received before it is committed" do
      peer = client
      stream = peer.request
      peer.headers(1, ModelPeer::OK)
      peer.data(1, "", end_stream: true)
      expect(stream.state).to eq(:half_closed_remote)
      peer.model.commit_data(stream, "end", end_stream: true)
      expect(stream.state).to eq(:closed)
      expect(peer.take_events).to eq([[:headers, 1], [:remote_ended, 1], [:stream_closed, 1]])
    end

    {
      "open" => ->(_peer, _stream) {},
      "half-closed (local)" => ->(peer, stream) { peer.model.commit_headers(stream, ModelPeer::OK, end_stream: true) },
      "half-closed (remote)" => ->(peer, _stream) { peer.data(1, end_stream: true) }
    }.each do |name, prepare|
      it "closes a stream that is #{name} on a received and on a queued RST_STREAM" do
        peer = server
        prepare.call(peer, stream = peer.headers(1))
        peer.take_events
        peer.rst_stream(1, codes::CANCEL)
        expect(stream.state).to eq(:closed)
        expect(peer.take_events).to eq([[:stream_reset, 1, codes::CANCEL], [:stream_closed, 1]])
        expect(peer.drain).to eq([])

        peer = server
        prepare.call(peer, stream = peer.headers(1))
        peer.take_events
        expect(peer.model.reset(stream, codes::CANCEL)).to be(true)
        # Closed before the frame is published.
        expect([stream.state, peer.take_events]).to eq([:closed, [[:stream_closed, 1]]])
        expect(peer.model.reset(stream, codes::INTERNAL_ERROR)).to be(false)
        expect(peer.drain).to eq([[:rst_stream, 1, codes::CANCEL]])
      end
    end

    it "closes every stream when the connection is lost or fails" do
      %i[lose abort].each do |cause|
        peer = server
        streams = [1, 3].map { |id| peer.headers(id) }
        cause == :lose ? peer.model.lose(IOError.new("gone")) : peer.model.abort(codes::INTERNAL_ERROR)
        expect(streams.map { |stream| [stream.state, stream.outcome.result] }).to eq([%i[closed connection_lost]] * 2)
        expect(peer.events(:stream_closed, :ended).map { |event| event.first(2) })
          .to eq([[:stream_closed, 1], [:stream_closed, 3], [:ended, peer.model.error]])
      end
    end

    it "refuses a client's streams above a GOAWAY's last id, also one whose head is being written" do
      peer = client
      kept = peer.request
      writing = peer.model.reserve
      head = peer.model.commit_headers(writing, ModelPeer::REQUEST)
      reserved = peer.model.reserve
      peer.goaway(1)
      expect([kept.state, writing.state, reserved.state]).to eq(%i[open closed idle])
      expect([writing.outcome.result, writing.outcome.unprocessed?]).to eq([:refused, true])
      expect(peer.take_events).to eq([[:stream_closed, 3], [:goaway, 1, 0, ""]])
      expect(peer.drain).to eq([])
      peer.model.complete(head)
      expect { peer.model.commit_headers(reserved, ModelPeer::REQUEST) }.to raise_error(unavailable)
      expect(peer.model.reset(reserved, codes::CANCEL)).to be(true)
      expect([reserved.outcome.result, peer.take_events]).to eq([:unsent, [[:stream_closed, nil]]])
    end
  end

  describe "sections 5.1 and 5.1.1: idle ids" do
    frames = {
      "DATA" => ->(peer, id) { peer.data(id, "x") },
      "RST_STREAM" => ->(peer, id) { peer.rst_stream(id) },
      "WINDOW_UPDATE" => ->(peer, id) { peer.window_update(id, 1) }
    }
    frames.each do |name, send|
      [[:server, 5], [:server, 2], [:client, 3], [:client, 2]].each do |role, id|
        it "ends a #{role} connection with PROTOCOL_ERROR on #{name} for idle stream #{id}" do
          peer = role == :server ? server : client
          role == :server ? peer.headers(3) : peer.request
          send.call(peer, id)
          expect_connection_error(peer, codes::PROTOCOL_ERROR)
        end
      end
    end

    it "ends the connection with PROTOCOL_ERROR on HEADERS for an even id or one the client never opened" do
      [server, client].each do |peer|
        peer.headers(2, ModelPeer::OK)
        expect_connection_error(peer, codes::PROTOCOL_ERROR)
      end
      peer = client
      peer.headers(1, ModelPeer::OK)
      expect_connection_error(peer, codes::PROTOCOL_ERROR)
    end

    it "accepts PRIORITY for an idle stream" do
      peer = server
      peer.raw(0x2, 0, 7, [0, 0].pack("NC"))
      expect_open(peer)
    end
  end

  it "ends the connection with PROTOCOL_ERROR on PUSH_PROMISE in both roles (sections 6.6 and 8.4)" do
    { server => :headers, client => :request }.each do |peer, open|
      open == :headers ? peer.headers(1) : peer.request
      peer.raw(0x5, 0x4, 1, [2].pack("N") + peer.block(ModelPeer::REQUEST))
      expect_connection_error(peer, codes::PROTOCOL_ERROR)
    end
  end

  it "refuses to send on a stream whose side ended (section 5.1, half-closed local and closed)" do
    peer = server
    ended = peer.headers(1)
    peer.model.commit_headers(ended, ModelPeer::OK, end_stream: true)
    closed = peer.headers(3)
    peer.model.reset(closed, codes::CANCEL)
    [ended, closed].each do |stream|
      expect { peer.model.commit_headers(stream, ModelPeer::OK) }.to raise_error(state_error)
      expect { peer.model.commit_data(stream, "x") }.to raise_error(state_error)
      expect { peer.model.commit_trailers(stream, []) }.to raise_error(state_error)
      expect(peer.model.send_credit?(stream)).to be(false)
    end
    # The half-closed side may still be reset.
    expect(peer.model.reset(ended, codes::NO_ERROR)).to be(true)
  end

  it "resets DATA and HEADERS on a half-closed (remote) stream with STREAM_CLOSED, once" do
    send = { "DATA" => ->(peer) { peer.data(1, "x") },
             "HEADERS" => ->(peer) { peer.headers(1, [%w[x y]], end_stream: true) } }
    send.each_value do |frame|
      peer = server
      stream = peer.headers(1, end_stream: true)
      2.times { frame.call(peer) }
      expect([stream.outcome.result, stream.outcome.code]).to eq([:local_reset, codes::STREAM_CLOSED])
      expect_resets(peer, [1, codes::STREAM_CLOSED])
      expect_open(peer)
    end
  end

  it "keeps a client's finished response when HEADERS follow it while the upload runs" do
    peer = client
    stream = peer.request
    peer.headers(1, ModelPeer::OK, end_stream: true)
    peer.headers(1, ModelPeer::OK)
    expect([stream.state, stream.outcome.result, stream.outcome.early?]).to eq([:closed, :complete, true])
    expect_resets(peer, [1, codes::STREAM_CLOSED])
    expect_open(peer)
  end

  it "accepts WINDOW_UPDATE and RST_STREAM on a half-closed (remote) stream" do
    peer = server
    stream = peer.headers(1, end_stream: true)
    peer.window_update(1, 10)
    expect(stream.state).to eq(:half_closed_remote)
    peer.rst_stream(1)
    expect(stream.outcome.result).to eq(:peer_reset)
  end

  describe "section 5.1.2: our stream limit" do
    it "refuses HEADERS over the limit before the peer acknowledged it" do
      peer = server(settings: local(max_concurrent_streams: 2), handshake: false)
      peer.settings
      [1, 3, 5].each { |id| peer.headers(id) }
      expect(peer.streams.keys).to eq([1, 3])
      expect_resets(peer, [5, codes::REFUSED_STREAM])
      expect_open(peer)
    end

    it "counts refused streams until their reset is written, and other closed streams not at all" do
      peer = server(settings: local(max_concurrent_streams: 1))
      first = peer.headers(1)
      peer.headers(3)
      peer.model.reset(first, codes::CANCEL)
      peer.headers(5)
      expect([peer.streams.keys, peer.model.stream_count]).to eq([[1], 2])

      peer.model.complete(peer.model.publish)
      peer.headers(7)
      expect(peer.streams.keys).to eq([1])
      expect_resets(peer, [1, codes::CANCEL], [5, codes::REFUSED_STREAM], [7, codes::REFUSED_STREAM])
      expect(peer.headers(9).state).to eq(:open)
      expect(peer.model.stream_count).to eq(1)
    end

    it "counts a stream that admit refused until its reset is written, or dropped" do
      peer = server(settings: local(max_concurrent_streams: 1))
      peer.sink.handlers[:admit] = ->(stream) { peer.streams[stream.id] = stream and false }
      peer.headers(1)
      expect(peer.take_events).to eq([[:admit, 1], [:stream_closed, 1]])
      expect([peer.streams[1].outcome.result, peer.streams[1].outcome.code]).to eq([:refused, codes::REFUSED_STREAM])
      peer.headers(3)
      expect(peer.take_events).to eq([])
      # The peer's reset makes the first RST_STREAM obsolete.
      peer.rst_stream(1)
      expect_resets(peer, [3, codes::REFUSED_STREAM])
      peer.headers(5)
      expect(peer.take_events.first).to eq([:admit, 5])
    end

    it "holds the slot of a stream refused after admission until the reset is written" do
      peer = server(settings: local(max_concurrent_streams: 1))
      stream = peer.headers(1)
      peer.model.reset(stream, codes::REFUSED_STREAM)
      expect(peer.model.stream_count).to eq(1)
      peer.headers(3)
      expect_resets(peer, [1, codes::REFUSED_STREAM], [3, codes::REFUSED_STREAM])
      expect([peer.model.stream_count, peer.headers(5).state]).to eq([0, :open])
    end

    it "refuses no stream after accept, and any code but REFUSED_STREAM still resets it" do
      peer = server
      stream = peer.headers(1)
      peer.model.accept(stream)
      expect { peer.model.reset(stream, codes::REFUSED_STREAM) }.to raise_error(ArgumentError)
      expect(stream.state).to eq(:open)
      expect(peer.model.reset(stream, codes::CANCEL)).to be(true)
      expect { peer.model.reset(stream, codes::REFUSED_STREAM) }.to raise_error(ArgumentError)
    end
  end

  it "stops a client from being reusable once the last stream id is used (section 5.1.1)" do
    stub_const("#{described_class.name.delete_suffix('::Connection')}::MAX_STREAM_ID", 3)
    peer = client
    peer.request
    last = peer.model.reserve
    expect([peer.model.reusable?, peer.model.available?]).to eq([true, false])
    expect { peer.model.reserve }.to raise_error(unavailable)
    peer.model.commit_headers(last, ModelPeer::REQUEST)
    expect([peer.model.reusable?, last.id, last.state]).to eq([false, 3, :open])
  end

  it "reports only the first of several stream errors (section 5.4)" do
    peer = server
    stream = peer.headers(1)
    peer.window_update(1, 0)
    peer.data(1, "x")
    peer.headers(1, ModelPeer::REQUEST)
    expect(stream.outcome.code).to eq(codes::PROTOCOL_ERROR)
    expect_resets(peer, [1, codes::PROTOCOL_ERROR])
    expect(peer.events(:stream_closed)).to eq([[:stream_closed, 1]])
  end

  it "marks streams lost with the connection as not retryable (section 5.4.3)" do
    peer = client
    sent = peer.request
    unsent = peer.model.reserve
    peer.model.lose(Errno::ECONNRESET.new)
    expect([sent.outcome.result, sent.outcome.unprocessed?]).to eq([:connection_lost, false])
    expect(sent.outcome.error).to be_a(ConnectRPC::HTTP2::ConnectionError)
    expect(sent.outcome.error.cause).to be_a(Errno::ECONNRESET)
    expect([unsent.outcome.result, unsent.outcome.unprocessed?]).to eq([:unsent, true])
  end
end

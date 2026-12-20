# frozen_string_literal: true

# What frames on closed ids do: the engine plan's closed-stream table.
RSpec.describe ConnectRPC::HTTP2::Model::Connection, "closed streams" do
  codes = ConnectRPC::HTTP2::ErrorCode
  ok = ModelPeer::OK

  # How to leave id 1 closed, with nothing left to write.
  close = {
    "we reset" => ->(peer, stream) { peer.model.reset(stream, codes::CANCEL) },
    "the peer reset" => ->(peer, _stream) { peer.rst_stream(1) },
    "both sides ended" => lambda do |peer, stream|
      peer.headers(1, ok) if peer.model.role == :client
      peer.data(1, "", end_stream: true)
      peer.model.commit_headers(stream, ok, end_stream: true) if peer.model.role == :server
      peer.model.commit_data(stream, "", end_stream: true) if peer.model.role == :client
    end
  }
  frames = {
    "HEADERS" => ->(peer) { peer.headers(1, [*ok, %w[x-indexed marker]]) },
    "DATA" => ->(peer) { peer.data(1, "late") },
    "WINDOW_UPDATE" => ->(peer) { peer.window_update(1, 1) },
    "RST_STREAM" => ->(peer) { peer.rst_stream(1) }
  }
  # The result of two such frames: nothing, RST_STREAMs, or a connection error.
  answered = { resets: [[1, codes::STREAM_CLOSED]] }
  table = {
    server: {
      "we reset" => { "HEADERS" => {}, "DATA" => {}, "WINDOW_UPDATE" => {}, "RST_STREAM" => {} },
      "the peer reset" => { "HEADERS" => { error: codes::STREAM_CLOSED }, "DATA" => answered,
                            "WINDOW_UPDATE" => {}, "RST_STREAM" => {} },
      "both sides ended" => { "HEADERS" => { error: codes::STREAM_CLOSED }, "DATA" => answered,
                              "WINDOW_UPDATE" => {}, "RST_STREAM" => { event: true } },
      "the peer skipped" => { "HEADERS" => { error: codes::PROTOCOL_ERROR }, "DATA" => answered,
                              "WINDOW_UPDATE" => {}, "RST_STREAM" => {} }
    },
    client: {
      "we reset" => { "HEADERS" => {}, "DATA" => {}, "WINDOW_UPDATE" => {}, "RST_STREAM" => {} },
      "the peer reset" => { "HEADERS" => {}, "DATA" => {}, "WINDOW_UPDATE" => {}, "RST_STREAM" => {} },
      "both sides ended" => { "HEADERS" => {}, "DATA" => {}, "WINDOW_UPDATE" => {},
                              "RST_STREAM" => { event: true } },
      "the peer refused with GOAWAY" => { "HEADERS" => {}, "DATA" => {}, "WINDOW_UPDATE" => {}, "RST_STREAM" => {} }
    }
  }

  def prepare(role, how, close)
    peer = role == :server ? server : client
    case how
    when "the peer skipped" then peer.headers(3)
    when "the peer refused with GOAWAY"
      peer.request
      peer.goaway(0)
    else close.fetch(how).call(peer, role == :server ? peer.headers(1) : peer.request)
    end
    peer.drain
    peer.take_events
    peer
  end

  table.each do |role, rows|
    rows.each do |how, cells|
      cells.each do |name, expected|
        # A closed stream is known while the caller holds it, and after that
        # while the connection remembers its id.
        [false, true].each do |released|
          next if released && how == "the peer skipped"

          it "#{role}, #{how}#{', released' if released}: #{name} #{expected.empty? ? 'is dropped' : expected}" do
            peer = prepare(role, how, close)
            peer.model.release(peer.streams[1]) if released
            2.times { frames.fetch(name).call(peer) }
            if expected[:error]
              expect_connection_error(peer, expected[:error])
            else
              expect(peer.model.error).to be_nil
              expect_resets(peer, *expected[:resets])
              events = expected[:event] && !released ? [[:stream_reset, 1, codes::CANCEL]] : []
              expect(peer.take_events).to eq(events)
            end
          end
        end
      end
    end
  end

  it "moves a completed stream to the peer's reset, and keeps one we reset" do
    peer = prepare(:server, "both sides ended", close)
    2.times { peer.rst_stream(1) }
    expect(peer.take_events).to eq([[:stream_reset, 1, codes::CANCEL]])
    expect([peer.streams[1].outcome.result, peer.streams[1].outcome.code]).to eq([:complete, nil])
    peer.data(1, "late")
    expect_resets(peer, [1, codes::STREAM_CLOSED])

    peer = prepare(:server, "we reset", close)
    peer.rst_stream(1)
    peer.headers(1)
    expect_open(peer)
  end

  it "keeps the peer's END_STREAM in force after answering DATA" do
    peer = prepare(:server, "both sides ended", close)
    peer.data(1, "late")
    peer.headers(1)
    expect_connection_error(peer, codes::STREAM_CLOSED)
  end

  it "decodes dropped HEADERS, so later blocks can refer to them" do
    peer = prepare(:server, "we reset", close)
    peer.headers(1, [*ModelPeer::REQUEST, %w[x-indexed marker]])
    expect(peer.encoder.table).to include(%w[x-indexed marker])
    fields = [*ModelPeer::REQUEST, %w[x-indexed marker]]
    expect(peer.headers(3, fields).headers).to eq(fields)
  end

  [[:server, "we reset"], [:server, "the peer reset"], [:server, "the peer skipped"], [:client, "the peer reset"],
   [:client, "both sides ended"], [:client, "the peer refused with GOAWAY"]].each do |role, how|
    it "charges DATA to the connection window and returns its credit (#{role}, #{how})" do
      peer = prepare(role, how, close)
      peer.data(1, "x" * 16_383)
      expect(peer.drain.last).to eq([:window_update, 0, 16_383])
      3.times { peer.data(1, "x" * 16_384) }
      peer.data(1, "x" * 16_383)
      expect(peer.model.error).to be_nil
      peer.data(1, "x")
      expect_connection_error(peer, codes::FLOW_CONTROL_ERROR)
    end
  end

  it "records late HEADERS on a client's refused stream as evidence against a retry" do
    [->(peer) { peer.rst_stream(1, codes::REFUSED_STREAM) }, ->(peer) { peer.goaway(0) }].each do |refuse|
      peer = client
      stream = peer.request
      refuse.call(peer)
      expect([stream.outcome.result, stream.outcome.unprocessed?]).to eq([:refused, true])
      peer.headers(1, ok)
      expect([stream.outcome.result, stream.outcome.unprocessed?, stream.outcome.headers_received?])
        .to eq([:refused, false, true])
      expect(peer.model.error).to be_nil
    end
  end

  # Each of these ends the connection, while it is read, before it is decoded or
  # during that.
  {
    "a corrupt block" => [codes::COMPRESSION_ERROR, ->(peer) { peer.raw(0x1, 0x4, 1, "\xff") }],
    "a literal over our limit" => [codes::COMPRESSION_ERROR, ->(peer) { peer.headers(1, [["x-a", "v" * 501]]) }],
    "padding over its size" => [codes::PROTOCOL_ERROR, ->(peer) { peer.raw(0x1, 0xc, 1, "\5ab") }],
    "a truncated priority" => [codes::FRAME_SIZE_ERROR, ->(peer) { peer.raw(0x1, 0x24, 1, "\0" * 4) }],
    "a payload over the frame size" => [codes::FRAME_SIZE_ERROR, ->(peer) { peer.raw(0x1, 0x4, 1, "\0" * 16_385) }],
    "a CONTINUATION of another stream" => [codes::PROTOCOL_ERROR, lambda do |peer|
      peer.bytes([0, 0, 0x1, 0, 1].pack("CnCCN") + [0, 0, 0x9, 0x4, 3].pack("CnCCN"))
    end]
  }.each do |name, (code, send)|
    it "records HEADERS with #{name} as evidence against a retry" do
      [[:refused, ->(peer) { peer.rst_stream(1, codes::REFUSED_STREAM) }], [:refused, ->(peer) { peer.goaway(0) }],
       [:connection_lost, ->(_) {}]].each do |result, before|
        peer = client(settings: local(max_header_list_size: 500))
        stream = peer.request
        before.call(peer)
        send.call(peer)
        expect([stream.outcome.result, stream.outcome.headers_received?, stream.outcome.unprocessed?])
          .to eq([result, true, false])
        expect_connection_error(peer, code)
      end
    end
  end

  it "records HEADERS that the transport cut off" do
    peer = client
    stream = peer.request
    peer.rst_stream(1, codes::REFUSED_STREAM)
    peer.bytes([0, 9, 0x1, 0x4, 1].pack("CnCCN"))
    expect([peer.model.state, stream.outcome.result, stream.outcome.unprocessed?]).to eq([:closed, :refused, false])
  end

  it "does not take another frame that cannot be read as an answer" do
    peer = client
    stream = peer.request
    peer.rst_stream(1, codes::REFUSED_STREAM)
    peer.raw(0x0, 0, 1, "\0" * 16_385)
    expect([peer.model.state, stream.outcome.unprocessed?]).to eq([:failing, true])
  end

  it "records HEADERS that arrive before the server's SETTINGS" do
    peer = client(handshake: false)
    stream = peer.request
    peer.headers(1, ok)
    expect([stream.outcome.headers_received?, peer.model.state]).to eq([true, :failing])
  end

  describe "the bounded memory" do
    # Opens and resets `ids`, then releases them.
    def use(peer, ids)
      ids.each do |id|
        stream = peer.headers(id)
        yield stream if block_given?
        peer.rst_stream(id) unless stream.closed?
        peer.model.release(stream)
      end
      peer.drain
    end

    def answers?(peer, id)
      peer.data(id, "x")
      !peer.drain.empty?
    end

    { 10 => 50, 30 => 60, nil => 200 }.each do |streams, size|
      it "remembers #{size} closed ids with a stream limit of #{streams.inspect}, and forgets the oldest" do
        peer = server(settings: local(max_concurrent_streams: streams))
        use(peer, (1..).step(2).take(size + 1))
        expect([1, 3].map { |id| answers?(peer, id) }).to eq([false, true])
        # HEADERS on a forgotten id are dropped, not an error.
        peer.headers(1)
        expect_open(peer)
      end

      it "remembers #{size} skipped ranges with a stream limit of #{streams.inspect}, and forgets the oldest" do
        peer = server(settings: local(max_concurrent_streams: streams))
        use(peer, (5..).step(4).take(size + 1))
        # 5 skipped 1 and 3, and 9 skipped 7.
        expect([1, 3, 7].map { |id| answers?(peer, id) }).to eq([false, false, true])
        peer.headers(3)
        expect_open(peer)
      end
    end

    it "keeps a stream that the caller still holds beyond that bound" do
      peer = server(settings: local(max_concurrent_streams: 10))
      held = peer.headers(1)
      peer.rst_stream(1)
      use(peer, (3..).step(2).take(60))
      expect(answers?(peer, 1)).to be(true)
      peer.model.release(held)
      peer.headers(1)
      expect_open(peer)
    end

    # The answer is an entry among the closed ids; the range stays as it is.
    it "answers a skipped id again only after its answer dropped out, and not after its range did" do
      peer = server(settings: local(max_concurrent_streams: 10))
      use(peer, [5])
      expect([1, 1, 3].map { |id| answers?(peer, id) }).to eq([true, false, true])

      # 49 more closed ids push out 5 and then the answer for 1.
      use(peer, (7..).step(2).take(49))
      expect(answers?(peer, 1)).to be(true)
      expect(answers?(peer, 1)).to be(false)

      # 50 more ranges push out the range of 1 and 3, and their answers.
      use(peer, (1_001..).step(4).take(50))
      expect([1, 3].map { |id| answers?(peer, id) }).to eq([false, false])
      peer.headers(1)
      expect_open(peer)
    end

    it "still ends the connection for HEADERS on an answered skipped id" do
      peer = server
      peer.headers(5)
      expect(answers?(peer, 1)).to be(true)
      peer.headers(1)
      expect_connection_error(peer, codes::PROTOCOL_ERROR)
    end

    describe "while a frame for the id is queued" do
      # Opens, closes and releases streams until every earlier id is forgotten.
      def forget(peer)
        7.step(by: 4).take(60).each do |id|
          stream = peer.model.role == :server ? peer.headers(id) : peer.request
          peer.rst_stream(stream.id)
          peer.model.release(stream)
        end
      end

      queue = {
        "our reset" => lambda do |peer|
          peer.model.reset(stream = peer.headers(1), ConnectRPC::HTTP2::ErrorCode::CANCEL)
          peer.model.release(stream)
        end,
        "a client's reset" => lambda do |peer|
          peer.model.reset(stream = peer.request, ConnectRPC::HTTP2::ErrorCode::CANCEL)
          peer.model.release(stream)
        end,
        "a refusal" => lambda do |peer|
          peer.model.goaway
          peer.headers(1)
        end,
        "an answer to DATA after the end" => lambda do |peer|
          peer.model.commit_headers(stream = peer.headers(1, end_stream: true), ok, end_stream: true)
          peer.model.release(stream)
          peer.data(1, "late")
        end,
        "an answer to DATA on a skipped id" => lambda do |peer|
          peer.headers(5)
          peer.data(1, "late")
        end,
        "the reset of a rejected request" => ->(peer) { peer.headers(1, [%w[:method GET]]) },
        "the reply to a rejected request and its reset" => lambda do |peer|
          peer.sink.handlers[:reject] = ->(_) { [%w[:status 400]] }
          peer.headers(1, [%w[:method GET]])
        end
      }

      def prepare(name, queue)
        settings = local(max_concurrent_streams: 10)
        peer = name.include?("client") ? client(settings: settings) : server(settings: settings)
        queue.fetch(name).call(peer)
        peer
      end

      (queue.keys - ["a refusal"]).each do |name|
        it "drops #{name} on the peer's reset, however many streams closed since" do
          peer = prepare(name, queue)
          forget(peer)
          peer.rst_stream(1)
          expect(peer.drain).to eq([])
          expect([peer.model.error, peer.model.settled]).to eq([nil, peer.model.queued])
        end
      end

      it "drops a refusal on the peer's reset, however many were refused since" do
        peer = prepare("a refusal", queue)
        (3..121).step(2) { |id| peer.headers(id) }
        peer.rst_stream(1)
        expect(peer.drain.map { |name, id| [name, id] }.first(2)).to eq([[:goaway, 0], [:rst_stream, 3]])
      end

      it "drops the reset of a rejected request also after its reply was written" do
        peer = prepare("the reply to a rejected request and its reset", queue)
        forget(peer)
        expect(peer.write(peer.model.publish)).to eq([:headers, 1, [%w[:status 400]], true])
        peer.rst_stream(1)
        expect(peer.drain).to eq([])
      end

      it "keeps every rule of a remembered id, until the frame is settled" do
        late = "an answer to DATA after the end"
        peer = prepare(late, queue)
        forget(peer)
        peer.data(1, "later")
        expect_resets(peer, [1, codes::STREAM_CLOSED])
        peer.headers(1)
        peer.data(1, "latest")
        expect(peer.drain).to eq([])
        expect_open(peer)

        peer = prepare(late, queue)
        forget(peer)
        peer.headers(1)
        expect_connection_error(peer, codes::STREAM_CLOSED)
      end
    end

    it "does not let WINDOW_UPDATE or RST_STREAM on skipped ids use the memory" do
      peer = server(settings: local(max_concurrent_streams: 10))
      use(peer, [201])
      (1..199).step(2) do |id|
        peer.window_update(id, 1)
        peer.rst_stream(id)
      end
      expect(answers?(peer, 201)).to be(true)
    end
  end
end

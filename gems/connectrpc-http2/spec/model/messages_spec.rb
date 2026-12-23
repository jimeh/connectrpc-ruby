# frozen_string_literal: true

# The message on a stream: RFC 9113 sections 8.1 to 8.5.
RSpec.describe ConnectRPC::HTTP2::Model::Connection, "messages" do
  codes = ConnectRPC::HTTP2::ErrorCode
  state_error = ConnectRPC::HTTP2::StateError
  request = ModelPeer::REQUEST
  ok = ModelPeer::OK
  trailers = [%w[x-checksum 1]]
  length = ->(bytes) { ["content-length", bytes.to_s] }
  # Over a header list limit of 500 after its second field, which the
  # request's own 179 bytes still leave room for.
  small = ConnectRPC::HTTP2::Settings::DEFAULT.with(max_header_list_size: 500)
  big = Array.new(3) { |index| ["x-#{index}", "v" * 200] }

  # A server with stream 1 open, or a client whose stream 1 has its final head.
  def open_stream(role, fields = nil, method: "POST", **)
    if role == :server
      peer = server(**)
      peer.headers(1, fields || ModelPeer::REQUEST)
    else
      peer = client
      peer.request([[":method", method], *ModelPeer::REQUEST.drop(1)])
      peer.headers(1, fields || ModelPeer::OK)
    end
    peer.take_events
    [peer, peer.streams[1]]
  end

  def expect_malformed(peer, stream)
    expect([stream.state, stream.outcome.code]).to eq([:closed, ConnectRPC::HTTP2::ErrorCode::PROTOCOL_ERROR])
    expect_resets(peer, [1, ConnectRPC::HTTP2::ErrorCode::PROTOCOL_ERROR])
    expect_open(peer)
  end

  describe "a received response head" do
    it "reports any number of interim heads, then one final head" do
      peer = client
      stream = peer.request
      hints = [%w[:status 103], %w[link </a>]]
      peer.headers(1, [%w[:status 100]])
      peer.headers(1, hints)
      expect(stream.headers).to be_nil
      peer.headers(1, ok)
      expect(peer.take_events).to eq([[:interim, 1, [%w[:status 100]]], [:interim, 1, hints], [:headers, 1]])
      expect([stream.headers, stream.headers_only?, stream.state]).to eq([ok, false, :open])
    end

    {
      "an interim head with END_STREAM" => ->(peer) { peer.headers(1, [%w[:status 103]], end_stream: true) },
      "101" => ->(peer) { peer.headers(1, [%w[:status 101]]) },
      "DATA before the head" => ->(peer) { peer.data(1, "x") },
      "empty DATA before the head" => ->(peer) { peer.data(1) },
      "DATA after an interim head" => lambda do |peer|
        peer.headers(1, [%w[:status 103]])
        peer.data(1, "x")
      end,
      "a head without :status" => ->(peer) { peer.headers(1, trailers) },
      "END_STREAM before the content-length" => ->(peer) { peer.headers(1, [*ok, length[1]], end_stream: true) }
    }.each do |name, send|
      it "treats #{name} as malformed" do
        peer = client
        stream = peer.request
        send.call(peer)
        expect_malformed(peer, stream)
        expect([stream.headers, peer.events(:headers, :data, :remote_ended)]).to eq([nil, []])
      end
    end
  end

  %i[server client].each do |role|
    describe "received content, #{role}" do
      it "reports DATA, then trailers with END_STREAM" do
        peer, stream = open_stream(role)
        peer.data(1, "ab", padding: 3)
        peer.data(1)
        expect(stream.trailers).to be_nil
        peer.headers(1, trailers, end_stream: true)
        expect([stream.trailers, stream.remote_ended?]).to eq([trailers, true])
        expect(peer.take_events).to eq([[:data, 1, "ab"], [:remote_ended, 1]])
      end

      it "accepts trailers without fields, also with an HPACK table size update" do
        ["", "\x20"].each do |block|
          peer, stream = open_stream(role)
          peer.raw(0x1, 0x5, 1, block)
          expect([stream.trailers, stream.remote_ended?, peer.model.error]).to eq([[], true, nil])
        end
      end

      it "has no trailers when DATA ends the stream" do
        peer, stream = open_stream(role)
        peer.data(1, "ab", end_stream: true)
        expect([stream.trailers, stream.headers_only?]).to eq([nil, false])
        expect(peer.take_events).to eq([[:data, 1, "ab"], [:remote_ended, 1]])
      end

      {
        "trailers without END_STREAM" => [trailers, false],
        "trailers with a pseudo-header field" => [[*trailers, %w[:status 200]], true],
        "trailers with an invalid field" => [[%w[connection close]], true]
      }.each do |name, (fields, ended)|
        it "treats #{name} as malformed" do
          peer, stream = open_stream(role)
          peer.headers(1, fields, end_stream: ended)
          expect_malformed(peer, stream)
          expect([stream.trailers, peer.events(:remote_ended)]).to eq([nil, []])
        end
      end
    end

    describe "a received content-length, #{role}" do
      head = role == :server ? request : ok

      it "accepts content of exactly that length, without counting padding" do
        [->(peer) { peer.data(1, "c", end_stream: true) },
         lambda do |peer|
           peer.data(1, "c", padding: 9)
           peer.headers(1, trailers, end_stream: true)
         end].each do |finish|
          peer, stream = open_stream(role, [*head, length[3]])
          peer.data(1, "ab", padding: 5)
          finish.call(peer)
          expect([stream.state, stream.remote_ended?, stream.incoming.error]).to eq([:half_closed_remote, true, nil])
        end
      end

      it "treats the first excess byte as malformed and delivers nothing of it" do
        peer, stream = open_stream(role, [*head, length[2]])
        peer.data(1, "ab")
        peer.data(1, "c")
        expect_malformed(peer, stream)
        expect(peer.events(:data, :remote_ended)).to eq([[:data, 1, "ab"]])
      end

      # A concession to Go: x/net's server fails only the body's read (its
      # endStream), and its client's read returns io.ErrUnexpectedEOF.
      {
        "DATA" => ->(peer) { peer.data(1, "", end_stream: true) },
        "trailers" => ->(peer) { peer.headers(1, trailers, end_stream: true) }
      }.each do |name, send|
        it "ends content short of its length at #{name} with END_STREAM without a reset, and records the error" do
          peer, stream = open_stream(role, [*head, length[3]])
          peer.data(1, "ab")
          send.call(peer)
          expect([stream.state, stream.remote_ended?, stream.error]).to eq([:half_closed_remote, true, nil])
          expect(peer.take_events).to eq([[:data, 1, "ab"], [:remote_ended, 1]])
          expect(stream.incoming.error).to be_an_instance_of(ConnectRPC::HTTP2::ContentLengthError)
            .and have_attributes(declared: 3, received: 2,
                                 message: "Content ended after 2 bytes, short of its content-length of 3")
          expect_resets(peer)
          expect_open(peer)
        end
      end
    end
  end

  it "rejects a request whose head ends the stream before its content-length" do
    peer = server
    peer.headers(1, [*request, length[1]], end_stream: true)
    expect(peer.take_events.map(&:first)).to eq([:reject])
    expect_resets(peer, [1, codes::PROTOCOL_ERROR])
    peer.headers(3, [*request, length[0]], end_stream: true)
    expect(peer.take_events).to eq([[:admit, 3], [:remote_ended, 3]])
  end

  describe "responses without content" do
    { "HEAD" => %w[HEAD 200], "204" => %w[POST 204], "304" => %w[POST 304] }.each do |name, (method, status)|
      it "accepts a content-length and empty DATA for #{name}, but no content" do
        fields = [[":status", status], length[10]]
        peer = client
        peer.request([[":method", method], *request.drop(1)])
        peer.headers(1, fields, end_stream: true)
        expect(peer.streams[1].outcome.result).to eq(:complete)

        peer, stream = open_stream(:client, fields, method: method)
        peer.data(1, "", end_stream: true)
        expect(stream.outcome.result).to eq(:complete)

        peer, stream = open_stream(:client, fields, method: method)
        peer.data(1, "x")
        expect_malformed(peer, stream)
      end

      it "sends a content-length for #{name}, but refuses content" do
        peer = server
        stream = peer.headers(1, [[":method", method], *request.drop(1)])
        peer.model.commit_headers(stream, [[":status", status], length[10]])
        expect { peer.model.commit_data(stream, "x") }.to raise_error(state_error)
        expect(peer.write(peer.model.commit_data(stream, "", end_stream: true))).to eq([:data, 1, "", true])
      end
    end
  end

  describe "CONNECT" do
    def tunnel(role)
      peer = role == :server ? server : client
      stream = role == :server ? peer.headers(1, ModelPeer::CONNECT) : peer.request(ModelPeer::CONNECT)
      if role == :server
        peer.write(peer.model.commit_headers(stream, [*ModelPeer::OK, %w[content-length 1]]))
      else
        peer.headers(1, [*ModelPeer::OK, %w[content-length 1]])
      end
      peer.take_events
      [peer, stream]
    end

    %i[server client].each do |role|
      it "carries DATA both ways, ignores content-length, and completes when both directions end (#{role})" do
        [true, false].each do |peer_first|
          peer, stream = tunnel(role)
          peer.data(1, "up")
          expect(peer.write(peer.model.commit_data(stream, "down"))).to eq([:data, 1, "down", false])
          ends = [-> { peer.data(1, "", end_stream: true) },
                  -> { peer.model.commit_data(stream, "", end_stream: true) }]
          ends.reverse! unless peer_first
          ends.first.call
          expect([stream.outcome.result, stream.closed?]).to eq([nil, false])
          ends.last.call
          expect([stream.outcome.result, stream.outcome.early?, stream.closed?]).to eq([:complete, false, true])
        end
      end

      it "treats HEADERS in the tunnel as malformed and sends none (#{role})" do
        peer, stream = tunnel(role)
        [trailers, []].each do |fields|
          expect { peer.model.commit_trailers(stream, fields) }.to raise_error(state_error)
          expect { peer.model.deliver(stream, "x", trailers: fields) }.to raise_error(state_error)
        end
        peer.headers(1, trailers, end_stream: true)
        expect_malformed(peer, stream)
      end
    end

    it "is an ordinary early response when it is refused" do
      peer = client
      stream = peer.request(ModelPeer::CONNECT)
      peer.headers(1, [%w[:status 403], length[2]])
      peer.data(1, "no", end_stream: true)
      expect([stream.outcome.result, stream.outcome.early?]).to eq([:complete, true])
    end

    it "is a tunnel on the request side from its head" do
      peer = server
      stream = peer.headers(1, [*ModelPeer::CONNECT, length[1]])
      peer.data(1, "ab")
      expect(stream.state).to eq(:open)
      peer.headers(1, trailers, end_stream: true)
      expect_malformed(peer, stream)
    end
  end

  describe "sending" do
    it "sends interim heads, one final head, content and trailers" do
      peer = server
      stream = peer.headers(1)
      model = peer.model
      frames = [model.commit_headers(stream, [%w[:status 103]]), model.commit_headers(stream, [*ok, length[2]]),
                model.commit_data(stream, "ab"), model.commit_trailers(stream, trailers)]
      expect(frames.map { |frame| peer.write(frame) })
        .to eq([[:headers, 1, [%w[:status 103]], false], [:headers, 1, [*ok, length[2]], false],
                [:data, 1, "ab", false], [:headers, 1, trailers, true]])
      expect(stream.state).to eq(:half_closed_local)
    end

    # A block with only an HPACK table size update fails in protocol-hpack.
    it "ends the stream with DATA for trailers without fields, and keeps a table size update for the next block" do
      peer = server
      stream = peer.headers(1)
      peer.model.commit_headers(stream, [*ok, length[2]])
      peer.settings(1 => 0)
      peer.drain
      expect { peer.model.commit_trailers(stream, []) }.to raise_error(state_error)
      peer.model.commit_data(stream, "ab")
      ending = peer.model.commit_trailers(stream, [])
      expect(ending).to be_a(Protocol::HTTP2::DataFrame)
      expect(peer.write(ending)).to eq([:data, 1, "", true])
      expect([stream.state, stream.outcome.end_written?]).to eq([:half_closed_local, true])
      frame = peer.model.commit_headers(peer.headers(3), ok)
      expect(frame.unpack.getbyte(0)).to eq(0x20)
    end

    # What a delivery writes, by what it is made of. Only its last frame ends
    # the stream.
    end_stream = { end_stream: true }
    {
      "a head and content" => ["ab", { head: ok }, [[:headers, 1, ok, false], [:data, 1, "ab", false]]],
      "a head, content and the end" =>
        ["ab", { head: ok, **end_stream }, [[:headers, 1, ok, false], [:data, 1, "ab", true]]],
      "a head, content and trailers" =>
        ["ab", { head: ok, trailers: trailers },
         [[:headers, 1, ok, false], [:data, 1, "ab", false], [:headers, 1, trailers, true]]],
      "a head and trailers" =>
        ["", { head: ok, trailers: trailers }, [[:headers, 1, ok, false], [:headers, 1, trailers, true]]],
      "only a head" => ["", { head: ok }, [[:headers, 1, ok, false]]],
      "a head and the end" => ["", { head: ok, **end_stream }, [[:headers, 1, ok, true]]],
      "content and trailers without fields" =>
        ["ab", { head: ok, trailers: [] }, [[:headers, 1, ok, false], [:data, 1, "ab", true]]]
    }.each do |name, (bytes, options, frames)|
      it "puts #{name} into one write" do
        peer = server
        stream = peer.headers(1)
        delivery = peer.model.deliver(stream, bytes, **options)
        expect(peer.write(peer.model.commit_delivery(stream, delivery))).to eq(frames)
        ended = frames.last.last
        expect([delivery.done?, stream.outcome.end_written?]).to eq([true, ended])
        expect(stream.outcome.result).to eq(ended ? :complete : nil)
      end
    end

    { "the end" => [end_stream, [[:data, 1, "", true]]],
      "trailers" => [{ trailers: trailers }, [[:headers, 1, trailers, true]]],
      "trailers without fields" => [{ trailers: [] }, [[:data, 1, "", true]]] }.each do |name, (options, frames)|
      it "puts #{name} alone into one write after the head" do
        peer = server
        stream = peer.headers(1)
        peer.write(peer.model.commit_headers(stream, ok))
        delivery = peer.model.deliver(stream, "", **options)
        expect(peer.write(peer.model.commit_delivery(stream, delivery))).to eq(frames)
      end
    end

    # A header block that is encoded has to be written, so nothing of the caller's
    # may run, and raise, between two of them.
    raising = Module.new { def bytesize = raise("called") }
    { "class" => Class.new(String) { include raising }.new("1"), "singleton" => String.new("1").extend(raising) }
      .each do |kind, value|
        it "calls no method of a String's own #{kind} while it encodes a delivery" do
          peer = server
          stream = peer.headers(1)
          delivery = peer.model.deliver(stream, "ab", head: ok, trailers: [["x-own", value.freeze]])
          expect(peer.write(peer.model.commit_delivery(stream, delivery)))
            .to eq([[:headers, 1, ok, false], [:data, 1, "ab", false], [:headers, 1, [%w[x-own 1]], true]])
        end
      end

    # Each call raises, and the stream then still takes the correct one.
    {
      "content before the head" => [state_error, nil, ->(model, stream) { model.commit_data(stream, "x") }],
      "trailers before the head" => [state_error, nil, ->(model, stream) { model.commit_trailers(stream, trailers) }],
      "101" => [ArgumentError, nil, ->(model, stream) { model.commit_headers(stream, [%w[:status 101]]) }],
      "an interim head with END_STREAM" => [ArgumentError, nil, lambda do |model, stream|
        model.commit_headers(stream, [%w[:status 103]], end_stream: true)
      end],
      "a malformed head" => [ArgumentError, nil, ->(model, stream) { model.commit_headers(stream, [%w[x y]]) }],
      "a value with a space at its edge" => [ArgumentError, nil, lambda do |model, stream|
        model.commit_headers(stream, [*ok, ["x-a", "b "]])
      end],
      "a head that ends before its content-length" => [state_error, nil, lambda do |model, stream|
        model.commit_headers(stream, [*ok, length[2]], end_stream: true)
      end],
      "a second final head" => [state_error, 2, ->(model, stream) { model.commit_headers(stream, ok) }],
      "an interim head after the final one" => [state_error, 2, lambda do |model, stream|
        model.commit_headers(stream, [%w[:status 103]])
      end],
      "content over its length" => [state_error, 2, ->(model, stream) { model.commit_data(stream, "abc") }],
      "content that ends short" => [state_error, 2, lambda do |model, stream|
        model.commit_data(stream, "a", end_stream: true)
      end],
      "trailers that end short" => [state_error, 2, ->(model, stream) { model.commit_trailers(stream, trailers) }],
      "empty content without END_STREAM" => [ArgumentError, 2, ->(model, stream) { model.commit_data(stream, "") }],
      "trailers with a pseudo-header field" => [ArgumentError, 0, lambda do |model, stream|
        model.commit_trailers(stream, ok)
      end],
      "a delivery without a head" => [state_error, nil, ->(model, stream) { model.deliver(stream, "x") }],
      "a delivery with a second head" => [state_error, 2, ->(model, stream) { model.deliver(stream, "ab", head: ok) }],
      "a delivery with an interim head" => [ArgumentError, nil, lambda do |model, stream|
        model.deliver(stream, "ab", head: [%w[:status 103]])
      end],
      "a delivery with a malformed head" => [ArgumentError, nil, lambda do |model, stream|
        model.deliver(stream, "ab", head: [%w[x y]])
      end],
      "a delivery over its head's length" => [state_error, nil, lambda do |model, stream|
        model.deliver(stream, "abc", head: [*ok, length[2]])
      end],
      "a delivery that ends short" => [state_error, nil, lambda do |model, stream|
        model.deliver(stream, "a", head: [*ok, length[2]], trailers: trailers)
      end],
      "a delivery with invalid trailers" => [ArgumentError, nil, lambda do |model, stream|
        model.deliver(stream, "ab", head: ok, trailers: ok)
      end]
    }.each do |name, (error, content_length, call)|
      it "refuses #{name} and changes nothing" do
        peer = server
        stream = peer.headers(1)
        head = [*ok, %w[x-indexed marker], length[content_length || 2]]
        peer.write(peer.model.commit_headers(stream, head)) if content_length
        expect { call.call(peer.model, stream) }.to raise_error(error)

        # Windows, message state and the HPACK context are untouched.
        unless content_length
          expect(peer.write(peer.model.commit_headers(stream,
                                                      head))).to eq([:headers, 1, head, false])
        end
        content = "ab"[0, content_length || 2]
        expect(peer.write(peer.model.commit_data(stream, content, end_stream: true))).to eq([:data, 1, content, true])
        expect(peer.model.send_credit?(peer.headers(3))).to be(false)
        again = peer.model.commit_headers(peer.streams[3], head)
        expect(peer.write(again)).to eq([:headers, 3, head, false])
      end
    end

    it "refuses a request the client cannot send, and keeps its stream reserved" do
      peer = client
      stream = peer.model.reserve
      model = peer.model
      [[%w[:method GET]], [*request, %W[x \tv]], [*request, [:symbol, "v"]], [*request, ["x", nil]],
       [%w[:method CONNECT], *request.drop(1), %w[:protocol websocket]]].each do |fields|
        expect { model.commit_headers(stream, fields) }.to raise_error(ArgumentError)
      end
      expect { model.commit_headers(stream, [*request, length[1]], end_stream: true) }.to raise_error(state_error)
      expect([stream.id, stream.state, model.stream_count]).to eq([nil, :idle, 1])
      expect(peer.write(model.commit_headers(stream, request))).to eq([:headers, 1, request, false])
      expect { model.commit_headers(stream, request) }.to raise_error(state_error)
    end

    # RFC 9113 section 10.5.1 makes the setting advisory. x/net's and
    # grpc-go's clients refuse such a request themselves.
    it "refuses a request head over the peer's header list limit" do
      peer = client
      size = request.sum { |name, value| name.bytesize + value.bytesize + 32 }
      peer.settings(6 => size)
      stream = peer.model.reserve
      expect { peer.model.commit_headers(stream, [*request, ["", ""]]) }.to raise_error(ArgumentError)
      expect { peer.model.commit_headers(stream, [*request, %w[a b]]) }.to raise_error(ArgumentError, /limit/)
      expect(peer.model.commit_headers(stream, request).stream_id).to eq(1)
    end

    it "splits a field block over the peer's frame size into CONTINUATIONs" do
      peer = server
      fields = ok + Array.new(5) { |index| ["x-#{index}", index.to_s * 9_000] }
      frame = peer.model.commit_headers(peer.headers(1), fields)
      expect(frame).to be_continued
      frames = []
      fragment = frame
      while fragment
        frames << [fragment.length, fragment.end_headers?]
        fragment = fragment.continuation
      end
      expect(frames.map(&:first)).to all(be <= 16_384)
      expect(frames.map(&:last)).to eq([*[false] * (frames.size - 1), true])
      expect(peer.write(frame)).to eq([:headers, 1, fields, false])
    end
  end

  describe "a rejected request" do
    malformed = [%w[:method GET]]
    extended = [%w[:method CONNECT], *request.drop(1), %w[:protocol websocket]]
    over_limit = [*request, *big]
    reply = [%w[:status 400], %w[x-indexed marker]]

    {
      malformed: [malformed, codes::PROTOCOL_ERROR, codes::PROTOCOL_ERROR],
      extended_connect: [extended, codes::PROTOCOL_ERROR, codes::PROTOCOL_ERROR],
      header_list_size: [over_limit, codes::ENHANCE_YOUR_CALM, codes::NO_ERROR]
    }.each do |reason, (fields, without, with)|
      it "resets #{reason} with the code for no reply, or replies first" do
        peer = server(settings: small)
        peer.headers(1, fields)
        peer.headers(3, fields, end_stream: true)
        expect(peer.take_events.map { |name, rejection| [name, rejection.reason] }).to eq([[:reject, reason]] * 2)
        expect(peer.drain).to eq([[:rst_stream, 1, without], [:rst_stream, 3, without]])

        peer.sink.handlers[:reject] = ->(_) { reply }
        peer.headers(5, fields)
        peer.headers(7, fields, end_stream: true)
        # A request that had ended closes normally.
        expect(peer.drain).to eq([[:headers, 5, reply, true], [:rst_stream, 5, with], [:headers, 7, reply, true]])
        expect(peer.model.stream_count).to eq(0)
        expect_open(peer)
      end
    end

    it "gives the rejection the fields within the limit" do
      peer = server(settings: small)
      peer.headers(1, over_limit)
      rejection = peer.events(:reject).first.last
      expect(rejection.headers).to eq(over_limit.first(5))
      expect(rejection.headers).to be_exceeded
    end

    it "remembers a completed rejection as ended by both sides, and another as reset" do
      peer = server
      peer.sink.handlers[:reject] = ->(_) { reply }
      peer.headers(1, malformed)
      peer.headers(3, malformed, end_stream: true)
      peer.drain
      [1, 3].each { |id| peer.data(id, "x") }
      expect_resets(peer, [3, codes::STREAM_CLOSED])
    end

    it "drops the reply and the reset once the peer reset the stream" do
      peer = server
      peer.sink.handlers[:reject] = ->(_) { reply }
      peer.headers(1, malformed)
      peer.rst_stream(1)
      expect(peer.drain).to eq([])
      expect(peer.model.settled).to eq(peer.model.queued)
    end

    [[%w[:status 100]], [*ok, %w[connection close]], [*ok, %w[content-length 5]], [%w[x y]]].each do |invalid|
      it "raises for the invalid reply #{invalid.inspect} with the model still consistent" do
        peer = server
        peer.sink.handlers[:reject] = ->(_) { invalid }
        expect { peer.headers(1, malformed) }.to raise_error(ArgumentError, /reply/)
        expect([peer.model.state, peer.drain, peer.model.stream_count]).to eq([:open, [], 0])
        peer.data(1, "late")
        expect(peer.headers(3).state).to eq(:open)
      end
    end

    it "accepts a content-length in the reply to a HEAD request" do
      peer = server
      peer.sink.handlers[:reject] = ->(_) { [*reply, length[5]] }
      peer.headers(1, [%w[:method HEAD]], end_stream: true)
      expect(peer.drain).to eq([[:headers, 1, [*reply, length[5]], true]])
    end
  end

  it "resets trailers and response heads over our header list limit with ENHANCE_YOUR_CALM" do
    peer, stream = open_stream(:server, settings: small)
    peer.headers(1, big, end_stream: true)
    expect([stream.trailers, stream.outcome.code]).to eq([nil, codes::ENHANCE_YOUR_CALM])
    expect_resets(peer, [1, codes::ENHANCE_YOUR_CALM])

    peer = client(settings: small)
    stream = peer.request
    peer.headers(1, [*ok, *big])
    expect([stream.headers, stream.outcome.code]).to eq([nil, codes::ENHANCE_YOUR_CALM])
    expect_resets(peer, [1, codes::ENHANCE_YOUR_CALM])
    expect_open(peer)
  end

  describe "an early response (section 8.1)" do
    it "completes the client's stream, and the server's later NO_ERROR reset keeps it" do
      peer = client
      stream = peer.request
      peer.headers(1, ok, end_stream: true)
      expect([stream.state, stream.outcome.result, stream.outcome.early?]).to eq([:half_closed_remote, :complete, true])
      expect(peer.write(peer.model.commit_data(stream, "more"))).to eq([:data, 1, "more", false])
      peer.take_events
      peer.rst_stream(1, codes::NO_ERROR)
      expect([stream.state, stream.outcome.result, stream.outcome.error]).to eq([:closed, :complete, nil])
      expect(peer.take_events).to eq([[:stream_reset, 1, 0], [:stream_closed, 1]])
    end

    it "lets the server reset the rest of the request and stay complete" do
      peer = server
      stream = peer.headers(1)
      peer.model.commit_headers(stream, ok, end_stream: true)
      expect([stream.outcome.result, stream.outcome.early?]).to eq([:complete, true])
      expect(peer.model.reset(stream, codes::NO_ERROR)).to be(true)
      expect(stream.outcome.result).to eq(:complete)
      expect_resets(peer, [1, codes::NO_ERROR])
    end

    it "is not early when the request ended first" do
      peer = server
      stream = peer.headers(1, end_stream: true)
      peer.model.commit_headers(stream, ok, end_stream: true)
      expect([stream.outcome.result, stream.outcome.early?, stream.state]).to eq([:complete, false, :closed])
    end
  end
end

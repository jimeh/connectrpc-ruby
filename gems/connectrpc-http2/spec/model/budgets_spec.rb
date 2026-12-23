# frozen_string_literal: true

# What ends a connection whose client makes a server work for nothing: resets of
# requests that nobody accepted yet, and streams it breaks the protocol on.
RSpec.describe ConnectRPC::HTTP2::Model::Connection, "budgets" do
  codes = ConnectRPC::HTTP2::ErrorCode
  request = ModelPeer::REQUEST

  def limits(**) = ConnectRPC::HTTP2::Limits.new(**)

  # Opens and resets `count` streams with new ids. The block, if any, gets each
  # stream before its reset. Returns the last id.
  def cancel(peer, count)
    count.times do
      @last = (@last || -1) + 2
      stream = peer.headers(@last)
      yield stream if block_given?
      peer.rst_stream(@last)
    end
    @last
  end

  def expect_budget_error(peer, message, debug)
    expect(peer.model.error).to have_attributes(code: 11, remote?: false, message: message)
    name, _, code, sent = peer.drain.last
    expect([name, code, sent, peer.model.frames_lost?]).to eq([:goaway, 11, debug, false])
    expect(peer.events(:ended)).to eq([[:ended, peer.model.error]])
  end

  describe "for early resets" do
    message = "Too many streams reset before they were accepted"

    { 100 => 1_000, 11 => 110, 10 => 100, 5 => 100, 1 => 100, nil => 1_000 }.each do |streams, limit|
      it "allows #{limit} with a stream limit of #{streams.inspect}, and applies one more before it ends" do
        peer = server(settings: local(max_concurrent_streams: streams))
        cancel(peer, limit)
        expect_open(peer)
        peer.take_events
        id = cancel(peer, 1)
        expect(peer.events(:stream_reset, :stream_closed, :ended).map(&:first))
          .to eq(%i[stream_reset stream_closed ended])
        expect(peer.streams[id].outcome).to have_attributes(result: :peer_reset, code: codes::CANCEL)
        expect_budget_error(peer, message, "too_many_early_resets")
      end
    end

    it "takes one back for each stream that the application accepts, but none in advance" do
      peer = server(settings: local(max_concurrent_streams: 10))
      cancel(peer, 50) { |stream| peer.model.accept(stream) }
      cancel(peer, 100)
      cancel(peer, 40) { |stream| peer.model.accept(stream) }
      cancel(peer, 40)
      expect_open(peer)
      cancel(peer, 1)
      expect_budget_error(peer, message, "too_many_early_resets")
    end

    it "does not count resets of streams that were accepted, refused or complete" do
      peer = server(settings: local(max_concurrent_streams: 1))
      cancel(peer, 150) { |stream| peer.model.accept(stream) }
      peer.sink.handlers[:admit] = ->(_) { false }
      cancel(peer, 150) { peer.drain }
      peer.sink.handlers[:admit] = ->(stream) { peer.streams[stream.id] = stream }
      150.times do
        peer.headers(@last += 2, end_stream: true)
        peer.model.complete(peer.model.commit_headers(peer.streams[@last], ModelPeer::OK, end_stream: true))
        peer.rst_stream(@last)
      end
      expect_open(peer)
    end
  end

  describe "for stream errors" do
    message = "Too many stream errors"
    debug = "too_many_stream_errors"
    te = [*request, %w[te gzip]]
    protocol = [[:reset, codes::PROTOCOL_ERROR]]
    closed = [[:reset, codes::STREAM_CLOSED]]
    overflow = [[:reset, codes::FLOW_CONTROL_ERROR]]
    # No single field may pass the limit, which would be a compression error.
    oversized = Array.new(3) { |index| ["x-large-#{index}", "a" * 150] }

    # Each causes one error on `id`, and what the client gets for it.
    errors = {
      "trailers without END_STREAM" => [protocol, lambda do |peer, id|
        peer.headers(id)
        peer.headers(id, [%w[x-sum 1]])
      end],
      "content past its content-length" => [protocol, lambda do |peer, id|
        peer.headers(id, [*request, %w[content-length 1]])
        peer.data(id, "ab")
      end],
      "DATA after END_STREAM" => [closed, lambda do |peer, id|
        peer.headers(id, end_stream: true)
        peer.data(id, "x")
      end],
      "HEADERS after END_STREAM" => [closed, lambda do |peer, id|
        peer.headers(id, end_stream: true)
        peer.headers(id, [%w[x-sum 1]], end_stream: true)
      end],
      "DATA past the stream's window" => [overflow, lambda do |peer, id|
        peer.headers(id)
        peer.data(id, "x" * 11)
      end],
      "a WINDOW_UPDATE of 0" => [protocol, lambda do |peer, id|
        peer.headers(id)
        peer.window_update(id, 0)
      end],
      "a WINDOW_UPDATE that overflows" => [overflow, lambda do |peer, id|
        peer.headers(id)
        peer.window_update(id, 0x7fff_ffff)
      end],
      "a PRIORITY of the wrong size" => [[[:reset, codes::FRAME_SIZE_ERROR]], lambda do |peer, id|
        peer.headers(id)
        peer.raw(0x2, 0, id, "\0" * 4)
      end],
      "a malformed request" => [protocol, ->(peer, id) { peer.headers(id, te) }],
      "a malformed request that gets a response and a reset" => [[[:reply], *protocol], lambda do |peer, id|
        peer.sink.handlers[:reject] = ->(_) { [[":status", "400"]] }
        peer.headers(id, te)
      end],
      "a complete malformed request that gets a response" => [[[:reply]], lambda do |peer, id|
        peer.sink.handlers[:reject] = ->(_) { [[":status", "400"]] }
        peer.headers(id, te, end_stream: true)
      end],
      "an extended CONNECT" => [protocol, lambda do |peer, id|
        peer.headers(id, [%w[:method CONNECT], %w[:protocol websocket], *request.drop(1)])
      end],
      "a request over the stream limit" => [[[:reset, codes::REFUSED_STREAM]], lambda do |peer, id|
        peer.headers(id)
        peer.headers(id + 2)
        peer.rst_stream(id)
      end],
      "DATA on a skipped id" => [closed, lambda do |peer, id|
        peer.headers(id + 2)
        peer.data(id, "x")
        peer.rst_stream(id + 2)
      end],
      "DATA on a complete stream" => [closed, lambda do |peer, id|
        peer.headers(id, end_stream: true)
        peer.model.complete(peer.model.commit_headers(peer.streams[id], ModelPeer::OK, end_stream: true))
        2.times { peer.data(id, "x") }
      end]
    }

    def answers(peer)
      peer.drain.filter_map do |name, _, code|
        case name
        when :rst_stream then [:reset, code]
        when :headers then [:reply]
        when :goaway then [:goaway]
        end
      end
    end

    def strict(errors, streams: 1)
      server(settings: local(max_concurrent_streams: streams, initial_window_size: 10,
                             max_header_list_size: 400),
             limits: limits(stream_errors: errors))
    end

    errors.each do |name, (answer, error)|
      it "counts #{name} once, and answers it before the GOAWAY" do
        peer = strict(2)
        [1, 5].each do |id|
          error.call(peer, id)
          expect_open(peer)
          expect(answers(peer)).to eq(answer)
        end
        error.call(peer, 9)
        expect(peer.model.error).to have_attributes(code: 11, message: message)
        expect(answers(peer)).to eq([*answer, [:goaway]])
      end
    end

    it "says why in the GOAWAY" do
      peer = strict(1)
      [1, 3].each { |id| peer.headers(id, te) }
      expect_budget_error(peer, message, debug)
    end

    it "counts over the connection's life, 1,024 by default" do
      peer = server
      1_024.times do |index|
        peer.headers((4 * index) + 1, te)
        peer.model.accept(peer.headers((4 * index) + 3))
        peer.rst_stream((4 * index) + 3)
        peer.drain
      end
      expect_open(peer)
      peer.headers(4_097, te)
      expect_budget_error(peer, message, debug)
    end

    # Each is something a client may do, or that another bound covers.
    allowed = {
      "DATA after the client's own reset" => lambda do |peer, id|
        peer.headers(id)
        peer.rst_stream(id)
        peer.data(id, "x")
      end,
      "requests that the application does not admit" => lambda do |peer, id|
        peer.sink.handlers[:admit] = ->(_) { false }
        peer.headers(id)
      end,
      "resets by the application" => ->(peer, id) { peer.model.reset(peer.headers(id), codes::PROTOCOL_ERROR) },
      "requests over the header list limit" => ->(peer, id) { peer.headers(id, [*request, *oversized]) },
      "requests over the header list limit that get a response" => lambda do |peer, id|
        peer.sink.handlers[:reject] = ->(_) { [[":status", "431"]] }
        peer.headers(id, [*request, *oversized])
      end,
      "trailers over the header list limit" => lambda do |peer, id|
        peer.headers(id)
        peer.headers(id, oversized, end_stream: true)
      end
    }

    allowed.each do |name, act|
      it "does not count #{name}" do
        peer = strict(1)
        2.times do |round|
          act.call(peer, (4 * round) + 1)
          expect(peer.drain).not_to be_empty
        end
        act.call(peer, 9)
        expect_open(peer)
      end
    end

    it "does not count requests that a drain refuses, also past the stream limit" do
      peer = strict(1)
      peer.headers(1)
      peer.model.goaway
      5.times { |index| peer.headers((2 * index) + 3) }
      expect([peer.model.state, peer.model.error]).to eq([:draining, nil])
      expect(peer.drain.count { |name, *| name == :rst_stream }).to eq(5)
    end

    it "does not count requests past a stream limit that the client may not know yet" do
      peer = server(settings: local(max_concurrent_streams: 1), limits: limits(stream_errors: 1), handshake: false)
      peer.settings
      peer.drain
      5.times { |index| peer.headers((2 * index) + 1) }
      expect_open(peer)
      expect(peer.drain.count { |name, *| name == :rst_stream }).to eq(4)
      peer.settings_ack
      peer.headers(11)
      expect_open(peer)
      peer.headers(13)
      expect_budget_error(peer, message, debug)
    end

    it "takes the larger stream limit while a lower one is not acknowledged" do
      peer = strict(1, streams: 2)
      peer.model.change_settings(local(max_concurrent_streams: 1))
      peer.drain
      peer.headers(1)
      [3, 5, 7].each do |id|
        peer.headers(id)
        expect_resets(peer, [id, codes::REFUSED_STREAM])
      end
      expect_open(peer)
      peer.settings_ack
      [9, 11].each { |id| peer.headers(id) }
      expect_budget_error(peer, message, debug)
    end

    # The client reset the stream before it could read the refusal, so to the
    # client the next one is within the limit.
    it "does not count a request that finds only an unwritten refusal in its place" do
      peer = strict(1)
      peer.sink.handlers[:admit] = ->(_) { false }
      5.times do |index|
        peer.headers((2 * index) + 1)
        peer.rst_stream((2 * index) + 1)
      end
      expect_open(peer)
      expect(peer.events(:admit).size).to eq(1)
    end
  end

  describe "when one is used up" do
    te = [*request, %w[te gzip]]

    it "finishes the frame first: the reset, the credit and then the GOAWAY, with every stream closed once" do
      peer = server(limits: limits(stream_errors: 1))
      peer.headers(1, te)
      peer.headers(3, [*request, %w[content-length 5]])
      peer.headers(5)
      peer.drain
      peer.take_events
      peer.data(3, "x" * 16_384)
      error = peer.model.error
      expect(peer.take_events).to eq([[:stream_closed, 3], [:stream_closed, 5], [:ended, error]])
      expect(peer.streams[3].outcome).to have_attributes(result: :local_reset, code: codes::PROTOCOL_ERROR)
      expect(peer.streams[5].outcome).to have_attributes(result: :connection_lost, error: error)
      expect(peer.drain).to eq([[:rst_stream, 3, codes::PROTOCOL_ERROR], [:window_update, 0, 16_384],
                                [:goaway, 5, codes::ENHANCE_YOUR_CALM, "too_many_stream_errors"]])
      expect(peer.model).not_to be_frames_lost
    end

    it "leaves the failure of a control queue that the same frame filled" do
      peer = server(limits: limits(stream_errors: 1, control_frames: 1))
      [1, 3].each { |id| peer.headers(id, te) }
      expect(peer.model.error).to have_attributes(code: 11, message: "Too many queued control frames")
      expect([peer.drain, peer.events(:ended).size]).to eq([[], 1])
    end
  end

  it "has none for a client" do
    peer = client(settings: local(max_concurrent_streams: 1), limits: limits(stream_errors: 1))
    150.times do
      [[%w[:status 200], %w[te gzip]], nil].each do |response|
        stream = peer.request
        response ? peer.headers(stream.id, response) : peer.rst_stream(stream.id)
        expect(stream).to be_closed
      end
      peer.drain
    end
    expect_open(peer)
  end

  # The engine pauses the reader after a large list.
  it "calls a list large only for a server" do
    list = [%w[:status 200], ["x-large", "a" * 200]]
    peer = client
    peer.headers(peer.request.id, list)
    expect(peer.model).not_to be_large_list(100)
    peer = server
    peer.headers(1, [*request, *list.drop(1)])
    expect(peer.model).to be_large_list(100)
  end
end

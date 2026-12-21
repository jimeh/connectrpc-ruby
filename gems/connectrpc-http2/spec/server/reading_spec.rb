# frozen_string_literal: true

RSpec.describe ConnectRPC::HTTP2::ServerConnection, "reading" do
  http2 = ConnectRPC::HTTP2
  codes = http2::ErrorCode

  describe "fairness" do
    # The whole flood is in the socket before the reader starts, so the reader
    # never waits. `gaps` counts the frames it applies between two turns of
    # another task.
    def gaps(flood, frames, transport: :tcp, handler: nil)
      reactor do |task|
        events = RuntimeHelpers::Events.new
        seen = 0
        pair = connect(transport, handshake: false, observer: events)
        pair.io.to_io.setsockopt(Socket::SOL_SOCKET, Socket::SO_RCVBUF, 1_000_000)
        client = task.async { pair.peer.handshake }
        pair.connection.handshake
        client.wait
        pair.peer.together { flood.call(pair.peer) }
        events.handlers[:frame_received] = lambda do |type, *|
          seen += 1 unless type == 4
          handler&.call
        end
        turns = []
        other = task.async do
          until seen >= frames || pair.connection.error
            turns << seen
            Async::Task.current.yield
          end
        end
        pair.connection.start
        other.wait
        expect([pair.connection.error, seen]).to eq([nil, frames])
        (turns + [seen]).each_cons(2).map { |before, after| after - before }
      end
    end

    priorities = ->(peer) { 2_000.times { peer.raw(0x2, 0, 1, "\0" * 5) } }

    it "lets other tasks run after 32 cheap frames" do
      # Time stands still, so only the count can end a turn.
      allow(http2::Timing::Monotonic).to receive(:now).and_return(0)
      expect(gaps(priorities, 2_000).max).to be_between(30, 32)
    end

    it "lets other tasks run after a millisecond of expensive frames" do
      stub_const("ConnectRPC::HTTP2::Engine::Reading::READS", 1_000_000)
      spin = lambda do
        limit = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 0.0004
        nil while Process.clock_gettime(Process::CLOCK_MONOTONIC) < limit
      end
      expect(gaps(priorities, 2_000, handler: spin).max).to be <= 4
    end

    it "counts the reads of a frame that comes in many TLS records" do
      stub_const("ConnectRPC::HTTP2::Engine::Reading::READS", 1_000_000)
      split = lambda do |peer|
        20.times do
          frame = [0, 8_192, 0xfe, 0, 1].pack("CnCCN") + ("x" * 8_192)
          frame.bytes.each_slice(16) { |slice| peer.io.write(slice.pack("C*")) }
        end
      end
      expect(gaps(split, 20, transport: :tls).max).to be <= 4
    end
  end

  describe "the end of the input" do
    it "is a clean end between two frames without a stream" do
      %i[tcp tls].each do |transport|
        reactor do
          events = RuntimeHelpers::Events.new
          pair = connect(transport, observer: events) { nil }
          pair.peer.close
          expect([pair.running.wait, events.named(:ended)]).to eq([nil, [[:ended, nil]]])
        end
      end
    end

    it "is a lost connection within a frame, or while a stream is open" do
      cuts = [
        ->(peer) { peer.bytes("\0\0") },
        ->(peer) { peer.bytes("\0\0\5\0\0\0\0\0\1x") },
        ->(peer) { peer.headers(1) }
      ]
      cuts.each do |cut|
        reactor do
          pair = connect(&:read)
          cut.call(pair.peer)
          pair.peer.close
          expect(pair.running.wait).to have_attributes(code: nil, remote?: false, cause: an_instance_of(EOFError))
        end
      end
    end

    it "is a lost connection after a reset, also during a blocked write" do
      reactor do
        pair = connect(peer_settings: { 4 => 1_000_000 }, buffer: 16_384)
        open_windows(pair)
        stream = open_stream(pair)
        writer = block_writer(pair, stream)
        pair.peer.abort
        expect { writer.wait }.to raise_error(http2::ConnectionError)
        expect(stream.wait).to have_attributes(result: :connection_lost)
        expect(pair.connection.error.cause).to be_a(SystemCallError)
      end
    end

    # `rest` lets the server end first, which it does once no stream is left.
    %i[close abort rest].product([false, true]).each do |ending, busy|
      it "is the peer's error after a GOAWAY with one, on #{ending} #{busy ? 'with' : 'without'} a stream" do
        reactor do
          events = RuntimeHelpers::Events.new
          pair = connect(observer: events, &:read)
          pair.peer.headers(1) if busy
          pair.peer.goaway(0, codes::ENHANCE_YOUR_CALM, "too many")
          pair.peer.data(1, "", end_stream: true) if busy && ending == :rest
          pair.peer.public_send(ending)
          expect(pair.running.wait).to have_attributes(code: codes::ENHANCE_YOUR_CALM, remote?: true)
          expect(events.named(:ended)).to eq([[:ended, pair.connection.error]])
          expect(pair.connection.goaway_received).to eq([0, codes::ENHANCE_YOUR_CALM, "too many"])
        end
      end
    end

    it "is no error after a GOAWAY without one" do
      %i[close abort rest].each do |ending|
        reactor do
          pair = connect { nil }
          pair.peer.goaway(0)
          pair.peer.public_send(ending)
          expect(pair.running.wait).to be_nil
        end
      end
    end
  end

  it "ends the connection when its task is cancelled inside a frame" do
    reactor do
      pair = connect
      stream = open_stream(pair)
      expect(pair.connection.tasks).to include(pair.connection.reader)
      pair.peer.bytes("\0\0\5\0\0\0\0\0\1x")
      pair.connection.reader.cancel
      expect { stream.read }.to raise_error(http2::ConnectionError)
      pair.connection.close(timeout: 0)
      expect(pair.connection.tasks).to eq([])
    end
  end

  it "fails the connection once when applying a frame raises" do
    reactor do
      pair = connect
      bug = NoMethodError.new("a bug")
      allow(http2::Fields).to receive(:request).and_raise(bug)
      pair.peer.headers(1)
      expect(pair.peer.take(:goaway)).to eq([[:goaway, 1, codes::INTERNAL_ERROR, ""]])
      expect(pair.connection.error).to have_attributes(code: codes::INTERNAL_ERROR, cause: bug)
    end
  end

  it "ignores unknown frame types between frames, and fails for one inside a header block" do
    reactor do
      pair = connect
      pair.peer.raw(0xfe, 0xff, 0, "x" * 100)
      stream = open_stream(pair)
      pair.peer.raw(0xfe, 0xff, 1, "x")
      pair.peer.data(1, "after")
      expect(stream.read).to eq("after")
      pair.peer.raw(0x1, 0, 3, pair.peer.block(PeerFrames::REQUEST))
      pair.peer.raw(0xfe, 0, 3, "x")
      expect(pair.peer.take(:goaway)).to eq([[:goaway, 1, codes::PROTOCOL_ERROR, ""]])
    end
  end

  it "ends without a GOAWAY when it owes the peer too many control frames" do
    reactor do |task|
      pair = connect(peer_settings: { 4 => 1_000_000 }, buffer: 16_384, limits: { control_frames: 8 })
      open_windows(pair)
      writer = block_writer(pair, open_stream(pair))
      flushed = task.async { pair.connection.flush }
      9.times { pair.peer.ping("12345678") }
      eventually("the error") { pair.connection.error }
      expect(pair.connection.error.code).to eq(codes::ENHANCE_YOUR_CALM)
      expect(flushed.wait).to be(true)
      task.async { pair.connection.close }
      expect(pair.peer.rest.map(&:first).uniq).to eq([:data])
      expect { writer.wait }.to raise_error(http2::ConnectionError)
    end
  end

  describe "a request that is reset before accept returned it" do
    it "leaves nothing behind" do
      reactor do
        events = RuntimeHelpers::Events.new
        admitted = []
        pair = connect(observer: events, admit: ->(stream) { admitted << stream })
        300.times do |index|
          pair.peer.headers((2 * index) + 1)
          pair.peer.rst_stream((2 * index) + 1)
        end
        pair.peer.headers(601, end_stream: true)
        eventually("every request") { admitted.size == 301 }
        stream = pair.connection.accept
        expect([stream.id, admitted.size, pair.connection.stream_count]).to eq([601, 301, 1])
        records = pair.connection.instance_variable_get(:@engine).model.instance_variable_get(:@records)
        expect(records.keys).to eq([601])
        stream.write_headers(PeerFrames::OK, end_stream: true)
        stream.close
        expect([records.size, events.named(:capacity_changed).last]).to eq([0, [:capacity_changed, 0]])
        expect(admitted.first.outcome.result).to eq(:peer_reset)
      end
    end
  end

  describe "input after an early response" do
    failures = {
      "a reset by the peer" => [->(pair, _) { pair.peer.rst_stream(1, 5) }, http2::StreamError, 5],
      "our own reset" => [->(_, stream) { stream.reset(9) }, http2::StreamError, 9],
      "the loss of the connection" => [->(pair, _) { pair.peer.close }, http2::ConnectionError, nil]
    }
    failures.each do |name, (failure, error, code)|
      it "is an error after #{name}, and the outcome stays" do
        reactor do |task|
          pair = connect
          stream = open_stream(pair)
          pair.peer.data(1, "dropped")
          stream.close_write
          pair.peer.ping("12345678")
          pair.peer.take(:ping_ack)
          blocked = task.async(finished: false) { 2.times { stream.read } }
          failure.call(pair, stream)
          expect { blocked.wait }.to raise_error(error) { |raised| expect(raised.code).to eq(code) }
          expect { stream.read }.to raise_error(error)
          expect { stream.trailers }.to raise_error(error)
          expect(stream.outcome).to have_attributes(result: :complete, early?: true, error: nil)
        end
      end
    end

    it "is kept once the request ended" do
      reactor do
        pair = connect
        stream = open_stream(pair)
        pair.peer.data(1, "kept")
        expect { stream.trailers }.to raise_error(http2::StateError)
        pair.peer.raw(0x1, 0x5, 1, pair.peer.block([%w[x-sum 1]]))
        pair.peer.ping("12345678")
        pair.peer.take(:ping_ack)
        stream.reset
        pair.connection.close(timeout: 0)
        expect([stream.trailers, stream.read, stream.read]).to eq([[%w[x-sum 1]], "kept", nil])
        stream.close
        expect { stream.read }.to raise_error(http2::StateError)
      end
    end

    it "is dropped when the reset comes before its end" do
      reactor do
        pair = connect
        stream = open_stream(pair)
        pair.peer.data(1, "dropped")
        pair.peer.rst_stream(1)
        expect(stream.wait).to have_attributes(result: :peer_reset, code: codes::CANCEL)
        expect { stream.read }.to raise_error(http2::StreamError)
      end
    end
  end

  describe "content that ends short of its content-length" do
    # Go's concession: x/net's server fails the body's read and resets nothing.
    { "DATA" => ->(peer) { peer.data(1, "", end_stream: true) },
      "trailers" => ->(peer) { peer.headers(1, [%w[x-sum 1]], end_stream: true) } }.each do |name, ending|
      it "raises from read after its content when #{name} end it, and the response still completes" do
        reactor do
          pair = connect
          stream = open_stream(pair, fields: [*PeerFrames::REQUEST, %w[content-length 10]])
          pair.peer.data(1, "abc")
          ending.call(pair.peer)
          # The PING's answer follows every frame the server wrote before it.
          pair.peer.ping("12345678")
          expect(pair.peer.take(:ping_ack)).to eq([[:ping_ack, "12345678"]])
          expect(stream.read).to eq("abc")
          message = "Content ended after 3 bytes, short of its content-length of 10"
          raised = nil
          expect { stream.read }.to raise_error(http2::ContentLengthError, message) { |error| raised = error }
          expect { stream.read }.to(raise_error { |error| expect(error).to be(raised) })
          expect { stream.trailers }.to(raise_error { |error| expect(error).to be(raised) })
          expect(raised).to have_attributes(declared: 10, received: 3)
          stream.write("rejected", end_stream: true)
          pair.peer.ping("12345678")
          expect(pair.peer.take(:ping_ack)).to eq([[:data, 1, "rejected", true], [:ping_ack, "12345678"]])
          expect(stream.wait).to have_attributes(result: :complete, early?: false, reset_written?: false)
        end
      end
    end
  end

  it "resets an unfinished stream on close: NO_ERROR after a complete response, or else CANCEL" do
    reactor do
      pair = connect
      stream = open_stream(pair)
      stream.close
      expect(pair.peer.take_one).to eq([:rst_stream, 1, codes::CANCEL])
      pair.peer.headers(3)
      stream = pair.connection.accept
      expect { stream.reset(codes::REFUSED_STREAM) }.to raise_error(ArgumentError)
      stream.write_headers(PeerFrames::OK, end_stream: true)
      2.times { stream.close }
      expect(Array.new(2) { pair.peer.take_one }).to eq([[:headers, 3, PeerFrames::OK, true],
                                                         [:rst_stream, 3, codes::NO_ERROR]])
      expect(stream.wait).to have_attributes(result: :complete, reset_written?: true)
      expect(stream.reset).to be(false)
    end
  end
end

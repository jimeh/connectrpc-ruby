# frozen_string_literal: true

require "stringio"

RSpec.describe ConnectRPC::HTTP2::ServerConnection, "transport" do
  http2 = ConnectRPC::HTTP2

  it "takes an IO::Stream, also one that already read the preface" do
    reactor do |task|
      server, client = sockets
      peer = SocketPeer.new(client)
      peer.together do
        peer.bytes(SocketPeer::PREFACE)
        peer.settings
        peer.headers(1, end_stream: true)
      end
      input = IO::Stream(server)
      expect(input.peek(3)).to eq("PRI")
      connection = described_class.new(input)
      running = task.async do
        connection.run { |stream| stream.write_headers(PeerFrames::OK, end_stream: true) }
      end
      expect(peer.take(:headers).last).to eq([:headers, 1, PeerFrames::OK, true])
      peer.close
      expect([running.wait, server.closed?]).to eq([nil, true])
    end
  end

  it "does nothing with the socket until the handshake" do
    reactor do
      server, client = sockets
      described_class.new(server)
      server.close
      expect(client.read).to eq("")
      client.close
    end
  end

  it "checks its arguments" do
    reactor do
      server, client = sockets
      expect { described_class.new(server, observer: Object.new) }.to raise_error(ArgumentError, /observer/)
      settings = http2::Settings.new
      expect { described_class.new(server, settings: settings) }.to raise_error(ArgumentError, /push/)
      [server, client].each(&:close)
      connection = connect.connection
      [-1, "1", Float::NAN].each do |timeout|
        expect { connection.flush(timeout: timeout) }.to raise_error(ArgumentError, /timeout/)
      end
      expect { connection.ping("short") }.to raise_error(ArgumentError, /PING/)
      expect { connection.goaway(-1) }.to raise_error(ArgumentError, /code/)
      expect { connection.abort(2**32) }.to raise_error(ArgumentError, /code/)
      expect { connection.run }.to raise_error(ArgumentError, /block/)
      expect(connection).to be_open
    end
  end

  it "flushes a TLS socket that was made from a buffered one" do
    reactor do |task|
      server, client = sockets
      server.sync = false
      server, client = encrypt(server, client, true)
      connection = described_class.new(server)
      peer = SocketPeer.new(client)
      handshake = task.async { connection.handshake }
      expect(peer.handshake.map(&:first)).to eq(%i[settings settings_ack])
      handshake.wait
      peer.close
      connection.close
    end
  end

  describe "closing TLS" do
    [true, false].each do |sync_close|
      it "leaves no descriptor with sync_close #{sync_close}, and says goodbye when no write was cut" do
        reactor do
          pair = connect(:tls, sync_close: sync_close)
          pair.connection.close(timeout: 0.01)
          expect(pair.io.to_io).to be_closed
          # Without close_notify this raises "unexpected eof".
          expect(pair.peer.io.read).not_to be_empty
        end
      end

      it "repeats no write that was cut, with sync_close #{sync_close}" do
        reactor do
          pair = connect(:tls, peer_settings: { 4 => 1_000_000 }, buffer: 16_384, sync_close: sync_close)
          open_windows(pair)
          writer = block_writer(pair, open_stream(pair))
          2.times { writer.cancel }
          eventually("the cancel") { writer.finished? }
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          pair.connection.close(timeout: 0)
          expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1
          expect([pair.io.to_io.closed?, pair.connection.tasks]).to eq([true, []])
          expect { pair.peer.io.read }.to raise_error(OpenSSL::SSL::SSLError, /unexpected eof/)
        end
      end
    end
  end

  it "leaves no task, descriptor or object behind, however a connection ends" do
    endings = {
      peer: ->(pair) { pair.peer.close },
      reset: ->(pair) { pair.peer.abort },
      close: ->(pair) { pair.connection.close(timeout: 0) },
      abort: ->(pair) { pair.connection.abort(2) },
      cut: ->(pair) { pair.peer.bytes("\0\0") && pair.peer.close },
      cancel: ->(pair) { pair.running.cancel },
      goaway: ->(pair) { pair.peer.goaway(0) && pair.peer.rest }
    }
    classes = [described_class, http2::ServerStream, http2::Model::Stream, Async::Task]
    count = lambda do
      3.times { GC.start }
      [Dir.children("/proc/self/fd").size, *classes.map { |type| ObjectSpace.each_object(type).count }]
    end
    round = lambda do |transport|
      endings.each_value do |ending|
        reactor do
          pair = connect(transport, limits: { frame_write_timeout: 30 }) do |stream|
            stream.write_headers(PeerFrames::OK)
            stream.write(stream.read.to_s, end_stream: true)
          end
          pair.peer.headers(1)
          pair.peer.data(1, "x", end_stream: true)
          pair.peer.body(1) if pair.peer.take(:headers)
          pair.peer.headers(3)
          pair.peer.take(:headers) unless ending.equal?(endings[:goaway])
          pair.peer.rst_stream(3) if ending.equal?(endings[:goaway])
          ending.call(pair)
          pair.peer.close
          pair.running.wait
        end
      end
    end
    %i[tcp tls].each do |transport|
      2.times { round.call(transport) }
      before = count.call
      10.times { round.call(transport) }
      # The machine stack can keep the last few objects alive.
      expect(count.call.zip(before).map { |after, start| after - start }).to all(be <= 5)
    end
  end
end

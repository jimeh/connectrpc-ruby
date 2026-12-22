# frozen_string_literal: true

RSpec.describe EngineProbe do
  any = { "role" => "both", "engine" => "any" }

  [
    ["no connection", any, [], "no server connection of ours served this example"],
    ["another engine", any, %w[upstream], "expected the owned engine, but upstream served a connection"],
    ["both engines", any, %w[owned upstream], "expected the owned engine, but upstream served a connection"],
    ["an unknown connection", any, ["owned", "unknown (Foo)"],
     "expected the owned engine, but unknown (Foo) served a connection"],
    ["the expected engine", any, %w[owned owned], nil],
    ["another engine in an upstream-only example", { **any, "engine" => "upstream" }, %w[upstream], nil],
    ["no connection in a client-only example", { **any, "role" => "client" }, [], nil],
    ["no connection in a file outside the inventory", nil, [], nil]
  ].each do |served, fields, names, problem|
    it "#{problem ? 'rejects' : 'accepts'} #{served} as evidence for the owned engine" do
      expect(described_class.mismatch(fields, names, "owned")).to eq(problem)
    end
  end

  it "counts a connection made late by an earlier example's thread for that example only" do
    earlier = described_class.start_record
    connecting = Thread::Queue.new
    thread = Thread.new do
      connecting.pop
      engine_server_stream(StringIO.new("".b))
    end
    running = described_class.start_record
    connecting << true
    thread.join
    expect([earlier.names, running.names]).to eq([[described_class.expected], []])
  end

  it "records a host's connection before it reads the preface, and a connection no engine made as unknown" do
    reactor do |task|
      host = ConnectRPC::Async::Host.new(server: server).start
      raw = IO::Endpoint.tcp("127.0.0.1", host.port).connect
      # This peer never writes, so the host's connection waits for its preface.
      wait_until(task, "the host's connection") { described_class.served.names.any? }
      expect(described_class.served.names).to eq([described_class.expected])
      described_class.served.connected(Object.new)
      expect(described_class.served.names).to eq([described_class.expected, "unknown (Object)"])
    ensure
      AsyncHelpers::INTERNAL.raw_close(raw)
      host&.close(grace: 0)
    end
  end

  # What makes the refusal of a late write evidence: before retirement, the
  # same writes start.
  it "yields from a late write on a connection that has not retired" do
    reactor do |task|
      stream = engine_server_stream(StringIO.new("".b))
      entered = []
      task.with_timeout(2) { engine_probe(stream.connection).late_write(stream) { entered << true } }
      expect(entered).to eq([true])
    ensure
      stream&.connection&.close
    end
  end

  # The engine answers a PING from its own control writer, and reads the
  # peer's frames, through the socket that the probe swapped in.
  it "puts a swapped socket under a host connection's control frames and reads" do
    reactor do |task|
      gate = FrameGate.new(nil, frame_type: Protocol::HTTP2::PingFrame::TYPE, flags: Protocol::HTTP2::ACKNOWLEDGEMENT)
      read = String.new
      gate.define_singleton_method(:read_nonblock) do |*arguments, **options|
        __getobj__.read_nonblock(*arguments, **options).tap { |bytes| read << bytes if bytes.is_a?(String) }
      end
      on_server_connection do |connection|
        gate.__setobj__(connection.resource.socket)
        engine_probe(connection).socket = gate
        gate.armed = true
      end
      host = ConnectRPC::Async::Host.new(server: server).start
      raw = IO::Endpoint.tcp("127.0.0.1", host.port).connect
      peer = Protocol::HTTP2::Framer.new(IO::Stream(raw))
      peer.write_connection_preface
      peer.write_frame(Protocol::HTTP2::SettingsFrame.new.tap { |settings| settings.pack([]) })
      ping = Protocol::HTTP2::PingFrame.new
      ping.pack("swapped!")
      peer.write_frame(ping)
      peer.flush
      task.with_timeout(2) { gate.started.dequeue }
      gate.release.enqueue(true)
      acknowledged = task.with_timeout(2) do
        loop do
          frame = peer.read_frame
          break frame if frame.is_a?(Protocol::HTTP2::PingFrame) && frame.acknowledgement?
        end
      end
      expect([acknowledged.unpack, gate.written?, read.include?("swapped!")]).to eq(["swapped!", true, true])
    ensure
      AsyncHelpers::INTERNAL.raw_close(raw) if raw
      host&.close(grace: 0)
    end
  end
end

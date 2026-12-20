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
end

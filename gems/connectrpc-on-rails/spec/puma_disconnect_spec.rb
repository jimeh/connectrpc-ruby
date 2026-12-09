# frozen_string_literal: true

require "puma"
require "puma/server"
require "socket"

# The spec application inserts ConnectRPC::Rack::PumaDisconnect at index 0 with
# a short interval, so its real poller thread observes the close.
RSpec.describe "Rails on Puma with ConnectRPC::Rack::PumaDisconnect" do
  let(:binding) { ConnectRPC::Bindings::GoogleProtobuf.new }
  let(:type) { Example::V1::EchoMessage }

  before do
    skip "Puma's predicate needs Linux TCP_INFO" unless RUBY_PLATFORM.include?("linux") &&
                                                        Socket.const_defined?(:TCP_INFO)
  end

  def take(queue, label)
    value = queue.pop(timeout: 5)
    raise "Timed out waiting for #{label}" if value.nil?

    value
  end

  def eventually(label, within: 5)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + within
    loop do
      met, observed = yield
      return observed if met
      if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        raise "Timed out waiting for #{label}; last observed: #{observed.inspect}"
      end

      sleep 0.001
    end
  end

  it "cancels a held controller RPC after its client closes and finishes it canceled" do
    sync = { entered: Thread::Queue.new, release: Thread::Queue.new }
    envs = Thread::Queue.new
    outcomes = Thread::Queue.new
    listened = Thread::Queue.new
    observer = Object.new
    observer.define_singleton_method(:start) { |_call| observer }
    observer.define_singleton_method(:processing_finished) { |outcome| outcomes << outcome.code }
    allow_any_instance_of(EchoController).to receive(:connect_instrumentation)
      .and_return(ConnectRPC::Instrumentation.new(subscribers: [observer]))
    app = lambda do |env|
      env["connectrpc.test.sync"] = sync
      envs << env
      RailsIntegration::APP.call(env)
    end
    server = Puma::Server.new(app, nil, min_threads: 0, max_threads: 2, log_writer: Puma::LogWriter.strings)
    port = server.add_tcp_listener("127.0.0.1", 0).addr[1]
    server.run

    client = TCPSocket.new("127.0.0.1", port)
    body = binding.encode(type.new(name: "puma"), type: type, codec: :proto)
    client.write("POST /example.v1.EchoService/Echo HTTP/1.1\r\nHost: www.example.com\r\n" \
                 "Content-Type: application/proto\r\nX-Case: concurrent\r\n" \
                 "Content-Length: #{body.bytesize}\r\n\r\n".b + body)
    env = take(envs, "the request env")
    name, context = take(sync[:entered], "the controller handler")
    expect(name).to eq("puma")
    expect(env["connectrpc.cancellation"]).not_to be_nil
    context.on_cancel { listened << :listener }
    expect(context).not_to be_cancelled

    client.close
    eventually("the poller thread's cancellation") { [context.cancelled?, context.cancellation_reason] }
    expect(context.cancellation_reason).to eq(:canceled)
    expect(take(listened, "the listener")).to eq(:listener)
    sync[:release] << true
    expect(take(outcomes, "the processing outcome")).to eq("canceled")
  ensure
    sync[:release].close
    client&.close unless client&.closed?
    server&.stop(true)
  end
end

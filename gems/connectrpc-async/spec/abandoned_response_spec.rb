# frozen_string_literal: true

# A handler that catches its cancel, or whose cleanup raises, can still produce a
# response after its connection has ended. Nobody reads that one (#422).
RSpec.describe "A response that nobody waits for any more" do
  let(:failure) { IOError.new("cleanup failed") }

  let(:rpc) do
    ConnectRPC::ServerStreamMethod.new(service: "test.Streams", name: "Watch", request_type: AsyncHelpers::MESSAGE,
                                       response_type: AsyncHelpers::MESSAGE)
  end

  def streaming_server(handler)
    ConnectRPC::Server.new(services: [ConnectRPC::Service.new(name: rpc.service, rpcs: [rpc])],
                           binding: ConnectRPC::Bindings::GoogleProtobuf.new, handlers: { rpc.path => handler })
  end

  def with_host(**)
    host = ConnectRPC::Async::Host.new(**).start
    yield host, "http://127.0.0.1:#{host.port}"
  ensure
    # One that still waits would hold up the host's own close.
    AsyncHelpers::INTERNAL.cancel(@handler) if @handler
    host&.close(grace: 0)
  end

  def resource(host) = host.instance_variable_get(:@session).instance_variable_get(:@resources).first

  # Records the end of a wait for a response.
  before do
    allow(AsyncHelpers::INTERNAL.const_get(:Publication)).to receive(:new).and_wrap_original do |constructor|
      constructor.call.tap do |publication|
        allow(publication).to receive(:response).and_wrap_original do |response|
          response.call
        ensure
          @abandoned = true
        end
      end
    end
  end

  # Waits for the cancel, and then until nothing waits for the response.
  def outlast_wait
    @handler = Async::Task.current
    Async::Condition.new.wait
  rescue Async::Cancel
    wait_until(Async::Task.current, "the end of the wait for the response") { @abandoned }
  end

  def watch(origin, name)
    transport = ConnectRPC::Async::Transport.new(origin: origin)
    core = ConnectRPC::Client.new(base_url: origin, transport: transport,
                                  binding: ConnectRPC::Bindings::GoogleProtobuf.new)
    names = []
    call = Async::Task.current.async(finished: false) do
      core.server_stream(rpc, AsyncHelpers::MESSAGE.new(name: name)) do |reader|
        reader.each { |message| names << message.name }
      end
      names
    rescue ConnectRPC::Error => e
      e
    end
    yield transport, call
  ensure
    transport&.close(grace: 0)
  end

  it "does not keep the connection's place when the client of a streaming RPC has disconnected" do
    reactor do |task|
      handler = lambda do |message, writer, _context|
        next writer.send_message(message) if message.name == "fresh"

        outlast_wait
        raise failure
      end
      with_host(server: streaming_server(handler), max_connections: 1) do |host, origin|
        watch(origin, "held") do |transport, _call|
          wait_until(task, "the handler") { @handler }
          ended = resource(host)
          transport.close(grace: 0)
          wait_until(task, "retirement") { ended.send(:retirement_completed?) }
        end
        watch(origin, "fresh") { |_transport, call| expect(task.with_timeout(2) { call.wait }).to eq(["fresh"]) }
      end
    end
  end

  it "has its body closed once if a fallback returns it, also when that close raises" do
    reactor do |task|
      closes = []
      body = Protocol::HTTP::Body::Buffered.new(["late"])
      body.define_singleton_method(:close) do |error = nil|
        closes << error
        raise IOError, "close failed"
      end
      fallback = lambda do |_request|
        outlast_wait
        Protocol::HTTP::Response[200, {}, body]
      end
      with_host(server: server, fallback: fallback) do |host, origin|
        raw = IO::Endpoint.tcp("127.0.0.1", URI(origin).port).connect
        client = Async::HTTP::Protocol::HTTP2.client(raw)
        request = task.async(finished: false) do
          client.call(Protocol::HTTP::Request["GET", "/held", {}, nil, scheme: "http", authority: "localhost"])
        rescue IOError, SystemCallError, Protocol::HTTP2::Error
          # The host ends the connection without a response.
          nil
        end
        wait_until(task, "the fallback") { @handler }
        closing = task.async(finished: false) { host.close(grace: 0) }
        wait_until(task, "the close") { closing.finished? }
        expect(closes).to contain_exactly(be_a(Async::Cancel))
      ensure
        request&.stop
        client&.close
      end
    end
  end
end

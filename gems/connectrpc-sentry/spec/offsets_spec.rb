# frozen_string_literal: true

RSpec.describe "Response start and request end offsets" do
  let(:start_key) { "connectrpc.response.start_offset" }
  let(:end_key) { "connectrpc.request.end_offset" }
  let(:log) { Thread::Queue.new }

  # Logs each role's offset events beside the Sentry subscriber, so span data
  # can be compared with the exact offset core delivered.
  let(:recorder) do
    events = log
    Object.new.tap do |subscriber|
      subscriber.define_singleton_method(:start) do |call|
        Object.new.tap do |observer|
          observer.define_singleton_method(:response_started) { |start| events << [call.role, :start, start.offset] }
          observer.define_singleton_method(:request_ended) { |ended| events << [call.role, :ended, ended.offset] }
        end
      end
    end
  end

  def recorded_offsets
    events = []
    events << log.pop until log.empty?
    events.group_by(&:first).transform_values { |entries| entries.to_h { |_, name, offset| [name, offset] } }
  end

  def collect_method
    @collect_method ||= ConnectRPC::ClientStreamMethod.new(service: "trace.Streams", name: "Collect",
                                                           request_type: MESSAGE, response_type: MESSAGE)
  end

  def caller_spans(name = "caller") = transactions.find { |event| event.transaction == name }.spans

  it "records both offsets on a client span and an owned server transaction of a client stream" do
    sentry(isolation: :fiber)
    instrumentation = bus(ConnectRPC::Sentry::Subscriber.new, recorder)
    handler = lambda do |reader, _context|
      names = []
      while (message = reader.receive)
        names << message.name
      end
      MESSAGE.new(name: names.join(","))
    end
    target = ConnectRPC::Server.new(
      services: [ConnectRPC::Service.new(name: "trace.Streams", rpcs: [collect_method])],
      handlers: { collect_method.path => handler }, binding: ConnectRPC::Bindings::GoogleProtobuf.new,
      instrumentation: instrumentation
    )
    reactor do |task|
      host = ConnectRPC::Async::Host.new(server: target).start
      origin = "http://127.0.0.1:#{host.port}"
      transport = ConnectRPC::Async::Transport.new(origin: origin)
      core = ConnectRPC::Client.new(base_url: origin, transport: transport, instrumentation: instrumentation,
                                    binding: ConnectRPC::Bindings::GoogleProtobuf.new)
      caller = start_caller
      response = core.client_stream(collect_method) do |writer|
        %w[a b].each { |name| writer.send_message(MESSAGE.new(name: name)) }
      end
      expect(response.message.name).to eq("a,b")
      caller.finish
      wait_until(task, "the owned server transaction") { rpc_transactions("rpc.server").size == 1 }
      offsets = recorded_offsets
      client = caller_spans.find { |span| span[:op] == "rpc.client" }
      owned = rpc_transactions("rpc.server").first
      spans = { client: [client[:data], client[:timestamp] - client[:start_timestamp]],
                server: [trace_of(owned)[:data], owned.timestamp - owned.start_timestamp] }
      spans.each do |role, (data, duration)|
        expected = offsets.fetch(role)
        expect(data).to include(start_key => expected.fetch(:start), end_key => expected.fetch(:ended))
        [start_key, end_key].each { |key| expect(data[key]).to be_a(Float).and(be_between(0, duration)) }
      end
    ensure
      transport&.close(grace: 0)
      host&.close(grace: 0)
    end
  end

  it "records a start offset and no request end offset for Connect unary on either role" do
    instrumentation = bus(ConnectRPC::Sentry::Subscriber.new, recorder)
    caller = start_caller
    typed = in_process(echo_server(instrumentation: instrumentation), instrumentation: instrumentation)
    expect(typed.echo(MESSAGE.new(name: "unary")).message.name).to eq("unary")
    caller.finish
    offsets = recorded_offsets
    expect(offsets.transform_values(&:keys)).to eq(server: [:start], client: [:start])
    spans = caller_spans.to_h { |span| [span[:op], span] }
    expect(spans.keys).to contain_exactly("rpc.client", "rpc.server")
    { client: spans.fetch("rpc.client"), server: spans.fetch("rpc.server") }.each do |role, span|
      expect(span[:data][start_key]).to eq(offsets.fetch(role).fetch(:start))
      expect(span[:data]).not_to have_key(end_key)
    end
  end

  it "records no offset on an RPC span the application already finished" do
    instrumentation = bus(ConnectRPC::Sentry::Subscriber.new, recorder)
    caller = start_caller
    handler = lambda do |message, _|
      scope_span.finish
      message
    end
    typed = in_process(echo_server(instrumentation: instrumentation, echo: handler), instrumentation: instrumentation)
    expect(typed.echo(MESSAGE.new(name: "finished")).message.name).to eq("finished")
    caller.finish
    # Core fired the server's start after the handler returned.
    expect(recorded_offsets.fetch(:server).keys).to eq([:start])
    nested = caller_spans.find { |span| span[:op] == "rpc.server" }
    expect(nested[:data]).to include("rpc.status_code" => "OK")
    expect(nested[:data]).not_to have_key(start_key)
  end

  describe "on buffered gRPC-Web over Rack" do
    def web_app(instrumentation, middleware:)
      app = ConnectRPC::Rack.new(server: echo_server(instrumentation: instrumentation, protocol: :grpc_web,
                                                     status_codec: ConnectRPC::Bindings::GoogleProtobuf.new))
      return app unless middleware

      Rack::Builder.new.tap do |builder|
        builder.use Sentry::Rack::CaptureExceptions
        builder.run app
      end.to_app
    end

    def web_post(app, path)
      bytes = MESSAGE.new(name: "web").to_proto
      response = Rack::MockRequest.new(app).post(path, "CONTENT_TYPE" => "application/grpc-web+proto",
                                                       input: [0, bytes.bytesize].pack("CN") + bytes)
      expect(response.status).to eq(200)
    end

    it "records both offsets on a nested span whose head precedes processing_finished" do
      web_post(web_app(bus(ConnectRPC::Sentry::Subscriber.new, recorder), middleware: true), ECHO::ECHO.path)
      expected = recorded_offsets.fetch(:server)
      nested = transactions.first.spans.find { |span| span[:op] == "rpc.server" }
      expect(nested[:data]).to include(start_key => expected.fetch(:start), end_key => expected.fetch(:ended))
    end

    it "records no start offset on a nested span closed before a handler error's head" do
      web_post(web_app(bus(ConnectRPC::Sentry::Subscriber.new, recorder), middleware: true), ECHO::FAIL.path)
      expected = recorded_offsets.fetch(:server)
      # Core still committed the head, after processing_finished closed the nested span.
      expect(expected.keys).to contain_exactly(:start, :ended)
      nested = transactions.first.spans.find { |span| span[:op] == "rpc.server" }
      expect(nested[:data]).to include("rpc.status_code" => "INVALID_ARGUMENT", end_key => expected.fetch(:ended))
      expect(nested[:data]).not_to have_key(start_key)
    end

    it "records the start offset of a handler error's head on an owned transaction" do
      web_post(web_app(bus(ConnectRPC::Sentry::Subscriber.new, recorder), middleware: false), ECHO::FAIL.path)
      expected = recorded_offsets.fetch(:server)
      expect(trace_of(rpc_transactions.first)[:data]).to include(start_key => expected.fetch(:start),
                                                                 end_key => expected.fetch(:ended))
    end
  end
end

# frozen_string_literal: true

RSpec.describe "Response start and request end offsets" do
  let(:start_key) { "connectrpc.response.start_offset" }
  let(:end_key) { "connectrpc.request.end_offset" }
  let(:log) { Thread::Queue.new }

  # Logs each role's offset events beside the OTel subscriber, so a span's
  # attribute can be compared with the exact offset core delivered.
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
                                                           request_type: AsyncHelpers::MESSAGE,
                                                           response_type: AsyncHelpers::MESSAGE)
  end

  def by_kind(exporter) = rpc_spans(exporter).to_h { |span| [span.kind, span] }

  def duration(span) = (span.end_timestamp - span.start_timestamp) / 1e9

  it "records both offsets on client and server spans of a client stream over h2c" do
    _provider, exporter, bus = tracing(subscribers: [recorder])
    handler = lambda do |reader, _context|
      names = []
      while (message = reader.receive)
        names << message.name
      end
      AsyncHelpers::MESSAGE.new(name: names.join(","))
    end
    target = ConnectRPC::Server.new(
      services: [ConnectRPC::Service.new(name: "trace.Streams", rpcs: [collect_method])],
      handlers: { collect_method.path => handler }, binding: ConnectRPC::Bindings::GoogleProtobuf.new,
      instrumentation: bus
    )
    reactor do |task|
      host = ConnectRPC::Async::Host.new(server: target).start
      origin = "http://127.0.0.1:#{host.port}"
      transport = ConnectRPC::Async::Transport.new(origin: origin)
      core = ConnectRPC::Client.new(base_url: origin, transport: transport, instrumentation: bus,
                                    binding: ConnectRPC::Bindings::GoogleProtobuf.new)
      response = core.client_stream(collect_method) do |writer|
        %w[a b].each { |name| writer.send_message(AsyncHelpers::MESSAGE.new(name: name)) }
      end
      expect(response.message.name).to eq("a,b")
      wait_until(task, "client and server spans") { rpc_spans(exporter).size == 2 }
      offsets = recorded_offsets
      by_kind(exporter).each do |kind, span|
        expected = offsets.fetch(kind)
        expect(span.attributes).to include(start_key => expected.fetch(:start), end_key => expected.fetch(:ended))
        [start_key, end_key].each do |key|
          expect(span.attributes[key]).to be_a(Float).and(be_between(0, duration(span)))
        end
      end
    ensure
      transport&.close(grace: 0)
      host&.close(grace: 0)
    end
  end

  def unary_call(bus)
    core = ConnectRPC::Client.new(base_url: "https://example.invalid", instrumentation: bus,
                                  binding: ConnectRPC::Bindings::GoogleProtobuf.new,
                                  transport: ConnectRPC::Testing::Transport.new(server: server(instrumentation: bus)))
    expect(AsyncHelpers::ECHO::Client.new(client: core).echo(AsyncHelpers::MESSAGE.new(name: "unary"))
             .message.name).to eq("unary")
  end

  it "records a start offset and no request end offset for Connect unary on either role" do
    _provider, exporter, bus = tracing(subscribers: [recorder])
    unary_call(bus)
    offsets = recorded_offsets
    expect(offsets.transform_values(&:keys)).to eq(server: [:start], client: [:start])
    spans = by_kind(exporter)
    expect(spans.keys).to contain_exactly(:client, :server)
    spans.each do |kind, span|
      expect(span.attributes[start_key]).to eq(offsets.fetch(kind).fetch(:start))
      expect(span.attributes).not_to have_key(end_key)
    end
  end

  # The SDK keeps the first attributes set up to its count limit.
  it "drops the offsets before any other attribute when a span attribute count limit is reached" do
    _provider, uncapped, bus = tracing
    unary_call(bus)
    expected = by_kind(uncapped).fetch(:server).attributes.except(start_key, end_key)
    exporter = OpenTelemetry::SDK::Trace::Export::InMemorySpanExporter.new
    provider = OpenTelemetry::SDK::Trace::TracerProvider.new(
      span_limits: OpenTelemetry::SDK::Trace::SpanLimits.new(attribute_count_limit: expected.size)
    )
    provider.add_span_processor(OpenTelemetry::SDK::Trace::Export::SimpleSpanProcessor.new(exporter))
    subscriber = ConnectRPC::OTel::Subscriber.new(tracer_provider: provider)
    unary_call(ConnectRPC::Instrumentation.new(subscribers: [subscriber]))
    expect(by_kind(exporter).fetch(:server).attributes.keys).to match_array(expected.keys)
  end
end

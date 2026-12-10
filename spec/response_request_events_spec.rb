# frozen_string_literal: true

require "stringio"

# response_started and request_ended on both roles, against real Server entry
# points, a real Client over a loopback transport and real streaming Sessions.
RSpec.describe "Response start and request end lifecycle callbacks" do
  let(:binding) do
    Object.new.tap do |codec|
      codec.define_singleton_method(:encode) { |message, **| message.b }
      codec.define_singleton_method(:decode) { |bytes, **| bytes }
    end
  end
  let(:status_codec) do
    require "connectrpc/bindings/google_protobuf"
    ConnectRPC::Bindings::GoogleProtobuf.new
  end
  let(:events) { [] }
  let(:errors) { [] }
  let(:bus) { instrumentation(recorder(events)) }

  def instrumentation(*subscribers)
    ConnectRPC::Instrumentation.new(subscribers: subscribers, on_error: ->(error) { errors << error })
  end

  # Logs every callback per role; payload records stay in the log for type checks.
  def recorder(log)
    Object.new.tap do |subscriber|
      subscriber.define_singleton_method(:start) do |call|
        role = call.role
        log << [role, :start]
        Object.new.tap do |observer|
          observer.define_singleton_method(:response_started) { |start| log << [role, :response_started, start] }
          observer.define_singleton_method(:request_ended) { |ended| log << [role, :request_ended, ended] }
          observer.define_singleton_method(:message_received) { |bytes| log << [role, :received, bytes] }
          observer.define_singleton_method(:message_sent) { |bytes| log << [role, :sent, bytes] }
          observer.define_singleton_method(:processing_finished) { |_| log << [role, :processing] }
          observer.define_singleton_method(:finished) { |_| log << [role, :finished] }
        end
      end
    end
  end

  # One role's log, with each response start reduced to its HTTP status.
  def trace(role)
    events.select { |entry| entry.first == role }.map do |_, name, value|
      case name
      when :response_started then [name, value.http_status]
      when :received, :sent then [name, value]
      else [name]
      end
    end
  end

  def records(role, name) = events.select { |entry| entry.first(2) == [role, name] }.map(&:last)

  def declaration(kind = ConnectRPC::Method, **)
    kind.new(service: "events.Lifecycle", name: "Call", request_type: :request, response_type: :response, **)
  end

  def server(rpc, handler = ->(message, _) { message }, instrumentation: bus, **)
    ConnectRPC::Server.new(services: [ConnectRPC::Service.new(name: rpc.service, rpcs: [rpc])], binding: binding,
                           handlers: { rpc.path => handler }, instrumentation: instrumentation,
                           status_codec: status_codec, **)
  end

  def frame(bytes, flag = 0) = [flag, bytes.bytesize].pack("CN") + bytes

  # Native inputs take a timeout keyword.
  def input(bytes)
    StringIO.new(bytes).tap { |source| source.define_singleton_method(:read) { |length, **| super(length) } }
  end

  def output
    Object.new.tap do |sink|
      sink.define_singleton_method(:write) { |_, **| nil }
      sink.define_singleton_method(:finish) { |**| nil }
      sink.define_singleton_method(:abort) { nil }
    end
  end

  def loopback(target)
    Object.new.tap do |transport|
      transport.define_singleton_method(:call) do |request|
        target.call(path: request.url.path, http_method: request.http_method, headers: request.headers,
                    input: StringIO.new(request.body), query: request.url.query || "")
      end
    end
  end

  describe "Handle" do
    let(:observers) { [] }
    let(:handle) do
      subscribers = observers.map do |observer|
        Object.new.tap { |subscriber| subscriber.define_singleton_method(:start) { |_| observer } }
      end
      instrumentation(*subscribers).start(owner: self, role: :server, method: nil, carrier: {})
    end

    def observer(log, tag = nil, &on_start)
      Object.new.tap do |recording|
        recording.define_singleton_method(:response_started) do |start|
          log << [tag, :response_started, start]
          on_start&.call
        end
        recording.define_singleton_method(:request_ended) do |ended|
          log << [tag, :request_ended, ended]
          on_start&.call
        end
        recording.define_singleton_method(:finished) { |_| log << [tag, :finished] }
      end
    end

    def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    it "delivers frozen records whose offsets are measured from the handle's start" do
      log = []
      observers << observer(log)
      before_start = clock
      started = handle
      after_start = clock
      before_fire = clock
      started.response_started(503)
      started.request_ended
      after_fire = clock
      start = log.first.last
      ended = log.last.last
      expect(start).to be_a(ConnectRPC::Instrumentation::ResponseStart).and be_frozen
      expect(ended).to be_a(ConnectRPC::Instrumentation::RequestEnd).and be_frozen
      expect(start.http_status).to eq(503)
      [start.offset, ended.offset].each do |offset|
        expect(offset).to be_a(Float)
        expect(offset).to be >= 0
        expect(offset).to be_between(before_fire - after_start, after_fire - before_start)
      end
      expect(ended.offset).to be >= start.offset
    end

    it "fires each callback once when invoked repeatedly" do
      log = []
      observers << observer(log)
      2.times do
        handle.response_started(200)
        handle.request_ended
      end
      handle.response_started(500)
      expect(log.map { |entry| entry[1] }).to eq(%i[response_started request_ended])
      expect(log.first.last.http_status).to eq(200)
    end

    it "fires nothing once the handle has finished" do
      log = []
      observers << observer(log)
      handle.finish(delivery: :completed)
      handle.response_started(200)
      handle.request_ended
      expect(log.map { |entry| entry[1] }).to eq([:finished])
    end

    %i[response_started request_ended].each do |name|
      it "starts no #{name} delivery after another fiber finished the handle mid-fan-out" do
        log = []
        observers << observer(log, :first) { Fiber.yield }
        observers << observer(log, :second)
        firing = Fiber.new do
          name == :response_started ? handle.response_started(200) : handle.request_ended
          log << [nil, :returned]
        end
        firing.resume
        expect(log.map { |entry| entry.first(2) }).to eq([[:first, name]])
        handle.finish(delivery: :completed)
        firing.resume
        expect(firing.alive?).to be(false)
        expect(log.map { |entry| entry.first(2) }).to eq([[:first, name], %i[first finished], %i[second finished],
                                                          [nil, :returned]])
      end
    end
  end

  describe "observer isolation" do
    it "keeps the RPC and sibling observers unchanged when a callback raises or is missing" do
      failing = Object.new
      failing.define_singleton_method(:start) do |_|
        Object.new.tap do |observer|
          observer.define_singleton_method(:response_started) { |_| raise "started boom" }
          observer.define_singleton_method(:request_ended) { |_| raise "ended boom" }
        end
      end
      completions = []
      plain = Object.new
      plain.define_singleton_method(:start) do |_|
        Object.new.tap { |observer| observer.define_singleton_method(:finished) { |done| completions << done } }
      end
      rpc = declaration(ConnectRPC::ClientStreamMethod)
      handler = lambda do |reader, _|
        received = []
        while (message = reader.receive)
          received << message
        end
        received.join("+")
      end
      target = server(rpc, handler, instrumentation: instrumentation(failing, recorder(events), plain))
      written = +"".b
      sink = output
      sink.define_singleton_method(:write) { |bytes, **| written << bytes }
      target.call_stream(path: rpc.path, http_method: "POST",
                         headers: { "content-type" => ["application/connect+proto"] },
                         input: input(frame("a") + frame("b")), output: sink, publish: ->(_) {}, http2: true)
      expect(written).to start_with(frame("a+b"))
      expect(errors.map(&:message)).to eq(["ended boom", "started boom"])
      expect(trace(:server)).to eq([[:start], [:received, 1], [:received, 1], [:request_ended],
                                    [:response_started, 200], [:sent, 3], [:processing], [:finished]])
      expect(completions.map { |done| done.outcome.code }).to eq(["OK"])
    end
  end

  describe "Connect unary" do
    [false, true].each do |get|
      it "starts each role's response once, ahead of its message, for a #{get ? 'GET' : 'POST'} success" do
        rpc = declaration(idempotency: get ? :no_side_effects : :unknown)
        target = server(rpc, ->(message, _) { "#{message}!" })
        client = ConnectRPC::Client.new(base_url: "https://example.invalid", binding: binding, use_get: get,
                                        transport: loopback(target), instrumentation: bus)
        expect(client.call(rpc, "hi").message).to eq("hi!")
        expect(trace(:server)).to eq([[:start], [:received, 2], [:response_started, 200], [:sent, 3],
                                      [:processing], [:finished]])
        expect(trace(:client)).to eq([[:start], [:sent, 2], [:response_started, 200], [:received, 3],
                                      [:processing], [:finished]])
        [records(:server, :response_started), records(:client, :response_started)].flatten.each do |start|
          expect(start.offset).to be_a(Float).and be >= 0
        end
      end
    end

    it "starts an error response once on both roles" do
      rpc = declaration
      target = server(rpc, ->(*) { raise ConnectRPC::Error.new(:not_found, "missing") })
      client = ConnectRPC::Client.new(base_url: "https://example.invalid", binding: binding,
                                      transport: loopback(target), instrumentation: bus)
      expect { client.call(rpc, "hi") }.to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq("not_found") }
      expect(trace(:server)).to eq([[:start], [:received, 2], [:response_started, 404], [:processing], [:finished]])
      expect(trace(:client)).to eq([[:start], [:sent, 2], [:response_started, 404], [:processing], [:finished]])
    end

    [["POST", "text/plain", 415], ["PUT", "application/proto", 405]].each do |verb, media, status|
      it "starts a #{status} rejection response once" do
        rpc = declaration
        response = server(rpc).call(path: rpc.path, http_method: verb, headers: { "content-type" => [media] },
                                    input: StringIO.new("hi"))
        expect(response.status).to eq(status)
        expect(trace(:server)).to eq([[:start], [:response_started, status], [:processing], [:finished]])
      end
    end
  end

  describe "Connect streaming server" do
    def call_stream(rpc, handler, body, publish: ->(_) {})
      server(rpc, handler).call_stream(path: rpc.path, http_method: "POST",
                                       headers: { "content-type" => ["application/connect+proto"] },
                                       input: input(body), output: output, publish: publish, http2: true)
    end

    it "ends a server-streaming request at request_complete? before the response starts" do
      rpc = declaration(ConnectRPC::ServerStreamMethod)
      call_stream(rpc, lambda { |request, writer, _|
        writer.send_message(request)
        writer.send_message("#{request}!")
      }, frame("hi"))
      expect(trace(:server)).to eq([[:start], [:received, 2], [:request_ended], [:response_started, 200],
                                    [:sent, 2], [:sent, 3], [:processing], [:finished]])
    end

    it "ends a client-streaming request when the handler reads to EOF" do
      rpc = declaration(ConnectRPC::ClientStreamMethod)
      call_stream(rpc, lambda { |reader, _|
        count = 0
        count += 1 while reader.receive
        count.to_s
      }, frame("a") + frame("bc"))
      expect(trace(:server)).to eq([[:start], [:received, 1], [:received, 2], [:request_ended],
                                    [:response_started, 200], [:sent, 1], [:processing], [:finished]])
    end

    it "never ends a client-streaming request whose handler stops before EOF" do
      rpc = declaration(ConnectRPC::ClientStreamMethod)
      call_stream(rpc, ->(reader, _) { reader.receive }, frame("a") + frame("bc"))
      expect(trace(:server)).to eq([[:start], [:received, 1], [:response_started, 200], [:sent, 1],
                                    [:processing], [:finished]])
    end

    it "orders a bidi response start before its first send and the request end after its last receive" do
      rpc = declaration(ConnectRPC::BidiStreamMethod)
      call_stream(rpc, lambda { |duplex, _|
        while (message = duplex.receive)
          duplex.send_message(message * 2)
        end
      }, frame("a") + frame("bc"))
      expect(trace(:server)).to eq([[:start], [:received, 1], [:response_started, 200], [:sent, 2],
                                    [:received, 2], [:sent, 4], [:request_ended], [:processing], [:finished]])
    end

    it "starts the response after processing_finished for a handler error without a host hold" do
      rpc = declaration(ConnectRPC::BidiStreamMethod)
      call_stream(rpc, ->(*) { raise ConnectRPC::Error.new(:not_found, "missing") }, "")
      expect(trace(:server)).to eq([[:start], [:processing], [:response_started, 200], [:finished]])
    end

    # The call runs in its own fiber; the first observer suspends it inside
    # response_started, and the test's fiber then sends through the same call.
    it "marks the head published before an observer that yields lets another fiber send" do
      rpc = declaration(ConnectRPC::ServerStreamMethod)
      yielding = Object.new
      yielding.define_singleton_method(:start) do |_|
        Object.new.tap { |observer| observer.define_singleton_method(:response_started) { |_| Fiber.yield } }
      end
      writers = []
      written = +"".b
      sink = output
      sink.define_singleton_method(:write) { |bytes, **| written << bytes }
      handler = lambda do |request, writer, _|
        writers << writer
        writer.send_headers
        writer.send_message("#{request}!")
      end
      target = server(rpc, handler, instrumentation: instrumentation(yielding, recorder(events)))
      call = Fiber.new do
        target.call_stream(path: rpc.path, http_method: "POST",
                           headers: { "content-type" => ["application/connect+proto"] },
                           input: input(frame("hi")), output: sink, publish: ->(_) {}, http2: true)
      end
      call.resume
      expect(trace(:server)).to eq([[:start], [:received, 2], [:request_ended]])
      expect { writers.first.send_message("other") }.not_to raise_error
      call.resume
      expect(call.alive?).to be(false)
      expect(written).to start_with(frame("other") + frame("hi!"))
      # The suspended observer delayed the later one's response start past the other fiber's send.
      expect(trace(:server)).to eq([[:start], [:received, 2], [:request_ended], [:sent, 5], [:response_started, 200],
                                    [:sent, 3], [:processing], [:finished]])
      expect(errors).to be_empty
    end

    it "starts nothing when the host publisher raises" do
      rpc = declaration(ConnectRPC::ServerStreamMethod)
      expect do
        call_stream(rpc, ->(request, writer, _) { writer.send_message(request) }, frame("hi"),
                    publish: ->(_) { raise IOError, "reset" })
      end.to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq("internal") }
      expect(trace(:server)).to eq([[:start], [:received, 2], [:request_ended], [:processing], [:finished]])
    end
  end

  describe "gRPC server" do
    def call_grpc(rpc, handler, body, publish: ->(_) {})
      server(rpc, handler, protocol: :grpc).call_grpc(path: rpc.path, http_method: "POST",
                                                      headers: { "content-type" => ["application/grpc"] },
                                                      input: input(body), output: output, publish: publish,
                                                      http2: true)
    end

    it "ends a unary request at request_complete? and starts the response before the reply" do
      call_grpc(declaration, ->(message, _) { message * 2 }, frame("hello"))
      expect(trace(:server)).to eq([[:start], [:received, 5], [:request_ended], [:response_started, 200],
                                    [:sent, 10], [:processing], [:finished]])
    end

    it "orders bidi events against each message" do
      rpc = declaration(ConnectRPC::BidiStreamMethod)
      call_grpc(rpc, lambda { |duplex, _|
        while (message = duplex.receive)
          duplex.send_message(message)
        end
      }, frame("a") + frame("bc"))
      expect(trace(:server)).to eq([[:start], [:received, 1], [:response_started, 200], [:sent, 1],
                                    [:received, 2], [:sent, 2], [:request_ended], [:processing], [:finished]])
    end

    { "unary" => ConnectRPC::Method, "server-streaming" => ConnectRPC::ServerStreamMethod }.each do |shape, kind|
      it "starts nothing for a #{shape} call when the host publisher raises" do
        handler = kind == ConnectRPC::Method ? ->(message, _) { message } : ->(message, writer, _) { writer.send_message(message) }
        expect do
          call_grpc(declaration(kind), handler, frame("hi"), publish: ->(_) { raise IOError, "reset" })
        end.to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq("internal") }
        expect(trace(:server)).to eq([[:start], [:received, 2], [:request_ended], [:processing], [:finished]])
      end
    end
  end

  describe "gRPC-Web server" do
    def call_web(rpc, handler, publish: ->(_) {}, body: frame("hi"), **)
      server(rpc, handler, protocol: :grpc_web, **)
        .call_grpc_web(path: rpc.path, http_method: "POST", headers: { "content-type" => ["application/grpc-web"] },
                       input: input(body), output: output, publish: publish,
                       capabilities: %i[unary server_stream])
    end

    it "ends a buffered unary request at the tail check and starts the response before the reply" do
      rpc = declaration
      response = server(rpc, ->(message, _) { message * 2 }, protocol: :grpc_web)
                 .call(path: rpc.path, http_method: "POST", headers: { "content-type" => ["application/grpc-web"] },
                       input: StringIO.new(frame("hi")))
      expect(response.status).to eq(200)
      expect(trace(:server)).to eq([[:start], [:received, 2], [:request_ended], [:response_started, 200],
                                    [:sent, 4], [:processing], [:finished]])
    end

    it "ends a streamed request at the tail check and starts the response once" do
      statuses = []
      call_web(declaration(ConnectRPC::ServerStreamMethod), lambda { |request, writer, _|
        writer.send_message(request)
        writer.send_message(request)
      }, publish: ->(head) { statuses << head.status })
      expect(statuses).to eq([200])
      expect(trace(:server)).to eq([[:start], [:received, 2], [:request_ended], [:response_started, 200],
                                    [:sent, 2], [:sent, 2], [:processing], [:finished]])
    end

    it "starts only the fallback head of a head core rejected" do
      statuses = []
      call_web(declaration(ConnectRPC::ServerStreamMethod), lambda { |_, writer, context|
        context.response_metadata["x-large"] = ["x" * 70_000]
        writer.send_message("reply")
      }, publish: ->(head) { statuses << head.status })
      expect(statuses).to eq([200])
      expect(trace(:server)).to eq([[:start], [:received, 2], [:request_ended], [:processing],
                                    [:response_started, 200], [:finished]])
    end

    it "starts nothing when the host publisher raises" do
      rpc = declaration(ConnectRPC::ServerStreamMethod)
      reset = ->(_) { raise IOError, "reset" }
      expect do
        call_web(rpc, ->(request, writer, _) { writer.send_message(request) }, publish: reset)
      end.to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq("internal") }
      expect(trace(:server)).to eq([[:start], [:received, 2], [:request_ended], [:processing], [:finished]])
    end

    it "starts nothing when the host publisher raises for the fallback of a head core rejected" do
      attempts = []
      reset = lambda do |head|
        attempts << head.status
        raise IOError, "reset"
      end
      expect do
        call_web(declaration(ConnectRPC::ServerStreamMethod), lambda { |_, writer, context|
          context.response_metadata["x-large"] = ["x" * 70_000]
          writer.send_message("reply")
        }, publish: reset)
      end.to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq("resource_exhausted") }
      expect(attempts).to eq([200])
      expect(trace(:server)).to eq([[:start], [:received, 2], [:request_ended], [:processing], [:finished]])
    end

    # The tail check reads the surplus message's first byte, so the request never ends cleanly.
    it "ends no request whose tail check finds a second message" do
      rpc = declaration
      response = server(rpc, ->(message, _) { message }, protocol: :grpc_web)
                 .call(path: rpc.path, http_method: "POST", headers: { "content-type" => ["application/grpc-web"] },
                       input: StringIO.new(frame("hi") + frame("again")))
      expect(response.status).to eq(200)
      expect(response.body).to include("grpc-status: 12\r\ngrpc-message: Expected exactly one request\r\n")
      expect(trace(:server)).to eq([[:start], [:received, 2], [:processing], [:response_started, 200], [:finished]])
    end

    it "starts a preflight rejection with the status of the returned response" do
      rpc = declaration
      cors = ConnectRPC::GRPCWebCORS.new(origins: ["https://app.example"])
      response = server(rpc, protocol: :grpc_web, cors: cors)
                 .call(path: rpc.path, http_method: "PUT",
                       headers: { "content-type" => ["application/grpc-web"], "origin" => ["https://app.example"] },
                       input: StringIO.new(""))
      expect(response.status).to eq(405)
      expect(response.headers["access-control-allow-origin"]).to eq(["https://app.example"])
      expect(trace(:server)).to eq([[:start], [:response_started, 405], [:processing], [:finished]])
    end

    it "starts no lifecycle for a CORS preflight" do
      rpc = declaration
      cors = ConnectRPC::GRPCWebCORS.new(origins: ["https://app.example"])
      response = server(rpc, protocol: :grpc_web, cors: cors)
                 .call(path: rpc.path, http_method: "OPTIONS", input: StringIO.new(""),
                       headers: { "origin" => ["https://app.example"], "access-control-request-method" => ["POST"] })
      expect(response.status).to eq(204)
      expect(response.headers["access-control-allow-origin"]).to eq(["https://app.example"])
      expect(events).to be_empty
    end
  end

  # Without a handle, a unary head is still published before its reply.
  describe "without instrumentation" do
    it "still publishes a gRPC unary head" do
      rpc = declaration
      heads = []
      target = server(rpc, instrumentation: nil, protocol: :grpc)
      expect do
        target.call_grpc(path: rpc.path, http_method: "POST", headers: { "content-type" => ["application/grpc"] },
                         input: input(frame("hi")), output: output, publish: ->(head) { heads << head.status },
                         http2: true)
      end.not_to raise_error
      expect(heads).to eq([200])
    end

    it "still publishes a buffered gRPC-Web unary head" do
      rpc = declaration
      target = server(rpc, instrumentation: nil, protocol: :grpc_web)
      response = nil
      expect do
        response = target.call(path: rpc.path, http_method: "POST", input: StringIO.new(frame("hi")),
                               headers: { "content-type" => ["application/grpc-web"] })
      end.not_to raise_error
      expect([response.status, response.body]).to match([200, start_with(frame("hi"))])
    end
  end

  describe "native preflight rejections" do
    def start(target, rpc, media) = target.start_call(path: rpc.path, headers: { "content-type" => [media] })

    def reject(entry, rpc, verb:, media:, lifecycle:, **)
      entry.call(path: rpc.path, http_method: verb, headers: { "content-type" => [media] }, input: input(""),
                 output: output, publish: ->(_) { raise "unreached" }, lifecycle: lifecycle, **)
    end

    connect = "application/connect+proto"
    {
      "505 for an unsupported bidi stream" => [ConnectRPC::BidiStreamMethod, {}, 505,
                                               { verb: "POST", media: connect, capabilities: %i[server_stream] }],
      "415 for a server without Connect" => [ConnectRPC::ServerStreamMethod, { protocol: :grpc }, 415,
                                             { verb: "POST", media: connect, http2: true }],
      "405 for a GET stream" => [ConnectRPC::ServerStreamMethod, {}, 405,
                                 { verb: "GET", media: connect, http2: true }],
      "415 for an unknown stream media type" => [ConnectRPC::ServerStreamMethod, {}, 415,
                                                 { verb: "POST", media: "text/plain", http2: true }]
    }.each do |label, (kind, options, status, request)|
      it "starts call_stream's #{label} on the passed handle" do
        rpc = declaration(kind)
        target = server(rpc, ->(*) { raise "unreached" }, **options)
        lifecycle = start(target, rpc, request.fetch(:media))
        expect(reject(target.method(:call_stream), rpc, lifecycle: lifecycle, **request).status).to eq(status)
        lifecycle.finish(delivery: :completed)
        expect(trace(:server)).to eq([[:start], [:response_started, status], [:finished]])
      end
    end

    {
      "415 without HTTP/2" => [415, { verb: "POST", media: "application/grpc", http2: false }],
      "405 for a GET" => [405, { verb: "GET", media: "application/grpc", http2: true }],
      "415 for a non-gRPC media type" => [415, { verb: "POST", media: "text/plain", http2: true }]
    }.each do |label, (status, request)|
      it "starts call_grpc's #{label} on the passed handle" do
        rpc = declaration
        target = server(rpc, protocol: :grpc)
        lifecycle = start(target, rpc, request.fetch(:media))
        expect(reject(target.method(:call_grpc), rpc, lifecycle: lifecycle, **request).status).to eq(status)
        lifecycle.finish(delivery: :completed)
        expect(trace(:server)).to eq([[:start], [:response_started, status], [:finished]])
      end
    end

    it "starts nothing for a rejection without a passed handle" do
      rpc = declaration
      response = reject(server(rpc, protocol: :grpc).method(:call_grpc), rpc, verb: "GET", media: "application/grpc",
                                                                              lifecycle: nil, http2: true)
      expect(response.status).to eq(405)
      expect(events).to be_empty
    end
  end

  describe "streaming client" do
    # A scripted exchange; close_send and write behaviour can fail on demand.
    def exchange(head, body: "", trailers: { "grpc-status" => ["0"] }, write: ->(_) {}, close: -> {})
      reader = StringIO.new(body)
      Object.new.tap do |fake|
        fake.define_singleton_method(:response_head) { |**| head }
        fake.define_singleton_method(:response_trailers) { trailers }
        fake.define_singleton_method(:read) { |length, **| reader.read(length) }
        fake.define_singleton_method(:write) { |bytes| write.call(bytes) }
        fake.define_singleton_method(:close_send) { close.call }
        fake.define_singleton_method(:finish) { |**| nil }
        fake.define_singleton_method(:abort) { nil }
      end
    end

    def connect_head(status = 200, media = "application/connect+proto")
      ConnectRPC::StreamHead.new(status: status, headers: { "content-type" => [media] })
    end

    def grpc_head(status = 200, media = "application/grpc", end_stream: false, **fields)
      ConnectRPC::GRPCHead.new(status: status, end_stream: end_stream, headers: { "content-type" => [media], **fields })
    end

    def client(fake, protocol: :connect)
      transport = Object.new
      shapes = %i[unary server_stream client_stream bidi_stream]
      if protocol == :grpc
        transport.define_singleton_method(:grpc_capabilities) { shapes }
        transport.define_singleton_method(:open_grpc_stream) { |_, &work| work.call(fake) }
      else
        transport.define_singleton_method(:streaming_capabilities) { shapes - [:unary] }
        transport.define_singleton_method(:open_stream) { |_, &work| work.call(fake) }
      end
      ConnectRPC::Client.new(base_url: "https://example.invalid", protocol: protocol, binding: binding,
                             status_codec: status_codec, transport: transport, instrumentation: bus)
    end

    def drain(reader)
      nil while reader.receive
    end

    it "ends a Connect server-streaming request at its implicit close and starts the response lazily" do
      stream = client(exchange(connect_head, body: frame("one") + frame("{}", 2)))
      stream.server_stream(declaration(ConnectRPC::ServerStreamMethod), "hi") { |reader| drain(reader) }
      expect(trace(:client)).to eq([[:start], [:sent, 2], [:request_ended], [:response_started, 200],
                                    [:received, 3], [:processing], [:finished]])
    end

    [[503, "application/connect+proto", "unavailable"],
     [200, "application/json", "internal"]].each do |status, media, code|
      it "starts a Connect #{status} #{media} head before validating it" do
        stream = client(exchange(connect_head(status, media)))
        expect do
          stream.server_stream(declaration(ConnectRPC::ServerStreamMethod), "hi") { |reader| drain(reader) }
        end.to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq(code) }
        expect(trace(:client)).to eq([[:start], [:sent, 2], [:request_ended], [:response_started, status],
                                      [:processing], [:finished]])
      end
    end

    it "ends a client-streaming request once, at the application's explicit close" do
      stream = client(exchange(connect_head, body: frame("reply") + frame("{}", 2)))
      result = stream.client_stream(declaration(ConnectRPC::ClientStreamMethod)) do |writer|
        writer.send_message("a")
        writer.close_send
      end
      expect(result.message).to eq("reply")
      expect(trace(:client)).to eq([[:start], [:sent, 1], [:request_ended], [:response_started, 200],
                                    [:received, 5], [:processing], [:finished]])
    end

    it "ends a client-streaming request at core's close before the response" do
      stream = client(exchange(connect_head, body: frame("reply") + frame("{}", 2)))
      stream.client_stream(declaration(ConnectRPC::ClientStreamMethod)) { |writer| writer.send_message("a") }
      expect(trace(:client)).to eq([[:start], [:sent, 1], [:request_ended], [:response_started, 200],
                                    [:received, 5], [:processing], [:finished]])
    end

    it "ends a bidi request at the application's close, after its last send" do
      stream = client(exchange(connect_head, body: frame("x") + frame("{}", 2)))
      stream.bidi_stream(declaration(ConnectRPC::BidiStreamMethod)) do |duplex|
        duplex.send_message("a")
        duplex.send_message("bc")
        duplex.close_send
        drain(duplex)
      end
      expect(trace(:client)).to eq([[:start], [:sent, 1], [:sent, 2], [:request_ended], [:response_started, 200],
                                    [:received, 1], [:processing], [:finished]])
    end

    it "does not end the request for core's close after the response ended first" do
      stream = client(exchange(connect_head, body: frame("x") + frame("{}", 2)))
      stream.bidi_stream(declaration(ConnectRPC::BidiStreamMethod)) do |duplex|
        duplex.send_message("a")
        drain(duplex)
      end
      expect(trace(:client)).to eq([[:start], [:sent, 1], [:response_started, 200], [:received, 1],
                                    [:processing], [:finished]])
    end

    it "does not end the request when the close raises" do
      stream = client(exchange(connect_head, close: -> { raise IOError, "close failed" }))
      expect do
        stream.bidi_stream(declaration(ConnectRPC::BidiStreamMethod)) do |duplex|
          duplex.send_message("a")
          duplex.close_send
        end
      end.to raise_error(IOError, "close failed")
      expect(trace(:client)).to eq([[:start], [:sent, 1], [:processing], [:finished]])
    end

    it "ends the request at the close after a forgiven send failure" do
      failing = ->(_) { raise IOError, "write failed" }
      stream = client(exchange(connect_head, body: frame("one") + frame("{}", 2), write: failing))
      stream.server_stream(declaration(ConnectRPC::ServerStreamMethod), "hi") { |reader| drain(reader) }
      expect(trace(:client)).to eq([[:start], [:request_ended], [:response_started, 200], [:received, 3],
                                    [:processing], [:finished]])
    end

    it "ends the request at the application's close after an unforgiven send failure" do
      failing = ->(_) { raise IOError, "write failed" }
      stream = client(exchange(connect_head, body: frame("{}", 2), write: failing))
      stream.bidi_stream(declaration(ConnectRPC::BidiStreamMethod)) do |duplex|
        expect { duplex.send_message("a") }.to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq("unavailable") }
        duplex.close_send
        drain(duplex)
      end
      expect(trace(:client)).to eq([[:start], [:request_ended], [:response_started, 200], [:processing],
                                    [:finished]])
    end

    it "ends a gRPC unary request at its implicit close and starts the response before the reply" do
      stream = client(exchange(grpc_head, body: frame("reply")), protocol: :grpc)
      expect(stream.call(declaration, "question").message).to eq("reply")
      expect(trace(:client)).to eq([[:start], [:sent, 8], [:request_ended], [:response_started, 200],
                                    [:received, 5], [:processing], [:finished]])
    end

    it "ends a gRPC server-streaming request at its implicit close" do
      stream = client(exchange(grpc_head, body: frame("a") + frame("bc")), protocol: :grpc)
      stream.server_stream(declaration(ConnectRPC::ServerStreamMethod), "q") { |reader| drain(reader) }
      expect(trace(:client)).to eq([[:start], [:sent, 1], [:request_ended], [:response_started, 200],
                                    [:received, 1], [:received, 2], [:processing], [:finished]])
    end

    it "ends a gRPC bidi request at the application's close" do
      stream = client(exchange(grpc_head, body: frame("a")), protocol: :grpc)
      stream.bidi_stream(declaration(ConnectRPC::BidiStreamMethod)) do |duplex|
        duplex.send_message("q")
        duplex.close_send
        drain(duplex)
      end
      expect(trace(:client)).to eq([[:start], [:sent, 1], [:request_ended], [:response_started, 200],
                                    [:received, 1], [:processing], [:finished]])
    end

    it "starts a gRPC trailers-only head" do
      head = grpc_head(end_stream: true, "grpc-status" => ["5"], "grpc-message" => ["missing"])
      stream = client(exchange(head), protocol: :grpc)
      expect { stream.call(declaration, "q") }.to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq("not_found") }
      expect(trace(:client)).to eq([[:start], [:sent, 1], [:request_ended], [:response_started, 200],
                                    [:processing], [:finished]])
    end

    it "starts a gRPC head with a non-200 status and the wrong content type before validating it" do
      stream = client(exchange(grpc_head(503, "text/plain"), trailers: nil), protocol: :grpc)
      expect { stream.call(declaration, "q") }.to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq("unavailable") }
      expect(trace(:client)).to eq([[:start], [:sent, 1], [:request_ended], [:response_started, 503],
                                    [:processing], [:finished]])
    end
  end
end

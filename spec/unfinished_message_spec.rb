# frozen_string_literal: true

require "json"
require "stringio"
require "connectrpc/bindings/google_protobuf"

# A response that fails inside a message has nothing after the part that was
# written: a client would take a status there for the rest of the message.
RSpec.describe "Unfinished response messages" do
  let(:binding) do
    messages = encoded
    Object.new.tap do |codec|
      codec.define_singleton_method(:encode) do |message, **|
        messages << message
        message.b
      end
      codec.define_singleton_method(:decode) { |bytes, **| bytes }
    end
  end
  let(:rpc) { declaration(ConnectRPC::ServerStreamMethod) }
  let(:media) do
    { connect: "application/connect+proto", grpc: "application/grpc", grpc_web: "application/grpc-web",
      grpc_web_text: "application/grpc-web-text" }
  end
  let(:reported) { [] }
  let(:encoded) { [] }
  let(:heads) { [] }
  let(:log) { [] }
  let(:hooks) { {} }
  # Two whole fragments, or for Web text three.
  let(:message) { "x" * 32_768 }

  # What core gives an output in one write.
  def fragment(protocol) = protocol == :grpc_web_text ? 12_288 : 16_384

  def declaration(kind)
    kind.new(service: "parts.Streams", name: "Run", request_type: :request, response_type: :response)
  end

  def frame(bytes, flags = 0) = [flags, bytes.bytesize].pack("CN") + bytes

  def outcomes = log.filter_map { |name, fact| fact if name == :processing_finished }
  def completions = log.filter_map { |name, fact| fact if name == :finished }

  # Logs each callback, and then runs the hook of its name.
  def instrumentation
    observer = Object.new
    %i[processing_finished response_started message_sent finished].each do |name|
      observer.define_singleton_method(name) { |fact| yield name, fact }
    end
    observer.define_singleton_method(:start) { |_| observer }
    ConnectRPC::Instrumentation.new(subscribers: [observer])
  end

  def server(protocol, &handler)
    enabled = protocol == :grpc_web_text ? :grpc_web : protocol
    bus = instrumentation do |name, fact|
      log << [name, fact]
      hooks[name]&.call
    end
    on_error = lambda do |error|
      reported << error
      hooks[:on_error]&.call
    end
    ConnectRPC::Server.new(services: [ConnectRPC::Service.new(name: rpc.service, rpcs: [rpc])], binding: binding,
                           status_codec: ConnectRPC::Bindings::GoogleProtobuf.new, protocol: enabled,
                           instrumentation: bus, on_error: on_error, handlers: { rpc.path => handler })
  end

  # Records what each write was given, and runs the block with its number, from
  # 0 for the first prefix, before it takes the bytes. `after` runs once it has.
  def output(written, atomic: nil, after: nil, &before)
    count = -1
    sink = Object.new
    sink.define_singleton_method(:write) do |bytes, **|
      index = count += 1
      before&.call(index)
      written << bytes.b
      after&.call(index)
      nil
    end
    sink.define_singleton_method(:finish) do |**fields|
      written << fields
      nil
    end
    sink.define_singleton_method(:abort) do
      written << :abort
      nil
    end
    sink.define_singleton_method(:atomic_writes?) { atomic } unless atomic.nil?
    sink
  end

  def dispatch(target, protocol, sink, headers: {}, **)
    input = StringIO.new(protocol == :grpc_web_text ? [frame("request")].pack("m0") : frame("request"))
    input.define_singleton_method(:read) { |length, **| super(length) }
    arguments = { path: rpc.path, http_method: "POST", input: input, output: sink,
                  publish: ->(head) { heads << head },
                  headers: { "content-type" => [media.fetch(protocol)] }.merge(headers), ** }
    case protocol
    when :connect then target.call_stream(**arguments, http2: true)
    when :grpc then target.call_grpc(**arguments, http2: true)
    else target.call_grpc_web(**arguments, capabilities: %i[unary server_stream])
    end
  end

  # The bytes that the output took, without Web text's base64.
  def body(written, protocol)
    bytes = written.grep(String)
    bytes = bytes.map { |chunk| chunk.unpack1("m0") } if protocol == :grpc_web_text
    bytes.join
  end

  def statuses(written) = written.grep(Hash)

  # The code of the status after `message`, in the terms of the protocol.
  def status_after(written, message, protocol)
    terminal = body(written, protocol).delete_prefix(frame(message))
    case protocol
    when :connect
      flags, length = terminal.unpack("CN")
      expect([flags, length]).to eq([2, terminal.bytesize - 5])
      JSON.parse(terminal.byteslice(5..)).dig("error", "code")
    when :grpc
      expect(terminal).to be_empty
      statuses(written).first.fetch(:headers).fetch("grpc-status")
    else
      expect(terminal).to be_empty
      bytes = statuses(written).first.fetch(:terminal)
      bytes = bytes.unpack1("m0") if protocol == :grpc_web_text
      bytes[/grpc-status: (\d+)\r$/, 1]
    end
  end

  # Core's deadline shares this clock, which only the spec moves.
  def stub_clock
    now = 0.0
    allow(Process).to receive(:clock_gettime).and_call_original
    allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { now }
    ->(seconds) { now += seconds }
  end

  def timeout(protocol) = protocol == :connect ? { "connect-timeout-ms" => ["300"] } : { "grpc-timeout" => ["300m"] }

  def code(expected) = raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq(expected) }

  %i[connect grpc grpc_web grpc_web_text].each do |protocol|
    it "writes nothing after the part of a #{protocol} message that the deadline cuts off" do
      clock = stub_clock
      # The deadline passes while the output takes the first fragment.
      written = []
      sink = output(written, after: ->(index) { clock.call(1) if index == 1 })
      target = server(protocol) do |_, writer, context|
        context.response_trailers["x-trailer"] = ["dropped"]
        writer.send_message(message)
      end
      expect { dispatch(target, protocol, sink, headers: timeout(protocol)) }.to code("deadline_exceeded")
      expect(body(written, protocol)).to eq(frame(message).byteslice(0, 5 + fragment(protocol)))
      expect(statuses(written)).to be_empty
      expect(log.map(&:first)).to eq(%i[response_started processing_finished finished])
      expect(outcomes.map { |outcome| [outcome.code, outcome.normalized_error.code, outcome.response_trailers] })
        .to eq([["deadline_exceeded", "deadline_exceeded", {}]])
      expect(reported).to be_empty
    end

    # A host must not have to split what it is given.
    it "gives the output a #{protocol} message in writes of up to 16 KiB" do
      written = []
      target = server(protocol) { |_, writer, _| writer.send_message(message) }
      expect(dispatch(target, protocol, output(written))).to be_nil
      expect(body(written, protocol)).to start_with(frame(message))
      expect(written.grep(String).map(&:bytesize).max).to eq(16_384)
    end

    # A prefix counts as begun, as the output may have taken bytes of it.
    { "prefix" => 0, "last fragment" => protocol == :grpc_web_text ? 3 : 2 }.each do |part, failing|
      it "writes nothing after the write of a #{protocol} message's #{part} fails" do
        written = []
        sink = output(written) { |index| raise IOError, "peer is gone" if index == failing }
        target = server(protocol) { |_, writer, _| writer.send_message(message) }
        expect { dispatch(target, protocol, sink) }.to code("unavailable")
        expect(written.grep(String).size).to eq(failing)
        expect(statuses(written)).to be_empty
        expect(outcomes.map(&:code)).to eq(["unavailable"])
      end
    end

    it "writes nothing where a #{protocol} status could fill the rest of a message" do
      written = []
      sink = output(written) { |index| raise IOError, "peer is gone" if index == 1 }
      target = server(protocol) { |_, writer, _| writer.send_message("tiny") }
      expect { dispatch(target, protocol, sink) }.to code("unavailable")
      expect(body(written, protocol)).to eq(frame("tiny").byteslice(0, 5))
      expect(statuses(written)).to be_empty
    end

    it "still ends with a #{protocol} status when an atomic output takes none of a message's prefix" do
      written = []
      sink = output(written, atomic: true) { |index| raise IOError, "peer is gone" if index == 2 }
      target = server(protocol) { |_, writer, _| 2.times { writer.send_message("whole") } }
      expect(dispatch(target, protocol, sink)).to be_nil
      expect(body(written, protocol)).to start_with(frame("whole"))
      expect(status_after(written, "whole", protocol))
        .to eq({ connect: "unavailable", grpc: ["14"] }.fetch(protocol, "14"))
      expect(outcomes.map(&:code)).to eq(["unavailable"])
      expect(written.size).to eq(protocol == :connect ? 4 : 3)
    end

    { processing_finished: false, response_started: false, on_error: true }.each do |hook, fails|
      it "writes no #{protocol} message that #{hook} sends after the handler #{fails ? 'failed' : 'returned'}" do
        kept = nil
        rejected = []
        published = nil
        hooks[hook] = lambda do
          published = heads.size
          kept.send_message("late")
        rescue StandardError => e
          rejected << e.class
          published = heads.size - published
        end
        written = []
        target = server(protocol) do |_, writer, _|
          kept = writer
          raise "handler failed" if fails
        end
        expect(dispatch(target, protocol, output(written))).to be_nil
        expect(rejected).to eq([ConnectRPC::StreamStateError])
        expect(body(written, protocol)).not_to include("late")
        expect([encoded, published, heads.size]).to eq([[], 0, 1])
      end
    end
  end

  # A host's cancellation may yield when core asks it, first once the handler is done.
  %i[connect grpc grpc_web].each do |protocol|
    it "writes no #{protocol} message that another fiber sends before the call ends" do
      done = false
      source = ConnectRPC::CancellationSource.new.token
      allow(source).to receive(:reason).and_wrap_original do |reason|
        if done
          done = false
          Fiber.yield
        end
        reason.call
      end
      kept = nil
      target = server(protocol) do |_, writer, _|
        kept = writer
        done = true
      end
      written = []
      call = Fiber.new { dispatch(target, protocol, output(written), cancellation: source) }
      call.resume
      expect(call).to be_alive
      expect { kept.send_message("late") }.to raise_error(ConnectRPC::StreamStateError)
      call.resume
      expect(call).not_to be_alive
      expect([encoded, heads.size]).to eq([[], 1])
      expect(body(written, protocol)).not_to include("late")
    end
  end

  # Connect alone writes its terminal into the body, in an envelope of its own.
  describe "whose Connect terminal cannot be written" do
    { "prefix" => 0, "content" => 1 }.each do |part, failing|
      [false, true].each do |fails|
        it "writes nothing after its #{part}, once the handler has #{fails ? 'failed' : 'returned'}" do
          written = []
          failure = ConnectRPC::Error.new(:unavailable, "peer is gone")
          sink = output(written) { |index| raise failure if index == failing }
          target = server(:connect) { raise ConnectRPC::Error.new(:data_loss, "handler's own") if fails }
          expect { dispatch(target, :connect, sink) }.to(raise_error { |error| expect(error).to equal(failure) })
          expect(written.size).to eq(failing)
          expect(completions.size).to eq(1)
          expect(outcomes.map(&:code)).to eq([fails ? "data_loss" : "unavailable"])
          expect(outcomes.first.error).to equal(failure) unless fails
        end
      end
    end
  end

  %i[grpc grpc_web].each do |protocol|
    it "records why a #{protocol} status could not be finished" do
      failure = IOError.new("peer is gone")
      written = []
      sink = output(written)
      sink.define_singleton_method(:finish) { |**| raise failure }
      target = server(protocol) { |_, writer, _| writer.send_message("whole") }
      expect { dispatch(target, protocol, sink) }.to(raise_error { |error| expect(error).to equal(failure) })
      expect(body(written, protocol)).to eq(frame("whole"))
      expect(outcomes.map { |outcome| [outcome.code, outcome.error] }).to eq([["unavailable", failure]])
      expect(completions.size).to eq(1)
    end
  end

  # What the handler makes of the failure is the same for each protocol.
  describe "in a handler" do
    it "fails a call that rescues the failure, and writes no later message" do
      rescued = []
      written = []
      failure = RuntimeError.new("output broke")
      sink = output(written) { |index| raise failure if index == 1 }
      target = server(:connect) do |_, writer, _|
        2.times do
          writer.send_message("tiny")
        rescue StandardError => e
          rescued << e
        end
      end
      expect { dispatch(target, :connect, sink) }.to code("internal")
      expect(rescued).to contain_exactly(equal(failure), equal(failure))
      expect(written.size).to eq(1)
      expect(reported).to contain_exactly(equal(failure))
      expect(outcomes.map { |outcome| [outcome.code, outcome.error] }).to eq([["internal", failure]])
      expect(completions.size).to eq(1)
    end

    it "keeps the error raised after it rescued the failure" do
      written = []
      sink = output(written) { |index| raise IOError, "peer is gone" if index == 1 }
      target = server(:grpc) do |_, writer, _|
        writer.send_message("tiny")
      rescue ConnectRPC::Error
        raise ConnectRPC::Error.new(:data_loss, "handler's own")
      end
      expect { dispatch(target, :grpc, sink) }.to code("data_loss")
      expect(statuses(written)).to be_empty
      expect(outcomes.map(&:code)).to eq(["data_loss"])
    end

    %i[grpc grpc_web_text].product([["prefix", 0], ["content", 1]]).each do |protocol, (part, waiting)|
      it "fails a call that returns while another fiber still writes a #{protocol} message's #{part}" do
        written = []
        sink = output(written, atomic: true) { |index| Fiber.yield if index == waiting }
        late = nil
        sender = nil
        target = server(protocol) do |_, writer, _|
          sender = Fiber.new do
            writer.send_message(message)
          rescue StandardError => e
            late = e
          end
          sender.resume
        end
        expect { dispatch(target, protocol, sink) }.to code("internal")
        expect(statuses(written)).to be_empty
        expect(reported.map(&:class)).to eq([ConnectRPC::StreamStateError])
        # The output takes the write it had begun, and gets no other.
        sender.resume
        expect(late).to be_a(ConnectRPC::StreamStateError)
        expect(written.grep(String).size).to eq(waiting + 1)
      end
    end
  end

  # Nothing of a portable response was sent before the call returns.
  %i[grpc_web grpc_web_text].each do |protocol|
    context "when a portable #{protocol} unary response fails inside its message" do
      let(:rpc) { declaration(ConnectRPC::Method) }

      it "is only a status" do
        clock = stub_clock
        aggregate = ConnectRPC.const_get(:GRPCWeb)::Aggregate
        allow_any_instance_of(aggregate).to receive(:write).and_wrap_original do |write, bytes, **options|
          write.call(bytes, **options)
          clock.call(1) if bytes.bytesize > 10_000
        end
        target = server(protocol) { message }
        request = frame("request")
        request = [request].pack("m0") if protocol == :grpc_web_text
        response = target.call(path: rpc.path, http_method: "POST", input: StringIO.new(request),
                               headers: { "content-type" => [media.fetch(protocol)], "grpc-timeout" => ["300m"] })
        decoded = response.body
        decoded = decoded.scan(/.{4}/).map { |group| group.unpack1("m0") }.join if protocol == :grpc_web_text
        flags, length = decoded.unpack("CN")
        expect([response.status, flags, length]).to eq([200, 128, decoded.bytesize - 5])
        expect(decoded.byteslice(5..)).to start_with("grpc-status: 4\r\n")
        expect(outcomes.map(&:code)).to eq(["deadline_exceeded"])
      end
    end
  end
end

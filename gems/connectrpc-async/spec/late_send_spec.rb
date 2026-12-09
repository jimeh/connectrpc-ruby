# frozen_string_literal: true

# A processing_finished subscriber that keeps a server stream's writer writes
# nothing after the terminal on the real h2c wire (#256).
RSpec.describe "Async server stream sends after a successful terminal" do
  let(:rpc) do
    ConnectRPC::ServerStreamMethod.new(service: "test.Late", name: "Watch", request_type: AsyncHelpers::MESSAGE,
                                       response_type: AsyncHelpers::MESSAGE)
  end

  def frame(bytes, flags = 0) = [flags, bytes.bytesize].pack("CN") + bytes
  def message(name) = AsyncHelpers::MESSAGE.encode(AsyncHelpers::MESSAGE.new(name: name))

  def media(protocol)
    { connect: "application/connect+proto", grpc: "application/grpc",
      grpc_web: "application/grpc-web+proto" }.fetch(protocol)
  end

  %i[connect grpc grpc_web].each do |protocol|
    it "writes no #{protocol} message from a processing_finished subscriber that kept the writer" do
      reactor do |task|
        retained = nil
        rejected = []
        outcomes = []
        observer = Object.new
        observer.define_singleton_method(:processing_finished) do |outcome|
          outcomes << outcome
          retained.send_message(AsyncHelpers::MESSAGE.new(name: "late"))
        rescue StandardError => e
          rejected << e
        end
        subscriber = Object.new
        subscriber.define_singleton_method(:start) { |_| observer }
        target = ConnectRPC::Server.new(
          services: [ConnectRPC::Service.new(name: rpc.service, rpcs: [rpc])],
          binding: ConnectRPC::Bindings::GoogleProtobuf.new, protocol: %i[connect grpc grpc_web],
          instrumentation: ConnectRPC::Instrumentation.new(subscribers: [subscriber]),
          handlers: { rpc.path => lambda { |_, writer, _|
            retained = writer
            writer.send_message(AsyncHelpers::MESSAGE.new(name: "reply"))
          } }
        )
        host = ConnectRPC::Async::Host.new(server: target).start
        raw = IO::Endpoint.tcp("127.0.0.1", host.port).connect
        connection = Async::HTTP::Protocol::HTTP2.client(raw)
        fields = { "content-type" => media(protocol) }
        fields["te"] = "trailers" if protocol == :grpc
        response = connection.call(Protocol::HTTP::Request["POST", rpc.path, fields, [frame(message("request"))],
                                                           scheme: "http", authority: "127.0.0.1:#{host.port}"])
        body = response.read
        expect(response.status).to eq(200)
        terminal = { connect: frame(%({"metadata":{}}), 2), grpc: "",
                     grpc_web: frame("grpc-status: 0\r\n", 128) }.fetch(protocol)
        expect(body).to eq(frame(message("reply")) + terminal)
        expect(response.headers.to_h["grpc-status"]).to eq(["0"]) if protocol == :grpc
        wait_until(task, "processing_finished send attempt") { rejected.size == 1 }
        expect(rejected.map { |error| [error.class, error.message] })
          .to eq([[ConnectRPC::StreamStateError, "Stream scope is closed"]])
        expect(outcomes.map(&:code)).to eq(["OK"])
      ensure
        response&.close
        connection&.close
        AsyncHelpers::INTERNAL.raw_close(raw) if raw
        host&.close(grace: 0)
      end
    end
  end
end

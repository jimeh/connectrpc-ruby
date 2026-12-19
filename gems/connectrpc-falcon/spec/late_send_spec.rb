# frozen_string_literal: true

# A processing_finished subscriber that keeps a gRPC-Web server stream's
# writer writes nothing after the terminal on the real Falcon wire (#256).
RSpec.describe "Falcon gRPC-Web sends after a successful terminal" do
  let(:rpc) do
    ConnectRPC::ServerStreamMethod.new(service: "test.Late", name: "Watch", request_type: AsyncHelpers::MESSAGE,
                                       response_type: AsyncHelpers::MESSAGE)
  end

  def frame(bytes, flags = 0) = [flags, bytes.bytesize].pack("CN") + bytes
  def message(name) = AsyncHelpers::MESSAGE.encode(AsyncHelpers::MESSAGE.new(name: name))

  %i[http1 h2].each do |protocol|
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
          binding: ConnectRPC::Bindings::GoogleProtobuf.new, protocol: :grpc_web,
          instrumentation: ConnectRPC::Instrumentation.new(subscribers: [subscriber]),
          handlers: { rpc.path => lambda { |_, writer, _|
            retained = writer
            writer.send_message(AsyncHelpers::MESSAGE.new(name: "reply"))
          } }
        )
        falcon(server: target) do |_host, origin|
          raw = IO::Endpoint.tcp("127.0.0.1", URI(origin).port).connect
          implementation = protocol == :http1 ? Async::HTTP::Protocol::HTTP1 : Async::HTTP::Protocol::HTTP2
          connection = implementation.client(raw)
          response = connection.call(Protocol::HTTP::Request["POST", rpc.path,
                                                             { "content-type" => "application/grpc-web+proto" },
                                                             [frame(message("request"))],
                                                             scheme: "http", authority: URI(origin).authority])
          expect(response.status).to eq(200)
          expect(response.read).to eq(frame(message("reply")) + frame("grpc-status: 0\r\n", 128))
          wait_until(task, "processing_finished send attempt") { rejected.size == 1 }
          expect(rejected.map { |error| [error.class, error.message] })
            .to eq([[ConnectRPC::StreamStateError, "Stream scope is closed"]])
          expect(outcomes.map(&:code)).to eq(["OK"])
        ensure
          response&.close
          connection&.close
          AsyncHelpers::INTERNAL.raw_close(raw) if raw
        end
      end
    end
  end
end

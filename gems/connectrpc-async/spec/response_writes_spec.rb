# frozen_string_literal: true

require_relative "support/response_write_examples"

RSpec.describe "Response writes on the owned HTTP/2 engine" do
  def with_writes_host(server)
    host = ConnectRPC::Async::Host.new(server: server).start
    yield host.port
  ensure
    host&.close(grace: 0)
  end

  include_examples "HTTP/2 response writes"

  # The handler has ended its content by then, but its RPC has not: what runs
  # around it may still take long, or fail.
  describe "while an application still works after its handler's end" do
    let(:release) { Async::Queue.new }

    def with_writes_host(server)
      release = self.release
      application = Class.new(ConnectRPC::Async::Application) do
        define_method(:call_with_publication) do |*args, **options|
          super(*args, **options)
          raise "late failure" if release.dequeue == :fail
        end
      end.new(server: server)
      host = Class.new(ConnectRPC::Async::Host) do
        define_method(:build_session) do |**options|
          ConnectRPC::Async::ServerSession.new(**options, application: application)
        end
      end.new(server: server).start
      yield host.port
    ensure
      release.enqueue(:end)
      host&.close(grace: 0)
    end

    %i[end fail].each do |outcome|
      it "delivers the content first, and then its #{outcome}" do
        reactor do |task|
          with_writes(task) do |client, writes|
            response = task.with_timeout(2) do
              call(client, AsyncHelpers::ECHO::ECHO.path, enveloped("page"), "application/grpc")
            end
            expect(task.with_timeout(2) { response.body.read }).to eq(enveloped("page"))
            expect(writes).to eq([[[:headers, false]], [[:data, false]]])
            release.enqueue(outcome)
            if outcome == :end
              expect(read_all(response)).to eq("")
              expect(response.headers.to_h["grpc-status"]).to eq(["0"])
              expect(writes.drop(2)).to eq([[[:headers, true]]])
            else
              expect { read_all(response) }.to raise_error(Protocol::HTTP2::StreamError)
              expect(writes.size).to eq(2)
            end
          end
        end
      end
    end
  end

  describe "the queued fragment" do
    let(:body) { AsyncHelpers::INTERNAL::OutputBody.new(join: true) }

    it "has a payload together with its prefix, up to a fragment's limit" do
      reactor do
        body.write("12345")
        body.write("x" * 16_379)
        expect([body.read, body.queued_bytes, body.maximum_queued_bytes]).to eq(["12345#{'x' * 16_379}", 0, 16_384])
      end
    end

    # One message is queued at most, so a slow peer still holds the producer.
    { "a second message" => %w[12345payload 12345], "a payload over the limit" => ["12345", "x" * 16_380],
      "a payload after another" => %w[1234567890 x] }.each do |name, (queued, next_one)|
      it "keeps #{name} waiting until it is read" do
        reactor do |task|
          body.write(queued)
          writer = task.async { body.write(next_one) }
          expect(writer).to be_running
          expect(body.read).to eq(queued)
          writer.wait
          expect(body.read).to eq(next_one)
        end
      end
    end

    # The first has no payload to wait for, but looks like any other prefix.
    it "can have two empty messages" do
      reactor do |task|
        2.times { body.write("\0" * 5) }
        writer = task.async { body.write("\0" * 5) }
        expect(writer).to be_running
        expect(body.read).to eq("\0" * 10)
        writer.wait
        expect(body.read).to eq("\0" * 5)
      end
    end

    it "takes nothing after its end" do
      reactor do
        body.write("12345")
        body.close_write
        writer = Async { body.write("late") }
        expect(body.read).to eq("12345")
        expect { writer.wait }.to raise_error(IOError)
        expect(body.read).to be_nil
      end
    end
  end
end

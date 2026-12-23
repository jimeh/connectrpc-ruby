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

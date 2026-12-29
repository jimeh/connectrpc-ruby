# frozen_string_literal: true

require_relative "support/http1_helpers"
require_relative "support/http1_cancellation"

# A forced close cancels the connection's task and the handler. If the handler had
# sent nothing, that task was still waiting for the response, and nobody reads
# what the handler sends or fails with after its cancel (#422).
RSpec.describe "A cancelled Falcon HTTP/1.1 streaming handler that had sent nothing" do
  include ConnectH1Helpers
  include HTTP1CancellationHelpers

  let(:probe) { cancellation_probe }
  let(:failure) { IOError.new("cleanup failed") }
  let(:late) { AsyncHelpers::MESSAGE.new(name: "late") }

  # Serves a handler that waits for its cancel and then runs the block with its
  # writer, if it has one. Yields the host once the handler waits.
  def with_waiting_handler(task, rpc, ending, secure: false, **)
    handler = nil
    waiting = lambda do |_input, writer, _context = nil|
      handler = Async::Task.current
      probe[:entered].enqueue(true)
      Async::Condition.new.wait
    rescue Async::Cancel
      ending.call(writer)
    end
    core = target({ rpc.path => waiting }, instrumentation: cancellation_instrumentation(probe))
    with_host(core, secure, **) do |host, peer, origin|
      message = frame("request")
      peer.write(request_head(rpc, :fixed, length: message.bytesize) + message)
      task.with_timeout(2) { probe[:entered].dequeue }
      @resource = host.instance_variable_get(:@session).instance_variable_get(:@resources).first
      yield host, origin
    ensure
      # One that still waits would hold up the host's own close below.
      AsyncHelpers::INTERNAL.cancel(handler) if handler
    end
  end

  # What the block returns, which has to end on its own.
  def ended(task, message, &)
    ending = task.async(finished: false, &)
    wait_until(task, message) { ending.finished? }
    ending.wait
  end

  # Waits, in the cleanup of a handler, until nothing waits for its response.
  def outlast_connection_task
    settled = AsyncHelpers::INTERNAL.const_get(:CompletionJoin).method(:settled?)
    wait_until(Async::Task.current, "the end of the connection's task") { settled.call(@resource.task) }
  end

  {
    "raises" => [ConnectRPC::ClientStreamMethod, ->(_writer) { raise failure }],
    "raises after a cleanup that waits" => [ConnectRPC::ClientStreamMethod, lambda { |_writer|
      outlast_connection_task
      raise failure
    }],
    "returns its message" => [ConnectRPC::ClientStreamMethod, ->(_writer) { late }],
    "sends its first message" => [ConnectRPC::ServerStreamMethod, ->(writer) { writer.send_message(late) }]
  }.each do |label, (type, ending)|
    it "does not hold up a close whose grace expired when it #{label}" do
      reactor do |task|
        rpc = methods.find { |method| method.is_a?(type) }
        with_waiting_handler(task, rpc, ->(writer) { instance_exec(writer, &ending) }) do |host|
          expect(ended(task, "the close") { host.close(grace: 0.05) }).to be(false)
          outcome = probe[:outcomes].fetch(0)
          expect(outcome.code).to eq("canceled")
          expect(outcome.error).to equal(failure) if label.start_with?("raises")
          expect(probe[:deliveries]).to eq([:aborted])
        end
      end
    end
  end

  it "gives back its connection's place when the grace of a TLS drain expires" do
    reactor do |task|
      rpc = methods.find { |method| method.is_a?(ConnectRPC::ClientStreamMethod) }
      with_waiting_handler(task, rpc, ->(_writer) { raise failure }, secure: true, max_connections: 1) do |host, origin|
        host.reload_tls(**host_tls)
        expect(ended(task, "the drain") { host.drain_tls(grace: 0.05) }).to be(false)
        status, = ended(task, "a response on the next connection") { http1(origin, "/", context: tls_context) }
        expect(status).to eq(404)
      end
    end
  end
end

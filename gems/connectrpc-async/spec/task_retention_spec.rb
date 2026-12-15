# frozen_string_literal: true

require_relative "support/task_retention"

# A finished handler task that something holds, such as a closure, must keep
# neither later handler tasks nor any response alive (#322). Async 2.46.0
# leaves a removed task's tail pointing at the sibling after it
# (socketry/async#485), and a task's promise keeps its block's value.
RSpec.describe "Finished task retention" do
  include TaskRetention

  def session_lifetime(host) = host.instance_variable_get(:@session).instance_variable_get(:@lifetime)

  # The request's own handler task: the ancestor the session created.
  def handler_task(lifetime)
    task = Async::Task.current
    task = task.parent until task.parent.equal?(lifetime)
    task
  end

  it "keeps no later handler task or response reachable from a held finished HTTP/2 handler" do
    ordering = TaskRetention::Ordering.new(6, "h2-retention")
    lifetime = nil
    reactor do |task|
      host = ConnectRPC::Async::Host.new(server: server(echo: lambda { |message, _context|
        ordering.handle(message.name, handler_task(lifetime))
        message
      })).start
      lifetime = session_lifetime(host)
      origin = "http://127.0.0.1:#{host.port}"
      transport = ConnectRPC::Async::Transport.new(origin: origin)
      typed = client(transport, origin)
      calls = []
      handlers = ordering.run(
        start: ->(marker) { calls << task.async { typed.echo(AsyncHelpers::MESSAGE.new(name: marker)).message.name } },
        removed: lambda { |handler|
          wait_until(task, "the handler's removal") { handler.finished? && handler.parent.nil? }
        }
      )
      expect(calls.map(&:wait)).to eq(ordering.markers)
      held = handlers.first
      later_ids = handlers.drop(1).map(&:object_id)
      expect_no_retention(held, later_ids: later_ids, markers: ordering.markers, excluded: [lifetime])
    ensure
      ordering.release_all
      transport&.close(grace: 0)
      host&.close(grace: 0)
    end
  end

  it "returns a timed read's bytes without keeping them as the read task's result" do
    reactor do
      created = []
      allow(Async::Task).to receive(:new).and_wrap_original do |constructor, *arguments, **options, &block|
        constructor.call(*arguments, **options, &block).tap { |created_task| created << created_task }
      end
      input = AsyncHelpers::INTERNAL::Input.new(Protocol::HTTP::Body::Buffered.wrap(["timed-read-marker"]))
      expect(input.read(64, timeout: 5)).to eq("timed-read-marker")
      expect(created.size).to eq(1)
      expect([created.first.completed?, created.first.result]).to eq([true, nil])
    end
  end

  it "settles a threaded call's response without keeping it as the owner's call task result" do
    peer = threaded_host(server: server)
    origin = "http://127.0.0.1:#{peer.peer.port}"
    served = Thread::Queue.new
    engine = ThreadedHelpers::THREADED.const_get(:Engine)
    allow_any_instance_of(engine).to receive(:serve).and_wrap_original do |serve, call|
      served << Async::Task.current
      serve.call(call)
    end
    transport = threaded(origin: origin)
    message = AsyncHelpers::MESSAGE.new(name: "threaded-call-marker")
    expect(client(transport, origin).echo(message).message).to eq(message)
    call_task = pop_within(served, "the owner's call task")
    deadline = monotonic + 5
    Thread.pass until call_task.finished? || monotonic > deadline
    expect([call_task.completed?, call_task.result]).to eq([true, nil])
  ensure
    transport&.close(grace: 0)
    peer&.stop
  end
end

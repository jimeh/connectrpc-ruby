# frozen_string_literal: true

require_relative "support/keepalive_client"
require_relative "support/task_tree"

# Async cancels the children of a task only if that task ends with its cancel. A
# handler or body whose cleanup raises or catches the cancel ends otherwise, and
# its children must still end with the connection or the response.
RSpec.describe "The tasks below a handler or body that is cancelled" do
  include KeepaliveClient
  include RetirementHelpers
  include TaskTree::Expectations

  let(:tree) { TaskTree.new }
  let(:outcomes) { [] }

  # Records how the processing of each request ended.
  def server(**)
    finished = outcomes
    observer = Object.new
    observer.define_singleton_method(:processing_finished) { |outcome| finished << outcome }
    subscriber = Object.new
    subscriber.define_singleton_method(:start) { |_event| observer }
    super(instrumentation: ConnectRPC::Instrumentation.new(subscribers: [subscriber]), **)
  end

  # Yields a connection whose handler has run `plant`, which starts its children,
  # and waits.
  def with_handler(plant, waiting: -> { Async::Condition.new.wait }, **)
    reactor do |task|
      with_retirement_connection(task, **) do |state|
        planted = false
        state.fetch(:commands).enqueue(lambda { |_state|
          plant.call
          planted = true
          waiting.call
        })
        wait_until(task, "the handler's children") { planted && (tree.tasks.empty? || tree.ready?) }
        yield task, state
      ensure
        tree.stop
      end
    end
  end

  # Yields a check whether retirement waits for the named task.
  def with_joins(resource, name)
    waited = false
    trace = TracePoint.new(:call) do |event|
      next unless event.defined_class == Async::Task && event.method_id == :wait

      waited ||= event.self.equal?(tree.tasks[name]) &&
                 Async::Task.current?.equal?(resource.instance_variable_get(:@cleanup))
    end
    trace.enable
    yield -> { waited }
  ensure
    trace&.disable
  end

  def expect_served(task, state)
    transport = ConnectRPC::Async::Transport.new(origin: state.fetch(:origin))
    fresh = task.async(finished: false) do
      client(transport, state.fetch(:origin)).echo(AsyncHelpers::MESSAGE.new(name: "fresh"), timeout: 2)
    end
    expect(fresh.wait.message.name).to eq("fresh")
  ensure
    transport&.close(grace: 0)
  end

  it "end when the client disconnects and every cleanup raises, which frees the connection's place" do
    with_handler(tree.method(:family), max_connections: 1) do |task, state|
      state[:on_cleanup] = -> { raise TaskTree::Failure, "handler" }
      task.async(finished: false) { state.fetch(:transport).close(grace: 0) }
      state.fetch(:handler).wait
      expect(retirement_complete?(state.fetch(:resource))).to be(false)
      expect_one_cancel_each(task, :child, :grandchild)
      expect_retired(task, state.fetch(:resource))
      expect_served(task, state)
      # That of the fresh call, and the handler's own.
      expect(outcomes.map(&:error)).to contain_exactly(nil, be_a(TaskTree::Failure))
    end
  end

  it "end when the host closes without grace and every cleanup raises" do
    with_handler(tree.method(:family)) do |task, state|
      state[:on_cleanup] = -> { raise TaskTree::Failure, "handler" }
      closing = task.async(finished: false) { state.fetch(:host).close(grace: 0) }
      expect_one_cancel_each(task, :child, :grandchild)
      expect(task.with_timeout(2) { closing.wait }).to be(false)
      expect_retired(task, state.fetch(:resource))
      expect(state.fetch(:session).instance_variable_get(:@state)).to eq(:closed)
      expect(outcomes.map(&:error)).to contain_exactly(be_a(TaskTree::Failure))
    end
  end

  it "end when the handler starts them in a cleanup that raises" do
    with_handler(-> {}) do |task, state|
      state[:on_cleanup] = lambda do
        tree.start(:late)
        raise TaskTree::Failure, "handler"
      end
      aborter = task.async(finished: false) { state.fetch(:resource).abort }
      expect_one_cancel_each(task, :late)
      join_retirement_tasks(task, aborter)
      expect_retired(task, state.fetch(:resource))
    end
  end

  it "end when the handler catches the cancel and returns" do
    with_handler(tree.method(:family), waiting: -> { tree.wait(:handler, :return) }) do |task, state|
      state.fetch(:gate).release
      aborter = task.async(finished: false) { state.fetch(:resource).abort }
      expect_one_cancel_each(task, :handler, :child, :grandchild)
      join_retirement_tasks(task, aborter)
      expect_retired(task, state.fetch(:resource))
      expect(state.fetch(:handler)).to be_completed
    end
  end

  # The listener runs on the task that reads the reset, which is the engine's own
  # on the owned engine. That engine cancels its tasks itself, too, before
  # retirement does, so only the grandchild shows what retirement passes on.
  it "end when a cancellation listener starts them" do
    with_handler(-> {}) do |task, state|
      state.fetch(:gate).release
      state.fetch(:context).on_cancel { tree.family }
      state.fetch(:call).cancel
      wait_until(task, "the listener's tasks") { tree.ready?(:child, :grandchild) }
      resource = state.fetch(:resource)
      aborter = task.async(finished: false) { resource.abort }
      wait_until(task, "retirement's cancel of the child") do
        resource.instance_variable_get(:@cancelled_roots).key?(tree.tasks.fetch(:child))
      end
      tree.release(:child)
      expect_one_cancel_each(task, :grandchild)
      join_retirement_tasks(task, aborter)
      expect_retired(task, resource)
    end
  end

  # Async's own cascade goes through the ended child, so the relay must not.
  it "get one cancel below a child that ended by itself, once the handler has unwound" do
    with_handler(-> { tree.start(:child, nil) { tree.start(:grandchild) } }) do |task, state|
      expect(tree.tasks.fetch(:child)).to be_completed
      aborter = task.async(finished: false) { state.fetch(:resource).abort }
      state.fetch(:gate).entered.dequeue
      expect(tree.cancelled?(:grandchild)).to be(false)
      state.fetch(:gate).release
      state.fetch(:handler).wait
      expect(state.fetch(:handler)).to be_cancelled
      expect_one_cancel_each(task, :grandchild)
      join_retirement_tasks(task, aborter)
      expect_retired(task, state.fetch(:resource))
    end
  end

  it "stay, if transient, when the handler's cleanup raises" do
    plant = lambda do
      Async::Task.current.async(transient: true) { tree.wait(:transient) }
      tree.start(:child)
    end
    with_handler(plant) do |task, state|
      state[:on_cleanup] = -> { raise TaskTree::Failure, "handler" }
      aborter = task.async(finished: false) { state.fetch(:resource).abort }
      expect_one_cancel_each(task, :child)
      join_retirement_tasks(task, aborter)
      expect_retired(task, state.fetch(:resource))
      expect(tree.cancelled?(:transient)).to be(false)
      expect(tree.tasks.fetch(:transient)).to be_alive
    end
  end

  # The handler's own cancel clears the helper's flag.
  it "get no cancel on top of the handler's own, if they were transient" do
    helper = nil
    plant = lambda do
      helper = Async::Task.current.async(transient: true) { tree.wait(:helper) }
      tree.start(:child)
    end
    with_handler(plant) do |task, state|
      state[:on_cleanup] = lambda do
        helper.cancel
        raise TaskTree::Failure, "handler"
      end
      aborter = task.async(finished: false) { state.fetch(:resource).abort }
      # The relay goes through the children in order, so it has left out the helper.
      expect_one_cancel_each(task, :child, :helper)
      join_retirement_tasks(task, aborter)
      expect_retired(task, state.fetch(:resource))
    end
  end

  # The helper is an ordinary task once the handler has cancelled it.
  %i[raise return].each do |ending|
    it "end below a transient one that the handler cancels, whose own cleanup ends by #{ending}" do
      helper = nil
      plant = -> { helper = tree.start(:helper, ending, transient: true) { tree.start(:child) } }
      with_handler(plant) do |task, state|
        state[:on_cleanup] = lambda do
          helper.cancel
          raise TaskTree::Failure, "handler"
        end
        aborter = task.async(finished: false) { state.fetch(:resource).abort }
        expect_one_cancel_each(task, :helper, :child)
        join_retirement_tasks(task, aborter)
        expect_retired(task, state.fetch(:resource))
      end
    end
  end

  # Async logs the failure of a task that nobody waits for. Retirement joins one
  # task at a time, from the last.
  describe "without a reader for their failures" do
    let(:tree) { TaskTree.new(quiet: false) }

    def reactor(&) = super(failures: TaskTree::Failure, &)

    it "have them logged when the host closes without grace, except that of the one it waits for" do
      failures = record_failures
      with_handler(-> { %i[first second last].each { |name| tree.start(name, :raise) } }) do |task, state|
        state.fetch(:gate).release
        with_joins(state.fetch(:resource), :last) do |joins|
          closing = task.async(finished: false) { state.fetch(:host).close(grace: 0) }
          wait_until(task, "retirement to wait for the last") { joins.call }
          expect_one_cancel_each(task, :first, :second, :last)
          expect(task.with_timeout(2) { closing.wait }).to be(false)
        end
        expect(failures).to contain_exactly("first", "second")
      end
    end
  end

  # Ways for a task to leave those that Async cancels below its parent.
  {
    "turns transient" => ->(child, _task) { child.transient = true },
    "moves away" => ->(child, task) { child.parent = task }
  }.each do |leaves, leave|
    # A listener runs when retirement signals the handlers, before it cancels them.
    # A session signals those of all its connections before it retires any.
    %i[resource session].each do |owner|
      it "end when a child #{leaves} between the signal and the handler's cancel, as the #{owner} aborts" do
        with_handler(tree.method(:family)) do |task, state|
          state.fetch(:gate).release
          state.fetch(:context).on_cancel { leave.call(tree.tasks.fetch(:child), task) }
          aborter = task.async(finished: false) { state.fetch(owner).abort }
          expect_one_cancel_each(task, :child, :grandchild)
          join_retirement_tasks(task, aborter)
          expect_retired(task, state.fetch(:resource))
        end
      end
    end

    it "keep the socket open when a child that #{leaves} started in the handler's cleanup" do
      with_handler(-> {}) do |task, state|
        resource = state.fetch(:resource)
        state[:on_cleanup] = lambda do
          tree.start(:late) { leave.call(Async::Task.current, task) }
          raise TaskTree::Failure, "handler"
        end
        with_joins(resource, :late) do |joins|
          aborter = task.async(finished: false) { resource.abort }
          wait_until(task, "retirement to wait for the child or to close raw") { joins.call || resource.raw.closed? }
          expect(resource.raw).not_to be_closed
          expect_one_cancel_each(task, :late)
          join_retirement_tasks(task, aborter)
          expect_retired(task, resource)
        end
      end
    end
  end

  # Retirement cancels a client call that still writes a frame, and here the
  # caller goes on. Its children are not the connection's.
  it "stay when they are a client caller's own, whose frame write retirement cancelled" do
    with_handler(-> {}) do |task, state|
      connection = state.fetch(:transport).instance_variable_get(:@resources).first.connection
      caught = nil
      caller = task.async(finished: false) do
        tree.start(:child)
        engine_probe(connection).hold_writes { tree.wait(:caller, :return) }
        caught = true
      end
      wait_until(task, "the caller's frame write") { tree.ready?(:caller) }
      expect(connection.writer_tasks).to include(caller)
      aborter = task.async(finished: false) { connection.resource.abort }
      expect_one_cancel_each(task, :caller)
      caller.wait
      expect(caught).to be(true)
      # A whole request passes, so a cancel after the caller's end would show.
      expect_served(task, state)
      expect(tree.cancelled?(:child)).to be(false)
      expect(tree.tasks.fetch(:child)).to be_alive
      tree.stop
      join_retirement_tasks(task, aborter)
    end
  end

  describe "on a connection that stays open" do
    # Its read waits with a child, and raises once it is cancelled.
    let(:body) { waiting_body(:raise, :raise) }

    def waiting_body(read_ending, child_ending)
      found = tree
      Class.new(Protocol::HTTP::Body::Readable) do
        define_method(:read) do
          found.start(:child, child_ending) { found.start(:grandchild) }
          found.wait(:read, read_ending)
        end
      end.new
    end

    def get(client, path)
      stream = client.connection.next_stream_id
      raw_headers(client, stream, [[":method", "GET"], [":scheme", "http"], [":authority", "127.0.0.1"],
                                   [":path", path]], end_stream: true)
      stream
    end

    def post(client, path)
      stream = client.connection.next_stream_id
      raw_headers(client, stream, [[":method", "POST"], [":scheme", "http"], [":authority", "127.0.0.1"],
                                   [":path", path], ["content-type", "application/proto"]], end_stream: true)
      stream
    end

    # No gate holds a child, which has failed by the time that anything else ends.
    context "when no cleanup waits" do
      let(:tree) { TaskTree.new(%i[call child grandchild]) }

      # The listener runs on the task that reads the connection. The peer stays,
      # so the drain cancels that task itself, before retirement starts.
      it "end within the grace of a close when a cancellation listener started them" do
        listening = Async::Queue.new
        echo = lambda do |message, context|
          context.on_cancel { tree.family }
          listening.enqueue(true)
          wait_until(Async::Task.current, "the listener's tasks") { tree.ready?(:child, :grandchild) }
          message
        end
        reactor do |task|
          host = ConnectRPC::Async::Host.new(server: server(echo: echo)).start
          client = keepalive_client(task, host.port)
          call = post(client, AsyncHelpers::ECHO::ECHO.path)
          listening.dequeue
          raw_reset(client, call)
          wait_until(task, "the handler's end") { outcomes.any? }
          resource = host.instance_variable_get(:@session).instance_variable_get(:@resources).first
          closing = task.async(finished: false) { host.close(grace: 30) }
          wait_until(task, "the end of both") { tree.settled?(:child, :grandchild) }
          AsyncHelpers::INTERNAL.raw_close(client.raw)
          expect(task.with_timeout(2) { closing.wait }).to be(true)
          expect(tree.cancels(:child, :grandchild)).to eq(child: 1, grandchild: 1)
          expect_retired(task, resource)
        ensure
          tree.stop
          close_keepalive_client(client)
          host&.close(grace: 0)
        end
      end

      # Nothing cancels the task that sends the response here: it fails, and closes
      # the body.
      it "end when the response fails while its streaming body runs, whose cleanup raises" do
        failures = record_failures
        streaming = lambda do |stream|
          tree.family
          stream.write("sent")
          tree.wait(:call, :raise)
        end
        failing = Class.new(Protocol::HTTP::Body::Wrapper) do
          def read = super && raise(TaskTree::Failure, "read")
        end
        fallback = lambda do |request|
          body = Protocol::HTTP::Body::Streamable.response(request, &streaming)
          Protocol::HTTP::Response[200, {}, request.path == "/held" ? failing.new(body) : ["fresh"]]
        end
        reactor(failures: TaskTree::Failure) do |task|
          host = ConnectRPC::Async::Host.new(server: server, fallback: fallback, max_requests: 1).start
          client = keepalive_client(task, host.port)
          get(client, "/held")
          wait_until(task, "the end of the body's tasks") do
            tree.ready?(:call) && tree.settled?(:call, :child, :grandchild)
          end
          expect(tree.cancels(:call, :child, :grandchild)).to eq(call: 1, child: 1, grandchild: 1)
          expect(failures).to eq(%w[call])
          ping_through(task, client, "released")
          fresh = get(client, "/fresh")
          wait_until(task, "a served request; resets #{client.wire.resets}") { client.wire.data_bytes[fresh] == 5 }
        ensure
          tree.stop
          close_keepalive_client(client)
          host&.close(grace: 0)
        end
      end
    end

    it "end when the client resets the stream of a body whose cleanup raises, and free its request slot" do
      fallback = lambda do |request|
        Protocol::HTTP::Response[200, {}, request.path == "/held" ? body : ["fresh"]]
      end
      reactor do |task|
        host = ConnectRPC::Async::Host.new(server: server, fallback: fallback, max_requests: 1).start
        client = keepalive_client(task, host.port)
        held = get(client, "/held")
        wait_until(task, "the body's read") { tree.ready? }
        raw_reset(client, held)
        expect_one_cancel_each(task, :read, :child, :grandchild)
        ping_through(task, client, "released")
        fresh = get(client, "/fresh")
        wait_until(task, "a served request; resets #{client.wire.resets}") { client.wire.data_bytes[fresh] == 5 }
      ensure
        tree.stop
        close_keepalive_client(client)
        host&.close(grace: 0)
      end
    end

    # Only another cancel may cut such a section short, not the end of the body.
    %i[raise return].each do |ending|
      it "finish the section in which they defer the cancel of a client's reset, when the body's cleanup ends by " \
         "#{ending}" do
        tree = TaskTree.new(%i[call child])
        events = []
        section = Async::Promise.new
        call = lambda do |stream|
          Async::Task.current.async(finished: false) do |child|
            child.defer_cancel do
              tree.add(:child)
              section.wait
              events << :finished
            end
          rescue Async::Cancel
            events << :cancelled
            raise
          end
          stream.write("sent")
          tree.wait(:call, ending)
        end
        fallback = lambda do |request|
          Protocol::HTTP::Response[200, {}, Protocol::HTTP::Body::Streamable.response(request, &call)]
        end
        reactor(failures: TaskTree::Failure) do |task|
          host = ConnectRPC::Async::Host.new(server: server, fallback: fallback).start
          client = keepalive_client(task, host.port)
          held = get(client, "/held")
          wait_until(task, "the body's tasks") { tree.ready?(:call, :child) }
          raw_reset(client, held)
          wait_until(task, "the body's end") { tree.settled?(:call) }
          ping_through(task, client, "released")
          expect(tree.tasks.fetch(:child)).to be_cancel_deferred
          expect(events).to eq([])
          section.resolve(true)
          wait_until(task, "the child's end") { tree.settled?(:child) }
          expect(events).to eq(%i[finished cancelled])
        ensure
          section.resolve(true)
          tree.stop
          close_keepalive_client(client)
          host&.close(grace: 0)
        end
      end
    end

    # A failure is only logged if nobody waits for the task.
    it "have their failures logged once when the client resets the stream" do
      tree = TaskTree.new(%i[call], quiet: false)
      failures = record_failures
      call = lambda do |stream|
        tree.start(:child, :raise)
        stream.write("sent")
        tree.wait(:call, :raise)
      end
      fallback = lambda do |request|
        Protocol::HTTP::Response[200, {}, Protocol::HTTP::Body::Streamable.response(request, &call)]
      end
      reactor(failures: TaskTree::Failure) do |task|
        host = ConnectRPC::Async::Host.new(server: server, fallback: fallback).start
        client = keepalive_client(task, host.port)
        held = get(client, "/held")
        wait_until(task, "the body's tasks") { tree.ready?(:call, :child) }
        raw_reset(client, held)
        wait_until(task, "a cancel of the child") { tree.cancelled?(:child) }
        # By now anything that waits for the child does so.
        ping_through(task, client, "waiting1")
        tree.release(:child)
        wait_until(task, "the end of both") { tree.settled?(:call, :child) }
        ping_through(task, client, "released")
        expect(failures).to contain_exactly("call", "child")
      ensure
        tree.stop
        close_keepalive_client(client)
        host&.close(grace: 0)
      end
    end

    # Retirement's cancel goes through the read and the child, which have ended. The
    # grandchild gets it on top of the first only if it always did.
    { %i[raise raise] => 1, %i[raise cancel] => 1, %i[cancel raise] => 1, %i[cancel cancel] => 2 }
      .each do |(read, child), cancels|
      it "get #{cancels} of the cancels of a reset and a disconnect, when the read and the child end by #{read} and " \
         "#{child}" do
        response = waiting_body(read, child)
        reactor do |task|
          fallback = ->(_request) { Protocol::HTTP::Response[200, {}, response] }
          host = ConnectRPC::Async::Host.new(server: server, fallback: fallback).start
          client = keepalive_client(task, host.port)
          held = get(client, "/held")
          wait_until(task, "the body's read") { tree.ready?(:read) }
          resource = host.instance_variable_get(:@session).instance_variable_get(:@resources).first
          raw_reset(client, held)
          expect_one_cancel_each(task, :read, :child)
          wait_until(task, "the grandchild's cancel") { tree.cancelled?(:grandchild) }
          with_joins(resource, :grandchild) do |joins|
            AsyncHelpers::INTERNAL.raw_close(client.raw)
            # By then, every cancel has gone through the tasks above the grandchild.
            wait_until(task, "retirement to wait for the grandchild only") do
              joins.call && resource.instance_variable_get(:@retirement_members).keys.one?(&:alive?)
            end
            expect(tree.cancels(:grandchild)).to eq(grandchild: cancels)
            tree.release(:grandchild)
            expect_retired(task, resource)
          end
        ensure
          tree.stop
          close_keepalive_client(client)
          host&.close(grace: 0)
        end
      end
    end

    # The body never cancels the child it waits for. A second cancel ends that wait,
    # and with it the body, whose child then gets its own.
    ["a disconnect", "a close without grace", "a reset and a disconnect"].each do |ending|
      it "end with a streaming body whose cleanup waits for its child, on #{ending}" do
        call = lambda do |stream|
          child = tree.start(:child)
          stream.write("sent")
          tree.add(:call)
          Async::Condition.new.wait
        ensure
          child.wait
        end
        fallback = lambda do |request|
          Protocol::HTTP::Response[200, {}, Protocol::HTTP::Body::Streamable.response(request, &call)]
        end
        reactor do |task|
          host = ConnectRPC::Async::Host.new(server: server, fallback: fallback).start
          client = keepalive_client(task, host.port)
          held = get(client, "/held")
          wait_until(task, "the body's tasks") { tree.ready?(:call, :child) }
          resource = host.instance_variable_get(:@session).instance_variable_get(:@resources).first
          if ending.include?("reset")
            raw_reset(client, held)
            ping_through(task, client, "wasreset")
          end
          closing = task.async(finished: false) do
            ending.include?("close") ? host.close(grace: 0) : AsyncHelpers::INTERNAL.raw_close(client.raw)
          end
          wait_until(task, "the child's cancel") { tree.cancelled?(:child) }
          tree.release(:child)
          expect_retired(task, resource)
          closing.wait
        ensure
          tree.stop
          close_keepalive_client(client)
          host&.close(grace: 0)
        end
      end
    end

    # The GOAWAY ends the calls at once, and the connection only once the peer has
    # seen it. A handler can still hand a job over in between.
    { "turned transient" => ->(job, _task) { job.transient = true },
      "moved away" => ->(job, task) { job.parent = task } }.each do |how, detach|
      it "stay when the handler has #{how} them after a too_many_pings GOAWAY" do
        reactor do |task|
          echo = lambda do |message, context|
            cancelled = Async::Promise.new
            context.on_cancel { cancelled.resolve(true) }
            job = tree.start(:job)
            cancelled.wait
            detach.call(job, task)
            message
          end
          host = ConnectRPC::Async::Host.new(server: server(echo: echo)).start
          client = keepalive_client(task, host.port)
          post(client, AsyncHelpers::ECHO::ECHO.path)
          wait_until(task, "the handler's job") { tree.ready?(:job) }
          resource = host.instance_variable_get(:@session).instance_variable_get(:@resources).first
          4.times { |index| send_ping(client, format("strike%02d", index)) }
          wait_until(task, "the server's half-close") { client.eof? }
          expect(client.wire.goaways.last.last).to eq("too_many_pings")
          expect_retired(task, resource)
          expect(tree.cancelled?(:job)).to be(false)
          expect(tree.tasks.fetch(:job)).to be_alive
        ensure
          tree.stop
          close_keepalive_client(client)
          host&.close(grace: 0)
        end
      end
    end
  end
end

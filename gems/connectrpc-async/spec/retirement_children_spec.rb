# frozen_string_literal: true

require_relative "support/engine_probe"
require_relative "support/keepalive_client"
require_relative "support/retirement_helpers"
require_relative "support/task_tree"

# Async cancels the children of a task only if that task ends with its cancel. A
# handler or body whose cleanup raises or that catches the cancel ends otherwise,
# and its children must still end with the connection.
RSpec.describe "The tasks below a handler or body whose connection ends" do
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
        tree.start(:ended, nil) { tree.family }
        raise TaskTree::Failure, "handler"
      end
      aborter = task.async(finished: false) { state.fetch(:resource).abort }
      expect_one_cancel_each(task, :late, :child, :grandchild)
      join_retirement_tasks(task, aborter)
      expect_retired(task, state.fetch(:resource))
    end
  end

  # Retirement already waits when the handler ends, and again when the child does,
  # so each end has to wake it before it can cancel the next task.
  it "end when the cleanups of the handler and a child both take time and then raise" do
    with_handler(tree.method(:family), waiting: -> { tree.wait(:handler, :raise) }) do |task, state|
      state.fetch(:gate).release
      resource = state.fetch(:resource)
      aborter = until_joining(task, resource) { task.async(finished: false) { resource.abort } }
      expect_one_cancel_each(task, :handler, :child, :grandchild)
      join_retirement_tasks(task, aborter)
      expect_retired(task, resource)
    end
  end

  # Async passes the handler's cancel on to the late child, which then raises.
  it "end below a child that the handler's cleanup starts and whose own cleanup raises" do
    with_handler(-> {}) do |task, state|
      state[:on_cleanup] = tree.method(:family)
      aborter = task.async(finished: false) { state.fetch(:resource).abort }
      state.fetch(:gate).entered.dequeue
      state.fetch(:gate).release
      expect_one_cancel_each(task, :child, :grandchild)
      join_retirement_tasks(task, aborter)
      expect_retired(task, state.fetch(:resource))
      expect(state.fetch(:handler)).to be_cancelled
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

  it "end below a child that the handler stopped earlier, whose own child then raised" do
    with_handler(-> { tree.start(:stopped) { tree.family } }) do |task, state|
      tree.release(:stopped, :child)
      tree.tasks.fetch(:stopped).cancel
      wait_until(task, "the end of the stopped tasks") { tree.settled?(:stopped, :child) }
      expect(tree.cancelled?(:grandchild)).to be(false)
      state[:on_cleanup] = -> { raise TaskTree::Failure, "handler" }
      aborter = task.async(finished: false) { state.fetch(:resource).abort }
      expect_one_cancel_each(task, :grandchild)
      join_retirement_tasks(task, aborter)
      expect_retired(task, state.fetch(:resource))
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

  # The worker that sends the response waits for the body's task and those below
  # it, and retirement waits for the worker.
  it "end with an HTTP/2 response body whose close takes time and then raises" do
    found = tree
    body = Class.new(Protocol::HTTP::Body::Readable) do
      define_method(:read) do
        found.family
        Async::Condition.new.wait
      end
      define_method(:close) { |_error = nil| found.wait(:close, :raise) }
    end.new
    reactor do |task|
      fallback = ->(_request) { Protocol::HTTP::Response[200, {}, body] }
      host = ConnectRPC::Async::Host.new(server: server, fallback: fallback).start
      client = keepalive_client(task, host.port)
      raw_headers(client, client.connection.next_stream_id,
                  [[":method", "GET"], [":scheme", "http"], [":authority", "127.0.0.1"], [":path", "/"]],
                  end_stream: true)
      wait_until(task, "the body's tasks") { tree.ready?(:child, :grandchild) }
      resource = host.instance_variable_get(:@session).instance_variable_get(:@resources).first
      AsyncHelpers::INTERNAL.raw_close(client.raw)
      expect_one_cancel_each(task, :close, :child, :grandchild)
      expect_retired(task, resource)
    ensure
      tree.stop
      close_keepalive_client(client)
      host&.close(grace: 0)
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
end

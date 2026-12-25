# frozen_string_literal: true

require "protocol/http/body/completable"
require "protocol/http/body/streamable"
require_relative "support/perturbed_require"
require_relative "support/streaming_body_examples"
require_relative "support/task_tree"

RSpec.describe "Host streaming fallback body" do
  # protocol-http's wrappers, such as Completable, hide that a body streams.
  # `input` replaces the request's body, and `middleware` gets the streaming body.
  def with_streaming_host(body, probe, input: nil, middleware: nil, **)
    fallback = lambda do |request|
      streaming = Protocol::HTTP::Body::Streamable::ResponseBody.new(body, input || request.body)
      middleware&.call(streaming)
      streaming.define_singleton_method(:close) do |error = nil|
        probe.close!
        super(error)
      end
      finished = ->(error) { probe.finished << error }
      Protocol::HTTP::Response[200, {}, Protocol::HTTP::Body::Completable.new(streaming, finished)]
    end
    host = ConnectRPC::Async::Host.new(server: server, fallback: fallback, **).start
    yield host, host.port
  ensure
    host&.close(grace: 0)
  end

  include_examples "a streaming fallback body"

  # Neither body's close nor callback waits, so Async's cancellation is the only
  # interruption. On Falcon the close waits for the request's task.
  {
    "the body" => lambda(&:call),
    "a task of the body" => ->(write) { Async::Task.current.async { write.call }.wait }
  }.each do |name, start|
    it "lets the cleanup of #{name} finish after the client resets the stream, if nothing else writes" do
      expect_cleanups_to_finish(1, start, &:call)
    end
  end

  it "gives the body the input it was built with" do
    reactor do |task|
      body = lambda do |stream|
        stream.write(stream.read)
        stream.close
      end
      input = Protocol::HTTP::Body::Buffered.wrap("decoded")
      streaming_client(task, body, settings: {}, input: input) do |client, probe|
        stream = open_page(client, "y")
        wait_until(task, "the response's end") { !probe.closes.empty? }
        ping_through(task, client, "the end!")
        expect([client.wire.data_bytes[stream], probe.finished]).to eq([7, [nil]])
      end
    end
  end

  it "serves the rest of a body that middleware has begun to read" do
    reactor do |task|
      body = lambda do |stream|
        stream.write("first")
        stream.write("the rest")
        stream.close
      end
      streaming_client(task, body, settings: {}, middleware: :read.to_proc) do |client, probe|
        stream = open_page(client)
        wait_until(task, "the response's end") { !probe.closes.empty? }
        ping_through(task, client, "the end!")
        expect([client.wire.data_bytes[stream], client.wire.resets, probe.finished]).to eq([8, {}, [nil]])
      end
    end
  end

  # The call then ends by itself, so it cancels the body's tasks, and not Async.
  it "cancels the tasks of a body that was cut short once, also when its output is cancelled after that" do
    tree = TaskTree.new
    cut = Async::Promise.new
    call = lambda do |stream|
      tree.family
      stream.write("start")
      cut.wait
    end
    streaming = Protocol::HTTP::Body::Streamable::ResponseBody.new(call, nil)
    body = AsyncHelpers::INTERNAL::StreamingBody.bound(Protocol::HTTP::Response[200, {}, streaming]).body
    relay = AsyncHelpers::INTERNAL.const_get(:CancelRelay)
    reactor do |task|
      output = task.async(finished: false) do
        body.read
        tree.wait(:output)
      end
      wait_until(task, "the output") { tree.ready?(:output) }
      body.close
      cut.resolve(true)
      wait_until(task, "the child's cancel") { tree.cancelled?(:child) }
      relay.follow(output) { output.cancel }
      tree.release(:output)
      wait_until(task, "the output's cascade") { tree.cancelled?(:output) && !output.alive? }
      tree.release(:child)
      wait_until(task, "the grandchild's cancel") { tree.cancelled?(:grandchild) }
      tree.release(:grandchild)
      wait_until(task, "the end of both") { tree.settled?(:child, :grandchild) }
      expect(tree.cancels(:output, :child, :grandchild).values).to eq([1, 1, 1])
    ensure
      tree.stop
    end
  end

  # Here the example reads the body, in place of the output, to choose what
  # happens between a read and the write that it wakes.
  describe "several writes that wait" do
    let(:slots) { StreamingBodyHelpers::AHEAD - 1 }
    let(:writers) { [] }

    # Yields the number of each write for a writer to be started, and returns the
    # body once the queue is full and the rest of the writes wait.
    def full_body(task, count, waiting)
      started = Async::Promise.new
      call = lambda do |stream|
        stream.write("start")
        started.wait
        count.times { |i| writers << yield(stream, i.to_s) }
      end
      streaming = Protocol::HTTP::Body::Streamable::ResponseBody.new(call, nil)
      body = AsyncHelpers::INTERNAL::StreamingBody.bound(Protocol::HTTP::Response[200, {}, streaming]).body
      expect(body.read).to eq("start")
      started.resolve(true)
      wait_until(task, "the writes") { writers.size == count && writers.drop(slots).all?(&waiting) }
      body
    end

    # Yields the chunks for the example to read some and interrupt writers, and
    # expects those of the others.
    def expect_others_to_go_on(task, body, chunks = [])
      interrupted = yield chunks
      others = (writers - interrupted).map { |writer| writers.index(writer).to_s }
      reader = task.async { loop { chunks << body.read } }
      wait_until(task, "the other chunks") { (others - chunks).empty? }
    ensure
      reader&.stop
    end

    # Each read wakes the write that has waited longest, which is stopped then.
    it "go on after as many tasks as the queue holds were stopped when their turn came" do
      reactor do |task|
        body = full_body(task, (3 * slots) + 2, :alive?) do |stream, chunk|
          Async::Task.current.async { stream.write(chunk) }
        end
        expect_others_to_go_on(task, body) do |chunks|
          Array.new(slots) do
            chunks << body.read
            writers.find(&:alive?).tap(&:stop).tap(&:wait)
          end
        end
      ensure
        body&.close
      end
    end

    # Reading the queue empty wakes all but two of the writes.
    it "go on when all threads whose turn has come are interrupted" do
      reactor do |task|
        body = full_body(task, (2 * slots) + 2, ->(thread) { thread.status == "sleep" }) do |stream, chunk|
          Thread.new do
            stream.write(chunk)
          rescue StandardError
            nil
          end
        end
        expect_others_to_go_on(task, body) do |chunks|
          slots.times { chunks << body.read }
          writers[slots, slots].each { |thread| thread.raise("interrupted") }
        end
      ensure
        body&.close
        writers.each { |thread| thread.kill.join }
      end
    end

    it "send nothing when they are stopped before their turn" do
      reactor do |task|
        body = full_body(task, slots + 2, :alive?) do |stream, chunk|
          Async::Task.current.async { stream.write(chunk) }
        end
        writers[slots].tap(&:stop).wait
        chunks = Array.new(slots + 1) { body.read }
        expect(chunks).to eq([*0...slots, slots + 1].map(&:to_s))
      ensure
        body&.close
      end
    end

    it "end when they are stopped, also with nil for a chunk" do
      reactor do |task|
        body = full_body(task, slots + 1, :alive?) do |stream, chunk|
          Async::Task.current.async { stream.write(chunk == slots.to_s ? nil : chunk) }
        end
        writers.last.tap(&:stop).wait
        expect(writers.last.cancelled?).to be(true)
      ensure
        body&.close
      end
    end

    # The thread is held when it has given the first write its turn and looked for
    # more to do, so the turn that the second read allows is left to it.
    it "go on when room comes while another thread is about to have given a turn" do
      reactor do |task|
        body = full_body(task, slots + 2, :alive?) do |stream, chunk|
          Async::Task.current.async { stream.write(chunk) }
        end
        release = Thread::Queue.new
        held = false
        trace = TracePoint.new(:call, :c_call) do |event|
          next unless event.method_id == :unlock && Thread.current[:held]

          held = true
          release.pop
        end
        trace.enable
        reader = Thread.new do
          Thread.current[:held] = true
          body.read
        end
        wait_until(task, "the thread") { held }
        body.read
        release.close
        writers.last.wait
        expect(writers.last.completed?).to be(true)
      ensure
        trace&.disable
        release&.close
        reader&.join
        body&.close
      end
    end

    # The thread is killed as its write has just got its turn. It has a reactor of
    # its own, and an older error is on its way through the write's cleanup.
    it "let their thread end when it is killed while they handle an error" do
      reactor do |task|
        rescued = []
        trace = TracePoint.new(:call, :c_call) do |event|
          next unless event.method_id == :unlock

          trace.disable
          victim = Thread.current
          killer = Thread.new { victim.kill }
          Thread.pass while killer.alive?
        end
        body = full_body(task, 1, :alive?) do |stream, chunk|
          Thread.new do
            Sync do
              raise ArgumentError, "older"
            ensure
              trace.enable(target_thread: Thread.current)
              stream.write(chunk)
            end
          rescue ArgumentError => e
            rescued << e
          end
        end
        wait_until(task, "the thread") { !writers.first.alive? }
        expect([body.read, rescued]).to eq(["0", []])
      ensure
        trace&.disable
        body&.close
      end
    end

    it "end cancelled when a cancellation follows another interruption" do
      reactor do |task|
        went_on = []
        fibers = []
        body = full_body(task, slots + 1, :alive?) do |stream, chunk|
          Async::Task.current.async do
            fibers << Fiber.current
            stream.write(chunk)
          rescue IOError
            went_on << chunk
          end
        end
        body.read
        Fiber.scheduler.raise(fibers.last, IOError, "interrupted")
        writers.last.stop
        writers.last.wait
        expect([writers.last.cancelled?, went_on]).to eq([true, []])
      ensure
        body&.close
      end
    end

    # `Timeout.timeout` raises an exception that is no StandardError. It comes here
    # while the cancelled write lets its wake-up pass.
    it "end cancelled, and leave their cleanup's waits alone, when a timeout follows" do
      reactor do |task|
        slept = nil
        fibers = []
        body = full_body(task, slots + 1, :alive?) do |stream, chunk|
          Async::Task.current.async do
            fibers << Fiber.current
            stream.write(chunk)
          ensure
            start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            Async::Task.current.defer_cancel { sleep(0.05) }
            slept = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
          end
        end
        body.read
        writers.last.stop
        Fiber.scheduler.raise(fibers.last, Timeout::ExitException, "execution expired")
        writers.last.wait
        expect([writers.last.cancelled?, slept]).to match([true, be >= 0.05])
      ensure
        body&.close
      end
    end

    # A thread raises just as the cancelled write goes in line behind its wake-up.
    it "end cancelled when another thread interrupts their end" do
      reactor do |task|
        fibers = []
        body = full_body(task, slots + 1, :alive?) do |stream, chunk|
          Async::Task.current.async do
            fibers << Fiber.current
            stream.write(chunk)
          end
        end
        body.read
        interrupted = false
        trace = TracePoint.new(:call) do |event|
          next unless event.method_id == :push && event.self == Fiber.scheduler && Fiber.current == fibers.last

          trace.disable
          reactor = Thread.current
          interrupter = Thread.new { reactor.raise(IOError, "interrupted") }
          Thread.pass while interrupter.alive?
          interrupted = true
        end
        trace.enable(target_thread: Thread.current)
        writers.last.stop
        writers.last.wait
        expect([interrupted, writers.last.cancelled?]).to eq([true, true])
      ensure
        trace&.disable
        body&.close
      end
    end

    # The end wakes the write first. An application can raise this error, too.
    it "end with the application's own ClosedQueueError when that comes right after the end" do
      reactor do |task|
        raised = []
        slept = []
        fibers = []
        body = full_body(task, slots + 1, :alive?) do |stream, chunk|
          Async::Task.current.async do
            fibers << Fiber.current
            stream.write(chunk)
          rescue ClosedQueueError, IOError => e
            raised << e.class
            start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            sleep(0.05)
            slept << (Process.clock_gettime(Process::CLOCK_MONOTONIC) - start)
          end
        end
        body.close
        Fiber.scheduler.raise(fibers.last, ClosedQueueError, "the application's")
        writers.last.wait
        expect([raised, slept]).to match([[ClosedQueueError], [be >= 0.05]])
      end
    end

    # A thread that ends the response is held, and killed, while it wakes the first
    # write. That wake-up, once sent, would end the sleep. The second interruption
    # comes while the write waits for it. The thread still ends the last write.
    it "end cancelled, and leave their cleanup's waits alone, beside a thread that is about to wake them" do
      reactor do |task|
        slept = {}
        closed = []
        fibers = []
        body = full_body(task, slots + 3, :alive?) do |stream, chunk|
          Async::Task.current.async do
            fibers << Fiber.current
            stream.write(chunk)
          rescue Protocol::HTTP::Body::Writable::Closed
            closed << chunk
          ensure
            start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            Async::Task.current.defer_cancel { sleep(0.05) }
            slept[chunk] = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
          end
        end
        release = Thread::Queue.new
        held = false
        Fiber.scheduler.define_singleton_method(:unblock) do |*args|
          if Thread.current[:held]
            held = true
            release.pop
          end
          super(*args)
        end
        closer = Thread.new do
          Thread.current[:held] = true
          body.close
        end
        wait_until(task, "the thread") { held }
        first, second, last = writers.last(3)
        [first, second].each(&:stop)
        Fiber.scheduler.raise(fibers[-3], IOError, "interrupted")
        second.wait
        closer.kill
        release.close
        first.wait
        closer.join
        last.wait
        expect([first.cancelled?, second.cancelled?, closed, *slept.values_at(slots.to_s, (slots + 1).to_s)])
          .to match([true, true, [(slots + 2).to_s], be >= 0.05, be >= 0.05])
      ensure
        release&.close
        body&.close
      end
    end
  end

  # Ruby can crash when it wakes several waiters of one queue and the next of them
  # leaves meanwhile. That takes a thread switch within microseconds, so here the
  # scheduler makes the waiting thread leave while it wakes the task before it.
  # Another thread then writes over the stack that the first one had.
  describe "an application thread that is killed while the end of the response wakes the writes" do
    include PerturbedRequire

    # The thread may need a lock of whoever wakes the task, so its end is not
    # waited for without a limit.
    let(:kill_the_next) { <<~RUBY }
      $killed = 0
      Async::Scheduler.prepend(Module.new do
        def unblock(...)
          super
          thread, $next_waiter = $next_waiter, nil
          return unless thread

          thread.kill.join(0.1)
          Thread.new { fill(50) }.join
          $killed += 1
        end

        def fill(depth) = depth.zero? || "x".sub(/x/) { fill(depth - 1).to_s }
      end)
    RUBY

    let(:responses) { <<~'RUBY' }
      10.times do
        Sync do
          stream = nil
          written = 0
          call = lambda do |output|
            stream = output
            loop do
              output.write("x")
              written += 1
            end
          end
          streaming = Protocol::HTTP::Body::Streamable::ResponseBody.new(call, nil)
          response = Protocol::HTTP::Response[200, {}, streaming]
          body = ConnectRPC::Async.const_get(:Internal)::StreamingBody.bound(response).body
          body.read
          sleep 0.001 until written == 9
          thread = Thread.new { stream.write("x") }
          sleep 0.001 until thread.status == "sleep"
          Thread.new { $next_waiter = thread; stream.close }.join
          thread.join
          body.close
        end
      end
      puts "killed #{$killed}"
    RUBY

    # The crash would end the examples, too, so another process runs this.
    it "does not crash Ruby" do
      output = require_perturbed("connectrpc/async", kill_the_next, after: responses, seconds: 30)
      expect(output).to include("killed 10\n")
    end
  end
end

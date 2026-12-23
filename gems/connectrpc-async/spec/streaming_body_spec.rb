# frozen_string_literal: true

require "open3"
require "protocol/http/body/completable"
require "protocol/http/body/streamable"
require_relative "support/streaming_body_examples"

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
  end

  # Ruby can crash when it wakes several waiters of one queue and the next of them
  # leaves meanwhile. That takes a thread switch within microseconds, so here the
  # scheduler makes the waiting thread leave while it wakes the task before it.
  # Another thread then writes over the stack that the first one had.
  describe "an application thread that is killed while the end of the response wakes the writes" do
    let(:script) { <<~'RUBY' }
      require "connectrpc/async"
      Thread.new { sleep 20; abort "timed out" }
      Thread.report_on_exception = false
      killed = 0
      fill = ->(depth) { depth.zero? || "x".sub(/x/) { fill.(depth - 1).to_s } }
      Async::Scheduler.prepend(Module.new do
        define_method(:unblock) do |blocker, fiber|
          super(blocker, fiber)
          thread, $next_waiter = $next_waiter, nil
          next unless thread

          thread.kill.join
          Thread.new { fill.(50) }.join
          killed += 1
        end
      end)

      10.times do
        Sync do |task|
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
          sleep 0.001 until thread.stop?
          Thread.new { $next_waiter = thread; stream.close }.join
          body.close
        end
      end
      puts "killed #{killed}"
    RUBY

    # The crash would end the examples, too, so another process runs this.
    it "does not crash Ruby" do
      output, errors, status = Open3.capture3(RbConfig.ruby, "-e", script, rlimit_core: 0)
      expect([output, status.success?]).to eq(["killed 10\n", true]), "stderr: #{errors[0, 2_000]}"
    end
  end
end

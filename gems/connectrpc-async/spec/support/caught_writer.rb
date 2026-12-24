# frozen_string_literal: true

# Fails a client connection while a call is still one of its writers but has
# written its last frame. Retirement captures the call as a writer, and the call
# goes on to wait for its response before retirement decides what to cancel.
module CaughtWriter
  PATH = "/caught"
  # Bounds each wait that never ends when retirement waits for the call.
  WITHIN = 2
  # A GET's call writes its only frame itself. A POST's request body has a task
  # of its own, which gets the frame guard while the call is about to leave it.
  HEAD = ->(frame) { frame.is_a?(Protocol::HTTP2::HeadersFrame) }
  BODY = ->(frame) { frame.is_a?(Protocol::HTTP2::DataFrame) }
  STREAM_CREDIT = ->(frame) { frame.is_a?(Protocol::HTTP2::WindowUpdateFrame) && frame.stream_id.positive? }

  # `writer` is whether the call was a registered writer at the failure.
  Failure = Data.define(:writer, :resource)

  # Fails the connection of each request for PATH once `frame` accepts a frame
  # that it flushed, and after `before`, if any, has returned. Returns a queue
  # of the Failures, and counts the requests for PATH in `caught_requests`.
  # Connections must be built after this.
  def fail_caught_writer(frame: BODY, before: nil)
    failures = Thread::Queue.new
    started = @caught_requests = Thread::Queue.new
    spec = self
    observer = Object.new.extend(AsyncHelpers::INTERNAL::EngineObserver)
    observer.define_singleton_method(:request_started) do |stream, request|
      next unless request.path == PATH

      started << true
      call = Async::Task.current
      connection = stream.connection
      spec.engine_probe(connection).after_flush do |flushed|
        next unless frame.call(flushed) && !connection.resource.finished?

        before&.call(stream)
        failures << Failure.new(connection.writer_tasks.include?(call), connection.resource)
        CaughtWriter.abort(connection.resource)
      end
    end
    allow(AsyncHelpers::INTERNAL).to receive(:engine_observer).and_return(observer)
    failures
  end

  # Fails the first connection whose reader closes a stream with an error while
  # the stream's request body still uploads. Retirement then cancels the reader
  # as it stops the upload. Unlike other observers, this one yields. Returns a
  # queue with the closing stream.
  def fail_closing_reader
    failures = Thread::Queue.new
    observer = Object.new.extend(AsyncHelpers::INTERNAL::EngineObserver)
    observer.define_singleton_method(:stream_closed) do |stream, error|
      next unless error && stream.output_task&.alive? && failures.empty?

      failures << stream
      CaughtWriter.abort(stream.connection.resource)
    end
    allow(AsyncHelpers::INTERNAL).to receive(:engine_observer).and_return(observer)
    failures
  end

  # How many streams a request for PATH has started.
  def caught_requests = @caught_requests.size

  # From a task that the connection does not own, as an expired keepalive or a
  # sibling's failed write would. It runs until retirement has failed the
  # socket and yields.
  def self.abort(resource)
    Async::Task.new(Fiber.scheduler, transient: true, finished: false) do
      resource.abort(EOFError.new("end of file"))
    end.run
  end
end

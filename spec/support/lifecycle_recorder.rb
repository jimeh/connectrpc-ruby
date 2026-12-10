# frozen_string_literal: true

# Records every lifecycle callback of each call for the response start and
# request end examples on real hosts and transports; the core, Rack, Rails,
# testing, Async, Falcon and hyper specs share it. Callbacks run on hosts' and
# transports' own threads, tasks and fibers, so the log is guarded and each
# finished call is queued for a bounded wait.
class LifecycleRecorder
  NAMES = { message_received: :received, message_sent: :sent, processing_finished: :processing }.freeze
  OFFSETS = %i[response_started request_ended].freeze

  # Success traces per role and shape: unary, single-message gRPC unary,
  # server streams with two replies, client streams of two messages, and
  # lockstep bidi streams of two messages ended by the client's close.
  UNARY_SERVER = [[:start], [:received], [:response_started, 200], [:sent], [:processing], [:finished]].freeze
  UNARY_CLIENT = [[:start], [:sent], [:response_started, 200], [:received], [:processing], [:finished]].freeze
  SINGLE_SERVER = [[:start], [:received], [:request_ended], [:response_started, 200], [:sent], [:processing],
                   [:finished]].freeze
  SINGLE_CLIENT = [[:start], [:sent], [:request_ended], [:response_started, 200], [:received], [:processing],
                   [:finished]].freeze
  SS_SERVER = [[:start], [:received], [:request_ended], [:response_started, 200], [:sent], [:sent], [:processing],
               [:finished]].freeze
  SS_CLIENT = [[:start], [:sent], [:request_ended], [:response_started, 200], [:received], [:received],
               [:processing], [:finished]].freeze
  CS_SERVER = [[:start], [:received], [:received], [:request_ended], [:response_started, 200], [:sent],
               [:processing], [:finished]].freeze
  CS_CLIENT = [[:start], [:sent], [:sent], [:request_ended], [:response_started, 200], [:received], [:processing],
               [:finished]].freeze
  BIDI_SERVER = [[:start], [:received], [:response_started, 200], [:sent], [:received], [:sent], [:request_ended],
                 [:processing], [:finished]].freeze
  BIDI_CLIENT = [[:start], [:sent], [:response_started, 200], [:received], [:sent], [:received], [:request_ended],
                 [:processing], [:finished]].freeze

  attr_reader :errors

  def initialize
    @lock = Mutex.new
    @calls = []
    @finished = Thread::Queue.new
    @errors = Thread::Queue.new
  end

  def instrumentation = ConnectRPC::Instrumentation.new(subscribers: [self], on_error: ->(error) { @errors << error })

  def start(call)
    entry = { role: call.role, log: [[:start]] }
    @lock.synchronize { @calls << entry }
    observer(entry)
  end

  # Blocks, under a bounded deadline, until `count` calls of `role` have
  # finished. Thread::Queue waits yield to the fiber scheduler in a reactor.
  def await(role, count = 1, timeout: 10)
    expires = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    while finished(role) < count
      remaining = expires - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      raise "Timed out waiting for #{count} finished #{role} call(s); log: #{logs.inspect}" unless remaining.positive?

      @finished.pop(timeout: remaining)
    end
  end

  # One call's callbacks in order: each response start as its HTTP status,
  # other callbacks by name.
  def trace(role, index = 0)
    entry = entries(role).fetch(index) { raise "No #{role} call #{index}; log: #{logs.inspect}" }
    @lock.synchronize do
      entry[:log].map { |name, record| name == :response_started ? [name, record.http_status] : [name] }
    end
  end

  # A trace with each run of repeated sends collapsed into one entry, for
  # uploads that write until a write fails.
  def squeezed(role, index = 0) = trace(role, index).chunk_while { |a, b| a == b && a == [:sent] }.map(&:first)

  def calls(role) = entries(role).size
  def completion(role, index = 0) = entries(role).fetch(index)[:completion]

  # Every new record's offset is a Float from the handle's start, no later
  # than its call's completion.
  def offsets_valid?
    @lock.synchronize do
      @calls.all? do |entry|
        duration = entry[:completion]&.duration
        entry[:log].all? { |name, record| !OFFSETS.include?(name) || offset?(record, duration) }
      end
    end
  end

  def logs = @lock.synchronize { @calls.map { |entry| [entry[:role], entry[:log].map(&:first)] } }
  def empty? = @lock.synchronize { @calls.empty? }

  def record(entry, name, value = nil)
    @lock.synchronize { entry[:log] << [name, value] }
  end

  def finish(entry, completion)
    @lock.synchronize do
      entry[:completion] = completion
      entry[:log] << [:finished]
    end
    @finished << entry[:role]
  end

  private

  def offset?(record, duration)
    record.offset.is_a?(Float) && record.offset >= 0 && (duration.nil? || record.offset <= duration)
  end

  def entries(role) = @lock.synchronize { @calls.select { |entry| entry[:role] == role } }
  def finished(role) = @lock.synchronize { @calls.count { |entry| entry[:role] == role && entry[:completion] } }

  def observer(entry)
    recorder = self
    Object.new.tap do |observer|
      OFFSETS.each do |name|
        observer.define_singleton_method(name) { |record| recorder.record(entry, name, record) }
      end
      NAMES.each { |callback, name| observer.define_singleton_method(callback) { |*| recorder.record(entry, name) } }
      observer.define_singleton_method(:finished) { |completion| recorder.finish(entry, completion) }
    end
  end
end

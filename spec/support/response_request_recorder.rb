# frozen_string_literal: true

# Records every lifecycle callback, per role, for real host and transport specs.
# Hosts deliver callbacks on their own threads, so the log is synchronized and
# each new entry signals a bounded wait.
class ResponseRequestRecorder
  CALLBACKS = %i[processing_finished message_received message_sent response_started request_ended finished].freeze

  def initialize(timeout: 5)
    @timeout = timeout
    @lock = Mutex.new
    @entries = []
    @signals = Thread::Queue.new
  end

  def instrumentation = ConnectRPC::Instrumentation.new(subscribers: [subscriber])

  def subscriber
    recorder = self
    Object.new.tap do |subscriber|
      subscriber.define_singleton_method(:start) do |call|
        role = call.role
        recorder.record(role, :start, call)
        Object.new.tap do |observer|
          CALLBACKS.each do |name|
            observer.define_singleton_method(name) { |value| recorder.record(role, name, value) }
          end
        end
      end
    end
  end

  def record(role, name, value)
    @lock.synchronize { @entries << [role, name, value].freeze }
    @signals << true
    nil
  end

  def entries = @lock.synchronize { @entries.dup }

  # Waits until the role has logged `name` `count` times.
  def await(role, name = :finished, count: 1)
    deadline = clock + @timeout
    until entries.count { |entry| entry.first(2) == [role, name] } >= count
      remaining = deadline - clock
      raise "Timed out waiting for #{role} #{name}; saw #{trace(role).inspect}" unless remaining.positive?

      @signals.pop(timeout: remaining)
    end
    self
  end

  # A role's callback names in order, with each response start as [name, HTTP status].
  def trace(role)
    entries.filter_map do |entry_role, name, value|
      next unless entry_role == role

      name == :response_started ? [name, value.http_status] : name
    end
  end

  def values(role, name) = entries.filter_map { |entry| entry.last if entry.first(2) == [role, name] }

  # Every response start and request end record the role logged.
  def offsets(role)
    (values(role, :response_started) + values(role, :request_ended)).map(&:offset)
  end

  private

  def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
end

# frozen_string_literal: true

require_relative "http1_cancellation_client"

# Server Context cancellation over Falcon's native HTTP/1.1 path, the HTTP/1.1
# counterpart of connectrpc-async's "HTTP/2 server cancellation" examples.
# Handlers record their Context and a listener run, then wait for a release;
# the probe records each call's processing outcome, its delivery and every
# on_error report. Watchers are observed through their private state.
module HTTP1CancellationHelpers
  include HTTP1CancellationClient

  def cancellation_probe
    { events: [], contexts: {}, outcomes: [], deliveries: [], errors: [], entered: Async::Queue.new,
      listeners: {}, listener_tasks: {}, release: Hash.new { |hash, key| hash[key] = Async::Queue.new } }
  end

  # Unary calls named hold* and every Watch record their Context and a
  # listener run, then wait for their release. A Watch named early* first
  # sends one message, which publishes its head. A released Watch sends one
  # message, or, released with :flood, sends until a send fails. Collect
  # records its entry and waits before it reads, then records each message
  # and waits again at EOF. Each records whether its Context was cancelled
  # when it unwound.
  def cancellation_server(probe)
    echo = lambda do |message, context|
      next message unless message.name.start_with?("hold")

      begin
        held(probe, message.name, context)
        probe[:release][message.name].dequeue
        message
      ensure
        probe[:events] << [:unwound, message.name, context.cancelled?]
      end
    end
    watch = lambda do |message, output, context|
      output.send_message(message) if message.name.start_with?("early")
      held(probe, message.name, context)
      if probe[:release][message.name].dequeue == :flood
        loop do
          probe[:events] << [:sending, message.name]
          output.send_message(message)
        end
      else
        output.send_message(message)
      end
    ensure
      probe[:events] << [:unwound, message.name, context.cancelled?]
    end
    collect = lambda do |reader, context|
      held(probe, "collect", context)
      probe[:release]["collect"].dequeue
      names = []
      while (message = reader.receive)
        probe[:events] << [:received, message.name]
        names << message.name
      end
      probe[:entered].enqueue("collect-eof")
      probe[:release]["collect-eof"].dequeue
      AsyncHelpers::MESSAGE.new(name: names.join(","))
    ensure
      probe[:events] << [:unwound, "collect", context.cancelled?]
    end
    services = [AsyncHelpers::ECHO::SERVICE, ConnectRPC::Service.new(name: WATCH.service, rpcs: [WATCH, COLLECT])]
    handlers = AsyncHelpers::ECHO.handlers(echo: echo, fail: ->(message, _context) { message })
    ConnectRPC::Server.new(
      services: services, binding: ConnectRPC::Bindings::GoogleProtobuf.new, protocol: %i[connect grpc_web],
      handlers: handlers.merge(WATCH.path => watch, COLLECT.path => collect),
      instrumentation: cancellation_instrumentation(probe), on_error: ->(error) { probe[:errors] << error }
    )
  end

  def held(probe, name, context)
    probe[:contexts][name] = context
    probe[:events] << [:entered, name]
    context.on_cancel do
      probe[:events] << [:listener, name]
      probe[:listener_tasks][name] = Async::Task.current
      probe[:listeners][name]&.call
    end
    probe[:entered].enqueue(name)
  end

  def cancellation_instrumentation(probe)
    subscriber = Object.new
    subscriber.define_singleton_method(:start) do |_call|
      Object.new.tap do |observer|
        observer.define_singleton_method(:processing_finished) { |outcome| probe[:outcomes] << outcome }
        observer.define_singleton_method(:finished) do |completion|
          probe[:deliveries] << completion.delivery
          probe[:events] << [:delivered, completion.delivery]
        end
      end
    end
    ConnectRPC::Instrumentation.new(subscribers: [subscriber])
  end

  # The call's entry, listener and unwind, in order.
  def call_trace(probe, name)
    probe[:events].select { |event| event[1] == name && %i[entered listener unwound].include?(event[0]) }
  end

  def cancelled_first(name) = [[:entered, name], [:listener, name], [:unwound, name, true]]
  def uncancelled(name) = [[:entered, name], [:unwound, name, false]]

  # Every HTTP/1.1 watcher, in creation order.
  def observe_watchers
    watchers = []
    allow(ConnectRPC::Falcon.const_get(:HTTP1Watcher)).to receive(:new).and_wrap_original do |constructor, *args|
      constructor.call(*args).tap { |watcher| watchers << watcher }
    end
    watchers
  end

  def wait_state(task, watchers, state, index: 0)
    wait_observed(task, "watcher #{index} #{state}", ->(observed) { observed == state }) do
      watchers[index]&.state
    end
  end

  def wait_event(task, probe, event)
    wait_until(task, "#{event.inspect}; events #{probe[:events]}") { probe[:events].include?(event) }
  end
end

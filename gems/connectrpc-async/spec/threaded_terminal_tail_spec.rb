# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("../../../spec/fixtures/generation/ruby", __dir__))
require "generation/streaming_connect"
require_relative "support/threaded_stream_helpers"
require_relative "support/per_call_helpers"

# A library server sends its terminal envelope before processing_finished
# observers run, and its HTTP EOF waits for them. Under an RPC deadline, the
# client accepts that late EOF however long after the terminal it arrives
# (#102).
RSpec.describe "ThreadedTransport and PerCallTransport Connect terminal tail" do
  include ThreadedStreamHelpers
  include PerCallHelpers

  let(:observing) { Thread::Queue.new }
  let(:release) { Thread::Queue.new }
  let(:tail) { Thread::Queue.new }

  # A host whose processing_finished observer holds each stream's HTTP EOF
  # until the example releases it.
  def observed_host
    observing = self.observing
    release = self.release
    observer = Object.new
    observer.define_singleton_method(:processing_finished) do |_|
      observing << true
      # Thread::Queue#pop yields to the host reactor's fiber scheduler.
      release.pop(timeout: 10) or raise "observer release not signaled"
    end
    subscriber = Object.new
    subscriber.define_singleton_method(:start) { |_| observer }
    instrumentation = ConnectRPC::Instrumentation.new(subscribers: [subscriber])
    threaded_host(server: mixed_server(instrumentation: instrumentation))
  end

  # Signals once the client session enters its HTTP tail, on the caller.
  def observe_tail
    tail = self.tail
    allow_any_instance_of(ConnectRPC.const_get(:Streaming)::Session)
      .to receive(:verify_tail).and_wrap_original do |original, expires|
        tail << true
        original.call(expires)
      end
  end

  def watched(transport, origin)
    names = []
    mixed_client(transport, origin).watch(item("late"), timeout: 60) do |reader|
      reader.each { |message| names << message.name }
    end
    names
  rescue ConnectRPC::Error => e
    e
  end

  {
    "ThreadedTransport" => ->(origin, helpers, call) { Thread.new { call.call(helpers.threaded(origin: origin)) } },
    "PerCallTransport from a plain thread" => ->(_, helpers, call) { Thread.new { call.call(helpers.per_call) } },
    "PerCallTransport inside a reactor" => lambda { |_, helpers, call|
      Thread.new { Sync { call.call(helpers.per_call) } }
    }
  }.each do |name, start|
    it "accepts EOF held past one second after the terminal through #{name}" do
      host = observed_host
      origin = "http://127.0.0.1:#{host.peer.port}"
      observe_tail
      transports = Thread::Queue.new
      caller = start.call(origin, self, lambda { |transport|
        transports << transport
        watched(transport, origin)
      })
      expect(observing.pop(timeout: 10)).to be(true)
      expect(tail.pop(timeout: 10)).to be(true)
      # Elapsed real time is the behavior under test: EOF later than the
      # former one-second tail bound, after the client's tail read started.
      sleep 1.2
      release << true
      expect(caller.join(10)&.value).to eq(["late"])
    ensure
      release << true
      transport = transports&.pop(timeout: 0)
      transport.close(grace: 0) if transport.respond_to?(:close)
      host&.stop
    end
  end
end

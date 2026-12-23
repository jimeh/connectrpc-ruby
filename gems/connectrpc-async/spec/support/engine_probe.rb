# frozen_string_literal: true

require_relative "helpers"
require_relative "engine_inventory"
require_relative "engine_probe/upstream"
require_relative "engine_probe/owned"

# What a spec may ask or make of an HTTP/2 connection or stream that only its
# engine knows: open streams, windows, queued frames, reader and writer state,
# and the points in its work a spec waits at. Specs reach an engine only
# through here and the methods the seam names (D1 in docs/plans/http2-engine.md),
# so one spec runs on every engine. Each engine has one file in engine_probe/
# that knows its internals; Upstream's documents what each method promises.
module EngineProbe
  ENGINES = [Upstream, Owned].freeze
  # The variable that selects the engine.
  VARIABLE = AsyncHelpers::INTERNAL::H2::VARIABLE

  # The server engine of every connection one example made, in this process and
  # the worker processes it started. Each example has its own record in fiber
  # storage, which the threads, tasks and processes it starts inherit, so a
  # connection that an earlier example's leftover thread makes late never
  # counts for the running one.
  class Served
    def initialize
      @lock = Mutex.new
      @names = []
      @watchers = []
    end

    # Called by the connection's own thread once its resource owns it, before
    # it reads the peer's preface.
    def connected(connection)
      engine = EngineProbe.engine_of(connection)
      return if engine && !engine.server?(connection)

      watchers = @lock.synchronize { @watchers.dup }
      watchers.each { |watcher| watcher.call(connection) }
      record(engine ? engine::NAME : "unknown (#{connection.class})")
    end

    def record(name) = @lock.synchronize { @sink ? @sink.call(name) : @names << name }

    # In a forked worker, reports each name instead of recording it.
    def forward(&sink) = @lock.synchronize { @sink = sink }

    # Yields each server connection of the example as it is made.
    def watch(&watcher) = @lock.synchronize { @watchers << watcher }

    def names = @lock.synchronize { @names.dup }
  end

  # Reports the connections a Host, ServerSession or Falcon worker makes.
  module Observed
    def connection=(connection)
      super
      EngineProbe.served&.connected(connection) if connection
    end
  end

  class << self
    # The record of the example whose fiber, thread, task or worker this is.
    def served = Fiber[:connectrpc_engines_served]
    def start_record = Fiber[:connectrpc_engines_served] = Served.new

    # The engine a connection says it is, or nil for one no engine made.
    def engine_of(connection)
      name = connection.engine.name if connection.respond_to?(:engine)
      ENGINES.find { |candidate| name == candidate::NAME }
    end

    def for_connection(connection)
      engine = engine_of(connection) or raise ArgumentError, "no HTTP/2 engine of ours made #{connection.class}"
      engine::ConnectionProbe.new(connection)
    end

    # A request or response body of ours. Upstream's are every other kind.
    def for_body(body) = (ENGINES.find { |candidate| candidate.body?(body) } || Upstream)::BodyProbe.new(body)

    def for_stream(stream)
      engine = ENGINES.find { |candidate| candidate.stream?(stream) }
      engine or raise ArgumentError, "no HTTP/2 engine of ours made #{stream.class}"
      engine::StreamProbe.new(stream)
    end

    def expected = ENV.fetch(VARIABLE, "upstream")

    # The engine this run selects, for the specs that build one themselves.
    def selected
      ENGINES.find do |engine|
        expected == engine::NAME
      end or raise ArgumentError, "no probe for engine #{expected.inspect}"
    end

    # What a TracePoint event says about a connection the spec cannot reach
    # yet: [:reader_starting, connection], [:reader_started, connection,
    # reader], [:disposing, connection, error], or nil. Every engine is asked,
    # since a client connection is upstream's whichever server engine runs.
    def lifecycle(event) = ENGINES.lazy.filter_map { |engine| engine.lifecycle(event) }.first

    # Whether the selected server engine makes the approved change `name`
    # (engine_inventory.yml's changes) to the example with `metadata`. A client
    # example keeps upstream's expectations: that role has one engine.
    def change?(metadata, name)
      metadata[:h2_change] == name && %i[server both].include?(metadata[:h2_role]) &&
        selected::CHANGES.include?(name)
    end

    # Why `names`, the engines that served an example, are no evidence that
    # `fields`, its inventory entry, holds on `expected`; nil when they are.
    def mismatch(fields, names, expected = self.expected)
      return unless fields && fields["engine"] == "any" && %w[server both].include?(fields["role"])
      return "no server connection of ours served this example" if names.empty?

      others = names.uniq - [expected]
      "expected the #{expected} engine, but #{others.join(' and ')} served a connection" if others.any?
    end

    # Examples that belong to one engine run only when it is selected.
    def exclude_unselected(config)
      others = ENGINES.map { |engine| engine::NAME.to_sym } - [expected.to_sym]
      config.filter_run_excluding(h2_engine: ->(engine) { others.include?(engine) })
    end

    # Tags each example with its inventory fields and, for one that applies to
    # every engine's server, fails it unless `expected` served it throughout.
    # A file outside the inventory, such as a soak control, is left alone.
    def configure(config, inventory)
      config.include(self)
      exclude_unselected(config)
      config.define_derived_metadata do |metadata|
        next unless metadata.key?(:example_group)

        fields = inventory.classify_example(metadata) or next
        metadata.merge!(EngineInventory.tags(fields))
      end
      config.prepend_before { EngineProbe.start_record }
      config.append_after do |example|
        next if example.exception || example.pending? || example.skipped?

        problem = EngineProbe.mismatch(inventory.classify_example(example.metadata), EngineProbe.served.names)
        raise "#{problem} (engine_inventory.yml says engine: any)" if problem
      end
    end
  end

  AsyncHelpers::INTERNAL::Resource.prepend(Observed)

  def engine_probe(connection) = EngineProbe.for_connection(connection)
  def stream_probe(stream) = EngineProbe.for_stream(stream)

  # Tasks blocked on a connection's frame guard, including unsent dispatchers
  # that are deliberately not registered as retirement writers.
  def guard_waiters(connection) = engine_probe(connection).waiting_writers

  # A server connection of ours on `io`, without a host: it reads the peer's
  # preface, answers with `settings` and starts its reader. Both factories'
  # connections end with `close`, given the reason if there is one.
  def engine_server(io, settings, parent:)
    EngineProbe.selected.server(io, settings, parent: parent).tap { |made| EngineProbe.served.connected(made) }
  end

  # Stream 1 of a server connection of ours that has read nothing from `io`.
  def engine_server_stream(io)
    EngineProbe.selected.server_stream(io).tap { |stream| EngineProbe.served.connected(stream.connection) }
  end

  # A client connection of ours on `io`, without a transport: it sends the
  # preface and starts its reader. The client half has one engine until the
  # plan's phase 6.
  def engine_client(io, settings, parent:) = Upstream.client(io, settings, parent: parent)

  # Stream 1 of a client connection of ours that has sent nothing on `io`.
  def engine_client_stream(io) = Upstream.client_stream(io)

  # Yields each server connection this example makes, once its resource owns
  # it and before it has read anything.
  def on_server_connection(&) = EngineProbe.served.watch(&)

  # One of the server engine's fixed bounds, and its replacement for this
  # example; see Upstream::BOUNDS.
  def engine_bound(name) = EngineProbe.selected.bound(name)
  def stub_engine_bound(name, value) = EngineProbe.selected.stub_bound(self, name, value)

  # Keeps the server's reader from pausing after a large field list, for an
  # example whose clock only it moves: there the pause would never end.
  def without_header_list_pause = EngineProbe.selected.without_header_list_pause(self)

  # Whether the selected server engine makes the approved change `name` to
  # the running example, which then states the engine's own expectation.
  def engine_change?(name) = EngineProbe.change?(RSpec.current_example.metadata, name)

  # The PING payload with which `role`'s engine measures bandwidth. The client
  # has one engine until the plan's phase 6, so a client example's is upstream's.
  def bandwidth_ping(role = RSpec.current_example.metadata[:h2_role])
    (role == :client ? Upstream : EngineProbe.selected)::BANDWIDTH_PING
  end
end

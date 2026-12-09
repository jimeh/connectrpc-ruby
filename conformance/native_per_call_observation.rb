# frozen_string_literal: true

require_relative "native_threaded_observation"

module Conformance
  # Observes the private inner transports PerCallTransport builds for the
  # adapter's one active request. The adapter runs requests one at a time, so
  # the active observation is process-wide.
  module PerCallInnerObservation
    PER_CALL = ConnectRPC::Async::PerCallTransport
    OWNER = ConnectRPC::Async::ThreadedTransport.const_get(:OWNER)

    class << self
      attr_reader :observation

      def begin(observation)
        @lock = Mutex.new
        @inners = []
        @owners = []
        @observation = observation
      end

      def record(inner) = @lock.synchronize { @inners << inner }
      def inners = @lock.synchronize { @inners.dup }

      # A threaded front or an inline scope task the call created, recorded
      # whether or not it went on to build an inner transport.
      def record_owner(owner) = @lock.synchronize { @owners << owner }
      def owners = @lock.synchronize { @owners.dup }

      # Every owner thread a threaded front started has exited, or an inline
      # scope task finished with no unfinished descendant.
      def released?(owner)
        if owner.is_a?(PER_CALL.const_get(:Threaded))
          Array(owner.instance_variable_get(:@engines)).none? { |engine| engine.thread.alive? }
        else
          owner.finished? && pending(owner).empty?
        end
      end

      def finish
        @observation = nil
      end

      private

      def pending(task)
        task.children.to_a.flat_map { |child| [*(child unless child.finished?), *pending(child)] }
      end
    end

    # ThreadedInnerObservation supplies the scope wrappers and closed facts;
    # this sets their observation for per-call inners.
    def initialize(**)
      super
      front = Thread.current.thread_variable_get(OWNER)
      return unless is_a?(PER_CALL.const_get(:Inline)) || front.is_a?(PER_CALL.const_get(:Threaded))

      @per_call_front = front
      @observation = PerCallInnerObservation.observation
      PerCallInnerObservation.record(self) if @observation
    end

    # Read when the transport returns, without joining anything: every owner
    # thread the front started must already have exited and the scope task
    # finished.
    def boundary_facts
      if @per_call_front
        closed_facts.merge(path: "threaded", released: PerCallInnerObservation.released?(@per_call_front))
      else
        closed_facts.merge(path: "inline", released: PerCallInnerObservation.released?(@scope))
      end
    end
  end

  # Records the owners of each call before any inner exists: a threaded front
  # as it is built, and an inline scope task once its teardown has run. A call
  # cancelled before it built an inner still owned them.
  module PerCallOwnerObservation
    module Threaded
      def initialize(**)
        PerCallInnerObservation.record_owner(self) if PerCallInnerObservation.observation
        super
      end
    end

    module Inline
      private

      def finish_inline(inner, scope, release, deadline)
        super
      ensure
        PerCallInnerObservation.record_owner(scope) if PerCallInnerObservation.observation
      end
    end
  end
  ConnectRPC::Async::PerCallTransport.const_get(:Threaded).prepend(PerCallOwnerObservation::Threaded)
  ConnectRPC::Async::PerCallTransport.prepend(PerCallOwnerObservation::Inline)
  inline = ConnectRPC::Async::PerCallTransport.const_get(:Inline)
  inline.prepend(ThreadedInnerObservation)
  [inline, ConnectRPC::Async::ThreadedTransport.const_get(:Inner)].each do |inner|
    inner.prepend(PerCallInnerObservation)
  end

  class ObservedPerCallTransport < ConnectRPC::Async::PerCallTransport
    def initialize(observation:, **)
      @observation = observation
      # The transport freezes itself; this holder keeps the exit facts.
      @exit_facts = []
      super(**)
    end

    def call(...)
      @observation.observe(:transport) { at_exit_facts { super } }
    end

    def open_stream(...)
      @observation.observe(:transport) { at_exit_facts { super } }
    end

    def open_grpc_stream(...)
      @observation.observe(:transport) { at_exit_facts { super } }
    end

    # The facts captured as the adapter's one transport call returned. A case
    # that never reached the transport has none, so they are read now.
    def closed_facts = @exit_facts.last || boundary_facts

    private

    def at_exit_facts
      yield
    ensure
      @exit_facts << boundary_facts
    end

    # Every inner transport the call built, as it stood at that moment. A call
    # rejected or cancelled before construction built none; its owners must
    # still have been released. Owners are sampled first: an owner still
    # running could build an inner after the inners are read, but one that has
    # exited already recorded every inner it built.
    def boundary_facts
      owners_released = PerCallInnerObservation.owners.all? { |owner| PerCallInnerObservation.released?(owner) }
      inners = PerCallInnerObservation.inners.map(&:boundary_facts)
      { **inner_facts(inners), released: owners_released && inners.all? { |inner| inner.fetch(:released) } }
    end

    def inner_facts(inners)
      { **all_of(inners, %i[tasks_finished streams_closed resources_finished lifetime_children_finished]),
        **%i[calls acquiring].to_h { |fact| [fact, inners.sum { |inner| inner.fetch(fact) }] },
        state: closed?(inners) ? :closed : :open, raw_closed: inners.none? { |inner| inner[:raw_closed] == false },
        inners: inners.size, paths: inners.map { |inner| inner.fetch(:path) }.uniq, socket_interruption: nil }
    end

    def all_of(inners, facts) = facts.to_h { |fact| [fact, inners.all? { |inner| inner.fetch(fact) }] }

    def closed?(inners) = inners.all? { |inner| inner.fetch(:state) == :closed }
  end
end

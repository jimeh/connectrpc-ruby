# frozen_string_literal: true

require_relative "native_threaded_ledger"

module Conformance
  # The ThreadedTransport client inventories, through PerCallTransport on one
  # execution path. Each call's own cleanup was complete when it returned.
  class NativePerCallLedger < NativeThreadedLedger
    def initialize(path:, **)
      @path = path
      super(**)
    end

    private

    # Every inner transport closed and every owner thread or scope task the
    # call created was released before the call returned. Every inner a case
    # built ran on this path. A case that reached the transport built at least
    # one, unless its cancellation ended the transport call first: the source
    # was cancelled and the transport itself raised canceled. Core rechecks
    # cancellation after the transport returns, so the library result alone
    # cannot tell a late cancellation from an early one.
    def validate_client_lifetimes!(events)
      events.select { |event| event.fetch("event") == "native_closed_lifetime" }.each do |event|
        verify(event.fetch("released"), "Per-call owner or scope outlived the call")
        verify(event.fetch("raw_closed"), "Per-call raw socket leaked")
        inners = event.fetch("inners")
        if event.fetch("counts").dig("transport", "entries").to_i.positive?
          verify(inners.positive? || canceled_in_transport?(event, events),
                 "Per-call transport returned without an inner")
          verify(event.fetch("paths") == (inners.zero? ? [] : [@path]), "Per-call ran on the wrong path")
        else
          verify(inners.zero?, "Per-call inner built outside the transport")
        end
      end
      NativeLifetimes.instance_method(:validate_client_lifetimes!).bind_call(self, events)
      validate_threads!(events)
    end

    def canceled_in_transport?(closed, events)
      exits = events.select do |event|
        event.fetch("event") == "native_scope_exit" && event["name"] == closed.fetch("name") &&
          event["phase"] == "transport"
      end
      closed.fetch("source_canceled") && !exits.empty? && exits.all? { |event| event["code"] == "canceled" }
    end

    # Inline, every scope runs in the adapter's reactor; threaded, as for
    # ThreadedTransport.
    def validate_threads!(events)
      return super unless @path == "inline"

      events.select { |event| event.fetch("event") == "native_scope_enter" }.each do |event|
        verify(event.fetch("thread") == "owner", "Inline #{event.fetch('phase')} scope ran outside the reactor")
      end
    end
  end
end

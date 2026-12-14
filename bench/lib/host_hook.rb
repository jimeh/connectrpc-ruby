# frozen_string_literal: true

module Bench
  # The benchmark-only entry hook for phase 2's Ruby hosts. Native hosts
  # reach the core Server through #call, #call_stream, #call_grpc or
  # #call_grpc_web, by protocol and route (connectrpc-async's Application),
  # and ConnectRPC::Rack through #call. HookedServer reports each request's
  # headers to its observer at whichever of these it enters first, then
  # dispatches unchanged; a nested entry (#call_stream falling back to
  # #call) is not counted again. The library itself is unchanged. Load it
  # after ConnectRPC::Server.
  module HostHook
    ENTRIES = %i[call call_stream call_grpc call_grpc_web].freeze
    # Fiber-local, as each request runs in its own fiber or thread.
    ACTIVE = :bench_host_hook_active

    ENTRIES.each do |entry|
      define_method(entry) do |**options|
        return super(**options) if Thread.current[ACTIVE]

        Thread.current[ACTIVE] = true
        begin
          @bench_observer.hooked(options.fetch(:headers))
          super(**options)
        ensure
          Thread.current[ACTIVE] = nil
        end
      end
    end
  end

  # A ConnectRPC::Server whose entries report to observer.hooked(headers).
  class HookedServer < ::ConnectRPC::Server
    prepend HostHook

    def initialize(observer:, **)
      @bench_observer = observer
      super(**)
    end
  end
end

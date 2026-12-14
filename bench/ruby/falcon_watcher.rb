# frozen_string_literal: true

module Bench
  # Benchmark-only instrumentation of connectrpc-falcon's HTTP/1.1 watcher
  # (docs/plans/benchmarks.md, D1 "Falcon watcher ablation"). It counts
  # HTTP1Watcher#start, and with `patched: true` makes the resource's private
  # `watch` return before it builds or starts a watcher, so a patched run
  # must count zero starts and an unpatched one more than zero. Both
  # bench/ruby/falcon_server.rb and gems/connectrpc-falcon/scripts/
  # http1_benchmark.rb load it into the server process after the Falcon
  # package. The library itself is unchanged.
  module FalconWatcher
    @starts = 0
    @installed = nil

    # Counts each watcher start. Falcon runs one reactor thread here, and
    # other threads only read the count.
    module Counting
      def start(watch_loop)
        FalconWatcher.started
        super
      end
    end

    module Disabled
      private

      def watch = nil
    end

    class << self
      attr_reader :starts, :installed

      def install(patched:)
        raise ArgumentError, "the watcher instrumentation is already installed (#{@installed})" if @installed

        falcon = ::ConnectRPC::Falcon
        falcon.const_get(:HTTP1Watcher, false).prepend(Counting)
        falcon.const_get(:HTTP1Resource, false).prepend(Disabled) if patched
        @installed = patched ? "patched" : "unpatched"
      end

      def started = @starts += 1

      # Nil when the delta matches the variant, otherwise what is wrong.
      def check(delta)
        if @installed == "patched"
          "the patched server started #{delta} HTTP/1.1 watchers, expected 0" unless delta.zero?
        elsif !delta.positive?
          "the unpatched server started no HTTP/1.1 watcher, so the ablation measures nothing"
        end
      end
    end
  end
end

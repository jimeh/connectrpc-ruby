# frozen_string_literal: true

require_relative "../lib/check"
require_relative "../lib/control"
require_relative "../lib/environment"
require_relative "../lib/procfs"

module Bench
  # The real Ruby clients under test (docs/plans/benchmarks.md, D1): the
  # generated Peer client over each variant's transport, as an application
  # would build it. #load requires the libraries; #build constructs the
  # transport and client, so the first-call boundary can sit between them.
  class RubyClient
    PEER_BINDINGS = File.join(ROOT, "interop/grpc/ruby")
    # The client's configured encodings, set explicitly and recorded
    # (contract R8): Ruby clients cannot read the response's encoding
    # headers, so the Go server's ledger checks what crossed the wire.
    SEND_ENCODING = :identity
    ACCEPT_ENCODING = [:identity].freeze

    # What each variant's connection_observer gauges count (contract R7).
    GAUGE_NOTES = {
      async: "pending_calls includes calls waiting for HTTP/2 stream capacity; active counts connections",
      hyper: "pending_calls counts only callers waiting for a dial; active counts connections"
    }.freeze

    attr_reader :admission_budget

    def initialize(variant)
      @variant = variant
      @package, @connections, observed = variant_spec(variant)
      @observed = observed
      @admission_budget = @package == :async && @connections == :pooled ? 128 : nil
      @counts = nil
    end

    def load(_config)
      $LOAD_PATH.unshift(PEER_BINDINGS) unless $LOAD_PATH.include?(PEER_BINDINGS)
      require "connectrpc"
      require "connectrpc/bindings/google_protobuf"
      require "peer_connect"
      require "connectrpc/async" if @package == :async
      require "connectrpc/hyper" if @package == :hyper
      require "connectrpc/transports/net_http" if @package == :core
      facts = { "variant" => @variant, "package" => @package.to_s }
      facts["gauges"] = GAUGE_NOTES.fetch(@package) if @observed
      facts
    end

    # transport: the variant's transport unless given one (the self-test
    # passes an in-process transport).
    def build(config, transport: nil)
      origin = config.fetch("origin")
      @transport = transport || transport(origin, config["ca_file"])
      @message = ::Connectrpc::Grpcinterop::V1::Message
      @method = ::Connectrpc::Grpcinterop::V1::Peer::UNARY
      @client = ::ConnectRPC::Client.new(base_url: origin, binding: ::ConnectRPC::Bindings::GoogleProtobuf.new,
                                         transport: @transport, protocol: config.fetch("protocol").to_sym,
                                         encoding: SEND_ENCODING, accept_encoding: ACCEPT_ENCODING)
    end

    # A closed-loop call has a per-call timeout. An open-loop call has its
    # absolute expiry (CLOCK_MONOTONIC nanoseconds, the clock the Deadline's
    # default clock reads) and no timeout; its Deadline takes the budget
    # left at the last moment before the call, after the request is built,
    # so preparation and scheduling delay never extend it. The Deadline
    # reads the clock once more as it is built, which can add only the time
    # between two adjacent clock reads.
    def call(id, buffer, timeout_s:, expiry_ns:)
      metadata = { "bench-call" => id.to_s, "bench-size" => buffer.bytesize.to_s }
      request = @message.new(payload: buffer)
      response = if expiry_ns
                   deadline = ::ConnectRPC::Deadline.new((expiry_ns - Bench.now) / 1e9)
                   @client.call(@method, request, metadata: metadata, timeout: nil, deadline: deadline)
                 else
                   @client.call(@method, request, metadata: metadata, timeout: timeout_s)
                 end
      response.message.payload
    end

    def encodings = { "send" => SEND_ENCODING.to_s, "accept" => ACCEPT_ENCODING.map(&:to_s) }

    def classify(error) = Check.classify(error)

    # Recorded with the process environment after the client is built.
    def facts
      @package == :hyper ? { "hyper_runtime_threads" => Procfs.thread_names.count("hyper-runtime") } : {}
    end

    def gauges
      gauges = {}
      gauges.merge!(@counts) if @counts
      gauges["hyper_runtime_threads"] = Procfs.thread_names.count("hyper-runtime") if @package == :hyper
      gauges.empty? ? nil : gauges
    end

    def close
      @transport.close if @transport.respond_to?(:close)
    end

    private

    def variant_spec(variant)
      case variant
      when "hyper-pooled" then [:hyper, :pooled, false]
      when "hyper-pooled-observed" then [:hyper, :pooled, true]
      when "hyper-per-call" then [:hyper, :per_call, false]
      when "threaded" then [:async, :pooled, false]
      when "threaded-observed" then [:async, :pooled, true]
      when "per-call" then [:async, :per_call, false]
      when "net-http" then [:core, :per_call, false]
      else raise ArgumentError, "unknown Ruby client variant #{variant}"
      end
    end

    def observer
      return unless @observed

      lambda do |event|
        @counts = { "active" => event.active, "pending_calls" => event.pending_calls }
      end
    end

    def transport(origin, ca_file)
      case @package
      when :hyper
        ::ConnectRPC::Hyper::Transport.new(connections: @connections, ca_file: ca_file,
                                           connection_observer: observer)
      when :async
        if @connections == :pooled
          ::ConnectRPC::Async::ThreadedTransport.new(origin: origin, ca_file: ca_file, connection_observer: observer)
        else
          ::ConnectRPC::Async::PerCallTransport.new(ca_file: ca_file)
        end
      else
        ::ConnectRPC::Transports::NetHTTP.new(ca_file: ca_file)
      end
    end
  end
end

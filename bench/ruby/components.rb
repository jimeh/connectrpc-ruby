# frozen_string_literal: true

# D4's in-process component measurements (docs/plans/benchmarks.md), under
# the core bundle with no socket: the protobuf and ProtoJSON codec, envelope
# framing and gzip for each payload size, core client work through an
# in-process transport that returns a prepared response, and the harness's
# own call checker. Each reports wall time, thread CPU time
# (CLOCK_THREAD_CPUTIME_ID) and allocations per operation. They are isolated
# observations, never subtracted from an end-to-end result. Core server work
# is phase 2's. Run with `mise run bench:components`; results go to
# vendor/bench/<timestamp>-components/.
require "fileutils"
require "json"
require "stringio"
require_relative "../lib/check"
require_relative "../lib/control"
require_relative "../lib/environment"
require_relative "../lib/pattern"

$LOAD_PATH.unshift(File.join(Bench::ROOT, "interop/grpc/ruby"))
require "connectrpc"
require "connectrpc/bindings/google_protobuf"
require "peer_connect"

module Bench
  module Components
    SIZES = { "16b" => 16, "1k" => 1024, "64k" => 65_536, "1m" => 1_048_576 }.freeze
    # Operations per measurement, so each runs for a comparable time.
    ITERATIONS = { "16b" => 20_000, "1k" => 20_000, "64k" => 2_000, "1m" => 100 }.freeze
    LIMIT = 8 * 1_048_576
    MESSAGE = ::Connectrpc::Grpcinterop::V1::Message
    UNARY = ::Connectrpc::Grpcinterop::V1::Peer::UNARY

    module_function

    def measure(component, size, iterations, &)
      (iterations / 10).times(&)
      GC.start
      allocated = GC.stat(:total_allocated_objects)
      cpu = Process.clock_gettime(Process::CLOCK_THREAD_CPUTIME_ID, :nanosecond)
      wall = Bench.now
      iterations.times(&)
      wall = Bench.now - wall
      cpu = Process.clock_gettime(Process::CLOCK_THREAD_CPUTIME_ID, :nanosecond) - cpu
      { "component" => component, "payload" => size, "iterations" => iterations,
        "wall_ns_per_op" => (wall.to_f / iterations).round(1), "cpu_ns_per_op" => (cpu.to_f / iterations).round(1),
        "allocations_per_op" => ((GC.stat(:total_allocated_objects) - allocated).to_f / iterations).round(2) }
    end

    def reader(bytes)
      input = StringIO.new(bytes)
      input.define_singleton_method(:read) { |length, **| super(length) }
      input
    end

    # Envelope framing has no public API, so this measures the private
    # Framing the library itself uses for every envelope.
    FRAMING = ConnectRPC.const_get(:Streaming, false)::Framing

    def framing(input: nil, output: nil, encoding: :identity)
      FRAMING.new(input: input, output: output, request: true, wire_limit: LIMIT,
                  limit: LIMIT, encoding: encoding)
    end

    # A Client call through a transport that returns a prepared response, so
    # only core client work (validation, metadata, encode, decode) runs.
    def client(response_body)
      transport = Object.new
      reply = ConnectRPC::TransportResponse.new(status: 200, headers: { "content-type" => ["application/proto"] },
                                                body: response_body)
      transport.define_singleton_method(:call) { |_request| reply }
      ConnectRPC::Client.new(base_url: "http://127.0.0.1:1", binding: ConnectRPC::Bindings::GoogleProtobuf.new,
                             transport: transport)
    end

    def run(size_name)
      size = SIZES.fetch(size_name)
      iterations = ITERATIONS.fetch(size_name)
      binding = ConnectRPC::Bindings::GoogleProtobuf.new
      pattern = Pattern.new(size)
      payload = pattern.fill(pattern.buffer, 1)
      message = MESSAGE.new(payload: payload)
      proto = binding.encode(message, type: MESSAGE, codec: :proto)
      json = binding.encode(message, type: MESSAGE, codec: :json)
      gzip = ConnectRPC::Compression.encode(proto, limit: LIMIT)
      envelope = StringIO.new.tap { |output| framing(output: output).emit(proto) }.string
      got = payload.dup
      core = client(proto)
      metadata = { "bench-call" => "1", "bench-size" => size.to_s }
      [
        measure("protobuf encode", size, iterations) { binding.encode(message, type: MESSAGE, codec: :proto) },
        measure("protobuf decode", size, iterations) { binding.decode(proto, type: MESSAGE, codec: :proto) },
        measure("ProtoJSON encode", size, iterations) { binding.encode(message, type: MESSAGE, codec: :json) },
        measure("ProtoJSON decode", size, iterations) { binding.decode(json, type: MESSAGE, codec: :json) },
        measure("envelope frame", size, iterations) { framing(output: StringIO.new).emit(proto) },
        measure("envelope read", size, iterations) { framing(input: reader(envelope)).read_frame },
        measure("gzip encode", size, iterations) { ConnectRPC::Compression.encode(proto, limit: LIMIT) },
        measure("gzip decode", size, iterations) { ConnectRPC::Compression.decode(gzip, limit: LIMIT) },
        measure("core client call", size, iterations) { core.call(UNARY, message, metadata: metadata) },
        measure("harness checker", size, iterations) { Check.payload(pattern, 1, 0, got, payload) }
      ]
    end

    def main
      out = File.join(ROOT, "vendor/bench", "#{Time.now.utc.strftime('%Y%m%dT%H%M%SZ')}-components")
      FileUtils.mkdir_p(out)
      rows = SIZES.keys.flat_map { |size| run(size) }
      File.open(File.join(out, "results.jsonl"), "w") do |file|
        file.puts(JSON.generate(Sanitize.deep(Environment.run(machine: ENV.fetch("BENCH_MACHINE", nil),
                                                              settings: { "kind" => "components" }))))
        file.puts(JSON.generate(Sanitize.deep("type" => "process_environment", "environment" =>
                                                Environment.ruby_process)))
        rows.each { |row| file.puts(JSON.generate(row.merge("type" => "component"))) }
      end
      puts "Component           Payload        Ops     Wall ns/op      CPU ns/op    Allocs/op"
      rows.each do |row|
        puts format("%-18<component>s %8<payload>d %10<iterations>d %14.1<wall_ns_per_op>f " \
                    "%14.1<cpu_ns_per_op>f %12.2<allocations_per_op>f", **row.transform_keys(&:to_sym))
      end
      puts "Isolated in-process observations (D4); never subtracted from end-to-end results."
      puts "Results: #{Sanitize.text(out)}/results.jsonl"
    end
  end
end

Bench::Components.main

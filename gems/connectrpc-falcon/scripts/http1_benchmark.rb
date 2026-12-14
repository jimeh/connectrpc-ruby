# frozen_string_literal: true

# Measures Falcon HTTP/1.1 unary keep-alive throughput: a Connect unary echo
# served by one in-process Falcon server in a child process, and this process
# sending sequential requests over persistent connections. Not a gating check:
# the numbers depend on the machine. Each run splits `--requests` evenly
# across the connections, one client thread per connection, after a warm-up
# on the same connections, and the median of the runs is reported. Examples:
#
#   mise run falcon:bench:http1
#   mise run falcon:bench:http1 -- --connections 1,4 --runs 7
#   mise run falcon:bench:http1 -- --fallback
#   mise run falcon:bench:http1 -- --server-cpu 2 --client-cpu 3
#   mise run falcon:bench:http1 -- --no-watcher
#
# `--fallback` serves the echo through ConnectRPC::Rack on Falcon's Rack
# fallback instead of the native route. `--server-cpu` and `--client-cpu`
# pin each process with taskset(1), which keeps a busy machine's scheduler
# from moving them between runs. The server always loads the benchmark
# harness's watcher instrumentation (bench/ruby/falcon_watcher.rb), which
# counts HTTP/1.1 watcher starts; `--no-watcher` adds only its patch so the
# watcher never starts, #279's ablation. Each timed run reports its
# watcher-start count, which must be nonzero unless patched and zero when
# patched; a mismatch or a failed server exit fails the script.
require "English"
require "optparse"
require "rbconfig"
require "socket"

options = { requests: 20_000, warmup: 2_000, runs: 5, connections: [1, 4] }
OptionParser.new do |parser|
  parser.banner = "Usage: http1_benchmark.rb [options]"
  parser.on("--requests N", Integer, "Timed requests per run, across all connections (default 20000)") do |n|
    options[:requests] = n
  end
  parser.on("--warmup N", Integer, "Untimed requests before the runs (default 2000)") { |n| options[:warmup] = n }
  parser.on("--runs N", Integer, "Runs per connection count; the median is reported (default 5)") do |n|
    options[:runs] = n
  end
  parser.on("--connections LIST", Array, "Connection counts to measure (default 1,4)") do |list|
    options[:connections] = list.map { |value| Integer(value) }
  end
  parser.on("--fallback", "Serve through ConnectRPC::Rack on the Rack fallback") { options[:fallback] = true }
  parser.on("--no-watcher", "Ablation: patch the server so the HTTP/1.1 watcher never starts") do
    options[:no_watcher] = true
  end
  parser.on("--server-cpu LIST", "taskset CPU list for the server process") { |list| options[:server_cpu] = list }
  parser.on("--client-cpu LIST", "taskset CPU list for this client process") { |list| options[:client_cpu] = list }
  parser.on("--serve", "Internal: run the server and print its port") { options[:serve] = true }
end.parse!

PATH = "/example.v1.EchoService/Echo"

if options[:serve]
  root = File.expand_path("../../..", __dir__)
  $LOAD_PATH.unshift(File.join(root, "spec/fixtures/generation/echo"))
  require "connectrpc/falcon"
  require "connectrpc/bindings/google_protobuf"
  require "echo_connect"
  require File.join(root, "bench/ruby/falcon_watcher")
  Bench::FalconWatcher.install(patched: options.fetch(:no_watcher, false))

  echo = Example::V1::EchoService
  echo_server = ConnectRPC::Server.new(
    services: [echo::SERVICE], binding: ConnectRPC::Bindings::GoogleProtobuf.new,
    handlers: echo.handlers(echo: ->(request, _context) { request }, fail: ->(request, _context) { request })
  )
  if options[:fallback]
    require "connectrpc/rack"
    # The native route serves nothing, so every request reaches the fallback.
    native = ConnectRPC::Server.new(services: [], binding: ConnectRPC::Bindings::GoogleProtobuf.new, handlers: {})
    host_options = { server: native, rack_app: ConnectRPC::Rack.new(server: echo_server) }
  else
    host_options = { server: echo_server }
  end
  Sync do
    bound = ConnectRPC::Falcon::Endpoint.parse("http://127.0.0.1:0").bound
    host = ConnectRPC::Falcon::Server.new(endpoint: bound, **host_options)
    host.run
    $stdout.puts bound.sockets.first.local_address.ip_port
    $stdout.flush
    # The parent asks for the watcher-start count with a "count" line and
    # closes stdin to stop the server.
    Async::Task.current.async do
      while (line = $stdin.gets)
        $stdout.puts(Bench::FalconWatcher.starts) if line.strip == "count"
        $stdout.flush
      end
    end.wait
    host.close(grace: 0)
    bound.close
  end
  exit
end

# A Connect unary request for EchoMessage{name: "hello"}: field 1, length 5.
message = "\n\x05hello".b
REQUEST = "POST #{PATH} HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/proto\r\n" \
          "Content-Length: #{message.bytesize}\r\n\r\n#{message}".b.freeze

# One persistent connection. Reads exactly one response per request, using
# its Content-Length, and fails on anything but a 200.
class BenchmarkConnection
  def initialize(port)
    @socket = TCPSocket.new("127.0.0.1", port)
    @socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)
    @buffer = +"".b
  end

  def call
    @socket.write(REQUEST)
    until (head_end = @buffer.index("\r\n\r\n"))
      @buffer << @socket.readpartial(16_384)
    end
    raise "Unexpected response: #{@buffer[0, head_end]}" unless @buffer.start_with?("HTTP/1.1 200")

    length = @buffer[0, head_end][/^content-length:\s*(\d+)/i, 1] or raise "Response has no content-length"
    total = head_end + 4 + Integer(length)
    @buffer << @socket.readpartial(16_384) while @buffer.bytesize < total
    @buffer = @buffer.byteslice(total..)
  end

  def close = @socket.close
end

server_command = [RbConfig.ruby, __FILE__, "--serve", *("--fallback" if options[:fallback]),
                  *("--no-watcher" if options[:no_watcher])]
server_command = ["taskset", "-c", options[:server_cpu], *server_command] if options[:server_cpu]
reader, writer = IO.pipe
input, stop = IO.pipe
pid = Process.spawn(*server_command, out: writer, in: input)
# Every thread of this process, after the spawn so the server keeps its own
# affinity, and before the client threads inherit it.
system("taskset", "-a", "-p", "-c", options[:client_cpu], Process.pid.to_s, out: File::NULL, exception: true) if
  options[:client_cpu]
writer.close
input.close
begin
  port = Integer(reader.gets || abort("Server did not start"))
  clock = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
  starts = lambda do
    stop.puts("count")
    stop.flush
    Integer(reader.gets || abort("Server stopped answering watcher counts"))
  end
  variant = options[:no_watcher] ? "watcher patched off" : "watcher unpatched"
  puts format("Falcon HTTP/1.1 unary keep-alive echo (%<route>s, %<variant>s); Ruby %<ruby>s; " \
              "%<requests>d requests per run",
              route: options[:fallback] ? "Rack fallback" : "native", variant: variant, ruby: RUBY_VERSION,
              requests: options.fetch(:requests))
  options.fetch(:connections).each do |count|
    connections = Array.new(count) { BenchmarkConnection.new(port) }
    drive = lambda do |total|
      connections.each_with_index.map do |connection, index|
        share = (total / count) + (index < total % count ? 1 : 0)
        Thread.new { share.times { connection.call } }
      end.each(&:join)
    end
    drive.call(options.fetch(:warmup))
    watcher_starts = []
    rates = Array.new(options.fetch(:runs)) do
      before = starts.call
      started = clock.call
      drive.call(options.fetch(:requests))
      rate = options.fetch(:requests) / (clock.call - started)
      watcher_starts << (starts.call - before)
      rate
    end
    connections.each(&:close)
    sorted = rates.sort
    median = (sorted[(sorted.size - 1) / 2] + sorted[sorted.size / 2]) / 2
    puts format("%<count>d connection%<plural>s: median %<median>d req/s (runs: %<runs>s; watcher starts per " \
                "run: %<starts>s)",
                count: count, plural: count == 1 ? "" : "s", median: median,
                runs: rates.map { |rate| format("%d", rate) }.join(", "), starts: watcher_starts.join(", "))
    if options[:no_watcher] ? watcher_starts.any?(&:positive?) : watcher_starts.any?(&:zero?)
      abort "Watcher starts #{watcher_starts.inspect} do not match the #{variant} server"
    end
  end
ensure
  stop.close unless stop.closed?
  _, status = Process.wait2(pid)
  abort "Server exited with #{status}" unless status.success? || $ERROR_INFO
end

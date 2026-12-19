# frozen_string_literal: true

# The server side of the hardening probes (docs/plans/hardening-probes.md):
# `ruby bench/ruby/hardening_host.rb async|falcon`, run through the package's
# launcher. Async serves one Host in this process. Falcon serves its real
# service from a forked container with `processes` workers on one listener.
# Each serves the Peer unary echo and a fallback, and both answer with the
# pid of the process that handled the request.
require_relative "../lib/control"
require_relative "../lib/environment"

module Bench
  module Hardening
    ADDRESS_SPACE = 4 << 30

    # One server process's counters. A side thread rewrites its file every
    # 200 ms, so a busy reactor delays the numbers at most by the GVL.
    class Stats
      INTERVAL = 0.2
      LAG_TIMER = 0.05

      class << self
        attr_accessor :current
      end

      attr_accessor :handler_calls, :fallback_calls
      attr_reader :control_queue_max

      def initialize(directory)
        @path = File.join(directory, "#{Process.pid}.json")
        @handler_calls = @fallback_calls = 0
        @lag = 0.0
        @control_queue_max = 0 if ControlQueue.installed
        Stats.current = self
      end

      # Call in the server's reactor.
      def start
        @due = Bench.now + (LAG_TIMER * 1e9)
        ::Async::Task.current.async(transient: true) { |task| tick(task) }
        Thread.new { loop { write && sleep(INTERVAL) } }
      end

      def control_queue(depth)
        @control_queue_max = depth if depth > @control_queue_max
      end

      private

      def tick(task)
        loop do
          task.sleep(LAG_TIMER)
          late
          @due = Bench.now + (LAG_TIMER * 1e9)
        end
      end

      # Also called off the reactor, to see a stall that has not ended.
      def late = @lag = [@lag, (Bench.now - @due) / 1e6].max

      def write
        late
        File.write("#{@path}.new", JSON.generate(
                                     "at" => Bench.now, "handler_calls" => @handler_calls,
                                     "fallback_calls" => @fallback_calls, "reactor_lag_max_ms" => @lag.round(1),
                                     "control_queue_max" => @control_queue_max
                                   ))
        File.rename("#{@path}.new", @path)
      end
    end

    # Records the control writer's queue depth after each write. A revision
    # or engine without this exact method is reported as not observed.
    module ControlQueue
      class << self
        attr_reader :installed

        def install
          internal = ::ConnectRPC::Async.const_get(:Internal)
          return unless internal.const_defined?(:ControlWriter, false)

          writer = internal.const_get(:ControlWriter)
          return unless writer.public_method_defined?(:write) &&
                        writer.instance_method(:write).arity == instance_method(:write).arity

          writer.prepend(self)
          @installed = true
        end
      end

      def write(frame)
        super.tap { Stats.current&.control_queue(@queue.size) }
      end
    end

    # The unary handler and both fallback interfaces.
    class Application
      def unary(request, _context)
        Stats.current.handler_calls += 1
        ::Connectrpc::Grpcinterop::V1::Message.new(value: Process.pid.to_s, payload: request.payload)
      end

      def self.server
        peer = ::Connectrpc::Grpcinterop::V1::Peer
        ::ConnectRPC::Server.new(services: [peer::SERVICE], handlers: peer.handlers_for(new),
                                 binding: ::ConnectRPC::Bindings::GoogleProtobuf.new)
      end

      def self.body
        Stats.current.fallback_calls += 1
        [Process.pid.to_s]
      end

      HTTP = ->(_request) { ::Protocol::HTTP::Response[200, { "content-type" => "text/plain" }, body] }
      RACK = ->(_env) { [200, { "content-type" => "text/plain" }, body] }
    end

    # Runs the block once listening, with the port and the server pids, and
    # serves until it returns.
    class AsyncHost
      def self.constructor = ::ConnectRPC::Async::Host

      def self.serve(config, tls, options)
        raise ArgumentError, "a Host is one process" unless config.fetch("processes") == 1

        Sync do
          Stats.new(config.fetch("stats_dir")).start
          host = constructor.new(server: Application.server, tls: tls, fallback: Application::HTTP, **options).start
          yield host.port, [Process.pid]
          host.close(grace: 0)
        end
      end
    end

    class FalconHost
      def self.constructor = ::ConnectRPC::Falcon::Server

      def self.configuration(config, tls_material, options)
        ::Async::Service::Configuration.build do
          service "connectrpc-hardening" do
            include ::ConnectRPC::Falcon::Environment

            url "https://127.0.0.1:0"
            count config.fetch("processes")
            connectrpc_server { Application.server }
            tls tls_material
            rack_app { Application::RACK }
            server_options options
            connectrpc_close_grace 0
            # Runs in the worker's reactor, before it accepts.
            make_server do |bound|
              Stats.new(config.fetch("stats_dir")).start
              super(bound)
            end
          end
        end
      end

      def self.serve(config, tls, options)
        service = ::ConnectRPC::Falcon::Service.new(configuration(config, tls, options).environments.fetch(0))
        port = nil
        service.define_singleton_method(:make_listener) do |evaluator, endpoint, bound|
          port = bound.sockets.first.local_address.ip_port
          super(evaluator, endpoint, bound)
        end
        Sync do |task|
          service.start
          container = ::Async::Container::Forked.new
          service.setup(container)
          container.wait_until_ready
          # Runs the same health checks as Falcon's own controller.
          monitor = task.async { container.wait }
          yield port, container.state.keys.map(&:pid)
          container.interrupt
          monitor.wait
          service.stop
        end
      end
    end

    module_function

    def run(package)
      Process.setrlimit(:AS, ADDRESS_SPACE)
      control = Control.attach
      commands = read_commands(control)
      config = commands.pop.fetch("config")
      load(package)
      host = package == "falcon" ? FalconHost : AsyncHost
      accepted = host.constructor.instance_method(:initialize).parameters.map(&:last)
      options, unsupported = config.fetch("options").partition { |name, _| accepted.include?(name.to_sym) }.map(&:to_h)
      host.serve(config, tls(config), options.transform_keys(&:to_sym)) do |port, pids|
        control.emit("event" => "prepared", "address" => "127.0.0.1:#{port}", "pids" => pids,
                     "environment" => Environment.ruby_process("package" => package),
                     "options" => options, "unsupported_options" => unsupported)
        commands.pop # finish
      end
    end

    # A supervisor that dies closes stdin. Whatever the reactor is doing, the
    # whole process group then goes, forked workers included.
    def read_commands(control)
      commands = Thread::Queue.new
      Thread.new do
        control.each_command do |command|
          commands << command
          Thread.exit if command["cmd"] == "finish"
        end
        Process.kill(:KILL, Process.getpgrp == Process.pid ? 0 : Process.pid)
      end
      commands
    end

    def load(package)
      require "connectrpc/async"
      if package == "falcon"
        require "connectrpc/falcon"
        require "async/service/configuration"
        require "async/container/forked"
      end
      require "connectrpc/bindings/google_protobuf"
      $LOAD_PATH.unshift(File.join(ROOT, "interop/grpc/ruby"))
      require "peer_connect"
      ControlQueue.install
    end

    def tls(config)
      client_ca = config["client_ca_file"]
      { certificate_chain: [File.read(config.fetch("cert_file"))], private_key: File.read(config.fetch("key_file")),
        client_ca: client_ca && [File.read(client_ca)] }
    end
  end
end

Bench::Hardening.run(ARGV.fetch(0))

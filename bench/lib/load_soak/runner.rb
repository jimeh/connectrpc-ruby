# frozen_string_literal: true

require "time"
require_relative "../sides"
require_relative "report"

module Bench
  module LoadSoak
    class Runner
      SECOND = 1_000_000_000

      def initialize(settings, directory)
        @settings = settings
        @directory = directory
        @work = File.join(File.dirname(directory), ".work", File.basename(directory))
        @launcher = Sides.new(ruby: RUBY_VERSION, engine: settings.fetch(:engine, Engine::DEFAULT))
        @sides = {}
      end

      def run
        FileUtils.mkdir_p([@directory, @work])
        warn @directory
        file = File.join(@directory, "events.jsonl")
        File.open(file, "wx") do |out|
          @out = out
          @out.sync = true
          settings = @settings.merge(ruby: RUBY_VERSION).merge(Report::SETTINGS)
          record("environment", Environment.run(machine: "local", settings: settings))
          unsupported = Report.unsupported(@settings.fetch(:engine, Engine::DEFAULT))
          %i[async falcon].each do |pkg|
            lane = "controls-#{pkg}"
            unsupported.key?(lane) ? refuse(lane, unsupported[lane]) : supervise(lane) { controls(pkg) }
          end
          Report::LANES.each_key do |lane|
            unsupported.key?(lane) ? refuse(lane, unsupported[lane]) : supervise(lane) { workload(Report::LANES[lane]) }
          end
          record("passed")
        end
      ensure
        File.write(File.join(@directory, "summary.md"), Report.render(File.readlines(file))) if @out
      end

      private

      def record(type, fields = {})
        @out.puts(JSON.generate(Sanitize.deep(fields.merge("type" => type, "lane" => @lane, "at" => Bench.now))))
      end

      # A lane the requested engine cannot run: recorded, never run.
      def refuse(lane, reason)
        @lane = lane
        warn "Refusing #{lane}: #{reason}"
        record("unsupported", "message" => reason, "engine" => @settings.fetch(:engine, Engine::DEFAULT))
      end

      def supervise(lane)
        @lane = lane
        @start = @phase = @role = @last_server = nil
        @draining = {}
        warn "Running #{lane}"
        yield
        @sides.each_value { |side| side.finish(Bench.now + (5 * SECOND)) }
      rescue StandardError, Interrupt => e
        side = e.is_a?(SideFailure) ? e.side : @role
        pending = @draining.transform_values { |at| ((Bench.now - at) / 1e9).round(4) }
        record("failure", "pending_drains_s" => pending, "elapsed" => elapsed,
                          "message" => "#{side} #{@phase} #{e.message}",
                          "kind" => e.is_a?(SideFailure) ? e.kind : "invalid", "last_server" => @last_server)
        raise
      ensure
        survivors = Thread.handle_interrupt(Object => :never) do
          @sides.reject { |_, side| side.stop(2) }.keys
        end
        @sides.clear
        unless survivors.empty?
          record("failure", "message" => "cleanup survivors #{survivors.join(', ')}")
          raise "cleanup survivors"
        end
      end

      def spawn_side(role, package = nil, script = "load_soak")
        command, dir, env = if package
                              @launcher.ruby_command(package, script, package.to_s)
                            else
                              [[Sides::PEER, "soak"], ROOT, @launcher.go_env(:driver)]
                            end
        # The controls side ("spec") reports no environment.
        engine = { role => Engine.for_role(env[Engine::VARIABLE], role) } if package && Engine::ROLES.include?(role)
        spec = SideSpec.new(name: "#{@lane}-#{role}", role: role, command: command, env: env, chdir: dir, config: {},
                            engine: engine)
        side = @sides[role] = SideProcess.new(spec, @work)
        side.start
      end

      def controls(pkg)
        side = spawn_side("spec", pkg, "soak_controls")
        reply = side.expect("controls", Bench.now + (60 * SECOND))
        record("controls", reply)
        Report.check_controls(pkg, reply)
      end

      def request(role, cmd, seconds: 5, **fields)
        @role = role
        side = @sides.fetch(role)
        side.send_command(cmd: cmd, **fields)
        deadline = Bench.now + (seconds * SECOND)
        deadline = [deadline, @draining.values.min + (7 * SECOND)].min if role == "server" && !@draining.empty?
        side.expect(cmd, deadline)
      end

      def prepare(role, package = nil, **config)
        spawn_side(role, package)
        reply = request(role, "prepare", seconds: 30, config: { role: role, seed: @settings[:seed], **config })
        record("prepared", "role" => role, "environment" => reply.fetch("environment"))
        @sides.fetch(role).check_engine(reply["environment"])
        reply
      end

      def workload(clients)
        @clients = clients
        @phase = "prepare"
        h1 = @lane == "rack"
        package = @lane == "async" ? :async : :falcon unless @lane == "transport"
        prepare("server", package, **(package ? { lane: @lane } : {}))
        address = request("server", "listen").fetch("address")
        address = prepare("relay", nil, address: address).fetch("address") unless h1
        clients.each do |role|
          options = { address: address, callers: 64 / clients.size, h1: h1 }
          if role == "client"
            prepare(role, :async, **options, streams: @lane == "transport")
          else
            prepare(role, nil, **options)
          end
        end
        warmup
        measure(h1)
        finish
        record("complete")
      end

      def load_for(seconds)
        @start = Bench.now + (SECOND / 4)
        @stop = @start + (seconds * SECOND)
        @clients.each { |role| request(role, "load", window_start: @start, window_end: @stop) }
        raise "missed scheduled start" if Bench.now >= @start

        record(@phase, "start" => @start, "end" => @stop)
      end

      def warmup
        @phase = "warmup"
        load_for(1)
        Bench.sleep_until(@stop)
        @clients.each { |role| request(role, "join", seconds: 8) }
        @sides.each_key do |role|
          sample(role, "warm")
          request(role, "reset") unless role == "relay"
        end
      end

      def elapsed = @start && ((Bench.now - @start) / 1e9).round(4)

      def sample(role, type = "sample")
        reply = request(role, type == "finish" ? "finish" : "sample", seconds: 8)
        record(type, reply.merge("role" => role, "elapsed" => elapsed))
        data = Report.check_snapshot(@lane, role, reply, type == "warm" ? 1 : @switches.size)
        unless type == "warm"
          raise "lost counters on #{role}" unless Report.retains?(@previous.fetch(role, []), data)

          @previous[role] = data
        end
        if role == "server"
          @last_server = data
          @draining.delete_if { |generation, _| data.fetch(generation - 1)["drain_end"] }
        end
        data
      end

      def measure(http1)
        @phase = "measure"
        load_for(@settings[:duration])
        @switches = [@start]
        @previous = {}
        progress = {}
        @settings[:duration].times do |second|
          Bench.sleep_until(@start + (second * SECOND))
          raise "missed sample #{second}" if elapsed >= second + 1

          roll if !http1 && second.positive? && (second % @settings[:roll_every]).zero?
          @sides.each_key do |role|
            data = sample(role)
            raise "late sample #{second} for #{role}" if elapsed >= second + 1

            Report.check_progress(progress, role, data, second) if @clients.include?(role)
          end
        end
        Bench.sleep_until(@stop)
      end

      def roll
        ready = request("server", "listen")
        switched = request("relay", "switch", config: ready.fetch("address")).fetch("at")
        @switches << switched
        record("switch", "generation" => @switches.size, "switched" => switched, "elapsed" => elapsed)
        @clients.each { |role| request(role, "epoch") }
        drain(false)
      end

      def drain(final)
        index = @switches.size - (final ? 1 : 2)
        sample("server", "before_drain")
        @draining[index + 1] = Bench.now
        record("drain", "generation" => index + 1, "final" => final, "elapsed" => elapsed)
        request("server", "drain", config: final)
      end

      def finish
        @phase = "join"
        @clients.each { |role| request(role, "join", seconds: 8) }
        @phase = "final drain"
        drain(true)
        loop do
          data = sample("server", "retiring")
          break if data.all? { |c| c["drain_end"] }
          raise "missing drain outcome" if @draining.empty?

          Bench.sleep_until(Bench.now + (SECOND / 4))
        end
        @phase = "post-load"
        results = @sides.keys.reverse.to_h { |role| [role, sample(role, "finish")] }
        Report.check_results(@lane, results, @switches.size)
      end
    end
  end
end

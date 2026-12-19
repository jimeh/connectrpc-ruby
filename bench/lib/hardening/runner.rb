# frozen_string_literal: true

require "fileutils"
require "json"
require_relative "../environment"
require_relative "../sides"
require_relative "../supervisor"
require_relative "matrix"
require_relative "verdict"

module Bench
  module Hardening
    # Builds the real sides of one probe for one Ruby: the hosts under their
    # package launchers on the server set and the Go peer on the driver set.
    class Launcher
      def initialize(ruby:, engine:, certificates:, cpus: {})
        @certificates = certificates
        @engine = engine
        @sides = Sides.new(ruby: ruby, engine: engine, cpus: cpus)
      end

      def missing(hosts) = @sides.unready(hosts.to_h { |host| [host.to_sym, %w[server]] })
      def pinning = @sides.pinning.except("client")

      # One side per Async Host process, since Hosts cannot share a port, and
      # one side holding every Falcon worker.
      def hosts(run, work)
        processes = run.configuration.processes
        counts = run.host == "async" ? [1] * processes : [processes]
        counts.each_with_index.map do |count, index|
          command, chdir, env = @sides.ruby_command(run.host.to_sym, "hardening_host", run.host, role: :server)
          config = { "processes" => count, "options" => run.configuration.options, "stats_dir" => work,
                     "cert_file" => @certificates.fetch(:cert_file), "key_file" => @certificates.fetch(:key_file) }
          config["client_ca_file"] = @certificates.fetch(:ca_file) if run.configuration.mtls
          SideSpec.new(name: "#{run.host} host #{index + 1}", role: :server, command: command, env: env, chdir: chdir,
                       config: config, engine: { "server" => @engine })
        end
      end

      def driver(run, targets)
        limits = Matrix::HOST_DEFAULTS.merge(run.configuration.options.slice(*Matrix::HOST_DEFAULTS.keys))
        config = { "probe" => run.probe.id, "targets" => targets, "ca_file" => @certificates.fetch(:ca_file),
                   "baseline_s" => Matrix::BASELINE_S, "attack_s" => run.attack_s, "tail_s" => Matrix::TAIL_S,
                   "deadline_s" => run.deadline_s, **limits }
        if run.configuration.mtls
          config.merge!("cert_file" => @certificates.fetch(:client_cert_file),
                        "key_file" => @certificates.fetch(:client_key_file))
        end
        SideSpec.new(name: "Go prober", role: :driver, command: [*@sides.taskset(:driver), Sides::PEER, "hardening"],
                     env: @sides.go_env(:driver), chdir: ROOT, config: config)
      end
    end

    # Runs the selected probes one at a time, each against fresh server
    # processes, and writes one record per probe to results.jsonl.
    class Runner
      # One deadline for a probe's whole start-up: every host and the prober.
      PREPARE_S = 60
      CLEANUP_S = 2
      PID_WAIT_S = 2

      attr_reader :status, :verdicts

      # launchers: { Ruby version => Launcher } in run order.
      def initialize(runs:, launchers:, out:, settings:, log: $stderr)
        @runs = runs
        @launchers = launchers
        @out = out
        @work_root = File.join(File.dirname(out), ".work", File.basename(out))
        @settings = settings
        @log = log
        @verdicts = []
        @status = "complete"
      end

      def results_path = File.join(@out, "results.jsonl")

      def run
        started = Bench.now
        FileUtils.mkdir_p(@out)
        @file = File.open(results_path, "w")
        write(Environment.run(machine: @settings["machine"], settings: @settings))
        @launchers.each { |ruby, launcher| @runs.each { |run| probe(ruby, launcher, run) } }
      rescue Interrupt
        @status = "interrupted"
        raise
      rescue Exception # rubocop:disable Lint/RescueException
        @status = "aborted"
        raise
      ensure
        Thread.handle_interrupt(Object => :never) do
          if @file
            write("type" => "supervisor", "status" => @status, "elapsed_s" => seconds_since(started))
            @file.close
          end
          FileUtils.rm_rf(@work_root)
        end
      end

      # Every probe was measured, whatever its verdict.
      def measured? = @status == "complete" && !@verdicts.include?("error")

      private

      def seconds_since(started) = ((Bench.now - started) / 1e9).round(1)
      def deadline(seconds) = Bench.now + (seconds * 1e9).round

      def write(record)
        @file.write("#{JSON.generate(Sanitize.deep(record))}\n")
        @file.flush
      end

      def probe(ruby, launcher, run)
        started = Bench.now
        record = { "type" => "probe", "ruby" => ruby, "host" => run.host, "configuration" => run.configuration.id,
                   "probe" => run.probe.id, "engine" => @settings["engine"],
                   "load_average" => Environment.load_average }
        measure(launcher, run, record)
        record["elapsed_s"] = seconds_since(started)
        write(record)
        @verdicts << record["verdict"]
        reason = " (#{record['error']['message']})" if record["error"]
        @log&.puts("Ruby #{ruby} #{run.id}: #{record['verdict']}#{reason}")
      end

      def measure(launcher, run, record)
        @sides = []
        @pids = {} # server pid => its host side
        work = File.join(@work_root, run.id.tr(" ", "-"))
        FileUtils.mkdir_p(work)
        drive(launcher, run, record, work)
        record["conditions"] = Verdict.conditions(record)
        record["verdict"] = Verdict.verdict(record["conditions"])
      rescue SideFailure => e
        fail_probe(record, e.side, e.kind, e.message)
      rescue StandardError => e
        fail_probe(record, "supervisor", "error", "#{e.class}: #{e.message}")
      ensure
        Thread.handle_interrupt(Object => :never) do
          record["logs"] = logs if record["error"]
          survivors = stop
          if survivors.any?
            fail_probe(record, survivors.first, "cleanup", "survived the cleanup: #{survivors.join(', ')}")
          end
          FileUtils.rm_rf(work)
        end
      end

      def fail_probe(record, side, kind, message)
        record["error"] ||= { "side" => side, "kind" => kind, "message" => message }
        record["verdict"] = "error"
      end

      def drive(launcher, run, record, work)
        started = deadline(PREPARE_S)
        hosts = launcher.hosts(run, work).map { |spec| start(spec, work) }
        prepared = hosts.map { |host| prepare_host(host, started) }
        record.merge!("environment" => prepared.first["environment"], "options" => prepared.first["options"],
                      "unsupported_options" => prepared.first["unsupported_options"])
        driver = start(launcher.driver(run, prepared.map { |reply| reply.slice("address", "pids") }), work)
        driver.expect("prepared", started)
        driver.send_command("cmd" => "run")
        record["report"] = driver.expect("report", deadline(run.deadline_s + Matrix::SUPERVISOR_SLACK_S)).except("event")
        record["stats"] = stats(work)
        record["h2_engine"] = record["stats"].transform_values { |stats| stats&.fetch("h2_engine") }
        check_engines(record["h2_engine"])
      end

      def start(spec, work)
        side = SideProcess.new(spec, work)
        @sides << side
        side.start
        side.send_command("cmd" => "prepare", "config" => spec.config)
        side
      end

      def prepare_host(host, deadline)
        reply = host.expect("prepared", deadline)
        reply.fetch("pids").each { |pid| @pids[pid] = host }
        host.check_engine(reply["environment"])
        reply
      end

      # A host's own report names only the process that answered prepare, which
      # for Falcon is the container's parent, so each server process is checked.
      def check_engines(observed)
        @pids.each do |pid, host|
          message = Engine.mismatch(host.spec.engine, observed.fetch(pid.to_s))
          raise SideFailure.new("server process #{pid}", "engine", message) if message
        end
      end

      # The stats files' last values: each counts from its process's start.
      def stats(work)
        @pids.keys.to_h do |pid|
          [pid.to_s, JSON.parse(File.read(File.join(work, "#{pid}.json")))]
        rescue SystemCallError
          [pid.to_s, nil]
        end
      end

      # Stops every process group, the prober's first so that no attack
      # outlives its server, then checks the server pids themselves. Returns
      # what is still alive.
      def stop
        survivors = @sides.reverse.reject { |side| side.stop(CLEANUP_S) }.map(&:name)
        limit = deadline(PID_WAIT_S)
        remaining = @pids.keys
        sleep(0.01) while (remaining = remaining.select { |pid| alive?(pid) }).any? && Bench.now < limit
        survivors + remaining.map { |pid| "server process #{pid}" }
      end

      def alive?(pid)
        Process.kill(0, pid)
        true
      rescue Errno::ESRCH
        false
      rescue Errno::EPERM
        true
      end

      def logs
        @sides.to_h do |side|
          text = File.exist?(side.log) ? File.read(side.log, mode: "rb").scrub : ""
          [side.name, Sanitize.text(text.lines.last(40).join)]
        end
      end
    end
  end
end

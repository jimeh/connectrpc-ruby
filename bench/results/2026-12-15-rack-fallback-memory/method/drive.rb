# frozen_string_literal: true

# The #316 reproduction driver. It runs the phase 2 host side
# (bench/ruby/host_server.rb, under the Falcon launcher) against the Go
# peer's closed-loop `load` mode through the same control protocol the
# supervisor speaks, with probe.rb loaded into the host. Unlike the
# supervisor it keeps the host alive after the load stops, so the record
# shows what the process keeps, and then runs staged probes: a class census,
# a full GC, a second census, GC.compact and malloc_trim. The harness and the
# library are unchanged. Usage, from the repository root:
#
#   ruby bench/results/2026-12-15-rack-fallback-memory/method/drive.rb \
#     --ruby 4.0.9 --host falcon-h1-rack --payload 65536 --concurrency 64 \
#     --window 300 --out vendor/bench/rack-fallback/results.jsonl
#
# Each run appends to --out: a run record (settings, the run-level and
# process environment records, the driver's and host's summaries) and every
# probe line, tagged with the run's id. Raw work files stay in a temporary
# directory unless --keep names one. The script exits 1, after writing the
# record with the failures in it, when either side reports a failure, the
# driver completes no call in the window, a probe fails, or the ablation was
# requested and not installed, so a failed run cannot pass as a measurement.
require "fileutils"
require "json"
require "open3"
require "optparse"
require "tmpdir"
require_relative "../../../lib/control"
require_relative "../../../lib/environment"

module Diagnosis
  HOSTS = { "falcon-h1" => "native", "falcon-h1-rack" => "rack" }.freeze
  PROBE = File.expand_path("probe.rb", __dir__)
  PEER = File.join(Bench::ROOT, "vendor/bench/go/peer")
  LAUNCHER = File.join(Bench::ROOT, "gems/connectrpc-falcon/scripts/run.rb")

  # One side process speaking the control protocol.
  class Side
    attr_reader :pid

    def initialize(name, command, env)
      @name = name
      @stdin, @stdout, @wait = Open3.popen2(env, *command, chdir: Bench::ROOT)
      @pid = @wait.pid
    end

    def command(command) = @stdin.puts(JSON.generate(command)).then { @stdin.flush }

    def event(expected, timeout: 120)
      raise "#{@name} did not answer #{expected} within #{timeout} s" unless @stdout.wait_readable(timeout)

      line = @stdout.gets or raise "#{@name} exited before #{expected}"
      event = JSON.parse(line)
      raise "#{@name} sent #{event['event']}, expected #{expected}" unless event["event"] == expected

      event
    end

    def close
      @stdin.close unless @stdin.closed?
      @wait.value
    end
  end

  class Run
    def initialize(options)
      @options = options
      @id = "#{options[:ruby]}-#{options[:host]}-#{options[:payload]}-c#{options[:concurrency]}-#{options[:tag]}"
    end

    # The run's failures, after reporting each one; empty when it passed.
    def call
      failures = Dir.mktmpdir("rack-fallback-") do |work|
        work = @options[:keep] || work
        FileUtils.mkdir_p(work)
        execute(work)
      end
      failures.each { |failure| warn "#{@id}: #{failure}" }
    end

    private

    def execute(work)
      @load_at_start = Bench::Environment.load_average
      probe_dir = File.join(work, "probe")
      FileUtils.mkdir_p(probe_dir)
      probe_out = File.join(work, "probe.jsonl")
      host = start_host(work, probe_dir, probe_out)
      driver = start_driver(work, host[:origin])
      schedule = schedule(host[:side], driver)
      @probes = probe_dir
      @sequence = 0
      during_load(schedule, work)
      Bench.sleep_until(schedule.fetch("window_end"))
      driver.command("cmd" => "finish")
      load_record = driver.event("record", timeout: 120)
      driver.close
      after_load
      host[:side].command("cmd" => "finish")
      host_record = host[:side].event("record", timeout: 300)
      host[:side].close
      failures = failures(probe_out, load_record, host_record)
      write(probe_out, schedule, host, load_record, host_record, failures)
      failures
    end

    def failures(probe_out, load_record, host_record)
      probes = File.foreach(probe_out).map { |line| JSON.parse(line) }
      failures = [load_record["failure"], host_record["failure"]].compact.map { |failure| "side failure: #{failure}" }
      failures << "the driver completed no call in the window" unless load_record["completed"].to_i.positive?
      probes.select { |line| line["probe"] == "failed" || line["error"] }.each do |line|
        name = line["probe"] == "failed" ? "thread" : line["label"] || line["probe"]
        failures << "probe #{name} failed: #{line['error']}"
      end
      if @options[:env]["PROBE_ASYNC_UNLINK"] == "1" && probes.none? { |line| line["probe"] == "ablation" }
        failures << "the ablation was not installed"
      end
      failures
    end

    def ruby_bin
      prefix, status = Open3.capture2("mise", "where", "ruby@#{@options[:ruby]}")
      raise "Ruby #{@options[:ruby]} is not installed" unless status.success?

      File.join(prefix.strip, "bin")
    end

    def start_host(work, probe_dir, probe_out)
      bin = ruby_bin
      env = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "RUBYOPT" => "-r#{PROBE}", "RUBY_THREAD_TIMESLICE" => nil,
              "PROBE_OUT" => probe_out, "PROBE_DIR" => probe_dir, **@options[:env] }
      command = [*taskset(@options[:server_cpus]), File.join(bin, "ruby"), LAUNCHER, "bench", "host_server"]
      side = Side.new("host", command, env)
      config = { "host" => @options[:host], "package" => "falcon", "path" => HOSTS.fetch(@options[:host]),
                 "protocol" => "connect", "payload" => @options[:payload], "tls" => false,
                 "totals_path" => File.join(work, "totals.json") }
      side.command("cmd" => "prepare", "config" => config)
      prepared = side.event("prepared")
      { side: side, origin: prepared.fetch("origin"), environment: prepared.fetch("environment") }
    end

    def start_driver(work, origin)
      env = { "GOMAXPROCS" => @options[:driver_cpus].then { |list| list && list.split(/[,-]/).size.to_s } }
      driver = Side.new("driver", [*taskset(@options[:driver_cpus]), PEER, "load"], env)
      config = { "origin" => origin, "protocol" => "connect", "http" => "1.1", "tls" => false,
                 "connections" => "pooled", "concurrency" => @options[:concurrency], "payload" => @options[:payload],
                 "call_timeout_s" => 30, "records_path" => File.join(work, "client.calls"),
                 "dials_path" => File.join(work, "dials.json") }
      driver.command("cmd" => "prepare", "config" => config)
      @driver_environment = driver.event("prepared").fetch("environment")
      driver
    end

    def schedule(host, driver)
      warmup_start = Bench.now + 1_000_000_000
      window_start = warmup_start + (@options[:warmup] * 1e9).to_i
      schedule = { "warmup_start" => warmup_start, "window_start" => window_start,
                   "window_end" => window_start + (@options[:window] * 1e9).to_i }
      [host, driver].each { |side| side.command("cmd" => "schedule", **schedule) }
      host.event("scheduled")
      driver.event("scheduled")
      schedule
    end

    # Heap dump pairs while the load runs, at --dump-at offsets into the
    # window (probe.rb's dump; holders.rb reads them).
    def during_load(schedule, work)
      dumps = File.expand_path(@options[:dump_dir] || work)
      @options[:dump_at].each_with_index do |offset, index|
        Bench.sleep_until(schedule.fetch("window_start") + (offset * 1e9).to_i)
        probe("dump", label: "load_#{index}", live: File.join(dumps, "#{@id}-#{index}-live.jsonl"),
                      gc: File.join(dumps, "#{@id}-#{index}-gc.jsonl"))
      end
    end

    # The load has stopped and the driver's connections are closed. The
    # process idles for the rest period, then each probe runs in turn with a
    # few samples between.
    def after_load
      probe("mark", label: "load_stopped")
      sleep(@options[:rest])
      probe("census", label: "before_gc")
      probe("gc")
      probe("census", label: "after_gc")
      probe("compact")
      probe("trim")
      sleep(3)
      probe("mark", label: "end")
    end

    def probe(name, **spec)
      File.write(File.join(@probes, "cmd-#{@sequence}.json"), JSON.generate("probe" => name, **spec))
      done = File.join(@probes, "done-#{@sequence}")
      deadline = Bench.now + 600_000_000_000
      sleep(0.1) until File.exist?(done) || Bench.now > deadline
      raise "probe #{name} did not finish" unless File.exist?(done)

      @sequence += 1
      sleep(2)
    end

    def write(probe_out, schedule, host, load_record, host_record, failures)
      settings = @options.except(:out, :keep, :dump_dir)
      run = { "type" => "run", "run" => @id, "settings" => settings, "schedule" => schedule,
              "load_average_at_start" => @load_at_start, "failures" => failures,
              "environment" => Bench::Environment.run(machine: @options[:machine], settings: settings),
              "host_environment" => host[:environment], "driver_environment" => @driver_environment,
              "driver" => load_record.slice("calls", "completed", "dials", "failure", "histogram"),
              "host" => host_record.slice("requests", "window_requests", "hooked", "handled", "served", "cpu", "gc",
                                          "hwm_kb", "quiescent_rss_kb", "failure") }
      File.open(@options[:out], "a") do |file|
        file.puts(JSON.generate(Bench::Sanitize.deep(run)))
        File.foreach(probe_out) { |line| file.puts(JSON.generate({ "run" => @id, **JSON.parse(line) })) }
      end
      failure = load_record["failure"] || host_record["failure"] || "none"
      warn "#{@id}: calls #{load_record['calls']}, failure #{failure}"
    end

    def taskset(list) = list ? ["taskset", "-c", list] : []
  end
end

options = { ruby: RUBY_VERSION, host: "falcon-h1-rack", payload: 65_536, concurrency: 64, warmup: 5.0, window: 60.0,
            rest: 20.0, server_cpus: "3-4", driver_cpus: "1-2", env: {}, tag: "1", machine: nil, dump_at: [] }
OptionParser.new do |opts|
  opts.on("--ruby VERSION") { |v| options[:ruby] = v }
  opts.on("--host HOST", Diagnosis::HOSTS.keys) { |v| options[:host] = v }
  opts.on("--payload BYTES", Integer) { |v| options[:payload] = v }
  opts.on("--concurrency N", Integer) { |v| options[:concurrency] = v }
  opts.on("--warmup SECONDS", Float) { |v| options[:warmup] = v }
  opts.on("--window SECONDS", Float) { |v| options[:window] = v }
  opts.on("--rest SECONDS", Float, "Idle time after the load stops, before the probes") { |v| options[:rest] = v }
  opts.on("--env NAME=VALUE", "Extra host environment, such as MALLOC_ARENA_MAX=2") do |pair|
    name, value = pair.split("=", 2)
    options[:env][name] = value
  end
  opts.on("--dump-at LIST", Array, "Window offsets (s) for heap dump pairs during the load") do |list|
    options[:dump_at] = list.map { |offset| Float(offset) }
  end
  opts.on("--dump-dir DIR", "Directory for heap dumps (default: the work directory)") { |v| options[:dump_dir] = v }
  opts.on("--tag TAG") { |v| options[:tag] = v }
  opts.on("--machine NAME") { |v| options[:machine] = v }
  opts.on("--keep DIR", "Keep work files in DIR") { |v| options[:keep] = v }
  opts.on("--out PATH") { |v| options[:out] = v }
end.parse!
abort "--out is required" unless options[:out]
options[:out] = File.expand_path(options[:out])

exit(Diagnosis::Run.new(options).call.empty? ? 0 : 1)

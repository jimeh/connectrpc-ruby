# frozen_string_literal: true

require "fileutils"
require "json"
require_relative "control"
require_relative "engine"
require_relative "environment"
require_relative "ledger"
require_relative "reconcile"

module Bench
  # One side of a run: a command in its own process group, speaking the
  # control protocol. `config` is its prepare payload; `name` names it in
  # every failure. `engine` is the HTTP/2 engine a measured side must report
  # for its role ({ "server" => "upstream" }), or nil for any other side.
  SideSpec = Data.define(:name, :role, :command, :env, :chdir, :config, :engine) do
    def initialize(engine: nil, **) = super
  end

  # A side that broke the protocol, failed a check, exited badly or hung.
  class SideFailure < StandardError
    attr_reader :side, :kind, :record

    def initialize(side, kind, message, record: nil)
      @side = side
      @kind = kind
      @record = record
      super(message)
    end
  end

  # A running side process. Every wait has an absolute deadline; output that
  # is not one JSON event per line, an early end of output and a non-zero
  # exit each fail the run naming the side.
  class SideProcess
    attr_reader :spec, :pid, :log, :output

    def initialize(spec, work)
      @spec = spec
      @log = File.join(work, "#{spec.name.tr('/:+ ', '____')}.stderr")
      @buffer = +""
      @closed = false
    end

    def name = @spec.name

    # Spawns the side with asynchronous interrupts deferred, so an Interrupt
    # or signal never lands between the spawn and the recording of its pid:
    # the caller registers the side before starting it, and #stop then
    # reaches every process that was started.
    def start
      input, @input = IO.pipe
      @output, output = IO.pipe
      options = { pgroup: true, in: input, out: output, err: [@log, "a"] }
      options[:chdir] = @spec.chdir if @spec.chdir
      Thread.handle_interrupt(Object => :never) do
        @pid = Process.spawn(@spec.env, *@spec.command, **options)
        @waiter = Process.detach(@pid)
      end
      self
    rescue SystemCallError => e
      raise SideFailure.new(name, "start", "could not start: #{e.message}")
    ensure
      input&.close
      output&.close
    end

    def send_command(command)
      @input.write("#{JSON.generate(command)}\n")
      @input.flush
    rescue IOError, SystemCallError => e
      raise SideFailure.new(name, "protocol", "stopped reading commands (#{e.class})")
    end

    # The next event, which must be `event` (or carry a failure), by deadline.
    def expect(event, deadline)
      line = read_line(deadline, event)
      reply = begin
        JSON.parse(line)
      rescue JSON::ParserError
        raise SideFailure.new(name, "protocol", "malformed output while waiting for #{event}: #{line[0, 120].inspect}")
      end
      unless reply.is_a?(Hash) && reply["event"] == event
        raise SideFailure.new(name, "protocol", "sent #{reply.inspect[0, 120]} while waiting for #{event}")
      end

      if reply["failure"]
        failure = reply["failure"]
        raise SideFailure.new(name, "check", "#{failure['check']} check failed: #{failure['message']}", record: reply)
      end
      reply
    end

    # Fails a side whose process reports another HTTP/2 engine than its spec
    # requests.
    def check_engine(environment)
      message = Engine.mismatch(@spec.engine, environment&.fetch("h2_engine", nil))
      raise SideFailure.new(name, "engine", message) if message
    end

    def closed? = @closed
    def buffered? = !@buffer.empty?

    # Called when the side wrote while no event was due: always fails.
    def unexpected_output(deadline)
      line = read_line(deadline, "the window's end")
      raise SideFailure.new(name, "protocol", "sent unexpected output #{line[0, 120].inspect}")
    end

    def read_line(deadline, event)
      until (newline = @buffer.index("\n"))
        remaining = deadline - Bench.now
        raise SideFailure.new(name, "hung", "did not send #{event} by its deadline") unless remaining.positive?
        next unless @output.wait_readable(remaining / 1e9)

        begin
          @buffer << @output.read_nonblock(65_536)
        rescue IO::WaitReadable
          next
        rescue EOFError
          @closed = true
          kind = @buffer.empty? ? "output ended" : "truncated output #{@buffer[0, 80].inspect}"
          raise SideFailure.new(name, "protocol", "#{kind} before #{event}#{exit_note}")
        end
      end
      @buffer.slice!(0..newline).chomp
    end

    def exit_note
      status = @waiter.join(0.5)&.value
      status ? " (#{describe(status)})" : ""
    end

    def describe(status)
      status.signaled? ? "killed by signal #{status.termsig}" : "exit status #{status.exitstatus}"
    end

    # Waits for a clean exit by the deadline.
    def finish(deadline)
      @input.close unless @input.closed?
      status = @waiter.join([(deadline - Bench.now) / 1e9, 0].max)&.value
      raise SideFailure.new(name, "hung", "did not exit by its deadline") unless status
      raise SideFailure.new(name, "exit", "#{describe(status)} after its record") unless status.success?
    end

    # TERM to the group, then KILL after the cleanup budget; true when no
    # process of the group survives within it. A side registered but never
    # spawned, or whose spawn failed, has nothing to stop.
    def stop(cleanup)
      @input.close unless @input.nil? || @input.closed?
      return true unless @pid

      signal("TERM")
      signal("KILL") unless @waiter.join(cleanup)
      @waiter.join(cleanup)
      deadline = Bench.now + (cleanup * 1e9)
      while group_alive?
        signal("KILL")
        return false if Bench.now > deadline

        sleep(0.01)
      end
      true
    ensure
      @output&.close unless @output.nil? || @output.closed?
    end

    def group_alive?
      Process.kill(0, -@pid)
      true
    rescue Errno::ESRCH
      false
    rescue Errno::EPERM
      true
    end

    def signal(name)
      Process.kill(name, -@pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end
  end

  # Durations in seconds; lead is the time between sending the schedule and
  # the warm-up's start, in which every side must acknowledge it.
  Timing = Data.define(:warmup, :window, :drain, :lead, :prepare, :cleanup) do
    def self.default = new(warmup: 5.0, window: 10.0, drain: 35.0, lead: 1.0, prepare: 90.0, cleanup: 5.0)
  end

  # Runs one closed- or open-loop run: the server side, then the client
  # side, common boundaries, both sides' records, clean exits and
  # reconciliation. A failed or hung side ends the run with its name, and so
  # does any other error, naming the side being processed or the
  # supervisor; every process group is stopped either way, and a group that
  # survives its cleanup budget fails the run.
  #
  # Both records are requested and collected, each by its own deadline,
  # even when the first fails, and the run keeps every side's failure in
  # "failures". The headline failure is the server's when it failed its
  # request check (its peer sent a bad request, so the client's resulting
  # call error follows from it); otherwise the client's, then the server's.
  class RunExecutor
    attr_reader :result

    def initialize(id:, work:, server:, client:, timing:, reconcile:)
      @id = id
      @work = work
      @specs = { server: server, client: client }
      @timing = timing
      @reconcile = reconcile
      @sides = {}
      @result = { "status" => "passed", "sides" => {}, "environments" => {} }
    end

    def execute
      started = Bench.now
      FileUtils.mkdir_p(@work)
      run_sides
    rescue SideFailure => e
      fail_run(e.side, e.kind, e.message, status: e.kind == "hung" ? "hung" : "failed")
      @result["sides"][role_of(e.side)] ||= e.record if e.record
    rescue Reconcile::BadRecord => e
      fail_run(@specs.fetch(e.role).name, "records", e.message)
    rescue StandardError => e
      fail_run(@processing || "supervisor", "error", "#{e.class}: #{e.message}")
    ensure
      Thread.handle_interrupt(Object => :never) { stop_all }
      @result["elapsed_s"] = ((Bench.now - started) / 1e9).round(3)
      # Only what a side reported and its check accepted: a run whose
      # measured side never reported records no engine.
      role, engine = @measured
      @result["engine"] = engine
      @result["engine_role"] = role
      @result["logs"] = logs
    end

    private

    def fail_run(side, kind, message, status: "failed")
      @result["status"] = status
      @result["failure"] = { "side" => side, "kind" => kind, "message" => message }
    end

    def role_of(name) = @specs.find { |_role, spec| spec.name == name }&.first&.to_s || name

    def deadline(seconds) = Bench.now + (seconds * 1e9).round

    def start(role, config)
      spec = @specs.fetch(role)
      side = SideProcess.new(spec.with(config: config), @work)
      @sides[role] = side
      side.start
      side.send_command("cmd" => "prepare", "config" => config)
      prepared = side.expect("prepared", deadline(@timing.prepare))
      @result["environments"][role.to_s] = prepared["environment"]
      @result["prepared_#{role}"] = prepared.except("environment", "event")
      observe_engine(side, spec, prepared["environment"])
      prepared
    end

    # Checks the engine a side reports, and keeps the first that passes as
    # the run's measured engine.
    def observe_engine(side, spec, environment)
      side.check_engine(environment)
      role, = spec.engine&.first
      @measured ||= [role, environment.fetch("h2_engine").fetch(role)] if role
    end

    def run_sides
      server = start(:server, @specs.fetch(:server).config)
      client_config = @specs.fetch(:client).config.merge("origin" => server["origin"]).compact
      start(:client, client_config)
      schedule = broadcast_schedule
      quiet(schedule.window_end)
      run_deadline = schedule.window_end + (@timing.drain * 1e9).round
      collect_both(run_deadline)
      @sides.each_value { |side| side.finish(deadline(@timing.cleanup)) }
      reconcile(schedule)
    end

    # Requests each record by its deadline whatever the other's outcome,
    # then raises the headline failure with every failure recorded.
    def collect_both(run_deadline)
      failures = { client: run_deadline, server: run_deadline + (@timing.cleanup * 1e9).round }.filter_map do |role, at|
        collect(role, at)
        nil
      rescue SideFailure => e
        @result["sides"][role.to_s] = e.record.except("event") if e.record
        e
      end
      return if failures.empty?

      @result["failures"] = failures.map { |e| { "side" => e.side, "kind" => e.kind, "message" => e.message } }
      raise headline(failures)
    end

    def headline(failures)
      server = @specs.fetch(:server).name
      failures.find { |e| e.side == server && e.record&.dig("failure", "check") == "request" } || failures.first
    end

    def reconcile(schedule)
      @processing = "supervisor"
      @result["reconcile"] = @reconcile.call(schedule, @work)
      fail_reconcile(@result["reconcile"])
    end

    # Watches every side together until the deadline; no event is due, so
    # any output, or an early end of it, fails the run naming the side.
    def quiet(deadline)
      while (remaining = deadline - Bench.now).positive?
        watching = @sides.values.reject(&:closed?)
        return Bench.sleep_until(deadline) if watching.empty?

        noisy = watching.find(&:buffered?)
        noisy ||= begin
          ready, = IO.select(watching.map(&:output), nil, nil, remaining / 1e9)
          ready && watching.find { |side| side.output.equal?(ready.first) }
        end
        noisy&.unexpected_output(deadline + (@timing.cleanup * 1e9).round)
      end
    end

    def broadcast_schedule
      now = Bench.now
      warmup = now + (@timing.lead * 1e9).round
      window = warmup + (@timing.warmup * 1e9).round
      schedule = Schedule.new(warmup_start: warmup, window_start: window,
                              window_end: window + (@timing.window * 1e9).round)
      @result["schedule"] = schedule.to_h
      command = { "cmd" => "schedule", **schedule.to_h.transform_keys(&:to_s) }
      @sides.each_value { |side| side.send_command(command) }
      @sides.each do |role, side|
        reply = begin
          side.expect("scheduled", warmup)
        rescue SideFailure => e
          raise e unless e.kind == "hung"

          raise SideFailure.new(side.name, "late", "did not send scheduled before the warm-up started")
        end
        @result["quiescent_rss_kb_#{role}"] = reply["quiescent_rss_kb"]
      end
      schedule
    end

    def collect(role, run_deadline)
      side = @sides.fetch(role)
      @processing = side.name
      side.send_command("cmd" => "finish")
      @result["sides"][role.to_s] = side.expect("record", run_deadline).except("event")
    end

    def fail_reconcile(reconciled)
      return if reconciled.nil? || reconciled["status"] == "passed"

      blamed = reconciled["failures"].first.to_s.start_with?("server side") ? :server : :client
      raise SideFailure.new(@specs.fetch(blamed).name, "connections",
                            "connection evidence (#{reconciled['evidence']}): #{reconciled['failures'].first}")
    end

    def stop_all
      record_survivors(@sides.reject { |_role, side| side.stop(@timing.cleanup) }.values.map(&:name))
    end

    # Sides with a process that survived the cleanup budget; the first fails
    # a run that had passed.
    def record_survivors(names)
      return if names.empty?

      @result["survivors"] = (@result.fetch("survivors", []) + names).uniq
      return unless @result["status"] == "passed"

      fail_run(names.first, "cleanup", "a process of its group survived the cleanup budget")
    end

    def logs
      logs = @sides.to_h do |role, side|
        text = File.exist?(side.log) ? File.read(side.log, mode: "rb").scrub : ""
        [role.to_s, Sanitize.text(text.lines.last(40).join)]
      end
      logs.reject { |_role, text| text.empty? }
    end
  end

  # Runs one first-call run: one server, then `processes` fresh client
  # processes in turn, each timing only its first call at the boundary
  # bench/lib/first_call.rb defines. A process that fails before or during
  # its first call fails the run, and so do processes that loaded different
  # versions and a process whose group survives its stop. Each distinct
  # process environment is recorded with its count.
  class FirstCallExecutor < RunExecutor
    def initialize(processes:, **)
      @processes = processes
      super(**)
    end

    private

    def run_sides
      server = start(:server, @specs.fetch(:server).config)
      environments = []
      timings = Array.new(@processes) { |index| first_call(index, server["origin"], environments) }
      @result["sides"]["client"] = { "first_calls" => timings }
      record_environments(environments)
      collect(:server, deadline(@timing.prepare))
      @sides[:server].finish(deadline(@timing.cleanup))
      reconcile(nil)
    end

    def first_call(index, origin, environments)
      spec = @specs.fetch(:client)
      config = spec.config.merge("origin" => origin, "call_id" => index + 1,
                                 "records_path" => File.join(@work, "first-#{index}.calls"))
      side = SideProcess.new(spec.with(name: "#{spec.name} process #{index + 1}", config: config), @work)
      role = :"client_#{index + 1}"
      @sides[role] = side
      side.start
      side.send_command("cmd" => "prepare", "config" => config)
      reply = side.expect("first_call", deadline(@timing.prepare))
      environments << reply["environment"]
      observe_engine(side, spec, reply["environment"])
      side.finish(deadline(@timing.cleanup))
      release(role)
      reply.except("event", "environment")
    end

    # Stops a finished first-call process and unregisters it once no
    # process of its group is left. One that survives the cleanup budget
    # fails the run and stays registered, so the final cleanup stops it
    # again.
    def release(role)
      side = @sides.fetch(role)
      return @sides.delete(role) if side.stop(@timing.cleanup)

      record_survivors([side.name])
    end

    # Each distinct environment (apart from its pid) once, as "client",
    # "client_2" and so on, with the number of processes that reported it.
    def record_environments(environments)
      distinct = environments.compact.group_by { |environment| environment.except("pid") }
      distinct.each_with_index do |(environment, processes), index|
        @result["environments"][index.zero? ? "client" : "client_#{index + 1}"] =
          environment.merge("processes" => processes.size)
      end
      versions = distinct.keys.map { |environment| Environment.versions(environment) }.uniq
      return if versions.size <= 1

      raise SideFailure.new(@specs.fetch(:client).name, "versions",
                            "the first-call processes loaded different versions: #{Environment.drift(versions)}")
    end
  end
end

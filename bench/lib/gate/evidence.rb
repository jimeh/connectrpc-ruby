# frozen_string_literal: true

require "json"
require_relative "../hardening/matrix"
require_relative "../hardening/summary"
require_relative "../load_soak/report"
require_relative "../summary"
require_relative "plan"
require_relative "verdict"

module Bench
  module Gate
    # What one unit's tool wrote, checked against what the unit asked for: a
    # finished run of that tool, on that Ruby, engine, revision and CPU set,
    # with every figure the gate needs from it. The results count only without
    # a problem.
    class Evidence
      # Each soak lane and role that runs connectrpc-async's HTTP/2.
      SOAK_SIDES = [%w[transport client], %w[async server], %w[falcon server], %w[falcon client]].freeze
      # Those whose memory the gate judges. The client's has its own groups.
      SOAK_SERVERS = SOAK_SIDES.select { |_, role| role == "server" }.freeze
      # What the last sample of a soak's side has to hold, after its final GC.
      SOAK_MEMORY = %w[rss_kb heap_live_slots live_slot_bytes uordblks hblkhd].freeze
      # The file that holds an item's results.
      FILES = Hash.new("results.jsonl").merge("soak" => "events.jsonl").freeze
      class Refused < StandardError
      end

      # figures: each round's value of every metric, keyed by [name, entry]; or
      # for the probe matrix each probe's record, keyed by [probe, host,
      # configuration]. problem: why the results do not count, or nil.
      attr_reader :figures, :problem

      # source: the revision the gate runs on. cpus: the unit's CPU lists.
      def initialize(unit, path, source:, cpus: {})
        @unit = unit
        @path = path
        @lines = File.readlines(path)
        @source = source
        @cpus = cpus
        @figures = read
      rescue Refused => e
        @problem = e.message
      rescue StandardError => e
        @problem = "unreadable results (#{e.class}: #{e.message})"
      end

      # A run's probes, also from a partial file.
      def self.probes(lines)
        Hardening::Summary.new(lines).probes
                          .to_h { |probe| [probe.values_at("probe", "host", "configuration"), probe] }
      end

      private

      def read
        @records = @lines.map { |line| JSON.parse(line) }
        case @unit.item
        when "soak" then soak
        when "hardening" then probes
        else bench
        end
      end

      def expect(what, expected, found)
        raise Refused, "#{what} is #{found.inspect}, not #{expected.inspect}" unless found == expected
      end

      # The run's first record, with what every tool writes there.
      def environment(type, **settings)
        record = @records.first || {}
        expect("the first record", type, record["type"])
        expect("revision", @source["revision"], record["revision"])
        expect("dirty", false, record["dirty"])
        settings.each { |name, value| expect(name, value, record.dig("settings", name.to_s)) }
      end

      # The bench and the probes end with their supervisor's verdict on the run.
      def run_environment(finished, **settings)
        environment("run_environment", label: @unit.id, rubies: [@unit.ruby], engine: @unit.engine, **settings)
        expect("pinning", @cpus, @records.first.dig("settings", "pinning").to_h.slice(*@cpus.keys))
        expect("the last record", ["supervisor", finished], @records.last.values_at("type", "status"))
      end

      def bench
        run_environment("passed", groups: [@unit.group.id], rounds: @unit.count)
        each_once("run", [nil]) { |run| expect("the engine of a run", @unit.engine, run["engine"]) }
        each_once("side", %w[client server])
        measured = @unit.group.entries.to_h { |entry| [entry.id, role(entry)] }
        each_once("process_environment", %w[client server]) do |record|
          next unless record["role"] == measured[record["entry"]]

          process(record, record.values_at("entry", "round").join(" round "))
        end
        measured(Summary.new(@path).figures, @unit.group.entries.map { |entry| [@unit.ruby, @unit.name, entry.id] },
                 @unit.count).transform_keys { |_ruby, group, entry| [group, entry] }
      end

      def role(entry) = %i[server host].include?(entry.kind) ? "server" : "client"

      # Yields the records of one type, of which each round has one for each role
      # and nothing else has any. The Go side's count too: its calls are a host's
      # throughput.
      def each_once(type, roles, &)
        expected = [@unit.ruby].product([@unit.group.id], @unit.group.entries.map(&:id), (1..@unit.count).to_a, roles)
        found = @records.select { |record| record["type"] == type }
        expect("the rounds with a #{type}", expected.tally,
               found.map { |record| record.values_at("ruby", "group", "entry", "round", "role") }.tally)
        found.each(&)
      end

      # A measured process says itself which Ruby and engine it ran.
      def process(record, name)
        environment = record["environment"]
        expect("the Ruby of #{name}", @unit.ruby, environment["ruby"].to_s.split[1])
        expect("the engine of #{name}", @unit.engine, environment.dig("h2_engine", record["role"]))
      end

      def soak
        environment("environment", ruby: @unit.ruby, engine: @unit.engine, **Plan::SOAK.transform_keys(&:to_sym))
        summary = LoadSoak::Summary.new(@lines)
        raise Refused, "the soak failed or is incomplete" unless summary.passed?

        SOAK_SIDES.each do |side|
          soak_side(side.join(" "), @records.select { |record| record.values_at("lane", "role") == side })
        end
        memory = summary.memory_figures.transform_values { |figures| figures.transform_values { |value| [value] } }
        measured(memory, SOAK_SERVERS, 1)
      end

      def soak_side(name, records)
        process(records.find { |record| record["type"] == "prepared" }, name)
        raise Refused, "a sample of the #{name} has no RSS" unless
          records.all? { |record| record["type"] != "sample" || record.dig("memory", "rss_kb") }

        memory = records.find { |record| record["type"] == "finish" }["memory"].to_h
        missing = SOAK_MEMORY.reject { |key| memory[key] || memory["mallinfo2"].to_h[key] }
        raise Refused, "the #{name} has no #{missing.join(', ')} after its last GC" if missing.any?
      end

      # Every entry has each of its metrics in every round.
      def measured(figures, keys, rounds)
        keys.each do |key|
          Verdict::METRICS.fetch(@unit.item).each do |metric|
            values = figures.dig(key, metric.id).to_a.compact
            raise Refused, "#{key.join(' ')} has #{values.size} rounds of #{metric.label}, not #{rounds}" unless
              values.size == rounds
          end
        end
        figures.slice(*keys)
      end

      # A probe may fail, but each of them was measured, once.
      def probes
        run_environment("complete")
        found = @records.select { |record| record["type"] == "probe" }
        keys = found.map { |probe| [probe["ruby"], *probe.values_at("probe", "host", "configuration")] }
        expected = Hardening::Matrix.runs.map { |run| [@unit.ruby, run.probe.id, run.host, run.configuration.id] }
        raise Refused, "it measured #{keys.size} probes, not each of the #{expected.size} once" unless
          keys.tally == expected.tally

        failed = found.find { |probe| !%w[pass fail].include?(probe["verdict"]) }
        raise Refused, "#{failed.values_at('probe', 'host', 'configuration').join(' ')} was not measured" if failed

        # A server that died before its last report has no engine here, and its
        # probe failed for that.
        found.each do |probe|
          name = probe.values_at("probe", "host", "configuration").join(" ")
          expect("the Ruby of #{name}", @unit.ruby, probe.dig("environment", "ruby").to_s.split[1])
          engines = probe.fetch("h2_engine", {}).values.compact.map { |roles| roles["server"] }.uniq
          next if engines.empty? && probe["verdict"] == "fail"

          expect("the engine of #{name}", [@unit.engine], engines)
        end
        self.class.probes(@lines)
      end
    end
  end
end

# frozen_string_literal: true

require "open3"

module FuzzCampaign
  # The hyper campaign lane (docs/plans/fuzzing.md Phase 5): connectrpc-hyper's
  # Rust frame-tap properties under the same supervisor, deadlines and report
  # as the core lane. Before the run deadline starts it builds the test binary
  # with hyper:check's target directory, logging to build.log; a failed build
  # ends the run without a worker. The worker is that binary, run serially
  # through gems/connectrpc-hyper/scripts/fuzz.rb, which appends the
  # `finished` record once the binary exits 0. The report goes to
  # vendor/hyper/fuzz/campaign/. Arguments go to the test binary.
  #   ruby scripts/fuzz_campaign.rb --lane hyper [TEST BINARY ARGS...]
  module Hyper
    # The lane's default case multiplier, sized like the core lane's to run in
    # about a fifth of the run deadline (see
    # docs/development.md#hyper-fuzz-campaign for the measured run time).
    CASES = 300
    DIRECTORY = File.join(ROOT, "vendor/hyper/fuzz/campaign")
    PACKAGE = File.join(ROOT, "gems/connectrpc-hyper")

    module_function

    def main(arguments, env)
      settings = FuzzCampaign.read_settings(env, cases: CASES)
      lane = Lane.new(selection(settings, env), arguments)
      FuzzCampaign.finish(Supervisor.new(directory: DIRECTORY, settings: settings, command: nil,
                                         filtered: !arguments.empty?, lane: lane))
    end

    # The selection as the worker's environment record states it. The
    # launcher makes a relative CONNECTRPC_FUZZ_REPLAY absolute against the
    # root, where both this process and the worker start.
    def selection(settings, env)
      only, index, replay = %w[ONLY CASE REPLAY].map { |name| env.fetch("CONNECTRPC_FUZZ_#{name}", "") }
      { "seed" => settings.seed, "cases" => settings.cases,
        "only" => (only.split(",").map(&:strip).reject(&:empty?) unless only.empty?),
        "case" => (number(index) unless index.empty?),
        "replay" => (File.expand_path(replay, ROOT) unless replay.empty?) }
    end

    def number(text) = Integer(text, 10, exception: false) || text

    # The supervisor's view of the hyper lane.
    class Lane
      def initialize(selection, arguments, build: Build)
        @selection = selection
        @arguments = arguments
        @build = build
      end

      def prepare(directory, _command)
        binary, problem = @build.call(directory)
        return [nil, problem] unless binary

        [[RbConfig.ruby, File.join(PACKAGE, "scripts/fuzz.rb"), "--binary", binary, *@arguments], nil]
      end

      def title = "Hyper fuzz campaign"
      def reproduce_task = "hyper:fuzz:campaign"
      def replay_task = "hyper:fuzz"
      def replay_hint = "mise run hyper:fuzz"
      def runtime(_env) = nil

      def problems(records, filtered:, open: nil)
        Check.new(records, @selection, filtered: filtered).problems(open)
      end
    end

    # Builds the test binary and returns its path, or nil and the problem.
    module Build
      module_function

      def call(directory)
        require_relative "../gems/connectrpc-hyper/scripts/bindgen"
        log = File.join(directory, "build.log")
        name = log.delete_prefix("#{ROOT}/")
        FuzzCampaign.console { puts "Building the hyper property tests (log: #{name})" }
        output, errors, status = Open3.capture3(environment, "cargo", "test", "--locked", "--lib", "--no-run",
                                                "--message-format=json", chdir: PACKAGE)
        File.write(log, errors + output)
        binary = executable(output) if status.success?
        binary ? [binary, nil] : [nil, "the test binary did not build (exit #{status.exitstatus}); see #{name}"]
      end

      def environment
        { "CARGO_TARGET_DIR" => File.join(ROOT, "vendor/hyper/target/lint") }.merge(HyperBindgen.environment)
      end

      def executable(output)
        output.each_line.filter_map { |line| Records.parse(line) }.find do |message|
          message["reason"] == "compiler-artifact" && message.dig("profile", "test") && message["executable"]
        end&.fetch("executable")
      end
    end

    # What a clean hyper run requires. libtest has no suite hooks and the
    # properties load no coverage helper, so in place of the core lane's
    # coverage and end records it requires: an environment record matching
    # the run's selection; the `finished` record; no case left open; exactly
    # one passed record per selected property; and every planned generated
    # case run, at least half of them executed or, for a replay, every row of
    # the file for each property that ran, with at least one row run.
    class Check
      def initialize(records, selection, filtered:)
        @of = records.group_by { |record| record["type"] }
        @selection = selection
        @filtered = filtered
        @properties = @of.fetch("property", [])
      end

      def problems(open)
        reported = @of.fetch("problem", []).map { |record| record["message"] }
        environment = @of.fetch("environment", []).last
        return reported + ["the worker never recorded its environment"] unless environment

        reported + mismatches(environment) + ending(open) + Records.broken(@properties) + property_problems(environment)
      end

      private

      # The launcher records the end only after the binary exits 0, which
      # every case must have finished before.
      def ending(open)
        problems = @of.key?("finished") ? [] : ["the worker never recorded its end"]
        open ? problems + ["case #{open['case']} of #{open['property']} started without finishing"] : problems
      end

      def mismatches(environment)
        @selection.filter_map do |key, value|
          next if environment[key] == value

          "the worker ran with #{key} #{environment[key].inspect}, not #{value.inspect}"
        end
      end

      def property_problems(environment)
        names = selected(environment)
        return ["no property ran"] if names.empty?

        problems = names.flat_map { |name| recorded(name, @properties.select { |record| record["property"] == name }) }
        problems + (replay_ran?(names) ? [] : ["the replay ran no row"])
      end

      # CONNECTRPC_FUZZ_ONLY's declared names, or every declared property;
      # test binary arguments narrow the run to the properties that ran.
      def selected(environment)
        if @filtered
          return @properties.reject { |record| record["status"] == "skipped" }.map { |record| record["property"] }.uniq
        end

        only = @selection["only"]
        Array(environment["properties"]).select { |name| only.nil? || only.include?(name) }
      end

      def replay_ran?(names)
        return true unless @selection["replay"]

        @properties.any? { |record| names.include?(record["property"]) && record["corpus"].to_i.positive? }
      end

      def recorded(name, mine)
        return ["declared property #{name} did not run"] if mine.empty?
        return ["property #{name} recorded #{mine.size} results"] if mine.size > 1

        record = mine.first
        return [] if %w[failed aborted].include?(record["status"])
        return ["property #{name} #{record['status']}"] unless record["status"] == "passed"

        @selection["replay"] ? replayed(name, record) : generated(name, record)
      end

      def generated(name, record)
        planned, generated, discarded = record.values_at("planned", "generated", "discarded").map(&:to_i)
        ran = generated + discarded
        problems = ran == planned ? [] : ["property #{name} ran #{ran} of #{planned} planned generated cases"]
        return problems if @selection["case"] || generated * 2 >= planned

        problems + ["property #{name} executed #{generated} of #{planned} planned generated cases; " \
                    "the rest were discarded"]
      end

      def replayed(name, record)
        path = @selection["replay"]
        rows = File.readlines(path).count { |line| Records.parse(line)&.fetch("property", nil) == name }
        corpus = record["corpus"].to_i
        corpus == rows ? [] : ["property #{name} replayed #{corpus} of #{rows} rows in #{path}"]
      rescue SystemCallError => e
        ["the replay file could not be read: #{e.message}"]
      end
    end
  end
end

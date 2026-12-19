# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "time"
require_relative "../environment"
require_relative "plan"

module Bench
  module Gate
    # A gate directory: gate.json, with the settings and revision of the first
    # start and the state of every unit, and units/<unit id>/, each with one
    # tool's results. Only "passed" counts as complete. "running" is what a
    # killed gate run leaves behind, and a unit without a state has not run.
    # Results that another attempt replaces move to replaced/ with their cause.
    class Store
      SOURCE = %w[revision dirty diff_sha256].freeze
      MACHINE = %w[machine cpu_model logical_cpus kernel].freeze
      # The file whose absence means a unit's results are gone.
      EVIDENCE = { "soak" => "events.jsonl" }.freeze

      attr_reader :data

      def self.path(directory) = File.join(directory, "gate.json")

      def self.load(directory)
        new(directory, JSON.parse(File.read(path(directory))))
      rescue Errno::ENOENT, Errno::ENOTDIR
        raise ArgumentError, "#{directory} has no gate.json; start one with `#{COMMAND} run`"
      end

      # Opens the directory for a run, or creates it. Evidence of one gate
      # comes from one revision and one set of settings.
      def self.start(directory, settings, source: Environment.git)
        refuse_tracked(directory)
        unless File.exist?(path(directory))
          raise ArgumentError, "#{directory} holds something else" if Dir.exist?(directory) && !Dir.empty?(directory)

          FileUtils.mkdir_p(directory)
          environment = Environment.run(machine: settings["machine"], settings: {}).slice(*MACHINE)
          return new(directory, { "settings" => settings, **source.slice(*SOURCE), "environment" => environment,
                                  "extended" => [], "units" => {} }).tap(&:save)
        end

        load(directory).tap do |store|
          changed = settings.keys.reject { |key| store.data["settings"][key] == settings[key] }
          if changed.any?
            raise ArgumentError, "#{directory} was started with other settings (#{changed.join(', ')}); it resumes " \
                                 "with: #{store.plan.run_command(directory)}"
          end
          store.check_source(source)
        end
      end

      # Results inside the repository would count as a change of it.
      def self.refuse_tracked(directory)
        return unless File.expand_path(directory).start_with?("#{ROOT}/")

        _, status = Open3.capture2e("git", "check-ignore", "-q", File.join(File.expand_path(directory), "gate.json"),
                                    chdir: ROOT)
        raise ArgumentError, "#{directory} is in the repository and not ignored; use vendor/bench/<name>" if
          status.exitstatus == 1
      end
      private_class_method :refuse_tracked

      def initialize(directory, data)
        @directory = directory
        @data = data
      end

      def check_source(source)
        return if data.slice(*SOURCE) == source.slice(*SOURCE)

        raise ArgumentError, "#{@directory} was started at #{describe(data)}, and this is #{describe(source)}; " \
                             "start a new directory"
      end

      # Holds the directory for the block. The lock goes to the running tool
      # too, so that a tool outliving a killed gate run still holds it.
      def locked
        File.open(File.join(@directory, "gate.lock"), File::RDWR | File::CREAT) do |lock|
          raise ArgumentError, "another gate run, or a tool it started, still uses #{@directory}" unless
            lock.flock(File::LOCK_EX | File::LOCK_NB)

          yield lock
        end
      end

      def plan = Plan.new(data["settings"], extended: data["extended"])

      # Gives these cells more rounds, in every pass.
      def extend_cells(cells)
        data["extended"] |= cells
        save
      end

      # Absolute, since the tools run in the repository's root.
      def results(unit) = File.expand_path(File.join(@directory, "units", unit.id))
      def evidence(unit) = File.join(results(unit), EVIDENCE.fetch(unit.item, "results.jsonl"))
      def state(unit) = data["units"].fetch(unit.id, {})
      def complete?(unit) = state(unit)["status"] == "passed" && File.exist?(evidence(unit))

      # Makes room for an attempt, so attempts never mix. What an earlier one
      # left moves to replaced/, since it may hold failures that a reader has
      # to know about.
      def clear(unit)
        if File.exist?(evidence(unit))
          replaced = state(unit).fetch("replaced", [])
          kept = File.join("replaced", "#{unit.id}-#{replaced.size + 1}")
          FileUtils.mkdir_p(File.join(@directory, "replaced"))
          File.rename(results(unit), File.join(@directory, kept))
          cause = state(unit)["cause"] || "#{state(unit)['status']} (exit #{state(unit)['exit_status'] || 'unknown'})"
          update(unit, cause: nil, replaced: [*replaced, { "results" => kept, "cause" => cause }])
        end
        FileUtils.rm_rf([results(unit), File.join(@directory, "units", ".work", unit.id)])
        FileUtils.mkdir_p(File.dirname(results(unit)))
      end

      # The evidence files that later attempts replaced, with their causes.
      def replaced(unit)
        state(unit).fetch("replaced", []).map do |one|
          [File.join(@directory, one["results"], File.basename(evidence(unit))), one["cause"]]
        end
      end

      def update(unit, **fields)
        data["units"][unit.id] = state(unit).merge(fields.transform_keys(&:to_s))
        save
      end

      # Has complete units measured again for a reason that stays on record.
      def repeat(units, cause)
        units.select { |unit| complete?(unit) }.each { |unit| update(unit, status: "pending", cause: cause) }
      end

      def save
        temporary = "#{self.class.path(@directory)}.tmp"
        File.write(temporary, "#{JSON.pretty_generate(data)}\n")
        File.rename(temporary, self.class.path(@directory))
      end

      private

      def describe(source) = "#{source['revision'].to_s[0, 12]}#{' with local changes' if source['dirty']}"
    end
  end
end

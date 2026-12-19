# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require_relative "../environment"
require_relative "../sides"
require_relative "evidence"
require_relative "plan"

module Bench
  module Gate
    # A gate directory: gate.json, and each tool's results in
    # attempts/<block>/<number>/<unit>/. gate.json holds the settings and source
    # of the first start, the cells with added rounds, and every attempt to
    # measure a block. Only a block's last attempt counts, and only when all of
    # its units passed. An attempt is recorded before it measures anything, and
    # its results are never moved, deleted or written again, so a killed gate
    # run leaves at most an attempt that does not count. Results that were
    # accepted have to stay as they are: without them, nobody could tell what a
    # later attempt replaced.
    class Store
      MACHINE = %w[machine cpu_model logical_cpus kernel].freeze
      # What a measurement runs on and git does not cover: the bundles' ignored
      # locks and the built Go peer.
      FILES = ["Gemfile.lock", "gems/connectrpc-async/Gemfile.lock", "gems/connectrpc-falcon/Gemfile.lock",
               Sides::PEER.delete_prefix("#{ROOT}/")].freeze

      # The cause of the attempts that the measurement rules repeat.
      INCONCLUSIVE = "inconclusive"

      # cause: why a later attempt replaced it, when no unit of it failed.
      Attempt = Data.define(:block, :number, :data) do
        def units = data["units"]
        def state(unit) = units.fetch(unit.id, {})
        def accepted = block.units.select { |unit| state(unit)["status"] == "passed" }
        def complete? = accepted.size == block.units.size
        def current? = complete? && !data["cause"]

        def cause
          return data["cause"] if complete?

          unit = (block.units - accepted).first
          return "interrupted before #{unit.id}" if state(unit).empty?

          "#{unit.id}: #{state(unit).values_at('status', 'problem').compact.join(', ')}"
        end
      end

      attr_reader :directory, :data, :lock

      def self.path(directory) = File.join(directory, "gate.json")

      def self.load(directory)
        new(directory, JSON.parse(File.read(path(directory)))).tap(&:check_results)
      rescue Errno::ENOENT, Errno::ENOTDIR
        raise ArgumentError, "#{directory} has no gate.json; start one with `#{COMMAND} run`"
      end

      # The revision and files that the tools run from.
      def self.source
        files = FILES.to_h do |name|
          file = File.join(ROOT, name)
          [name, (Digest::SHA256.file(file).hexdigest if File.exist?(file))]
        end
        { **Environment.git.slice("revision", "dirty"), "files" => files }
      end

      # Opens the directory for a run, or creates it, and holds it for the
      # block. The lock goes to the running tool too, so that a tool outliving a
      # killed gate run still holds it. Evidence of one gate comes from one
      # clean source and one set of settings.
      def self.open(directory, settings, source: self.source)
        refuse_tracked(directory)
        raise ArgumentError, "the checkout has local changes; commit or remove them first" unless
          source["dirty"] == false

        FileUtils.mkdir_p(directory)
        File.open(File.join(directory, "gate.lock"), File::RDWR | File::CREAT) do |lock|
          raise ArgumentError, "another gate run, or a tool it started, still uses #{directory}" unless
            lock.flock(File::LOCK_EX | File::LOCK_NB)

          store = File.exist?(path(directory)) ? load(directory) : create(directory, settings, source)
          store.hold(lock)
          store.check(settings, source)
          yield store
        end
      end

      def self.create(directory, settings, source)
        raise ArgumentError, "#{directory} holds something else" unless Dir.children(directory) == ["gate.lock"]

        new(directory, { "settings" => settings, "source" => source, "environment" => machine(settings),
                         "extended" => [], "attempts" => {} }).tap(&:save)
      end

      def self.machine(settings) = Environment.run(machine: settings["machine"], settings: {}).slice(*MACHINE)

      # Results inside the repository would count as a change of it.
      def self.refuse_tracked(directory)
        return unless File.expand_path(directory).start_with?("#{ROOT}/")

        _, status = Open3.capture2e("git", "check-ignore", "-q", File.join(File.expand_path(directory), "gate.json"),
                                    chdir: ROOT)
        raise ArgumentError, "#{directory} is in the repository and not ignored; use vendor/bench/<name>" if
          status.exitstatus == 1
      end
      private_class_method :create, :refuse_tracked

      def initialize(directory, data)
        @directory = directory
        @data = data
      end

      def hold(lock) = @lock = lock

      def check(settings, source)
        changed = settings.keys.reject { |key| data["settings"][key] == settings[key] }
        if changed.any?
          raise ArgumentError, "#{@directory} was started with other settings (#{changed.join(', ')}); it resumes " \
                               "with: #{plan.run_command(@directory)}"
        end
        machine = self.class.machine(settings)
        raise ArgumentError, "#{@directory} was started on another machine or kernel; start a new directory" unless
          data["environment"] == machine

        check_source(source)
      end

      def check_results
        plan.blocks.flat_map { |block| attempts(block) }.each do |attempt|
          lost = attempt.accepted.find { |unit| !intact?(attempt, unit) } or next
          raise ArgumentError, "#{evidence(attempt, lost)} is missing or changed since it was accepted; restore it, " \
                               "or start a new directory"
        end
      end

      def check_source(source)
        changed = changes(source)
        return unless changed

        raise ArgumentError, "#{@directory} was started on another source (#{changed}); start a new directory"
      end

      # What differs from the source of the first start, or nil.
      def changes(source)
        was = data["source"]
        return "revision #{was['revision'][0, 12]}, now #{source['revision'][0, 12]}" if
          was["revision"] != source["revision"]
        return "local changes" if source["dirty"] != false

        files = was["files"].keys.reject { |name| was["files"][name] == source["files"][name] }
        files.join(", ") if files.any?
      end

      def plan = @plan ||= Plan.new(data["settings"], extended: data["extended"])

      def attempts(block)
        data["attempts"].fetch(block.id, []).each_with_index.map { |one, index| Attempt.new(block, index + 1, one) }
      end

      # The block's last attempt if it counts, or nil.
      def current(block) = attempts(block).last&.then { |last| last if last.current? }

      # The block's attempts that the rules had repeated, and then the current
      # one or nil. A cell that was decided in one of them stays so.
      def measurements(block)
        attempts(block).select { |one| one.complete? && one.cause == INCONCLUSIVE } + [current(block)]
      end

      # Every attempt that does not count, with the cause.
      def earlier(block) = attempts(block).reject(&:current?)

      # Absolute, since the tools run in the repository's root.
      def results(attempt, unit)
        File.expand_path(File.join(@directory, "attempts", attempt.block.id, attempt.number.to_s, unit.id))
      end

      def evidence(attempt, unit) = File.join(results(attempt, unit), Evidence::FILES[unit.item])

      # Records a new attempt, which replaces the earlier ones as a whole.
      def start(block)
        (data["attempts"][block.id] ||= []) << { "units" => {} }
        save
        attempts(block).last
      end

      def update(attempt, unit, **fields)
        attempt.units[unit.id] = attempt.state(unit).merge(fields.transform_keys(&:to_s))
        save
      end

      # Applies the measurement rules' outcome: the cells to extend get their
      # added rounds, and all rounds of those to repeat count no longer.
      def settle(extend:, repeat:)
        data["extended"] |= extend
        replace(plan.blocks.select { |block| repeat.include?(block.cell) }, INCONCLUSIVE)
      end

      # Has probe runs measured again, for a cause outside the server.
      def rerun_probes(ids, cause)
        blocks = plan.blocks.select { |block| block.item == "hardening" && current(block) }
        unknown = (ids - blocks.map(&:id)).join(", ")
        raise ArgumentError, "no complete probe run #{unknown}; gate.md names them" unless unknown.empty?

        replace(blocks.select { |block| ids.include?(block.id) }, cause)
      end

      def save
        temporary = "#{self.class.path(@directory)}.tmp"
        File.write(temporary, "#{JSON.pretty_generate(data)}\n")
        File.rename(temporary, self.class.path(@directory))
      end

      def self.digest(path) = Digest::SHA256.file(path).hexdigest

      private

      def replace(blocks, cause)
        blocks.filter_map { |block| current(block) }.each { |attempt| attempt.data["cause"] = cause }
        @plan = nil
        save
      end

      def intact?(attempt, unit)
        file = evidence(attempt, unit)
        File.exist?(file) && self.class.digest(file) == attempt.state(unit)["sha256"]
      end
    end
  end
end

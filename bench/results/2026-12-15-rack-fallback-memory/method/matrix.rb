# frozen_string_literal: true

# Runs the #316 matrix through drive.rb: each Ruby in turn, each round, each
# scenario, every variant once. A variant is a host with or without the
# Async unlink ablation (probe.rb). Round 1 runs the variants in a seeded
# order and round 2 in reverse, so each variant takes mirrored positions.
# After each run the heap dump pair goes through holders.rb into
# holders.jsonl beside results.jsonl, and the dumps are deleted. A run that
# drive.rb reports as failed keeps its dumps and is not analyzed. The matrix
# options, seed and variant order included, are appended to matrix.jsonl,
# one line per invocation. Usage:
#
#   ruby bench/results/2026-12-15-rack-fallback-memory/method/matrix.rb \
#     --out vendor/bench/rack-fallback/matrix --window 240 --dump-at 210
require "fileutils"
require "json"
require "optparse"
require "open3"
require "time"

METHOD = __dir__
SCENARIOS = { "64k-c64" => [65_536, 64], "1m-c8" => [1_048_576, 8] }.freeze
VARIANTS = [%w[falcon-h1 0], %w[falcon-h1-rack 0], %w[falcon-h1 1], %w[falcon-h1-rack 1]].freeze

options = { rubies: %w[4.0.9 3.4.12], scenarios: SCENARIOS.keys, rounds: 2, window: 240, dump_at: 210, rest: 30,
            seed: 316, machine: nil }
OptionParser.new do |opts|
  opts.on("--out DIR") { |v| options[:out] = File.expand_path(v) }
  opts.on("--ruby LIST", Array) { |v| options[:rubies] = v }
  opts.on("--scenario LIST", Array) { |v| options[:scenarios] = v }
  opts.on("--rounds N", Integer) { |v| options[:rounds] = v }
  opts.on("--window SECONDS", Float) { |v| options[:window] = v }
  opts.on("--dump-at SECONDS", Float) { |v| options[:dump_at] = v }
  opts.on("--rest SECONDS", Float) { |v| options[:rest] = v }
  opts.on("--seed N", Integer) { |v| options[:seed] = v }
  opts.on("--machine NAME") { |v| options[:machine] = v }
end.parse!
abort "--out is required" unless options[:out]

dumps = File.join(options[:out], "dumps")
FileUtils.mkdir_p(dumps)
results = File.join(options[:out], "results.jsonl")
holders = File.join(options[:out], "holders.jsonl")
order = VARIANTS.shuffle(random: Random.new(options[:seed]))
invocation = options.except(:out).merge(order: order, started_at: Time.now.utc.iso8601)
File.open(File.join(options[:out], "matrix.jsonl"), "a") { |file| file.puts(JSON.generate(invocation)) }
failures = 0
options[:rubies].each do |ruby|
  (1..options[:rounds]).each do |round|
    options[:scenarios].each do |scenario|
      payload, concurrency = SCENARIOS.fetch(scenario)
      (round.odd? ? order : order.reverse).each_with_index do |(host, unlink), position|
        tag = "r#{round}p#{position + 1}#{'-unlink' if unlink == '1'}"
        id = "#{ruby}-#{host}-#{payload}-c#{concurrency}-#{tag}"
        warn "#{Time.now.utc.strftime('%H:%M:%S')} #{id}"
        command = [RbConfig.ruby, File.join(METHOD, "drive.rb"), "--ruby", ruby, "--host", host,
                   "--payload", payload.to_s, "--concurrency", concurrency.to_s, "--window", options[:window].to_s,
                   "--rest", options[:rest].to_s, "--dump-at", options[:dump_at].to_s, "--dump-dir", dumps,
                   "--env", "PROBE_ASYNC_UNLINK=#{unlink}", "--tag", tag, "--out", results]
        command += ["--machine", options[:machine]] if options[:machine]
        unless system(*command)
          failures += 1
          warn "#{id} failed"
          next
        end
        live = File.join(dumps, "#{id}-0-live.jsonl")
        report, status = Open3.capture2(RbConfig.ruby, File.join(METHOD, "holders.rb"), live,
                                        File.join(dumps, "#{id}-0-gc.jsonl"))
        if status.success?
          entry = { "run" => id, "dump" => 0, "report" => JSON.parse(report) }
          File.open(holders, "a") { |file| file.puts(JSON.generate(entry)) }
          FileUtils.rm_f([live, File.join(dumps, "#{id}-0-gc.jsonl")])
        else
          failures += 1
          warn "#{id}: holders.rb failed"
        end
      end
    end
  end
end
exit(failures.zero? ? 0 : 1)

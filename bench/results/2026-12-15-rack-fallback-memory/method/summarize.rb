# frozen_string_literal: true

# Renders the per-run tables of summary.md from drive.rb's results.jsonl and
# holders.rb's holders.jsonl (one object per line with "run" and its report).
# Window figures use the samples from the window's start up to the first
# heap dump, which slows the host. A run that drive.rb recorded as failed is
# marked in the per-run tables; matrix.rb does not analyze its dumps.
# Usage: ruby summarize.rb RESULTS_JSONL [HOLDERS_JSONL] > summary.md
require "json"

module Summarize # rubocop:disable Metrics/ModuleLength
  MIB = 1024.0

  module_function

  def runs(path)
    lines = File.foreach(path).map { |line| JSON.parse(line) }
    lines.group_by { |line| line["run"] }.map do |id, group|
      { id: id, run: group.find { |line| line["type"] == "run" },
        probes: group.reject { |line| line["type"] == "run" } }
    end
  end

  # The window's samples, the after-load probe lines and their figures.
  def figures(entry)
    schedule = entry[:run].fetch("schedule")
    samples = entry[:probes].select { |line| line["probe"] == "sample" }
    dump = entry[:probes].find { |line| line["probe"] == "dump" }
    cutoff = dump ? dump["at"] - dump["elapsed_ns"] : schedule["window_end"]
    window = samples.select { |line| line["at"] >= schedule["window_start"] && line["at"] < cutoff }
    probe = ->(name, label = nil) { entry[:probes].find { |line| line["probe"] == name && line["label"] == label } }
    first = window.first || {}
    rss = window.map { |line| line["rss_kb"] }
    gc_after = probe.call("gc")&.fetch("after")
    {
      "start" => first["rss_kb"], "max" => rss.max, "end" => rss.last,
      "old_max" => window.map { |line| line.dig("gc", "old_objects") }.compact.max,
      "majors" => window.empty? ? nil : window.last.dig("gc", "major_gc_count") - first.dig("gc", "major_gc_count"),
      "stopped" => probe.call("mark", "load_stopped")&.dig("after", "rss_kb"),
      "rested" => probe.call("census", "before_gc")&.dig("after", "rss_kb") && rested(entry),
      "before_gc_memsize" => census_memsize(probe.call("census", "before_gc")),
      "after_gc" => gc_after&.fetch("rss_kb"),
      "after_gc_memsize" => census_memsize(probe.call("census", "after_gc")),
      "after_gc_malloc" => gc_after&.dig("mallinfo2", "uordblks"),
      "after_trim" => probe.call("trim")&.dig("after", "rss_kb")
    }
  end

  # The heap before the census walk when the probe recorded it (runs after
  # the matrix), else after the walk.
  def census_memsize(line) = line && (line["memsize_before_walk"] || line["memsize_of_all"])

  # The last sample before the first after-load probe that pauses.
  def rested(entry)
    census = entry[:probes].find { |line| line["probe"] == "census" }
    entry[:probes].select { |line| line["probe"] == "sample" && line["at"] < census["at"] }.last&.fetch("rss_kb")
  end

  # The run id, with drive.rb's recorded failures. Records from before
  # drive.rb stored them carry only the sides' own failures.
  def label(entry)
    run = entry[:run]
    failures = run["failures"] || [run.dig("driver", "failure"), run.dig("host", "failure")].compact
    failures.empty? ? entry[:id] : "#{entry[:id]} (failed: #{failures.join('; ')})"
  end

  def mib(kib) = kib ? (kib / MIB).round.to_s : "-"
  def bytes_mib(bytes) = bytes ? (bytes / MIB / MIB).round.to_s : "-"

  def render(results, holders)
    out = ["| Run | Calls | RSS start / max / end (MiB) | Growth | Old objects max | Majors |",
           "| --- | --- | --- | --- | --- | --- |"]
    entries = runs(results)
    entries.each do |entry|
      figure = figures(entry)
      growth = figure["max"] && figure["start"] ? mib(figure["max"] - figure["start"]) : "-"
      out << "| #{label(entry)} | #{entry[:run].dig('driver', 'calls')} | #{mib(figure['start'])} / " \
             "#{mib(figure['max'])} / #{mib(figure['end'])} | #{growth} | #{figure['old_max']} | #{figure['majors']} |"
    end
    out << "" << "After the load stopped (RSS in MiB; Ruby memsize and malloc in use in MiB). The census walks " \
                 "every object and itself triggers GCs, so its memsize is not the heap as it stood at rest:" << ""
    out << "| Run | RSS at stop | RSS after rest | memsize at first census | RSS after full GC | " \
           "memsize at second census | " \
           "malloc in use after GC | RSS after trim |"
    out << "| --- | --- | --- | --- | --- | --- | --- | --- |"
    entries.each do |entry|
      figure = figures(entry)
      out << "| #{label(entry)} | #{mib(figure['stopped'])} | #{mib(figure['rested'])} | " \
             "#{bytes_mib(figure['before_gc_memsize'])} | #{mib(figure['after_gc'])} | " \
             "#{bytes_mib(figure['after_gc_memsize'])} | #{bytes_mib(figure['after_gc_malloc'])} | " \
             "#{mib(figure['after_trim'])} |"
    end
    out.concat(series_table(entries))
    out.concat(holder_table(holders)) if holders
    "#{out.join("\n")}\n"
  end

  # RSS and live heap slots every 30 s from the window's start, through the
  # dump and the after-load phase, until the full GC probe.
  def series_table(entries)
    rows = ["", "RSS in MiB / live heap slots in thousands, every 30 s from the window's start (the heap dump " \
                "runs at 210 s and the load stops at 240 s):", ""]
    entries.each do |entry|
      start = entry[:run].dig("schedule", "window_start")
      gc = entry[:probes].find { |line| line["probe"] == "gc" }
      samples = entry[:probes].select do |line|
        line["probe"] == "sample" && line["at"] >= start && (!gc || line["at"] < gc["at"] - gc["elapsed_ns"])
      end
      points = samples.chunk_while { |a, b| (a["at"] - start) / 30_000_000_000 == (b["at"] - start) / 30_000_000_000 }
                      .map(&:first)
      cells = points.map { |line| "#{mib(line['rss_kb'])}/#{line.dig('gc', 'heap_live_slots') / 1000}" }
      rows << "- #{label(entry)}: #{cells.join(', ')}"
    end
    rows
  end

  def holder_table(path)
    rows = ["", "Heap dump pairs during the load (holders.rb). The second dump follows a full GC, but requests keep " \
                "running during the pair, so it also holds objects allocated after the GC, and the first dump " \
                "holds objects released during the pair:", "",
            "| Run | Dump | Second dump memsize (MiB) | Finished tasks in second dump | Holding a response | " \
            "Longest chain | Old objects in the first dump only (MiB) |",
            "| --- | --- | --- | --- | --- | --- | --- |"]
    File.foreach(path) do |line|
      entry = JSON.parse(line)
      report = entry.fetch("report")
      tasks = report.fetch("finished_tasks")
      responses = tasks["promise_values"].select { |key, _| key.include?("Response") }.values.sum
      rows << "| #{entry['run']} | #{entry['dump']} | #{bytes_mib(report.dig('memsize', 'after_gc'))} | " \
              "#{tasks['count']} | #{responses} | #{tasks['longest_chain']} | " \
              "#{bytes_mib(report.dig('memsize', 'freed_old'))} |"
    end
    rows
  end
end

results, holders = ARGV
abort "usage: summarize.rb RESULTS_JSONL [HOLDERS_JSONL]" unless results
puts Summarize.render(results, holders)

# frozen_string_literal: true

require "yaml"

# Resolves a suite's engine_inventory.yml to its examples. A file entry covers
# every example in that file, and its first matching exception changes fields.
# The inventory files describe the fields.
class EngineInventory
  VALUES = {
    "role" => %w[server client both none],
    "peer" => %w[own async-http raw none],
    "engine" => %w[any upstream owned none]
  }.freeze
  DEFAULTS = { "role" => nil, "peer" => nil, "engine" => nil, "change" => nil }.freeze
  FIELDS = DEFAULTS.keys.freeze

  # Every loaded example, including those a run filters out.
  def self.loaded_examples
    RSpec.world.all_examples.map do |example|
      [File.basename(example.metadata.fetch(:rerun_file_path)), example.full_description]
    end
  end

  def initialize(path)
    data = YAML.safe_load_file(path)
    @files = data.fetch("files")
    @changes = data.fetch("changes")
    @directory = File.dirname(path)
  end

  # The classification of an example, or nil when no rule covers it.
  def classify(file, description)
    entry = @files[file] or return
    rule = exception_for(entry, description)
    DEFAULTS.merge(entry.slice(*FIELDS), rule.to_h.slice(*FIELDS))
  end

  # The RSpec metadata that selects an example by its classification.
  def self.tags(fields)
    { h2_engine: fields.fetch("engine").to_sym, h2_role: fields.fetch("role").to_sym, h2_owned: owned?(fields),
      h2_change: fields.fetch("change") }
  end

  # Whether the owned engine, which has the server role only, serves an example.
  def self.owned?(fields)
    %w[any owned].include?(fields.fetch("engine")) && %w[server both].include?(fields.fetch("role"))
  end

  # The classification of an RSpec example, given its metadata.
  def classify_example(metadata)
    classify(File.basename(metadata.fetch(:rerun_file_path)), metadata.fetch(:full_description))
  end

  # The examples whose metadata disagrees with their classification, which
  # a `--tag` run would wrongly select or leave out.
  def untagged(examples)
    examples.reject do |example|
      fields = classify_example(example.metadata)
      tags = fields && self.class.tags(fields)
      tags && example.metadata.slice(*tags.keys) == tags
    end.map(&:full_description)
  end

  # What is wrong with the inventory for the loaded examples, as
  # [file, full description] pairs. A focused run loads only some files, so
  # rules are checked against examples only for those.
  def problems(examples)
    by_file = examples.group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
    missing_files + by_file.flat_map { |file, descriptions| file_problems(file, descriptions) }
  end

  private

  def exceptions(entry) = entry.fetch("except", [])

  def exception_for(entry, description)
    exceptions(entry).find do |exception|
      match = exception.fetch("match")
      pattern = match[%r{\A/(.+)/\z}, 1]
      pattern ? description.match?(Regexp.new(pattern)) : description.include?(match)
    end
  end

  def missing_files
    @files.keys.reject { |file| File.exist?(File.join(@directory, file)) }.map { |file| "#{file}: no such spec file" }
  end

  def file_problems(file, descriptions)
    entry = @files[file] or return ["#{file}: not in the inventory"]

    invalid = descriptions.filter_map do |description|
      reason = invalid(classify(file, description))
      "#{file}: #{reason} for #{description.inspect}" if reason
    end
    rule_problems(file, entry, descriptions) + invalid.first(1)
  end

  def rule_problems(file, entry, descriptions)
    unknown = [entry, *exceptions(entry)].flat_map(&:keys) - FIELDS - %w[match except]
    used = descriptions.filter_map { |description| exception_for(entry, description) }
    # By identity, since of two equal exceptions only the first ever matches.
    unused = exceptions(entry).reject { |exception| used.any? { |one| one.equal?(exception) } }
    unknown.map { |key| "#{file}: unknown field #{key.inspect}" } +
      unused.map { |exception| "#{file}: no example matches #{exception.fetch('match').inspect}" }
  end

  def invalid(fields)
    name, value = fields.slice(*VALUES.keys).find { |key, given| !VALUES.fetch(key).include?(given) }
    return "unknown #{name} #{value.inspect}" if name

    change = fields.fetch("change")
    return "unknown change #{change.inspect}" if change && !@changes.key?(change)

    "an engine but no HTTP/2 role" if fields.fetch("role") == "none" && fields.fetch("engine") == "any"
  end
end

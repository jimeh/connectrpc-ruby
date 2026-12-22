# frozen_string_literal: true

require_relative "support/engine_inventory"

RSpec.describe EngineInventory do
  def inventory(files, changes = {})
    Dir.mktmpdir do |directory|
      path = File.join(directory, "engine_inventory.yml")
      File.write(path, JSON.generate("changes" => changes, "files" => files))
      files.each_key { |file| File.write(File.join(directory, file), "") unless file == "gone_spec.rb" }
      yield described_class.new(path)
    end
  end

  rule = { "role" => "server", "peer" => "raw", "engine" => "any" }

  it "classifies every loaded example of this suite" do
    subject = described_class.new(File.join(__dir__, "engine_inventory.yml"))
    expect(subject.problems(described_class.loaded_examples)).to be_empty
  end

  it "tags every loaded example with its classification" do
    subject = described_class.new(File.join(__dir__, "engine_inventory.yml"))
    expect(subject.untagged(RSpec.world.all_examples)).to be_empty
  end

  it "applies the first matching exception over the file's rule" do
    exceptions = [{ "match" => "as a client", "role" => "client" }, { "match" => "client", "role" => "none" }]
    inventory("a_spec.rb" => { **rule, "except" => exceptions }) do |subject|
      expect(subject.classify("a_spec.rb", "resets as a client")).to include("role" => "client", "peer" => "raw")
      expect(subject.classify("a_spec.rb", "resets")).to include("role" => "server", "change" => nil)
    end
  end

  it "tags what the owned engine serves: the examples of a server that are not today's engine's own" do
    served = [%w[any server], %w[any both], %w[owned server], %w[any client], %w[upstream server], %w[none none]]
             .select { |engine, role| described_class.owned?("engine" => engine, "role" => role) }
    expect(served).to eq([%w[any server], %w[any both], %w[owned server]])
  end

  {
    "an unlisted file" => [{}, ["a_spec.rb: not in the inventory"]],
    "an exception that matches nothing" =>
      [{ "a_spec.rb" => { **rule, "except" => [{ "match" => "gone", "role" => "client" }] } },
       ['a_spec.rb: no example matches "gone"']],
    "an exception repeated" =>
      [{ "a_spec.rb" => { **rule, "except" => [{ "match" => "resets", "role" => "client" }] * 2 } },
       ['a_spec.rb: no example matches "resets"']],
    "a file without a role" =>
      [{ "a_spec.rb" => rule.except("role") }, ['a_spec.rb: unknown role nil for "resets"']],
    "a misspelled field" =>
      [{ "a_spec.rb" => { **rule, "chnage" => "resets" } }, ['a_spec.rb: unknown field "chnage"']],
    "an undescribed change" =>
      [{ "a_spec.rb" => { **rule, "change" => "other" } }, ['a_spec.rb: unknown change "other" for "resets"']],
    "a deleted file" =>
      [{ "a_spec.rb" => rule, "gone_spec.rb" => rule }, ["gone_spec.rb: no such spec file"]]
  }.each do |problem, (files, expected)|
    it "reports #{problem}" do
      inventory(files) { |subject| expect(subject.problems([["a_spec.rb", "resets"]])).to eq(expected) }
    end
  end
end

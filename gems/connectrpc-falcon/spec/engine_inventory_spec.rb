# frozen_string_literal: true

require_relative "../../connectrpc-async/spec/support/engine_inventory"

# The resolver's own examples are in connectrpc-async's engine_inventory_spec.
RSpec.describe EngineInventory do
  it "classifies every loaded example of this suite" do
    subject = described_class.new(File.join(__dir__, "engine_inventory.yml"))
    expect(subject.problems(described_class.loaded_examples)).to be_empty
  end
end

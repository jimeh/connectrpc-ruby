# frozen_string_literal: true

require_relative "support/reference_model"
require_relative "support/frame_sequence"

# Random frame and call sequences must leave the protocol model and an
# independent reading of RFC 9113 in the same state after every step.
RSpec.describe "Frame sequences" do
  runs = Integer(ENV.fetch("CONNECTRPC_HTTP2_RUNS", "2000"))

  before do
    budgets = "ConnectRPC::HTTP2::Model::Budgets"
    stub_const("#{budgets}::EARLY_RESETS_PER_STREAM", 1)
    stub_const("#{budgets}::LEAST_EARLY_RESETS", FrameSequence::BUDGETS[:early_resets])
    # So that short blocks come in pieces as well.
    stub_const("ConnectRPC::HTTP2::HeaderList::Decompressor::PROGRESS", 1)
  end

  %i[server client].each do |role|
    it "agrees with the reference model as a #{role}" do
      base = Integer(ENV.fetch("CONNECTRPC_HTTP2_SEED", Random.new_seed % (2**32)))
      covered = Hash.new(0)
      runs.times do |index|
        sequence = FrameSequence.generate(role, Random.new(base + index), covered)
        difference = FrameSequence.difference(role, sequence, covered)
        next unless difference

        shortest = FrameSequence.shrink(role, sequence)
        raise RSpec::Expectations::ExpectationNotMetError, <<~MESSAGE
          CONNECTRPC_HTTP2_SEED=#{base + index} CONNECTRPC_HTTP2_RUNS=1 repeats this #{role} sequence.
          #{FrameSequence.difference(role, shortest)}
          After:
            #{shortest.map(&:inspect).join("\n  ")}
        MESSAGE
      end
      # A generator that stops reaching a rule would otherwise pass silently.
      next if runs < 2000

      expect(FrameSequence.unreached(role, covered)).to eq([])
    end
  end
end

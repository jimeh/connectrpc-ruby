# frozen_string_literal: true

# Decoding with a limit must leave the HPACK context as decoding without one
# does, whatever the limit drops. HEADER_LIST_SEED repeats a run.
RSpec.describe ConnectRPC::HTTP2::HeaderList, "with random lists and limits" do
  names = %w[:path accept content-type cookie x-a x-b x-long-name-of-a-field x-status]

  def random_fields(random, names)
    Array.new(random.rand(0..12)) do
      # Few names and values, so later blocks refer to the dynamic table.
      size = [0, 1, 20, 300, 1_500].sample(random: random)
      [names.sample(random: random), %w[v w].sample(random: random) * size]
    end
  end

  # The fields before the first that takes the list over the limit.
  def within(fields, limit)
    size = 0
    fields.take_while { |name, value| (size += name.bytesize + value.bytesize + 32) <= limit }
  end

  it "keeps the same prefix and HPACK context as an unbounded decoder" do
    seed = Integer(ENV.fetch("HEADER_LIST_SEED", Random.new_seed % 1_000_000))
    exceeded = only_updates = 0
    40.times do |connection|
      random = Random.new(seed + connection)
      encoder = Protocol::HPACK::Context.new(huffman: %i[never always shorter].sample(random: random))
      bounded = Protocol::HPACK::Context.new
      unbounded = Protocol::HPACK::Context.new
      # At least every literal and first fragment passes: only the list is cut.
      limit = random.rand(1_500..6_000)
      8.times do |index|
        fields = random_fields(random, names)
        compressor = Protocol::HPACK::Compressor.new(String.new.b, encoder)
        size = [nil, nil, 0, 100, 4_096].sample(random: random)
        compressor.write_header(encoder.change_table_size(size)) if size
        block = compressor.encode(fields)
        # A first fragment over that fails the connection instead.
        break if block.bytesize > 4 * limit

        context = "HEADER_LIST_SEED=#{seed}, connection #{connection}, block #{index}, limit #{limit}"
        kept = described_class.decode(block, bounded, limit: limit, table_size_limit: 4_096)
        if fields.any?
          all = Protocol::HPACK::Decompressor.new(block, unbounded, table_size_limit: 4_096).decode([])
          expect(all).to eq(fields), context
        elsif size
          # protocol-hpack's own decoder rejects a block with only an update.
          unbounded.table_size = size
          only_updates += 1
        end
        expect(kept).to eq(within(fields, limit)), context
        expect(kept.exceeded?).to eq(kept.size < fields.size), context
        expect([bounded.table, bounded.table_size]).to eq([unbounded.table, unbounded.table_size]), context
        exceeded += 1 if kept.exceeded?
      end
    end
    # Each kind of block was exercised.
    expect(only_updates).to be_positive, "HEADER_LIST_SEED=#{seed}: no block had only an update"
    expect(exceeded).to be_between(10, 250), "HEADER_LIST_SEED=#{seed}: #{exceeded} lists exceeded their limit"
  end
end

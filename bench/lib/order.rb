# frozen_string_literal: true

require "zlib"

module Bench
  # Seeded, counterbalanced run order (docs/plans/benchmarks.md, D6). Rounds
  # are rows of random Latin squares, so each entry takes each position as
  # equally often as the round count allows; a seeded search then keeps the
  # first draw in which each declared pair's members precede each other in as
  # many rounds as the count allows (3 to 2 either way at five rounds).
  module Order
    ATTEMPTS = 100_000

    module_function

    # entries: entry ids; pairs: [[a, b], ...] of entry ids. Returns one array
    # of entry ids per round. The salt (the group id) separates groups that
    # share a seed.
    def rounds(entries, rounds:, seed:, pairs: [], salt: "")
      random = Random.new(seed ^ Zlib.crc32(salt))
      indexes = pairs.map { |pair| pair.map { |entry| entries.index(entry) || raise(ArgumentError, entry) } }
      ATTEMPTS.times do
        rows = draw(entries.size, rounds, random)
        return rows.map { |row| row.map { |index| entries[index] } } if pairs_balanced?(rows, indexes)
      end
      raise "no counterbalanced order for #{entries.size} entries over #{rounds} rounds"
    end

    def draw(size, rounds, random)
      rows = []
      rows.concat(latin_square(size, random)) while rows.size < rounds
      rows.first(rounds)
    end

    # A cyclic square with its rows, columns and symbols shuffled.
    def latin_square(size, random)
      rows = (0...size).to_a.shuffle(random: random)
      columns = (0...size).to_a.shuffle(random: random)
      symbols = (0...size).to_a.shuffle(random: random)
      rows.map { |row| columns.map { |column| symbols[(row + column) % size] } }
    end

    def pairs_balanced?(rows, pairs)
      pairs.all? do |first, second|
        before = rows.count { |row| row.index(first) < row.index(second) }
        before.between?(rows.size / 2, (rows.size + 1) / 2)
      end
    end
  end
end

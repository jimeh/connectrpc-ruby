# frozen_string_literal: true

RSpec.describe "HTTP/2 header list decoding" do
  let(:header_list) { AsyncHelpers::INTERNAL::HeaderList }
  let(:encoder) { Protocol::HPACK::Context.new(huffman: :never) }
  let(:decoder) { Protocol::HPACK::Context.new }

  def encode(fields, context = encoder) = Protocol::HPACK::Compressor.new(String.new.b, context).encode(fields)

  # An encoding that leaves the shared encoder untouched.
  def fresh(fields) = encode(fields, Protocol::HPACK::Context.new(huffman: :never))

  def decode(block, limit, fragments: [block.bytesize], context: decoder)
    header_list.decode(block, context, limit: limit, table_size_limit: 4_096, fragments: fragments)
  end

  # Each field counts name + value + 32 bytes: ["a", 7 bytes] is 40.
  def field(name, size) = [name, "v" * (size - name.bytesize - 32)]

  def compression_error(message) = raise_error(Protocol::HPACK::CompressionError, message)

  it "keeps a list exactly at the limit and drops every field from the first that exceeds it" do
    fields = [field("a", 40), field("b", 60)]
    kept = decode(encode(fields), 100)
    expect(kept).to eq(fields)
    expect(kept).not_to be_exceeded

    fields = [field("a", 40), field("b", 61), field("c", 33)]
    kept = decode(encode(fields), 100)
    expect(kept).to eq(fields.first(1))
    expect(kept).to be_exceeded
  end

  it "decodes an exceeded block in full, so the next block shares the HPACK context" do
    big = field("x-big", 3_000)
    expect(decode(encode([big, field("a", 40)]), 2_990)).to eq([])
    expect(decoder.table).to include(big)

    # The encoder now refers to the big field by its dynamic table index.
    block = encode([big, field("b", 50)])
    expect(block.bytesize).to be < 60
    expect(decode(block, 4_096)).to eq([big, field("b", 50)])
  end

  it "records the first content-type and whether a pseudo-header field appeared, kept or dropped" do
    kept = decode(encode([%w[:method GET], field("a", 90), %w[content-type application/grpc], %w[:path /]]), 100)
    expect(kept).to eq([%w[:method GET]])
    expect([kept.content_type, kept.pseudo_header?]).to eq(["application/grpc", true])

    kept = decode(encode([field("a", 90), %w[content-type text/plain], %w[:path /], %w[content-type other]]), 100)
    expect(kept).to eq([field("a", 90)])
    expect([kept.content_type, kept.pseudo_header?]).to eq(["text/plain", true])

    kept = decode(encode([field("a", 40)]), 100)
    expect([kept.content_type, kept.pseudo_header?]).to eq([nil, false])
  end

  # x/net/http2 fails a fragment larger than twice the header and trailer
  # budgets left, the trailer budget being the whole limit here.
  it "fails before decoding a first fragment over twice the limit plus the trailer budget" do
    block = encode(Array.new(8) { |index| ["a#{index}", "v"] })
    quarter = (block.bytesize + 3) / 4
    expect { decode(block, quarter - 1) }.to raise_error(Protocol::HTTP2::ProtocolError) do |error|
      expect(error.code).to eq(Protocol::HTTP2::PROTOCOL_ERROR)
    end
    expect(decoder.table).to be_empty
    expect(decode(block, quarter)).to be_exceeded
  end

  it "fails on a later fragment once the list is exceeded" do
    first = encode([field("a", 40), field("b", 100)])
    block = first + encode([field("c", 33)])

    expect { decode(block, 100, fragments: [first.bytesize, block.bytesize - first.bytesize]) }
      .to raise_error(Protocol::HTTP2::ProtocolError)
    expect(decode(first, 100)).to be_exceeded
  end

  # A field that crosses into a fragment is checked against the budget left
  # before that field: here 60 bytes, though the field leaves none, so the
  # bound is 2 * (60 + 100) = 320.
  it "checks a fragment that a field spans against the budget before that field" do
    fields = [field("a", 40), field("b", 60)]
    block = encode(fields)
    expect(decode(block, 100, fragments: [block.bytesize - 10, 10])).to eq(fields)

    over = [field("a", 40), ["b", "v" * 90], *%w[c d e].map { |name| [name, "w" * 90] }]
    block = fresh(over)
    b_start = fresh(over.first(1)).bytesize
    b_end = fresh(over.first(2)).bytesize
    [321, 320].each { |tail| expect(block.bytesize - tail).to be_between(b_start + 1, b_end - 1) }

    expect { decode(block, 100, fragments: [block.bytesize - 321, 321], context: decoder.dup) }
      .to raise_error(Protocol::HTTP2::ProtocolError)
    expect(decode(block, 100, fragments: [block.bytesize - 320, 320])).to be_exceeded
  end

  # protocol-hpack's own integer loop shifts a growing Integer for every
  # continuation byte. x/net/http2 stops after nine.
  it "fails an HPACK integer with more than nine continuation bytes quickly" do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    expect { decode(("\xff" * 147_456).b, 65_536, fragments: [16_384] * 9) }
      .to compression_error("HPACK integer too long")
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 0.1

    # A literal name whose length, 128, takes nine continuation bytes.
    literal = ->(continuations) { [0x00, 0x7f, 0x81, *[0x80] * (continuations - 2), 0x00].pack("C*") + ("n" * 128) }
    expect(decode(literal.call(9) + "\x01v".b, 4_096)).to eq([["n" * 128, "v"]])
    expect { decode(literal.call(10) + "\x01v".b, 4_096) }.to compression_error("HPACK integer too long")
  end

  it "fails a string literal longer than the limit before reading it" do
    expect(decode(fresh([["a", "v" * 100]]), 100)).to be_exceeded
    expect { decode(fresh([["a", "v" * 101]]), 100) }.to compression_error("HPACK string exceeds the header list limit")
    expect { decode(fresh([["n" * 101, "v"]]), 100) }.to compression_error("HPACK string exceeds the header list limit")
  end

  it "accepts up to two table size updates at the start of a block only" do
    get = "\x82".b # :method GET
    expect(decode("\x20\x3f\xe1\x1f".b + get, 100)).to eq([%w[:method GET]])
    expect(decoder.table_size).to eq(4_096)

    expect { decode(("\x20" * 3).b + get, 100) }.to compression_error("Too many HPACK table size updates")
    expect { decode("#{get}\x20#{get}".b, 100) }.to compression_error("HPACK table size update after a field")
  end

  # Updates carry no field, so no fragment check would stop them past the
  # limit; the start-of-block rule does.
  it "fails table size updates after an exceeded list instead of decoding them" do
    block = encode([field("a", 40), field("b", 990)]) + ("\x20" * 1_000).b
    expect { decode(block, 1_000) }.to compression_error("HPACK table size update after a field")
  end

  it "takes the first fragment of a padded HEADERS frame with priority after both are stripped" do
    block = fresh([field("a", 40), ["b", "v" * 50], ["c", "w" * 50]])
    frame = Protocol::HTTP2::HeadersFrame.new(1, Protocol::HTTP2::PRIORITY)
    frame.pack("#{[0, 16].pack('NC')}#{block}".b, padding_size: 7, maximum_size: 40)
    expect(frame).to be_padded

    fragments = header_list.fragments(frame.unpack.bytesize, frame)
    expect(fragments).to eq([35, *[40] * ((block.bytesize - 35) / 40), (block.bytesize - 35) % 40].reject(&:zero?))
    expect(fragments.sum).to eq(block.bytesize)
    expect(frame.unpack).to eq(block)
  end
end

# frozen_string_literal: true

# Carried over from connectrpc-async's header_list_spec.rb (#369).
RSpec.describe ConnectRPC::HTTP2::HeaderList do
  let(:header_list) { described_class }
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

  # An HPACK integer with a 7-bit prefix.
  def integer(value)
    return [value].pack("C") if value < 127

    bytes = [127]
    value -= 127
    while value >= 128
      bytes << ((value & 0x7f) | 0x80)
      value >>= 7
    end
    [*bytes, value].pack("C*")
  end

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

  it "counts the size of every field, kept or dropped" do
    fields = [field("a", 40), field("b", 90), field("c", 33)]
    expect(decode(encode(fields), 200)).to have_attributes(list_size: 163, exceeded?: false)
    expect(decode(encode(fields), 100)).to have_attributes(list_size: 163, exceeded?: true)
    expect(decode(encode([]), 100).list_size).to eq(0)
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
  it "fails an HPACK integer with more than nine continuation bytes" do
    expect { decode(("\xff" * 147_456).b, 65_536, fragments: [16_384] * 9) }
      .to compression_error("HPACK integer too long")

    # A literal name whose length, 128, takes nine continuation bytes.
    literal = ->(continuations) { [0x00, 0x7f, 0x81, *[0x80] * (continuations - 2), 0x00].pack("C*") + ("n" * 128) }
    expect(decode(literal.call(9) + "\x01v".b, 4_096)).to eq([["n" * 128, "v"]])
    expect { decode(literal.call(10) + "\x01v".b, 4_096) }.to compression_error("HPACK integer too long")
  end

  # A terminating integer within nine continuation bytes can still exceed a
  # C long, which protocol-hpack's table lookup raises RangeError for.
  it "fails an HPACK integer above 32 bits" do
    expect { decode([0xff, *[0xff] * 8, 0x7f].pack("C*"), 4_096) }.to compression_error("HPACK integer too large")

    read = lambda do |value|
      context = Protocol::HPACK::Context.new
      header_list::Decompressor.new(integer(value), context, string_limit: 1, table_size_limit: 4_096).read_integer(7)
    end
    expect(read.call(0xffff_ffff)).to eq(0xffff_ffff)
    expect { read.call(0x1_0000_0000) }.to compression_error("HPACK integer too large")
  end

  # protocol-hpack returns the value read so far when the block ends inside
  # an integer. Index 127, read whole or truncated, names an existing
  # dynamic table entry here, so only the truncation can fail the block.
  it "fails a block that ends inside an HPACK integer or before a string literal" do
    decode(encode(Array.new(70) { |index| [format("f%02d", index), "v"] }), 4_096)
    expect(decode("\xff\x00".b, 4_096)).to eq([%w[f04 v]])

    expect { decode("\xff".b, 4_096) }.to compression_error("Truncated HPACK integer")
    expect { decode("\xff\x80".b, 4_096) }.to compression_error("Truncated HPACK integer")
    expect { decode("\x40".b, 4_096) }.to compression_error("Truncated HPACK string")
  end

  it "fails a string literal longer than the limit before reading it" do
    expect(decode(fresh([["a", "v" * 100]]), 100)).to be_exceeded
    expect { decode(fresh([["a", "v" * 101]]), 100) }.to compression_error("HPACK string exceeds the header list limit")
    expect { decode(fresh([["n" * 101, "v"]]), 100) }.to compression_error("HPACK string exceeds the header list limit")
  end

  # "a" has a 5-bit Huffman code and "!" a 10-bit one: x/net/http2 holds
  # both the encoded and the decoded length to the limit.
  it "fails a Huffman-coded string whose encoded or decoded length exceeds the limit" do
    huffman = ->(fields) { encode(fields, Protocol::HPACK::Context.new(huffman: :always)) }
    too_long = compression_error("HPACK string exceeds the header list limit")

    expect(decode(huffman.call([["a", "a" * 100]]), 100)).to be_exceeded
    expect { decode(huffman.call([["a", "a" * 101]]), 100) }.to too_long
    expect { decode(huffman.call([["a" * 101, "v"]]), 100) }.to too_long

    expect(Protocol::HPACK::Huffman.encode("!" * 80).bytesize).to eq(100)
    expect(decode(huffman.call([["a", "!" * 80]]), 100)).to be_exceeded
    expect { decode(huffman.call([["a", "!" * 81]]), 100) }.to too_long
  end

  describe "Huffman-coded strings" do
    huffman = Protocol::HPACK::Huffman

    # The value of a field with this Huffman code, or the error.
    def coded(code)
      length = integer(code.bytesize)
      length.setbyte(0, length.getbyte(0) | 0x80)
      decode("\x00\x01a".b + length + code, 1_000_000).first.last.b
    rescue Protocol::HPACK::CompressionError
      :error
    end

    it "are what protocol-hpack makes of them, valid or not" do
      seed = Integer(ENV.fetch("HEADER_LIST_SEED", Random.new_seed % 1_000_000))
      random = Random.new(seed)
      results = Array.new(5_000) do
        code = huffman.encode(random.bytes(random.rand(0..90)))
        case random.rand(4)
        when 0 then code = random.bytes(random.rand(0..90))
        when 1 then code += ["\x00", "\xff", "\xff\xff\xff\xff"].sample(random: random).b
        when 2 then code.setbyte(-1, random.rand(256)) unless code.empty?
        end
        expected = begin
          huffman.decode(code)
        rescue Protocol::HPACK::CompressionError
          :error
        end
        expect(coded(code)).to eq(expected), "HEADER_LIST_SEED=#{seed}: #{code.unpack1('H*')}"
        expected == :error
      end
      expect(results.tally.values).to all(be > 500)
    end

    # RFC 7541 section 5.2, at the end of the first piece and in the next one.
    it "fail for EOS, for padding over seven bits and for padding with a zero" do
      [0, 63, 64].each do |before|
        start = huffman.encode("&" * before) # Eight bits each.
        expect(coded("#{start}\x1f".b)).to eq("#{'&' * before}a")
        ["\x1f\xff", "\xff", "\x1e", "\x18", "\xff\xff\xff\xff", "\xff\xff\xff\xfc"].each do |ending|
          expect(coded(start + ending.b)).to eq(:error), "#{before} bytes and #{ending.dump}"
        end
      end
    end

    it "fail when the block ends within one" do
      expect { decode("\x00\x01a\x82\x1f".b, 100) }.to compression_error("Truncated HPACK string")
    end
  end

  describe "progress" do
    # What the block saw: how many fields were decoded by each call.
    def progress(block)
      seen = []
      context = decoder
      whole = decode(block, 65_536, context: Protocol::HPACK::Context.new)
      kept = header_list.decode(block, context, limit: 65_536, table_size_limit: 4_096) { seen << context.table.size }
      expect([kept, kept.list_size]).to eq([whole, whole.list_size])
      seen
    end

    it "is reported after every 64 bytes of short fields" do
      block = encode(Array.new(40) { |index| [format("f%02d", index), "v"] })
      expect(block.bytesize).to eq(40 * 7)
      expect(progress(block)).to eq([10, 20, 30, 40])
    end

    it "is reported after every 64 bytes within a Huffman-coded string" do
      block = encode([["a", "&" * 6_400], %w[b c]], Protocol::HPACK::Context.new(huffman: :always))
      expect(progress(block)).to eq([0] * 100)
    end

    it "is not reported for a block of 64 bytes, nor needed" do
      expect(progress(fresh([["a", "v" * 60]]))).to eq([])
      expect(progress(fresh([["a", "v" * 61]]))).to eq([2])
      expect(decode(fresh([["a", "v" * 5_000]]), 65_536).size).to eq(1)
    end
  end

  it "accepts up to two table size updates at the start of a block only" do
    get = "\x82".b # :method GET
    expect(decode("\x20\x3f\xe1\x1f".b + get, 100)).to eq([%w[:method GET]])
    expect(decoder.table_size).to eq(4_096)

    expect { decode(("\x20" * 3).b + get, 100) }.to compression_error("Too many HPACK table size updates")
    expect { decode("#{get}\x20#{get}".b, 100) }.to compression_error("HPACK table size update after a field")
  end

  # RFC 7541 section 4.2 asks for an update at the start of the next block,
  # whatever else is in it.
  it "accepts a block with only table size updates, within the same limits" do
    decode(encode([%w[x-a b]]), 100)
    expect([decode("\x3f\x45".b, 100), decoder.table_size, decoder.table]).to eq([[], 100, [%w[x-a b]]])
    expect([decode("\x20\x3f\xe1\x1f".b, 100), decoder.table_size, decoder.table]).to eq([[], 4_096, []])
    expect { decode("\x20".b * 3, 100) }.to compression_error("Too many HPACK table size updates")
    expect { decode("\x3f\xe2\x1f".b, 100) }.to compression_error(/exceeds limit/)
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

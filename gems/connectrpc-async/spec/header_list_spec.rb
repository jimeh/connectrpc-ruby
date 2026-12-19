# frozen_string_literal: true

RSpec.describe "HTTP/2 header list decoding" do
  let(:header_list) { AsyncHelpers::INTERNAL::HeaderList }
  let(:encoder) { Protocol::HPACK::Context.new(huffman: :never) }
  let(:decoder) { Protocol::HPACK::Context.new }

  def encode(fields) = Protocol::HPACK::Compressor.new(String.new.b, encoder).encode(fields)

  def decode(block, limit, fragments: [block.bytesize], context: decoder)
    header_list.decode(block, context, limit: limit, table_size_limit: 4_096, fragments: fragments)
  end

  # Each field counts name + value + 32 bytes: ["a", 7 bytes] is 40.
  def field(name, size) = [name, "v" * (size - name.bytesize - 32)]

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
    expect(decode(encode([big, field("a", 40)]), 2_000)).to eq([])
    expect(decoder.table).to include(big)

    # The encoder now refers to the big field by its dynamic table index.
    block = encode([big, field("b", 50)])
    expect(block.bytesize).to be < 60
    expect(decode(block, 4_096)).to eq([big, field("b", 50)])
  end

  it "fails before decoding a first fragment over twice the limit" do
    block = encode([field("a", 40)] * 3)
    half = (block.bytesize + 1) / 2
    expect { decode(block, half - 1) }.to raise_error(Protocol::HTTP2::ProtocolError) do |error|
      expect(error.code).to eq(Protocol::HTTP2::PROTOCOL_ERROR)
    end
    expect(decoder.table).to be_empty
    expect(decode(block, half)).to be_exceeded
  end

  it "fails on a later fragment once the list is exceeded" do
    first = encode([field("a", 40), field("b", 100)])
    block = first + encode([field("c", 33)])

    expect { decode(block, 100, fragments: [first.bytesize, block.bytesize - first.bytesize]) }
      .to raise_error(Protocol::HTTP2::ProtocolError)
    expect(decode(first, 100)).to be_exceeded
  end

  # A field that crosses into a fragment is checked against the budget left
  # before that field: here 60 bytes, though the field leaves none.
  it "checks a fragment that a field spans against the budget before that field" do
    fields = [field("a", 40), field("b", 60)]
    block = encode(fields)
    split = block.bytesize - 10

    expect(decode(block, 100, fragments: [split, 10])).to eq(fields)

    # The spanning field takes the list over: a 121-byte tail exceeds twice
    # the 60 bytes left before it, and a 120-byte tail does not.
    over = encode([field("a", 40), ["b", "v" * 200]])
    expect { decode(over, 100, fragments: [over.bytesize - 121, 121], context: decoder.dup) }
      .to raise_error(Protocol::HTTP2::ProtocolError)
    expect(decode(over, 100, fragments: [over.bytesize - 120, 120])).to be_exceeded
  end
end

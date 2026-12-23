# frozen_string_literal: true

require "stringio"

# What the model relies on in protocol-http2 and protocol-hpack beyond their
# documented interface. A failure here means that a release behind the patch
# pins in connectrpc-http2.gemspec changed it: read the model again before
# changing a pin.
RSpec.describe "connectrpc-http2 upstream contract" do
  h2 = Protocol::HTTP2
  hpack = Protocol::HPACK

  def header(length, type, flags, id) = [length >> 16, length & 0xffff, type, flags, id].pack("CnCCN")
  def wire(type, flags, id, payload = "") = header(payload.bytesize, type, flags, id) + payload.b

  def read(*frames, limit: 16_384)
    Protocol::HTTP2::Framer.new(StringIO.new(frames.join)).read_frame(limit)
  end

  describe "Framer#read_frame" do
    it "reads each type as its class, and PRIORITY and unknown types as Frame" do
      { 0x0 => h2::DataFrame, 0x1 => h2::HeadersFrame, 0x2 => h2::Frame, 0x3 => h2::ResetStreamFrame,
        0x4 => h2::SettingsFrame, 0x5 => h2::PushPromiseFrame, 0x6 => h2::PingFrame, 0x7 => h2::GoawayFrame,
        0x8 => h2::WindowUpdateFrame, 0x9 => h2::ContinuationFrame, 0x10 => h2::PriorityUpdateFrame,
        0xfa => h2::Frame }.each do |type, frame_class|
        size = { 0x3 => 4, 0x6 => 8, 0x8 => 4 }.fetch(type, 0)
        id = [0x4, 0x6].include?(type) ? 0 : 1
        frame = read(wire(type, 0x4, id, "\0" * size))
        expect([frame.class, frame.type, frame.length, frame.stream_id]).to eq([frame_class, type, size, id])
      end
    end

    it "masks the reserved bit of the stream id" do
      expect(read(wire(0x0, 0, 0x8000_0001, "x")).stream_id).to eq(1)
    end

    it "checks SETTINGS, PING, RST_STREAM and WINDOW_UPDATE itself" do
      {
        wire(0x4, 0, 1) => h2::PROTOCOL_ERROR, wire(0x4, 0, 0, "12345") => h2::FRAME_SIZE_ERROR,
        wire(0x4, 1, 0, "123456") => h2::FRAME_SIZE_ERROR, wire(0x6, 0, 1, "12345678") => h2::PROTOCOL_ERROR,
        wire(0x6, 0, 0, "1234567") => h2::FRAME_SIZE_ERROR, wire(0x3, 0, 1, "123") => h2::FRAME_SIZE_ERROR,
        wire(0x8, 0, 1, "12345") => h2::FRAME_SIZE_ERROR
      }.each do |bytes, code|
        expect { read(bytes) }.to raise_error(h2::ProtocolError) { |error| expect(error.code).to eq(code) }
      end
    end

    # FrameRules makes these checks instead.
    it "leaves stream 0, mandatory fields and padding to its caller" do
      [wire(0x0, 0, 0, "x"), wire(0x1, 0x4, 0), wire(0x3, 0, 0, "1234"), wire(0x2, 0, 1, "1234"),
       wire(0x7, 0, 1, "1234"), wire(0x0, 0x8, 1), wire(0x1, 0x2c, 1, "\x09"), wire(0x9, 0x4, 1),
       wire(0x8, 0, 1, "\0" * 4)].each { |bytes| expect { read(bytes) }.not_to raise_error }
    end

    it "fails a payload over the limit before it reads it, and EOF inside a frame" do
      expect { read(header(16_385, 0x0, 0, 1)) }.to raise_error(h2::FrameSizeError)
      [header(5, 0x0, 0, 1), "\0\0", ""].each { |bytes| expect { read(bytes) }.to raise_error(EOFError) }
    end

    # A reader learns from read_header which frame read_frame failed on.
    it "calls read_header once, for the first frame header only" do
      framer = Class.new(h2::Framer) do
        def headers = @headers ||= []
        def read_header = super.tap { |header| headers << header }
      end
      [[0x9, 1], [0x9, 3], [0x0, 1]].each do |type, id|
        reader = framer.new(StringIO.new(wire(0x1, 0, 1, "a") + wire(type, 0x4, id, "b")))
        begin
          reader.read_frame(16_384)
        rescue h2::ProtocolError
          nil
        end
        expect(reader.headers).to eq([[1, 0x1, 0, 1]])
      end
    end

    it "consumes up to 8 CONTINUATIONs into the HEADERS frame, and fails any other frame between them" do
      blocks = ->(count) { [wire(0x1, 0, 1, "a"), *[wire(0x9, 0, 1, "b")] * (count - 1), wire(0x9, 0x4, 1, "c")] }
      frame = read(*blocks[8])
      expect([frame.unpack, frame.length, frame.end_headers?]).to eq(["a#{'b' * 7}c", 1, false])
      expect(frame.continuation.length).to eq(1)
      [blocks[9], [wire(0x1, 0, 1), wire(0x0, 0, 1)], [wire(0x1, 0, 1), wire(0x9, 0x4, 3)]].each do |frames|
        expect { read(*frames) }.to raise_error(h2::ProtocolError) { |error|
          expect(error.code).to eq(h2::PROTOCOL_ERROR)
        }
      end
    end
  end

  it "raises a HandshakeError, which has no code, for a bad preface" do
    expect { h2::Framer.new(StringIO.new("x" * 24)).read_connection_preface }
      .to raise_error(h2::HandshakeError) { |error| expect(error).not_to respond_to(:code) }
    expect(h2::HandshakeError.ancestors).to include(h2::Error)
    expect(h2::HandshakeError.ancestors).not_to include(h2::ProtocolError)
  end

  describe "frame classes" do
    it "strip padding and priority in unpack, across CONTINUATIONs" do
      expect(read(wire(0x0, 0x8, 1, "\2ab\0\0")).unpack).to eq("ab")
      frame = read(wire(0x1, 0x28, 1, "\1\0\0\0\0\0ab\0"), wire(0x9, 0x4, 1, "cd"))
      expect([frame.unpack, frame.priority?, frame.padded?]).to eq(["abcd", true, true])
    end

    it "keep all 32 bits of a WINDOW_UPDATE, but mask a GOAWAY's last id" do
      expect(read(wire(0x8, 0, 1, [0x8000_0001].pack("N"))).unpack).to eq(0x8000_0001)
      expect(read(wire(0x7, 0, 0, "#{[0x8000_0001, 2].pack('NN')}debug")).unpack).to eq([1, 2, "debug"])
    end

    it "unpack SETTINGS in order, repeated ones too" do
      expect(read(wire(0x4, 0, 0, [3, 1, 3, 2].pack("nNnN"))).unpack).to eq([[3, 1], [3, 2]])
      expect(h2::SettingsFrame.new.tap { |frame| frame.pack([]) }.length).to eq(0)
    end

    it "build the ACK of SETTINGS and PING" do
      ping = h2::PingFrame.new.tap { |frame| frame.pack("12345678") }.acknowledge
      settings = h2::SettingsFrame.new.acknowledge
      written = [ping, settings].map { |frame| StringIO.new.tap { |io| frame.write(io) }.string }
      expect(written).to eq([wire(0x6, 1, 0, "12345678"), wire(0x4, 1, 0)])
    end

    # commit_data builds its frames this way, without `pack`.
    it "write DATA from the constructor's length and payload, also in UTF-8 and empty" do
      ["é", ""].each do |bytes|
        frame = h2::DataFrame.new(1, h2::END_STREAM, h2::DataFrame::TYPE, bytes.bytesize, bytes)
        expect(frame).to be_end_stream
        output = StringIO.new(String.new(encoding: Encoding::BINARY))
        frame.write(output)
        expect(output.string).to eq(wire(0x0, 0x1, 1, bytes))
      end
    end

    it "split a packed field block over the maximum size, and write all of it" do
      frame = h2::HeadersFrame.new(1, h2::END_STREAM)
      frame.pack("abcde", maximum_size: 2)
      output = StringIO.new(String.new(encoding: Encoding::BINARY))
      frame.write(output)
      expect(output.string).to eq(wire(0x1, 0x1, 1, "ab") + wire(0x9, 0, 1, "cd") + wire(0x9, 0x4, 1, "e"))
    end
  end

  describe "protocol-hpack" do
    it "appends each decoded field with << and needs no more of its list" do
      list = Class.new(BasicObject) do
        def initialize = @fields = []
        def <<(field) = @fields << field
        def to_a = @fields
      end.new
      hpack::Decompressor.new("\x82\x87".b).decode(list)
      expect(list.to_a).to eq([%w[:method GET], %w[:scheme https]])
    end

    it "reads a field through read_integer, read_string and read_bytes, which HeaderList overrides" do
      calls = []
      decompressor = Class.new(hpack::Decompressor) do
        %i[read_header read_integer read_string read_bytes].each do |name|
          define_method(name) do |*arguments|
            calls << name
            super(*arguments)
          end
        end
      end
      decompressor.new("\x00\x01a\x01b".b).decode
      expect(calls).to eq(%i[read_header read_integer read_string read_integer read_bytes
                             read_string read_integer read_bytes])
    end

    it "applies a table size update to the context, up to the limit" do
      context = hpack::Context.new
      hpack::Decompressor.new("\x20\x82".b, context, table_size_limit: 100).decode
      expect(context.table_size).to eq(0)
      expect { hpack::Decompressor.new("\x3f\x46\x82".b, context, table_size_limit: 100).decode }
        .to raise_error(hpack::CompressionError)
    end

    # HeaderList::Decompressor#decode replaces the superclass's for this.
    it "rejects a block with only a table size update, and decodes one command at a time" do
      context = hpack::Context.new
      decompressor = hpack::Decompressor.new("\x20\x82".b, context)
      expect(Array.new(2) { context.decode(decompressor.read_header) }).to eq([nil, %w[:method GET]])
      expect(decompressor).to be_end
      expect { hpack::Decompressor.new("\x20".b, context).decode }.to raise_error(hpack::CompressionError, /Trailing/)
    end

    # Our Huffman module walks this table, and HeaderList::Decompressor leaves
    # literals without a Huffman code, and so their encoding, to protocol-hpack.
    it "has a Huffman table by state and four bits, and one encoding for every literal" do
      huffman = hpack::Huffman
      expect([huffman::MACHINE.size, huffman::MACHINE.map(&:size).uniq]).to eq([256, [16]])
      expect([huffman::MACHINE[0][0b0001], huffman::MACHINE[huffman::MACHINE[0][0b0001].last][0b1000]])
        .to match([[nil, Integer], [97, Integer]])
      expect([huffman::EOS, huffman::MAX_FINAL_STATE]).to eq([256, 7])

      plain, coded = ["\x01a", "\x81\x1f"].map do |literal|
        ConnectRPC::HTTP2::HeaderList::Decompressor.new(literal.b, hpack::Context.new, string_limit: 9,
                                                                                       table_size_limit: 0).read_string
      end
      expect([coded, coded.encoding]).to eq([plain, plain.encoding])
    end

    # FieldEncoder writes "smallest, then final" itself.
    it "writes a table size update with write_header, and at most one from encode" do
      context = hpack::Context.new
      compressor = hpack::Compressor.new(String.new.b, context)
      [0, 100].each { |size| compressor.write_header(context.change_table_size(size)) }
      expect([compressor.encode([]), context.table_size]).to eq(["\x20\x3f\x45".b, 100])

      context = hpack::Context.new
      expect(hpack::Compressor.new(String.new.b, context).encode([], 0)).to eq("\x20".b)
      expect(hpack::Compressor.new(String.new.b, context).encode([])).to eq("")
    end

    it "starts with a table of 4,096 bytes" do
      expect(hpack::Context.new.table_size).to eq(4_096)
    end

    it "raises only its own errors for random blocks, through HeaderList" do
      random = Random.new(7)
      errors = Array.new(2_000) do
        ConnectRPC::HTTP2::HeaderList.decode(random.bytes(random.rand(1..40)), hpack::Context.new,
                                             limit: 1_000, table_size_limit: 4_096)
        nil
      rescue hpack::Error, h2::ProtocolError => e
        e.class
      end
      expect(errors.compact.uniq).to eq([hpack::CompressionError])
    end
  end
end

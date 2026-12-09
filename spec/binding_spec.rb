# frozen_string_literal: true

require "stringio"
require_relative "../examples/echo_schema"

RSpec.describe ConnectRPC::Bindings::GoogleProtobuf do
  let(:binding) { described_class.new }
  let(:type) { EchoExample::Message }

  it "round trips optional presence, enum, int64, bytes and WKT in both codecs" do
    message = type.new(name: "", count: 9_007_199_254_740_993, mood: :HAPPY,
                       at: Google::Protobuf::Timestamp.new(seconds: 1_704_067_200), data: "\x00\xff".b)
    %i[proto json].each do |codec|
      decoded = binding.decode(binding.encode(message, type: type, codec: codec), type: type, codec: codec)
      expect(decoded).to eq(message)
      expect(decoded.has_name?).to be_truthy
      expect(binding.decode(binding.encode(type.new, type: type, codec: codec), type: type,
                                                                                codec: codec).has_name?).to be_falsey
    end
    json = JSON.parse(binding.encode(message, type: type, codec: :json))
    expect(json).to include("name" => "", "count" => "9007199254740993", "mood" => "HAPPY",
                            "at" => "2024-01-01T00:00:00Z", "data" => "AP8=")
  end

  it "ignores unknown ProtoJSON fields and preserves null-as-unset" do
    decoded = binding.decode('{"name":null,"futureField":true}', type: type, codec: :json)
    expect(decoded.has_name?).to be_falsey
  end

  it "rejects malformed binary/JSON and incorrect message types through the binding error seam" do
    [[:proto, "\xff".b], [:json, "{"], [:json, '{"count":"not an integer"}']].each do |codec, bytes|
      expect { binding.decode(bytes, type: type, codec: codec) }.to raise_error(ConnectRPC::CodecError)
    end
    expect { binding.encode("wrong", type: type, codec: :proto) }.to raise_error(ConnectRPC::CodecError)
  end

  describe "protobuf and JSON failures" do
    before do
      require "google/protobuf/struct_pb"
      require "google/protobuf/wrappers_pb"
    end

    def nested_value(depth)
      depth.times.reduce(Google::Protobuf::Value.new(string_value: "leaf")) do |inner, _|
        Google::Protobuf::Value.new(list_value: Google::Protobuf::ListValue.new(values: [inner]))
      end
    end

    def expect_codec_error(cause, &)
      expect(&).to raise_error(ConnectRPC::CodecError) { |error| expect(error.cause).to be_a(cause) }
    end

    it "maps every malformed decode input to CodecError and keeps the original as its cause" do
      deep = Google::Protobuf::Value.encode(nested_value(60), recursion_limit: 300)
      cases = [[type, :proto, "\xff".b, Google::Protobuf::ParseError],
               [Google::Protobuf::Value, :proto, deep, Google::Protobuf::ParseError],
               [type, :json, "{", Google::Protobuf::ParseError],
               [type, :json, '{"count":"not an integer"}', Google::Protobuf::ParseError],
               [Google::Protobuf::Int32Value, :json, "{", JSON::ParserError],
               [Google::Protobuf::Int32Value, :json, ("[" * 101) + ("]" * 101), JSON::NestingError],
               [Google::Protobuf::Int32Value, :json, '"abc"', Google::Protobuf::ParseError],
               [Google::Protobuf::StringValue, :json, "\"\xc3\x28\"".b, JSON::GeneratorError]]
      cases.each do |klass, codec, input, cause|
        expect_codec_error(cause) { binding.decode(input, type: klass, codec: codec) }
      end
    end

    it "maps every unencodable message to CodecError and keeps the original as its cause" do
      expect_codec_error(RuntimeError) do
        binding.encode(nested_value(60), type: Google::Protobuf::Value, codec: :proto)
      end
      if Google::Protobuf::IMPLEMENTATION == :NATIVE
        # Only the native encoder compares exact classes; FFI encodes this message.
        singleton = type.new.tap(&:singleton_class)
        expect_codec_error(ArgumentError) { binding.encode(singleton, type: type, codec: :proto) }
      end
      [Google::Protobuf::Any.new(type_url: "type.googleapis.com/missing.Type"), Google::Protobuf::Value.new,
       Google::Protobuf::Timestamp.new(seconds: 2**62)].each do |message|
        expect_codec_error(Google::Protobuf::ParseError) { binding.encode(message, type: message.class, codec: :json) }
      end
      # The FFI backend reports a failed binary encode with its own message: a
      # depth failure as MissingRequired and the 2 GiB size limit as 11.
      %w[MissingRequired 11].each do |status|
        allow(type).to receive(:encode).and_raise(RuntimeError, "Encoding failed due to #{status}")
        expect_codec_error(RuntimeError) { binding.encode(type.new, type: type, codec: :proto) }
      end
    end

    it "maps protobuf's binary encode failures to CodecError for a gRPC status too" do
      status = described_class.send(:status_types).first
      error = ConnectRPC::Error.new(:internal, "boom")
      ["Exceeded maximum depth (possibly cycle)", "Encoding failed due to OutOfMemory",
       "Encoding failed due to 11"].each do |message|
        allow(status).to receive(:encode).and_raise(RuntimeError, message)
        expect_codec_error(RuntimeError) { binding.encode_status(error) }
      end
    end

    it "lets a RuntimeError raised inside protobuf, such as Thread#raise, propagate unchanged" do
      interrupt = RuntimeError.new("interrupt")
      status = described_class.send(:status_types).first
      [type, Google::Protobuf::Any, status].each do |klass|
        %i[encode decode encode_json decode_json].each { |name| allow(klass).to receive(name).and_raise(interrupt) }
      end
      calls = [-> { binding.decode("\x0a\x01x".b, type: type, codec: :proto) },
               -> { binding.decode("{}", type: type, codec: :json) },
               -> { binding.decode("1", type: Google::Protobuf::Int32Value, codec: :json) },
               -> { binding.encode(type.new, type: type, codec: :proto) },
               -> { binding.encode(type.new, type: type, codec: :json) },
               -> { binding.encode_status(ConnectRPC::Error.new(:internal, "boom")) },
               -> { binding.decode_status("".b, code: 13) }]
      calls.each { |call| expect(&call).to raise_error(be(interrupt)) }
    end

    it "converts only protobuf's own binary encode RuntimeError" do
      depth = "Exceeded maximum depth (possibly cycle)"
      invalid_utf8 = (+"\xff interrupt").force_encoding(Encoding::UTF_8)
      cases = [[:proto, Class.new(RuntimeError).new(depth)], [:json, RuntimeError.new(depth)],
               [:proto, RuntimeError.new(invalid_utf8)], [:proto, RuntimeError.new("interrupt".encode("UTF-16LE"))],
               [:proto, RuntimeError.new("Encoding failed due to 10")]]
      cases.each do |codec, interrupt|
        allow(type).to receive(:encode).and_raise(interrupt)
        allow(type).to receive(:encode_json).and_raise(interrupt)
        expect { binding.encode(type.new, type: type, codec: codec) }.to raise_error(be(interrupt))
      end
    end
  end

  it "rejects a zero-length JSON payload like connect-go while binary stays an empty message" do
    expect { binding.decode("", type: type, codec: :json) }.to raise_error(ConnectRPC::CodecError)
    expect(binding.decode("", type: type, codec: :proto)).to eq(type.new)
  end

  it "maps a zero-length JSON request to invalid_argument and response to internal" do
    server = ConnectRPC::Server.new(services: [EchoExample::SERVICE], binding: binding,
                                    handlers: { EchoExample::ECHO.path => ->(message, _) { message } })
    response = server.call(path: EchoExample::ECHO.path, http_method: "POST",
                           headers: { "content-type" => ["application/json"] }, input: StringIO.new(""))
    expect([response.status, JSON.parse(response.body)["code"]]).to eq([400, "invalid_argument"])
    empty = ConnectRPC::TransportResponse.new(status: 200, headers: { "content-type" => ["application/json"] },
                                              body: "")
    client = ConnectRPC::Client.new(base_url: "https://example.invalid", binding: binding, codec: :json,
                                    transport: ->(_) { empty })
    expect { client.call(EchoExample::ECHO, type.new) }.to raise_error(ConnectRPC::Error) { |error|
      expect(error.code).to eq("internal")
    }
  end

  it "decodes typed binary details rather than treating them as JSON Any" do
    message = type.new(name: "detail")
    detail = ConnectRPC::ErrorDetail.new(type: "example.v1.EchoMessage",
                                         value: binding.encode(message,
                                                               type: type, codec: :proto))
    error = ConnectRPC::Error.new(:invalid_argument, "safe", details: [detail])
    parsed = ConnectRPC::Protocol.parse_error(400, { "content-type" => ["application/json"] },
                                              JSON.generate(error.to_h))
    expect(parsed.details.first.type).to eq("example.v1.EchoMessage")
    expect(parsed.details.first.decode(binding: binding, type: type)).to eq(message)
    expect(parsed.details.first.to_h).not_to have_key("debug")
  end
end

RSpec.describe "top-level protobuf wrappers" do
  it "uses native ProtoJSON mapping for scalar wrapper roots" do
    require "google/protobuf/wrappers_pb"
    binding = ConnectRPC::Bindings::GoogleProtobuf.new
    [Google::Protobuf::StringValue.new(value: "typed"),
     Google::Protobuf::Int64Value.new(value: 9_007_199_254_740_993),
     Google::Protobuf::BytesValue.new(value: "\x00\xff".b)].each do |message|
      bytes = binding.encode(message, type: message.class, codec: :json)
      expect(binding.decode(bytes, type: message.class, codec: :json)).to eq(message)
    end
  end
end

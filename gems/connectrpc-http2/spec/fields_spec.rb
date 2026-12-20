# frozen_string_literal: true

# The request cases are carried over from connectrpc-async's
# server_request_fields_spec.rb (#366).
RSpec.describe ConnectRPC::HTTP2::Fields do
  method = %w[:method POST]
  scheme = %w[:scheme http]
  target = %w[:path /good]
  authority = %w[:authority localhost]
  normal = [method, scheme, target, authority]
  connect = [%w[:method CONNECT], authority]
  protocol = %w[:protocol websocket]
  ok = [%w[:status 200]]

  invalid_fields = {
    "an uppercase name" => %w[X-Test a], "a space in a name" => ["x y", "a"], "a colon in a name" => %w[x:y a],
    "an empty name" => ["", "a"], "a separator in a name" => %w[x/y a], "a non-ASCII name" => ["x-\xff".b, "a"],
    "a UTF-8 name" => %w[é a], "a trailing newline in a name" => %W[x\n a],
    "CR in a value" => ["x", "a\rb"], "LF in a value" => ["x", "a\n b"], "a trailing LF" => %W[x a\n],
    "NUL in a value" => ["x", "a\0b"], "a control character" => ["x", "\x1f"], "DEL in a value" => ["x", "\x7f"],
    "a control character in opaque bytes" => ["x", "\xff\x01".b],
    "an invalid TE" => %w[te gzip], "an empty TE" => ["te", ""], "a TE list" => ["te", "trailers, trailers"],
    "a non-ASCII TE" => ["te", "trailer\xff".b],
    "an invalid length" => %w[content-length garbage], "a negative length" => %w[content-length -1],
    "a signed length" => %w[content-length +1], "a length with underscores" => %w[content-length 1_0],
    "a hexadecimal length" => %w[content-length 0x1], "an empty length" => ["content-length", ""],
    "a length with spaces" => ["content-length", " 1"], "a length list" => ["content-length", "1, 1"]
  }
  %w[connection transfer-encoding keep-alive proxy-connection upgrade].each do |name|
    invalid_fields["the connection-specific field #{name}"] = [name, "close"]
  end

  describe ".request" do
    malformed = {
      "no method" => [scheme, target],
      "no scheme" => [method, target],
      "no path" => [method, scheme],
      "an empty method" => [[":method", ""], scheme, target],
      "an invalid method" => [[":method", "P OST"], scheme, target],
      "an empty scheme" => [method, [":scheme", ""], target],
      "an invalid scheme" => [method, %w[:scheme 1http], target],
      "an empty path" => [method, scheme, [":path", ""]],
      "a relative path" => [method, scheme, %w[:path good]],
      "a * path without OPTIONS" => [method, scheme, %w[:path *]],
      "a control character in a pseudo-header" => [method, scheme, [":path", "/good\r"]],
      "a response pseudo-header" => [*normal, %w[:status 200]],
      "an unknown pseudo-header" => [*normal, %w[:other no]],
      "a repeated pseudo-header" => [*normal, authority],
      "a pseudo-header after a field" => [method, scheme, %w[x-a b], target],
      "a protocol without CONNECT" => [*normal, protocol],
      "CONNECT with a scheme" => [*connect, scheme],
      "CONNECT with a path" => [*connect, target],
      "CONNECT without an authority" => [connect.first],
      "CONNECT with an empty authority" => [connect.first, [":authority", ""]],
      "extended CONNECT with an empty authority" => [connect.first, [":authority", ""], scheme, target, protocol],
      "extended CONNECT without an authority" => [connect.first, scheme, target, protocol],
      "extended CONNECT without a path" => [*connect, scheme, protocol],
      "extended CONNECT without a scheme" => [*connect, target, protocol],
      "extended CONNECT with an empty protocol" => [*connect, scheme, target, [":protocol", ""]],
      "extended CONNECT with an invalid protocol" => [*connect, scheme, target, %w[:protocol bad/name]],
      "a repeated TE" => [*normal, %w[te trailers], %w[te trailers]],
      "a repeated length" => [*normal, %w[content-length 0], %w[content-length 0]],
      "a tab in the path" => [method, scheme, [":path", "/a\tb"]],
      "a tab at the end of the path" => [method, scheme, [":path", "/a\t"]],
      "a tab in the authority" => [method, scheme, target, [":authority", "a\tb"]],
      "a tab in the authority of CONNECT" => [connect.first, [":authority", "a\tb"]]
    }
    invalid_fields.each { |name, field| malformed[name] = [*normal, field] }
    malformed.each do |name, fields|
      it "rejects #{name}" do
        expect([described_class.request(fields), described_class.request(fields, strict: true)]).to eq([nil, nil])
      end
    end

    it "returns the method and length of a valid request" do
      head = described_class.request([*normal, %w[content-length 0012]])
      expect(head).to have_attributes(request_method: "POST", content_length: 12, protocol: nil, status: nil,
                                      connect?: false)
      expect(described_class.request(normal).content_length).to be_nil
    end

    it "accepts token punctuation, mixed case TE, edge whitespace and opaque bytes" do
      fields = [%w[:method M-SEARCH], %w[:scheme x+1.-], %w[:path anything], %w[te TrAiLeRs],
                ["x!#$%&'*+-.^_`|~", " \ta\tb\t "], ["x-opaque", "\xff".b], ["content-type", "text/\xff"]]
      expect(described_class.request(fields)).to have_attributes(request_method: "M-SEARCH")
    end

    # As Go does.
    it "accepts a space in the path and authority on receipt, and refuses to send it" do
      [[method, scheme, [":path", "/a b"]], [method, scheme, target, [":authority", "a b"]],
       [connect.first, [":authority", "a b"]]].each do |fields|
        expect(described_class.request(fields)).not_to be_nil
        expect(described_class.request(fields, strict: true)).to be_nil
      end
    end

    it "accepts OPTIONS *, and CONNECT, plain and extended" do
      expect(described_class.request([%w[:method OPTIONS], scheme, %w[:path *]])).not_to be_nil
      expect(described_class.request(connect)).to have_attributes(connect?: true, protocol: nil)
      expect(described_class.request([*connect, scheme, target, protocol]))
        .to have_attributes(connect?: true, protocol: "websocket")
    end
  end

  describe ".response" do
    malformed = {
      "no status" => [%w[x-a b]], "a request pseudo-header" => [*ok, target], "a repeated status" => [*ok, *ok],
      "a late status" => [%w[x-a b], *ok], "an empty status" => [[":status", ""]], "a short status" => [%w[:status 20]],
      "a long status" => [%w[:status 2000]], "a status under 100" => [%w[:status 099]], "101" => [%w[:status 101]],
      "a status with text" => [[":status", "200 OK"]],
      "TE" => [*ok, %w[te trailers]], "TE in an interim response" => [%w[:status 103], %w[te trailers]],
      "two different lengths" => [*ok, %w[content-length 3], %w[content-length 4]],
      "two spellings of a length" => [*ok, %w[content-length 3], %w[content-length 03]]
    }
    invalid_fields.each { |name, field| malformed[name] = [*ok, field] }
    malformed.each do |name, fields|
      it "rejects #{name}" do
        expect([described_class.response(fields), described_class.response(fields, strict: true)]).to eq([nil, nil])
      end
    end

    # RFC 9110 section 8.6 allows either. Go's client does the same, and a
    # request with such a repeat stays malformed.
    it "accepts an identical repeated length on receipt and refuses to send it" do
      fields = [*ok, *[%w[content-length 3]] * 3]
      expect(described_class.response(fields)).to have_attributes(content_length: 3)
      expect(described_class.response(fields, strict: true)).to be_nil
    end

    it "classifies the status" do
      expected = { 100 => %i[interim?], 199 => %i[interim?], 200 => %i[successful?], 204 => %i[successful? bodiless?],
                   299 => %i[successful?], 304 => %i[bodiless?], 404 => [], 999 => [] }
      expected.each do |status, traits|
        head = described_class.response([[":status", status.to_s], %w[content-length 3]])
        expect([head.status, head.content_length]).to eq([status, 3])
        expect(%i[interim? successful? bodiless?].select { |trait| head.public_send(trait) }).to eq(traits)
      end
    end
  end

  describe ".trailers?" do
    trailers = invalid_fields.merge("a pseudo-header" => target, "a status" => ok.first,
                                    "TE" => %w[te trailers], "a length" => %w[content-length 1])
    trailers.each do |name, field|
      it "rejects #{name}" do
        expect(described_class.trailers?([%w[x-a b], field])).to be(false)
      end
    end

    it "accepts ordinary fields and none" do
      expect([[], [%w[x-a b], ["x-b", " c"]]].map { |fields| described_class.trailers?(fields) }).to eq([true, true])
    end
  end

  # RFC 9113 section 8.2.1 calls these malformed. Go's httpguts accepts them
  # on receipt, and so does this.
  describe "SP and HTAB at the edge of a value" do
    [" a", "a ", "\ta", "a\t", " ", "\xff ".b].each do |value|
      it "accepts #{value.inspect} on receipt and refuses to send it" do
        field = ["x-a", value]
        checks = [[:request, normal], [:response, ok], [:trailers?, []]].map do |name, fields|
          [false, true].map do |strict|
            described_class.public_send(name, [*fields, field], strict: strict) ? true : false
          end
        end
        expect(checks).to eq([[true, false]] * 3)
      end
    end

    it "sends inner whitespace and empty values" do
      expect(described_class.trailers?([["x-a", "a \tb"], ["x-b", ""]], strict: true)).to be(true)
    end
  end

  it "refuses to send what is not a String" do
    [[:name, "v"], ["name", 1], ["name", nil], [nil, "v"]].each do |field|
      expect(described_class.trailers?([field], strict: true)).to be(false)
    end
  end
end

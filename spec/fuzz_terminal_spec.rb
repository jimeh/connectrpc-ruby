# frozen_string_literal: true

require_relative "support/fuzz"

# D3 item 2: terminals and end of input. Generated response streams run
# through the public client calls over scripted exchanges, and request bodies
# through the server entry points, against spec/support/fuzz/terminal_model.rb.
RSpec.describe "Terminal and end-of-input properties", :fuzz do
  extend Fuzz::DSL

  gen = Fuzz::Gen
  codes = Fuzz::TerminalModel::CODES

  data_payload = lambda do |rng, cfg|
    bound = [cfg["response_limit"], cfg["response_wire_limit"]].min
    bytes = gen.bytes(rng, gen.length(rng, bound, max: [bound + 8, 2048].min))
    return [0, bytes] unless cfg["encoding"] == "gzip" && gen.chance?(rng, 0.4)

    member = gen.gzip(bytes)
    [1, gen.chance?(rng, 0.15) ? gen.corrupt_gzip(rng, member) : member]
  end

  connect_terminal = lambda do |rng|
    case gen.weighted(rng, { ok: 4, error: 4, malformed: 2 })
    when :ok then gen.pick(rng, ["{}", '{"error":null}', '{"metadata":{"x-tail":["b"],"x-bad":[4]}}'])
    when :error
      error = { "code" => gen.pick(rng, [*codes, "future", "ok", nil]),
                "message" => gen.pick(rng, ["missing", "", nil, "café % 50", "x" * rng.rand(0..64)]) }
      error.delete("message") if gen.chance?(rng, 0.2)
      JSON.generate({ "error" => error, "metadata" => { "x-tail" => ["b"] } })
    else
      valid = '{"error":{"code":"not_found","message":"missing"}}'
      gen.pick(rng, ["[]", "null", '{"error":3}', '{"error":{"code":5}}', '{"metadata":[]}', '{"metadata":null}',
                     '{"error":{"details":{}}}', "#{'[' * 70}#{']' * 70}", rng.bytes(rng.rand(1..16)),
                     valid.byteslice(0, rng.rand(valid.bytesize))])
    end
  end

  # Data envelopes, usually a terminal, then sometimes surplus, damage or a
  # premature end of input.
  connect_client = lambda do |rng|
    cfg = { "protocol" => "connect", "kind" => gen.pick(rng, %w[server_stream client_stream bidi]),
            "encoding" => gen.pick(rng, %w[identity gzip]), "eof" => gen.pick(rng, %w[nil empty]),
            "response_wire_limit" => gen.weighted(rng, { 70_000 => 4, 1024 => 2, 16 => 1 }),
            "response_limit" => gen.weighted(rng, { 70_000 => 4, 1024 => 2, 16 => 1 }),
            "terminal_wire_limit" => gen.weighted(rng, { 65_536 => 4, 1024 => 1, 16 => 1 }),
            "terminal_limit" => gen.weighted(rng, { 65_536 => 4, 1024 => 1, 16 => 1 }),
            "finish" => gen.weighted(rng, { "ok" => 9, "fail" => 1 }) }
    count = cfg["kind"] == "client_stream" ? gen.weighted(rng, { 0 => 1, 1 => 6, 2 => 2 }) : rng.rand(0..3)
    body = Array.new(count) { gen.envelope(*data_payload.call(rng, cfg)) }.join
    if gen.chance?(rng, 0.85)
      json = connect_terminal.call(rng)
      compressed = cfg["encoding"] == "gzip" && gen.chance?(rng, 0.2)
      body += compressed ? gen.envelope(3, gen.gzip(json)) : gen.envelope(2, json)
      body += gen.pick(rng, ["x", gen.envelope(2, "{}"), gen.envelope(0, "late")]) if gen.chance?(rng, 0.1)
    end
    body = gen.mutate(rng, body) if gen.chance?(rng, 0.1)
    body = body.byteslice(0, rng.rand(body.bytesize + 1)) if gen.chance?(rng, 0.08)
    Fuzz::Case.new(config: cfg, input: body, chunks: gen.chunks(rng, body.bytesize))
  end

  varint = lambda do |value|
    bytes = []
    loop do
      byte = value & 0x7f
      value >>= 7
      bytes << (value.zero? ? byte : byte | 0x80)
      break if value.zero?
    end
    bytes.pack("C*")
  end
  base64 = ->(bytes) { [bytes].pack("m0").sub(/=+\z/, "") }

  # google.rpc.Status details, hand-encoded: field 1 code, field 2 message.
  details = lambda do |rng, number|
    kind = gen.pick(rng, %w[rich rich mismatch garbage bad_proto])
    return [{ "kind" => "garbage", "size" => 0 }, "!!!!"] if kind == "garbage"

    raw = if kind == "bad_proto"
            "malformed protobuf".b
          else
            code = kind == "rich" ? number.to_i : number.to_i + 1
            message = gen.pick(rng, ["rich", "rich detail #{rng.rand(100)}", ""])
            "\x08".b + varint.call(code) + "\x12".b + varint.call(message.bytesize) + message.b
          end
    annotation = { "kind" => kind == "bad_proto" ? "bad_proto" : "rich", "size" => raw.bytesize }
    annotation.merge!("code" => code, "message" => message) unless kind == "bad_proto"
    [annotation, base64.call(raw)]
  end

  status_fields = lambda do |rng, cfg|
    status = gen.weighted(rng, { "0" => 4, "00" => 1, "0000" => 1, "5" => 2, "01" => 1, "13" => 1,
                                 rng.rand(0..20).to_s => 1, "abc" => 1, "" => 0.5, "4294967296" => 0.3 })
    fields = { "grpc-status" => gen.chance?(rng, 0.05) ? [status, status] : [status] }
    message = gen.pick(rng, ["missing", "café %", "bad%zz%2%FF", "x" * rng.rand(0..40)])
    encoded = message.b.each_byte.map { |b| b.between?(32, 126) && b != 37 ? b.chr : format("%%%02X", b) }.join
    encoded = message if message.start_with?("bad")
    fields["grpc-message"] = gen.chance?(rng, 0.05) ? [encoded, encoded] : [encoded] if gen.chance?(rng, 0.6)
    if gen.chance?(rng, 0.12)
      cfg["details"], value = details.call(rng, Fuzz::TerminalModel.status_number(status))
      fields["grpc-status-details-bin"] = [value]
    end
    fields["x-tail"] = ["v"] if gen.chance?(rng, 0.3)
    fields.delete("grpc-status") if gen.chance?(rng, 0.05)
    fields
  end

  # A head (normal, with an initial grpc-status, or trailers-only), a body
  # of data envelopes and final trailers, absent final HEADERS or a failing
  # finish.
  grpc_client = lambda do |rng|
    cfg = { "protocol" => "grpc", "kind" => gen.pick(rng, %w[unary server_stream client_stream bidi]),
            "encoding" => gen.pick(rng, %w[identity gzip]), "eof" => gen.pick(rng, %w[nil empty]),
            "response_wire_limit" => gen.weighted(rng, { 70_000 => 4, 1024 => 2, 8 => 1 }),
            "response_limit" => gen.weighted(rng, { 70_000 => 4, 1024 => 2, 16 => 1 }),
            "grpc_status_wire_limit" => gen.weighted(rng, { 65_536 => 6, 120 => 1 }),
            "grpc_status_limit" => gen.weighted(rng, { 65_536 => 6, 8 => 1 }),
            "http_status" => gen.pick(rng, [200, 200, 200, 503, 404, 500]),
            "finish" => gen.weighted(rng, { "ok" => 9, "fail" => 1 }) }
    head = { "content-type" => ["application/grpc"] }
    fields = status_fields.call(rng, cfg)
    if gen.chance?(rng, 0.2)
      cfg["head"] = { "end_stream" => true, "fields" => head.merge(fields) }
      cfg["trailers"] = nil
      body = "".b
    else
      head["grpc-encoding"] = ["gzip"] if cfg["encoding"] == "gzip"
      head["grpc-status"] = [gen.pick(rng, %w[0 5 abc])] if gen.chance?(rng, 0.08)
      cfg["head"] = { "end_stream" => false, "fields" => head }
      cfg["trailers"] = gen.chance?(rng, 0.92) ? fields : nil
      count = gen.weighted(rng, { 0 => 1, 1 => 5, 2 => 2, 3 => 1 })
      body = Array.new(count) { gen.envelope(*data_payload.call(rng, cfg)) }.join
      body += gen.envelope(gen.pick(rng, [2, 128]), "x") if gen.chance?(rng, 0.05)
      body = body.byteslice(0, rng.rand(body.bytesize + 1)) if gen.chance?(rng, 0.08)
    end
    Fuzz::Case.new(config: cfg, input: body, chunks: gen.chunks(rng, body.bytesize))
  end

  # Request bodies for single-request server methods: none, one or two
  # envelopes, damaged prefixes and trailing bytes.
  server_request = lambda do |rng|
    cfg = { "protocol" => gen.pick(rng, %w[connect grpc web]), "eof" => gen.pick(rng, %w[nil empty]),
            "request_wire_limit" => gen.pick(rng, [1, 8, 64, 1024]), "request_limit" => gen.pick(rng, [8, 64, 1024]) }
    count = gen.weighted(rng, { 0 => 1, 1 => 6, 2 => 2 })
    body = Array.new(count) do
      flags = gen.weighted(rng, { 0 => 12, 1 => 1, 2 => 1, rng.rand(3..255) => 1 })
      gen.envelope(flags, rng.bytes(gen.length(rng, cfg["request_wire_limit"], max: cfg["request_wire_limit"] + 8)))
    end.join
    body += rng.bytes(rng.rand(1..6)) if gen.chance?(rng, 0.15)
    body = body.byteslice(0, rng.rand(body.bytesize + 1)) if gen.chance?(rng, 0.1)
    Fuzz::Case.new(config: cfg, input: body, chunks: gen.chunks(rng, body.bytesize))
  end

  succeeded = ->(expected) { expected.is_a?(Hash) && expected["result"] == "ok" }
  # A valid remote failure: the peer's status, not a locally generated error.
  remote = lambda do |expected|
    expected.is_a?(Hash) && expected["first_failure"] == "public" && expected["result"] != "ok" &&
      !Fuzz::LOCAL_MESSAGES.include?(expected["result"].last)
  end

  property "terminal.connect_client", target: "terminal", cases: 500, generate: connect_client,
                                      model: ->(kase) { Fuzz::TerminalModel.connect_client(kase) },
                                      run: ->(kase) { Fuzz::Exchanges.client(kase) }, coverage: [0.12, succeeded]
  property "terminal.grpc_client", target: "terminal", cases: 600, generate: grpc_client,
                                   model: ->(kase) { Fuzz::TerminalModel.grpc_client(kase) },
                                   run: ->(kase) { Fuzz::Exchanges.client(kase) }, coverage: [0.2, remote]
  property "terminal.server_request", target: "terminal", cases: 600, generate: server_request,
                                      model: ->(kase) { Fuzz::TerminalModel.server(kase) },
                                      run: ->(kase) { Fuzz::Exchanges.server(kase) }, coverage: [0.2, succeeded]
end

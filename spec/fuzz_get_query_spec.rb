# frozen_string_literal: true

require "stringio"
require_relative "support/fuzz"

# D3 item 5: the Connect GET query parser, its payload decoding and the GET
# check order through Server#call, against spec/support/fuzz/get_query_model.rb.
RSpec.describe "GET query properties", :fuzz do
  extend Fuzz::DSL

  gen = Fuzz::Gen
  model = Fuzz::GetQueryModel
  get_query = ConnectRPC.const_get(:GetQuery)

  # Form-encodes bytes with random escaping: unreserved bytes stay raw or
  # become escapes in either hex case, a space becomes "+" or "%20", and the
  # bytes the grammar reserves are always escaped.
  form = lambda do |rng, bytes, name: false|
    bytes.b.each_byte.map do |byte|
      next gen.pick(rng, ["+", "%20"]) if byte == 0x20

      reserved = [0x25, 0x26, 0x2b].include?(byte) || (name && byte == 0x3d)
      next byte.chr if !reserved && gen.chance?(rng, 0.7)

      digits = format("%02X", byte)
      digits = digits.chars.map { |char| gen.chance?(rng, 0.5) ? char.downcase : char }.join
      "%#{digits}"
    end.join.b
  end

  # One malformed escape: a lone "%", a short one or one with a non-hex digit.
  damage = lambda do |rng, bytes|
    at = rng.rand(bytes.bytesize + 1)
    bytes.byteslice(0, at) + gen.pick(rng, ["%", "%G1", "%1", "%1G", "%%"]).b + bytes.byteslice(at..)
  end

  control_values = { "connect" => ["v1", "", "v2", "V1"], "base64" => ["1", "0", ""],
                     "compression" => ["gzip", "identity", "", "br"], "encoding" => %w[proto json PROTO] }

  # Fields of controls (with values near the 16-byte cap and the message cap),
  # unknown names near the 12-byte cap, repeats, empty fields, fields with no
  # "=" and malformed escapes.
  parse_case = lambda do |rng|
    cfg = { "wire_limit" => gen.pick(rng, [1, 2, 3, 8, 64, 1024]), "expire_after" => nil }
    cap = model.message_cap(cfg["wire_limit"])
    fields = Array.new(rng.rand(0..6)) do
      case gen.weighted(rng, { control: 4, message: 2, unknown: 3, empty: 1, bare: 1 })
      when :control
        key = gen.pick(rng, control_values.keys)
        value = gen.chance?(rng, 0.7) ? gen.pick(rng, control_values[key]) : rng.bytes(gen.length(rng, 16, max: 24))
        [form.call(rng, key, name: true), form.call(rng, value)]
      when :message then ["message", form.call(rng, gen.bytes(rng, gen.length(rng, cap, max: cap + 3)))]
      when :unknown
        name = gen.pick(rng, ["x", "messageXXXXXX", "encodingABCD", "message\0", rng.bytes(rng.rand(0..16))])
        [form.call(rng, name, name: true), form.call(rng, rng.bytes(rng.rand(0..20)))]
      when :empty then ["", nil]
      else [form.call(rng, gen.pick(rng, ["message", "encoding", rng.bytes(rng.rand(1..6))]), name: true), nil]
      end
    end
    fields << fields.sample(random: rng) if fields.any? && gen.chance?(rng, 0.15)
    fields.shuffle!(random: rng)
    pieces = fields.map { |name, value| value.nil? ? name.b : "#{name}=".b + value }
    if pieces.any? && gen.chance?(rng, 0.15)
      index = rng.rand(pieces.size)
      pieces[index] = damage.call(rng, pieces[index])
    end
    query = pieces.join("&")
    query << "&" if gen.chance?(rng, 0.1)
    cfg["expire_after"] = rng.rand(0..12) if gen.chance?(rng, 0.25)
    Fuzz::Case.new(config: cfg, input: query, chunks: [])
  end

  # A long name or value whose escapes straddle the 1,024-byte check
  # offsets, in fields with and without "=" and with sizes around the
  # cadence, with an expiry point drawn below the model's check count.
  component = lambda do |rng, size|
    bytes = +"".b
    while bytes.bytesize < size
      position = bytes.bytesize % 1024
      straddle = [1021, 1022, 1023].include?(position) && gen.chance?(rng, 0.8)
      bytes << if straddle || gen.chance?(rng, 0.15)
                 format("%%%02X", rng.rand(256))
               else
                 gen.pick(rng, ["a", "+", "b"])
               end
    end
    bytes
  end
  cadence_case = lambda do |rng|
    cfg = { "wire_limit" => 8192, "expire_after" => nil }
    fields = Array.new(rng.rand(1..3)) do
      sizes = [rng.rand(1021..1025), rng.rand(2045..2049)]
      name_size = gen.pick(rng, [0, 3, 1100, rng.rand(1..3000)] + sizes)
      name = gen.chance?(rng, 0.3) ? "message" : component.call(rng, name_size)
      next name if gen.chance?(rng, 0.3) && name != "message"

      "#{name}=".b + component.call(rng, gen.pick(rng, [5, 1030, 2050, rng.rand(1..5000)] + sizes))
    end
    query = fields.join("&")
    total = model.parse(query, wire_limit: cfg["wire_limit"])["checks"]
    cfg["expire_after"] = rng.rand(0...total) if gen.chance?(rng, 0.8)
    Fuzz::Case.new(config: cfg, input: query, chunks: [])
  end

  # Parses through a recording query, so the cadence invariant sees which
  # bytes were read between deadline checks.
  parse_run = lambda do |kase|
    cfg = kase.config
    recorder = Fuzz::QueryRecorder.new(kase.input)
    deadline = Fuzz::CountingDeadline.new(cfg["expire_after"]) { recorder.checked! }
    result = begin
      get_query.new(cfg["wire_limit"], deadline).parse(recorder).transform_values { |value| value.unpack1("H*") }
    rescue ConnectRPC::Error => e
      model.check_message!(e.message)
      [e.code, e.message]
    ensure
      recorder.close
    end
    if recorder.max_gap > model::CADENCE
      raise Fuzz::Failure.new("cadence", "#{recorder.max_gap} bytes scanned between deadline checks")
    end

    { "result" => result, "checks" => deadline.checks }
  rescue Fuzz::Failure
    raise
  rescue StandardError => e
    Fuzz.crash(e)
  end

  # One base64 fault: a flipped final bit, a byte outside the alphabet,
  # surplus padding or an impossible length.
  corrupt = lambda do |rng, encoded|
    case gen.pick(rng, %i[bits alphabet padding short])
    when :bits
      encoded.delete("=").sub(/.\z/) { |last| model::ALPHABET[model::ALPHABET.index(last) ^ 1] }
    when :alphabet
      encoded.dup.insert(rng.rand(encoded.size + 1), gen.pick(rng, ["+", "/", "!", "\xFF".b, " "]))
    when :padding then encoded + gen.pick(rng, ["=", "==", "==="])
    else encoded.delete("=").then { |text| text.size % 4 == 1 ? text : text + gen.pick(rng, %w[A AAAAA]) }
    end
  end

  # Canonical URL-safe base64 from known bytes, padded or not, damaged, or a
  # plain message, under limits around the decoded size.
  payload_case = lambda do |rng|
    bytes = gen.bytes(rng, rng.rand(0..40))
    values = {}
    if gen.chance?(rng, 0.75)
      encoded = [bytes].pack("m0").tr("+/", "-_").b
      encoded = encoded.delete("=") if gen.chance?(rng, 0.5)
      encoded = corrupt.call(rng, encoded) if gen.chance?(rng, 0.4)
      values["base64"] = gen.weighted(rng, { "1" => 9, "0" => 1 })
      values["message"] = encoded.b
    else
      values["message"] = gen.chance?(rng, 0.7) ? "café 雪#{bytes.unpack1('H*')}".b : bytes
      values["base64"] = gen.pick(rng, ["", "true"]) if gen.chance?(rng, 0.3)
    end
    size = bytes.bytesize
    limit = [gen.pick(rng, [size - 1, size, size + 1, rng.rand(1..64), values["message"].bytesize]), 1].max
    Fuzz::Case.new(config: { "values" => values.transform_values { |value| value.unpack1("H*") }, "limit" => limit },
                   input: "".b, chunks: [])
  end

  payload_values = ->(cfg) { cfg["values"].transform_values { |value| [value].pack("H*") } }

  payload_run = lambda do |kase|
    reported = []
    result = begin
      bytes = get_query.payload(payload_values.call(kase.config), limit: kase.config["limit"],
                                                                  on_error: ->(error) { reported << error })
      bytes.b.unpack1("H*")
    rescue ConnectRPC::Error => e
      model.check_message!(e.message)
      [e.code, e.message]
    end
    unless reported.all?(ArgumentError) && (reported.empty? || result == ["invalid_argument", "Invalid GET base64"])
      raise Fuzz::Failure.new("cause", "on_error received #{reported.map(&:class)} for #{result.inspect}")
    end

    result
  rescue Fuzz::Failure
    raise
  rescue StandardError => e
    Fuzz.crash(e)
  end

  rpc = ConnectRPC::Method.new(service: "fuzz.Get", name: "Read", request_type: String, response_type: String,
                               idempotency: :no_side_effects)
  service = ConnectRPC::Service.new(name: rpc.service, rpcs: [rpc])
  cors = ConnectRPC::GRPCWebCORS.new(origins: [Fuzz::HeaderModel::ORIGIN])

  build_server = lambda do |cfg, reported, recorder|
    handler = ->(value, _) { value }
    options = { services: [service], binding: Fuzz::Exchanges::Binding, handlers: { rpc.path => handler },
                request_wire_limit: cfg["wire_limit"], request_limit: cfg["request_limit"],
                get_query_limit: cfg["query_limit"], encoding: cfg["encoding"].to_sym,
                on_error: ->(error, *) { reported << error } }
    case cfg["server"]
    when "instrumented" then options[:instrumentation] = ConnectRPC::Instrumentation.new(subscribers: [recorder])
    when "web"
      options.merge!(protocol: %i[connect grpc_web], status_codec: Fuzz::Exchanges.status_codec, cors: cors)
    end
    ConnectRPC::Server.new(**options)
  end

  # The public form of a unary Connect response; a gzip response body is
  # read with Zlib::GzipReader.
  response_outcome = lambda do |response|
    error = nil
    bytes = response.body.b
    bytes = Zlib::GzipReader.new(StringIO.new(bytes)).read.b if response.headers["content-encoding"] == ["gzip"]
    body = bytes.unpack1("H*")
    if response.status != 200 && !response.body.empty?
      wire = JSON.parse(response.body)
      error = [wire.fetch("code"), wire.fetch("message")]
      model.check_message!(error.last)
      body = nil
    end
    { "status" => response.status, "error" => error, "body" => body }
  end

  # Scripted request body input that keeps each read's requested length.
  body_input = Class.new(Fuzz::ScriptedInput) do
    def lengths = @lengths ||= []

    def read(length, **)
      lengths << length
      super
    end
  end

  # How the lifecycle's first recorded failure relates to the response (D4).
  first_failure = lambda do |recorded|
    case recorded
    when nil then nil
    when ConnectRPC::Error then "public"
    when ArgumentError then "cause:base64"
    when ConnectRPC::Compression::Malformed, Zlib::Error then "cause:gzip"
    else "other:#{recorded.class}"
    end
  end

  server_run = lambda do |kase|
    cfg = kase.config
    reported = []
    recorder = Fuzz::Exchanges::Recorder.new
    body = cfg["body"]&.then { |bytes| body_input.new(bytes, chunks: []) }
    path = cfg["path"] == "known" ? rpc.path : "/fuzz.Get/Missing"
    response = build_server.call(cfg, reported, recorder).call(path: path, http_method: "GET", query: kase.input.dup,
                                                               headers: Fuzz::HeaderModel.host(cfg["headers"]),
                                                               input: body)
    body&.verify!
    outcome = response_outcome.call(response).merge("reported" => reported.map { |error| error.class.name },
                                                    "reads" => body ? body.lengths : [])
    next outcome unless cfg["server"] == "instrumented"

    outcome.merge("first_failure" => first_failure.call(recorder.outcomes.last&.error))
  rescue Fuzz::Failure
    raise
  rescue StandardError => e
    Fuzz.crash(e)
  end

  timeouts = [nil, ["60000"], ["0"], ["abc"], [{ "hex" => "31ff", "tag" => "utf-8" }], %w[60000 60000]]
  lengths = [nil, ["0"], ["1"], ["x1"], [{ "hex" => "30ff", "tag" => "utf-8" }], %w[0 0]]

  # A query that passes every check before the payload, so the base64 and
  # gzip causes, and the lifecycle's record of them, are reached often.
  payload_stage_case = lambda do |rng|
    cfg = { "wire_limit" => 1024, "request_limit" => 1024, "query_limit" => nil,
            "encoding" => gen.pick(rng, %w[identity gzip]), "server" => gen.pick(rng, %w[plain instrumented web]),
            "path" => "known", "body" => gen.pick(rng, [nil, ""]), "headers" => [] }
    bytes = gen.bytes(rng, rng.rand(1..40))
    gzip = cfg["encoding"] == "gzip" && gen.chance?(rng, 0.5)
    if gzip
      member = gen.gzip(bytes)
      bytes = gen.chance?(rng, 0.5) ? gen.corrupt_gzip(rng, member) : member
    end
    message = [bytes].pack("m0").tr("+/", "-_").delete("=")
    message = corrupt.call(rng, message) if gen.chance?(rng, 0.6)
    fields = ["encoding=proto", "base64=1", "message=#{form.call(rng, message)}"]
    fields << "compression=gzip" if gzip
    Fuzz::Case.new(config: cfg, input: fields.shuffle(random: rng).join("&").b, chunks: [])
  end

  # Queries that combine faults from every stage of the GET order: an
  # oversized query, invalid timeouts, parse faults, codecs, body checks,
  # compression, the connect version, a missing message, an unknown method
  # and payload faults, with limits chosen so each bound can fire alone.
  server_case = lambda do |rng|
    next payload_stage_case.call(rng) if gen.chance?(rng, 0.2)

    wire_limit = gen.weighted(rng, { 1 => 1, 3 => 1, 16 => 1, 1024 => 3 })
    cfg = { "wire_limit" => wire_limit, "request_limit" => gen.weighted(rng, { 1 => 1, 16 => 1, 1024 => 4 }),
            "query_limit" => gen.chance?(rng, 0.2) ? rng.rand(8..200) : nil,
            "encoding" => gen.weighted(rng, { "identity" => 3, "gzip" => 1 }),
            "server" => gen.pick(rng, %w[plain instrumented web]),
            "path" => gen.weighted(rng, { "known" => 9, "unknown" => 1 }),
            "body" => gen.weighted(rng, { nil => 4, "" => 12, "x" => 2 }) }
    headers = []
    [["connect-timeout-ms", timeouts], ["content-length", lengths]].each do |name, choices|
      values = gen.weighted(rng, choices.to_h { |choice| [choice, choice.nil? ? 16 : 1] })
      headers << [name, values] if values
    end
    headers << [{ "hex" => "782dff", "tag" => "utf-8" }, ["v"]] if gen.chance?(rng, 0.2)
    cfg["headers"] = headers
    bytes = gen.bytes(rng, gen.length(rng, wire_limit, max: wire_limit + 4))
    base64 = gen.chance?(rng, 0.6)
    coding = gen.weighted(rng, { nil => 6, "" => 1, "identity" => 1, "gzip" => 2, "br" => 1 })
    if coding == "gzip" && base64
      member = gen.gzip(bytes)
      bytes = gen.chance?(rng, 0.15) ? gen.corrupt_gzip(rng, member) : member
    end
    message = base64 ? [bytes].pack("m0").tr("+/", "-_").delete("=") : bytes
    message = Fuzz::Gen.mutate(rng, message) if gen.chance?(rng, 0.1)
    fields = []
    unless gen.chance?(rng, 0.05)
      fields << "encoding=#{gen.weighted(rng, { 'proto' => 12, 'json' => 2, 'xml' => 1, 'PROTO' => 1 })}"
    end
    fields << "base64=1" if base64
    fields << "compression=#{coding}" if coding
    fields << "connect=#{gen.weighted(rng, { 'v1' => 8, '' => 1, 'v2' => 1 })}" if gen.chance?(rng, 0.5)
    fields << "message=#{form.call(rng, message)}" unless gen.chance?(rng, 0.05)
    fields << "x=#{form.call(rng, rng.bytes(rng.rand(0..12)))}" if gen.chance?(rng, 0.3)
    fields.shuffle!(random: rng)
    if fields.any? && gen.chance?(rng, 0.08)
      index = rng.rand(fields.size)
      fields[index] = damage.call(rng, fields[index])
    end
    query = fields.join("&").b
    limit = cfg["query_limit"] || ((3 * model.message_cap(wire_limit)) + 1024)
    if gen.chance?(rng, 0.1) && query.bytesize + 5 < limit
      query << "&pad=#{'a' * (limit - query.bytesize - 5 + rng.rand(0..2))}"
    end
    Fuzz::Case.new(config: cfg, input: query, chunks: [])
  end

  deadline_hit = ->(expected) { expected["result"] == ["deadline_exceeded", "Deadline exceeded"] }
  payload_model = ->(kase) { model.payload(payload_values.call(kase.config), limit: kase.config["limit"]) }
  succeeded = ->(expected) { expected.is_a?(Hash) && (expected["status"] == 200 || expected["result"].is_a?(Hash)) }

  property "get_query.parse", target: "get_query", cases: 500, generate: parse_case,
                              model: ->(kase) { model.parse(kase.input, **kase.config.transform_keys(&:to_sym)) },
                              run: parse_run, coverage: [0.3, succeeded]
  property "get_query.cadence", target: "get_query", cases: 60, generate: cadence_case,
                                model: ->(kase) { model.parse(kase.input, **kase.config.transform_keys(&:to_sym)) },
                                run: parse_run, coverage: [0.5, deadline_hit]
  property "get_query.payload", target: "get_query", cases: 400, generate: payload_case,
                                model: payload_model,
                                run: payload_run, coverage: [0.3, ->(expected) { expected.is_a?(String) }]
  property "get_query.server", target: "get_query", cases: 400, generate: server_case,
                               model: ->(kase) { model.server(kase) }, run: server_run, coverage: [0.1, succeeded]
end

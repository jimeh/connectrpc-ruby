# frozen_string_literal: true

require_relative "support/fuzz"
require_relative "support/fuzz/gzip_model"

# D3 item 4: Compression.decode and its three callers, checked against the
# bounded GzipReader reference in spec/support/fuzz/gzip_model.rb.
RSpec.describe "Gzip decode properties", :fuzz do
  extend Fuzz::DSL

  gen = Fuzz::Gen
  reference = Fuzz::GzipModel
  exhausted = ["resource_exhausted", "Message exceeds byte limit"].freeze

  # A member of known bytes whose header may carry an extra field, a name, a
  # comment and a header CRC (RFC 1952 section 2.3).
  member = lambda do |rng, payload|
    plain = gen.gzip(payload)
    return plain unless gen.chance?(rng, 0.35)

    flags = 0
    optional = +"".b
    if gen.chance?(rng, 0.3)
      flags |= 0x04
      extra = rng.bytes(rng.rand(0..12))
      optional << [extra.bytesize].pack("v") << extra
    end
    { 0x08 => "name", 0x10 => "comment" }.each do |flag, text|
      next unless gen.chance?(rng, 0.3)

      flags |= flag
      optional << "#{text}#{rng.rand(100)}\0"
    end
    flags |= 0x02 if gen.chance?(rng, 0.7)
    header = plain.byteslice(0, 3) + flags.chr + plain.byteslice(4, 6) + optional
    header += [Zlib.crc32(header) & 0xffff].pack("v") if flags.anybits?(0x02)
    header + plain.byteslice(10..)
  end

  payload = lambda do |rng|
    gen.bytes(rng, gen.weighted(rng, { rng.rand(0..64) => 6, gen.pick(rng, [0, 1, 16_383, 16_384, 16_385]) => 1,
                                       rng.rand(0..60_000) => 1 }))
  end

  limit = lambda do |rng, total|
    gen.pick(rng, [total, total, total + rng.rand(1..64), total - 1, total + 1, 0, 1, 16_383, 16_384, 16_385,
                   rng.rand(0..(total + 1)), 1 << 20].map { |value| [value, 0].max })
  end

  # Concatenated members of known bytes, each with a plain or extended header.
  members = lambda do |rng|
    payloads = Array.new(rng.rand(1..4)) { payload.call(rng) }
    body = payloads.map { |bytes| member.call(rng, bytes) }.join
    Fuzz::Case.new(config: { "limit" => limit.call(rng, payloads.sum(&:bytesize)) }, input: body, chunks: [])
  end

  # One damaged member among valid ones: corrupt trailers and headers, a
  # wrong header CRC, reserved flags, junk between or after members, or a
  # random mutation; sometimes arbitrary bytes.
  mutations = lambda do |rng|
    payloads = Array.new(rng.rand(1..3)) { payload.call(rng) }
    parts = payloads.map { |bytes| member.call(rng, bytes) }
    at = rng.rand(parts.size)
    parts[at] = case gen.pick(rng, %i[corrupt corrupt mutate header_crc reserved junk short_header])
                when :corrupt then gen.corrupt_gzip(rng, parts[at])
                when :mutate then gen.mutate(rng, parts[at])
                when :header_crc then gen.flip(member.call(rng, payloads[at]), rng.rand(4..10), 1 << rng.rand(8))
                when :reserved then gen.flip(parts[at], 3, gen.pick(rng, [0x20, 0x40, 0x80]))
                when :junk then parts[at] + gen.pick(rng, [rng.bytes(rng.rand(1..8)), "\x1f\x8b".b, "\x1f".b])
                else parts[at].byteslice(0, rng.rand(1..12))
                end
    body = gen.chance?(rng, 0.05) ? rng.bytes(rng.rand(1..64)) : parts.join
    Fuzz::Case.new(config: { "limit" => limit.call(rng, payloads.sum(&:bytesize)) }, input: body, chunks: [])
  end

  # Compressible members whose output crosses the limit, near the 16 KiB
  # native output chunk.
  bombs = lambda do |rng|
    sizes = Array.new(rng.rand(1..2)) { gen.pick(rng, [1, 100, 16_385, 20_000, 50_000, 200_000, 1 << 20]) }
    body = sizes.map { |size| gen.gzip(gen.pick(rng, ["a", "\0", "xyz0"]) * size) }.join
    body = gen.corrupt_gzip(rng, body) if gen.chance?(rng, 0.3)
    total = sizes.sum
    cfg = { "limit" => gen.pick(rng, [0, 1, 100, 16_383, 16_384, 16_385, 32_768, total - 1, total].map do |value|
      [value, 0].max
    end) }
    Fuzz::Case.new(config: cfg, input: body, chunks: [])
  end

  expectation = lambda do |verdict|
    case verdict.first
    when :ok then { "result" => "ok", "data" => verdict.last.unpack1("H*") }
    when :over_limit then { "result" => exhausted, "data" => nil }
    when :malformed then { "result" => "malformed", "data" => nil }
    else { "any" => [{ "result" => exhausted, "data" => nil }, { "result" => "malformed", "data" => nil }] }
    end
  end

  # Decodes with every native inflate output recorded (Fuzz::InflateTap).
  decode = lambda do |kase|
    log = Thread.current[:fuzz_inflate_log] = []
    result = begin
      { "result" => "ok", "data" => ConnectRPC::Compression.decode(kase.input, limit: kase.config["limit"]).unpack1("H*") }
    rescue ConnectRPC::Compression::Malformed
      { "result" => "malformed", "data" => nil }
    rescue ConnectRPC::Error => e
      { "result" => [e.code, e.message], "data" => nil }
    end
    [result, log]
  rescue StandardError => e
    [Fuzz.crash(e), log]
  ensure
    Thread.current[:fuzz_inflate_log] = nil
  end

  decoded = ->(kase) { expectation.call(reference.decode(kase.input, kase.config["limit"])) }

  # The design's retention bound (docs/design.md:201-207): every native
  # output is at most 16 KiB and inflation stops at the first output that
  # crosses the limit.
  retention = lambda do |kase|
    result, log = decode.call(kase)
    total = 0
    crossing = log.index { |size| (total += size) > kase.config["limit"] }
    result.merge("native" => { "oversized" => log.count { |size| size > Fuzz::MAX_READ },
                               "after_crossing" => crossing ? log.size - crossing - 1 : 0 })
  end
  retained = lambda do |kase|
    expected = decoded.call(kase)
    native = { "native" => { "oversized" => 0, "after_crossing" => 0 } }
    expected.key?("any") ? { "any" => expected["any"].map { |option| option.merge(native) } } : expected.merge(native)
  end

  # Callers: a Connect unary server request, a Connect unary client response
  # under several HTTP statuses, and an envelope in either direction.
  callers = lambda do |rng|
    kase = gen.chance?(rng, 0.5) ? mutations.call(rng) : members.call(rng)
    kase.input = "".b if gen.chance?(rng, 0.05)
    kase.config["caller"] = gen.pick(rng, %w[server client framing])
    kase.config["status"] = gen.pick(rng, [200, 200, 503, 404, 400, 500, 418]) if kase.config["caller"] == "client"
    kase.config["request"] = gen.chance?(rng, 0.5) if kase.config["caller"] == "framing"
    kase
  end

  # The documented mapping per caller (server.rb:355-365, client.rb:292-304,
  # framing.rb:113-119), with the HTTP fallback for a non-200 response
  # (https://connectrpc.com/docs/protocol/#http-to-error-code).
  # The recorded Malformed per failure origin: one zlib raised carries that
  # native error as its cause (D4: "Compression::Malformed with its native
  # cause"); one the decoder detects at the end of its input has none.
  malformed_causes = { native: ["malformed+zlib"], truncated: ["malformed"], unknown: ["malformed+zlib", "malformed"] }

  mapped = lambda do |kase|
    cfg = kase.config
    empty = kase.input.empty?
    if empty && cfg["caller"] == "framing"
      code = cfg["request"] ? "invalid_argument" : "internal"
      next { "result" => [code, "Empty compressed envelope"], "data" => nil, "cause" => "public" }
    end

    # Server and client limits must be positive, so the drivers raise 0 to 1.
    bound = cfg["caller"] == "framing" ? cfg["limit"] : [cfg["limit"], 1].max
    verdict = empty ? [:ok, "".b] : reference.decode(kase.input, bound)
    fallback = [Fuzz::TerminalModel::HTTP_CODES.fetch(cfg["status"], "unknown"), "HTTP #{cfg['status']}"]
    outcome = lambda do |kind, failure = nil|
      case [kind, cfg["caller"]]
      in [:ok, "client"] if cfg["status"] != 200 then { "result" => fallback, "data" => nil, "cause" => "public" }
      in [:ok, _] then { "result" => "ok", "data" => verdict.last.unpack1("H*"), "cause" => nil }
      in [:over_limit, _] then { "result" => exhausted, "data" => nil, "cause" => "public" }
      in [:malformed, "server"]
        { "result" => ["invalid_argument", "Cannot decompress request"], "data" => nil, "cause" => failure }
      in [:malformed, "client"]
        result = cfg["status"] == 200 ? ["internal", "Cannot decompress response"] : fallback
        { "result" => result, "data" => nil, "cause" => failure }
      in [:malformed, "framing"]
        code = cfg["request"] ? "invalid_argument" : "internal"
        { "result" => [code, "Malformed compressed envelope"], "data" => nil, "cause" => failure }
      end
    end
    failures = %i[malformed either].include?(verdict.first) ? malformed_causes.fetch(verdict.last) : []
    options = failures.map { |failure| outcome.call(:malformed, failure) }
    options << outcome.call(verdict.first) unless %i[malformed either].include?(verdict.first)
    options << outcome.call(:over_limit) if verdict.first == :either
    options.size == 1 ? options.first : { "any" => options }
  end

  rpc = ConnectRPC::Method.new(service: "fuzz.Gzip", name: "Echo", request_type: :request, response_type: :response)
  # The first failure a lifecycle or on_error recorded: the public error,
  # Compression::Malformed with or without the native error zlib raised as its
  # cause, or that native Zlib error itself. Native errors are the objects
  # Fuzz::InflateErrors saw inflate raise, compared by identity. Without a
  # deadline every native failure reaches the callers as Malformed
  # (compression.rb:41-47); the raw Zlib error is recorded only when a
  # deadline wins after it (gzip.deadline).
  cause = lambda do |error|
    native = ->(candidate) { Thread.current[:fuzz_inflate_errors].any? { |raised| raised.equal?(candidate) } }
    case error
    when nil then nil
    when ConnectRPC::Error then "public"
    when ConnectRPC::Compression::Malformed
      if error.cause.nil? then "malformed"
      elsif native.call(error.cause) then "malformed+zlib"
      else "malformed:other-cause"
      end
    when Zlib::Error then native.call(error) ? "zlib" : "zlib:not-raised-by-inflate"
    else "other:#{error.class}"
    end
  end

  # Runs a driver with native inflate errors recorded for cause.
  with_natives = lambda do |&body|
    Thread.current[:fuzz_inflate_errors] = []
    body.call
  ensure
    Thread.current[:fuzz_inflate_errors] = nil
  end

  call_server = lambda do |kase, recorder|
    server = ConnectRPC::Server.new(services: [ConnectRPC::Service.new(name: rpc.service, rpcs: [rpc])],
                                    binding: Fuzz::Exchanges::Binding, encoding: :gzip,
                                    handlers: { rpc.path => ->(message, _) { message } },
                                    request_limit: [kase.config["limit"], 1].max, request_wire_limit: 1 << 22,
                                    response_limit: 1 << 22, response_wire_limit: 1 << 22,
                                    instrumentation: ConnectRPC::Instrumentation.new(subscribers: [recorder]))
    headers = { "content-type" => ["application/proto"], "content-encoding" => ["gzip"],
                "accept-encoding" => ["identity"] }
    response = server.call(path: rpc.path, http_method: "POST", headers: headers, input: StringIO.new(kase.input))
    next ["ok", response.body] if response.status == 200

    body = JSON.parse(response.body)
    [[body.fetch("code"), body.fetch("message")], nil]
  end

  call_client = lambda do |kase, recorder|
    reply = ConnectRPC::TransportResponse.new(
      status: kase.config["status"], body: kase.input,
      headers: { "content-type" => ["application/proto"], "content-encoding" => ["gzip"] }
    )
    client = ConnectRPC::Client.new(base_url: "https://fuzz.invalid", binding: Fuzz::Exchanges::Binding,
                                    transport: ->(_) { reply }, accept_encoding: [:gzip],
                                    response_limit: [kase.config["limit"], 1].max, response_wire_limit: 1 << 22,
                                    instrumentation: ConnectRPC::Instrumentation.new(subscribers: [recorder]))
    ["ok", client.call(rpc, "q", timeout: nil).message]
  end

  call_framing = lambda do |kase, reported|
    input = Fuzz::ScriptedInput.new(gen.envelope(1, kase.input), chunks: [])
    framing = ConnectRPC.const_get(:Streaming)::Framing.new(
      input: input, request: kase.config["request"], wire_limit: 1 << 22, limit: kase.config["limit"],
      encoding: :gzip, terminal_wire_limit: 1 << 22, terminal_limit: 1 << 22, on_error: ->(error) { reported << error }
    )
    ["ok", framing.read_frame[1]]
  end

  caller_outcome = lambda do |kase|
    recorder = Fuzz::Exchanges::Recorder.new
    reported = []
    result, bytes = begin
      case kase.config["caller"]
      when "server" then call_server.call(kase, recorder)
      when "client" then call_client.call(kase, recorder)
      else call_framing.call(kase, reported)
      end
    rescue ConnectRPC::Error => e
      raised = e
      [[e.code, e.message], nil]
    end
    # Framing has no lifecycle: on_error carries its internal cause.
    first = kase.config["caller"] == "framing" ? reported.first || raised : recorder.outcomes.last&.error
    { "result" => result, "data" => bytes&.unpack1("H*"), "cause" => cause.call(first) }
  rescue StandardError => e
    Fuzz.crash(e)
  end

  # A deadline that expires once inflate has raised a native Zlib error and
  # stays expired, the race D4 names: compression.rb:98-104 then reports that
  # raw Zlib error, not Malformed, and the deadline error wins
  # (docs/plans/fuzzing.md, Verified facts, failure records).
  native_deadline = Class.new do
    def check!
      return if Thread.current[:fuzz_inflate_errors].empty?

      raise ConnectRPC::Error.new(:deadline_exceeded, "Deadline exceeded")
    end
  end

  # Under that deadline: a member zlib rejects ends at the deadline with the
  # raw error reported once; a truncated member is Malformed and reports
  # nothing; an over-limit member reports nothing.
  deadline_model = lambda do |kase|
    verdict = reference.decode(kase.input, kase.config["limit"])
    exceeded = { "result" => ["deadline_exceeded", "Deadline exceeded"], "data" => nil, "reported" => ["zlib"] }
    malformed = { "result" => "malformed", "data" => nil, "reported" => [] }
    failures = { native: [exceeded], truncated: [malformed], unknown: [exceeded, malformed] }
    case verdict.first
    when :ok then { "result" => "ok", "data" => verdict.last.unpack1("H*"), "reported" => [] }
    when :over_limit then { "result" => exhausted, "data" => nil, "reported" => [] }
    when :malformed
      options = failures.fetch(verdict.last)
      options.size == 1 ? options.first : { "any" => options }
    else { "any" => [{ "result" => exhausted, "data" => nil, "reported" => [] }, *failures.fetch(verdict.last)] }
    end
  end

  deadline_outcome = lambda do |kase|
    reported = []
    result = begin
      bytes = ConnectRPC::Compression.decode(kase.input, limit: kase.config["limit"], deadline: native_deadline.new,
                                                         on_error: ->(error) { reported << cause.call(error) })
      { "result" => "ok", "data" => bytes.unpack1("H*") }
    rescue ConnectRPC::Compression::Malformed
      { "result" => "malformed", "data" => nil }
    rescue ConnectRPC::Error => e
      { "result" => [e.code, e.message], "data" => nil }
    end
    result.merge("reported" => reported)
  rescue StandardError => e
    Fuzz.crash(e)
  end

  through_caller = ->(kase) { with_natives.call { caller_outcome.call(kase) } }
  under_deadline = ->(kase) { with_natives.call { deadline_outcome.call(kase) } }
  decode_only = ->(kase) { decode.call(kase).first }
  ok_result = ->(expected) { expected["result"] == "ok" }
  failed = ->(expected) { expected.key?("any") || expected["result"] != "ok" }

  property "gzip.members", target: "gzip", cases: 200, generate: members, model: decoded, run: decode_only,
                           coverage: [0.5, ok_result]
  property "gzip.mutations", target: "gzip", cases: 300, generate: mutations, model: decoded, run: decode_only,
                             coverage: [0.5, failed]
  property "gzip.retention", target: "gzip", cases: 100, generate: bombs, model: retained, run: retention,
                             coverage: [0.5, ->(expected) { expected["result"] == exhausted }]
  property "gzip.callers", target: "gzip", cases: 200, generate: callers, model: mapped, run: through_caller,
                           coverage: [0.3, failed]
  property "gzip.deadline", target: "gzip", cases: 150, generate: mutations, model: deadline_model,
                            run: under_deadline, coverage: [0.3, lambda { |expected|
                              Array(expected["any"] || [expected]).any? { |option| option["reported"] == ["zlib"] }
                            }]
end

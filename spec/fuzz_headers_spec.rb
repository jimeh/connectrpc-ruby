# frozen_string_literal: true

require "stringio"
require_relative "support/fuzz"

# D3 item 6: header normalization, the header field parsers, the timeout
# encoders, the gRPC-Web Accept caps and every server entry point that takes
# a header map, against spec/support/fuzz/header_model.rb.
RSpec.describe "Header field properties", :fuzz do
  extend Fuzz::DSL

  gen = Fuzz::Gen
  model = Fuzz::HeaderModel
  grpc = ConnectRPC.const_get(:GRPCProtocol)
  web = ConnectRPC.const_get(:GRPCWeb)

  # Parses the field under a monotonic clock stubbed at zero, so a parsed
  # deadline's remaining time is the parsed Float (D3 item 6). Only the
  # case's own thread sees the stub.
  zero_monotonic = Module.new do
    def clock_gettime(clock_id, *rest)
      return 0.0 if Thread.current[:fuzz_zero_clock] && clock_id == Process::CLOCK_MONOTONIC && rest.empty?

      super
    end
  end
  Process.singleton_class.prepend(zero_monotonic)
  zero_clock = lambda do |&block|
    Thread.current[:fuzz_zero_clock] = true
    block.call
  ensure
    Thread.current[:fuzz_zero_clock] = nil
  end

  deadline_result = lambda do |deadline|
    next "none" unless deadline
    next "expired" if deadline.expired?

    { "remaining" => deadline.remaining.to_s }
  end

  error_result = lambda do |error|
    model.check_message!(error.message)
    [error.code, error.message]
  end

  status_codec = Object.new.tap do |codec|
    codec.define_singleton_method(:decode_status) { |bytes, **| bytes.b.unpack1("H*") }
  end
  timeout_server = ConnectRPC::Server.new(services: [], binding: Fuzz::Exchanges::Binding)

  # Each parser as a server reads it: the host's entries, normalized first.
  parsers = {
    "connect-timeout-ms" => ->(headers, _cfg) { deadline_result.call(timeout_server.send(:request_deadline, headers)) },
    "grpc-timeout" => ->(headers, _cfg) { deadline_result.call(grpc.request_deadline(headers)) },
    "grpc-status" => ->(headers, _cfg) { grpc.status_value(headers) || "invalid" },
    "grpc-message" => ->(headers, _cfg) { headers["grpc-message"].map { |value| grpc.decode_message(value) } },
    "grpc-status-details-bin" => lambda { |headers, cfg|
      grpc.decode_status(headers["grpc-status-details-bin"], 5, status_codec, cfg["limit"],
                         ->(error) { Thread.current[:fuzz_reported] << error.class.name })
    },
    "content-length" => lambda { |headers, _cfg|
      ConnectRPC::Protocol.content_length!(headers["content-length"], invalid_code: :invalid_argument)
    },
    "accept-encoding" => ->(headers, _cfg) { ConnectRPC::Protocol.response_encoding(headers, :identity, :gzip).to_s },
    "grpc-encoding" => lambda { |headers, cfg|
      grpc.encoding(headers, request: true, enabled: cfg["enabled"].to_sym).to_s
    },
    "accept" => ->(headers, cfg) { web.representation(headers, cfg["request"].to_sym)&.to_s || "none" }
  }

  entries_of = lambda do |kase|
    tag = model::TAGS.fetch(kase.config["tag"])
    pieces = kase.config["split"] ? kase.input.split("\n", -1) : [kase.input]
    pieces.map { |piece| piece.dup.force_encoding(tag) }
  end

  parser_model = lambda do |kase|
    cfg = kase.config
    values = entries_of.call(kase).map(&:b)
    result = case cfg["parser"]
             when "connect-timeout-ms"
               exact = model.connect_timeout(values)
               case exact
               when :invalid then ["invalid_argument", "Invalid Connect timeout"]
               else { "any" => model.float_near(exact) }
               end
             when "grpc-timeout"
               exact = model.grpc_timeout(values)
               case exact
               when :invalid then ["internal", "Invalid grpc-timeout"]
               when :expired then "expired"
               else { "any" => model.float_near(exact) }
               end
             when "grpc-status"
               next { "result" => ["internal", "Duplicate grpc-status"], "reported" => [] } unless values.size == 1

               Fuzz::TerminalModel.status_number(values.first) || "invalid"
             when "grpc-message" then values.map { |value| Fuzz::TerminalModel.decode_message(value) }
             when "grpc-status-details-bin"
               bytes = values.size == 1 ? Fuzz::JSONModel.binary(values.first) : nil
               # A single malformed value reports its ArgumentError; a count
               # other than one fails before decoding.
               unless bytes
                 next { "result" => ["internal", "Invalid gRPC status details"],
                        "reported" => values.size == 1 ? ["ArgumentError"] : [] }
               end
               if bytes.bytesize > cfg["limit"]
                 next { "result" => ["resource_exhausted", "Message exceeds byte limit"], "reported" => [] }
               end

               bytes.unpack1("H*")
             when "content-length"
               model.content_length?(values) ? values.first.to_i : ["invalid_argument", "Invalid Content-Length"]
             when "accept-encoding" then model.accept_encoding(values)
             when "grpc-encoding" then model.grpc_encoding({ "grpc-encoding" => values }, cfg["enabled"])
             else model.representation(values, cfg["request"]) || "none"
             end
    { "result" => result, "reported" => [] }
  end

  parser_run = lambda do |kase|
    Thread.current[:fuzz_reported] = []
    headers = ConnectRPC::Protocol.headers({ kase.config["parser"] => entries_of.call(kase) })
    result = begin
      zero_clock.call { parsers.fetch(kase.config["parser"]).call(headers, kase.config) }
    rescue ConnectRPC::Error => e
      error_result.call(e)
    end
    { "result" => result, "reported" => Thread.current[:fuzz_reported] }
  rescue Fuzz::Failure
    raise
  rescue StandardError => e
    Fuzz.crash(e)
  end

  digits = ->(rng, count) { Array.new(count) { rng.rand(10) }.join }
  # Values per parser at its grammar's edges: digit counts at the limit and
  # past it, zeros, leading zeros, units, weights, tokens and media ranges.
  value_gens = {
    "connect-timeout-ms" => lambda { |rng|
      gen.pick(rng, [digits.call(rng, gen.pick(rng, [1, 9, 10, 11])), "0", "0" * 10, "0001", "-1", "1 ", "1.5",
                     "9999999999", "10000000000"])
    },
    "grpc-timeout" => lambda { |rng|
      amount = gen.pick(rng, [digits.call(rng, gen.pick(rng, [1, 7, 8, 9])), "0", "00000000", "1921", "99999999"])
      amount + gen.pick(rng, %w[H M S m u n s x] + [""])
    },
    "grpc-status" => lambda { |rng|
      gen.pick(rng, [digits.call(rng, rng.rand(1..12)), "0", "000", "4294967295", "4294967296", "0004294967295",
                     "-1", "+1", " 1", "1x", ""])
    },
    "grpc-message" => lambda { |rng|
      gen.pick(rng, ["caf%C3%A9", "bad%zz%2", "%FF%fe", "100%", "plain", "%25%"]) + rng.bytes(rng.rand(0..3))
    },
    "grpc-status-details-bin" => lambda { |rng|
      encoded = [gen.bytes(rng, rng.rand(0..12))].pack("m0")
      encoded = encoded.delete("=") if gen.chance?(rng, 0.5)
      gen.chance?(rng, 0.3) ? gen.mutate(rng, encoded) : encoded
    },
    "content-length" => lambda { |rng|
      gen.pick(rng, [digits.call(rng, gen.pick(rng, [1, 19, 20, 21])), "0", "-1", "1 ", "+1", "0x10", "1,1"])
    },
    "accept-encoding" => lambda { |rng|
      Array.new(rng.rand(1..3)) do
        gen.pick(rng, %w[gzip GZIP identity br * x-gzip]) +
          gen.pick(rng, ["", ";q=0", ";q=0.000", ";q=0.0001", ";Q=0", " ; q=0 ", ";q=1", ";level=1", ";q=0.5"])
      end.join(gen.pick(rng, [",", ", ", " ,"]))
    },
    "grpc-encoding" => ->(rng) { gen.pick(rng, ["identity", "gzip", "GZIP", "br", "gz ip", "", "deflate", "gzip,"]) },
    "accept" => lambda { |rng|
      Array.new(rng.rand(0..4)) do
        gen.pick(rng, ["application/grpc-web", "application/grpc-web-text+proto", "application/*", "*/*",
                       "text/html", "Application/GRPC-Web", "", " "]) +
          gen.pick(rng, ["", ";q=0", ";q=0.5", ";q=1.000", ";q=1.1", ";q=bogus", ";level=1", ";q=0;q=1"])
      end.join(",")
    }
  }

  parser_case = lambda do |rng|
    parser = gen.pick(rng, parsers.keys)
    cfg = { "parser" => parser, "tag" => gen.weighted(rng, { "utf-8" => 4, "binary" => 4, "utf-16le" => 1 }),
            "split" => gen.chance?(rng, 0.2) }
    cfg["limit"] = gen.pick(rng, [1, 4, 64]) if parser == "grpc-status-details-bin"
    cfg["enabled"] = gen.pick(rng, %w[gzip identity]) if parser == "grpc-encoding"
    cfg["request"] = gen.pick(rng, %w[binary text]) if parser == "accept"
    count = cfg["split"] ? rng.rand(0..3) : 1
    input = Array.new(count) { value_gens.fetch(parser).call(rng).b }.join("\n")
    input = gen.mutate(rng, input) if gen.chance?(rng, 0.15)
    if gen.chance?(rng, 0.2)
      at = rng.rand(input.bytesize + 1)
      stray = gen.pick(rng, ["\xFF", "\xC3", "\xE9", "\x00", "\xEF\xBF"]).b
      input = input.byteslice(0, at) + stray + input.byteslice(at..)
    end
    Fuzz::Case.new(config: cfg, input: input, chunks: [])
  end

  # Timeout encoders round trip under a clock frozen at zero: the value has
  # the wire format's digit count and unit (grpc-timeout: 1 to 8 digits and a
  # unit; connect-timeout-ms: 1 to 10 digits), the encoded duration is no
  # less than the budget minus 1 ns and within one unit above it, and budgets
  # past the format saturate.
  encoder_model = lambda do |kase|
    cfg = kase.config
    budget = Float(cfg["budget"]).to_r
    next ["deadline_exceeded", "Deadline exceeded"] unless budget.positive?

    if cfg["encoder"] == "connect"
      edge = 9_999_999_998r / 1000
      next :undecidable if (budget - edge).abs < 1/1_000_000r

      budget > edge ? "9999999999" : "bounded"
    else
      edge = 99_999_998r * 3600
      next :undecidable if (budget - edge).abs < 1

      budget > edge ? "99999999H" : "bounded"
    end
  end

  encoder_run = lambda do |kase|
    cfg = kase.config
    budget = Float(cfg["budget"])
    deadline = ConnectRPC::Deadline.new(budget, clock: -> { 0.0 })
    connect = cfg["encoder"] == "connect"
    encoded = connect ? deadline.timeout_ms : grpc.timeout(deadline)
    unless (connect ? /\A[0-9]{1,10}\z/ : /\A[0-9]{1,8}[HMSmun]\z/).match?(encoded)
      raise Fuzz::Failure.new("format", "#{cfg['encoder']} timeout #{encoded.inspect} is malformed")
    end

    unit = connect ? 1/1000r : model::UNITS.fetch(encoded[-1])
    exact = Integer(connect ? encoded : encoded[0...-1], 10) * unit
    next encoded if %w[9999999999 99999999H].include?(encoded)

    # The Float product and quotient may round down by an ulp before the
    # ceiling, so the lower bound allows 1 ns or a relative 2**-50.
    slack = [1/1_000_000_000r, budget.to_r / (2**50)].max
    next "bounded" if exact.between?(budget.to_r - slack, budget.to_r + unit)

    { "encoded" => encoded, "budget" => budget.to_s }
  rescue ConnectRPC::Error => e
    error_result.call(e)
  rescue Fuzz::Failure
    raise
  rescue StandardError => e
    Fuzz.crash(e)
  end

  encoder_case = lambda do |rng|
    budget = case gen.weighted(rng, { log: 6, edge: 3, zero: 1 })
             when :log then 10.0**rng.rand(-12.0..12.0)
             when :edge
               gen.pick(rng, [0.001, 1e-9, 1.5e-9, 0.099_999_999, 9_999_999.999, 9_999_999.9989, 9_999_999.9991,
                              (99_999_998 * 3600.0) + 2, 99_999_999 * 3600.0, 1e15, 1.0, 59.99, 3600.0001])
             else gen.pick(rng, [0.0, -1.0, -1e-9])
             end
    Fuzz::Case.new(config: { "encoder" => gen.pick(rng, %w[grpc connect]), "budget" => budget.to_s }, input: "".b,
                   chunks: [])
  end

  # Values whose split and per-entry parses are counted, so the 8 KiB and
  # 32-element caps are observed before the work they bound.
  counted_string = Class.new(String) do
    def split(*, &)
      Thread.current[:fuzz_splits] += 1
      super
    end
  end
  accept_counter = Module.new do
    def accept_entry(entry)
      counter = Thread.current[:fuzz_accept_entries]
      counter[0] += 1 if counter
      super
    end
  end
  web.singleton_class.prepend(accept_counter)

  caps_model = lambda do |kase|
    list = kase.input.split("\n", -1)
    request = kase.config["request"]
    over = list.sum(&:bytesize) > model::ACCEPT_LIMIT
    elements = list.flat_map { |value| value.empty? ? [value] : value.split(",", -1) }
    blank = elements.count { |element| element.strip.empty? }
    parsed = over || list.empty? || elements.size > model::ACCEPT_ENTRIES ? 0 : elements.size - blank
    splits = over ? 0 : list.count { |value| !value.empty? }
    { "result" => model.representation(list, request) || "none", "splits" => splits, "parsed" => parsed }
  end

  caps_run = lambda do |kase|
    Thread.current[:fuzz_splits] = 0
    Thread.current[:fuzz_accept_entries] = [0]
    list = kase.input.split("\n", -1).map { |value| counted_string.new(value) }
    result = web.representation({ "accept" => list }, kase.config["request"].to_sym)&.to_s || "none"
    { "result" => result, "splits" => Thread.current[:fuzz_splits],
      "parsed" => Thread.current[:fuzz_accept_entries][0] }
  rescue StandardError => e
    Fuzz.crash(e)
  ensure
    Thread.current[:fuzz_accept_entries] = nil
  end

  caps_case = lambda do |rng|
    media = ["application/grpc-web", "application/grpc-web-text", "*/*", "application/*;q=0.5"]
    list = case gen.pick(rng, %i[bytes entries blanks empties mixed])
           when :bytes
             total = gen.pick(rng, [8191, 8192, 8193, 8200])
             count = rng.rand(1..3)
             Array.new(count) do |index|
               size = index == count - 1 ? total - ((count - 1) * (total / count)) : total / count
               value = gen.pick(rng, media)
               value + (" " * [size - value.bytesize, 0].max)
             end
           when :entries
             entries = Array.new(gen.pick(rng, [31, 32, 33])) { gen.pick(rng, media) }
             entries.each_slice(rng.rand(1..8)).map { |slice| slice.join(",") }
           when :blanks
             valid = Array.new(gen.pick(rng, [30, 31, 32])) { gen.pick(rng, media) }
             blanks = [""] * gen.pick(rng, [0, 1, 2, 3])
             [(valid + blanks).shuffle(random: rng).join(",")]
           when :empties then [""] * gen.pick(rng, [31, 32, 33])
           else Array.new(rng.rand(0..5)) { gen.pick(rng, media + ["", " ", "text/html", "bad"]) }
           end
    Fuzz::Case.new(config: { "request" => gen.pick(rng, %w[binary text]) }, input: list.join("\n").b, chunks: [])
  end

  # Server entry points. A string in a header list is UTF-8 text; a hash
  # carries hex bytes and a tag, for invalid encodings, binary strings and
  # UTF-16LE strings (valid, or invalid with a trailing odd byte).
  bad = ->(prefix) { { "hex" => "#{prefix.unpack1('H*')}ff", "tag" => "utf-8" } }
  binary = ->(text) { { "hex" => text.b.unpack1("H*"), "tag" => "binary" } }
  utf16 = ->(text, tail = "") { { "hex" => (text.encode("UTF-16LE").b + tail.b).unpack1("H*"), "tag" => "utf-16le" } }
  content_types = {
    "connect" => [["application/json"], ["Application/JSON; charset=utf-8"], ["text/plain"],
                  [bad.call("application/proto")], [binary.call("application/proto\xFE")],
                  [utf16.call("application/proto")],
                  ["application/proto", "application/proto"], ["application/grpc"]],
    "stream" => [["application/connect+json"], ["APPLICATION/CONNECT+PROTO"], [bad.call("application/connect+proto")],
                 ["application/proto"]],
    "grpc" => [["application/grpc+proto"], ["application/grpc+json"], [bad.call("application/grpc")],
               ["APPLICATION/GRPC"], [utf16.call("application/grpc")]],
    "web" => [["application/grpc-web"], ["application/grpc-web+json"], [bad.call("application/grpc-web")],
              ["application/grpc-web", "application/grpc-web"], [binary.call("application/grpc-web\xFE")]]
  }
  bases = { "connect" => "application/proto", "stream" => "application/connect+proto", "grpc" => "application/grpc",
            "web" => "application/grpc-web+proto" }
  variants = {
    "connect-timeout-ms" => [["60000"], ["0"], ["abc"], [bad.call("1")], %w[60000 60000], [binary.call("6\xFE")]],
    "grpc-timeout" => [["100S"], ["0m"], ["0H"], ["1s"], [bad.call("1S")], %w[1S 1S], ["00000000n"],
                       [utf16.call("1S")]],
    "content-encoding" => [["identity"], ["IDENTITY"], ["gzip"], ["br"], [bad.call("gz")], %w[identity identity]],
    "connect-content-encoding" => [["identity"], ["gzip"], ["br"], [bad.call("gz")]],
    "connect-protocol-version" => [["1"], ["2"], [bad.call("1")]],
    "grpc-encoding" => [["identity"], ["gzip"], ["bad token"], [bad.call("gz")], %w[identity identity]],
    "grpc-accept-encoding" => [["gzip"], [bad.call("gz")]],
    "accept-encoding" => [["gzip"], [bad.call("gz")]],
    "accept" => [["application/grpc-web"], ["*/*"], ["text/html"], [bad.call("application/grpc-web")],
                 ["application/grpc-web;q=0"]],
    "origin" => [[model::ORIGIN], ["https://b.example"], [bad.call(model::ORIGIN)], [model::ORIGIN, model::ORIGIN]],
    "access-control-request-method" => [["POST"], ["GET"], [bad.call("POST")]],
    "access-control-request-headers" => [["x-grpc-web, content-type"], ["x-custom"], ["x-other"], [bad.call("x-a, ")],
                                         ["a b"], [(["x-custom"] * 33).join(",")], ["x-custom,#{' ' * 8200}"]]
  }
  fields_for = {
    "connect_post" => %w[connect-timeout-ms content-length content-encoding connect-protocol-version accept-encoding],
    "connect_get" => %w[connect-timeout-ms content-length content-encoding connect-protocol-version],
    "connect_other" => %w[connect-timeout-ms content-length],
    "request_protocol" => %w[grpc-timeout],
    "call_stream" => %w[connect-timeout-ms connect-content-encoding connect-protocol-version content-encoding],
    "call_grpc" => %w[grpc-timeout grpc-encoding grpc-accept-encoding content-length],
    "call_grpc_web" => %w[grpc-timeout grpc-encoding content-encoding content-length accept origin],
    "web_call" => %w[grpc-timeout grpc-encoding content-encoding content-length accept origin],
    "cors_preflight" => %w[origin access-control-request-method access-control-request-headers],
    "cors_post" => %w[origin]
  }
  kinds = { "connect_post" => "connect", "connect_get" => "connect", "connect_other" => "connect",
            "call_stream" => "stream", "call_grpc" => "grpc", "call_grpc_web" => "web", "web_call" => "web",
            "cors_post" => "web" }
  meta_names = ["x-meta", "X-Mixed", "x_u.d", "x-é", "X-\u212A", bad.call("x-"), binary.call("x-\xFE"), "bad name", "",
                "grpc-custom", "Connect-X", "trailer-x", "host", "X-META", utf16.call("x-a"), utf16.call("x-a", "\xFF")]
  meta_values = ["v", "", "a b", "\u007f", bad.call("v"), binary.call("v\xFE"), "é", "\t", "x" * 40, utf16.call("v"),
                 utf16.call("v", "\xFF")]
  spell = ->(rng, name) { gen.chance?(rng, 0.2) ? name.split("-").map(&:capitalize).join("-") : name }

  entry_case = lambda do |rng|
    entry = gen.pick(rng, fields_for.keys)
    kind = kinds[entry] || gen.pick(rng, %w[connect stream grpc web])
    cfg = { "entry" => entry }
    headers = []
    unless %w[connect_get cors_preflight].include?(entry)
      base = [bases.fetch(kind)]
      base = gen.pick(rng, content_types.fetch(kind)) if gen.chance?(rng, 0.25)
      headers << [spell.call(rng, "content-type"), base]
      headers << ["Content-Type", [bases.fetch(kind)]] if gen.chance?(rng, 0.05)
    end
    text = kind == "web" && headers.dig(0, 1) == [bases["web"]] && gen.chance?(rng, 0.2)
    headers[0][1] = ["application/grpc-web-text+proto"] if text
    body = case kind
           when "connect" then entry == "connect_post" ? "q".b : "".b
           else gen.envelope(0, "q")
           end
    body = [body].pack("m0").b if text
    fields_for.fetch(entry).each do |name|
      cors_entry = entry.start_with?("cors")
      next unless gen.chance?(rng, cors_entry ? 0.8 : 0.25)

      choice = if name == "content-length"
                 gen.pick(rng, [[body.bytesize.to_s], ["x1"], [bad.call("1")], [body.bytesize.to_s] * 2] +
                                (kind == "web" ? [[(body.bytesize + 1).to_s]] : []) +
                                (entry == "connect_get" ? [["0"], ["1"]] : []))
               elsif cors_entry && gen.chance?(rng, 0.6)
                 variants.fetch(name).first
               else
                 gen.pick(rng, variants.fetch(name))
               end
      headers << [spell.call(rng, name), choice]
    end
    rng.rand(0..3).times do
      values = Array.new(gen.weighted(rng, { 1 => 4, 2 => 1 })) { gen.pick(rng, meta_values) }
      headers << [gen.pick(rng, meta_names), values]
    end
    headers << ["x-big", [bad.call("a" * 65_600)]] if %w[grpc web].include?(kind) && gen.chance?(rng, 0.04)
    if %w[grpc web].include?(kind) && gen.chance?(rng, 0.06)
      # A field block within a few bytes of the limit that counts an invalid
      # name, so dropping that name from the count changes the outcome.
      headers << [bad.call("x-"), ["v"]]
      used = model.field_size(model.normalize(model.host(headers)))
      headers << ["x-pad", ["a" * [model::FIELD_LIMIT + rng.rand(-40..40) - used - 37, 0].max]]
    end
    headers.shuffle!(random: rng)
    cfg["headers"] = headers
    cfg["method"] = gen.pick(rng, %w[POST GET PUT]) if entry == "request_protocol"
    cfg["method"] = gen.pick(rng, %w[PUT DELETE]) if entry == "connect_other"
    if entry.start_with?("cors")
      cfg["supplied"] = gen.chance?(rng, 0.5)
      cfg["policy"] = { "credentials" => gen.chance?(rng, 0.5), "max_age" => gen.pick(rng, [0, 600, 86_400]),
                        "expose" => gen.pick(rng, [[], ["x-trace"]]) }
    end
    cfg["oversized"] = gen.chance?(rng, 0.1) if entry == "connect_get"
    Fuzz::Case.new(config: cfg, input: body, chunks: [])
  end

  rpc = ConnectRPC::Method.new(service: "fuzz.Headers", name: "Unary", request_type: String, response_type: String,
                               idempotency: :no_side_effects)
  stream = ConnectRPC::ServerStreamMethod.new(service: "fuzz.Headers", name: "Stream", request_type: String,
                                              response_type: String)
  service = ConnectRPC::Service.new(name: rpc.service, rpcs: [rpc, stream])
  cors_policy = lambda do |cfg|
    policy = model.policy(cfg)
    ConnectRPC::GRPCWebCORS.new(origins: [model::ORIGIN], request_headers: ["x-custom"],
                                credentials: policy["credentials"], max_age: policy["max_age"],
                                expose_headers: policy["expose"])
  end
  protocols = { "connect" => :connect, "stream" => :connect, "grpc" => :grpc, "web" => :grpc_web,
                "web_call" => %i[connect grpc_web], "routing" => %i[connect grpc grpc_web] }

  # One server per configuration: plain, instrumented (its subscriber keeps
  # each call's carrier), with a host-supplied lifecycle, or gRPC-Web
  # enabled with a CORS policy beside Connect.
  build_server = lambda do |kind, config, probe|
    handlers = {
      rpc.path => lambda { |request, context|
        probe[:seen] << context.request_metadata.to_h
        request
      },
      stream.path => lambda { |_request, writer, context|
        probe[:seen] << context.request_metadata.to_h
        writer.send_message("x")
      }
    }
    options = { services: [service], binding: Fuzz::Exchanges::Binding, handlers: handlers,
                protocol: protocols.fetch(config == "web" ? "web_call" : kind),
                status_codec: Fuzz::Exchanges.status_codec, on_error: ->(error, *) { probe[:reported] << error } }
    options[:cors] = probe[:cors] if config == "web" || kind == "web"
    options[:get_query_limit] = 8 if probe[:oversized]
    if %w[instrumented lifecycle].include?(config)
      subscriber = Object.new
      subscriber.define_singleton_method(:start) { |call| (probe[:carriers] << call.carrier) && nil }
      options[:instrumentation] = ConnectRPC::Instrumentation.new(subscribers: [subscriber])
    end
    options.delete(:status_codec) if protocols.fetch(config == "web" ? "web_call" : kind) == :connect
    ConnectRPC::Server.new(**options)
  end

  body_input = Class.new do
    def initialize(bytes) = @bytes = bytes.b

    def read(length = nil, **)
      return if @bytes.empty?

      piece = @bytes.byteslice(0, length || @bytes.bytesize)
      @bytes = @bytes.byteslice(piece.bytesize..)
      piece
    end
  end

  # The 0x80 terminal of a gRPC-Web body, as an RPC result. A text body is
  # base64 chunks, each ending at its padding.
  web_result = lambda do |bytes, content_type|
    if content_type == ["application/grpc-web-text+proto"]
      bytes = bytes.b.scan(%r{[A-Za-z0-9+/]+={0,2}}n).sum("".b) { |chunk| chunk.unpack1("m").b }
    end
    offset = 0
    until offset >= bytes.bytesize
      flags = bytes.getbyte(offset)
      length = bytes.byteslice(offset + 1, 4).unpack1("N")
      if flags == 0x80
        output = Fuzz::Exchanges::Output.new
        output.finish(terminal: bytes.byteslice(offset, 5 + length))
        return output.result("web")
      end
      offset += 5 + length
    end
    raise Fuzz::Failure.new("web-terminal", "Web body has no terminal")
  end

  unary_result = lambda do |response|
    return "ok" if response.status == 200
    return nil if response.body.empty?

    wire = JSON.parse(response.body)
    [wire.fetch("code"), wire.fetch("message")]
  end

  outcome = lambda do |status, result, probe|
    result = error_result.call(ConnectRPC::Error.new(result[0], result[1])) if result.is_a?(Array)
    { "status" => status, "result" => result, "metadata" => probe[:seen].first,
      "reported" => probe[:reported].map { |error| error.class.name } }
  end

  native = lambda do |entry, server, path, headers, input, lifecycle|
    output = Fuzz::Exchanges::Output.new
    heads = []
    arguments = { path: path, http_method: "POST", headers: headers, input: input, output: output,
                  publish: ->(head) { heads << head }, lifecycle: lifecycle }
    response = case entry
               when "call_stream" then server.call_stream(**arguments, http2: true)
               when "call_grpc" then server.call_grpc(**arguments, http2: true)
               else server.call_grpc_web(**arguments)
               end
    next [response.status, nil] if response
    next [200, output.result(entry == "call_stream" ? "connect" : "grpc")] unless entry == "call_grpc_web"

    bytes = output.instance_variable_get(:@body) + output.instance_variable_get(:@terminal).to_s.b
    [200, web_result.call(bytes, heads.first&.headers&.fetch("content-type", nil))]
  end

  # Runs one entry point on one server configuration.
  call_entry = lambda do |kase, config|
    cfg = kase.config
    entry = cfg["entry"]
    probe = { seen: [], reported: [], carriers: [], oversized: cfg["oversized"], cors: cors_policy.call(cfg) }
    kind = kinds[entry] || "routing"
    server = build_server.call(entry.start_with?("cors") ? "web" : kind, config, probe)
    headers = model.host(cfg["headers"])
    input = body_input.new(kase.input)
    path = entry == "call_stream" ? stream.path : rpc.path
    case entry
    when "request_protocol"
      next { "protocol" => server.request_protocol(headers: headers, http_method: cfg["method"]).to_s }
    when "cors_preflight", "cors_post"
      supplied = ConnectRPC::TransportResponse.new(status: 299, headers: model::SUPPLIED_FIELDS, body: "app")
      response = server.cors_response(path: rpc.path, http_method: entry == "cors_post" ? "POST" : "OPTIONS",
                                      headers: headers, response: cfg["supplied"] ? supplied : nil)
      next response && { "status" => response.status, "headers" => response.headers, "body" => response.body }
    when "call_stream", "call_grpc", "call_grpc_web"
      lifecycle = server.start_call(path: path, headers: headers) if config == "lifecycle"
      status, result = native.call(entry, server, path, headers, input, lifecycle)
      lifecycle&.finish(delivery: :unobserved)
      next [outcome.call(status, result, probe), probe[:carriers]]
    end
    http_method = { "connect_get" => "GET", "connect_other" => cfg["method"] }.fetch(entry, "POST")
    query = entry == "connect_get" ? "encoding=proto&message=q" : ""
    lifecycle = server.start_call(path: path, headers: headers, http_method: http_method) if config == "lifecycle"
    response = server.call(path: path, http_method: http_method, headers: headers, input: input, query: query,
                           lifecycle: lifecycle)
    lifecycle&.finish(delivery: :unobserved)
    result = if entry != "web_call" then unary_result.call(response)
             elsif response.status == 200 then web_result.call(response.body, response.headers["content-type"])
             end
    [outcome.call(response.status, result, probe), probe[:carriers]]
  end

  # Every configuration must give the same public outcome, and every
  # instrumented call's carrier must hold the normalized request fields.
  entry_run = lambda do |kase|
    entry = kase.config["entry"]
    configs = if entry.start_with?("connect") then %w[plain instrumented lifecycle web]
              elsif entry.start_with?("cors") || entry == "request_protocol" then ["plain"]
              else %w[plain instrumented lifecycle]
              end
    expected_carrier = model.normalize(model.host(kase.config["headers"]))
    results = configs.map do |config|
      observed, carriers = call_entry.call(kase, config)
      carriers&.each do |carrier|
        bytes = carrier.to_h { |name, list| [name.b, list.map(&:b)] }
        next if bytes == expected_carrier

        raise Fuzz::Failure.new("carrier", "#{config} carrier #{bytes.inspect} lost request fields")
      end
      [config, observed]
    end
    first = results.first.last
    results.each do |config, observed|
      next if observed == first

      raise Fuzz::Failure.new("config", "#{config} outcome #{observed.inspect} differs from plain #{first.inspect}")
    end
    first
  rescue Fuzz::Failure
    raise
  rescue StandardError => e
    Fuzz.crash(e)
  end

  entry_model = lambda do |kase|
    next model.failed("resource_exhausted", "Message exceeds byte limit") if kase.config["oversized"]

    model.entry(kase)
  end

  invoked = ->(expected) { expected.is_a?(Hash) && expected["metadata"] }
  capped = ->(expected) { expected["splits"].zero? || expected["parsed"].zero? }
  timed = ->(expected) { expected["result"].is_a?(Hash) || expected["result"] == "expired" }

  property "headers.parsers", target: "headers", cases: 900, generate: parser_case, model: parser_model,
                              run: parser_run, coverage: [0.05, timed]
  property "headers.timeout_encoders", target: "headers", cases: 300, generate: encoder_case, model: encoder_model,
                                       run: encoder_run, coverage: [0.5, ->(expected) { expected == "bounded" }]
  property "headers.accept_caps", target: "headers", cases: 200, generate: caps_case, model: caps_model,
                                  run: caps_run, coverage: [0.2, capped]
  property "headers.entry_points", target: "headers", cases: 700, generate: entry_case, model: entry_model,
                                   run: entry_run, coverage: [0.15, invoked]
end

# frozen_string_literal: true

require_relative "support/fuzz"

# D3 item 7: Connect JSON end-stream messages and unary error bodies through
# Streaming.parse_terminal and Protocol.parse_error, against
# spec/support/fuzz/json_model.rb.
RSpec.describe "Connect JSON error properties", :fuzz do
  extend Fuzz::DSL

  gen = Fuzz::Gen
  model = Fuzz::JSONModel
  streaming = ConnectRPC.const_get(:Streaming)
  causes = [JSON::ParserError, ArgumentError, TypeError, EncodingError].freeze

  wire = ->(error) { [error.code, error.message, error.details.map { |item| [item.type, item.value.unpack1("H*")] }] }

  # D4: a terminal either parses or raises the fixed local error, with each
  # internal cause reported once to on_error and nothing else escaping.
  terminal_run = lambda do |kase|
    reported = []
    begin
      error, trailers = streaming.parse_terminal(kase.input, on_error: ->(cause) { reported << cause })
      result = error ? wire.call(error) : "ok"
      metadata = trailers.to_h
    rescue ConnectRPC::Error => e
      result = wire.call(e)
      metadata = nil
    end
    escaped = reported.reject { |cause| causes.any? { |type| cause.is_a?(type) } }
    raise Fuzz::Failure.new("cause", "on_error received #{escaped.map(&:class).inspect}") unless escaped.empty?

    { "result" => result, "metadata" => metadata, "reported" => reported.size }
  rescue Fuzz::Failure
    raise
  rescue StandardError => e
    Fuzz.crash(e)
  end

  error_body_run = lambda do |kase|
    cfg = kase.config
    headers = model::HEADERS.merge("content-type" => [cfg.fetch("content_type")])
    error = ConnectRPC::Protocol.parse_error(cfg.fetch("status"), headers, kase.input)
    { "result" => wire.call(error), "metadata" => error.metadata.to_h, "trailers" => error.trailers.to_h }
  rescue StandardError => e
    Fuzz.crash(e)
  end

  # Placeholders a generated document carries until serialization: each is
  # replaced by bytes JSON.generate cannot write (raw invalid UTF-8, a lone
  # surrogate escape) or by a nested array.
  bad_text = "\u0001BAD\u0001"
  deep_value = "\u0001DEEP\u0001"

  text = lambda do |rng|
    case gen.weighted(rng, { plain: 6, unicode: 2, bad: 2, empty: 1, long: 1 })
    when :plain then gen.pick(rng, ["m", "not found", "100%", "line\nbreak", "tab\t", "x-tail"])
    when :unicode then gen.pick(rng, ["caf\u00e9", "\u{1f600}", "\u212a", "\u0000"])
    when :bad then bad_text
    when :empty then ""
    else "y" * rng.rand(100..300)
    end
  end

  base64 = lambda do |rng|
    bytes = gen.bytes(rng, rng.rand(0..9))
    encoded = [bytes].pack("m0")
    case gen.weighted(rng, { padded: 5, unpadded: 5, url: 1, noncanonical: 1, junk: 1 })
    when :padded then encoded
    when :unpadded then encoded.delete("=")
    when :url then encoded.tr("+/", "-_")
    when :noncanonical then encoded.empty? ? "AB" : "#{encoded.delete('=')[0...-1]}#{gen.pick(rng, %w[B F /])}"
    else gen.pick(rng, ["!", "A", "A=", "AA=", "====", " AA"])
    end
  end

  scalar = ->(rng) { gen.pick(rng, [nil, 5, 1.5, true, false, [], {}]) }
  # A value from the block, or otherwise a scalar of the wrong type.
  typed = ->(rng, probability, &make) { gen.chance?(rng, probability) ? make.call : scalar.call(rng) }

  detail = lambda do |rng|
    fields = {}
    if gen.chance?(rng, 0.9)
      fields["type"] = gen.weighted(rng, { "test.Detail" => 8, "type.googleapis.com/google.rpc.RetryInfo" => 4,
                                           "example.com/a/b/test.Detail" => 1, "/test.Detail" => 1, "" => 1,
                                           "type.googleapis.com/" => 1, "not a name" => 1, "1bad" => 1,
                                           bad_text => 1, :scalar => 1 })
      fields["type"] = scalar.call(rng) if fields["type"] == :scalar
    end
    fields["value"] = typed.call(rng, 0.85) { base64.call(rng) } if gen.chance?(rng, 0.8)
    fields["extra"] = text.call(rng) if gen.chance?(rng, 0.1)
    gen.chance?(rng, 0.05) ? scalar.call(rng) : fields
  end

  error_object = lambda do |rng|
    fields = {}
    if gen.chance?(rng, 0.9)
      code = gen.weighted(rng, { :known => 6, "future" => 1, nil => 1, :scalar => 1, :text => 1 })
      fields["code"] = case code
                       when :known then gen.pick(rng, Fuzz::TerminalModel::CODES)
                       when :scalar then scalar.call(rng)
                       when :text then text.call(rng)
                       else code
                       end
    end
    fields["message"] = typed.call(rng, 0.85) { text.call(rng) } if gen.chance?(rng, 0.85)
    if gen.chance?(rng, 0.6)
      fields["details"] = typed.call(rng, 0.85) { Array.new(rng.rand(0..3)) { detail.call(rng) } }
    end
    fields["extra"] = deep_value if gen.chance?(rng, 0.05)
    fields
  end

  metadata_object = lambda do |rng|
    Array.new(rng.rand(0..4)).to_h do
      name = gen.pick(rng, ["x-tail", "X-Mixed", "x_u.d", "bad key", "", "grpc-status", "connect-x", "trailer-x",
                            "content-type", "x-\u00e9", "\u212a", bad_text, "x-#{rng.rand(9)}"])
      value = case gen.weighted(rng, { list: 6, string: 1, scalar: 1, nested: 1 })
              when :list then Array.new(rng.rand(0..3)) { gen.chance?(rng, 0.9) ? text.call(rng) : scalar.call(rng) }
              when :string then text.call(rng)
              when :scalar then scalar.call(rng)
              else [[text.call(rng)]]
              end
      [name, value]
    end
  end

  # Serializes a document, then swaps in each placeholder: a raw invalid
  # UTF-8 byte or a lone surrogate escape for bad text, and an array nested
  # to the configured depth for a deep value.
  serialize = lambda do |rng, document, depth|
    json = JSON.generate(document).b
    json = json.gsub(JSON.generate(bad_text).b) { gen.pick(rng, ["\"\xFF\"".b, "\"\\ud800\"".b, "\"a\xC3\"".b]) }
    json.gsub(JSON.generate(deep_value).b) { ("[" * depth) + ("]" * depth) }
  end

  # A deep value is depth nested arrays, drawn around the parser's limit so
  # documents land on both sides of it.
  json_case = lambda do |rng, limit|
    document = case gen.weighted(rng, { terminal: 8, error: 4, other: 1 })
               when :terminal
                 fields = {}
                 fields["metadata"] = typed.call(rng, 0.9) { metadata_object.call(rng) } if gen.chance?(rng, 0.7)
                 fields["error"] = typed.call(rng, 0.9) { error_object.call(rng) } if gen.chance?(rng, 0.8)
                 fields["deep"] = deep_value if gen.chance?(rng, 0.1)
                 fields
               when :error then error_object.call(rng)
               else gen.pick(rng, [[], nil, "x", 5, [{}]])
               end
    bytes = serialize.call(rng, document, limit + rng.rand(-3..1))
    case gen.weighted(rng, { none: 8, mutate: 2, duplicate: 1, bytes: 1 })
    when :mutate then bytes = gen.mutate(rng, bytes)
    when :duplicate then bytes = bytes.sub("{".b, "{\"k\":1,\"k\":2,".b) if bytes.start_with?("{")
    when :bytes then bytes = gen.bytes(rng, rng.rand(0..12))
    end
    bytes
  end

  terminal_case = ->(rng) { Fuzz::Case.new(config: {}, input: json_case.call(rng, 64), chunks: []) }

  error_body_case = lambda do |rng|
    cfg = { "status" => gen.pick(rng, Fuzz::TerminalModel::HTTP_CODES.keys + [418, 502, 200]),
            "content_type" => gen.weighted(rng, { "application/json" => 6, "application/json; charset=utf-8" => 1,
                                                  "Application/JSON" => 1, "application/proto" => 1,
                                                  "text/plain" => 1, "application/json; charset=latin1" => 1 }) }
    Fuzz::Case.new(config: cfg, input: json_case.call(rng, 100), chunks: [])
  end

  terminal_model = ->(kase) { model.terminal(kase.input) }
  parsed_error = ->(expected) { expected["result"].is_a?(Array) && expected["result"] != model::MALFORMED }
  peer_error = ->(expected) { !expected["result"][1].start_with?("HTTP ") }

  property "json.terminal", target: "json", cases: 1200, generate: terminal_case, model: terminal_model,
                            run: terminal_run, coverage: [0.08, parsed_error]
  property "json.error_body", target: "json", cases: 600, generate: error_body_case, model: model.method(:error_body),
                              run: error_body_run, coverage: [0.15, peer_error]
end

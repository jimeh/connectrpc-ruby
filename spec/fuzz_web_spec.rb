# frozen_string_literal: true

require_relative "support/fuzz"
require_relative "support/fuzz/web_model"

# D3 item 3: the gRPC-Web request reader and the server's Web response,
# checked against spec/support/fuzz/web_model.rb under generated chunkings,
# limits, flush groups and handlers.
RSpec.describe "gRPC-Web input and output properties", :fuzz do
  extend Fuzz::DSL

  gen = Fuzz::Gen
  web = ConnectRPC.const_get(:GRPCWeb)
  model = Fuzz::WebModel

  # Raw bytes split into flush groups, each separately padded for text.
  groups = lambda do |rng, raw|
    cuts = case gen.weighted(rng, { whole: 2, ones: raw.bytesize <= 2048 ? 2 : 0, quartets: 1, random: 3 })
           when :whole then []
           when :ones then (1...raw.bytesize).to_a
           when :quartets then (1...raw.bytesize).select { |offset| (offset % 3).zero? && gen.chance?(rng, 0.3) }
           else Array.new(rng.rand(0..12)) { rng.rand(raw.bytesize + 1) }.uniq.sort
           end
    [0, *cuts, raw.bytesize].each_cons(2).map { |from, to| raw.byteslice(from, to - from) }
  end
  encode = lambda do |rng, raw, text|
    text ? groups.call(rng, raw).map { |group| [group].pack("m0") }.join : raw
  end

  # One damaged quartet: a byte outside the alphabet, nonzero unused bits,
  # misplaced padding or a dropped byte that misaligns the rest.
  damage = lambda do |rng, encoded|
    return gen.mutate(rng, encoded) if encoded.empty?

    at = rng.rand(encoded.bytesize)
    copy = encoded.b.dup
    case gen.pick(rng, %i[alphabet unused padding drop mutate])
    when :alphabet then copy.setbyte(at, gen.pick(rng, "!-_ \n\0\xff=.".b.bytes))
    when :unused
      pad = copy.index("=")
      return gen.mutate(rng, copy) unless pad

      copy.setbyte(pad - 1, gen.pick(rng, "BCDEFGHIJKLMNOPQ".bytes))
    when :padding then copy.insert(at, "=" * rng.rand(1..3))
    when :drop then copy.slice!(at)
    else copy = gen.mutate(rng, copy)
    end
    copy
  end

  demand = lambda do |rng|
    gen.pick(rng, [1, 2, 3, 4, 5, 7, 16, 100, 4096, 12_288, 16_384, rng.rand(1..20_000)])
  end

  # Flush groups of known bytes, sometimes damaged, under generous limits.
  decoding = lambda do |rng|
    text = gen.chance?(rng, 0.75)
    size = gen.weighted(rng, { rng.rand(0..64) => 5, gen.pick(rng, [0, 1, 2, 3, 4, 5, 6]) => 2,
                               rng.rand(0..600) => 2, rng.rand(0..20_000) => 0.4 })
    raw = gen.bytes(rng, size)
    encoded = encode.call(rng, raw, text)
    encoded = damage.call(rng, encoded) if text && gen.chance?(rng, 0.35)
    cfg = { "representation" => text ? "text" : "binary", "wire_limit" => size + rng.rand(0..64) + 64,
            "demand" => demand.call(rng), "eof" => gen.pick(rng, %w[nil empty]) }
    cfg["content_length"] = [encoded.bytesize.to_s] if gen.chance?(rng, 0.2)
    Fuzz::Case.new(config: cfg, input: encoded, chunks: gen.chunks(rng, encoded.bytesize))
  end

  # A declared Content-Length near the actual or permitted encoded size, or
  # an invalid one.
  content_length = lambda do |rng, encoded, limit|
    candidates = [encoded.bytesize, encoded.bytesize + 1, [encoded.bytesize - 1, 0].max, limit, limit + 1]
    value = gen.pick(rng, candidates).to_s
    value = gen.pick(rng, ["", "-1", "1e3", " 5", "0x10", "1" * 21, "+5", "5 "]) if gen.chance?(rng, 0.15)
    gen.chance?(rng, 0.05) ? [value, value] : [value]
  end

  # Each bound at, below and above its limit: the decoded bound through a few
  # groups, the encoded bound through one-byte groups or a malformed tail,
  # declared lengths, and reads above the clamped request or the amount.
  bounds = lambda do |rng|
    wire = gen.pick(rng, [0, 1, 2, 5, 16, 100, 1000, 4096])
    decoded_limit = 5 + wire
    text = gen.chance?(rng, 0.75)
    cfg = { "representation" => text ? "text" : "binary", "wire_limit" => wire, "demand" => demand.call(rng),
            "eof" => gen.pick(rng, %w[nil empty]) }
    encoded_limit = (text ? 4 : 1) * decoded_limit
    size = [decoded_limit + gen.pick(rng, [-2, -1, 0, 0, 1, 1, 2, rng.rand(1..64)]), 0].max
    raw = gen.bytes(rng, size)
    encoded = case gen.pick(rng, %i[decoded encoded encoded content_length overlong])
              when :decoded then text ? [raw].pack("m0") : raw
              when :encoded
                encoded = text ? raw.bytes.map { |byte| [byte.chr].pack("m0") }.join : raw
                encoded += gen.pick(rng, ["!!!!", "A", "AAAA" * rng.rand(1..4), "QQ=="]) if gen.chance?(rng, 0.3)
                if gen.chance?(rng, 0.4)
                  # One read within the amount but past the clamped request:
                  # the encoded bound must still fire before decoding it.
                  cfg["demand"] = Fuzz::MAX_READ
                  cfg["overlong"] = [0]
                  next Fuzz::Case.new(config: cfg, input: encoded, chunks: [[encoded.bytesize, 1].max])
                end
                encoded
              when :content_length
                encoded = encode.call(rng, raw, text)
                cfg["content_length"] = content_length.call(rng, encoded, encoded_limit)
                encoded
              else
                encoded = encode.call(rng, raw, text)
                reads = rng.rand(1..4)
                cfg["overlong"] = [rng.rand(reads)]
                amount = text ? [((cfg["demand"] + 2) / 3) * 4, Fuzz::MAX_READ].min : [cfg["demand"], Fuzz::MAX_READ].min
                cap = gen.pick(rng, [amount + 1, amount + rng.rand(1..64), [encoded_limit + 2, amount].min,
                                     rng.rand(1..[amount, 1].max)])
                chunks = Array.new(reads) { |index| cfg["overlong"].include?(index) ? cap : rng.rand(1..Fuzz::MAX_READ) }
                next Fuzz::Case.new(config: cfg, input: encoded, chunks: chunks)
              end
    Fuzz::Case.new(config: cfg, input: encoded, chunks: gen.chunks(rng, encoded.bytesize))
  end

  read_input = lambda do |kase|
    cfg = kase.config
    input = Fuzz::ScriptedInput.new(kase.input, chunks: kase.chunks, eof: cfg["eof"],
                                                overlong: cfg.fetch("overlong", []))
    headers = cfg["content_length"] ? { "content-length" => cfg["content_length"] } : {}
    data = +"".b
    finish = begin
      reader = web::Input.new(input, representation: cfg["representation"].to_sym, wire_limit: cfg["wire_limit"],
                                     headers: headers, deadline: nil)
      while (piece = reader.read(cfg["demand"]))
        unless piece.bytesize.between?(1, cfg["demand"])
          raise Fuzz::Failure.new("web-read", "a read returned #{piece.bytesize} bytes for #{cfg['demand']}")
        end

        data << piece
      end
      "eof"
    rescue ConnectRPC::Error => e
      model.check_message!(e.message)
      [e.code, e.message]
    end
    input.verify!
    { "data" => data.unpack1("H*"), "end" => finish, "consumed" => input.consumed }
  rescue Fuzz::Failure
    raise
  rescue StandardError => e
    Fuzz.crash(e)
  end

  # Records the host's view of a Web response: each write, the terminal and
  # an abort, in order.
  recording = Class.new do
    attr_reader :events

    def initialize = @events = []
    def write(bytes, **) = @events << [:write, bytes.b.dup]
    def finish(terminal:) = @events << [:terminal, terminal.b.dup]
    def abort = @events << [:abort]
  end

  web_failure = ->(message) { raise Fuzz::Failure.new("web-output", message) }

  # Reads the frames in bytes, in order, failing on a frame cut short.
  read_frames = lambda do |stream|
    frames = []
    offset = 0
    while offset < stream.bytesize
      flags, length = stream.byteslice(offset, 5).unpack("CN")
      payload = stream.byteslice(offset + 5, length.to_i)
      web_failure.call("a frame is cut short at byte #{offset}") if length.nil? || payload.bytesize != length
      frames << [flags, payload]
      offset += 5 + length
    end
    frames
  end

  # Decodes the host's view of a response (docs/grpc-web.md:152-170): data
  # writes of at most 16 KiB on the wire, then either one staged terminal or
  # an abort, and nothing after it. A host lifecycle whose cleanup fails may
  # abort after the terminal; these calls have no lifecycle, so none does.
  # For text, every write and the terminal is a whole base64 text of its own.
  # Writes carry only data frames; the terminal is exactly one 0x80 frame
  # whose lines fit the status wire limit.
  decode_response = lambda do |events, text, cfg|
    kinds = events.map(&:first)
    unless kinds[0...-1].all?(:write) && %i[terminal abort].include?(kinds.last)
      web_failure.call("the output events #{kinds.inspect} are not writes then one terminal or abort")
    end

    decode = lambda do |kind, bytes|
      decoded = text ? model.decode_text(bytes) : bytes
      decoded || web_failure.call("a #{kind} is not independently padded base64")
    end
    stream = events[0...-1].map do |_, bytes|
      web_failure.call("a write of #{bytes.bytesize} bytes exceeds 16 KiB") if bytes.bytesize > 16_384
      decode.call(:write, bytes)
    end.join.b
    frames = read_frames.call(stream).map do |flags, payload|
      web_failure.call("a write carries a 0x80 frame") if flags == 128
      [flags, payload.unpack1("H*")]
    end
    return frames unless kinds.last == :terminal

    terminal = read_frames.call(decode.call(:terminal, events.last.last))
    unless terminal.size == 1 && terminal.first.first == 128
      web_failure.call("the terminal is not exactly one 0x80 frame")
    end
    payload = terminal.first.last
    if payload.bytesize > cfg["status_wire_limit"]
      web_failure.call("a terminal of #{payload.bytesize} bytes exceeds the status wire limit")
    end
    frames + [[128, Fuzz::WebFields.parse(payload)]]
  end

  output_server = lambda do |kase, reported|
    cfg = kase.config
    rpc = Fuzz::Exchanges.declaration(cfg["kind"])
    messages = model.messages(kase)
    error = cfg["error"]
    private_errors = []
    failure = lambda do
      next private_errors.push(RuntimeError.new("private handler failure")).last if error["runtime"]

      details = (error["details"] || []).map do |detail|
        ConnectRPC::ErrorDetail.new(type: detail["type"], value: [detail["value"]].pack("H*"))
      end
      ConnectRPC::Error.new(error["code"].to_sym, error["message"], details: details,
                                                                    trailers: error.fetch("trailers", {}))
    end
    prepare = lambda do |context|
      model.response_trailers(cfg).each { |name, values| context.response_trailers[name] = values }
    end
    handler = if cfg["kind"] == "unary"
                lambda { |_request, context|
                  prepare.call(context)
                  raise failure.call if error

                  messages.first
                }
              else
                lambda { |_request, writer, context|
                  prepare.call(context)
                  messages.each { |message| writer.send_message(message) }
                  raise failure.call if error
                }
              end
    ConnectRPC::Server.new(services: [ConnectRPC::Service.new(name: rpc.service, rpcs: [rpc])],
                           binding: Fuzz::Exchanges::Binding, status_codec: Fuzz::Exchanges.status_codec,
                           protocol: :grpc_web, handlers: { rpc.path => handler },
                           response_limit: 70_000, response_wire_limit: 70_000,
                           grpc_status_wire_limit: cfg["status_wire_limit"], grpc_status_limit: cfg["status_limit"],
                           on_error: lambda { |error|
                             own = private_errors.any? { |raised| raised.equal?(error) }
                             reported << (own ? "RuntimeError" : "other:#{error.class}")
                           })
  end

  respond = lambda do |kase|
    cfg = kase.config
    text = cfg["representation"] == "text"
    request = gen.envelope(0, "q")
    request = [request].pack("m0") if text
    output = recording.new
    input = Fuzz::ScriptedInput.new(request, chunks: [])
    reported = []
    raised = begin
      output_server.call(kase, reported).call_grpc_web(
        path: Fuzz::Exchanges.declaration(cfg["kind"]).path, http_method: "POST",
        headers: { "content-type" => [text ? "application/grpc-web-text" : "application/grpc-web"] },
        input: input, output: output, publish: ->(_head) {}, capabilities: %i[unary server_stream]
      )
      nil
    rescue ConnectRPC::Error => e
      model.check_message!(e.message)
      [e.code, e.message]
    end
    input.verify!
    frames = decode_response.call(output.events, text, cfg)
    model.observation(frames, raised, output.events.last == [:abort], reported)
  rescue Fuzz::Failure
    raise
  rescue StandardError => e
    Fuzz.crash(e)
  end

  printable = lambda do |rng, size|
    Array.new(size) { gen.pick(rng, [*"a".."z", *"0".."9"]) }.join
  end

  # Handlers that send messages around the 12 and 16 KiB fragment sizes, then
  # succeed or fail with trailers and details, under status limits near the
  # terminal's own sizes.
  responses = lambda do |rng|
    kind = gen.pick(rng, %w[unary server_stream])
    sizes = Array.new(kind == "unary" ? 1 : rng.rand(0..4)) do
      gen.weighted(rng, { rng.rand(0..64) => 6, gen.pick(rng, [0, 1, 12_282, 12_283, 12_288, 16_379, 16_384]) => 1,
                          rng.rand(0..40_000) => 1 })
    end
    cfg = { "representation" => gen.pick(rng, %w[text binary]), "kind" => kind, "messages" => sizes,
            "trailers" => Array.new(rng.rand(0..2)) do |index|
              ["x-t#{index}", Array.new(rng.rand(1..2)) { printable.call(rng, gen.length(rng, 40, max: 300)) }]
            end.to_h }
    if gen.chance?(rng, 0.6)
      error = { "code" => gen.pick(rng, Fuzz::TerminalModel::CODES),
                "message" => gen.pick(rng, ["", "missing", "café % 50", "line\nbreak", "x" * rng.rand(0..400)]) }
      error["trailers"] = { "x-t0" => ["e"], "x-e" => [printable.call(rng, rng.rand(0..60))] } if gen.chance?(rng, 0.3)
      if gen.chance?(rng, 0.35)
        error["details"] = Array.new(rng.rand(1..2)) do
          { "type" => "fuzz.Detail", "value" => rng.bytes(gen.length(rng, 40, max: 300)).unpack1("H*") }
        end
      end
      error = { "code" => "internal", "message" => "Internal error", "runtime" => true } if gen.chance?(rng, 0.1)
      cfg["error"] = error
    end
    binary = cfg.dig("error", "details") ? model.status_details(cfg["error"]).bytesize : 64
    cfg["status_limit"] = gen.pick(rng, [65_536, 65_536, binary - 1, binary, binary + 1, binary * 4 / 3].map do |limit|
      [limit, 1].max
    end)
    if gen.chance?(rng, 0.15) && (base = model.status_fields(cfg))
      # A field block at, just under or over the 64 KiB gRPC field limit, or
      # a large one well under it: terminals far above the 16 KiB data write.
      room = 65_536 - model.field_size(base) - "x-big".bytesize - 32
      cfg["big"] = [room + gen.pick(rng, [-1, 0, 0, 1, -rng.rand(1..40_000)]), 0].max
    end
    fields = model.status_fields(cfg)
    size = fields ? model.field_size(fields) : 44
    wire_limits = [65_536, 70_000, 43, 44, 45, size - 1, size, size + 1, size + 40]
    wire_limits += [65_536, 70_000, 70_000] if cfg["big"]
    cfg["status_wire_limit"] = gen.pick(rng, wire_limits.map { |value| [value, 1].max })
    input = gen.bytes(rng, sizes.sum)
    Fuzz::Case.new(config: cfg, input: input, chunks: [])
  end

  input_shared = { target: "web", model: ->(kase) { model.input(kase) }, run: read_input }
  ok_data = ->(expected) { expected["end"] == "eof" && !expected["data"].empty? }
  exhausted = ->(expected) { Array(expected["end"]).first == "resource_exhausted" }

  property "web.input", cases: 300, generate: decoding, **input_shared, coverage: [0.35, ok_data]
  property "web.input_bounds", cases: 250, generate: bounds, **input_shared, coverage: [0.3, exhausted]
  property "web.output", target: "web", cases: 150, generate: responses, model: ->(kase) { model.response(kase) },
                         run: respond, coverage: [0.15, lambda { |expected|
                           terminal = expected["frames"].last
                           terminal && terminal[0] == 128 && terminal[1] == { "grpc-status" => ["8"] }
                         }]
end

# frozen_string_literal: true

require_relative "support/fuzz"

# D3 item 1: the envelope reader shared by Connect streaming, gRPC and the
# gRPC-Web server, checked against the whole-buffer model in
# spec/support/fuzz/envelope_model.rb under generated chunkings.
RSpec.describe "Envelope reader properties", :fuzz do
  extend Fuzz::DSL

  gen = Fuzz::Gen
  framings = { "connect" => ConnectRPC.const_get(:Streaming)::Framing,
               "grpc" => ConnectRPC.const_get(:GRPCProtocol)::Framing,
               "web" => ConnectRPC.const_get(:GRPCWeb)::Framing }
  limits = [0, 1, 5, 16, 100, 1024, 20_000, 70_000]

  config = lambda do |rng, variant: gen.pick(rng, %w[connect connect grpc web]), encoding: nil|
    web = variant == "web"
    { "variant" => variant, "request" => web || gen.chance?(rng, 0.5),
      "encoding" => encoding || (web ? "identity" : gen.pick(rng, %w[identity gzip])),
      "wire_limit" => gen.pick(rng, limits), "limit" => gen.pick(rng, limits),
      "terminal_wire_limit" => gen.pick(rng, [2, 16, 1024, 65_536]),
      "terminal_limit" => gen.pick(rng, [2, 16, 1024, 65_536]), "eof" => gen.pick(rng, %w[nil empty]) }
  end
  terminals = ->(cfg) { cfg["variant"] == "connect" && !cfg["request"] }

  # A payload of a boundary length against its bound; compressed payloads are
  # gzip members of known bytes, sometimes concatenated, empty or damaged.
  payload = lambda do |rng, bound, compressed|
    size = gen.length(rng, bound, max: [bound + 64, 40_000].min)
    return gen.bytes(rng, size) unless compressed
    return "".b if gen.chance?(rng, 0.05)

    member = gen.gzip(gen.bytes(rng, size))
    member += gen.gzip(gen.bytes(rng, rng.rand(0..8))) if gen.chance?(rng, 0.1)
    gen.chance?(rng, 0.2) ? gen.corrupt_gzip(rng, member) : member
  end

  frame = lambda do |rng, cfg|
    gzip = cfg["encoding"] == "gzip"
    flags = gen.weighted(rng, { 0 => 6, 1 => gzip ? 3 : 0.3, 2 => terminals.call(cfg) ? 2 : 0.2,
                                3 => terminals.call(cfg) && gzip ? 1 : 0.1, rng.rand(4..255) => 0.3 })
    terminal = cfg["variant"] == "connect" && flags.anybits?(2)
    bytes = payload.call(rng, terminal ? cfg["terminal_limit"] : cfg["limit"], flags.anybits?(1))
    length = bytes.bytesize
    if gen.chance?(rng, 0.05)
      length = gen.pick(rng, [length + 1, [length - 1, 0].max, length + rng.rand(1..64), 0xffff_ffff])
    end
    gen.envelope(flags, bytes, length: length)
  end

  fragmentation = lambda do |rng|
    cfg = config.call(rng)
    if gen.chance?(rng, 0.5)
      cfg["wire_limit"], cfg["limit"] = [cfg["wire_limit"], cfg["limit"]].map do |value|
        [value, 20_000].max
      end
    end
    body = Array.new(rng.rand(0..4)) { frame.call(rng, cfg) }.join
    body = gen.mutate(rng, body) if gen.chance?(rng, 0.2)
    body = body.byteslice(0, rng.rand(body.bytesize + 1)) if gen.chance?(rng, 0.1)
    Fuzz::Case.new(config: cfg, input: body, chunks: gen.chunks(rng, body.bytesize))
  end

  # Valid frames, then a valid prefix whose length exceeds its wire bound.
  wire_bound = lambda do |rng|
    cfg = config.call(rng)
    flags = terminals.call(cfg) && gen.chance?(rng, 0.3) ? 2 : 0
    bound = flags == 2 ? cfg["terminal_wire_limit"] : cfg["wire_limit"]
    small = [cfg["wire_limit"], cfg["limit"], 32].min
    body = Array.new(rng.rand(0..2)) { gen.envelope(0, rng.bytes(rng.rand(0..small))) }.join
    length = gen.pick(rng, [bound + 1, bound + 2, bound + rng.rand(1..100_000), 0xffff_ffff])
    body += gen.envelope(flags, rng.bytes(rng.rand(0..64)), length: length)
    Fuzz::Case.new(config: cfg, input: body, chunks: gen.chunks(rng, body.bytesize))
  end

  # A gzip payload within the wire bound that inflates to the decoded bound,
  # one byte either side of it, or well above it.
  decoded_bound = lambda do |rng|
    cfg = config.call(rng, variant: gen.pick(rng, %w[connect grpc]), encoding: "gzip")
    cfg["wire_limit"] = cfg["terminal_wire_limit"] = 70_000
    terminal = terminals.call(cfg) && gen.chance?(rng, 0.3)
    bound = terminal ? cfg["terminal_limit"] : cfg["limit"]
    size = [gen.pick(rng, [bound - 1, bound, bound + 1, bound + rng.rand(1..20_000)]), 0].max
    raw = gen.bytes(rng, size)
    member = gen.gzip(raw)
    member = gen.gzip(("a" * size).b) if member.bytesize > 70_000
    body = gen.envelope(terminal ? 3 : 1, member)
    Fuzz::Case.new(config: cfg, input: body, chunks: gen.chunks(rng, body.bytesize))
  end

  # One malformation per case, across every variant and direction.
  malformed = lambda do |rng|
    cfg = config.call(rng)
    cfg["wire_limit"] = cfg["limit"] = 1024
    valid = gen.envelope(0, rng.bytes(rng.rand(0..16)))
    body = case gen.pick(rng,
                         %w[flags terminal after_terminal unnegotiated prefix payload empty_gzip bad_gzip overlong])
           when "flags" then gen.envelope(gen.pick(rng, [2, 3, 4, 5, 7, 64, 128, 129, 255]), "{}")
           when "terminal" then gen.envelope(gen.pick(rng, [2, 3]), "{}")
           when "after_terminal" then gen.envelope(2, "{}") + valid
           when "unnegotiated" then gen.envelope(1, gen.gzip("x"))
           when "prefix" then valid.byteslice(0, rng.rand(1..4))
           when "payload" then gen.envelope(0, "abcdef", length: 9)
           when "empty_gzip" then gen.envelope(1, "")
           when "bad_gzip" then gen.envelope(1, gen.corrupt_gzip(rng, gen.gzip("payload")))
           else
             cfg["overlong"] = [0]
             valid
           end
    chunks = cfg["overlong"] ? [rng.rand(6..12)] : gen.chunks(rng, body.bytesize)
    body = valid + body if gen.chance?(rng, 0.3) && !cfg["overlong"]
    Fuzz::Case.new(config: cfg, input: body, chunks: chunks)
  end

  # Compressed data frames, valid, damaged or over the decoded bound, before
  # a terminal on Connect responses, read with skip_data on and off.
  skipped = lambda do |rng|
    cfg = config.call(rng, variant: gen.pick(rng, %w[connect grpc]), encoding: gen.pick(rng, %w[gzip gzip identity]))
    cfg["request"] = false
    cfg["wire_limit"] = 70_000
    body = Array.new(rng.rand(1..3)) { frame.call(rng, cfg) }.join
    body += gen.envelope(2, "{}") if cfg["variant"] == "connect" && gen.chance?(rng, 0.8)
    body = body.byteslice(0, rng.rand(body.bytesize + 1)) if gen.chance?(rng, 0.1)
    Fuzz::Case.new(config: cfg, input: body, chunks: gen.chunks(rng, body.bytesize))
  end

  # Reads that ignore the request: more than the reader still needs fails,
  # more than the 16 KiB request but within what it needs is accepted.
  overlong = lambda do |rng|
    cfg = config.call(rng, variant: gen.pick(rng, %w[connect grpc web]), encoding: "identity")
    cfg["wire_limit"] = cfg["limit"] = 70_000
    max = Fuzz::MAX_READ
    sizes = Array.new(rng.rand(1..2)) { gen.pick(rng, [0, 1, 7, max, max + 1, rng.rand(16_385..40_000)]) }
    body = sizes.map { |size| gen.envelope(0, rng.bytes(size)) }.join
    reads = rng.rand(1..6)
    cfg["overlong"] = Array.new(rng.rand(1..2)) { rng.rand(0...reads) }.uniq.sort
    chunks = Array.new(reads) do |index|
      cfg["overlong"].include?(index) ? gen.pick(rng, [6, 9, rng.rand(1..40_005)]) : rng.rand(1..Fuzz::MAX_READ)
    end
    Fuzz::Case.new(config: cfg, input: body, chunks: chunks)
  end

  # Runs Framing#read_frame until a clean end or the first error.
  read_frames = lambda do |kase, skip|
    cfg = kase.config
    input = Fuzz::ScriptedInput.new(kase.input, chunks: kase.chunks, eof: cfg["eof"],
                                                overlong: cfg.fetch("overlong", []))
    reported = []
    reader = framings.fetch(cfg["variant"]).new(
      input: input, request: cfg["request"], wire_limit: cfg["wire_limit"], limit: cfg["limit"],
      encoding: cfg["encoding"].to_sym, terminal_wire_limit: cfg["terminal_wire_limit"],
      terminal_limit: cfg["terminal_limit"], on_error: ->(error) { reported << error }
    )
    frames = []
    finish = begin
      while (read = reader.read_frame(skip_data: skip))
        frames << [read[0], read[1].unpack1("H*"), read[2]]
        raise Fuzz::Failure.new("progress", "more frames than the input holds") if frames.size > kase.input.bytesize
      end
      "eof"
    rescue ConnectRPC::Error => e
      Fuzz.check_local_message!(e.message)
      [e.code, e.message]
    end
    input.verify!
    causes = reported.map do |error|
      error.is_a?(ConnectRPC::Compression::Malformed) || error.is_a?(Zlib::Error) ? "gzip" : error.class.name
    end
    { "frames" => frames, "end" => finish, "consumed" => input.consumed, "reported" => causes }
  rescue Fuzz::Failure
    raise
  rescue StandardError => e
    Fuzz.crash(e)
  end

  shared = { target: "envelope", model: ->(kase) { Fuzz::EnvelopeModel.outcome(kase) },
             run: ->(kase) { read_frames.call(kase, kase.config.fetch("skip", false)) } }
  ends_with = ->(message) { ->(expected) { Array(expected["end"]).include?(message) } }

  property "envelope.fragmentation", cases: 400, generate: fragmentation, **shared,
                                     coverage: [0.12, lambda { |expected|
                                       expected["end"] == "eof" && expected["frames"].any?
                                     }]
  property "envelope.wire_bound", cases: 500, generate: wire_bound, **shared,
                                  coverage: [0.5, ends_with.call("Envelope exceeds wire byte limit")]
  property "envelope.decoded_bound", cases: 120, generate: decoded_bound, **shared,
                                     coverage: [0.25, ends_with.call("Message exceeds byte limit")]
  property "envelope.direction", cases: 600, generate: malformed, **shared,
                                 coverage: [0.8, ->(expected) { expected["end"] != "eof" }]
  property "envelope.overlong", cases: 400, generate: overlong, **shared,
                                coverage: [0.2, ends_with.call("Input exceeded requested fragment")]

  # Each path follows its own model; where both reach the Connect terminal,
  # they read the same terminal.
  property "envelope.skip", cases: 150, target: "envelope", generate: skipped,
                            model: lambda { |kase|
                              full = Fuzz::EnvelopeModel.outcome(kase, skip: false)
                              skip = Fuzz::EnvelopeModel.outcome(kase, skip: true)
                              [full, skip].include?(:undecidable) ? :undecidable : { "full" => full, "skip" => skip }
                            },
                            run: lambda { |kase|
                              { "full" => read_frames.call(kase, false), "skip" => read_frames.call(kase, true) }
                            },
                            invariant: lambda { |_kase, observed|
                              lasts = observed.values.map do |outcome|
                                outcome["frames"].last if outcome["end"] == "eof"
                              end
                              next unless lasts.all? { |last| last && last[0].anybits?(2) }
                              next if lasts.uniq.size == 1

                              message = "skip and full reads reached different terminals"
                              raise Fuzz::Failure.new("skip-terminal", message)
                            },
                            coverage: [0.15, ->(expected) { expected["full"]["end"] != expected["skip"]["end"] }]
end

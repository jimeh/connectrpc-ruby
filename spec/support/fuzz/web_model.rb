# frozen_string_literal: true

module Fuzz
  # Models for the gRPC-Web reader and response (D3 item 3), written from the
  # gRPC-Web protocol text (base64 quartets, padding at any flush boundary:
  # https://github.com/grpc/grpc/blob/v1.76.0/doc/PROTOCOL-WEB.md#L100-L106),
  # RFC 4648 sections 4 and 3.5 (alphabet, padding and canonical unused bits)
  # and the repository's documented bounds and check order (docs/plans/fuzzing.md
  # D2): per read, the returned size against the read amount, the encoded bound,
  # quartet decoding, then the decoded bound.
  module WebModel # rubocop:disable Metrics/ModuleLength
    # Every public message the Web input and response targets generate locally.
    MESSAGES = ["Message exceeds byte limit", "Encoded request exceeds byte limit", "Framed request exceeds byte limit",
                "Malformed Web base64", "Noncanonical Web base64", "Truncated Web request", "Invalid Content-Length",
                "gRPC field block exceeds byte limit"].freeze
    ALPHABET = [*"A".."Z", *"a".."z", *"0".."9", "+", "/"].each_with_index.to_h.freeze
    # Ruby's strict base64 decoder rejects nonzero unused bits as invalid
    # before the canonical re-encode check, so a noncanonical quartet may carry
    # either local message; both are invalid_argument.
    NONCANONICAL = { "any" => [["invalid_argument", "Noncanonical Web base64"],
                               ["invalid_argument", "Malformed Web base64"]] }.freeze
    MAX_READ = Fuzz::MAX_READ

    # Ends the modelled read with its outcome.
    class Stop < StandardError
      attr_reader :result

      def initialize(result)
        super("model stop")
        @result = result
      end
    end

    module_function

    def check_message!(message)
      return if MESSAGES.include?(message)

      raise Failure.new("unsafe-message", "local error message is outside the fixed set: #{message.inspect}")
    end

    # Decodes one quartet: [:ok, bytes], [:malformed] or [:noncanonical].
    def quartet(group)
      pad = group[/={0,2}\z/].bytesize
      values = group.bytes.first(4 - pad).map { |byte| ALPHABET[byte.chr] }
      return [:malformed] if group.bytesize != 4 || values.any?(&:nil?)

      bits = values.inject(0) { |sum, value| (sum << 6) | value }
      unused = pad * 2
      return [:noncanonical] if bits.anybits?((1 << unused) - 1)

      bits >>= unused
      count = 3 - pad
      [:ok, Array.new(count) { |index| (bits >> (8 * (count - 1 - index))) & 0xff }.pack("C*")]
    end

    # The bytes a sequence of independently padded base64 writes decodes to,
    # or nil when any write is not whole quartets of valid base64.
    def decode_text(text)
      return nil unless (text.bytesize % 4).zero?

      text.b.scan(/.{4}/mn).map do |group|
        kind, bytes = quartet(group)
        return nil unless kind == :ok

        bytes
      end.join.b
    end

    # GRPCWeb::Input driven by a consumer that always asks for "demand" bytes:
    # each underlying read asks for min(amount, encoded room + 1), where
    # amount depends only on the demand, so the case's chunk caps decide every
    # read boundary. Returns {"data", "end", "consumed"}.
    def input(kase) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      cfg = kase.config
      text = cfg["representation"] == "text"
      bytes = kase.input
      encoded_limit = (text ? 4 : 1) * (5 + cfg["wire_limit"])
      decoded_limit = 5 + cfg["wire_limit"]
      demand = cfg["demand"]
      amount = text ? [((demand + 2) / 3) * 4, MAX_READ].min : [demand, MAX_READ].min
      overlong = cfg.fetch("overlong", [])
      data = +"".b
      position = encoded = decoded = index = 0
      length = declared(cfg["content_length"], encoded_limit)
      loop do
        if position == bytes.bytesize
          partial = text && !(encoded % 4).zero?
          stop(["invalid_argument", "Truncated Web request"]) if partial || (length && length != encoded)
          stop("eof")
        end
        requested = [amount, encoded_limit - encoded + 1].min
        size = [Chunking.cap(kase.chunks, index), bytes.bytesize - position].min
        size = [size, requested].min unless overlong.include?(index)
        index += 1
        before = encoded
        position += size
        encoded += size
        stop(["resource_exhausted", "Message exceeds byte limit"]) if size > amount
        stop(["resource_exhausted", "Encoded request exceeds byte limit"]) if encoded > encoded_limit
        piece = text ? quartets(bytes, before, encoded) : bytes.byteslice(before, size)
        decoded += piece.bytesize
        stop(["resource_exhausted", "Framed request exceeds byte limit"]) if decoded > decoded_limit
        data << piece
      end
    rescue Stop => e
      { "data" => data.unpack1("H*"), "end" => e.result, "consumed" => position }
    end

    def stop(result) = raise(Stop, result)

    # A declared Content-Length: nil, or its value, after the header checks
    # the reader makes before any read. RFC 9110 section 8.6 allows 1*DIGIT;
    # the 20-digit cap is the repository's contract (protocol.rb:167-174,
    # spec/server_spec.rb:46).
    def declared(values, encoded_limit)
      return unless values

      unless values.size == 1 && values.first.match?(/\A[0-9]{1,20}\z/)
        stop(["invalid_argument",
              "Invalid Content-Length"])
      end

      length = Integer(values.first, 10)
      stop(["resource_exhausted", "Encoded request exceeds byte limit"]) if length > encoded_limit
      length
    end

    # Decodes the quartets that the bytes up to finish complete and the bytes
    # up to start did not; quartets are aligned to the start of the body.
    def quartets(bytes, start, finish)
      first = start / 4
      last = finish / 4
      (first...last).map do |number|
        kind, decoded = quartet(bytes.byteslice(number * 4, 4))
        raise Stop, ["invalid_argument", "Malformed Web base64"] if kind == :malformed
        raise Stop, NONCANONICAL if kind == :noncanonical

        decoded
      end.join.b
    end

    # The terminal fields a Web response ends with, or the error the call
    # raises when even the minimal status cannot fit. The model decides
    # replacement as gRPC's terminal does (D3 item 3): binary status details
    # against the status limit, then the field block (name, value and 32 bytes
    # per value as RFC 7541 section 4.1 counts it, the details as unpadded
    # base64 per
    # https://github.com/grpc/grpc/blob/v1.76.0/doc/PROTOCOL-HTTP2.md#L68)
    # against the smaller of the status wire limit
    # and the 64 KiB gRPC field limit.
    def terminal(cfg)
      fields = status_fields(cfg)
      limit = [cfg["status_wire_limit"], 65_536].min
      return [:fields, fields] if fields && field_size(fields) <= limit

      replacement = { "grpc-status" => ["8"] }
      if field_size(replacement) > limit
        return [:raise,
                ["resource_exhausted", "gRPC field block exceeds byte limit"]]
      end

      [:fields, replacement]
    end

    # The status fields before the field-block check, or nil when the binary
    # status details exceed the status limit. grpc-message holds the decoded
    # message here; its percent-encoded size is what the field block counts.
    def status_fields(cfg)
      error = cfg["error"]
      fields = trailers(cfg)
      fields["grpc-status"] = [error ? (TerminalModel::CODES.index(error["code"]) + 1).to_s : "0"]
      return fields unless error

      fields["grpc-message"] = [error["message"]] unless error["message"].empty?
      return fields unless error["details"]

      binary = status_details(error)
      return nil if binary.bytesize > cfg["status_limit"]

      fields.merge("grpc-status-details-bin" => [[binary].pack("m0").delete("=")])
    end

    # The handler's response trailers: the config's, plus one "x-big" value
    # of "big" bytes that brings a field block near the 64 KiB gRPC limit.
    def response_trailers(cfg)
      fields = cfg.fetch("trailers", {}).transform_values(&:dup)
      fields["x-big"] = ["v" * cfg["big"]] if cfg["big"]
      fields
    end

    # Response trailers, then the error's own trailers appended per name, as
    # connect-go places them; a name with no values is not on the wire.
    def trailers(cfg)
      fields = response_trailers(cfg)
      cfg.dig("error", "trailers")&.each { |name, values| (fields[name] ||= []).concat(values) }
      fields.reject { |_, values| values.empty? }
    end

    # The status codec's encoding of the error, the input the status limit
    # checks (grpc.rb:122-127).
    def status_details(error)
      details = error["details"].map do |detail|
        ConnectRPC::ErrorDetail.new(type: detail["type"], value: [detail["value"]].pack("H*"))
      end
      Exchanges.status_codec.encode_status(ConnectRPC::Error.new(error["code"].to_sym, error["message"],
                                                                 details: details))
    end

    def field_size(fields)
      fields.sum do |name, values|
        values.sum { |value| name.bytesize + (name == "grpc-message" ? percent(value) : value).bytesize + 32 }
      end
    end

    # Percent-encoding from
    # https://github.com/grpc/grpc/blob/v1.76.0/doc/PROTOCOL-HTTP2.md#L112-L116:
    # space and VCHAR except % are sent as is.
    def percent(message)
      message.b.each_byte.map do |byte|
        byte.between?(0x20, 0x7e) && byte != 0x25 ? byte.chr : format("%%%02X", byte)
      end.join
    end

    # The frames a Web response holds, in order: each data message as
    # [0, hex], then [128, fields] for a completed response. A raised call
    # aborts its output and writes no terminal. Only a handler's private
    # exception reaches the server's on_error (server.rb:92-93, :468-490); a
    # handler's ConnectRPC::Error is public and reports nothing.
    def response(kase)
      cfg = kase.config
      kind, value = terminal(cfg)
      frames = messages(kase).map { |message| [0, message.unpack1("H*")] }
      frames += [[128, value]] unless kind == :raise
      reported = cfg.dig("error", "runtime") ? ["RuntimeError"] : []
      observation(frames, kind == :raise ? value : nil, kind == :raise, reported)
    end

    # A Web response outcome; result names how it ended for the campaign
    # histograms: the raised error, or the terminal's status as a code name.
    def observation(frames, raised, aborted, reported)
      { "frames" => frames, "raised" => raised, "aborted" => aborted, "reported" => reported,
        "result" => raised || status(frames.last) }
    end

    def status(frame)
      return "none" unless frame&.first == 128

      number = Integer(frame.last.fetch("grpc-status", ["-1"]).first, 10, exception: false)
      number&.zero? ? "ok" : TerminalModel::CODES.fetch(number.to_i - 1, "invalid")
    end

    # The handler's messages: config sizes slice the input in order; a
    # shrunk input leaves later messages short or empty. A failing unary
    # handler sends none.
    def messages(kase)
      cfg = kase.config
      return [] if cfg["kind"] == "unary" && cfg["error"]

      offset = 0
      cfg["messages"].map do |size|
        message = kase.input.byteslice(offset, size) || "".b
        offset += message.bytesize
        message
      end
    end
  end

  # Reads a Web terminal frame's payload, "name: value\r\n" lines
  # (https://github.com/grpc/grpc/blob/v1.76.0/doc/PROTOCOL-WEB.md#L66-L82: a
  # 0x80 frame, the last message of the response), into fields with
  # lower-case names. grpc-message must be percent-encoded
  # printable ASCII and is returned decoded.
  module WebFields
    module_function

    def parse(payload)
      unless payload.empty? || payload.end_with?("\r\n")
        raise Failure.new("web-terminal", "the terminal does not end with CRLF")
      end
      raise Failure.new("web-terminal", "the terminal is one empty line") if payload == "\r\n"

      # Exactly one CRLF ends each line, so an empty line is malformed.
      payload.delete_suffix("\r\n").split("\r\n", -1).each_with_object({}) do |line, fields|
        name, value = field(line)
        (fields[name] ||= []) << value
      end
    end

    def field(line)
      name, value = line.split(": ", 2)
      unless value && name.match?(/\A[0-9a-z_.-]+\z/)
        raise Failure.new("web-terminal",
                          "malformed terminal line #{line.inspect}")
      end

      [name, name == "grpc-message" ? message(value) : value]
    end

    def message(value)
      unless value.match?(/\A(?:[\x20-\x24\x26-\x7e]|%[0-9A-Fa-f]{2})*\z/n)
        raise Failure.new("web-terminal", "grpc-message is not percent-encoded: #{value.inspect}")
      end

      TerminalModel.decode_message(value)
    end
  end
end

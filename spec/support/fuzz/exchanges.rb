# frozen_string_literal: true

module Fuzz
  # Scripted exchanges and public-call drivers for the terminal target. The
  # exchanges keep the production contract
  # (gems/connectrpc-async/lib/connectrpc/async/stream_exchange.rb,
  # gems/connectrpc-hyper/lib/connectrpc/hyper/exchange.rb): gRPC trailers
  # are refused until the response reaches end of input, finish may fail, and
  # a gRPC finish without final HEADERS fails with "Missing final gRPC HEADERS".
  module Exchanges # rubocop:disable Metrics/ModuleLength
    # Identity message binding: payload bytes are the message.
    module Binding
      module_function

      def encode(message, **) = message.b
      def decode(bytes, **) = bytes
    end

    # One response over a ScriptedInput.
    class Exchange
      def initialize(head, input, cfg)
        @head = head
        @input = input
        @cfg = cfg
      end

      def response_head(**) = @head

      def read(length, **)
        bytes = @input.read(length)
        @eof = true if bytes.nil? || bytes.empty?
        bytes
      end

      def write(_bytes) = nil
      def close_send = nil
      def abort = nil

      def finish(**)
        raise ConnectRPC::Error.new(*TerminalModel::FINISH), cause: nil if @cfg["finish"] == "fail"
      end
    end

    class GRPCExchange < Exchange
      def response_trailers
        raise ConnectRPC::StreamStateError, "Trailers require response EOF" unless @eof

        @cfg["trailers"]
      end

      def finish(**)
        super
        return if @head.end_stream || @cfg["trailers"]

        raise ConnectRPC::Error.new(:internal, "Missing final gRPC HEADERS"), cause: nil
      end
    end

    # Hands each opened stream the scripted exchange.
    class Transport
      def initialize(exchange)
        @exchange = exchange
      end

      def streaming_capabilities = %i[server_stream client_stream bidi_stream]
      def grpc_capabilities = %i[unary server_stream client_stream bidi_stream]
      def open_stream(_request) = yield(@exchange)
      def open_grpc_stream(_request) = yield(@exchange)
    end

    # Records each call's processing outcome.
    class Recorder
      attr_reader :outcomes

      def initialize
        @outcomes = []
      end

      def start(_call) = self
      def processing_finished(outcome) = @outcomes << outcome
    end

    KINDS = { "unary" => ConnectRPC::Method, "server_stream" => ConnectRPC::ServerStreamMethod,
              "client_stream" => ConnectRPC::ClientStreamMethod, "bidi" => ConnectRPC::BidiStreamMethod }.freeze
    PROTOCOLS = { "connect" => :connect, "grpc" => :grpc, "web" => :grpc_web }.freeze

    module_function

    def declaration(kind)
      KINDS.fetch(kind).new(service: "fuzz.Terminals", name: "Run", request_type: :request, response_type: :response)
    end

    def status_codec
      require "connectrpc/bindings/google_protobuf"
      @status_codec ||= ConnectRPC::Bindings::GoogleProtobuf.new
    end

    # Drives one call through the public client API and returns its outcome.
    def client(kase)
      cfg = kase.config
      input = ScriptedInput.new(kase.input, chunks: kase.chunks, eof: cfg["eof"])
      recorder = Recorder.new
      messages = []
      result = begin
        call(build_client(cfg, input, recorder), cfg["kind"], messages)
        "ok"
      rescue ConnectRPC::Error => e
        raised = e
        [e.code, e.message]
      end
      input.verify!
      { "messages" => messages.map { |message| message.unpack1("H*") }, "result" => result,
        "consumed" => input.consumed, "first_failure" => category(recorder.outcomes.last&.error, raised, cfg) }
    rescue Failure
      raise
    rescue StandardError => e
      Fuzz.crash(e)
    end

    def build_client(cfg, input, recorder)
      grpc = cfg["protocol"] == "grpc"
      exchange = grpc ? GRPCExchange.new(grpc_head(cfg), input, cfg) : Exchange.new(connect_head(cfg), input, cfg)
      options = { response_limit: cfg["response_limit"], response_wire_limit: cfg["response_wire_limit"],
                  accept_encoding: cfg["encoding"] == "gzip" ? %i[gzip identity] : [:identity],
                  instrumentation: ConnectRPC::Instrumentation.new(subscribers: [recorder]) }
      if grpc
        options.merge!(protocol: :grpc, status_codec: status_codec,
                       grpc_status_wire_limit: cfg["grpc_status_wire_limit"],
                       grpc_status_limit: cfg["grpc_status_limit"])
      else
        options.merge!(terminal_wire_limit: cfg["terminal_wire_limit"], terminal_limit: cfg["terminal_limit"])
      end
      ConnectRPC::Client.new(base_url: "https://fuzz.invalid", binding: Binding, transport: Transport.new(exchange),
                             **options)
    end

    def connect_head(cfg)
      fields = { "content-type" => ["application/connect+proto"] }
      fields["connect-content-encoding"] = ["gzip"] if cfg["encoding"] == "gzip"
      ConnectRPC::StreamHead.new(status: 200, headers: fields)
    end

    def grpc_head(cfg)
      head = cfg["head"]
      ConnectRPC::GRPCHead.new(status: cfg["http_status"], headers: head["fields"], end_stream: head["end_stream"])
    end

    def call(client, kind, messages)
      rpc = declaration(kind)
      case kind
      when "unary" then messages << client.call(rpc, "q", timeout: nil).message
      when "client_stream" then messages << client.client_stream(rpc, timeout: nil) { nil }.message
      when "server_stream" then client.server_stream(rpc, "q", timeout: nil) do |reader|
        reader.each do |m|
          messages << m
        end
      end
      else
        client.bidi_stream(rpc, timeout: nil) do |duplex|
          duplex.close_send
          duplex.each { |message| messages << message }
        end
      end
    end

    # How the call's first recorded failure relates to the raised error (D4).
    def category(recorded, raised, cfg) # rubocop:disable Metrics/CyclomaticComplexity
      return if recorded.nil?
      return "public" if recorded.equal?(raised)

      case recorded
      when ConnectRPC::Compression::Malformed, Zlib::Error then "cause:gzip"
      when ConnectRPC::CodecError then "cause:status"
      when ArgumentError then cfg["protocol"] == "grpc" ? "cause:status" : "cause:terminal"
      when JSON::ParserError, TypeError, EncodingError then "cause:terminal"
      else "other:#{recorded.class}"
      end
    end

    MEDIA = { "connect" => "application/connect+proto", "grpc" => "application/grpc",
              "web" => "application/grpc-web+proto" }.freeze

    # Drives one single-request call through a server entry point.
    def server(kase)
      cfg = kase.config
      input = ScriptedInput.new(kase.input, chunks: kase.chunks, eof: cfg["eof"])
      seen = []
      reported = []
      output = Output.new
      arguments = { path: declaration(cfg["protocol"] == "connect" ? "server_stream" : "unary").path,
                    http_method: "POST", headers: { "content-type" => [MEDIA.fetch(cfg["protocol"])] },
                    input: input, output: output, publish: ->(_head) {} }
      dispatch(build_server(cfg, seen, reported), cfg["protocol"], arguments)
      input.verify!
      { "request" => seen.first&.unpack1("H*"), "result" => output.result(cfg["protocol"]),
        "consumed" => input.consumed, "reported" => reported.map { |error| error.class.name } }
    rescue Failure
      raise
    rescue StandardError => e
      Fuzz.crash(e)
    end

    # on_error records internal causes; identity request framing has none, so
    # the model expects an empty list (D4).
    def build_server(cfg, seen, reported)
      connect = cfg["protocol"] == "connect"
      rpc = declaration(connect ? "server_stream" : "unary")
      handler = if connect
                  ->(request, _writer, _context) { seen << request }
                else
                  lambda { |request, _context|
                    seen << request
                    request
                  }
                end
      ConnectRPC::Server.new(services: [ConnectRPC::Service.new(name: rpc.service, rpcs: [rpc])], binding: Binding,
                             status_codec: status_codec, handlers: { rpc.path => handler },
                             protocol: PROTOCOLS.fetch(cfg["protocol"]),
                             request_wire_limit: cfg["request_wire_limit"], request_limit: cfg["request_limit"],
                             on_error: ->(error, *) { reported << error })
    end

    def dispatch(server, protocol, arguments)
      case protocol
      when "connect" then server.call_stream(**arguments, http2: true)
      when "grpc" then server.call_grpc(**arguments, http2: true)
      else server.call_grpc_web(**arguments)
      end
    end

    # Records a server's body writes and terminal, and decodes the result
    # independently: a Connect end-stream envelope, gRPC trailer fields or a
    # gRPC-Web 0x80 terminal frame.
    class Output
      def initialize
        @body = +"".b
      end

      def write(bytes, **)
        @body << bytes.b
        nil
      end

      def finish(headers: nil, terminal: nil)
        @fields = headers
        @terminal = terminal
        nil
      end

      def abort = nil

      def result(protocol)
        case protocol
        when "connect" then connect_result
        when "grpc" then status_result(@fields.to_h)
        else status_result(web_fields)
        end
      end

      def connect_result
        offset = 0
        offset += 5 + @body.byteslice(offset + 1, 4).unpack1("N") until @body.getbyte(offset).anybits?(2)
        error = JSON.parse(@body.byteslice((offset + 5)..)).fetch("error", nil)
        error ? [error.fetch("code"), error.fetch("message", "")] : "ok"
      end

      def web_fields
        raise Failure.new("web-terminal", "Web terminal is not a 0x80 frame") unless @terminal&.getbyte(0) == 0x80

        @terminal.byteslice(5..).split("\r\n").each_with_object({}) do |line, fields|
          name, value = line.split(": ", 2)
          (fields[name] ||= []) << value
        end
      end

      def status_result(fields)
        number = Integer(fields.fetch("grpc-status").first, 10)
        return "ok" if number.zero?

        [TerminalModel::CODES.fetch(number - 1), TerminalModel.decode_message(fields.fetch("grpc-message", [""]).first)]
      end
    end
  end
end

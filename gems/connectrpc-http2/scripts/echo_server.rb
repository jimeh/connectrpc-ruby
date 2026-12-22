# frozen_string_literal: true

require "connectrpc/http2"
require "openssl"
require "socket"

# A server on this gem alone, for the Go peer, h2spec and measurements. Run it
# with `mise exec -- ruby gems/connectrpc-http2/scripts/run.rb exec ruby
# scripts/echo_server.rb [tls]`.
class EchoServer
  HTTP2 = ConnectRPC::HTTP2
  INTERIM = [%w[:status 103], ["link", "</style.css>; rel=preload"]].freeze

  def self.identity
    key = OpenSSL::PKey::EC.generate("prime256v1")
    certificate = OpenSSL::X509::Certificate.new
    certificate.version = 2
    certificate.serial = 1
    certificate.subject = certificate.issuer = OpenSSL::X509::Name.parse("/CN=localhost")
    certificate.public_key = key
    certificate.not_before = Time.now - 60
    certificate.not_after = Time.now + 86_400
    extensions = OpenSSL::X509::ExtensionFactory.new(certificate, certificate)
    certificate.add_extension(extensions.create_extension("basicConstraints", "CA:TRUE", true))
    certificate.add_extension(extensions.create_extension("subjectAltName", "DNS:localhost,IP:127.0.0.1"))
    certificate.sign(key, "SHA256")
    [certificate, key]
  end

  attr_reader :certificate

  def initialize(tls: false, limits: HTTP2::Limits.new)
    @listener = TCPServer.new("127.0.0.1", 0)
    @limits = limits
    @connections = @resets = 0
    return unless tls

    @certificate, key = self.class.identity
    @context = OpenSSL::SSL::SSLContext.new
    @context.add_certificate(@certificate, key)
    @context.alpn_select_cb = ->(protocols) { protocols.include?("h2") ? "h2" : protocols.first }
  end

  def port = @listener.local_address.ip_port

  # Accepts connections until this task is cancelled.
  def run
    Async do |task|
      loop do
        socket = @listener.accept
        task.async { serve(socket) }
      end
    ensure
      @listener.close
    end
  end

  private

  def serve(socket)
    if @context
      socket = OpenSSL::SSL::SSLSocket.new(socket, @context)
      socket.sync_close = true
      socket.accept
    end
    number = (@connections += 1)
    connection = HTTP2::ServerConnection.new(socket, limits: @limits)
    connection.run { |stream| answer(connection, stream, number) }
  rescue SystemCallError, OpenSSL::SSL::SSLError
    socket.close
  end

  def answer(connection, stream, number) # rubocop:disable Metrics/CyclomaticComplexity -- a routing table
    stream.on_reset { @resets += 1 }
    method, target = stream.headers.to_h.values_at(":method", ":path")
    head = [%w[:status 200], ["x-connection", number.to_s]]
    return tunnel(stream) if method == "CONNECT"
    return stream.write_headers([*head, %w[content-length 5]], end_stream: true) if method == "HEAD"

    case target
    when %r{\A/status/} then stream.write_headers([[":status", target.delete_prefix("/status/")]], end_stream: true)
    when %r{\A/reset/} then stream.reset(number_in(target))
    when %r{\A/content/} then counted(stream, head, number_in(target))
    when "/resets" then content(stream, head, @resets.to_s)
    when "/early" then content(stream, head, "early")
    else
      connection.goaway if target == "/goaway"
      stream.write_headers(INTERIM) if target == "/interim"
      echo(stream, head)
    end
  end

  def number_in(target) = Integer(target[/\d+\z/])

  # Content in which each byte tells its place, so that a peer sees a gap.
  def counted(stream, head, size)
    body = (0..250).to_a.pack("C*") * size.fdiv(251).ceil
    content(stream, [*head, ["content-length", size.to_s]], body.byteslice(0, size))
  end

  def content(stream, head, body)
    stream.write_headers(head)
    stream.write(body, end_stream: true)
  end

  def echo(stream, head)
    return content(stream, head, "Hello\n") if stream.headers_only?

    stream.write_headers(head)
    stream.write_trailers(copy(stream))
  end

  # Echoes the request's content, and returns its trailers to send back, or
  # the error for content that ended short of its content-length.
  def copy(stream)
    while (bytes = stream.read(timeout: 60))
      stream.write(bytes, timeout: 60)
    end
    (stream.trailers || []).map { |name, value| ["x-echo-#{name}", value] }
  rescue HTTP2::ContentLengthError => e
    [["x-echo-error", e.message]]
  end

  def tunnel(stream)
    stream.write_headers([%w[:status 200]])
    while (bytes = stream.read)
      stream.write(bytes)
    end
    stream.close_write
  end
end

if $PROGRAM_NAME == __FILE__
  server = EchoServer.new(tls: ARGV.include?("tls"))
  puts "http#{'s' if server.certificate}://127.0.0.1:#{server.port}"
  $stdout.flush
  begin
    server.run
  rescue Interrupt
    nil
  end
end

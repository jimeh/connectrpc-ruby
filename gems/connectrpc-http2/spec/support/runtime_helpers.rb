# frozen_string_literal: true

require "openssl"

# Connections over real sockets. Both ends run in the spec's own reactor.
module RuntimeHelpers # rubocop:disable Metrics/ModuleLength -- one vocabulary for the server specs
  # Generating a key is slow, so the specs share one identity.
  module Identity
    KEY = OpenSSL::PKey::EC.generate("prime256v1")
    CERTIFICATE = OpenSSL::X509::Certificate.new.tap do |certificate|
      certificate.version = 2
      certificate.serial = 1
      certificate.subject = certificate.issuer = OpenSSL::X509::Name.parse("/CN=localhost")
      certificate.public_key = KEY
      certificate.not_before = Time.now - 60
      certificate.not_after = Time.now + 3_600
      certificate.sign(KEY, "SHA256")
    end
  end

  # Collects what an Observer is told.
  class Events < ConnectRPC::HTTP2::Observer
    attr_reader :seen, :handlers

    def initialize
      super
      @seen = []
      @handlers = {}
    end

    ConnectRPC::HTTP2::Observer.public_instance_methods(false).each do |name|
      define_method(name) do |*arguments|
        @seen << [name, *arguments]
        @handlers[name]&.call(*arguments)
      end
    end

    def named(*names) = @seen.select { |event| names.include?(event.first) }
  end

  Pair = Struct.new(:connection, :peer, :io, :running, keyword_init: true)

  # Runs the block in a reactor. Nothing here takes seconds unless it hangs.
  def reactor(seconds = 10)
    Sync do |task|
      task.with_timeout(seconds) { yield task }
    rescue Exception # rubocop:disable Lint/RescueException -- what a failed spec left waiting
      task.children&.each(&:cancel)
      raise
    ensure
      @opened&.each do |pair|
        pair.connection.close(timeout: 0) unless pair.io.closed?
        pair.peer.close
      end
      @opened = nil
    end
  end

  # Two connected sockets: the server's, and the client's.
  def sockets(transport = :tcp, buffer: nil, sync_close: true)
    listener = TCPServer.new("127.0.0.1", 0)
    client = Socket.new(:INET, :STREAM)
    [listener, client].each { |socket| shrink(socket, buffer) } if buffer
    client.connect(listener.local_address)
    server = listener.accept
    return [server, client] if transport == :tcp

    encrypt(server, client, sync_close)
  ensure
    listener&.close
  end

  # A connection and its peer. With a block, the connection's `run` serves in a
  # task of its own. `handshake: false` leaves the peer's preface to the spec.
  def connect(transport = :tcp, handshake: true, settings: {}, peer_settings: {}, limits: {}, buffer: nil,
              sync_close: true, **, &block)
    server, client = sockets(transport, buffer: buffer, sync_close: sync_close)
    connection = ConnectRPC::HTTP2::ServerConnection.new(
      server, settings: ConnectRPC::HTTP2::Settings::DEFAULT.with(**settings),
              limits: ConnectRPC::HTTP2::Limits.new(**limits), **
    )
    pair = Pair.new(connection: connection, peer: SocketPeer.new(client), io: server)
    (@opened ||= []) << pair
    begin_serving(pair, handshake, peer_settings, block)
    pair
  end

  # Waits for a condition that has no event of its own.
  def eventually(description = "the condition", seconds: 5)
    limit = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    until (value = yield)
      raise "Timed out waiting for #{description}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > limit

      sleep 0.001
    end
    value
  end

  # Starts a writer on `stream`, whose window must be open, and waits until the
  # peer, which is not reading, has blocked it in the socket.
  def block_writer(pair, stream, size: 400_000, **)
    writer = Async::Task.current.async(finished: false) { stream.write("x" * size, **) }
    await_blocked_write(pair)
    writer
  end

  def await_blocked_write(pair)
    previous = nil
    eventually("a blocked write") do
      progress = transport_progress(pair)
      stuck = progress.last.positive? && progress == previous
      previous = progress
      sleep 0.01
      stuck
    end
  end

  # [bytes the peer acknowledged, bytes not sent yet]
  def transport_progress(pair) = ConnectRPC::HTTP2::Transport.new(pair.io).progress

  # A stream whose request is still open, and whose response head was read.
  def open_stream(pair, id = 1, fields: PeerFrames::REQUEST, **)
    pair.peer.headers(id, fields, **)
    stream = pair.connection.accept
    stream.write_headers(PeerFrames::OK)
    pair.peer.take(:headers)
    stream
  end

  # Waits until the request's END_STREAM arrived.
  def await_end(stream)
    ended = false
    stream.on_end { ended = true }
    eventually("the end of the request") { ended }
  end

  # The peer lets the server send as much as it wants.
  def open_windows(pair) = pair.peer.window_update(0, 0x7fff_ffff - 65_535)

  private

  def begin_serving(pair, handshake, peer_settings, block)
    if block
      pair.running = Async::Task.current.async(finished: false) { pair.connection.run(&block) }
      pair.peer.handshake(peer_settings) if handshake
    elsif handshake
      client = Async::Task.current.async { pair.peer.handshake(peer_settings) }
      pair.connection.handshake
      pair.connection.start
      client.wait
    end
  end

  def shrink(socket, size)
    socket.setsockopt(Socket::SOL_SOCKET, Socket::SO_RCVBUF, size)
    socket.setsockopt(Socket::SOL_SOCKET, Socket::SO_SNDBUF, size)
  end

  def encrypt(server, client, sync_close)
    context = OpenSSL::SSL::SSLContext.new
    context.add_certificate(Identity::CERTIFICATE, Identity::KEY)
    server = OpenSSL::SSL::SSLSocket.new(server, context)
    server.sync_close = sync_close
    client = OpenSSL::SSL::SSLSocket.new(client)
    client.sync_close = true
    connecting = Async::Task.current.async { client.connect }
    server.accept
    connecting.wait
    [server, client]
  end
end

RSpec.configure { |config| config.include RuntimeHelpers }

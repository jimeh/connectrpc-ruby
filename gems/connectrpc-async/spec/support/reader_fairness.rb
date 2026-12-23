# frozen_string_literal: true

# One connection floods a server while a second connection makes a call. The
# flood's reader always finds input ready, so without a scheduling checkpoint
# it never lets the reactor run anything else until the flood's input ends.
#
# The input is a fixed list of writes, prepared before the flood starts. The
# next write reaches the server's socket just before the reader needs it, on
# the reader's own fiber. So the reader can neither wait for input nor yield
# to a peer while any is left, however busy the machine is, and a call that
# completes before the input ends was served because the reader yielded.
module ReaderFairness
  # A peer's write: the bytes and how many whole frames they hold.
  Write = Struct.new(:bytes, :frames)

  # A server connection's reader: the frames it has read, the deepest its
  # request queue gets after one, and the flood it is fed.
  class FloodedReader
    ARRIVAL_SECONDS = 5

    # The connection discards what its reader raises, so `error` keeps what
    # went wrong with feeding it.
    attr_reader :connection, :frames, :peak_requests, :error

    def initialize(resource)
      @socket = resource.socket.to_io
      @connection = resource.connection
      @frames = @peak_requests = @unread = 0
      @writes = []
      @probe = EngineProbe.for_connection(@connection)
      @probe.around_read do |read|
        feed
        read.call.tap { count }
      end
    end

    # Feeds `writes` to the reader through `peer`, starting with the read it
    # is waiting in.
    def flood(peer, writes)
      @peer = peer
      @writes = writes
      feed
    end

    # While any are left, the reader has had input ready for every read since
    # the flood started.
    def writes_left = @writes.size

    private

    def count
      @frames += 1
      @unread -= 1 if @unread.positive?
      @peak_requests = [@peak_requests, @probe.queued_requests].max
    end

    # Every earlier write has been read in full, so the socket holds this one
    # alone. Nothing here may wait in the reactor, which would let it run.
    def feed
      return unless @unread.zero? && (write = @writes.shift)

      sent = @peer.write_nonblock(write.bytes)
      raise "The peer's socket took #{sent} of #{write.bytes.bytesize} bytes" unless sent == write.bytes.bytesize

      await_arrival(sent)
      @unread = write.frames
    rescue StandardError => e
      @error ||= e
      raise
    end

    def await_arrival(size)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + ARRIVAL_SECONDS
      until (arrived = arrived_bytes(size)) == size
        raise "Only #{arrived} of #{size} bytes arrived" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        Thread.pass
      end
    end

    def arrived_bytes(size)
      peeked = @socket.recv_nonblock(size, Socket::MSG_PEEK, exception: false)
      peeked == :wait_readable ? 0 : peeked.bytesize
    end
  end

  # A Host whose session observes each HTTP/2 connection's reader, attached
  # before the reader starts.
  class ObservedHost < ConnectRPC::Async::Host
    class Session < ConnectRPC::Async::ServerSession
      def initialize(readers:, **)
        @readers = readers
        super(**)
      end

      private

      def setup_connection(resource, &)
        super.tap { @readers << FloodedReader.new(resource) }
      end
    end

    attr_reader :readers

    def initialize(**)
      @readers = []
      super
    end

    private

    def build_session(**) = Session.new(readers: @readers, **)
  end

  # A raw HTTP/2 client that has sent its preface. `prepare` returns a write
  # of `pieces` without sending it. Over TLS each piece is its own record, and
  # a TLS read returns at most one record.
  class Peer
    PREFACE = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n\0\0\0\4\0\0\0\0\0".b

    attr_reader :socket

    def initialize(port)
      @socket = TCPSocket.new("127.0.0.1", port)
      # The reader would otherwise wait for a delayed ACK in `feed`.
      @socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)
    end

    def connect(task, tls:)
      tls ? connect_tls(task) : @socket.write(PREFACE)
    end

    def prepare(pieces, frames)
      bytes = pieces
      if @tls
        stop_relays
        bytes = pieces.map { |piece| @tls.write(piece) && read_record }
      end
      Write.new(bytes.join, frames)
    end

    def close
      stop_relays
      [@socket, @wire, @near].compact.each(&:close)
    end

    private

    # The TLS client writes to a local socket pair, so its records can be
    # collected. Two tasks relay them to the server until the first `prepare`.
    def connect_tls(task)
      @near, @wire = UNIXSocket.pair
      @relays = [[@wire, @socket], [@socket, @wire]].map do |from, to|
        task.async(transient: true) { loop { to.write(from.readpartial(16_384)) } }
      end
      context = OpenSSL::SSL::SSLContext.new
      context.verify_mode = OpenSSL::SSL::VERIFY_NONE
      context.alpn_protocols = ["h2"]
      @tls = OpenSSL::SSL::SSLSocket.new(@near, context)
      @tls.sync = true
      @tls.hostname = "localhost"
      @tls.connect
      @tls.write(PREFACE)
    end

    # A record's header ends with the length of the rest of it.
    def read_record
      header = @wire.read(5)
      header + @wire.read(header.unpack1("@3n"))
    end

    def stop_relays
      @relays&.each(&:stop)
      @relays = nil
    end
  end

  def self.frame(type, flags, stream_id, payload = "")
    [payload.bytesize >> 16, payload.bytesize & 0xffff, type, flags, stream_id].pack("CnCCN") + payload
  end

  PRIORITY = 0x2
  HEADERS = 0x1
  RST_STREAM = 0x3
  END_STREAM_HEADERS = 0x5
  CANCEL = 0x8
  # :method POST, :scheme http, :path / from the HPACK static table, and
  # :authority "a" as a literal without indexing, so the decoder keeps no state.
  HEADER_BLOCK = [0x83, 0x86, 0x84, 0x01, 0x01, 0x61].pack("C*")
  # 2,000 copies of accept-encoding: gzip, deflate (static index 16), one byte
  # each: about 2 KiB on the wire and 120 KB of decoded header list. That is
  # over the server's 64 KiB header list limit, but the server still decodes
  # the whole block before it refuses the request, which takes it milliseconds.
  LARGE_BLOCK = HEADER_BLOCK + ([0x90].pack("C") * 2_000)
  # A frame of an unknown type, which the server reads in full and ignores, in
  # pieces of a few bytes.
  SPLIT_FRAME = frame(0xfa, 0, 0, "\0" * 2_000).scan(/.{1,4}/mn).freeze

  # Each flood's writes, as the pieces of each and the frames they hold. A
  # call on another connection takes about 9 of the reader's turns, and each
  # flood holds several times the input those take.
  FLOODS = {
    # Stream 1 depends on stream 0 with the default weight.
    priority: Array.new(16) { [[frame(PRIORITY, 0, 1, [0, 15].pack("NC")) * 512], 512] },
    rapid_reset: Array.new(16) do |write|
      pairs = Array.new(256) do |pair|
        stream_id = (((write * 256) + pair) * 2) + 1
        frame(HEADERS, END_STREAM_HEADERS, stream_id, HEADER_BLOCK) +
          frame(RST_STREAM, 0, stream_id, [CANCEL].pack("N"))
      end
      [[pairs.join], 512]
    end,
    large_headers: Array.new(50) { |index| [[frame(HEADERS, END_STREAM_HEADERS, (index * 2) + 1, LARGE_BLOCK)], 1] },
    split_frames: Array.new(50) { [SPLIT_FRAME, 1] }
  }.freeze

  # Starts the flood once the sibling connection has completed a call, and
  # yields the sibling's client and the flood's reader. With `tls`, both
  # connections use TLS.
  def with_flood(task, variant, tls: false, &)
    return with_ca { |ca_file| flood_host(task, variant, ca_file, &) } if tls

    flood_host(task, variant, nil, &)
  end

  def flood_host(task, variant, ca_file)
    host = ObservedHost.new(server: server, tls: ca_file && host_tls).start
    origin = ca_file ? "https://localhost:#{host.port}" : "http://127.0.0.1:#{host.port}"
    transport = ConnectRPC::Async::Transport.new(origin: origin, ca_file: ca_file)
    typed = client(transport, origin)
    expect(typed.echo(AsyncHelpers::MESSAGE.new(name: "warm")).message.name).to eq("warm")
    expect(host.readers.size).to eq(1)

    peer = Peer.new(host.port)
    peer.connect(task, tls: !ca_file.nil?)
    # The server has read the whole preface once the connection has a reader.
    wait_until(task, "the flood connection") { host.readers.size == 2 }
    reader = host.readers.last
    reader.flood(peer.socket, FLOODS.fetch(variant).map { |pieces, frames| peer.prepare(pieces, frames) })
    wait_until(task, "flood reads") { reader.frames.positive? }
    yield typed, reader
  ensure
    peer&.close
    transport&.close(grace: 0)
    host&.close(grace: 0)
  end

  # The call completes while the flood still has input for its reader, its
  # connection is still open and it is still being read. With the
  # header-list-pause change, the call can fit in one pause of that reader, so
  # its next read may come later.
  def expect_served_during_flood(typed, flood)
    read_before = flood.frames
    reply = typed.echo(AsyncHelpers::MESSAGE.new(name: "sibling"))
    raise flood.error if flood.error

    expect(flood.writes_left).to be_positive, "the call waited until the flood's input ended"
    expect(reply.message.name).to eq("sibling")
    if engine_change?("header-list-pause")
      wait_until(Async::Task.current, "the flood's next read") { flood.frames > read_before }
    end
    expect(flood.frames).to be > read_before
    expect(flood.connection).not_to be_closed
  end
end

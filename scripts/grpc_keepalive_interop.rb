# frozen_string_literal: true

# HTTP/2 keepalive interoperability with the pinned grpc-go peer (#69). `async`
# runs every case on h2c, TLS and mTLS concurrently; `falcon` runs the age
# drain and the BDP case through real Falcon workers. Assertions read frames
# recorded on the Ruby side of each connection and the Go peers' own checks,
# never elapsed time alone.

# Ruby 4.0's fiber scheduler reads the Go peers' stdout pipes through the
# experimental IO::Buffer; that warning is not about the code under test.
Warning[:experimental] = false

require "json"
require "open3"
require "tmpdir"
require "uri"
require_relative "h2_engine"

h2_engine = H2Engine.check!("#{ARGV.fetch(0, 'async')} gRPC keepalive interop", roles: %w[client server],
                                                                                host: ARGV.fetch(0, "async"))
require "connectrpc/async"
require "connectrpc/bindings/google_protobuf"
root = File.expand_path("..", __dir__)
$LOAD_PATH.unshift(File.join(root, "interop/grpc/ruby"), File.join(root, "spec/fixtures/generation/echo"))
require "peer_connect"
require "echo_connect"
require_relative "../gems/connectrpc-async/spec/support/helpers"
host_kind = ARGV.fetch(0, "async")
raise "Expected async or falcon" unless %w[async falcon].include?(host_kind)

module KeepaliveInterop
  PEER = Connectrpc::Grpcinterop::V1::Peer
  MESSAGE = Connectrpc::Grpcinterop::V1::Message
  BINDING = ConnectRPC::Bindings::GoogleProtobuf.new
  HEADS_UP = (2**31) - 1
  ENHANCE_YOUR_CALM = 0xb
  # grpc-go's BDP estimator PING payload (internal/transport/bdp_estimator.go).
  BDP_PING = [2, 4, 16, 16, 9, 14, 7, 7].pack("C*").unpack1("H*")
  # grpc-go client keepalive PINGs carry eight zero bytes (http2_client.go).
  KEEPALIVE_PING = "00" * 8
  INITIAL_WINDOW_SIZE = Protocol::HTTP2::Settings::INITIAL_WINDOW_SIZE
  TYPES = { Protocol::HTTP2::DataFrame::TYPE => "data", Protocol::HTTP2::HeadersFrame::TYPE => "headers",
            Protocol::HTTP2::PingFrame::TYPE => "ping", Protocol::HTTP2::GoawayFrame::TYPE => "goaway",
            Protocol::HTTP2::SettingsFrame::TYPE => "settings",
            Protocol::HTTP2::WindowUpdateFrame::TYPE => "window_update" }.freeze

  # One frame as the Ruby side of a connection read or wrote it. `at` is the
  # system-wide monotonic clock, so worker records compare with the parent's.
  # `settings` holds a non-ACK SETTINGS frame's values, `increment` a
  # WINDOW_UPDATE's and `length` a DATA frame's.
  Frame = Data.define(:connection, :local_port, :remote_port, :direction, :type, :stream, :flags, :payload,
                      :goaway, :settings, :increment, :length, :at) do
    def read? = direction == "read"
    def write? = direction == "write"
    def ping? = type == "ping" && flags.nobits?(1)
    def ack? = type == "ping" && flags.allbits?(1)
    def bdp? = type == "ping" && payload == BDP_PING
    def end_stream? = %w[data headers].include?(type) && flags.allbits?(1)
    def calm? = type == "goaway" && goaway[1] == ENHANCE_YOUR_CALM && goaway[2] == "too_many_pings"
    # SETTINGS_INITIAL_WINDOW_SIZE alone, as receive window growth sends it.
    def growth = settings&.map(&:first) == [INITIAL_WINDOW_SIZE] ? settings.first.last : nil
    def summary = [direction, type, stream, flags, payload, goaway, settings, increment, length].compact.join(" ")
  end

  # Records every frame through protocol-http2's framer, the layer every
  # client, Host and Falcon connection shares. Test instrumentation only.
  module FramerRecording
    def read_frame(...)
      frame = super
      KeepaliveInterop.record(self, "read", frame)
      frame
    end

    def write_frame(frame)
      result = super
      KeepaliveInterop.record(self, "write", frame)
      result
    end
  end

  class << self
    attr_accessor :sink

    # The longest run of consecutive `frames` each closer than `below`
    # seconds to the one before it, as [frames in the run, smallest gap].
    # PING enforcement strikes every PING in such a run after the first
    # unless a HEADERS or DATA write forgave it.
    def close_run(frames, below)
      gaps = frames.each_cons(2).map { |earlier, later| later.at - earlier.at }
      run = longest = gaps.empty? ? frames.size : 1
      gaps.each do |gap|
        run = gap < below ? run + 1 : 1
        longest = [longest, run].max
      end
      [longest, gaps.min]
    end

    def milliseconds(seconds) = seconds ? "#{(seconds * 1000).round(1)} ms" : "none"

    def record(framer, direction, frame)
      socket, local, remote = (@endpoints ||= ObjectSpace::WeakMap.new)[framer] ||= endpoints(framer)
      type = TYPES.fetch(frame.type, "other")
      payload = frame.unpack.unpack1("H*") if type == "ping"
      goaway = frame.unpack if type == "goaway"
      settings = frame.unpack if type == "settings" && !frame.acknowledgement?
      increment = frame.unpack if type == "window_update"
      length = frame.length if type == "data"
      sink.call(Frame.new(connection: "#{Process.pid}:#{socket}", local_port: local, remote_port: remote,
                          direction: direction, type: type, stream: frame.stream_id, flags: frame.flags,
                          payload: payload, goaway: goaway, settings: settings, increment: increment,
                          length: length, at: Process.clock_gettime(Process::CLOCK_MONOTONIC)))
    end

    # A socket whose peer left has none to tell.
    def ports(io)
      [io.local_address.ip_port, io.remote_address.ip_port]
    rescue StandardError
      [nil, nil]
    end

    # The socket, which identifies the connection, and its ports. The owned
    # engine reads and writes through a framer each, the second one on an
    # output of its own.
    def endpoints(framer)
      stream = framer.instance_variable_get(:@stream)
      io = stream.respond_to?(:io) ? stream.io : stream.instance_variable_get(:@io)
      io = io.to_io
      [io.object_id, *ports(io)]
    rescue StandardError
      [framer.object_id, nil, nil]
    end
  end

  # Frames from this process (and Falcon workers, through the event pipe),
  # with a notification for observation-driven waits.
  class Wire
    def initialize
      @frames = []
      @notification = Async::Notification.new
    end

    def <<(frame)
      @frames << frame
      signal
    end

    def signal = @notification.signal

    def frames(connection = nil, local_port: nil, remote_port: nil)
      @frames.select do |frame|
        (connection.nil? || frame.connection == connection) && (local_port.nil? || frame.local_port == local_port) &&
          (remote_port.nil? || frame.remote_port == remote_port)
      end
    end

    def connections(**) = frames(**).map(&:connection).uniq

    # Each keepalive PING written waits `time` after the latest frame read
    # before it. BDP PINGs follow DATA instead.
    def ping_gaps(connection)
      last_read = nil
      frames(connection).filter_map do |frame|
        last_read = frame.at if frame.read?
        frame.at - last_read if frame.write? && frame.ping? && !frame.bdp? && last_read
      end
    end

    # Returns the block's first truthy value. On timeout, reports the last
    # observed state: `state` or the most recent frames.
    def wait(description, within:, state: nil)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + within
      loop do
        result = yield
        return result if result

        remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        if remaining <= 0
          observed = state ? state.call : @frames.last(12).map(&:summary)
          raise "Timed out after #{within}s waiting for #{description}; last observed: #{observed.inspect}"
        end
        Async::Task.current.with_timeout(remaining) { @notification.wait }
      rescue Async::TimeoutError
        next
      end
    end
  end

  # A grpc-go keepalive command. It prints progress lines and waits for the
  # harness's lines on stdin; its stderr passes through.
  class GoPeer
    def initialize(label, *command)
      @label = label
      @input, @output, @process = Open3.popen2(*command)
      @lines = []
    end

    def read(within:)
      line = Async::Task.current.with_timeout(within) { @output.gets }
      raise "#{@label}: grpc-go exited; output #{@lines.inspect}" unless line

      note(line)
    rescue Async::TimeoutError
      raise "#{@label}: no grpc-go output within #{within}s; output #{@lines.inspect}"
    end

    def expect(expected, within:)
      line = read(within: within)
      raise "#{@label}: expected #{expected.inspect}, got #{line.inspect}" unless line == expected
    end

    def say(line)
      @input.puts(line)
      @input.flush
    end

    def finish(within:)
      @input.close unless @input.closed?
      status = Async::Task.current.with_timeout(within) do
        while (line = @output.gets)
          note(line)
        end
        @process.value
      end
      raise "#{@label}: grpc-go failed (#{status}); output #{@lines.inspect}" unless status.success?

      @lines
    rescue Async::TimeoutError
      raise "#{@label}: grpc-go did not exit within #{within}s; output #{@lines.inspect}"
    ensure
      kill
    end

    def kill
      return unless @process.alive?

      Process.kill("KILL", @process.pid)
      @process.join
    rescue Errno::ESRCH
      nil
    end

    private

    def note(line)
      line = line.chomp
      @lines << line
      puts "#{line} [#{@label}]" if line.start_with?("PASS")
      line
    end
  end

  def self.server
    ConnectRPC::Server.new(services: [PEER::SERVICE], binding: BINDING, protocol: :grpc,
                           handlers: PEER.handlers(
                             unary: ->(request, _context) { request },
                             server_stream: lambda { |request, writer, _context|
                               [request.value, "second", ""].each do |value|
                                 writer.send_message(MESSAGE.new(value: value, payload: request.payload))
                               end
                             },
                             client_stream: lambda { |reader, _context|
                               values = []
                               reader.each { |message| values << message.value } # rubocop:disable Style/MapIntoArray -- RequestReader has block-only each.
                               MESSAGE.new(value: values.join(","))
                             },
                             bidi: ->(duplex, _context) { duplex.each { |message| duplex.send_message(message) } }
                           ))
  end

  # Wire evidence shared by the Host and Falcon age-drain cases.
  module AgeDrain
    # Connection A carried the bidi through both drain GOAWAYs: request DATA
    # read and response DATA plus END_STREAM trailers written after the
    # cutoff. Connection B carried the next RPC.
    def self.verify(wire, port, label)
      first, second, = wire.connections(local_port: port)
      raise "#{label}: expected a second connection, saw #{[first, second].compact}" unless first && second

      frames = wire.frames(first)
      heads_up = frames.index { |frame| frame.write? && frame.type == "goaway" && frame.goaway[0] == HEADS_UP }
      cutoff = frames.index { |frame| frame.write? && frame.type == "goaway" && frame.goaway[0..1] == [1, 0] }
      unless heads_up && cutoff && cutoff > heads_up
        raise "#{label}: drain GOAWAY pair missing on A: #{frames.map(&:summary)}"
      end

      after = frames[(cutoff + 1)..]
      bidi = after.select { |frame| frame.stream == 1 }
      completed = bidi.any? { |frame| frame.read? && frame.type == "data" } &&
                  bidi.any? { |frame| frame.write? && frame.type == "data" } &&
                  bidi.any? { |frame| frame.write? && frame.type == "headers" && frame.end_stream? }
      raise "#{label}: bidi did not complete on A after GOAWAY: #{after.map(&:summary)}" unless completed

      next_rpc = wire.frames(second)
      unless next_rpc.any? { |frame| frame.read? && frame.type == "headers" } &&
             next_rpc.any? { |frame| frame.write? && frame.type == "headers" && frame.end_stream? }
        raise "#{label}: next RPC missing on B: #{next_rpc.map(&:summary)}"
      end

      "GOAWAY #{HEADS_UP} then 1 on A, bidi completed on A after them, next RPC on B"
    end

    # Drives a keepalive-age peer: the bidi is open, then continues only once
    # the server wrote the cutoff GOAWAY on its connection.
    def self.run(wire, peer, port, label)
      peer.expect("OPEN", within: 10)
      wire.wait("#{label} cutoff GOAWAY", within: 10) do
        first = wire.connections(local_port: port).first
        wire.frames(first).any? { |frame| frame.write? && frame.type == "goaway" && frame.goaway[0..1] == [1, 0] }
      end
      peer.say("drained")
      peer.finish(within: 15)
      verify(wire, port, label)
    ensure
      peer.kill
    end
  end

  # Wire evidence shared by the Host and Falcon BDP cases, from a grpc-go
  # default client's large uploads and downloads: its BDP PINGs are read and
  # acknowledged, the host's own BDP PINGs are written and acknowledged, and
  # the host grows its stream window with SETTINGS, never past the hosts'
  # default 1 MiB max_receive_window. The host writes no GOAWAY; the client's
  # only GOAWAY is the NO_ERROR one grpc-go sends when it closes.
  # At least four grpc-go BDP PINGs on one connection each follow the one
  # before within the Host's default min_time, so its enforcement had to
  # forgive them to avoid three strikes.
  module BDPEvidence
    MIN_TIME = ConnectRPC::Async::ServerKeepalive.new.min_time
    HOST_CEILING = 1_048_576

    def self.verify(wire, port, label)
      frames = wire.frames(local_port: port)
      runs = wire.connections(local_port: port).map do |connection|
        read = wire.frames(connection).select { |frame| frame.read? && frame.ping? && frame.bdp? }
        KeepaliveInterop.close_run(read, MIN_TIME)
      end
      run, gap = runs.max_by(&:first) || [0, nil]
      peer_pings = frames.count { |frame| frame.read? && frame.ping? && frame.bdp? }
      peer_acked = frames.count { |frame| frame.write? && frame.ack? && frame.bdp? }
      own_pings = frames.count { |frame| frame.write? && frame.ping? && frame.bdp? }
      own_acked = frames.count { |frame| frame.read? && frame.ack? && frame.bdp? }
      growth = frames.filter_map { |frame| frame.write? && frame.growth }
      goaways = frames.select { |frame| frame.type == "goaway" && (frame.write? || frame.goaway[1] != 0) }
      unless run >= 4 && peer_acked == peer_pings && own_pings.positive? && own_acked.positive? &&
             growth.any? { |window| window > 65_536 } && growth.max <= HOST_CEILING && goaways.empty?
        raise "#{label}: grpc-go BDP PINGs #{peer_pings}, acked #{peer_acked}, longest run on one connection " \
              "under #{MIN_TIME}s #{run} (min gap #{KeepaliveInterop.milliseconds(gap)}); host BDP PINGs " \
              "#{own_pings}, acked #{own_acked}; SETTINGS growth #{growth}; GOAWAY #{goaways.map(&:summary)}"
      end

      "#{peer_pings} grpc-go BDP PINGs acked, #{run} in a row on one connection each under #{MIN_TIME}s apart " \
        "(min gap #{KeepaliveInterop.milliseconds(gap)}); host wrote #{own_pings} BDP PINGs (#{own_acked} acked) " \
        "and grew its stream window #{growth.join(' -> ')}; no host or error GOAWAY"
    end
  end

  # One mode's peers, credentials and bidi helpers.
  class ModeCases
    def initialize(mode, binary:, fixtures:, helpers:, identities:, authority:, wire:)
      @mode = mode
      @binary = binary
      @fixtures = fixtures
      @helpers = helpers
      @identities = identities
      @authority = authority
      @wire = wire
    end

    def go(*command, origin: nil)
      GoPeer.new("#{@mode} #{command.first}", @binary, *command, *origin, @mode, @fixtures)
    end

    def origin(port) = "#{h2c? ? 'http' : 'https'}://127.0.0.1:#{port}"
    def h2c? = @mode == "h2c"

    def client_options
      return {} if h2c?

      options = { ca_file: File.join(@fixtures, "ca.pem") }
      options.merge!(@helpers.host_tls(@identities.fetch("client")).except(:client_ca)) if @mode == "mtls"
      options
    end

    def peer_client(origin, transport)
      core = ConnectRPC::Client.new(base_url: origin, binding: BINDING, transport: transport, protocol: :grpc)
      PEER::Client.new(client: core)
    end

    def echo(duplex, value)
      duplex.send_message(MESSAGE.new(value: value))
      reply = duplex.receive
      raise "#{@mode}: bidi echo #{value.inspect} got #{reply&.value.inspect}" unless reply&.value == value
    end

    def finish_bidi(duplex)
      duplex.close_send
      raise "#{@mode}: bidi EOF" unless duplex.receive.nil?
    end
  end

  # The Ruby client's BDP case, part of ClientCases.
  module ClientBDP
    # The Ruby Transport's BDP PINGs against grpc-go's enforcement (MinTime
    # 1s, a strike for any closer PING not forgiven by a server HEADERS or
    # DATA write). Each BDP PING follows DATA read from the server, which
    # forgives it. At least four BDP PINGs in a row, each under 1s after the
    # one before, would reach grpc-go's third strike without that
    # forgiveness. Starting at a 64 KiB stream window, three 1 MiB messages
    # give the estimator room to grow it; DATA past 64 KiB between two stream
    # WINDOW_UPDATEs shows grpc-go sending into the grown window. The client
    # reads nothing until then, so it returns no stream credit and only the
    # SETTINGS growth can grant those bytes, however fast either side runs.
    def bdp_client(origin, port)
      seen = @wire.connections(remote_port: port)
      transport = ConnectRPC::Async::Transport.new(origin: origin, stream_receive_window: 65_536, **client_options)
      payload = "\xA5".b * (1 << 20)
      replies = []
      peer_client(origin, transport).server_stream(MESSAGE.new(value: "bdp", payload: payload)) do |reader|
        connection = new_connection(port, seen)
        spent = -> { credit_spent(@wire.frames(connection)) }
        @wire.wait("#{@mode} grpc-go DATA past 64 KiB in the grown stream window", within: 10, state: spent) do
          spent.call > 65_536
        end
        reader.each { |message| replies << message }
      end
      unless replies.map(&:value) == ["bdp", "second", ""] && replies.all? { |reply| reply.payload == payload }
        raise "#{@mode}: BDP server stream replies #{replies.map(&:value)}"
      end

      connection = new_connection(port, seen)
      frames = @wire.frames(connection)
      bdp_pings = frames.select { |frame| frame.write? && frame.ping? && frame.bdp? }
      pings = bdp_pings.size
      run, gap = KeepaliveInterop.close_run(bdp_pings, 1)
      acked = frames.count { |frame| frame.read? && frame.ack? && frame.bdp? }
      growth = frames.filter_map { |frame| frame.write? && frame.growth }
      spent = credit_spent(frames)
      goaways = frames.select { |frame| frame.read? && frame.type == "goaway" }
      connections = @wire.connections(remote_port: port) - seen
      unless pings >= 4 && run >= 4 && acked.positive? && growth.any? { |window| window > 65_536 } &&
             spent > 65_536 && goaways.empty? && connections == [connection]
        raise "#{@mode}: Ruby BDP PINGs #{pings}, longest run under 1s #{run} (min gap " \
              "#{KeepaliveInterop.milliseconds(gap)}), acked #{acked}, SETTINGS growth #{growth}, most DATA " \
              "between stream WINDOW_UPDATEs #{spent}, GOAWAY #{goaways.map(&:summary)}, connections #{connections}"
      end

      puts "PASS Ruby Transport BDP -> grpc-go MinTime 1s #{@mode}: #{pings} BDP PINGs (#{acked} acked), #{run} " \
           "in a row each under 1s apart (min gap #{KeepaliveInterop.milliseconds(gap)}), stream window grown " \
           "#{growth.join(' -> ')}, #{spent} DATA bytes between stream WINDOW_UPDATEs, no GOAWAY, 3 MiB server " \
           "stream on one connection"
    ensure
      transport&.close(grace: 0)
    end

    # The most DATA read on one stream between WINDOW_UPDATEs the Ruby side
    # wrote for it: at most the stream window at the time.
    def credit_spent(frames)
      since = Hash.new(0)
      most = 0
      frames.each do |frame|
        next if frame.stream.zero?

        if frame.read? && frame.type == "data"
          since[frame.stream] += frame.length
          most = [most, since[frame.stream]].max
        elsif frame.write? && frame.type == "window_update"
          since[frame.stream] = 0
        end
      end
      most
    end
  end

  # The Ruby client against a grpc-go server.
  class ClientCases < ModeCases
    include ClientBDP

    # Ruby client keepalive against grpc-go enforcement (MinTime 1s, no PINGs
    # without streams), compliant and over-eager, on one Go server.
    def ruby_client
      server = go("keepalive-serve")
      origin = server.read(within: 10)
      port = URI(origin).port
      compliant_client(origin, port)
      eager_client(origin, port)
      bdp_client(origin, port)
    ensure
      server&.finish(within: 10)
    end

    def keepalive_transport(origin, time, events)
      policy = ConnectRPC::Async::ConnectionPolicy.new(keepalive: ConnectRPC::Async::Keepalive.new(time: time))
      observer = lambda do |event|
        events << event
        @wire.signal
      end
      ConnectRPC::Async::Transport.new(origin: origin, connection_policy: policy, connection_observer: observer,
                                       **client_options)
    end

    def new_connection(port, seen, except: nil)
      @wire.wait("#{@mode} client connection to #{port}", within: 5) do
        (@wire.connections(remote_port: port) - seen - [except]).first
      end
    end

    # The quiet bidi outlives the strike threshold: grpc-go's fourth PING
    # would carry the third strike, so four ACKs followed by an echo on the
    # same connection prove every PING was accepted.
    def compliant_client(origin, port)
      seen = @wire.connections(remote_port: port)
      events = []
      transport = keepalive_transport(origin, 1, events)
      connection = acks = nil
      peer_client(origin, transport).bidi do |duplex|
        echo(duplex, "first")
        connection = new_connection(port, seen)
        acks = @wire.wait("#{@mode} four keepalive PING ACKs", within: 20) do
          received = @wire.frames(connection).select { |frame| frame.read? && frame.ack? && !frame.bdp? }
          received if received.size >= 4
        end
        echo(duplex, "after-pings")
        finish_bidi(duplex)
      end
      connections = @wire.connections(remote_port: port) - seen
      goaways = @wire.frames(connection).select { |frame| frame.read? && frame.type == "goaway" }
      closed = events.select { |event| event.type == :connection_closed }
      unless connections == [connection] && goaways.empty? && closed.empty?
        raise "#{@mode}: compliant client moved connections #{connections}, GOAWAY #{goaways.map(&:summary)}, " \
              "closed #{closed}"
      end

      puts "PASS Ruby keepalive 1s -> grpc-go MinTime 1s #{@mode}: #{acks.size} PING ACKs on one quiet bidi " \
           "connection (min gap #{@wire.ping_gaps(connection).min.round(2)}s), no GOAWAY, then echo"
    ensure
      transport&.close(grace: 0)
    end

    # grpc-go answers 0.2s PINGs with GOAWAY too_many_pings; the next
    # connection waits at least twice as long between PINGs.
    def eager_client(origin, port)
      seen = @wire.connections(remote_port: port)
      events = []
      transport = keepalive_transport(origin, 0.2, events)
      client = peer_client(origin, transport)
      first = calmed_connection(client, port, seen)
      closed = @wire.wait("#{@mode} connection_closed event", within: 5, state: -> { events }) do
        events.find { |event| event.type == :connection_closed }
      end
      raise "#{@mode}: connection_closed outcome #{closed.outcome.inspect}" unless closed.outcome == :goaway

      second = nil
      client.bidi do |duplex|
        echo(duplex, "again")
        second = new_connection(port, seen, except: first)
        @wire.wait("#{@mode} two keepalive PINGs on the next connection", within: 5) do
          @wire.frames(second).count { |frame| frame.write? && frame.ping? && !frame.bdp? } >= 2
        end
        finish_bidi(duplex)
      end
      before = @wire.ping_gaps(first)
      after = @wire.ping_gaps(second)
      raise "#{@mode}: PING gaps not doubled: #{before} -> #{after}" unless after.size >= 2 && after.min >= 0.4

      puts "PASS Ruby keepalive 0.2s -> grpc-go #{@mode}: GOAWAY ENHANCE_YOUR_CALM too_many_pings, " \
           "connection_closed :goaway, next connection PING gaps #{after.map { |gap| gap.round(2) }} " \
           "(was #{before.map { |gap| gap.round(2) }})"
    ensure
      transport&.close(grace: 0)
    end

    def calmed_connection(client, port, seen)
      connection = nil
      begin
        client.bidi do |duplex|
          echo(duplex, "first")
          connection = new_connection(port, seen)
          duplex.receive
          raise "#{@mode}: over-eager bidi was not ended"
        end
      rescue ConnectRPC::Error => e
        raise "#{@mode}: over-eager bidi failed with #{e.code}" unless e.code == "unavailable"
      end
      goaway = @wire.frames(connection).find { |frame| frame.read? && frame.type == "goaway" }
      raise "#{@mode}: expected GOAWAY too_many_pings, got #{goaway&.summary.inspect}" unless goaway&.calm?

      connection
    end
  end

  # grpc-go clients and a raw framer against Ruby hosts.
  class HostCases < ModeCases
    def host(keepalive)
      tls = @helpers.host_tls(@identities.fetch("server"), anchors: @mode == "mtls" ? [@authority] : nil) unless h2c?
      ConnectRPC::Async::Host.new(server: KeepaliveInterop.server, tls: tls, keepalive: keepalive).start
    end

    # grpc-go's documented example client keepalive (10s/1s/permit) against
    # the default ServerKeepalive. grpc-go raises any client Time below 10s to
    # 10s, so this case waits on real wall-clock PINGs at that external
    # minimum: four PINGs take about 40 seconds.
    def documented_client
      host = host(ConnectRPC::Async::ServerKeepalive.new)
      client = go("keepalive-client", origin: origin(host.port))
      client.expect("READY", within: 10)
      observed = -> { received_pings(host.port) }
      pings = @wire.wait("#{@mode} four grpc-go keepalive PINGs", within: 60, state: -> { observed.call.map(&:at) }) do
        received = observed.call
        received if received.size >= 4
      end
      client.say("continue")
      client.finish(within: 15)
      frames = @wire.frames(local_port: host.port)
      acks = frames.count { |frame| frame.write? && frame.ack? && frame.payload == KEEPALIVE_PING }
      acked = acks >= pings.size
      goaways = frames.select { |frame| frame.write? && frame.type == "goaway" }
      connections = @wire.connections(local_port: host.port)
      unless connections.size == 1 && acked && goaways.empty?
        raise "#{@mode}: documented client connections #{connections}, acked #{acked}, GOAWAY " \
              "#{goaways.map(&:summary)}"
      end

      gaps = pings.each_cons(2).map { |earlier, later| (later.at - earlier.at).round(1) }
      puts "PASS grpc-go keepalive 10s/1s/permit -> Host default #{@mode}: #{pings.size} keepalive PINGs acked " \
           "(gaps #{gaps}s), one connection, no GOAWAY, then unary"
    ensure
      client&.kill
      host&.close(grace: 0)
    end

    def received_pings(port)
      @wire.frames(local_port: port).select { |frame| frame.read? && frame.ping? && frame.payload == KEEPALIVE_PING }
    end

    def flood
      host = host(ConnectRPC::Async::ServerKeepalive.new)
      go("keepalive-flood", origin: origin(host.port)).finish(within: 15)
      calm = @wire.frames(local_port: host.port).select { |frame| frame.write? && frame.calm? }
      raise "#{@mode}: Host did not record GOAWAY too_many_pings" unless calm.size == 1

      puts "PASS Host default #{@mode}: raw framer flood answered with GOAWAY #{calm.first.goaway.inspect}"
    ensure
      host&.close(grace: 0)
    end

    def bdp
      host = host(ConnectRPC::Async::ServerKeepalive.new)
      go("keepalive-bdp", origin: origin(host.port)).finish(within: 75)
      puts "PASS grpc-go default client <-> Host default #{@mode}: " \
           "#{BDPEvidence.verify(@wire, host.port, "#{@mode} Host")}"
    ensure
      host&.close(grace: 0)
    end

    def age_drain
      host = host(ConnectRPC::Async::ServerKeepalive.new(max_connection_age: 1))
      evidence = AgeDrain.run(@wire, go("keepalive-age", origin: origin(host.port)), host.port,
                              "#{@mode} Host")
      puts "PASS Host max_connection_age 1s #{@mode}: #{evidence}"
    ensure
      host&.close(grace: 0)
    end
  end

  # The `async` and `falcon` entry points.
  module Run
    # Every mode and case at once: unloaded, the documented client's 40 seconds
    # of PINGs bound the wall time. The first failure stops the rest.
    def self.async(wire, **)
      barrier = Async::Barrier.new
      %w[h2c tls mtls].each do |mode|
        client = ClientCases.new(mode, wire: wire, **)
        host = HostCases.new(mode, wire: wire, **)
        barrier.async { client.ruby_client }
        %i[documented_client flood bdp age_drain].each { |name| barrier.async { host.public_send(name) } }
      end
      barrier.wait
    ensure
      barrier.stop
    end

    # The age drain and the BDP case through two real Falcon workers over
    # TLS, one cluster each: the BDP case uses the default ServerKeepalive, so
    # no age drain splits its connection. Worker frames reach this process as
    # single-write JSON events on each cluster's worker event pipe.
    def self.falcon(wire, binary:, fixtures:, helpers:, identities:, **)
      require "connectrpc/falcon"
      require_relative "../gems/connectrpc-falcon/spec/support/process_cluster"
      age = { keepalive: ConnectRPC::Async::ServerKeepalive.new(max_connection_age: 1) }
      falcon_cluster(wire, helpers, identities, age) do |host, port|
        peer = GoPeer.new("tls keepalive-age", binary, "keepalive-age", "https://127.0.0.1:#{port}", "tls", fixtures)
        evidence = AgeDrain.run(wire, peer, port, "tls Falcon")
        workers = stop_falcon(wire, host, port)
        puts "PASS Falcon max_connection_age 1s tls: #{evidence} (worker pids #{workers.join(', ')})"
      end
      falcon_cluster(wire, helpers, identities, {}) do |host, port|
        GoPeer.new("tls keepalive-bdp", binary, "keepalive-bdp", "https://127.0.0.1:#{port}", "tls", fixtures)
              .finish(within: 75)
        evidence = BDPEvidence.verify(wire, port, "tls Falcon")
        workers = stop_falcon(wire, host, port)
        puts "PASS grpc-go default client <-> Falcon default tls: #{evidence} (worker pids #{workers.join(', ')})"
      end
    end

    def self.falcon_cluster(wire, helpers, identities, options)
      reader, writer = IO.pipe
      writer = FalconProcessFixtures::FalconEventWriter.new(writer)
      writer.sync = true
      KeepaliveInterop.sink = ->(frame) { writer.puts(JSON.generate(kind: "frame", **frame.to_h)) }
      configuration = falcon_configuration(writer, helpers, identities, options)
      host = FalconProcessFixtures::FalconProcessCluster.new(configuration, reader, writer)
      host.event(:running, count: 2)
      pids = host.events.select { |event| event.fetch("kind") == "running" }.map { |event| event.fetch("pid") }
      raise "Real Falcon workers missing" unless pids.uniq.size == 2 && !pids.include?(Process.pid)

      pump = Async::Task.current.async { pump_events(reader, host, wire) }
      yield host, host.service.port
    ensure
      pump&.stop
      host&.close
    end

    # Stops the workers, checks they released every request and connection,
    # and returns the worker pids that served `port`.
    def self.stop_falcon(wire, host, port)
      host.stop
      closed = wire.wait("Falcon workers closed", within: 10) do
        found = host.events.select { |event| event.fetch("kind") == "closed" }
        found if found.size >= 2
      end
      raise "Falcon leaked owned requests/connections" unless closed.all? do |event|
        event.values_at("requests", "connections") == [0, 0]
      end

      wire.connections(local_port: port).map { |connection| connection.split(":").first }.uniq
    end

    def self.falcon_configuration(writer, helpers, identities, options)
      tls = helpers.host_tls(identities.fetch("server"))
      Async::Service::Configuration.build do
        service "grpc-keepalive" do
          include ConnectRPC::Falcon::Environment
          include FalconProcessFixtures::FalconWorkerObservation

          url "https://127.0.0.1:0"
          count 2
          health_check_timeout nil
          events writer
          connectrpc_server { KeepaliveInterop.server }
          tls tls
          server_options options
        end
      end
    end

    def self.pump_events(reader, host, wire)
      while (line = reader.gets)
        event = JSON.parse(line)
        if event.fetch("kind") == "frame"
          wire << Frame.new(**event.except("kind").transform_keys(&:to_sym))
        else
          host.events << event
          wire.signal
        end
      end
    end
  end
end

helpers = Object.new.extend(AsyncHelpers)
# A separate binary: async:verify may build the shared peer concurrently.
binary = File.join(root, "vendor/grpc/peer-keepalive")
system("go", "mod", "verify", chdir: File.join(root, "interop/grpc"), exception: true)
system("go", "build", "-mod=readonly", "-o", binary, ".", chdir: File.join(root, "interop/grpc"), exception: true)
Protocol::HTTP2::Framer.prepend(KeepaliveInterop::FramerRecording)
started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
Dir.mktmpdir("grpc-keepalive-", File.join(root, "vendor/grpc")) do |fixtures|
  ca = helpers.credentials(1, "grpc peer CA", authority: true)
  identities = { "server" => helpers.credentials(101, "localhost", issuer: ca, usage: "serverAuth"),
                 "client" => helpers.credentials(201, "client", issuer: ca, usage: "clientAuth") }
  File.write(File.join(fixtures, "ca.pem"), ca.first.to_pem)
  identities.each do |name, (certificate, key)|
    File.write(File.join(fixtures, "#{name}.pem"), certificate.to_pem)
    File.write(File.join(fixtures, "#{name}.key"), key.private_to_pem)
  end
  wire = KeepaliveInterop::Wire.new
  KeepaliveInterop.sink = ->(frame) { wire << frame }
  options = { binary: binary, fixtures: fixtures, helpers: helpers, identities: identities, authority: ca }
  Sync do |task|
    task.with_timeout(150) { KeepaliveInterop::Run.public_send(host_kind, wire, **options) }
  end
end
elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
puts format("Keepalive interop (%<kind>s) finished in %<seconds>.1fs", kind: host_kind, seconds: elapsed)
h2_engine.confirm!

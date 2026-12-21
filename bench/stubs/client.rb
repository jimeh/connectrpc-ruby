# frozen_string_literal: true

# A stub client for spec/bench_harness_spec.rb, run as
# `ruby bench/stubs/client.rb client|first_call`. It drives the real
# ClientSide (or FirstCall) runtime with a TCP adapter that speaks
# bench/stubs/server.rb's line protocol, applies Check.wire to each raw
# response, reports each call's local port unless told not to, and plants
# client faults. It loads the dependency-free core library so its failures
# are the ConnectRPC::Error values real transports raise.
require "json"
require "socket"
require_relative "../../lib/connectrpc"
require_relative "../lib/check"
require_relative "../lib/control"
require_relative "../lib/first_call"
require_relative "../lib/pattern"
require_relative "../lib/side"
require_relative "fault"

module Bench
  module Stubs
    # Plants (config "plant"): reject_every (each Nth call per worker is
    # rejected at once, before any connection), reconnect_in_window (a pooled
    # worker opens a new connection when the window starts), reuse (a
    # per-call worker keeps its connection), preopened (a per-call worker
    # dials its next connection before its call starts), swap (workers 1 and
    # 2 exchange the connections they dialed for overlapping calls),
    # fail_before_call (building the client raises), version_drift (first
    # call 2 reports another gem version) and truncated_calls (the call
    # records end mid-record), no_calls (the call records are empty), and,
    # as the Go driver's plants do, corrupt_request (the request payload's
    # last byte flipped), gzip_request (the request declares gzip) and
    # extra_dial (the first window call of a per-call worker dials a second,
    # unused connection). "report_ports" => false hides each call's local
    # port, as a Ruby client's server-side evidence does; "send_encoding"
    # configures what the adapter reports sending; "steps_path" receives the
    # first call's load and build brackets. With "dials_path" the adapter
    # records its dials as the Go driver does (each per-call dial naming its
    # call) and reports the port of the connection a call actually used, as
    # the driver's GotConn hook does. "h2_engine" is reported as the
    # process's HTTP/2 engines.
    # A failed call's error with the local port it used, which the Go
    # driver also records for failed calls.
    class CallError < ConnectRPC::Error
      attr_reader :local_port

      def initialize(code, message, local_port)
        @local_port = local_port
        super(code, message)
      end
    end

    class Adapter
      attr_reader :admission_budget

      def load(config)
        started = Bench.now
        @config = config
        @plant = config["plant"]
        @admission_budget = config["admission_budget"]
        @steps = {}
        step_delay
        @steps["load"] = [started, Bench.now]
        facts = { "stub" => "client" }
        facts["gems"] = { "stub-drift" => "2.0" } if @plant == "version_drift" && config["call_id"] == 2
        facts["h2_engine"] = config["h2_engine"] if config.key?("h2_engine")
        facts
      end

      def build(config)
        started = Bench.now
        raise "planted failure while building the client" if @plant == "fail_before_call"

        step_delay
        @steps["build"] = [started, Bench.now]
        File.write(config["steps_path"], JSON.generate(@steps)) if config["steps_path"]

        host, port = config.fetch("origin").delete_prefix("stub://").split(":")
        @address = [host, Integer(port)]
        @pooled = config.fetch("connections", "pooled") == "pooled"
        @protocol = config.fetch("protocol", "connect")
        @messages = Integer(config.fetch("messages", 1))
        @window_start = nil
        @swap = Queue.new
        @dials = config["dials_path"] && []
        @dial_lock = Mutex.new
      end

      def schedule_hint(window_start) = @window_start = window_start

      def call(id, buffer, timeout_s:, expiry_ns:)
        sequence = id & 0xffff_ffff
        if (every = @config["reject_every"]) && (sequence % Integer(every)).zero?
          raise ConnectRPC::Error.new(:unavailable, Check::ADMISSION_FULL)
        end

        socket, dialed = connection(id)
        # The socket's budget comes from the absolute expiry at the call.
        socket.timeout = expiry_ns ? [(expiry_ns - Bench.now) / 1e9, 1e-6].max : timeout_s
        socket.write("#{id} #{buffer.bytesize}#{' gzip' if @plant == 'gzip_request'}\n")
        socket.write(@plant == "corrupt_request" ? corrupt(buffer) : buffer)
        payload = read_response(socket, id, buffer.bytesize)
        release(socket)
        [payload, @config.fetch("report_ports", true) ? dialed : 0]
      rescue IO::TimeoutError
        socket&.close
        Thread.current[:stub_socket] = nil
        raise CallError.new(:deadline_exceeded, "stub call timed out", @config.fetch("report_ports", true) ? dialed : 0)
      end

      def encodings
        { "send" => @config.fetch("send_encoding", "identity"), "accept" => ["identity"] }
      end

      def gauges = nil

      def close
        File.write(@config.fetch("dials_path"), JSON.generate(@dials)) if @dials
      end

      private

      def corrupt(buffer)
        copy = buffer.dup
        copy.setbyte(copy.bytesize - 1, copy.getbyte(-1) ^ 0xff)
        copy
      end

      # A known step in load or build ("step_delay_ms"), so the spec can
      # place the first-call boundary between the two.
      def step_delay
        delay = @config["step_delay_ms"]
        sleep(Float(delay) / 1000) if delay
      end

      # call: the call id a per-call dial is for, 0 for a pooled dial.
      def dial(call = 0)
        socket = TCPSocket.new(*@address)
        socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)
        if @dials
          dial = { "port" => socket.local_address.ip_port, "at" => Bench.now, "call" => call }
          @dial_lock.synchronize { @dials << dial.merge("id" => @dials.size + 1) }
        end
        socket
      end

      # [socket, the local port of the connection this call dialed or uses].
      def connection(id)
        current = Thread.current
        if @pooled
          if @plant == "reconnect_in_window" && !current[:stub_reconnected] && in_window?
            current[:stub_socket]&.close
            current[:stub_socket] = nil
            current[:stub_reconnected] = true
          end
          current[:stub_socket] ||= dial
          return [current[:stub_socket], current[:stub_socket].local_address.ip_port]
        end
        per_call(current, id)
      end

      def per_call(current, id)
        case @plant
        when "reuse"
          current[:stub_socket] ||= dial
          [current[:stub_socket], current[:stub_socket].local_address.ip_port]
        when "preopened"
          socket = current[:stub_next] || dial
          current[:stub_next] = dial
          [socket, socket.local_address.ip_port]
        when "swap"
          swap(id)
        else
          socket = dial(id)
          extra_dial(current, id)
          [socket, socket.local_address.ip_port]
        end
      end

      # The extra_dial plant: a second connection for the worker's first
      # window call, closed unused.
      def extra_dial(current, id)
        return unless @plant == "extra_dial" && in_window? && !current[:stub_extra]

        current[:stub_extra] = true
        dial(id).close
      end

      # Workers 1 and 2 each dial, then carry their first window call on the
      # other's connection while reporting their own dial (or, recording
      # dials, the port they used).
      def swap(id)
        socket = dial(id)
        port = socket.local_address.ip_port
        worker = id >> 32
        return [socket, port] unless in_window? && [1, 2].include?(worker) && !Thread.current[:stub_swapped]

        Thread.current[:stub_swapped] = true
        @swap << [worker, socket]
        other = nil
        until other
          candidate = @swap.pop
          if candidate.first == worker
            @swap << candidate
            Thread.pass
          else
            other = candidate.last
          end
        end
        [other, @dials ? other.local_address.ip_port : port]
      end

      def in_window? = @window_start && Bench.now >= @window_start

      def release(socket)
        return if @pooled || %w[reuse].include?(@plant)

        socket.close
      end

      def read_response(socket, id, size)
        head = socket.gets or raise ConnectRPC::Error.new(:unavailable, "connection closed")
        status, encoding, trailer, count = head.split
        messages = Array.new(Integer(count)) do
          length = Integer(socket.gets)
          socket.read(length)
        end
        failure = Check.wire(protocol: @protocol == "grpc" ? "grpc" : "connect", http_status: Integer(status),
                             encoding: encoding, trailer: trailer == "-" ? nil : trailer)
        raise ConnectRPC::Error.new(:internal, failure) if failure
        return messages.first if @messages == 1

        failure = Check.stream(Pattern.new(size), id, @messages, messages)
        raise ConnectRPC::Error.new(:internal, failure) if failure

        messages.first
      end
    end

    # Hands the window's start to the adapter, which plants faults by phase,
    # and plants truncated call records.
    class Side < ClientSide
      private

      def schedule(schedule)
        @adapter.schedule_hint(schedule.window_start)
        super
      end

      def write_records(data)
        data = data.byteslice(0, data.bytesize - 1) if @config["plant"] == "truncated_calls"
        data = "".b if @config["plant"] == "no_calls"
        super
      end
    end
  end
end

control = Bench::Stubs::FaultyControl.new(Bench::Control.attach)
case ARGV.fetch(0)
when "client" then Bench::Stubs::Side.new(Bench::Stubs::Adapter.new, control: control).run
when "first_call" then Bench::FirstCall.run(Bench::Stubs::Adapter.new, control: control)
else abort "usage: client.rb client|first_call"
end

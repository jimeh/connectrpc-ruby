# frozen_string_literal: true

module Fuzz
  # The CONNECT reply head target (docs/plans/fuzzing.md D3 item 9): the
  # whole-buffer head model, the scripted proxy socket and the generators the
  # NetHTTP, Async and hyper properties share. hyper's Rust property
  # (gems/connectrpc-hyper/ext/connectrpc_hyper/src/conn/proxy/fuzz.rs) ports
  # the same model and reads the same corpus file,
  # spec/fixtures/fuzz/connect_head.jsonl, where each reader has its own
  # property.
  #
  # A case's config holds the reader's mode ("strict" rejects bytes queued
  # after a 200 head, "h2c" leaves them), the head cap (max_head), the
  # CONNECT target and credentials, and a write schedule (writes). Its input
  # is the proxy's reply and its chunks the arrival schedule (Arrival).
  module ConnectHead
    TARGET = "connect_head"
    READERS = %w[net_http async hyper].freeze
    PROPERTIES = READERS.to_h { |reader| [reader, "#{TARGET}.#{reader}"] }.freeze
    # Every reader peeks or reads at most this much at once, less when the
    # room left under the cap is smaller.
    WINDOW = 16_384
    MAX_HEAD = 10 * 1024 * 1024
    CREDENTIALS = %w[user pass].freeze
    # The fixed phrases a reader may fail with, by result.
    RESULTS = { "proxy tunnel failed" => "failed", "proxy authentication failed" => "auth",
                "proxy tunnel refused" => "refused", "proxy tunnel timed out" => "timeout" }.freeze
    TOKEN = "!#$%&'*+-.^_`|~0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".b.freeze

    module_function

    def property(reader) = PROPERTIES.fetch(reader)

    # The CONNECT request every reader writes before reading the reply: the
    # authority in request-target and Host, IPv6 literals bracketed, and Basic
    # Proxy-Authorization when the proxy has credentials.
    def request(config)
      host = config.fetch("host")
      authority = host.include?(":") ? "[#{host}]:#{config.fetch('port')}" : "#{host}:#{config.fetch('port')}"
      head = "CONNECT #{authority} HTTP/1.1\r\nHost: #{authority}\r\n"
      head << "Proxy-Authorization: Basic #{[CREDENTIALS.join(':')].pack('m0')}\r\n" if config["auth"]
      "#{head}\r\n".b
    end

    def model(kase, reader) = Model.outcome(kase, reader)
    def head_end(input) = Model.terminator(input)&.last

    # The whole-buffer head model (docs/plans/fuzzing.md D2): the head
    # language the three readers share, and what each reader observes of it
    # under a case's arrival schedule.
    module Model
      module_function

      # The head ends at the first \r?\n\r?\n. Returns [start, end] of that
      # terminator, or nil. Every terminator holds an LF, so candidates are
      # visited LF by LF, in order.
      def terminator(bytes)
        at = -1
        while (at = bytes.index("\n", at + 1))
          start = at.positive? && bytes.getbyte(at - 1) == 13 ? at - 1 : at
          return [start, at + 3] if bytes.getbyte(at + 1) == 13 && bytes.getbyte(at + 2) == 10
          return [start, at + 2] if bytes.getbyte(at + 1) == 10
        end
        nil
      end

      # The head's lines: split at LF, each dropping the CR of a CRLF ending.
      # The last line has no ending of its own, since the terminator took it,
      # so a CR left there is bare. hyper drops it anyway (conn.rs
      # check_status strips one trailing CR from every line); the Ruby readers
      # keep it, so a status-only head ending in a bare CR fails there (D3
      # item 9).
      def lines(head, reader)
        lines = head.split("\n", -1)
        lines.each_with_index.map do |line, index|
          last = index == lines.size - 1
          !last || reader == "hyper" ? line.delete_suffix("\r") : line
        end
      end

      # HTTP/1.0 or HTTP/1.1, a space, a three-digit code, then nothing or a
      # space and a reason without CR or LF. Returns the code.
      def status(line)
        return unless line.start_with?("HTTP/1.0 ", "HTTP/1.1 ")

        code = line.byteslice(9, 3).to_s
        code if digits?(code) && reason?(line.byteslice(12..).to_s)
      end

      def digits?(code) = code.bytesize == 3 && code.each_byte.all? { |byte| byte.between?(48, 57) }
      def reason?(rest) = rest.empty? || (rest.start_with?(" ") && !rest.include?("\r") && !rest.include?("\n"))

      # A field line is checked only for a token and a colon.
      def field?(line)
        name = line.each_byte.take_while { |byte| TOKEN.include?(byte.chr) }.size
        name.positive? && line.getbyte(name) == 58
      end

      # The status class of a complete head, before surplus.
      def classify(head, reader)
        first, *rest = lines(head, reader)
        code = status(first.to_s)
        return "failed" unless code && rest.all? { |line| field?(line) }
        return "auth" if code == "407"

        code == "200" ? "ok" : "refused"
      end

      # The reads a reader makes: each returns the arrival piece in front,
      # clipped to the window (16 KiB or the room left under the cap), and
      # bytes it leaves stay in front for the next read. Waits do not change
      # them. Returns [offset, size] per read until the cap or the input
      # ends.
      def reads(input, chunks, max_head)
        offset = 0
        Arrival.pieces(input.bytesize, chunks).each_with_object([]) do |piece, reads|
          while piece.positive? && offset < max_head
            size = [piece, WINDOW, max_head - offset].min
            reads << [offset, size]
            offset += size
            piece -= size
          end
        end
      end

      # The expected outcome for a reader. The reads never reach past the
      # cap, so the head ends at the first terminator within the input's first
      # max_head bytes, and the read that returns its last byte decides.
      # Without one the reply fails after consuming every byte up to the cap
      # or the end of input.
      def outcome(kase, reader)
        max_head = kase.config.fetch("max_head")
        ending = terminator(kase.input.byteslice(0, max_head))
        consumed = 0
        reads(kase.input, kase.chunks, max_head).each do |offset, size|
          consumed = offset + size
          return decide(kase, reader, ending, consumed) if ending && consumed >= ending.last
        end
        { "result" => "failed", "consumed" => consumed }
      end

      # The status class first, then, for a 200 in strict mode, whether the
      # deciding read returned bytes past the end. Async and hyper consume
      # exactly through the end; NetHTTP consumes every byte it read.
      def decide(kase, reader, ending, consumed)
        start, stop = ending
        result = classify(kase.input.byteslice(0, start), reader)
        result = "failed" if result == "ok" && kase.config.fetch("mode") == "strict" && consumed > stop
        { "result" => result, "consumed" => reader == "net_http" ? consumed : stop }
      end
    end

    # The arrival schedule: chunk entry n > 0 delivers the next n bytes (fewer
    # at the end) as one piece, and 0 is a wait, a read that would block once.
    # Once the list runs out, the last positive entry repeats, or the rest
    # arrives as one piece when there is none. An empty list delivers the
    # input as one piece. hyper's Rust property uses the same schedule.
    module Arrival
      module_function

      # [:wait] or [:piece, size] events, in order.
      def events(size, chunks)
        left = size
        events = []
        chunks.each do |entry|
          if entry.zero?
            events << [:wait]
          elsif left.positive?
            events << [:piece, [entry, left].min]
            left -= events.last[1]
          end
        end
        repeat = chunks.reverse.find(&:positive?) || left
        while left.positive?
          events << [:piece, [repeat, left].min]
          left -= events.last[1]
        end
        events
      end

      def pieces(size, chunks) = events(size, chunks).filter_map { |kind, bytes| bytes if kind == :piece }
    end

    # A proxy socket under a case's schedules. Reads and peeks return the
    # front piece clipped to the request and never more; a read consumes, a
    # peek does not, and a consuming read leaves the rest of the piece in
    # front, as TCP does. A scheduled wait makes one read or peek return
    # :wait_readable. Writes take at most the write schedule's next entry
    # (0 is :wait_writable; the list ends unlimited). After the input every
    # read is an end of input (nil). Progress is counted for the D4 budget:
    # a request above 16 KiB, peeks or consuming reads beyond the bytes plus
    # slack, a second end of input, a wait the schedule does not hold, or a
    # read or write retried after a :wait_* without waiting first raise Hang.
    class Socket
      attr_reader :consumed, :written, :peeks, :data_reads, :eof_reads, :waits

      def initialize(input, chunks:, writes: [], slack: 4)
        @input = input.b
        @events = Arrival.events(@input.bytesize, chunks)
        @writes = writes.dup
        @slack = slack
        @consumed = @peeks = @data_reads = @eof_reads = @waits = @write_waits = 0
        @pending_waits = @pending_write_waits = 0
        @written = +"".b
        @front = nil
        Thread.current[:fuzz_inputs]&.push(self)
      end

      # Async: recv_nonblock(length, Socket::MSG_PEEK or 0, exception: false).
      def recv_nonblock(length, flags = 0, exception: true)
        raise ArgumentError, "the scripted socket only answers exception: false" if exception

        take(length, consume: !flags.anybits?(::Socket::MSG_PEEK))
      end

      # NetHTTP: read_nonblock(length, exception: false).
      def read_nonblock(length, exception: true)
        raise ArgumentError, "the scripted socket only answers exception: false" if exception

        take(length, consume: true)
      end

      def write_nonblock(data, exception: true)
        raise ArgumentError, "the scripted socket only answers exception: false" if exception

        violate!("a write retried without wait_writable") if @pending_write_waits.positive?
        cap = @writes.shift
        if cap&.zero?
          @pending_write_waits += 1
          return :wait_writable
        end
        size = [data.bytesize, cap || data.bytesize].min
        violate!("a write took no bytes") unless size.positive?
        @written << data.byteslice(0, size)
        size
      end

      def wait_readable(_timeout = nil)
        @waits += 1
        violate!("wait_readable without a scheduled wait") unless @pending_waits.positive?
        @pending_waits -= 1
        self
      end

      def wait_writable(_timeout = nil)
        @write_waits += 1
        violate!("wait_writable without a scheduled wait") unless @pending_write_waits.positive?
        @pending_write_waits -= 1
        self
      end

      def progress
        "#{@peeks} peeks, #{@data_reads} consuming reads, #{@eof_reads} end of input, #{@waits} waits, " \
          "#{@consumed} of #{@input.bytesize} bytes consumed"
      end

      def verify!
        raise Failure.new("progress", @violation) if @violation
      end

      private

      def take(length, consume:)
        violate!("a read asked for #{length} bytes") unless length.between?(1, MAX_READ)
        violate!("a read retried without wait_readable") if @pending_waits.positive?
        advance
        return end_of_input unless @front
        return wait if @front == :wait

        count!(consume)
        bytes = @input.byteslice(@consumed, [@front, length].min)
        drop(bytes.bytesize) if consume
        bytes
      end

      def count!(consume)
        count = consume ? @data_reads += 1 : @peeks += 1
        kind = consume ? "reads" : "peeks"
        violate!("#{count} #{kind} for #{@input.bytesize} bytes") if count > @input.bytesize + @slack
      end

      def drop(size)
        @consumed += size
        @front -= size
        @front = nil if @front.zero?
      end

      # Moves to the next event once the front piece is gone.
      def advance
        return if @front

        kind, size = @events.shift
        @front = kind == :wait ? :wait : size
      end

      def wait
        @front = nil
        @pending_waits += 1
        :wait_readable
      end

      def end_of_input
        @eof_reads += 1
        violate!("#{@eof_reads} end-of-input reads") if @eof_reads > 1
        nil
      end

      def violate!(message)
        @violation ||= message
        raise Hang, message
      end
    end

    # Runs a reader's CONNECT exchange over a scripted socket and returns its
    # outcome: the result its failure's fixed phrase names (a crash for any
    # exception but the reader's failure class) and the bytes it consumed.
    # The request it wrote must be the model's.
    def observe(kase, failure, &)
      socket = Socket.new(kase.input, chunks: kase.chunks, writes: kase.config.fetch("writes"))
      result = decision(socket, failure, &)
      return result if result.is_a?(Hash) && result.key?("crash")

      socket.verify!
      check_request(kase, socket)
      { "result" => result, "consumed" => socket.consumed }
    end

    def decision(socket, failure)
      yield socket
      "ok"
    rescue StandardError => e
      return Fuzz.crash(e) unless e.instance_of?(failure)

      RESULTS.fetch(e.message) { |message| { "unknown" => Fuzz.text(message) } }
    end

    def check_request(kase, socket)
      expected = request(kase.config)
      return if socket.written == expected

      raise Failure.new("request", "wrote #{Fuzz.hex(socket.written, 200)}, expected #{Fuzz.hex(expected, 200)}")
    end

    # Replaces a reader's head cap constant for one case. A kill of the
    # case's thread (its deadline) is deferred while a swap is half done, so
    # the constant is never left unset; the reader itself stays killable.
    def with_cap(owner, name, value, &)
      original = owner.const_get(name)
      return yield if original == value

      Thread.handle_interrupt(Object => :never) do
        swap(owner, name, value)
        begin
          Thread.handle_interrupt(Object => :immediate, &)
        ensure
          swap(owner, name, original)
        end
      end
    end

    def swap(owner, name, value)
      owner.send(:remove_const, name)
      owner.const_set(name, value)
    end

    # Status lines that pass and fail the readers' check, with the classes
    # around the boundaries: versions, codes, reason bytes and spacing.
    STATUS_LINES = {
      success: ["HTTP/1.1 200", "HTTP/1.1 200 OK", "HTTP/1.0 200 Connection established", "HTTP/1.1 200 ",
                "HTTP/1.1 200 \t\x01\x7f\xff reason"],
      valid: ["HTTP/1.1 407 Proxy Authentication Required", "HTTP/1.1 403 Forbidden", "HTTP/1.1 502",
              "HTTP/1.1 100 Continue", "HTTP/1.0 204", "HTTP/1.1 000", "HTTP/1.1 999 x", "HTTP/1.0 407"],
      invalid: ["HTTP/1.2 200 OK", "HTTP/2 200", "http/1.1 200", "HTTP/1.1  200", "HTTP/1.1 20", "HTTP/1.1 2000",
                "HTTP/1.1 200x", "HTTP/1.1\t200", "", " HTTP/1.1 200", "HTTP/1.1 2O0", "HTTP/1.1 200 a\rb",
                "HTTP/1.1", "HTTP/1.1 "]
    }.freeze

    FIELDS = {
      valid: ["Proxy-Agent: p", "X-a:b", "Content-Length: 0", "#{TOKEN}: v", "X: \x00\xff\x7f", "Via:", "X:  a \r b"],
      invalid: ["no colon", ": empty name", "X y: v", " folded", "\tfolded", "X(y): v", "\xC3\xA9: v", "\r"]
    }.freeze

    module Generate
      module_function

      def gen = Fuzz::Gen

      def config(rng, reader, input_size)
        mode = reader == "net_http" ? "strict" : gen.pick(rng, %w[strict strict h2c])
        { "mode" => mode, "host" => gen.pick(rng, ["proxy.test", "127.0.0.1", "::1", "origin.example"]),
          "port" => gen.pick(rng, [443, 8443, 50_051]), "auth" => gen.chance?(rng, 0.3),
          "writes" => writes(rng), "max_head" => max_head(rng, input_size) }
      end

      def writes(rng)
        return [] if gen.chance?(rng, 0.6)

        Array.new(rng.rand(1..6)) { gen.pick(rng, [0, 1, rng.rand(1..20), rng.rand(1..200)]) }
      end

      # Mostly the real cap; otherwise one at or near where the head ends, so
      # the room left under it, not 16 KiB, bounds the last read.
      def max_head(rng, input_size)
        return MAX_HEAD if gen.chance?(rng, 0.75)

        size = [input_size, 1].max
        [gen.pick(rng, [1, 2, 4, 16, rng.rand(1..size), size - 1, size, size + 1, WINDOW, WINDOW + 1]), 1].max
      end

      def status(rng) = gen.pick(rng, STATUS_LINES.fetch(gen.weighted(rng, { success: 11, valid: 5, invalid: 4 }))).b
      def field(rng) = gen.pick(rng, FIELDS.fetch(gen.chance?(rng, 0.92) ? :valid : :invalid)).b

      # CRLF, a bare LF, or a bare CR before CRLF.
      def ending(rng) = gen.weighted(rng, { "\r\n" => 6, "\n" => 4, "\r\r\n" => 1 }).b

      # A head of a status line and fields, each with its own line ending,
      # then the blank line; sometimes padded so that it ends near the 16 KiB
      # window, mutated, or cut short.
      def head(rng)
        head = status(rng) + ending(rng)
        rng.rand(0..3).times { head << field(rng) << ending(rng) }
        head << "X-Pad: #{'p' * padding(rng, head.bytesize)}\r\n" if gen.chance?(rng, 0.12)
        head << gen.pick(rng, ["\r\n", "\n"])
        head = gen.mutate(rng, head) if gen.chance?(rng, 0.1)
        # A mutation can leave nothing to cut.
        head = head.byteslice(0, rng.rand(head.bytesize)) if gen.chance?(rng, 0.06) && !head.empty?
        head
      end

      def padding(rng, size) = [WINDOW - size - 11 + rng.rand(-4..4), 0].max

      # What follows the head: nothing, an h2c server's SETTINGS, stray bytes
      # or another head, and sometimes more than a window.
      def surplus(rng)
        case gen.weighted(rng, { none: 8, settings: 2, bytes: 2, head: 1, large: 1 })
        when :none then +"".b
        when :settings then "\x00\x00\x06\x04\x00\x00\x00\x00\x00\x00\x03\x00\x00\x00\x64".b
        when :bytes then rng.bytes(rng.rand(1..40))
        when :head then "HTTP/1.1 200 OK\r\n\r\n".b
        else rng.bytes(rng.rand(1..(WINDOW + 64)))
        end
      end

      # An arrival schedule: whole, one byte at a time, split around the
      # head's end (so its terminator straddles pieces), small or large
      # pieces, with waits between some of them.
      def chunks(rng, input)
        stop = ConnectHead.head_end(input)
        styles = { whole: 2, ones: input.bytesize <= 2048 ? 2 : 0, around: stop ? 4 : 0, small: 3, large: 2 }
        list = schedule(rng, gen.weighted(rng, styles), stop)
        list.flat_map { |entry| gen.chance?(rng, 0.1) ? [0, entry] : [entry] }
      end

      def schedule(rng, style, stop)
        case style
        when :whole then []
        when :ones then [1]
        when :around then around(rng, stop)
        when :small then Array.new(rng.rand(1..24)) { rng.rand(1..9) }
        else Array.new(rng.rand(1..4)) { gen.pick(rng, [WINDOW - 1, WINDOW, WINDOW + 1, rng.rand(1..40_000)]) }
        end
      end

      # A piece boundary 0 to 4 bytes before the head's end, then pieces of
      # 1 to 4 bytes, or the rest at once.
      def around(rng, stop)
        first = [stop - rng.rand(0..4), 1].max
        rest = gen.chance?(rng, 0.5) ? [rng.rand(1..4)] : [WINDOW + 64]
        [first, *rest]
      end

      def case(rng, reader)
        input = head(rng) + surplus(rng)
        Case.new(config: config(rng, reader, ConnectHead.head_end(input) || input.bytesize), input: input,
                 chunks: chunks(rng, input))
      end
    end
  end
end

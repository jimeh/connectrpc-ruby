# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # Frames in and out of one socket. Internal.
    #
    # Reading and writing use a Framer each. io-stream flushes its output before
    # it reads from the socket, and would wait there for a writer that the peer
    # blocks. Its output stays empty here, because ours has its own buffer, so a
    # blocked write never stops the reader.
    class Transport
      # What a failed read or write of the socket raises.
      ERRORS = [IOError, SystemCallError, ::OpenSSL::SSL::SSLError].freeze

      # Collects what is written until `flush` gives it to the socket in one write.
      class Output
        def initialize(io)
          @io = io
          @buffer = String.new
        end

        def write(string) = @buffer.append_as_bytes(string)

        def flush
          @io.write(@buffer)
        ensure
          @buffer.clear
        end
      end

      def initialize(io)
        @input = ::IO::Stream(io)
        @io = @input.io
        # io-stream does this for the raw socket only. An SSLSocket would keep
        # up to 16 KiB, and a flushed frame has to be in the kernel.
        @io.sync = true
        @reader = ::Protocol::HTTP2::Framer.new(@input)
        @writer = ::Protocol::HTTP2::Framer.new(Output.new(@io))
        @cut = false
      end

      # The client's preface, or nil if nothing came.
      def read_preface = @input.eof? ? nil : @reader.read_connection_preface

      # The next frame, or nil at the end of the input. The Framer does not say
      # whether it ended between two frames or within one. io-stream also
      # reports some failed TLS reads as the end.
      def read_frame(maximum) = @input.eof? ? nil : @reader.read_frame(maximum)

      # Reads bytes and drops them. Returns nil at the end.
      def discard = @input.read_partial

      # Writes a frame, or an Array of them, at once.
      def write(frame)
        done = false
        frame.is_a?(Array) ? frame.each { |one| @writer.write_frame(one) } : @writer.write_frame(frame)
        @writer.flush
        done = true
      ensure
        # Part of the frame may be on the wire, so nothing can follow it.
        @cut = true unless done
      end

      # Ends both directions at once, and so wakes whoever reads or writes.
      # Closing the descriptor instead would not wake them on Ruby 3.4, and on
      # Ruby 4 would raise into them later, wherever they are by then.
      def shutdown
        raw.shutdown(::Socket::SHUT_RDWR) if raw.respond_to?(:shutdown) && !raw.closed?
      rescue IOError, SystemCallError
        nil
      end

      # Closes the socket, which nothing may be reading or writing. Never waits:
      # a TLS socket repeats a write that was cut, and that fails at once on a
      # socket that is shut down.
      def close
        shutdown if @cut
        @io.close
      rescue *ERRORS
        nil
      ensure
        # A TLS socket without `sync_close` leaves it open.
        raw.close unless raw.closed?
      end

      # [bytes the peer acknowledged, bytes not sent yet] of a TCP socket on
      # Linux, or nil. The offsets are those of tcpi_bytes_acked (Linux 4.1) and
      # tcpi_notsent_bytes (4.6) in struct tcp_info, which older kernels return
      # shorter. Other systems that have TCP_INFO lay it out differently.
      def progress
        return unless LINUX && raw.respond_to?(:getsockopt)

        info = raw.getsockopt(::Socket::IPPROTO_TCP, ::Socket::TCP_INFO).data
        [info.unpack1("Q", offset: 120), info.unpack1("L", offset: 144)] if info.bytesize >= 148
      rescue IOError, SystemCallError
        nil
      end

      LINUX = RUBY_PLATFORM.include?("linux") && defined?(::Socket::TCP_INFO)
      private_constant :LINUX, :Output

      private

      def raw = @io.to_io
    end
  end
end

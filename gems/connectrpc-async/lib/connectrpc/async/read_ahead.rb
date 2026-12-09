# frozen_string_literal: true

module ConnectRPC
  module Async
    module Internal
      # Reads ahead of an io-stream parser on the stream's own socket, as Go's
      # net/http background read does, so a host can see EOF or a transport
      # error while a handler runs. Bytes it reads are appended to the
      # stream's read buffer, which every parser read consumes first, with no
      # yield between the read and the append. A reader stopped at its wait
      # therefore never takes a byte the parser needs. `@read_buffer` is the
      # only io-stream internal this touches, which is why connectrpc-async
      # patch-pins io-stream and UpstreamContract checks it at require.
      module ReadAhead
        SIZE = 16_384

        # One nonblocking read. Returns :data once bytes are buffered,
        # :wait_readable or :wait_writable when the read must first wait for
        # that event (a TLS read can need to write), and nil at EOF, which a
        # TCP FIN or a TLS close_notify reads as. Raises the read's error.
        def self.read(stream, size = SIZE)
          result = stream.io.read_nonblock(size, exception: false)
          return result unless result.is_a?(String)

          buffer = stream.instance_variable_get(:@read_buffer)
          if buffer.frozen?
            stream.instance_variable_set(:@read_buffer, buffer + result)
          else
            buffer << result
          end
          :data
        end

        # Waits for `event` on the stream's socket, the TCP socket under TLS.
        # A socket timeout is passed explicitly, so an expired wait returns
        # nil instead of raising IO::TimeoutError, and the caller can wait
        # again. Returns a truthy value once the event arrived.
        def self.wait(stream, event)
          io = stream.io.to_io
          event == :wait_writable ? io.wait_writable(io.timeout) : io.wait_readable(io.timeout)
        end
      end
    end
  end
end

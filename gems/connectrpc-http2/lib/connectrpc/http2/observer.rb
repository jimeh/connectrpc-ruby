# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # What a connection reports as it happens. Override the methods you need. A
    # later version may add events, which is why this is a class.
    #
    # The methods must not yield, sleep or do IO. They may call any method that
    # does not yield. Strings are frozen copies. An exception fails the
    # connection with INTERNAL_ERROR.
    class Observer
      # Every whole frame the peer sent, before it is applied. `type` is the
      # number of RFC 9113 section 6. `length` is the payload's, without
      # CONTINUATION frames. HEADERS are reported once their block is decoded, and
      # perhaps not at all if the connection ends meanwhile.
      def frame_received(type, stream_id, length); end

      # Every whole RST_STREAM frame the peer sent, right after `frame_received`
      # and before it is applied, also for a stream that is closed or was never
      # open. ServerStream#on_reset reports only what a stream still sees.
      def reset_received(stream_id, code); end

      # The peer's PING. The connection answers it.
      def ping_received(payload); end

      # The answer to a PING from `ping`, from `drain`, or from the engine itself
      # when Limits#receive_window_limit lets the windows grow.
      def ping_acknowledged(payload); end

      def goaway_received(last_stream_id, code, debug); end

      # `admit` took this stream, and `accept` will return it.
      def stream_opened(stream); end

      # A frame of `stream` is about to be written, for which the caller holds
      # the write guard. Each of the frames that share a write is reported, before
      # the first is written. Resets and window updates are not reported.
      def stream_writing(stream, type, length); end

      # A `write` on `stream` is about to wait for flow-control credit. Called once
      # for each wait, so again if another write took the credit first.
      def credit_waiting(stream); end

      # `stream_count` fell, to this number.
      def capacity_changed(stream_count); end

      # The connection ended, with its ConnectionError or nil. Called exactly
      # once, after every other event.
      def ended(error); end
    end
  end
end

# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # A snapshot of what is known about how a stream ended.
    #
    # - `result`: nil until decided, then one of
    #   - `:complete`: the response's END_STREAM was received (client) or
    #     committed (server). In a CONNECT tunnel, both directions ended.
    #   - `:peer_reset`, `:local_reset`: an RST_STREAM came first.
    #   - `:refused`: the server refused the request with REFUSED_STREAM, or
    #     with a GOAWAY whose last stream id is lower.
    #   - `:unsent`: the client's request head was never committed.
    #   - `:connection_lost`: the connection ended first, or writing the
    #     request head failed partway.
    # - `code`: the code of the RST_STREAM that decided the result, or nil.
    # - `error`: the error that decided the result, or the failed write of one
    #   of the stream's frames.
    # - `early?`: the response ended before the request did.
    # - `headers_received?`: any response HEADERS arrived: interim, malformed,
    #   or after a refusal.
    # - `end_written?`, `reset_written?`: our END_STREAM, our RST_STREAM,
    #   reached the transport.
    Outcome = Data.define(:result, :code, :error, :early?, :headers_received?, :end_written?, :reset_written?) do
      # Proof under RFC 9113 section 8.7 that the server did not process the
      # request. It can turn false, when a contradictory HEADERS arrives, but
      # never true again.
      def unprocessed? = %i[refused unsent].include?(result) && !headers_received?
    end
  end
end

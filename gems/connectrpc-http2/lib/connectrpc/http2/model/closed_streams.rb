# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    module Model
      # How one stream id closed, shared by its Stream and ClosedStreams.
      class Closing
        # `:reset` (by us, or refused by the peer's GOAWAY), `:peer_reset`,
        # `:complete` or `:skipped`.
        attr_reader :how

        def initialize(how)
          @how = how
          @peer_reset = how == :peer_reset
          @answered = false
          @queued = 0
        end

        # How many queued frames become obsolete if the peer resets the stream.
        attr_accessor :queued

        # Whether the peer's own RST_STREAM arrived.
        def peer_reset? = @peer_reset

        # A completed stream that the peer then resets counts as reset by it.
        # One that we reset first stays ours.
        def peer_reset!
          @peer_reset = true
          @how = :peer_reset if @how == :complete
        end

        # A rejected request that had ended, once its reply is decided.
        def complete! = @how = :complete

        # True the first time.
        def answer? = !@answered && (@answered = true)
      end

      # What the connection remembers about ids the peer may still use after
      # they closed, and what it does with their frames. Both memories hold at
      # most `limit` entries; the oldest is forgotten first. Ids that queued
      # frames depend on are held besides, so the control queue bounds those.
      class ClosedStreams
        # What a frame on a closed id does, by how the id closed, and by role
        # where the roles differ. Only clients can skip ids.
        #
        # RFC 9113 section 5.1 allows a connection error for any frame the peer
        # sent after its own END_STREAM or RST_STREAM. As Go's implementations do,
        # spare the connection's other streams in these cases:
        #
        # - DATA after a client's reset. Some clients send it, because their
        #   writers outrun the reset. Answering it as section 6.1 asks departs
        #   from section 6.4.
        # - Late HEADERS and DATA from a server.
        # - Anything but HEADERS on a skipped id.
        #
        # - `:drop`: nothing more. HEADERS are always decoded first, and DATA
        #   always charged to the connection window and credited back.
        # - `:answer`: one RST_STREAM(STREAM_CLOSED) per id, otherwise `:drop`.
        # - `:stream_closed`, `:protocol_error`: that connection error.
        #
        # Only our own reset can cross a frame the peer sent in good faith. A
        # forgotten id may be one of those.
        RULES = {
          reset: { headers: :drop, data: :drop, window_update: :drop, rst_stream: :drop },
          peer_reset: { headers: { server: :stream_closed, client: :drop }, data: { server: :answer, client: :drop },
                        window_update: :drop, rst_stream: :drop },
          complete: { headers: { server: :stream_closed, client: :drop }, data: { server: :answer, client: :drop },
                      window_update: :drop, rst_stream: :drop },
          skipped: { headers: :protocol_error, data: :answer, window_update: :drop, rst_stream: :drop },
          forgotten: { headers: :drop, data: :drop, window_update: :drop, rst_stream: :drop }
        }.freeze

        # `closing` is nil for a forgotten id.
        def self.rule(role, closing, frame)
          rule = RULES.fetch(closing&.how || :forgotten).fetch(frame)
          rule.is_a?(Hash) ? rule.fetch(role) : rule
        end

        def initialize
          @closed = {}
          @held = {}
          @skipped = []
        end

        def add(id, closing, limit)
          @closed[id] = closing
          @closed.shift while @closed.size > limit
        end

        # A queued frame depends on how `id` closed, until `let_go`.
        def hold(id, closing)
          closing.queued += 1
          @held[id] = closing
        end

        def let_go(id)
          @held.delete(id) if (@held.fetch(id).queued -= 1).zero?
        end

        def held? = !@held.empty?

        # The peer opened a stream above the ids `first` to `last`, which
        # closes them (RFC 9113 section 5.1.1).
        def skip(first, last, limit)
          return if first > last

          @skipped << (first..last)
          @skipped.shift while @skipped.size > limit
        end

        # The Closing of `id`, or nil when it is forgotten.
        def fetch(id)
          @closed[id] || @held[id] || (Closing.new(:skipped) if @skipped.any? { |range| range.cover?(id) })
        end

        # Whether to answer DATA on `id`: once while it is remembered. An
        # answered id that was skipped gets an entry to say so. If that drops
        # out before the range does, the next DATA is answered again.
        def answer?(id, closing, limit)
          return false unless closing.answer?

          add(id, closing, limit) if closing.how == :skipped
          true
        end
      end
    end
  end
end

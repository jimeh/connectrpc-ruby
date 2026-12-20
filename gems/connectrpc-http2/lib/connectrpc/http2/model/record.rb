# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    module Model
      # The facts behind a stream's Outcome. The first decision stands, except
      # that a failed write of the request head replaces a peer reset that
      # came before any response HEADERS.
      class Record
        attr_reader :result
        attr_writer :headers_received, :head_written, :end_written, :reset_written

        def initialize
          @early = @headers_received = @head_written = @end_written = @reset_written = false
          # A peer reset that a failed head write still replaces.
          @provisional = @refused_by_goaway = false
          @frames = 0
        end

        # A frame of the stream was committed or queued, and then written or
        # dropped. `settle_frame` returns `settled?`.
        def add_frame = @frames += 1
        def settle_frame = (@frames -= 1).zero? # rubocop:disable Naming/PredicateMethod
        def settled? = @frames.zero?

        def decide(result, code: nil, error: nil)
          return if @result

          @result = result
          @code = code
          @error = error
        end

        def complete(early:)
          return if @result

          @early = early
          decide(:complete)
        end

        def peer_reset(result, code, error)
          return if @result

          @provisional = !@headers_received
          decide(result, code: code, error: error)
        end

        def refused_by_goaway(error)
          return if @result

          @refused_by_goaway = true
          decide(:refused, error: error)
        end

        # A request head that failed partway may or may not have been
        # processed, unless a GOAWAY already proved that it was not.
        def write_failed(error, request_head:)
          if request_head && !@head_written && (@result.nil? || @provisional)
            @result = :connection_lost
            @code = nil
            @error = error
          elsif @refused_by_goaway
            @error = error
          else
            @error ||= error
          end
        end

        def outcome
          Outcome.new(result: @result, code: @code, error: @error, early?: @early, headers_received?: @headers_received,
                      end_written?: @end_written, reset_written?: @reset_written)
        end
      end
    end
  end
end

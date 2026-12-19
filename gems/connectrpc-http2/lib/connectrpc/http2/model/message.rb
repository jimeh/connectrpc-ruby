# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    module Model
      # The message one side sends on a stream (RFC 9113 section 8.1): which
      # frames may come next, and whether the content matches its length.
      #
      # - `:head`: no final head yet; only a response has this phase.
      # - `:content`: DATA, then optional trailers.
      # - `:tunnel`: DATA only. A CONNECT request from its head on, and a 2xx
      #   response to one.
      # - `:done`: END_STREAM was applied.
      class Message
        # The message whose final head is `head`. `method` is the request's.
        def self.start(head, method = head.request_method)
          connect = method == "CONNECT"
          return new(:tunnel) if connect && (head.status.nil? || head.successful?)

          bodiless = head.status && (method == "HEAD" || head.bodiless?)
          new(:content, bodiless ? 0 : head.content_length)
        end

        attr_reader :phase

        def initialize(phase = :head, expected = nil)
          @phase = phase
          @expected = expected
          @size = 0
        end

        def done? = @phase == :done
        def streaming? = @phase == :content || @phase == :tunnel

        # Whether `bytes` more content, the last of it if `ended`, stays
        # within the content-length, or a bodiless response's zero.
        def accepts?(bytes, ended)
          return true unless @expected

          total = @size + bytes
          ended ? total == @expected : total <= @expected
        end

        def add(bytes) = @size += bytes
        def finish = @phase = :done
      end
    end
  end
end

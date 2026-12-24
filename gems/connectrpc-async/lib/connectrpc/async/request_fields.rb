# frozen_string_literal: true

module ConnectRPC
  module Async
    module Internal
      # RFC 9113 sections 8.2 and 8.3, applied to a complete decoded block.
      # Field values are octets. Like Go's httpguts, allow SP and HTAB at
      # either edge of ordinary values.
      module RequestFields
        NAME = /\A[!#$%&'*+.^_`|~0-9a-z-]+\z/
        TOKEN = /\A[!#$%&'*+.^_`|~0-9A-Za-z-]+\z/
        SCHEME = /\A[A-Za-z][A-Za-z0-9+.-]*\z/
        CONTROL = /[\x00-\x08\x0a-\x1f\x7f]/
        PSEUDOS = %w[:method :scheme :path :authority :protocol].freeze
        FORBIDDEN = %w[connection transfer-encoding keep-alive proxy-connection upgrade].freeze

        # Holds every 64-bit value.
        MAX_LENGTH_BYTES = 20

        def self.validate(fields, trailers: false)
          pseudo = {}
          regular = te = false
          length = nil
          fields.each do |name, value|
            return :invalid if CONTROL.match?(value.valid_encoding? ? value : value.b)

            if name.start_with?(":")
              return :invalid if trailers || regular || !PSEUDOS.include?(name) || pseudo.key?(name)

              pseudo[name] = value
              next
            end

            regular = true
            return :invalid unless name.ascii_only? && NAME.match?(name)
            return :invalid if FORBIDDEN.include?(name)

            case name
            when "te"
              return :invalid if trailers || te || !value.b.casecmp?("trailers")

              te = true
            when "content-length"
              return :invalid if trailers || length

              length = self.length(value) or return :invalid
            end
          end
          trailers ? :valid : request(pseudo)
        end

        # A content-length as Ruby's Integer reads it, or nil when it is no
        # length. Plain digits are decimal, which Integer alone reads as octal
        # after a leading zero. The size bounds the cost of the conversion.
        def self.length(value)
          return if value.bytesize > MAX_LENGTH_BYTES

          length = Integer(value, /\A\d+\z/.match?(value.b) ? 10 : 0, exception: false)
          length unless length&.negative?
        end

        def self.request(pseudo)
          method = pseudo[":method"]
          scheme = pseudo[":scheme"]
          path = pseudo[":path"]
          protocol = pseudo[":protocol"]
          return :invalid unless method && TOKEN.match?(method.b)

          if method == "CONNECT"
            return :invalid if pseudo[":authority"].to_s.empty?
            return :plain_connect unless protocol || scheme || path
            return :invalid unless protocol && TOKEN.match?(protocol.b)
          elsif protocol
            return :invalid
          end

          return :invalid unless scheme && SCHEME.match?(scheme.b) && !path.to_s.empty?

          :valid
        end
      end
    end
  end
end

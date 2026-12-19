# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # RFC 9113 sections 8.2 and 8.3, applied to a complete field block, received
    # or about to be sent. Started as a copy of connectrpc-async's
    # request_fields.rb (#366), which phase 5 of docs/plans/http2-engine.md
    # deletes, with response rules added and these requests rejected as well:
    # a content-length that is not plain digits, and an http or https :path
    # that is neither absolute nor the "*" of OPTIONS.
    #
    # Field values are octets. Like Go's httpguts, and unlike section 8.2.1,
    # allow SP and HTAB at either edge of an ordinary value.
    module Fields
      NAME = /\A[!#$%&'*+.^_`|~0-9a-z-]+\z/
      TOKEN = /\A[!#$%&'*+.^_`|~0-9A-Za-z-]+\z/
      SCHEME = /\A[A-Za-z][A-Za-z0-9+.-]*\z/
      STATUS = /\A[1-9][0-9]{2}\z/
      LENGTH = /\A[0-9]+\z/
      CONTROL = /[\x00-\x08\x0a-\x1f\x7f]/
      REQUEST = %w[:method :scheme :path :authority :protocol].freeze
      RESPONSE = %w[:status].freeze
      FORBIDDEN = %w[connection transfer-encoding keep-alive proxy-connection upgrade].freeze

      # What the message rules need from a valid head. `protocol` is set for an
      # extended CONNECT (RFC 8441), which is well formed but not supported.
      Head = Data.define(:method, :status, :content_length, :protocol) do
        def initialize(method: nil, status: nil, content_length: nil, protocol: nil) = super

        def connect? = method == "CONNECT"
        def interim? = !status.nil? && status < 200
        def successful? = !status.nil? && status.between?(200, 299)
        # RFC 9110 sections 15.3.5 and 15.4.5: a response that never has content.
        def bodiless? = [204, 304].include?(status)
      end

      # The Head of a request block, or nil when it is malformed.
      def self.request(fields)
        pseudo, length = scan(fields, REQUEST)
        return unless pseudo

        method = pseudo[":method"]
        protocol = pseudo[":protocol"]
        return unless method && TOKEN.match?(method.b) && target?(method, pseudo)

        Head.new(method: method, content_length: length, protocol: protocol)
      end

      # The Head of an interim or final response block, or nil when it is
      # malformed. HTTP/2 has no 101 (section 8.6).
      def self.response(fields)
        pseudo, length = scan(fields, RESPONSE)
        status = pseudo && pseudo[":status"]
        return unless status && STATUS.match?(status.b) && status != "101"

        Head.new(status: Integer(status, 10), content_length: length)
      end

      # Whether a trailer block is well formed.
      def self.trailers?(fields) = !scan(fields, [], trailers: true).nil?

      # The pseudo-header fields and the content-length, or nil when any field
      # is malformed.
      def self.scan(fields, pseudos, trailers: false)
        pseudo = {}
        regular = te = false
        length = nil
        fields.each do |name, value|
          return if CONTROL.match?(value.valid_encoding? ? value : value.b)

          if name.start_with?(":")
            return if regular || !pseudos.include?(name) || pseudo.key?(name)

            pseudo[name] = value
            next
          end

          regular = true
          return unless name.ascii_only? && NAME.match?(name)
          return if FORBIDDEN.include?(name)

          case name
          when "te"
            return if trailers || te || !value.b.casecmp?("trailers")

            te = true
          when "content-length"
            return if trailers || length || !LENGTH.match?(value.b)

            length = Integer(value, 10)
          end
        end
        [pseudo, length]
      end

      # Sections 8.3.1 and 8.5, and RFC 8441 section 4 for :protocol.
      def self.target?(method, pseudo)
        scheme, path, protocol = pseudo.values_at(":scheme", ":path", ":protocol")
        if method == "CONNECT"
          return false if pseudo[":authority"].to_s.empty?
          return !scheme && !path unless protocol
          return false unless TOKEN.match?(protocol.b)
        elsif protocol
          return false
        end

        !scheme.nil? && SCHEME.match?(scheme.b) && path?(method, scheme, path.to_s)
      end

      def self.path?(method, scheme, path)
        return !path.empty? unless scheme.casecmp?("http") || scheme.casecmp?("https")

        path.start_with?("/") || (path == "*" && method == "OPTIONS")
      end
      private_class_method :scan, :target?, :path?
    end
  end
end

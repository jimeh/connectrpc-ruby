# frozen_string_literal: true

module ConnectRPC
  module Async
    module Internal
      # The gRPC rules on an HTTP/2 field block that both server engines apply
      # before the block reaches the call.
      module GRPCFields
        # Whether the block, each field counted as RFC 9113 section 6.5.2
        # counts it, is over gRPC's field block limit.
        def self.oversized?(fields)
          size = fields.sum { |name, value| name.bytesize + value.bytesize + HeaderList::FIELD_OVERHEAD }
          size > GRPCProtocol::FIELD_LIMIT
        end

        # :grpc_web, :grpc or nil for a content-type value, compared as
        # opaque bytes, since a field value need not be valid UTF-8.
        def self.content_type(value)
          return if value.nil?

          type = value.b.downcase
          return :grpc_web if type.start_with?("application/grpc-web")

          :grpc if type.start_with?("application/grpc")
        end
      end
    end
  end
end

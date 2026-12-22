# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # A request head that a server connection will not deliver, for its `reject`
    # callback.
    #
    # - `reason`: `:malformed`, `:header_list_size` (over our limit) or
    #   `:extended_connect` (RFC 8441, which is not supported).
    # - `headers`: the fields as received, frozen. Over the header list limit,
    #   only those that fit.
    # - `content_type`: the first `content-type` value received, frozen, or nil.
    #   Over the header list limit it can be one that `headers` leaves out.
    Rejection = Data.define(:reason, :headers, :content_type)
  end
end

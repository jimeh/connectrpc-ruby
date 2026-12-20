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
    Rejection = Data.define(:reason, :headers)
  end
end

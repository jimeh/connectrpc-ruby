# frozen_string_literal: true

ConnectRPC::Server.new(services: [], binding: APIBinding.new).request_protocol(headers: {}, http_method: :GET)

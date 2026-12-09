# frozen_string_literal: true

ConnectRPC::Rack::PumaDisconnect.new(->(_env) { [204, {}, []] }, interval: "0.1")

# frozen_string_literal: true

require_relative "../../gems/connectrpc-http2/scripts/echo_server"
require_relative "suite"

_package, mode, directory = ARGV
server = EchoServer.new(tls: mode == "tls")
status = Sync do |task|
  serving = task.async { server.run.wait }
  H2SpecSuite.run(server.port, mode, directory)
ensure
  serving&.cancel
end
foreign = ConnectRPC.constants - [:HTTP2]
abort "Other ConnectRPC code was loaded: #{foreign}" unless foreign.empty?
gems = Gem.loaded_specs.values_at("protocol-http2", "protocol-hpack", "async")
warn "Backend gems: #{gems.map(&:full_name).join(', ')}"
H2SpecSuite.report(status)

# frozen_string_literal: true

require_relative "../../gems/connectrpc-http2/scripts/echo_server"
require_relative "suite"

# Case 6.3/2 sends a whole request, then a malformed PRIORITY on its stream in
# two more writes, and expects a reset. A stream that closed meanwhile ignores
# that frame. h2spec gives no sign that it is done writing, so only time can keep
# the stream open for it.
class H2SpecServer < EchoServer
  HOLD = 0.1

  private

  def answer(...)
    sleep(HOLD)
    super
  end
end

_package, mode, directory = ARGV
server = H2SpecServer.new(tls: mode == "tls")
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

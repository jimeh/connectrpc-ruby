# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require_relative "echo_server"
require_relative "support/readme"

# x/net's client against the echo server, over h2c and TLS, and against the
# README's server as it is written there.
package = File.dirname(__dir__)
source = File.join(package, "interop")
binary = File.expand_path("../../vendor/http2/interop-peer", package)
FileUtils.mkdir_p(File.dirname(binary))
[%w[go mod verify], %w[go vet .], ["go", "build", "-o", binary, "."]].each do |command|
  system(*command, chdir: source, exception: true)
end

Dir.mktmpdir("connectrpc-http2-interop-") do |directory|
  [false, true].each do |tls|
    Sync do |task|
      server = EchoServer.new(tls: tls)
      serving = task.async { server.run.wait }
      arguments = ["http#{'s' if tls}://127.0.0.1:#{server.port}"]
      if tls
        arguments << File.join(directory, "server.pem")
        File.write(arguments.last, server.certificate.to_pem)
      end
      system(binary, "echo", *arguments, exception: true)
    ensure
      serving&.cancel
    end
  end
  ReadmeServer.run(directory) { |port| system(binary, "readme", "http://127.0.0.1:#{port}", exception: true) }
end
puts "Independent x/net HTTP/2 client: h2c, TLS and the README's server passed on Ruby #{RUBY_VERSION}"

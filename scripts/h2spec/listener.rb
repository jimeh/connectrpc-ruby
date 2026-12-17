# frozen_string_literal: true

require "tmpdir"
require "connectrpc/async"
require "connectrpc/falcon" if ARGV.first == "falcon"
require "connectrpc/bindings/google_protobuf"
$LOAD_PATH.unshift(File.expand_path("../../spec/fixtures/generation/echo", __dir__))
require "echo_connect"
require_relative "../../gems/connectrpc-async/spec/support/helpers"

module H2SpecListener
  extend AsyncHelpers

  BODY = "HTTP/2 conformance response\n"
  HEADERS = { "content-type" => "text/plain" }.freeze

  def self.listen(package, tls, &)
    return falcon(tls, &) if package == "falcon"

    fallback = ->(_) { Protocol::HTTP::Response[200, HEADERS.dup, [BODY]] }
    host = ConnectRPC::Async::Host.new(server: server, tls: tls, fallback: fallback).start
    yield host.port
  ensure
    host&.close(grace: 0)
  end

  def self.falcon(tls)
    rack = ->(_) { [200, HEADERS.dup, [BODY]] }
    bound = ConnectRPC::Falcon::Endpoint.parse("#{tls ? 'https' : 'http'}://127.0.0.1:0").bound
    host = ConnectRPC::Falcon::Server.new(server: server, tls: tls, rack_app: rack, endpoint: bound)
    host.run
    yield bound.sockets.first.local_address.ip_port
  ensure
    close_falcon(host, bound)
  end

  def self.close_falcon(host, bound)
    host&.close(grace: 0)
  ensure
    bound&.close
  end

  def self.smoke(origin, ca_file = nil)
    transport = ConnectRPC::Async::Transport.new(origin: origin, ca_file: ca_file, proxy: nil)
    message = AsyncHelpers::MESSAGE.new(name: "h2spec")
    raise "Connect echo mismatch" unless client(transport, origin).echo(message, timeout: 5).message == message
  ensure
    transport&.close(grace: 0)
  end

  def self.run(package, mode, directory)
    identity = credentials(1, "localhost", usage: "serverAuth") if mode == "tls"
    listen(package, identity && host_tls(identity)) do |port|
      if identity
        with_ca(identity) { |ca| smoke("https://127.0.0.1:#{port}", ca) }
      else
        smoke("http://127.0.0.1:#{port}")
      end
      warn "Connect echo passed on 127.0.0.1:#{port}"
      suite(port, mode, directory)
    end
  end

  def self.suite(port, mode, directory)
    args = %W[h2spec --strict --timeout 2 -h 127.0.0.1 -p #{port} -P / -j #{directory}/junit.xml]
    args.push("-t", "-k") if mode == "tls"
    pid = Process.spawn(*args, out: "#{directory}/h2spec.log")
    Process.wait2(pid).last
  end
end

backends = Gem.loaded_specs.values_at("async-http", "protocol-http2", "protocol-http", "falcon")
warn "Backend gems: #{backends.compact.map(&:full_name).join(', ')}"
status = Sync { H2SpecListener.run(*ARGV) }
abort "h2spec: #{status}" unless [0, 1].include?(status.exitstatus)
puts status.exitstatus

# frozen_string_literal: true

# The bundle preflight (bench/lib/sides.rb): `ruby bench/ruby/preflight.rb
# PACKAGE`, run through the package's launcher exactly as its sides are.
# Bundler fails here on an incomplete bundle, and the package's require on
# a missing or mismatched build. It prints the HTTP/2 engine each role runs.
require "json"
require_relative "../lib/engine"
$LOAD_PATH.unshift(File.expand_path("../../interop/grpc/ruby", __dir__))
require "connectrpc"
require "connectrpc/bindings/google_protobuf"
require "peer_connect"
case ARGV.fetch(0)
when "core" then require "connectrpc/transports/net_http"
when "async" then require "connectrpc/async"
when "hyper" then require "connectrpc/hyper"
when "falcon"
  require "connectrpc/falcon"
  require "connectrpc/rack" # The falcon-h1-rack host's fallback.
else abort "unknown package #{ARGV[0]}"
end
puts "h2_engine #{JSON.generate(Bench::Engine.observed)}"

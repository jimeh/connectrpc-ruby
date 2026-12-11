# frozen_string_literal: true

require "connectrpc/async"
require "connectrpc/transports/net_http"
require_relative "../../../spec/support/fuzz"

# D3 item 9: the Async ProxyTunnel's CONNECT reply reader, driven through
# ProxyTunnel.establish over a scripted socket that peeks and consumes, against
# the head model in spec/support/fuzz/connect_head.rb. strict cases tunnel to
# a TLS origin and h2c cases to a cleartext HTTP/2 one. Core NetHTTP and hyper
# run the same model over the same corpus file.
#
# This file loads no spec_helper, so the Async fuzz campaign
# (scripts/fuzz_campaign_async.rb) runs it without SimpleCov.
RSpec.describe "Async CONNECT reply head properties", :fuzz do
  extend Fuzz::DSL

  head = Fuzz::ConnectHead
  internal = ConnectRPC::Async.const_get(:Internal)
  tunnel = internal::ProxyTunnel
  net_http = ConnectRPC::Transports::NetHTTP
  connection = net_http.const_get(:Connection)
  endpoint = Struct.new(:host, :port, :user, :password)
  Fuzz.elsewhere[head::TARGET].push(head.property("net_http"), head.property("hyper"))

  proxy = lambda do |config|
    endpoint.new("proxy.invalid", 3128, *(config["auth"] ? head::CREDENTIALS : [nil, nil]))
  end

  establish = lambda do |kase|
    config = kase.config
    head.with_cap(tunnel, :MAX_HEAD, config.fetch("max_head")) do
      head.observe(kase, internal::ProxyFailure) do |socket|
        tunnel.establish(socket, config.fetch("host"), config.fetch("port"), proxy.call(config),
                         tls: config.fetch("mode") == "strict")
      end
    end
  end

  # D2 item 3: once each reader matches the model, core NetHTTP's reader
  # must reach the same result for a strict case, where both observe the
  # same bytes: each read and peek ends where the arrival schedule and the
  # window put it.
  net_http_result = lambda do |kase|
    config = kase.config
    head.with_cap(net_http, :MAX_TUNNEL_HEAD, config.fetch("max_head")) do
      head.observe(kase, net_http::ProxyFailure) do |socket|
        http = connection.new(config.fetch("host"), config.fetch("port"), nil, nil, nil, nil)
        http.tunnel = proxy.call(config)
        http.send(:establish_tunnel, socket)
      end
    end["result"]
  end

  agree = lambda do |kase, observed|
    next unless kase.config.fetch("mode") == "strict"

    other = net_http_result.call(kase)
    next if other == observed["result"]

    raise Fuzz::Failure.new("readers", "NetHTTP's reader returned #{other.inspect}, Async's #{observed['result']}",
                            observed: observed)
  end

  property head.property("async"), target: head::TARGET, cases: 1500,
                                   generate: ->(rng) { head::Generate.case(rng, "async") },
                                   model: ->(kase) { head.model(kase, "async") },
                                   run: establish, invariant: agree,
                                   coverage: [0.15, ->(expected) { expected["result"] == "ok" }]

  it "caps the head at 10 MiB" do
    expect(tunnel::MAX_HEAD).to eq(head::MAX_HEAD)
  end
end

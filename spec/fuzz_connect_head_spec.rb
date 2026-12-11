# frozen_string_literal: true

require "connectrpc/transports/net_http"
require_relative "support/fuzz"

# D3 item 9: core NetHTTP's CONNECT reply reader, driven through
# establish_tunnel over a scripted socket against the head model in
# spec/support/fuzz/connect_head.rb. NetHTTP tunnels only to TLS origins, so
# every case is strict. The Async and hyper readers run the same model over
# the same corpus file in their own packages.
RSpec.describe "CONNECT reply head properties", :fuzz do
  extend Fuzz::DSL

  head = Fuzz::ConnectHead
  net_http = ConnectRPC::Transports::NetHTTP
  connection = net_http.const_get(:Connection)
  endpoint = Struct.new(:host, :port, :user, :password)
  Fuzz.elsewhere[head::TARGET].push(head.property("async"), head.property("hyper"))

  run = lambda do |kase|
    config = kase.config
    head.with_cap(net_http, :MAX_TUNNEL_HEAD, config.fetch("max_head")) do
      head.observe(kase, net_http::ProxyFailure) do |socket|
        http = connection.new(config.fetch("host"), config.fetch("port"), nil, nil, nil, nil)
        http.tunnel = endpoint.new("proxy.invalid", 3128, *(config["auth"] ? head::CREDENTIALS : [nil, nil]))
        http.send(:establish_tunnel, socket)
      end
    end
  end

  property head.property("net_http"), target: head::TARGET, cases: 1500,
                                      generate: ->(rng) { head::Generate.case(rng, "net_http") },
                                      model: ->(kase) { head.model(kase, "net_http") },
                                      run: run,
                                      coverage: [0.15, ->(expected) { expected["result"] == "ok" }]

  it "caps the head at 10 MiB" do
    expect(net_http.const_get(:MAX_TUNNEL_HEAD)).to eq(head::MAX_HEAD)
  end

  # D2 item 3: the readers are compared with each other only after each has
  # been checked against the model. Every case the corpus pins for one
  # reader it pins for the others that share its mode (NetHTTP is strict
  # only), with the same result, apart from the recorded bare-CR divergence.
  it "pins the same CONNECT cases with the same results for every reader" do
    rows = Fuzz.corpus(head::TARGET).reject { |row| row["pending"] }
    groups = rows.group_by { |row| JSON.generate(row.slice("config", "input", "chunks")) }
    problems = groups.flat_map do |_, members|
      mode = members.first.dig("config", "mode")
      readers = members.map { |row| row["property"].delete_prefix("#{head::TARGET}.") }
      wanted = (mode == "strict" ? head::READERS : head::READERS - ["net_http"]).sort
      lines = members.map { |row| row["line"] }.join(", ")
      issues = []
      issues << "#{lines} pin readers #{readers.sort} in #{mode} mode, not #{wanted.sort}" if readers.sort != wanted
      kase = Fuzz::Case.new(config: members.first["config"], input: [members.first["input"]].pack("H*").b,
                            chunks: members.first["chunks"])
      members.each do |row|
        reader = row["property"].delete_prefix("#{head::TARGET}.")
        expected = head.model(kase, reader)["result"]
        issues << "#{row['line']} pins #{row.dig('outcome', 'result')}, the model #{expected}" \
          unless row.dig("outcome", "result") == expected
      end
      results = members.to_h { |row| [row["property"], row.dig("outcome", "result")] }
      ruby = results.values_at(head.property("net_http"), head.property("async")).compact.uniq
      issues << "#{lines} pin different Ruby results #{ruby}" if ruby.size > 1
      issues
    end
    expect(problems).to eq([])
    expect(groups.size).to be >= 20
  end
end

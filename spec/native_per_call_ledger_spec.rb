# frozen_string_literal: true

require_relative "../conformance/native_per_call_ledger"

RSpec.describe Conformance::NativePerCallLedger do
  let(:name) do
    described_class::INVENTORIES.fetch("connect-identity").fetch("client").find do |test|
      test.end_with?("TLS:false/unary/cancel-after-close-send")
    end
  end
  let(:raw) do
    <<~LOG
      Computed 336 test case permutation(s) across 6 server configuration(s).
      Filtered tests to 1 test case permutation(s) across 1 server configuration(s).
      Running 1 tests with reference-server for server config #1 {HTTP_VERSION_2, PROTOCOL_CONNECT, TLS:false}...
      Sending request for #{JSON.generate(name)}...
      Received response for #{JSON.generate(name)}...
      Total cases: 1
      1 passed, 0 failed
    LOG
  end
  let(:closed) do
    { "event" => "native_closed_lifetime", "name" => name, "state" => "closed", "calls" => 0, "acquiring" => 0,
      "tasks_finished" => true, "streams_closed" => true, "resources_finished" => true,
      "lifetime_children_finished" => true, "released" => true, "raw_closed" => true, "inners" => 0, "paths" => [],
      "source_canceled" => true,
      "counts" => { "library" => { "entries" => 1, "exits" => 1 }, "transport" => { "entries" => 1, "exits" => 1 } } }
  end
  let(:transport_code) { "canceled" }
  let(:events) do
    %w[received responded completed native_call_started native_call_finished].map do |kind|
      { "event" => kind, "name" => name, "cancellation" => true }
    end + [{ "event" => "client_eof" }] + scope("library", 1, code: "canceled") +
      scope("transport", 2, code: transport_code) + [closed]
  end

  def scope(phase, id, code: nil)
    [{ "event" => "native_scope_enter", "pid" => 1, "id" => id, "phase" => phase, "name" => name,
       "thread" => "caller" },
     { "event" => "native_scope_exit", "pid" => 1, "id" => id, "phase" => phase, "name" => name, "code" => code,
       "cause" => nil }]
  end

  def parse = described_class.new(direction: "client", selected: name, path: "threaded").parse(raw, events, 0)

  it "accepts a call cancelled after it entered the transport and before any inner was built" do
    expect(parse).to include(executed: 1, passed: 1, failed: 0, accounting_valid: true)
  end

  it "rejects a call that entered the transport and finished without an inner while uncancelled" do
    closed["source_canceled"] = false
    expect { parse }.to raise_error(RuntimeError, /Per-call transport returned without an inner/)
  end

  # Core rechecks cancellation after the transport returns, so a cancellation
  # that lands then still yields a canceled library result.
  { "returned" => nil, "failed as unavailable" => "unavailable" }.each do |outcome, code|
    context "when the transport #{outcome} without an inner before the cancellation" do
      let(:transport_code) { code }

      it "rejects the call" do
        expect { parse }.to raise_error(RuntimeError, /Per-call transport returned without an inner/)
      end
    end
  end

  it "still requires every inner a call built to run on the selected path" do
    closed.merge!("inners" => 1, "paths" => ["inline"])
    expect { parse }.to raise_error(RuntimeError, /Per-call ran on the wrong path/)
    closed["paths"] = ["threaded"]
    expect(parse).to include(passed: 1, accounting_valid: true)
  end
end

# frozen_string_literal: true

require_relative "support/perturbed_require"

RSpec.describe "HTTP/2 engine selector" do
  include PerturbedRequire

  h2 = AsyncHelpers::INTERNAL::H2
  upstream = { client: :upstream, server: :upstream }

  # What a fresh process prints that requires the gem with the variable set to
  # `value`, or unset, and reads the selection after changing it.
  def require_with(value)
    require_perturbed("connectrpc/async", "ENV[#{h2::VARIABLE.dump}] = #{value.inspect}", after: <<~RUBY)
      h2 = ConnectRPC::Async.const_get(:Internal)::H2
      ENV[h2::VARIABLE] = "bogus"
      2.times { p %i[client server].to_h { |role| [role, h2.engine(role)] } }
    RUBY
  end

  define_method(:h2) { h2 }

  it "uses upstream for a role without an engine of the requested name, and says which" do
    expect(h2.select("owned")).to eq(upstream)
    expect(h2.fallback("owned", upstream))
      .to eq("CONNECTRPC_ASYNC_H2_ENGINE=owned: no owned engine for client and server, using upstream")
    expect(h2.fallback("owned", { client: :upstream, server: :owned })).to include("for client, using upstream")
    expect(h2.fallback("upstream", h2.select("upstream"))).to be_nil
  end

  it "has no engine for an unknown role" do
    expect { h2.engine(:proxy) }.to raise_error(KeyError)
  end

  { nil => 0, "upstream" => 0, "owned" => 1 }.each do |value, warnings|
    it "keeps the engines selected at require with #{value || 'nothing'} requested, warning #{warnings} times" do
      output = require_with(value)
      expect(output.scan(upstream.inspect).size).to eq(2), output
      expect(output.scan("connectrpc-async: #{h2::VARIABLE}").size).to eq(warnings), output
    end
  end

  ["", "bogus", "Upstream"].each do |value|
    it "fails the require with #{value.inspect} requested" do
      output = require_with(value)
      expect(output).to include("ArgumentError", "#{h2::VARIABLE} must be upstream or owned, not #{value.inspect}")
      expect(output).not_to include("loaded")
    end
  end
end

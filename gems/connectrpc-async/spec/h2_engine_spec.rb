# frozen_string_literal: true

require "open3"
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

  # scripts/run.rb starts every suite, and some send the gem's warning to a file.
  { "upstream" => "HTTP/2 engines: client upstream, server upstream",
    "owned" => "Refused: no HTTP/2 role has the requested owned engine" }.each do |value, message|
    it "#{value == 'owned' ? 'refuses' : 'runs'} a command of run.rb with #{value} requested" do
      run = File.expand_path("../scripts/run.rb", __dir__)
      output, status = Bundler.with_original_env do
        Open3.capture2e({ h2::VARIABLE => value }, RbConfig.ruby, run, "exec", "ruby", "-e", "puts :ran")
      end
      expect(output).to include(message)
      expect([status.success?, output.lines(chomp: true).include?("ran")]).to eq([value != "owned"] * 2), output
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

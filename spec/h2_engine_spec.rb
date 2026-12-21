# frozen_string_literal: true

require "open3"
require "rbconfig"
require_relative "../scripts/h2_engine"

RSpec.describe H2Engine do
  around do |example|
    saved = ENV.fetch(H2Engine::VARIABLE, nil)
    example.run
  ensure
    ENV[H2Engine::VARIABLE] = saved
  end

  def select_engine(name) = ENV[H2Engine::VARIABLE] = name

  it "lets the default selection run every role and host" do
    select_engine(nil)
    expect(H2Engine.problem("tool", roles: %w[client server], host: %w[async falcon http1])).to be_nil
    expect(H2Engine.banner).to eq("HTTP/2 engine: server=upstream client=upstream")
  end

  it "refuses owned for a client role or a host other than Async, and runs it for the Async server" do
    select_engine("owned")
    expect(H2Engine.problem("interop", roles: %w[client server], host: "async"))
      .to eq("interop runs the HTTP/2 client role, which CONNECTRPC_ASYNC_H2_ENGINE=owned leaves on the " \
             "upstream engine")
    expect(H2Engine.problem("health", roles: %w[server], host: %w[async falcon]))
      .to eq("health runs the falcon host, which CONNECTRPC_ASYNC_H2_ENGINE=owned does not serve; " \
             "it serves the Async host only")
    expect(H2Engine.problem("http1", roles: %w[server], host: "http1")).to include("http1 host")
    expect(H2Engine.problem("h2spec", roles: %w[server], host: "async")).to be_nil
    expect(H2Engine.banner).to eq("HTTP/2 engine: server=owned client=upstream")
  end

  it "refuses an unknown selection and stops before the tool's setup" do
    select_engine("other")
    expect(H2Engine.problem("tool", roles: %w[server], host: "async"))
      .to eq('CONNECTRPC_ASYNC_H2_ENGINE must be upstream or owned, not "other"')
    expect { H2Engine.check!("tool", roles: %w[server]) }
      .to raise_error(SystemExit).and output(/\Atool: CONNECTRPC_ASYNC_H2_ENGINE must be/).to_stderr
  end

  describe H2Engine::Check do
    # A Ruby child that defines the selector, as connectrpc-async's h2.rb does.
    def child(check, server, label = nil)
      script = <<~RUBY
        module ConnectRPC; module Async; module Internal; module H2
          def self.engine(role) = { client: :upstream, server: :#{server} }.fetch(role)
        end; end; end; end
      RUBY
      _output, error, status = Open3.capture3(check.env(label), RbConfig.ruby, "-e", script)
      expect(status.success?).to be(true), error
    end

    it "confirms a run whose serving process reported the selected engine" do
      select_engine("owned")
      check = nil
      expect { check = H2Engine.check!("h2spec", roles: %w[server]) }
        .to output("h2spec: HTTP/2 engine: server=owned client=upstream\n").to_stderr
      child(check, "owned")
      expect { check.confirm! }.to output(/confirmed by 1 process\n/).to_stderr
    end

    # h2spec serves h2c and TLS from separate processes: one's report is no
    # evidence for the other.
    it "fails a run in which one serving process of several reported nothing" do
      select_engine("owned")
      check = H2Engine.check!("h2spec", roles: %w[server])
      child(check, "owned", "h2c")
      check.env("tls")
      expect { check.confirm! }
        .to raise_error(SystemExit).and output(%r{the tls process reported no HTTP/2 engine}).to_stderr
      child(check, "owned", "tls")
      expect { check.confirm! }.to output(/confirmed by 2 processes\n/).to_stderr
    end

    it "fails a run whose process reported another engine, or that no process reported" do
      select_engine("owned")
      check = H2Engine.check!("h2spec", roles: %w[server])
      expect { check.confirm! }.to raise_error(SystemExit).and output(/no process reported/).to_stderr
      child(check, "upstream")
      expect { check.confirm! }
        .to raise_error(SystemExit).and output(/ran the upstream server engine, not owned/).to_stderr
    end
  end
end

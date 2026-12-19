# frozen_string_literal: true

require "open3"
require "rbconfig"

# The engine must stay usable, and testable, without any RPC code.
RSpec.describe "Package boundary" do
  let(:package) { File.expand_path("..", __dir__) }

  it "loads without other ConnectRPC code, an RPC stack or an event loop" do
    code = <<~RUBY
      require "connectrpc/http2"
      loaded = $LOADED_FEATURES.grep(%r{/(?:async|async-http|rack|google/protobuf|io/stream)(?:/|\\.rb)})
      print ConnectRPC.constants.inspect, loaded.inspect
    RUBY
    output, status = Open3.capture2e(RbConfig.ruby, "-I", File.join(package, "lib"), "-e", code)
    expect(status).to be_success, output
    expect(output).to eq("[:HTTP2][]")
  end

  it "names no RPC, Rack, protobuf or Protocol::HTTP concept in its library" do
    sources = Dir.glob(File.join(package, "lib/**/*.rb"))
    expect(sources).not_to be_empty
    named = sources.flat_map do |file|
      File.readlines(file).grep(/(?<!Connect)RPC|grpc|\brack\b|protobuf|Protocol::HTTP\b(?!2)/i)
          .reject { |line| line.include?("connectrpc/http2") }.map { |line| "#{File.basename(file)}: #{line.strip}" }
    end
    expect(named).to eq([])
  end
end

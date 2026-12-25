# frozen_string_literal: true

require "bundler"
require "fileutils"
require "rubygems/package"
require "rbconfig"
require "tmpdir"
require_relative "../../../scripts/release_train"
require_relative "support/activation"

root = File.expand_path("../../..", __dir__)
# Run where connectrpc-http2 is not installed.
OWNED_WITHOUT_ENGINE = <<~RUBY
  ENV["CONNECTRPC_ASYNC_H2_ENGINE"] = "owned"
  begin
    require "connectrpc/async"
    abort "CONNECTRPC_ASYNC_H2_ENGINE=owned loaded without connectrpc-http2"
  rescue LoadError => e
    abort "Unclear owned engine error: \#{e.message}" unless
      e.message.include?("connectrpc-http2") && e.message.include?("CONNECTRPC_ASYNC_H2_ENGINE=owned")
  end
RUBY
version = ReleaseTrain.new(root).version
local_requirement = ReleaseTrain.new(root).requirement
archives = %w[connectrpc connectrpc-async].map { |name| File.join(root, "vendor/async/pkg/#{name}-#{version}.gem") }
core, backend = archives.map { |archive| Gem::Package.new(archive) }
core_expected = %w[
  LICENSE README.md lib/connectrpc.rb
  lib/connectrpc/version.rb
  sig/connectrpc.rbs sig/manifest.yaml rbs/google_protobuf_4_36/runtime.rbs
  lib/connectrpc/generator/rbs_renderer.rb lib/connectrpc/generator/streaming_methods.rb
  lib/connectrpc/streaming/method.rb lib/connectrpc/streaming/framing.rb lib/connectrpc/streaming/streams.rb
  lib/connectrpc/streaming/client.rb lib/connectrpc/streaming/server.rb
  lib/connectrpc/streaming/client_execution.rb lib/connectrpc/streaming/client_scope.rb
  lib/connectrpc/streaming/framing_io.rb lib/connectrpc/streaming/server_execution.rb
  lib/connectrpc/streaming/server_terminal.rb lib/connectrpc/streaming/session.rb
  lib/connectrpc/streaming/session_completion.rb lib/connectrpc/streaming/session_io.rb
  lib/connectrpc/streaming/session_messages.rb lib/connectrpc/streaming/terminal.rb
  lib/connectrpc/grpc.rb lib/connectrpc/grpc_client.rb lib/connectrpc/grpc_server.rb
  lib/connectrpc/grpc_web.rb lib/connectrpc/grpc_web_io.rb lib/connectrpc/grpc_web_cors.rb
  lib/connectrpc/grpc_web_server.rb
  lib/connectrpc/streaming/strategy.rb lib/connectrpc/bindings/descriptors/status.bin
  third_party/google/rpc/status.proto third_party/google/LICENSE third_party/protobuf-LICENSE third_party/README.md
  exe/protoc-gen-connectrpc-ruby lib/connectrpc/generator.rb lib/connectrpc/generator/names.rb
  lib/connectrpc/generator/schema.rb lib/connectrpc/generator/renderer.rb lib/connectrpc/generator/runtime_names.rb
  lib/connectrpc/method.rb lib/connectrpc/metadata.rb lib/connectrpc/error.rb lib/connectrpc/cancellation.rb
  lib/connectrpc/deadline.rb lib/connectrpc/keepalive.rb
  lib/connectrpc/compression.rb lib/connectrpc/message_io.rb
  lib/connectrpc/get_query.rb lib/connectrpc/protocol.rb
  lib/connectrpc/client.rb lib/connectrpc/server.rb lib/connectrpc/instrumentation.rb lib/connectrpc/interceptors.rb
  lib/connectrpc/metrics.rb lib/connectrpc/metrics/connection_observer.rb
  lib/connectrpc/metrics/definitions.rb lib/connectrpc/metrics/subscriber.rb
  lib/connectrpc/bindings/google_protobuf.rb lib/connectrpc/transports/net_http.rb lib/connectrpc/proxy.rb
].sort
abort "Core package changed" unless core.contents.sort == core_expected && core.spec.runtime_dependencies.empty?
expected = %w[LICENSE README.md lib/connectrpc/async.rb lib/connectrpc/async/version.rb
              sig/connectrpc-async.rbs sig/manifest.yaml
              lib/connectrpc/async/completion_join.rb lib/connectrpc/async/teardown.rb
              lib/connectrpc/async/cancel_relay.rb
              lib/connectrpc/async/internal.rb lib/connectrpc/async/read_ahead.rb
              lib/connectrpc/async/ingress.rb lib/connectrpc/async/tls.rb
              lib/connectrpc/async/bdp_estimator.rb lib/connectrpc/async/request_fields.rb
              lib/connectrpc/async/header_list.rb lib/connectrpc/async/grpc_fields.rb
              lib/connectrpc/async/h2.rb
              lib/connectrpc/async/connection.rb lib/connectrpc/async/application.rb
              lib/connectrpc/async/connection_manager.rb lib/connectrpc/async/connection_policy.rb
              lib/connectrpc/async/keepalive_monitor.rb lib/connectrpc/async/server_keepalive.rb
              lib/connectrpc/async/server_upkeep.rb lib/connectrpc/async/engine_observer.rb
              lib/connectrpc/async/stream_exchange.rb
              lib/connectrpc/async/tls_configuration.rb lib/connectrpc/async/server_session.rb
              lib/connectrpc/async/host.rb lib/connectrpc/async/transport.rb
              lib/connectrpc/async/threaded_transport.rb lib/connectrpc/async/threaded_stream.rb
              lib/connectrpc/async/per_call_transport.rb lib/connectrpc/async/proxy_tunnel.rb
              lib/connectrpc/async/http1_transport.rb lib/connectrpc/async/http1_exchange.rb
              lib/connectrpc/async/http1_connection.rb lib/connectrpc/async/http1_stream.rb
              lib/connectrpc/async/http1_observation.rb lib/connectrpc/async/upstream_contract.rb
              lib/connectrpc/async/list_unlink.rb lib/connectrpc/async/owned.rb].sort
abort "Backend manifest changed" unless backend.contents.sort == expected
expected_dependencies = {
  "connectrpc" => local_requirement, "async-http" => "~> 0.105.0", "async" => ">= 2.46.0, < 3",
  "protocol-http2" => "~> 0.29.2", "protocol-http1" => ">= 0.41.1, < 1", "protocol-http" => ">= 0.72.1, < 1",
  "io-endpoint" => ">= 0.19.0, < 1", "protocol-hpack" => ">= 1.5.1, < 2", "io-stream" => "~> 0.14.0",
  "openssl" => ">= 3.3"
}
actual = backend.spec.runtime_dependencies.to_h { |dependency| [dependency.name, dependency.requirement.to_s] }
abort "Runtime dependencies changed" unless actual == expected_dependencies
[core, backend].each do |package|
  unless package.spec.metadata["allowed_push_host"] == "https://rubygems.org" && package.spec.license == "MIT"
    abort "Push host missing"
  end
end
unless File.binread(File.join(root, "gems/connectrpc-async/LICENSE")) == File.binread(File.join(root, "LICENSE"))
  abort "Package-local license differs from root LICENSE"
end
Dir.mktmpdir("connectrpc-license-") do |temporary|
  [core, backend].each do |package|
    destination = File.join(temporary, package.spec.name)
    package.extract_files(destination, "LICENSE")
    unless File.binread(File.join(destination, "LICENSE")) == File.binread(File.join(root, "LICENSE"))
      abort "Packaged license differs from root LICENSE: #{package.spec.name}"
    end
  end
end
# The owned HTTP/2 engine is a development path gem of this bundle, which an
# installed connectrpc-async does without.
specifications = Bundler.load.specs.reject do |spec|
  %w[connectrpc connectrpc-async connectrpc-http2 bundler].include?(spec.name)
end
artifacts = specifications.map do |spec|
  abort "Missing offline archive #{spec.full_name}" unless File.file?(spec.cache_file)

  spec.cache_file
end
Bundler.with_unbundled_env do
  Dir.mktmpdir("connectrpc-async-package-", ENV.fetch("CONNECTRPC_ASYNC_TMPDIR", nil)) do |temporary|
    working = File.join(temporary, "outside-checkout")
    FileUtils.mkdir_p(working)
    FileUtils.cp(artifacts + archives, working)
    FileUtils.cp(File.join(__dir__, "integration.rb"), working)
    FileUtils.cp(File.join(__dir__, "../spec/support/helpers.rb"), File.join(working, "helpers.rb"))
    FileUtils.cp_r(File.join(root, "spec/fixtures/generation/echo"), File.join(working, "generated"))
    streaming = File.join(working, "generated/generation")
    FileUtils.mkdir_p(streaming)
    %w[streaming_pb.rb streaming_connect.rb].each do |name|
      FileUtils.cp(File.join(root, "spec/fixtures/generation/ruby/generation", name), streaming)
    end
    environment = { "GEM_HOME" => File.join(temporary, "home"), "GEM_PATH" => File.join(temporary, "home"),
                    "RUBYOPT" => nil, "RUBYLIB" => nil, "RUBYGEMS_GEMDEPS" => nil,
                    "CONNECTRPC_ASYNC_INSTALLED" => "1", "CONNECTRPC_ASYNC_H2_ENGINE" => nil,
                    **Activation.environment(installed: true) }
    ENV.each_key { |name| environment[name] = nil if name.start_with?("BUNDLE_", "BUNDLER_") }
    commands = [
      [RbConfig.ruby, "-S", "gem", "install", "--norc", archives.first, "--local", "--no-document"],
      [RbConfig.ruby, "-e",
       'require "connectrpc"; abort if defined?(ConnectRPC::Async) || defined?(Rack) || defined?(Rails)'],
      *Activation.install_commands(working),
      [RbConfig.ruby, "-S", "gem", "install", "--norc", archives.last, "--local", "--no-document"],
      # The source inventory cannot prove constant-alias identity; check it installed, in both require orders.
      *[%w[connectrpc connectrpc/async], %w[connectrpc/async connectrpc]].map do |order|
        [RbConfig.ruby, "-e", "#{order.map { |name| "require #{name.dump}" }.join('; ')}; " \
                              "abort 'Keepalive alias lost' unless ConnectRPC::Async::Keepalive.equal?(ConnectRPC::Keepalive)"]
      end,
      # The default selection loads no engine gem, and owned names the gem it lacks.
      [RbConfig.ruby, "-e", 'require "connectrpc/async"; abort "Engine gem loaded" if defined?(ConnectRPC::HTTP2)'],
      [RbConfig.ruby, "-e", OWNED_WITHOUT_ENGINE],
      [RbConfig.ruby, "-S", "gem", "install", "--norc", "google-protobuf", "--version", "4.36.2", "--local",
       "--no-document"],
      [RbConfig.ruby, "-S", "gem", "install", "--norc", "webrick", "--version", "1.9.2", "--local", "--no-document"],
      [RbConfig.ruby, "integration.rb"]
    ]
    commands.each { |command| system(environment, *command, chdir: working, exception: true) }
  end
end
puts "Exact core/async manifests, normal offline dependencies, isolated h2/mTLS and push hosts passed"

# frozen_string_literal: true

require "bundler"
require "fileutils"
require "rubygems/package"
require "rbconfig"
require "tmpdir"
require_relative "../../../scripts/release_train"
require_relative "../../connectrpc-async/scripts/support/activation"

root = File.expand_path("../../..", __dir__)
version = ReleaseTrain.new(root).version
local_requirement = ReleaseTrain.new(root).requirement
archives = %w[connectrpc connectrpc-async connectrpc-falcon].map do |name|
  File.join(root, "vendor/falcon/pkg/#{name}-#{version}.gem")
end
packages = archives.map { |archive| Gem::Package.new(archive) }
expected = %w[LICENSE README.md examples/falcon.rb lib/connectrpc/falcon.rb lib/connectrpc/falcon/version.rb
              sig/connectrpc-falcon.rbs sig/manifest.yaml
              lib/connectrpc/falcon/completion_join.rb
              rbs/async_service_0_25/service.rbs lib/connectrpc/falcon/endpoint.rb
              lib/connectrpc/falcon/environment.rb lib/connectrpc/falcon/http1.rb
              lib/connectrpc/falcon/rack_guard.rb lib/connectrpc/falcon/server.rb
              lib/connectrpc/falcon/upstream_contract.rb].sort
abort "Falcon manifest changed" unless packages.last.contents.sort == expected
expected_dependencies = {
  "connectrpc-async" => local_requirement, "falcon" => ">= 0.57.0, < 1", "protocol-rack" => ">= 0.23.0, < 1",
  "async-service" => ">= 0.25.0, < 1", "async-utilization" => ">= 0.5.0, < 1", "protocol-http1" => ">= 0.41.1, < 1"
}
actual = packages.last.spec.runtime_dependencies.to_h { |dependency| [dependency.name, dependency.requirement.to_s] }
abort "Falcon runtime dependencies changed" unless actual == expected_dependencies
packages.each do |package|
  unless package.spec.metadata["allowed_push_host"] == "https://rubygems.org" && package.spec.license == "MIT"
    abort "Push host missing"
  end
end
unless File.binread(File.expand_path("../LICENSE", __dir__)) == File.binread(File.join(root, "LICENSE"))
  abort "Falcon license differs from root LICENSE"
end
# Local path gems, such as the development-only Rack and Rails adapters, have
# no registry archive; the three packages under test install from their own.
specifications = Bundler.load.specs.reject do |spec|
  spec.source.is_a?(Bundler::Source::Path) || spec.name == "bundler"
end
artifacts = specifications.map do |spec|
  abort "Missing offline archive #{spec.full_name}" unless File.file?(spec.cache_file)

  spec.cache_file
end
Bundler.with_unbundled_env do
  Dir.mktmpdir("connectrpc-falcon-package-") do |temporary|
    packages.each do |package|
      manifest = File.join(temporary, package.spec.name)
      package.extract_files(manifest, "LICENSE")
      unless File.binread(File.join(manifest, "LICENSE")) == File.binread(File.join(root, "LICENSE"))
        abort "Packaged MIT notice changed: #{package.spec.name}"
      end
    end

    working = File.join(temporary, "outside-checkout")
    FileUtils.mkdir_p(working)
    FileUtils.cp(artifacts + archives, working)
    FileUtils.cp(File.join(__dir__, "integration.rb"), working)
    FileUtils.cp(File.join(__dir__, "../examples/falcon.rb"), working)
    FileUtils.cp(File.join(root, "gems/connectrpc-async/spec/support/helpers.rb"), File.join(working, "helpers.rb"))
    FileUtils.cp_r(File.join(root, "spec/fixtures/generation/echo"), File.join(working, "generated"))
    environment = { "GEM_HOME" => File.join(temporary, "home"), "GEM_PATH" => File.join(temporary, "home"),
                    "RUBYOPT" => nil, "RUBYLIB" => nil, "RUBYGEMS_GEMDEPS" => nil,
                    "CONNECTRPC_FALCON_INSTALLED" => "1", "CONNECTRPC_ASYNC_H2_ENGINE" => nil,
                    **Activation.environment(installed: true) }
    ENV.each_key { |name| environment[name] = nil if name.start_with?("BUNDLE_", "BUNDLER_") }
    commands = [
      [RbConfig.ruby, "-S", "gem", "install", "--norc", archives.first, "--local", "--no-document"],
      [RbConfig.ruby, "-e", 'require "connectrpc"; abort if defined?(ConnectRPC::Async) || defined?(Rack)'],
      *Activation.install_commands(working),
      [RbConfig.ruby, "-S", "gem", "install", "--norc", archives.last, "--local", "--no-document"],
      [RbConfig.ruby, "-S", "gem", "install", "--norc", "google-protobuf", "--version", "4.36.2", "--local",
       "--no-document"],
      [RbConfig.ruby, "-S", "gem", "install", "--norc", "webrick", "--version", "1.9.2", "--local", "--no-document"],
      [RbConfig.ruby, "integration.rb", File.join(working, "falcon.rb")]
    ]
    commands.each { |command| system(environment, *command, chdir: working, exception: true) }
  end
end
puts "Exact Falcon manifest, normal offline dependencies, actual DSL/workers and push hosts passed"

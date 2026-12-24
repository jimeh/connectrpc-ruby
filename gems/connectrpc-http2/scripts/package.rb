# frozen_string_literal: true

require "bundler"
require "fileutils"
require "rbconfig"
require "rubygems/package"
require "tmpdir"

root = File.expand_path("../../..", __dir__)
package = File.dirname(__dir__)
source = Gem::Specification.load(File.join(package, "connectrpc-http2.gemspec"))
archive = Gem::Package.new(File.join(root, "vendor/http2/pkg", source.file_name))
tracked = Dir.glob(["lib/**/*.rb", "sig/**/*.{rbs,yaml}"], base: package)
expected = %w[LICENSE README.md lib/connectrpc/http2.rb sig/connectrpc-http2.rbs sig/manifest.yaml] | tracked
abort "HTTP/2 engine manifest changed" unless archive.contents.sort == expected.sort
dependencies = archive.spec.runtime_dependencies.to_h { |dep| [dep.name, dep.requirement.to_s] }
unless dependencies == { "async" => ">= 2.46.0, < 3", "io-stream" => ">= 0.15.0, < 1",
                         "protocol-hpack" => "~> 1.7.0", "protocol-http2" => "~> 0.30.0" }
  abort "HTTP/2 engine runtime closure changed: #{dependencies}"
end
abort "Package license differs" unless FileUtils.identical?(File.join(package, "LICENSE"), File.join(root, "LICENSE"))
abort "Push host missing" unless archive.spec.metadata["allowed_push_host"] == "https://rubygems.org"
abort "MFA requirement lost" unless archive.spec.metadata["rubygems_mfa_required"] == "true"
abort "MIT metadata missing" unless archive.spec.licenses == ["MIT"]

artifacts = Bundler.load.specs.reject { |spec| spec.source.is_a?(Bundler::Source::Path) }
                   .filter_map { |spec| spec.cache_file if File.file?(spec.cache_file) }
Bundler.with_unbundled_env do
  Dir.mktmpdir("connectrpc-http2-consumer-") do |temporary|
    working = File.join(temporary, "cwd")
    gem_home = File.join(temporary, "gems")
    FileUtils.mkdir_p(working)
    FileUtils.cp([archive.gem.path, *artifacts], working)
    environment = { "GEM_HOME" => gem_home, "GEM_PATH" => gem_home, "RUBYOPT" => nil, "RUBYLIB" => nil,
                    "RUBYGEMS_GEMDEPS" => nil }
    ENV.each_key { |key| environment[key] = nil if key.start_with?("BUNDLE_", "BUNDLER_") }
    run = ->(*args) { system(environment, RbConfig.ruby, *args, chdir: working, exception: true) }
    run.call("-S", "gem", "install", "--norc", source.file_name, "--local", "--no-document")
    run.call("-w", "-e", <<~'CODE')
      require "connectrpc/http2"
      abort "Other ConnectRPC code loaded" unless ConnectRPC.constants == [:HTTP2]
      expected = %w[async connectrpc-http2 console fiber-annotation fiber-local fiber-storage io-event io-stream json
                    protocol-hpack protocol-http protocol-http2]
      extras = Gem::Specification.reject(&:default_gem?).map(&:name) - expected
      abort "Unexpected installed closure: #{extras}" unless extras.empty?
      loaded = Gem.loaded_specs.fetch("connectrpc-http2")
      abort "Source leak" unless loaded.full_gem_path.start_with?(ENV.fetch("GEM_HOME") + "/")
      puts "HTTP/2 engine loaded alone from offline archives outside the checkout"
    CODE
  end
end
puts "Exact manifest, runtime closure, MIT, push host and MFA metadata passed"

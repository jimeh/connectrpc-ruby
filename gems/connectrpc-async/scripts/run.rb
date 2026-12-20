# frozen_string_literal: true

require "rbconfig"
require_relative "../../../scripts/dependency_canary"

root = File.expand_path("../../..", __dir__)
backend = File.join(root, "gems/connectrpc-async")
gemfile = File.join(backend, "Gemfile")
command = ARGV.shift
begin
  DependencyCanary.allow!(command)
rescue RuntimeError => e
  abort e.message
end
environment = {
  "RUBOCOP_CACHE_ROOT" => File.join(root, "vendor/async/rubocop"),
  "BUNDLE_GEMFILE" => DependencyCanary.enabled? ? DependencyCanary.gemfile(gemfile) : DependencyFloors.gemfile(gemfile),
  "BUNDLE_LOCKFILE" => nil, "BUNDLE_IGNORE_CONFIG" => "true",
  "BUNDLE_COOLDOWN" => "3", "BUNDLE_VERSION" => "4.0.23",
  "BUNDLE_DISABLE_SHARED_GEMS" => "true",
  **DependencyCanary.bundle_settings(File.join(root, "vendor/async"))
}
arguments = case command
            when "grpc_interop" then ["exec", "ruby", File.join(root, "scripts/grpc_interop.rb"), *ARGV]
            when "grpc_keepalive_interop"
              ["exec", "ruby", File.join(root, "scripts/grpc_keepalive_interop.rb"), *ARGV]
            when "grpc_generation_check" then ["exec", "ruby", File.join(root, "scripts/build_grpc_peer.rb"), "--check"]
            when "web_conformance" then ["exec", "ruby", File.join(root, "scripts/web_conformance.rb"), *ARGV]
            when "conformance" then ["exec", "ruby", File.join(root, "scripts/native_conformance.rb"), *ARGV]
            when "setup" then ["install"]
            when "floors" then ["exec", "ruby", File.join(root, "scripts/dependency_floors.rb")]
            when "canary" then nil
            when "exec" then ["exec", *ARGV]
            # A benchmark side (docs/plans/benchmarks.md); stdout carries only
            # its control events, so no banner.
            when "bench" then ["exec", "ruby", File.join(root, "bench/ruby/#{ARGV.shift}.rb"), *ARGV]
            when "test" then ["exec", "rspec", *ARGV]
            # The lifecycle campaign; scripts/soak.rb supervises it. Its own
            # options file replaces .rspec, so spec_helper and SimpleCov never load.
            when "soak"
              ["exec", "rspec", "--options", "soak/.rspec", "--default-path", "soak", "--pattern", "**/*_soak.rb",
               *ARGV]
            when "check" then ["exec", "rubocop", ".", "--config", File.join(root, ".rubocop.yml")]
            when "build", "package", "example", "interop", "streaming_interop", "http1_interop", "window_benchmark",
                 "fuzz"
              ["exec", "ruby", "scripts/#{command}.rb", *ARGV]
            else
              abort "Usage: run.rb setup|floors|canary|test|fuzz|soak|check|build|package|example|interop|" \
                    "window_benchmark|bench|exec"
            end
# The property specs run in the gem's directory, so a replay file named
# relative to where the task started is made absolute here.
replay = ENV.fetch("CONNECTRPC_FUZZ_REPLAY", "")
environment["CONNECTRPC_FUZZ_REPLAY"] = File.expand_path(replay) unless replay.empty?
unless %w[exec bench].include?(command)
  puts "Async backend; Ruby #{RUBY_VERSION}; Bundler 4.0.23; Gemfile #{environment.fetch('BUNDLE_GEMFILE')}"
end
$stdout.flush
# Commands that run the HTTP/2 stack must not pass on another engine than the
# requested one. A bench side reports its engines to the harness instead.
if ENV.key?("CONNECTRPC_ASYNC_H2_ENGINE") &&
   !%w[setup floors canary bench build package check grpc_generation_check].include?(command)
  system(environment, RbConfig.ruby, "-S", "bundle", "_4.0.23_", "exec", "ruby",
         File.join(root, "scripts/h2_engine.rb"), chdir: backend) || exit(1)
end
# The canary driver runs outside Bundler and starts its own bounded bundle processes.
exec(environment, RbConfig.ruby, File.join(root, "scripts/canary_driver.rb"), chdir: backend) if command == "canary"
exec(environment, RbConfig.ruby, "-S", "bundle", "_4.0.23_", *arguments, chdir: backend)

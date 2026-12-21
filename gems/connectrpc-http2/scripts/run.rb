# frozen_string_literal: true

require "rbconfig"

root = File.expand_path("../../..", __dir__)
package = File.join(root, "gems/connectrpc-http2")
environment = {
  "RUBOCOP_CACHE_ROOT" => File.join(root, "vendor/http2/rubocop"),
  "BUNDLE_GEMFILE" => File.join(package, "Gemfile"),
  "BUNDLE_LOCKFILE" => nil, "BUNDLE_IGNORE_CONFIG" => "true",
  "BUNDLE_COOLDOWN" => "3", "BUNDLE_VERSION" => "4.0.23",
  "BUNDLE_PATH" => File.join(root, "vendor/http2/bundle"), "BUNDLE_DISABLE_SHARED_GEMS" => "true",
  "BUNDLE_USER_HOME" => File.join(root, "vendor/http2/bundler")
}
abort "Preinstall Bundler 4.0.23" if Gem::Specification.find_all_by_name("bundler", "= 4.0.23").empty?
command = ARGV.shift
arguments = case command
            when "setup" then ["install"]
            when "test" then ["exec", "rspec", *ARGV]
            when "exec" then ["exec", *ARGV]
            when "check", "build", "package", "interop", "fuzz" then ["exec", "ruby", "scripts/#{command}.rb", *ARGV]
            else abort "Usage: run.rb setup|test|check|build|package|interop|fuzz|exec"
            end
# `exec` leaves stdout to the command.
output = command == "exec" ? $stderr : $stdout
output.puts "HTTP/2 engine package; Ruby #{RUBY_VERSION}; Bundler 4.0.23; " \
            "Gemfile #{environment.fetch('BUNDLE_GEMFILE')}"
$stdout.flush
exec(environment, RbConfig.ruby, "-S", "bundle", "_4.0.23_", *arguments, chdir: package)

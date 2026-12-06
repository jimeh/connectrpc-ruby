# frozen_string_literal: true

Gem::Specification.new do |spec|
  spec.name = "connectrpc-rack"
  # Read without loading library code before SimpleCov starts.
  spec.version = File.read(File.join(__dir__, "lib/connectrpc/rack/version.rb"))[/VERSION = "([^"]+)"/, 1]
  spec.authors = ["jimeh"]
  spec.summary = "Rack middleware for serving ConnectRPC unary services"
  spec.description = "Serves connectrpc services from any Rack 3 application or server, falling through to an " \
                     "existing app for unrelated paths. Supports Connect unary POST and GET and opt-in unary gRPC-" \
                     "Web. Part of the unofficial connectrpc-ruby project. " \
                     "Follows the supported 0.x contract: " \
                     "https://github.com/jimeh/connectrpc-ruby/blob/main/docs/support.md"
  spec.homepage = "https://github.com/jimeh/connectrpc-ruby"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.4"
  spec.metadata["allowed_push_host"] = "https://rubygems.org"
  spec.metadata["rubygems_mfa_required"] = "true"
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/CHANGELOG.md"
  spec.metadata["bug_tracker_uri"] = "#{spec.homepage}/issues"
  spec.metadata["documentation_uri"] = "#{spec.homepage}/blob/main/gems/connectrpc-rack/README.md"
  spec.files = Dir.chdir(__dir__) { Dir.glob("sig/**/*.{rbs,yaml}") + Dir.glob("lib/**/*.rb") + %w[README.md LICENSE] }
  spec.require_paths = ["lib"]
  local_requirement = "~> #{spec.version.to_s.split('.').first(2).join('.')}.0"
  spec.add_dependency "connectrpc", local_requirement
  spec.add_dependency "rack", ">= 3.2.7", "< 4"
end

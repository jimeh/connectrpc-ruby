# frozen_string_literal: true

Gem::Specification.new do |spec|
  spec.name = "connectrpc-falcon"
  # Read without loading library code before SimpleCov starts.
  spec.version = File.read(File.join(__dir__, "lib/connectrpc/falcon/version.rb"))[/VERSION = "([^"]+)"/, 1]
  spec.summary = "Falcon worker hosting for ConnectRPC with Rack and Rails fallback"
  spec.description = "Serves connectrpc services from Falcon process workers over HTTP/1.1 and HTTP/2, next to an " \
                     "explicit Rack or Rails fallback app, with worker-local managed TLS and graceful drain. " \
                     "Supports Connect unary and streaming, native gRPC and server gRPC-Web. Part of the " \
                     "unofficial connectrpc-ruby project. " \
                     "Follows the supported 0.x contract: " \
                     "https://github.com/jimeh/connectrpc-ruby/blob/main/docs/support.md"
  spec.authors = ["jimeh"]
  spec.homepage = "https://github.com/jimeh/connectrpc-ruby"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.4"
  spec.metadata["allowed_push_host"] = "https://rubygems.org"
  spec.metadata["rubygems_mfa_required"] = "true"
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/CHANGELOG.md"
  spec.metadata["bug_tracker_uri"] = "#{spec.homepage}/issues"
  spec.metadata["documentation_uri"] = "#{spec.homepage}/blob/main/gems/connectrpc-falcon/README.md"
  spec.files = Dir.glob("sig/**/*.{rbs,yaml}", base: __dir__) + Dir.glob("rbs/**/*.rbs", base: __dir__) +
               Dir.glob(["lib/**/*.rb", "examples/*.rb", "README.md", "LICENSE"], base: __dir__).sort
  spec.require_paths = ["lib"]
  local_requirement = "~> #{spec.version.to_s.split('.').first(2).join('.')}.0"
  # Every dependency follows the floor policy: the tested release as floor, capped below 1. The
  # async-http coupling (HTTP1Connection subclasses its HTTP1::Server; Endpoint hooks are checked
  # by Falcon's UpstreamContract at require) is held by connectrpc-async's async-http patch pin.
  # HTTP1Connection also overrides protocol-http1's public read_request, read_line?,
  # read_request_body, read_fixed_body, read_chunked_body, read_remainder_body, close_read,
  # write_body, write_response and write_interim_response, and calls only its public read_body,
  # receive_end_stream!, state and persistent=. It relies on protocol-http1's reader and writer
  # calling those overrides, and on the head_size_limit: and field_count_limit: options, which
  # raise the limits that 0.42 added above the documented request head limit. The Falcon suite
  # exercises them on every fresh resolution.
  # protocol-rack 0.23.1 closes a request body whose read failed. Before it, an HTTP/1.1 connection
  # whose fallback read ended at request_body_timeout waited for that body without limit.
  {
    "connectrpc-async" => local_requirement, "falcon" => [">= 0.57.0", "< 1"], "protocol-rack" => [">= 0.23.1", "< 1"],
    "async-service" => [">= 0.25.0", "< 1"], "async-utilization" => [">= 0.5.0", "< 1"],
    "protocol-http1" => [">= 0.41.1", "< 1"]
  }.each { |name, requirement| spec.add_dependency(name, *requirement) }
end

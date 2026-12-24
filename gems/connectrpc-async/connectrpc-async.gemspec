# frozen_string_literal: true

Gem::Specification.new do |spec|
  spec.name = "connectrpc-async"
  # Read without loading library code before SimpleCov starts.
  spec.version = File.read(File.join(__dir__, "lib/connectrpc/async/version.rb"))[/VERSION = "([^"]+)"/, 1]
  spec.summary = "Async HTTP/2 host and HTTP/1.1 and HTTP/2 clients for ConnectRPC"
  spec.description = "Standalone Async HTTP/2 host and pooled client transports for connectrpc: Connect unary and " \
                     "streaming, native gRPC and server gRPC-Web over h2c, verified TLS and mTLS, an explicit " \
                     "HTTP/1.1 client, and ThreadedTransport for unary and server-streaming calls from ordinary " \
                     "threads. Part of the unofficial connectrpc-ruby project. " \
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
  spec.metadata["documentation_uri"] = "#{spec.homepage}/blob/main/gems/connectrpc-async/README.md"
  spec.files = Dir.glob("sig/**/*.{rbs,yaml}", base: __dir__) +
               Dir.glob(["lib/**/*.rb", "LICENSE", "README.md"], base: __dir__).sort
  spec.require_paths = ["lib"]
  local_requirement = "~> #{spec.version.to_s.split('.').first(2).join('.')}.0"
  # Patch pins (~> x.y.z), see docs/development.md#gem-dependency-constraints and issue #68:
  # - async-http: Output#start, Output#write, read_in_background and Server#each copies and Stream
  #   and Output ivar roles replace eager-start, ownership and credit-wait semantics that the boot
  #   check cannot prove.
  # - protocol-http2: receive-window enforcement and credit-before-WINDOW_UPDATE ordering replace
  #   its flow-control accounting; bounded header decoding, on both sides, replaces decode_headers
  #   and reads its @decoder context.
  # - protocol-hpack: HeaderList::Decompressor bounds decoding through the readers it overrides, so
  #   a release whose readers no longer call one another would lift those bounds without an error.
  # - io-stream: Internal::ReadAhead appends bytes it reads ahead of the HTTP/1.1 parser to
  #   Buffered's private @read_buffer, which every parser read consumes first.
  # async is guarded coupling (same section): Internal::ListUnlink wraps Async::List's private
  # remove! (socketry/async#485), so it keeps its floor and cap below the next major only because
  # require checks the wrapped removal's shape and behavior.
  # The rest use only public APIs, so they follow the floor policy: the tested release as floor,
  # capped below 1.
  {
    "connectrpc" => local_requirement, "async-http" => "~> 0.107.0", "async" => [">= 2.46.0", "< 3"],
    "protocol-http2" => "~> 0.30.0", "protocol-http1" => [">= 0.43.1", "< 1"],
    "protocol-http" => [">= 0.72.1", "< 1"], "io-endpoint" => [">= 0.19.0", "< 1"],
    "protocol-hpack" => "~> 1.7.0", "io-stream" => "~> 0.15.0", "openssl" => ">= 3.3"
  }.each { |name, requirement| spec.add_dependency(name, *requirement) }
end

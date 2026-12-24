# frozen_string_literal: true

Gem::Specification.new do |spec|
  spec.name = "connectrpc-http2"
  # Read without loading library code before SimpleCov starts.
  spec.version = File.read(File.join(__dir__, "lib/connectrpc/http2/version.rb"))[/VERSION = "([^"]+)"/, 1]
  spec.authors = ["jimeh"]
  spec.summary = "HTTP/2 connection and stream engine"
  spec.description = "An RFC 9113 connection and stream layer on protocol-http2's frames and protocol-hpack. " \
                     "Usable without the connectrpc gem. Not released yet; the API is unstable for 0.x."
  spec.homepage = "https://github.com/jimeh/connectrpc-ruby"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.4"
  spec.metadata["allowed_push_host"] = "https://rubygems.org"
  spec.metadata["rubygems_mfa_required"] = "true"
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/gems/connectrpc-http2/CHANGELOG.md"
  spec.metadata["bug_tracker_uri"] = "#{spec.homepage}/issues"
  spec.metadata["documentation_uri"] = "#{spec.homepage}/blob/main/gems/connectrpc-http2/README.md"
  spec.files = Dir.glob(["lib/**/*.rb", "sig/**/*.{rbs,yaml}", "LICENSE", "README.md"], base: __dir__).sort
  spec.require_paths = ["lib"]
  # Only documented API, so a floor and a major cap. io-stream reports a failed
  # TLS read as the end of the input before 0.15.
  spec.add_dependency "async", ">= 2.46.0", "< 3"
  spec.add_dependency "io-stream", ">= 0.15.0", "< 1"
  # Patch pins, see docs/development.md#gem-dependency-constraints. The model
  # relies on behaviour behind both gems' public methods that only the specs in
  # spec/contract_spec.rb check:
  # - protocol-http2: which payload checks each frame class makes, and which it
  #   leaves to the caller.
  # - protocol-hpack: Decompressor's readers call one another as
  #   HeaderList::Decompressor expects, and Huffman's decoding table has the
  #   layout that our Huffman walks. connectrpc-async takes a range, because it
  #   checks the readers' shapes when it loads; this gem has no such check.
  spec.add_dependency "protocol-hpack", "~> 1.7.0"
  spec.add_dependency "protocol-http2", "~> 0.30.0"
end

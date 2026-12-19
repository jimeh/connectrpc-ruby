# frozen_string_literal: true

require_relative "../../../scripts/package_build"
root = File.expand_path("../../..", __dir__)
PackageBuild.build(directory: File.join(root, "gems/connectrpc-http2"), output: File.join(root, "vendor/http2/pkg"))

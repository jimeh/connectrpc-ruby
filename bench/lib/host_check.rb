# frozen_string_literal: true

module Bench
  # The request check every Ruby host side runs on each call
  # (docs/plans/benchmarks.md, D2; phase 2): the Go driver's call id and
  # declared size, the payload against the scenario's pattern for that call
  # id, and the request's wire encodings. Each method returns nil on success
  # or a failure description. Dependency-free, so the self-test's stub host
  # and bench:components run the same code as the real hosts.
  module HostCheck
    # The headers that declare a request message's compression: Connect
    # unary, gRPC and gRPC-Web, and Connect streaming.
    ENCODING_HEADERS = %w[content-encoding grpc-encoding connect-content-encoding].freeze

    module_function

    # call_id and size are the request's bench-call and bench-size header
    # values (nil when absent). scratch is a writable buffer of the
    # pattern's size; the common path is one byte comparison against it.
    def request(pattern, scratch, call_id, size, payload)
      id = Integer((call_id || "0").to_s, 10)
      return "request without a call id" if id.zero?

      declared = Integer((size || "0").to_s, 10)
      return "request declares #{declared} bytes, scenario sends #{pattern.size}" unless declared == pattern.size
      return "request carried no payload" unless payload.is_a?(String)

      pattern.check(id, 0, payload, pattern.fill(scratch, id))
    rescue ArgumentError
      "request carries a malformed call id or size (#{call_id.inspect}, #{size.inspect})"
    end

    # The request's wire encoding from its headers (lowercase names to value
    # arrays, as hosts hand them to core): "identity" when none declares
    # another, else the first that does.
    def encoding(headers)
      ENCODING_HEADERS.each do |name|
        Array(headers[name]).each do |value|
          value = value.to_s.strip.downcase
          return value unless value.empty? || value == "identity"
        end
      end
      "identity"
    end
  end
end

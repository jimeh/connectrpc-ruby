# frozen_string_literal: true

module ConnectRPC
  module Falcon
    # Endpoint replaces build_endpoint and calls the protected tcp_endpoint.
    # HTTP1Stream replaces the protected sysread and syswrite and calls
    # sysread_nonblock.
    # Checked once at require with connectrpc-async's upstream contract, where
    # "..." marks a method that is only called.
    # Public overrides of the falcon gem (Service#run, Server#accept/#call,
    # Environment#service_class/#endpoint/#make_server) are deliberately not
    # listed: falcon follows the floor policy, so a shape check would fail boot
    # on harmless changes its range allows.
    module UpstreamContract
      HOOKS = [
        ["async-http", "Async::HTTP::Endpoint", :build_endpoint, :public, "(_ = ?)", "Async::HTTP::Endpoint"],
        ["async-http", "Async::HTTP::Endpoint", :tcp_endpoint, :protected, "(...)", "Async::HTTP::Endpoint"],
        ["io-stream", "IO::Stream::Buffered", :sysread, :protected, "(_, _)", "IO::Stream::Buffered"],
        ["io-stream", "IO::Stream::Buffered", :sysread_nonblock, :protected, "(_, _, ...)", "IO::Stream::Buffered"],
        ["io-stream", "IO::Stream::Buffered", :syswrite, :protected, "(_)", "IO::Stream::Buffered"]
      ].freeze
      TESTED = { "async-http" => "0.105.0", "io-stream" => "0.14.0" }.freeze

      def self.verify!
        ConnectRPC::Async.const_get(:Internal).const_get(:UpstreamContract)
                         .verify!(package: "connectrpc-falcon", version: VERSION, hooks: HOOKS, tested: TESTED)
      end
    end
    private_constant :UpstreamContract
  end
end

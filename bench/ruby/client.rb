# frozen_string_literal: true

# A measured Ruby client side: `ruby bench/ruby/client.rb VARIANT`, run
# through its package launcher's `bench client` command (or the core bundle
# for net-http). bench/lib/side.rb speaks the control protocol.
require_relative "../lib/side"
require_relative "adapter"

Bench::ClientSide.new(Bench::RubyClient.new(ARGV.fetch(0))).run

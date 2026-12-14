# frozen_string_literal: true

# One fresh process's first call: `ruby bench/ruby/first_call.rb VARIANT`.
# The boundary is in bench/lib/first_call.rb.
require_relative "../lib/first_call"
require_relative "adapter"

Bench::FirstCall.run(Bench::RubyClient.new(ARGV.fetch(0)))

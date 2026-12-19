# frozen_string_literal: true

require_relative "support/reader_fairness"

RSpec.describe "HTTP/2 server reader fairness" do
  include ReaderFairness

  it "serves a call on another connection while one connection floods PRIORITY frames" do
    reactor do |task|
      with_flood(task, "priority") do |typed, flood, stopped|
        aggregate_failures { expect_served_during_flood(typed, flood, stopped) }
      end
    end
  end

  it "bounds the request queue of a connection that floods reset requests, and serves another connection" do
    batch = AsyncHelpers::INTERNAL::ServerConnection.const_get(:READ_BATCH)
    reactor do |task|
      with_flood(task, "rapid_reset") do |typed, flood, stopped|
        aggregate_failures do
          expect_served_during_flood(typed, flood, stopped)
          expect(flood.peak_requests).to be <= batch
        end
      end
    end
  end
end

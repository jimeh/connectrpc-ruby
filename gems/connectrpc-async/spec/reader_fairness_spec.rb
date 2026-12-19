# frozen_string_literal: true

require_relative "support/reader_fairness"
require_relative "support/reset_examples"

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
    reactor do |task|
      with_flood(task, "rapid_reset") do |typed, flood, stopped|
        aggregate_failures do
          expect_served_during_flood(typed, flood, stopped)
          expect(flood.peak_requests).to be_between(1, 32)
        end
      end
    end
  end

  it "serves a call on another connection while one connection floods large header blocks" do
    reactor do |task|
      with_flood(task, "large_headers") do |typed, flood, stopped|
        aggregate_failures { expect_served_during_flood(typed, flood, stopped) }
      end
    end
  end

  # A TLS read returns one record, so the reader's buffer never holds more
  # than the frame it is reading.
  it "serves a call on another connection while one connection floods one large header block per TLS record" do
    reactor do |task|
      with_flood(task, "large_headers", tls: true) do |typed, flood, stopped|
        aggregate_failures { expect_served_during_flood(typed, flood, stopped) }
      end
    end
  end

  # Reading each frame takes thousands of TLS reads, which the yield's time
  # slice counts as well.
  it "serves a call on another connection while one connection splits large frames into tiny TLS records" do
    reactor do |task|
      with_flood(task, "split_frames", tls: true) do |typed, flood, stopped|
        aggregate_failures { expect_served_during_flood(typed, flood, stopped) }
      end
    end
  end

  # Every yield lets a response writer start before the reader's next socket
  # read. Were that read to flush first, it would wait behind the held write
  # and miss the peer's reset.
  context "when the server reader yields after every frame" do
    before { stub_const("ConnectRPC::Async::Internal::ServerConnection::READ_BATCH", 1) }

    include_examples "HTTP/2 peer reset during headers"
  end
end

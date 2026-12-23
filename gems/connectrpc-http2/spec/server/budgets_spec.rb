# frozen_string_literal: true

# The budgets of spec/model/budgets_spec.rb on a real connection: what the client
# reads, what the host learns, and what a client may do in normal use.
RSpec.describe ConnectRPC::HTTP2::ServerConnection, "budgets" do
  codes = ConnectRPC::HTTP2::ErrorCode
  request = PeerFrames::REQUEST

  def expect_one_end(pair, events, message)
    error = pair.connection.error
    expect(error).to be_a(ConnectRPC::HTTP2::ConnectionError)
      .and have_attributes(code: 11, remote?: false, message: message)
    expect(events.named(:ended)).to eq([[:ended, error]])
    expect(pair.connection.flush).to be(true)
  end

  it "ends a connection that resets too many requests before they are accepted, after the last reset" do
    reactor do
      events = RuntimeHelpers::Events.new
      pair = connect(observer: events, settings: { max_concurrent_streams: 20 })
      pair.peer.headers(1)
      sibling = pair.connection.accept
      closed = []
      sibling.on_close { |outcome| closed << outcome.result }
      pair.peer.together do
        201.times do |index|
          pair.peer.headers((2 * index) + 3, end_stream: true)
          pair.peer.rst_stream((2 * index) + 3)
        end
      end
      expect(pair.peer.take(:goaway)).to eq([[:goaway, 403, codes::ENHANCE_YOUR_CALM, "too_many_early_resets"]])
      expect(events.named(:reset_received).size).to eq(201)
      expect(closed).to eq([:connection_lost])
      expect_one_end(pair, events, "Too many streams reset before they were accepted")
      expect(sibling.wait.error).to be(pair.connection.error)
    end
  end

  it "ends a connection with too many stream errors, after the last reset" do
    reactor do
      events = RuntimeHelpers::Events.new
      pair = connect(observer: events, limits: { stream_errors: 3 })
      pair.peer.together do
        5.times { |index| pair.peer.headers((2 * index) + 1, [*request, %w[te gzip]], end_stream: true) }
      end
      resets = [1, 3, 5, 7].map { |id| [:rst_stream, id, codes::PROTOCOL_ERROR] }
      expect(pair.peer.take(:goaway))
        .to eq([*resets, [:goaway, 7, codes::ENHANCE_YOUR_CALM, "too_many_stream_errors"]])
      expect_one_end(pair, events, "Too many stream errors")
    end
  end

  describe "for a client that cancels twice its stream limit" do
    pairs = lambda do |peer|
      100.times do |index|
        peer.headers((2 * index) + 1)
        peer.rst_stream((2 * index) + 1)
      end
    end
    bursts = lambda do |peer|
      100.times.each_slice(50) do |burst|
        %i[headers rst_stream].each do |frame|
          burst.each { |index| peer.public_send(frame, (2 * index) + 1) }
        end
      end
    end
    settings = { max_concurrent_streams: 50 }

    { "in pairs" => pairs, "in bursts" => bursts }.each do |name, cancels|
      it "goes on when it cancels #{name}" do
        reactor do
          pair = connect(settings: settings) { |stream| stream.write_headers(PeerFrames::OK, end_stream: true) }
          pair.peer.together { cancels.call(pair.peer) }
          pair.peer.headers(201, end_stream: true)
          answer = pair.peer.take(:headers).last until answer in [_, 201, *]
          expect(answer).to eq([:headers, 201, PeerFrames::OK, true])
          expect(pair.connection.error).to be_nil
        end
      end

      it "goes on when it cancels #{name} while nothing is accepted" do
        reactor do |task|
          pair = connect(settings: settings)
          pair.peer.together { cancels.call(pair.peer) }
          pair.peer.ping("12345678")
          expect(pair.peer.take(:ping_ack)).to eq([[:ping_ack, "12345678"]])
          accepting = task.async { pair.connection.accept }
          pair.peer.headers(201, end_stream: true)
          accepting.wait.write_headers(PeerFrames::OK, end_stream: true)
          expect(pair.peer.take_one).to eq([:headers, 201, PeerFrames::OK, true])
          expect(pair.connection.error).to be_nil
        end
      end
    end
  end
end

# frozen_string_literal: true

# A field block can be decoded before the step that applies its frame, and the
# connection can change meanwhile. frame_sequence_spec.rb compares what such
# changes do with the reference model.
RSpec.describe ConnectRPC::HTTP2::Model::Connection, "decoding" do
  codes = ConnectRPC::HTTP2::ErrorCode
  many = Array.new(100) { |index| ["x-#{index}", "v"] }

  def frame(peer, id, fields, flags: 0x4)
    block = peer.block(fields)
    frame = Protocol::HTTP2::HeadersFrame.new(id, flags)
    frame.payload = block
    frame.length = block.bytesize
    frame
  end

  it "changes nothing that others see until the frame is received" do
    peer = server
    model = peer.model
    sent = frame(peer, 1, [*ModelPeer::REQUEST, *many])
    seen = []
    fields = model.decode(sent) { seen << [model.stream_count, model.goaway_notice && model.cutoff, peer.streams.size] }
    expect(seen.size).to be > 5
    expect(seen.uniq).to eq([[0, nil, 0]])
    expect(peer.events(:admit, :reject, :stream_closed)).to eq([])
    model.receive(sent, fields)
    expect(peer.streams.fetch(1).headers).to eq([*ModelPeer::REQUEST, *many])
  end

  it "stops at the next piece once the connection ended, and still notes the stream" do
    endings = { failing: ->(model) { model.abort(codes::INTERNAL_ERROR) }, closed: ->(model) { model.lose(nil) } }
    endings.each do |state, ending|
      peer = server
      peer.headers(1)
      sent = frame(peer, 3, [*ModelPeer::REQUEST, *many])
      pieces = 0
      peer.model.arrive(sent)
      fields = peer.model.decode(sent) { ending.call(peer.model) if (pieces += 1) == 3 }
      expect([fields, pieces, peer.model.state]).to eq([nil, 3, state])
      # Without a cutoff, this is the highest id that the peer opened.
      last_id = state == :failing ? 1 : 3
      expect(peer.model.goaway).to eq(last_id)
      peer.model.receive(sent, fields)
      expect([peer.streams.keys, peer.events(:ended).size]).to eq([[1], 1])
      # The GOAWAY says that the server did nothing with it, so it can be sent again.
      expect(peer.drain).to eq(state == :failing ? [[:goaway, 1, codes::INTERNAL_ERROR, ""]] : [])
      expect(peer.model.goaway).to eq(last_id)
    end
  end

  it "leaves an error to the step that receives the frame" do
    peer = server
    sent = frame(peer, 1, [*ModelPeer::REQUEST, *many])
    sent.payload += "\x80".b
    error = peer.model.decode(sent) { nil }
    expect(error).to be_a(Protocol::HPACK::CompressionError)
    expect_open(peer)
    peer.model.receive(sent, error)
    expect_connection_error(peer, codes::COMPRESSION_ERROR)
    expect(peer.model.error.cause).to be(error)
  end

  it "decodes no block that the connection refuses unread" do
    peer = server
    decoded = 0
    expect(peer.model.decode(frame(peer, 0, many)) { decoded += 1 }).to be_nil
    peer = server(handshake: false)
    expect(peer.model.decode(frame(peer, 1, many)) { decoded += 1 }).to be_nil
    expect(peer.model.decode(Protocol::HTTP2::DataFrame.new(1)) { decoded += 1 }).to be_nil
    expect(decoded).to eq(0)
  end

  # Whether a request can be sent again depends on this.
  it "takes HEADERS as evidence of a response from their arrival, also if the connection ends meanwhile" do
    peer = client
    stream = peer.request
    sent = frame(peer, stream.id, [*ModelPeer::OK, *many])
    peer.model.arrive(sent)
    peer.model.receive(sent, peer.model.decode(sent) { peer.model.lose(nil) })
    expect(stream.outcome).to have_attributes(result: :connection_lost, headers_received?: true)
  end
end

# frozen_string_literal: true

# SETTINGS in both directions and the HPACK state that depends on them: RFC
# 9113 sections 4.3.1 and 6.5, and RFC 7541 section 4.2. Each side's blocks go
# through protocol-hpack's own classes on the other.
RSpec.describe ConnectRPC::HTTP2::Model::Connection, "settings" do
  codes = ConnectRPC::HTTP2::ErrorCode

  it "sends what differs from the RFC's initial values, with ENABLE_PUSH only from a client" do
    settings = local(header_table_size: 100, initial_window_size: 7, max_frame_size: 20_000)
    sent = { 1 => 100, 3 => 100, 4 => 7, 5 => 20_000, 6 => 65_536 }
    expect(server(settings: settings, handshake: false).drain).to eq([[:settings, sent]])
    expect(client(settings: settings, handshake: false).drain).to eq([[:settings, sent.merge(2 => 0)]])
  end

  it "refuses local settings that enable push" do
    %i[server client].each do |role|
      expect do
        ModelPeer.new(role: role, settings: ConnectRPC::HTTP2::Settings.new)
      end.to raise_error(ArgumentError, /push/)
    end
    peer = server
    expect { peer.model.change_settings(local(enable_push: true)) }.to raise_error(ArgumentError, /push/)
    expect(peer.drain).to eq([])
  end

  it "queues only what a later change alters, and an explicit maximum for no limit" do
    peer = server
    peer.model.change_settings(local(max_concurrent_streams: nil))
    peer.model.change_settings(local(max_concurrent_streams: nil, max_header_list_size: nil))
    expect(peer.drain).to eq([[:settings, { 3 => 0xffff_ffff }], [:settings, { 6 => 0xffff_ffff }]])
    expect(peer.model.settings).to eq(local(max_concurrent_streams: nil, max_header_list_size: nil))
  end

  it "keeps the larger frame size until a smaller one is acknowledged" do
    peer = server
    sizes = [40_000, 20_000].map do |size|
      peer.model.change_settings(local(max_frame_size: size))
      peer.drain
      peer.model.receive_frame_size
    end
    peer.settings_ack
    expect([*sizes, peer.model.receive_frame_size]).to eq([40_000, 40_000, 40_000])
    peer.settings_ack
    expect(peer.model.receive_frame_size).to eq(20_000)
  end

  it "keeps the larger header list limit until a smaller one is acknowledged" do
    peer = server
    big = [*ModelPeer::REQUEST, ["x-a", "v" * 300]]
    peer.model.change_settings(local(max_header_list_size: 400))
    peer.drain
    expect(peer.headers(1, big)&.state).to eq(:open)
    peer.settings_ack
    peer.headers(3, big)
    expect(peer.events(:reject).size).to eq(1)
  end

  it "applies a smaller stream limit from publication" do
    peer = server
    peer.model.change_settings(local(max_concurrent_streams: 1))
    expect([1, 3].map { |id| peer.headers(id)&.state }).to eq(%i[open open])
    peer.drain
    peer.headers(5)
    expect_resets(peer, [5, codes::REFUSED_STREAM])
  end

  describe "the peer's SETTINGS_HEADER_TABLE_SIZE" do
    fields = ->(index) { [*ModelPeer::OK, ["x-indexed", "marker #{index}"]] }

    # The table size updates at the start of a block.
    def updates(frame)
      block = frame.unpack
      sizes = []
      decompressor = Protocol::HPACK::Decompressor.new(block, Protocol::HPACK::Context.new)
      sizes << decompressor.read_integer(5) while decompressor.peek_byte & 0xe0 == 0x20
      sizes
    end

    {
      [0] => [0],
      [100] => [100],
      [0, 4_096] => [0, 4_096],
      [200, 50, 300] => [50, 300],
      [100, 50] => [50],
      [4_096] => [],
      [100_000] => [],
      [0, 100_000] => [0, 4_096]
    }.each do |sizes, expected|
      it "opens the next block with #{expected} after changes to #{sizes}" do
        %i[one_frame several].each do |frames|
          peer = server
          stream = peer.headers(1)
          write = ->(index) { peer.model.commit_headers(stream, [%w[:status 103], *fields[index].drop(1)]) }
          peer.describe(write[0])
          if frames == :several
            sizes.each { |size| peer.settings(1 => size) }
          else
            peer.raw(0x4, 0, 0, sizes.flat_map { |size| [1, size] }.pack("nN" * sizes.size))
          end
          peer.drain

          frame = write[0]
          expect(updates(frame)).to eq(expected)
          expect(peer.describe(frame).at(2).last).to eq(["x-indexed", "marker 0"])
          # The independent decoder still agrees on every later reference.
          [1, 0, 1].each do |index|
            frame = write[index]
            expect(updates(frame)).to eq([])
            expect(peer.describe(frame).at(2).last).to eq(["x-indexed", "marker #{index}"])
          end
          expect(peer.decoder.table_size).to eq(expected.last || 4_096)
        end
      end
    end

    it "follows several changes with blocks and ACKs between them" do
      peer = server
      stream = peer.headers(1)
      random = Random.new(1)
      60.times do |index|
        random.rand(3).times { peer.settings(1 => [0, 40, 64, 150, 4_096, 9_000].sample(random: random)) }
        peer.write(peer.model.publish) if random.rand(2).zero?
        list = [%w[:status 103], ["x-#{random.rand(4)}", "v#{index / 10}"]]
        expect(peer.write(peer.model.commit_headers(stream, list))).to eq([:headers, 1, list, false])
      end
    end
  end

  describe "our own SETTINGS_HEADER_TABLE_SIZE" do
    # Sends blocks that start with table size updates to `sizes`.
    def send_block(peer, id, *sizes)
      compressor = Protocol::HPACK::Compressor.new(String.new.b, peer.encoder)
      sizes.each { |size| compressor.write_header(peer.encoder.change_table_size(size)) }
      peer.raw(0x1, 0x5, id, compressor.encode([*ModelPeer::REQUEST, %w[x-indexed marker]]))
      peer.streams[id]&.headers&.last
    end

    def change(peer, *sizes)
      sizes.each { |size| peer.model.change_settings(local(header_table_size: size)) }
      peer.drain
    end

    it "requires the first block after the ACK of a smaller size to reduce the table" do
      { [] => false, [101] => false, [100] => true, [0] => true, [0, 100] => true }.each do |updates, accepted|
        peer = server
        change(peer, 100)
        expect(send_block(peer, 1)).to eq(%w[x-indexed marker])
        peer.settings_ack
        field = send_block(peer, 3, *updates)
        next expect([field, peer.model.state]).to eq([%w[x-indexed marker], :open]) if accepted

        expect(field).to be_nil
        expect_connection_error(peer, codes::COMPRESSION_ERROR)
      end
    end

    it "requires the smallest of several sizes acknowledged since the last block" do
      [200, 4_096].product([[[], false], [[100], false], [[50], true]]).each do |final, (first, accepted)|
        peer = server
        change(peer, 100, 50, final)
        3.times { peer.settings_ack }
        send_block(peer, 1, *first, final)
        expect([final, first, peer.model.state]).to eq([final, first, accepted ? :open : :failing])
        next unless accepted

        expect(send_block(peer, 3)).to eq(%w[x-indexed marker])
      end
    end

    it "accepts a table that stays at the smallest of several acknowledged sizes" do
      peer = server
      change(peer, 100, 50, 4_096)
      3.times { peer.settings_ack }
      expect(send_block(peer, 1, 50)).to eq(%w[x-indexed marker])
    end

    it "holds the peer to an acknowledged size while a larger one is unacknowledged" do
      peer = server
      change(peer, 100, 8_192)
      peer.settings_ack
      send_block(peer, 1, 200)
      expect_connection_error(peer, codes::COMPRESSION_ERROR)
    end

    it "accepts a larger table from publication, before its ACK, but not more than it" do
      peer = server
      change(peer, 8_192)
      expect(send_block(peer, 1, 8_192)).to eq(%w[x-indexed marker])
      send_block(peer, 3, 8_193)
      expect_connection_error(peer, codes::COMPRESSION_ERROR)
    end

    it "asks for no update when the peer's table is already small enough" do
      peer = server
      expect(send_block(peer, 1, 60)).to eq(%w[x-indexed marker])
      change(peer, 100)
      peer.settings_ack
      expect(send_block(peer, 3)).to eq(%w[x-indexed marker])
    end

    it "fails an empty block where an update is due" do
      peer = server
      change(peer, 0)
      peer.settings_ack
      peer.raw(0x1, 0x5, 1)
      expect_connection_error(peer, codes::COMPRESSION_ERROR)
    end
  end

  describe "the peer's SETTINGS_MAX_CONCURRENT_STREAMS" do
    it "limits open and reserved streams of a client" do
      peer = client
      peer.settings(3 => 2)
      stream = peer.request
      reserved = peer.model.reserve
      expect([peer.model.stream_count, peer.model.available?, peer.model.reusable?]).to eq([2, false, true])
      expect { peer.model.reserve }.to raise_error(ConnectRPC::HTTP2::UnavailableError)
      peer.model.reset(reserved, codes::CANCEL)
      expect(peer.model.available?).to be(true)
      peer.model.reserve
      peer.model.reset(stream, codes::CANCEL)
      expect([peer.model.stream_count, peer.model.available?]).to eq([2, false])
      expect_resets(peer, [1, codes::CANCEL])
      expect([peer.model.stream_count, peer.model.available?]).to eq([1, true])
    end

    # Section 5.1.2: the peer counts a stream until it reads our RST_STREAM.
    {
      "a reset by the application" => ->(peer, stream) { peer.model.reset(stream, codes::CANCEL) },
      "a malformed response" => ->(peer, _stream) { peer.headers(1, [%w[x-a b]]) },
      "NO_ERROR after an early response" => lambda do |peer, stream|
        peer.headers(1, ModelPeer::OK, end_stream: true)
        peer.model.reset(stream, codes::NO_ERROR)
      end
    }.each do |name, close|
      it "keeps the slot of #{name} until the RST_STREAM is written, then reports it" do
        peer = client
        peer.settings(3 => 1)
        peer.drain
        close.call(peer, stream = peer.request)
        peer.model.release(stream)
        peer.sink.events.clear

        slots = -> { [peer.model.stream_count, peer.model.available?, peer.events(:writable).size] }
        expect([stream.state, *slots.call]).to eq([:closed, 1, false, 0])
        expect { peer.model.reserve }.to raise_error(ConnectRPC::HTTP2::UnavailableError)
        frame = peer.model.publish
        expect(slots.call).to eq([1, false, 0])
        peer.model.complete(frame)
        expect(slots.call).to eq([0, true, 1])
        expect(peer.request.id).to eq(3)
      end
    end

    it "frees the slot of a reset that the peer's own made obsolete when it leaves the queue" do
      peer = client
      peer.settings(3 => 1)
      peer.drain
      peer.model.reset(peer.request, codes::CANCEL)
      peer.rst_stream(1)
      peer.sink.events.clear
      expect([peer.model.stream_count, peer.model.available?]).to eq([1, false])
      expect([peer.model.publish, peer.sink.events]).to eq([nil, [[:writable], [:stream_settled]]])
      expect([peer.model.stream_count, peer.model.available?]).to eq([0, true])
    end

    it "offers no slot once the write of a reset failed" do
      peer = client
      peer.settings(3 => 1)
      peer.drain
      peer.model.reset(peer.request, codes::CANCEL)
      available = []
      peer.sink.handlers[:writable] = -> { available << peer.model.available? }
      peer.model.write_failed(peer.model.publish, Errno::EPIPE.new)
      peer.model.settle_failed
      expect([available, peer.model.stream_count]).to eq([[false], 0])
    end

    it "makes a reserved stream unavailable when it is lowered, until a stream closes and the peer knows" do
      peer = client
      open = peer.request
      reserved = peer.model.reserve
      peer.settings(3 => 1)
      commit = -> { peer.model.commit_headers(reserved, ModelPeer::REQUEST) }
      expect(&commit).to raise_error(ConnectRPC::HTTP2::UnavailableError)
      expect([reserved.state, reserved.outcome.result, peer.model.stream_count]).to eq([:idle, nil, 2])
      peer.model.reset(open, codes::CANCEL)
      expect(&commit).to raise_error(ConnectRPC::HTTP2::UnavailableError)
      expect_resets(peer, [1, codes::CANCEL])
      expect(commit.call.stream_id).to eq(3)
    end
  end
end

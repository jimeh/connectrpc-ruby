# frozen_string_literal: true

# A field list costs far more to decode than to send, and every connection of the
# reactor waits meanwhile. So the reader pauses after a large one.
RSpec.describe ConnectRPC::HTTP2::ServerConnection, "after a large field list" do
  codes = ConnectRPC::HTTP2::ErrorCode
  request = PeerFrames::REQUEST
  cost = 0.25

  let(:clock) { ManualClock.new }
  let(:wait) { 3 * cost }

  before do
    # Applying a frame reads this before and after, so each takes `cost`.
    used = 0.0
    allow(ConnectRPC::HTTP2::Timing::ThreadCPU).to receive(:now) { used += cost }
    # So no other task gets a turn within a list, which would read it again.
    allow(ConnectRPC::HTTP2::Timing::Monotonic).to receive(:now).and_return(0)
  end

  # `fields` with one more, so that the list counts `size` bytes.
  def sized(size, fields = PeerFrames::REQUEST)
    counted = fields.sum { |name, value| name.bytesize + value.bytesize + 32 }
    [*fields, ["x", "a" * (size - counted - 33)]]
  end

  # Only the pause sleeps on the clock.
  def quiet(limits: {}, **) = connect(clock: clock, limits: { frame_write_timeout: nil, **limits }, **)

  def await_pause(seconds = wait) = eventually("the pause") { clock.pending == [seconds] }

  def expect_no_answer(pair, stream)
    stream.write("sibling")
    expect(pair.peer.take_one).to eq([:data, stream.id, "sibling", false])
  end

  lists = {
    "a list of 8,193 bytes" => [{}, ->(peer, list) { peer.headers(3, list.call(8_193)) }],
    "a list over a limit below 8,192" =>
      [{ max_header_list_size: 400 }, ->(peer, _) { peer.headers(3, [*request, *%w[a b].map { |n| [n, "v" * 200] }]) }],
    "large trailers" => [{}, lambda do |peer, list|
      peer.headers(3)
      peer.headers(3, list.call(8_193, []), end_stream: true)
    end]
  }

  lists.each do |name, (settings, send_list)|
    it "reads nothing for 3 times what #{name} took, while other streams go on writing" do
      reactor do
        pair = quiet(settings: settings, reject: ->(_) { [[":status", "431"]] })
        stream = open_stream(pair)
        pair.peer.together do
          send_list.call(pair.peer, method(:sized))
          pair.peer.ping("12345678")
        end
        await_pause
        answered = settings.empty? ? [] : [pair.peer.take_one, pair.peer.take_one].map(&:first)
        expect(answered).to eq(settings.empty? ? [] : %i[headers rst_stream])
        expect_no_answer(pair, stream)
        clock.advance(wait - 0.25)
        await_pause(0.25)
        expect_no_answer(pair, stream)
        clock.advance(0.25)
        expect(pair.peer.take_one).to eq([:ping_ack, "12345678"])
        expect([clock.pending, clock.sleeps.first, pair.connection.error]).to eq([[], wait, nil])
      end
    end
  end

  it "does not wait for a list of 8,192 bytes, nor again for the frames after a large one" do
    reactor do
      pair = quiet
      pair.peer.together do
        pair.peer.headers(1, sized(8_192), end_stream: true)
        pair.peer.ping("no pause")
      end
      expect(pair.peer.take_one).to eq([:ping_ack, "no pause"])
      expect(clock.sleeps).to eq([])
      pair.peer.together do
        pair.peer.headers(3, sized(8_193))
        pair.peer.data(3, "x")
        pair.peer.headers(5)
        pair.peer.ping("one more")
      end
      await_pause
      clock.advance(wait)
      expect(pair.peer.take_one).to eq([:ping_ack, "one more"])
      expect(clock.sleeps).to eq([wait])
    end
  end

  it "does not count what other tasks did while the list was decoded" do
    used = turns = pieces = 0
    allow(ConnectRPC::HTTP2::Timing::ThreadCPU).to receive(:now) { used }
    reactor do |task|
      pair = quiet
      # Each piece of the list costs the reader 1 s, and each turn another task 100 s.
      allow(ConnectRPC::HTTP2::Timing::Monotonic).to receive(:now) do
        used += 1 if pair.connection.reader == Async::Task.current?
        pieces += 1
      end
      other = task.async do
        until clock.pending.any?
          used += 100
          turns += 1
          Async::Task.current.yield
        end
      end
      before = pieces
      pair.peer.headers(1, sized(20_000))
      other.wait
      expect([turns, pieces - before]).to all(be > 100)
      expect(clock.sleeps).to match([be_between(300, 3 * (pieces - before))])
    end
  end

  it "still waits after a GOAWAY that only starts a drain" do
    reactor do
      pair = quiet
      stream = open_stream(pair)
      pair.connection.goaway
      pair.peer.take(:goaway)
      pair.peer.headers(3, sized(8_193))
      await_pause
      expect(pair.peer.take_one).to eq([:rst_stream, 3, codes::REFUSED_STREAM])
      expect_no_answer(pair, stream)
    end
  end

  # The clock never moves in these, so only a wake-up can end the wait.
  describe "ends the wait at once" do
    # A second list follows, which the reader applies only after the first pause.
    def paused(**)
      pair = quiet(**)
      pair.peer.together { [1, 3].each { |id| pair.peer.headers(id, sized(8_193)) } }
      await_pause
      pair
    end

    # After a GOAWAY that was written, `close` itself changes nothing in the model.
    drain = lambda do |pair|
      pair.connection.goaway
      pair.connection.flush
      pair.peer.take(:goaway)
    end

    { "" => ->(_) {}, " after a GOAWAY" => drain }.each do |name, before|
      it "for a graceful close#{name}, which then sees the peer leave" do
        reactor do |task|
          pair = paused
          before.call(pair)
          closing = task.async { pair.connection.close }
          pair.peer.leave
          eventually("the close") { closing.finished? }
          expect([pair.io.closed?, pair.connection.tasks]).to eq([true, []])
          expect(clock.sleeps.count(wait)).to eq(1)
        end
      end
    end

    it "for stop, for the end of the connection and for a cancel of the reader" do
      endings = [->(pair) { pair.connection.stop }, ->(pair) { pair.connection.abort(codes::NO_ERROR) },
                 ->(pair) { pair.connection.reader.cancel }]
      endings.each do |ending|
        reactor do
          pair = paused
          reader = pair.connection.reader
          ending.call(pair)
          pair.peer.leave
          eventually("the reader's end") { reader.finished? }
          expect([pair.connection.open?, clock.pending]).to eq([false, []])
        end
      end
    end
  end
end

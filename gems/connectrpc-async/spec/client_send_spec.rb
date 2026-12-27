# frozen_string_literal: true

require "stringio"

# Exercise the stream directly. Transport already holds the guard for dispatch,
# ClientOutput admits nonempty DATA under it, and the client sends no trailers.
# The peer examples in connect_reset_spec exercise actual Transport writes.
RSpec.describe "HTTP/2 client stream sends" do
  let(:wire) { StringIO.new("".b) }
  let(:gate) { FrameGate.new(wire, whole: true) }
  let(:connection) { AsyncHelpers::INTERNAL::ClientConnection.new(IO::Stream(gate)) }
  let(:response) { connection.create_response }
  let(:stream) { response.stream }
  let(:ending) { Protocol::HTTP2::END_STREAM }
  let(:fields) { [[":method", "POST"], ["x-indexed", "value"]] }

  def frames
    input = StringIO.new(wire.string)
    framer = Protocol::HTTP2::Framer.new(input)
    found = []
    found << framer.read_frame until input.eof?
    found
  end

  def reset
    frame = Protocol::HTTP2::ResetStreamFrame.new(stream.id)
    frame.pack(8)
    connection.receive_reset_stream(frame)
  end

  def headers(fields, flags)
    frame = Protocol::HTTP2::HeadersFrame.new(stream.id, flags)
    frame.pack(connection.encode_headers(fields))
    connection.receive_headers(frame)
  end

  def open_request
    response.send_request(Protocol::HTTP::Request["GET", "/", {}, nil, scheme: "http", authority: "localhost"])
  end

  def closes
    observed = []
    stream.define_singleton_method(:closed) do |error|
      observed << [error&.class, connection.writers.key?(Async::Task.current)]
      super(error)
    end
    observed
  end

  def final(kind)
    case kind
    when :data then stream.send_data(nil, ending)
    when :trailers then stream.send_headers([%w[x-tail done]], ending)
    else stream.send_reset_stream(8)
    end
  end

  it "rejects a true idle reset" do
    reactor do
      expect { reset }.to raise_error(Protocol::HTTP2::ProtocolError, /idle/)
      expect(stream.state).to eq(:idle)
    end
  end

  %i[post get data trailers].each do |kind|
    state = kind == :post ? :open : :half_closed_local
    it "enters #{state} for #{kind} before waiting on io-stream's write mutex" do
      reactor do |task|
        initial = %i[post get].include?(kind)
        flags = kind == :get ? ending : 0
        stream.send_headers(fields) unless initial
        before = wire.size
        mutex = connection.stream.instance_variable_get(:@writing)
        observed = closes
        writer = nil
        mutex.synchronize do
          writer = task.async(finished: false) do
            initial ? stream.send_headers(fields, flags) : final(kind)
          end
          expect(connection.writers).to have_key(writer)
          expect(wire.size).to eq(before)
          expect(stream.state).to eq(state)
          reset
          expect(stream).to be_closed
        end
        writer.wait
        expect(connection.writers).to be_empty
        expect(frames.map(&:stream_id)).to eq(initial ? [stream.id] : [stream.id, stream.id])
        expect(frames.last.end_stream?).to eq(kind != :post)
        expect(observed).to eq([[Protocol::HTTP2::StreamError, false]])
      end
    end
  end

  it "rejects a HEADERS send refused during lock acquisition before it changes HPACK" do
    reactor do |task|
      sibling = connection.create_response.stream
      writer = nil
      connection.synchronize do
        writer = task.async(finished: false) do
          stream.send_headers(fields)
        rescue Protocol::HTTP2::ProtocolError => e
          e
        end
        expect(guard_waiters(connection)).to eq(1)
        frame = Protocol::HTTP2::GoawayFrame.new
        frame.pack(sibling.id, 0, "")
        connection.receive_goaway(frame)
      end
      expect(writer.wait).to be_a(Protocol::HTTP2::ProtocolError)
      sibling.send_headers(fields)
      expect(frames.map(&:stream_id)).to eq([sibling.id])
      expect(connection.decode_headers(frames.first.unpack)).to eq(fields)
    end
  end

  it "captures drained GOAWAY proof before closing an earlier stream can yield" do
    reactor do |task|
      earlier = connection.create_response.stream
      earlier.send_headers(fields)
      gate.armed = true
      writer = task.async(finished: false) { open_request }
      gate.started.dequeue
      during = []
      earlier.define_singleton_method(:closed) do |error|
        during << error
        super(error)
      end
      release = Async::Queue.new
      earlier.define_singleton_method(:close) do |error|
        release.dequeue
        super(error)
      end
      frame = Protocol::HTTP2::GoawayFrame.new
      frame.pack(0, 0, "")
      reader = task.async(finished: false) { connection.receive_goaway(frame) }
      expect(connection.streams).to be_empty
      gate.release.enqueue(Errno::EPIPE.new)
      writer.wait
      expect(stream).not_to be_closed
      release.enqueue(true)
      reader.wait
      expect { connection.read_response(response) }.to raise_error(Protocol::HTTP::RefusedError) do |error|
        expect(error).to equal(during.first)
        expect(error.message).to eq("GOAWAY: request not processed.")
      end
    end
  end

  it "keeps a failed head write when GOAWAY leaves an accepted sibling" do
    reactor do |task|
      sibling = connection.create_response.stream
      sibling.send_headers(fields)
      gate.armed = true
      writer = task.async(finished: false) { open_request }
      gate.started.dequeue
      frame = Protocol::HTTP2::GoawayFrame.new
      frame.pack(sibling.id, 0, "")
      connection.receive_goaway(frame)
      expect(connection.streams.keys).to eq([sibling.id])
      gate.release.enqueue(Errno::EPIPE.new)
      expect { writer.wait }.to raise_error(Errno::EPIPE)
      expect(stream).to be_closed
    end
  end

  ["body", nil].each do |payload|
    it "sends reserved #{payload ? 'nonempty' : 'empty'} DATA after reset, preserving both windows" do
      reactor do |task|
        stream.send_headers(fields)
        windows = -> { [stream.remote_window.available, connection.remote_window.available] }
        before = windows.call
        writer = nil
        connection.synchronize do
          writer = task.async(finished: false) { stream.send_data(payload, ending) }
          expect(guard_waiters(connection)).to eq(1)
          expect(windows.call).to eq(before.map { |size| size - payload.to_s.bytesize })
          reset
        end
        writer.wait
        expect(frames.last.unpack.to_s).to eq(payload.to_s)
        expect(frames.last).to be_end_stream
        expect(windows.call).to eq(before.map { |size| size - payload.to_s.bytesize })
        expect(stream).to be_closed
      end
    end
  end

  %i[data trailers].each do |kind|
    it "closes outside the guard after flushing #{kind} when the response ended during lock acquisition" do
      reactor do |task|
        stream.send_headers(fields)
        observed = closes
        writer = nil
        connection.synchronize do
          writer = task.async(finished: false) { final(kind) }
          expect(guard_waiters(connection)).to eq(1)
          headers([[":status", "204"]], ending)
          expect(stream.state).to eq(:half_closed_remote)
          gate.armed = true
        end
        gate.started.dequeue
        expect(observed).to be_empty
        gate.release.enqueue(true)
        writer.wait
        expect(observed).to eq([[nil, false]])
        expect(stream).to be_closed
      end
    end
  end

  %i[open half_closed_remote].product(%i[data trailers reset]).each do |state, kind|
    it "keeps a single close across a peer reset while #{kind} flushes from #{state}" do
      reactor do |task|
        stream.send_headers(fields)
        headers([[":status", "204"]], ending) if state == :half_closed_remote
        observed = closes
        gate.armed = true
        writer = task.async(finished: false) { final(kind) }
        gate.started.dequeue
        reset
        gate.release.enqueue(true)
        writer.wait
        expect(stream).to be_closed
        expect(observed).to eq([[Protocol::HTTP2::StreamError, false]])
      end
    end
  end

  %i[data trailers].each do |kind|
    it "runs async-http's closed-input check after sending #{kind}" do
      reactor do
        stream.send_headers(fields)
        stream.prepare_input(nil).close
        final(kind)
        expect(stream).to be_closed
        expect(frames[-2]).to be_end_stream
        expect(frames.last).to be_a(Protocol::HTTP2::ResetStreamFrame)
        expect(frames.last.unpack).to eq(Protocol::HTTP2::Error::NO_ERROR)
      end
    end
  end

  it "decodes a header block that comes after the response ended, before it resets the stream" do
    reactor do
      stream.send_headers(fields)
      headers([[":status", "204"]], ending)
      expect(stream.state).to eq(:half_closed_remote)
      headers([%w[x-late entry]], 0)
      expect(frames.last.unpack).to eq(Protocol::HTTP2::Error::STREAM_CLOSED)
      # The block's entry is in the table that later blocks refer to.
      sibling = connection.create_response.stream
      sibling.send_headers(fields)
      frame = Protocol::HTTP2::HeadersFrame.new(sibling.id, 0)
      frame.pack(connection.encode_headers([[":status", "201"], %w[x-late entry]]))
      connection.receive_headers(frame)
      expect(sibling.headers.to_h).to eq("x-late" => ["entry"])
    end
  end

  it "closes once when invalid trailers reset on a locally finished stream" do
    reactor do
      open_request
      observed = closes
      headers([[":status", "200"]], 0)
      headers([[":status", "201"]], ending)
      expect(stream).to be_closed
      expect(observed).to eq([[nil, false]])
      expect(frames.last.unpack).to eq(Protocol::HTTP2::Error::PROTOCOL_ERROR)
      expect { stream.check_complete! }.to raise_error(Protocol::HTTP2::ProtocolError)
    end
  end

  it "finishes a normal body during a committed local reset without another frame" do
    reactor do |task|
      stream.send_headers(fields)
      observed = closes
      body = AsyncHelpers::INTERNAL::OutputBody.new
      stream.send_body(body)
      gate.armed = true
      sending = task.async(finished: false) { stream.send_reset_stream(8) }
      gate.started.dequeue
      body.close_write
      wait_until(task, "output finished during reset") { stream.output_task.finished? }
      gate.release.enqueue(true)
      sending.wait
      expect { stream.output_task.wait }.not_to raise_error
      expect(frames.map(&:class)).to eq([Protocol::HTTP2::HeadersFrame, Protocol::HTTP2::ResetStreamFrame])
      expect(frames.last.unpack).to eq(8)
      expect(observed).to eq([[nil, false]])
    ensure
      gate.release.enqueue(true)
    end
  end

  # The caller learns of the refusal before the reset is written, so it can
  # close the upload while the reset still waits for another writer.
  it "sends nothing after the reset of a refused response when the upload closes during it" do
    reactor do |task|
      stream.send_headers(fields)
      body = AsyncHelpers::INTERNAL::OutputBody.new
      stream.send_body(body)
      refused = Protocol::HTTP2::HeadersFrame.new(stream.id, 0)
      refused.pack(connection.encode_headers([[":status", "101"]]))
      reader = nil
      connection.synchronize do
        reader = task.async(finished: false) { connection.receive_headers(refused) }
        expect(guard_waiters(connection)).to eq(1)
        expect { response.wait }.to raise_error(Protocol::HTTP2::ProtocolError)
        body.close_write
        wait_until(task, "the final DATA to wait") { guard_waiters(connection) == 2 }
      end
      reader.wait
      expect { stream.output_task.wait }.not_to raise_error
      expect(frames.map(&:class)).to eq([Protocol::HTTP2::HeadersFrame, Protocol::HTTP2::ResetStreamFrame])
      expect(frames.last.unpack).to eq(Protocol::HTTP2::Error::PROTOCOL_ERROR)
      expect(connection.streams).to be_empty
    end
  end

  it "excludes queued admission, cleanup and response.close once a local reset commits" do
    reactor do |task|
      stream.send_headers(fields)
      headers([[":status", "204"]], 0)
      observed = closes
      output = AsyncHelpers::INTERNAL::ClientOutput.new(stream, nil)
      credit = connection.remote_window.available
      gate.armed = true
      sending = task.async(finished: false) { stream.send_reset_stream(8) }
      gate.started.dequeue
      queued = task.async(finished: false) do
        output.write("late")
      rescue IOError => e
        e
      end
      cleanup = task.async(finished: false) do
        stream.reset_in_cleanup
        stream.closed?
      end
      closing = task.async(finished: false) { response.close }
      expect(guard_waiters(connection)).to eq(3)
      expect(connection.remote_window.available).to eq(credit)
      gate.release.enqueue(true)
      expect(cleanup.wait).to be(true)
      [sending, closing].each(&:wait)
      expect(queued.wait).to be_a(IOError)
      expect(connection.remote_window.available).to eq(credit)
      expect(frames.drop(1).map(&:unpack)).to eq([8])
      expect(observed).to eq([[nil, false]])
    end
  end
end

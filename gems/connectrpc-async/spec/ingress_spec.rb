# frozen_string_literal: true

require_relative "support/ingress_peer"

RSpec.describe "Native HTTP/2 bounded ingress" do
  include IngressPeer

  # The content-length change: the owned engine resets the stream with
  # PROTOCOL_ERROR for content past the length, and at its HEADERS for a field
  # that is not plain digits, which it then never dispatches: the next request
  # is the next one dispatched. Content that ends short is not reset, as in Go,
  # and reading it raises, also when only an empty DATA frame ended it.
  def expect_content_length_change(task, connections, wire, length, bytes)
    client_connection, server_connection, sender = connections
    digits = length.to_s.match?(/\A[0-9]+\z/)
    outgoing, _incoming, body = ingress_stream(client_connection, server_connection, :request, length: length,
                                                                                               dispatched: digits)
    ingress_data(sender, outgoing.id, bytes, padding: 3, finish: true) if digits
    ingress_barrier(task, sender, wire)
    unless digits
      expect(wire[:resets][outgoing.id]).to eq(Protocol::HTTP2::Error::PROTOCOL_ERROR)
      sibling, incoming, = ingress_stream(client_connection, server_connection, :request)
      return expect(incoming.id).to eq(sibling.id)
    end
    return expect_short_content(wire, outgoing, body, bytes) if bytes.bytesize < length

    expect(wire[:resets][outgoing.id]).to eq(Protocol::HTTP2::Error::PROTOCOL_ERROR)
    expect { body.each.to_a }.to raise_error(Protocol::HTTP2::StreamError) { |error|
      expect(error.code).to eq(Protocol::HTTP2::Error::PROTOCOL_ERROR)
    }
  end

  def expect_short_content(wire, outgoing, body, bytes)
    expect(wire[:resets]).not_to have_key(outgoing.id)
    received = +""
    expect { loop { received << (body.read or break) } }.to raise_error(EOFError, /short/)
    expect(received).to eq(bytes)
    expect { body.read }.to raise_error(EOFError, /short/)
  end

  %i[request response].each do |direction|
    it "keeps a nonreading #{direction} bounded while a same-connection sibling and PING complete" do
      reactor do |task|
        ingress_pair(task, direction) do |client_connection, server_connection, sender, _receiver, wire|
          outgoing, incoming, body = ingress_stream(client_connection, server_connection, direction)
          3.times { ingress_data(sender, outgoing.id, "a" * 16_384) }
          ingress_data(sender, outgoing.id, "b" * 16_383)
          ingress_barrier(task, sender, wire)
          expect(stream_probe(incoming).receive_window).to eq(1)
          expect(ingress_backlog(body).first).to eq(65_535)
          ingress_data(sender, outgoing.id, "c")
          ingress_barrier(task, sender, wire)
          expect(stream_probe(incoming).receive_window).to eq(0)
          sibling, _stream, sibling_body = ingress_stream(client_connection, server_connection, direction)
          ingress_data(sender, sibling.id, "sibling", finish: true)
          ingress_barrier(task, sender, wire)
          expect(sibling_body.read).to eq("sibling")
          expect(sibling_body.read).to be_nil
          expect(wire[:credit][outgoing.id]).to eq(0)
          expect(ingress_backlog(body)).to eq([65_536, 4])
          ingress_data(sender, outgoing.id, "", finish: true)
          ingress_barrier(task, sender, wire)
          expect(body.each.to_a.join).to eq("#{'a' * 49_152}#{'b' * 16_383}c")
          expect(body.read).to be_nil
        end
      end
    end

    it "coalesces valid tiny and empty #{direction} frames without granting queued bytes" do
      reactor do |task|
        ingress_pair(task, direction) do |client_connection, server_connection, sender, _receiver, wire|
          outgoing, _incoming, body = ingress_stream(client_connection, server_connection, direction)
          2048.times do
            ingress_data(sender, outgoing.id, "x")
            ingress_data(sender, outgoing.id, "")
          end
          ingress_barrier(task, sender, wire)
          expect(ingress_backlog(body)).to eq([2048, 1])
          expect(wire[:credit][outgoing.id]).to eq(0)
          3.times { ingress_data(sender, outgoing.id, "y" * 16_384) }
          ingress_data(sender, outgoing.id, "z" * 14_336, finish: true)
          ingress_barrier(task, sender, wire)
          expect(ingress_backlog(body)).to eq([65_536, 4])
          chunks = body.each.to_a
          expect(chunks.map(&:bytesize)).to eq([16_384] * 4)
          expect(chunks.join).to eq(("x" * 2048) + ("y" * 49_152) + ("z" * 14_336))
        end
      end
    end

    it "accounts padding-only #{direction} credit and excludes padding from Content-Length" do
      reactor do |task|
        ingress_pair(task, direction) do |client_connection, server_connection, sender, _receiver, wire|
          outgoing, incoming, body = ingress_stream(client_connection, server_connection, direction, length: 3)
          512.times { ingress_data(sender, outgoing.id, "", padding: 255) }
          ingress_barrier(task, sender, wire)
          expect(ingress_backlog(body)).to eq([0, 0])
          if engine_change?("credit-coalescing")
            # The credit-coalescing change: each WINDOW_UPDATE takes all the
            # credit due when it is written, and less than a quarter of the
            # window can wait for the next one.
            pending = stream_probe(incoming).pending_credit
            expect(wire[:credit][outgoing.id] + pending).to eq(16_384 * 8)
            expect(pending).to be < 16_384
          else
            # Discarded padding returns in quarters of the 65,536-byte window,
            # every 64 frames of 256 bytes.
            expect(wire[:credit][outgoing.id]).to eq(16_384 * 8)
            expect(stream_probe(incoming).receive_window).to eq(65_536)
          end
          ingress_data(sender, outgoing.id, "abc", padding: 7, finish: true)
          ingress_barrier(task, sender, wire)
          expect(body.length).to eq(3)
          expect(body.each.to_a.join).to eq("abc")
        end
      end
    end

    it "rejects #{direction} stream over-credit before retention and preserves its sibling" do
      reactor do |task|
        ingress_pair(task, direction) do |client_connection, server_connection, sender, _receiver, wire|
          outgoing, incoming, body = ingress_stream(client_connection, server_connection, direction)
          4.times { ingress_data(sender, outgoing.id, "a" * 16_384) }
          ingress_barrier(task, sender, wire)
          ingress_data(sender, outgoing.id, "!")
          ingress_barrier(task, sender, wire)
          expect(wire[:resets][outgoing.id]).to eq(Protocol::HTTP2::Error::FLOW_CONTROL_ERROR)
          expect(incoming).to be_closed
          expect(ingress_backlog(body)).to eq([0, 0])
          expect { body.read }.to raise_error(Protocol::HTTP2::StreamError) { |error|
            expect(error.code).to eq(Protocol::HTTP2::Error::FLOW_CONTROL_ERROR)
          }
          sibling, _stream, sibling_body = ingress_stream(client_connection, server_connection, direction)
          ingress_data(sender, sibling.id, "alive", finish: true)
          ingress_barrier(task, sender, wire)
          expect(sibling_body.each.to_a.join).to eq("alive")
        end
      end
    end

    it "rejects #{direction} connection over-credit with connection FLOW_CONTROL_ERROR" do
      reactor do |task|
        ingress_pair(task, direction) do |client_connection, server_connection, sender, receiver, wire|
          outgoing, _incoming, body = ingress_stream(client_connection, server_connection, direction)
          sibling, _stream, sibling_body = ingress_stream(client_connection, server_connection, direction)
          # The pinned connection window starts at 65535. Withhold automatic
          # connection replenishment so this raw peer can exhaust it
          # independently of either stream. With the connection-credit change
          # the byte that reaches the 65,536-byte target is already sent.
          window = engine_change?("connection-credit") ? 65_536 : 65_535
          expect(engine_probe(receiver).receive_window).to eq(window)
          engine_probe(receiver).withhold_connection_credit
          3.times { ingress_data(sender, outgoing.id, "a" * 16_384) }
          ingress_data(sender, outgoing.id, "a" * (window - 49_152))
          ingress_barrier(task, sender, wire)
          expect(engine_probe(receiver).receive_window).to eq(0)
          expect(wire[:credit][0]).to eq(window - 65_535)
          ingress_data(sender, sibling.id, "!")
          ingress_wait(task, "connection GOAWAY", state: -> { wire }) { wire[:goaway] }
          expect(wire[:goaway][1]).to eq(Protocol::HTTP2::Error::FLOW_CONTROL_ERROR)
          expect(receiver).to be_closed
          expect { body.read }.to raise_error(Protocol::HTTP2::FlowControlError)
          expect { sibling_body.read }.to raise_error(Protocol::HTTP2::FlowControlError)
          expect(ingress_backlog(body)).to eq([0, 0])
        end
      end
    end

    it "discards early-closed #{direction} input once, accepts later DATA and ends with NO_ERROR" do
      reactor do |task|
        ingress_pair(task, direction) do |client_connection, server_connection, sender, _receiver, wire|
          outgoing, incoming, body = ingress_stream(client_connection, server_connection, direction)
          4.times { ingress_data(sender, outgoing.id, "a" * 16_384) }
          ingress_barrier(task, sender, wire)
          2.times { body.close }
          ingress_barrier(task, sender, wire)
          expect(ingress_backlog(body)).to eq([0, 0])
          expect(wire[:credit][outgoing.id]).to eq(65_536)
          # Each discarded frame is a quarter of the window, so its credit
          # returns at once.
          4.times { ingress_data(sender, outgoing.id, "b" * 16_384) }
          ingress_barrier(task, sender, wire)
          expect(wire[:credit][outgoing.id]).to eq(131_072)
          expect(stream_probe(incoming)).to be_open
          stream_probe(incoming).finish
          ingress_barrier(task, sender, wire)
          expect(wire[:resets][outgoing.id]).to eq(Protocol::HTTP2::Error::NO_ERROR)
          expect(incoming).to be_closed
          expect(ingress_detached?(body)).to be(true)
        end
      end
    end

    [[0, "", nil], [2, "a", "short"], [3, "", "short"], [0, "a", "over"],
     ["+3", "abc", nil]].each do |length, bytes, error|
      it "preserves #{direction} Content-Length #{length.inspect} for #{bytes.inspect}" do
        reactor do |task|
          ingress_pair(task, direction) do |client_connection, server_connection, sender, _receiver, wire|
            if engine_change?("content-length")
              next expect_content_length_change(task, [client_connection, server_connection, sender], wire, length,
                                                bytes)
            end

            outgoing, _incoming, body = ingress_stream(client_connection, server_connection, direction, length: length)
            ingress_data(sender, outgoing.id, bytes, padding: 3, finish: true)
            ingress_barrier(task, sender, wire)
            if error
              expect { body.each.to_a }.to raise_error(EOFError, /#{error}/)
            else
              expect(body.each.to_a.join).to eq(bytes)
            end
          end
        end
      end
    end

    it "keeps native malformed-padding errors for #{direction} input" do
      reactor do |task|
        ingress_pair(task, direction) do |client_connection, server_connection, sender, _receiver, wire|
          outgoing, _incoming, body = ingress_stream(client_connection, server_connection, direction)
          frame = Protocol::HTTP2::DataFrame.new(outgoing.id, Protocol::HTTP2::PADDED)
          frame.payload = "\x05x".b
          frame.length = 2
          sender.write_frame(frame)
          ingress_wait(task, "malformed padding GOAWAY", state: -> { wire }) { wire[:goaway] }
          expect(wire[:goaway][1]).to eq(Protocol::HTTP2::Error::PROTOCOL_ERROR)
          expect { body.read }.to raise_error(Protocol::HTTP2::ProtocolError, /padding/)
        end
      end
    end

    [Protocol::HTTP2::Error::CANCEL, Protocol::HTTP2::Error::NO_ERROR,
     Protocol::HTTP2::Error::REFUSED_STREAM].each do |code|
      it "wakes a blocked #{direction} reader on peer reset #{code} and retires its body" do
        reactor do |task|
          ingress_pair(task, direction) do |client_connection, server_connection, sender, _receiver, wire|
            outgoing, incoming, body = ingress_stream(client_connection, server_connection, direction)
            token = incoming.processing_cancellation if direction == :request
            ingress_data(sender, outgoing.id, "prefix")
            ingress_barrier(task, sender, wire)
            expect(body.read).to eq("prefix")
            reading = Async::Queue.new
            reader = task.async do
              reading.enqueue(true)
              body.read
            rescue StandardError => e
              e
            end
            reading.dequeue
            ingress_wait(task, "blocked body read", state: -> { [body.inspect, reader.finished?, incoming.closed?] }) do
              ingress_reader_waiting?(body)
            end
            outgoing.send_reset_stream(code)
            ingress_barrier(task, sender, wire)
            result = reader.wait
            case code
            when Protocol::HTTP2::Error::NO_ERROR
              # The peer-reset-discard change: the reset before END_STREAM is the body's error.
              if engine_change?("peer-reset-discard")
                expect(result).to be_a(Protocol::HTTP2::StreamError).and(have_attributes(code: code))
              else
                expect(result).to be_nil
              end
            when Protocol::HTTP2::Error::REFUSED_STREAM then expect(result).to be_a(Protocol::HTTP::RefusedError)
            else expect(result).to be_a(Protocol::HTTP2::StreamError)
            end
            expect(token.reason).to eq(:canceled) if token
            expect(ingress_backlog(body)).to eq([0, 0])
            expect(ingress_detached?(body)).to be(true)
            expect(incoming).to be_closed
          end
        end
      end
    end

    it "drains queued #{direction} payload before peer NO_ERROR EOF" do
      reactor do |task|
        ingress_pair(task, direction) do |client_connection, server_connection, sender, _receiver, wire|
          outgoing, incoming, body = ingress_stream(client_connection, server_connection, direction)
          token = incoming.processing_cancellation if direction == :request
          ingress_data(sender, outgoing.id, "queued payload")
          ingress_barrier(task, sender, wire)
          outgoing.send_reset_stream(Protocol::HTTP2::Error::NO_ERROR)
          ingress_barrier(task, sender, wire)
          if engine_change?("peer-reset-discard")
            # The reset dropped the payload, and is the body's error.
            expect { body.read }.to raise_error(Protocol::HTTP2::StreamError) { |error|
              expect(error.code).to eq(Protocol::HTTP2::Error::NO_ERROR)
            }
          else
            expect(body.each.to_a.join).to eq("queued payload")
            expect(body.read).to be_nil
          end
          # Any peer reset ends the call for the peer, NO_ERROR included.
          expect(token.reason).to eq(:canceled) if token
          expect(ingress_detached?(body)).to be(true)
          expect(ingress_backlog(body)).to eq([0, 0])
          expect(wire[:credit][outgoing.id]).to eq(0)
        end
      end
    end

    it "drains #{direction} bytes before trailing HEADERS EOF without a late window update" do
      reactor do |task|
        ingress_pair(task, direction) do |client_connection, server_connection, sender, _receiver, wire|
          outgoing, _incoming, body = ingress_stream(client_connection, server_connection, direction)
          ingress_data(sender, outgoing.id, "first")
          outgoing.send_headers([%w[x-trailer end]], Protocol::HTTP2::END_STREAM)
          ingress_barrier(task, sender, wire)
          expect(body.each.to_a.join).to eq("first")
          expect(body.read).to be_nil
          ingress_barrier(task, sender, wire)
          expect(wire[:credit][outgoing.id]).to eq(0)
        end
      end
    end

    it "wakes a blocked #{direction} reader on owned connection loss and signals its processing" do
      reactor do |task|
        ingress_pair(task, direction) do |client_connection, server_connection, sender, receiver, wire|
          outgoing, incoming, body = ingress_stream(client_connection, server_connection, direction)
          token = incoming.processing_cancellation if direction == :request
          ingress_data(sender, outgoing.id, "started")
          ingress_barrier(task, sender, wire)
          expect(body.read).to eq("started")
          reader = task.async do
            body.read
          rescue StandardError => e
            e
          end
          ingress_wait(task, "blocked reader before owner loss", state: -> { [body.inspect, reader.finished?] }) do
            ingress_reader_waiting?(body)
          end
          receiver.close(IOError.new("owned connection lost"))
          expect(reader.wait).to be_a(IOError)
          expect(token.reason).to eq(:canceled) if token
          expect(ingress_detached?(body)).to be(true)
          expect(ingress_backlog(body)).to eq([0, 0])
        end
      end
    end

    it "returns #{direction} stream and connection credit once a quarter of each window is used" do
      reactor do |task|
        ingress_pair(task, direction) do |client_connection, server_connection, sender, receiver, wire|
          outgoing, _incoming, body = ingress_stream(client_connection, server_connection, direction)
          # Both windows are 65,536 bytes, so each quarter is 16,384, as in
          # grpc-go. protocol-http2 alone waits for half of either. The
          # connection window starts at 65,535, so its pending credit includes
          # the byte that reaches 65,536.
          expect(engine_probe(receiver).receive_window_target).to eq(65_536)
          # With the connection-credit change that byte went out at once, and
          # the connection's quarter comes with the stream's.
          early = engine_change?("connection-credit") ? 1 : 16_384
          late = engine_change?("connection-credit") ? 16_385 : 16_384
          ingress_data(sender, outgoing.id, "a" * 16_383)
          ingress_barrier(task, sender, wire)
          expect(wire[:credit].slice(0, outgoing.id)).to eq(0 => early)
          expect(body.read).to eq("a" * 16_383)
          ingress_barrier(task, sender, wire)
          expect(wire[:credit].slice(0, outgoing.id)).to eq(0 => early)
          ingress_data(sender, outgoing.id, "b")
          ingress_barrier(task, sender, wire)
          expect(body.read).to eq("b")
          ingress_barrier(task, sender, wire)
          expect(wire[:credit].slice(0, outgoing.id)).to eq(0 => late, outgoing.id => 16_384)
        end
      end
    end

    it "keeps applying #{direction} DATA while an application read waits for the guard to return credit" do
      reactor do |task|
        ingress_pair(task, direction) do |client_connection, server_connection, sender, receiver, wire|
          outgoing, _incoming, body = ingress_stream(client_connection, server_connection, direction)
          sibling, _stream, sibling_body = ingress_stream(client_connection, server_connection, direction)
          ingress_data(sender, outgoing.id, "a" * 16_384)
          ingress_barrier(task, sender, wire)
          # Another writer holds the frame guard, so the read that consumes a
          # quarter of the window waits for it to send that stream credit.
          held = Async::Queue.new
          release = Async::Promise.new
          holder = task.async do
            engine_probe(receiver).hold_writes do
              held.enqueue(true)
              release.wait
            end
          end
          held.dequeue
          reading = task.async { body.read }
          ingress_wait(task, "the read to wait for the frame guard", state: -> { guard_waiters(receiver).positive? }) do
            guard_waiters(receiver).positive?
          end
          # DATA on the same stream owes no new credit, so the reader applies
          # it and the sibling's without queueing behind that read.
          ingress_data(sender, outgoing.id, "b")
          ingress_data(sender, sibling.id, "c")
          ingress_wait(task, "the reader to apply both frames", state: -> { ingress_backlog(sibling_body) }) do
            ingress_backlog(sibling_body) == [1, 1]
          end
          expect(ingress_backlog(body)).to eq([1, 1])
          release.resolve(true)
          expect(reading.wait).to eq("a" * 16_384)
          ingress_barrier(task, sender, wire)
          expect(wire[:credit][outgoing.id]).to eq(16_384)
        ensure
          release&.resolve(true) unless release&.resolved?
          holder&.wait
        end
      end
    end

    it "replenishes only consumed #{direction} bytes across repeated slow-reader rounds" do
      reactor do |task|
        ingress_pair(task, direction) do |client_connection, server_connection, sender, _receiver, wire|
          outgoing, incoming, body = ingress_stream(client_connection, server_connection, direction)
          ingress_barrier(task, sender, wire)
          expect(stream_probe(incoming).receive_window_capacity).to eq(65_536)
          4.times { ingress_data(sender, outgoing.id, "a" * 16_384) }
          ingress_barrier(task, sender, wire)
          expect(ingress_backlog(body)).to eq([65_536, 4])
          expect(wire[:credit][outgoing.id]).to eq(0)
          4.times do |round|
            expect(body.read).to eq("a" * 16_384)
            ingress_barrier(task, sender, wire)
            expect(wire[:credit][outgoing.id]).to eq((round + 1) * 16_384)
            ingress_data(sender, outgoing.id, "a" * 16_384)
            ingress_barrier(task, sender, wire)
            expect(ingress_backlog(body).first).to be <= 65_536
            expect(ingress_backlog(body).last).to be <= 5
          end
        end
      end
    end
  end
end

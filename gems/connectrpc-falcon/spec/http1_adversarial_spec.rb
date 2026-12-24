# frozen_string_literal: true

require_relative "support/http1_helpers"

RSpec.describe "Connect H1 adversarial wire lifecycle" do
  include ConnectH1Helpers

  [false, true].product(%i[fixed chunked]).each do |secure, framing|
    label = "#{secure ? 'TLS' : 'TCP'}/#{framing}"

    it "keeps consumed CS reusable on #{label}" do
      reactor do
        _, cs, = methods
        handler = lambda do |reader, _|
          first = reader.receive
          expect(reader.receive).to be_nil
          first
        end
        with_host(target({ cs.path => handler }), secure) do |_host, peer, _|
          2.times do
            bytes = frame("reused")
            peer.write(request_head(cs, framing, length: bytes.bytesize) + upload(bytes, framing, finish: true))
            expect(peer.head.first).to eq(200)
            expect(peer.body).to include("reused")
          end
        end
      end
    end

    it "retires oversized unread #{label} input without replaying a pipelined request" do
      reactor do |task|
        _, cs, = methods
        calls = 0
        owners = Async::Queue.new
        owner_type = ConnectRPC::Falcon.const_get(:HTTP1StreamInput)
        allow(owner_type).to receive(:new).and_wrap_original do |constructor, *args, **options|
          constructor.call(*args, **options).tap { |owner| owners.enqueue(owner) }
        end
        handler = lambda { |*|
          calls += 1
          AsyncHelpers::MESSAGE.new(name: "early")
        }
        with_host(target({ cs.path => handler }), secure) do |host, peer, _|
          peer.write(request_head(cs, framing, length: 400_000))
          owner = owners.dequeue
          # Supply more than the read limit, followed by a real second request.
          sending = task.async do
            peer.write(upload("x" * 400_000, framing, finish: true) + request_head(cs, :fixed, length: 0))
          rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
            nil
          end
          expect(peer.head.first).to eq(200)
          expect(peer.body).to include("early")
          session = host.instance_variable_get(:@session)
          wait_until(task, "retirement releases admission and connection") do
            session.instance_variable_get(:@admitted).empty? &&
              session.instance_variable_get(:@resources).all?(&:finished?)
          end
          sending.wait
          expect(owner.instance_variable_get(:@discarded)).to be < 262_144 + 65_536
          expect(calls).to eq(1)
          expect(session.instance_variable_get(:@resources)).to all(be_finished)
        end
      end
    end

    %i[abort drain].each do |stop|
      it "retains ownership until #{stop} interrupts the #{label} remainder read, leaving other peers healthy" do
        reactor do |task|
          _, cs, = methods
          entered = Async::Queue.new
          owner_type = ConnectRPC::Falcon.const_get(:HTTP1StreamInput)
          allow(owner_type).to receive(:new).and_wrap_original do |constructor, *args, **options|
            constructor.call(*args, **options).tap do |owner|
              allow(owner).to receive(:read_remainder).and_wrap_original do |read|
                entered.enqueue(owner)
                read.call
              end
            end
          end
          handler = ->(*) { AsyncHelpers::MESSAGE.new(name: "early") }
          with_host(target({ cs.path => handler }), secure) do |host, peer, origin|
            peer.write(request_head(cs, framing))
            entered.dequeue
            session = host.instance_variable_get(:@session)
            expect(session.instance_variable_get(:@admitted).size).to eq(1)
            other = ConnectH1Wire.new(origin, context: secure ? tls_context : nil)
            other.write(request_head(cs, :fixed, length: 0))
            expect(other.head.first).to eq(200)
            expect(other.body).to include("early")
            stop == :abort ? session.abort : host.close(grace: 0.02)
            wait_until(task, "all retirement owners joined") do
              session.instance_variable_get(:@admitted).empty? &&
                session.instance_variable_get(:@resources).all?(&:finished?)
            end
          ensure
            other&.close
          end
        end
      end
    end
  end

  [false, true].each do |secure|
    {
      malformed_length: "oops\r\n",
      malformed_terminator: "1\r\nx!!",
      invalid_trailer: "0\r\ncontent-length: 9\r\n\r\n",
      truncated_chunk: "9\r\nx",
      truncated_fixed: "x"
    }.each do |kind, payload|
      it "delivers the response after #{kind} input fails the remainder read over #{secure ? 'TLS' : 'TCP'}" do
        reactor do |task|
          _, cs, = methods
          errors = []
          owner_type = ConnectRPC::Falcon.const_get(:HTTP1StreamInput)
          allow(owner_type).to receive(:new).and_wrap_original do |constructor, *args, **options|
            constructor.call(*args, **options).tap do |owner|
              allow(owner.instance_variable_get(:@body)).to receive(:read).and_wrap_original do |read|
                read.call
              rescue StandardError => e
                errors << e
                raise
              end
            end
          end
          with_host(target({ cs.path => lambda { |*|
            AsyncHelpers::MESSAGE.new(name: "delivered")
          } }), secure) do |host, peer, _|
            framing = kind == :truncated_fixed ? :fixed : :chunked
            peer.write(request_head(cs, framing) + payload)
            # EOF ends only the upload, so the response can still arrive. A raw
            # TCP FIN would truncate TLS, which fails the session for writing too.
            if kind.to_s.start_with?("truncated")
              secure ? peer.socket.close_write : peer.raw.shutdown(Socket::SHUT_WR)
            end
            status, fields = peer.head
            expect(status).to eq(200)
            expect(fields["connection"]).to eq(["close"])
            expect(peer.body).to include("delivered")
            session = host.instance_variable_get(:@session)
            wait_until(task, "malformed input retirement completed") do
              session.instance_variable_get(:@admitted).empty?
            end
            expect(errors).not_to be_empty
            expect(errors.first).to be_a(Protocol::HTTP::InvalidTrailerError) if kind == :invalid_trailer
          end
        end
      end
    end

    it "bounds a continuing trickle with the Connect deadline over #{secure ? 'TLS' : 'TCP'}" do
      reactor do |task|
        _, cs, = methods
        progress = Async::Queue.new
        owners = Async::Queue.new
        owner_type = ConnectRPC::Falcon.const_get(:HTTP1StreamInput)
        allow(owner_type).to receive(:new).and_wrap_original do |constructor, *args, **options|
          constructor.call(*args, **options).tap do |owner|
            allow(owner.instance_variable_get(:@body)).to receive(:read).and_wrap_original do |read|
              read.call.tap { progress.enqueue(true) }
            end
            owners.enqueue(owner)
          end
        end
        with_host(target({ cs.path => ->(*) { AsyncHelpers::MESSAGE.new(name: "early") } }), secure) do |_host, peer, _|
          started = AsyncHelpers::INTERNAL.now
          peer.write(request_head(cs, :chunked, extra: "connect-timeout-ms: 200\r\n"))
          owner = owners.dequeue
          sender = task.async do
            loop do
              peer.write("1\r\nx\r\n")
              progress.dequeue
              # Elapsed time is the real external upload boundary under test.
              # Each delay follows an observed framed read, never assumed progress.
              task.sleep(0.01)
            end
          rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
            nil
          end
          expect(peer.head.first).to eq(200)
          expect(AsyncHelpers::INTERNAL.now - started).to be_between(0.15, 0.6)
          expect(peer.body).to include("early")
          # Progress never extends the deadline, unlike request_body_timeout.
          expect(owner.instance_variable_get(:@discarded)).to be > 1
        ensure
          AsyncHelpers::INTERNAL.cancel(sender)
          AsyncHelpers::INTERNAL.join(sender)
        end
      end
    end
  end

  [false, true].product(%i[fixed chunked]).each do |secure, framing|
    it "never parses a pipeline after the #{framing} remainder read completes, TLS #{secure}" do
      reactor do |task|
        _, cs, = methods
        calls = 0
        handler = lambda { |*|
          calls += 1
          AsyncHelpers::MESSAGE.new(name: "early")
        }
        parsed = 0
        resource_type = ConnectRPC::Falcon.const_get(:HTTP1Resource)
        allow(resource_type).to receive(:new).and_wrap_original do |constructor, *args, **options|
          constructor.call(*args, **options).tap do |resource|
            allow(resource.connection).to receive(:read_request).and_wrap_original do |read, *args, &block|
              parsed += 1
              read.call(*args, &block)
            end
          end
        end
        with_host(target({ cs.path => handler }), secure) do |host, peer, _|
          # The remainder read completes framing; the pipelined request is never parsed.
          peer.write(request_head(cs, framing, length: 1) + upload("x", framing, finish: true) +
                     request_head(cs, :fixed, length: 0))
          status, fields = peer.head
          expect(status).to eq(200)
          expect(fields["connection"]).to eq(["close"])
          expect(peer.body).to include("early")
          session = host.instance_variable_get(:@session)
          wait_until(task, "connection retired after original framing completes") do
            session.instance_variable_get(:@resources).all?(&:finished?)
          end
          expect(calls).to eq(1)
          expect(parsed).to eq(1)
        end
      end
    end

    it "renders a bounded oversized-envelope error after reading the #{framing} upload, TLS #{secure}" do
      reactor do
        _, cs, = methods
        implementation = target({ cs.path => ->(reader, _) { reader.receive } }, request_limit: 16)
        expect(implementation.instance_variable_get(:@binding)).not_to receive(:decode)
        with_host(implementation, secure) do |_host, peer, _|
          prefix = [0, 32].pack("CN")
          peer.write(request_head(cs, framing) + upload(prefix, framing))
          # Like the official request-exceeds-server-limit client, finish the upload first.
          peer.write(upload("x" * (100_000 - prefix.bytesize), framing, finish: true))
          status, fields = peer.head
          expect(status).to eq(200)
          expect(fields["connection"]).to eq(["close"])
          expect(peer.body).to include('"code":"resource_exhausted"')
        end
      end
    end
  end

  [false, true].each do |secure|
    it "joins an actual deadline input child before the H1 remainder read, TLS #{secure}" do
      reactor do
        _, cs, = methods
        readers = []
        checked = Async::Queue.new
        input_type = AsyncHelpers::INTERNAL::Input
        allow(input_type).to receive(:new).and_wrap_original do |constructor, *args, **options|
          constructor.call(*args, **options).tap do |input|
            allow(input).to receive(:read_fragment).and_wrap_original do |read, *values|
              readers << Async::Task.current
              read.call(*values)
            end
          end
        end
        owner_type = ConnectRPC::Falcon.const_get(:HTTP1StreamInput)
        allow(owner_type).to receive(:new).and_wrap_original do |constructor, *args, **options|
          constructor.call(*args, **options).tap do |owner|
            # The expired deadline skips the read itself; eligibility is still checked.
            allow(owner).to receive(:read_needed?).and_wrap_original do |needed|
              expect(readers).not_to be_empty
              expect(readers).to all(be_finished)
              checked.enqueue(true)
              needed.call
            end
          end
        end
        handler = lambda do |reader, context|
          context.send_headers(metadata: { "x-started" => "yes" })
          reader.receive
        end
        with_host(target({ cs.path => handler }), secure) do |_host, peer, _|
          peer.write(request_head(cs, :chunked, extra: "connect-timeout-ms: 20\r\n"))
          expect(peer.head.first).to eq(200)
          expect(peer.body).to include('"code":"deadline_exceeded"')
          expect(checked.dequeue).to be(true)
        end
      end
    end
  end

  # The early EOF fails the handler's body read, which cancels its Context
  # before the error reaches core, as Go's connReader does.
  it "cancels Context when the H1 peer's FIN ends its upload early" do
    reactor do
      _, cs, = methods
      entered = Async::Queue.new
      release = Async::Queue.new
      observed = Async::Queue.new
      handler = lambda do |reader, context|
        context.send_headers(metadata: { "x-started" => "yes" })
        entered.enqueue(true)
        release.dequeue
        begin
          reader.receive
        ensure
          observed.enqueue(context.cancellation_reason)
        end
      end
      with_host(target({ cs.path => handler }), false) do |_host, peer, _|
        peer.write(request_head(cs, :fixed))
        expect(peer.head.first).to eq(200)
        entered.dequeue
        peer.raw.shutdown(Socket::SHUT_WR)
        release.enqueue(true)
        expect(observed.dequeue).to eq(:canceled)
      ensure
        release.enqueue(true)
      end
    end
  end

  it "isolates a real blocked Connect writer from unrelated healthy H1 requests" do
    reactor do |task|
      ss, = methods
      handler = lambda do |message, writer, _|
        count = message.name == "blocked" ? 4096 : 1
        count.times { writer.send_message(AsyncHelpers::MESSAGE.new(name: "x" * 16_000)) }
      end
      with_host(target({ ss.path => handler }), false) do |host, peer, origin|
        peer.raw.setsockopt(Socket::SOL_SOCKET, Socket::SO_RCVBUF, 4096)
        bytes = frame("blocked")
        peer.write(request_head(ss, :fixed, length: bytes.bytesize) + bytes)
        expect(peer.head.first).to eq(200)
        expect(peer.chunk).not_to be_empty
        session = host.instance_variable_get(:@session)
        resource = session.instance_variable_get(:@resources).first
        writing = false
        resource.raw.setsockopt(Socket::SOL_SOCKET, Socket::SO_SNDBUF, 4096)
        allow(resource.socket).to receive(:wait_writable).and_wrap_original do |wait, *args|
          writing = true
          begin
            wait.call(*args)
          ensure
            writing = false
          end
        end
        # This flag is visible only when the actual socket write has yielded.
        # Synchronous writes cannot expose their transient flag to this task.
        wait_until(task, "actual socket writer suspended") { writing }
        other = ConnectH1Wire.new(origin)
        bytes = frame("healthy")
        other.write(request_head(ss, :fixed, length: bytes.bytesize) + bytes)
        expect(other.head.first).to eq(200)
        expect(other.body).to include("x" * 16_000)
        expect(host.close(grace: 0.02)).to be(false)
        expect(session.instance_variable_get(:@admitted)).to be_empty
      ensure
        other&.close
      end
    end
  end
end

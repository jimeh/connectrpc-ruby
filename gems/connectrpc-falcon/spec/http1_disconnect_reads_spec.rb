# frozen_string_literal: true

require_relative "support/http1_cancellation"

# Failed request body reads and hard stops. A body read that fails because
# the peer reset or closed early signals processing, as Go's connReader does;
# malformed framing on a live connection keeps its outcome. A hard stop
# signals through cancel_processing after raw failure and before any task can
# resume, and owns the signal: nothing else signals after raw_failed?.
RSpec.describe "Falcon HTTP/1.1 body read failures and hard stop" do
  include HTTP1CancellationHelpers

  def chunk(bytes) = "#{bytes.bytesize.to_s(16)}\r\n#{bytes}\r\n"

  # Starts a Collect whose upload stays open, releases it and waits until
  # it has read its first message and waits for more.
  def reading_collect(task, probe, peer, framing: :chunked)
    peer.write(call_bytes(:collect, "a", framing: framing, finish: false))
    expect(probe[:entered].dequeue).to eq("collect")
    probe[:release]["collect"].enqueue(true)
    wait_event(task, probe, [:received, "a"])
  end

  [false, true].product(%i[fixed chunked]).each do |secure, framing|
    it "cancels a call whose upload ends in a reset, #{framing} over #{secure ? 'TLS' : 'TCP'}" do
      reactor do |task|
        probe = cancellation_probe
        watchers = observe_watchers
        with_cancellation_host(probe, secure: secure) do |_host, peer|
          reading_collect(task, probe, peer, framing: framing)
          depart(peer, :reset)
          wait_until(task, "processing finished; events #{probe[:events]}") { probe[:outcomes].size == 1 }
          expect(call_trace(probe, "collect")).to eq(cancelled_first("collect"))
          expect(probe[:outcomes].first.code).to eq("canceled")
          expect(probe[:errors]).to eq([])
          expect(watchers).to eq([])
        end
      end
    end
  end

  {
    "inside a chunk-size line" => "5",
    "inside trailers" => "0\r\nx-trailer: partial"
  }.each do |place, tail|
    it "cancels a call whose client sends FIN #{place}" do
      reactor do |task|
        probe = cancellation_probe
        with_cancellation_host(probe) do |_host, peer|
          reading_collect(task, probe, peer)
          peer.write(tail)
          depart(peer, :half_close)
          wait_until(task, "processing finished; events #{probe[:events]}") { probe[:outcomes].size == 1 }
          expect(call_trace(probe, "collect")).to eq(cancelled_first("collect"))
          expect(probe[:outcomes].first.code).to eq("canceled")
          expect(probe[:errors]).to eq([])
        end
      end
    end
  end

  it "keeps the outcome of malformed chunked framing on an open connection" do
    reactor do |task|
      probe = cancellation_probe
      with_cancellation_host(probe) do |host, peer|
        reading_collect(task, probe, peer)
        resource = resources(host).first
        peer.write("zz\r\n")
        wait_until(task, "processing finished; events #{probe[:events]}") { probe[:outcomes].size == 1 }
        expect(call_trace(probe, "collect")).to eq(uncancelled("collect"))
        expect(probe[:outcomes].first.code).to eq("internal")
        expect(probe[:errors].map(&:class)).to eq([Protocol::HTTP1::BadRequest])
        expect(resource.instance_variable_get(:@peer_gone)).to be_nil
      end
    end
  end

  # Before 0.42, protocol-http1 reads a request whose transfer coding is not
  # chunked to EOF (its Remainder), so these run in the dependency floors lane.
  # Later versions answer it with 400. Its reads report like framed input, but
  # its framing never completes, so no watcher starts.
  { reset: "canceled", half_close: "OK" }.each do |how, code|
    it "finishes #{code} when the client #{how.to_s.tr('_', '-')}s during a read-to-EOF body",
       unless: Protocol::HTTP1.const_defined?(:DEFAULT_HEAD_SIZE_LIMIT) do
      reactor do |task|
        probe = cancellation_probe
        watchers = observe_watchers
        with_cancellation_host(probe) do |_host, peer|
          peer.write("POST #{HTTP1CancellationHelpers::COLLECT.path} HTTP/1.1\r\nHost: localhost\r\n" \
                     "Content-Type: application/connect+proto\r\nTransfer-Encoding: gzip\r\n\r\n#{envelope('a')}")
          expect(probe[:entered].dequeue).to eq("collect")
          probe[:release]["collect"].enqueue(true)
          wait_event(task, probe, [:received, "a"])
          depart(peer, how)
          if how == :half_close
            expect(probe[:entered].dequeue).to eq("collect-eof")
            probe[:release]["collect-eof"].enqueue(true)
            expect(peer.head.first).to eq(200)
            expect(peer.body).to include("a")
          end
          wait_until(task, "processing finished; events #{probe[:events]}") { probe[:outcomes].size == 1 }
          expect(probe[:outcomes].first.code).to eq(code)
          trace = how == :reset ? cancelled_first("collect") : uncancelled("collect")
          expect(call_trace(probe, "collect")).to eq(trace)
          expect(probe[:errors]).to eq([])
          expect(watchers).to eq([])
        end
      end
    end
  end

  describe "the failed-read decision" do
    let(:resource_type) { ConnectRPC::Falcon.const_get(:HTTP1Resource) }

    # A resource whose current RPC holds a token while its body is unread.
    def reading_resource(socket)
      resource = resource_type.new(IO::Stream(socket), progress: Async::Condition.new, generation: 0)
      resource.raw = socket
      resource.request_started(Struct.new(:body).new(Object.new))
      [resource, resource.processing_cancellation]
    end

    # A parser error whose cause is a reset, as a read that fails inside a
    # chunk line raises.
    def reset_framing_error
      Protocol::HTTP1::ProtocolError.new("framing").tap do |error|
        error.define_singleton_method(:cause) { Errno::ECONNRESET.new }
      end
    end

    def transport_errors
      [Protocol::HTTP::RemoteError.new("closed"), Errno::ECONNRESET.new, Errno::EPIPE.new,
       IO::Stream::ConnectionResetError.new("reset"), OpenSSL::SSL::SSLError.new("unexpected eof"),
       reset_framing_error]
    end

    def with_pair
      left, right = Socket.pair(:UNIX, :STREAM, 0)
      yield left, right
    ensure
      [left, right].each { |socket| AsyncHelpers::INTERNAL.raw_close(socket) }
    end

    it "signals for a transport error, or for EOF once the read side has ended" do
      reactor do
        transport_errors.each do |error|
          with_pair do |left, _right|
            resource, token = reading_resource(left)
            resource.read_failed(error)
            expect(token).to be_cancelled, error.inspect
          end
        end
        with_pair do |left, right|
          resource, token = reading_resource(left)
          resource.read_failed(EOFError.new)
          expect(token).not_to be_cancelled
          right.close
          resource.read_failed(EOFError.new)
          expect(token).to be_cancelled
        end
      end
    end

    # Ruby sets an exception raised inside a rescue clause's cause to the
    # exception being handled, which may have nothing to do with this read.
    it "keeps the outcome of malformed framing read inside a rescue of an unrelated transport error" do
      reactor do
        with_pair do |left, right|
          resource = resource_type.new(IO::Stream(left), progress: Async::Condition.new, generation: 0)
          resource.raw = left
          body = resource.connection.read_chunked_body(Protocol::HTTP::Headers.new)
          resource.request_started(Struct.new(:body).new(body))
          token = resource.processing_cancellation
          right.write("zz\r\n")
          begin
            raise Errno::EPIPE, "an unrelated write"
          rescue Errno::EPIPE
            expect { body.read }.to raise_error(Protocol::HTTP1::BadRequest) do |error|
              expect(error.cause).to be_a(Errno::EPIPE)
            end
          end
          # A later read raises the same error, with the same unrelated cause.
          expect { body.read }.to raise_error(Protocol::HTTP1::BadRequest)
          expect(resource.connection.persistent).to be(false)
          expect(token).not_to be_cancelled
          expect(resource.instance_variable_get(:@peer_gone)).to be_nil
        end
      end
    end

    it "never signals while input hygiene reads, for any transport error or EOF" do
      reactor do
        [*transport_errors, EOFError.new].each do |error|
          with_pair do |left, right|
            resource, token = reading_resource(left)
            right.close
            resource.hygiene = true
            resource.read_failed(error)
            expect(token).not_to be_cancelled, error.inspect
          end
        end
      end
    end

    it "never signals once the resource has failed raw TCP itself, for any transport error or EOF" do
      reactor do
        [*transport_errors, EOFError.new].each do |error|
          with_pair do |left, _right|
            resource, token = reading_resource(left)
            resource.send(:fail_raw)
            resource.read_failed(error)
            expect(token).not_to be_cancelled, error.inspect
          end
        end
      end
    end
  end

  describe "hard stop" do
    stops = {
      "close(grace: 0)" => ->(_task, host, _resource) { expect(host.close(grace: 0)).to be(false) },
      "an expired drain grace" => lambda do |task, host, resource|
        closing = task.async(finished: false) { host.close(grace: 0.3) }
        wait_until(task, "drain started") { resource.draining }
        expect(closing.wait).to be(false)
      end,
      "an owner abort" => ->(_task, host, _resource) { host.abort }
    }

    stops.each do |label, stop|
      it "cancels Context before a parked handler resumes on #{label}, with no watcher running" do
        reactor do |task|
          probe = cancellation_probe
          watchers = observe_watchers
          with_cancellation_host(probe) do |host, peer|
            # A client stream whose upload is still open has no watcher.
            peer.write(call_bytes(:collect, "a", finish: false))
            expect(probe[:entered].dequeue).to eq("collect")
            resource = resources(host).first
            expect(probe[:contexts]["collect"]).not_to be_cancelled
            instance_exec(task, host, resource, &stop)
            wait_until(task, "retirement") { resource.send(:retirement_completed?) }
            expect(call_trace(probe, "collect")).to eq(cancelled_first("collect"))
            expect(watchers).to eq([])
          end
        end
      end

      it "cancels Context before a parked handler resumes on #{label}, after its watcher saw a pipelined byte" do
        reactor do |task|
          probe = cancellation_probe
          watchers = observe_watchers
          with_cancellation_host(probe) do |host, peer|
            peer.write(call_bytes(:unary, "hold-stop"))
            expect(probe[:entered].dequeue).to eq("hold-stop")
            wait_state(task, watchers, :waiting)
            peer.write("P")
            wait_state(task, watchers, :stopped_pipelined)
            resource = resources(host).first
            instance_exec(task, host, resource, &stop)
            wait_until(task, "retirement") { resource.send(:retirement_completed?) }
            expect(call_trace(probe, "hold-stop")).to eq(cancelled_first("hold-stop"))
          end
        end
      end
    end

    # Retirement's task cancel resumes the handler, whose detach would stop a
    # still waiting watcher as stopped_complete. Retirement is held after raw
    # failure until the watcher has woken on the shutdown's EOF, so the
    # watcher itself classifies that EOF after raw failure.
    it "stops a live watcher as stopped_local, never signalled, when a hard stop cancels its call" do
      reactor do |task|
        probe = cancellation_probe
        watchers = observe_watchers
        with_cancellation_host(probe) do |host, peer|
          peer.write(call_bytes(:unary, "hold-live"))
          expect(probe[:entered].dequeue).to eq("hold-live")
          wait_state(task, watchers, :waiting)
          resource = resources(host).first
          woken = []
          allow(resource).to receive(:fail_raw).and_wrap_original do |fail_raw|
            fail_raw.call
            next unless woken.empty?

            begin
              current = Async::Task.current
              current.with_timeout(2) { current.yield while watchers.first.state == :waiting }
            rescue Async::TimeoutError
              nil
            ensure
              woken << watchers.first.state
            end
          end
          expect(host.close(grace: 0)).to be(false)
          expect(woken).to eq([:stopped_local])
          expect(call_trace(probe, "hold-live")).to eq(cancelled_first("hold-live"))
          expect(watchers.first.state).to eq(:stopped_local)
        end
      end
    end

    # A listener's interruption is retained per connection, so it skips
    # neither another connection's signal nor any retirement step.
    it "signals a sibling connection and completes retirement when a listener is interrupted" do
      reactor do |task|
        probe = cancellation_probe
        probe[:listeners]["hold-escape"] = -> { raise Async::Cancel, "listener interrupted" }
        with_cancellation_host(probe) do |host, peer, origin|
          sibling = ConnectH1Wire.new(origin)
          peer.write(call_bytes(:unary, "hold-escape"))
          expect(probe[:entered].dequeue).to eq("hold-escape")
          sibling.write(call_bytes(:unary, "hold-sibling"))
          expect(probe[:entered].dequeue).to eq("hold-sibling")
          served = resources(host).dup
          expect(served.size).to eq(2)
          expect(host.close(grace: 0)).to be(false)
          expect(call_trace(probe, "hold-escape")).to eq(cancelled_first("hold-escape"))
          expect(call_trace(probe, "hold-sibling")).to eq(cancelled_first("hold-sibling"))
          served.each do |resource|
            wait_until(task, "retirement") { resource.send(:retirement_completed?) }
            expect(resource.raw).to be_closed
          end
        ensure
          sibling&.close
        end
      end
    end

    # The handler's read is blocked on the socket. Retirement's own signal is
    # muted, and retirement waits after raw failure until that read has
    # failed, so the handler task's cancel cannot reach it first. The failed
    # read must not signal: only retirement owns the signal after raw failure.
    it "does not signal from a read that raw failure fails" do
      reactor do |task|
        probe = cancellation_probe
        with_cancellation_host(probe) do |host, peer|
          reading_collect(task, probe, peer)
          resource = resources(host).first
          token = resource.instance_variable_get(:@source).token
          classified = Async::Queue.new
          after_read = []
          allow(resource).to receive(:cancel_processing).and_return([])
          allow(resource).to receive(:read_failed).and_wrap_original do |read_failed, error|
            read_failed.call(error)
          ensure
            classified.enqueue(error)
          end
          held = false
          allow(resource).to receive(:fail_raw).and_wrap_original do |fail_raw|
            fail_raw.call
            unless held
              held = true
              classified.dequeue
              after_read << token.cancelled?
            end
          end
          expect(host.close(grace: 0)).to be(false)
          expect(after_read).to eq([false])
          expect(token).not_to be_cancelled
        end
      end
    end
  end
end

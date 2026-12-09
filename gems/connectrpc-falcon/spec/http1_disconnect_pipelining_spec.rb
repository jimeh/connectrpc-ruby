# frozen_string_literal: true

require_relative "support/http1_cancellation"

# Detection never consumes or parses a pipelined next request, and normal
# completion or a graceful drain never cancels, as on Go's net/http.
RSpec.describe "Falcon HTTP/1.1 disconnect detection with pipelining and completion" do
  include HTTP1CancellationHelpers

  def read_unary(peer)
    status, fields = peer.head
    [status, fixed_body(peer, fields)]
  end

  def read_buffer(resource) = resource.connection.stream.instance_variable_get(:@read_buffer)

  [false, true].each do |secure|
    transport = secure ? "TLS" : "TCP"

    it "ends detection without a signal on a pipelined byte and answers that request, #{transport}" do
      reactor do |task|
        probe = cancellation_probe
        watchers = observe_watchers
        with_cancellation_host(probe, secure: secure) do |_host, peer|
          peer.write(call_bytes(:unary, "hold-first"))
          expect(probe[:entered].dequeue).to eq("hold-first")
          wait_state(task, watchers, :waiting)
          peer.write(call_bytes(:unary, "second"))
          wait_state(task, watchers, :stopped_pipelined)
          probe[:release]["hold-first"].enqueue(true)
          status, body = read_unary(peer)
          expect(status).to eq(200)
          expect(body).to include("hold-first")
          status, body = read_unary(peer)
          expect(status).to eq(200)
          expect(body).to include("second")
          wait_until(task, "both calls finished") { probe[:outcomes].size == 2 }
          expect(call_trace(probe, "hold-first")).to eq(uncancelled("hold-first"))
          expect(probe[:outcomes].map(&:code)).to eq(%w[OK OK])
          expect(watchers.map(&:state)).to eq(%i[stopped_pipelined stopped_complete])
        end
      end
    end

    it "cancels the current call past a parser-buffered request, which then starts cancelled, #{transport}" do
      reactor do |task|
        probe = cancellation_probe
        watchers = observe_watchers
        with_cancellation_host(probe, secure: secure) do |host, peer|
          # The second request's framed body stays unread at its dispatch, so
          # its own watcher never starts; only the connection's gone state
          # can cancel it.
          peer.write(call_bytes(:unary, "hold-first") + call_bytes(:collect, "second", names: %w[a b]))
          expect(probe[:entered].dequeue).to eq("hold-first")
          wait_state(task, watchers, :waiting)
          resource = resources(host).first
          expect(read_buffer(resource)).to include("POST #{HTTP1CancellationHelpers::COLLECT.path} HTTP/1.1")
          depart(peer, secure ? :close_notify : :half_close)
          wait_event(task, probe, [:listener, "hold-first"])
          expect(watchers.first.state).to eq(:signalled)
          probe[:release]["hold-first"].enqueue(true)
          status, body = read_unary(peer)
          expect(status).to eq(499)
          expect(body).to include("canceled")
          expect(peer.head.first).to eq(200)
          expect(peer.body).to include("canceled")
          wait_until(task, "both calls finished") { probe[:outcomes].size == 2 }
          expect(probe[:outcomes].map(&:code)).to eq(%w[canceled canceled])
          expect(probe[:events]).not_to include([:entered, "collect"])
          expect(watchers.size).to eq(1)
          expect(probe[:errors]).to eq([])
        end
      end
    end

    it "keeps the current call uncancelled when the client pipelines then half-closes, #{transport}" do
      reactor do |task|
        probe = cancellation_probe
        watchers = observe_watchers
        with_cancellation_host(probe, secure: secure) do |_host, peer|
          peer.write(call_bytes(:unary, "hold-first"))
          expect(probe[:entered].dequeue).to eq("hold-first")
          wait_state(task, watchers, :waiting)
          peer.write(call_bytes(:unary, "hold-second"))
          wait_state(task, watchers, :stopped_pipelined)
          depart(peer, secure ? :close_notify : :half_close)
          probe[:release]["hold-first"].enqueue(true)
          status, body = read_unary(peer)
          expect(status).to eq(200)
          expect(body).to include("hold-first")
          # The second call's watcher reads the EOF as soon as core has read
          # its body, so core cancels it before its handler runs.
          status, body = read_unary(peer)
          expect(status).to eq(499)
          expect(body).to include("canceled")
          wait_until(task, "both calls finished") { probe[:outcomes].size == 2 }
          expect(call_trace(probe, "hold-first")).to eq(uncancelled("hold-first"))
          expect(probe[:events]).not_to include([:entered, "hold-second"])
          expect(probe[:outcomes].map(&:code)).to eq(%w[OK canceled])
          expect(watchers.map(&:state)).to eq(%i[stopped_pipelined signalled])
        end
      end
    end

    it "stops a waiting watcher at normal completion and never signals its source, #{transport}" do
      reactor do |task|
        probe = cancellation_probe
        watchers = observe_watchers
        with_cancellation_host(probe, secure: secure) do |host, peer|
          peer.write(call_bytes(:unary, "hold-done"))
          expect(probe[:entered].dequeue).to eq("hold-done")
          wait_state(task, watchers, :waiting)
          resource = resources(host).first
          token = resource.instance_variable_get(:@source).token
          # The connection task holds the response before its head write, so
          # next_request cannot be what stops the watcher.
          held = Async::Queue.new
          gate = Async::Queue.new
          first = true
          allow(resource.connection).to receive(:write_response).and_wrap_original do |write, *args|
            if first
              first = false
              held.enqueue(true)
              gate.dequeue
            end
            write.call(*args)
          end
          probe[:release]["hold-done"].enqueue(true)
          held.dequeue
          expect(watchers.first.state).to eq(:stopped_complete)
          expect(resource.processing?).to be(false)
          # Detach released the source, so a hard-stop signal now changes
          # nothing for the completed call.
          expect(resource.cancel_processing).to eq([])
          expect(token).not_to be_cancelled
          gate.enqueue(true)
          expect(read_unary(peer).first).to eq(200)
          expect(peer.raw).not_to be_closed
          peer.write(call_bytes(:unary, "after"))
          status, body = read_unary(peer)
          expect(status).to eq(200)
          expect(body).to include("after")
          depart(peer, :close)
          wait_until(task, "connection retired") { resource.send(:retirement_completed?) }
          expect(watchers.first.state).to eq(:stopped_complete)
          expect(token).not_to be_cancelled
          expect(call_trace(probe, "hold-done")).to eq(uncancelled("hold-done"))
          expect(probe[:outcomes].map(&:code)).to eq(%w[OK OK])
        end
      end
    end

    # One parked loop per connection runs every watcher. Calls that held and
    # that never yielded each stop their watcher inside its wait. Neither may
    # leave the loop unable to watch the connection's next call.
    it "still cancels a later keep-alive call after earlier watchers stopped, #{transport}" do
      reactor do |task|
        probe = cancellation_probe
        watchers = observe_watchers
        with_cancellation_host(probe, secure: secure) do |host, peer|
          peer.write(call_bytes(:unary, "hold-done"))
          expect(probe[:entered].dequeue).to eq("hold-done")
          wait_state(task, watchers, :waiting)
          probe[:release]["hold-done"].enqueue(true)
          expect(read_unary(peer).first).to eq(200)
          peer.write(call_bytes(:unary, "plain"))
          expect(read_unary(peer).first).to eq(200)
          peer.write(call_bytes(:unary, "hold-gone"))
          expect(probe[:entered].dequeue).to eq("hold-gone")
          wait_state(task, watchers, :waiting, index: 2)
          depart(peer, secure ? :close_notify : :half_close)
          wait_event(task, probe, [:listener, "hold-gone"])
          probe[:release]["hold-gone"].enqueue(true)
          status, body = read_unary(peer)
          expect(status).to eq(499)
          expect(body).to include("canceled")
          expect(watchers.map(&:state)).to eq(%i[stopped_complete stopped_complete signalled])
          resource = resources(host).first
          expect(resource.instance_variable_get(:@watch_loops).size).to eq(1)
          expect(call_trace(probe, "hold-done")).to eq(uncancelled("hold-done"))
          expect(call_trace(probe, "hold-gone")).to eq(cancelled_first("hold-gone"))
          expect(probe[:outcomes].map(&:code)).to eq(%w[OK OK canceled])
          # The departed connection retires while the server runs on, and
          # retirement ends its watcher task, which the session would not.
          wait_until(task, "connection retired") { resource.instance_variable_get(:@retirement_completed) }
          expect(resource.instance_variable_get(:@watch_loops).map { |watch_loop| watch_loop.task.finished? })
            .to eq([true])
        end
      end
    end

    it "keeps Context uncancelled through a graceful drain whose call finishes within grace, #{transport}" do
      reactor do |task|
        probe = cancellation_probe
        watchers = observe_watchers
        with_cancellation_host(probe, secure: secure) do |host, peer|
          peer.write(call_bytes(:watch, "hold-drain"))
          expect(probe[:entered].dequeue).to eq("hold-drain")
          wait_state(task, watchers, :waiting)
          resource = resources(host).first
          closing = task.async(finished: false) { host.close(grace: 5) }
          wait_until(task, "drain started") { resource.draining }
          expect(probe[:contexts]["hold-drain"]).not_to be_cancelled
          probe[:release]["hold-drain"].enqueue(true)
          expect(peer.head.first).to eq(200)
          expect(peer.body).to include("hold-drain")
          expect(closing.wait).to be(true)
          expect(call_trace(probe, "hold-drain")).to eq(uncancelled("hold-drain"))
          expect(probe[:outcomes].map(&:code)).to eq(["OK"])
          expect(probe[:deliveries]).to eq([:completed])
          expect(watchers.map(&:state)).to eq([:stopped_complete])
        end
      end
    end
  end
end

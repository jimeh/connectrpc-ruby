# frozen_string_literal: true

# Over HTTP/2 the stream's output task closes a Rack fallback body and relays
# its interruptions to the request task. Retirement has the stream's dispatch
# worker stop that output and force the cancellation through once if the
# output deferred it. A closer that already took on a deferral of a relayed
# cancellation before retirement started is still forced through that one
# stop, so completion ends within close(grace:).
RSpec.describe "Falcon Rack fallback completion under HTTP/2 retirement" do
  it "bounds forced retirement while the output task closer already relays a deferred cancellation" do
    reactor do |task|
      entered = Async::Queue.new
      release = Async::Queue.new
      requests = Async::Queue.new
      readers = []
      events = []
      rack = lambda do |env|
        requests.enqueue(Async::Task.current)
        env["rack.response_finished"] << lambda do |*|
          Async::Task.current.defer_cancel do
            entered.enqueue(true)
            release.dequeue
            events << :released
          end
        rescue Async::Cancel
          events << :cancelled
          raise
        end
        body = Protocol::HTTP::Body::Buffered.wrap(["body"])
        body.define_singleton_method(:read) do
          readers << Async::Task.current
          super()
        end
        [200, { "content-type" => "text/plain" }, body]
      end
      falcon(rack_app: rack) do |host, origin|
        pending = task.async do
          h2(origin, "/fallback")
        rescue StandardError => e
          e
        end
        request_task = requests.dequeue
        entered.dequeue
        closer = readers.last
        # The closer relays this cancellation; the request task defers it and
        # the closer takes on that deferral.
        closer.cancel
        wait_observed(task, "the closer's deferral", ->(seen) { seen == [true, true] }) do
          [request_task.cancel_deferred?, closer.cancel_deferred?]
        end
        task.with_timeout(2) { host.close(grace: 0.03) }
        expect(task.with_timeout(2) { request_task.wait }).to be_nil
        expect(request_task).to be_cancelled
        expect(events).to eq([:cancelled])
        expect(task.with_timeout(2) { closer.wait }).to be_nil
        expect(closer).to be_cancelled
      ensure
        release&.enqueue(true)
        pending&.stop
      end
    end
  end
end

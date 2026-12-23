# frozen_string_literal: true

require "protocol/rack"
require_relative "../../connectrpc-async/spec/support/connection_peer"
require_relative "../../connectrpc-async/spec/support/streaming_body_examples"

# A Rack body without `each`, which writes to the stream that it is called
# with. Falcon runs the app behind its RackGuard; the Async Host runs it behind
# protocol-rack's adapter, whose bundle this one carries.
RSpec.describe "Rack streaming body" do
  def streaming_app(body, probe)
    lambda do |env|
      env["rack.response_finished"] << ->(_env, _status, _headers, error) { probe.finished << error }
      streaming = body.dup
      streaming.define_singleton_method(:close) { probe.close! }
      [200, {}, streaming]
    end
  end

  describe "on Falcon" do
    def with_streaming_host(body, probe, **)
      falcon(rack_app: streaming_app(body, probe), **) { |host, origin| yield host, URI(origin).port }
    end

    include_examples "a streaming fallback body"
  end

  describe "on the Async Host" do
    def with_streaming_host(body, probe, **)
      fallback = Protocol::Rack::Adapter.new(streaming_app(body, probe))
      host = ConnectRPC::Async::Host.new(server: server, fallback: fallback, **).start
      yield host, host.port
    ensure
      host&.close(grace: 0)
    end

    include_examples "a streaming fallback body"
  end

  describe "over Falcon's HTTP/1.1" do
    include StreamingBodyHelpers

    def page(origin)
      raw = IO::Endpoint.tcp("127.0.0.1", URI(origin).port).connect
      connection = Async::HTTP::Protocol::HTTP11.client(raw)
      request = Protocol::HTTP::Request["GET", "/page", {}, nil, scheme: "http", authority: "localhost"]
      response = connection.call(request)
      yield response
    ensure
      AsyncHelpers::INTERNAL.raw_close(raw)
      connection&.close
    end

    # Between the body and the client are the two sockets' buffers, which the
    # kernel keeps well under 32 MiB on loopback.
    it "writes no more than the connection's buffers ahead of the client" do
      reactor do
        mebibyte = 1 << 20
        written = received = 0
        ahead = []
        body = lambda do |stream|
          64.times do
            stream.write("x" * mebibyte)
            written += mebibyte
          end
          stream.close
        end
        probe = StreamingBodyHelpers::Probe.new([], [], nil)
        falcon(rack_app: streaming_app(body, probe)) do |_host, origin|
          page(origin) do |response|
            while (chunk = response.body.read)
              received += chunk.bytesize
              ahead << (written - received)
            end
          end
        end
        expect(received).to eq(64 * mebibyte)
        expect(ahead.max).to be < 32 * mebibyte
        expect(probe.to_a.first(2)).to eq([[nil], [:closed]])
      end
    end

    # The body writes 10 MB, which those buffers do not hold.
    {
      "the client disconnects" => ->(_host, response) { response.connection.close },
      "the host closes" => ->(host, _response) { host.close(grace: 0.05) }
    }.each do |name, ending|
      it "interrupts a waiting write when #{name}" do
        reactor do |task|
          written = []
          raised = []
          probe = StreamingBodyHelpers::Probe.new([], [], nil)
          body = ->(stream) { write_on(stream, written, raised) }
          falcon(rack_app: streaming_app(body, probe)) do |host, origin|
            page(origin) do |response|
              expect(response.body.read).to start_with("x")
              ending.call(host, response)
              wait_until(task, "the end of the body") { !raised.empty? && !probe.closes.empty? }
            end
          end
          expect(raised).to match([be < Exception])
          expect(probe.finished).to match([be_a(Exception)])
          expect(probe.closes.size).to eq(1)
        end
      end
    end

    it "closes while a body's cleanup writes and a task of it is idle" do
      reporting_reactor([]) do |task|
        written = []
        raised = []
        probe = StreamingBodyHelpers::Probe.new([], [], nil)
        body = lambda do |stream|
          Async::Task.current.async { Async::Promise.new.wait }
          write_on(stream, written, raised)
        ensure
          stream.write("farewell")
        end
        falcon(rack_app: streaming_app(body, probe)) do |host, origin|
          page(origin) do |response|
            expect(response.body.read).to start_with("x")
            task.with_timeout(5) { host.close(grace: 0.05) }
            expect([raised.size, probe.closes.size]).to eq([1, 1])
          end
        end
      end
    end

    # HTTP/1 closes the body without the cancellation that ended the response.
    it "ends the late write of a thread after the host closed" do
      reactor do
        late = Thread::Queue.new
        thread = nil
        body = lambda do |stream|
          stream.write("part")
          thread = Thread.new do
            late.pop
            stream.write("late")
          rescue StandardError, Async::Cancel => e
            e.class
          end
        end
        falcon(rack_app: streaming_app(body, StreamingBodyHelpers::Probe.new([], [], nil))) do |host, origin|
          page(origin) do |response|
            expect(response.body.read).to eq("part")
            host.close(grace: 0.05)
            late.push(true)
            expect(thread.value).to eq(Protocol::HTTP::Body::Writable::Closed)
          end
        end
      ensure
        thread&.kill&.join
      end
    end

    it "leaves the buffer of a write to the body, as IO.copy_stream needs" do
      reactor do
        body = lambda do |stream|
          buffer = +"one "
          stream.write(buffer)
          stream.write(buffer.replace("two "))
          buffer.replace("lost")
          stream.close
        end
        falcon(rack_app: streaming_app(body, StreamingBodyHelpers::Probe.new([], [], nil))) do |_host, origin|
          page(origin) { |response| expect(response.read).to eq("one two ") }
        end
      end
    end

    it "cuts the response short when the body raises" do
      reported = []
      reporting_reactor(reported) do |task|
        body = lambda do |stream|
          stream.write("part")
          raise "failed body"
        ensure
          stream.close
        end
        probe = StreamingBodyHelpers::Probe.new([], [], nil)
        falcon(rack_app: streaming_app(body, probe)) do |_host, origin|
          page(origin) { |response| expect { response.read }.to raise_error(EOFError) }
          wait_until(task, "the completion callback") { !probe.closes.empty? }
          expect(probe.finished.map(&:message)).to eq(["failed body"])
        end
      end
      expect(reported.map(&:message)).to eq(["failed body"])
    end
  end
end

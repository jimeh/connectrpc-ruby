# frozen_string_literal: true

require_relative "support/http1_helpers"
require_relative "../../connectrpc-async/spec/support/retirement_helpers"
require_relative "../../connectrpc-async/spec/support/task_tree"

# The children of a handler or fallback whose cleanup raises end with the
# connection. Async cancels them only below a task that ends with its cancel.
RSpec.describe "The tasks below a Falcon handler whose cleanup raises" do
  include ConnectH1Helpers
  include RetirementHelpers
  include TaskTree::Expectations

  let(:tree) { TaskTree.new }

  def handle
    tree.family
    tree.wait(:handler, :raise)
  end

  # Closes the host once the handler and its children wait, with a grace that
  # they outlast.
  def expect_closed(task, host)
    names = %i[handler child grandchild]
    wait_until(task, "the handler and its children") { tree.ready?(*names) }
    session = host.instance_variable_get(:@session)
    resource = session.instance_variable_get(:@resources).first
    closing = task.async(finished: false) { host.close(grace: 0.05) }
    expect_one_cancel_each(task, *names)
    expect(task.with_timeout(2) { closing.wait }).to be(false)
    expect_retired(task, resource)
    expect(session.instance_variable_get(:@state)).to eq(:closed)
  end

  it "end once the grace of a close expires on an HTTP/1.1 RPC" do
    reactor do |task|
      rpc = AsyncHelpers::ECHO::ECHO
      with_host(server(echo: ->(_message, _context) { handle }), false) do |host, peer|
        peer.write(request_head(rpc, :fixed, length: 0, media: "application/proto"))
        expect_closed(task, host)
      ensure
        tree.stop
      end
    end
  end

  # A listener runs when retirement signals the handler, before it cancels it.
  it "end when a child turns transient between the signal and the cancel of an HTTP/1.1 handler" do
    reactor do |task|
      echo = lambda do |_message, context|
        context.on_cancel { tree.tasks.fetch(:child).transient = true }
        handle
      end
      with_host(server(echo: echo), false) do |host, peer|
        peer.write(request_head(AsyncHelpers::ECHO::ECHO, :fixed, length: 0, media: "application/proto"))
        expect_closed(task, host)
      ensure
        tree.stop
      end
    end
  end

  it "end once the grace of a close expires on an HTTP/1.1 Rack fallback" do
    reactor do |task|
      falcon(rack_app: ->(_env) { handle }) do |host, origin|
        peer = ConnectH1Wire.new(origin)
        peer.write("GET /held HTTP/1.1\r\nHost: localhost\r\n\r\n")
        expect_closed(task, host)
      ensure
        tree.stop
        peer&.close
      end
    end
  end

  # A drain cancels the connection's task before retirement starts. No gate holds
  # the child, which has then failed by the time that it does.
  context "when no cleanup waits" do
    let(:tree) { TaskTree.new(%i[child grandchild]) }

    it "end within the grace of a close when they outlived an HTTP/1.1 response body" do
      body = lambda do |stream|
        tree.family
        stream.write("sent")
        stream.close
      end
      reactor do |task|
        falcon(rack_app: ->(_env) { [200, {}, body] }) do |host, origin|
          peer = ConnectH1Wire.new(origin)
          peer.write("GET /sent HTTP/1.1\r\nHost: localhost\r\n\r\n")
          expect(peer.head.first).to eq(200)
          expect(peer.body).to eq("sent")
          expect(tree).to be_ready(:child, :grandchild)
          resource = host.instance_variable_get(:@session).instance_variable_get(:@resources).first
          closing = task.async(finished: false) { host.close(grace: 30) }
          wait_until(task, "the end of both") { tree.settled?(:child, :grandchild) }
          peer.close
          expect(task.with_timeout(2) { closing.wait }).to be(true)
          expect(tree.cancels(:child, :grandchild)).to eq(child: 1, grandchild: 1)
          expect_retired(task, resource)
        ensure
          tree.stop
          peer&.close
        end
      end
    end
  end

  describe "over HTTP/2" do
    it "end once the grace of a close expires" do
      reactor do |task|
        falcon(rack_app: ->(_env) { handle }) do |host, origin|
          raw = IO::Endpoint.tcp("127.0.0.1", URI(origin).port).connect
          client = Async::HTTP::Protocol::HTTP2.client(raw)
          call = task.async(finished: false) do
            client.call(Protocol::HTTP::Request["GET", "/held", {}, nil, scheme: "http", authority: "localhost"])
          rescue StandardError => e
            e
          end
          expect_closed(task, host)
        ensure
          tree.stop
          AsyncHelpers::INTERNAL.raw_close(raw) if raw
          client&.close
          call&.wait
        end
      end
    end
  end
end

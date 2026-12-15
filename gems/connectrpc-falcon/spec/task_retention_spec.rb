# frozen_string_literal: true

require_relative "../../connectrpc-async/spec/support/task_retention"

# A finished handler task that something holds, such as the Rack request
# task's closure, must keep neither later handler tasks nor any response
# alive (#322, socketry/async#485). HTTP/1 dispatch reads the handler's
# response without a publication.
RSpec.describe "Falcon finished task retention" do
  include TaskRetention

  def session_lifetime(host) = host.instance_variable_get(:@session).instance_variable_get(:@lifetime)

  def handler_task(lifetime)
    task = Async::Task.current
    task = task.parent until task.parent.equal?(lifetime)
    task
  end

  # A keep-alive connection serves one request at a time.
  def h1_call(connection, origin, path, method: "GET", headers: {}, body: nil)
    uri = URI(origin)
    request = Protocol::HTTP::Request[method, path, headers, body && [body], scheme: uri.scheme,
                                                                             authority: uri.authority]
    response = connection.call(request)
    [response.status, response.read]
  end

  def native_call(connection, origin, marker)
    bytes = AsyncHelpers::MESSAGE.encode(AsyncHelpers::MESSAGE.new(name: marker))
    status, body = h1_call(connection, origin, AsyncHelpers::ECHO::ECHO.path,
                           method: "POST", headers: { "content-type" => "application/proto" }, body: bytes)
    [status, AsyncHelpers::MESSAGE.decode(body).name]
  end

  def rack_call(connection, origin, marker)
    status, body = h1_call(connection, origin, "/rack/#{marker}")
    [status, body.delete_prefix("rack ")]
  end

  def keep_alive_connections(origin, count)
    uri = URI(origin)
    sockets = Array.new(count) { IO::Endpoint.tcp(uri.hostname, uri.port).connect }
    connections = sockets.map { |socket| Async::HTTP::Protocol::HTTP1.client(socket) }
    yield connections
  ensure
    connections&.each(&:close)
    sockets&.each { |socket| AsyncHelpers::INTERNAL.raw_close(socket) }
  end

  # Two keep-alive connections take the calls in turn. A warm-up request on
  # each first starts every per-connection task, so the gated handlers follow
  # each other in the session's children.
  def run_ordering(ordering, task, origin, &call)
    keep_alive_connections(origin, 2) do |connections|
      connections.each { |connection| expect(call.call(connection, origin, "warm-up")).to eq([200, "warm-up"]) }
      calls = []
      start = lambda do |marker|
        index = calls.size
        calls[index - 2].wait if index >= 2
        calls << task.async { call.call(connections[index % 2], origin, marker) }
      end
      removed = lambda do |handler|
        wait_until(task, "the handler's removal") { handler.finished? && handler.parent.nil? }
      end
      handlers = ordering.run(start: start, removed: removed)
      expect(calls.map(&:wait)).to eq(ordering.markers.map { |marker| [200, marker] })
      handlers
    end
  end

  it "keeps no later handler task or response reachable from a held finished HTTP/1 native handler" do
    ordering = TaskRetention::Ordering.new(6, "h1-retention")
    lifetime = nil
    echo = lambda do |message, _context|
      ordering.handle(message.name, handler_task(lifetime))
      message
    end
    reactor do |task|
      falcon(server: server(echo: echo)) do |host, origin|
        lifetime = session_lifetime(host)
        handlers = run_ordering(ordering, task, origin) { |*arguments| native_call(*arguments) }
        expect_no_retention(handlers.first, later_ids: handlers.drop(1).map(&:object_id),
                                            markers: ordering.markers, excluded: [lifetime])
      ensure
        ordering.release_all
      end
    end
  end

  it "keeps no later handler task or response reachable from a held finished Rack fallback handler" do
    ordering = TaskRetention::Ordering.new(6, "rack-retention")
    lifetime = nil
    rack = lambda do |env|
      marker = env["PATH_INFO"].delete_prefix("/rack/")
      ordering.handle(marker, handler_task(lifetime))
      [200, { "content-type" => "text/plain" }, ["rack #{marker}"]]
    end
    reactor do |task|
      falcon(rack_app: rack) do |host, origin|
        lifetime = session_lifetime(host)
        handlers = run_ordering(ordering, task, origin) { |*arguments| rack_call(*arguments) }
        expect_no_retention(handlers.first, later_ids: handlers.drop(1).map(&:object_id),
                                            markers: ordering.markers, excluded: [lifetime])
      ensure
        ordering.release_all
      end
    end
  end

  it "keeps nothing as the Rack request task's result once its response completed" do
    request_tasks = []
    rack = lambda do |env|
      request_tasks << Async::Task.current
      env["rack.response_finished"] << ->(*) { env }
      [200, { "content-type" => "text/plain" }, ["rack request-task-marker"]]
    end
    reactor do |task|
      falcon(rack_app: rack) do |_host, origin|
        expect(http1(origin, "/request-task").values_at(0, 2)).to eq([200, "rack request-task-marker"])
        request_task = request_tasks.first
        wait_until(task, "the request task to finish") { request_task.finished? }
        expect([request_task.completed?, request_task.result]).to eq([true, nil])
      end
    end
  end
end

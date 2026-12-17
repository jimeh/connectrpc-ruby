# frozen_string_literal: true

require "stringio"
require_relative "support/perturbed_require"

# Each example pins one upstream behavior or hook. "Relied on" failures mean
# this package is broken on the installed stack. "Worked around" failures mean
# upstream fixed something; the description names the workaround to delete.
RSpec.describe "connectrpc-async upstream contract" do
  include PerturbedRequire

  def contract = AsyncHelpers::INTERNAL.const_get(:UpstreamContract)

  # Our client and server connections over a socket pair, with no resource.
  def connection_pair(task)
    left, right = Socket.pair(:UNIX, :STREAM, 0)
    server = AsyncHelpers::INTERNAL::ServerConnection.new(IO::Stream(left))
    client = AsyncHelpers::INTERNAL::ClientConnection.new(IO::Stream(right))
    preface = task.async(finished: false) { server.read_connection_preface(AsyncHelpers::INTERNAL.settings(16)) }
    client.send_connection_preface(AsyncHelpers::INTERNAL.settings(16))
    preface.wait
    server.read_in_background(parent: task)
    client.read_in_background(parent: task)
    yield server, client
  ensure
    client&.close
    server&.close
    [left, right].each { |socket| AsyncHelpers::INTERNAL.raw_close(socket) }
  end

  def open_request(server, client, body)
    response = client.create_response
    client.write_request(response, Protocol::HTTP::Request["POST", "/contract", {}, body, scheme: "http",
                                                                                          authority: "localhost"])
    [response, server.requests.dequeue]
  end

  def require_async(perturbation) = require_perturbed("connectrpc/async", perturbation)

  def expect_async_error(output, *lines)
    expect_contract_error(output, "connectrpc-async", ConnectRPC::Async::VERSION, *lines)
  end

  describe "relied on" do
    it "passes the boot-time hook checks on the installed stack" do
      expect(contract.hook_failures(contract::HOOKS)).to eq([])
    end

    it "protocol-http2 closes a stream that the peer reset with the error ResponseStream#held_reset_error " \
       "derives from the code" do
      writes = Class.new do
        def write_frame(_frame) = nil
        def flush = nil
      end
      error = ->(value) { value && [value.class, value.message, value.respond_to?(:code) ? value.code : nil] }
      codes = [Protocol::HTTP2::Error::NO_ERROR, Protocol::HTTP2::Error::REFUSED_STREAM,
               Protocol::HTTP2::Error::CANCEL, Protocol::HTTP2::Error::INTERNAL_ERROR]
      upstream = codes.to_h do |code|
        stream = Protocol::HTTP2::Client.new(writes.new).create_stream
        stream.send_headers([[":method", "GET"]], Protocol::HTTP2::END_STREAM)
        closed = nil
        stream.define_singleton_method(:closed) { |value = nil| closed = value }
        frame = Protocol::HTTP2::ResetStreamFrame.new(stream.id)
        frame.pack(code)
        stream.receive_reset_stream(frame)
        [code, error.call(closed)]
      end
      held = codes.to_h do |code|
        stream = AsyncHelpers::INTERNAL::ResponseStream.allocate
        frame = Protocol::HTTP2::ResetStreamFrame.new(1)
        frame.pack(code)
        stream.instance_variable_set(:@head_reset, frame)
        [code, error.call(stream.send(:held_reset_error, RuntimeError.new("replaced")))]
      end
      expect(held).to eq(upstream)
      expect(upstream.fetch(Protocol::HTTP2::Error::REFUSED_STREAM).first).to eq(Protocol::HTTP::RefusedError)
    end

    it "passes the boot-time list removal and iteration checks on the installed stack" do
      expect(contract.list_failures).to eq([])
    end

    it "names only tested versions that the gemspec allows" do
      gemspec = Gem::Specification.load(File.expand_path("../connectrpc-async.gemspec", __dir__))
      requirements = gemspec.runtime_dependencies.to_h { |dependency| [dependency.name, dependency.requirement] }
      contract::TESTED.each do |gem, version|
        expect(requirements.fetch(gem)).to be_satisfied_by(Gem::Version.new(version)), gem
      end
    end

    it "reports a changed, moved or missing hook with the upstream gem and version" do
      output = "async-http #{Async::HTTP::VERSION}: Async::HTTP::Protocol::HTTP2::Output#stream expected public " \
               "stream(_) from Async::HTTP::Protocol::HTTP2::Output, found private stream(_) from " \
               "Async::HTTP::Protocol::HTTP2::Output"
      failures = contract.hook_failures(
        [["async-http", "Async::HTTP::Protocol::HTTP2::Output", :stream, :public, "(_)",
          "Async::HTTP::Protocol::HTTP2::Output"],
         ["async-http", "Async::HTTP::Protocol::HTTP2::Output", :start, :public, "(parent: ?)", "Object"],
         ["async-http", "Async::HTTP::Protocol::HTTP2::Missing", :start, :public, "()", "Object"]]
      )
      expect(failures[0]).to eq(output)
      expect(failures[1]).to end_with("found public start(parent: ?) from Async::HTTP::Protocol::HTTP2::Output")
      expect(failures[2]).to end_with("found nothing")
    end

    it "reports a hook for a gem without a known version constant as an unknown version" do
      failures = contract.hook_failures([["unlisted-gem", "Async::HTTP::Protocol::HTTP2::Missing", :start, :public,
                                          "()", "Object"]])
      expect(failures).to eq(["unlisted-gem (unknown version): Async::HTTP::Protocol::HTTP2::Missing#start " \
                              "expected public start() from Object, found nothing"])
    end

    it "dispatches incoming streams through create_stream, so the server builds our RequestStream" do
      reactor do |task|
        connection_pair(task) do |server, client|
          response, incoming = open_request(server, client, Protocol::HTTP::Body::Buffered.wrap(["hello"]))
          expect(incoming.stream).to be_a(AsyncHelpers::INTERNAL::RequestStream)
          expect(response.stream).to be_a(AsyncHelpers::INTERNAL::ResponseStream)
        end
      end
    end

    it "stores request input in @input and the declared length in @length for upstream readers" do
      reactor do |task|
        connection_pair(task) do |server, client|
          _, incoming = open_request(server, client, Protocol::HTTP::Body::Buffered.wrap(["hello"]))
          stream = incoming.stream
          expect(stream.input).to be_a(AsyncHelpers::INTERNAL::Ingress)
          expect(stream.wait_for_input).to equal(stream.input)
          expect(stream.declared_length).to eq(5)
        end
      end
    end

    # Host admission refuses a stream at HEADERS once upstream has enqueued it.
    it "enqueues a valid request inside Request::Stream#receive_initial_headers after setting its headers" do
      reactor do |task|
        connection_pair(task) do |server, client|
          seen = []
          spy = Module.new do
            define_method(:receive_initial_headers) do |headers, end_stream|
              queued = connection.requests.size
              result = super(headers, end_stream)
              seen << [id, connection.requests.size - queued, !request&.headers.nil?, enqueued?]
              result
            end
          end
          server.define_singleton_method(:create_stream) do |*arguments, &block|
            super(*arguments, &block).tap { |stream| stream.extend(spy) }
          end
          _, incoming = open_request(server, client, Protocol::HTTP::Body::Buffered.wrap(["hello"]))
          expect(seen).to eq([[incoming.stream.id, 1, true, true]])

          # A duplicate single-value field fails structured validation with 400.
          rejected = client.next_stream_id
          frame = Protocol::HTTP2::HeadersFrame.new(rejected, Protocol::HTTP2::END_STREAM)
          fields = [[":method", "POST"], [":scheme", "http"], [":authority", "localhost"], [":path", "/contract"],
                    %w[content-type a/b], %w[content-type c/d]]
          client.write_frames do |framer|
            frame.pack(client.encode_headers(fields), maximum_size: client.maximum_frame_size)
            framer.write_frame(frame)
          end
          wait_until(task, "rejected HEADERS processed; seen #{seen}") { seen.size == 2 }
          expect(seen.last).to eq([rejected, 0, false, false])
          expect(server.requests.size).to eq(0)
        end
      end
    end

    it "lets upstream Stream#closed stop the Output that send_body stores in @output" do
      reactor do |task|
        connection_pair(task) do |server, client|
          response, incoming = open_request(server, client, Protocol::HTTP::Body::Buffered.wrap(["hello"]))
          incoming.send_response(Protocol::HTTP::Response[200, {}, Protocol::HTTP::Body::Writable.new])
          output = incoming.stream.response_task
          expect(output).to be_alive
          response.stream.send_reset_stream(Protocol::HTTP2::Error::CANCEL)
          output.wait
          expect(output).to be_cancelled
        end
      end
    end

    it "lets upstream start_connection reuse the reader that read_in_background stores in @reader" do
      reactor do |task|
        connection_pair(task) do |_server, client|
          expect(client.reader_task).to be_alive
          expect(client.start_connection).to equal(client.reader_task)
        end
      end
    end

    it "lets upstream Output#stop stop the task that Output#start stores in @task" do
      reactor do |task|
        stream = Object.new
        stream.define_singleton_method(:finish_output) { |_error = nil| nil }
        output = AsyncHelpers::INTERNAL::Output.new(stream, Protocol::HTTP::Body::Writable.new)
        started = nil
        output.start(parent: task) { |owned| started = owned }
        expect(started).to be_alive
        output.stop(nil)
        started.wait
        expect(started).to be_cancelled
      end
    end

    it "lets upstream Output#window_updated wake our Output#write copy through @guard and @window_updated" do
      reactor do |task|
        size = 0
        sent = []
        connection = Mutex.new
        connection.define_singleton_method(:retiring?) { false }
        stream = Object.new
        stream.define_singleton_method(:connection) { connection }
        stream.define_singleton_method(:closed?) { false }
        stream.define_singleton_method(:available_frame_size) { size }
        stream.define_singleton_method(:send_data) { |chunk, maximum_size:| sent << [chunk, maximum_size] }
        output = AsyncHelpers::INTERNAL::Output.new(stream, Protocol::HTTP::Body::Writable.new)
        writer = task.async { output.write("credit") }
        expect(writer).to be_alive
        size = 4
        output.window_updated(4)
        writer.wait
        expect(sent).to eq([["cred", 4], ["it", 4]])
      end
    end

    it "routes every frame write through our guard and never acquires async-http's @write_frame_guard" do
      upstream = {}.compare_by_identity
      owned = {}.compare_by_identity
      acquired = []
      trace = TracePoint.new(:return, :call) do |event|
        if event.event == :return && event.method_id == :initialize
          case event.defined_class.name
          when "Async::HTTP::Protocol::HTTP2::Connection"
            upstream[event.self.instance_variable_get(:@write_frame_guard)] = true
          when "ConnectRPC::Async::Internal::Connection"
            owned[event.self.instance_variable_get(:@frame_guard)] = true
          end
        elsif event.event == :call && event.defined_class == Async::Semaphore &&
              %i[acquire async wait].include?(event.method_id)
          acquired << :upstream if upstream.key?(event.self)
          acquired << :owned if owned.key?(event.self)
        end
      end
      trace.enable do
        reactor do
          host = ConnectRPC::Async::Host.new(server: server).start
          origin = "http://127.0.0.1:#{host.port}"
          transport = ConnectRPC::Async::Transport.new(origin: origin)
          message = AsyncHelpers::MESSAGE.new(name: "frame guard")
          expect(client(transport, origin).echo(message).message).to eq(message)
        ensure
          transport&.close
          host&.close
        end
      end
      expect([upstream.size, owned.size]).to eq([2, 2])
      expect(acquired).to include(:owned)
      expect(acquired).not_to include(:upstream)
    end
  end

  describe "relied on by dynamic receive windows" do
    let(:connection) do
      framer = Object.new
      framer.define_singleton_method(:write_frame) { |_frame| nil }
      framer.define_singleton_method(:flush) { nil }
      Protocol::HTTP2::Client.new(framer)
    end

    def window = Protocol::HTTP2::Settings::INITIAL_WINDOW_SIZE

    it "counts every DATA frame in consume_local_window, before the stream lookup, even for a closed stream" do
      seen = []
      connection.define_singleton_method(:consume_local_window) do |frame|
        seen << frame.stream_id
        super(frame)
      end
      connection.next_stream_id
      frame = Protocol::HTTP2::DataFrame.new(1)
      frame.pack("x" * 10)
      connection.receive_data(frame)
      expect([seen, connection.local_window.used]).to eq([[1], 10])
    end

    it "acknowledges appended local SETTINGS in order, so append order must be wire order" do
      settings = connection.local_settings
      settings.append([[window, 131_072]])
      settings.append([[window, 262_144]])
      expect(settings.pending.initial_window_size).to eq(262_144)
      expect(settings.acknowledge).to eq([[window, 131_072]])
      expect(settings.initial_window_size).to eq(131_072)
    end

    it "changes a window's available credit by a capacity change and rejects one past the RFC maximum" do
      local = Protocol::HTTP2::Window.new(65_536)
      local.consume(65_536)
      local.capacity = 131_072
      expect([local.capacity, local.available]).to eq([131_072, 65_536])
      expect { local.capacity = Protocol::HTTP2::MAXIMUM_ALLOWED_WINDOW_SIZE + 65_537 }
        .to raise_error(Protocol::HTTP2::FlowControlError)
    end
  end

  describe "relied on by HTTP/1.1 read-ahead" do
    def read_buffer(stream) = stream.instance_variable_get(:@read_buffer)

    def expect_mutable(buffer)
      expect(buffer).to be_a(String)
      expect(buffer).not_to be_frozen
    end

    it "keeps a mutable String in @read_buffer at rest, and serves appended bytes before reading the socket" do
      left, right = Socket.pair(:UNIX, :STREAM, 0)
      stream = IO::Stream(left)
      expect_mutable(read_buffer(stream))
      right.write("head\r\nabc")
      expect(stream.gets("\r\n")).to eq("head\r\n")
      expect_mutable(read_buffer(stream))
      expect(stream.read_partial(2)).to eq("ab")
      expect_mutable(read_buffer(stream))
      expect(stream.read_partial).to eq("c")
      expect_mutable(read_buffer(stream))
      allow(left).to receive(:read_nonblock).and_call_original
      read_buffer(stream) << "next\r\nxyz"
      expect(stream.gets("\r\n")).to eq("next\r\n")
      expect(stream.read_partial).to eq("xyz")
      expect(left).not_to have_received(:read_nonblock)
    ensure
      [left, right].each { |socket| AsyncHelpers::INTERNAL.raw_close(socket) }
    end

    it "reports a frozen or non-String @read_buffer as an io-stream failure" do
      [[String.new.freeze, "a frozen String"], [Object.new, "Object"]].each do |buffer, found|
        allow(IO::Stream::Buffered).to receive(:new).and_wrap_original do |constructor, *args|
          constructor.call(*args).tap { |stream| stream.instance_variable_set(:@read_buffer, buffer) }
        end
        expect(contract.read_buffer_failures).to eq(
          ["io-stream #{IO::Stream::VERSION}: IO::Stream::Buffered @read_buffer expected a mutable String, " \
           "found #{found}"]
        )
      end
    end
  end

  describe "relied on by the owned HTTP/1 client stream" do
    # HTTP1Stream implements only the stream calls protocol-http1 makes.
    stream_calls = %i[gets read readpartial write flush close close_read close_write]

    let(:recorder) do
      Class.new(BasicObject) do
        def initialize(target, calls)
          @target = target
          @calls = calls
        end

        def method_missing(name, ...)
          @calls << name
          @target.__send__(name, ...)
        end

        def respond_to_missing?(name, include_private = false)
          @calls << :"respond_to?(#{name})"
          @target.respond_to?(name, include_private)
        end
      end
    end

    it "defines every stream call protocol-http1 makes" do
      stream_class = AsyncHelpers::INTERNAL.const_get(:HTTP1Stream)
      expect(stream_calls.reject { |name| stream_class.public_method_defined?(name) }).to eq([])
    end

    it "protocol-http1 drives chunked and fixed exchanges and close with only those stream calls" do
      left, right = Socket.pair(:UNIX, :STREAM, 0)
      left.timeout = 5
      right.write("HTTP/1.1 200 OK\r\ntransfer-encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n" \
                  "HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\nhi")
      calls = []
      stream = AsyncHelpers::INTERNAL.const_get(:HTTP1Stream).new(left)
      connection = Protocol::HTTP1::Connection.new(recorder.new(stream, calls))
      bodies = Array.new(2) do
        connection.write_request("localhost", "POST", "/contract", "HTTP/1.1", {})
        connection.write_body("HTTP/1.1", Protocol::HTTP::Body::Buffered.wrap(["x"]))
        connection.read_response("POST")[4].join
      end
      connection.close
      expect(bodies).to eq(%w[abc hi])
      expect(calls.uniq - stream_calls).to eq([])
    ensure
      [left, right].each { |socket| AsyncHelpers::INTERNAL.raw_close(socket) }
    end
  end

  describe "perturbed at require" do
    it "fails require by name when a hook changes visibility or signature" do
      output = require_async(<<~RUBY)
        Async::HTTP::Protocol::HTTP2::Output.send(:public, :stream)
        Async::HTTP::Protocol::HTTP2::Output.class_eval { def start(parent) = parent }
      RUBY
      output_class = "Async::HTTP::Protocol::HTTP2::Output"
      expect_async_error(
        output,
        "async-http #{Async::HTTP::VERSION}: #{output_class}#stream expected private stream(_) from " \
        "#{output_class}, found public stream(_) from #{output_class}",
        "async-http #{Async::HTTP::VERSION}: #{output_class}#start expected public start(parent: ?) from " \
        "#{output_class}, found public start(_) from #{output_class}",
        "Verified with async #{contract::TESTED.fetch('async')}",
        "See https://github.com/jimeh/connectrpc-ruby/issues/68."
      )
    end

    it "fails require by name, before ListUnlink wraps it, when async's List#remove! changes shape" do
      output = require_async(<<~RUBY)
        Async::List.class_eval do
          def remove!(node, *) = super(node)
          public :remove!
        end
      RUBY
      expect_async_error(
        output,
        "async #{Async::VERSION}: Async::List#remove! expected private remove!(_) from Async::List, " \
        "found public remove!(_, *) from Async::List"
      )
    end

    # Async::List#remove! keeps its shape, so only the behavioral check sees
    # that task removal no longer reaches ListUnlink.
    it "fails require by name when async's Children removes a task without the wrapped List#remove!" do
      output = require_async("Async::Children.send(:alias_method, :remove!, :remove!)")
      expect_async_error(
        output,
        "async #{Async::VERSION}: Async::Node#consume expected the removed child detached with a nil tail and " \
        "its siblings linked, found tail kept"
      )
    end

    it "fails require by name when async's List#each follows a removed node's tail" do
      output = require_perturbed("connectrpc/async", <<~RUBY, finally: <<~CHECK)
        Async::List.class_eval do
          def each
            return to_enum unless block_given?

            current = tail
            until current.nil? || current.equal?(self)
              yield current
              current = current.tail
            end
            self
          end
        end
      RUBY
        parent = Async::Node.new
        children = Array.new(4) { Async::Node.new(parent) }
        visited = []
        parent.children.each do |child|
          visited << children.index(child)
          child.consume if children.index(child).even?
        end
        active = ConnectRPC::Async.const_get(:Internal)::ListUnlink.active?
        puts "after the failed require: active=\#{active} visited=\#{visited.join(',')}"
      CHECK
      # A rescued failure must not leave the rejected patch clearing tails.
      expect(output).to include("after the failed require: active=false visited=0,1,2,3")
      expect_async_error(
        output,
        "async #{Async::VERSION}: Async::List#each expected to visit children 0, 1, 2, 3 and leave 1, 3 linked " \
        "while Async::Node#consume removes 0 and 2, found visited 0 and left 1, 2, 3 linked"
      )
    end

    # The checks run with the patch on trial on their own fiber, so no exit
    # from them, even one past StandardError, leaves it active elsewhere.
    it "never shows another thread the patch while its checks run, nor keeps it after they escape" do
      output = require_perturbed("connectrpc/async", <<~RUBY)
        halt = Class.new(Exception) # rubocop:disable Lint/InheritException
        Async::Node.class_eval do
          define_method(:consume) do
            unlink = ConnectRPC::Async.const_get(:Internal)::ListUnlink
            seen = Thread.new { unlink.active? }.value
            at_exit { puts "another thread saw active=\#{seen}; after the escape active=\#{unlink.active?}" }
            raise halt
          end
        end
      RUBY
      expect(output).to include("another thread saw active=false; after the escape active=false")
      expect(output).not_to include("loaded")
    end

    it "activates the patch when a retried require passes the checks a transient error failed" do
      output = require_perturbed("connectrpc/async", <<~RUBY, finally: <<~CHECK)
        Async::Children.prepend(Module.new do
          define_method(:each) do |&block|
            raise IOError, "transient" unless $retried

            super(&block)
          end
        end)
      RUBY
        $retried = true
        begin
          require "connectrpc/async"
          puts "retry loaded active=\#{ConnectRPC::Async.const_get(:Internal)::ListUnlink.active?}"
        rescue StandardError => e
          puts "retry failed: \#{e.message}"
        end
      CHECK
      expect(output).to include("Async::List#each while Async::Node#consume removes raised IOError: transient")
      expect(output).to include("retry loaded active=true")
    end

    it "fails require by name when the Async::List probe raises" do
      output = require_async(<<~RUBY)
        Async::List::Node.class_eval do
          def initialize(owner) = super()
        end
      RUBY
      expect_async_error(output, "async #{Async::VERSION}: Async::List probe raised ArgumentError")
    end

    it "fails require by name when io-stream no longer keeps a mutable read buffer" do
      output = require_async(<<~RUBY)
        require "io/stream"
        IO::Stream::Buffered.prepend(Module.new do
          def initialize(...)
            super
            @read_buffer = String.new.freeze
          end
        end)
      RUBY
      expect_async_error(
        output,
        "io-stream #{IO::Stream::VERSION}: IO::Stream::Buffered @read_buffer expected a mutable String, " \
        "found a frozen String"
      )
    end
  end

  describe "worked around" do
    let(:framer) do
      Class.new do
        def initialize(&on_write) = @on_write = on_write
        def write_frame(frame) = @on_write&.call(frame)
        def flush = nil
      end
    end

    it "protocol-http2 consume_local_window lets the receive window go negative " \
       "(delete Connection#consume_local_window and the Stream#receive_data window check)" do
      connection = Protocol::HTTP2::Client.new(framer.new)
      frame = Protocol::HTTP2::DataFrame.new(1)
      frame.pack("x" * 16_384)
      expect { 5.times { connection.consume_local_window(frame) } }.not_to raise_error
      expect(connection.local_window.available).to be_negative
    end

    it "protocol-http2 send_window_update writes WINDOW_UPDATE before expanding the window " \
       "(delete the expand-first Stream#request_window_update)" do
      written = nil
      connection = nil
      connection = Protocol::HTTP2::Client.new(framer.new { |_frame| written = connection.local_window.available })
      before = connection.local_window.available
      connection.send_window_update(100)
      expect(written).to eq(before)
      expect(connection.local_window.available).to eq(before + 100)
    end

    it "protocol-http2 returns stream and connection credit only once more than half of each window is used " \
       "(revisit ReceiveWindows#request_window_update and Stream#credit_due?)" do
      written = []
      connection = Protocol::HTTP2::Client.new(framer.new { |frame| written << [frame.stream_id, frame.unpack] })
      connection.local_window.desired = 65_535
      flows = [connection, connection.create_stream]
      flows.each { |flow| flow.local_window.consume(32_768) }
      flows.each(&:request_window_update)
      expect(written).to eq([])
      flows.each { |flow| flow.local_window.consume(1) }
      flows.each(&:request_window_update)
      expect(written).to eq([[0, 32_769], [flows.last.id, 32_769]])
    end

    it "protocol-http2 update_local_settings retargets connection replenishment to the stream window " \
       "(delete ReceiveWindows#update_local_settings)" do
      connection = Protocol::HTTP2::Client.new(framer.new)
      connection.local_window.desired = 16_777_216
      connection.send_settings([[Protocol::HTTP2::Settings::INITIAL_WINDOW_SIZE, 65_536]])
      connection.update_local_settings(connection.local_settings.acknowledge)
      expect(connection.local_window.desired).to eq(65_536)
    end

    it "protocol-http2 update_local_settings sets every stream to the acknowledged window, even below one " \
       "published since (delete the stream re-raise in ReceiveWindows#update_local_settings)" do
      connection = Protocol::HTTP2::Client.new(framer.new)
      stream = connection.create_stream
      connection.send_settings([[Protocol::HTTP2::Settings::INITIAL_WINDOW_SIZE, 131_072]])
      connection.send_settings([[Protocol::HTTP2::Settings::INITIAL_WINDOW_SIZE, 262_144]])
      stream.local_window.capacity = 262_144
      connection.update_local_settings(connection.local_settings.acknowledge)
      expect(stream.local_window.capacity).to eq(131_072)
    end

    let(:flushing) do
      Class.new do
        def initialize(&on_flush) = @on_flush = on_flush
        def write_frame(_frame) = nil
        def flush = @on_flush.call
      end
    end

    it "protocol-http2 keeps a stream idle while its request HEADERS flush and fails the connection on a reset " \
       "then (delete ResponseStream#send_headers and the deferral in ResponseStream#receive_reset_stream)" do
      connection = stream = observed = nil
      connection = Protocol::HTTP2::Client.new(flushing.new do
        next if observed

        frame = Protocol::HTTP2::ResetStreamFrame.new(stream.id)
        frame.pack(Protocol::HTTP2::Error::REFUSED_STREAM)
        observed = [stream.state]
        begin
          connection.receive_reset_stream(frame)
        rescue Protocol::HTTP2::ProtocolError => e
          observed << e.class
        end
      end)
      stream = connection.create_stream
      stream.send_headers([[":method", "GET"]], Protocol::HTTP2::END_STREAM)
      expect(observed).to eq([:idle, Protocol::HTTP2::ProtocolError])
    end

    # Sends request HEADERS with `flags` on a new client stream and, while
    # they flush, hands the peer's answer to the client as its reader would.
    # Returns the stream's state and send_headers' ProtocolError message.
    def answered_during_head(flags, answer)
      connection = stream = nil
      answered = false
      connection = Protocol::HTTP2::Client.new(flushing.new do
        next if answered

        answered = true
        case answer
        when :goaway
          frame = Protocol::HTTP2::GoawayFrame.new
          frame.pack(0, Protocol::HTTP2::Error::NO_ERROR, "")
          connection.receive_goaway(frame)
        else
          frame = Protocol::HTTP2::HeadersFrame.new(stream.id, answer == :ended ? Protocol::HTTP2::END_STREAM : 0)
          frame.pack(connection.encode_headers([[":status", "200"]]))
          connection.receive_headers(frame)
        end
      end)
      stream = connection.create_stream
      begin
        stream.send_headers([[":method", "GET"]], flags)
        [stream.state, nil]
      rescue Protocol::HTTP2::ProtocolError => e
        [stream.state, e.message]
      end
    end

    { [0, :head] => [:open, "Cannot open stream in state: open"],
      [0, :ended] => [:half_closed_remote, "Cannot open stream in state: half_closed_remote"],
      [0, :goaway] => [:closed, "Cannot open stream in state: closed"] }.each do |(flags, answer), observed|
      it "protocol-http2 fails a stream left #{observed.first} by the reader while its request HEADERS flush " \
         "(delete the #{observed.first} case of ResponseStream#open!)" do
        expect(answered_during_head(flags, answer)).to eq(observed)
      end
    end

    { ended: "response ended", goaway: "reader closed the stream" }.each do |answer, during|
      it "protocol-http2 marks a stream half_closed_local after request HEADERS with END_STREAM even when the " \
         "#{during} during their flush (delete the END_STREAM case of ResponseStream#send_headers)" do
        expect(answered_during_head(Protocol::HTTP2::END_STREAM, answer)).to eq([:half_closed_local, nil])
      end
    end

    # socketry/protocol-http2#43. A fix that opened the stream before the
    # flush would not by itself stop retirement cancelling the dispatch
    # writer, so connect_reset_spec.rb's lone-stream examples stay.
    it "protocol-http2 closes a drained connection, then a stream it refused, while the stream's request HEADERS " \
       "flush (delete ResponseStream#refused_during_head, ClientConnection#refused_head with the reader's wait " \
       "and the write-failure rescue in ResponseStream#send_headers)" do
      connection = nil
      observed = []
      connection = Protocol::HTTP2::Client.new(flushing.new do
        next unless observed.empty?

        frame = Protocol::HTTP2::GoawayFrame.new
        frame.pack(0, Protocol::HTTP2::Error::NO_ERROR, "")
        connection.receive_goaway(frame)
      end)
      stream = connection.create_stream
      stream.define_singleton_method(:close) do |error = nil|
        observed << [state, connection.closed?]
        super(error)
      end
      stream.define_singleton_method(:closed) do |error|
        observed << [state, error.class, error.message, connection.streams.empty?, id > connection.goaway_stream_id]
        super(error)
      end
      stream.send_headers([[":method", "GET"]], Protocol::HTTP2::END_STREAM)
      expect(observed).to eq([[:idle, true],
                              [:closed, Protocol::HTTP::RefusedError, "GOAWAY: request not processed.", true, true]])
    end

    it "protocol-http2 sizes a new stream's receive window from acknowledged SETTINGS only " \
       "(delete the window raise in Stream#initialize)" do
      connection = Protocol::HTTP2::Client.new(framer.new)
      connection.send_settings([[Protocol::HTTP2::Settings::INITIAL_WINDOW_SIZE, 262_144]])
      expect(connection.create_stream.local_window.capacity).to eq(65_535)
    end

    it "async-http read_in_background runs its first pass, including close on EOF, before any caller can " \
       "reach its task (delete Connection#read_in_background)" do
      reactor do |task|
        left, right = Socket.pair(:UNIX, :STREAM, 0)
        connection = Async::HTTP::Protocol::HTTP2::Client.new(IO::Stream(left))
        right.close
        returned = nil
        observed = []
        connection.define_singleton_method(:close) do |error = nil|
          observed << [returned, respond_to?(:reader_task)]
          super(error)
        end
        returned = connection.read_in_background(parent: task)
        expect(observed).to eq([[nil, false]])
        expect(returned).to be_finished
      ensure
        AsyncHelpers::INTERNAL.raw_close(left)
      end
    end

    it "async-http Output#start runs the first body read before it stores its task (delete Output#start)" do
      reactor do |task|
        stream = Object.new
        stream.define_singleton_method(:finish_output) { |_error = nil| nil }
        observed = []
        output = nil
        body = Protocol::HTTP::Body::Readable.new
        body.define_singleton_method(:read) do
          observed << [output.instance_variable_get(:@task), output.respond_to?(:task)]
          nil
        end
        output = Async::HTTP::Protocol::HTTP2::Output.new(stream, body)
        output.start(parent: task)
        expect(observed).to eq([[nil, false]])
      end
    end

    it "async List#remove! leaves a removed node's tail on the node that followed it " \
       "(delete ListUnlink, its install and its contract entries)" do
      remove = Async::List.instance_method(:remove!)
      remove = remove.super_method if remove.owner.equal?(AsyncHelpers::INTERNAL::ListUnlink)
      list = Async::List.new
      removed = Async::List::Node.new
      following = Async::List::Node.new
      [removed, following].each { |node| list.append(node) }
      remove.bind_call(list, removed)
      expect([removed.head, removed.tail, list.to_a]).to eq([nil, following, [following]])
    end

    it "protocol-http1 write_body(nil) after a request head emits content-length: 0 " \
       "(delete the raw CRLF GET head in HTTP1Transport#dispatch)" do
      wire = StringIO.new
      connection = Protocol::HTTP1::Connection.new(wire)
      connection.write_request("localhost", "GET", "/", "HTTP/1.1", {})
      connection.write_body("HTTP/1.1", nil)
      expect(wire.string).to eq("GET / HTTP/1.1\r\nhost: localhost\r\ncontent-length: 0\r\n\r\n")
    end
  end
end

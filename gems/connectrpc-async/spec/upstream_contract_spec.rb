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

    it "sets the GOAWAY cutoff and removes refused streams before close! and their callbacks" do
      [0, Protocol::HTTP2::Error::INTERNAL_ERROR].each do |code|
        client = Protocol::HTTP2::Client.new(nil)
        stream = client.create_stream
        events = []
        client.define_singleton_method(:close!) do
          events << [goaway_stream_id, streams.empty?]
          super()
        end
        stream.define_singleton_method(:closed) { |error| events << [error.class, error.message] }
        frame = Protocol::HTTP2::GoawayFrame.new
        frame.pack(0, code, "")
        begin
          client.receive_goaway(frame)
        rescue Protocol::HTTP2::GoawayError
          raise if code.zero?
        end
        expect(events).to eq([[0, true], [Protocol::HTTP::RefusedError, "GOAWAY: request not processed."]])
      end
    end

    %i[send_headers send_data].each do |method|
      it "async-http #{method} calls close_if_finished after its last frame, resetting a closed input" do
        reactor do
          bytes = StringIO.new("".b)
          client = Async::HTTP::Protocol::HTTP2::Client.new(IO::Stream(bytes))
          stream = client.create_response.stream
          stream.send_headers([[":method", "POST"]])
          stream.prepare_input(nil).close
          last = method == :send_data ? nil : [%w[x-tail done]]
          stream.public_send(method, last, Protocol::HTTP2::END_STREAM)
          expect(stream).to be_closed
          bytes.rewind
          frames = Array.new(3) { client.framer.read_frame }
          expect(frames[1]).to be_end_stream
          expect(frames.last).to be_a(Protocol::HTTP2::ResetStreamFrame)
          expect(frames.last.unpack).to eq(Protocol::HTTP2::Error::NO_ERROR)
        end
      end
    end

    it "passes the boot-time list removal and iteration checks on the installed stack" do
      expect(contract.list_failures).to eq([])
    end

    it "passes the boot-time check of the cancel cascade on the installed stack" do
      expect(contract.cascade_failures).to eq([])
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

    # One row per kind over the same upstream method, with one change each.
    describe "added arguments" do
      let(:upstream) { stub_const("ChangedUpstream", Class.new) }
      let(:replaced) { "(_, _ = ?, limit: ?)" }
      let(:called) { "(_, _ = ?, limit: ?, ...)" }

      def found_failures(shape)
        contract.hook_failures([["async-http", upstream.name, :call, :public, shape, upstream.name]])
      end

      {
        "an optional keyword" => "def call(a, b = 1, limit: 1, added: 1) = nil",
        "an optional keyword before a known one" => "def call(a, b = 1, added: 1, limit: 1) = nil",
        "a positional splat" => "def call(a, b = 1, *added, limit: 1) = nil",
        "a keyword splat" => "def call(a, b = 1, limit: 1, **added) = nil"
      }.each do |change, definition|
        it "accepts #{change} only on a method this package calls but does not replace" do
          upstream.class_eval(definition)
          expect(found_failures(called)).to eq([])
          expect(found_failures(replaced)).to contain_exactly(start_with("async-http"))
        end
      end

      {
        "a new required argument" => "def call(a, added, b = 1, limit: 1) = nil",
        "a new last required argument" => "def call(a, b = 1, added, limit: 1) = nil",
        "an optional argument inserted before a known one" => "def call(a, added = 1, b = 1, limit: 1) = nil",
        "a new required keyword" => "def call(a, b = 1, added:, limit: 1) = nil",
        "a removed optional argument" => "def call(a, limit: 1) = nil",
        "a renamed keyword" => "def call(a, b = 1, renamed: 1) = nil",
        "a changed visibility" => "private def call(a, b = 1, limit: 1) = nil",
        "a changed owner" => "include(Module.new { def call(a, b = 1, limit: 1) = nil })"
      }.each do |change, definition|
        it "rejects #{change} on every method" do
          upstream.class_eval(definition)
          [called, replaced].each do |shape|
            expect(found_failures(shape))
              .to contain_exactly(include("expected public call#{shape} from ChangedUpstream, found "))
          end
        end
      end

      # With no other optional positional, our arguments cannot reach the added one.
      it "accepts an optional positional argument after only required ones" do
        upstream.define_method(:call) { |a, added = 1| [a, added] }
        expect(found_failures("(_, ...)")).to eq([])
        expect(found_failures("(_)")).to contain_exactly(start_with("async-http"))
      end

      # A replacement would raise on, or drop, an argument that upstream starts to pass.
      it "are accepted for no method that a class of this package replaces" do
        classes = ObjectSpace.each_object(Class).select { |type| type.name&.start_with?("ConnectRPC::") }
        found = contract::HOOKS.select { |hook| hook[4].end_with?("...)") }.flat_map do |hook|
          _, receiver, name, *, owner = hook
          classes.select { |type| type < Object.const_get(receiver) && type.instance_method(name).owner.to_s != owner }
                 .map { |type| [type.name, name] }
        end
        # Only HeaderList constructs it, and it passes its own arguments to super.
        expect(found).to eq([["ConnectRPC::Async::Internal::HeaderList::Decompressor", :initialize]])
      end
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
        connection.define_singleton_method(:observer) { nil }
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

    it "reports a streaming body that keeps its block or input elsewhere as a protocol-http failure" do
      expect(contract.streamable_failures).to eq([])
      allow(Protocol::HTTP::Body::Streamable::Body).to receive(:new).and_return(Object.new)
      expect(contract.streamable_failures).to eq(
        ["protocol-http #{Protocol::HTTP::VERSION}: Protocol::HTTP::Body::Streamable::Body expected its block in " \
         "@block and its input in @input, found NilClass and NilClass"]
      )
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

  describe "relied on by the cancel relay" do
    # Names each task whose public `cancel` is called, and with `later`.
    def record_cancels(calls, **tasks)
      tasks.each do |name, task|
        task.define_singleton_method(:cancel) do |later = false, **options|
          calls << (later ? :"#{name} later" : name)
          super(later, **options)
        end
      end
    end

    it "async passes the cancel of a task that ends with it on through each child's public cancel" do
      reactor do |task|
        child = transient = nil
        parent = task.async(finished: false) do |current|
          child = current.async(finished: false) { Async::Condition.new.wait }
          transient = current.async(transient: true) { Async::Condition.new.wait }
          Async::Condition.new.wait
        end
        wait_until(task, "the children") { child && transient }
        record_cancels(calls = [], child: child, transient: transient)
        parent.cancel
        wait_until(task, "the end of both") { [parent, child].all?(&:finished?) }
        expect(calls).to eq([:"child later"])
      ensure
        transient&.cancel
      end
    end

    it "async lets the cancel of an ended task through to its children" do
      reactor do |task|
        child = nil
        parent = task.async(finished: false) do |current|
          child = current.async(finished: false) { Async::Condition.new.wait }
        end
        wait_until(task, "the parent's end") { child && parent.completed? }
        record_cancels(calls = [], child: child)
        parent.cancel
        expect(calls).to eq([:"child later"])
        wait_until(task, "the child's end") { child.cancelled? }
      end
    end

    { "returns" => :completed, "raises" => :failed, "is cancelled" => :cancelled }.each do |ending, status|
      it "async calls the public consume of a task that #{ending} once its fiber is gone and its cascade over" do
        reactor do |task|
          child = nil
          finish = Async::Promise.new
          parent = task.async(finished: false) do |current|
            child = current.async(finished: false) { Async::Condition.new.wait }
            finish.wait
            raise IOError, "ended" if status == :failed
          end
          wait_until(task, "the child") { child }
          record_cancels(calls = [], child: child)
          parent.define_singleton_method(:consume) do
            calls << self.status unless alive?
            super()
          end
          status == :cancelled ? parent.cancel : finish.resolve(true)
          wait_until(task, "the parent's end") { parent.status == status && !parent.alive? }
          expect(calls).to eq(status == :cancelled ? [:"child later", :cancelled] : [status])
        ensure
          child&.cancel
        end
      end
    end

    it "async clears the flag of a transient task that it cancels through the public writer" do
      reactor do |task|
        helper = task.async(transient: true) { Async::Condition.new.wait }
        values = []
        helper.define_singleton_method(:transient=) do |value|
          values << value
          super(value)
        end
        helper.cancel
        wait_until(task, "the helper's end") { helper.cancelled? }
        expect(values).to eq([false])
      end
    end

    it "async starts the block of Task#async on a new child of its receiver" do
      reactor do |task|
        found = nil
        child = task.async(:argument, finished: false) do |given, *rest|
          found = [given, rest, Async::Task.current, given.parent]
        end
        child.wait
        expect(found).to eq([child, [:argument], child, task])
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
        Async::HTTP::Protocol::HTTP2::Stream.send(:public, :close_if_finished)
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
        "Async::HTTP::Protocol::HTTP2::Response::Stream#close_if_finished expected private close_if_finished(...)",
        "Verified with async #{contract::TESTED.fetch('async')}",
        "See https://github.com/jimeh/connectrpc-ruby/issues/68."
      )
    end

    # As protocol-hpack 1.7.0 did to initialize. HeaderList replaces read_header.
    it "loads when a called method gains an optional keyword, and fails by name when a replaced one does" do
      perturbation = lambda do |name, parameters, arguments|
        <<~RUBY
          Protocol::HPACK::Decompressor.class_eval do
            alias_method :original, :#{name}
            def #{name}(#{parameters}added: nil) = original(#{arguments})
          end
        RUBY
      end
      called = perturbation.call(:initialize, "buffer, context = nil, table_size_limit: nil, ",
                                 "buffer, context, table_size_limit: table_size_limit")
      expect(require_async(called)).to start_with("loaded")
      expect_async_error(
        require_async(called + perturbation.call(:read_header, "", "")),
        "protocol-hpack #{Protocol::HPACK::VERSION}: Protocol::HPACK::Decompressor#read_header expected public " \
        "read_header() from Protocol::HPACK::Decompressor, found public read_header(added: ?) from " \
        "Protocol::HPACK::Decompressor"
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

    # Each keeps the shape of Async::Node#stop_children.
    {
      "no longer goes through each child's public cancel" =>
        ["child.__send__(:stop_children, later, cause: cause) unless child.transient?", "no call"],
      "reaches transient children" =>
        ["child.cancel(later, cause: cause)", "calls on the child, the transient child"]
    }.each do |change, (cascade, found)|
      it "fails require by name when async's cancel cascade #{change}" do
        output = require_async(<<~RUBY)
          Async::Node.class_eval do
            private def stop_children(later = false, cause:)
              @children&.each { |child| #{cascade} }
            end
          end
        RUBY
        expect_async_error(
          output,
          "async #{Async::VERSION}: Async::Node#cancel expected to call `cancel` on the child only, and not on " \
          "the transient one, found #{found}"
        )
      end
    end

    { "no longer calls consume at the end of a task" => ["@fiber = @block = nil", "no call"],
      "calls consume before the task has ended" => ["consume; @fiber = @block = nil", "a call before its end"] }
      .each do |change, (ending, found)|
      it "fails require by name when async #{change}" do
        output = require_async("Async::Task.class_eval { private def finish! = (#{ending}) }")
        expect_async_error(output, "async #{Async::VERSION}: Async::Task#cancel expected to call `consume` once the " \
                                   "task has ended, found #{found}")
      end
    end

    it "fails require by name when the cancel cascade probe raises" do
      output = require_async(<<~RUBY)
        Async::Node.class_eval { private def stop_children(later = false, cause:) = raise(IOError, "cascade") }
      RUBY
      expect_async_error(output, "async #{Async::VERSION}: Async::Node#cancel raised IOError: cascade")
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

    # socketry/protocol-http2#43 and #38. Observe the first handoff, not
    # just flush: io-stream may drain inline in Framer#write_frame.
    it "protocol-http2 hands HEADERS and final DATA to the framer before transitioning " \
       "(delete ClientSend's transition once upstream owns both)" do
      states = []
      stream = nil
      client = Protocol::HTTP2::Client.new(framer.new { |frame| states << [frame.class, stream.state] })
      stream = client.create_stream
      stream.send_headers([[":method", "POST"]])
      stream.send_data(nil, Protocol::HTTP2::END_STREAM)
      expect(states).to eq([[Protocol::HTTP2::HeadersFrame, :idle], [Protocol::HTTP2::DataFrame, :open]])
    end

    %i[data reset].each do |kind|
      it "protocol-http2 #{kind} overwrites a reader close during flush " \
         "(delete ClientSend#send_#{kind == :data ? 'data' : 'reset_stream'} once fixed)" do
        stream = nil
        calls = []
        client = Protocol::HTTP2::Client.new(flushing.new do
          next unless stream.state == :open

          frame = Protocol::HTTP2::ResetStreamFrame.new(stream.id)
          frame.pack(8)
          stream.receive_reset_stream(frame)
        end)
        stream = client.create_stream
        stream.define_singleton_method(:closed) { |error| calls << error&.code }
        stream.send_headers([[":method", "POST"]])
        kind == :data ? stream.send_data("last", Protocol::HTTP2::END_STREAM) : stream.send_reset_stream
        expected = kind == :data ? [:half_closed_local, [8]] : [:closed, [8, nil]]
        expect([stream.state, calls]).to eq(expected)
      end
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

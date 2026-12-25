# frozen_string_literal: true

require "async/http/version"
require "protocol/http/version"
require "protocol/http2/version"
require "io/stream"
require "stringio"

module ConnectRPC
  module Async
    # Raised by require when an installed socketry gem no longer provides a
    # behavior or hook that this package replaces or relies on.
    class UpstreamContractError < StandardError; end
    private_constant :UpstreamContractError

    module Internal
      # Checked once per process while the package loads, so an upstream
      # change fails require with a named reason instead of hanging later.
      # spec/upstream_contract_spec.rb pins the behavior behind each entry.
      module UpstreamContract # rubocop:disable Metrics/ModuleLength
        ISSUE = "https://github.com/jimeh/connectrpc-ruby/issues/68"
        TESTED = {
          "async" => "2.46.0", "async-http" => "0.105.0", "protocol-http2" => "0.29.2",
          "protocol-hpack" => "1.7.0", "io-stream" => "0.14.0"
        }.freeze
        VERSIONS = {
          "async" => "Async::VERSION", "async-http" => "Async::HTTP::VERSION", "protocol-http" => "Protocol::HTTP::VERSION",
          "protocol-http2" => "Protocol::HTTP2::VERSION", "protocol-http1" => "Protocol::HTTP1::VERSION",
          "protocol-hpack" => "Protocol::HPACK::VERSION", "io-stream" => "IO::Stream::VERSION"
        }.freeze

        H2 = "Async::HTTP::Protocol::HTTP2"
        CONNECTION_HOOKS = [
          ["async-http", :read_in_background, :public, "(parent: ?)", "#{H2}::Connection"],
          ["async-http", :synchronize, :public, "(&)", "#{H2}::Connection"],
          ["async-http", :write_frame, :public, "(_)", "#{H2}::Connection"],
          ["async-http", :write_frames, :public, "()", "#{H2}::Connection"]
        ].freeze
        STREAM_HOOKS = [
          ["async-http", :prepare_input, :public, "(_)", "#{H2}::Stream"],
          ["async-http", :process_data, :public, "(_)", "#{H2}::Stream"],
          ["async-http", :send_body, :public, "(_, _ = ?)", "#{H2}::Stream"],
          ["async-http", :send_headers, :public, "(*, **, &)", "#{H2}::Stream"],
          ["async-http", :finish_output, :public, "(_ = ?)", "#{H2}::Stream"],
          ["protocol-http2", :receive_reset_stream, :public, "(_)", "Protocol::HTTP2::Stream"],
          ["protocol-http2", :request_window_update, :public, "()", "Protocol::HTTP2::FlowControlled"]
        ].freeze
        # ListUnlink wraps async's own List#remove! and reads and writes the
        # links of list nodes and tasks. Its probe and the behavioral checks
        # below append and remove directly, or consume plain Async::Node trees
        # without a reactor. A finishing task reaches the same Node#consume,
        # Node#remove_child and Children#remove; the rows pin that tasks and
        # the scheduler still inherit them.
        module ListContract
          # Rows as in UpstreamContract::HOOKS, which includes them.
          HOOKS = [
            ["async", "Async::List", :remove!, :private, "(_)", "Async::List"],
            ["async", "Async::List", :append, :public, "(_, ...)", "Async::List"],
            ["async", "Async::List", :remove, :public, "(_, ...)", "Async::List"],
            *[%w[Async::List::Node Async::List::Node], %w[Async::Task Async::Node]].flat_map do |receiver, owner|
              [["async", receiver, :head, :public, "(...)", owner], ["async", receiver, :tail, :public, "(...)", owner],
               ["async", receiver, :tail=, :public, "(_, ...)", owner]]
            end,
            ["async", "Async::Node", :consume, :public, "(...)", "Async::Node"],
            ["async", "Async::Task", :consume, :public, "(...)", "Async::Node"],
            *%w[Async::Node Async::Task Async::Scheduler].map do |receiver|
              ["async", receiver, :remove_child, :protected, "(_, ...)", "Async::Node"]
            end
          ].freeze

          # Installs ListUnlink when the loaded async needs it, runs the checks
          # with it on trial and activates it only when they pass. Returns the
          # failures, including a probe that raised.
          def self.install
            pending = ListUnlink.needed?
            ListUnlink.install if pending
            found = pending ? ListUnlink.trial { failures } : failures
            ListUnlink.activate if pending && found.empty?
            found
          rescue StandardError => e
            [UpstreamContract.failure("async", "Async::List probe raised #{e.class}: #{e.message}")]
          end

          # A removed task must not keep its successor (socketry/async#485),
          # and iteration must not need a removed node's tail.
          def self.failures = [removal, iteration].compact

          def self.removal
            parent = ::Async::Node.new
            removed, *siblings = Array.new(3) { ::Async::Node.new(parent) }
            removed.consume
            found = { "parent" => removed.parent, "head" => removed.head, "tail" => removed.tail }
                    .filter_map { |link, node| "#{link} kept" unless node.nil? }
            found << "siblings unlinked" unless linked?(parent.children, siblings)
            return if found.empty?

            UpstreamContract.failure("async", "Async::Node#consume expected the removed child detached with a nil " \
                                              "tail and its siblings linked, found #{found.join(', ')}")
          rescue StandardError => e
            UpstreamContract.failure("async", "Async::Node#consume raised #{e.class}: #{e.message}")
          end

          def self.iteration
            parent = ::Async::Node.new
            children = Array.new(4) { ::Async::Node.new(parent) }
            visited = []
            parent.children.each do |child|
              visited << child
              child.consume if children.index(child).even?
            end
            return if visited == children && linked?(parent.children, children.values_at(1, 3))

            index = ->(nodes) { nodes.map { |node| children.index(node) }.join(", ") }
            UpstreamContract.failure(
              "async", "Async::List#each expected to visit children 0, 1, 2, 3 and leave 1, 3 linked while " \
                       "Async::Node#consume removes 0 and 2, found visited #{index.call(visited)} and left " \
                       "#{index.call(parent.children.to_a)} linked"
            )
          rescue StandardError => e
            UpstreamContract.failure("async", "Async::List#each while Async::Node#consume removes raised " \
                                              "#{e.class}: #{e.message}")
          end

          # Exactly `nodes`, in order, with head links that mirror the tail links.
          def self.linked?(list, nodes)
            return false unless list.to_a == nodes && list.size == nodes.size

            [list, *nodes].zip([*nodes, list]).all? { |node, following| following.head.equal?(node) }
          end
        end
        private_constant :ListContract

        # CancelRelay learns which children Async has cancelled from their public
        # `cancel`, and that a task has ended from its public `consume`.
        module CascadeContract
          HOOKS = [
            # A task inherits the cascade checked here.
            ["async", "Async::Task", :stop_children, :private, "(_ = ?, cause:, ...)", "Async::Node"],
            # CancelRelay::Tracked wraps these on the tasks that it extends.
            ["async", "Async::Task", :cancel, :public, "(_ = ?, cause: ?)", "Async::Task"],
            ["async", "Async::Task", :async, :public, "(*, **, &)", "Async::Task"],
            ["async", "Async::Task", :transient=, :public, "(_)", "Async::Node"],
            ["async", "Async::Task", :consume, :public, "()", "Async::Node"],
            # It takes any object with `alive?` and `transfer`, as Async::Cancel::Later.
            ["async", "Async::Scheduler", :push, :public, "(_)", "Async::Scheduler"]
          ].freeze

          # Neither check needs a reactor.
          def self.failures = [cascade, ending].compact

          # Cancels a plain tree.
          def self.cascade
            parent = ::Async::Node.new
            reached = []
            { "the child" => false, "the transient child" => true }.each do |name, transient|
              child = ::Async::Node.new(parent, transient: transient)
              child.define_singleton_method(:cancel) { |*, **| reached << name }
            end
            parent.cancel
            return if reached == ["the child"]

            found = reached.empty? ? "no call" : "calls on #{reached.join(', ')}"
            UpstreamContract.failure("async", "Async::Node#cancel expected to call `cancel` on the child only, and " \
                                              "not on the transient one, found #{found}")
          rescue StandardError => e
            UpstreamContract.failure("async", "Async::Node#cancel raised #{e.class}: #{e.message}")
          end

          # Cancels a task that has never run.
          def self.ending
            task = ::Async::Task.new(::Async::Node.new, finished: false) { nil }
            states = []
            task.define_singleton_method(:consume) do
              states << (cancelled? && finished?)
              super()
            end
            task.cancel
            return if states.first

            found = states.empty? ? "no call" : "a call before its end"
            UpstreamContract.failure("async", "Async::Task#cancel expected to call `consume` once the task has " \
                                              "ended, found #{found}")
          rescue StandardError => e
            UpstreamContract.failure("async", "Async::Task#cancel raised #{e.class}: #{e.message}")
          end
        end
        private_constant :CascadeContract

        # gem, receiver, method, visibility, parameter shape, defining owner.
        # Positional names are ignored; "?" marks a default value.
        #
        # A shape that ends in "..." belongs to a method this package only
        # calls, directly or through super with its own arguments, or that only
        # upstream calls. Upstream may add arguments its callers can omit, but no
        # optional positional next to a listed one: without names, the check can
        # not tell which of them receives the argument we pass. Any other row is
        # a method this package replaces or wraps, whose shape must match
        # exactly: upstream may start to pass an added argument, which the
        # replacement would reject or drop. In doubt, leave "..." out.
        HOOKS = [
          ["async-http", "#{H2}::Output", :start, :public, "(parent: ?)", "#{H2}::Output"],
          ["async-http", "#{H2}::Output", :stream, :private, "(_)", "#{H2}::Output"],
          ["async-http", "#{H2}::Output", :passthrough, :private, "(_)", "#{H2}::Output"],
          ["async-http", "#{H2}::Output", :write, :public, "(_)", "#{H2}::Output"],
          ["async-http", "#{H2}::Output", :close_write, :public, "(_ = ?, ...)", "#{H2}::Output"],
          ["async-http", "#{H2}::Output", :stop, :public, "(_)", "#{H2}::Output"],
          ["async-http", "#{H2}::Output", :send_data, :private, "(_, _, _, ...)", "#{H2}::Output"],
          *%w[Client Server].flat_map { |side| CONNECTION_HOOKS.map { |gem, *hook| [gem, "#{H2}::#{side}", *hook] } },
          ["async-http", "#{H2}::Client", :close, :public, "(_ = ?)", "#{H2}::Connection"],
          ["async-http", "#{H2}::Server", :close, :public, "(_ = ?)", "#{H2}::Server"],
          ["async-http", "#{H2}::Client", :create_response, :public, "()", "#{H2}::Client"],
          ["async-http", "#{H2}::Server", :each, :public, "(task: ?)", "#{H2}::Server"],
          ["async-http", "#{H2}::Request::Stream", :receive_initial_headers, :public, "(_, _)",
           "#{H2}::Request::Stream"],
          ["protocol-http2", "#{H2}::Request::Stream", :write_data, :private, "(_, _ = ?, **)", "Protocol::HTTP2::Stream"],
          ["protocol-http2", "#{H2}::Request::Stream", :write_headers, :private, "(_, _ = ?)", "Protocol::HTTP2::Stream"],
          ["protocol-http2", "#{H2}::Server", :create_stream, :public, "(_ = ?, &)", "Protocol::HTTP2::Connection"],
          ["protocol-http2", "#{H2}::Server", :send_goaway, :public, "(_ = ?, _ = ?)", "Protocol::HTTP2::Connection"],
          *%w[Client Server].flat_map do |side|
            [["protocol-http2", "#{H2}::#{side}", :update_local_settings, :public, "(_)", "Protocol::HTTP2::Connection"],
             ["protocol-http2", "#{H2}::#{side}", :consume_local_window, :public, "(_)",
              "Protocol::HTTP2::FlowControlled"],
             ["protocol-http2", "#{H2}::#{side}", :request_window_update, :public, "()",
              "Protocol::HTTP2::FlowControlled"],
             ["protocol-http2", "#{H2}::#{side}", :receive_ping, :public, "(_)", "Protocol::HTTP2::Connection"]]
          end,
          # The server's bounded header decoding (HeaderList) replaces
          # decode_headers, reads each block's CONTINUATION frames and passes
          # a collector to Decompressor#decode, whose offset it watches. Its
          # Decompressor subclass bounds read_integer, read_bytes, read_string
          # and read_header, reads bytes with read_byte and checks end?.
          ["protocol-http2", "#{H2}::Server", :decode_headers, :public, "(_)", "Protocol::HTTP2::Connection"],
          ["protocol-http2", "Protocol::HTTP2::HeadersFrame", :continuation, :public, "(...)",
           "Protocol::HTTP2::Continued"],
          *[[:initialize, :private, "(_, _ = ?, table_size_limit: ?, ...)"], [:decode, :public, "(_ = ?, ...)"],
            [:offset, :public, "(...)"], [:read_byte, :public, "(...)"], [:read_integer, :public, "(_)"],
            [:read_bytes, :public, "(_)"], [:read_string, :public, "()"], [:read_header, :public, "()"],
            [:end?, :public, "(...)"]].map do |name, visibility, shape|
            ["protocol-hpack", "Protocol::HPACK::Decompressor", name, visibility, shape, "Protocol::HPACK::Decompressor"]
          end,
          ["async-http", "#{H2}::Request::Stream", :receive_trailing_headers, :public, "(_, _)", "#{H2}::Stream"],
          # RequestStream decodes HEADERS for a half-closed (remote) stream
          # before upstream's STREAM_CLOSED reset, and restores the closed
          # state upstream overwrites after async-http's own resets.
          ["protocol-http2", "#{H2}::Request::Stream", :receive_headers, :public, "(_)", "Protocol::HTTP2::Stream"],
          ["protocol-http2", "Protocol::HTTP2::PendingSettings", :append, :public, "(_, ...)",
           "Protocol::HTTP2::PendingSettings"],
          ["protocol-http2", "Protocol::HTTP2::Window", :capacity=, :public, "(_, ...)", "Protocol::HTTP2::Window"],
          *%w[Request Response].flat_map do |side|
            STREAM_HOOKS.map { |gem, *hook| [gem, "#{H2}::#{side}::Stream", *hook] }
          end,
          ["async-http", "#{H2}::Response::Stream", :close_if_finished, :private, "(...)", "#{H2}::Stream"],
          # ReadAhead reads the wrapped socket.
          ["io-stream", "IO::Stream::Buffered", :io, :public, "(...)", "IO::Stream::Buffered"],
          # UnflushedRefill skips the flush a refill starts with.
          ["io-stream", "IO::Stream::Buffered", :fill_read_buffer, :private, "(_ = ?)", "IO::Stream::Readable"],
          ["io-stream", "IO::Stream::Buffered", :flush, :public, "()", "IO::Stream::Writable"],
          *CascadeContract::HOOKS,
          *ListContract::HOOKS
        ].freeze

        def self.verify!(package: "connectrpc-async", version: VERSION, hooks: HOOKS, tested: TESTED,
                         internals: package == "connectrpc-async")
          failures = hook_failures(hooks)
          failures.concat(read_buffer_failures, streamable_failures) if internals
          return if failures.empty?

          raise UpstreamContractError, report(package, version, failures, tested)
        end

        # Installs ListUnlink when the loaded async needs it and checks the
        # removal then in effect, so the checks hold whether the patch or async
        # itself clears the tail. The patch activates only once they pass.
        # connectrpc-async's require runs it for every package.
        def self.install_list_unlink!
          failures = ListContract.install
          return if failures.empty?

          raise UpstreamContractError, report("connectrpc-async", VERSION, failures, TESTED)
        end

        # Runs after the list checks, as the cascade iterates over such a list.
        def self.verify_cascade!
          failures = cascade_failures
          return if failures.empty?

          raise UpstreamContractError, report("connectrpc-async", VERSION, failures, TESTED)
        end

        def self.list_failures = ListContract.failures
        def self.cascade_failures = CascadeContract.failures

        def self.report(package, version, failures, tested)
          verified = tested.map { |gem, release| "#{gem} #{release}" }.join(", ")
          ["#{package} #{version} is incompatible with the installed socketry gems:",
           *failures.map { |failure| "  - #{failure}" },
           "Verified with #{verified}. See #{ISSUE}."].join("\n")
        end

        # ReadAhead appends to the buffer every io-stream parser read consumes
        # first, so a new stream must hold it, mutable, in @read_buffer.
        def self.read_buffer_failures
          buffer = ::IO::Stream::Buffered.new(::StringIO.new).instance_variable_get(:@read_buffer)
          return [] if buffer.is_a?(String) && !buffer.frozen?

          found = buffer.is_a?(String) ? "a frozen String" : buffer.class
          [failure("io-stream", "IO::Stream::Buffered @read_buffer expected a mutable String, found #{found}")]
        end

        # StreamingBody runs a streaming body's block, unless it ran before, with
        # the input it was built with. Neither has a reader.
        def self.streamable_failures
          values = [proc {}, ::Protocol::HTTP::Body::Buffered.new]
          body = ::Protocol::HTTP::Body::Streamable::Body.new(*values)
          found = %i[@block @input].map { |name| body.instance_variable_get(name) }
          return [] if found == values

          [failure("protocol-http", "Protocol::HTTP::Body::Streamable::Body expected its block in @block and its " \
                                    "input in @input, found #{found.map(&:class).join(' and ')}")]
        end

        def self.failure(gem, text) = "#{gem} #{installed(gem)}: #{text}"

        def self.installed(gem)
          name = VERSIONS[gem]
          name ? Object.const_get(name) : "(unknown version)"
        rescue NameError
          "(unknown version)"
        end

        def self.hook_failures(hooks)
          hooks.filter_map do |gem, receiver, name, *expected|
            found = Hook.describe(receiver, name)
            next if found && Hook.accepts?(expected, found)

            failure(gem, "#{receiver}##{name} expected #{Hook.format(name, *expected)}, " \
                         "found #{found ? Hook.format(name, *found) : 'nothing'}")
          end
        end

        # Visibility, parameter shape and defining owner, ignoring positional names.
        module Hook
          POSITIONAL = ["_", "_ = ?"].freeze
          # Arguments that a caller can omit, other than an optional positional.
          OMISSIBLE = /\A(?:\w+: \?|\*{1,2}|&)\z/

          def self.format(name, visibility, parameters, owner) = "#{visibility} #{name}#{parameters} from #{owner}"

          # Whether a hook is as expected, or only adds arguments that a caller
          # can omit to a shape that ends in "...".
          def self.accepts?(expected, found)
            visibility, shape, owner = expected
            return found == expected unless shape.end_with?("...)")

            positional, named = tokens(shape)[0..-2].partition { |token| POSITIONAL.include?(token) }
            rest = tokens(found[1])
            return false if found.values_at(0, 2) != [visibility, owner] || rest.shift(positional.size) != positional

            added = rest - named
            added.delete("_ = ?") unless positional.include?("_ = ?")
            (named - rest).empty? && added.all?(OMISSIBLE)
          end

          def self.tokens(shape) = shape[1..-2].split(", ")

          # The method's visibility, parameter shape and defining owner, or nil.
          def self.describe(receiver, name)
            target = Object.const_get(receiver)
            method = target.instance_method(name)
            inherit = true
            # Describe the upstream definition beneath our own prepended patch.
            if method.owner.equal?(ListUnlink)
              method = method.super_method or return
              target = method.owner
              inherit = false
            end
            visibility = if target.public_method_defined?(name, inherit) then :public
                         elsif target.protected_method_defined?(name, inherit) then :protected
                         else :private
                         end
            [visibility, shape(method.parameters), method.owner.to_s]
          rescue NameError
            nil
          end

          def self.shape(parameters)
            tokens = parameters.map do |kind, name|
              case kind
              when :req then "_"
              when :opt then "_ = ?"
              when :rest then "*"
              when :keyreq then "#{name}:"
              when :key then "#{name}: ?"
              when :keyrest then "**"
              when :nokey then "**nil"
              else "&"
              end
            end
            "(#{tokens.join(', ')})"
          end
        end
        private_constant :Hook
      end
    end
  end
end

# frozen_string_literal: true

module ConnectRPC
  module Async
    module Internal
      # Passes the cancel of some tasks on to every non-transient task below
      # them. Async does that only for a task that ends with the cancel: one
      # whose cleanup raises, or that swallows the cancel, leaves its children
      # running.
      #
      # A relay cancels no task twice, as a second cancel would interrupt the
      # task's cleanup. How a task ended does not tell whether Async reached its
      # children, so the relay records the cancels themselves: Async's cascade
      # calls each child's public `cancel`, which Tracked overrides. A child is
      # remembered below the task that started it, also after it moves to
      # another parent or turns transient. One that was transient from the start
      # belongs to nobody here.
      #
      # A task has to be tracked before its cancel. From `follow` on, a watcher
      # waits for each task to end and cancels the children that no cancel has
      # reached. It does so as Async would: once, and without forcing a cancel
      # that the child defers. Async does not log the failure of a task that has a
      # watcher by then, as it does for one that nobody waits for.
      class CancelRelay
        # Extends a tracked task. A task can have several relays, as when its
        # connection retires after the client reset its stream. Each one sees
        # every later cancel, so together they cancel it once, too.
        module Tracked
          def cancel(...)
            relays = @connectrpc_cancel_relays
            relays.each { |relay| relay.entered(self) }
            super
          ensure
            relays.each { |relay| relay.left(self) }
          end

          def async(*, **options, &block)
            relays = @connectrpc_cancel_relays
            return super if options[:transient] || !block

            child = super do |task, *rest|
              relays.each { |relay| relay.adopt(task, self) }
              block.call(task, *rest)
            end
            relays.each { |relay| relay.started(child, self) }
            child
          end

          def connectrpc_cancel_relays = @connectrpc_cancel_relays || []

          # A new array each time, as a cancel in progress still uses the old one.
          def connectrpc_cancel_relays=(relays)
            @connectrpc_cancel_relays = relays
          end
        end
        private_constant :Tracked

        # `cancelled` says whether a cancel reached the task, and `passing`
        # counts those still in progress. The cancel of an ended task returns
        # once it went through to the children.
        Member = Struct.new(:children, :cancelled, :passing, :watched)
        private_constant :Member

        # Runs the block, which cancels `task`, and follows it. A finished task
        # needs no relay, and one that a relay tracks already needs no other.
        def self.follow(task)
          return yield if task.finished? || (task.is_a?(Tracked) && task.connectrpc_cancel_relays.any?)

          relay = new([task])
          begin
            yield
          ensure
            relay.follow
          end
        end

        # Never yields.
        def initialize(tasks)
          @members = {}.compare_by_identity
          @watchers = []
          tasks.each { |task| track(task) }
        end

        # One transient task starts and outlives all watchers, so neither an
        # interruption nor the end of the caller leaves a task without one.
        def follow
          @follower = ::Async::Task.new(::Async::Task.current, transient: true, finished: false) do
            tasks = @members.keys # Others can join while a watcher starts.
            tasks.each { |task| watch(task) }
            while (watcher = @watchers.shift)
              Internal.join(watcher)
            end
            # Every task has ended. One that the application still holds need
            # not keep the others.
            @members.each_key { |task| task.connectrpc_cancel_relays -= [self] }
          end
          @follower.run
        end

        # The rest is for Tracked.

        def entered(task)
          member = @members.fetch(task)
          member.cancelled = true
          member.passing += 1
          # Also children made with Task.new, before the cancel can go through
          # to them.
          collect(task)
        end

        def left(task) = @members.fetch(task).passing -= 1

        # Called on the child, before the application's block.
        def adopt(task, parent)
          track(task)
          @members.fetch(parent).children[task] = true
        end

        # Nobody else cancels a child that starts below a task whose cancel is over.
        def started(task, parent)
          return unless following?

          task.cancel if @members.fetch(parent).cancelled && ended?(parent) && !@members.fetch(task).cancelled
          watch(task)
        end

        private

        def track(task, cancelled: false)
          return if @members.key?(task)

          @members[task] = Member.new({}.compare_by_identity, cancelled, 0, false)
          task.extend(Tracked)
          task.connectrpc_cancel_relays += [self]
          collect(task)
        end

        # Adds the current children, such as those made with Task.new, which
        # `async` never saw. Below a task that ended with its cancel, Async has
        # reached each of them before.
        def collect(task)
          member = @members.fetch(task)
          reached = member.cancelled && task.cancelled?
          task.children&.each do |child|
            next if child.transient?

            track(child, cancelled: reached)
            member.children[child] = true
          end
        end

        def following? = !!@follower && !@follower.finished?

        # Whether the task has settled and no cancel is on its way through it.
        def ended?(task)
          CompletionJoin.settled?(task) && !task.alive? && @members.fetch(task).passing.zero?
        end

        def watch(task)
          member = @members.fetch(task)
          return if member.watched || !following?

          member.watched = true
          @watchers << (watcher = ::Async::Task.new(@follower, transient: true, finished: false) do |current|
            await(task)
            current.yield until ended?(task)
            # The cancel of a task that ended by itself can still come. Its parent
            # was cancelled, too, and watches it again then.
            member.cancelled ? pass_on(task) : member.watched = false
          end)
          watcher.run
        end

        def await(task)
          task.wait
        rescue Exception # rubocop:disable Lint/RescueException -- the task's own end, unless it still runs
          raise unless CompletionJoin.settled?(task)
        end

        def pass_on(task)
          collect(task)
          children = @members.fetch(task).children.keys
          children.each do |child|
            child.cancel unless @members.fetch(child).cancelled
            watch(child)
          end
        end
      end
      private_constant :CancelRelay
    end
  end
end

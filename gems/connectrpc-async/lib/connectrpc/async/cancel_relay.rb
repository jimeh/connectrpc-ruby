# frozen_string_literal: true

module ConnectRPC
  module Async
    module Internal
      # Passes the cancel of some tasks on to every non-transient task below
      # them. Async does that only for a task that ends with the cancel: one
      # whose cleanup raises, or that swallows the cancel, leaves its children
      # running.
      #
      # A second cancel would interrupt a task's cleanup, so each task gets one,
      # and one more only to force a cancel that it still defers. How a task
      # ended does not tell whether Async reached its children, so each tracked
      # task records its own cancels: Async's cascade calls each child's public
      # `cancel`, which Tracked overrides. The record stays with the task, where
      # a later relay finds it, as when a connection retires after its client
      # reset a stream.
      #
      # A task has to be tracked before its cancel. From `follow` on, a watcher
      # waits for each task to end and cancels the children that no cancel has
      # reached. Async does not log the failure of a task that has a watcher by
      # then, as it does for one that nobody waits for.
      class CancelRelay
        # Marks a child that was transient when it was first seen. It belongs to
        # nobody here, also once a cancel by the application has cleared the flag.
        module Outsider; end
        private_constant :Outsider

        # Extends a tracked task.
        module Tracked
          attr_accessor :connectrpc_cancel_member

          # Async would pass the cancel of an ended task on to all its children,
          # also to those that are in their cleanup.
          def cancel(later = false, cause: $!) # rubocop:disable Style/OptionalBooleanParameter, Style/SpecialGlobalVars -- as Async's
            connectrpc_cancel_member.cancelling
            return super unless connectrpc_cancel_member.settled?

            connectrpc_cancel_member.pass_through(cause)
          end

          def async(*, **options, &block)
            return super unless block

            child = super do |task, *rest|
              connectrpc_cancel_member.adopt(task)
              block.call(task, *rest)
            end
            connectrpc_cancel_member.started(child)
            child
          end
        end

        # What is known of a tracked task. A child is remembered below the task
        # that started it, also after it moves to another parent or turns
        # transient.
        class Member
          attr_reader :task
          attr_accessor :relay

          # Returns the member of `task`, which `relay` tracks from now on unless
          # another one still does.
          def self.track(task, relay, cancelled: false)
            if task.is_a?(Tracked)
              member = task.connectrpc_cancel_member
              member.relay = relay if member.relay.over?
              return member
            end

            member = new(task, relay, cancelled)
            task.extend(Tracked)
            task.connectrpc_cancel_member = member
            member.children
            member
          end

          def initialize(task, relay, cancelled)
            @task = task
            @relay = relay
            @cancelled = cancelled
            @children = {}.compare_by_identity
          end

          def cancelled? = @cancelled
          def settled? = CompletionJoin.settled?(@task)

          # Whether the task has settled, and its fiber has cancelled the children
          # if it does so.
          def ended? = settled? && !@task.alive?

          # Called before each cancel of the task. It remembers the children made
          # with Task.new, too, which `async` never saw.
          def cancelling
            children
            @forced = true if @cancelled && @task.cancel_deferred?
            @cancelled = true
          end

          # The members of all children seen until now. A child made with Task.new
          # that is first seen after the task ended with its cancel has got one
          # from Async, unless it is newer than that.
          def children
            reached = @cancelled && !@passed && @task.cancelled?
            @task.children&.each { |child| adopt(child, cancelled: reached) }
            @children.keys
          end

          # Called on a new child before the application's block, and for each
          # child found later.
          def adopt(child, cancelled: false)
            return if child.is_a?(Outsider)
            return child.extend(Outsider) if child.transient? && !child.is_a?(Tracked)

            @children[Member.track(child, @relay, cancelled: cancelled)] = true
          end

          # Nobody else cancels a child that starts below a task whose cancel is over.
          def started(task)
            return unless task.is_a?(Tracked)

            child = task.connectrpc_cancel_member
            CancelRelay.follow(task) { task.cancel } if @cancelled && ended? && !child.cancelled?
          ensure
            child&.watch
          end

          # Passes a cancel of this settled task on, through children that have
          # settled, too. An interruption of the caller comes after the delivery,
          # so it is raised once every child has its cancel.
          def pass_through(cause)
            interruption = deliver_below(cause, {}.compare_by_identity)
            raise interruption if interruption
          end

          # Has the task watched, unless that is over: its children get the cancel
          # that it leaves out.
          def watch
            return if @watched || (ended? && (@passed || !@cancelled)) || !@relay.following?

            @watched = true
            @relay.start do
              await
              @watched = false
              pass_on
            end
          end

          # Gives the children the cancel that this ended task got, if any. If it
          # ended with that, Async has passed it on, except to those that were no
          # longer among its children or had turned transient. Called again, it goes
          # to those made with Task.new since.
          def pass_on
            return unless @cancelled
            return pass_through(nil) unless @passed || @task.cancelled?

            members = children
            @passed = true
            members.each do |child|
              child.task.cancel unless child.cancelled?
              child.watch
            end
          end

          def await
            begin
              @task.wait
            rescue Exception # rubocop:disable Lint/RescueException -- the task's own end, unless it still runs
              raise unless settled?
            end
            ::Async::Task.current.yield until ended?
          end

          def forget = @children.clear

          protected

          # The cancel goes to children that got none, unless this task's fiber is
          # still about to cancel them, and to those that defer theirs, which
          # forces it. Returns the first interruption of the caller.
          def deliver_below(cause, seen)
            members = children
            seen[self] = @cancelled = true
            @passed = ended?
            interruptions = members.map do |child|
              if child.settled?
                child.deliver_below(cause, seen) unless seen.key?(child)
              elsif child.due?(self)
                child.deliver(cause)
              end
            end
            # As Async does. It removes a task whose last child moved away.
            @task.consume
            interruptions.compact.first
          end

          def due?(parent) = @cancelled ? !@forced && @task.cancel_deferred? : parent.ended?

          def deliver(cause)
            [interruption { @task.cancel(true, cause: cause) }, interruption { watch }].compact.first
          end

          private

          def interruption
            yield
            nil
          rescue Exception => e # rubocop:disable Lint/RescueException -- raised once every child has its cancel
            e
          end
        end
        private_constant :Tracked, :Member

        # Runs the block, which cancels `task`, and follows it. A finished task
        # needs no relay, and one that a relay tracks already needs no other.
        def self.follow(task)
          return yield if task.finished? || (task.is_a?(Tracked) && !task.connectrpc_cancel_member.relay.over?)

          relay = new([task])
          begin
            yield
          ensure
            relay.follow
          end
        end

        # Never yields.
        def initialize(tasks)
          @roots = {}.compare_by_identity
          @over = false
          add(tasks)
        end

        def add(tasks)
          tasks.each { |task| @roots[Member.track(task, self)] = true }
        end

        # Every task seen until now, wherever it is.
        def tasks = members.map(&:task)

        # Called once the roots are cancelled. One transient task starts and
        # outlives all watchers, so neither an interruption nor the end of the
        # caller leaves a task without one.
        def follow
          return finish if members.all?(&:ended?)

          @over = false
          @follower = ::Async::Task.new(::Async::Task.current, transient: true, finished: false) { run }
          @follower.run
        end

        # The rest is for Member.

        # Whether every task has ended, so that a later one needs another relay.
        def over? = @over
        def following? = !!@follower && !@over
        def start(&) = ::Async::Task.new(@follower, transient: true, finished: false, &).run

        private

        def members
          seen = {}.compare_by_identity
          pending = @roots.keys
          while (member = pending.pop)
            next if seen.key?(member)

            seen[member] = true
            pending.concat(member.children)
          end
          seen.keys
        end

        def run
          # A root that finished by itself got no cancel, but can have left a child
          # that moved away.
          finished = @roots.keys.select { |root| root.task.finished? && !root.cancelled? }
          finished.each { |root| root.task.cancel }
          until (found = members).all?(&:ended?)
            found.each do |member|
              member.relay = self
              member.ended? ? member.pass_on : member.watch
            end
            found.each(&:await)
          end
          finish
        end

        # A task that the application still holds need not keep the others.
        def finish
          members.each(&:forget)
          @over = true
        end
      end
      private_constant :CancelRelay
    end
  end
end

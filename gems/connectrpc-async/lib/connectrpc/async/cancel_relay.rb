# frozen_string_literal: true

module ConnectRPC
  module Async
    module Internal
      # Passes the cancel of some tasks on to every non-transient task below
      # them. Async does that only for a task that ends with the cancel: one
      # whose cleanup raises, or that swallows the cancel, leaves its children
      # running.
      #
      # A task has to be tracked before its cancel. From then on it records its
      # own cancels, as Async's cascade calls each child's public `cancel`. From
      # `follow` on, which comes after all cancels of the caller, a task that has
      # ended cancels the children that no cancel has reached. A second cancel
      # would interrupt a child's cleanup, or the section in which it defers the
      # first, so the relay never gives one by itself. Only another cancel of the
      # ended task, as by a later relay or Async's cascade, forces what a child
      # below it still defers. Async does not check that: the children of a task
      # that ends with its cancel get one from it, also after one from the
      # application or the relay.
      #
      # A child that is transient when it is first seen is left alone for as long
      # as it stays that. A cancel by the application clears the flag. A child that
      # turned transient or moved away before its parent was tracked is left alone,
      # too. The relay cannot know of a cancel that a child made with Task.new gets
      # before it is tracked.
      class CancelRelay
        # Extends a tracked task.
        module Tracked
          attr_accessor :connectrpc_cancel_member

          # Async would pass the cancel of an ended task on to all its children,
          # also to those that are in their cleanup.
          def cancel(later = false, cause: $!) # rubocop:disable Style/OptionalBooleanParameter, Style/SpecialGlobalVars -- as Async's
            connectrpc_cancel_member.cancelling
            return super unless connectrpc_cancel_member.settled?

            interruption = connectrpc_cancel_member.pass_through(cause)
            raise interruption if interruption
          end

          def async(*, **options, &block)
            return super if !block || connectrpc_cancel_member.outside?

            child = super do |task, *rest|
              connectrpc_cancel_member.adopt(task)
              block.call(task, *rest)
            end
            connectrpc_cancel_member.cancel_late(child)
            child
          end

          # Async's cancel of a transient task clears the flag here, too.
          def transient=(value)
            super
            connectrpc_cancel_member.enter unless value
          end

          # Async calls it when the task has ended, with its fiber gone and its own
          # cascade over, and again each time that a child is removed. The cascade
          # has cancelled a child made with Task.new that is first seen here.
          def consume
            return super unless connectrpc_cancel_member.ending?

            connectrpc_cancel_member.children
            super
            interruption = connectrpc_cancel_member.finish
            # A task that ends by itself has nobody left to interrupt.
            raise interruption if interruption && ::Async::Task.current?
          end
        end

        # What is known of a tracked task. A child is remembered below the task
        # that started it, also after it moves to another parent or turns
        # transient.
        class Member
          attr_reader :task

          # The member of `task`, which is tracked from now on, as is all below it.
          # It can be transient itself.
          def self.track(task)
            member = task.is_a?(Tracked) ? task.connectrpc_cancel_member : new(task)
            member.tap(&:join)
          end

          def initialize(task, cancelled: false)
            @task = task
            @cancelled = cancelled
            @outside = task.transient?
            @finished = ended?
            @children = {}.compare_by_identity
            task.extend(Tracked)
            task.connectrpc_cancel_member = self
          end

          def cancelled? = @cancelled
          def outside? = @outside
          def settled? = CompletionJoin.settled?(@task)

          # Whether the task has settled, and its fiber has cancelled the children
          # if it does so.
          def ended? = settled? && !@task.alive?

          # Whether the task has ended and `finish` is due.
          def ending? = !@finished && !@outside && ended?

          def join
            @outside = false
            children
          end

          # Lets the task pass its cancel on once it has ended, as all that is
          # found below it.
          def release = @released = true

          # Called before each cancel of the task. It remembers the children made
          # with Task.new, too, which `async` never saw.
          def cancelling
            children
            @forced = true if @cancelled && @task.cancel_deferred?
            @cancelled = true
          end

          # The members of all children seen until now. What is below a new one is
          # tracked as well, without recursion, as a tree can be deep.
          def children
            found = scan
            while (member = found.pop)
              found.concat(member.scan)
            end
            @children.keys
          end

          # Called on a new child before the application's block, and for each child
          # found later. Returns the child's member if it was not tracked before.
          def adopt(child, cancelled: false)
            known = child.is_a?(Tracked)
            member = known ? child.connectrpc_cancel_member : Member.new(child, cancelled: cancelled)
            return if member.still_outside?

            member.release if @released
            @children[member] = true
            member unless known
          end

          # Nobody else cancels a child that comes below a task whose cancel is over.
          def cancel_late(child)
            return unless @released && @cancelled && ended? && child.is_a?(Tracked)

            member = child.connectrpc_cancel_member
            child.cancel(true, cause: nil) unless member.outside? || member.cancelled?
          end

          # The task is no longer transient. If it is still below a tracked task,
          # it belongs there from now on, with its children.
          def enter
            return unless @outside && (parent = @task.parent).is_a?(Tracked)

            parent.connectrpc_cancel_member.adopt(@task)
            children
            parent.connectrpc_cancel_member.cancel_late(@task)
          end

          # Called once, when the task has ended.
          def finish
            @finished = true
            @ended&.signal
            pass_on if @released
          end

          # Gives the children the cancel that this ended task got, if any. If it
          # ended with that, Async has passed it on, except to those that had moved
          # away or turned transient. Called again, it goes to those that came
          # since. Returns the first interruption of the caller.
          def pass_on
            return unless @cancelled && ended?
            return pass_through(nil, force: false) unless @passed || @task.cancelled?

            @passed = true
            children.filter_map { |child| child.deliver(nil) if child.due? }.first
          end

          # Passes a cancel of this settled task on, through children that have
          # settled, too. It goes to those that got none, unless their parent's
          # fiber is still about to cancel them, and with `force` to those that
          # defer one from before. Returns the first interruption of the caller.
          def pass_through(cause, force: true)
            interruption = nil
            seen = {}.compare_by_identity
            pending = [[self, nil, false]]
            while (member, parent, forced = pending.pop)
              if !member.settled?
                due = member.cancelled? ? forced && member.deferring? : parent.ended? && member.due?
                interruption = [interruption, member.deliver(cause)].compact.first if due
              elsif !seen.key?(member)
                seen[member] = true
                pending.concat(member.passing.reverse.map { |child| [child, member, force && child.deferring?] })
              end
            end
            # As Async does. It removes a task whose last child moved away.
            seen.keys.reverse_each { |member| member.task.consume }
            interruption
          end

          # Waits until the task has ended, but not on its promise: Async logs the
          # failure of a task only if nobody does that.
          def await
            (@ended ||= ::Async::Condition.new).wait until ended?
          end

          def forget = @children.clear

          protected

          # Remembers the children that the task has now. One made with Task.new
          # that is first seen when the task has just ended with its cancel has got
          # one from Async.
          def scan
            reached = @cancelled && !@finished && @task.cancelled?
            @task.children.to_a.filter_map { |child| adopt(child, cancelled: reached && !child.transient?) }
          end

          # Whether the task is still as transient as when it was first seen.
          def still_outside? = @outside &&= @task.transient?

          def passing
            found = children
            @cancelled = true
            @passed = ended?
            found
          end

          # Whether the task still needs a cancel. A parent that it has moved to can
          # be about to give it one: at its end, as it got a cancel itself.
          def due?
            parent = @task.parent
            !@cancelled && !(parent.is_a?(Tracked) && parent.connectrpc_cancel_member.unwinding?)
          end

          def unwinding? = @released && @cancelled && !@outside && !ended?

          # Whether the task still defers its one cancel.
          def deferring? = !@forced && @cancelled && @task.cancel_deferred?

          # An interruption of the caller comes after the delivery, so it is raised
          # once every child has its cancel.
          def deliver(cause)
            @task.cancel(true, cause: cause)
            nil
          rescue Exception => e # rubocop:disable Lint/RescueException -- raised once every child has its cancel
            e
          end
        end

        # Runs a new task on the reactor's next turn. `Task#run` would let other
        # tasks go first, and a caller can still have a cancel to time.
        Start = Struct.new(:task) do
          def alive? = true
          def transfer = (task.run unless task.finished?)
        end
        private_constant :Tracked, :Member, :Start

        # Runs the block, which cancels `task`, and follows it.
        def self.follow(task)
          return yield if task.finished?

          relay = new([task])
          begin
            yield
          ensure
            relay.follow
          end
        end

        # Never yields.
        def initialize(tasks = [])
          @roots = {}.compare_by_identity
          add(tasks)
        end

        def add(tasks)
          tasks.each { |task| @roots[Member.track(task)] = true }
        end

        # Every task seen until now, wherever it is.
        def tasks = members.map(&:task)

        # Lets the tasks pass their cancels on when they end. Never yields.
        def release = members.each(&:release)

        # Called once the roots are cancelled, and never yields either. One
        # transient task does what is left, which neither an interruption nor the
        # end of the caller stops: it passes on the cancels of the tasks that have
        # ended by now, and later those to what came below an ended task in another
        # way than through `async`.
        def follow
          return forget if release.all?(&:ended?)

          follower = ::Async::Task.new(::Async::Task.current, transient: true, finished: false) { run }
          Fiber.scheduler.push(Start.new(follower))
        end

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
            found.each(&:release).each(&:pass_on)
            found.each(&:await)
          end
          forget
        end

        # A task that the application still holds need not keep the others.
        def forget = members.each(&:forget)
      end
      private_constant :CancelRelay
    end
  end
end

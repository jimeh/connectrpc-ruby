# frozen_string_literal: true

module ConnectRPC
  module Async
    module Internal
      # Joins a task and its non-transient descendants until every one has
      # settled: its promise resolved, so its block, ensure included, has
      # returned. Async resolves a cancelled task's promise before it stops
      # that task's children and clears its fiber, and Task#finished? turns
      # true with no signal to wait on. Past the settled boundary only that
      # bookkeeping remains (stop_children raising into children the walk
      # still joins, then finish!), which runs no application code and
      # touches no descriptor. So a descriptor closed after a join is no
      # longer in use by any fiber the join saw.
      #
      # The boundary assumes a task's block never starts after its promise
      # resolved. Async 2.46.0 allows that only when an initialized task that
      # already has children is cancelled, the cancel cascade into those
      # children yields, and something then runs the task. No task here gains
      # children before it runs, and a task that may be cancelled before it
      # runs is started only behind a finished? or status guard.
      class CompletionJoin
        def self.settled?(task) = task.completed? || task.failed? || task.cancelled?

        # One non-yielding pass over the target and every identity already
        # retained, returning each unsettled task. Every non-transient child
        # seen is retained, so it stays joined after it is reparented away or
        # flagged transient. A transient child's subtree is skipped. A task comes
        # before those below it, as a child can depend on its parent's end for its
        # cancel. The last child comes first: Async cancels them in order, so the
        # others have often ended by then, and the join wakes less often.
        def self.unsettled(target, retained)
          pending = []
          seen = {}.compare_by_identity
          stack = [target, *retained.keys].reverse
          while (node = stack.pop)
            next if seen.key?(node)

            seen[node] = true
            pending << node unless settled?(node)
            node.children&.each do |child|
              next if child.transient?

              retained[child] = true
              stack << child
            end
          end
          pending
        end

        # Async cancels a task's children only if the task ends with its cancel.
        # Cancels the children of a task that ended otherwise, such as by a
        # cleanup that raised. `cancelled` maps each task that a cancel reached to
        # whether it still ran then. Returns an interruption that this let in.
        def self.cancel_orphans(tasks, cancelled)
          escapes = []
          tasks.each do |task|
            next unless cancelled[task] && settled?(task)

            cancelled[task] = false
            task.children&.to_a&.each do |child|
              next if child.transient?

              if task.cancelled?
                # Async cancels this one. If it started late, it is not known yet.
                cancelled[child] = true unless cancelled.key?(child)
              else
                # The children of one that ended by itself or failed are next in
                # line. Async cancels those of one that had been cancelled again.
                cancelled[child] = true
                escapes << Teardown.capture { child.cancel } unless child.completed? || child.failed?
              end
            end
          end
          escapes.compact.first
        end

        # A join retains its caller's first interruption until every task it
        # joins has settled, then raises it. An interruptible join raises it
        # at once and leaves the tasks running on their own. A task's own
        # failure is never raised: the task that failed reports it. With
        # `cancelled`, it also cancels what Async leaves running; see above.
        def self.call(task, interruptible: false, cancelled: nil)
          interruption = nil
          begin
            yield if block_given?
          rescue Exception => e # rubocop:disable Lint/RescueException -- finish the join before propagating caller interruption
            raise if interruptible

            interruption = e
          end
          retained = {}.compare_by_identity
          until (pending = unsettled(task, retained)).empty?
            raise ArgumentError, "Cannot join the current task" if pending.any?(&:current?)

            # A task that has not run yet is waited on: another fiber may
            # start it.
            waiting = pending.first
            begin
              escape = cancel_orphans([task, *retained.keys], cancelled) if cancelled
              interruption ||= escape
              waiting.wait
            rescue Exception => e # rubocop:disable Lint/RescueException -- repeated interruption cannot abandon retirement
              next if waiting.failed? && waiting.result.equal?(e)
              raise if interruptible

              interruption ||= e
            end
          end
          raise interruption if interruption

          task.result
        end
      end
      private_constant :CompletionJoin
    end
  end
end

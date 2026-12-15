# frozen_string_literal: true

module ConnectRPC
  module Async
    module Internal
      # Async 2.46.0's List#remove! clears a removed node's head but keeps its
      # tail, the node that followed it. A finished task that something still
      # holds then keeps every sibling removed after it, each with its
      # promise's result, reachable (socketry/async#485). Prepended to
      # Async::List only while the loaded async leaves the tail set, so a
      # fixed async gets no patch, and active process-wide only once the boot
      # checks pass. Async reads a node's tail only while the node is linked;
      # a re-appended node gets a new tail.
      module ListUnlink
        TRIAL = :connectrpc_list_unlink_trial
        @active = false

        # Whether the patch still has to be installed and activated: the
        # loaded async leaves a removed node's tail set. While inactive the
        # probe measures async's own removal, so a retried require decides
        # afresh.
        def self.needed? = !@active && retains_tail?

        # Prepends the patch, inactive; the caller activates it once the boot
        # checks pass under trial.
        def self.install
          ::Async::List.prepend(self) unless ::Async::List.include?(self)
          nil
        end

        # Clears tails only on the calling fiber while the block runs, so other
        # threads and fibers never see an unverified patch, whatever ends it.
        def self.trial
          previous = Thread.current[TRIAL]
          Thread.current[TRIAL] = true
          yield
        ensure
          Thread.current[TRIAL] = previous
        end

        def self.activate
          @active = true
          nil
        end

        def self.active? = @active || Thread.current[TRIAL] == true

        # Behavioural probe on a scratch list, so it follows the loaded async
        # rather than its version.
        def self.retains_tail?
          list = ::Async::List.new
          removed = ::Async::List::Node.new
          list.append(removed)
          list.append(::Async::List::Node.new)
          list.remove(removed)
          !removed.tail.nil?
        end

        private

        # A subclass's removed callback may link the node again, which sets
        # its head; such a node keeps the tail that append gave it.
        def remove!(node)
          removed = super
          node.tail = nil if ListUnlink.active? && node.head.nil?
          removed
        end
      end
    end
  end
end

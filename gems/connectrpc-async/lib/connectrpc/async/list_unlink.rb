# frozen_string_literal: true

module ConnectRPC
  module Async
    module Internal
      # Async 2.46.0's List#remove! clears a removed node's head but keeps its
      # tail, the node that followed it. A finished task that something still
      # holds then keeps every sibling removed after it, each with its
      # promise's result, reachable (socketry/async#485). Prepended to
      # Async::List process-wide only while the loaded async leaves the tail
      # set, so a fixed async gets no patch. Async reads a node's tail only
      # while the node is linked; a re-appended node gets a new tail.
      module ListUnlink
        def self.install
          ::Async::List.prepend(self) if !::Async::List.include?(self) && retains_tail?
          nil
        end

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
          node.tail = nil if node.head.nil?
          removed
        end
      end
    end
  end
end

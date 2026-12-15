# frozen_string_literal: true

require "objspace"
require "securerandom"

# Walks what a finished Async task keeps reachable (#322, socketry/async#485).
# Shared by the Async host and Falcon retention specs.
module TaskRetention
  # Bounds the walk; exhausting it fails rather than passing.
  BUDGET = 200_000

  # The objects reachable from `root`, by identity. Classes, VM internals,
  # fibers, threads, schedulers and `excluded` (the live session's lifetime
  # task, which the held task's removal detached it from) are not entered.
  # Skipping VM internals (ObjectSpace::InternalObjectWrapper) also skips a
  # Proc's captured locals, so the walk cannot see what a closure keeps. A
  # finished task clears its @block and @fiber, so the retention it checks
  # runs through plain instance variables and the promise's value.
  def retained_from(root, excluded:)
    seen = {}.compare_by_identity
    stack = [root]
    until stack.empty?
      object = stack.pop
      next if seen.key?(object) || !walkable?(object, excluded)

      seen[object] = true
      raise "Retention walk exceeded #{BUDGET} objects" if seen.size > BUDGET

      ObjectSpace.reachable_objects_from(object)&.each { |child| stack << child }
    end
    seen.keys
  end

  # Gates N handlers, one unique payload marker each, and releases them in
  # creation order while the next one still runs, so every handler but the
  # last leaves the session's children list with a later sibling linked
  # after it. Handlers call `handle` with their marker and task.
  class Ordering
    def initialize(count, prefix)
      @markers = Array.new(count) { |index| "#{prefix}-#{index}-#{SecureRandom.hex(8)}" }
      @gates = @markers.to_h { |marker| [marker, Async::Promise.new] }
      @entered = @markers.to_h { |marker| [marker, Async::Promise.new] }
    end

    attr_reader :markers

    # Called from the handler, on the request's own fiber. Other requests,
    # such as a connection's warm-up, pass straight through.
    def handle(marker, task)
      return unless @entered.key?(marker)

      @entered.fetch(marker).resolve(task)
      @gates.fetch(marker).wait
    end

    # Starts the calls and releases them as described, calling `removed`
    # with each released handler task until its removal is observed. Returns
    # the handler tasks in marker order.
    def run(start:, removed:)
      # Each handler runs before the next request starts, so handlers join
      # the session's children in marker order.
      entered = lambda do |marker|
        start.call(marker)
        @entered.fetch(marker).wait
      end
      handlers = @markers.first(2).map(&entered)
      @markers.each_with_index do |marker, index|
        @gates.fetch(marker).resolve(true)
        removed.call(handlers[index])
        following = @markers[index + 2]
        handlers << entered.call(following) if following
      end
      handlers
    end

    def release_all = @gates.each_value { |gate| gate.resolve(true) }
  end

  # Asserts (a) and (b) independently for a held handler task: no later
  # handler task, and no HTTP response or payload marker, is reachable.
  def expect_no_retention(held, later_ids:, markers:, excluded:)
    expect([held.finished?, held.parent]).to eq([true, nil])
    GC.start(full_mark: true, immediate_sweep: true)
    reached = retained_from(held, excluded: excluded)
    handlers = reached.select { |object| object.is_a?(Async::Task) && later_ids.include?(object.object_id) }
    responses = reached.grep(Protocol::HTTP::Response)
    strings = reached.grep(String)
    found = ->(marker) { strings.any? { |string| string.b.include?(marker.b) } }
    aggregate_failures do
      expect(handlers.size).to eq(0), "(a) later handler tasks reachable from the held handler: #{handlers.size}"
      expect(responses.size).to eq(0), "(b) responses reachable from the held handler: #{responses.size}"
      expect(found.call(markers.first)).to be(false), "(b) the held handler's own payload is reachable"
      later = markers.drop(1).count(&found)
      expect(later).to eq(0), "(b) later handlers' payloads reachable from the held handler: #{later}"
    end
  end

  private

  def walkable?(object, excluded)
    case object
    when Module, ObjectSpace::InternalObjectWrapper, Fiber, Thread, Async::Scheduler then false
    else excluded.none? { |skip| skip.equal?(object) }
    end
  end
end

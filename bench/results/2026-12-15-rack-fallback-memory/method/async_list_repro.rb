# frozen_string_literal: true

# Minimal reproduction for the upstream report (async-list-report.md): with
# async alone, one finished task that the application still references keeps
# its successor at removal reachable, and that task its own, so when siblings
# finish in creation order it keeps every later sibling and its result.
# Usage (any bundle with async 2.x):
#
#   ruby async_list_repro.rb [TASKS] [--unlink]
#
# --unlink applies the change the report proposes (List#remove! also clears
# the removed node's tail) before the run.
require "async"

count = Integer(ARGV.find { |argument| argument.match?(/\A\d+\z/) } || 1000)

if ARGV.include?("--unlink")
  Async::List.prepend(Module.new do
    private def remove!(node)
      removed = super
      node.tail = nil
      removed
    end
  end)
end

held = nil
Sync do |parent|
  gate = Async::Condition.new
  # Children of one parent finish in creation order, as concurrent request
  # handlers under one server task usually do. Each returns a 64 KiB result.
  tasks = Array.new(count) do
    parent.async do
      gate.wait
      "x" * 65_536
    end
  end
  gate.signal
  tasks.each(&:wait)
  # The application keeps one finished task, as a response body's closure
  # keeps the handler that produced it.
  held = tasks.first
  tasks.clear
end

GC.start(full_mark: true, immediate_sweep: true)
finished = ObjectSpace.each_object(Async::Task).count(&:finished?)
chain = 0
bytes = 0
node = held
while node.is_a?(Async::Task)
  chain += 1
  bytes += node.wait.bytesize
  node = node.tail
end
puts "async #{Async::VERSION}, #{count} tasks: #{finished} finished tasks reachable after a full GC, " \
     "#{chain} on the held task's tail chain, holding #{bytes / 1024} KiB of results"

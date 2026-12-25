# frozen_string_literal: true

require_relative "support/task_tree"

# Async cancels the children of a task only if that task ends with its cancel.
# The relay does it however the task ends, and gives no task a second cancel.
RSpec.describe "CancelRelay" do
  relay = AsyncHelpers::INTERNAL.const_get(:CancelRelay)
  join = AsyncHelpers::INTERNAL.const_get(:CompletionJoin)

  # Yields a tree whose tasks end on their first cancel if `open` names them.
  def with_tree(open: [])
    reactor do |task|
      tree = TaskTree.new(open)
      yield task, tree
    ensure
      tree&.stop
    end
  end

  def expect_cancel(task, tree, name)
    wait_until(task, "a cancel of #{name}") { tree.cancelled?(name) }
  end

  def expect_end(task, tree, *names)
    wait_until(task, "the end of #{names.join(', ')}; #{tree.tasks.transform_values(&:status)}") do
      tree.settled?(*names)
    end
  end

  define_method(:cancel_followed) { |root| relay.follow(root) { root.cancel } }

  def expect_ready(task, tree, *names)
    wait_until(task, "the tree; #{tree.tasks}") { tree.ready?(*names) }
  end

  %i[raise return].each do |ending|
    it "cancels what an Async cascade leaves out below tasks that #{ending}, once" do
      with_tree do |task, tree|
        root = tree.start(:root, ending) do
          tree.start(:child, ending) { tree.start(:grandchild) }
          tree.start(:sibling)
        end
        expect_ready(task, tree)
        cancel_followed(root)
        %i[root child grandchild].each do |name|
          expect_cancel(task, tree, name)
          tree.release(name)
          expect_end(task, tree, name)
        end
        expect_cancel(task, tree, :sibling)
        tree.release(:sibling)
        expect_end(task, tree, :sibling)
        expect(tree.cancels(:root, :child, :grandchild, :sibling).values).to eq([1, 1, 1, 1])
      end
    end
  end

  # The root's cascade reaches the ended task after the filler. By then its
  # watcher has seen it end without a cancel.
  it "leaves the children to a cascade that goes through a task that ended by itself" do
    with_tree(open: %i[filler]) do |task, tree|
      over = Async::Promise.new
      root = tree.start(:root) do
        Async::Task.current.async(finished: false) { tree.wait(:first) { over.resolve(true) } }
        tree.start(:filler)
        Async::Task.current.async(finished: false) do
          tree.add(:ended)
          tree.start(:child)
          over.wait
        end
      end
      tree.release(:root)
      expect_ready(task, tree, :first, :ended)
      cancel_followed(root)
      expect_cancel(task, tree, :child)
      expect(tree.tasks.fetch(:ended)).to be_completed
      tree.release(:first)
      expect_end(task, tree, :root, :first)
      tree.release(:child)
      expect_end(task, tree, :child)
      expect(tree.cancels(:first, :child).values).to eq([1, 1])
    end
  end

  # Async cancels one child per turn of the reactor, and the relay's watchers
  # start meanwhile.
  it "waits for a cancel that is still on its way through an ended task" do
    with_tree do |task, tree|
      children = Array.new(12) { |index| :"child#{index}" }
      root = tree.start(:root) do
        tree.start(:ended, nil) { children.each { |name| tree.start(name) } }
      end
      tree.release(:root)
      expect_ready(task, tree)
      cancel_followed(root)
      children.each { |name| expect_cancel(task, tree, name) }
      wait_until(task, "the cascade's end") { !root.alive? }
      tree.release(*children)
      expect_end(task, tree, *children)
      expect(tree.cancels(*children).values).to all(eq(1))
    end
  end

  { cancel: "Async's own", raise: "the relay's" }.each do |ending, origin|
    it "gives the child of a task that ended before the cancel #{origin} once its root has unwound" do
      with_tree do |task, tree|
        root = tree.start(:root, ending) do
          tree.start(:ended, nil) { tree.start(:child) }
        end
        expect_ready(task, tree)
        cancel_followed(root)
        expect_cancel(task, tree, :root)
        expect(tree.cancelled?(:child)).to be(false)
        tree.release(:root)
        expect_cancel(task, tree, :child)
        expect_end(task, tree, :root)
        wait_until(task, "the root's fiber to end") { !root.alive? }
        tree.release(:child)
        expect_end(task, tree, :child)
        expect(tree.cancels(:child)).to eq(child: 1)
      end
    end
  end

  it "cancels a task that starts below an ended one after the cancel went through it" do
    with_tree do |task, tree|
      middle = nil
      root = tree.start(:root) do
        middle = tree.start(:middle, nil) do
          Async::Task.current.async(finished: false) do
            tree.wait(:child, :raise)
          ensure
            tree.start(:late, parent: middle)
          end
        end
      end
      tree.release(:root)
      expect_ready(task, tree, :child)
      cancel_followed(root)
      expect_cancel(task, tree, :child)
      expect_end(task, tree, :root)
      wait_until(task, "the cascade's end") { !root.alive? }
      tree.release(:child)
      expect_cancel(task, tree, :late)
      tree.release(:late)
      expect_end(task, tree, :child, :late)
      expect(tree.cancels(:child, :late).values).to eq([1, 1])
    end
  end

  it "remembers the children of a task that moves away and raises" do
    with_tree do |task, tree|
      root = tree.start(:root) do
        Async::Task.current.async(finished: false) do |child|
          tree.start(:grandchild)
          tree.wait(:child, :raise) { child.parent = task }
        end
      end
      tree.release(:root)
      expect_ready(task, tree, :child)
      cancel_followed(root)
      expect_cancel(task, tree, :child)
      tree.release(:child)
      expect_cancel(task, tree, :grandchild)
      tree.release(:grandchild)
      expect_end(task, tree, :root, :child, :grandchild)
      expect(tree.cancels(:child, :grandchild).values).to eq([1, 1])
    end
  end

  it "remembers a child that moves out of a task that then raises" do
    with_tree do |task, tree|
      root = tree.start(:root, :raise) { tree.start(:child) }
      expect_ready(task, tree)
      cancel_followed(root)
      expect_cancel(task, tree, :root)
      tree.tasks.fetch(:child).parent = task
      tree.release(:root)
      expect_cancel(task, tree, :child)
      tree.release(:child)
      expect_end(task, tree, :child)
      expect(tree.cancels(:child)).to eq(child: 1)
    end
  end

  # An output is stopped when its client resets the stream, and again when its
  # connection retires. Its child gets one cancel, not one from each.
  it "cancels a child once below a task that two relays follow" do
    with_tree do |task, tree|
      root = tree.start(:root, :raise) { tree.start(:output, :raise) { tree.start(:child) } }
      expect_ready(task, tree)
      cancel_followed(tree.tasks.fetch(:output))
      expect_cancel(task, tree, :output)
      retirement = relay.new([root])
      root.cancel
      retirement.follow
      tree.release(:root)
      wait_until(task, "the second relay's cancel") { tree.cancels(:output) == { output: 2 } }
      tree.release(:output)
      expect_cancel(task, tree, :child)
      expect_end(task, tree, :root, :output)
      wait_until(task, "the output's fiber to end") { !tree.tasks.fetch(:output).alive? }
      tree.release(:child)
      expect_end(task, tree, :child)
      expect(tree.cancels(:child)).to eq(child: 1)
    end
  end

  # Task.new escapes the `async` that the relay overrides.
  { cancel: "Async has cancelled", raise: "nobody has cancelled" }.each do |ending, state|
    it "gives one cancel to a child made with Task.new during the cleanup, which #{state}" do
      with_tree do |task, tree|
        root = task.async(finished: false) do |current|
          tree.wait(:root, ending) do
            Async::Task.new(current, finished: false) { tree.wait(:child) }.run
          end
        end
        expect_ready(task, tree, :root)
        cancel_followed(root)
        expect_cancel(task, tree, :root)
        tree.release(:root)
        expect_cancel(task, tree, :child)
        wait_until(task, "the root's fiber to end") { !root.alive? }
        tree.release(:child)
        expect_end(task, tree, :child)
        expect(tree.cancels(:child)).to eq(child: 1)
      end
    end
  end

  # The cascade goes through the ended task before the relay has seen the child.
  it "gives one cancel to a child made with Task.new below a task that ended by itself" do
    with_tree do |task, tree|
      ended = nil
      root = task.async(finished: false) do
        ended = tree.start(:ended, nil) { tree.start(:sibling) }
        tree.wait(:root) { Async::Task.new(ended, finished: false) { tree.wait(:child) }.run }
      end
      expect_ready(task, tree, :root)
      cancel_followed(root)
      expect_cancel(task, tree, :root)
      tree.release(:root)
      expect_cancel(task, tree, :child)
      wait_until(task, "the cascade's end") { !root.alive? }
      tree.release(:sibling)
      expect_end(task, tree, :sibling)
      tree.release(:child)
      expect_end(task, tree, :child)
      expect(tree.cancels(:sibling, :child).values).to eq([1, 1])
    end
  end

  # The first interruption lands in the cancel and the second in `follow`.
  it "follows every task although its caller is interrupted and ends" do
    with_tree do |task, tree|
      root = tree.start(:root, :raise) { 3.times { |index| tree.start(:"child#{index}") } }
      expect_ready(task, tree)
      caller = task.async(finished: false) { cancel_followed(root) }
      2.times do
        expect(caller).to be_alive
        Fiber.scheduler.raise(caller.fiber, Async::Cancel.new("interrupted"))
      end
      expect(caller.tap(&:wait)).to be_cancelled
      tree.release(:root)
      children = Array.new(3) { |index| :"child#{index}" }
      children.each { |name| expect_cancel(task, tree, name) }
      tree.release(*children)
      expect_end(task, tree, *children)
      expect(tree.cancels(*children).values).to eq([1, 1, 1])
    end
  end

  it "lets a child finish the section in which it defers its cancel" do
    with_tree(open: %i[root child]) do |task, tree|
      section = Async::Promise.new
      events = []
      root = tree.start(:root, :raise) do
        Async::Task.current.async(finished: false) do |child|
          tree.add(:child)
          child.defer_cancel do
            section.wait
            events << :finished
          end
        rescue Async::Cancel
          events << :cancelled
          raise
        end
      end
      expect_ready(task, tree, :child)
      cancel_followed(root)
      wait_until(task, "the child's deferred cancel") { tree.tasks.fetch(:child).cancel_deferred? }
      section.resolve(true)
      expect_end(task, tree, :child)
      expect(events).to eq(%i[finished cancelled])
    end
  end

  it "leaves a transient child alone" do
    with_tree(open: %i[root child]) do |task, tree|
      transient = ->(name) { Async::Task.current.async(transient: true) { tree.wait(name) } }
      root = task.async(finished: false) do
        transient.call(:before)
        tree.wait(:root, :raise) do
          transient.call(:during)
          tree.start(:child)
        end
      end
      expect_ready(task, tree, :root)
      cancel_followed(root)
      # The relay goes through the children in order, so it has left out the others.
      expect_cancel(task, tree, :child)
      expect_end(task, tree, :root, :child)
      %i[before during].each do |name|
        expect(tree.cancelled?(name)).to be(false)
        expect(tree.tasks.fetch(name)).to be_alive
      end
    end
  end

  # Random trees whose tasks end early, start others from their cleanup, move
  # away, defer their cancel, and end in any way.
  describe "on random trees" do
    counted = Struct.new(:task, :cancels)

    # rubocop:disable-next Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity -- one random choice per way to end
    define_method(:plant) do |random, depth, log, outside|
      kids = depth.zero? ? 0 : random.rand(3)
      early, late, moves, defers = [0.2, 0.25, 0.1, 0.1].map { |chance| random.rand < chance }
      ending = %i[cancel cancel raise return].sample(random: random)
      turns = random.rand(3)
      lambda do |task|
        log << (entry = counted.new(task, 0))
        kids.times { task.async(finished: false, &plant(random, depth - 1, log, outside)) }
        next turns.times { task.yield } if early

        begin
          task.defer_cancel { turns.times { task.yield } } if defers
          Async::Condition.new.wait
        rescue Async::Cancel => e
          entry.cancels += 1
          begin
            task.async(finished: false, &plant(random, depth - 1, log, outside)) if late && depth.positive?
            turns.times { task.yield }
            task.parent = outside if moves
            turns.times { task.yield }
          rescue Async::Cancel
            entry.cancels += 1
          end
          raise e if ending == :cancel
          raise IOError, "cleanup" if ending == :raise
        end
      end
    end

    it "ends every task, with one cancel at most" do
      reactor do |task|
        # Async never removes an ended task whose last child moved away, which
        # would keep the reactor running, so the trees grow on a node of their own.
        ground = Async::Node.new(task)
        failed = (1..200).reject do |seed|
          random = Random.new(seed)
          log = []
          root = Async::Task.new(ground, finished: false, &plant(random, 3, log, ground))
          root.run
          random.rand(3).times { task.yield }
          cancel_followed(root)
          wait_until(task, "the end of tree #{seed}") { log.all? { |entry| join.settled?(entry.task) } }
          log.none? { |entry| entry.cancels > 1 }
        end
        expect(failed).to eq([])
      ensure
        ground&.parent = nil
      end
    end
  end
end

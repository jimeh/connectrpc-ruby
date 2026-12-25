# frozen_string_literal: true

require_relative "support/task_tree"

# Async cancels the children of a task only if that task ends with its cancel.
# The relay does it however the task ends, and only gives a task its first cancel.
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

  # The root's cascade reaches the ended task after the filler. By then that has
  # ended without a cancel.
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

  # Async cancels one child per turn of the reactor, and the relay's own
  # task starts meanwhile.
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

  # Async's cascade comes at the end of the parent that a child has by then.
  %i[cancel raise].each do |ending|
    it "leaves a child to a task that it moved below, which has yet to end with a #{ending}" do
      with_tree do |task, tree|
        root = tree.start(:root, ending) { tree.start(:branch, :raise) { tree.start(:child) } }
        expect_ready(task, tree)
        branch, child = tree.tasks.values_at(:branch, :child)
        both = relay.new([root, branch])
        [root, branch].each(&:cancel)
        both.follow
        child.parent = root
        tree.release(:branch)
        expect_end(task, tree, :branch)
        tree.release(:root)
        expect_cancel(task, tree, :child)
        wait_until(task, "the root's end") { !root.alive? }
        tree.release(:child)
        expect_end(task, tree, :child)
        expect(tree.cancels(:child)).to eq(child: 1)
      end
    end
  end

  # An output is stopped when its client resets the stream, and again when its
  # connection retires. Neither it nor its child gets a cancel from each.
  it "cancels a task and its child once when two relays follow them" do
    with_tree(open: %i[sibling]) do |task, tree|
      root = tree.start(:root, :raise) do
        tree.start(:output, :raise) { tree.start(:child) }
        tree.start(:sibling)
      end
      expect_ready(task, tree)
      cancel_followed(tree.tasks.fetch(:output))
      expect_cancel(task, tree, :output)
      retirement = relay.new([root])
      root.cancel
      retirement.follow
      tree.release(:root)
      # The relay goes through the children in order, so it has passed the output.
      expect_cancel(task, tree, :sibling)
      tree.release(:output)
      expect_cancel(task, tree, :child)
      expect_end(task, tree, :root, :output)
      wait_until(task, "the output's fiber to end") { !tree.tasks.fetch(:output).alive? }
      tree.release(:child)
      expect_end(task, tree, :child)
      expect(tree.cancels(:output, :child).values).to eq([1, 1])
    end
  end

  # As when a stream is reset and its connection then retires. The later cancel goes
  # through the tasks that have ended, and is the grandchild's second only if Async
  # alone would have given it two.
  { %i[raise raise] => 1, %i[raise cancel] => 1, %i[cancel raise] => 1, %i[cancel cancel] => 2 }
    .each do |(output, child), cancels|
    it "leaves a grandchild #{cancels} of the cancels of two relays, its parents ended by #{output} and #{child}" do
      with_tree do |task, tree|
        root = tree.start(:root) do
          tree.start(:output, output) { tree.start(:child, child) { tree.start(:grandchild) } }
        end
        expect_ready(task, tree)
        cancel_followed(tree.tasks.fetch(:output))
        %i[output child].each do |name|
          expect_cancel(task, tree, name)
          tree.release(name)
          expect_end(task, tree, name)
        end
        expect_cancel(task, tree, :grandchild)
        cancel_followed(root)
        tree.release(:root)
        wait_until(task, "the end of the root's cascade") { !root.alive? }
        tree.release(:grandchild)
        expect_end(task, tree, :grandchild)
        expect(tree.cancels(:root, :output, :child, :grandchild).values).to eq([1, 1, 1, cancels])
      end
    end
  end

  # The relay's cancel counts for one of Async, not for one of the application.
  it "holds back no cancel by the application after its own" do
    with_tree(open: %i[root]) do |task, tree|
      root = tree.start(:root, :raise) { tree.start(:child) }
      expect_ready(task, tree)
      cancel_followed(root)
      expect_cancel(task, tree, :child)
      tree.tasks.fetch(:child).cancel
      expect(tree.cancels(:child)).to eq(child: 2)
      tree.release(:child)
      expect_end(task, tree, :child)
    end
  end

  it "holds back only one cancel that Async passes on, so that the next still gets through" do
    with_tree(open: %i[root]) do |task, tree|
      root = tree.start(:root, :raise) { tree.start(:child) }
      expect_ready(task, tree)
      cancel_followed(root)
      expect_cancel(task, tree, :child)
      wait_until(task, "the root's fiber to end") { !root.alive? }
      root.cancel
      expect(tree.cancels(:child)).to eq(child: 1)
      root.cancel
      expect(tree.cancels(:child)).to eq(child: 2)
      tree.release(:child)
      expect_end(task, tree, :child)
    end
  end

  # The first that comes through the parent is the one that the relay gave earlier.
  it "leaves it to a later cancel through the ended parent to force one that a child defers" do
    with_tree(open: %i[root]) do |task, tree|
      deferring = nil
      root = tree.start(:root, :raise) do
        deferring = Async::Task.current.async(finished: false) do |child|
          child.defer_cancel { tree.wait(:child) }
        end
      end
      expect_ready(task, tree, :child)
      cancel_followed(root)
      wait_until(task, "the child's deferred cancel") { deferring.cancel_deferred? }
      wait_until(task, "the root's fiber to end") { !root.alive? }
      expect(tree.cancelled?(:child)).to be(false)
      root.cancel
      expect(tree.cancelled?(:child)).to be(false)
      root.cancel
      expect_cancel(task, tree, :child)
      tree.release(:child)
      expect_end(task, tree, :child)
      expect(tree.cancels(:child)).to eq(child: 1)
    end
  end

  # The parent's end is no second cancel. Only one that comes later forces it.
  %i[raise return].each do |ending|
    it "lets a child finish the section in which it defers the cancel of a parent that then ends by #{ending}" do
      with_tree(open: %i[root]) do |task, tree|
        child = nil
        root = task.async(finished: false) do |current|
          child = current.async(finished: false) { |own| own.defer_cancel { tree.wait(:child) } }
          tree.wait(:root, ending) { child.cancel }
        end
        expect_ready(task, tree, :root, :child)
        cancel_followed(root)
        wait_until(task, "the root's fiber to end") { !root.alive? }
        10.times { task.yield }
        expect(child).to be_cancel_deferred
        expect(tree.cancelled?(:child)).to be(false)
        root.cancel
        expect_cancel(task, tree, :child)
        tree.release(:child)
        expect_end(task, tree, :child)
        expect(tree.cancels(:child)).to eq(child: 1)
      end
    end
  end

  # The relay passes a cancel on while the ended root still does. Neither may take
  # the other's for an earlier one, which it would force.
  it "lets every child of a root that raised finish the section in which it defers its cancel" do
    with_tree(open: %i[root]) do |task, tree|
      children = []
      events = []
      section = Async::Promise.new
      root = tree.start(:root, :raise) do
        6.times do
          Async::Task.current.async(finished: false) do |child|
            children << child
            child.defer_cancel do
              section.wait
              events << :finished
            end
          end
        end
      end
      expect_ready(task, tree)
      wait_until(task, "the children") { children.size == 6 }
      cancel_followed(root)
      wait_until(task, "the deferred cancels") { children.all?(&:cancel_deferred?) }
      10.times { task.yield }
      expect(events).to eq([])
      section.resolve(true)
      wait_until(task, "the end of the children") { children.all? { |child| join.settled?(child) } }
      expect(events).to eq([:finished] * 6)
      expect(children).to all(be_cancelled)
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

  # The relay sees such a child only once Async's cascade has cancelled it.
  it "gives one cancel to a child made with Task.new as its parent ends with the cancel" do
    with_tree do |task, tree|
      root = task.async(finished: false) do |current|
        tree.wait(:root)
      ensure
        Async::Task.new(current, finished: false) { tree.wait(:child) }.run
      end
      expect_ready(task, tree, :root)
      cancel_followed(root)
      expect_cancel(task, tree, :root)
      # By now the relay runs.
      10.times { task.yield }
      tree.release(:root)
      expect_cancel(task, tree, :child)
      wait_until(task, "the root's fiber to end") { !root.alive? }
      10.times { task.yield }
      tree.release(:child)
      expect_end(task, tree, :child)
      expect(tree.cancels(:child)).to eq(child: 1)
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

  # The interruption lands in the cancel. `follow` never yields, so the caller has
  # ended before anything else runs.
  it "follows every task although its caller is interrupted and ends" do
    with_tree do |task, tree|
      root = tree.start(:root, :raise) { 3.times { |index| tree.start(:"child#{index}") } }
      expect_ready(task, tree)
      caller = task.async(finished: false) { cancel_followed(root) }
      expect(caller).to be_alive
      Fiber.scheduler.raise(caller.fiber, Async::Cancel.new("interrupted"))
      expect(caller).to be_cancelled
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

  # The application's cancel clears the flag.
  it "leaves a transient child alone that the application cancels" do
    with_tree(open: %i[child]) do |task, tree|
      helper = nil
      root = task.async(finished: false) do |current|
        helper = current.async(transient: true) { tree.wait(:helper) }
        tree.wait(:root, :raise) do
          helper.cancel
          tree.start(:child)
        end
      end
      expect_ready(task, tree, :root)
      cancel_followed(root)
      expect_cancel(task, tree, :helper)
      expect(helper).not_to be_transient
      tree.release(:root)
      # The relay goes through the children in order, so it has left out the helper.
      expect_cancel(task, tree, :child)
      expect_end(task, tree, :root, :child)
      tree.release(:helper)
      expect_end(task, tree, :helper)
      expect(tree.cancels(:helper)).to eq(helper: 1)
    end
  end

  # It is an ordinary child once the flag is cleared, and nobody has cancelled it.
  it "cancels a transient child, and what is below it, that its parent's cleanup only makes ordinary" do
    with_tree(open: %i[root]) do |task, tree|
      root = task.async(finished: false) do
        helper = tree.start(:helper, :raise, transient: true) { tree.start(:child) }
        tree.wait(:root, :raise) { helper.transient = false }
      end
      expect_ready(task, tree, :root)
      cancel_followed(root)
      %i[helper child].each do |name|
        expect_cancel(task, tree, name)
        tree.release(name)
        expect_end(task, tree, name)
      end
      expect(tree.cancels(:helper, :child).values).to eq([1, 1])
    end
  end

  # The sibling keeps the root in the tree, so whoever joins the root joins the
  # helper, too.
  %i[raise cancel].each do |ending|
    it "cancels a transient child that turns ordinary below a root that has ended by #{ending}" do
      with_tree(open: %i[root]) do |task, tree|
        root = tree.start(:root, ending) do
          tree.start(:helper, :raise, transient: true) { tree.start(:child) }
          tree.start(:sibling)
        end
        expect_ready(task, tree)
        cancel_followed(root)
        expect_cancel(task, tree, :sibling)
        wait_until(task, "the root's fiber to end") { !root.alive? }
        expect(tree.cancelled?(:helper)).to be(false)
        tree.tasks.fetch(:helper).transient = false
        %i[helper child].each do |name|
          expect_cancel(task, tree, name)
          tree.release(name)
          expect_end(task, tree, name)
        end
        tree.release(:sibling)
        expect_end(task, tree, :sibling)
        expect(tree.cancels(:helper, :child, :sibling).values).to eq([1, 1, 1])
      end
    end
  end

  # Nothing waits for a helper that runs on, and nothing cancels it later.
  it "ends while a transient child runs on, which then belongs to the application" do
    with_tree(open: %i[root sibling]) do |task, tree|
      holder = task.async(finished: false) do |current|
        tree.start(:root, :raise) do
          tree.start(:helper, :raise, transient: true) { tree.start(:child) }
          tree.start(:sibling)
        end
        wait_until(current, "the tree") { tree.ready? }
        cancel_followed(tree.tasks.fetch(:root))
      end
      wait_until(task, "the end of all but the helper") do
        holder.finished? && task.children.to_a == [tree.tasks.fetch(:helper)]
      end
      helper = tree.tasks.fetch(:helper)
      helper.transient = false
      expect(tree.cancelled?(:helper)).to be(false)
      helper.cancel
      tree.release(:helper)
      expect_end(task, tree, :helper)
      wait_until(task, "the helper's fiber to end") { !helper.alive? }
      expect(tree.cancels(:helper, :child)).to eq(helper: 1, child: 0)
    end
  end

  # Nothing that the relay overrides sees the child start.
  it "cancels a task made with Task.new below an ended one after the cancel went through it" do
    with_tree do |task, tree|
      middle = nil
      root = tree.start(:root) do
        middle = tree.start(:middle, nil) do
          Async::Task.current.async(finished: false) do
            tree.wait(:child, :raise) { Async::Task.new(middle, finished: false) { tree.wait(:late) }.run }
          end
        end
      end
      tree.release(:root)
      expect_ready(task, tree, :child)
      cancel_followed(root)
      expect_cancel(task, tree, :child)
      expect_end(task, tree, :root)
      wait_until(task, "the late task") { tree.ready?(:late) }
      tree.release(:child)
      expect_cancel(task, tree, :late)
      tree.release(:late)
      expect_end(task, tree, :child, :late)
      expect(tree.cancels(:child, :late).values).to eq([1, 1])
    end
  end

  # The relay waits for the child, which waits for the late task.
  it "cancels a task that starts below an ended one while the cleanup of another waits for it" do
    with_tree do |task, tree|
      middle = nil
      root = tree.start(:root) do
        middle = tree.start(:middle, nil) do
          Async::Task.current.async(finished: false) do
            tree.wait(:child, :return)
            tree.start(:late, parent: middle).wait
          end
        end
      end
      tree.release(:root)
      expect_ready(task, tree, :child)
      cancel_followed(root)
      expect_cancel(task, tree, :child)
      wait_until(task, "the root's fiber to end") { !root.alive? }
      10.times { task.yield }
      tree.release(:child)
      expect_cancel(task, tree, :late)
      tree.release(:late)
      expect_end(task, tree, :root, :child, :late)
      expect(tree.cancels(:late)).to eq(late: 1)
    end
  end

  it "goes through a deep tree" do
    reactor do |task|
      chain = []
      grow = lambda do |current|
        chain << current
        current.async(finished: false, &grow) if chain.size < 300
        Async::Condition.new.wait
      ensure
        raise IOError, "cleanup"
      end
      root = task.async(finished: false, &grow)
      wait_until(task, "the chain") { chain.size == 300 }
      cancel_followed(root)
      wait_until(task, "the end of the chain") { chain.all?(&:finished?) }
      expect(chain).to all(be_failed)
    ensure
      chain.each { |link| link.cancel unless link.finished? }
    end
  end

  # Random trees whose tasks end early, start others from their cleanup, move
  # away, defer their cancel, are transient, stop their own transient children,
  # and end in any way.
  describe "on random trees" do
    counted = Struct.new(:task, :cancels, :above, :stopped) do
      # Whether it is, or is below, a transient task that nobody has cancelled. The
      # cancel of one that has ended leaves the flag.
      def outside? = task.transient? || !!above&.outside?
      def reached? = stopped || !!above&.reached?
      def below?(other) = equal?(other) || !!above&.below?(other)

      # Async cancels all children of a task that ends with its cancel, also one
      # that this task has stopped itself, and passes that on below an ended one.
      def limit = stopped ? above.limit + 1 : above&.limit || 1
    end

    # rubocop:disable-next Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity -- one random choice per way to end
    define_method(:plant) do |random, depth, log, outside, above = nil|
      kids = depth.zero? ? 0 : random.rand(3)
      early, late, moves, defers, stops = [0.2, 0.25, 0.1, 0.1, 0.5].map { |chance| random.rand < chance }
      ending = %i[cancel cancel raise return].sample(random: random)
      turns = random.rand(3)
      lambda do |task|
        log << (entry = counted.new(task, 0, above))
        kids.times do
          transient = random.rand < 0.2
          task.async(finished: false, transient: transient, &plant(random, depth - 1, log, outside, entry))
        end
        next turns.times { task.yield } if early

        begin
          task.defer_cancel { turns.times { task.yield } } if defers
          Async::Condition.new.wait
        rescue Async::Cancel => e
          entry.cancels += 1
          begin
            log.select { |other| stops && other.above.equal?(entry) && other.task.transient? }.each do |helper|
              helper.stopped = true
              helper.task.cancel
            end
            task.async(finished: false, &plant(random, depth - 1, log, outside, entry)) if late && depth.positive?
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

    # Ends the transient tasks that run on, and those below them.
    define_method(:stop_all) do |task, log|
      wait_until(task, "the end of the transient tasks") do
        log.map(&:task).reject { |found| join.settled?(found) }.each(&:cancel).empty?
      end
    end

    # A relay for some task of the tree comes first in every other one. That task
    # and those below it can then get a cancel from each.
    it "ends every task, with one cancel from each relay at most" do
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
          if seed.even?
            first = log.drop(1).reject { |entry| entry.outside? || entry.task.finished? }.sample(random: random)
            cancel_followed(first.task) if first
            random.rand(8).times { task.yield }
          end
          cancel_followed(root)
          wait_until(task, "the end of tree #{seed}") do
            log.all? { |entry| entry.outside? || join.settled?(entry.task) }
          end
          outcome = log.all? do |entry|
            limit = first && entry.below?(first) ? entry.limit + 1 : entry.limit
            entry.cancels <= (entry.outside? && !entry.reached? ? 0 : limit)
          end
          stop_all(task, log)
          outcome
        end
        expect(failed).to eq([])
      ensure
        ground&.parent = nil
      end
    end
  end
end

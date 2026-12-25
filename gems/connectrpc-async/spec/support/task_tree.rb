# frozen_string_literal: true

require_relative "retirement_helpers"

# Named tasks that wait until they are cancelled. Each then holds its cleanup at
# its own gate, which records every cancel, so one that comes on top is seen.
class TaskTree
  # What a cleanup that fails raises.
  class Failure < IOError; end

  # For an example whose `tree` is one.
  module Expectations
    # Waits for the cancel of each task, whose cleanup is held until every task
    # above it has ended, and then lets it end.
    def expect_one_cancel_each(task, *names)
      names.each do |name|
        wait_until(task, "a cancel of #{name}; #{tree.tasks.transform_values { |found| found&.status }}") do
          tree.cancelled?(name)
        end
        tree.release(name)
        wait_until(task, "the end of #{name}") { tree.settled?(name) && !tree.tasks.fetch(name).alive? }
      end
      expect(tree.cancels(*names)).to eq(names.to_h { |name| [name, 1] })
    end

    # Collects the failures of the tree's tasks that Async logs.
    def record_failures
      [].tap do |failures|
        allow(Console).to receive(:warn).and_wrap_original do |warn, *arguments, **options|
          next warn.call(*arguments, **options) unless options[:exception].is_a?(Failure)

          expect(arguments.last).to eq("Task may have ended with unhandled exception.")
          failures << options[:exception].message
        end
      end
    end

    def expect_retired(task, resource)
      wait_until(task, "retirement") { retirement_complete?(resource) }
      expect(resource.raw).to be_closed
    end
  end

  attr_reader :tasks

  # Async logs the failure of a task that nobody waits for only if `quiet` is off.
  def initialize(names = [], quiet: true)
    @tasks = {}
    @options = quiet ? { finished: false } : {}
    @gates = Hash.new { |gates, name| gates[name] = RetirementHelpers::CleanupGate.new }
    @open = names
  end

  # Starts a task that runs the block, if any, and then waits, or ends at once if
  # `ending` is nil. It can return before that; see `ready?`.
  def start(name, ending = :cancel, parent: Async::Task.current, **)
    @tasks[name] = nil
    parent.async(**@options, **) do
      yield if block_given?
      ending ? wait(name, ending) : add(name)
    end
  end

  # A child whose cleanup raises, and its own child.
  def family = start(:child, :raise) { start(:grandchild) }

  # Waits on the current task. After its cancel it runs the block, if any, waits
  # for its release, and then ends with the cancel, raises or returns.
  def wait(name, ending = :cancel)
    add(name)
    Async::Condition.new.wait
  rescue Async::Cancel => e
    yield if block_given?
    hold(name, e)
    raise e if ending == :cancel
    raise Failure, name.to_s if ending == :raise
  end

  def add(name) = @tasks[name] = Async::Task.current

  # Whether the named tasks and all that `start` started wait for their cancel,
  # or end.
  def ready?(*names) = @tasks.any? && @tasks.values.all? && names.all? { |name| @tasks.key?(name) }

  def cancels(*names) = names.to_h { |name| [name, @gates[name].interruptions.size] }
  def cancelled?(name) = @gates[name].interruptions.any?
  def settled?(*names) = names.all? { |name| AsyncHelpers::INTERNAL.const_get(:CompletionJoin).settled?(@tasks[name]) }
  def release(*names) = names.each { |name| @gates[name].release }

  # Ends what a failed example left running.
  def stop
    release(*@tasks.keys)
    @tasks.values.compact.each { |task| AsyncHelpers::INTERNAL.cancel(task) }
  end

  private

  def hold(name, cancel)
    @gates[name].release if @open.include?(name)
    @gates[name].hold(cancel)
  rescue Async::Cancel
    nil
  end
end

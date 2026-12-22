# frozen_string_literal: true

# Randomized shutdown: connections whose blocks wait, write, read or defer their
# cancel, ended by a random mix of cancels of `run`, closes, stops, drains,
# aborts, resets and disconnects. When `run` returns, no block may still wait
# for its second cancel, and in the end no block, task, writer or open socket may
# be left. Not a gate: timing varies, so a seed repeats the calls but not always
# their interleaving. A run that hangs ends the script.
#
#   ruby scripts/fuzz.rb [SECONDS] [SEED] [RUNS]

$stdout.sync = true
require "connectrpc/http2"
require "rspec/core"
require "console"
Console.logger.level = :fatal
%w[peer_frames socket_peer runtime_helpers].each { |name| require_relative "../spec/support/#{name}" }

# One connection, served and ended at random.
class FuzzRun
  include RuntimeHelpers

  KINDS = %i[idle write defer read echo child].freeze
  CALLS = %i[cancel cancel cancel close stop close_task task_cancel drain goaway abort yield yield
             peer_reset peer_abort peer_goaway timeout_close].freeze

  # Seconds after which a run counts as hung: its own 8, within which `left`
  # waits up to 3, and time for the cleanup.
  HANG = 20

  # What was left, once known, else nil. The cleanup comes after it and can
  # hang.
  attr_reader :found

  def initialize(seed)
    @random = Random.new(seed)
    @release = Async::Condition.new
  end

  # nil, or what was left.
  def call = reactor(8) { |task| serve(task) }

  private

  def serve(task)
    kinds = Array.new(@random.rand(1..6)) { KINDS.sample(random: @random) }
    blocks = []
    pair = connect(handshake: false, settings: { max_concurrent_streams: [nil, 2, 4, 100].sample(random: @random) },
                   buffer: 16_384, limits: { frame_write_timeout: [nil, 30].sample(random: @random) })
    pair.running = task.async(finished: false) do
      pair.connection.run do |stream|
        blocks << Async::Task.current
        handle(kinds[(stream.id - 1) / 2], stream)
      end
    ensure
      # Blocks that deferred a cancel and did not get the next one. Others may
      # still be ending, as `run` does not wait for them once cancelled twice.
      @outlived = blocks.count { |block| block.running? && block.cancel_deferred? }
    end
    pair.peer.handshake(4 => 1_000_000, 5 => [16_384, 1_000_000].sample(random: @random))
    open_windows(pair)
    kinds.size.times { |index| pair.peer.headers((2 * index) + 1) }
    @random.rand(0..12).times { task.yield }
    sleep 0.002 if @random.rand < 0.5
    calls = Array.new(@random.rand(1..7)) { CALLS.sample(random: @random) }
    others = calls.map { |name| end_with(name, pair, task, kinds.size) }.grep(Async::Task)
    @random.rand(0..4).times do
      pair.running.cancel
      task.yield if @random.rand < 0.5
    end
    pair.running.cancel
    @found = left(pair, blocks, others)&.merge(kinds: kinds, calls: calls)
  end

  def handle(kind, stream)
    case kind
    when :idle then @release.wait
    when :defer then Async::Task.current.defer_cancel { @release.wait }
    when :read then nil while stream.read(timeout: 5)
    else respond(kind, stream)
    end
  end

  def respond(kind, stream)
    stream.write_headers(PeerFrames::OK)
    return Async::Task.current.async { stream.write_trailers([%w[x x]]) } if kind == :child

    stream.write("x" * (kind == :write ? 300_000 : 1), end_stream: true)
  end

  # Returns the task that it started, if any.
  def end_with(name, pair, task, streams) # rubocop:disable Metrics -- one case per call
    connection = pair.connection
    case name
    when :cancel then pair.running.cancel
    when :close then task.async(finished: false) { connection.close(timeout: 0.01) }
    when :timeout_close
      task.async(finished: false) { task.with_timeout(0.001) { connection.close(timeout: 0.01) } }
    when :close_task
      task.async(finished: false) { connection.close(timeout: 0.01) }.tap do |closing|
        @random.rand(1..3).times { closing.cancel }
      end
    when :stop then task.async(finished: false) { connection.stop }
    when :task_cancel then connection.tasks.sample(random: @random)&.cancel
    when :drain then task.async(finished: false) { connection.drain(timeout: 0.05) }
    when :goaway then connection.goaway
    when :abort then connection.abort(ConnectRPC::HTTP2::ErrorCode::NO_ERROR)
    when :yield then task.yield
    when :peer_reset then pair.peer.rst_stream((2 * @random.rand(streams)) + 1)
    when :peer_goaway then pair.peer.goaway(0)
    when :peer_abort then pair.peer.abort
    end
  rescue IOError, SystemCallError
    nil # The connection ended first.
  end

  # Releases the blocks that wait, so that a leftover one cannot keep the
  # reactor running.
  def left(pair, blocks, others)
    begin
      pair.peer.leave unless pair.peer.closed?
    rescue IOError, SystemCallError
      nil
    end
    eventually("the end", seconds: 3) { remains(pair, blocks, others).empty? }
    nil
  rescue RuntimeError
    remains(pair, blocks, others)
  ensure
    @release.signal
  end

  def remains(pair, blocks, others)
    counts = { run: [pair.running], blocks: blocks, others: others }.transform_values do |tasks|
      tasks.reject(&:finished?).size
    end
    counts.merge(outlived: @outlived || 0, tasks: pair.connection.tasks.size, writers: pair.connection.writers.size,
                 socket: pair.io.closed? ? 0 : 1).reject { |_, count| count.zero? }
  end
end

seconds = Float(ARGV.fetch(0, 30))
first = Integer(ARGV.fetch(1, Random.new_seed % 1_000_000_000))
limit = Integer(ARGV.fetch(2, 1_000_000_000))
stop = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
runs = failures = 0
while runs < limit && Process.clock_gettime(Process::CLOCK_MONOTONIC) < stop
  seed = first + runs
  runs += 1
  run = FuzzRun.new(seed)
  watchdog = Thread.new do
    sleep FuzzRun::HANG
    puts "Seed #{seed} hung, having found #{run.found.inspect}"
    exit!(1)
  end
  begin
    left = run.call
  rescue StandardError => e
    left = "#{e.class}: #{e.message}"
  ensure
    watchdog.kill
  end
  next unless left

  failures += 1
  puts "Seed #{seed} left #{left.inspect}"
end
puts "Ruby #{RUBY_VERSION}: #{runs} runs from seed #{first}, #{failures} failed"
exit(failures.zero?)

# frozen_string_literal: true

# Verifies the push examples for example_verify.rb, which defines Child. Every
# process is a real one started through the launcher. direct_sender.rb needs the
# Rust extension, so gems/connectrpc-hyper/spec/push_example_spec.rb runs it.
class PushExamples
  ASYNC_RUNNER = File.join(ROOT, "gems/connectrpc-async/scripts/run.rb")
  PROBE = File.join(ROOT, "scripts/example_push_probe.rb")
  LOG_SIZE = 1_000 # Hub::LOG_SIZE in examples/push/stream_hub.rb.
  # Generous: an appliance that failed a few times waits up to 60 seconds.
  DELIVERY_TIMEOUT = 90

  # A TCP relay between one appliance and the hub. cut drops its connection, and
  # closes new ones until restore, so the appliance's process stays the same.
  class Relay
    attr_writer :target

    def initialize(target)
      @target = target
      @lock = Mutex.new
      @sockets = []
      @cut = false
      @server = TCPServer.new("127.0.0.1", 0)
      @acceptor = Thread.new { accept_loop }
    end

    def url = "http://127.0.0.1:#{@server.local_address.ip_port}"
    def restore = @lock.synchronize { @cut = false }

    def cut
      @lock.synchronize do
        @cut = true
        @sockets.each { |socket| shut(socket) }
      end
    end

    def close
      cut
      @server.close
      @acceptor.join
    end

    private

    def accept_loop
      loop { relay(@server.accept) }
    rescue IOError, SystemCallError
      nil # The listener closed.
    end

    def relay(client)
      hub = TCPSocket.new("127.0.0.1", @target)
      @lock.synchronize do
        @sockets.push(client, hub)
        return [client, hub].each { |socket| shut(socket) } if @cut
      end
      [[client, hub], [hub, client]].each { |from, to| Thread.new { copy(from, to) } }
    rescue SystemCallError
      client.close # No hub is listening.
    end

    def copy(from, to)
      IO.copy_stream(from, to)
    rescue IOError, SystemCallError
      nil
    ensure
      [from, to].each { |socket| shut(socket) }
    end

    # Ends both directions. A blocked copy then returns, which a close would not ensure.
    def shut(socket)
      socket.shutdown
    rescue IOError, SystemCallError
      nil
    end
  end

  def initialize
    @children = []
    @checks = 0
  end

  # Returns the number of checks that passed and the failures. A failed check
  # ends its scenario, because the later ones build on it.
  def run
    failures = %i[stream_scenario quiet_scenario direct_scenario].filter_map do |scenario|
      send(scenario)
      nil
    rescue StandardError => e
      puts "FAIL push: #{scenario}"
      "push #{scenario}: #{e.message}\n#{@children.map(&:output).join("---\n")}"
    ensure
      @relay&.close
      @relay = nil
      @children.each(&:close).clear
    end
    [@checks, failures]
  end

  private

  def stream_scenario
    start_hub
    @relay = Relay.new(@port)
    @relayed = start_appliance("a1", @relay.url)
    @appliances = { "a1" => @relayed, "a2" => start_appliance("a2", @url), "a3" => start_appliance("a3", @url) }
    first = publish("first")
    await_all("first")
    passed "three appliances receive a command"
    reconnect(first)
    trim_log(first)
    restart_hub
  end

  def reconnect(first)
    @relay.cut
    @relayed.wait_for_line(/^a1 lost the hub/, DELIVERY_TIMEOUT)
    publish("missed 1")
    publish("missed 2")
    # The other two prove that the hub sent both while a1 was away.
    await_all("missed 2", except: "a1")
    verify(!@relayed.output.include?("missed"), "a1 received a command without a connection")
    @relay.restore
    @relayed.wait_for_line(/^a1 subscribed after #{first}$/, DELIVERY_TIMEOUT)
    publish("live again")
    await_all("live again")
    verify_received
    passed "an appliance that lost its connection receives what it missed, once"
  end

  # Pushes exactly as many commands as the log holds, so it drops every earlier one.
  def trim_log(first)
    @hub_input.write(Array.new(LOG_SIZE) { |index| "bulk #{index}\n" }.join)
    await_all("bulk #{LOG_SIZE - 1}")
    verify_received
    oldest = first + published.size - LOG_SIZE
    newest = oldest + LOG_SIZE - 1
    verify_probe("subscribe", @url, { oldest - 2 => "out_of_range", newest + 1 => "out_of_range",
                                      oldest - 1 => "position #{oldest - 1}, first command #{oldest}",
                                      0 => "position #{oldest - 1}, first command #{oldest}" })
    passed "the hub refuses positions outside its log with out_of_range"
  end

  def restart_hub
    last = @relayed.output.scan(/^a1 applied (\d+):/).last.first
    stop(@hub, "TERM", "hub server stopped")
    %w[a2 a3].each { |id| stop(@appliances.delete(id), "INT", "#{id} stopped") }
    start_hub
    @relay.target = @port
    @relayed.wait_for_line(/^a1 must resynchronize: .* after #{last}$/, DELIVERY_TIMEOUT)
    publish("new log")
    await_all("new log")
    verify(@relayed.output.scan(/^a1 applied \d+: new log$/).size == 1, "a1 did not apply the new command once")
    stop(@relayed, "INT", "a1 stopped")
    stop(@hub, "INT", "hub server stopped")
    passed "an appliance resynchronizes after a hub restart"
  end

  # The appliance has only the position that the hub gave it.
  def quiet_scenario
    start_hub
    @relay = Relay.new(@port)
    appliance = start_appliance("a1", @relay.url)
    position = appliance.output[/^a1 subscribed after (\d+)$/, 1]
    stop(@hub, "TERM", "hub server stopped")
    start_hub
    @relay.target = @port
    appliance.wait_for_line(/^a1 must resynchronize: .* after #{position}$/, DELIVERY_TIMEOUT)
    # Only the new hub's answer has this position, so the load came after it.
    resumed = appliance.wait_for_line(/^a1 subscribed after (?!#{position}$)(\d+)$/, DELIVERY_TIMEOUT)[1]
    appliance.wait_for_line(/^a1 loads its complete state, then continues after #{resumed}$/, EVIDENCE_TIMEOUT)
    stop(appliance, "INT", "a1 stopped")
    stop(@hub, "INT", "hub server stopped")
    passed "an appliance that received no command resynchronizes after a hub restart"
  end

  def direct_scenario
    appliance = start("direct-appliance", env: { "PORT" => "0" })
    url = appliance.wait_for_line(/^direct-appliance server listening on (\S+)/, READY_TIMEOUT)[1]
    verify_probe("deliver", url, { 7 => "ok", 8 => "ok" }, ids: [7, 7, 8])
    appliance.wait_for_line(/^applied 8: probe$/, EVIDENCE_TIMEOUT) # Anything for 7 was printed before this.
    applied = appliance.output.scan(/^applied (\d+):/).flatten
    verify(applied == %w[7 8], "the appliance applied #{applied.inspect}")
    stop(appliance, "TERM", "direct-appliance server stopped")
    passed "a command delivered twice is applied once"
  end

  def start(*arguments, env: {}, input: File::NULL)
    child = Child.new(env, [RbConfig.ruby, LAUNCHER, "push", *arguments], input: input)
    @children << child
    child
  end

  def start_hub
    input, @hub_input = IO.pipe
    @hub = start("hub", env: { "PORT" => "0" }, input: input)
    input.close
    @url = @hub.wait_for_line(/^hub server listening on (\S+)/, READY_TIMEOUT)[1]
    @port = URI(@url).port
  end

  def start_appliance(id, url)
    child = start("appliance", id, url)
    child.wait_for_line(/^#{id} subscribed after \d+$/, READY_TIMEOUT)
    child
  end

  def publish(body)
    @hub_input.puts(body)
    Integer(@hub.wait_for_line(/^published (\d+): #{body}$/, EVIDENCE_TIMEOUT)[1])
  end

  def published = @hub.output.scan(/^published (\d+: .*)$/).flatten

  def await_all(body, except: nil)
    @appliances.each do |id, child|
      child.wait_for_line(/^#{id} applied \d+: #{body}$/, DELIVERY_TIMEOUT) unless id == except
    end
  end

  # Everything published, in order and without repeats.
  def verify_received
    @appliances.each do |id, child|
      applied = child.output.scan(/^#{id} applied (\d+: .*)$/).flatten
      verify(applied == published, "#{id} applied #{applied.size} commands that differ from the #{published.size} " \
                                   "published; differences: #{(applied - published) + (published - applied)}")
    end
  end

  def verify_probe(action, url, expected, ids: expected.keys)
    probe = Child.new({}, [RbConfig.ruby, ASYNC_RUNNER, "exec", "ruby", PROBE, action, url, *ids.map(&:to_s)])
    @children << probe
    verify(probe.wait(CLIENT_TIMEOUT)&.success?, "the #{action} probe failed")
    wanted = ids.map { |id| "#{action} #{id}: #{expected.fetch(id)}" }
    # Ruby 4.0 also prints a warning about its experimental IO::Buffer.
    answers = probe.output.lines(chomp: true).grep(/^#{action} /)
    verify(answers == wanted, "the probe printed #{answers.inspect}, expected #{wanted.inspect}")
  end

  def stop(child, signal, last_line)
    status = child.stop(signal, STOP_TIMEOUT)
    verify(status&.success? && child.output.include?(last_line), "no clean stop with #{last_line.inspect} on #{signal}")
  end

  def verify(condition, problem)
    raise problem unless condition
  end

  def passed(label)
    @checks += 1
    puts "ok   push: #{label}"
  end
end

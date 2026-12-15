# frozen_string_literal: true

# DIAGNOSTIC ONLY (#320): runs examples/push/direct_sender.rb many times as the
# push example spec does and reports how each run ended. Never fails on a
# crash; it reports them.
require_relative "../spec/push_example_spec"

RSpec.describe "diag #320 sender loop", :diag do
  let(:ca) { credentials("push CA", authority: true) }
  let(:directory) { Dir.mktmpdir("connectrpc-hyper-diag-") }
  let(:ca_file) { File.join(directory, "ca.pem").tap { |path| File.write(path, ca.first.to_pem) } }
  let(:appliances) { Array.new(2) { PushAppliance.new(tls_context) } }

  after do
    appliances.each(&:close)
  end

  def tls_context
    certificate, key = credentials("localhost", issuer: ca, usage: "serverAuth", san: "IP:127.0.0.1")
    OpenSSL::SSL::SSLContext.new.tap do |context|
      context.add_certificate(certificate, key)
      context.alpn_select_cb = ->(protocols) { "http/1.1" if protocols.include?("http/1.1") }
    end
  end

  def run_sender(urls, phases:, phase_file:)
    options = phases ? ["-r#{File.expand_path('phases.rb', __dir__)}"] : []
    command = [RbConfig.ruby, *options, File.join(ROOT, "examples/push/direct_sender.rb"), "reload", *urls]
    env = { "CA_FILE" => ca_file, "COMMAND_ID" => "42", "PHASE_FILE" => phase_file, "RUST_BACKTRACE" => "full" }
    started = monotonic
    Open3.popen2e(env, *command) do |stdin, output, child|
      stdin.close
      unless child.join(60)
        Process.kill(:KILL, child.pid)
        return [output.read, nil, monotonic - started]
      end
      [output.read, child.value, monotonic - started]
    end
  end

  it "loops the sender" do
    iterations = Integer(ENV.fetch("DIAG_ITERATIONS", "50"))
    scenarios = ENV.fetch("DIAG_SCENARIOS", "refused,healthy").split(",")
    results = Hash.new { |hash, key| hash[key] = Hash.new(0) }
    socket = Socket.new(:INET, :STREAM)
    socket.bind(Addrinfo.tcp("127.0.0.1", 0))
    refused = "https://127.0.0.1:#{socket.local_address.ip_port}"
    log = File.open(File.join(ENV.fetch("DIAG_OUT", directory), "runs.log"), "a")
    iterations.times do |index|
      scenarios.each do |scenario|
        [false, true].each do |phases|
          urls = scenario == "refused" ? [appliances[0].url, refused, appliances[1].url] : appliances.map(&:url)
          before = appliances.map { |appliance| appliance.instance_variable_get(:@http).events.size }
          phase_file = File.join(directory, "phases-#{index}-#{scenario}-#{phases}.txt")
          output, status, elapsed = run_sender(urls, phases: phases, phase_file: phase_file)
          received = appliances.map(&:received)
          events = appliances.each_with_index.map do |appliance, at|
            appliance.instance_variable_get(:@http).events.drop(before[at])
          end
          code = status && format("0x%06X", (status.to_i >> 8) & 0xFFFFFF)
          ok = status&.exitstatus == (scenario == "refused" ? 1 : 0)
          key = "#{scenario}/#{phases ? 'phased' : 'plain'}"
          results[key][ok ? "ok" : "#{status.inspect} code=#{code}"] += 1
          next if ok

          report = +"=== #{key} iteration #{index}: #{status.inspect} code=#{code} elapsed=#{elapsed.round(3)}s\n"
          report << "received=#{received.inspect}\nserver events=#{events.inspect}\noutput:\n#{output}\n"
          report << "phases:\n#{File.exist?(phase_file) ? File.read(phase_file) : '(none)'}\n"
          log.write(report)
          log.flush
          $stdout.write(report)
        end
      end
    end
    log.close
    puts "SUMMARY over #{iterations} iterations per variant:"
    results.each { |key, counts| puts "  #{key}: #{counts.inspect}" }
  ensure
    socket&.close
  end
end

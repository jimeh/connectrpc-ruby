# frozen_string_literal: true

require "stringio"
$LOAD_PATH.unshift(File.join(ROOT, "examples/gen"))
require "push/v1/push_connect"

# One appliance: core's Server behind the HTTP/1.1 TLS test server.
class PushAppliance
  def initialize(tls)
    @commands = Queue.new
    service = Push::V1::Appliance
    @server = ConnectRPC::Server.new(services: [service::SERVICE], handlers: service.handlers_for(self))
    @http = TinyHTTP.new(tls: tls) { |request, socket| respond(request, socket) }
  end

  def deliver(command, _context)
    @commands << [command.id, command.body]
    Push::V1::DeliverResponse.new
  end

  def url = @http.origin
  def close = @http.close
  def received = Array.new(@commands.size) { @commands.pop }

  private

  def respond(request, socket)
    response = @server.call(path: request.path, http_method: request.http_method,
                            headers: request.headers.except("content-length", "transfer-encoding"),
                            input: StringIO.new(request.body))
    TinyHTTP.ok(socket, body: response.body, headers: response.headers.transform_values { |values| values.join(", ") })
  end
end

# Runs the sender from examples/push as its users do: a separate process in this
# bundle, calling appliances over TLS.
RSpec.describe "examples/push/direct_sender.rb" do
  let(:ca) { credentials("push CA", authority: true) }
  let(:directory) { Dir.mktmpdir("connectrpc-hyper-push-") }
  let(:ca_file) { File.join(directory, "ca.pem").tap { |path| File.write(path, ca.first.to_pem) } }
  let(:appliances) { Array.new(2) { PushAppliance.new(tls_context) } }

  after do
    appliances.each(&:close)
    FileUtils.remove_entry(directory)
  end

  def tls_context
    certificate, key = credentials("localhost", issuer: ca, usage: "serverAuth", san: "IP:127.0.0.1")
    OpenSSL::SSL::SSLContext.new.tap do |context|
      context.add_certificate(certificate, key)
      context.alpn_select_cb = ->(protocols) { "http/1.1" if protocols.include?("http/1.1") }
    end
  end

  # A bound port that never listens refuses connections, and nothing else can take it.
  def refusing_port
    socket = Socket.new(:INET, :STREAM)
    socket.bind(Addrinfo.tcp("127.0.0.1", 0))
    yield socket.local_address.ip_port
  ensure
    socket.close
  end

  # Returns the sender's output and exit status.
  def push(*arguments, env: {})
    command = [RbConfig.ruby, File.join(ROOT, "examples/push/direct_sender.rb"), *arguments]
    Open3.popen2e({ "CA_FILE" => ca_file, **env }, *command) do |stdin, output, child|
      stdin.close
      unless child.join(60)
        Process.kill(:KILL, child.pid)
        raise "The sender did not finish: #{output.read}"
      end
      [output.read, child.value]
    end
  end

  # A failure message that shows how the sender ended as well as what it printed.
  def report(output, status) = "#{status.inspect}\n#{output}"

  # On Windows the sending process sometimes crashes with SIGSEGV once it uses
  # its transport (tracked in #320).
  def skip_on_windows
    skip "the sender can crash on Windows, tracked in #320" if Gem.win_platform?
  end

  it "delivers the command once to each healthy appliance, names the refused one and fails" do
    skip_on_windows
    refusing_port do |port|
      refused = "https://127.0.0.1:#{port}"
      output, status = push("reload", appliances[0].url, refused, appliances[1].url, env: { "COMMAND_ID" => "42" })
      expect(appliances.map(&:received)).to eq([[[42, "reload"]], [[42, "reload"]]]), report(output, status)
      expect(output.lines.grep(/\Aok /).map { |line| line.split.last }).to match_array(appliances.map(&:url))
      expect(output).to match(/^failed  #{refused} \(unavailable: .*connection refused\)$/)
      expect(output).to end_with("Command 42 failed for 1 of 3. Send it again with COMMAND_ID=42 to:\n#{refused}\n")
      expect(status.exitstatus).to eq(1)
    end
  end

  it "refuses a thread count that would send nothing" do
    %w[0 -1].each do |threads|
      output, status = push("reload", appliances[0].url, env: { "THREADS" => threads })
      expect([output, status.exitstatus]).to eq(["THREADS must be at least 1, not #{threads}\n", 1])
    end
    expect(appliances[0].received).to eq([])
  end

  it "succeeds when every appliance answers, with one new id for all of them" do
    skip_on_windows
    output, status = push("reload", *appliances.map(&:url))
    expect(status).to be_success, report(output, status)
    first, second = appliances.map(&:received)
    expect(first).to match([[be_positive, "reload"]])
    expect(second).to eq(first)
  end
end

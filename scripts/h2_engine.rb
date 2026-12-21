# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# The HTTP/2 engine a local tool's Ruby side runs (docs/development.md, "HTTP/2
# engine probes and selections"). CONNECTRPC_ASYNC_H2_ENGINE selects one per
# role. A tool states the roles and the host it exercises, and under a selection
# whose engine does not serve them it stops before its setup: a run on another
# engine never passes as evidence for the requested one. It prints the
# selection on stderr, so machine-read stdout stays as it was.
#
#   check = H2Engine.check!("h2spec", roles: %w[server], host: "async")
#   Process.spawn(check.env("h2c"), ...)   # Ruby children report their engines
#   ...
#   check.confirm!                         # each report, and this process, agree
module H2Engine
  VARIABLE = "CONNECTRPC_ASYNC_H2_ENGINE"
  DEFAULT = "upstream"
  # Each name's engine per role, as lib/connectrpc/async/h2.rb maps it.
  SELECTIONS = {
    "upstream" => { "client" => "upstream", "server" => "upstream" }.freeze,
    "owned" => { "client" => "upstream", "server" => "owned" }.freeze
  }.freeze
  ROLES = %w[client server].freeze
  # The hosts that run connectrpc-async's HTTP/2 server through the selector.
  # Falcon and the HTTP/1-only hosts run the owned engine in no phase yet.
  OWNED_HOSTS = %w[async].freeze
  # The file each Ruby child loads to report its engines.
  REPORTER = File.expand_path("h2_engine/report.rb", __dir__)

  # Raised for a selection the tool cannot run.
  class Unsupported < StandardError; end

  module_function

  def name = ENV.fetch(VARIABLE, DEFAULT)

  def selection(name = self.name)
    SELECTIONS.fetch(name) do
      raise Unsupported, "#{VARIABLE} must be #{SELECTIONS.keys.join(' or ')}, not #{name.inspect}"
    end
  end

  def banner(name = self.name)
    engines = selection(name)
    "HTTP/2 engine: server=#{engines.fetch('server')} client=#{engines.fetch('client')}"
  end

  # Why `tool`, which runs `roles` of connectrpc-async on `host` (or each of
  # several hosts), cannot run the selection `name`, or nil when it can.
  def problem(tool, roles:, host:, name: self.name)
    roles = Array(roles).map(&:to_s)
    unknown = roles - ROLES
    raise ArgumentError, "unknown roles #{unknown.join(', ')}" unless unknown.empty?

    engines = selection(name)
    return if name == DEFAULT

    role_problem(tool, roles, engines, name) || host_problem(tool, host, name)
  rescue Unsupported => e
    e.message
  end

  def role_problem(tool, roles, engines, name)
    missing = roles.find { |role| engines.fetch(role) != name } or return

    "#{tool} runs the HTTP/2 #{missing} role, which #{VARIABLE}=#{name} leaves on the #{engines.fetch(missing)} engine"
  end

  def host_problem(tool, host, name)
    host = Array(host).map(&:to_s).find { |each| !OWNED_HOSTS.include?(each) } or return

    "#{tool} runs the #{host} host, which #{VARIABLE}=#{name} does not serve; it serves the Async host only"
  end

  # Prints the banner and returns a Check, or aborts before any setup when
  # the selection cannot serve the tool.
  def check!(tool, roles:, host: "async")
    reason = problem(tool, roles: roles, host: host)
    abort "#{tool}: #{reason}" if reason
    warn "#{tool}: #{banner}"
    Check.new(tool, roles.map(&:to_s))
  end

  # The engine of each role in this process, or nil without connectrpc-async.
  # As Bench::Engine.observed: the selector is private.
  def observed
    return unless defined?(::ConnectRPC::Async) && ::ConnectRPC::Async.const_defined?(:Internal)

    internal = ::ConnectRPC::Async.const_get(:Internal)
    selector = internal.const_get(:H2) if internal.const_defined?(:H2, false)
    ROLES.to_h { |role| [role, selector ? selector.engine(role.to_sym).to_s : DEFAULT] }
  end

  # One tool run: its children's reports and its own.
  class Check
    attr_reader :reports

    def initialize(tool, roles)
      @tool = tool
      @roles = roles
      @reports = Dir.mktmpdir("h2-engine-")
      @labels = []
      at_exit { FileUtils.remove_entry(@reports) if File.directory?(@reports) }
    end

    # The environment of a Ruby child that should report its engines. A
    # `label` names one of several serving processes, each of which must
    # report for itself.
    def env(label = nil)
      directory = @reports
      if label
        @labels |= [label]
        directory = File.join(@reports, label)
        FileUtils.mkdir_p(directory)
      end
      { "RUBYOPT" => [ENV.fetch("RUBYOPT", nil), "-r#{REPORTER}"].compact.join(" "),
        "CONNECTRPC_H2_ENGINE_REPORTS" => directory }
    end

    # Each engine reported, as [source, role => name].
    def observations
      children = Dir.glob(File.join(@reports, "**", "*.engines")).map do |file|
        ["process #{File.basename(file, '.engines')}", File.read(file).split.to_h { |pair| pair.split("=", 2) }]
      end
      own = H2Engine.observed
      own ? children << ["this process", own] : children
    end

    # Fails unless every process that loaded connectrpc-async runs the
    # selected engine for the tool's roles, and, for a selection other than
    # the default, one of them did, and each labelled one did.
    def confirm!
      seen = observations
      seen.each { |source, engines| check(source, engines) }
      silent = H2Engine.name != DEFAULT && silence(seen)
      abort "#{@tool}: #{silent} HTTP/2 engine, so the run is no evidence for #{H2Engine.name}" if silent
      warn "#{@tool}: #{H2Engine.banner} confirmed by #{seen.size} process#{'es' unless seen.size == 1}"
    end

    private

    def silence(seen)
      return "no process reported its" if seen.empty?

      label = @labels.find { |each| unreported?(each) }
      "the #{label} process reported no" if label
    end

    def unreported?(label) = Dir.glob(File.join(@reports, label, "*.engines")).empty?

    def check(source, engines)
      role, engine = H2Engine.selection.slice(*@roles).find { |key, value| engines[key] != value }
      abort "#{@tool}: #{source} ran the #{engines[role] || 'unreported'} #{role} engine, not #{engine}" if role
    end
  end
end

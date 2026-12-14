# frozen_string_literal: true

require "open3"
require "rbconfig"
require_relative "environment"
require_relative "matrix"
require_relative "supervisor"

module Bench
  # Builds the real sides of a run (docs/plans/benchmarks.md, D2 and D5): the
  # Go peer's `serve` and `load` modes, Ruby clients and the Falcon host
  # through their package launchers' `bench` command (net-http under the core
  # bundle), each pinned with taskset when given a CPU set and stripped of
  # proxy settings.
  class Sides
    PEER = File.join(ROOT, "vendor/bench/go/peer")
    LAUNCHERS = {
      async: "gems/connectrpc-async/scripts/run.rb", hyper: "gems/connectrpc-hyper/scripts/run.rb",
      falcon: "gems/connectrpc-falcon/scripts/run.rb"
    }.freeze
    SETUP_TASKS = { core: "setup", async: "async:setup", hyper: "hyper:setup", falcon: "falcon:setup" }.freeze
    BUNDLE_DIRS = { core: "vendor/bundle", async: "vendor/async/bundle", hyper: "vendor/hyper/bundle",
                    falcon: "vendor/falcon/bundle" }.freeze
    PROXY_VARIABLES = %w[HTTP_PROXY HTTPS_PROXY NO_PROXY ALL_PROXY http_proxy https_proxy no_proxy all_proxy].freeze
    CALL_TIMEOUT_S = 30

    attr_reader :ruby

    # ruby: the version every Ruby side runs ("3.4.12"). cpus: role (client,
    # server, driver) => taskset CPU list, or empty for unpinned runs.
    # certificates: {ca_file:, cert_file:, key_file:} for TLS entries.
    def initialize(ruby:, cpus: {}, certificates: nil, yjit: false)
      @ruby = ruby
      @cpus = cpus.transform_keys(&:to_sym)
      @certificates = certificates
      @yjit = yjit
    end

    def with_yjit = self.class.new(ruby: @ruby, cpus: @cpus, certificates: @certificates, yjit: true)

    def abi = "#{@ruby[/\A\d+\.\d+/]}.0"
    def minor = @ruby[/\A\d+\.\d+/]

    # The directory holding the requested Ruby's executables.
    def ruby_bin
      @ruby_bin ||= if @ruby == RUBY_VERSION
                      RbConfig::CONFIG.fetch("bindir")
                    else
                      prefix, status = Open3.capture2("mise", "where", "ruby@#{@ruby}", err: File::NULL)
                      raise ArgumentError, "Ruby #{@ruby} is not installed; run `mise run setup:tools`" unless
                        status.success? && !prefix.strip.empty?

                      File.join(prefix.strip, "bin")
                    end
    end

    # Every package bundle and build a selection needs, checked before
    # anything starts; each problem names the task that fixes it.
    def missing(groups)
      packages = groups.flat_map { |group| packages(group) }.uniq
      problems = []
      problems << "the Go peer is not built; run `mise run bench:peer`" unless File.executable?(PEER)
      packages.each do |package|
        unless Dir.exist?(File.join(ROOT, BUNDLE_DIRS.fetch(package), "ruby", abi))
          problems << "the #{package} bundle for Ruby #{@ruby} is missing; run `#{setup_command(package)}`"
        end
      end
      if packages.include?(:hyper) &&
         !File.exist?(File.join(ROOT, "gems/connectrpc-hyper/lib/connectrpc/hyper", minor, "connectrpc_hyper.so"))
        problems << "the hyper extension for Ruby #{minor} is not built; run `#{setup_command(:hyper)}`"
      end
      problems
    end

    def setup_command(package)
      prefix = @ruby == default_ruby ? "" : "MISE_RUBY_VERSION=#{@ruby} "
      "#{prefix}mise run #{SETUP_TASKS.fetch(package)}"
    end

    def default_ruby = Matrix::RUBIES.first

    def packages(group)
      group.entries.filter_map do |entry|
        case entry.kind
        when :client then Matrix::VARIANTS.fetch(entry.variant).package
        when :server then :falcon
        end
      end
    end

    # The server and client SideSpecs for one closed- or open-loop run.
    def run(group, entry, work:, loop_config: {})
      case entry.kind
      when :client then [go_server(group, entry, work), ruby_client(group, entry, work, loop_config)]
      when :reference then [go_server(group, entry, work), go_driver(group, entry, work)]
      when :server then [falcon_server(group, entry), go_driver(group, entry, work)]
      end
    end

    # The server and the client template for a first-call run.
    def first_call(group, entry, work)
      variant = entry.variant
      command, chdir, env = ruby_command(Matrix::VARIANTS.fetch(variant).package, "first_call", variant)
      client = SideSpec.new(name: "#{entry.id} first call", role: :client, command: command, env: env,
                            chdir: chdir, config: tls_client(entry).merge("payload" => group.payload_bytes,
                                                                          "protocol" => group.protocol))
      [go_server(group, entry, work), client]
    end

    def go_server(group, entry, work)
      config = { "protocol" => group.protocol, "tls" => entry.tls, "max_streams" => group.max_streams || 0,
                 "ledger_path" => File.join(work, "server.ledger"), "response_delay_ms" => group.server_delay_ms || 0 }
      config.merge!("cert_file" => @certificates.fetch(:cert_file), "key_file" => @certificates.fetch(:key_file)) if
        entry.tls
      SideSpec.new(name: "Go #{group.protocol == 'grpc' ? 'grpc-go' : 'connect-go'} server", role: :server,
                   command: [*taskset(:server), PEER, "serve"], env: go_env(:server), chdir: ROOT, config: config)
    end

    def go_driver(group, entry, work)
      config = { "protocol" => group.protocol, "http" => entry.http, "tls" => entry.tls,
                 "connections" => entry.connections.to_s, "concurrency" => group.concurrency,
                 "payload" => group.payload_bytes, "call_timeout_s" => CALL_TIMEOUT_S,
                 "records_path" => File.join(work, "client.calls") }
      config["ca_file"] = @certificates.fetch(:ca_file) if entry.tls
      name = entry.kind == :reference ? "#{entry.id} driver" : "Go driver"
      SideSpec.new(name: name, role: :client, command: [*taskset(:driver), PEER, "load"], env: go_env(:driver),
                   chdir: ROOT, config: config)
    end

    def ruby_client(group, entry, work, loop_config)
      variant = entry.variant
      command, chdir, env = ruby_command(Matrix::VARIANTS.fetch(variant).package, "client", variant)
      env["RUBY_THREAD_TIMESLICE"] = group.timeslice.to_s if group.timeslice
      config = tls_client(entry).merge(
        "protocol" => group.protocol, "payload" => group.payload_bytes, "loop" => group.loop.to_s,
        "concurrency" => group.concurrency, "call_timeout_s" => CALL_TIMEOUT_S,
        "records_path" => File.join(work, "client.calls"),
        "contention_threads" => group.kind == :contention ? 4 : 0
      ).merge(loop_config)
      SideSpec.new(name: "Ruby #{entry.id} client", role: :client, command: command, env: env, chdir: chdir,
                   config: config)
    end

    def falcon_server(group, entry)
      command, chdir, env = ruby_command(:falcon, "falcon_server")
      SideSpec.new(name: "Ruby #{entry.id} server", role: :server, command: command, env: env, chdir: chdir,
                   config: { "payload" => group.payload_bytes, "patched" => entry.patched })
    end

    def tls_client(entry)
      entry.tls ? { "ca_file" => @certificates.fetch(:ca_file) } : {}
    end

    # A Ruby side under the requested Ruby and its package bundle.
    def ruby_command(package, script, *arguments)
      ruby = File.join(ruby_bin, "ruby")
      role = script == "falcon_server" ? :server : :client
      command = if package == :core
                  [ruby, "-S", "bundle", "_4.0.23_", "exec", "ruby", "bench/ruby/#{script}.rb", *arguments]
                else
                  [ruby, LAUNCHERS.fetch(package), "bench", script, *arguments]
                end
      [[*taskset(role), *command], ROOT, ruby_env(package)]
    end

    def ruby_env(package)
      env = base_env.merge("PATH" => "#{ruby_bin}#{File::PATH_SEPARATOR}#{ENV.fetch('PATH', '')}",
                           "RUBYOPT" => @yjit ? "--yjit" : nil, "RUBY_THREAD_TIMESLICE" => nil)
      if package == :core
        env.merge!("BUNDLE_GEMFILE" => File.join(ROOT, "Gemfile"), "BUNDLE_PATH" => File.join(ROOT, "vendor/bundle"),
                   "BUNDLE_USER_HOME" => File.join(ROOT, "vendor/bundler"), "BUNDLE_IGNORE_CONFIG" => "true",
                   "BUNDLE_DISABLE_SHARED_GEMS" => "true", "BUNDLE_VERSION" => "4.0.23")
      end
      env
    end

    def go_env(role)
      base_env.merge("GOMAXPROCS" => cpu_count(role)&.to_s)
    end

    def base_env = PROXY_VARIABLES.to_h { |name| [name, nil] }

    def cpus_for(role) = @cpus[role] || (role == :driver ? @cpus[:client] : nil)

    def taskset(role)
      list = cpus_for(role)
      list ? ["taskset", "-c", list] : []
    end

    # The number of CPUs in a taskset list such as "2-3,5".
    def cpu_count(role)
      list = cpus_for(role)
      return unless list

      list.split(",").sum do |part|
        first, last = part.split("-").map { |value| Integer(value) }
        last ? last - first + 1 : 1
      end
    end

    def pinning
      %i[client server driver].to_h { |role| [role.to_s, cpus_for(role) || "unpinned"] }
    end
  end
end

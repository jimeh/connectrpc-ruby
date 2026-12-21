# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require_relative "engine"
require_relative "environment"
require_relative "fleet_sides"
require_relative "matrix"
require_relative "supervisor"

module Bench
  # Builds the real sides of a run (docs/plans/benchmarks.md, D2 and D5): the
  # Go peer's `serve` and `load` modes, Ruby clients, the Falcon watcher host
  # and phase 2's Ruby hosts through their package launchers' `bench`
  # command (net-http under the core bundle), each pinned with taskset when
  # given a CPU set and stripped of proxy settings.
  #
  # Pinning: the Go server and every Ruby host take the server set, and a
  # Ruby client and the Go reference client standing in for it take the
  # client set. A host group's Go driver and its Go reference driver take the
  # driver set, or the client set without one. Given sets must not overlap,
  # and a Go process's GOMAXPROCS is its set's CPU count.
  #
  # plants (development only, `--plant`): role (:server, :client, :driver)
  # => kind, passed to each run's side that takes that kind. The Falcon
  # watcher host takes no server plant and a Ruby client's run has no driver,
  # so #unplanted names the selected runs a plant would miss.
  #
  # engine: the HTTP/2 engine requested from every Ruby side, always set in
  # its environment so that an ambient value cannot leak in (bench/lib/engine.rb).
  #
  # The sides of fleet runs (D10) are in bench/lib/fleet_sides.rb.
  class Sides
    include FleetSides

    PEER = File.join(ROOT, "vendor/bench/go/peer")
    LAUNCHERS = {
      async: "gems/connectrpc-async/scripts/run.rb", hyper: "gems/connectrpc-hyper/scripts/run.rb",
      falcon: "gems/connectrpc-falcon/scripts/run.rb"
    }.freeze
    SETUP_TASKS = { core: "setup", async: "async:setup", hyper: "hyper:setup", falcon: "falcon:setup" }.freeze
    # Development-only plants each role accepts (`--plant ROLE=KIND`).
    PLANTS = { server: %w[corrupt status miss duplicate], client: %w[miss duplicate extra_connection],
               driver: %w[corrupt_request gzip_request missing_stream] }.freeze
    # The kinds that the Go server and the phase 2 hosts, and the Go driver,
    # take. Every other kind belongs to a side of a fleet run.
    SERVER_PLANTS = %w[corrupt status].freeze
    DRIVER_PLANTS = %w[corrupt_request gzip_request].freeze
    BUNDLE_DIRS = { core: "vendor/bundle", async: "vendor/async/bundle", hyper: "vendor/hyper/bundle",
                    falcon: "vendor/falcon/bundle" }.freeze
    PROXY_VARIABLES = %w[HTTP_PROXY HTTPS_PROXY NO_PROXY ALL_PROXY http_proxy https_proxy no_proxy all_proxy].freeze
    CALL_TIMEOUT_S = 30

    attr_reader :ruby

    # ruby: the version every Ruby side runs ("3.4.12"). cpus: role (client,
    # server, driver) => taskset CPU list, or empty for unpinned runs.
    # certificates: {ca_file:, cert_file:, key_file:} for TLS entries.
    def initialize(ruby:, cpus: {}, certificates: nil, yjit: false, plants: {}, engine: Engine::DEFAULT)
      raise ArgumentError, "unknown HTTP/2 engine #{engine.inspect}" unless Engine::NAMES.include?(engine)

      @ruby = ruby
      @engine = engine
      @cpus = cpus.transform_keys(&:to_sym)
      @cpu_sets = @cpus.transform_values { |list| self.class.cpu_set(list) }
      overlapping = @cpu_sets.keys.combination(2).find { |a, b| @cpu_sets[a].intersect?(@cpu_sets[b]) }
      raise ArgumentError, "CPU sets #{overlapping.join(' and ')} overlap" if overlapping

      @certificates = certificates
      @yjit = yjit
      @plants = plants.transform_keys(&:to_sym)
      @plants.each do |role, kind|
        raise ArgumentError, "unknown plant #{role}=#{kind}" unless PLANTS.fetch(role, []).include?(kind)
      end
    end

    def with_yjit
      self.class.new(ruby: @ruby, cpus: @cpus, certificates: @certificates, yjit: true, plants: @plants,
                     engine: @engine)
    end

    # The unique CPUs of a taskset list such as "2-3,5".
    def self.cpu_set(list)
      parts = list.to_s.split(",")
      raise ArgumentError, "empty CPU list #{list.inspect}" if parts.empty?

      parts.flat_map do |part|
        match = /\A(\d+)(?:-(\d+))?\z/.match(part.strip)
        raise ArgumentError, "malformed CPU list #{list.inspect}" unless match

        first = Integer(match[1], 10)
        last = match[2] ? Integer(match[2], 10) : first
        raise ArgumentError, "malformed CPU list #{list.inspect}" if last < first

        (first..last).to_a
      end.uniq
    end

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

    # Every Ruby, package bundle and build a selection needs, checked before
    # anything starts; each problem names the task that fixes it. The Ruby
    # must run and report its version, and each package must load its
    # library through the same launcher and environment its sides use
    # (bench/ruby/preflight.rb), which fails on an incomplete bundle or, for
    # hyper, a missing extension for this Ruby minor. It must also run the
    # requested HTTP/2 engine in each role the selection measures.
    def missing(groups)
      roles = Hash.new { |hash, key| hash[key] = [] }
      groups.flat_map(&:entries).each do |entry|
        next unless (package = package_for(entry))

        roles[package] |= [Matrix.engine_role(entry)].compact
      end
      unready(roles)
    end

    # What keeps these packages, each with its engine roles, from running.
    def unready(packages)
      problems = []
      problems << "the Go peer is not built; run `mise run bench:peer`" unless File.executable?(PEER)
      return problems if packages.empty?

      ruby_problem = ruby_check
      return problems << ruby_problem if ruby_problem

      packages.each do |package, roles|
        if (refusal = Engine.refusal(@engine, package))
          problems << refusal
          next
        end
        unless Dir.exist?(File.join(ROOT, BUNDLE_DIRS.fetch(package), "ruby", abi))
          problems << "the #{package} bundle for Ruby #{@ruby} is missing; run `#{setup_command(package)}`"
          next
        end

        problem = preflight(package, roles)
        problems << problem if problem
      end
      problems
    end

    def ruby_check
      output, status = Open3.capture2e(File.join(ruby_bin, "ruby"), "-v")
      return if status.success? && output.start_with?("ruby #{@ruby}")

      "Ruby #{@ruby} does not run (#{output.lines.first.to_s.strip}); run `mise run setup:tools`"
    rescue ArgumentError, SystemCallError => e
      e.message
    end

    def preflight(package, roles)
      command, chdir, env = ruby_command(package, "preflight", package.to_s)
      output, status = Open3.capture2e(env, *command, chdir: chdir)
      if status.success?
        mismatch = Engine.mismatch(roles.to_h { |role| [role, Engine.for_role(@engine, role)] },
                                   JSON.parse(output[/^h2_engine (.+)$/, 1] || "null"))
        return mismatch && "the #{package} package on Ruby #{@ruby}: #{mismatch}"
      end

      detail = Sanitize.text(output.lines.map(&:strip).reject(&:empty?).last(3).join(" | "))
      "the #{package} bundle for Ruby #{@ruby} does not load (#{detail}); run `#{setup_command(package)}`"
    end

    def setup_command(package)
      prefix = @ruby == default_ruby ? "" : "MISE_RUBY_VERSION=#{@ruby} "
      "#{prefix}mise run #{SETUP_TASKS.fetch(package)}"
    end

    def default_ruby = Matrix::RUBIES.first

    def package_for(entry)
      case entry.kind
      when :client then Matrix::VARIANTS.fetch(entry.variant).package
      when :server then :falcon
      when :host then Matrix::HOSTS.fetch(entry.variant).package
      end
    end

    # What an entry's measured side must report (SideSpec#engine).
    def requested_engine(entry)
      role = Matrix.engine_role(entry)
      role && { role => Engine.for_role(@engine, role) }
    end

    # One line per selected group and requested plant that some of the
    # group's runs would not receive, judged from the sides those runs start.
    def unplanted(groups)
      return [] if @plants.empty?

      groups.flat_map do |group|
        planted = group.entries.to_h { |entry| [entry.id, planted_roles(group, entry)] }
        @plants.filter_map do |role, kind|
          missed = planted.reject { |_id, roles| roles.include?(role) }.keys
          "#{group.id}: no #{role} side takes #{role}=#{kind} in #{missed.join(', ')}" unless missed.empty?
        end
      end
    end

    # The plant roles whose fault one run's sides carry. Outside the fleet
    # runs a Ruby client's config holds no plant, so only the Go driver
    # counts as :driver.
    def planted_roles(group, entry)
      return fleet_planted_roles(group, entry) if group.fleet

      server, client = group.loop == :first_call ? first_call(group, entry, "") : run(group, entry, work: "")
      { server: server, driver: client }.select { |_role, spec| spec.config["plant"] }.keys
    end

    # A role's planted fault, when the side takes its kind.
    def plant(role, kinds) = kinds.include?(@plants[role]) ? @plants[role] : nil

    # The server and client SideSpecs for one closed- or open-loop run.
    def run(group, entry, work:, loop_config: {})
      return fleet_run(group, entry, work) if group.fleet

      case entry.kind
      when :client then [go_server(group, entry, work), ruby_client(group, entry, work, loop_config)]
      when :reference then [go_server(group, entry, work), go_driver(group, entry, work)]
      when :server then [falcon_server(group, entry), go_driver(group, entry, work)]
      when :host then [host_server(group, entry, work), go_driver(group, entry, work)]
      end
    end

    # The server and the client template for a first-call run.
    def first_call(group, entry, work)
      variant = entry.variant
      command, chdir, env = ruby_command(Matrix::VARIANTS.fetch(variant).package, "first_call", variant)
      client = SideSpec.new(name: "#{entry.id} first call", role: :client, command: command, env: env,
                            chdir: chdir, engine: requested_engine(entry),
                            config: tls_client(entry).merge("payload" => group.payload_bytes,
                                                            "protocol" => group.protocol))
      [go_server(group, entry, work), client]
    end

    def go_server(group, entry, work)
      config = { "protocol" => group.protocol, "tls" => entry.tls, "max_streams" => group.max_streams || 0,
                 "ledger_path" => File.join(work, Reconcile::LEDGER_FILE),
                 "connections_path" => File.join(work, Reconcile::CONNECTIONS_FILE),
                 "response_delay_ms" => group.server_delay_ms || 0, "plant" => plant(:server, SERVER_PLANTS) }.compact
      config.merge!("cert_file" => @certificates.fetch(:cert_file), "key_file" => @certificates.fetch(:key_file)) if
        entry.tls
      SideSpec.new(name: "Go #{group.protocol == 'grpc' ? 'grpc-go' : 'connect-go'} server", role: :server,
                   command: [*taskset(:server), PEER, "serve"], env: go_env(:server), chdir: ROOT, config: config)
    end

    def go_driver(group, entry, work)
      config = { "protocol" => group.protocol, "http" => entry.http, "tls" => entry.tls,
                 "connections" => entry.connections.to_s, "concurrency" => group.concurrency,
                 "payload" => group.payload_bytes, "call_timeout_s" => CALL_TIMEOUT_S,
                 "records_path" => File.join(work, "client.calls"),
                 "dials_path" => File.join(work, Reconcile::DIALS_FILE),
                 "plant" => plant(:driver, DRIVER_PLANTS) }.compact
      config["ca_file"] = @certificates.fetch(:ca_file) if entry.tls
      name = entry.kind == :reference ? "#{entry.id} driver" : "Go driver"
      role = load_role(group)
      SideSpec.new(name: name, role: :client, command: [*taskset(role), PEER, "load"], env: go_env(role),
                   chdir: ROOT, config: config)
    end

    # The Go load process stands in for the Ruby client in a client group
    # and drives the Ruby host in a host group.
    def load_role(group) = group.entries.any? { |entry| %i[server host].include?(entry.kind) } ? :driver : :client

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
                   config: config, engine: requested_engine(entry))
    end

    def falcon_server(group, entry)
      command, chdir, env = ruby_command(:falcon, "falcon_server", role: :server)
      SideSpec.new(name: "Ruby #{entry.id} server", role: :server, command: command, env: env, chdir: chdir,
                   config: { "payload" => group.payload_bytes, "patched" => entry.patched })
    end

    # A phase 2 Ruby host (bench/ruby/host_server.rb) under its package's
    # launcher, with the run's certificate and key over TLS.
    def host_server(group, entry, work)
      host = Matrix::HOSTS.fetch(entry.variant)
      command, chdir, env = ruby_command(host.package, "host_server", role: :server)
      config = { "host" => host.id, "package" => host.package.to_s, "path" => host.path, "protocol" => group.protocol,
                 "payload" => group.payload_bytes, "tls" => entry.tls,
                 "totals_path" => File.join(work, Reconcile::TOTALS_FILE),
                 "plant" => plant(:server, SERVER_PLANTS) }.compact
      config.merge!("cert_file" => @certificates.fetch(:cert_file), "key_file" => @certificates.fetch(:key_file)) if
        entry.tls
      SideSpec.new(name: "Ruby #{entry.id} host", role: :server, command: command, env: env, chdir: chdir,
                   config: config, engine: requested_engine(entry))
    end

    def tls_client(entry)
      entry.tls ? { "ca_file" => @certificates.fetch(:ca_file) } : {}
    end

    # A Ruby side under the requested Ruby and its package bundle, pinned to
    # its role's CPU set: :server for a host, :client for a client.
    def ruby_command(package, script, *arguments, role: :client)
      ruby = File.join(ruby_bin, "ruby")
      command = if package == :core
                  [ruby, "-S", "bundle", "_4.0.23_", "exec", "ruby", "bench/ruby/#{script}.rb", *arguments]
                else
                  [ruby, LAUNCHERS.fetch(package), "bench", script, *arguments]
                end
      [[*taskset(role), *command], ROOT, ruby_env(package)]
    end

    def ruby_env(package)
      env = base_env.merge("PATH" => "#{ruby_bin}#{File::PATH_SEPARATOR}#{ENV.fetch('PATH', '')}",
                           "RUBYOPT" => @yjit ? "--yjit" : nil, "RUBY_THREAD_TIMESLICE" => nil,
                           Engine::VARIABLE => @engine)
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

    def cpu_count(role)
      set = role == :driver && !@cpu_sets.key?(:driver) ? @cpu_sets[:client] : @cpu_sets[role]
      set&.size
    end

    def pinning
      %i[client server driver].to_h { |role| [role.to_s, cpus_for(role) || "unpinned"] }
    end
  end
end

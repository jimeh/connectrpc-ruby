# frozen_string_literal: true

require "digest"
require "etc"
require "open3"
require "socket"
require_relative "engine"
require_relative "procfs"

module Bench
  ROOT = File.expand_path("../..", __dir__)

  # Removes what must never reach a results directory: the repository's
  # absolute location, the home directory, the user and host names, and any
  # other absolute path (kept as its last two components).
  #
  # A user or host name of three or more characters is removed wherever it
  # appears. A shorter one would match inside ordinary words, so it is
  # removed only as a whole token: between characters that cannot be part of
  # a name, such as spaces, punctuation and path separators, so "jm" goes
  # from "/srv/jm/x.rb" and "jm@host" but stays in "jmp".
  module Sanitize
    ABSOLUTE = %r{(?<![\w.~<>-])/(?:[^\s:'"()\[\]{},]+/)*[^\s:'"()\[\]{},/]+}
    SHORT = 3

    module_function

    def secrets
      @secrets ||= [Socket.gethostname, Etc.getlogin, ENV.fetch("USER", nil)].compact.reject(&:empty?).uniq
    end

    def text(value)
      result = value.to_s.gsub("#{ROOT}/", "").gsub(ROOT, ".")
      home = Dir.home
      result = result.gsub(home, "~") if home && home.length > 1
      result = result.gsub(ABSOLUTE) { |path| "<path>/#{path.split('/').last(2).join('/')}" }
      secrets.each { |secret| result = result.gsub(pattern(secret), "<redacted>") }
      result
    end

    def pattern(secret)
      return secret if secret.length >= SHORT

      /(?<![[:alnum:]_])#{Regexp.escape(secret)}(?![[:alnum:]_])/
    end

    # Sanitizes every string value. Hash keys stay as they are: they are the
    # harness's fixed schema ("gc", "go") or names of gems, crates, modules
    # and variables, and a short user name must not rename or merge them.
    def deep(value)
      case value
      when Hash then value.transform_values { |entry| deep(entry) }
      when Array then value.map { |entry| deep(entry) }
      when String then text(value)
      else value
      end
    end
  end

  # D6's environment records. The supervisor writes one run-level record; each
  # side writes a per-process record, since sides run under different bundles.
  module Environment
    RUBY_VARIABLES = /\A(RUBY_GC_|RUBY_THREAD_TIMESLICE\z|MALLOC_ARENA_MAX\z|RUBY_YJIT)/
    # The connectrpc-hyper crates whose versions matter to its results.
    HYPER_CRATES = %w[hyper h2 rustls tokio magnus rb-sys].freeze

    module_function

    def ruby_process(extra = {})
      record = {
        "pid" => Process.pid, "ruby" => RUBY_DESCRIPTION, "yjit" => yjit?,
        "variables" => ENV.select { |key, _| RUBY_VARIABLES.match?(key) }.sort.to_h,
        "affinity" => Procfs.status_field("Cpus_allowed_list"),
        "gems" => Gem.loaded_specs.sort.to_h { |name, spec| [name, spec.version.to_s] },
        "h2_engine" => Engine.observed
      }
      if defined?(::OpenSSL::OPENSSL_LIBRARY_VERSION)
        record["openssl"] = { "library" => ::OpenSSL::OPENSSL_LIBRARY_VERSION, "gem" => ::OpenSSL::VERSION }
      end
      record["hyper_crates"] = hyper_crates if Gem.loaded_specs.key?("connectrpc-hyper")
      record.merge(extra)
    end

    def yjit? = defined?(RubyVM::YJIT) ? RubyVM::YJIT.enabled? : false

    VERSION_KEYS = %w[ruby yjit gems openssl hyper_crates go modules].freeze

    # The parts of a process environment that name versions; processes of
    # one side must agree on them.
    def versions(environment) = environment.slice(*VERSION_KEYS)

    # What differs between version sets, for a failure message: top-level
    # keys, and gem, crate or module names inside the version maps.
    def drift(sets)
      keys = sets.flat_map(&:keys).uniq.sort
      keys.flat_map do |key|
        values = sets.map { |set| set[key] }
        next [] if values.uniq.size <= 1
        next ["#{key} #{values.uniq.map(&:inspect).join(' vs ')}"] unless values.all?(Hash)

        names = values.flat_map(&:keys).uniq.sort.select { |name| values.map { |value| value[name] }.uniq.size > 1 }
        names.map { |name| "#{key} #{name} #{values.map { |value| value[name] || 'absent' }.uniq.join(' vs ')}" }
      end.join("; ")
    end

    def hyper_crates
      lock = File.join(ROOT, "gems/connectrpc-hyper/Cargo.lock")
      return {} unless File.exist?(lock)

      File.read(lock).scan(/^name = "([^"]+)"\nversion = "([^"]+)"/).to_h.slice(*HYPER_CRATES)
    end

    # The run-level record: revision and tree state, the machine and its
    # settings. The settings hash carries the scenario selection, durations,
    # rounds, seed and pinning.
    def run(machine:, settings:)
      cpu = cpu_info
      {
        "type" => "run_environment", "machine" => machine, **git, **cpu,
        "governor" => read("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"),
        "smt" => read("/sys/devices/system/cpu/smt/active"),
        "memory_kb" => meminfo("MemTotal"), "kernel" => read("/proc/sys/kernel/osrelease"),
        "load_average" => load_average, "limits" => limits,
        "settings" => settings
      }
    end

    # What bounds a fleet run's descriptors, accept queues and dials (D10).
    def limits
      soft, hard = Process.getrlimit(:NOFILE)
      { "nofile_soft" => soft, "nofile_hard" => hard, "ruby_somaxconn" => Socket::SOMAXCONN,
        "somaxconn" => read("/proc/sys/net/core/somaxconn")&.to_i,
        "tcp_max_syn_backlog" => read("/proc/sys/net/ipv4/tcp_max_syn_backlog")&.to_i,
        "ephemeral_ports" => read("/proc/sys/net/ipv4/ip_local_port_range")&.split&.map(&:to_i) }
    end

    def load_average = (read("/proc/loadavg") || "").split.first(3).map(&:to_f)

    def git
      revision, status = Open3.capture2("git", "rev-parse", "HEAD", chdir: ROOT, err: File::NULL)
      return { "revision" => "unknown", "dirty" => nil } unless status.success?

      diff, = Open3.capture2("git", "diff", "HEAD", chdir: ROOT, err: File::NULL)
      untracked, = Open3.capture2("git", "ls-files", "--others", "--exclude-standard", chdir: ROOT,
                                                                                       err: File::NULL)
      dirty = !(diff.empty? && untracked.empty?)
      { "revision" => revision.strip, "dirty" => dirty,
        "diff_sha256" => dirty ? Digest::SHA256.hexdigest(diff + untracked) : nil }
    rescue SystemCallError
      { "revision" => "unknown", "dirty" => nil }
    end

    def cpu_info
      text = read("/proc/cpuinfo") || ""
      cores = text.scan(/^physical id\s*:\s*(\d+)\n(?:.*\n)*?core id\s*:\s*(\d+)/).uniq.size
      { "cpu_model" => text[/^model name\s*:\s*(.+)$/, 1], "logical_cpus" => Etc.nprocessors,
        "physical_cores" => cores.positive? ? cores : nil }
    end

    def meminfo(field)
      (read("/proc/meminfo") || "")[/^#{field}:\s*(\d+)/, 1]&.to_i
    end

    def read(path)
      File.read(path).strip
    rescue SystemCallError, IOError
      nil
    end
  end
end

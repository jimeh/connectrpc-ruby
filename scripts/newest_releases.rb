# frozen_string_literal: true

require "fileutils"
require "rbconfig"
require "time"
require_relative "dependency_canary"

# Resolves, checks and installs one package's newest-releases canary bundle
# (CONNECTRPC_DEPENDENCY_CANARY=newest). scripts/canary_driver.rb runs it outside
# Bundler in the launcher's environment, before the specs.
#
# Bundler applies one cooldown to a whole source, so a Gemfile cannot exempt the
# async family. Three `bundle lock` runs do: a normal one under the cooldown, one
# that updates only the family without it, and one that puts any other gem the
# second run moved back under it. A version already in the lock is exempt, so the
# install can keep the cooldown on.
#
# Bundler reports no error when it has to leave a family gem behind, so the
# result is compared with a second lock: what the package alone resolves without
# a cooldown, as in a user's bundle. That one is never installed.
class NewestReleases # rubocop:disable Metrics/ClassLength
  SOURCE = "https://rubygems.org"
  # The gems that skip the cooldown. Every one is owned on rubygems.org by
  # ioquatix alone, so a fresh release comes from the maintainer whose releases
  # this lane exists to test. Check a gem's owners there before adding it.
  FAMILY = (DependencyCanary::STACK + %w[
    async-container async-http-cache async-pool async-service async-utilization bake console fiber-annotation
    fiber-local fiber-storage io-event localhost protocol-hpack protocol-rack protocol-url samovar string-format
  ]).freeze
  COOLED = "a bundle under the 3-day cooldown"
  COOLDOWN = 3 * 86_400
  HINT = "Either a gem outside the family is inside the cooldown (wait, or add it to FAMILY in " \
         "scripts/newest_releases.rb if the same maintainers own it), or a development dependency holds the family " \
         "gem back."

  def initialize(package)
    raise "Run with #{DependencyCanary::ENVIRONMENT}=newest through the package launcher" unless
      DependencyCanary.newest? && File.basename(ENV.fetch("BUNDLE_GEMFILE", "")) == "Gemfile.newest"

    @package = package
    @lock = "#{ENV.fetch('BUNDLE_GEMFILE')}.lock"
    @user_home = ENV.fetch("BUNDLE_USER_HOME")
    @directory = File.dirname(@user_home)
    @resolving = File.join(@directory, "resolving.lock")
  end

  def run!
    clean
    user = user_versions
    baseline, moved, resolved = resolve
    report(resolved, baseline, user)
    check!(resolved, user, moved)
    File.rename(@resolving, @lock)
    bundle!({ "BUNDLE_FROZEN" => "true" }, "install")
  end

  private

  # Removes earlier locks and the index cache, which Bundler falls back to when
  # it cannot reach the registry. The installed gems stay.
  def clean
    FileUtils.rm_f([@lock, @resolving])
    FileUtils.rm_rf([File.join(@directory, "user"), index])
  end

  def index = File.join(@user_home, "cache/compact_index")

  # The versions a bundle of the package alone gets without a cooldown.
  def user_versions
    gemfile = File.join(@directory, "user/Gemfile")
    FileUtils.mkdir_p(File.dirname(gemfile))
    gems = DependencyFloors.local_specifications([@package]).map do |spec|
      "gem #{spec.name.dump}, path: #{File.dirname(DependencyFloors.gemspec_path(spec.name)).dump}"
    end
    File.write(gemfile, ["source #{SOURCE.dump}", *gems, ""].join("\n"))
    lock("--cooldown", "0", gemfile: gemfile, lockfile: "#{gemfile}.lock")
  end

  # The versions the cooldown allows, what the family update did to each gem
  # outside the family, and the versions of the finished lock.
  def resolve
    baseline = lock
    family = baseline.keys & FAMILY
    # A bare --update would take every gem out of the cooldown.
    raise "No async-family gem is in the #{@package} bundle; retire or retarget this lane" if family.empty?

    fresh = lock("--update", *family, "--conservative", "--cooldown", "0")
    moved = differences(fresh.except(*FAMILY), baseline)
    resolved = moved.empty? ? fresh : lock("--update", *moved.map(&:first), "--conservative")
    [baseline, moved, resolved]
  end

  # [name, version, other version or "none"] for each gem the two locks disagree on.
  def differences(versions, others)
    versions.filter_map { |name, version| [name, version, others.fetch(name, "none")] if others[name] != version }
  end

  # Bundler also considers installed gems, which would keep a yanked release that
  # an earlier run installed, so locks resolve against an empty bundle path.
  def lock(*options, gemfile: ENV.fetch("BUNDLE_GEMFILE"), lockfile: @resolving)
    bundle!({ "BUNDLE_GEMFILE" => gemfile, "BUNDLE_LOCKFILE" => lockfile,
              "BUNDLE_PATH" => File.join(@directory, "empty") }, "lock", *options)
    versions(lockfile)
  end

  # Gem names to versions, without platforms, from a lock's `specs:` entries.
  def versions(lockfile)
    File.read(lockfile).scan(/^    (\S+) \(([^)-]+)/).to_h
  end

  def report(resolved, baseline, user)
    family = resolved.slice(*FAMILY).sort
    changed = differences(family, baseline).map do |name, version, cooled|
      "#{name} #{version}, #{published(name, version)} (#{COOLED} resolves #{cooled})"
    end
    heading = changed.empty? ? "No async-family gem differs from #{COOLED}." : "Different from #{COOLED}:"
    lines = [heading, "", *changed.map { |line| "- #{line}" }, "",
             "All async-family gems: #{family.map { |entry| entry.join(' ') }.join(', ')}", "", *held(resolved, user)]
    puts "", lines
    append_report(lines)
  end

  # When a version came out, from the index entry that Bundler's cooldown reads.
  def published(name, version)
    entries = Dir[File.join(index, "*/info", name)].flat_map { |path| File.readlines(path) }
    time = entries.find { |entry| entry.start_with?("#{version} ") }.to_s[/created_at:([^,\s]+)/, 1]
    return "published at an unknown time" unless time

    age = Time.now - Time.iso8601(time)
    "published #{time}, #{age < COOLDOWN ? 'inside' : 'outside'} the cooldown"
  end

  # Gems outside the family that the cooldown, or a development dependency, keeps
  # on another version than a user's bundle gets.
  def held(resolved, user)
    others = differences(user.except(*FAMILY), resolved)
    return [] if others.empty?

    gems = others.map { |name, wanted, actual| "#{name} #{actual} instead of #{wanted}" }.join(", ")
    ["Gems outside the family that differ from a user's bundle: #{gems}", ""]
  end

  def append_report(lines)
    heading = "### #{DependencyCanary.mode.label} report: #{@package}"
    DependencyCanary.append_summary([heading, "", *lines].join("\n"))
  end

  def check!(resolved, user, moved)
    behind = differences(user.slice(*FAMILY), resolved)
    return if behind.empty?

    gems = behind.map { |name, wanted, actual| "#{name} #{actual} instead of #{wanted}" }.join(", ")
    outside = moved.map { |name, version, cooled| "#{name} #{cooled} -> #{version}" }.join(", ")
    outside = " Updating the family also moved #{outside}." unless outside.empty?
    raise "This bundle does not get the async-family versions of a user's bundle: #{gems}.#{outside} #{HINT}"
  end

  # Fails with the cause as one line, which the driver reports.
  def bundle!(environment, *arguments)
    puts "$ bundle #{arguments.join(' ')}"
    errors, status = run([environment, RbConfig.ruby, "-S", "bundle", "_#{ENV.fetch('BUNDLE_VERSION')}_", *arguments])
    raise "bundle #{arguments.first} failed: #{cause(errors)}" unless status.success?
  end

  # Streams a command. Returns its stderr, where Bundler writes errors, and its status.
  def run(command)
    IO.pipe do |reader, writer|
      pid = ::Process.spawn(*command, err: writer)
      writer.close
      errors = reader.each_line.map { |line| line.tap { print line } }.join
      [errors, ::Process.wait2(pid).last]
    end
  end

  # A failed install names its gem after the build log and backtrace.
  def cause(errors)
    errors = errors.scrub
    errors[/^An error occurred while installing .+/] || errors.split.join(" ")[0, 1_000]
  end
end

if $PROGRAM_NAME == __FILE__
  $stdout.sync = true
  begin
    NewestReleases.new(File.basename(Dir.pwd)).run!
  rescue RuntimeError, SystemCallError => e
    # The driver reports the last output line, so end with the reason, not a backtrace.
    abort e.message
  end
end

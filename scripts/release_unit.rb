# frozen_string_literal: true

require "json"
require "rubygems"
require_relative "../gems/connectrpc-hyper/scripts/platforms"

# A set of gems that share one version, changelog, tag and release PR. Source
# preparation only: it never loads ConnectRPC or contacts a registry.
class ReleaseUnit # rubocop:disable Metrics/ClassLength
  ROOT = File.expand_path("..", __dir__)
  # The version of a unit that has never been released. It is never published.
  UNRELEASED = "0.0.0"
  # One published .gem file. platform is "ruby" for a source gem.
  Archive = Struct.new(:name, :platform, :file, keyword_init: true)
  # A runtime dependency of `package` on gem `name`, which another unit releases.
  Need = Struct.new(:package, :name, :unit, :requirement, :floor, keyword_init: true)

  # The Release Please settings every unit needs.
  SETTINGS = {
    "initial-version" => "0.1.0", "include-v-in-tag" => true,
    "bump-minor-pre-major" => true, "bump-patch-for-minor-pre-major" => true,
    # Publication adopts the draft; the forced tag keeps release history discoverable.
    "draft" => true, "force-tag-creation" => true
  }.freeze

  # Release Please reads these only beside "packages", never in a package's entry.
  LABELS = %w[label release-label].freeze

  # Each unit has its own Release Please config and manifest: in a shared
  # manifest, merging one unit's release PR leaves the other's in conflict.
  # The unit's name is its Release Please component.
  DEFINITIONS = {
    "connectrpc" => {
      # Publication order: dependencies first.
      gems: %w[connectrpc connectrpc-rack connectrpc-async connectrpc-testing connectrpc-otel
               connectrpc-on-rails connectrpc-falcon connectrpc-prometheus connectrpc-yabeda
               connectrpc-health connectrpc-sentry connectrpc-hyper].freeze,
      # Gems that also publish one prebuilt archive per platform. CI builds and
      # tests those archives; the candidate checks them against the source.
      platforms: { "connectrpc-hyper" => HyperPlatforms::NATIVE }.freeze,
      guides: %w[README.md docs/design.md docs/unary.md gems/connectrpc-rack/README.md
                 gems/connectrpc-on-rails/README.md gems/connectrpc-async/README.md gems/connectrpc-falcon/README.md
                 gems/connectrpc-testing/README.md gems/connectrpc-otel/README.md
                 gems/connectrpc-prometheus/README.md gems/connectrpc-yabeda/README.md
                 gems/connectrpc-health/README.md gems/connectrpc-sentry/README.md
                 gems/connectrpc-hyper/README.md].freeze,
      path: ".", tag_prefix: "v", latest: true,
      config: ".github/release-please-config.json", manifest: ".github/.release-please-manifest.json",
      # Commits confined to the excluded directories do not release the train.
      settings: SETTINGS.merge(
        "release-type" => "ruby", "version-file" => "lib/connectrpc/version.rb", "include-component-in-tag" => false,
        "exclude-paths" => %w[gems/connectrpc-http2 typecheck docs/plans]
      ).freeze
    }.freeze,
    "connectrpc-http2" => {
      gems: %w[connectrpc-http2].freeze, platforms: {}.freeze, guides: %w[gems/connectrpc-http2/README.md].freeze,
      path: "gems/connectrpc-http2", tag_prefix: "connectrpc-http2-v", latest: false,
      config: ".github/release-please-config.connectrpc-http2.json",
      manifest: ".github/.release-please-manifest.connectrpc-http2.json",
      # Its config may list no package, which turns its releases off.
      optional: true,
      # The ruby strategy ignores tag-separator. Release Please opens no release PR
      # while a merged one still has its pending label, so each unit has its own.
      settings: SETTINGS.merge(
        "release-type" => "simple", "include-component-in-tag" => true, "tag-separator" => "-",
        "label" => "autorelease: pending connectrpc-http2", "release-label" => "autorelease: tagged connectrpc-http2"
      ).freeze
    }.freeze
  }.freeze

  class << self
    def all(root = ROOT) = DEFINITIONS.keys.map { |name| named(name, root) }

    def named(name, root = ROOT) = ReleaseUnit.new(name, root)

    # The unit a release tag belongs to, whatever its version.
    def for_tag(tag, root = ROOT)
      name, = DEFINITIONS.find do |_name, definition|
        tag.match?(/\A#{Regexp.escape(definition.fetch(:tag_prefix))}\d+\.\d+\.\d+\z/)
      end
      raise "No release unit owns the tag #{tag.inspect}" unless name

      named(name, root)
    end

    # The unit that releases a gem, or nil for a third-party gem.
    def owning(gem, root = ROOT)
      name, = DEFINITIONS.find { |_name, definition| definition.fetch(:gems).include?(gem) }
      name && named(name, root)
    end

    def version_file(gem)
      return "lib/connectrpc/version.rb" if gem == "connectrpc"

      "gems/#{gem}/lib/connectrpc/#{gem.delete_prefix('connectrpc-').tr('-', '_')}/version.rb"
    end
  end

  attr_reader :name, :root

  def initialize(name, root = ROOT)
    @definition = DEFINITIONS.fetch(name) do
      raise "Unknown release unit #{name.inspect}, expected one of #{DEFINITIONS.keys.join(', ')}"
    end
    @name = name
    @root = File.expand_path(root)
  end

  def read(relative)
    File.read(File.join(root, relative))
  end

  def gems = @definition.fetch(:gems)

  def platforms = @definition.fetch(:platforms)

  def guides = @definition.fetch(:guides)

  # The package directory Release Please watches, "." for the whole repository.
  def path = @definition.fetch(:path)

  def config_file = @definition.fetch(:config)

  def manifest_file = @definition.fetch(:manifest)

  def version_files = gems.map { |gem| ReleaseUnit.version_file(gem) }

  def changelog = in_path("CHANGELOG.md")

  # Whether its GitHub releases are marked latest.
  def latest? = @definition.fetch(:latest)

  def version
    value = read(version_files.first)[/VERSION = "([^"]+)"/, 1]
    raise "Expected a numeric 0.x release version, got #{value.inspect}" unless value&.match?(/\A0\.\d+\.\d+\z/)

    value
  end

  def requirement
    "~> #{version.split('.').first(2).join('.')}.0"
  end

  def tag = "#{@definition.fetch(:tag_prefix)}#{version}"

  # The branch Release Please keeps this unit's release PR on.
  def branch = "release-please--branches--main--components--#{name}"

  def directory(gem)
    raise "Unknown release package #{gem}" unless gems.include?(gem)

    gem == "connectrpc" ? root : File.join(root, "gems", gem)
  end

  # Units can share a version and a commit, so each has its own directory.
  def candidate_directory(revision)
    File.join(root, "vendor/release", name, version, revision)
  end

  # Every archive, in publication order: gems in order (dependencies first), and
  # within a gem its platform archives before its source archive.
  def archives
    gems.flat_map do |gem|
      [*platforms.fetch(gem, []), "ruby"].map do |platform|
        suffix = platform == "ruby" ? "" : "-#{platform}"
        Archive.new(name: gem, platform: platform, file: "#{gem}-#{version}#{suffix}.gem")
      end
    end
  end

  # For log lines, such as "12 gems (20 archives)".
  def size
    gem_count, archive_count = [[gems, "gem"], [archives, "archive"]].map do |items, noun|
      "#{items.size} #{noun}#{'s' if items.size > 1}"
    end
    "#{gem_count} (#{archive_count})"
  end

  def specifications
    gems.map do |gem|
      Dir.chdir(directory(gem)) do
        Gem::Specification.load(File.join(directory(gem), "#{gem}.gemspec")) || raise("Cannot load #{gem}.gemspec")
      end
    end
  end

  # Whether Release Please may open release PRs for this unit.
  def enabled? = config.fetch("packages").key?(path)

  def released? = version != UNRELEASED && manifest == { path => version }

  # The lowest version of each other unit's gem that this unit's gems install.
  def needs
    specifications.flat_map do |spec|
      spec.runtime_dependencies.filter_map do |dependency|
        unit = ReleaseUnit.owning(dependency.name, root)
        need(spec.name, unit.name, dependency) if unit && unit.name != name
      end
    end
  end

  # Installation guides name the internal `~> M.m.0` requirement, which changes
  # only on a minor (breaking) release. Versions and changelog need nothing else.
  def prepared_files
    guides.to_h { |file| [file, prepared_guide(read(file))] }
  end

  # Pure text transformation, so callers can prepare guides read from a tree
  # they must not execute.
  def prepared_guide(content)
    content.gsub(/((?:#{Regexp.union(gems).source})["`, ]+)~> 0\.\d+\.\d+/, "\\1#{requirement}")
  end

  def check!
    check_versions!
    check_needs!
    check_configuration!
    check_manifest!
    prepared_files.each do |file, expected|
      raise "Stale release preparation: #{file}; run mise run release:prepare" unless read(file) == expected
    end
    self
  end

  # Whether `candidate_tag` may build and publish this checkout.
  def check_release!(candidate_tag) # rubocop:disable Metrics/AbcSize
    raise "Releases of #{name} are off: #{config_file} lists no package" unless enabled?
    raise "Tag #{candidate_tag} does not match release unit #{name} at #{tag}" unless candidate_tag == tag
    raise "#{name} #{version} is the unreleased placeholder, not a release" if version == UNRELEASED
    raise "#{manifest_file} does not record #{name} #{version}" unless released?

    check!
  end

  def prepare!
    check_versions!
    prepared_files.each do |file, expected|
      File.write(File.join(root, file), expected) unless read(file) == expected
    end
    check!
  end

  private

  def config = JSON.parse(read(config_file))

  def manifest = JSON.parse(read(manifest_file))

  # Release Please resolves changelogs and extra files from the package path.
  def in_path(file) = path == "." ? file : File.join(path, file)

  def need(package, unit, dependency)
    requirement = dependency.requirement.to_s
    floor = requirement[/\A~> (0\.\d+\.\d+)\z/, 1]
    raise "#{package} must need #{dependency.name} as one ~> 0.x.y, not #{requirement}" unless floor

    Need.new(package: package, name: dependency.name, unit: unit, requirement: dependency.requirement,
             floor: Gem::Version.new(floor))
  end

  def check_versions! # rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity
    specifications.each do |spec|
      raise "Version mismatch: #{spec.name} #{spec.version}, expected #{version}" unless spec.version.to_s == version
      raise "Push host changed: #{spec.name}" unless spec.metadata["allowed_push_host"] == "https://rubygems.org"
      raise "MFA requirement lost: #{spec.name}" unless spec.metadata["rubygems_mfa_required"] == "true"

      spec.runtime_dependencies.select { |dep| gems.include?(dep.name) }.each do |dependency|
        next if dependency.requirement.to_s == requirement

        raise "Local dependency policy changed: #{spec.name} -> #{dependency} (expected #{requirement})"
      end
    end
  end

  # Offline: the publisher checks that the floor is on RubyGems.org.
  def check_needs!
    needs.each do |need|
      unit = ReleaseUnit.named(need.unit, root)
      label = "#{need.package} needs #{need.name} #{need.floor}"
      raise "#{label}, but #{need.unit} has no release" unless unit.released?
      raise "#{label}, newer than #{unit.version} in this checkout" if need.floor > Gem::Version.new(unit.version)
    end
  end

  def check_configuration! # rubocop:disable Metrics/AbcSize
    packages = config.fetch("packages")
    unless packages.keys == [path] || (packages.empty? && @definition[:optional])
      raise "Expected #{path} as the only package in #{config_file}"
    end

    settings = effective_settings
    expected = @definition.fetch(:settings)
    expected = expected.merge("component" => name) if enabled?
    raise "Release configuration changed: #{config_file}" unless settings.slice(*expected.keys, *LABELS) == expected
    raise "Permanent release-as override is forbidden" if settings.key?("release-as")

    check_version_updaters!(settings)
  end

  # A package entry overrides the options beside "packages", except for labels.
  def effective_settings
    config.except("packages").merge(config.fetch("packages").fetch(path, {}).except(*LABELS))
  end

  def check_version_updaters!(settings)
    owners = version_files - [settings["version-file"]]
    listed = settings.fetch("extra-files").map { |file| in_path(file) }
    raise "Incomplete version updater inventory" unless listed.sort == owners.sort

    owners.each do |file|
      raise "Missing version annotation: #{file}" unless read(file).include?("x-release-please-version")
    end
  end

  def check_manifest!
    return if released? || (manifest.empty? && version == UNRELEASED)

    raise "Release manifest does not match candidate #{version}: #{manifest_file}"
  end
end

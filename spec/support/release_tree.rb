# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../../scripts/release_unit"

# A copy of the files the release tooling reads, so a spec can change versions,
# configuration and gemspecs, and run scripts/release.rb on the result.
class ReleaseTree
  SOURCE = File.expand_path("../..", __dir__)
  ENGINE = "connectrpc-http2"
  # The documented edit that turns the engine's releases on.
  SWITCH = [%("packages": {}), %("packages": { "gems/#{ENGINE}": { "component": "#{ENGINE}" } })].freeze

  def self.files
    units = ReleaseUnit.all(SOURCE).flat_map do |unit|
      gemspecs = unit.gems.map { |gem| gem == "connectrpc" ? "#{gem}.gemspec" : "gems/#{gem}/#{gem}.gemspec" }
      [*gemspecs, *unit.version_files, *unit.guides, unit.config_file, unit.manifest_file]
    end
    tooling = ["scripts/release*.rb", "scripts/package_build.rb", "typecheck/archive.rb",
               "gems/connectrpc-hyper/scripts/platforms.rb", "LICENSE", "gems/#{ENGINE}/{lib,sig}/**/*",
               "gems/#{ENGINE}/LICENSE"]
    units | Dir.glob(tooling, base: SOURCE).select { |file| File.file?(File.join(SOURCE, file)) }
  end

  def self.capture
    Dir.mktmpdir("connectrpc-release-spec-") do |root|
      files.each do |file|
        FileUtils.mkdir_p(File.dirname(File.join(root, file)))
        FileUtils.cp(File.join(SOURCE, file), File.join(root, file))
      end
      yield new(root)
    end
  end

  # The same with the engine never released and its releases off, whatever the
  # checkout's state, so these specs also pass after the switch, a release and a
  # dependency on the engine.
  def self.unreleased
    capture do |tree|
      tree.reset_engine
      yield tree
    end
  end

  attr_reader :root

  def initialize(root)
    @root = root
  end

  def unit(name) = ReleaseUnit.named(name, root)

  def engine = unit(ENGINE)

  def edit(file)
    path = File.join(root, file)
    File.write(path, yield(File.read(path)))
    # RubyGems caches each loaded gemspec for the process.
    Gem::Specification.send(:clear_load_cache)
  end

  # The version files and manifest of a Release Please PR. This stands in for its
  # input to our tooling; the real pinned updater is probed separately.
  def propose(name, version)
    unit(name).version_files.each do |file|
      edit(file) { |content| content.sub(/(VERSION = ")[^"]+/, "\\1#{version}") }
    end
    record(name, version)
  end

  # A merged release PR, with its installation guides prepared.
  def release(name, version)
    propose(name, version)
    unit(name).prepared_files.each { |file, text| File.write(File.join(root, file), text) }
  end

  def record(name, version)
    unit = unit(name)
    File.write(File.join(root, unit.manifest_file), JSON.generate(version ? { unit.path => version } : {}))
  end

  def enable_engine
    edit(engine.config_file) { |text| text.sub(*SWITCH) }
    raise "The documented switch does not apply" unless engine.enabled?
  end

  def reset_engine
    edit(engine.config_file) { |text| text.sub(*SWITCH.reverse) }
    raise "The documented switch cannot be reverted" if engine.enabled?

    unit("connectrpc").gems.each { |gem| drop_engine(gem) }
    release(ENGINE, ReleaseUnit::UNRELEASED)
    record(ENGINE, nil)
  end

  def gemspec(gem) = gem == "connectrpc" ? "#{gem}.gemspec" : "gems/#{gem}/#{gem}.gemspec"

  # However the gemspec declares it.
  def drop_engine(gem)
    append(gemspec(gem), "spec.dependencies.reject! { |dependency| dependency.name == #{ENGINE.dump} }")
  end

  # Declares a dependency of connectrpc-async on the engine.
  def need_engine(*requirements)
    append(gemspec("connectrpc-async"), "spec.add_dependency #{[ENGINE, *requirements].map(&:dump).join(', ')}")
  end

  # Adds a last line to a gemspec's block.
  def append(gemspec, line)
    edit(gemspec) { |text| text.sub(/^end\n\z/) { "  #{line}\nend\n" } }
  end

  # Runs scripts/release.rb from the tree, or another copy of the script.
  def script(*, environment: {}, path: File.join(root, "scripts/release.rb"))
    cleared = ENV.keys.grep(/\A(?:GITHUB|RELEASE|GH)_/).to_h { |name| [name, nil] }
    Open3.capture3(cleared.merge(environment), RbConfig.ruby, path, *, chdir: root)
  end
end

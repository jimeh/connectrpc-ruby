# frozen_string_literal: true

require "digest"
require "fileutils"
require "rubygems/package"
require "stringio"
require "tmpdir"
require_relative "../scripts/release_compatibility"

# Two units of tiny gems: fixture-app uses fixture-base of its own unit and
# fixture-engine, which the other unit publishes.
module ReleaseCompatibilityFixtures
  DEFINITIONS = {
    "app" => { gems: %w[fixture-base fixture-app] }, "engine" => { gems: %w[fixture-engine] }
  }.freeze

  def self.write(root, name, code, dependencies)
    directory = File.join(root, "gems", name)
    library = "lib/#{name.tr('-', '/')}.rb"
    FileUtils.mkdir_p(File.dirname(File.join(directory, library)))
    File.write(File.join(directory, library), code)
    File.write(File.join(directory, "Gemfile"), %(gem "a-tool", "1.2.3"\n))
    File.write(File.join(directory, "#{name}.gemspec"), specification(name, "0.5.0", [library], dependencies).to_ruby)
  end

  def self.specification(name, version, files, dependencies = {})
    Gem::Specification.new(name, version) do |spec|
      spec.summary = "Fixture"
      spec.authors = ["Fixture"]
      spec.files = files
      dependencies.each { |dependency, requirement| spec.add_dependency dependency, requirement }
    end
  end

  # RubyGems.org with one fixture-engine archive per published version.
  class Registry
    attr_reader :fetched

    def initialize(published, altered: nil)
      @published = published
      @altered = altered
      @fetched = []
    end

    def versions(name)
      raise "Unexpected gem #{name}" unless name == "fixture-engine"

      @published.map do |version|
        { "number" => version, "platform" => "ruby", "sha" => Dir.mktmpdir { |dir| sha256(version, dir) } }
      end
    end

    def fetch(_name, version, directory)
      @fetched << version.to_s
      archive(version.to_s, directory, @altered == version.to_s ? "# altered\n" : "")
    end

    private

    def sha256(version, directory) = Digest::SHA256.file(archive(version, directory)).hexdigest

    def archive(version, directory, extra = "")
      path = File.join(directory, "fixture-engine-#{version}.gem")
      Dir.mktmpdir do |source|
        FileUtils.mkdir_p(File.join(source, "lib/fixture"))
        File.write(File.join(source, "lib/fixture/engine.rb"), "FIXTURE_ENGINE = #{version.dump}\n#{extra}")
        spec = ReleaseCompatibilityFixtures.specification("fixture-engine", version, ["lib/fixture/engine.rb"])
        Dir.chdir(source) { Gem::Package.build(spec, true, false, path) }
      end
      path
    end
  end

  # The fixtures have no third-party gems to resolve.
  Resolution = Struct.new(:directory, :ours, :tools) do
    def archives = []
  end
end

RSpec.describe ReleaseCompatibility do
  let(:log) { StringIO.new }

  around do |example|
    Dir.mktmpdir("connectrpc-compatibility-spec-") do |root|
      @root = root
      Gem::DefaultUserInteraction.use_ui(Gem::SilentUI.new) { example.run }
    end
  end

  before { stub_const("ReleaseUnit::DEFINITIONS", ReleaseCompatibilityFixtures::DEFINITIONS) }

  def write_gems(requirement: "~> 0.1.1", code: %(require "fixture/base"\nrequire "fixture/engine"\n))
    needs = { "fixture-base" => "~> 0.5.0", "fixture-engine" => requirement }.compact
    ReleaseCompatibilityFixtures.write(@root, "fixture-base", "FIXTURE_BASE = true\n", {})
    ReleaseCompatibilityFixtures.write(@root, "fixture-app", code, needs)
    File.write(File.join(@root, "smoke.rb"), <<~RUBY)
      require "fixture/app"
      File.write(ENV.fetch("SMOKES"), "\#{FIXTURE_ENGINE} with \#{ENV.fetch('TOOLS')}\\n", mode: "a") if FIXTURE_BASE
      abort "smoke failed" if FIXTURE_ENGINE == #{@broken.inspect}
    RUBY
  end

  def check(registry, proof: "", smokes: nil)
    smoke = described_class::Smoke.new(
      script: "smoke.rb", files: { "smoke.rb" => "smoke.rb" }, tools: ["a-tool"], proof: proof,
      environment: ->(resolution) { { "SMOKES" => File.join(@root, "smokes"), "TOOLS" => resolution.tools.to_s } }
    )
    described_class.new(unit: ReleaseUnit.named("app", @root), registry: registry,
                        resolution: ReleaseCompatibilityFixtures::Resolution,
                        smokes: smokes || { "fixture-app" => smoke }, log: log).check!
  end

  def registry(*published, **) = ReleaseCompatibilityFixtures::Registry.new(published, **)

  def smoked = File.readlines(File.join(@root, "smokes")).map { |line| line.split.first }

  it "runs the installed package against the lowest and the newest published version its requirement admits" do
    write_gems
    published = registry("0.1.0", "0.1.10", "0.1.1", "0.1.2", "0.1.11.pre", "0.2.0")
    check(published)

    expect(published.fetched).to eq(%w[0.1.1 0.1.10])
    pins = { "a-tool" => "1.2.3" }
    expect(File.read(File.join(@root, "smokes"))).to eq("0.1.1 with #{pins}\n0.1.10 with #{pins}\n")
    expect(log.string.lines.size).to eq(2)
  end

  it "runs once when only the lowest version is published" do
    write_gems
    check(registry("0.1.0", "0.1.1"))
    expect(smoked).to eq(["0.1.1"])
  end

  it "has nothing to check when no gem needs another unit" do
    write_gems(requirement: nil)
    check(registry)
    expect(log.string).to eq("No app gem needs a gem of another release unit; nothing to check\n")
  end

  it "fails when the smoke fails on either version" do
    { "0.1.1" => ["0.1.1"], "0.1.2" => %w[0.1.1 0.1.2] }.each do |broken, tried|
      FileUtils.rm_f(File.join(@root, "smokes"))
      @broken = broken
      write_gems
      expect do
        expect { check(registry("0.1.1", "0.1.2")) }
          .to raise_error("fixture-app does not work with the published fixture-engine #{broken}")
      end.to output(/smoke failed/).to_stderr_from_any_process
      expect(smoked).to eq(tried)
    end
  end

  it "fails when the package does not use the dependency it installs" do
    {
      ["FIXTURE_BASE = FIXTURE_ENGINE = true\n", ""] => /loaded none of its code/,
      [%(require "fixture/base"\nrequire "fixture/engine"\n), %(abort "fell back")] => /fell back/
    }.each do |(code, proof), message|
      write_gems(code: code)
      expect do
        expect { check(registry("0.1.1"), proof: proof) }.to raise_error(/does not work with the published/)
      end.to output(message).to_stderr_from_any_process
    end
  end

  it "installs nothing when a version is unpublished, its bytes differ or the package has no smoke" do
    write_gems
    expect { check(registry("0.1.0", "0.1.2")) }
      .to raise_error("fixture-app needs fixture-engine 0.1.1, which is not on RubyGems.org; publish engine first")
    expect { check(registry("0.1.1", altered: "0.1.1")) }
      .to raise_error("fixture-engine-0.1.1.gem differs from the SHA256 RubyGems.org lists")
    expect { check(registry("0.1.1"), smokes: {}) }.to raise_error("No compatibility smoke covers fixture-app")
    expect(File.exist?(File.join(@root, "smokes"))).to be(false)
  end
end

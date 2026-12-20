# frozen_string_literal: true

require "json"
require "tmpdir"
require_relative "support/release_tree"

RSpec.describe ReleaseUnit do
  let(:engine_name) { "connectrpc-http2" }

  # A tree whose engine releases are on and stand at a version.
  def released_engine(version = "0.1.0")
    ReleaseTree.unreleased do |tree|
      tree.enable_engine
      tree.release(engine_name, version)
      yield tree
    end
  end

  def rewrite(tree, file, &)
    tree.edit(file) { |text| JSON.generate(JSON.parse(text).tap(&)) }
  end

  it "accepts every unit of this checkout, so that release:check gates them all" do
    units = described_class.all
    units.each { |unit| expect(unit.check!).to equal(unit) }
    expect(units.map(&:name)).to eq(["connectrpc", engine_name])
    expect(units.flat_map(&:gems)).to match_array(units.flat_map(&:gems).uniq)
    expect(units.map(&:latest?)).to eq([true, false])
    expect(units.map(&:changelog)).to eq(["CHANGELOG.md", "gems/connectrpc-http2/CHANGELOG.md"])
  end

  it "finds the one unit that owns a tag or a gem" do
    { "v0.5.8" => "connectrpc", "connectrpc-http2-v0.1.0" => engine_name }.each do |tag, name|
      expect(described_class.for_tag(tag).name).to eq(name)
    end
    ["", "v0.5", "v0.5.8-rc.1", "v0.5.8\n", "0.5.8", "connectrpc-v0.5.8", "connectrpc-http2/v0.1.0",
     "xconnectrpc-http2-v0.1.0"].each do |tag|
      expect { described_class.for_tag(tag) }.to raise_error(/No release unit owns the tag/), tag.inspect
    end
    expect(%w[connectrpc-hyper connectrpc-http2].map { |gem| described_class.owning(gem).name })
      .to eq(["connectrpc", engine_name])
    expect(described_class.owning("async-http")).to be_nil
    expect { described_class.named("connectrpc-rack") }.to raise_error(/Unknown release unit/)
  end

  describe "the engine's release switch" do
    # [switched on, VERSION, manifest version, the guard that refuses the tag]
    {
      "off, as committed" => [false, nil, nil, /Releases of connectrpc-http2 are off/],
      "off with a version" => [false, "0.1.0", "0.1.0", /Releases of connectrpc-http2 are off/],
      "on and never released" => [true, nil, nil, /unreleased placeholder/],
      "on with a recorded 0.0.0" => [true, nil, "0.0.0", /unreleased placeholder/],
      "on with an unrecorded version" => [true, "0.1.0", nil, /does not record connectrpc-http2 0.1.0/],
      "on with another recorded version" => [true, "0.1.1", "0.1.0", /does not record connectrpc-http2 0.1.1/]
    }.each do |label, (enabled, version, recorded, failure)|
      it "refuses to release the engine while it is #{label}, in release:tag and release:build" do
        ReleaseTree.unreleased do |tree|
          tree.enable_engine if enabled
          tree.release(engine_name, version) if version
          tree.record(engine_name, recorded)
          expect { tree.engine.check_release!(tree.engine.tag) }.to raise_error(failure)

          %w[tag build].each do |command|
            _stdout, stderr, status = tree.script(command, environment: { "RELEASE_TAG" => tree.engine.tag })
            expect(status.success?).to be(false), command
            expect(stderr).to match(failure), command
          end
        end
      end
    end

    it "is on after the documented edit, and releases once Release Please has versioned the engine" do
      ReleaseTree.unreleased do |tree|
        tree.enable_engine
        expect(tree.engine.check!).to be_enabled
        tree.release(engine_name, "0.1.0")
        output = File.join(tree.root, "output")
        stdout, stderr, status = tree.script("tag", environment: { "RELEASE_TAG" => "connectrpc-http2-v0.1.0",
                                                                   "GITHUB_OUTPUT" => output })
        expect(status.success?).to be(true), stderr
        expect(stdout).to include("connectrpc-http2 0.1.0: 1 gem (1 archive)")
        expect(File.read(output)).to eq("unit=connectrpc-http2\n")
        # The train at the same commit keeps its own tag.
        expect(tree.unit("connectrpc").check_release!(tree.unit("connectrpc").tag)).to be_a(described_class)
      end
    end

    it "cannot be turned off for the train" do
      ReleaseTree.unreleased do |tree|
        train = tree.unit("connectrpc")
        rewrite(tree, train.config_file) { |config| config["packages"] = {} }
        expect { train.check! }.to raise_error(/Expected \. as the only package/)
        expect { train.check_release!(train.tag) }.to raise_error(/Releases of connectrpc are off/)
      end
    end
  end

  it "refuses another unit's tag, and another version's" do
    released_engine do |tree|
      train = tree.unit("connectrpc")
      { train => tree.engine.tag, tree.engine => train.tag }.each do |unit, tag|
        expect { unit.check_release!(tag) }.to raise_error(/Tag #{tag} does not match release unit #{unit.name} at/)
      end
      expect { tree.engine.check_release!("connectrpc-http2-v0.1.1") }.to raise_error(/does not match/)
    end
  end

  it "takes the unit to build from RELEASE_TAG and refuses a contradicting argument" do
    released_engine do |tree|
      _stdout, stderr, status = tree.script("build", "connectrpc",
                                            environment: { "RELEASE_TAG" => "connectrpc-http2-v0.1.0" })
      expect(status.success?).to be(false)
      expect(stderr).to include("RELEASE_TAG connectrpc-http2-v0.1.0 belongs to connectrpc-http2")
      # Only the train has platform archives to ask for.
      { "connectrpc" => /needs RELEASE_HYPER_ARTIFACTS/, engine_name => /clean Git checkout|Ruby 3\.4\.12/ }
        .each do |name, failure|
        _stdout, stderr, = tree.script("build", environment: { "RELEASE_TAG" => tree.unit(name).tag })
        expect(stderr).to match(failure)
      end
    end
  end

  it "publishes only from the release workflow run of the tag itself" do
    ReleaseTree.unreleased do |tree|
      workflow = "o/r/.github/workflows/release.yml"
      hosted = { "GITHUB_ACTIONS" => "true", "GITHUB_REPOSITORY" => "o/r", "GITHUB_REF_NAME" => "v0.5.8",
                 "GITHUB_WORKFLOW_REF" => "#{workflow}@refs/tags/v0.5.8" }
      {
        "a local run" => {},
        "a branch named like a tag" => hosted.merge("GITHUB_WORKFLOW_REF" => "#{workflow}@refs/heads/v0.5.8"),
        "another tag's workflow" => hosted.merge("GITHUB_WORKFLOW_REF" => "#{workflow}@refs/tags/v0.5.9"),
        "another workflow" => hosted.merge("GITHUB_WORKFLOW_REF" => "o/r/.github/workflows/ci.yml@refs/tags/v0.5.8"),
        "another repository" => hosted.merge("GITHUB_REPOSITORY" => "x/y")
      }.each do |label, environment|
        _stdout, stderr, status = tree.script("publish", environment: environment)
        expect(status.success?).to be(false), label
        expect(stderr).to include("release:publish only runs in .github/workflows/release.yml on a release tag"), label
      end
      _stdout, stderr, = tree.script("publish", environment: hosted.transform_values { |v| v.sub("v0.5.8", "nightly") })
      expect(stderr).to include('No release unit owns the tag "nightly"')
    end
  end

  describe "the Release Please files" do
    train = ".github/release-please-config.json"
    engine = ".github/release-please-config.connectrpc-http2.json"
    package = ->(config) { config.fetch("packages").fetch(".") }
    {
      "a second package in the train's config" =>
        [train, ->(config) { config["packages"]["gems/connectrpc-http2"] = {} }, /Expected \. as the only package/],
      "another package in the engine's config" =>
        [engine, ->(config) { config["packages"] = { "." => {} } }, %r{Expected gems/connectrpc-http2 as the only}],
      "a train that engine commits release" =>
        [train, ->(config) { package[config].delete("exclude-paths") }, /Release configuration changed/],
      "a release that is not a draft" =>
        [train, ->(config) { package[config]["draft"] = false }, /Release configuration changed/],
      "the train's labels on the engine's PR" =>
        [engine, ->(config) { config.delete("label") }, /Release configuration changed/],
      "the engine's labels on the train's PR" =>
        [train, ->(config) { config["label"] = "autorelease: pending connectrpc-http2" }, /configuration changed/],
      "a tag separator nothing here parses" =>
        [engine, ->(config) { config["tag-separator"] = "/" }, /Release configuration changed/],
      "a permanent release-as" => [engine, ->(config) { config["release-as"] = "1.0.0" }, /release-as override/],
      "a version file that nothing updates" =>
        [engine, ->(config) { config["extra-files"] = [] }, /Incomplete version updater inventory/]
    }.each do |label, (file, change, failure)|
      it "rejects #{label}" do
        ReleaseTree.unreleased do |tree|
          rewrite(tree, file, &change)
          expect { described_class.all(tree.root).each(&:check!) }.to raise_error(failure)
        end
      end
    end

    it "rejects a package entry that overrides a checked setting, or names another component" do
      ReleaseTree.unreleased do |tree|
        tree.enable_engine
        path = tree.engine.path
        [{ "draft" => false }, { "component" => "engine" }, { "component" => nil }].each do |override|
          rewrite(tree, engine) { |config| config["packages"][path] = { "component" => engine_name, **override } }
          expect { tree.engine.check! }.to raise_error(/Release configuration changed/), override.inspect
        end
      end
    end

    it "rejects labels in a package entry, where Release Please ignores them" do
      ReleaseTree.unreleased do |tree|
        rewrite(tree, engine) do |config|
          labels = described_class::LABELS.to_h { |label| [label, config.delete(label)] }
          config["packages"] = { tree.engine.path => { "component" => engine_name, **labels } }
        end
        expect { tree.engine.check! }.to raise_error(/Release configuration changed/)
      end
    end

    it "rejects a version line that Release Please cannot find" do
      ReleaseTree.unreleased do |tree|
        tree.edit(tree.engine.version_files.first) { |text| text.sub(" # x-release-please-version", "") }
        expect { tree.engine.check! }.to raise_error(/Missing version annotation/)
      end
    end

    it "accepts an empty manifest only at 0.0.0, and never a recorded 0.0.0" do
      ReleaseTree.unreleased do |tree|
        expect(tree.engine.check!).to be_a(described_class)
        tree.record(engine_name, "0.0.0")
        expect { tree.engine.check! }.to raise_error(/Release manifest does not match candidate 0.0.0/)
        tree.record("connectrpc", nil)
        expect { tree.unit("connectrpc").check! }.to raise_error(/Release manifest does not match candidate/)
      end
    end
  end

  describe "a dependency on another unit's gem" do
    it "is accepted as one patch range whose floor has been released" do
      released_engine("0.1.3") do |tree|
        tree.need_engine("~> 0.1.2")
        train = tree.unit("connectrpc")
        expect(train.check!.needs.map { |need| [need.package, need.name, need.unit, need.floor.to_s] })
          .to eq([["connectrpc-async", engine_name, engine_name, "0.1.2"]])
        expect(tree.engine.needs).to be_empty
      end
    end

    # Turning releases off again must not block the train: what it needs is published.
    it "is accepted while the released unit's releases are off" do
      ReleaseTree.unreleased do |tree|
        tree.release(engine_name, "0.1.0")
        tree.need_engine("~> 0.1.0")
        expect(tree.engine).not_to be_enabled
        train = tree.unit("connectrpc")
        expect(train.check_release!(train.tag).needs.size).to eq(1)
      end
    end

    [["~> 0.1"], [">= 0.1.0"], ["= 0.1.0"], ["~> 0.1.0", "!= 0.1.1"], ["~> 0.1.0.pre"], ["~> 1.0.0"], []]
      .each do |requirement|
      it "is rejected as #{requirement.inspect}" do
        released_engine do |tree|
          tree.need_engine(*requirement)
          expect { tree.unit("connectrpc").check! }
            .to raise_error(/connectrpc-async must need connectrpc-http2 as one ~> 0.x.y/)
        end
      end
    end

    {
      "was never released" => [->(_tree) {}, /needs connectrpc-http2 0.1.0, but .* has no release/],
      "is older than the floor in this checkout" => [lambda do |tree|
        tree.enable_engine
        tree.release("connectrpc-http2", "0.0.9")
      end, /needs connectrpc-http2 0.1.0, newer than 0.0.9 in this checkout/]
    }.each do |label, (prepare, failure)|
      it "is rejected when that unit #{label}" do
        ReleaseTree.unreleased do |tree|
          prepare.call(tree)
          tree.need_engine("~> 0.1.0")
          expect { tree.unit("connectrpc").check! }.to raise_error(failure)
        end
      end
    end
  end

  it "prepares each unit's guides for its own gems only" do
    released_engine("0.2.0") do |tree|
      quote = "gem \"connectrpc-http2\", \"~> 0.1.2\"\ngem \"connectrpc-rack\", \"~> 0.1.2\"\n`connectrpc ~> 0.1.2`\n"
      train = tree.unit("connectrpc")
      expect(tree.engine.prepared_guide(quote)).to eq(quote.sub("0.1.2", "0.2.0"))
      expect(train.prepared_guide(quote).scan(/~> \S+\d/)).to eq(["~> 0.1.2", train.requirement, train.requirement])

      tree.edit("gems/connectrpc-http2/README.md") { |text| text + quote.lines.first }
      expect { tree.engine.check! }.to raise_error(/Stale release preparation/)
      expect(tree.engine.prepare!.read("gems/connectrpc-http2/README.md")).to end_with("\"~> 0.2.0\"\n")
    end
  end

  it "keeps the candidates of two units apart at the same version and commit" do
    ReleaseTree.unreleased do |tree|
      train = tree.unit("connectrpc")
      tree.release(engine_name, train.version)
      directories = [train, tree.engine].map { |unit| unit.candidate_directory("abc123") }
      expect(directories.map { |directory| directory.delete_prefix("#{tree.root}/vendor/release/") })
        .to eq(["connectrpc/#{train.version}/abc123", "connectrpc-http2/#{train.version}/abc123"])
    end
  end
end

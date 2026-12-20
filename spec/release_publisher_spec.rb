# frozen_string_literal: true

require "digest"
require "json"
require "tmpdir"
require_relative "../scripts/release_publisher"
require_relative "../scripts/release_train"
require_relative "../gems/connectrpc-hyper/scripts/platforms"
require_relative "support/release_tree"

module ReleasePublisherFakes
  # GitHub, RubyGems.org and Sigstore are external boundaries. The fakes record
  # one shared event log so ordering across them is observable.
  class FakeGitHub
    attr_reader :release_record, :latest

    def initialize(events, draft:, assets:)
      @events = events
      @release_record = ReleasePublisher::Release.new(id: 1, tag: nil, draft: draft, assets: assets.dup)
    end

    def release(tag)
      @events << [:lookup, tag]
      @release_record.tag = tag
      @release_record
    end

    def asset_sha256(release, file)
      Digest::SHA256.hexdigest(release.assets.fetch(file))
    end

    def upload(release, path)
      @events << [:upload, File.basename(path)]
      release.assets[File.basename(path)] = File.binread(path)
    end

    def publish(release, latest:)
      @latest = latest
      @events << [:publish, release.id]
      release.draft = false
    end
  end

  # published maps archive files to SHA256; versions serves them as
  # RubyGems.org version rows. listed holds the rows of other units' gems.
  class FakeRegistry
    attr_reader :lookups

    def initialize(events, published, foreign: [], unit: ReleaseTrain.new, listed: {})
      @events = events
      @published = published
      @foreign = foreign
      @lookups = []
      @listed = listed
      @version = unit.version
      @archives = unit.archives.to_h { |archive| [archive.file, archive] }
    end

    def versions(name)
      @lookups << name
      rows = @listed[name]
      return rows.respond_to?(:call) ? rows.call : rows if rows

      @published.filter_map do |file, sha|
        archive = @archives.fetch(file)
        next unless archive.name == name

        { "number" => @version, "platform" => archive.platform, "sha" => sha }
      end
    end

    def claimable?(name) = ownership(name) != :foreign

    def ownership(name)
      return :foreign if @foreign.include?(name)

      @listed.key?(name) ? :ours : :missing
    end

    def push(path, attestation)
      @events << [:push, File.basename(path), File.basename(attestation)]
      @published[File.basename(path)] = Digest::SHA256.file(path).hexdigest
    end
  end

  class FakeSigner
    def initialize(events)
      @events = events
    end

    def sign(path)
      @events << [:sign, File.basename(path)]
      "#{path}.sigstore.json"
    end
  end

  # Net::HTTP is the network boundary; requests are captured per host.
  class FakeHTTP
    def initialize(host, requests, responses)
      @host = host
      @requests = requests
      @responses = responses
    end

    def request(request)
      @requests << [@host, request]
      @responses.fetch([@host, request.path]).call
    end
  end
end

RSpec.describe ReleasePublisher do
  attr_reader :train

  let(:version) { train.version }
  let(:events) { [] }
  let(:files) { train.archives.map(&:file) }
  let(:hyper_platform_files) { HyperPlatforms::NATIVE.map { |platform| "connectrpc-hyper-#{version}-#{platform}.gem" } }

  around do |example|
    ReleaseTree.unreleased do |tree|
      @train = tree.unit("connectrpc")
      @candidate = File.join(tree.root, "candidate")
      example.run
    end
  end

  before { write_candidate(train, @candidate) }

  def write_candidate(unit, directory, **overrides)
    FileUtils.mkdir_p(directory)
    artifacts = unit.archives.map do |archive|
      File.binwrite(File.join(directory, archive.file), "archive #{archive.file}")
      { "file" => archive.file, "platform" => archive.platform,
        "sha256" => Digest::SHA256.hexdigest("archive #{archive.file}") }
    end
    record = { "unit" => unit.name, "version" => unit.version, "revision" => "abc123", "artifacts" => artifacts,
               **overrides }
    File.write(File.join(directory, "candidate.json"), "#{JSON.generate(record)}\n")
  end

  def bytes(file)
    File.binread(File.join(@candidate, file))
  end

  def sha(file)
    Digest::SHA256.hexdigest(bytes(file))
  end

  def publisher(github, registry: ReleasePublisherFakes::FakeRegistry.new(events, {}), tag: "v#{version}")
    described_class.new(unit: train, candidate: @candidate, revision: "abc123", tag: tag, github: github,
                        registry: registry, signer: ReleasePublisherFakes::FakeSigner.new(events), log: StringIO.new)
  end

  def pushed = events.select { |event| event.first == :push }.map { |event| event[1] }

  def candidate_record = JSON.parse(File.read(File.join(@candidate, "candidate.json")))

  it "uploads every asset, attests and pushes archives in dependency order, then publishes the release last" do
    github = ReleasePublisherFakes::FakeGitHub.new(events, draft: true, assets: {})
    publisher(github).publish!

    expect(events.first).to eq([:lookup, "v#{version}"])
    expect(events.select { |event| event.first == :upload }.map(&:last)).to match_array([*files, "candidate.json"])
    pushes = events.select { |event| event.first == :push }
    expect(pushes.map { |event| event[1] }).to eq(files)
    expect(files.size).to eq(20)
    # Metrics sinks, the health service, Sentry and hyper depend only on core and publish after the original
    # seven packages; hyper's platform archives precede its source gem, which is last.
    expect(files.drop(7).first(4)).to eq(%W[connectrpc-prometheus-#{version}.gem connectrpc-yabeda-#{version}.gem
                                            connectrpc-health-#{version}.gem connectrpc-sentry-#{version}.gem])
    expect(files.last(9)).to eq([*hyper_platform_files, "connectrpc-hyper-#{version}.gem"])
    expect(pushes.map(&:last)).to eq(files.map { |file| "#{file}.sigstore.json" })
    expect(events.index([:sign, files.first])).to be > events.rindex { |event| event.first == :upload }
    expect(events.last).to eq([:publish, 1])
    expect(github.latest).to be(true)
    expect(github.release_record.assets.transform_values { |content| Digest::SHA256.hexdigest(content) })
      .to eq([*files, "candidate.json"].to_h { |file| [file, sha(file)] })
  end

  it "resumes from retained assets and published gems without replacing either" do
    retained = ["candidate.json", files[0], files[1]].to_h { |file| [file, bytes(file)] }
    github = ReleasePublisherFakes::FakeGitHub.new(events, draft: true, assets: retained)
    registry = ReleasePublisherFakes::FakeRegistry.new(events, { files[0] => sha(files[0]), files[1] => sha(files[1]) })
    publisher(github, registry: registry).publish!

    expect(events.select { |event| event.first == :upload }.map(&:last)).to match_array(files.drop(2))
    expect(pushed).to eq(files.drop(2))
    expect(events.last).to eq([:publish, 1])
  end

  # A pushed platform archive freezes the candidate; the run continues with the
  # absent archives of the same gem name.
  it "resumes a partly published gem by archive, skipping only the archives already on RubyGems.org" do
    published = files.first(11).to_h { |file| [file, sha(file)] }
    published[hyper_platform_files[1]] = sha(hyper_platform_files[1])
    github = ReleasePublisherFakes::FakeGitHub.new(events, draft: true, assets: files.to_h { [it, bytes(it)] })
    registry = ReleasePublisherFakes::FakeRegistry.new(events, published)
    publisher(github, registry: registry).publish!

    expect(pushed).to eq([*(hyper_platform_files - [hyper_platform_files[1]]), "connectrpc-hyper-#{version}.gem"])
    expect(registry.lookups.tally).to eq(ReleaseTrain::NAMES.to_h { |name| [name, 1] })
    expect(events.last).to eq([:publish, 1])
  end

  it "stops before uploading, signing or pushing when only the last platform archive conflicts" do
    published = { files[0] => sha(files[0]), hyper_platform_files.last => "0" * 64 }
    github = ReleasePublisherFakes::FakeGitHub.new(events, draft: true, assets: {})
    registry = ReleasePublisherFakes::FakeRegistry.new(events, published)

    expect { publisher(github, registry: registry).publish! }
      .to raise_error(/#{Regexp.escape(hyper_platform_files.last)} on RubyGems.org differs/)
    expect(events).to eq([[:lookup, "v#{version}"]])
  end

  {
    "a duplicate record" => [->(record) { record["artifacts"] << record["artifacts"].last.dup },
                             /records an archive more than once/],
    "a missing platform record" => [->(record) { record["artifacts"].delete_at(12) },
                                    /Candidate artifact inventory differs/],
    "a source platform for a platform archive" => [->(record) { record["artifacts"][11]["platform"] = "ruby" },
                                                   /Candidate platform differs: .*-x86_64-linux.gem/]
  }.each do |label, (change, failure)|
    it "rejects a candidate with #{label} before contacting GitHub" do
      record = candidate_record
      change.call(record)
      File.write(File.join(@candidate, "candidate.json"), JSON.generate(record))
      github = ReleasePublisherFakes::FakeGitHub.new(events, draft: true, assets: {})
      expect { publisher(github).publish! }.to raise_error(failure)
      expect(events).to be_empty
    end
  end

  {
    "different bytes for a version" => [
      { published: { "connectrpc-async-#{ReleaseTrain.new.version}.gem" => "0" * 64 } },
      /connectrpc-async-.*\.gem on RubyGems.org differs/
    ],
    "other owners for a new gem name" => [{ published: {}, foreign: ["connectrpc-otel"] },
                                          /connectrpc-otel on RubyGems.org has other owners/],
    "other owners for identical bytes" => [{ published: :identical_rack, foreign: ["connectrpc-rack"] },
                                           /connectrpc-rack on RubyGems.org has other owners/]
  }.each do |label, (registry_state, failure)|
    it "stops before uploading or pushing anything when RubyGems.org has #{label}" do
      github = ReleasePublisherFakes::FakeGitHub.new(events, draft: true, assets: {})
      published = registry_state[:published]
      published = { files[1] => sha(files[1]) } if published == :identical_rack
      registry = ReleasePublisherFakes::FakeRegistry.new(events, published,
                                                         foreign: registry_state.fetch(:foreign, []))

      expect { publisher(github, registry: registry).publish! }.to raise_error(failure)
      expect(events).to eq([[:lookup, "v#{version}"]])
      expect(github.release_record.draft).to be(true)
    end
  end

  {
    "a retained asset with different bytes" => [
      { "connectrpc-#{ReleaseTrain.new.version}.gem" => "other" }, /asset connectrpc-.*differs from the candidate/
    ],
    "an unexpected asset" => [{ "notes.txt" => "x" }, /unexpected assets: notes.txt/]
  }.each do |label, (assets, failure)|
    it "refuses a draft with #{label} before uploading or pushing" do
      github = ReleasePublisherFakes::FakeGitHub.new(events, draft: true, assets: assets)
      expect { publisher(github).publish! }.to raise_error(failure)
      expect(events).to eq([[:lookup, "v#{version}"]])
    end
  end

  it "rejects a mismatched tag or a changed candidate before contacting GitHub" do
    github = ReleasePublisherFakes::FakeGitHub.new(events, draft: true, assets: {})
    expect { publisher(github, tag: "v9.9.9").publish! }.to raise_error(/Tag v9.9.9 does not match/)

    File.binwrite(File.join(@candidate, files[3]), "rebuilt")
    expect { publisher(github).publish! }.to raise_error(/Candidate hash differs: #{Regexp.escape(files[3])}/)
    expect(events).to be_empty
  end

  it "verifies an already published release without changing it and rejects an incomplete one" do
    assets = [*files, "candidate.json"].to_h { |file| [file, bytes(file)] }
    complete = files.to_h { |file| [file, sha(file)] }
    github = ReleasePublisherFakes::FakeGitHub.new(events, draft: false, assets: assets)
    publisher(github, registry: ReleasePublisherFakes::FakeRegistry.new(events, complete)).publish!
    expect(events).to eq([[:lookup, "v#{version}"]])

    incomplete = complete.except(files[6])
    expect { publisher(github, registry: ReleasePublisherFakes::FakeRegistry.new(events, incomplete)).publish! }
      .to raise_error(/no matching connectrpc-falcon-.*on RubyGems.org/)
    incomplete = complete.except(hyper_platform_files[4])
    expect { publisher(github, registry: ReleasePublisherFakes::FakeRegistry.new(events, incomplete)).publish! }
      .to raise_error(/no matching connectrpc-hyper-.*-arm64-darwin.gem on RubyGems.org/)
  end
end

RSpec.describe ReleasePublisher, "with two release units" do
  let(:events) { [] }
  let(:row) { { "number" => "0.1.0", "platform" => "ruby", "sha" => "a" * 64 } }
  let(:drafts) { Hash.new { |all, name| all[name] = github } }

  def github(draft: true, assets: {}) = ReleasePublisherFakes::FakeGitHub.new(events, draft: draft, assets: assets)

  def registry(unit, published = {}, **)
    ReleasePublisherFakes::FakeRegistry.new(events, published, unit: unit, **)
  end

  # A tree with the engine's releases on, at the train's version unless given.
  def units(version = ReleaseTrain.new.version)
    ReleaseTree.unreleased do |tree|
      tree.enable_engine
      tree.release(ReleaseTree::ENGINE, version) if version
      yield tree.unit("connectrpc"), tree.engine, tree
    end
  end

  def write_candidate(unit, **overrides)
    directory = unit.candidate_directory("abc123")
    FileUtils.mkdir_p(directory)
    artifacts = unit.archives.map do |archive|
      File.binwrite(File.join(directory, archive.file), archive.file)
      { "file" => archive.file, "platform" => archive.platform, "sha256" => Digest::SHA256.hexdigest(archive.file) }
    end
    record = { "unit" => unit.name, "version" => unit.version, "revision" => "abc123", "artifacts" => artifacts }
    File.write(File.join(directory, "candidate.json"), JSON.generate(record.merge(overrides.transform_keys(&:to_s))))
  end

  def publish(unit, github: drafts[unit.name], registry: registry(unit), tag: unit.tag)
    described_class.new(unit: unit, candidate: unit.candidate_directory("abc123"), revision: "abc123", tag: tag,
                        github: github, registry: registry, signer: ReleasePublisherFakes::FakeSigner.new(events),
                        log: StringIO.new).publish!
  end

  def names(event) = events.select { |entry| entry.first == event }.map { |entry| entry[1] }

  it "publishes the engine alone, and not as the latest release" do
    units("0.1.0") do |_train, engine|
      write_candidate(engine)
      publish(engine)

      archive = "connectrpc-http2-0.1.0.gem"
      expect(events).to eq([[:lookup, "connectrpc-http2-v0.1.0"], [:upload, archive], [:upload, "candidate.json"],
                            [:sign, archive], [:push, archive, "#{archive}.sigstore.json"], [:publish, 1]])
      expect(drafts["connectrpc-http2"].latest).to be(false)
    end
  end

  # Release Please can tag both units on one commit, and nothing orders the runs.
  it "publishes both units at one version and commit, in either order, each from its own candidate" do
    %i[itself reverse].each do |order|
      units do |*both, _tree|
        events.clear
        drafts.clear
        both.each { |unit| write_candidate(unit) }
        both.public_send(order).each { |unit| publish(unit) }

        expect(names(:push)).to eq(both.public_send(order).flat_map { |unit| unit.archives.map(&:file) })
        both.each do |unit|
          expect(drafts[unit.name].release_record).to have_attributes(
            draft: false, tag: unit.tag, assets: include("candidate.json", *unit.archives.map(&:file))
          )
          expect(drafts[unit.name].release_record.assets.size).to eq(unit.archives.size + 1)
        end
      end
    end
  end

  it "resumes a partly published unit without touching the other one's release" do
    units do |train, engine|
      [train, engine].each do |unit|
        write_candidate(unit)
        done, *rest = unit.archives.map(&:file)
        events.clear
        publish(unit, github: github(assets: { done => done }),
                      registry: registry(unit, { done => Digest::SHA256.hexdigest(done) }))
        expect(names(:upload)).to eq([*rest, "candidate.json"])
        expect(names(:push)).to eq(rest)
        expect(events.last).to eq([:publish, 1])
      end
    end
  end

  it "refuses the other unit's tag and any candidate but its own, before contacting GitHub" do
    units do |train, engine|
      [[train, engine], [engine, train]].each do |unit, other|
        write_candidate(unit)
        expect { publish(unit, tag: other.tag) }.to raise_error(/Tag #{other.tag} does not match release unit/)
        { unit: other.name, version: "0.0.1", revision: "def456" }.each do |field, value|
          write_candidate(unit, field => value)
          expect { publish(unit) }.to raise_error(/Candidate .* is not #{unit.name} #{unit.version} at abc123/)
        end
      end
      expect(events).to be_empty
    end
  end

  it "refuses an engine that has no release version, whatever its manifest says" do
    units(nil) do |_train, engine, tree|
      write_candidate(engine)
      [nil, "0.0.0"].each do |recorded|
        tree.record(engine.name, recorded)
        expect { publish(engine) }.to raise_error(/0.0.0 is the unreleased placeholder/)
      end
      tree.reset_engine
      expect { publish(engine) }.to raise_error(/Releases of connectrpc-http2 are off/)
      expect(events).to be_empty
    end
  end

  it "stops for a maintainer when another owner has the engine's name" do
    units("0.1.0") do |_train, engine|
      write_candidate(engine)
      expect { publish(engine, registry: registry(engine, foreign: ["connectrpc-http2"])) }
        .to raise_error(/connectrpc-http2 on RubyGems.org has other owners/)
      expect(names(:upload) + names(:push)).to be_empty
    end
  end

  describe "a train that needs the engine" do
    def needing_train
      units("0.1.0") do |train, _engine, tree|
        tree.need_engine("~> 0.1.0")
        write_candidate(train)
        yield train
      end
    end

    it "publishes once the version it needs is listed, and checks nothing again when already published" do
      needing_train do |train|
        publish(train, registry: registry(train, listed: { "connectrpc-http2" => [row] }))
        expect(names(:push)).to eq(train.archives.map(&:file))

        files = train.archives.map(&:file)
        assets = [*files, "candidate.json"].to_h do |file|
          [file, File.binread(File.join(train.candidate_directory("abc123"), file))]
        end
        published = registry(train, files.to_h { |file| [file, Digest::SHA256.hexdigest(file)] })
        publish(train, github: github(draft: false, assets: assets), registry: published)
        expect(published.lookups).not_to include("connectrpc-http2")
      end
    end

    first = /async needs connectrpc-http2 0\.1\.0, which is not on RubyGems\.org; publish connectrpc-http2 first/
    {
      "a missing gem" => [->(_row) { {} }, first],
      "another owner's gem" => [->(row) { { foreign: ["connectrpc-http2"], listed: { "connectrpc-http2" => [row] } } },
                                /connectrpc-http2 on RubyGems.org has other owners/],
      "another version only" => [->(row) { { listed: { "connectrpc-http2" => [row.merge("number" => "0.1.1")] } } },
                                 first],
      "another platform only" => [lambda do |row|
        { listed: { "connectrpc-http2" => [row.merge("platform" => "java")] } }
      end, first],
      "two rows for the version" => [->(row) { { listed: { "connectrpc-http2" => [row, row] } } }, /more than once/],
      "no SHA256" => [->(row) { { listed: { "connectrpc-http2" => [row.except("sha")] } } }, /without a SHA256/],
      "a failing API" => [->(_row) { { listed: { "connectrpc-http2" => -> { raise "HTTP 503" } } } }, /HTTP 503/]
    }.each do |label, (state, failure)|
      it "uploads and pushes nothing when RubyGems.org has #{label}" do
        needing_train do |train|
          expect { publish(train, registry: registry(train, **state.call(row))) }.to raise_error(failure)
          expect(events).to eq([[:lookup, train.tag]])
        end
      end
    end
  end
end

RSpec.describe ReleasePublisher::RubyGems do
  def http_response(klass, code, body)
    klass.new("1.1", code, "").tap do |response|
      response.instance_variable_set(:@body, body)
      response.instance_variable_set(:@read, true)
    end
  end

  let(:requests) { [] }
  let(:log) { StringIO.new }
  let(:environment) do
    { "ACTIONS_ID_TOKEN_REQUEST_URL" => "https://token.actions.example/idtoken?api-version=2.0",
      "ACTIONS_ID_TOKEN_REQUEST_TOKEN" => "request-token" }
  end
  let(:exchange_path) { "/api/v1/oidc/trusted_publisher/exchange_token" }

  def stub_http(responses)
    allow(Net::HTTP).to receive(:start) do |host, _port, use_ssl:, &block|
      raise "Plain HTTP to #{host}" unless use_ssl

      block.call(ReleasePublisherFakes::FakeHTTP.new(host, requests, responses))
    end
  end

  it "exchanges a GitHub OIDC token asserting the owner and gives the key only to gem push" do
    stub_http(
      ["token.actions.example", "/idtoken?api-version=2.0&audience=rubygems.org"] =>
        -> { http_response(Net::HTTPOK, "200", '{"value":"github-jwt"}') },
      ["rubygems.org", exchange_path] =>
        -> { http_response(Net::HTTPCreated, "201", '{"rubygems_api_key":"rubygems-key"}') }
    )
    allow(Open3).to receive(:capture2e).and_return(["Successfully registered gem", instance_double(Process::Status,
                                                                                                   success?: true)])

    described_class.new(owner: "jimeh", environment: environment, log: log).push("/c/a.gem", "/s/a.gem.sigstore.json")

    oidc, exchange = requests.map(&:last)
    expect(oidc["Authorization"]).to eq("Bearer request-token")
    expect(JSON.parse(exchange.body)).to eq("jwt" => "github-jwt", "owner" => "jimeh")
    expect(Open3).to have_received(:capture2e).with({ "GEM_HOST_API_KEY" => "rubygems-key" }, RbConfig.ruby, "-S",
                                                    "gem", "push", "/c/a.gem", "--attestation",
                                                    "/s/a.gem.sigstore.json")
    expect(log.string).to eq("::add-mask::rubygems-key\n")
  end

  it "does not push when the trusted publisher exchange fails" do
    stub_http(
      ["token.actions.example", "/idtoken?api-version=2.0&audience=rubygems.org"] =>
        -> { http_response(Net::HTTPOK, "200", '{"value":"github-jwt"}') },
      ["rubygems.org", exchange_path] => -> { http_response(Net::HTTPNotFound, "404", "no publisher") }
    )
    allow(Open3).to receive(:capture2e)

    expect { described_class.new(owner: "jimeh", environment: environment, log: log).push("/c/a.gem", "/s/a") }
      .to raise_error(/trusted publisher exchange failed: HTTP 404 no publisher/)
    expect(Open3).not_to have_received(:capture2e)
  end

  it "finds one archive's SHA256 by version and platform in one versions snapshot" do
    rows = [{ "number" => "0.3.0", "platform" => "ruby", "sha" => "a" * 64 },
            { "number" => "0.3.0", "platform" => "x86_64-linux", "sha" => "b" * 64 },
            { "number" => "0.2.0", "platform" => "x86_64-linux", "sha" => "c" * 64 },
            { "number" => "0.3.0", "platform" => "arm64-darwin", "sha" => nil }]
    stub_http(
      ["rubygems.org", "/api/v1/versions/connectrpc-hyper.json"] =>
        -> { http_response(Net::HTTPOK, "200", JSON.generate(rows)) },
      ["rubygems.org", "/api/v1/versions/missing.json"] => -> { http_response(Net::HTTPNotFound, "404", "") }
    )
    registry = described_class.new(owner: "jimeh", environment: environment, log: log)
    snapshot = registry.versions("connectrpc-hyper")
    select = lambda do |platform, entries = snapshot|
      described_class.select_sha(entries, "0.3.0", platform, "connectrpc-hyper")
    end

    expect(select.call("ruby")).to eq("a" * 64)
    expect(select.call("x86_64-linux")).to eq("b" * 64)
    expect(select.call("aarch64-linux")).to be_nil
    expect { select.call("arm64-darwin") }.to raise_error(/without a SHA256/)
    expect(registry.versions("missing")).to eq([])
    expect(described_class.select_sha([], "0.3.0", "ruby", "missing")).to be_nil
    expect { select.call("x86_64-linux", snapshot + [rows[1]]) }
      .to raise_error(/lists connectrpc-hyper 0.3.0 x86_64-linux more than once/)
  end

  it "treats a missing gem or one the owner already owns as claimable" do
    owners = '[{"handle":"someone"},{"handle":"JimEh"}]'
    stub_http(
      ["rubygems.org", "/api/v1/gems/new-gem/owners.json"] => -> { http_response(Net::HTTPNotFound, "404", "") },
      ["rubygems.org", "/api/v1/gems/ours/owners.json"] => -> { http_response(Net::HTTPOK, "200", owners) },
      ["rubygems.org", "/api/v1/gems/theirs/owners.json"] =>
        -> { http_response(Net::HTTPOK, "200", '[{"handle":"someone"}]') }
    )
    registry = described_class.new(owner: "jimeh", environment: environment, log: log)

    expect(%w[new-gem ours theirs].map { |name| registry.claimable?(name) }).to eq([true, true, false])
    expect(%w[new-gem ours theirs].map { |name| registry.ownership(name) }).to eq(%i[missing ours foreign])
  end
end

RSpec.describe ReleasePublisher::GitHub do
  it "publishes a draft as the latest release only when asked" do
    release = ReleasePublisher::Release.new(id: 9, tag: "v0.1.0", draft: true, assets: {})
    allow(Open3).to receive(:capture3).and_return(["", "", instance_double(Process::Status, success?: true)])
    [true, false].each do |latest|
      described_class.new(repository: "owner/repo").publish(release, latest: latest)
      expect(Open3).to have_received(:capture3)
        .with("gh", "api", "--method", "PATCH", "repos/owner/repo/releases/9", "-F", "draft=false",
              "-f", "make_latest=#{latest}", binmode: true)
    end
  end

  it "uses uploaded asset digests and rejects an interrupted upload without calling gh" do
    assets = { "a.gem" => { "id" => 1, "state" => "uploaded", "digest" => "sha256:#{'a' * 64}" },
               "b.gem" => { "id" => 2, "state" => "starter", "digest" => nil } }
    release = ReleasePublisher::Release.new(id: 9, tag: "v0.1.0", draft: true, assets: assets)
    github = described_class.new(repository: "owner/repo")
    allow(Open3).to receive(:capture3)

    expect(github.asset_sha256(release, "a.gem")).to eq("a" * 64)
    expect { github.asset_sha256(release, "b.gem") }.to raise_error(/b.gem is incomplete \(starter\)/)
    expect(Open3).not_to have_received(:capture3)
  end
end

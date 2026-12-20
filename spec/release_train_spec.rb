# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require "yaml"
require_relative "../scripts/release_train"
require_relative "../scripts/release_candidate"
require_relative "../gems/connectrpc-hyper/scripts/platforms"
require_relative "support/release_tree"

RSpec.describe ReleaseTrain do
  def captured_train
    ReleaseTree.capture { |tree| yield described_class.new(tree.root) }
  end

  def edit(train, file)
    File.write(File.join(train.root, file), yield(train.read(file)))
  end

  def propose_version(train, version)
    ReleaseTree.new(train.root).propose("connectrpc", version)
  end

  def next_version(train, bump = :patch)
    major, minor, patch = train.version.split(".").map(&:to_i)
    bump == :patch ? "#{major}.#{minor}.#{patch + 1}" : "#{major}.#{minor + 1}.0"
  end

  it "accepts the synchronized train and only allows an empty bootstrap at 0.1.0" do
    expect(described_class.new.check!).to be_a(described_class)
    captured_train do |train|
      manifest = JSON.parse(train.read(".github/.release-please-manifest.json"))
      expect(train.version).to eq("0.1.0") if manifest.empty?
      expect(train.check!).to equal(train)
    end
  end

  it "loads each static version file without loading optional runtime dependencies" do
    train = described_class.new
    files = described_class::VERSION_FILES.values.map { |file| File.join(train.root, file) }
    command = <<~RUBY
      require "json"
      ARGV.each { |file| require file }
      abort "Loaded optional dependency" if defined?(::Rack) || defined?(::Rails) || defined?(::Async) ||
                                            defined?(::Falcon) || defined?(::OpenTelemetry) ||
                                            defined?(::Prometheus) || defined?(::Yabeda) ||
                                            defined?(::Google::Protobuf) || defined?(::Sentry)
      puts JSON.generate([ConnectRPC::VERSION, ConnectRPC::Rack::VERSION, ConnectRPC::OnRails::VERSION,
                          ConnectRPC::Async::VERSION, ConnectRPC::Falcon::VERSION,
                          ConnectRPC::Testing::VERSION, ConnectRPC::OTel::VERSION,
                          ConnectRPC::Prometheus::VERSION, ConnectRPC::Yabeda::VERSION,
                          ConnectRPC::Health::VERSION, ConnectRPC::Sentry::VERSION,
                          ConnectRPC::Hyper::VERSION])
    RUBY
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-e", command, *files)
    expect(status.success?).to be(true), stderr
    expect(JSON.parse(stdout)).to eq(Array.new(12, train.version))
  end

  # connectrpc-hyper publishes after core with one archive per platform; the
  # candidate checks those archives and the publisher pushes them before the
  # gem's source archive.
  it "publishes connectrpc-hyper last, as its platform archives followed by its source gem" do
    train = described_class.new
    version = train.version
    expect(described_class::NAMES.last).to eq("connectrpc-hyper")
    expect(train.specifications.map(&:name)).to eq(described_class::NAMES)
    expect(described_class::PLATFORMS).to eq("connectrpc-hyper" => HyperPlatforms::NATIVE)
    extra_files = JSON.parse(train.read(".github/release-please-config.json")).dig("packages", ".", "extra-files")
    expect(extra_files).to include("gems/connectrpc-hyper/lib/connectrpc/hyper/version.rb")

    archives = train.archives
    expect(archives.size).to eq(20)
    expect(archives.first(11).map(&:file))
      .to eq(described_class::NAMES.first(11).map { |name| "#{name}-#{version}.gem" })
    hyper = HyperPlatforms::NATIVE.map do |platform|
      ["connectrpc-hyper", platform, "connectrpc-hyper-#{version}-#{platform}.gem"]
    end
    expect(archives.drop(11).map { |archive| [archive.name, archive.platform, archive.file] })
      .to eq([*hyper, ["connectrpc-hyper", "ruby", "connectrpc-hyper-#{version}.gem"]])
  end

  it "requires the connectrpc-hyper version file in the Release Please updater inventory" do
    captured_train do |train|
      edit(train, ".github/release-please-config.json") do |text|
        config = JSON.parse(text)
        config.dig("packages", ".", "extra-files").delete("gems/connectrpc-hyper/lib/connectrpc/hyper/version.rb")
        JSON.pretty_generate(config)
      end
      expect { train.check! }.to raise_error(/Incomplete version updater inventory/)
    end
  end

  it "holds connectrpc-hyper to the local dependency policy" do
    captured_train do |train|
      edit(train, "gems/connectrpc-hyper/connectrpc-hyper.gemspec") do |text|
        text.sub('spec.add_dependency "connectrpc", local_requirement',
                 "spec.add_dependency \"connectrpc\", \"~> #{next_version(train)}\"")
      end
      expect { train.check! }.to raise_error(/Local dependency policy changed: connectrpc-hyper/)
    end
  end

  def internal_requirements(train)
    train.specifications.flat_map(&:runtime_dependencies)
         .select { |dep| described_class::NAMES.include?(dep.name) }
         .map { |dep| dep.requirement.to_s }.uniq
  end

  it "accepts a patch release that changes only version files and the manifest" do
    captured_train do |train|
      version = next_version(train, :patch)
      guides = described_class::GUIDES.to_h { |file| [file, train.read(file)] }
      propose_version(train, version)
      expect(train.check!).to equal(train)
      expect(train.specifications.map { |spec| spec.version.to_s }.uniq).to eq([version])
      expect(internal_requirements(train)).to eq(["~> #{version.split('.').first(2).join('.')}.0"])
      expect(described_class::GUIDES.to_h { |file| [file, train.read(file)] }).to eq(guides)
    end
  end

  it "requires guide preparation for a minor release, then accepts it" do
    captured_train do |train|
      version = next_version(train, :minor)
      floor = "~> #{version.split('.').first(2).join('.')}.0"
      propose_version(train, version)
      expect { train.check! }.to raise_error(/Stale release preparation: .*run mise run release:prepare/)
      train.prepare!
      expect(train.check!).to equal(train)
      expect(internal_requirements(train)).to eq([floor])
      expect(train.read("README.md")).to include("gem \"connectrpc-rack\", \"#{floor}\"")
      snapshot = train.prepared_files
      train.prepare!
      expect(train.prepared_files).to eq(snapshot)
    end
  end

  it "refuses a non-empty candidate directory without replacing existing artifacts" do
    captured_train do |train|
      output = File.join(train.root, "candidate")
      FileUtils.mkdir_p(output)
      artifact = File.join(output, "old.gem")
      File.binwrite(artifact, "retained artifact")
      expect do
        ReleaseCandidate.new(train).build!(output: output, revision: "fixture", epoch: 1_800_000_000)
      end.to raise_error(/Candidate output must be missing or empty/)
      expect(Dir.children(output)).to eq(["old.gem"])
      expect(File.binread(artifact)).to eq("retained artifact")
    end
  end

  {
    "gems/connectrpc-falcon/lib/connectrpc/falcon/version.rb" => /Version mismatch: connectrpc-falcon/,
    "gems/connectrpc-otel/lib/connectrpc/otel/version.rb" => /Version mismatch: connectrpc-otel/,
    "gems/connectrpc-yabeda/lib/connectrpc/yabeda/version.rb" => /Version mismatch: connectrpc-yabeda/,
    "gems/connectrpc-sentry/lib/connectrpc/sentry/version.rb" => /Version mismatch: connectrpc-sentry/,
    "gems/connectrpc-hyper/lib/connectrpc/hyper/version.rb" => /Version mismatch: connectrpc-hyper/
  }.each do |file, failure|
    it "rejects a mismatched #{file} before building artifacts" do
      captured_train do |train|
        edit(train, file) { |text| text.sub("\"#{train.version}\"", "\"#{next_version(train)}\"") }
        output = File.join(train.root, "output")
        expect do
          ReleaseCandidate.new(train).build!(output: output, revision: "fixture", epoch: 1_800_000_000)
        end.to raise_error(failure)
        expect(File.exist?(output)).to be(false)
      end
    end
  end

  it "rejects a changed push host and a dropped MFA requirement" do
    captured_train do |train|
      edit(train, "connectrpc.gemspec") { |text| text.sub("https://rubygems.org", "https://gems.example") }
      expect { train.check! }.to raise_error(/Push host changed/)
    end
    captured_train do |train|
      edit(train, "gems/connectrpc-otel/connectrpc-otel.gemspec") do |text|
        text.sub(/^.*rubygems_mfa_required.*\n/, "")
      end
      expect { train.check! }.to raise_error(/MFA requirement lost: connectrpc-otel/)
    end
  end

  it "rejects narrowing patch dependency ranges" do
    captured_train do |train|
      version = next_version(train)
      propose_version(train, version)
      edit(train, "gems/connectrpc-rack/connectrpc-rack.gemspec") do |text|
        text.sub('spec.add_dependency "connectrpc", local_requirement',
                 "spec.add_dependency \"connectrpc\", \"~> #{version}\"")
      end
      expect { train.check! }.to raise_error(/Local dependency policy changed/)
      expect { train.prepare! }.to raise_error(/Local dependency policy changed/)
    end
  end
end

RSpec.describe "Release workflow boundaries" do
  def load_workflow(name)
    workflow = YAML.load_file(File.expand_path("../.github/workflows/#{name}", __dir__))
    [workflow, workflow.fetch("on", workflow[true])]
  end

  it "keeps Release Please on main with App credentials and no publishing permissions" do
    workflow, triggers = load_workflow("release-please.yml")
    expect(triggers).to eq("push" => { "branches" => ["main"] }, "workflow_dispatch" => nil)
    expect(workflow.fetch("permissions")).to eq({})
    expect(workflow.fetch("jobs").keys).to eq(["release-please"])
    job = workflow.fetch("jobs").fetch("release-please")
    expect(job).not_to have_key("permissions")
    expect(job.fetch("environment")).to eq("release-please")
    expect(job.fetch("if")).to eq("github.ref == 'refs/heads/main'")
    # One leg per unit, so that one unit's failure or conflict leaves the other alone.
    expect(job.fetch("strategy")).to eq(
      "fail-fast" => false, "matrix" => { "include" => ReleaseUnit.all.map do |unit|
        { "unit" => unit.name, "config" => unit.config_file, "manifest" => unit.manifest_file }
      end }
    )
    release = job.fetch("steps").find { |step| step.fetch("uses", "").start_with?("googleapis/release-please-action@") }
    expect(release.fetch("with").keys).to match_array(%w[token config-file manifest-file])
    expect(release.fetch("with")).to include("config-file" => "${{ matrix.config }}",
                                             "manifest-file" => "${{ matrix.manifest }}")
    token = job.fetch("steps").find { |step| step.fetch("uses", "").start_with?("actions/create-github-app-token@") }
    expect(token.fetch("with")).to include("client-id" => "${{ vars.RELEASE_BOT_CLIENT_ID }}",
                                           "private-key" => "${{ secrets.RELEASE_BOT_PRIVATE_KEY }}")
    expect(token.fetch("with").keys.grep(/^permission-/)).to match_array(%w[permission-contents permission-issues
                                                                            permission-pull-requests])
  end

  # The App token and the release PR head meet only as data: tooling comes from
  # main and nothing runs from the release-pr checkout.
  it "prepares the open release PR from main tooling after Release Please" do
    workflow, = load_workflow("release-please.yml")
    expect(workflow.fetch("env")).to eq("MISE_ENV" => "ci", "MISE_LOCKED" => "1")
    steps = workflow.fetch("jobs").fetch("release-please").fetch("steps")
    release = steps.index { |step| step.fetch("uses", "").start_with?("googleapis/release-please-action@") }
    find, main, data, ruby, mise, prepare = steps.drop(release + 1)
    expect(steps.size).to eq(release + 7)

    token = "${{ steps.app-token.outputs.token }}"
    head = "${{ steps.release-pr.outputs.sha }}"
    expect(find).to include("id" => "release-pr")
    expect(find).not_to have_key("if")
    branch = "release-please--branches--main--components--${{ matrix.unit }}"
    expect(find.fetch("env")).to eq("GH_TOKEN" => token, "RELEASE_BRANCH" => branch)
    ReleaseUnit.all.each { |unit| expect(unit.branch).to eq(branch.sub("${{ matrix.unit }}", unit.name)) }
    expect(find.fetch("run")).to include("pulls?state=open&base=main&head=$GITHUB_REPOSITORY_OWNER:$RELEASE_BRANCH")
      .and include("git/ref/heads/$RELEASE_BRANCH\" --jq '.object.sha'")
      .and include('"sha=$sha" >> "$GITHUB_OUTPUT"')
    expect([main, data, ruby, mise, prepare].map { |step| step["if"] }).to all(eq("steps.release-pr.outputs.sha != ''"))

    checkout = steps.find { |step| step.fetch("uses", "").start_with?("actions/checkout@") }.fetch("uses")
    expect([main, data].map { |step| step.fetch("uses") }).to eq([checkout, checkout])
    expect(main.fetch("with")).to eq("token" => token, "persist-credentials" => false)
    expect(data.fetch("with")).to eq("ref" => head, "path" => "release-pr", "token" => token,
                                     "persist-credentials" => false)

    # Runtime setup matches the release workflow exactly, with no caches.
    published = load_workflow("release.yml").first.fetch("jobs").fetch("publish").fetch("steps")
    [ruby, mise].each do |step|
      expect(published).to include(step.except("if"))
    end
    expect(prepare.fetch("run")).to eq("mise run release:prepare:pr")
    expect(prepare.fetch("env")).to eq("GH_TOKEN" => token, "RELEASE_UNIT" => "${{ matrix.unit }}",
                                       "RELEASE_HEAD" => head, "RELEASE_ROOT" => "release-pr")

    expect(steps.filter_map { |step| step["run"] && step.fetch("name") })
      .to eq(["Check App references", find.fetch("name"), prepare.fetch("name")])
    expect(steps.select { |step| step.key?("working-directory") }).to be_empty
    expect(steps.select { |step| step.fetch("env", {}).value?(token) }).to eq([find, prepare])
  end

  # RubyGems.org trusted publishers match this exact filename and environment.
  it "publishes only from each unit's tags in the release environment with job-scoped OIDC" do
    workflow, triggers = load_workflow("release.yml")
    tags = ReleaseUnit.all.map { |unit| "#{unit.tag.delete_suffix(unit.version)}*" }
    expect(tags).to eq(["v*", "connectrpc-http2-v*"])
    expect(triggers).to eq("push" => { "tags" => tags }, "workflow_dispatch" => nil)
    expect(workflow.fetch("permissions")).to eq({})
    expect(workflow.fetch("jobs").keys).to eq(%w[tag hyper_gems publish])
    job = workflow.fetch("jobs").fetch("publish")
    expect(job.fetch("environment")).to eq("release")
    expect(job.fetch("permissions")).to eq("contents" => "write", "id-token" => "write")
    expect(job.fetch("steps").filter_map { |step| step["run"] })
      .to eq(["mise run release:tools", "mise run release:build", "mise run release:publish"])
    expect(job.fetch("steps").last.fetch("env")).to include("RUBYGEMS_OWNER" => "jimeh")
    expect(job.fetch("steps")[-2].fetch("env")).to include("RELEASE_TAG" => "${{ github.ref_name }}")
    caches = job.fetch("steps").filter_map { |step| step["with"]&.slice("bundler-cache", "cache") }.reject(&:empty?)
    expect(caches).to eq([{ "cache" => false }])
  end

  it "finds the unit in a first, unprivileged job, so a wrong tag or disabled unit stops before any other work" do
    workflow, = load_workflow("release.yml")
    tag, publish = workflow.fetch("jobs").values_at("tag", "publish")
    expect(tag.keys).not_to include("needs", "environment")
    expect(tag.fetch("permissions")).to eq("contents" => "read")
    expect(tag.fetch("if")).to eq("${{ startsWith(github.ref, 'refs/tags/') }}")
    expect(tag.fetch("outputs")).to eq("unit" => "${{ steps.unit.outputs.unit }}")
    expect(tag.fetch("steps")[..-2]).to eq(publish.fetch("steps").first(3))
    expect(tag.fetch("steps").last).to include("id" => "unit", "run" => "mise run release:tag",
                                               "env" => { "RELEASE_TAG" => "${{ github.ref_name }}" })
  end

  # Evaluates a job condition of the operators this workflow uses; anything else fails.
  # Without a status function, GitHub adds success(): every needed job succeeded.
  def condition(expression, context, cancelled: false)
    text = expression[/\A\$\{\{(.*)\}\}\s*\z/m, 1]
    unless text.include?("cancelled()")
      results = context.select { |name, _value| name.end_with?(".result") }.values.uniq
      return false unless !cancelled && results == ["success"]
    end

    evaluate(text, context, cancelled)
  end

  def evaluate(text, context, cancelled)
    text = text.gsub("!cancelled()", (!cancelled).to_s).gsub(/startsWith\((\S+), '([^']*)'\)/) do
      context.fetch(Regexp.last_match(1)).start_with?(Regexp.last_match(2)).to_s
    end
    text = text.gsub(/([a-z_.]+) == '([^']*)'/) { (context.fetch(Regexp.last_match(1)) == Regexp.last_match(2)).to_s }
    flat = lambda do |terms|
      literals = { "true" => true, "false" => false }
      terms.split("||").any? { |all| all.split("&&").all? { |term| literals.fetch(term.strip) } }
    end
    text = text.gsub(/\(([^()]*)\)/) { flat.call(Regexp.last_match(1)).to_s } while text.include?("(")
    flat.call(text)
  end

  it "publishes the train only with tested hyper archives, and another unit only without them" do
    jobs = load_workflow("release.yml").first.fetch("jobs")
    unit = "needs.tag.outputs.unit"
    results = %w[success failure cancelled skipped]
    units = [*ReleaseUnit.all.map(&:name), ""]
    built = results.product(units).select do |result, name|
      condition(jobs.dig("hyper_gems", "if"), { "needs.tag.result" => result, unit => name })
    end
    expect(built).to eq([%w[success connectrpc]])

    accepted = [[false, true], %w[refs/tags/x refs/heads/v0.5.8], results, units, results, ["true", ""]]
               .reduce(&:product).map(&:flatten).select do |cancelled, *values|
      names = ["github.ref", "needs.tag.result", unit, "needs.hyper_gems.result", "needs.hyper_gems.outputs.verified"]
      condition(jobs.dig("publish", "if"), names.zip(values).to_h, cancelled: cancelled)
    end
    expected = ReleaseUnit.all.flat_map do |release|
      # A skipped job has no outputs, so only the empty one can happen.
      hyper = release.platforms.empty? ? [%w[skipped true], ["skipped", ""]] : [%w[success true]]
      hyper.map { |state| [false, "refs/tags/x", "success", release.name, *state] }
    end
    expect(accepted).to match_array(expected)
  end

  # Platform archives come from unprivileged jobs in the same run; publish
  # cannot start unless every one of them succeeded, and checks their bytes.
  it "builds and tests the connectrpc-hyper archives without privileges before publish can run" do
    workflow, = load_workflow("release.yml")
    hyper = workflow.dig("jobs", "hyper_gems")
    expect(hyper).to eq("name" => "Hyper gems", "needs" => "tag",
                        "if" => "${{ needs.tag.outputs.unit == 'connectrpc' }}",
                        "uses" => "./.github/workflows/hyper-gems.yml", "permissions" => { "contents" => "read" })
    job = workflow.dig("jobs", "publish")
    expect(job.fetch("needs")).to eq(%w[tag hyper_gems])
    expect(job.fetch("steps").to_s).not_to include("docker")

    steps = job.fetch("steps")
    downloads = steps.select { |step| step.fetch("uses", "").start_with?("actions/download-artifact@") }
    expect(downloads.map { |step| step.fetch("with") }).to eq(
      [{ "pattern" => "connectrpc-hyper-*", "path" => "vendor/hyper/release-artifacts", "merge-multiple" => true },
       { "pattern" => "hyper-smoke-*", "path" => "vendor/hyper/release-evidence", "merge-multiple" => true }]
    )
    expect(downloads.map { |step| step.fetch("if") }).to all(eq("${{ needs.tag.outputs.unit == 'connectrpc' }}"))
    expect((steps - downloads).filter_map { |step| step["if"] }).to be_empty
    build = steps.find { |step| step["run"] == "mise run release:build" }
    expect(build.fetch("env")).to eq("RELEASE_TAG" => "${{ github.ref_name }}",
                                     "RELEASE_HYPER_ARTIFACTS" => "vendor/hyper/release-artifacts",
                                     "RELEASE_HYPER_EVIDENCE" => "vendor/hyper/release-evidence")
    expect(steps.index(downloads.last)).to be < steps.index(build)
    # Evidence artifacts must not match the archive download pattern.
    gems, = load_workflow("hyper-gems.yml")
    names = gems.fetch("jobs").values.flat_map { |entry| entry.fetch("steps") }
                .filter_map { |step| step.dig("with", "name") if step.fetch("uses", "").start_with?("actions/upload") }
    expect(names.grep(/\Ahyper-smoke-/).size).to eq(5)
    expect(names.grep(/\Aconnectrpc-hyper-/)).to eq(["connectrpc-hyper-${{ matrix.platform }}"])
  end
end

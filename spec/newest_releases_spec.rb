# frozen_string_literal: true

require "digest"
require "rubygems/package"
require "time"
require "tmpdir"
require "webrick"
require_relative "../scripts/newest_releases"

# Real `bundle lock` and `bundle install` runs against a local compact index whose
# entries carry publication times, for a fixture package in a temporary checkout.
RSpec.describe NewestReleases do
  # Each index maps a gem to its versions, and a version to :old or :fresh and its dependencies.
  let(:json) { { "3.3.1" => [:old], "3.3.2" => [:fresh] } }
  let(:vendor) { File.join(@root, "vendor/fixture") }
  let(:package) { File.join(@root, "gems/connectrpc-fixture") }
  let(:promoted) { File.join(package, "Gemfile.newest.lock") }
  let(:summary) { File.read(File.join(@root, "summary.md")) }
  let(:installed) do
    Dir[File.join(vendor, "newest/bundle/ruby/*/gems/*")].map { |directory| File.basename(directory) }
  end

  around do |example|
    Dir.mktmpdir("connectrpc-newest-") do |root|
      @root = root
      example.run
    ensure
      stop
    end
  end

  def stop
    @server&.shutdown
    @thread&.join
  end

  def serve(index)
    @server = WEBrick::HTTPServer.new(Port: 0, BindAddress: "127.0.0.1", AccessLog: [],
                                      Logger: WEBrick::Log.new(File::NULL))
    infos = index.to_h { |name, versions| [name, info(name, versions)] }
    files = infos.to_h { |name, text| ["/info/#{name}", text] }
    files["/versions"] = "created_at: #{Time.now.utc.iso8601}\n---\n" + index.map do |name, versions|
      "#{name} #{versions.keys.join(',')} #{Digest::MD5.hexdigest(infos.fetch(name))}\n"
    end.join
    Dir[File.join(@root, "*.gem")].each { |path| files["/gems/#{File.basename(path)}"] = File.binread(path) }
    @server.mount_proc("/") { |request, response| respond(response, files[request.path]) }
    @thread = Thread.new { @server.start }
    stub_const("#{described_class}::SOURCE", "http://127.0.0.1:#{@server.config[:Port]}")
  end

  def respond(response, body)
    body ? response.body = body : response.status = 404
  end

  def info(name, versions)
    rows = versions.map do |version, (age, dependencies)|
      published = (Time.now.utc - (age == :fresh ? 3_600 : 30 * 86_400)).iso8601
      needs = (dependencies || {}).map { |gem, requirement| "#{gem}:#{requirement}" }.join(",")
      "#{version} #{needs}|checksum:#{build(name, version, dependencies || {})},ruby:>= 3.0,created_at:#{published}\n"
    end
    "---\n#{rows.join}"
  end

  def build(name, version, dependencies)
    path = File.join(@root, "#{name}-#{version}.gem")
    specification = Gem::Specification.new(name, version) do |spec|
      spec.summary = "fixture"
      spec.authors = ["fixture"]
      dependencies.each { |gem, requirement| spec.add_dependency(gem, requirement) }
    end
    Gem::DefaultUserInteraction.use_ui(Gem::SilentUI.new) { Gem::Package.build(specification, true, false, path) }
    Digest::SHA256.file(path).hexdigest
  end

  def write_package(development)
    FileUtils.mkdir_p(package)
    File.write(File.join(package, "connectrpc-fixture.gemspec"), <<~RUBY)
      Gem::Specification.new("connectrpc-fixture", "0.1.0") do |spec|
        spec.summary = "fixture"
        spec.authors = ["fixture"]
        spec.add_dependency "json", ">= 3"
        spec.add_dependency "protocol-http1", ">= 0.39", "< 1"
      end
    RUBY
    File.write(File.join(package, "Gemfile"), <<~RUBY)
      source #{described_class::SOURCE.dump}, cooldown: 3
      gemspec
      #{development}
    RUBY
  end

  # The launcher's environment (gems/connectrpc-async/scripts/run.rb).
  def launcher_environment
    { "BUNDLE_GEMFILE" => DependencyCanary.gemfile(File.join(package, "Gemfile")), "BUNDLE_IGNORE_CONFIG" => "true",
      "BUNDLE_COOLDOWN" => "3", "BUNDLE_VERSION" => "4.0.23", "BUNDLE_DISABLE_SHARED_GEMS" => "true",
      **DependencyCanary.bundle_settings(vendor) }
  end

  # Returns the output and the failure message, if any.
  def run(index, development = "")
    serve(index)
    write_package(development)
    stub_const("DependencyFloors::ROOT", @root)
    printed = failure = nil
    expect do
      Bundler.with_unbundled_env do
        ENV.update(DependencyCanary::ENVIRONMENT => "newest", DependencyFloors::ENVIRONMENT => nil,
                   "GITHUB_STEP_SUMMARY" => File.join(@root, "summary.md"))
        ENV.update(launcher_environment)
        yield if block_given?
        described_class.new("connectrpc-fixture").run!
      rescue RuntimeError => e
        failure = e.message
      end
    end.to output(satisfy { |text| printed = text }).to_stdout_from_any_process
    [printed, failure]
  end

  def locked = File.read(promoted).scan(/^    (\S+) \((.+)\)$/).to_h

  it "takes a fresh family release, leaves a fresh gem outside the family in the cooldown and installs that lock" do
    printed, failure = run("protocol-http1" => { "0.42.0" => [:old], "0.43.0" => [:fresh] }, "json" => json)
    expect(failure).to be_nil
    expect(locked).to eq("connectrpc-fixture" => "0.1.0", "json" => "3.3.1", "protocol-http1" => "0.43.0")
    expect(installed).to contain_exactly("json-3.3.1", "protocol-http1-0.43.0")
    line = /^- protocol-http1 0\.43\.0, published \S+Z, inside the cooldown \(.+ 3-day cooldown resolves 0\.42\.0\)$/
    expect(printed).to match(/#{line}.*^\$ bundle install$/m)
    expect(summary).to match(line)
    expect(summary).to include("### Newest-releases canary report: connectrpc-fixture",
                               "All async-family gems: protocol-http1 0.43.0\n",
                               "differ from a user's bundle: json 3.3.1 instead of 3.3.2\n")
  end

  it "reports no difference without a fresh family release, and starts without earlier locks or index" do
    stale = kept = nil
    printed, failure = run("protocol-http1" => { "0.42.0" => [:old] }, "json" => json) do
      stale = File.join(vendor, "newest/bundler/cache/compact_index/stale")
      kept = File.join(vendor, "newest/bundle/kept")
      [stale, kept, promoted, File.join(vendor, "newest/resolving.lock")].each do |path|
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, "<<<<<<< not a lock")
      end
    end
    expect(failure).to be_nil
    expect(locked).to include("json" => "3.3.1", "protocol-http1" => "0.42.0")
    expect(printed).to include("No async-family gem differs from a bundle under the 3-day cooldown.")
    expect([stale, kept].map { |path| File.exist?(path) }).to eq([false, true])
  end

  it "tells an older family gem that a fresh release brings in from a fresh one" do
    _, failure = run("protocol-http1" => { "0.42.0" => [:old], "0.43.0" => [:fresh, { "protocol-url" => ">= 0" }] },
                     "protocol-url" => { "0.19.0" => [:old] }, "json" => { "3.3.1" => [:old] })
    expect(failure).to be_nil
    expect(summary).to match(/^- protocol-http1 0\.43\.0, published \S+, inside the cooldown/)
    expect(summary).to match(/^- protocol-url 0\.19\.0, published \S+, outside the cooldown \(.* resolves none\)$/)
    expect(summary).not_to include("differ from a user's bundle")
  end

  it "does not resolve a release that an earlier run installed and the registry has since removed" do
    _, failure = run("protocol-http1" => { "0.42.0" => [:old], "0.43.0" => [:fresh] }, "json" => json)
    expect(failure).to be_nil
    expect(locked).to include("protocol-http1" => "0.43.0")
    stop
    _, failure = run("protocol-http1" => { "0.42.0" => [:old] }, "json" => json)
    expect(failure).to be_nil
    expect(locked).to include("protocol-http1" => "0.42.0")
  end

  it "holds a gem that a fresh family release adds to its newest version outside the cooldown" do
    _, failure = run("protocol-http1" => { "0.42.0" => [:old], "0.43.0" => [:fresh, { "added" => ">= 1.0" }] },
                     "json" => json, "added" => { "1.0.0" => [:old], "1.1.0" => [:fresh] })
    expect(failure).to be_nil
    expect(locked).to include("added" => "1.0.0", "json" => "3.3.1", "protocol-http1" => "0.43.0")
  end

  it "fails before installing when a fresh family release needs a gem that is still in the cooldown" do
    printed, failure = run("protocol-http1" => { "0.42.0" => [:old], "0.43.0" => [:fresh, { "json" => ">= 3.3.2" }] },
                           "json" => json)
    expect(failure).to include("protocol-http1 0.42.0 instead of 0.43.0", "also moved json 3.3.1 -> 3.3.2",
                               "a gem outside the family is inside the cooldown (wait, or add it to FAMILY")
    expect(failure.lines.size).to eq(1)
    expect(printed).to include("All async-family gems: protocol-http1 0.42.0")
    expect(summary).to include("Newest-releases canary report")
    expect(printed).not_to include("$ bundle install")
    expect([File.exist?(promoted), installed]).to eq([false, []])
  end

  it "fails the same way when a development dependency holds a family gem back" do
    printed, failure = run({ "protocol-http1" => { "0.42.0" => [:old], "0.43.0" => [:fresh] }, "json" => json,
                             "tool" => { "1.0.0" => [:old, { "protocol-http1" => "< 0.43" }] } },
                           'gem "tool"')
    expect(failure).to include("protocol-http1 0.42.0 instead of 0.43.0", "a development dependency holds the family")
    expect(failure).not_to include("also moved")
    expect(printed).not_to include("$ bundle install")
    expect(File.exist?(promoted)).to be(false)
  end

  it "ends a failed resolution with bundler's reason on one line" do
    _, failure = run("protocol-http1" => { "0.38.0" => [:old] }, "json" => json)
    expect(failure).to match(/\Abundle lock failed: .*protocol-http1/)
    expect(failure.lines.size).to eq(1)
    expect(File.exist?(promoted)).to be(false)
  end

  it "names the gem whose installation failed instead of its build log" do
    log = "Gem::Ext::BuildError: ERROR: Failed to build gem native extension.\n\nmake failed\n\n" \
          "An error occurred while installing io-event (1.22.3), and Bundler cannot continue.\n\nIn Gemfile:\n  async\n"
    releases = described_class.allocate
    expect(releases.send(:cause, log))
      .to eq("An error occurred while installing io-event (1.22.3), and Bundler cannot continue.")
  end

  it "refuses to run outside the newest-releases lane, whose lock it would delete" do
    [nil, "1"].each do |mode|
      Bundler.with_unbundled_env do
        ENV.update(DependencyCanary::ENVIRONMENT => mode, "BUNDLE_GEMFILE" => File.join(@root, "Gemfile"),
                   "BUNDLE_USER_HOME" => @root)
        expect { described_class.new("connectrpc-fixture") }.to raise_error(/through the package launcher/)
      end
    end
  end
end

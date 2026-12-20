# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "rubygems/package"
require "tmpdir"
require_relative "package_build"
require_relative "release_publisher"
require_relative "release_train"

# Checks packages that need a gem of another release unit against the lowest
# and the newest published version their requirement admits. The floors and
# canary lanes cannot: they use every connectrpc gem from this checkout.
class ReleaseCompatibility # rubocop:disable Metrics/ClassLength
  RUBY_GEMS = "https://rubygems.org"

  # How a package is tried out. `files` maps paths beside the script to sources
  # in the checkout, `tools` names extra gems pinned in the package's own
  # Gemfile, `environment` takes the Resolution, and `proof` is Ruby that runs
  # after `script` in its process and aborts unless the dependency did the work.
  Smoke = Struct.new(:script, :files, :tools, :environment, :proof, keyword_init: true)

  # The installed integration, set up as gems/connectrpc-async/scripts/package.rb does.
  ASYNC = Smoke.new(
    script: "integration.rb", tools: %w[google-protobuf webrick],
    files: { "integration.rb" => "gems/connectrpc-async/scripts/integration.rb",
             "helpers.rb" => "gems/connectrpc-async/spec/support/helpers.rb",
             "generated" => "spec/fixtures/generation/echo",
             "generated/generation/streaming_pb.rb" => "spec/fixtures/generation/ruby/generation/streaming_pb.rb",
             "generated/generation/streaming_connect.rb" =>
               "spec/fixtures/generation/ruby/generation/streaming_connect.rb" },
    environment: lambda do |resolution|
      activation = File.join(ReleaseUnit::ROOT, "gems/connectrpc-async/scripts/support/activation.rb")
      JSON.parse(resolution.ruby("-rjson", "-r", activation, "-e",
                                 "puts JSON.generate(Activation.environment(installed: true))"))
          # Unset, the variable leaves the choice of engine to the package.
          .merge("CONNECTRPC_ASYNC_INSTALLED" => "1", "CONNECTRPC_ASYNC_H2_ENGINE" => nil)
    end,
    proof: <<~RUBY
      engine = ConnectRPC::Async.const_get(:Internal)::H2.engine(:server)
      abort "connectrpc-async fell back to the upstream HTTP/2 engine" if engine == :upstream
      puts "The \#{engine} HTTP/2 engine served the integration"
    RUBY
  )
  SMOKES = { "connectrpc-async" => ASYNC }.freeze

  # A child process environment without the parent's Bundler state.
  def self.isolated(extra)
    inherited = ENV.keys.grep(/\A(?:BUNDLE|BUNDLER)_/) + %w[RUBYOPT RUBYLIB RUBYGEMS_GEMDEPS]
    inherited.to_h { |name| [name, nil] }.merge(extra)
  end

  def initialize(unit: ReleaseTrain.new, registry: Registry.new, resolution: Resolution, smokes: SMOKES, log: $stdout)
    @unit = unit
    @registry = registry
    @resolution = resolution
    @smokes = smokes
    @log = log
  end

  def check!
    needs = @unit.needs
    @log.puts "No #{@unit.name} gem needs a gem of another release unit; nothing to check" if needs.empty?
    needs.each { |need| check_need!(need) }
  end

  private

  def check_need!(need)
    smoke = @smokes.fetch(need.package) { raise "No compatibility smoke covers #{need.package}" }
    releases(need).each do |version, sha256|
      try(need, version, sha256, smoke)
      @log.puts "#{need.package} works with the published #{need.name} #{version} (#{need.requirement})"
    end
  end

  # { version => sha256 } of the lowest and the newest release the need admits.
  def releases(need) # rubocop:disable Metrics/AbcSize
    rows = @registry.versions(need.name)
    published = rows.select { |row| row["platform"] == "ruby" }.map { |row| Gem::Version.new(row["number"]) }
    newest = published.select { |version| !version.prerelease? && need.requirement.satisfied_by?(version) }.max
    [need.floor, newest].compact.uniq.to_h do |version|
      sha256 = ReleasePublisher::RubyGems.select_sha(rows, version.to_s, "ruby", need.name)
      unless sha256
        raise "#{need.package} needs #{need.name} #{version}, which is not on RubyGems.org; publish #{need.unit} first"
      end

      [version, sha256]
    end
  end

  # Everything happens outside the checkout, so none of its code can be loaded.
  def try(need, version, sha256, smoke) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength
    Dir.mktmpdir("connectrpc-compatibility-") do |temporary|
      archives, resolved, home, working = %w[archives resolved home working].map do |name|
        File.join(File.realpath(temporary), name).tap { |directory| FileUtils.mkdir_p(directory) }
      end
      ours = closure(need.package).map { |gem| PackageBuild.build(directory: @unit.directory(gem), output: archives) }
      ours << fetch(need, version, sha256, archives)
      resolution = @resolution.new(resolved, ours, pins(need.package, smoke.tools))
      FileUtils.cp(resolution.archives, archives)

      gems = { "GEM_HOME" => home, "GEM_PATH" => home }
      install(archives, gems)
      run(need, version, smoke, working, gems.merge(smoke.environment.call(resolution)))
    end
  end

  def fetch(need, version, sha256, directory)
    archive = @registry.fetch(need.name, version, directory)
    return archive if Digest::SHA256.file(archive).hexdigest == sha256

    raise "#{File.basename(archive)} differs from the SHA256 RubyGems.org lists"
  end

  # The package with its dependencies from the same unit, dependencies first.
  def closure(package)
    @closures ||= @unit.specifications.to_h do |spec|
      [spec.name, spec.runtime_dependencies.map(&:name) & @unit.gems]
    end
    [*@closures.fetch(package).flat_map { |gem| closure(gem) }, package].uniq
  end

  def pins(package, tools)
    gemfile = File.join(@unit.directory(package), "Gemfile")
    tools.to_h do |tool|
      version = File.read(gemfile)[/^\s*gem "#{Regexp.escape(tool)}", "([^"]+)"/, 1]
      [tool, version || raise("#{gemfile} does not pin #{tool}")]
    end
  end

  # Offline, so only the resolved archives can satisfy a dependency.
  def install(archives, environment)
    system(self.class.isolated(environment), RbConfig.ruby, "-S", "gem", "install", "--norc", "--local",
           "--no-document", *Dir.children(archives).sort, chdir: archives, out: File::NULL, exception: true)
  end

  def run(need, version, smoke, working, environment) # rubocop:disable Metrics/AbcSize
    smoke.files.each do |file, source|
      FileUtils.mkdir_p(File.dirname(File.join(working, file)))
      FileUtils.cp_r(File.join(@unit.root, source), File.join(working, file))
    end
    FileUtils.cp(File.join(__dir__, "release_compatibility_smoke.rb"), working)
    File.write(File.join(working, "proof.rb"), smoke.proof)
    return if system(self.class.isolated(environment), RbConfig.ruby, "release_compatibility_smoke.rb",
                     need.package, need.name, version.to_s, smoke.script, chdir: working)

    raise "#{need.package} does not work with the published #{need.name} #{version}"
  end

  # Public reads of RubyGems.org.
  class Registry
    def versions(name) = ReleasePublisher::RubyGems.new(owner: nil).versions(name)

    def fetch(name, version, directory)
      system(ReleaseCompatibility.isolated({}), RbConfig.ruby, "-S", "gem", "fetch", "--norc", name, "--version",
             "= #{version}", "--platform", "ruby", "--clear-sources", "--source", RUBY_GEMS,
             chdir: directory, exception: true)
      File.join(directory, "#{name}-#{version}.gem")
    end
  end

  # Resolves the third-party gems that `ours`, our own archives, need. Those are
  # unpacked and used by path, so the cooldown does not hide a new release.
  class Resolution
    def initialize(directory, ours, tools)
      @directory = directory
      names = ours.map { |archive| unpack(Gem::Package.new(archive)) }
      File.write(File.join(directory, "Gemfile"), <<~RUBY)
        source #{RUBY_GEMS.dump}, cooldown: 3
        #{names.map { |name| "gem #{name.dump}, path: #{name.dump}" }.join("\n")}
        #{tools.map { |name, version| "gem #{name.dump}, #{version.dump}" }.join("\n")}
      RUBY
      bundle("install", "--quiet")
    end

    def archives = Dir.glob(File.join(@directory, "bundle/ruby/*/cache/*.gem"))

    # The output of Ruby run inside the resolved bundle.
    def ruby(*) = bundle("exec", "ruby", *)

    private

    def unpack(package)
      name = package.spec.name
      package.extract_files(File.join(@directory, name))
      File.write(File.join(@directory, name, "#{name}.gemspec"), package.spec.to_ruby)
      name
    end

    def bundle(*)
      environment = ReleaseCompatibility.isolated(
        "BUNDLE_GEMFILE" => File.join(@directory, "Gemfile"), "BUNDLE_PATH" => File.join(@directory, "bundle"),
        "BUNDLE_USER_HOME" => File.join(@directory, "bundler"), "BUNDLE_IGNORE_CONFIG" => "true",
        "BUNDLE_DISABLE_SHARED_GEMS" => "true", "BUNDLE_COOLDOWN" => "3"
      )
      output, error, status = Open3.capture3(environment, RbConfig.ruby, "-S", "bundle", "_4.0.23_", *,
                                             chdir: @directory)
      raise "Cannot resolve the third-party gems:\n#{output}#{error}" unless status.success?

      output
    end
  end
end

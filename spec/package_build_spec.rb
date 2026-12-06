# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "rubygems/package"
require "stringio"
require "tmpdir"
require_relative "../typecheck/archive"

RSpec.describe "Canonical package builds" do
  root = File.expand_path("..", __dir__)
  directories = [root, *%w[async falcon on-rails rack testing otel prometheus yabeda health sentry].map do |name|
    "#{root}/gems/connectrpc-#{name}"
  end]

  def archive_files(archive)
    files = {}
    File.open(archive, "rb") do |io|
      Gem::Package::TarReader.new(io) do |tar|
        tar.each do |entry|
          next unless entry.full_name == "data.tar.gz"

          Zlib::GzipReader.wrap(StringIO.new(entry.read)) do |gzip|
            Gem::Package::TarReader.new(gzip) do |data|
              data.each { |file| files[file.full_name] = [file.header.mode & 0o7777, file.read] }
            end
          end
        end
      end
    end
    files
  end

  # Gem::Specification.load caches by filename, so each load needs a fresh process.
  def manifest(gemspec, chdir)
    script = 'specification = Gem::Specification.load(ARGV.fetch(0)) or abort "load failed"; ' \
             "puts JSON.generate(specification.files)"
    output, error, status = Bundler.with_unbundled_env do
      Open3.capture3(RbConfig.ruby, "-rjson", "-e", script, gemspec, chdir: chdir)
    end
    expect(status.success?).to be(true), "#{chdir}: #{error}"
    JSON.parse(output)
  end

  directories.each do |directory|
    name = directory == root ? "connectrpc" : File.basename(directory)
    it "loads the #{name} manifest independently of the working directory" do
      gemspec = Dir.glob("#{directory}/*.gemspec").fetch(0)
      canonical = manifest(gemspec, directory)
      foreign = Dir.mktmpdir("connectrpc-gemspec-cwd-") { |temporary| manifest(gemspec, temporary) }
      expect(canonical).not_to be_empty
      expect(foreign).to eq(canonical)
    end

    %w[002 022].each do |mask|
      it "preserves #{name} bytes and metadata with canonical archive modes under umask #{mask}" do
        specification = Dir.chdir(directory) { Gem::Specification.load(Dir.glob("*.gemspec").fetch(0)) }
        executables = specification.executables.map { |name| File.join(specification.bindir, name) }
        expected = specification.files.to_h do |relative|
          [relative, [executables.include?(relative) ? 0o755 : 0o644, File.binread(File.join(directory, relative))]]
        end
        Dir.mktmpdir("connectrpc-build-spec-") do |temporary|
          source = File.join(temporary, "source")
          output = File.join(temporary, "output")
          # Synthetic group-writable inputs reproduce umask-002 checkouts without
          # changing any permissions in the actual checkout.
          inputs = [*specification.files, File.basename(Dir.glob("#{directory}/*.gemspec").fetch(0))]
          inputs.each do |relative|
            destination = File.join(source, relative)
            FileUtils.mkdir_p(File.dirname(destination))
            FileUtils.cp(File.join(directory, relative), destination)
            File.chmod(executables.include?(relative) ? 0o775 : 0o664, destination)
          end
          snapshot = inputs.to_h do |relative|
            file = File.join(source, relative)
            [relative, [File.stat(file).mode, File.binread(file)]]
          end
          command = "File.umask(Integer(ARGV.shift, 8)); PackageBuild.build(directory: ARGV.shift, output: ARGV.shift)"
          stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-r", File.join(root, "scripts/package_build"),
                                                  "-e", command, mask, source, output)
          expect(status.success?).to be(true), "#{stdout}\n#{stderr}"
          archive = File.join(output, specification.file_name)
          expect(archive_files(archive)).to eq(expected)
          package = Gem::Package.new(archive)
          expect(package.contents.sort).to eq(specification.files.sort)
          expect(package.spec.to_ruby).to eq(specification.to_ruby)
          SignatureArchive.check(archive, root: source)
          snapshot.each do |relative, original|
            file = File.join(source, relative)
            expect([File.stat(file).mode, File.binread(file)]).to eq(original)
          end
        end
      end
    end
  end
end

RSpec.describe SignatureArchive::Links do
  it "rejects each relative Markdown link form that leaves the archive" do
    members = %w[README.md LICENSE lib/connectrpc.rb]
    {
      "[guide](docs/unary.md#errors)" => "docs/unary.md#errors",
      "![logo](../../img/logo.svg)" => "../../img/logo.svg",
      "[guide]: ../../docs/support.md" => "../../docs/support.md",
      '<img src="./img/logo.svg" alt="logo">' => "./img/logo.svg",
      '<a href="examples/">examples</a>' => "examples/"
    }.each do |markdown, target|
      expect { described_class.check_markdown("connectrpc", { "README.md" => "#{markdown}\n" }, members) }
        .to raise_error("Relative link leaves the connectrpc archive: README.md -> #{target}")
    end
  end

  it "accepts shipped members, directories, absolute URLs, anchors and fenced code" do
    markdown = <<~MARKDOWN
      [license](LICENSE) [library](lib/) [anchor](#usage) [site](https://connectrpc.com)
      [guide]: https://github.com/jimeh/connectrpc-ruby/blob/main/docs/unary.md
      <img src="https://raw.githubusercontent.com/jimeh/connectrpc-ruby/main/img/logo.svg">
      ```markdown
      [example](docs/unary.md)
      ```
    MARKDOWN
    expect { described_class.check_markdown("connectrpc", { "README.md" => markdown }, %w[LICENSE lib/connectrpc.rb]) }
      .not_to raise_error
  end
end

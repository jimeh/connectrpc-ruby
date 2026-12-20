# frozen_string_literal: true

require_relative "release_unit"

HYPER_INPUTS = %w[RELEASE_HYPER_ARTIFACTS RELEASE_HYPER_EVIDENCE].freeze

# The unit to build: the release tag's, which must be releasable, or the named one.
def build_unit(name)
  tag = ENV.fetch("RELEASE_TAG", "")
  return ReleaseUnit.named(name || "connectrpc") if tag.empty?

  unit = ReleaseUnit.for_tag(tag)
  abort "release:build got #{name}, but RELEASE_TAG #{tag} belongs to #{unit.name}" if name && name != unit.name

  unit.check_release!(tag)
end

# The CI-tested connectrpc-hyper archives and their smoke evidence, each in one
# flat directory (see release:hyper:collect).
def hyper_inputs(unit) # rubocop:disable Metrics/MethodLength
  return {} if unit.platforms.empty?

  artifacts, evidence = HYPER_INPUTS.map do |name|
    value = ENV.fetch(name, "")
    if value.empty?
      abort "release:build needs #{name}: the tested connectrpc-hyper archives (RELEASE_HYPER_ARTIFACTS) and their " \
            "smoke evidence (RELEASE_HYPER_EVIDENCE) from the hyper-gems workflow, or from `mise run hyper:cross` " \
            "and install_smoke.rb collected with `mise run release:hyper:collect`"
    end
    File.expand_path(value, unit.root)
  end
  { platform_archives: artifacts, evidence: evidence }
end

case ARGV
in ["check"]
  ReleaseUnit.all.each do |unit|
    unit.check!
    puts "Release unit #{unit.name} #{unit.version}: #{unit.size}, configuration, guides and push hosts agree" \
         "#{'; its releases are off' unless unit.enabled?}"
  end
in ["prepare"]
  ReleaseUnit.all.each do |unit|
    unit.prepare!
    puts "Prepared installation guides for #{unit.name} #{unit.version}; review and sign the diff"
  end
in ["prepare-pr"]
  require_relative "release_preparation"
  # The App-token commit only runs from the Release Please workflow on main.
  workflow = "#{ENV.fetch('GITHUB_REPOSITORY', '')}/.github/workflows/release-please.yml@refs/heads/main"
  unless ENV["GITHUB_ACTIONS"] == "true" && ENV["GITHUB_WORKFLOW_REF"] == workflow
    abort "release:prepare:pr only runs in .github/workflows/release-please.yml on main"
  end

  ReleasePreparation.new(
    unit: ReleaseUnit.named(ENV.fetch("RELEASE_UNIT"), ENV.fetch("RELEASE_ROOT")),
    repository: ENV.fetch("GITHUB_REPOSITORY"), head: ENV.fetch("RELEASE_HEAD"),
    github: ReleasePreparation::GitHub.new
  ).commit!
in ["tag"]
  tag = ENV.fetch("RELEASE_TAG", "")
  abort "release:tag needs RELEASE_TAG" if tag.empty?
  unit = ReleaseUnit.for_tag(tag).check_release!(tag)
  puts "#{tag} releases #{unit.name} #{unit.version}: #{unit.size}"
  output = ENV.fetch("GITHUB_OUTPUT", "")
  File.write(output, "unit=#{unit.name}\n", mode: "a") unless output.empty?
in ["build"] | ["build", String]
  require_relative "release_candidate"
  unit = build_unit(ARGV[1])
  puts "Candidate archives: #{ReleaseCandidate.new(unit).build_from_git!(**hyper_inputs(unit))}"
in ["collect", *sources]
  require_relative "release_candidate"
  begin
    ReleaseCandidate.collect!(ReleaseUnit::ROOT, sources).each do |source, destination, count|
      puts "Collected #{count} files from #{source} into #{destination}"
    end
  rescue ArgumentError => e
    abort "#{e.message}\nUsage: mise run release:hyper:collect [-- ARCHIVES EVIDENCE]"
  end
in ["tools"]
  require_relative "release_tools"
  system(*ReleaseTools.bundle("install"), exception: true)
in ["compatibility"]
  require_relative "release_compatibility"
  ReleaseCompatibility.new.check!
in ["publish"]
  require "open3"
  require "tmpdir"
  require_relative "release_publisher"
  # Publication only runs from the tag-triggered release workflow, never locally.
  tag = ENV.fetch("GITHUB_REF_NAME", "")
  workflow = "#{ENV.fetch('GITHUB_REPOSITORY', '')}/.github/workflows/release.yml@refs/tags/#{tag}"
  unless ENV["GITHUB_ACTIONS"] == "true" && !tag.empty? && ENV["GITHUB_WORKFLOW_REF"] == workflow
    abort "release:publish only runs in .github/workflows/release.yml on a release tag"
  end
  unit = ReleaseUnit.for_tag(tag)
  revision = Open3.capture2("git", "rev-parse", "HEAD", chdir: unit.root).first.strip
  abort "Checkout #{revision} is not GITHUB_SHA #{ENV.fetch('GITHUB_SHA')}" unless revision == ENV.fetch("GITHUB_SHA")

  Dir.mktmpdir("connectrpc-attestations-") do |attestations|
    ReleasePublisher.new(
      unit: unit, candidate: unit.candidate_directory(revision), revision: revision, tag: tag,
      github: ReleasePublisher::GitHub.new(repository: ENV.fetch("GITHUB_REPOSITORY")),
      registry: ReleasePublisher::RubyGems.new(owner: ENV.fetch("RUBYGEMS_OWNER")),
      signer: ReleasePublisher::Signer.new(attestations)
    ).publish!
  end
else
  abort "Usage: ruby scripts/release.rb check|prepare|prepare-pr|tag|build [UNIT]|collect [ARCHIVES EVIDENCE]|" \
        "tools|compatibility|publish"
end

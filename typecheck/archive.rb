# frozen_string_literal: true

require "digest"
require "rubygems/package"
require "stringio"
require "uri"
require "zlib"
require_relative "../scripts/release_unit"

module SignatureArchive
  # An installed gem holds only its archive members, so each relative link in
  # shipped Markdown must name a member, or a directory holding one, without
  # leaving the archive root.
  module Links
    # The destination after any `](`: inline links and images, however their
    # text wraps or nests.
    INLINE = /\]\(\s*(?:<([^<>\n]*)>|([^\s)]+))/
    # Reference definitions, whose destination may start on the next line.
    REFERENCE = /^ {0,3}\[[^\]\n]+\]:[ \t]*\n?[ \t]*(?:<([^<>\n]*)>|(\S+))/
    TAG = /<[a-z][^>]*>/i
    ATTRIBUTE = /\b(src|href|srcset)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/i
    # Code spans stay inside one paragraph.
    CODE_SPAN = /(?<!`)(`+)(?!`)(?:(?!\n[ \t]*\n).)+?(?<!`)\1(?!`)/m
    COMMENT = /<!--.*?-->/m
    FENCE = /\A {0,3}(`{3,}|~{3,})/
    # Absolute and scheme-relative URLs and in-page anchors resolve outside the archive.
    EXTERNAL = %r{\A(?:[a-z][a-z0-9+.-]*:|//|#)}i

    module_function

    def check(archive)
      package = Gem::Package.new(archive)
      check_markdown(package.spec.name, markdown(archive), package.contents)
    end

    def check_markdown(name, markdown, members)
      markdown.each do |member, text|
        relative(text).each do |target|
          next if inside?(member, target, members)

          raise "Relative link leaves the #{name} archive: #{member} -> #{target}"
        end
      end
    end

    # Relative link targets outside code blocks, code spans and HTML comments.
    def relative(text)
      prose = rendered(text).gsub(COMMENT, "").gsub(CODE_SPAN, "")
      targets = prose.scan(INLINE).map(&:compact) + prose.scan(REFERENCE).map(&:compact)
      prose.scan(TAG) do |tag|
        tag.scan(ATTRIBUTE) do |attribute, *values|
          value = values.compact.first
          targets << (attribute.casecmp?("srcset") ? value.split(",").map { |entry| entry.split.first } : value)
        end
      end
      targets.flatten.compact.grep_v(EXTERNAL)
    end

    # Drops fenced code blocks; a fence closes only on its own character with
    # at least its own length.
    def rendered(text)
      fence = nil
      text.each_line.reject do |line|
        marker = line[FENCE, 1]
        if fence
          fence = nil if marker && marker[0] == fence[0] && marker.length >= fence.length && line.strip == marker
          true
        elsif marker
          fence = marker
          true
        end
      end.join
    end

    def inside?(member, target, members)
      path = URI.decode_uri_component(target.sub(/[?#].*\z/m, ""))
      return true if path.empty?
      return false if path.start_with?("/")

      segments = File.dirname(member).split("/") - ["."]
      path.split("/").each do |segment|
        next if segment.empty? || segment == "."
        return false if segment == ".." && segments.empty?

        segment == ".." ? segments.pop : segments << segment
      end
      resolved = segments.join("/")
      directory = members.any? { |entry| resolved.empty? || entry.start_with?("#{resolved}/") }
      path.end_with?("/") ? directory : members.include?(resolved) || directory
    end

    def markdown(archive)
      files = {}
      File.open(archive, "rb") do |io|
        Gem::Package::TarReader.new(io).each do |entry|
          next unless entry.full_name == "data.tar.gz"

          Gem::Package::TarReader.new(Zlib::GzipReader.new(StringIO.new(entry.read))) do |data|
            data.each { |file| files[file.full_name] = file.read.to_s if file.full_name.end_with?(".md") }
          end
        end
      end
      files
    end
  end

  GRPC_MEMBERS = %w[lib/connectrpc/bindings/descriptors/status.bin third_party/google/rpc/status.proto
                    third_party/google/LICENSE third_party/protobuf-LICENSE third_party/README.md].freeze
  # The health package vendors the Apache-2.0 grpc-proto schema and its notice.
  HEALTH_SCHEMA = "proto/grpc/health/v1/health.proto"
  HEALTH_SCHEMA_SHA256 = "164b670058855c6277a0511a14e2a302dd5a8ff899853ca6851b6b201a413d28"
  HEALTH_NOTICES = %w[proto/LICENSE proto/README.md].freeze
  LICENSES = { "connectrpc-health" => %w[MIT Apache-2.0].freeze }.freeze
  PROJECT = "https://github.com/jimeh/connectrpc-ruby"

  def self.licenses(name) = LICENSES.fetch(name, %w[MIT])

  # Every package shares one repository and issue tracker, and the changelog of
  # its release unit.
  def self.project_uris(name)
    unit = ReleaseUnit.owning(name) || raise("No release unit owns #{name}")
    { "source_code_uri" => PROJECT, "changelog_uri" => "#{PROJECT}/blob/main/#{unit.changelog}",
      "bug_tracker_uri" => "#{PROJECT}/issues" }
  end

  def self.documentation_uri(name)
    name == "connectrpc" ? "#{PROJECT}/tree/main/docs" : "#{PROJECT}/blob/main/gems/#{name}/README.md"
  end

  # Returns the member name after checking its pinned schema or license notice.
  def self.health_member(name, bytes)
    raise "Vendored health schema changed" if name == HEALTH_SCHEMA && Digest::SHA256.hexdigest(bytes) !=
                                                                       HEALTH_SCHEMA_SHA256
    raise "Apache license notice missing" if name == "proto/LICENSE" && !bytes.include?("Apache License")

    name
  end

  def self.check(archive, root:)
    package = Gem::Package.new(archive)
    spec = package.spec
    raise "Push host changed: #{spec.name}" unless spec.metadata["allowed_push_host"] == "https://rubygems.org"
    raise "MFA requirement lost: #{spec.name}" unless spec.metadata["rubygems_mfa_required"] == "true"
    raise "License metadata changed: #{spec.name}" unless spec.licenses == licenses(spec.name)

    uris = project_uris(spec.name)
    raise "Project URI metadata changed: #{spec.name}" unless spec.metadata.slice(*uris.keys) == uris
    unless spec.metadata["documentation_uri"] == documentation_uri(spec.name)
      raise "Documentation URI metadata changed: #{spec.name}"
    end
    raise "Type tool runtime dependency: #{spec.name}" if spec.runtime_dependencies.any? do |dependency|
      %w[rbs steep].include?(dependency.name)
    end

    license = File.binread(File.join(root, "LICENSE"))
    found_license = false
    found_executable = false
    found_grpc = []
    found_health = []
    Gem::Package::TarReader.new(File.open(archive, "rb")) do |tar|
      tar.each do |entry|
        next unless entry.full_name == "data.tar.gz"

        Gem::Package::TarReader.new(Zlib::GzipReader.new(StringIO.new(entry.read))) do |data|
          data.each do |file|
            if spec.name == "connectrpc" && GRPC_MEMBERS.include?(file.full_name)
              source = File.join(root, file.full_name)
              unless file.read == File.binread(source) && file.header.mode & 0o777 == 0o644
                raise "gRPC archive member bytes differ or mode is not 0644: #{file.full_name}"
              end

              found_grpc << file.full_name
            elsif spec.name == "connectrpc-health" && [HEALTH_SCHEMA, *HEALTH_NOTICES].include?(file.full_name)
              found_health << health_member(file.full_name, file.read.to_s)
            elsif file.full_name == "LICENSE"
              raise "Archive license differs: #{spec.name}" unless file.read == license

              found_license = true
            elsif file.full_name == "exe/protoc-gen-connectrpc-ruby"
              found_executable = true
              unless file.header.mode & 0o777 == 0o755
                raise "Archived executable mode must be 0755: #{format('%04o', file.header.mode & 0o777)}"
              end
            end
          end
        end
      end
    end
    raise "Missing archive license: #{spec.name}" unless found_license

    Links.check(archive)
    if spec.name == "connectrpc" && found_grpc.sort != GRPC_MEMBERS.sort
      raise "Missing or duplicate gRPC archive members"
    end
    raise "Missing core executable" if spec.name == "connectrpc" && !found_executable
    return unless spec.name == "connectrpc-health" && found_health.sort != [HEALTH_SCHEMA, *HEALTH_NOTICES].sort

    raise "Missing or duplicate health schema notices"
  end
end

# frozen_string_literal: true

require_relative "release_unit"

# The release unit of every gem that shares core's version.
class ReleaseTrain < ReleaseUnit
  NAME = "connectrpc"
  NAMES = DEFINITIONS.dig(NAME, :gems)
  PLATFORMS = DEFINITIONS.dig(NAME, :platforms)
  GUIDES = DEFINITIONS.dig(NAME, :guides)
  VERSION_FILES = NAMES.to_h { |gem| [gem, version_file(gem)] }.freeze

  def initialize(root = ROOT)
    super(NAME, root)
  end
end

# frozen_string_literal: true

require_relative "environment"

module Bench
  # Where a tool writes its results.
  module Output
    module_function

    # given: an --out directory, which must be new or empty so that two runs
    # never mix, or nil for a new directory of that name under vendor/bench.
    def directory(given, name)
      return File.join(ROOT, "vendor/bench", name) unless given

      directory = File.expand_path(given)
      raise ArgumentError, "#{given} is not an empty directory" if
        File.exist?(directory) && !(File.directory?(directory) && Dir.empty?(directory))

      directory
    end
  end
end

# frozen_string_literal: true

require_relative "environment"

module Bench
  # Where a tool writes its results.
  module Output
    module_function

    # given: an --out directory, which must be new or empty so that two runs
    # never mix, or nil for a new directory of that name under vendor/bench.
    # A tool works in .work/<name> beside its results and deletes that at the
    # end, so it must not exist either.
    def directory(given, name)
      return File.join(ROOT, "vendor/bench", name) unless given

      directory = File.expand_path(given)
      raise ArgumentError, "#{given} is not an empty directory" if
        File.exist?(directory) && !(File.directory?(directory) && Dir.empty?(directory))

      work = File.join(File.dirname(directory), ".work", File.basename(directory))
      raise ArgumentError, "#{work} exists, and the run would use and delete it" if File.exist?(work)

      directory
    end
  end
end

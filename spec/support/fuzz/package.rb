# frozen_string_literal: true

module Fuzz
  # Properties another package's specs declare over a corpus file this
  # process shares, such as connect_head.jsonl, which the NetHTTP, Async and
  # hyper readers all read. Their rows are known here without running here.
  def self.elsewhere = @elsewhere ||= Hash.new { |hash, target| hash[target] = [] }

  # Packages whose specs run properties through this harness, by spec path
  # prefix: the focused task that replays them, which takes spec paths
  # relative to the gem, and their failure directory (D7). Core's are
  # `mise run fuzz` and vendor/fuzz/failures.
  module Package
    ENTRIES = {
      "gems/connectrpc-async/" => { task: "async:fuzz", failures: "vendor/async/fuzz/failures" }
    }.freeze

    module_function

    def of(file) = ENTRIES.find { |prefix, _| file&.start_with?(prefix) }
    def failures(file) = of(file)&.last&.fetch(:failures) || "vendor/fuzz/failures"

    # The task and spec path that replay a property declared in file.
    def replay(file)
      prefix, entry = of(file)
      prefix ? [entry[:task], file.delete_prefix(prefix)] : ["fuzz", file]
    end
  end
end

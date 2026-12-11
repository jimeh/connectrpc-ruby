# frozen_string_literal: true

# Runs the Async property specs (tagged :fuzz, spec/*_fuzz_spec.rb) alone,
# under the Async bundle, as the root scripts/fuzz.rb does for core. RSpec
# arguments pass through, with spec paths relative to the gem; when RSpec's
# own parser finds no spec path among them, every spec/*_fuzz_spec.rb file is
# added.
#   ruby scripts/run.rb fuzz [RSPEC ARGS...]
require "rspec/core"

Dir.chdir(File.expand_path("..", __dir__))
args = ["--tag", "fuzz", *ARGV]
paths = RSpec::Core::Parser.parse(args.dup)[:files_or_directories_to_run]
args.concat(Dir.glob("spec/*_fuzz_spec.rb")) if paths.empty?
ARGV.replace(args)
RSpec::Core::Runner.invoke

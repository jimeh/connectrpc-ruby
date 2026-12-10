# frozen_string_literal: true

# Runs the core property specs (tagged :fuzz) alone, under the bundle. RSpec
# arguments pass through; when RSpec's own parser finds no spec path among
# them, every spec/fuzz_*_spec.rb file is added, since RSpec loads every file
# it finds before it filters by tag. RSpec's --pattern cannot do this: with
# it, RSpec also loads every pattern match beside an explicit path, so a
# file:line selection would run the other files whole.
#   bundle exec ruby scripts/fuzz.rb [RSPEC ARGS...]
require "rspec/core"

Dir.chdir(File.expand_path("..", __dir__))
args = ["--tag", "fuzz", *ARGV]
paths = RSpec::Core::Parser.parse(args.dup)[:files_or_directories_to_run]
args.concat(Dir.glob("spec/fuzz_*_spec.rb")) if paths.empty?
ARGV.replace(args)
RSpec::Core::Runner.invoke

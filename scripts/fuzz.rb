# frozen_string_literal: true

# Runs the core property specs (tagged :fuzz) alone. RSpec arguments pass
# through; without a spec path it runs every spec/fuzz_*_spec.rb file, since
# RSpec loads every matching file before it filters by tag. RSpec's --pattern
# cannot do this: with it, RSpec also loads every pattern match beside an
# explicit path, so a file:line selection would run the other files whole.
#   ruby scripts/fuzz.rb [RSPEC ARGS...]
require "rbconfig"

SPEC_PATH = %r{\A(?:\./)?spec/(?:\S+/)?(?:[^/\s]+_spec\.rb(?::[\d:]+|\[[\d:,]+\])?)?\z}

root = File.expand_path("..", __dir__)
args = ARGV.dup
args.concat(Dir.glob("spec/fuzz_*_spec.rb", base: root).sort) unless args.any? { |arg| SPEC_PATH.match?(arg) }
Dir.chdir(root)
exec(RbConfig.ruby, "-S", "bundle", "_4.0.23_", "exec", "rspec", "--tag", "fuzz", *args)

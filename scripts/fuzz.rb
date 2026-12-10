# frozen_string_literal: true

# Runs the core property specs (tagged :fuzz) alone. RSpec arguments pass
# through; without a spec path it runs every spec/fuzz_*_spec.rb file, since
# RSpec loads every matching file before it filters by tag.
#   ruby scripts/fuzz.rb [RSPEC ARGS...]
require "rbconfig"

root = File.expand_path("..", __dir__)
args = ARGV.dup
path_given = args.any? { |arg| !arg.start_with?("-") && File.exist?(File.expand_path(arg[/\A[^:\[]+/], root)) }
args.concat(Dir.glob("spec/fuzz_*_spec.rb", base: root).sort) unless path_given
Dir.chdir(root)
exec(RbConfig.ruby, "-S", "bundle", "_4.0.23_", "exec", "rspec", "--tag", "fuzz", *args)

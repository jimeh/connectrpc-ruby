# frozen_string_literal: true

module FuzzCampaign
  # The Async campaign lane (docs/plans/fuzzing.md Phase 6): the Async
  # package's property specs (gems/connectrpc-async/spec/*_fuzz_spec.rb) under
  # the Async bundle, with the same supervisor, deadlines, campaign helper
  # and report as the core lane. The worker is RSpec through
  # gems/connectrpc-async/scripts/run.rb with
  # gems/connectrpc-async/spec/support/fuzz_campaign.rspec, which replaces the
  # package's .rspec, so spec_helper and SimpleCov never load. The report goes
  # to vendor/async/fuzz/campaign/<ruby>/. Arguments go to RSpec, with spec
  # paths relative to the gem.
  #   ruby scripts/fuzz_campaign.rb --lane async [RSPEC ARGS...]
  module Async
    # The lane's default case multiplier, 225,000 generated cases, sized to
    # run in well under the run deadline (see
    # docs/development.md#async-fuzz-campaign for the measured run time).
    CASES = 150
    PACKAGE = "gems/connectrpc-async"
    OPTIONS = "spec/support/fuzz_campaign.rspec"

    module_function

    def main(arguments, env)
      settings = FuzzCampaign.read_settings(env, cases: CASES)
      directory = File.join(ROOT, "vendor/async/fuzz/campaign", RUBY_VERSION)
      command = [RbConfig.ruby, File.join(ROOT, PACKAGE, "scripts/run.rb"), "exec", "rspec", "--options", OPTIONS,
                 *arguments]
      FuzzCampaign.finish(Supervisor.new(directory: directory, settings: settings, command: command,
                                         filtered: !arguments.empty?, lane: LANE))
    end

    # The supervisor's view of the Async lane: the core lane's records and
    # checks, its own title and tasks, and spec paths relative to the gem.
    class Lane < Lanes::Core
      def title = "Async fuzz campaign on Ruby #{RUBY_VERSION}"
      def reproduce_task = "async:fuzz:campaign"
      def replay_task = "async:fuzz"
      def replay_hint = "mise run async:fuzz -- <spec file>"
      def spec_path(file) = file.delete_prefix("#{PACKAGE}/")
    end

    LANE = Lane.new.freeze
  end
end

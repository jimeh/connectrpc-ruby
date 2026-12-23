# frozen_string_literal: true

module Bench
  # The hardening probes (docs/plans/hardening-probes.md).
  module Hardening
    # What runs: every probe on every host in every configuration it applies
    # to, with the windows each probe measures.
    module Matrix
      # kind: :frame_flood keeps the control queue condition, :stall replaces
      # the sibling conditions. attack: the attack window in seconds, per
      # configuration where it differs from default.
      Probe = Data.define(:id, :kind, :attack, :hosts) do
        def attack_for(configuration) = attack.fetch(configuration) { attack.fetch("default") }
      end
      HOSTS = %w[async falcon].freeze
      PROBES = [
        ["rapid-reset", :reset_flood], ["malformed-flood", :reset_flood], ["ping-flood", :frame_flood],
        ["settings-flood", :frame_flood], ["priority-flood", :frame_flood], ["window-update-flood", :frame_flood],
        ["empty-data-flood", :frame_flood], ["large-list-flood", :frame_flood],
        ["hpack-bomb", :fatal_bomb], ["hpack-bomb-frame", :bomb], ["hpack-integer", :fatal_bomb],
        ["stalled-bodies", :stall, { "default" => 20, "recommended-tls" => 40, "recommended-mtls" => 40 }],
        ["idle-sockets", :idle, { "default" => 70 }], ["http1-head-flood", :http1, { "default" => 10 }, %w[falcon]]
      ].to_h do |id, kind, attack = { "default" => 10 }, hosts = HOSTS|
        [id, Probe.new(id, kind, attack, hosts)]
      end.freeze

      Configuration = Data.define(:id, :mtls, :processes, :options)
      RECOMMENDED = { "request_body_deadline" => 30, "max_concurrent_streams" => 32, "max_requests" => 128 }.freeze
      CONFIGURATIONS = [
        Configuration.new("default", false, 1, {}.freeze),
        Configuration.new("recommended-tls", false, 2, RECOMMENDED),
        Configuration.new("recommended-mtls", true, 2, RECOMMENDED)
      ].to_h { |configuration| [configuration.id, configuration] }.freeze

      # Both hosts' defaults, which stalled-bodies needs to fill every slot.
      HOST_DEFAULTS = { "max_concurrent_streams" => 100, "max_requests" => 128 }.freeze

      BASELINE_S = 5
      TAIL_S = 10
      # The Go side's own deadline allows this much beyond its windows; the
      # supervisor waits a little longer before it calls the side hung.
      SLACK_S = 20
      SUPERVISOR_SLACK_S = 8

      Run = Data.define(:host, :configuration, :probe) do
        def id = "#{host} #{configuration.id} #{probe.id}"
        def attack_s = probe.attack_for(configuration.id)
        def windows_s = BASELINE_S + attack_s + TAIL_S
        def deadline_s = windows_s + SLACK_S
      end

      module_function

      def runs(hosts: HOSTS, configurations: CONFIGURATIONS.keys, probes: PROBES.keys)
        every = HOSTS.intersection(hosts).product(CONFIGURATIONS.values, PROBES.values)
        every.filter_map do |host, configuration, probe|
          next unless configurations.include?(configuration.id) && probes.include?(probe.id)

          Run.new(host, configuration, probe) if probe.hosts.include?(host)
        end
      end
    end
  end
end

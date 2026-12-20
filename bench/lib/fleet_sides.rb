# frozen_string_literal: true

require_relative "fleet"
require_relative "reconcile"

module Bench
  # The real sides of fleet runs (docs/plans/benchmarks.md, D10), mixed into
  # Sides. A direct run has the Go peer's `fleet` mode on the server set and
  # the Ruby client on the client set; a held run has the Ruby host on the
  # server set and the Go peer's `subscribe` mode on the driver set, or the
  # client set without one.
  module FleetSides
    # The plants each side takes, by its role and the run's workload. Both
    # designs have idle runs, whose server side takes none.
    FLEET_PLANTS = {
      server: { "call" => %w[corrupt status], "broadcast" => %w[miss duplicate], "one" => %w[miss duplicate],
                "reconnect" => %w[miss duplicate] },
      client: { "call" => %w[miss duplicate extra_connection], "idle" => %w[extra_connection],
                "streams" => %w[miss extra_connection] },
      driver: %w[broadcast one idle reconnect].to_h { |workload| [workload, %w[missing_stream]] }
    }.freeze

    private

    def fleet_run(group, entry, work)
      parameters = Fleet.parameters(group.fleet, entry)
      if group.fleet.design == "direct"
        [fleet_server(group, parameters, work), fleet_client(group, entry, parameters, work)]
      else
        [fleet_host(group, entry, parameters, work), fleet_subscriber(group, parameters, work)]
      end
    end

    def fleet_planted_roles(group, entry)
      server, client = fleet_run(group, entry, "")
      driver = entry.kind == :host ? :driver : :client
      { server: server, driver => client }.select { |_role, spec| spec.config["plant"] }.keys
    end

    def fleet_plant(role, group) = plant(role, FLEET_PLANTS.fetch(role).fetch(group.fleet.workload, []))

    def fleet_server(group, parameters, work)
      config = { "servers" => parameters["servers"], "max_streams" => parameters["streams_per_connection"],
                 "faulty" => Fleet.faulty(parameters),
                 "fault" => parameters["fault"], "origins_path" => File.join(work, Fleet::ORIGINS_FILE),
                 "ledger_path" => File.join(work, Reconcile::LEDGER_FILE),
                 "connections_path" => File.join(work, Reconcile::CONNECTIONS_FILE),
                 "cert_file" => @certificates.fetch(:cert_file), "key_file" => @certificates.fetch(:key_file),
                 "plant" => fleet_plant(:server, group) }.compact
      SideSpec.new(name: "Go fleet server", role: :server, command: [*taskset(:server), self.class::PEER, "fleet"],
                   env: go_env(:server), chdir: ROOT, config: config)
    end

    def fleet_client(group, entry, parameters, work)
      package = Matrix::VARIANTS.fetch(entry.variant).package
      command, chdir, env = ruby_command(package, package == :async ? "fleet_async_client" : "fleet_client")
      keys = %w[state threads fault call_timeout_s keepalive_s streams streams_per_connection]
      config = parameters.slice(*keys).merge(
        "faulty" => Fleet.faulty(parameters), "payload" => group.payload_bytes,
        "origins_path" => File.join(work, Fleet::ORIGINS_FILE), "records_path" => File.join(work, "client.calls"),
        "streams_path" => (File.join(work, Fleet::STREAMS_FILE) if parameters["streams"]),
        "ca_file" => @certificates.fetch(:ca_file), "plant" => fleet_plant(:client, group)
      ).compact
      SideSpec.new(name: "Ruby #{entry.id} client", role: :client, command: command, env: env, chdir: chdir,
                   config: config, engine: requested_engine(entry))
    end

    def fleet_host(group, entry, parameters, work)
      host = Matrix::HOSTS.fetch(entry.variant)
      command, chdir, env = ruby_command(host.package, "fleet_host", role: :server)
      config = parameters.slice("servers", "workload", "slot_ns", "keepalive_s", *Fleet::HOST_LIMITS.keys).merge(
        "host" => host.id, "package" => host.package.to_s, "payload" => group.payload_bytes, "work" => work,
        "cert_file" => @certificates.fetch(:cert_file), "key_file" => @certificates.fetch(:key_file),
        "plant" => fleet_plant(:server, group)
      ).compact
      SideSpec.new(name: "Ruby #{entry.id} host", role: :server, command: command, env: env, chdir: chdir,
                   config: config, engine: requested_engine(entry))
    end

    def fleet_subscriber(group, parameters, work)
      config = parameters.slice("servers", "workload").merge(
        "payload" => group.payload_bytes, "work" => work, "ca_file" => @certificates.fetch(:ca_file),
        "plant" => fleet_plant(:driver, group)
      ).compact
      SideSpec.new(name: "Go subscriber", role: :client, command: [*taskset(:driver), self.class::PEER, "subscribe"],
                   env: go_env(:driver), chdir: ROOT, config: config)
    end
  end
end

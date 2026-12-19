# frozen_string_literal: true

require_relative "../engine"
require_relative "../hardening/matrix"
require_relative "../matrix"
require_relative "../sides"

module Bench
  # The HTTP/2 engine gate's measurements (docs/plans/http2-engine.md, D8;
  # docs/development.md, "HTTP/2 engine gate").
  module Gate
    COMMAND = "mise run bench:gate --"

    # One invocation of a measuring tool: one bench group, or the whole load
    # soak or probe matrix, on one Ruby in one pass. An added unit measures
    # more rounds of a cell. rounds is nil for a tool without rounds.
    Unit = Data.define(:pass, :engine, :ruby, :item, :group, :rounds, :added) do
      def name = group ? group.id : item
      def cell = "#{ruby}/#{name}"
      def id = "pass#{pass}-#{ruby}-#{name}#{'-added' if added}"
    end

    # The units that count only together: the passes of one cell, back to back,
    # with its first or its added rounds. Each probe run is one of its own.
    Block = Data.define(:id, :units) do
      def cell = units.first.cell
      def item = units.first.item
    end

    # What one gate directory measures, from its settings: a Hash with string
    # keys, as gate.json holds it.
    class Plan
      ENGINE_ORDERS = [%w[upstream upstream], %w[upstream owned owned upstream]].freeze
      BENCH_VARIANTS = { "server" => %w[async-host falcon-h2], "client" => %w[threaded per-call],
                         "memory" => %w[async-host falcon-h2 async-idle async-streams] }.freeze
      # Rounds of a bench group in each pass, and those that Store#settle adds.
      ROUNDS = 3
      ADDED_ROUNDS = 2
      ITEMS = [*BENCH_VARIANTS.keys, "soak", "hardening"].freeze
      MEMORY_KINDS = %i[push_idle push_broadcast fleet_idle fleet_streams].freeze
      DEFAULTS = { "engines" => %w[upstream upstream], "rubies" => Matrix::RUBIES, "cpus" => {}, "rounds" => ROUNDS,
                   "items" => ITEMS, "groups" => nil, "machine" => nil }.freeze
      # The roles whose engine the non-bench tools measure, per package.
      TOOL_ROLES = { "soak" => { async: Engine::ROLES, falcon: %w[server] },
                     "hardening" => { async: %w[server], falcon: %w[server] } }.freeze

      # Whether the client and the server have CPU sets without a CPU in
      # common.
      def self.separated?(cpus)
        client, server = cpus.values_at("client", "server").map { |list| cpu_numbers(list) }
        client.any? && server.any? && !client.intersect?(server)
      end

      def self.cpu_numbers(list)
        list.to_s.split(",").flat_map { |part| Range.new(*part.split("-").map(&:to_i).minmax).to_a }
      end
      private_class_method :cpu_numbers

      attr_reader :settings

      # extended: the cells measured with ADDED_ROUNDS more rounds.
      def initialize(settings, extended: [])
        @settings = DEFAULTS.merge(settings.compact)
        @extended = extended
        @settings["items"] = ITEMS & @settings["items"]
        raise ArgumentError, "choose engines #{ENGINE_ORDERS.map { |order| order.join(',') }.join(' or ')}" unless
          ENGINE_ORDERS.include?(engines)
        raise ArgumentError, "rounds must be positive" unless @settings["rounds"].positive?
        raise ArgumentError, "nothing is selected" if units.empty?
      end

      def engines = @settings["engines"]
      def rubies = @settings["rubies"]
      def items = @settings["items"]
      def compares? = engines.include?("owned")

      # One cell after the other, each with its passes back to back, so that a
      # slow drift of the machine hardly moves them apart. Within a cell, a
      # comparison's order (upstream, owned, owned, upstream) counterbalances
      # the rest. Added rounds follow every cell's first ones.
      def units
        @units ||= begin
          first = rubies.product(work).flat_map { |ruby, (item, group)| passes(ruby, item, group) }
          first + first.select { |unit| @extended.include?(unit.cell) }
                       .map { |unit| unit.with(rounds: ADDED_ROUNDS, added: true) }
        end
      end

      def blocks
        @blocks ||= units.group_by { |unit| block_id(unit) }.map { |id, members| Block.new(id, members) }
      end

      def groups(item) = work.filter_map { |name, group| group if name == item }

      # The taskset CPU lists that the unit's tool gets, by role. The soak takes
      # none.
      def cpus(unit)
        cpus = @settings["cpus"]
        case unit.item
        when "soak" then {}
        when "hardening" then { "server" => cpus["server"], "driver" => cpus["driver"] || cpus["client"] }.compact
        else cpus
        end
      end

      # [command, environment] of the tool writing into the directory.
      def command(unit, directory)
        bin = sides(unit.ruby, unit.engine).ruby_bin
        case unit.item
        when "soak"
          # The soak has no --ruby and no pinning; it runs on its own Ruby.
          [[File.join(bin, "ruby"), "scripts/load_soak.rb", "--engine", unit.engine, "--out", directory],
           { "PATH" => "#{bin}#{File::PATH_SEPARATOR}#{ENV.fetch('PATH', '')}" }]
        when "hardening" then [tool("hardening", unit, directory), {}]
        else
          [[*tool("bench", unit, directory), "--rounds", unit.rounds.to_s,
            "--variant", BENCH_VARIANTS.fetch(unit.item).join(","), "--no-references", unit.group.id], {}]
        end
      end

      # Why the units cannot run here, checked before anything starts.
      def problems
        refusals = Fleet.refusals(units.filter_map(&:group).uniq(&:id), Environment.limits)
        units.group_by { |unit| [unit.ruby, unit.engine] }.each do |(ruby, engine), selected|
          checked = sides(ruby, engine)
          groups = selected.filter_map(&:group)
          refusals |= checked.missing(groups) if groups.any?
          TOOL_ROLES.slice(*selected.map(&:item)).each_value { |roles| refusals |= checked.unready(roles) }
        end
        refusals
      end

      # A run command with these settings, quoted for a shell.
      def run_command(directory, *extra)
        options = { "engines" => engines, "ruby" => rubies, "cpus" => cpu_list(@settings["cpus"]),
                    "rounds" => [@settings["rounds"]], "items" => items, "groups" => @settings["groups"],
                    "machine" => [@settings["machine"]].compact }
        arguments = options.reject { |_, values| values.to_a.empty? }
                           .flat_map { |name, values| ["--#{name}", values.join(",")] }
        "#{COMMAND} run #{[directory, *arguments, *extra].map { |argument| quote(argument) }.join(' ')}"
      end

      def sides(ruby, engine) = Sides.new(ruby: ruby, engine: engine, cpus: @settings["cpus"])

      private

      # The probe matrix runs once per engine: its conditions are absolute
      # limits, not comparisons of two passes.
      def passes(ruby, item, group)
        engines.each_with_index.filter_map do |engine, index|
          next if item == "hardening" && engines.index(engine) != index

          Unit.new(index + 1, engine, ruby, item, group, (@settings["rounds"] if group), false)
        end
      end

      def block_id(unit)
        unit.item == "hardening" ? unit.id : "#{unit.ruby}-#{unit.name}#{'-added' if unit.added}"
      end

      def quote(argument)
        argument.match?(%r{\A[\w.,:=@%/+-]+\z}) ? argument : "'#{argument.gsub("'", "'\\\\''")}'"
      end

      def tool(name, unit, directory)
        command = [RbConfig.ruby, "scripts/#{name}.rb", "--engine", unit.engine, "--ruby", unit.ruby,
                   "--out", directory, "--label", unit.id]
        command.push("--cpus", cpu_list(cpus(unit)).join(",")) unless cpus(unit).empty?
        command.push("--machine", @settings["machine"]) if @settings["machine"]
        command
      end

      # The tools' own form, where a CPU list inside a pair uses semicolons.
      def cpu_list(cpus) = cpus.map { |role, list| "#{role}=#{list.tr(',', ';')}" }

      def work
        @work ||= begin
          selected = items.flat_map do |item|
            BENCH_VARIANTS.key?(item) ? bench_groups(item).map { |group| [item, group] } : [[item, nil]]
          end
          unmatched = Array(@settings["groups"]).find do |pattern|
            selected.none? { |_, group| group && File.fnmatch?(pattern, group.id) }
          end
          raise ArgumentError, "no selected group matches #{unmatched.inspect}" if unmatched

          selected
        end
      end

      def bench_groups(item)
        groups = Matrix.without_references(Matrix.filter(gate_groups(item), BENCH_VARIANTS.fetch(item)))
        patterns = @settings["groups"]
        return groups unless patterns

        groups.select { |group| patterns.any? { |pattern| File.fnmatch?(pattern, group.id) } }
      end

      def gate_groups(item)
        case item
        when "server" then Matrix.phase2.select { |group| %i[host_warm host_fresh].include?(group.kind) }
        when "client" then Matrix.phase1.select { |group| %i[warm fresh].include?(group.kind) }
        when "memory" then Matrix.fleet.select { |group| MEMORY_KINDS.include?(group.kind) }
        end
      end
    end
  end
end

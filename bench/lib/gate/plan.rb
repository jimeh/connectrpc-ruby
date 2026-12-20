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

    # One invocation of a measuring tool: some rounds of one bench group, one
    # load soak, which is one round, or the whole probe matrix, which has none;
    # on one Ruby in one pass. stage: nil for a cell's first rounds, "added" for
    # its extension, and "repeat1" and so on for all rounds measured again.
    Unit = Data.define(:pass, :engine, :ruby, :item, :group, :rounds, :stage) do
      def name = group ? group.id : item
      def cell = "#{ruby}/#{name}"
      def count = rounds&.size
      def id = "pass#{pass}-#{ruby}-#{name}#{"-round#{rounds.first}" if item == 'soak'}#{"-#{stage}" if stage}"
    end

    # The units that count only together: the passes of one cell, back to back,
    # in one stage. Each probe run is one of its own.
    Block = Data.define(:id, :units) do
      def stage = units.first.stage
      def cell = units.first.cell
      def item = units.first.item
    end

    # What one gate directory measures, from its settings: a Hash with string
    # keys, as gate.json holds it.
    class Plan
      ENGINE_ORDERS = [%w[upstream upstream], %w[upstream owned owned upstream]].freeze
      BENCH_VARIANTS = { "server" => %w[async-host falcon-h2], "client" => %w[threaded per-call],
                         "memory" => %w[async-host falcon-h2 async-idle async-streams] }.freeze
      # The speed groups that the gate compares, by default and to be complete.
      # --full adds the rest of the matrix.
      GATE_SPEED_GROUPS = %w[*-16b-c1 *-1k-c1 *-1k-c64 *-64k-c8 *-1m-c8].freeze
      SPEED_ITEMS = %w[server client].freeze
      # Rounds of a cell in each pass, and those that Store#settle adds.
      ROUNDS = 3
      ADDED_ROUNDS = 2
      ITEMS = [*BENCH_VARIANTS.keys, "soak", "hardening"].freeze
      SOAK = { "duration" => 20, "roll_every" => 6, "seed" => 342 }.freeze
      MEMORY_KINDS = %i[push_idle push_broadcast fleet_idle fleet_streams].freeze
      DEFAULTS = { "engines" => %w[upstream upstream], "rubies" => Matrix::RUBIES, "cpus" => {}, "rounds" => ROUNDS,
                   "items" => ITEMS, "full" => false, "groups" => nil, "machine" => nil }.freeze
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

      # extended: the cells measured with ADDED_ROUNDS more rounds. repeats: how
      # often a cell is measured again from the start, with all of its rounds.
      def initialize(settings, extended: [], repeats: {})
        @settings = DEFAULTS.merge(settings.compact)
        @extended = extended
        @repeats = repeats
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
      # the rest. Added rounds follow every cell's first ones, and repeats those.
      def units
        @units ||= begin
          first = @settings["rounds"]
          all = first + ADDED_ROUNDS
          stages = [rounds(1..first), rounds((first + 1)..all, "added") { |cell| @extended.include?(cell) }]
          (1..@repeats.values.max.to_i).each do |number|
            stages << rounds(1..all, "repeat#{number}") { |cell| @repeats.fetch(cell, 0) >= number }
          end
          stages.flatten
        end
      end

      def blocks
        @blocks ||= units.group_by { |unit| block_id(unit) }.map { |id, members| Block.new(id, members) }
      end

      # The blocks of each complete measurement of a cell: the first one with its
      # extension, if any, then every repeat.
      def measurements(cell)
        repeats, first = blocks.select { |block| block.cell == cell }
                               .partition { |block| block.stage.to_s.start_with?("repeat") }
        [first, *repeats.map { |block| [block] }]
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
          schedule = SOAK.flat_map { |name, value| ["--#{name.tr('_', '-')}", value.to_s] }
          [[File.join(bin, "ruby"), "scripts/load_soak.rb", "--engine", unit.engine, *schedule, "--out", directory],
           { "PATH" => "#{bin}#{File::PATH_SEPARATOR}#{ENV.fetch('PATH', '')}" }]
        when "hardening" then [tool("hardening", unit, directory), {}]
        else
          [[*tool("bench", unit, directory), "--rounds", unit.count.to_s,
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

      # What the selection leaves out of the whole gate. Groups beyond the
      # gate's own count neither for nor against it.
      def omissions
        missing = (Matrix::RUBIES - rubies).map { |ruby| "Ruby #{ruby}" } + (ITEMS - items).map { |item| "item #{item}" }
        missing + (items & BENCH_VARIANTS.keys).filter_map do |item|
          every, selected = [Plan.new({ "items" => [item] }), self].map { |plan| plan.groups(item).map(&:id) }
          left = every - selected
          "#{left.size} of #{every.size} #{item} groups" if left.any?
        end
      end

      # A run command with these settings, quoted for a shell.
      def run_command(directory, *extra)
        options = { "engines" => engines, "ruby" => rubies, "cpus" => cpu_list(@settings["cpus"]),
                    "rounds" => [@settings["rounds"]], "items" => items, "groups" => @settings["groups"],
                    "machine" => [@settings["machine"]].compact }
        arguments = options.reject { |_, values| values.to_a.empty? }
                           .flat_map { |name, values| ["--#{name}", values.join(",")] }
        arguments << "--full" if @settings["full"]
        "#{COMMAND} run #{[directory, *arguments, *extra].map { |argument| quote(argument) }.join(' ')}"
      end

      def sides(ruby, engine) = Sides.new(ruby: ruby, engine: engine, cpus: @settings["cpus"])

      private

      # The units of a stage, of the cells that the block selects.
      def rounds(range, stage = nil)
        rubies.product(work).flat_map { |ruby, (item, group)| passes(ruby, item, group, range, stage) }
              .select { |unit| !block_given? || yield(unit.cell) }
      end

      # The probe matrix runs once per engine: its conditions are absolute
      # limits, not comparisons of two passes.
      def passes(ruby, item, group, range, stage)
        engines.each_with_index.flat_map do |engine, index|
          parts = case item
                  when "hardening" then engines.index(engine) == index ? [nil] : []
                  when "soak" then range.map { |round| round..round }
                  else [range]
                  end
          parts.map { |rounds| Unit.new(index + 1, engine, ruby, item, group, rounds, stage) }
        end
      end

      def block_id(unit)
        unit.item == "hardening" ? unit.id : "#{unit.ruby}-#{unit.name}#{"-#{unit.stage}" if unit.stage}"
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
          if unmatched
            raise ArgumentError, "no selected group matches #{unmatched.inspect}" \
                                 "#{'; --full adds the groups that the gate leaves out' unless @settings['full']}"
          end

          selected
        end
      end

      def bench_groups(item)
        groups = Matrix.without_references(Matrix.filter(gate_groups(item), BENCH_VARIANTS.fetch(item)))
        groups = matching(groups, GATE_SPEED_GROUPS) if SPEED_ITEMS.include?(item) && !@settings["full"]
        @settings["groups"] ? matching(groups, @settings["groups"]) : groups
      end

      def matching(groups, patterns)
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

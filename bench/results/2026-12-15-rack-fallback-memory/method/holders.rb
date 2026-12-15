# frozen_string_literal: true

# Reads one heap dump pair from probe.rb's dump probe (taken while the load
# runs) and prints JSON: which objects the full GC between the two dumps
# freed, split into old (promoted) and young, by class; which of the freed
# old objects head their clusters, that is no other freed object references
# them; the referrer chains of freed and surviving payload-sized strings;
# and what survives the full GC. Usage:
#
#   ruby holders.rb LIVE_DUMP GC_DUMP [MIN_STRING_BYTES]
require "json"

module Holders # rubocop:disable Metrics/ModuleLength
  Node = Struct.new(:type, :klass, :old, :memsize, :bytesize, :refs, :label)

  module_function

  def load(path)
    nodes = {}
    names = {}
    roots = Hash.new { |hash, key| hash[key] = [] }
    File.foreach(path) do |line|
      row = JSON.parse(line)
      if row["type"] == "ROOT"
        row["references"].each { |child| roots[child] << "ROOT(#{row['root']})" }
        next
      end

      address = row["address"]
      names[address] = row["name"] if row["name"] && %w[CLASS MODULE].include?(row["type"])
      label = row["struct"] || row["imemo_type"]
      nodes[address] = Node.new(row["type"], row["class"], row.dig("flags", "old") ? true : false,
                                row["memsize"].to_i, row["bytesize"], row["references"] || [], label)
    end
    [nodes, names, roots]
  end

  def name(node, names)
    base = node.klass ? names.fetch(node.klass, node.type) : node.type
    node.label ? "#{base}(#{node.label})" : base
  end

  def tally(addresses, nodes, names, top = 25)
    table = Hash.new { |hash, key| hash[key] = [0, 0] }
    addresses.each do |address|
      node = nodes.fetch(address)
      entry = table[name(node, names)]
      entry[0] += 1
      entry[1] += node.memsize
    end
    table.sort_by { |_key, (_count, bytes)| -bytes }.first(top)
         .map { |key, (count, bytes)| { "class" => key, "count" => count, "memsize" => bytes } }
  end

  def referrers(nodes, within)
    parents = Hash.new { |hash, key| hash[key] = [] }
    within.each do |address|
      nodes.fetch(address).refs.each { |child| parents[child] << address if within.include?(child) }
    end
    parents
  end

  # The class path from a cluster's head down to the object, following the
  # first referrer at each step.
  def chain(address, parents, nodes, names, limit = 12)
    path = [name(nodes.fetch(address), names)]
    seen = Set[address]
    current = address
    limit.times do
      parent = parents[current].find { |candidate| !seen.include?(candidate) }
      break unless parent

      seen << parent
      path.unshift(name(nodes.fetch(parent), names))
      current = parent
    end
    path.join(" > ")
  end

  def report(live_path, gc_path, min_bytes)
    nodes, names = load(live_path)
    after, after_names, after_roots = load(gc_path)
    freed = nodes.keys.to_set - after.keys
    freed_old = freed.select { |address| nodes.fetch(address).old }.to_set
    freed_young = freed - freed_old
    parents = referrers(nodes, freed)
    heads = freed_old.reject { |address| parents[address].any? }
    big = ->(set, table) { set.select { |address| table.fetch(address).bytesize.to_i >= min_bytes } }
    after_parents = referrers(after, after.keys.to_set)
    {
      "objects" => { "live_dump" => nodes.size, "after_gc" => after.size, "freed_old" => freed_old.size,
                     "freed_young" => freed_young.size },
      "memsize" => { "live_dump" => nodes.values.sum(&:memsize), "after_gc" => after.values.sum(&:memsize),
                     "freed_old" => freed_old.sum { |address| nodes.fetch(address).memsize },
                     "freed_young" => freed_young.sum { |address| nodes.fetch(address).memsize } },
      "freed_old_by_class" => tally(freed_old, nodes, names),
      "freed_young_by_class" => tally(freed_young, nodes, names, 10),
      "freed_old_heads" => tally(heads, nodes, names, 15),
      "freed_strings" => chains(big.call(freed, nodes), parents, nodes, names),
      "surviving_strings" => chains(big.call(after.keys, after), after_parents, after, after_names),
      "after_gc_by_class" => tally(after.keys, after, after_names, 15),
      "finished_tasks" => finished_tasks(after, after_names, after_parents, after_roots)
    }
  end

  # Reachable Async tasks that have finished: no fiber and no block left,
  # only their promise and list links. Reports what their promises hold,
  # and the chains they form through task-to-task references, with the
  # class of whatever holds each chain's first task (ROOT(...) for a VM
  # root, such as a thread's machine stack).
  def finished_tasks(nodes, names, parents, roots)
    task = ->(address) { name(nodes.fetch(address), names) == "Async::Task" }
    finished = nodes.keys.select do |address|
      task.call(address) && nodes.fetch(address).refs.none? do |child|
        node = nodes[child]
        node && (node.label == "fiber" || (node.type == "DATA" && name(node, names).start_with?("Proc")))
      end
    end.to_set
    values = Hash.new(0)
    finished.each do |address|
      promise = nodes.fetch(address).refs.find { |child| nodes[child] && name(nodes[child], names) == "Async::Promise" }
      nodes.fetch(promise).refs.each { |child| values[name(nodes.fetch(child), names)] += 1 if nodes[child] } if promise
    end
    next_task = finished.to_h do |address|
      [address, nodes.fetch(address).refs.find { |child| finished.include?(child) }]
    end
    heads = finished.reject { |address| parents[address].any? { |parent| finished.include?(parent) } }
    lengths = heads.map do |head|
      length = 0
      current = head
      seen = Set.new
      while current && seen.add?(current)
        length += 1
        current = next_task[current]
      end
      [head, length]
    end
    holders = Hash.new(0)
    lengths.each do |head, length|
      next if length < 2

      holders[(parents[head].map { |parent| name(nodes.fetch(parent), names) } + roots[head]).sort.join("+")] += length
    end
    { "count" => finished.size, "promise_values" => values.sort_by { |_key, count| -count }.to_h,
      "chains" => lengths.count { |_head, length| length >= 2 },
      "longest_chain" => lengths.map(&:last).max || 0,
      "tasks_in_chains_by_head_holder" => holders.sort_by { |_key, count| -count }.first(8).to_h }
  end

  def chains(addresses, parents, nodes, names)
    addresses.group_by { |address| [nodes.fetch(address).old, chain(address, parents, nodes, names)] }
             .map { |(old, path), group| { "old" => old, "count" => group.size, "chain" => path } }
             .sort_by { |entry| -entry["count"] }.first(15)
  end
end

live, gc, min = ARGV
abort "usage: holders.rb LIVE_DUMP GC_DUMP [MIN_STRING_BYTES]" unless live && gc
puts JSON.pretty_generate(Holders.report(live, gc, Integer(min || 32_768)))

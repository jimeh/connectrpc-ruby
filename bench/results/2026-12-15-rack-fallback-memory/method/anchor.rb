# frozen_string_literal: true

# Prints what holds the longest chain of finished Async tasks in a heap dump
# taken after a full GC (probe.rb's second dump): the chain's first task,
# then each first referrer upward until a fiber or a VM root. Usage:
#
#   ruby anchor.rb GC_DUMP [STEPS]
require "json"

rows = {}
names = {}
roots = Hash.new { |hash, key| hash[key] = [] }
File.foreach(ARGV.fetch(0)) do |line|
  row = JSON.parse(line)
  if row["type"] == "ROOT"
    row["references"].each { |child| roots[child] << row["root"] }
    next
  end
  rows[row["address"]] = row
  names[row["address"]] = row["name"] if row["name"]
end

label = lambda do |address|
  row = rows[address]
  next "?" unless row

  base = names[row["class"]] || row["type"]
  detail = row["struct"] || row["imemo_type"]
  detail ? "#{base}(#{detail})" : base
end
parents = Hash.new { |hash, key| hash[key] = [] }
rows.each { |address, row| (row["references"] || []).each { |child| parents[child] << address } }
finished_tasks = rows.keys.select do |address|
  label.call(address) == "Async::Task" && rows[address]["references"].none? do |child|
    %w[fiber proc].include?(rows[child]&.dig("struct"))
  end
end
finished = finished_tasks.to_h { |address| [address, true] }
following = finished.keys.to_h { |address| [address, rows[address]["references"].find { |child| finished[child] }] }
length = lambda do |head|
  count = 0
  seen = {}
  current = head
  while current && !seen[current]
    seen[current] = true
    count += 1
    current = following[current]
  end
  count
end
heads = finished.keys.reject { |address| parents[address].any? { |parent| finished[parent] } }
head = heads.max_by { |address| length.call(address) }
abort "no finished task chain" unless head

puts "longest chain: #{length.call(head)} finished tasks"
current = head
seen = {}
Integer(ARGV.fetch(1, 12)).times do
  seen[current] = true
  references = (rows[current]["references"] || []).map { |child| label.call(child) }
  puts "#{label.call(current)} roots=#{roots[current]} references=[#{references.join(', ')}]"
  break if rows[current]["struct"] == "fiber" && current != head

  current = parents[current].find { |parent| !seen[parent] }
  break unless current
end

# frozen_string_literal: true

# Memory probe for the #316 diagnosis, loaded into a phase 2 host side with
# RUBYOPT=-r (drive.rb sets it), so neither the library nor the harness
# changes. A sampler thread writes one JSON line per interval to PROBE_OUT:
# RSS and its anonymous part, GC.stat, the last GC's cause and glibc's
# mallinfo2. drive.rb asks for staged probes by writing cmd-N.json files to
# PROBE_DIR; each runs on the sampler thread, writes its result line and
# then done-N, so probes never overlap a sample.
require "json"
require "objspace"
require "rbconfig"

module Probe # rubocop:disable Metrics/ModuleLength
  GC_KEYS = %i[count time minor_gc_count major_gc_count heap_allocated_pages heap_live_slots heap_free_slots
               heap_final_slots total_allocated_objects total_freed_objects malloc_increase_bytes
               malloc_increase_bytes_limit oldmalloc_increase_bytes oldmalloc_increase_bytes_limit old_objects
               old_objects_limit remembered_wb_unprotected_objects].freeze
  GC_COUNTS = %i[count minor_gc_count major_gc_count heap_live_slots].freeze
  MALLINFO2 = %w[arena ordblks smblks hblks hblkhd usmblks fsmblks uordblks fordblks keepcost].freeze

  module_function

  def start
    @out = File.open(ENV.fetch("PROBE_OUT"), "a")
    @out.sync = true
    @dir = ENV.fetch("PROBE_DIR")
    @interval = Float(ENV.fetch("PROBE_INTERVAL", "1"))
    @next = 0
    @libc = libc
    write("probe" => "start", "ruby" => RUBY_DESCRIPTION, "malloc_trim" => !@libc.nil?)
    Thread.new { run }
  end

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)

  def write(record) = @out.puts(JSON.generate({ "at" => now, **record }))

  def run
    deadline = now
    loop do
      deadline += (@interval * 1e9).to_i
      write(sample)
      until now >= deadline
        command
        sleep(0.05)
      end
    end
  rescue Exception => e # rubocop:disable Lint/RescueException -- the probe reports its own failure and stops
    write("probe" => "failed", "error" => "#{e.class}: #{e.message}")
  end

  def sample
    status = File.read("/proc/self/status")
    field = ->(name) { status[/^#{name}:\s+(\d+)/, 1]&.to_i }
    gc = GC.stat.slice(*GC_KEYS)
    { "probe" => "sample", "rss_kb" => field.call("VmRSS"), "anon_kb" => field.call("RssAnon"),
      "threads" => field.call("Threads"), "gc" => gc, "major_by" => GC.latest_gc_info(:major_by)&.to_s,
      "gc_by" => GC.latest_gc_info(:gc_by)&.to_s, "mallinfo2" => mallinfo2 }
  end

  # The ablation (PROBE_ASYNC_UNLINK=1): Async::List#remove! clears the
  # removed node's tail as well as its head, so a finished task no longer
  # references the sibling that followed it. Installed from the probe
  # thread once Async is loaded, before the host is prepared.
  module UnlinkOnRemove
    private

    def remove!(node)
      removed = super
      node.tail = nil
      removed
    end
  end

  def unlink
    return if @unlinked || ENV["PROBE_ASYNC_UNLINK"] != "1" || !defined?(::Async::List)

    ::Async::List.prepend(UnlinkOnRemove)
    @unlinked = true
    write("probe" => "ablation", "async_unlink" => true)
  end

  def command
    unlink
    path = File.join(@dir, "cmd-#{@next}.json")
    return unless File.exist?(path)

    spec = JSON.parse(File.read(path))
    started = now
    begin
      result = public_send("probe_#{spec.fetch('probe')}", spec)
    rescue StandardError => e
      result = { "error" => "#{e.class}: #{e.message}" }
    end
    write({ "probe" => spec.fetch("probe"), "label" => spec["label"], "elapsed_ns" => now - started,
            **result, "after" => sample })
    File.write(File.join(@dir, "done-#{@next}"), "")
    @next += 1
  end

  def probe_mark(_spec) = {}

  # Live objects by class, with their memsize, and strings by size. The walk
  # allocates and can itself trigger GCs, so the heap's memsize and the GC
  # counts are also recorded before it starts, and the counts again after.
  def probe_census(spec)
    before = { "memsize_before_walk" => ObjectSpace.memsize_of_all, "gc_before_walk" => GC.stat.slice(*GC_COUNTS) }
    counts = Hash.new { |hash, key| hash[key] = [0, 0] }
    strings = Hash.new { |hash, key| hash[key] = [0, 0] }
    ObjectSpace.each_object(BasicObject) do |object|
      klass = class_name(object)
      size = ObjectSpace.memsize_of(object)
      entry = counts[klass]
      entry[0] += 1
      entry[1] += size
      next unless klass == "String"

      bucket = string_bucket(object.bytesize)
      strings[bucket][0] += 1
      strings[bucket][1] += size
    end
    top = counts.sort_by { |_klass, (_count, bytes)| -bytes }.first(Integer(spec.fetch("top", 25)))
    { **before,
      "gc_after_walk" => GC.stat.slice(*GC_COUNTS),
      "memsize_of_all" => ObjectSpace.memsize_of_all, "objects" => counts.sum { |_klass, (count, _)| count },
      "count_objects" => ObjectSpace.count_objects.slice(:TOTAL, :FREE, :T_STRING, :T_ARRAY, :T_HASH, :T_OBJECT,
                                                         :T_DATA, :T_IMEMO),
      "classes" => top.map { |klass, (count, bytes)| { "class" => klass, "count" => count, "bytes" => bytes } },
      "strings" => strings.sort_by { |bucket, _| bucket || Float::INFINITY }.map do |bucket, (count, bytes)|
        { "bytes_up_to" => bucket, "count" => count, "memsize" => bytes }
      end }
  end

  def class_name(object)
    klass = ::Kernel.instance_method(:class).bind_call(object)
    ::Module.instance_method(:name).bind_call(klass) || "anonymous"
  rescue NoMethodError, TypeError
    "unknown"
  end

  def string_bucket(bytesize)
    [256, 4096, 65_536, 1_048_576].find { |limit| bytesize <= limit }
  end

  def probe_gc(_spec)
    GC.start(full_mark: true, immediate_sweep: true)
    {}
  end

  def probe_compact(_spec)
    GC.compact
    {}
  rescue NotImplementedError => e
    { "error" => e.message }
  end

  def probe_trim(_spec)
    return { "error" => "no libc handle" } unless @libc

    { "returned" => @libc[:malloc_trim].call(0) }
  end

  # The whole heap with references, for holders.rb: first as it is, which
  # still holds old objects that died since the last major GC, then after a
  # full GC, which leaves only reachable objects. Other fibers keep serving
  # requests while the pair is written, so the pair is not an atomic snapshot.
  def probe_dump(spec)
    File.open(spec.fetch("live"), "w") { |file| ObjectSpace.dump_all(output: file) }
    GC.start(full_mark: true, immediate_sweep: true)
    File.open(spec.fetch("gc"), "w") { |file| ObjectSpace.dump_all(output: file) }
    { "bytes" => [File.size(spec.fetch("live")), File.size(spec.fetch("gc"))] }
  end

  def mallinfo2
    return unless @libc

    memory = @libc[:buffer]
    @libc[:mallinfo2].call(memory)
    MALLINFO2.zip(memory.to_str.unpack("Q10")).to_h
  end

  # glibc's malloc_trim and mallinfo2 through Fiddle. Fiddle is a bundled
  # gem from Ruby 3.5, outside the host bundle, so its install directory is
  # added to the load path when Bundler hides it. Without it the samples
  # carry no mallinfo2 and the trim probe reports why.
  def libc
    begin
      require "fiddle"
    rescue LoadError
      Dir.glob(File.join(RbConfig::CONFIG.fetch("rubylibprefix"), "gems", "*", "{gems/fiddle-*/lib," \
                                                                               "extensions/*/*/fiddle-*}"))
         .each { |dir| $LOAD_PATH.unshift(dir) }
      require "fiddle"
    end
    handle = Fiddle.dlopen(nil)
    void = Fiddle::TYPE_VOIDP
    buffer = Fiddle::Pointer.malloc(8 * MALLINFO2.size, Fiddle::RUBY_FREE)
    # mallinfo2 returns its struct by value; on x86-64 a struct this large
    # comes back through a hidden pointer, the first argument.
    { malloc_trim: Fiddle::Function.new(handle["malloc_trim"], [Fiddle::TYPE_SIZE_T], Fiddle::TYPE_INT),
      mallinfo2: Fiddle::Function.new(handle["mallinfo2"], [void], void), buffer: buffer }
  rescue LoadError, Fiddle::DLError => e
    warn "probe: no libc access (#{e.class}: #{e.message})"
    nil
  end
end

# RUBYOPT reaches the launcher and Bundler processes too; only the host
# side itself is probed.
Probe.start if File.basename($PROGRAM_NAME) == "host_server.rb"

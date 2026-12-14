# frozen_string_literal: true

require "etc"

module Bench
  # Linux /proc readings for the current process. Each returns nil where /proc
  # is unavailable, and the record then says so instead of inventing a value.
  module Procfs
    TICKS = Etc.sysconf(Etc::SC_CLK_TCK) || 100

    module_function

    # User and system CPU seconds of every thread, from /proc/self/stat.
    def cpu_times
      fields = File.read("/proc/self/stat").split(") ", 2).last.split
      [Integer(fields[11]) / TICKS.to_f, Integer(fields[12]) / TICKS.to_f]
    rescue SystemCallError, IOError
      nil
    end

    def status_kb(field)
      value = File.foreach("/proc/self/status").find { |line| line.start_with?("#{field}:") }
      value && Integer(value[/\d+/])
    rescue SystemCallError, IOError
      nil
    end

    def status_field(field)
      value = File.foreach("/proc/self/status").find { |line| line.start_with?("#{field}:") }
      value && value.split(":", 2).last.strip
    rescue SystemCallError, IOError
      nil
    end

    # Resets VmHWM to the current RSS (Linux 4.0+); false when refused.
    def reset_peak
      File.write("/proc/self/clear_refs", "5")
      true
    rescue SystemCallError, IOError
      false
    end

    # Open file descriptors. Linux 6.2 and later give the count as the
    # directory's size; a listing, which an older kernel needs, can wait for
    # the GVL many times on a busy host.
    def open_files
      count = File.stat("/proc/self/fd").size
      count.positive? ? count : Dir.children("/proc/self/fd").size - 1
    rescue SystemCallError, IOError
      nil
    end

    def thread_cpu = Process.clock_gettime(Process::CLOCK_THREAD_CPUTIME_ID)

    # CPU seconds of every thread of this process. Unlike a /proc read, it
    # never releases the GVL, so its time is the time it was called.
    def process_cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)

    # Names of this process's threads, for native runtime threads Ruby does
    # not list.
    def thread_names
      Dir.glob("/proc/self/task/*/comm").filter_map do |path|
        File.read(path).strip
      rescue SystemCallError, IOError
        nil
      end
    end
  end
end

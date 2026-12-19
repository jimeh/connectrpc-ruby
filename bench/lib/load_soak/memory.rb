# frozen_string_literal: true

require_relative "../procfs"

module Bench
  module LoadSoak
    module Memory
      module_function

      def sample
        gc = GC.stat
        { rss_kb: Procfs.status_kb("VmRSS"), heap_live_slots: gc[:heap_live_slots], live_slot_bytes:,
          old_objects: gc[:old_objects], gc: gc[:count], major_gc: gc[:major_gc_count], mallinfo2: allocator }
      end

      # Slots come in several sizes, so their count alone can hide growth.
      # Ruby 3.4 has no live count for each size.
      def live_slot_bytes
        GC.stat_heap.each_value.sum do |heap|
          live = heap[:heap_live_slots] || (heap[:total_allocated_objects] - heap[:total_freed_objects])
          live * heap[:slot_size]
        end
      end

      def allocator
        @read ||= reader || -> {}
        @read.call
      end

      def reader
        return unless RUBY_PLATFORM.match?(/\Ax86_64-linux/) && RbConfig::CONFIG["host_os"].start_with?("linux")

        load_fiddle
        return unless Fiddle::SIZEOF_SIZE_T == 8 && Fiddle::SIZEOF_VOIDP == 8

        handle = Fiddle.dlopen(nil)
        handle["gnu_get_libc_version"]
        # SysV AMD64 returns glibc's ten-size_t struct through a hidden
        # first pointer argument. Never apply this convention on other ABIs.
        pointer = Fiddle::TYPE_VOIDP
        read = Fiddle::Function.new(handle["mallinfo2"], [pointer], pointer)
        buffer = Fiddle::Pointer.malloc(80, Fiddle::RUBY_FREE)
        lambda do
          read.call(buffer)
          mapped, used, free = buffer.to_str.unpack("Q10").values_at(4, 7, 8)
          { uordblks: used, fordblks: free, hblkhd: mapped }
        end
      rescue LoadError, StandardError
        nil
      end

      # Ruby 4 ships Fiddle as a bundled gem outside the package bundles.
      def load_fiddle
        require "fiddle"
      rescue LoadError
        root = RbConfig::CONFIG.fetch("rubylibprefix")
        Dir.glob("#{root}/gems/#{RbConfig::CONFIG.fetch('ruby_version')}/{gems/fiddle-*/lib,extensions/*/*/fiddle-*}")
           .each { |dir| $LOAD_PATH.unshift(dir) }
        require "fiddle"
      end
    end
  end
end

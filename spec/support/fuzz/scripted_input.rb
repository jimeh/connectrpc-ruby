# frozen_string_literal: true

module Fuzz
  # How a case's chunk list bounds each read: read N returns at most the Nth
  # size, reads beyond the list reuse its last size, and an empty list returns
  # whatever is requested. Models and scripted inputs share this definition.
  module Chunking
    module_function

    def cap(chunks, index)
      return Float::INFINITY if chunks.empty?

      chunks[[index, chunks.size - 1].min]
    end
  end

  # Peer bytes delivered under a case's chunking. A read returns no more than
  # was requested, except on the indices listed in overlong, where it ignores
  # the request. Once the bytes run out every read is an end of input (nil, or
  # an empty String when eof is "empty"). Progress is counted for the D4
  # budget: a read asking for more than 16 KiB, a data read beyond the bytes
  # plus slack, or end-of-input reads beyond eof_budget raise Hang.
  class ScriptedInput
    attr_reader :consumed, :data_reads, :eof_reads, :reads

    def initialize(bytes, chunks:, eof: "nil", overlong: [], eof_budget: 2, slack: 4)
      @bytes = bytes.b
      @chunks = chunks
      @eof = eof
      @overlong = overlong
      @eof_budget = eof_budget
      @slack = slack
      @consumed = @data_reads = @eof_reads = @reads = 0
      Thread.current[:fuzz_inputs]&.push(self)
    end

    def read(length, **)
      index = @reads
      @reads += 1
      violate!("a read asked for #{length} bytes, above #{MAX_READ}") if length > MAX_READ
      violate!("a read asked for #{length} bytes") unless length.positive?
      return end_of_input if remaining.zero?

      @data_reads += 1
      violate!("#{@data_reads} data reads for #{@bytes.bytesize} bytes") if @data_reads > @bytes.bytesize + @slack
      size = [Chunking.cap(@chunks, index), remaining].min
      size = [size, length].min unless @overlong.include?(index)
      piece = @bytes.byteslice(@consumed, size)
      @consumed += size
      piece
    end

    def remaining = @bytes.bytesize - @consumed
    def eof? = remaining.zero?

    def progress
      "#{@reads} reads (#{@data_reads} data, #{@eof_reads} end of input), #{@consumed} of #{@bytes.bytesize} bytes"
    end

    # Fails a case whose code under test swallowed a progress violation.
    def verify!
      raise Failure.new("progress", @violation) if @violation
    end

    private

    def end_of_input
      @eof_reads += 1
      violate!("#{@eof_reads} end-of-input reads, above the budget of #{@eof_budget}") if @eof_reads > @eof_budget
      @eof == "empty" ? +"" : nil
    end

    def violate!(message)
      @violation ||= message
      raise Hang, message
    end
  end
end

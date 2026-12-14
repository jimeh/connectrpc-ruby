# frozen_string_literal: true

module Bench
  # Binary call and ledger records shared with bench/peer/control.go, all
  # little-endian.
  module Ledger
    # A side's call record: call id, intended start, start, end (uint64
    # nanoseconds), local port (uint32, 0 when the side cannot see it) and
    # outcome (uint32).
    CALL_FORMAT = "Q<Q<Q<Q<L<L<"
    CALL_SIZE = 40
    # A server's request entry: call id, connection id, receive and done times
    # (uint64), HTTP major version, outcome, request and response encoding
    # (uint32).
    ENTRY_FORMAT = "Q<Q<Q<Q<L<L<L<L<"
    ENTRY_SIZE = 48

    # :refused and :connect_timed_out name the cause of an unavailable call,
    # which only the fleet client tells apart (bench/lib/fleet_client_side.rb).
    OUTCOMES = { completed: 1, rejected: 2, timed_out: 3, expired_in_queue: 4, unavailable: 5, failed: 6,
                 refused: 7, connect_timed_out: 8 }.freeze
    OUTCOME_NAMES = OUTCOMES.invert.freeze
    # :unfinished marks a request still running when the server took its
    # snapshot (bench/peer/server.go Finish).
    SERVER_OUTCOMES = { 1 => :ok, 2 => :error, 3 => :canceled, 4 => :bad_request, 5 => :no_call_id,
                        6 => :unfinished }.freeze
    ENCODINGS = { 0 => "identity", 1 => "gzip", 2 => "other" }.freeze

    Call = Data.define(:id, :intended, :start, :finish, :port, :outcome)
    Entry = Data.define(:call_id, :conn_id, :received, :done, :http, :outcome, :request_encoding, :encoding)

    module_function

    def pack_call(buffer, id, intended, start, finish, port, outcome)
      [id, intended, start, finish, port, OUTCOMES.fetch(outcome)].pack(CALL_FORMAT, buffer: buffer)
    end

    def pack_entry(buffer, *fields) = fields.pack(ENTRY_FORMAT, buffer: buffer)

    def read_calls(path) = unpack_calls(File.binread(path), File.basename(path))

    def unpack_calls(data, name = "call records")
      records(data, name, CALL_SIZE, CALL_FORMAT) do |id, intended, start, finish, port, outcome|
        Call.new(id, intended, start, finish, port, OUTCOME_NAMES.fetch(outcome) { :"unknown_#{outcome}" })
      end
    end

    def read_entries(path)
      records(File.binread(path), File.basename(path), ENTRY_SIZE, ENTRY_FORMAT) do |id, conn, received, done, http,
                                                                                     outcome, request, response|
        Entry.new(id, conn, received, done, http, SERVER_OUTCOMES.fetch(outcome) { :"unknown_#{outcome}" },
                  ENCODINGS.fetch(request, "other"), ENCODINGS.fetch(response, "other"))
      end
    end

    def records(data, name, size, format)
      raise ArgumentError, "#{name} holds #{data.bytesize} bytes, not whole records" unless
        (data.bytesize % size).zero?

      Array.new(data.bytesize / size) { |index| yield(*data.unpack(format, offset: index * size)) }
    end
  end
end

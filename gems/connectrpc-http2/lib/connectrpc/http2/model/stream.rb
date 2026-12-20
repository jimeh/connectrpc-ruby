# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    module Model
      # One stream's state. Connection applies every change; its callers read
      # the methods up to `outcome`.
      class Stream
        # nil until a client's request head is committed.
        attr_reader :id
        # The peer's validated final head.
        attr_reader :headers
        # The peer's trailers, once they arrived.
        attr_accessor :trailers
        # What stands for the stream outside the model, which does not use it.
        attr_accessor :handle

        def initialize(outgoing: Message.new)
          @incoming = Message.new
          @outgoing = outgoing
          @record = Record.new
          @send_window = @receive_window = @unconsumed = @credit = 0
          @headers_only = @accepted = @discarding = @released = @tunnel = @credit_queued = false
          @end_reported = false
          @frames = 0
        end

        def state
          if @closing then :closed
          elsif @id.nil? then :idle
          elsif remote_ended? then :half_closed_remote
          elsif @outgoing.done? then :half_closed_local
          else :open
          end
        end

        # Whether the peer's head carried END_STREAM.
        def headers_only? = @headers_only
        def remote_ended? = @incoming.done?
        def outcome = @record.outcome

        # How the id closed, nil while it has not.
        attr_reader :closing
        # What closed the stream, or nil: also after the outcome was decided
        # otherwise, such as by an early response.
        attr_reader :error
        attr_reader :incoming, :outgoing, :record, :request_method, :send_window, :receive_window
        # Receive credit to return to the peer, and whether a WINDOW_UPDATE
        # that takes it is queued.
        attr_reader :credit
        attr_accessor :credit_queued

        def closed? = !@closing.nil?
        def receiving? = !closed? && !remote_ended?
        def sending? = !closed? && @outgoing.streaming?
        def accepted? = @accepted
        def discarding? = @discarding
        def released? = @released
        # Whether it is closed and none of its frames is still to be written or
        # dropped.
        def settled? = closed? && @frames.zero?
        # A successful CONNECT: an ended direction does not end the other.
        def tunnel? = @tunnel

        def open(id, request, send_window:, receive_window:)
          @id = id
          @request_method = request.request_method
          @send_window = send_window
          @receive_window = receive_window
        end

        # Applies the peer's final head.
        def receive_head(fields, message, ended)
          @headers = fields.freeze
          @incoming = message
          @headers_only = ended
        end

        def send_head(message) = @outgoing = message
        # True the first time, when the sink is told that the peer ended.
        def report_end? = !@end_reported && (@end_reported = true)
        def tunnel! = @tunnel = true
        def accept = @accepted = true

        def close(how, error = nil)
          @error = error
          @closing = Closing.new(how)
        end

        # A frame of the stream was committed or queued, and then written or
        # dropped. `settle_frame` returns `settled?`.
        def add_frame = @frames += 1
        def settle_frame = (@frames -= 1).zero? && closed? # rubocop:disable Naming/PredicateMethod

        def adjust_send_window(bytes) = @send_window += bytes
        def adjust_receive_window(bytes) = @receive_window += bytes

        # Counts a DATA frame of `length` bytes with `size` bytes of content.
        # What the application will not see returns its credit at once.
        def receive_data(length, size)
          @receive_window -= length
          @incoming.add(size)
          held = @discarding ? 0 : size
          @unconsumed += held
          @credit += length - held
        end

        def send_data(size)
          @send_window -= size
          @outgoing.add(size)
        end

        def consume(bytes)
          # A reader can hold content that `discard` already credited.
          return if @discarding
          raise ArgumentError, "Consumed more than the stream received" if bytes > @unconsumed

          @unconsumed -= bytes
          @credit += bytes
        end

        def discard
          @discarding = true
          @credit += @unconsumed
          @unconsumed = 0
        end

        def release
          @released = true
          discard
        end

        # Takes the credit for a WINDOW_UPDATE that is about to be written.
        def take_credit
          taken = @credit
          @receive_window += taken
          @credit = 0
          taken
        end
      end
    end
  end
end

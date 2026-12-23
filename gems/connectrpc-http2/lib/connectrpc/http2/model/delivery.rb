# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    module Model
      # What one ServerStream#write still has to send: a final head, content, and
      # what ends the stream. Keeps its own copy of everything the caller gave, in
      # plain Strings: a method of the caller's that raised between two header blocks
      # would leave the encoder ahead of what the peer gets.
      class Delivery
        # `message` is the head's Message, nil once the head is sent or without
        # one. `trailers` is nil unless given.
        attr_reader :head, :message, :trailers

        def initialize(head, message, bytes, trailers, end_stream)
          @head = head && copy(head)
          @message = message
          @bytes = bytes
          @offset = 0
          @trailers = trailers && copy(trailers)
          @ended = end_stream || !trailers.nil?
          @finished = false
        end

        # Whether it ends the stream.
        def ended? = @ended
        # How much content is left.
        def rest = @bytes.bytesize - @offset
        def done? = @finished || (@message.nil? && !@ended && rest.zero?)

        # Whether the next frame needs no flow-control credit.
        def free? = !@message.nil? || rest.zero?

        # What the next write has, with `size` bytes of content that are the last if
        # `ended`. Empty content is only there to carry END_STREAM.
        def parts(size, ended)
          parts = []
          parts << :head if @message
          parts << :content if size.positive?
          parts << :trailers if ended && @trailers&.any?
          parts << :content if parts.empty?
          parts
        end

        def head_sent = @message = nil
        def finish = @finished = true

        # Takes the next `size` bytes of content.
        def take(size)
          bytes = @bytes.byteslice(@offset, size)
          @offset += size
          bytes
        end

        private

        def copy(fields) = fields.map { |field| field.map { |text| plain(text) } }

        # Anything but a String is refused later, with the other invalid fields.
        def plain(text)
          return text if !text.is_a?(String) || (text.frozen? && text.instance_of?(String))

          String.new(text).freeze
        end
      end
    end
  end
end

# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    module Model
      # Our SETTINGS, from queued to acknowledged. Until its ACK arrives, a
      # peer may still use the previous values, and it may use published ones
      # before we see that ACK, so the larger of them is enforced.
      class LocalSettings
        IDENTIFIERS = { header_table_size: 1, enable_push: 2, max_concurrent_streams: 3, initial_window_size: 4,
                        max_frame_size: 5, max_header_list_size: 6 }.freeze

        # The settings queued last.
        attr_reader :latest

        def initialize(settings)
          @latest = Settings.new
          # The RFC's initial values, except the two that would be unlimited:
          # as in x/net, ours hold before the peer has seen them.
          @acknowledged = Settings.new(max_concurrent_streams: settings.max_concurrent_streams,
                                       max_header_list_size: settings.max_header_list_size)
          @published = []
          @seen = false
        end

        # Whether the peer acknowledged any of our settings, so that it knows our
        # limits. Before that, those above are ours alone.
        def seen? = @seen

        # Returns the SETTINGS parameters that change from the ones queued
        # before. A server never sends ENABLE_PUSH (RFC 9113 section 6.5.2).
        def queue(settings, role)
          previous = @latest
          @latest = settings
          IDENTIFIERS.filter_map do |name, identifier|
            value = settings.public_send(name)
            next if value == previous.public_send(name) || (name == :enable_push && role == :server)

            [identifier, wire_value(value)]
          end
        end

        def publish(settings) = @published << settings

        # The settings written last.
        def current = @published.last || @acknowledged

        # The oldest unacknowledged settings, or nil when there are none.
        def acknowledge
          settings = @published.shift
          return unless settings

          @seen = true
          @acknowledged = settings
        end

        # nil is unlimited.
        def enforced(name)
          return @acknowledged.public_send(name) if @published.empty?

          values = [@acknowledged, *@published].map { |settings| settings.public_send(name) }
          values.max unless values.include?(nil)
        end

        # Applies once published: the peer can retry a refused stream.
        def stream_limit = current.max_concurrent_streams

        private

        def wire_value(value)
          case value
          when nil then 0xffff_ffff
          when false then 0
          else value
          end
        end
      end
    end
  end
end

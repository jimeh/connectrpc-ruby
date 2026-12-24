# frozen_string_literal: true

require_relative "request_fields"

module ConnectRPC
  module Async
    module Internal
      # RFC 9113 sections 8.2 and 8.3 for a response's interim head, final head
      # or trailers, applied to the complete decoded block before anything
      # changes it. async-http checks the format of the status. Of the
      # connection-specific fields, a head may carry any but `connection`:
      # Go's client takes them all, and async-http all but that one.
      module ResponseFields
        # Section 8.2.2 allows `te` only in a request.
        TRAILERS_FORBIDDEN = [*RequestFields::FORBIDDEN, "te"].freeze

        # What is wrong with a head, or nil.
        def self.head_error(fields)
          name, status = fields.first
          return "Invalid pseudo-header fields" unless name == ":status" && !control?(status)

          length = nil
          fields.drop(1).each do |name, value|
            error = field_error(name, value)
            return error if error
            return "Connection-specific field" if name == "connection"
            next unless name == "content-length"

            current = RequestFields.length(value)
            return "Invalid content-length" unless current && current == (length ||= current)
          end
          nil
        end

        # What is wrong with trailers, or nil.
        def self.trailers_error(fields)
          fields.each do |name, value|
            error = field_error(name, value)
            return error if error
            return "Connection-specific trailer" if TRAILERS_FORBIDDEN.include?(name)
          end
          nil
        end

        def self.field_error(name, value)
          return "Invalid pseudo-header fields" if name.start_with?(":")
          return "Invalid field name" unless name.ascii_only? && RequestFields::NAME.match?(name)

          "Invalid field value" if control?(value)
        end

        def self.control?(value) = RequestFields::CONTROL.match?(value.valid_encoding? ? value : value.b)

        private_class_method :field_error, :control?
      end
    end
  end
end

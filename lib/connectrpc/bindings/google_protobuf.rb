# frozen_string_literal: true

require_relative "../../connectrpc"

begin
  gem "google-protobuf", ">= 4.36.2", "< 5"
  require "google/protobuf"
  require "google/protobuf/any_pb"
  require "google/protobuf/descriptor_pb"
rescue LoadError => e
  raise LoadError, "ConnectRPC GoogleProtobuf binding requires google-protobuf >= 4.36.2, < 5: #{e.message}"
end

module ConnectRPC
  module Bindings
    class GoogleProtobuf
      WRAPPERS = %w[
        google.protobuf.DoubleValue google.protobuf.FloatValue google.protobuf.Int64Value google.protobuf.UInt64Value
        google.protobuf.Int32Value google.protobuf.UInt32Value google.protobuf.BoolValue google.protobuf.StringValue
        google.protobuf.BytesValue
      ].freeze
      STATUS_LOCK = Mutex.new
      # google-protobuf reports a failed binary encode, such as one past its
      # nesting or 2 GiB size limit, as a bare RuntimeError with one of these
      # messages: the native backend's, then the FFI backend's. FFI's enum is
      # misaligned with upb's encode statuses: it names out of memory (1) and
      # the depth limit (3, as MissingRequired), and prints the size limit (11)
      # as a number. upb returns no other failure without CheckRequired.
      ENCODE_FAILURES = [
        "Exceeded maximum depth (possibly cycle)",
        *%w[OutOfMemory MissingRequired 11].map { |status| "Encoding failed due to #{status}" }
      ].freeze
      private_constant :STATUS_LOCK, :ENCODE_FAILURES

      # Built once per process. The pool is intentionally detached from
      # generated_pool and public constants.
      def self.status_types
        @status_types || STATUS_LOCK.synchronize do
          @status_types ||= begin
            pool = Google::Protobuf::DescriptorPool.new
            path = File.join(__dir__, "descriptors/status.bin")
            set = Google::Protobuf::FileDescriptorSet.decode(File.binread(path))
            set.file.each { |file| pool.add_serialized_file(Google::Protobuf::FileDescriptorProto.encode(file)) }
            [pool.lookup("google.rpc.Status").msgclass, pool.lookup("google.protobuf.Any").msgclass].freeze
          end
        end
      end
      private_class_method :status_types

      def encode(message, type:, codec:)
        Protocol.codec!(codec)
        raise CodecError, "Wrong protobuf message type" unless message.is_a?(type)

        codec == :proto ? binary_encode(type, message) : type.encode_json(message)
      rescue Google::Protobuf::Error, ArgumentError => e
        raise CodecError, e.message
      end

      def decode(bytes, type:, codec:)
        Protocol.codec!(codec)
        return type.decode(bytes) if codec == :proto
        # connect-go rejects this too: an empty body is not a JSON object.
        raise CodecError, "Zero-length payload is not valid JSON" if bytes.empty?
        return decode_wrapper(bytes, type) if WRAPPERS.include?(type.descriptor.name)

        type.decode_json(bytes, ignore_unknown_fields: true)
      rescue Google::Protobuf::Error, ArgumentError, JSON::JSONError => e
        raise CodecError, e.message
      end

      def encode_status(error)
        status, any = status_types
        details = error.details.map do |detail|
          any.new(type_url: "type.googleapis.com/#{detail.type}", value: detail.value)
        end
        binary_encode(status, status.new(code: GRPCProtocol::CODES.index(error.code), message: error.message,
                                         details: details))
      rescue Google::Protobuf::Error, ArgumentError => e
        raise CodecError, e.message
      end

      def decode_status(bytes, code:) # rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity
        unless code.positive? && code <= GRPCProtocol::UINT32_MAX
          raise CodecError, "Expected a nonzero uint32 gRPC status"
        end

        status, = status_types
        decoded = status.decode(bytes)
        raise CodecError, "gRPC status code mismatch" unless decoded.code == code

        details = decoded.details.map do |detail|
          name = detail.type_url.split("/", -1).last
          raise CodecError, "Invalid gRPC detail type URL" unless detail.type_url.include?("/") && name && !name.empty?

          ErrorDetail.new(type: name, value: detail.value)
        end
        Error.new(GRPCProtocol::CODES[code] || :unknown, decoded.message, details: details)
      rescue Google::Protobuf::Error, ArgumentError => e
        raise CodecError, e.message
      end

      private

      def status_types = GoogleProtobuf.send(:status_types)

      def binary_encode(type, message)
        type.encode(message)
      rescue RuntimeError => e
        # Any other RuntimeError, such as one from Thread#raise, is not a codec failure.
        raise unless e.instance_of?(RuntimeError) && ENCODE_FAILURES.include?(e.message)

        raise CodecError, e.message
      end

      def decode_wrapper(bytes, type)
        # Native protobuf 4.36 cannot parse a scalar wrapper at the JSON root.
        # Its native Any decoder can. A standard Any envelope keeps all protobuf
        # value validation in the backend, then supplies binary bytes to type.
        envelope = JSON.generate("@type" => "type.googleapis.com/#{type.descriptor.name}", "value" => JSON.parse(bytes))
        any = Google::Protobuf::Any.decode_json(envelope, ignore_unknown_fields: true)
        type.decode(any.value)
      end
    end
  end
end

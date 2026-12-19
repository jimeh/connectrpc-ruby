# frozen_string_literal: true

settings = ConnectRPC::HTTP2::Settings::DEFAULT.with(max_concurrent_streams: 10)
streams = settings.max_concurrent_streams
puts streams + 1 if streams
limits = ConnectRPC::HTTP2::Limits.new(connection_window: 1_048_576)
puts limits.connection_window + limits.control_frames

# @type var describe: ^(ConnectRPC::HTTP2::Outcome) -> String
describe = lambda { |outcome|
  next "open" unless outcome.result
  next "retry" if outcome.unprocessed?

  error = outcome.error
  error.is_a?(ConnectRPC::HTTP2::StreamError) && error.remote? ? "peer reset #{error.code}" : outcome.result.to_s
}
describe.call(ConnectRPC::HTTP2::Outcome.new(result: :peer_reset, code: ConnectRPC::HTTP2::ErrorCode::CANCEL))

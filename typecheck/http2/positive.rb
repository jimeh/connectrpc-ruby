# frozen_string_literal: true

settings = ConnectRPC::HTTP2::Settings::DEFAULT.with(max_concurrent_streams: 10)
streams = settings.max_concurrent_streams
puts streams + 1 if streams
limits = ConnectRPC::HTTP2::Limits.new(connection_window: 1_048_576)
puts limits.connection_window + limits.control_frames

# @type var describe: ^(ConnectRPC::HTTP2::Outcome) -> String
describe = lambda { |outcome|
  result = outcome.result
  next "open" unless result
  next "retry" if outcome.unprocessed?

  error = outcome.error
  next "reset by the peer" if error.is_a?(ConnectRPC::HTTP2::StreamError) && error.remote?

  outcome.code == ConnectRPC::HTTP2::ErrorCode::CANCEL ? "cancelled" : result.to_s
}
# @type var outcomes: Array[ConnectRPC::HTTP2::Outcome]
outcomes = []
puts(outcomes.map { |outcome| describe.call(outcome) })

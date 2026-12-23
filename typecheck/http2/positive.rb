# frozen_string_literal: true

settings = ConnectRPC::HTTP2::Settings::DEFAULT.with(max_concurrent_streams: 10)
streams = settings.max_concurrent_streams
puts streams + 1 if streams
limits = ConnectRPC::HTTP2::Limits.new(connection_window: 1_048_576, control_timeout: 20, control_write_timeout: nil,
                                       receive_window_limit: 4_194_304, stream_errors: 100)
puts limits.connection_window + limits.control_frames + limits.stream_errors
window = limits.receive_window_limit
puts window + 1 if window
puts "bounded" if limits.control_timeout && !limits.control_write_timeout

observer = ConnectRPC::HTTP2::Observer.new
observer.reset_received(1, ConnectRPC::HTTP2::ErrorCode::CANCEL)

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

connection = ConnectRPC::HTTP2::ServerConnection.new(
  nil, limits: limits.with(frame_write_timeout: 1.5), observer: observer,
       admit: ->(stream) { !stream.headers_only? },
       reject: lambda { |rejection|
         next if rejection.reason != :header_list_size || rejection.content_type&.start_with?("text/")

         [[":status", "431"]]
       }
)
failed = connection.run do |stream|
  observer.credit_waiting(stream)
  stream.on_close { |outcome| puts describe.call(outcome) }
  stream.on_reset { |code| puts code + 1 }
  method = stream.headers.assoc(":method")
  next stream.reset(ConnectRPC::HTTP2::ErrorCode::CONNECT_ERROR) if method&.last == "CONNECT"

  stream.write_headers([[":status", "200"]])
  begin
    while (bytes = stream.read(timeout: 60))
      stream.write(bytes, timeout: 60)
    end
    stream.write_trailers(stream.trailers || [])
  rescue ConnectRPC::HTTP2::ContentLengthError => e
    stream.write_trailers([["x-short", (e.declared - e.received).to_s]])
  end
end
puts failed.code if failed
connection.handshake(timeout: 5)
connection.start
accepted = connection.accept
puts accepted.wait(timeout: 1).result if accepted
puts connection.goaway + connection.stream_count if connection.open?
connection.drain(timeout: 30)
puts "written" if connection.flush
last, code, debug = connection.goaway_received
puts last + 1 if last
puts code + 1 if code
puts debug.bytesize if debug
connection.close(failed, timeout: nil)

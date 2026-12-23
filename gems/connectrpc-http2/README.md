# connectrpc-http2

An HTTP/2 connection and stream engine for Ruby, built from RFC 9113 on
[protocol-http2](https://github.com/socketry/protocol-http2)'s frames and
[protocol-hpack](https://github.com/socketry/protocol-hpack). It knows nothing
about RPC and works without the `connectrpc` gem.

**This gem is not released, and its API is unstable for 0.x.** No ConnectRPC gem
uses it yet. It is being built in phases, described in
[the plan](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/plans/http2-engine.md).

## What exists today

The server: `ServerConnection` and `ServerStream` serve HTTP/2 over h2c and TLS
on [async](https://github.com/socketry/async). The client comes later.

### A server

```ruby
require "async"
require "connectrpc/http2"
require "socket"

include ConnectRPC::HTTP2

listener = TCPServer.new("127.0.0.1", Integer(ARGV.fetch(0, 8080)))
$stdout.puts "Listening on port #{listener.local_address.ip_port}"
$stdout.flush

Async do |task|
  loop do
    socket = listener.accept
    task.async do
      connection = ServerConnection.new(
        socket,
        limits: Limits.new(frame_write_timeout: 30),
        reject: ->(r) { [[":status", "431"]] if r.reason == :header_list_size }
      )
      connection.run do |stream|
        next stream.reset(ErrorCode::CONNECT_ERROR) if stream.headers.assoc(":method").last == "CONNECT"

        stream.write_headers([[":status", "200"]])
        while (bytes = stream.read(timeout: 60))
          stream.write(bytes, timeout: 60)
        end
        stream.write_trailers([["x-checksum", "1"]])
      end
    end
  end
end
```

`run` gives each stream a task of its own and closes the stream when the block
returns. It returns nil when the connection ended normally, or else the
`ConnectionError`. It owns the socket from the start and closes it.

The gem does not listen, negotiate ALPN or set up TLS. For TLS, pass an
`OpenSSL::SSL::SSLSocket` whose `accept` returned, and have the context select
`h2`. An `IO::Stream` from io-stream works too, also one that already read some of
the input.

`run` is `handshake`, `start`, `accept` in a loop, and `close`. A host that needs
more control calls those itself. One reactor has to make every call on a
connection and its streams.

### Streams

Field lists are arrays of name and value pairs, with the pseudo-header fields
first. `headers` is the request's. `write_headers` takes any number of interim
responses and then the final one. `write_trailers` or `close_write` end the
response, and so does `end_stream: true` on `write_headers` or `write`.

`write` also takes the final head and the trailers, for a response of which more is
known than its next bytes. The head goes out with the first DATA frame and the
trailers with the last, so a small response is one write to the socket, and one call:

```ruby
stream.write(bytes, head: [[":status", "200"]], trailers: [["x-checksum", "1"]])
```

The head does not wait for flow-control credit, and the trailers follow the last of
`bytes`. If the trailers may take a while, send the content first, with a `write` of its
own. `head_sent?` says whether the final head has gone out, or is being written.

`read` returns up to 16 KiB, or nil at the end of the content. What it returns is
what the client may send more of, so a block that does not read holds the client
back. `close_read` drops the rest. `trailers` are known once the request ended.
If the content ended short of its `content-length`, `read` raises
`ConnectRPC::HTTP2::ContentLengthError` after the content that came, and so does
`trailers`. The stream goes on, so the block can still respond.

`timeout:` bounds a wait for the peer and raises `ConnectRPC::HTTP2::TimeoutError`.
For `write` that is each wait for the peer to take more content: from the first
moment without flow-control credit until a frame goes out, also when other streams
of the connection take the credit in between. A frame that is being written is never
cut by it.

`outcome` says how the stream ended, as far as that is known. `wait` returns it
once the stream closed and its last frame was written or dropped.

### Errors

- `StreamError`: this stream was reset. `code` is the HTTP/2 error code, and
  `remote?` is true if the peer sent it.
- `ConnectionError`: the connection failed or was lost, with every stream on it.
  `cause` has the exception behind it, if there was one. A peer that sends a
  GOAWAY with an error code also causes one, however it closes after that.
- `StateError`: the stream's state does not allow the call, such as a second
  final response. `ArgumentError`: the arguments are never valid. Neither changes
  the stream.
- `ContentLengthError`: the request's content ended short of its
  `content-length`. `declared` and `received` are the two sizes. The stream was
  not reset.

A block that raises resets its stream with `INTERNAL_ERROR`, and Async logs the
exception. `run` ignores the `StreamError` and `ConnectionError` of the block's own
stream, and its `ContentLengthError`, because a peer could otherwise fill the log.

### Callbacks

- `admit:` is called with each new stream. A false result refuses it with
  `REFUSED_STREAM`, after which a client may safely retry.
- `reject:` is called with a `Rejection` for a request that is never delivered:
  `reason` is `:malformed`, `:header_list_size` or `:extended_connect`. Over the
  header list limit, `headers` has only the fields that fit, and `content_type`
  still has the first `content-type` of all of them. The callback may return the
  head of a response, or nil for a plain reset.
- `ServerStream#on_end`, `#on_reset` and `#on_close` run a block when the request
  ends, when the client resets the stream, and when the stream closes.
- `observer:` takes a subclass of `Observer`, which is told about frames, resets,
  PINGs, GOAWAY, streams, waits for flow-control credit and the connection's end.

They run on a task of the connection or on one that calls it, often the one that
caused the event. They must not yield, sleep or do IO.
They may call every method that does not, such as `reset` or `goaway`. If one
raises, the others still run, and then the connection fails with
`INTERNAL_ERROR`.

### Cancellation

Cancelling a task that waits in `read`, `write` or `wait` ends the wait and changes
nothing else. A task that is writing a frame finishes that write first, with the head
or trailers that share it. Do not put `Async::Task#with_timeout` around a `write`: it
raises into the middle of a frame, and then the whole connection is lost. Use
`timeout:`.

### Limits

`Settings` are what the connection tells the peer: 100 streams at once, a 64 KiB
header list and 64 KiB stream windows by default. `Limits` are local:

- `connection_window`, 65,535 bytes: how much content may arrive on all streams
  before the engine returns credit. It does so on receipt, so that a stream
  nobody reads cannot hold up the others. Each stream can therefore buffer its own
  window.
- `control_frames`, 1,024: how many replies a connection may owe the peer, such as
  PING answers. One more ends it.
- `stream_errors`, 1,024: how many streams a client may break the protocol on before
  the server ends the connection; see below.
- `frame_write_timeout`, 60 seconds: how long a frame, with the head or trailers that
  share its write, may take to reach the socket. On Linux, a TCP peer that still takes
  bytes gets the same time again. nil turns it off.
- `control_write_timeout`: the same for one control frame, such as a PING answer or
  a GOAWAY.
- `control_timeout`: how long a control frame may take from when it was queued,
  including its wait behind other frames. While it waits for a frame that has a
  bound of its own, that bound counts instead, and if that frame ends late, the
  control frames behind it start again. nil turns it off.
- `receive_window_limit`, nil: how far the receive windows may grow; see below.

Both control timeouts are `frame_write_timeout` unless given. `Limits.new` decides
that, so `limits.with(frame_write_timeout: 5)` keeps the control timeouts that
`limits` has.

There is no limit on how long a connection may be idle.

### Clients that make a server work for nothing

A server ends a connection with `ENHANCE_YOUR_CALM` when its client uses up one of
two budgets. The frame that does so has its whole effect first, resets included, and
the GOAWAY says why.

- **Early resets** (`too_many_early_resets`). A client may reset ten times
  `max_concurrent_streams` requests before `accept` returned them, but at least 100,
  and 1,000 without a stream limit. Each stream that `accept` returns takes one off
  the count. With the default of 100 streams that is 1,000.
- **Stream errors** (`too_many_stream_errors`). `Limits#stream_errors` counts over the
  connection's life. It counts malformed requests, extended CONNECT, DATA or HEADERS
  after the end of a stream, content past its `content-length` or its window, bad
  WINDOW_UPDATE and PRIORITY frames, DATA on an id that was skipped, and requests past
  a stream limit that the client acknowledged. It does not count requests or trailers
  over the header list limit, DATA after the client's own reset, streams that `admit:`
  or a drain refused, or resets by the application.

A client whose callers give up soon can meet the first budget without meaning harm.
Suppose 100 callers with deadlines of 20 ms share a connection to a server that is too
busy to accept anything: their resets pile up until it accepts again. Such a client
sees its connection end and opens another.

Resets after `accept` have no limit. The handler has started by then, so `accept` and
the stream limit bound that work, but a client that waits for this before each reset
can still keep one reactor busy.

A large field list costs much more to decode than to send, and other connections of
the reactor wait meanwhile. After a HEADERS frame whose list is above 8,192 bytes, or
above `max_header_list_size`, a server therefore reads nothing from that connection
for three times the CPU time that the frame took. With the
defaults, lists that fill the 147 KB a header block may take needed up to 48 ms on our
machine, and so a wait of about 145 ms. The wait has no cap, and each such list has its
own. The reader decodes a block in turns of about a millisecond, and other connections
go on between them. Many connections that decode at once still add up, as each takes
its turns: with 16 of them, the slowest 1% of another client's calls took over 100 ms.
Every inbound frame of the
connection waits, for all its streams: content, resets, WINDOW_UPDATE and PING
answers. Timeouts that run meanwhile go on. Streams that have flow-control credit
still write, and `accept` still returns streams that arrived before. `close`, `stop`
and the end of the connection end the wait at once, and there is none while a
connection closes. A connection that only drains still waits. A client that sends
large lists in normal use gets at most a quarter of the reactor's time for reading
them.

These have no budget of their own:

- Empty or small DATA frames. Each takes the server a few microseconds, and the
  reader yields to other connections after 32 frames or a millisecond.
- A header block that never ends. It holds its connection and at most 147 KB, for as
  long as the host lets a connection wait for its client.
- Requests over the stream limit from a client that never acknowledged SETTINGS. They
  are refused.
- Replies that the client does not read. `control_frames` bounds them, at under 1 MB
  with the default. A `reject:` that returns a head with large fields holds more.

All of this is for one connection. A client that opens several has the budgets of
each, so a host that faces the internet also needs a limit on connections.

### Growing receive windows

With `receive_window_limit` above `initial_window_size`, the engine measures the
connection as Go's gRPC servers do. While content arrives it sends a PING now and
then, and counts what comes in until the answer. If that fills two thirds of the
estimate and the bandwidth is the highest so far, the estimate doubles what came
in, up to the limit. The connection window then grows to the estimate if it was
smaller, and a new `SETTINGS_INITIAL_WINDOW_SIZE` raises the window of every
stream, those that are open included. This is the only setting that changes while a
connection runs. Windows never shrink. A stream that nobody reads can buffer as much
as its window, so the limit bounds that as well.

The observer's `ping_acknowledged` also gets the answers to these PINGs. Without a
limit, or with one that is not above `initial_window_size`, the engine sends no
PING and no further SETTINGS of its own accord.

The stream limit counts open streams. A client that resets one may open another
at once, while the block for the first still runs. `run` therefore starts no more
blocks at once than `max_concurrent_streams`, and the streams that wait keep
their places under the limit. With nil it has no bound. A host that calls
`accept` itself has to bound its own work.

### Ending a connection

| Method | What it does |
| --- | --- |
| `close(error = nil, timeout: 1)` | Sends GOAWAY, gives the peer up to a second to leave, ends every stream, stops the engine's tasks and closes the socket, all within `timeout`. Does not wait for streams. Any task may call it, more than once |
| `drain(timeout:)` | Announces a GOAWAY, waits a round trip, sends it, and waits until every stream ended and its last frame is written. Then `close` |
| `goaway` | Takes no more streams, and returns the id of the last one. Those that are open go on |
| `abort(code)` | Fails the connection with an error code. Then `close` |
| `stop(error = nil)` | Ends every stream and the engine's tasks, for a caller that closed the socket itself |

## Where it differs from RFC 9113

The engine follows the RFC, and makes the same concessions as Go's HTTP/2 stack
where those matter for interoperability:

- A received field value may start or end with a space or tab. Section 8.2.1
  calls that malformed; Go accepts it. The engine never sends one.
- A GOAWAY that raises the peer's earlier last stream id is read as if it
  repeated the earlier one, rather than ending the connection.
- The RFC 7540 priority scheme is ignored, including a stream that depends on
  itself.
- DATA that a client sends after its own reset gets one `STREAM_CLOSED` reset,
  although section 6.4 forbids answering a reset. The connection stays open.
- HPACK table sizes we announced apply before the peer acknowledges them.
- A space inside `:path` or another pseudo-header field is accepted on receipt.
  The engine never sends one.
- Content that ends short of its `content-length` is malformed under section
  8.1.1, but resets nothing. Reading it fails instead, as in Go's server and
  client. Content past the length still resets the stream.

Where the RFC allows either, a server ends the connection for HEADERS on a stream
the client already ended or reset, and a client drops such a frame.

It leaves these to the application, as Go does: the syntax of `:authority`, a
`host` field that differs from `:authority`, and HTTP rules about what a status
allows, such as no `content-length` on a 204.

A response may repeat `content-length` if every value is identical, as RFC 9110
section 8.6 allows and Go's client does. `headers` keeps the fields as received.

It is stricter than Go's server in two cases. A request whose head ends the
stream with a nonzero `content-length` is malformed, as section 8.1.1 says, and so
is a request that repeats `content-length`.

Two more rules are stricter than in Go, and end the connection. On a server,
DATA past the connection window is a `FLOW_CONTROL_ERROR`. On a client, HEADERS,
DATA, WINDOW_UPDATE or RST_STREAM on a stream that was never opened is a
`PROTOCOL_ERROR`, as section 5.1 requires.

## Development

`mise run http2:setup`, then `http2:test`, `http2:check` and `http2:verify`.
`http2:interop` runs Go's HTTP/2 client against this gem, and `http2:h2spec` runs
h2spec. See
[development](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/development.md#http2-engine-development).

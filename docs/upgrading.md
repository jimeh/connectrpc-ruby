# Upgrading

Each section covers one release that needs more than a version bump. Upgrade
every ConnectRPC gem to the same version, as the
[support policy](support.md#match-the-connectrpc-package-versions) requires.
The [changelog](../CHANGELOG.md) lists every change.

## 0.5.10

### Behavior changes

- Falcon's `frame_write_timeout:` and `response_body_timeout:` (default 60
  seconds each) now also apply on HTTP/1.1, as they already did on HTTP/2. A
  response whose client takes no bytes for that long ends, and its connection is
  reset. Previously such a write waited without limit, and a client that stopped
  reading kept its admission slot, its connection and the response's memory. On
  Linux, a client that keeps reading slowly renews the wait, unless it reads less
  than about 6 KB/s with the default buffers and timeouts. On macOS, other
  platforms and Linux before 4.6 nothing renews it, so a client also has to read
  a large part of the server's send buffer within each limit. A server stream,
  server-sent events or a large download now ends if its client reads nothing
  for 60 to 120 seconds while the socket buffers are full. If legitimate clients
  read that slowly or pause that long, raise the options on
  `ConnectRPC::Falcon::Server.new` or in `server_options`, for example
  `server_options { { frame_write_timeout: 300, response_body_timeout: 300 } }`,
  or turn them off with nil. `response_body_timeout:` does not cover
  server-streaming RPCs, and elsewhere the smaller option counts. Both options
  also bound HTTP/2 responses. See [Response write timeout on
  HTTP/1.1](../gems/connectrpc-falcon/README.md#response-write-timeout-on-http11).
- A native streaming, gRPC or gRPC-Web response that fails after a part of a
  message was sent, for example because the call's deadline passed, now ends with
  a stream reset on HTTP/2 or a closed connection on HTTP/1.1. Previously the
  server wrote the status after that part. A client could take it for the rest of
  the message, and a Connect client could deliver a corrupted message to the
  application. The server still records the real code, but a client whose own
  deadline has not passed now reports a code such as `internal`, `canceled` or
  `unavailable`, and the delivery is recorded as `aborted`. See [Responses that
  fail inside a message](streaming.md#responses-that-fail-inside-a-message) for
  the codes.
- A handler can no longer hide such a failure. If it rescues the error from
  `send_message` and returns, the call fails with that error, and every later
  `send_message` raises it again. A handler that returns while another task is
  still inside `send_message` fails the call. A send through an endpoint that was
  kept past the end of the handler and its interceptors, such as one from an
  `on_error` callback, raises `StreamStateError`. It writes nothing, and no longer
  encodes its message or publishes the head.
- A custom host that calls `Server#call_stream`, `Server#call_grpc` or
  `Server#call_grpc_web` must abort the response when that call raises after the
  head was published, and must not end the body normally. Its output can define
  `atomic_writes?` to keep a readable status when nothing of a message was taken.
- `connectrpc-async` now requires async-http 0.107, protocol-http2 0.30,
  io-stream 0.15, protocol-hpack 1.7 and protocol-http1 0.43.1 or later.
  An application that locks an older one must update them together:
  `bundle update async-http protocol-http2 io-stream protocol-http1 protocol-hpack`.
- The native HTTP/2 client transport now limits each response header block to
  10 MiB once decoded, as Go's `net/http` client does. A larger one fails its
  call with `resource_exhausted`. Previously there was no limit, so a server
  could fill the client's memory with headers. See [Response header
  lists](../gems/connectrpc-async/README.md#response-header-lists).
- The same transport now rejects a response with a malformed header block, such
  as a missing, repeated or misplaced `:status`, status 101, an invalid
  `content-length` or several different ones, an invalid field name, a control
  character in a value, a pseudo-header or connection-specific field in trailers,
  or a second final header block. Only that call fails, and the connection stays open. A Connect
  call gets `unavailable`, a gRPC call `internal`, and neither is retried. A call
  whose trailers are malformed fails even if its message arrived.
- A TLS failure on an open connection is now reported as such: a client call
  gets `unavailable` with `HTTP/2 transport failed: TLS error` instead of
  `connection closed`, and the `OpenSSL::SSL::SSLError` as its `cause`. Over
  HTTP/1.1 the message starts with `HTTP/1`. With TLS 1.3 that includes a server
  that rejects a missing or untrusted client certificate, which the client only
  learns after its handshake. `connection closed` still means that the server
  went away.
- On the Async `Host` and Falcon with a `max_header_list_size:` above 64 KiB, a
  gRPC handler that is still reading a request body when its trailers go over
  core's 64 KiB gRPC field limit now gets the error at once, without the body
  bytes it had not read yet. Trailers over `max_header_list_size:` already did
  that.
- Over HTTP/2, a `content-length` of digits is now always decimal. One with a
  leading zero, such as `010`, was read as octal, and `09` was refused.
- With protocol-rack 0.24, which `bundle update` can install, a Falcon or Async
  fallback application no longer sees request headers with an underscore in
  their name, such as `x_request_id`, in the Rack `env`. A client could use one
  to forge the header that a proxy sets with dashes. Read it from
  `env["protocol.http.request"].headers` if you need it.

### Fixes

- On the Async client transports, a unary call no longer hangs when its HTTP/2
  connection fails just after the call wrote a frame. It now ends with
  `unavailable`, as do the other calls on that connection, unless its own
  deadline or cancellation comes first. Previously the call waited for its
  deadline, or without limit if it had none, and until then held up the other
  calls, its places in `max_requests` and `connection_limit`, and
  `close(grace:)`. Calls that the server resets or refuses, by `RST_STREAM` or
  `GOAWAY`, no longer hang either if the connection fails at that moment while
  one of them is still uploading. They end or are sent again as usual.
- On the Async client transports, a call whose own deadline ends it now always
  reports `deadline_exceeded`. Previously a pause of the process, such as garbage
  collection or a thread switch, could end the call shortly before its deadline
  with `unavailable`, which callers often retry. `HTTP1Transport` also reported
  `unavailable` from a stream's `finish` when the deadline passed while it closed
  the response. These transports now also follow the custom `clock:` of a
  `ConnectRPC::Deadline`. If that clock runs slowly or stops, for example in a
  test, the call waits for the response, a cancellation or another limit.
  Previously it ended with `unavailable` once the time that the deadline had left
  had passed in real time. `ThreadedTransport` calls, and `PerCallTransport` calls
  from a plain thread, still give up in real time, with `deadline_exceeded`. See
  [Deadlines](unary.md#deadlines).
- On the Async `Host` and Falcon, a connection that ends no longer waits for the
  tasks that a handler left running. This happened when a cancelled handler ended
  with an error of its own, for example because its `ensure` raised, or caught the
  cancel. Async then does not cancel the tasks that the handler started, so the
  connection kept its descriptor and its place in `max_connections`, and
  `close(grace:)` did not return until those tasks ended by themselves. They are
  now cancelled, and so are those that a response body leaves running. A
  transient task is left alone, as before. On Falcon, a task that a Rack
  application had already cancelled itself, for example with `barrier.stop` in an
  `ensure`, can now get a second cancel when the connection ends, as it already
  could on the Async `Host`. If its own cleanup has to finish, wrap the cleanup,
  not the whole task, in `defer_cancel`. See [Task
  joins](../gems/connectrpc-async/README.md#task-joins).
- On the Async `Host` and Falcon, a connection that ends no longer waits without
  limit for a cancelled streaming handler that had sent nothing. This happened
  when the handler ended with an error of its own, for example because its
  `ensure` raised, or caught the cancel and returned or sent a message. On
  Falcon's HTTP/1.1 it happened to Connect calls when the grace of
  `close(grace:)` or `drain_tls(grace:)` ran out. Over HTTP/2 the handler's
  cleanup also had to wait for something, such as I/O, and then a client that
  disconnected was enough. `close(grace:)` did not return, and the connection
  kept its place in `max_connections`.
- On the Async `Host`, a response that the fallback application returns after its
  connection has ended now has its body closed, with the cancellation as the
  error. Previously nothing closed it.
- On Falcon's HTTP/1.1, nothing follows response bytes that were lost because
  their write was interrupted, such as by `request_body_deadline:`, by an
  application's own `with_timeout`, or by the cancellation of its task. The
  connection is reset, and a later write raises an `IOError`. Previously the
  next response bytes followed the gap, so a client could get a second status
  line in the middle of an earlier response.

## 0.5.9

### Behavior changes

- Falcon's `request_body_timeout:` (default 60 seconds) now also applies to a
  handler's own reads on HTTP/1.1, as it already did on HTTP/2. A unary or
  server-streaming RPC that waits that long for request body bytes finishes
  `canceled`, and a Rack fallback's `rack.input` read raises an `IOError`. The
  connection closes after the response. Previously such a read waited without
  limit, and a client that stopped sending kept its admission slot and
  connection. Each received byte starts the wait again, and client-streaming
  RPCs are exempt. If legitimate clients pause for longer than 60 seconds during
  an upload, raise `request_body_timeout:` on `ConnectRPC::Falcon::Server.new` or
  in `server_options`, for example
  `server_options { { request_body_timeout: 300 } }`, or turn it off with nil.
  The option also bounds HTTP/2 request bodies. See [Request body timeout on
  HTTP/1.1](../gems/connectrpc-falcon/README.md#request-body-timeout-on-http11).
- `connectrpc-falcon` now requires protocol-rack 0.23.1 or later. On 0.23.0, an
  HTTP/1.1 connection stayed open until `idle_timeout`, or without limit if that
  is nil, after a Rack fallback's `rack.input` read failed, unless the
  application closed the input.
- On the Async `Host` and Falcon, a Rack streaming body, one without `each`, now
  waits in `stream.write` once eight chunks are queued for a client that does not
  read, instead of queueing its whole response in memory. When the response ends
  first, because its client goes away or `response_body_timeout` expires, a write
  that waits raises, and the body's task is cancelled. Release what the body holds
  in an `ensure`, inside `Async::Task.current.defer_cancel { ... }` if that has to
  wait, and close the stream only after the last write. A body that raises now
  fails its response, with `RST_STREAM(INTERNAL_ERROR)` over HTTP/2 and a closed
  connection over HTTP/1.1. Previously the client waited for the rest, or got a
  response that looked complete if the body closed its stream in an `ensure`. See
  [Fallback application](../gems/connectrpc-async/README.md#fallback-application).
- With protocol-hpack 1.6 or later, which `bundle update` can install, header
  names and values received over HTTP/2 are BINARY strings, as they always were
  over HTTP/1.1 and as Rack requires for non-ASCII values. With 1.5.1 they were
  UTF-8 strings when valid as UTF-8. RPC metadata holds only ASCII values, so
  only `String#encoding` differs there. A fallback application that expects
  UTF-8 in a non-ASCII path, query, cookie or other header value must label it,
  for example `value.dup.force_encoding(Encoding::UTF_8)`. So must a custom
  instrumentation subscriber that reads non-ASCII headers from
  `ConnectRPC::Instrumentation::Call#carrier`.

### Fixes

- `require "connectrpc/async"` and `require "connectrpc/falcon"` load with
  protocol-hpack 1.7.0. The 0.5.8 gems raise
  `ConnectRPC::Async::UpstreamContractError` with it, because it added an
  optional keyword to a method that they only call.
- On Falcon's HTTP/1.1, a Rack fallback can now read the end of `rack.input` on
  another thread after it registered a listener on
  `env["connectrpc.cancellation"]`. Previously that read blocked and stopped the
  worker's reactor.

## 0.5.7

### Behavior changes

- The Async `Host` and Falcon now reset malformed HTTP/2 requests with
  `PROTOCOL_ERROR` before calling an RPC handler or fallback. Some requests
  previously reached the application or got `STREAM_CLOSED`. Falcon also
  resets requests that used to get 501 for an `upgrade` field or for
  `:protocol` on a method other than CONNECT. Remove connection-specific
  headers and send only `trailers` in `te`. Plain CONNECT remains
  unsupported. A client that sends an empty `:scheme` on
  CONNECT now gets `PROTOCOL_ERROR` instead of `INTERNAL_ERROR`.
  Opening a request on a skipped lower stream ID now ends the connection.
  See [HTTP/2 request fields](support.md#http2-request-fields).
- The Async `Host`, `ServerSession` and the Falcon server now advertise and
  enforce an HTTP/2 `SETTINGS_MAX_HEADER_LIST_SIZE` of 64 KiB by default,
  counting each header field's name and value bytes plus 32. Previously
  header lists were unbounded. A request over the limit now gets an empty
  HTTP 431 without reaching RPC routing or the fallback; a gRPC or gRPC-Web
  request, a request whose kept pseudo-header fields are incomplete, or
  request trailers over it get `RST_STREAM(ENHANCE_YOUR_CALM)`, which gRPC
  clients report as `resource_exhausted`. A client loses its connection with
  `GOAWAY(PROTOCOL_ERROR)` for a header block fragment larger than twice the
  unused part of the limit plus the whole limit, or any later fragment once
  the list is over it, and with `GOAWAY(COMPRESSION_ERROR)` for an HPACK
  string literal longer than the limit, encoded or Huffman-decoded, or for
  malformed HPACK input. If legitimate Connect or fallback
  requests carry larger headers, set `max_header_list_size:` to a larger
  integer, up to 4,294,967,295, on `ConnectRPC::Async::Host.new`,
  `ServerSession.new`, `ConnectRPC::Falcon::Server.new` or in Falcon's
  `server_options`, for example
  `server_options { { max_header_list_size: 262_144 } }`. gRPC and gRPC-Web
  requests stay bound by core's 64 KiB gRPC field limit whatever the setting.
- Falcon now limits each HTTP/1 request head to 1 MiB by default, including
  the request line, header whitespace and all CRLFs through the blank line.
  Previously only individual lines had a parser limit. Over the new limit,
  Falcon sends an empty HTTP 431 and closes before RPC or Rack dispatch.
  A client still writing may see a reset. If legitimate requests exceed
  1 MiB, reduce their headers or set `http1_max_request_head_bytes:` to a
  larger positive Integer on `ConnectRPC::Falcon::Server.new` or in
  `server_options`, for example `server_options { { http1_max_request_head_bytes: 2_097_152 } }`.
  The individual line, body and HTTP/2 limits are unchanged.
- If an HTTP/2 peer resets a stream and then sends response HEADERS on
  that stream while the connectrpc-async client is still writing the request
  head, the reset now decides the call. Previously the client could accept
  the response instead. The client discards those HEADERS and skips the
  unary retry even if the reset was `REFUSED_STREAM`.
- If a GOAWAY sets the last stream ID below the call's ID and the peer then
  sends response HEADERS for that call while the client is still writing
  its request head, connectrpc-async now returns `unavailable`. Previously
  it could resend a Connect unary request, including a POST, when
  `retry_refused: true`. The HEADERS contradict the peer's claim that it
  never processed the request.
- A Rack fallback over HTTP/2, on connectrpc-falcon or behind the
  connectrpc-async `Host`'s `fallback:` (a Rails app included), now finishes
  its response later. The stream writes the frame that ends the response
  (END_STREAM) first, and only then closes the response body, which runs the
  `rack.response_finished` callbacks. Before, the body closed, and the
  callbacks ran, before END_STREAM was written.
  - The server now writes the whole response, END_STREAM included, before
    the callbacks run, so a client can finish reading it before they return.
    Code that relied on the callbacks finishing before the client saw the end
    of the response, such as a test that reads the response and then expects
    the callbacks' effects, has to wait for them instead.
  - A peer reset or connection loss after the last body chunk and before
    END_STREAM now gives the callbacks the error that closed the stream, and
    `ConnectRPC::Rack` finishes the call with delivery `aborted` instead of
    `response_finished`.
  - A peer reset that arrives after END_STREAM was written no longer cancels
    the callbacks; they run to completion with a nil error. A client can still
    send one while its request body is open. Before, the callbacks ran before
    END_STREAM, so any reset during them cancelled them.
  - The request's host admission slot (`max_requests`) stays held until the
    callbacks finish, also for a stream the peer reset. Before, an HTTP/2
    stream released it when the stream closed. Slow callbacks now count
    against `max_requests`, as they already did over HTTP/1.1 on Falcon.
- On the connectrpc-async `Host`, forced retirement, an abort and owner
  shutdown now interrupt a `fallback:` response body whose `close` defers
  cancellation, such as a `rack.response_finished` callback inside
  `Async::Task#defer_cancel`, within `close(grace:)`, as connectrpc-falcon
  already did. Before, such a `close` kept retirement waiting until it
  returned, and kept its admission slot while the host went on serving other
  connections. A response that never reached its stream is not yet covered.

## 0.5.4

### Behavior changes

- Connect calls on connectrpc-hyper and on the connectrpc-async HTTP/2 clients
  (`Transport`, `ThreadedTransport` and `PerCallTransport`) now report a
  server's `RST_STREAM` with the codes connect-go 1.21.1 uses. Before, every
  code except `NO_ERROR` raised `unavailable`, and so did `NO_ERROR` before the
  response head on connectrpc-async. A reset before the response's end
  (END_STREAM) now raises:

  | HTTP/2 error code | Connect code |
  | --- | --- |
  | `NO_ERROR`, `PROTOCOL_ERROR`, `INTERNAL_ERROR`, `FLOW_CONTROL_ERROR`, `SETTINGS_TIMEOUT`, `FRAME_SIZE_ERROR`, `COMPRESSION_ERROR`, `CONNECT_ERROR` | `internal` |
  | `REFUSED_STREAM` | `unavailable`, as before |
  | `CANCEL` | `canceled` |
  | `ENHANCE_YOUR_CALM` | `resource_exhausted` |
  | `INADEQUATE_SECURITY` | `permission_denied` |
  | `STREAM_CLOSED`, `HTTP_1_1_REQUIRED` and unregistered codes | `unavailable` before the response head, as before. After it, `unknown` on unary calls and `internal` on streams |

  The new errors say `HTTP/2 stream reset`, and their `cause` is still the
  transport's own exception. Code that retries only on `unavailable` stops
  retrying the resets that moved to another code. If your server or a proxy in
  front of it resets streams it wants retried, such as with `INTERNAL_ERROR`
  during a restart, add the new code to the retry condition for idempotent
  methods. The single resend of a refused unary call, gRPC calls, GOAWAY and
  connection failures are unchanged.
- A reset after a response head whose status is not 200 now raises the code of
  that status, with `HTTP <status>` as the message, whatever the reset's code:
  `permission_denied` for 403 and `unavailable` for 503. On connectrpc-hyper
  this replaces the `internal` that 0.5.3 raised for `NO_ERROR`. Other resets
  raised `unavailable` on both gems.
- connectrpc-async no longer returns a response that a reset cut short, or
  emptied, as a success:
  - A Connect unary response without `Content-Length` that the server cut short
    with `RST_STREAM(NO_ERROR)` was decoded as if it were complete, and the call
    could return OK with missing data. It now raises `internal`. A Connect
    stream reset that way between its end-stream message and END_STREAM also
    succeeded, and now raises `internal`.
  - When the server ended its response with END_STREAM while the request was
    still open and then reset the stream with a code other than `NO_ERROR`, the
    client dropped the response bytes the caller had not read yet. A Connect
    unary call could then return OK with an empty message, and a stream could
    raise "Missing streaming terminal". The response is now read in full, and
    the reset does not change the result.
  - When the client itself reset the stream before END_STREAM because the server
    sent a malformed frame, such as a `WINDOW_UPDATE` of 0, the call could also
    return OK with missing data. It now raises `unavailable`.
- On connectrpc-async, a Connect server-streaming call whose request is still
  being sent when the server resets the stream with `NO_ERROR` now fails at that
  write with `internal`, without the messages that had already arrived. Before,
  the messages were delivered and the call then raised `internal`.

See [connectrpc-hyper's errors](../gems/connectrpc-hyper/README.md#errors) and
[connectrpc-async's stream resets](../gems/connectrpc-async/README.md#connect-stream-resets).

## 0.5.3

### Behavior changes

- connectrpc-hyper now reports an HTTP/2 response that the server cuts short
  with `RST_STREAM(NO_ERROR)` before its end (END_STREAM) as `internal` with
  `HTTP/2 stream reset`, on gRPC and Connect calls alike, as grpc-go and
  connect-go do. The native failure (reset code 0) is the cause. Before:
  - A reset before the response head raised `unavailable`
    (`HTTP transport failed: stream reset`) on Connect calls. gRPC calls
    already raised `internal`.
  - After the head, the response ended at the reset as if it were complete:
    gRPC calls reported `internal` "Missing final gRPC HEADERS", Connect
    streams `internal` "Missing streaming terminal", a Connect unary call
    decoded whatever body had arrived, `Exchange#read` returned EOF, and a
    streaming write raised `unavailable`
    (`HTTP transport failed: stream closed`).

  So a Connect call reset before its head, and core's client and bidi streams
  whose write finds the reset, now report `internal` instead of `unavailable`.
  A Connect unary call that decoded a truncated body, and could return OK, now
  raises `internal`. gRPC calls and Connect streams that read the response
  after the head keep the `internal` code. A write that finds the reset behind
  response data nobody has read yet still raises `stream closed`. The locked
  hyper 1.13.1 (hyperium/hyper#4296) reports a reset after the head to the
  transport. See [errors](../gems/connectrpc-hyper/README.md#errors).

## 0.5.2

### Behavior changes

- Servers now read a request header name or value that is invalid in its
  string's encoding, such as a UTF-8 string holding a stray `0xFF` byte, or
  whose encoding is not ASCII-compatible, such as UTF-16LE, as bytes. That is
  how they already treated the same bytes tagged ASCII-8BIT. No server entry
  point raises on such a header map any more: `Server#call` (Connect POST and
  GET), `request_protocol`, `start_call`, `call_stream`, `call_grpc`,
  `call_grpc_web` and `cors_response`, with or without instrumentation or
  gRPC-Web. Before, the result depended on the field and the entry point. An
  invalid name or `content-type` raised `ArgumentError` out of the native
  entry points and `request_protocol`, and out of `Server#call` on an
  instrumented or gRPC-Web-enabled server; a plain server's `Server#call`
  answered 500 `internal`. A gRPC-Web `accept` and the preflight fields also
  raised where they were read. Other invalid values reached the call's error
  handling, which passed the `ArgumentError` to `on_error` and answered 500
  `internal` on Connect or status `internal` "Internal error" on gRPC and
  gRPC-Web, except as listed below. A UTF-16LE string could instead raise
  `Encoding::CompatibilityError`. Now:
  - An invalid name is left out of request metadata, like any other name
    outside Connect's metadata rules. It still counts toward the gRPC and
    gRPC-Web field-block limit. Instrumentation carriers keep the field, with
    its name as bytes, where before the carrier was empty and lost trace
    context.
  - An invalid value gets the result any other malformed value of that field
    gets: 415 for `content-type`, 406 for a gRPC-Web `accept`, `internal`
    "Invalid grpc-timeout" or "Invalid grpc-encoding", `invalid_argument`
    "Invalid Content-Length", `invalid_argument` "Invalid Connect timeout" for
    a Connect GET's `connect-timeout-ms`, and 403 for a preflight's
    `access-control-request-headers`. An invalid ordinary metadata value is
    omitted, as before.
  - On a Connect POST, an invalid `content-encoding` is now 501
    `unimplemented` "Supported content encodings: ..." and an invalid
    `connect-timeout-ms` is 400 `invalid_argument` "Invalid Connect timeout".
    For invalid UTF-8 values, both were 400 `invalid_argument` "Malformed
    request metadata". A UTF-16LE `content-encoding` already gave the 501,
    and a UTF-16LE `connect-timeout-ms` gave 500 `internal`, with
    `Encoding::CompatibilityError` passed to `on_error`.
- Header names, in requests and responses, now fold to lower case with ASCII
  rules only, as HTTP field names are ASCII tokens. Before, a valid UTF-8 name
  such as `X-\u212A` (Kelvin sign) folded to the ASCII name `x-k` and reached
  request or response metadata under that name; now it stays non-ASCII and is
  omitted like any other name outside Connect metadata rules.
- Clients, for unary, streaming and gRPC calls, also read response header
  and gRPC trailer fields that are invalid in their encoding, or whose
  encoding is not ASCII-compatible, as bytes. An invalid name is left out of
  response metadata and trailers, and an invalid `content-type` or
  `content-encoding` fails as any other unexpected value of that field does.
  Before, an invalid UTF-8 header name failed a unary Connect call with
  `internal` "Malformed response metadata" and raised `ArgumentError` to the
  caller of a gRPC or streaming call. A UTF-16LE name, in response headers
  or gRPC trailers, raised `Encoding::CompatibilityError` to the caller.
- A streaming terminal's metadata field whose value is not a list is now
  omitted, as [Bounds and protocol](streaming.md#bounds-and-protocol)
  documents for invalid fields. Before, a string became a one-value field,
  and `null` or an empty object an empty one.

## 0.5.1

### Behavior changes

- connectrpc-hyper's HTTP/2 dial now waits for the server's preface (its
  SETTINGS frame), as grpc-go does, and `connect_timeout` bounds that wait
  from dial start. A server that completes the TCP or TLS handshake but never
  sends SETTINGS now fails the dial, and every call waiting for it, with
  `unavailable` (`HTTP transport failed: timed out`) at `connect_timeout`,
  where those calls waited until their own deadlines before. The first call on
  a new HTTP/2 connection now waits one more round trip before its request
  goes out; calls on an existing connection do not. With
  `connections: :per_call`, every call dials its own connection, so every
  HTTP/2 call pays that round trip. A connection that ends
  before its preface, such as a TLS 1.3 server rejecting a missing client
  certificate, fails the dial with that connection's failure as before. See
  [the preface](../gems/connectrpc-hyper/README.md#the-http2-preface).

### New options

These are additive; existing code needs no change.

- `ConnectRPC::Async::HTTP1Transport.new` takes `connection_observer:`, which
  receives the same `ConnectionEvent` values as `Transport`, so
  `ConnectRPC::Metrics::ConnectionObserver` records HTTP/1.1 connections too.
  It defaults to nil, which publishes nothing. See
  [Observing connections](../gems/connectrpc-async/README.md#observing-connections).
- `ConnectRPC::Hyper::Transport.new` accepts `connection_observer:`, nil or
  anything that responds to `call`, which receives
  `ConnectRPC::Hyper::ConnectionEvent` values on a Ruby thread the transport
  starts with its first call or `close`. Core's
  `ConnectRPC::Metrics::ConnectionObserver`, and so the Prometheus and Yabeda
  sinks' `connection_observer(transport:)`, record them unchanged.
  `Transport#connection_events_dropped` reports events a stalled observer
  lost. Without the option nothing changes. See
  [connection observer](../gems/connectrpc-hyper/README.md#connection-observer).

### New metrics

- `connectrpc/metrics`, and so connectrpc-prometheus and connectrpc-yabeda,
  record two new always-on histograms,
  `<namespace>_server_response_start_seconds` and
  `<namespace>_client_response_start_seconds`, with the base labels and the
  duration buckets. Scrapes show their new series; no action is needed,
  and existing metric names, labels, buckets and help text are unchanged. See
  [Metrics](../gems/connectrpc-prometheus/README.md#metrics).

### New lifecycle callbacks

- Instrumentation observers may implement `response_started(start)` and
  `request_ended(ended)`, which receive the new
  `Instrumentation::ResponseStart` and `Instrumentation::RequestEnd` records.
  Core discovers them like the other optional callbacks, so existing
  subscribers need no change and see no difference. See
  [RPC lifecycle observation](design.md#rpc-lifecycle-observation).

### New span attributes

- connectrpc-otel spans record `connectrpc.response.start_offset` and
  `connectrpc.request.end_offset`, and connectrpc-sentry spans and
  transactions record the same keys as span data: seconds from the start of
  the RPC's lifecycle to its response head and to the end of its request
  stream, from the new lifecycle callbacks. No action is needed; existing
  attributes are unchanged. A span records an offset only when its event
  fires, so Connect unary spans have no request end offset, and a nested
  Sentry server span has no start offset when core publishes the response head
  after `processing_finished`, as on Rack, Rails and Testing when a buffered
  gRPC-Web call fails before core publishes its head. Under an
  OpenTelemetry span attribute count limit the offsets are dropped before any
  other attribute. See
  [OTel processing and delivery](../gems/connectrpc-otel/README.md#processing-and-delivery)
  and [Sentry data and privacy](../gems/connectrpc-sentry/README.md#data-and-privacy).

## 0.5.0

### Behavior changes

- On Falcon's native HTTP/1.1 path (Connect unary and streaming, and gRPC-Web),
  a server Context is now cancelled, with reason `:canceled`, while its handler
  runs: by the client's EOF once the request body is complete, including a
  half-close (`shutdown(SHUT_WR)`) and a TLS `close_notify`; by a connection
  reset or failed TLS session; by a request body read or a response write that
  fails on the transport; and by a hard stop (`close(grace:)` after its grace
  expires or with `grace: 0`, owner abort). A later request on a connection
  already known gone starts cancelled. `on_cancel` listeners run, and
  `cancelled?` is true, before the handler unwinds. Normal completion, a
  graceful drain within its grace and a byte Falcon reads from a pipelined next
  request still never cancel; after that byte the call is watched no further, as
  on Go's `net/http`. A next request that Falcon's parser had already buffered
  when watching started does not stop it, so an EOF the watcher then reads
  cancels the current call, and if Falcon goes on to dispatch the buffered
  request, that request starts cancelled. Falcon's Rack fallback follows these
  rules only once its app listens; see the `ConnectRPC::Rack` entry below.
  HTTP/1.1 has no request-level half-close, so unlike HTTP/2 a client that
  half-closes after its request now cancels the call, although it still
  receives any response the handler writes. The exception is a request body
  read to the connection's end, as with a transfer coding other than chunked:
  there the half-close ends the body, the call continues normally and nothing
  watches it.
- Processing outcomes shift with it. A handler that keeps running after such a
  disconnect and then reaches a commit point or `check!` now finishes
  `canceled`, where it finished `OK` but undelivered before. A client that
  half-closed still reads the response, so a call it used to receive as a
  delivered `OK` now delivers that cancellation instead. A request body read
  that fails because the client reset or closed early, such as a FIN inside a
  chunk-size line, now finishes `canceled` where it finished `internal`, and is
  no longer reported to `on_error`. Malformed framing on a connection that stays
  open keeps its outcome. Tracing, metrics and health Watch observe the same
  change: Falcon HTTP/1.1 `canceled` counts rise and `internal` and
  `OK`-undelivered counts fall, and a Watch whose HTTP/1.1 client leaves now
  releases its watcher at once.
- `ConnectRPC::Rack`, and so every Rails controller through
  `transfer_response`, now passes `env["connectrpc.cancellation"]`, when a host
  injects it, to core as the call's cancellation token. Other Rack hosts can
  inject the key too; see
  [host cancellation token](../gems/connectrpc-rack/README.md#host-cancellation-token).
  Falcon's Rack fallback injects it, so existing `ConnectRPC::Rack` and Rails
  calls it serves now finish `canceled` when their client leaves before the
  call commits, without any application change. On HTTP/1.1 that is a
  disconnect after the request body was read, a failed interim (100 or 103)
  write while the app runs, a hard stop, or a connection already known gone; a
  failed `rack.input` read keeps its outcome. On HTTP/2 the key holds the
  stream's own token, so a peer reset before processing commits, including
  during a `rack.input` read, finishes `canceled` under core's usual deadline
  arbitration; a reset after commit affects only delivery. A Rails middleware
  that reads the body first surfaces its own error. Listeners may run in the
  HTTP/1.1 watcher or connection task, or the HTTP/2 stream's reader, as for
  native calls. An ordinary Rack request that never listens on the token
  creates no watcher.
- On Puma 8.1 or a later 8.x release, the new opt-in
  `ConnectRPC::Rack::PumaDisconnect` middleware supplies that token. Nothing
  changes until an application adds it before `ConnectRPC::Rack`, or at index
  0 of a Rails stack. Then a call whose TCP client closes, half-closes or
  resets while the handler runs finishes `canceled`, its listeners may run on
  the middleware's poller thread, and each process gains one thread. See
  [Puma disconnect detection](../gems/connectrpc-rack/README.md#puma-disconnect-detection).
- Over HTTP/2, a Rack fallback response with a body that its stream never
  carries, because the client reset the stream or the connection closed before
  the response's HEADERS were written, or after them and before the body
  started, now closes with the error that closed the stream. This applies to
  Falcon's fallback and to a protocol-rack app behind the Async `Host`'s
  `fallback:`, whose `rack.response_finished` callbacks now receive that error
  instead of nil. `ConnectRPC::Rack` then finishes the call with delivery
  `aborted` instead of `response_finished`. OTel records `connectrpc.delivery`
  as `aborted` and, when processing succeeded, marks the span
  `delivery_aborted`. Sentry does the same with `unknown_error`, but only for a
  transaction it owns; nested under a Rack or Rails host span, it finishes
  before delivery is known. `delivery_aborted_total` counts the call whatever
  its code. A native `Protocol::HTTP` fallback's body receives
  the same error in `close`. See [delivery, cancellation and
  metadata](support.md#delivery-cancellation-and-metadata).
- `on_cancel` listeners may now run in Falcon's HTTP/1.1 disconnect watcher or
  connection task. Keep them short and nonblocking, as the listener contract
  already requires. See
  [delivery, cancellation and metadata](support.md#delivery-cancellation-and-metadata).
- `connectrpc-async` now patch-pins io-stream to `~> 0.14.0`, because the
  HTTP/1.1 disconnect watcher appends the bytes it reads ahead of the parser to
  io-stream's private read buffer. An application that locks a newer io-stream
  must stay on 0.14.x until a later ConnectRPC release raises the pin. See
  [dependency constraints](development.md#gem-dependency-constraints).

## 0.4.1

### Behavior changes

- A gRPC or gRPC-Web server replaces a terminal whose status cannot be encoded
  with `internal` only when the status codec raises `CodecError`, as the
  [gRPC guide](grpc.md) describes. Any other exception raised while the
  terminal is encoded, such as one a timeout library delivers with
  `Thread#raise` or a bug in a custom `status_codec:`, now propagates unchanged
  and aborts the call like any other exception that escapes processing, for
  example as an HTTP/2 stream reset. Before, it became an `internal` terminal.
  A custom status codec that raises another exception for a status it cannot
  encode should raise `CodecError` instead. The Google protobuf binding's
  `encode_status` now converts the `RuntimeError` protobuf raises when a binary
  encode fails, such as past its 2 GiB size limit, to `CodecError`, as its
  `encode` already did.
- A Connect, gRPC or gRPC-Web server stream served through the host SPI
  (`Server#call_stream`, `Server#call_grpc` or `Server#call_grpc_web`) no
  longer hands a message to the host's output after or during its terminal
  when code that kept the writer sends: a `processing_finished` subscriber after
  a successful call, or the host's output while it accepts the terminal. The
  send now raises `StreamStateError` ("Stream scope is closed"). The bundled
  Async and Falcon hosts already ran those subscribers after the stream closed,
  and Rack serves only unary gRPC-Web, which has no writer. See
  [the streaming guide](streaming.md#handlers-and-publication).

## 0.4.0

### The supported 0.x contract

0.4.0 adopts the [supported 0.x contract](support.md). Within the 0.4.x series,
patch releases preserve the documented application API, extension SPI and wire
defaults, except for the interoperability policies the contract marks
provisional. Breaking changes to that API, SPI or those defaults wait for a
minor release and its migration notes here. The connectrpc-hyper Windows
platform gems are also provisional and may change or be withdrawn within 0.4.x.
The contract covers matching versions of the ConnectRPC gems in its qualified
environment and makes no 1.x promise.

### Breaking change: connectrpc-on-rails requires Rails 8.1

`connectrpc-on-rails` now requires `actionpack >= 8.1.4.1, < 8.2`. Rails 8.0
reached the end of its security support on 2026-11-07, and 8.1.4.1 is the 8.1
security release of 2026-11-04, so Bundler no longer resolves the adapter with
Rails 8.0 or with an 8.1 patch older than 8.1.4.1. Upgrade the application to
Rails 8.1.4.1 or later before upgrading the ConnectRPC gems. The adapter's API
is unchanged.

### Breaking change: the connectrpc gem no longer ships docs/

The `connectrpc` archive no longer includes `docs/design.md`,
`docs/development.md`, `docs/grpc.md`, `docs/grpc-web.md`, `docs/rbs.md`,
`docs/streaming.md` or `docs/unary.md`. Their relative links did not resolve
in an installed gem. Read the guides on
[GitHub](https://github.com/jimeh/connectrpc-ruby/tree/main/docs), where the
gem's new `documentation_uri` metadata points; each other gem's points to its
README. Every shipped README links to documentation, other gems and images
with absolute GitHub URLs. Tooling that read the guides from the installed
gem's directory needs a checkout instead.

### Behavior changes

- The Google protobuf binding converts only the failures google-protobuf and
  `JSON` raise for bad input into `CodecError`: `Google::Protobuf::Error`,
  `ArgumentError`, `JSON::JSONError` and the `RuntimeError` protobuf raises
  when a binary encode fails, such as past its nesting limit. Any other
  `RuntimeError` or `TypeError` raised while the binding encodes or decodes a
  message or gRPC status, such as one a timeout library delivers with
  `Thread#raise`, now leaves the binding unchanged. A client call raises it to
  its caller instead of an `invalid_argument` or `internal` `Error`. A server
  treats it like any other unexpected exception: the response is `internal`
  and `on_error` receives the original exception. A gRPC or gRPC-Web status
  that cannot be encoded still ends the call with `internal`. A `CodecError`
  keeps the protobuf or JSON error as its `cause`.
- After a terminal envelope, a native Connect streaming client no longer
  requires HTTP EOF and transport completion within one second. With an RPC
  deadline, which streaming calls have by default (`timeout: 30`), core adds no
  tail timer and the deadline bounds that wait, as in connect-go: a server or
  proxy that sends EOF late but before the deadline now succeeds instead of
  failing with `unavailable`, and a peer that never sends EOF fails with
  `deadline_exceeded` when the deadline expires. Limits a transport applies to
  every wait remain, such as the HTTP/1.1 transport's 1-second cleanup
  allowance. Without a deadline (`timeout: nil` and no `deadline:`), the bound
  is 30 seconds instead of 1, and a stalled tail still fails with `unavailable`.
  A call that relied on the one-second bound to fail fast should set a shorter
  deadline. Extra bytes after the terminal still fail with `internal`. This
  applies to every transport that uses core's streaming session, and gRPC is
  unchanged. See the streaming guide's
  [completion policy](streaming.md#completion-policy).
- A gRPC-Web call whose response head core rejects before handing it to the
  host, because application metadata conflicts with the server's CORS policy
  or the head exceeds the 64 KiB field limit, no longer raises and aborts the
  response, which Rack app servers turned into a 500 without CORS fields. The
  client now receives status 200 with protocol and CORS fields only and a
  trailer frame carrying the error: `internal` "Conflicting application CORS
  policy", `resource_exhausted` "gRPC field block exceeds byte limit", or the
  handler's own error when it failed. Application response and error metadata
  from the rejected head is not sent. See
  [CORS and Rails](grpc-web.md#cors-and-rails).
- On the native HTTP/2 hosts (the Async `Host` and Falcon over HTTP/2), a
  server Context is now cancelled, with reason `:canceled`, by a peer
  `RST_STREAM` of any code, not only `CANCEL`; by an abnormal local stream
  reset, such as a stalled request body or a flow-control violation; and by
  connection loss or a hard stop (`close(grace:)` after its grace expires or
  with `grace: 0`, a keepalive or frame write abort, a `too_many_pings`
  decision, owner abort). `on_cancel` listeners run, and `cancelled?` is true,
  before the handler unwinds. A client half-close, normal completion and a
  graceful drain within its grace still never cancel. HTTP/1.1 hosts are
  unchanged.
- Processing outcomes shift with it. A handler that keeps running after such a
  reset and then reaches a commit point or `check!` now finishes `canceled`,
  where it finished `OK` but undelivered before. A request read that such a
  reset fails, for example a body stalled past `request_body_timeout`, a
  flow-control violation or a non-`CANCEL` peer reset during the read, now
  finishes `canceled` where it finished `internal`, and is no longer reported
  to `on_error`; alerts on `internal` rates or captured exceptions see fewer of
  them. A handler that retirement interrupts still records its `Async::Cancel`
  as the error, usually without a status code, now with its Context already
  cancelled. Tracing, metrics and health Watch observe the same change: a Watch
  whose peer resets its stream with any code now releases its watcher at once.
- `on_cancel` listeners may now run in a host task, such as the connection
  reader, a request body timer, or a connection's or the host's cleanup task.
  Keep them short and nonblocking, as the listener contract already requires;
  one that calls a blocking host API, such as `close`, from there breaks it. See
  [delivery, cancellation and metadata](support.md#delivery-cancellation-and-metadata).
- `ConnectRPC::Transports::NetHTTP` now fails a response whose head has a
  header value with a bare CR as `unavailable` with
  `HTTP transport failed: malformed response`, and records the failure on the
  call's lifecycle, as it does for other malformed responses. It used to raise
  Net::HTTP's plain `ArgumentError`. Code that rescued `ArgumentError` for this
  case should handle `ConnectRPC::Error` instead.

## 0.3.1

### Behavior changes

- When a `ThreadedTransport` or `PerCallTransport` stream operation waits past
  its deadline for a stalled owner thread and fails with `deadline_exceeded`,
  the stream's exit wait now ends by the deadline plus the cleanup allowance
  too. A stream block that rescues that error and returns no longer waits
  another allowance: with a stalled owner and the default deadline clock, a
  block that returns at once gets its call back one allowance past the
  deadline on `ThreadedTransport` and two on `PerCallTransport`, instead of
  two and three. See
  [streams from ordinary threads](../gems/connectrpc-async/README.md#streams-from-ordinary-threads).
- A connectrpc-hyper streaming write that starts after the server reset the
  stream, or ended its response and the stream, raises instead of returning
  success and discarding the message. It raises the stream's own failure when
  the response side already knows it, such as `canceled` for a gRPC
  `RST_STREAM(CANCEL)`, and otherwise `unavailable`. Core's client streams
  then stop writing and report the server's error status, as connectrpc-async
  does, or keep the write's `unavailable` when the response carries no error
  status, or when a gRPC reset sits behind unread response data.
  A single write of 2 GiB or more raises `ArgumentError`. See
  [writes after the stream ended](../gems/connectrpc-hyper/README.md#errors).
- Over HTTP/2, when a server ends its response with END_STREAM while the
  request body is still open and does not reset the stream, connectrpc-hyper
  and connectrpc-async now reset the stream with `RST_STREAM(NO_ERROR)`, as
  grpc-go's client does, instead of leaving it half-open. Once the transport
  sees the response's end, later writes raise `unavailable` instead of
  succeeding and discarding the message, and the response's messages and status
  still reach the caller, so core's client streams stop writing and report the
  server's error status. connectrpc-hyper sees an end that sits behind response
  data nobody has read only once that data is read. A request whose
  `close_send` came first still ends with END_STREAM and no reset, and HTTP/1.1
  is unchanged. See
  connectrpc-hyper's [errors](../gems/connectrpc-hyper/README.md#errors),
  including the cases where hyper sees the end or sends the reset late, and
  connectrpc-async's
  [native streaming](../gems/connectrpc-async/README.md#native-streaming).
- A server-streaming call, Connect or gRPC, or a gRPC unary call whose request
  write fails now reports the response's outcome instead of `unavailable`, as
  grpc-go's and connect-go's clients do: an OK response returns its messages, a
  remote error raises, and a response that never completes raises the read's own
  failure. So a server that answers OK before it read the whole request, which
  the HTTP/2 transports above now reset, still returns its reply. Because core
  then waits for the response within the call deadline, a server that never
  answers fails the call with `deadline_exceeded` when the deadline expires
  instead of with `unavailable` within 100 ms. Other request failures, such as
  encoding, message-size limits, cancellation and the deadline, still end the
  call, and client-streaming and bidi calls keep a failed write's `unavailable`
  over an OK status. Instrumentation outcomes no longer carry the forgiven
  write's failure, nor the transport failure behind it when the transport makes
  it the write error's cause, as connectrpc-hyper and connectrpc-async do. See
  the streaming guide's [completion policy](streaming.md#completion-policy).
- A first connectrpc-hyper use (call, stream open or close) whose tokio runtime
  cannot fully start now raises `fatal` within 5 seconds per start attempt
  instead of hanging with the GVL held, and a later use starts the runtime
  again. This happens when the OS refuses the runtime's second worker thread
  after the first started. A start that takes longer than 5 seconds for any
  other reason also raises; if it finishes later, the next use gets its
  runtime. A `close` whose helper thread cannot start retries once on its own
  thread, so it can wait for two attempts. See
  [errors](../gems/connectrpc-hyper/README.md#errors).
- connectrpc-falcon's Rack fallback now runs the app's `call`, its
  `rack.response_finished` callbacks and its Rack body `close` on one request
  fiber, over HTTP/1.1 and HTTP/2, so Rails' executor completes each request on
  the fiber that ran it. Before, the callbacks and close ran on the connection
  writer or the HTTP/2 output task, so a Rails app with
  `config.active_support.isolation_level = :fiber` left each request's
  ActiveRecord connection checked out by a finished fiber and never reset that
  fiber's `CurrentAttributes` or query cache. Request metrics, HTTP/1.1
  admission and the next HTTP/1.1 keep-alive request still wait for
  completion. Over HTTP/2, a peer reset still releases the stream's admission
  slot when the stream closes. A client can finish reading the response before
  completion ends, as with plain Falcon.
  See
  [Rack fallback completion](../gems/connectrpc-falcon/README.md#rack-fallback-completion).

These affect Falcon's native HTTP/1.1 Connect unary and gRPC-Web requests. See
[HTTP/1.1 input retirement](../gems/connectrpc-falcon/README.md#http11-input-retirement)
and [rejected HTTP/1 Web input](../gems/connectrpc-falcon/README.md#rejected-http1-web-input).

- When a gRPC-Web request is rejected before its body has been read, Falcon now
  reads up to 256 KiB of the rest before the rejection, bounded per read by
  `request_body_timeout` and in total by the request's `grpc-timeout`, instead
  of within one 100 ms allowance. A client that pauses its upload now receives
  the error instead of a reset. A remainder above the limit, or one that
  stalls, expires or is malformed, still receives the error with
  `Connection: close`, and the connection closes 500 ms after the reply. Before,
  the connection was reset without a response. Without a `grpc-timeout`, only
  each read wait and the 256 KiB limit bound the read, so a client that trickles
  its upload can hold the request until drain grace or owner shutdown; lower
  `request_body_timeout` to shorten each wait.
- When a Connect unary POST or GET response is ready before its request
  body has been read, Falcon now reads up to 256 KiB of the rest before the
  response head, with the same bounds, as Go's `net/http` server does. The
  connection stays open when that read reaches EOF, and otherwise closes after
  the reply. Before, the response went first, async-http then read the whole
  remainder with no byte cap, and after a partly read chunked body the next
  request on the connection waited until `idle_timeout` closed it. Early unary
  errors with a stalled upload now wait for `request_body_timeout` (default 60
  seconds) or the Connect deadline; lower `request_body_timeout` to answer them
  sooner.

## 0.3.0

### Breaking change: Steepfiles name core explicitly

Only applications that type-check with Steep or RBS are affected. The optional
gems' signature manifests no longer name connectrpc gems, because
`rbs collection` locks every manifest dependency as a standard library and then
fails to load the whole environment. Without `rbs collection`, an optional
library therefore no longer loads core's signatures. Add `library "connectrpc"`
beside each optional connectrpc library, and `library "connectrpc-async"` beside
`library "connectrpc-falcon"`:

```ruby
target :app do
  library "connectrpc"
  library "connectrpc-async" # Required by connectrpc-falcon.
  library "connectrpc-falcon"
  check "app"
end
```

Projects that use `rbs collection` now install every connectrpc package as a
gem in any Gemfile order and need no other change. Runtime behavior, generated
code and signature declarations are unchanged. See
[package APIs](rbs.md#package-apis-and-extension-contracts).

### Breaking change: Service#methods is now Service#rpcs

`ConnectRPC::Service.new` takes `rpcs:` instead of `methods:`, and the reader
is `Service#rpcs`. The old name shadowed Ruby's `Object#methods`, so reflection
on a service returned its declarations. There is no alias: `service.methods`
is Ruby's method list again and `Service.new(methods: ...)` raises
`ArgumentError`.

- Regenerate every `_connect.rb` with the 0.3.0 `protoc-gen-connectrpc-ruby`
  plugin. Files generated by 0.2 call `Service.new(methods: ...)` and fail to
  load on 0.3.0.
- Replace `ConnectRPC::Service.new(name: ..., methods: [...])` with
  `rpcs: [...]` in hand-written declarations.
- Replace `SERVICE.methods` and other `Service#methods` reads with
  `SERVICE.rpcs`.
- Steep users: the signature changes the same way.

### Breaking change: OpenTelemetry semantic conventions 1.45.0

`connectrpc-otel` emits the
[semantic conventions 1.45.0](https://github.com/open-telemetry/semantic-conventions/blob/v1.45.0/docs/rpc/README.md)
RPC attributes directly. It does not emit the old names alongside the new ones
and has no `OTEL_SEMCONV_STABILITY_OPT_IN` mode. The instrumentation scope's
`connectrpc.semconv.version` is `1.45.0`. Update dashboards, alerts and
queries that read these attributes:

| Before 0.3.0 | 0.3.0 |
| --- | --- |
| `rpc.response.status_code` | `rpc.status_code` |
| `connectrpc.request.metadata.<key>` (Connect) | `rpc.request.header.<key>` |
| `rpc.request.metadata.<key>` (gRPC, gRPC-Web) | `rpc.request.header.<key>` |
| `connectrpc.response.metadata.<key>` (Connect) | `rpc.response.header.<key>` |
| `rpc.response.metadata.<key>` (gRPC, gRPC-Web) | `rpc.response.header.<key>` |

Status code values keep their casing: `OK` on success, lower-case Connect error
codes and upper-case gRPC codes, including `CANCELLED`. Every protocol now uses
the same metadata prefixes. Response headers and response trailers are
separate: a name listed in `response_metadata:` records only response headers,
and the new `response_trailers:` keyword of `Subscriber.new` records trailers
as `rpc.response.trailer.<key>`. Move trailer names, such as a Connect unary
`trailer-x-tail` that `response_metadata: ["trailer-x-tail"]` could not
select, to `response_trailers: ["x-tail"]`. Values under names ending in `-bin`
are recorded as standard padded base64.

SERVER spans now carry `server.address`, and `server.port` when the request
gives one explicitly, from the request's `Host` or HTTP/2 `:authority`. Rack
and Rails pass `Host`, and the native Async and Falcon hosts pass the
authority. See [semantic conventions and error status](../gems/connectrpc-otel/README.md#semantic-conventions-and-error-status).

`connectrpc-sentry` span data uses the same names. Its
`rpc.response.status_code` is now `rpc.status_code`, with the same casing.
`rpc.server` spans and transactions carry `server.address` from the same
request authority, and `server.port` when the request gives one. Update Sentry
queries, dashboards and alerts that read the old name. Sentry records no RPC
metadata, so the header and trailer changes do not apply to it. See
[data and privacy](../gems/connectrpc-sentry/README.md#data-and-privacy).

Lifecycle subscribers also see trailers separately. `Instrumentation::Outcome`
has a `response_trailers` member with trailing metadata, without any
`trailer-` wire prefix, for every protocol and role. Connect unary
`Outcome#response_metadata` no longer contains the `trailer-*` header names,
and streaming client outcomes now carry the received response headers instead
of an empty snapshot. `Outcome.new` callers that omit `response_trailers` keep
working with an empty snapshot. See
[RPC lifecycle observation](design.md#rpc-lifecycle-observation).

### New service and call options

These are additive; existing code keeps working once the rename above is done.

- `binding:` is optional on `Client.new`, `Server.new` and
  `ErrorDetail#decode`. Omitted or nil, it uses the Google protobuf binding
  once `require "connectrpc/bindings/google_protobuf"` has loaded it, and
  raises `ArgumentError` naming that require otherwise. Generated `_connect.rb`
  files now require it, so code that loads a generated service can drop both
  the require and `binding:`. A custom binding is still passed explicitly.
- The Rails `connect_binding` hook defaults to nil, which selects that same
  binding, instead of raising `NotImplementedError`. Controllers that override
  it are unchanged.
- Generated services add `handlers_for(impl, strict: false)`, which maps each
  RPC to `impl`'s public method of the same snake-case name. RPCs the object
  lacks are omitted and answer `unimplemented`; `strict: true` raises
  `ArgumentError` naming them. The keyword `handlers(...)` is unchanged. See
  [the generated service API](unary.md#use-the-generated-service-api).
- `Client#call`, `#server_stream`, `#client_stream` and `#bidi_stream`, and
  the generated wrappers, accept `deadline:`. The call uses the earlier of it
  and `timeout:`, so a handler can pass `deadline: context.deadline` to a
  downstream call. Nothing propagates implicitly. See
  [deadlines](unary.md#deadlines).
- `ConnectRPC::Transports::NetHTTP.new` accepts `ca_file:`,
  `certificate_chain:` and `private_key:`, validated like the Async client
  transports' options, and `proxy:`. See
  [NetHTTP TLS and proxies](unary.md#nethttp-tls-and-proxies).
- `ConnectRPC::Keepalive` is part of core and loads with `require
  "connectrpc"`. It is the class connectrpc-async called
  `ConnectRPC::Async::Keepalive`, with the same constructor, validation,
  equality and freezing; that name remains an alias, so existing code needs no
  change. Signatures that named `ConnectRPC::Async::Keepalive` keep working.
- The new optional `connectrpc-hyper` gem adds `ConnectRPC::Hyper::Transport`,
  a client transport on a Rust extension (hyper, h2, rustls and tokio) that
  makes Connect and native gRPC calls of every shape from any thread without
  an Async reactor. It publishes prebuilt platform gems and a source gem. It
  needs a matching `connectrpc` and a prebuilt platform gem, or Rust 1.85+,
  libclang and a C compiler for the source gem. See the
  [package guide](../gems/connectrpc-hyper/README.md).
- `ConnectRPC::Async::PerCallTransport` makes Connect and native gRPC unary
  and server-streaming calls over one HTTP/2 connection per call. It takes no
  origin, keeps no connection between calls and works from any thread or
  inside a reactor. Its `proxy:` option defaults to `:environment`, which
  chooses the proxy by the request URL's scheme, as NetHTTP does:
  `HTTP_PROXY` for h2c (`http://`) targets and `HTTPS_PROXY` for TLS targets,
  minus `NO_PROXY`. Pass `proxy: nil` to always connect directly. See
  [one-off calls](../gems/connectrpc-async/README.md#one-off-calls) and
  [its proxies](../gems/connectrpc-async/README.md#proxies).
- `ConnectRPC::Async::Transport`, `ThreadedTransport` and `HTTP1Transport`
  accept the same `proxy:` option, chosen by the origin's scheme. HTTP/2
  connections and `https://` HTTP/1 origins tunnel with `CONNECT`; `http://`
  HTTP/1 origins send absolute-form requests to the proxy, as NetHTTP does.
  See [proxies](../gems/connectrpc-async/README.md#proxies).

### Behavior changes

This affects core clients.

- `timeout: 0` and negative timeouts, and `ConnectRPC::Deadline.new` with zero
  or a negative value, are an already-expired deadline: the call raises
  `deadline_exceeded` before the transport runs, as grpc-go does. Before 0.3.0
  they raised `ArgumentError`. Code that computes a remaining budget, such as
  `timeout: context.deadline.remaining`, now fails with `deadline_exceeded`
  once it reaches zero. Infinite, NaN and non-numeric timeouts still raise
  `ArgumentError`.
- Every core client sends a default User-Agent:
  `connectrpc-ruby/<version> (ruby <RUBY_VERSION>)` for Connect and
  `grpc-ruby-connectrpc/<version> (ruby <RUBY_VERSION>)` for gRPC. A
  `user-agent` in call metadata or set by an interceptor still wins, and
  `"user-agent" => []` sends none. Servers that match on the old `Ruby` value
  or on its absence need updating.

These affect the core `Net::HTTP` transport.

- It uses the proxy environment by default, as Go's `net/http` does:
  `HTTPS_PROXY` for `https://` URLs and `HTTP_PROXY` for `http://` URLs, minus
  `NO_PROXY`, `localhost` and loopback addresses. Before 0.3.0 it ignored them.
  An environment proxy with a scheme other than `http://`, such as a
  `socks5://` value set for another tool, now fails affected calls with
  `unavailable`. Pass `proxy: nil` to connect directly as before.
- It no longer sends Net::HTTP's `User-Agent: Ruby`; requests carry the client
  default above or exactly the request's `user-agent` values.
- It opens its own sockets, so it no longer calls `Net::HTTP#connect`.
  Instrumentation that hooks that method, such as the connection span of
  `opentelemetry-instrumentation-net_http`, no longer observes connection
  setup. Request spans and propagation through `Net::HTTP#request` are
  unchanged.
- TLS requires version 1.2 or later, offers ALPN `http/1.1`, and disables
  session tickets and session resumption, matching the Async client transports.
- It dials resolved addresses as Go's `net.Dialer` does, instead of Ruby's
  `TCPSocket` Happy Eyeballs: addresses of one family are tried in order, each
  with a share of the remaining deadline, and the other family starts 300 ms
  later.

These affect the Async `Transport`, `ThreadedTransport` and `HTTP1Transport`.

- They use the proxy environment by default, as `PerCallTransport` and the
  core `Net::HTTP` transport do: `HTTPS_PROXY` for `https://` origins and
  `HTTP_PROXY` for `http://` origins, minus `NO_PROXY`, `localhost` and
  loopback addresses. In a CGI process (`REQUEST_METHOD` set), a set
  `HTTP_PROXY` fails `http://` calls with `unavailable` before `NO_PROXY`,
  `localhost` or loopback is considered, as in NetHTTP. Before 0.3.0 they
  ignored the environment and always connected directly. A process whose
  environment sets a proxy for other tools now sends these connections
  through it, and an environment proxy with a scheme other than `http://`
  fails affected calls with `unavailable`. Pass `proxy: nil` to connect
  directly as before. `ThreadedTransport` reads the environment on the thread
  that constructs it.
- Their `inspect` now ends with `proxy=environment`, `proxy=explicit` or
  `proxy=direct`.

`Thread#raise` and `Thread#kill` from another thread into a thread that runs
a reactor, as Rack::Timeout does, are documented as unsupported for the Async
client transports and the Async and Falcon hosts. Earlier docs called them
best-effort for the client transports. Inside a reactor, use RPC deadlines,
Async task cancellation, `with_timeout`, or `Timeout.timeout` from an Async
task. Callers on threads that run no reactor, such as `ThreadedTransport` and
`PerCallTransport` callers outside a reactor, are not affected. See
[Interrupts inside a reactor](../gems/connectrpc-async/README.md#interrupts-inside-a-reactor).

A `ThreadedTransport` call, stream operation or `close` from an Async task no
longer defers `Thread#raise` and `Thread#kill` around its bookkeeping, and no
longer reopens them around its waits and stream blocks. Ruby applies both to
the whole thread. While such a caller waited for a lock held by the owner
thread, `SIGINT` ended `Sync` with `RuntimeError: Closing scheduler with
blocked operations!` instead of `Interrupt`, and while it waited for its reply,
`SIGINT` could land in another task's code. Callers on ordinary threads keep
both. A `close` from an Async task that is cancelled before the owner accepts
it now leaves the transport open; it used to leave the transport closing with
its owner thread running until the process exited.

These affect the Async HTTP/2 and HTTP/1 client transports and the core
`Net::HTTP` transport. Error codes are unchanged.

- An enclosing Async `with_timeout` around a client call or stream operation
  now ends it with that same `Async::TimeoutError`. Before 0.3.0 the call ran
  on under its RPC deadline, or failed as `unavailable` with a nil deadline.
  Rescue `Async::TimeoutError` where you previously rescued
  `ConnectRPC::Error` for this case. An expired RPC deadline or cancellation
  still raises `deadline_exceeded` or `canceled`.
- Client transport failures that a fixed phrase can classify now append it
  to the message, such as `HTTP/2 transport failed: connection refused` or
  `HTTP transport failed: TLS verification failed`. They also keep the
  original exception as `cause`; before 0.3.0 it was nil. Code that matches
  the exact message should match its prefix instead. Codec, compression and
  metadata errors still have no `cause`. NetHTTP proxy failures, and response
  parser errors on calls sent through an `http://` forward proxy, carry an
  internal fixed-message exception as `cause` instead, so no proxy reply text
  or credentials reach it.
- Admission failures say `... transport admission is closed` once a transport
  is closing and `... transport admission is full` at its count or byte limit,
  instead of `... admission is closed or full`.
- An invalid Async client TLS input raises `ArgumentError` naming it, such as
  `Invalid TLS client configuration: ca_file`.
- An Async client transport that is never closed is aborted once its owner
  task's block and every other task under that owner have finished. Before
  0.3.0 it kept the owner, and with it `Sync`, from finishing. Close
  transports explicitly for a graceful drain.
- `HTTP1Transport` sends a unary GET once more when its reused keep-alive
  connection closed before any response head arrived.
- The client cleanup allowance is 1 second instead of 100 ms. A reactor stall
  of up to about that long during a call's cleanup, for example from other Ruby
  threads holding the GVL, no longer fails the connection and its siblings. A
  call whose frame write is really stuck now waits up to 1 second after its
  deadline or cancellation, instead of 100 ms, before the transport forces the
  connection's retirement as before. `ThreadedTransport` callers likewise wait
  up to 1 second past a deadline, cancellation or close grace for a stalled
  owner thread. A server handler's timed request-body read that is cancelled
  also has 1 second to unwind before its connection is aborted. Server
  control-frame writes and the `too_many_pings` GOAWAY keep their 100 ms
  bounds. See the
  [cleanup allowance](../gems/connectrpc-async/README.md#cleanup-allowance).

These affect native HTTP/2 connections of the Async `Transport`,
`ThreadedTransport`, `Host` and `ServerSession` and the Falcon server.

- Each connection grows its connection receive window to 16 MiB with a
  WINDOW_UPDATE on stream 0 right after its SETTINGS. Before 0.3.0 it stayed at
  64 KiB, so all streams on a connection shared 64 KiB per round trip. Host
  stream windows still start at 64 KiB, and dynamic windows, below, grow them.
  A server can now fill the windows of the streams it admits in one round trip.
  Pass `connection_receive_window: 65_536` with `dynamic_receive_windows: false`
  to keep the old connection window, since growth raises the connection window
  whenever the estimate exceeds it.
- `Transport` and `ThreadedTransport` advertise a 4 MiB stream window instead
  of 64 KiB, so one response stream is no longer limited to 64 KiB per round
  trip: a 3 MiB download over 50 ms of round-trip time takes about 0.1 s
  instead of 4 s. With static windows each call can retain up to 4 MiB of
  unread response payload, so a transport's ceiling grows from 8 MiB to
  512 MiB at the default `max_requests` of 128. Pass
  `stream_receive_window: 65_536` with `dynamic_receive_windows: false` to keep
  the old client window.
- Receive windows grow at run time, as grpc-go's do: each side sends BDP PINGs
  while DATA arrives, at most one per round trip, and raises its stream windows,
  and its connection window when needed, up to `max_receive_window` with
  SETTINGS and WINDOW_UPDATE frames. A 3 MiB upload to a default `Host` over
  50 ms of round-trip time takes about 0.5 s instead of 5 s. A peer can now
  drive a stream's unread retention up to `max_receive_window`, so the worst
  cases grow.
  - `Host`, `ServerSession` and the Falcon server default to a 1 MiB ceiling:
    1 MiB per stream, about 100 MiB per server connection at the default stream
    limit of 100, and 128 MiB across a host's 128 admitted requests. This
    departs from grpc-go's 16 MiB on purpose: gigabytes of unread request
    payload held in a Ruby process are a memory hazard that a Go server does
    not share to the same degree. It caps one upload stream at about 20 MiB/s
    at 50 ms of round-trip time and 5 MiB/s at 200 ms. Pass
    `max_receive_window: 16_777_216` to a host, or in Falcon `server_options`,
    for grpc-go's ceiling, at 16 MiB per stream, about 1.56 GiB per connection
    and 2 GiB per host.
  - `Transport` and `ThreadedTransport` default to grpc-go's 16 MiB ceiling:
    16 MiB per call and 2 GiB across a transport's 128 calls.

  Pass `dynamic_receive_windows: false` to keep static windows and the earlier
  bounds, or a lower `max_receive_window` to keep growth with a smaller
  ceiling. A proxy or peer that polices PINGs sees each BDP PING after DATA the
  other side wrote, which forgives it under grpc-go's rules. See
  [flow-control windows](../gems/connectrpc-async/README.md#flow-control-windows).
- Flow-control credit returns once a quarter of a window is pending, as in
  grpc-go, instead of half. A stream returns credit once the application has
  consumed or discarded a quarter of its window, and a connection once a
  quarter of its window has arrived. A stream whose reader keeps up therefore
  holds back less than a quarter of its window instead of up to half, and in
  the benchmark most growth steps now double its window, where more of them
  grew it by less. With static 64 KiB windows, a 3 MiB body over 50 ms of
  round-trip time takes about 2.5 s instead of 4.9 s. WINDOW_UPDATE frames
  are more frequent, depending on frame size and how the application reads:
  with 16 KiB DATA frames and a 64 KiB stream window read as it arrives, one
  per frame instead of one per three. Window sizes and retention bounds are
  unchanged.
- Forced teardown (an abort, an expired grace, or a keepalive or
  write-progress failure) shuts raw TCP down in both directions at once and
  closes the descriptor after the connection's tasks have joined. This covers
  HTTP/2 connections, Falcon's HTTP/1 connections and `HTTP1Transport`
  connections. Before 0.3.0 it closed the descriptor first, so a peer saw a
  reset whenever unread input remained. It now sees end of stream first. On
  Ruby 4 the old close could raise a stray `IOError: stream closed in another
  thread` into a task still reading the connection. The client's
  `connection_limit + max_draining` bound counts live sockets: a retiring
  socket stops counting once it is shut down, so its descriptor can stay open
  beside a replacement until the retiring connection's tasks finish.
  `HTTP1Transport` keeps a retiring connection's lease until its descriptor
  closes, as before.
- A teardown step that fails during a close or abort no longer becomes the
  caller's outcome. This covers a listener close or `stop_accepting:`
  callback, a connection's retirement and final disposal, TLS provider
  shutdown and a client transport's connection teardown. Every later step
  still runs, and the failure is written as a warning that names only its
  class, such as `ConnectRPC teardown error: Errno::EBADF`. `close` on `Host`,
  `ServerSession`, `ConnectRPC::Falcon::Server`, `Transport` and
  `HTTP1Transport` returns its drained (`true`) or forced (`false`) result,
  `ServerSession#abort` and Falcon's `Server#abort` return as usual, and
  `TLSConfiguration#close` returns the configuration. A failed listener close,
  `stop_accepting:` callback or TLS shutdown no longer skips the drain, so a
  server close returns the drain's result. A failure in a client transport's
  own close steps before or instead of the drain, such as the `Transport`
  connection manager's close, forces retirement and close returns `false`. A
  connection whose teardown fails after it drained is reported and the drained
  result stands, so a `Transport` connection whose final retirement fails, or
  an `HTTP1Transport` idle connection whose close fails after every call has
  finished, leaves close returning `true`. A Connect unary `Transport` call
  whose cleanup failed, and whose connection retirement then failed too, now
  returns its response; in 0.2.1 it raised the retirement's error instead.
  In 0.2.1 the first failure stopped the remaining steps and was raised from
  `close` or `abort`: a server session could stay closing with its TLS refresh
  timer running until the owner task ended, and a client transport could
  leave connections open. Watch for the warning instead of rescuing teardown
  errors. An interrupted caller still gets its own exception. See
  [Close results](../gems/connectrpc-async/README.md#close-results).
- A connection drain whose streams finished within the grace reports drained
  (`true`), however the peer leaves afterwards. This covers `close` on `Host`,
  `ServerSession`, `ConnectRPC::Falcon::Server` and `Transport`, and
  `drain_tls`. Close still sends the final GOAWAY, half-closes and waits for
  the peer's EOF until the grace ends, but a peer that never sends EOF no
  longer makes the result `false`. A Falcon HTTP/1 response that has been
  delivered counts as finished during its 500 ms post-response wait, so a
  grace that ends inside that wait also reports drained, and still forces
  raw-first retirement at once. In 0.2.1 both cases returned `false`. A forced
  close, `close(grace: 0)` or `abort`, still returns `false`, and so does a
  drain whose streams were still running when its grace ended. See
  [Close results](../gems/connectrpc-async/README.md#close-results).

These affect `connectrpc-otel` spans and trace propagation.

- `connectrpc-otel` uses the application's global propagator,
  `OpenTelemetry.propagation`, when `Subscriber.new` gets no `propagator:`,
  instead of a fixed W3C trace-context plus baggage propagator.
  `OpenTelemetry::SDK.configure` installs trace context plus baggage unless
  `OTEL_PROPAGATORS` says otherwise, so SDK applications keep W3C propagation
  and now also honor settings such as `b3`. An application that never sets a
  global propagator, such as one with only the API installed, now propagates
  nothing. Pass `propagator:` to keep the old behavior. See
  [what the application owns](../gems/connectrpc-otel/README.md#what-the-application-owns).
- An OpenTelemetry SERVER span whose response delivery aborted with a non-OK
  code now follows the server error policy, as a delivered response does. A
  client cancellation leaves the span UNSET with `rpc.status_code`
  `canceled` (`CANCELLED` for gRPC) and no `error.type`; it was ERROR with
  `error.type=delivery_aborted` (or `CANCELLED`). A Connect CLIENT span whose
  delivery aborted with a non-OK code reports that code as `error.type`
  instead of `delivery_aborted`. An abort after `OK` or without a code is
  unchanged. Update server error-rate dashboards and alerts that counted
  client cancellations.
- `error.type` for a failure from a non-Connect exception without an RPC code
  is the exception's class name, such as `RuntimeError`, instead of
  `operation_failed`. Anonymous exception classes still report
  `operation_failed`.

This affects the Google protobuf binding.

- The Google protobuf binding rejects a zero-length JSON payload, as connect-go
  does, instead of decoding it as an empty message. A server answers
  `invalid_argument` and a client raises `internal`. Send the message's JSON
  form instead: `{}` for an empty ordinary message, or a well-known type's own
  form, such as `""` for an empty `StringValue`. Binary protobuf still accepts
  an empty payload. See
  [the Google binding](unary.md#declare-a-method-without-generation).

These affect the Async `Host` and Falcon's native listener. See
[Connection capacity](../gems/connectrpc-async/README.md#connection-capacity)
and [Accept errors](../gems/connectrpc-async/README.md#accept-errors).

- `max_connections` defaults to 1024 instead of 128 on `Host`,
  `ServerSession` and `ConnectRPC::Falcon::Server`. Set it explicitly to keep
  the old cap, and check that the process's open-file limit leaves room for it.
- A host at `max_connections` no longer accepts and closes new peers. They wait
  in the kernel's listen backlog until a connection retires, and a full Falcon
  worker leaves them for its siblings. A client now sees a slow connection
  instead of a reset. The kernel completes the TCP handshake, so the wait is
  bounded by whatever covers the client's next step: the Async `Transport`'s
  `connect_timeout` covers TLS and the HTTP/2 SETTINGS exchange, while a
  plaintext HTTP/1.1 client needs a request or read timeout. A custom host
  that calls `ServerSession#accept(raw)` itself still has peers above the cap
  closed.
- `EMFILE`, `ENFILE`, `ENOBUFS` and `ENOMEM` from `accept` retry indefinitely
  with a delay from 5 ms doubling to 1 second and a warning per retry, instead
  of stopping the Host after six failures. `ECONNABORTED` and `EINTR` retry at
  once. Falcon's native listener used to end its accept loop on these errors
  and now retries the same way. Watch the warnings, or the open-file count,
  instead of relying on `Host#wait` to raise.
- A TLS identity that expires while it is published keeps being served, and
  the host reports `on_tls_error` category `:expired` once per generation (a
  warning without a reporter). New handshakes used to be closed before the
  ClientHello. Verifying clients now fail with a certificate-expired error.
  Handle `:expired` in reporters that switch on the category, and use the new
  `tls_status[:identity_expires_at]` to alert before expiry.
- Calling `close` or `refresh_tls` from `on_tls_error` during the `:expired`
  report raises `LifecycleError`, as it already did during a provider refresh
  report. `reload_tls` and `drain_tls` work there, so a static-TLS reporter can
  publish a replacement identity.
- Host listeners and listeners from `ConnectRPC::Falcon::Endpoint#bound` are
  close-on-exec, so exec'd child processes no longer inherit them. Pass
  `close_on_exec: false` to `Endpoint#bound` to keep the old behavior.
- `Host.new(port: 0)` binds every resolved address on one port, so
  `host.port` is the port of every entry in `host.addresses`.
- `Host#start` raises the startup error or the listener's terminal cause, and
  `Host#wait` raises that listener cause, even when the session abort or a
  listener close fails during cleanup. That failure is written as a teardown
  warning instead. In 0.2.1 `start` raised the cleanup failure in place of
  its cause, and `wait` never returned, because the failure skipped resolving
  the host's completion; a failed listener close also left the later
  listeners open. Each listener close is now attempted once, and a listener
  whose close failed may stay open.
- A caller of `Host#close`, of `close` or `abort` on `ServerSession` or
  `ConnectRPC::Falcon::Server`, or of `close` on a `ServerSession#accept`
  handle that is cancelled, times out or is otherwise interrupted gets its
  exception at once, and the drain or retirement keeps running. Before 0.3.0
  an interrupted `close` forced raw-first retirement, waited for it and then
  raised, and an interrupted `abort` raised only after retirement finished.
  A later `close` joins the running drain. To force it, call
  `close(grace: 0)`, or `abort` on `ServerSession` and Falcon's `Server`: a
  repeated `close(grace: 0)` now forces a drain whose outcome is not yet
  decided while a connection is still open, where it used to join it.
  Cancelling the task that created the host still forces teardown, and that
  task finishes only after retirement, but `Task#wait` on it can now return
  before retirement completes. See
  [Interrupted server close](../gems/connectrpc-async/README.md#interrupted-server-close).
- A `Host#start` caller that is cancelled, times out or is otherwise
  interrupted during startup cleanup, and a `Host#wait` caller interrupted
  while it waits for terminal cleanup, get the exception at once. The host's
  exit task finishes cleanup on its own, and a later `wait` raises the
  listener cause once it has. In 0.2.1 both callers stayed until cleanup
  finished: `wait` then raised the interruption, and `start` raised the
  startup error or listener cause in its place. A starter's own interruption
  now wins over a recorded listener cause. See
  [Terminal failure and startup](../gems/connectrpc-async/README.md#terminal-failure-and-startup).
- Listener shutdown on `Host` and Falcon's native listener cancels and joins
  every accept loop before it closes each listening socket, so no accept loop
  is still waiting on a socket as it closes, and concurrent shutdown steps run
  one at a time. In 0.2.1 the `Host` closed its listening sockets before it
  cancelled the accept loops, and Falcon closed them without waiting for its
  accept tasks to finish. An accept loop whose cancel fails is not joined, and
  its socket stays open.
- A `TLSConfiguration#close` caller that is cancelled, times out or is
  otherwise interrupted gets its exception at once while provider shutdown
  continues in the configuration's own task, and a later `close` joins it and
  returns once the configuration is closed. In 0.2.1 a cancellation stopped
  shutdown where it landed, so the provider's timer or callback could keep
  running until a later `close`, and a caller's own timeout landing in
  shutdown was dropped. Host and session TLS shutdown still finishes before
  their cleanup ends.
- A unary, client-streaming or fallback HTTP/2 response that waits 60 seconds
  for flow-control credit is reset with `RST_STREAM(CANCEL)` and its admission
  slot is released. Before 0.3.0 it waited until a deadline or `close`. Raise
  or disable the bound with the new `response_body_timeout:` option (nil turns
  it off). Server-streaming and bidi responses are not affected. See
  [Stream admission](../gems/connectrpc-async/README.md#stream-admission).
- An HTTP/2 connection whose single frame write does not finish within 60
  seconds is aborted, failing all of its streams. This catches peers that stop
  reading their socket, for every RPC shape. On Linux 4.6 and later, a write
  blocked on a full send buffer is renewed for another 60 seconds while the peer
  keeps acknowledging data, so a slow reader whose TCP acknowledgements keep
  advancing stays connected, and one that stops is aborted 60 to 120 seconds
  after the later of its last progress and the blocked write's start. On other
  platforms and older kernels each write keeps a fixed deadline, and a blocked
  write waits for the peer to drain a large part of the send buffer, about 950
  KB on Linux defaults, so raise the bound with the new `frame_write_timeout:`
  option for clients that read large responses over slow links. With nil the
  bound is off, and a control frame such as a PING ACK queued behind the stalled
  write still ends the connection after the keepalive `timeout`.
- An HTTP/2 stream that arrives while `max_requests` admission is full is
  refused with `RST_STREAM(REFUSED_STREAM)` while its HEADERS are read, before
  any of its DATA, instead of after its request was queued for dispatch. Its
  request body is never buffered, and an admitted stream holds its slot from
  its HEADERS. Each refusal is still observed once as `admission_rejected`
  without an HTTP status, and Falcon still counts it in `requests_total`, but
  its handle is created after the refusal. See
  [Stream admission](../gems/connectrpc-async/README.md#stream-admission).

These affect Falcon's native HTTP/1.1 Connect server and client streaming. See
[HTTP/1.1 input retirement](../gems/connectrpc-falcon/README.md#http11-input-retirement).

- When a response is ready before its request body has been read, Falcon reads
  up to 256 KiB of the unread body before it writes the response head, as Go's
  `net/http` server does, and still closes the connection after the reply.
  Before 0.3.0 it wrote the response first, discarded input for at most 100 ms
  and closed 500 ms after the final flush, so a client that paused its upload
  past that close could fail its late write and lose the response. Such early
  responses now wait for the client's upload, bounded per read by
  `request_body_timeout` (default 60 seconds, which now also applies to this
  HTTP/1.1 read) and in total by the Connect deadline. A declared
  `Content-Length` remainder of 256 KiB or more is not read. Lower
  `request_body_timeout` to answer stalled uploads sooner.
- After delivery, Falcon no longer reads further input during the 500 ms close
  delay.

These affect `connectrpc-sentry` client propagation. See
[Propagation](../gems/connectrpc-sentry/README.md#propagation).

- `trace_propagation_targets` match the request URL as `scheme://host/path`,
  as Sentry's HTTP integrations do, instead of only the host and `host:port`.
  URL strings such as `"https://api.internal"` and scheme-anchored regexes now
  propagate. Host-anchored regexes such as `/\Aapi\.internal\z/` and targets
  naming a port such as `"api.internal:8443"` no longer match; use
  `%r{\Ahttps?://api\.internal/}` or a plain host substring instead.
- On the core `NetHTTP` transport with Sentry's default `:http` patch applied,
  the subscriber no longer injects when the patch propagates the request, so
  requests carry one set of `sentry-*` baggage members instead of two. The
  duplicate set after caller baggage is gone. `sentry-trace` and the leading
  Sentry baggage already came from the patch's `http.client` span, a child of
  the `rpc.client` span.

## 0.2.0

### Breaking change: read-only transport cancellation

Only custom transports are affected. `TransportRequest#cancellation` and
`StreamRequest#cancellation` are now a read-only `CallCancellation::View`
instead of the call's mutable `ConnectRPC::CallCancellation`. The view exposes
`cancelled?`, `reason`, `check!` and `on_cancel`, which is the whole typed
`_Cancellation` SPI, so that SPI is unchanged. A transport that called
`commit!` or `close` on `request.cancellation` must stop; core completes the
call itself. `CallCancellation.with_request` passes the view through unchanged.
See [explicit cancellation ownership](design.md#explicit-cancellation-ownership).

Generated code, message encoding and protocol defaults are unchanged, and code
does not need to be regenerated.

### Behavior changes

- A server handler that returns or sends a nil response message now fails the
  call with `internal` and the message "Nil response message" on every
  protocol. Server streaming, client streaming, native gRPC and gRPC-Web unary
  previously reported `invalid_argument`, and Connect unary depended on the
  binding. A client that sends nil still gets `invalid_argument`.
- An error that core normalizes from a rescued codec, compression or header
  exception has no Ruby `cause`. The Rails controller does the same for
  exceptions that escape it. Lifecycle observers still receive the original
  failure, so read it there instead of from `error.cause`.
- A custom binding whose `decode` raises a non-codec exception, such as
  `ArgumentError`, now propagates that exception to the caller unchanged.
  Unary clients previously reported it as `internal` "Malformed response
  metadata".
- Core calls a streaming exchange's `close_send` at most once, so custom
  streaming transports no longer see a second call.
- The generator rejects a package whose root constant collides with a standard
  library constant that core loads, such as `Net`, `URI`, `OpenSSL`, `Socket`
  or `Zlib`. Output for other schemas is unchanged.
- The Async `Host` and Falcon's native HTTP/2 path enable server keepalive by
  default (`ServerKeepalive.new`). The server sends a PING after 2 hours
  without reading a frame, and sends GOAWAY `too_many_pings` to a client whose
  PINGs arrive less than 5 seconds apart three times. `idle_timeout` now drains
  an idle HTTP/2 connection with GOAWAY instead of aborting it. Pass
  `keepalive: nil` to turn off server PINGs and enforcement. See
  [Server keepalive](../gems/connectrpc-async/README.md#server-keepalive).
- The OpenTelemetry adapter writes local `error.type` classifications in lower
  case on every protocol, such as `operation_failed` and `preflight_rejected`.
  Before 0.2.0, gRPC and gRPC-Web spans reported them in upper case
  (`OPERATION_FAILED`). Only gRPC and gRPC-Web status codes are upper case.
  Update dashboards and alerts that match the old values.
- When an instrumentation subscriber injects `baggage`, the client now appends
  it after the caller's `baggage` metadata instead of replacing it, so the
  request carries both. Other injected keys still replace the caller's values.
- `require "connectrpc/async"` and `require "connectrpc/falcon"` check the
  upstream Async hooks they depend on. When one has changed, the require
  raises an error that lists each changed hook with its installed gem version
  and the versions the package was tested with, instead of failing later at
  runtime. Pin the socketry gems to tested versions until a ConnectRPC release
  supports the new ones.

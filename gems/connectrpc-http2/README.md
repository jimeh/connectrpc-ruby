# connectrpc-http2

An HTTP/2 connection and stream engine for Ruby, built from RFC 9113 on
[protocol-http2](https://github.com/socketry/protocol-http2)'s frames and
[protocol-hpack](https://github.com/socketry/protocol-hpack). It knows nothing
about RPC and works without the `connectrpc` gem.

**This gem is not released, and its API is unstable for 0.x.** No ConnectRPC gem
uses it yet. It is being built in phases, described in
[the plan](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/plans/http2-engine.md).

## What exists today

There are no sockets yet, so the gem cannot serve or make a request. It has:

- the value types `Settings`, `Limits`, `Outcome` and `ErrorCode`, and the error
  classes, all in `ConnectRPC::HTTP2`;
- an internal protocol model for both roles, which the connection and stream
  classes will drive. It is not supported API.

The plan's section D9 specifies the connection and stream classes: the server
comes next, then the client.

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

Where the RFC allows either, a server ends the connection for HEADERS on a stream
the client already ended or reset, and a client drops such a frame.

It leaves these to the application, as Go does: the syntax of `:authority`, a
`host` field that differs from `:authority`, and HTTP rules about what a status
allows, such as no `content-length` on a 204.

A response may repeat `content-length` if every value is identical, as RFC 9110
section 8.6 allows and Go's client does. `headers` keeps the fields as received.

It is stricter than Go's server in two cases. A request with a `content-length`
but no content is malformed, as section 8.1.1 says, and so is a request that
repeats `content-length`.

Two more rules are stricter than in Go, and end the connection. On a server,
DATA past the connection window is a `FLOW_CONTROL_ERROR`. On a client, HEADERS,
DATA, WINDOW_UPDATE or RST_STREAM on a stream that was never opened is a
`PROTOCOL_ERROR`, as section 5.1 requires.

## Development

`mise run http2:setup`, then `http2:test`, `http2:check` and `http2:verify`. See
[development](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/development.md#http2-engine-development).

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

It ends the connection where the RFC allows a choice for HEADERS on a stream the
peer already ended or reset, because those frames cannot have been in flight.

## Development

`mise run http2:setup`, then `http2:test`, `http2:check` and `http2:verify`. See
[development](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/development.md#http2-engine-development).

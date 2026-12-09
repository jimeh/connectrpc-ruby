<div align="center">

<img height="128px" width="128px" src="https://raw.githubusercontent.com/jimeh/connectrpc-ruby/main/img/connectrpc-ruby.svg" alt="connectrpc-ruby logo">

# connectrpc-rack

**Rack middleware for serving ConnectRPC unary services.**

[![RubyGems](https://img.shields.io/gem/v/connectrpc-rack?logo=rubygems&logoColor=white&label=RubyGems)](https://rubygems.org/gems/connectrpc-rack)
[![CI](https://img.shields.io/github/actions/workflow/status/jimeh/connectrpc-ruby/ci.yml?branch=main&logo=github&label=CI)](https://github.com/jimeh/connectrpc-ruby/actions/workflows/ci.yml)
[![Docs](https://img.shields.io/badge/Docs-guides-0969da?logo=markdown&logoColor=white)](https://github.com/jimeh/connectrpc-ruby/tree/main/docs)
[![License](https://img.shields.io/github/license/jimeh/connectrpc-ruby?label=License)](https://github.com/jimeh/connectrpc-ruby/blob/main/LICENSE)

</div>

`connectrpc-rack` serves a [connectrpc](https://github.com/jimeh/connectrpc-ruby/blob/main/README.md) `Server` as Rack 3
middleware. Use it when you want Connect unary RPCs in an existing
Rack stack, or when you want the simplest way to put a service on the network.
For Rails controller callbacks and `rescue_from`, use
[connectrpc-on-rails](https://github.com/jimeh/connectrpc-ruby/blob/main/gems/connectrpc-on-rails/README.md) instead. For streaming
or HTTP/2, use [connectrpc-async](https://github.com/jimeh/connectrpc-ruby/blob/main/gems/connectrpc-async/README.md) or
[connectrpc-falcon](https://github.com/jimeh/connectrpc-ruby/blob/main/gems/connectrpc-falcon/README.md).

Since 0.4.0 the package follows the
[supported 0.x contract](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/support.md), which defines
the qualified environment, matched package versions and compatibility policy.
Its socket evidence uses rackup/WEBrick, and Puma only for the opt-in
[Puma disconnect detection](#puma-disconnect-detection) middleware; other Rack
servers are outside the supported environment.

## Installation

Requires Ruby >= 3.4, `connectrpc ~> 0.4.0` and `rack >= 3.2.7, < 4`. Add the
gem to your Gemfile; it installs compatible core and Rack dependencies:

```ruby
gem "connectrpc-rack", "~> 0.4.0"
```

Core installed alone has no runtime dependencies, loads no Rack, and has no
`connectrpc/rack` file. Applications that used middleware from `connectrpc`
before it moved to this package must add this dependency. Keep
`require "connectrpc/rack"`, `ConnectRPC::Rack.new(server: server)` and
`call(env)` unchanged. The entry point loads core normally. This changes
installation only; Rack already required an explicit optional require.

## Usage

Build a host-neutral `ConnectRPC::Server` with your binding and handlers, then
wrap it:

```ruby
require "connectrpc/rack"

# Build a host-neutral ConnectRPC::Server with your binding and handlers.
app = ConnectRPC::Rack.new(server: server)
# Or preserve an existing application's unrelated routes:
app = ConnectRPC::Rack.new(downstream_app, server: server)
```

Supply the app to your Rack host, for example with `run app` in `config.ru`.
This package does not start a production host. The root
[quick start](https://github.com/jimeh/connectrpc-ruby/blob/main/README.md#quick-start) shows a complete service, and
[examples/unary.rb](https://github.com/jimeh/connectrpc-ruby/blob/main/examples/unary.rb) hosts one on an ephemeral port.

## Routing and translation

The middleware translates `PATH_INFO`, raw `QUERY_STRING`, request headers and
`rack.input` into core Server calls and returns Rack status, headers and body.

- Mount prefixes use `SCRIPT_NAME`.
- Registered service paths belong to ConnectRPC, including unknown methods.
- Unrelated paths call the downstream app, or return 404 when none was supplied.
- Repeated response metadata and `trailer-*` fields remain Rack 3 arrays.
- RPC responses carry `content-length`, with or without instrumentation.
- Rack env normalization loses the distinction between underscore and hyphen
  request metadata names; native metadata acceptance is unchanged.

The core Server owns unary proto/JSON negotiation, identity/opt-in gzip, bounded
input/output, typed errors and cooperative deadlines. See the
[unary guide](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/unary.md) for those options.

### Unexpected errors

The client receives only a generic `internal` error when a handler raises an
exception that is not a `ConnectRPC::Error`. Since 0.3.0, the middleware writes
the RPC path and the exception's full message and backtrace to
`env["rack.errors"]`, prefixed with `[connectrpc.rack]`. For an application
reporter, pass `on_error:` to the core Server; both run. See
[errors](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/unary.md#errors).

### Limitations

Synchronous Rack cannot interrupt blocked reads or arbitrary handlers or
reliably detect disconnects. The middleware detects no peer disconnect itself:
Context is cancelled only through a token the host injects (see
[host cancellation token](#host-cancellation-token)), which on Puma the opt-in
[Puma disconnect detection](#puma-disconnect-detection) middleware supplies.
Without one, a handler whose client has gone runs until it finishes or its
deadline expires; the host writes the response only after the app returns, so
deadlines are the bound. Streaming is rejected before input. See
[design](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/design.md) for the ownership boundaries.

### Host cancellation token

Since 0.5.0, the middleware passes `env["connectrpc.cancellation"]`, when
present, to the core Server as the call's cancellation token. A host that can
see its client leave injects it; the value must satisfy core's `_Cancellation`
interface (`cancelled?`, `reason`, `check!` and `on_cancel`), such as a
`ConnectRPC::CancellationSource#token`. Core registers an `on_cancel` listener
on it for each call that builds a Context, which may run on the host's thread
or task, and the handler's Context observes the signal until the call commits.
[connectrpc-falcon](https://github.com/jimeh/connectrpc-ruby/blob/main/gems/connectrpc-falcon/README.md)'s
Rack fallback injects it on HTTP/1.1 and HTTP/2, and on Puma the opt-in
[`ConnectRPC::Rack::PumaDisconnect`](#puma-disconnect-detection) middleware
does. Rails controllers inherit the key through `transfer_response`. This is
an extension SPI, not an application API: the value need not be a `ConnectRPC::CancellationToken`, so pass your own
`CancellationSource`'s token to a client call rather than this value.

### Puma disconnect detection

Since 0.5.0, `ConnectRPC::Rack::PumaDisconnect` lets a handler served by Puma
8.1 or a later 8.x release observe its client leaving. When the TCP client
closes, half-closes or resets while the handler runs, the handler's Context is
cancelled with reason `:canceled`. It is opt-in. In `config.ru`, place it
before `ConnectRPC::Rack`:

```ruby
use ConnectRPC::Rack::PumaDisconnect
run ConnectRPC::Rack.new(server: server)
```

In Rails, insert it at the front of the middleware stack, for example in
`config/application.rb`:

```ruby
config.middleware.insert_before 0, ConnectRPC::Rack::PumaDisconnect
```

The middleware injects a [host cancellation token](#host-cancellation-token)
into each request that carries Puma's `env["puma.connection_closed?"]` predicate
and no `env["connectrpc.cancellation"]`. Other requests, including every
request under another server, pass through unchanged. Core registers a listener
on the token when a call builds its Context, and that first listener enrols the
request with a poller thread. The poller calls Puma's predicate for each
enrolled request every `interval:` seconds and cancels the token once it
reports the connection closed. `interval:` defaults to 0.1 and accepts an
Integer or Float from 0.001 to 3600; other values raise `ArgumentError`. The
middleware removes the request before it returns to Puma, also when the app
raises or Puma forces a thread to stop, so the predicate never runs on a
socket Puma has closed, which would turn Puma's closed-socket checks off for
the whole server.

The cost is one thread per process for each distinct `interval:`, which is one
thread for a single mount, plus one predicate call per enrolled request each
period. The thread starts on the first enrolment, again in each forked worker,
waits without a timer while nothing is enrolled, and lives for the process. A
request that never registers a listener, such as an ordinary non-RPC request,
starts no thread.

`on_cancel` listeners may run on the poller thread, so keep them short and
nonblocking, as the listener contract already requires; a slow listener delays
later polls. A listener can also run just after the app returned, but only for a
request whose close the poller had already observed. Core has stopped observing
the token by then, so the call's outcome does not change.

The predicate reads the socket's TCP state, which sets these limits:

- Only TCP connections are watched. A request that reaches Puma through a UNIX
  socket, a common nginx setup, gets no signal.
- Puma's predicate always reports the connection open where Ruby does not
  define `Socket::TCP_INFO`, so such a platform gets no signal. The middleware
  is qualified on Linux only.
- A TLS client that sends `close_notify` without closing TCP is not detected.
- A FIN after pipelined data still cancels the current call, unlike Go's
  `net/http`.
- Puma itself skips the response to a client that closed or half-closed, so
  such a client reads no response.

Puma is not a dependency of this gem, and the middleware never loads it.

### Framework adapters

Since 0.4.0, a framework that merges the RPC response into its own response
object calls `transfer_response(env) { |response, cors_owned| ... }` instead of
`call`. It yields the Rack triple and whether core's CORS policy decorated it,
and returns the block's value. Ownership transfers only when the block returns.
Without `rack.response_finished` callbacks in `env`, a ConnectRPC::Rack
middleware returns an RPC response with a lifecycle-owning body. If the block
raises or throws first, `transfer_response` finishes that body's call as
aborted, with the block's exception or with no error for a throw. This also
applies to such a body from a nested ConnectRPC::Rack used as the fallback.
With callbacks, the call finishes when the host runs them. Any other body stays
with the adapter. [connectrpc-on-rails](https://github.com/jimeh/connectrpc-ruby/blob/main/gems/connectrpc-on-rails/README.md)
uses it this way. This is an extension SPI, not an application API.

## gRPC-Web

Explicitly enabled binary/text unary gRPC-Web runs through this middleware,
including the rackup/WEBrick fixture. Streaming is rejected before input.
Configure core CORS or keep it nil when outer middleware owns the mount. See
the [Web guide](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/grpc-web.md) for protocol, CORS, bounds and
completion rules.

## Interceptors

Server [interceptors](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/unary.md#interceptors) configured on the core
Server run inside the middleware call for every unary RPC on Connect POST and
GET and on gRPC-Web. They run after core decodes the request, around the
invoker, with the first interceptor listed outermost. Rack middleware outside
this app runs before and after the whole RPC. Interceptors do not run for
unrelated paths, CORS preflight or requests core rejects before decode, and
they do not receive the Rack env. Streaming is rejected before input, so
`server_stream` methods never run on this host.

## RPC observation

Configure `instrumentation:` on the core Client/Server to enable the fixed
neutral per-call lifecycle or the optional
[OpenTelemetry adapter](https://github.com/jimeh/connectrpc-ruby/blob/main/gems/connectrpc-otel/README.md). A supplied
`rack.response_finished` extension takes precedence over body close. Without
it the observation is only `body_closed`, with no delivery promise. Consumers
must close bodies or invoke promised callbacks.

## Static signatures

This package owns `sig/` and its discovery manifest. Add `library "connectrpc"`
and `library "connectrpc-rack"` to a strict Steep target with this gem
installed. The manifest lists only standard libraries, so name each connectrpc
library explicitly; this also works with `rbs collection`. See the
[RBS guide](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/rbs.md) for supported APIs, extension contracts, partial
records, runtime validation and framework-signature limits. `mise run rbs:check`
checks application callers for this package; strict core source checking is a
separate target from backend implementation checking.

## Development

The independent development bundle resolves the newest allowed Rack and reuses
the root tool pins; `floors:rack` repeats specs and package checks at Rack 3.2.7.
Run from the repository root:

```sh
mise run rack:setup
mise run rack:test
mise run rack:check
mise run rack:package
mise run verify
mise run rack:verify
```

Focused specs accept selectors, for example
`mise run rack:test -- spec/rack_spec.rb`. Bundles, Bundler state, lint cache and
archives live under `vendor/rack`; coverage is `coverage/rack/<Ruby>/` and starts
before the middleware require.

`rack:package` builds its own core/Rack archives, checks exact
manifests/dependencies/push hosts, installs core alone and then resolves the
Rack package offline in a fresh external GEM_HOME. Real Google proto/JSON
identity/gzip calls, safe errors/details and metadata run under Rack::Lint over
ephemeral localhost NetHTTP, using installed sources only.

CI runs Rack specs/package checks on Ruby 3.4.12 and 4.0.9. Final local handoff
requires both `verify` and `rack:verify`; root verification composition is
unchanged.

## License

This package uses the [MIT license](LICENSE), copyright 2026 Jim Myhrberg. It is
released with the whole [release train](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/releasing.md).

# Public API signatures

The [supported 0.x contract](support.md) defines the compatibility boundary
that 0.4.0 and later 0.x releases follow.

Every package ships its own gem-discovered signatures and dependency manifest.
Core also generates mixed unary/streaming service signatures. RBS and Steep are
development tools; neither is required by the runtime. Default Connect
generation writes only Ruby files. The plugin parameter `rbs=true` also adds
`<stem>_connect.rbs` for each service-bearing input. Since 0.3.0, `rbs=false`
explicitly selects the default Ruby-only output. Unknown, duplicate, combined,
invalid and trailing parameters fail without files.

## Generate messages and services

Use protoc 36.2, google-protobuf 4.36.2, RBS 4.2.0 and Steep 2.1.0 for the
tested upstream message-signature path. Create `generated/`, then run the
installed plugin alongside the official Ruby and RBS generators:

```sh
protoc -I proto --ruby_out=generated --rbs_out=generated \
  --connectrpc-ruby_out=rbs=true:generated example.proto
```

Use schema-relative input names with `-I`. Also generate
`--rbs_out` for imported message schemas. If your schema imports Timestamp or
Empty, include `google/protobuf/timestamp.proto` and
`google/protobuf/empty.proto` as additional compiler inputs. Their official
Ruby implementations may come from google-protobuf; their signatures must enter
the RBS environment too. The compiler's standard include directory supplies
these schemas. Other imports need their normal `-I` directories.

Buf 1.75.0 supports the official RBS builtin. An equivalent v2 template is:

```yaml
version: v2
plugins:
  - protoc_builtin: ruby
    out: generated
  - protoc_builtin: rbs
    out: generated
  - local: protoc-gen-connectrpc-ruby
    out: generated
    opt: rbs=true
```

Buf generates local inputs by default. Generate imported/WKT signatures with
protoc as above or include their schema closure in your generation inputs.
Connect emits service signatures only. It never generates or rewrites message
fields, constructors or official `_pb.rbs` output.

## Check an application

Select the small protobuf bridge explicitly in your Steepfile. It lives outside
the gem's automatically discovered `sig/`, so `library "connectrpc"` introduces
no Google declarations. With the gem installed, use a path relative to your
Steepfile for the bridge (Steep signature patterns use project-relative paths):

```ruby
require "pathname"
bridge = Pathname(Gem::Specification.find_by_name("connectrpc").full_gem_path)
  .join("rbs/google_protobuf_4_36")
  .relative_path_from(Pathname(__dir__)).to_s

target :app do
  library "connectrpc"
  signature "generated", "sig", bridge
  check "app"
  configure_code_diagnostics(Steep::Diagnostic::Ruby.strict)
end
```

Run `bundle exec steep check` with your application's development bundle.
Strict diagnostics are required: Steep's defaults classify some incorrect
request constraints and assignments as hints, which do not fail a normal check.
The repository's `typecheck/consumers/` has executable positive and negative
examples, including concrete callable objects and inline lambdas. Each negative
file must produce exactly its expected diagnostic at its own source path.

The bridge is deliberately limited to the shapes emitted by protoc 36.2:
`AbstractMessage`, the empty `_MessageClass[T]` compatibility marker,
`RepeatedField` indexing/writing/appending, `Map` indexing/writing, enum
lookup/resolve, and descriptor-pool lookup/message-class/enum-module access.
Upstream literal lookup overloads retain specific message/enum tokens; arbitrary
lookup results stay opaque because the runtime can also return other descriptors.
It promises no collection iteration, Enumerable or Enumerator behavior. The
marker does not promise codec methods. The binding signature erases custom
runtime tokens at its encode/decode boundary instead of inventing a generic
decode association.

Official field signatures are best effort, as their generated header states.
They do not validate numeric ranges, serialization, every protobuf runtime API,
or arbitrary custom bindings. Do not combine this bridge with the old
collection google-protobuf 3.22 signatures, whose collection shapes differ.
Applications supplying protobuf runtime signatures must omit the bridge.

## Keep application-owned message signatures

Existing application message signatures work without the bridge. Alternatively,
minimal nominal declarations check RPC identities, and need no custom
`initialize` declaration:

```rbs
module Example
  class Request
  end
  class Reply
  end
end
```

Declare every referenced message class, including imported/nested types, in
your application's `sig/`. A separate field extension remains application-owned:

```rbs
class Example::Request
  attr_accessor text: String
end
```

Use these declarations instead of duplicate official message signatures. Nominal
identities alone do not check field or constructor arguments. The repository's
`typecheck/nominal/` checks this alternative with a separate field extension.

## Associations and typed construction

Generated method constants describe `Method[Request, Reply]`; generated client
methods accept Request and return `Response[Reply]`. Both Method and Response
are invariant. Handlers receive `(Request, Context)` and return the reply
message, rather than a Response envelope. Their argument signatures accept a
concrete proc or a signed callable object. The proc arm lets Steep infer inline
lambda request/context types. Returned handler-map values retain `call`;
heterogeneous maps do not encode a particular key's method association. The
core Server registration map erases those associations only after generated
`.handlers` has checked each callable.

Since 0.3.0, generated `.handlers_for(impl, ?strict: bool)` accepts any Object
and returns the same handler-map value type. Its `public_method` values are
not checked against each RPC's handler signature, statically or at runtime; the
object's methods must accept the handler arguments themselves. Generated client
signatures add `?deadline: ::ConnectRPC::Deadline?`, and core Client, Server and
`ErrorDetail#decode` accept an optional `binding: _Binding?`.

Method's `request_type` and `response_type` are arbitrary binding tokens typed
as Object. A manual `Method.new` cannot infer instance types from those tokens.
Supply an explicit application assertion after verifying your binding contract:

```ruby
# @type var method: ConnectRPC::Method[Example::Request, Example::Reply]
method = ConnectRPC::Method.new(service: "example.API", name: "Call",
                               request_type: Example::Request,
                               response_type: Example::Reply)
```

This annotation asserts the association; it does not prove that a custom
binding honors it. Generated constants establish it from schema information.

Response, TransportRequest and TransportResponse remain mutable Ruby Structs.
Fully initialized `new` and class `[]` calls return precise records. Response's
message type is inferred, and Client still returns `Response[Reply]` with
non-null Metadata and trailers. Omitted or nil fields produce a partial-record
interface with nullable readers; a supplied Response message retains its own
type. Keyword arguments and positional keyword Hashes are both accepted.

```ruby
complete = ConnectRPC::Response.new(message: reply,
  metadata: ConnectRPC::Metadata.new, trailers: ConnectRPC::Metadata.new)
complete[:metadata].to_h
partial = ConnectRPC::Response[message: reply]
partial.metadata&.to_h
partial[:metadata] = nil
# complete[:metadata] = nil # Rejected: precise records retain their field types.
```

Field readers, writers and literal Symbol/String/integer indexing preserve each
field's type, including negative indices. Common read-only Struct operations
(`to_h`, `members`, `size`, `length`, `to_a`, `values`, `each`, `each_pair`,
`values_at`, `deconstruct`, `deconstruct_keys`) are declared. Unrestricted
reflection, such as `send` or `instance_variable_set` that invalidates precise
fields, is an application escape boundary. Arbitrary computed member names,
recursive `dig`, block-form `to_h` and custom Struct subclass behavior are outside
this declared surface. These signatures do not change Ruby's runtime mutation.

## Unary GET options

`Method#idempotency` is the immutable `:unknown | :no_side_effects | :idempotent`
enum. Generated constants preserve standard protobuf method options. Core
Client accepts `use_get: bool` and `get_url_limit: Integer`; Server accepts
`get_query_limit: Integer?` and `call(query: String)`. Runtime constructors still
validate booleans and positive integer bounds. Rails `connect_limits` also
accepts `get_query_limit`. Generated wrappers keep their existing call options.
The strict implementation target includes the private GET parser and builder;
manual/generated positive callers and exact negative diagnostics cover these
options alongside installed package discovery.

## Package APIs and extension contracts

Use the installed package names in a Steepfile:

```ruby
target :app do
  library "connectrpc"
  library "connectrpc-rack" # Only the integrations in your application bundle.
  library "connectrpc-testing"
  library "connectrpc-on-rails"
  library "connectrpc-async"
  library "connectrpc-falcon"
  library "connectrpc-otel"
  library "connectrpc-prometheus"
  library "connectrpc-yabeda"
  library "connectrpc-health"
  library "connectrpc-sentry"
  library "connectrpc-hyper"
  check "app"
  configure_code_diagnostics(Steep::Diagnostic::Ruby.strict)
end
```

Name `library "connectrpc"` beside every optional library. Falcon signatures
also need `library "connectrpc-async"`. Package manifests list only the standard
libraries their signatures use, because `rbs collection` locks every manifest
dependency as a standard library; a gem name there would make Steep fail to load
the whole environment. Projects that use `rbs collection` lock each installed
connectrpc package from `Gemfile.lock` as a gem, in any Gemfile order, and the
`library` lines above remain valid alongside the collection.

Core declares no Google runtime or optional hosting/tracing namespace and has no
runtime tool dependencies. Its GoogleProtobuf binding class signature is
available without the explicit message-runtime bridge; the binding itself still
requires the optional runtime require. `library "connectrpc-health"` covers the
registry and `SERVICE` only; its generated `grpc.health.v1` messages and client
are an explicit bridge described [below](#opt-in-framework-compatibility).

| Owner | Supported API and extension SPI |
| --- | --- |
| Core | Method, non-generic Service, Client/Server options and calls, records, Metadata, CancellationSource/Token/Registration, Deadline/Context, Error/ErrorDetail, `Keepalive` (since 0.3.0), explicit NetHTTP (since 0.3.0 with `ca_file:`, `certificate_chain:`, `private_key:` and `proxy:`) and Google binding entry points |
| Core shared, unary and observation SPI | `_Cancellation`, `_Binding`, `_Transport`, `_Input`, `_Handler`, `_Invoker`, callable clocks/error handlers, `Deadline#monotonic_expiry` (since 0.4.0), `_Subscriber`, eight separate optional observer callback capabilities (two since 0.5.1), host lifecycle Handle, `Server#start_call`, and `Server#request_protocol` and `Server#rpc_for` (since 0.4.0) |
| Core metrics (`connectrpc/metrics`) | `Metrics::Definitions`, `Instrument`, `Subscriber` and `ConnectionObserver` (custom sinks call its `publish_state` once their metrics exist); the `Metrics::_Recorder` sink SPI and the structural `Metrics::_ConnectionEvent` shape |
| Core streaming and gRPC/Web SPI | `_StreamingTransport`, `_StreamExchange`, streaming input/output, `_GRPCTransport`, `_GRPCStreamExchange`, `_GRPCStatusCodec`, native server publication/output interfaces including `_GRPCWebOutput`, and the optional output capability `_AtomicOutput` (since 0.5.10); see the protocol-specific sections below |
| Rack | Middleware constructor/call and shared `_App`, `_Body`, `_CallableBody`, `_Stream`, env and response contracts; the framework adapter `transfer_response` SPI (since 0.4.0); the `connectrpc.cancellation` env key, whose host-supplied value must satisfy `_Cancellation` (since 0.5.0); the `PumaDisconnect` middleware constructor and `call` (since 0.5.0) |
| Testing | In-process Transport constructor/call, reusable as the core transport |
| Rails | Controller inclusion and `connect`; documented private overrides for service, binding, handlers, limits, instrumentation, interceptors and Web protocol/status/CORS; nullable request/context/method readers |
| Async | Application/native HTTP capabilities, Host, Transport, ThreadedTransport, PerCallTransport (since 0.3.0), HTTP1Transport, client `proxy:` options (since 0.3.0), ServerSession/accepted handles, TLSConfiguration, complete static/provider record shapes, status/error callbacks, rotation/drain/identity |
| Falcon | Endpoint's supported operations, Environment overrides and Server/native application/TLS lifecycle |
| OTel | Subscriber configuration and narrow tracer-provider/tracer/span/propagator capabilities; SDK and context implementation remain application owned |
| Prometheus | Metrics configuration, readers and `connection_observer`; narrow structural registry/metric capabilities for prometheus-client |
| Yabeda | Metrics configuration, readers and `connection_observer`; Yabeda itself remains untyped and application configured |
| Health | Registry constructor, status operations and handlers; `SERVICE`, plus the generated `grpc.health.v1` messages, client and handler factories (`handlers` and, since 0.3.0, `handlers_for`) through its opt-in bridge |
| Sentry | `Subscriber.new(capture_exceptions: bool)` and `Subscriber#start`; observers are private and the Sentry SDK remains untyped and application configured |
| Hyper | Since 0.3.0, `Transport` options, unary `call`, streaming and native gRPC capabilities and exchanges through core's SPI interfaces, and `close(grace:) -> bool`; the extension and exchange are private |

`Async::Host#close`, `Async::ServerSession#close` and `Falcon::Server#close`
return `bool?`. Nil means a nonjoining owned request or coordinator reentry is
pending. External callers join actual cleanup and receive the final shared
boolean; once closed, all calls receive that boolean. Owned positive-grace
initiation preserves ordinary asynchronous drain and admitted sibling progress.
Repeated requests retain the first closer and expiry. Pending nil does not
decide an outcome or publish completion. The API callers narrow nil separately
from completed booleans, and the negative inventory rejects treating a pending
server close as an unconditional bool. Client transport close signatures remain
`bool`.

Constructors include their actual options and return types. Type checks reject
wrong field, callback and configuration types. Runtime checks still enforce
names, byte limits, finite numeric ranges, required TLS key presence, TLS/wire
validity, reactor affinity, admission and lifecycle ordering. RBS records with
nullable fields do not prove those keys were explicitly present. There is no
claim of fully type-safe RPC execution.

Custom hosts must pass the actual HTTP method to
`Server#start_call(path:, headers:, http_method: "POST")` before dispatch. Omitting
the keyword retains POST classification for existing direct callers. Core,
Rack and native hosts forward it. Server subclasses overriding `start_call`
must accept and forward `http_method:` (or compatible keyword arguments);
external overrides with narrower keyword signatures require an update.
The method fixes `Call.protocol` before subscribers start while preserving the
raw immutable header carrier. Since 0.4.0, native hosts route with the same
selection through the `Server#request_protocol(headers:, http_method:)` SPI, which returns
the request's protocol intent without checking that the Server enables it, and
`Server#rpc_for(path)`, which returns the declaration for an exact path or nil.

Instrumentation subscribers return an opaque object or nil. They may implement
any subset of attach, detach, processing_finished, finished, message_received,
message_sent, response_started and request_ended. The separate `_ObserverAttach`,
`_ObserverDetach`, `_ObserverProcessingFinished`, `_ObserverFinished`,
`_ObserverMessageReceived`, `_ObserverMessageSent` and, since 0.5.1,
`_ObserverResponseStarted` and `_ObserverRequestEnded` interfaces let applications
deliberately check a capability;
returning an arbitrary object from `start` does not automatically validate all
its optional callbacks. Core resolves methods once into private typed callback
records at one reflection boundary. Call, Outcome, Completion, ResponseStart and
RequestEnd are shallowly immutable Data values. In particular, the client Call's carrier remains mutable
for validated propagation injection. Handle exposes `activate`, `finish`,
`record_failure`, `host_rejected!` and `host_rejected?` for hosting. Construction,
processing bookkeeping and Instrumentation.start/safely/carrier are internal.

Optional class signatures describe ConnectRPC-owned supported operations. They
do not promise full upstream framework inheritance or describe all Rack/Rails,
Async/Falcon or OpenTelemetry APIs. No broad external namespace declarations are
shipped through normal discovery. Falcon checks fallback status, scalar/repeated
headers and enumerable/callable response bodies using small local structural
capabilities. These also accept `ConnectRPC::Rack::_App`; the Falcon closure does
not require the `connectrpc-rack` gem. Async owns shared native HTTP/TLS
capabilities reused by Falcon.

## Source inventory and implementation checks

The reviewed `typecheck/surface.json` records definitions, attributes, visibility,
constructor parameters/defaults and Struct/Data members across all maintained
library source. Each entry is explicitly supported, extension SPI or internal.
`rbs:inventory` checks the syntax tree against that inventory and requires shipped
declarations for supported members, including record readers/writers. A new
source method, changed option/visibility/member or omitted signature fails.
Review source and docs before updating an inventory entry; Ruby-public helpers
are not automatically compatibility promises. This is a practical source drift
check, not semantic proof of arbitrary Ruby metaprogramming.

Protocol, Compression, MessageIO, Method.validate_name!, private callback records,
core processing helpers, socket internals, framework glue internals and generator
implementation helpers stay outside the supported API. Generator invocation and
schema-generated service APIs retain their existing contract and parity checks.

`typecheck/Steepfile` checks actual core source and private state under
`Steep::Diagnostic::Ruby.strict`, including streaming and gRPC/Web.
[`typecheck/source.rb`](../typecheck/source.rb) defines the exact source set.
`rbs:source` validates the resolved source list and Ruby syntax before checking.
Its implementation-only declarations live outside every gem's `sig/` directory.
Erasure is limited to custom bindings/heterogeneous messages, external JSON and
optional observer discovery. The internal Numeric arithmetic declaration fills
a missing upstream base signature; custom numeric arithmetic remains a runtime
requirement. Narrow assertions record established phase, slice and format facts.

The internal `ConnectRPC::Proxy` resolver is in the strict source set and
declared under `typecheck/internal`, not `sig/`; it is not a supported API.
NetHTTP socket/watchdog/TLS implementation, Google codec internals, generator
internals and optional backend/framework implementation checking are later stages.
Their supported public signatures and consumer checks are included here.

Callable-body stream capabilities include the standard Rack read, write, `<<`,
flush, close, half-close and closed-state operations. Native HTTP header
capabilities return an Enumerator of name/value tuples. Struct `each_pair`
yields one name/value tuple, which a block may explicitly destructure.

Custom OpenTelemetry providers must supply the finite span-context capabilities
used by the W3C propagator: valid state, raw trace/span ids, sampled
flags and serialized tracestate. These declarations introduce no SDK or upstream
namespace; static types do not prove valid id lengths or sampling policy.

### Opt-in framework compatibility

Rails inheritance and Falcon's configuration DSL need declarations for upstream
classes that currently ship no RBS. The generated health messages subclass
Google protobuf runtime classes. Each integration packages a finite bridge
outside its automatically loaded `sig/`:

| Package | Explicit signature directory | Tested upstream versions |
| --- | --- | --- |
| `connectrpc-on-rails` | `rbs/action_controller_8` | Newest allowed actionpack 8.1 |
| `connectrpc-falcon` | `rbs/async_service_0_25` | Newest allowed Falcon and async-service (gemspec floors 0.57.0 and 0.25.0) |
| `connectrpc-health` | `rbs/grpc_health_v1` | Generated by protoc 36.2 and `rbs=true`; requires core's `rbs/google_protobuf_4_36` or equivalent protobuf runtime signatures |

Add only the selected bridge paths to an application's Steep target, using the
same gem-relative `Pathname` pattern as the Google bridge above. Omit these
bridges when the application already supplies declarations for those upstream
classes. Normal library discovery introduces no `ActionController`,
`Async::Service`, `Google::Protobuf` or `Grpc` declarations.

The health bridge holds generated `grpc.health.v1` message, client and handler
factory signatures at schema-relative paths. Steep 2.1.0 builds `library`
signatures before project `signature` paths, so these subclasses of
`Google::Protobuf::AbstractMessage` cannot live in the discovered `sig/`
without forcing protobuf runtime declarations on every consumer. Add the health
and Google bridges together.

The Rails bridge covers nominal `ActionController::API` and `Base` inheritance
and `before_action` with named Symbol callbacks. It does not type the rest of
Rails or its callback option/block forms. The Falcon bridge covers
`Loader#service(name)` with a builder block, `include`, String `url`, Integer
`count`, block `prepare!`, and value/block forms of `connectrpc_server`,
`rack_app`, `tls`, `tls_provider` and `server_options`. Deferred option blocks
have the ConnectRPC Environment capabilities. No general `method_missing`
acceptance or complete upstream inheritance is declared. The repository checks
actual Rails subclasses and a real Falcon-loaded service configuration with
these declarations and runtime counterparts. The Falcon fixture accepts the real loader as a typed method argument, letting
Steep infer the builder block's self type without a file-level self override.

## Repository checks

```sh
mise run rbs:setup
mise run rbs:check
mise run rbs:source    # Focused strict implementation leaf.
mise run rbs:api       # Focused supported API callers.
mise run rbs:inventory # Source/signature drift.
mise run rbs:proof     # Independent capture red/green probes.
mise run rbs:package
MISE_RUBY_VERSION=4.0.9 mise run rbs:check
MISE_RUBY_VERSION=4.0.9 mise run rbs:package
```

The independent checksummed `typecheck/Gemfile.lock` pins only development tools.
Bundles, Bundler state, compiler caches and local evidence live under
`vendor/rbs/`. The package check installs into a fresh GEM_HOME and exercises
normal installed signature/executable discovery outside the checkout. It clears
checkout Ruby and Bundler load paths. Both Ruby lanes run these feature gates in
CI. `rbs:check` includes strict source, inventory and all API consumers as well as
the generated positive/negative and nominal/bridge cases. The generated and
API negative inventories each use one fresh Steep invocation with a single
worker. Files remain separate, with independent inference contexts
and unchanged strict signature inputs. The harness verifies the fixture inventory,
normal exit 1, complete checker progress/summary and exactly one expected error
per known path. Missing, extra, duplicate, malformed and wrong-severity records
fail. Parsing uses the pinned formatter's raw record boundaries; escaped message
newlines cannot introduce diagnostics. Controlled fixture paths cannot contain
ambiguous annotation properties. Positives, strict implementation, RBS validation
and Falcon-only checks remain separate.
`rbs:package` uses the existing optional bundle setups for offline runtime
archives, resolved by RubyGems from the running Ruby ABI's caches, builds every owned signature package and checks each library through
normal installed discovery. Each optional package also gets an offline
`rbs collection` consumer whose Gemfile names only that package. The check
requires `rbs collection install` to lock every connectrpc library as a gem and
strict `steep check` to pass.
It checks composed environments in both load orders,
real Rails subclass inclusion, Rack/Testing calls, native session/TLS operations,
Falcon endpoint integration, API-only OTel without loading an SDK, and both
metrics sinks recording through one core metrics layer. The original
package guards and generated installed callers remain. Complete negative batch
logs are retained under `vendor/rbs/`, including nested installed API logs on
failure. Core, optional and tool bundles stay independent; gem dependencies and
pins remain unchanged. CI caches dependency installations, always reruns
setup and every check, and never caches the fresh external consumer. See
[CI cache ownership and invalidation](ci.md#optional-rbs-lanes).

`rbs:proof` captures independent source inodes without Git metadata, proves wrong
return/data/callback diagnostics and source-addition/signature-omission drift,
restores every captured byte, and reruns green. It never mutates delivery source.
The captured executable alone uses 0755 for existing archive guards; source modes
remain unchanged. Logs and capture bindings live under ignored `vendor/rbs/`.

## Cancellation types

Client and generated unary methods accept `cancellation: CancellationToken?`.
Pass `CancellationSource.new.token`; the source itself is rejected. Tokens expose
only observation and listener registration. Server handlers register listeners
with `Context#on_cancel { }`, which returns a `CancellationRegistration`.
`CancellationRegistration#unregister`
returns bool. Token reasons are `:canceled | nil`; Context's combined
`cancellation_reason` also admits `:deadline_exceeded`.

`TransportRequest` appends `cancellation: _Cancellation?` after `lifecycle`;
negative indices shift accordingly (`-1` is cancellation, `-2` is lifecycle).
Complete and partial Structs retain their precise field contracts and aggregate
unions. `_Cancellation` is the read-only transport/host extension SPI, with
`cancelled?`, `reason`, `check!` and `on_cancel`. Server/Context accept that SPI
and own separate processing arbitration. Deadline remains an actual Deadline or
nil. Runtime cancellation, reactor and blocking-I/O limits still apply.

## Interceptor types

`Client.new(interceptors:)` takes `Array[client_interceptor]`, the union of
`_ClientUnaryInterceptor` and `_ClientStreamInterceptor`, and
`Server.new(interceptors:)` takes `Array[server_interceptor]`, the union of
`_ServerUnaryInterceptor` and `_ServerStreamInterceptor`. Their methods take a
`ClientUnaryCall`, `ClientStreamCall`, `ServerUnaryCall` or `ServerStreamCall`
and a no-argument continuation block. A client unary interceptor returns
`Response[untyped]`; stream interceptors return `untyped`, and message types
are `untyped` because one interceptor serves many methods, like `_Invoker`.
Only unary calls and the `ServerStreaming` stream subclasses define `request=`,
so a stream interceptor narrows with `case`/`when` before replacing the
request. `wrap_stream` takes an `(untyped) -> untyped` block; wrappers are
checked at runtime, not statically. The Rails private `connect_interceptors`
hook returns the same `Array[server_interceptor]`.

A union accepts any object that satisfies one member, so a registration check
does not prove every method an object defines. Declare
`include ConnectRPC::_ClientUnaryInterceptor` (or another interceptor
interface) in an interceptor class's own signature to have Steep check that
method's return type and continuation calls. Runtime checks cover unsigned
interceptors. Exact negatives reject wrong-role registration, a non-`Response`
client unary return (also from a class with a valid `client_stream`), a
continuation called with an argument, `wrap_stream` on a unary call and
`request=` on an un-narrowed `ClientStreamCall`.

## Streaming types

The invariant streaming declarations are siblings of unary Method. Generated
mixed-service handlers carry concrete request/reply and StreamingContext types;
readers, writers and duplex endpoints preserve those associations. Block-only
`each` and required operation blocks are checked. StreamRequest/StreamHead fields,
partial Structs and literal indices use the same precise record policy as unary.
The records are named `StreamRequest` and `StreamHead` in Ruby/RBS.

The typed `_StreamingTransport` explicitly declares finite cardinalities and
provides a writable exchange before waiting for headers. `_StreamExchange`
includes bounded response-head/read/finish waits. Existing unary `_Transport`
consumers need no new method. New core streaming files participate in the strict
implementation target, with private declarations outside gem archives. Installed
checks generate real mixed services and run native Async/Falcon streaming over
localhost with all twelve normally installed packages, both composition orders,
codecs and codings. These remain separate from independent Go/official evidence.
Custom server hosts may pass `capabilities: Array[:server_stream | :client_stream |
:bidi_stream]?` to `Server#call_stream`. Nil preserves the legacy `http2:` behavior;
a non-nil list must be nonempty, unique and cannot accompany `http2: true`.
Runtime validation enforces those array constraints. Strict source and installed
positive/negative consumers cover the capability SPI. Private native routing
and retirement helpers are internal implementation, not supported host APIs.
See the [streaming guide](streaming.md) for state, ownership and timing policies.

## Native gRPC types

Client accepts `protocol: :connect | :grpc`; Server additionally accepts `:auto`.
`GRPCHead` is deeply immutable and separate from the existing Struct records.
The independent `_GRPCTransport` advertises all four finite RPC shapes and yields
`_GRPCStreamExchange`; it needs no unary `call`. Existing `_Transport`,
`_StreamingTransport`, `_StreamExchange` and `_Binding` requirements are unchanged.

A separate `_GRPCStatusCodec` supports composed custom binding tokens. Its
`decode_status(String, code: Integer)` compares the raw numeric code before
normalizing unknown codes. Native `Server#call_grpc` requires explicit HTTP/2,
`_GRPCOutput.finish(headers:)` and a `_PublishGRPCHead` callback. See the
[gRPC guide](grpc.md) for publication, EOF and transport completion semantics.

## gRPC-Web server types

Server protocol selection accepts `:grpc_web` and explicit distinct protocol
arrays; `:auto` remains Connect plus native gRPC. Client protocol types remain
`:connect | :grpc`. `_GRPCWebOutput` separates prepared writes from staged
`finish(terminal:)`; `call_grpc_web` grants only unary by default. Since 0.5.10,
the output of `call_stream`, `call_grpc` or `call_grpc_web` may also satisfy the
separate `_AtomicOutput` interface, whose `atomic_writes?` [the streaming
guide](streaming.md#responses-that-fail-inside-a-message) describes. The output
interfaces do not require it, so existing outputs still satisfy them.
`GRPCWebCORS` is an immutable public configuration value, and `cors_response` is
the pure host evaluation/decorating SPI. Rails declares its three private Web
hooks and two status limits. Call.protocol includes `:grpc_web` before observer
start. All new core files enter the strict source set and internal signatures;
API callers include exact client-mode, output, capability and CORS negatives.
The installed consumer runs manual encoded Testing requests and real mixed
Web/Connect H2 calls in both package load orders, without loading an OTel SDK.

## Metrics types

`require "connectrpc/metrics"` is optional and not loaded by `require
"connectrpc"`; its signatures are part of core's `sig/` so sinks share one
contract. Recorders implement `Metrics::_Recorder` (`increment`, `observe`,
`set` with a Symbol key and Symbol-keyed String labels). Connection events are
typed by the structural `Metrics::_ConnectionEvent`, so core signatures never
reference Async. The metrics files join the strict implementation target with
private declarations in `typecheck/internal/core.rbs`. The Prometheus package
types its registry through narrow structural capabilities rather than
prometheus-client signatures. API callers cover a custom recorder, the
connection observer, both sinks and the message observer capabilities, with
exact negatives for a malformed recorder and wrong namespace/group types.

## Sentry types

The Sentry package declares only its subscriber: `initialize(?capture_exceptions:
bool)` and `start(Instrumentation::Call) -> Object?`. Its private observers and
helpers are classified internal in the source inventory, and no `::Sentry`
declarations ship. API callers construct both forms and start a gRPC-Web server
call; the exact negative rejects a non-boolean `capture_exceptions`. The
installed runtime check requires the package in both composition orders and
proves an uninitialized SDK observes nothing and loads neither sentry-rails nor
sentry-opentelemetry.

## Hyper types

The hyper package declares `Transport`, `VERSION` and, since 0.5.1, the
`ConnectionEvent` data class with its state, outcome and event type aliases.
Its constructor types every option, including `keepalive: Keepalive?` from core
and a `connection_observer:` that responds to `call`, and its methods return
core's `TransportResponse`, `_StreamExchange` and `_GRPCStreamExchange`, so the
package adds no SPI of its own. `ConnectionEvent` matches core's structural
`Metrics::_ConnectionEvent`, so core's `Metrics::ConnectionObserver` is a valid
observer. The native extension, exchange, observer thread, error translation
and TLS validation are private constants classified internal in the source
inventory. API callers construct both connection modes, read every event field
from an observer and use every entry point against core's client. `rbs:package` compiles the source gem offline
from the pre-fetched locked crates, discovers its signatures outside the
checkout, locks it through `rbs collection`, and the installed runtime makes
real h2c calls from a plain thread to the installed Async Host in both
composition orders, with an observer that must see the ready dial and the final
`closed` state.

## HTTP/1 client types

The Async package owns the independent `HTTP1Transport` constructor, unary
transport and existing SS/CS exchange signatures. Its finite capabilities omit
bidi and its public surface has no gRPC entry point. Strict callers cover valid
constructor/exchange use and reject invalid option types, missing blocks and
gRPC methods. The source inventory classifies lease, parser and exchange
implementation helpers as internal. Installed generated callers use the normal
Async package with Falcon H1 for safe GET and SS/CS in both codecs/codings,
without adding another package or changing the existing streaming SPI.

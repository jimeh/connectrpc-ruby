# Changelog

## [0.5.10](https://github.com/jimeh/connectrpc-ruby/compare/v0.5.9...v0.5.10) (2026-12-29)


### Bug Fixes

* **async:** end every call on a failing HTTP/2 connection ([#415](https://github.com/jimeh/connectrpc-ruby/issues/415)) ([e72825f](https://github.com/jimeh/connectrpc-ruby/commit/e72825f59a540758cccb98275417ef4f8f400b04))
* **async:** limit response headers and name TLS failures with async-http 0.107 ([#411](https://github.com/jimeh/connectrpc-ruby/issues/411)) ([4ea9aba](https://github.com/jimeh/connectrpc-ruby/commit/4ea9aba69d857c99f49d0e4f3d9bbf919ba695af))
* **async:** report deadline_exceeded whenever a call's deadline ends it ([#418](https://github.com/jimeh/connectrpc-ruby/issues/418)) ([1f0c527](https://github.com/jimeh/connectrpc-ruby/commit/1f0c5270a96c5ac26eb9abed607e4b43994d571f))
* **falcon:** end HTTP/1.1 responses whose client stops reading ([#408](https://github.com/jimeh/connectrpc-ruby/issues/408)) ([333c937](https://github.com/jimeh/connectrpc-ruby/commit/333c9378c088ffe1e597b1fad12afd6879fb0565))
* **server:** cancel what a handler leaves running when its connection ends ([#419](https://github.com/jimeh/connectrpc-ruby/issues/419)) ([a482677](https://github.com/jimeh/connectrpc-ruby/commit/a482677bd8102a3c8c977efdb730e1f4281ebf96))
* **server:** end a connection whose cancelled streaming handler had sent nothing ([#423](https://github.com/jimeh/connectrpc-ruby/issues/423)) ([26dd64a](https://github.com/jimeh/connectrpc-ruby/commit/26dd64a727bf26895796cd830910989abfeb7074))
* **server:** end a response that fails inside a message without a status ([#412](https://github.com/jimeh/connectrpc-ruby/issues/412)) ([6fe1128](https://github.com/jimeh/connectrpc-ruby/commit/6fe1128fd39269594bcd05daf4366ab710e7e991))

## [0.5.9](https://github.com/jimeh/connectrpc-ruby/compare/v0.5.8...v0.5.9) (2026-12-24)


### Features

* **async:** add an opt-in total deadline for request bodies ([#398](https://github.com/jimeh/connectrpc-ruby/issues/398)) ([89cba71](https://github.com/jimeh/connectrpc-ruby/commit/89cba7111222f5324fb3dc4e932cdd84b6005fd4))


### Bug Fixes

* **async:** load with protocol-hpack 1.7.0 ([#409](https://github.com/jimeh/connectrpc-ruby/issues/409)) ([c7775cc](https://github.com/jimeh/connectrpc-ruby/commit/c7775ccb94401409c3b45078bafc5e47a243ba81))
* **async:** make a Rack streaming body wait for its client ([#400](https://github.com/jimeh/connectrpc-ruby/issues/400)) ([d58d8bb](https://github.com/jimeh/connectrpc-ruby/commit/d58d8bba338755e0154699529e54fc2a752963ff))
* **falcon:** apply request_body_timeout to HTTP/1.1 handler reads ([#401](https://github.com/jimeh/connectrpc-ruby/issues/401)) ([50f5164](https://github.com/jimeh/connectrpc-ruby/commit/50f5164a7d9fe0d92b1d94a2f2c171e5e8eda1e3))
* **grpc-web:** end a text request or response at its deadline ([#404](https://github.com/jimeh/connectrpc-ruby/issues/404)) ([c244807](https://github.com/jimeh/connectrpc-ruby/commit/c244807a2074e9afec45c53a0e7db6f6f54ad778))

## [0.5.8](https://github.com/jimeh/connectrpc-ruby/compare/v0.5.7...v0.5.8) (2026-12-22)


### Bug Fixes

* **falcon:** support protocol-http1 0.42 and later ([#390](https://github.com/jimeh/connectrpc-ruby/issues/390)) ([4b90903](https://github.com/jimeh/connectrpc-ruby/commit/4b90903b4dcb36074975b93a5bb9d3f56ff90dc1))

## [0.5.7](https://github.com/jimeh/connectrpc-ruby/compare/v0.5.6...v0.5.7) (2026-12-19)


### Bug Fixes

* **async:** bound HTTP/2 header lists at 64 KiB on Host and Falcon ([#369](https://github.com/jimeh/connectrpc-ruby/issues/369)) ([2f09b26](https://github.com/jimeh/connectrpc-ruby/commit/2f09b267a9342133fd3f3cd299f86e1318931199))
* **async:** interrupt a deferring fallback body close on retirement ([#340](https://github.com/jimeh/connectrpc-ruby/issues/340)) ([157b8cd](https://github.com/jimeh/connectrpc-ruby/commit/157b8cd4153ae349ce9755f29a009f856231bc2c))
* **async:** keep a response or GOAWAY during the request head from failing the call ([#331](https://github.com/jimeh/connectrpc-ruby/issues/331)) ([498f0c0](https://github.com/jimeh/connectrpc-ruby/commit/498f0c030dd1a7006ae72971a67f91630f2a031d))
* **async:** preserve HTTP/2 resets when a peer answers during the request write ([#352](https://github.com/jimeh/connectrpc-ruby/issues/352)) ([e97c34c](https://github.com/jimeh/connectrpc-ruby/commit/e97c34c5ce4d802864ce231076ab917128592262))
* **async:** prevent cancelled HTTP/2 responses from stalling later writes ([#350](https://github.com/jimeh/connectrpc-ruby/issues/350)) ([e2daea6](https://github.com/jimeh/connectrpc-ruby/commit/e2daea6c3130bb74298783bc552037f21d262c42))
* **async:** report a refused streaming call's refusal as its cause ([#339](https://github.com/jimeh/connectrpc-ruby/issues/339)) ([b6e9e55](https://github.com/jimeh/connectrpc-ruby/commit/b6e9e55f940d9fafbad1e7a251dbb271a245c345))
* **async:** report an HTTP/2 fallback reset before END_STREAM as aborted ([#336](https://github.com/jimeh/connectrpc-ruby/issues/336)) ([a3df8ad](https://github.com/jimeh/connectrpc-ruby/commit/a3df8ad08cc9255018a4a646fde59cf346a087e8))
* **async:** resend a lone stream that a GOAWAY refused during its request head ([#335](https://github.com/jimeh/connectrpc-ruby/issues/335)) ([d2060d9](https://github.com/jimeh/connectrpc-ruby/commit/d2060d9e7eda674522ebee7772dedb0486ff8ebd))
* **async:** reset malformed HTTP/2 requests before dispatch ([#366](https://github.com/jimeh/connectrpc-ruby/issues/366)) ([1f5eaee](https://github.com/jimeh/connectrpc-ruby/commit/1f5eaee32b7cdd64d94ea1b5101e5ff6e89206e2))
* **async:** stop one HTTP/2 connection from stalling every other connection ([#368](https://github.com/jimeh/connectrpc-ruby/issues/368)) ([e7b87b2](https://github.com/jimeh/connectrpc-ruby/commit/e7b87b2c9b3aa5a5b7d534c6771397a7b9b872cc))
* **falcon:** reject HTTP/1.1 request heads over 1 MiB with 431 ([#361](https://github.com/jimeh/connectrpc-ruby/issues/361)) ([8cc2d3b](https://github.com/jimeh/connectrpc-ruby/commit/8cc2d3b06adde66549b86780efe0b27822268182))
* **sentry:** propagate incoming trace headers from carriers in any encoding ([#332](https://github.com/jimeh/connectrpc-ruby/issues/332)) ([1a0fa7a](https://github.com/jimeh/connectrpc-ruby/commit/1a0fa7afaadb29c4f6085476d4795a3532a5ed07))

## [0.5.6](https://github.com/jimeh/connectrpc-ruby/compare/v0.5.5...v0.5.6) (2026-12-16)


### Bug Fixes

* **async:** keep a reset during the request head from failing the connection ([#327](https://github.com/jimeh/connectrpc-ruby/issues/327)) ([c5ed495](https://github.com/jimeh/connectrpc-ruby/commit/c5ed495f34805e72bb1de2d58a62dc1d67fca75c))

## [0.5.5](https://github.com/jimeh/connectrpc-ruby/compare/v0.5.4...v0.5.5) (2026-12-15)


### Bug Fixes

* **async:** stop hosts retaining finished handlers and their responses ([#324](https://github.com/jimeh/connectrpc-ruby/issues/324)) ([31ab271](https://github.com/jimeh/connectrpc-ruby/commit/31ab2716745b494037ffb79ffbca5afd5833542d))
* **hyper:** stop intermittent SIGSEGV on Windows during concurrent TLS connects ([#323](https://github.com/jimeh/connectrpc-ruby/issues/323)) ([29b012c](https://github.com/jimeh/connectrpc-ruby/commit/29b012cfbe5e136a4c438813a4b04749b891e9f5))

## [0.5.4](https://github.com/jimeh/connectrpc-ruby/compare/v0.5.3...v0.5.4) (2026-12-14)


### Bug Fixes

* report Connect stream resets with connect-go's codes ([#311](https://github.com/jimeh/connectrpc-ruby/issues/311)) ([40ff74c](https://github.com/jimeh/connectrpc-ruby/commit/40ff74c5a1121092c8b4c57515f079813ff6134e))

## [0.5.3](https://github.com/jimeh/connectrpc-ruby/compare/v0.5.2...v0.5.3) (2026-12-14)


### Bug Fixes

* **hyper:** move the lock to hyper 1.13.1 and report NO_ERROR resets as internal ([#303](https://github.com/jimeh/connectrpc-ruby/issues/303)) ([0514198](https://github.com/jimeh/connectrpc-ruby/commit/05141981afb1a9bcc33cb59d7d2f566ccd500637))

## [0.5.2](https://github.com/jimeh/connectrpc-ruby/compare/v0.5.1...v0.5.2) (2026-12-11)


### Bug Fixes

* **core:** read invalidly encoded header fields as bytes ([#299](https://github.com/jimeh/connectrpc-ruby/issues/299)) ([167e1f6](https://github.com/jimeh/connectrpc-ruby/commit/167e1f61830cca2005203c55f0bedba0a937b98c))

## [0.5.1](https://github.com/jimeh/connectrpc-ruby/compare/v0.5.0...v0.5.1) (2026-12-10)


### Features

* **async:** publish HTTP1Transport connection events ([#285](https://github.com/jimeh/connectrpc-ruby/issues/285)) ([02b9791](https://github.com/jimeh/connectrpc-ruby/commit/02b979155d6c0232eccbc0afe9a60b3fce952753))
* **core:** add response_started and request_ended lifecycle callbacks ([#286](https://github.com/jimeh/connectrpc-ruby/issues/286)) ([6a29923](https://github.com/jimeh/connectrpc-ruby/commit/6a299232c5ee03aebbfd895db4afd9f8a5adf8e1))
* **hyper:** add a connection observer and an HTTP/2 preface deadline ([#287](https://github.com/jimeh/connectrpc-ruby/issues/287)) ([c62e5f1](https://github.com/jimeh/connectrpc-ruby/commit/c62e5f169bbd5489e5deddfb694be0d4202fe67b))
* **metrics:** add response start histograms ([#290](https://github.com/jimeh/connectrpc-ruby/issues/290)) ([e6952ef](https://github.com/jimeh/connectrpc-ruby/commit/e6952ef0f747fd07003955a570093b402d242b8b))
* **otel:** record response start and request end offsets ([#289](https://github.com/jimeh/connectrpc-ruby/issues/289)) ([83d924b](https://github.com/jimeh/connectrpc-ruby/commit/83d924b6d84b57e4b5fc1051f0bf5d117b4a178a))

## [0.5.0](https://github.com/jimeh/connectrpc-ruby/compare/v0.4.1...v0.5.0) (2026-12-09)


### ⚠ BREAKING CHANGES

* **falcon:** on Falcon's native HTTP/1.1 path (Connect unary and streaming, gRPC-Web), a client EOF or half-close after its request, a connection reset, a failed TLS session, a failed response write or a transport failure during a request body read now cancels the server Context with reason :canceled. Calls that finished OK but undelivered now finish canceled, and a body read the client aborts finishes canceled instead of internal without reaching on_error. on_cancel listeners may run in the HTTP/1.1 watcher or connection task. connectrpc-async now requires io-stream ~> 0.14.0.

### Features

* **falcon:** cancel HTTP/1.1 server Contexts when the client disconnects ([#273](https://github.com/jimeh/connectrpc-ruby/issues/273)) ([fe83385](https://github.com/jimeh/connectrpc-ruby/commit/fe833857acd2806e2e48b2a561b59e208a634ff5))
* **rack:** add an opt-in Puma disconnect middleware ([#280](https://github.com/jimeh/connectrpc-ruby/issues/280)) ([99a6e2a](https://github.com/jimeh/connectrpc-ruby/commit/99a6e2a3ac8e5e49b38ae27a2390c8d8ecd61420))
* **rack:** cancel Rack and Rails calls through a host-injected env token ([#277](https://github.com/jimeh/connectrpc-ruby/issues/277)) ([8c3ef6b](https://github.com/jimeh/connectrpc-ruby/commit/8c3ef6bfa47940c5ea88b280810af6f3ec1e87d1))


### Bug Fixes

* **async:** close an unsent HTTP/2 fallback response with the stream's error ([#281](https://github.com/jimeh/connectrpc-ruby/issues/281)) ([987c4b9](https://github.com/jimeh/connectrpc-ruby/commit/987c4b952b05f9682c3bc5669eb7629d972b455b))


### Performance Improvements

* **falcon:** run HTTP/1.1 disconnect watchers on one parked task per connection ([#279](https://github.com/jimeh/connectrpc-ruby/issues/279)) ([b3135f3](https://github.com/jimeh/connectrpc-ruby/commit/b3135f3e15754b508feff9d69ffef466c52b2845))

## [0.4.1](https://github.com/jimeh/connectrpc-ruby/compare/v0.4.0...v0.4.1) (2026-12-09)


### Bug Fixes

* close server streams once their terminal reaches the output ([#267](https://github.com/jimeh/connectrpc-ruby/issues/267)) ([9a73755](https://github.com/jimeh/connectrpc-ruby/commit/9a737557268dc3ad919971ec242f520c4c627746))
* **hyper:** stop polling an HTTP/2 response body once it ended ([#266](https://github.com/jimeh/connectrpc-ruby/issues/266)) ([4ead2a5](https://github.com/jimeh/connectrpc-ruby/commit/4ead2a5f27c39f2b5cc6b3663134f77555767883))
* map only CodecError to an internal gRPC terminal ([#265](https://github.com/jimeh/connectrpc-ruby/issues/265)) ([f2630ef](https://github.com/jimeh/connectrpc-ruby/commit/f2630efcab4fff59aec01f355412a0278020cb62))

## [0.4.0](https://github.com/jimeh/connectrpc-ruby/compare/v0.3.2...v0.4.0) (2026-12-07)


### ⚠ BREAKING CHANGES

* connectrpc-on-rails requires actionpack >= 8.1.4.1, and the connectrpc gem no longer ships docs/*.md. See docs/upgrading.md for 0.4.0.

### Features

* adopt the supported 0.x contract ([#263](https://github.com/jimeh/connectrpc-ruby/issues/263)) ([173dc89](https://github.com/jimeh/connectrpc-ruby/commit/173dc89b04b561afa2756d303a4f153c9465219c))
* **async:** cancel server Context on any HTTP/2 reset and connection loss ([#254](https://github.com/jimeh/connectrpc-ruby/issues/254)) ([7eacc63](https://github.com/jimeh/connectrpc-ruby/commit/7eacc63547a16a26f484799aee241f28f4910fd6))
* require Rails 8.1 and stop shipping docs in the core gem ([#260](https://github.com/jimeh/connectrpc-ruby/issues/260)) ([7682461](https://github.com/jimeh/connectrpc-ruby/commit/768246172d8a77889691be9acc4dc8af749cb0ca))


### Bug Fixes

* answer rejected gRPC-Web heads with a CORS error and bound connection state labels ([#249](https://github.com/jimeh/connectrpc-ruby/issues/249)) ([18f03b1](https://github.com/jimeh/connectrpc-ruby/commit/18f03b19aca536410d9d6b3491b8687086e73733))
* let non-codec RuntimeErrors escape the protobuf binding ([#241](https://github.com/jimeh/connectrpc-ruby/issues/241)) ([7c85ea7](https://github.com/jimeh/connectrpc-ruby/commit/7c85ea7d122bd69c4e0fc6843138e8cc307e7499))
* map a bare-CR response header in NetHTTP to a malformed response ([#242](https://github.com/jimeh/connectrpc-ruby/issues/242)) ([f11ae75](https://github.com/jimeh/connectrpc-ruby/commit/f11ae75674f32b6ef1f4fa7afac30ff16aa3c8e6))
* **streaming:** bound the Connect client's terminal tail by the RPC deadline ([#248](https://github.com/jimeh/connectrpc-ruby/issues/248)) ([83c2c5b](https://github.com/jimeh/connectrpc-ruby/commit/83c2c5b9a43de02fefd8e98fe4dd26fd31d8d178))

## [0.3.2](https://github.com/jimeh/connectrpc-ruby/compare/v0.3.1...v0.3.2) (2026-12-03)


### Bug Fixes

* **hyper:** update pin-project-lite to 0.2.19, replacing a yanked release ([#238](https://github.com/jimeh/connectrpc-ruby/issues/238)) ([b3bcecc](https://github.com/jimeh/connectrpc-ruby/commit/b3bcecc83d2478af4325d629e698e516eaae34f4))

## [0.3.1](https://github.com/jimeh/connectrpc-ruby/compare/v0.3.0...v0.3.1) (2026-11-28)


### Bug Fixes

* **async:** end a stream's exit wait with an operation's expired deadline wait ([#215](https://github.com/jimeh/connectrpc-ruby/issues/215)) ([626558e](https://github.com/jimeh/connectrpc-ruby/commit/626558e1564c7017c061ccfe67822df58c3d7c1d))
* **falcon:** complete Rack fallback requests on the request fiber ([#226](https://github.com/jimeh/connectrpc-ruby/issues/226)) ([a1b9df7](https://github.com/jimeh/connectrpc-ruby/commit/a1b9df733bb461a1ce1184055812b4c10b2201ee))
* **falcon:** read rejected Web and early unary HTTP/1 input before the reply ([#220](https://github.com/jimeh/connectrpc-ruby/issues/220)) ([4a5b7e1](https://github.com/jimeh/connectrpc-ruby/commit/4a5b7e116210696b24d17ae8523fa885e23b29fb))
* **hyper:** bound the runtime start and let a later use retry ([#223](https://github.com/jimeh/connectrpc-ruby/issues/223)) ([be9969d](https://github.com/jimeh/connectrpc-ruby/commit/be9969d169550e189b6686bd6162fc90166ca2ac))
* **hyper:** let a later close start teardown after the runtime fails to start ([#214](https://github.com/jimeh/connectrpc-ruby/issues/214)) ([a1e6a0e](https://github.com/jimeh/connectrpc-ruby/commit/a1e6a0e6575a2bff248f2254a466d4c808f97e9f))
* **hyper:** raise from a streaming write once the stream ended ([#216](https://github.com/jimeh/connectrpc-ruby/issues/216)) ([0ba1fda](https://github.com/jimeh/connectrpc-ruby/commit/0ba1fda3bb3523f349bd06dcb1c689e5959eef36))
* reset half-open streams and let the response decide after a failed request write ([#230](https://github.com/jimeh/connectrpc-ruby/issues/230)) ([caf8bd8](https://github.com/jimeh/connectrpc-ruby/commit/caf8bd8f3fce75d1c4f950e54fe9798b8ed15e90))

## [0.3.0](https://github.com/jimeh/connectrpc-ruby/compare/v0.2.1...v0.3.0) (2026-11-24)


### ⚠ BREAKING CHANGES

* connectrpc-sentry span data renames rpc.response.status_code to rpc.status_code.
* connectrpc-otel renames rpc.response.status_code to rpc.status_code, and replaces rpc.request.metadata.<key>, rpc.response.metadata.<key>, connectrpc.request.metadata.<key> and connectrpc.response.metadata.<key> with rpc.request.header.<key> and rpc.response.header.<key>. Trailers are recorded as rpc.response.trailer.<key> through the new response_trailers: option. Connect unary Outcome#response_metadata no longer includes trailer-* headers.
* Service#methods is now Service#rpcs, and Service.new takes rpcs: instead of methods:, with no alias. Regenerate every _connect.rb with the 0.3.0 protoc-gen-connectrpc-ruby plugin and replace hand-written methods: declarations and .methods reads with rpcs.
* Optional connectrpc gems' RBS manifests no longer load core's signatures. Steepfiles must list library "connectrpc" beside each optional connectrpc library, plus library "connectrpc-async" beside library "connectrpc-falcon". Projects that use rbs collection need no change. See docs/upgrading.md.

### Features

* add Async connection gauges and a Host fallback app ([#100](https://github.com/jimeh/connectrpc-ruby/issues/100)) ([2178274](https://github.com/jimeh/connectrpc-ruby/commit/2178274a44723d5c124d66e4027c58c6c7a2ced9))
* add connectrpc-hyper, a reactor-free Rust client transport ([#173](https://github.com/jimeh/connectrpc-ruby/issues/173)) ([c3a0ad6](https://github.com/jimeh/connectrpc-ruby/commit/c3a0ad6649c57344b12e2f56f53cc4cb16d38dfa)), closes [#171](https://github.com/jimeh/connectrpc-ruby/issues/171)
* add PerCallTransport for one-off HTTP/2 calls from any thread ([#163](https://github.com/jimeh/connectrpc-ruby/issues/163)) ([df8dcc8](https://github.com/jimeh/connectrpc-ruby/commit/df8dcc8d7e0cfa0a41022e4a0c320e9f53a7d3f4))
* add TLS and proxy options to NetHTTP and send a default User-Agent ([#159](https://github.com/jimeh/connectrpc-ruby/issues/159)) ([ccffd92](https://github.com/jimeh/connectrpc-ruby/commit/ccffd92172d768ddcbc3143264c2aea8cfdbc862))
* **async:** configurable HTTP/2 receive windows and a 16 MiB connection window ([#134](https://github.com/jimeh/connectrpc-ruby/issues/134)) ([1817c09](https://github.com/jimeh/connectrpc-ruby/commit/1817c094febdcf6ea40561c7127f7e5524fc5cf7))
* **async:** default HTTP/2 client stream window to 4 MiB ([#141](https://github.com/jimeh/connectrpc-ruby/issues/141)) ([c1c8414](https://github.com/jimeh/connectrpc-ruby/commit/c1c84141a663790fb15fe550ff8c74231dddb379))
* **async:** honour proxies in the pooled client transports ([#206](https://github.com/jimeh/connectrpc-ruby/issues/206)) ([b296041](https://github.com/jimeh/connectrpc-ruby/commit/b2960411728ba371167f50a86ff3cf1333b0a80c))
* grow HTTP/2 receive windows from measured BDP on the Async clients and hosts ([#153](https://github.com/jimeh/connectrpc-ruby/issues/153)) ([b62044f](https://github.com/jimeh/connectrpc-ruby/commit/b62044fe299ac9418a16718aab1d7878c9cae495))
* name Sentry RPC span data as OpenTelemetry semconv 1.45.0 does ([#167](https://github.com/jimeh/connectrpc-ruby/issues/167)) ([61764bf](https://github.com/jimeh/connectrpc-ruby/commit/61764bf74002527b8512164fea83c1de4bf2fcd3))
* report response trailers and emit OpenTelemetry semconv 1.45.0 ([#164](https://github.com/jimeh/connectrpc-ruby/issues/164)) ([d8aea46](https://github.com/jimeh/connectrpc-ruby/commit/d8aea46f517c96e5eb32948b4a9fdfadbea1b0c4)), closes [#114](https://github.com/jimeh/connectrpc-ruby/issues/114)
* report unexpected server exceptions through an on_error hook ([#122](https://github.com/jimeh/connectrpc-ruby/issues/122)) ([721ae37](https://github.com/jimeh/connectrpc-ruby/commit/721ae37cdfbc4c24be579dd413662815d1aace63))
* return HTTP/2 flow-control credit at a quarter of each window, as grpc-go does ([#157](https://github.com/jimeh/connectrpc-ruby/issues/157)) ([79fdcf7](https://github.com/jimeh/connectrpc-ruby/commit/79fdcf7a707297b6a42f40476da6353120373581))
* shorten generated service setup and pass deadlines downstream ([#152](https://github.com/jimeh/connectrpc-ruby/issues/152)) ([a211280](https://github.com/jimeh/connectrpc-ruby/commit/a211280d98c12f5a2ba9e3bf4113e540ca6a870f))


### Bug Fixes

* allow builtin module packages, linear namespace checks and rbs=false ([#129](https://github.com/jimeh/connectrpc-ruby/issues/129)) ([d0bf811](https://github.com/jimeh/connectrpc-ruby/commit/d0bf811730599038092171cf4a8794ea81683915)), closes [#115](https://github.com/jimeh/connectrpc-ruby/issues/115)
* **async:** keep teardown failures out of close and Host outcomes ([#209](https://github.com/jimeh/connectrpc-ruby/issues/209)) ([26e955d](https://github.com/jimeh/connectrpc-ruby/commit/26e955dc316353f4d7601d5b7a4aff742e21f94a))
* **async:** let interrupted Host callers leave, finish interrupted retirement, and report finished drains as drained ([#212](https://github.com/jimeh/connectrpc-ruby/issues/212)) ([aa32df0](https://github.com/jimeh/connectrpc-ruby/commit/aa32df0e4c7a64d27859942e3fc4caa11479a929))
* **async:** let interrupted server close callers leave without forcing the drain ([#205](https://github.com/jimeh/connectrpc-ruby/issues/205)) ([64a9818](https://github.com/jimeh/connectrpc-ruby/commit/64a981808e19248d27e8684bf4d179014df38820))
* **async:** raise the client cleanup allowance to 1 second ([#197](https://github.com/jimeh/connectrpc-ruby/issues/197)) ([356942b](https://github.com/jimeh/connectrpc-ruby/commit/356942b50521af693d4d422d46f2cc3ba04861d2))
* **async:** resolve Host completion when the terminal abort fails, and scope reactor interrupts ([#202](https://github.com/jimeh/connectrpc-ruby/issues/202)) ([d013ff1](https://github.com/jimeh/connectrpc-ruby/commit/d013ff17d1248e8d18281f675f4b486018c14e71))
* **async:** shut raw TCP down first and close it after retirement joins ([#147](https://github.com/jimeh/connectrpc-ruby/issues/147)) ([9344569](https://github.com/jimeh/connectrpc-ruby/commit/9344569ea97547a1ec4104ce0f3250d0f0f98d02))
* **async:** skip ThreadedTransport caller interrupt masks inside a reactor ([#204](https://github.com/jimeh/connectrpc-ruby/issues/204)) ([b1747cc](https://github.com/jimeh/connectrpc-ruby/commit/b1747cc1f0b2d97688242f919805c2483655dd72))
* bound HTTP/2 response write progress on the Async and Falcon hosts ([#138](https://github.com/jimeh/connectrpc-ruby/issues/138)) ([8e9d641](https://github.com/jimeh/connectrpc-ruby/commit/8e9d6419e8794d59f4f86136bc578271f154b592)), closes [#131](https://github.com/jimeh/connectrpc-ruby/issues/131)
* bound per-connection HTTP/2 admission and drain with GOAWAY first ([#126](https://github.com/jimeh/connectrpc-ruby/issues/126)) ([5a2d560](https://github.com/jimeh/connectrpc-ruby/commit/5a2d560032304d02162bfe9600bcf9fb346c3f7c))
* close sessions after failed retirement and retire HTTP/1 shutdown-first ([#158](https://github.com/jimeh/connectrpc-ruby/issues/158)) ([26b8794](https://github.com/jimeh/connectrpc-ruby/commit/26b879401b15e950588c9b05a167916c5b6f4af9))
* close streaming terminal and protocol edge cases from the review ([#125](https://github.com/jimeh/connectrpc-ruby/issues/125)) ([d9801f1](https://github.com/jimeh/connectrpc-ruby/commit/d9801f1e8c0726c388df19225e308f2828f428ff))
* **falcon:** read unread Connect HTTP/1 input before the response head ([#192](https://github.com/jimeh/connectrpc-ruby/issues/192)) ([fc02871](https://github.com/jimeh/connectrpc-ruby/commit/fc02871a95e78c3b2dbf2dfd343c05775b1c125d))
* **falcon:** serve Upgrade offers, keep the Rack facet app, configure close grace ([#124](https://github.com/jimeh/connectrpc-ruby/issues/124)) ([015b57e](https://github.com/jimeh/connectrpc-ruby/commit/015b57e27a8b2e7beb16e29ac1af9ac79e52b302))
* honour caller timeouts and owner exit in Async transports, and keep client error causes ([#127](https://github.com/jimeh/connectrpc-ruby/issues/127)) ([87675eb](https://github.com/jimeh/connectrpc-ruby/commit/87675eb1c6a124eea4c7861d91197fe545d6fb09)), closes [#106](https://github.com/jimeh/connectrpc-ruby/issues/106)
* **hyper:** adopt hyper 1.13.0, which drains its request channel at connection end ([#211](https://github.com/jimeh/connectrpc-ruby/issues/211)) ([453c90b](https://github.com/jimeh/connectrpc-ruby/commit/453c90b3a7770371cdd5981e7b1018064dcaadea))
* **hyper:** end calls stranded in hyper's queue or behind a dead pooled connection ([#210](https://github.com/jimeh/connectrpc-ruby/issues/210)) ([c4595ea](https://github.com/jimeh/connectrpc-ruby/commit/c4595ea001afd9625962bb9de2f1de2b3894fb48))
* **hyper:** report a TLS failure that ended the connection as a TLS error ([#207](https://github.com/jimeh/connectrpc-ruby/issues/207)) ([a194e9c](https://github.com/jimeh/connectrpc-ruby/commit/a194e9c332f9dd08f15482c73f4a7b332295dc9f))
* **hyper:** run reactor close waits off the reactor and worker pool, and gate Windows tests on x64 and arm64 ([#178](https://github.com/jimeh/connectrpc-ruby/issues/178)) ([4b96e8d](https://github.com/jimeh/connectrpc-ruby/commit/4b96e8da5e7b8da321ec08ae272f702533f3e591)), closes [#175](https://github.com/jimeh/connectrpc-ruby/issues/175) [#177](https://github.com/jimeh/connectrpc-ruby/issues/177)
* keep Async and Falcon accepting at capacity, on accept errors and on certificate expiry ([#133](https://github.com/jimeh/connectrpc-ruby/issues/133)) ([4a8080a](https://github.com/jimeh/connectrpc-ruby/commit/4a8080a0d2d16efbada8e4bf4a7d93b46cb825fa)), closes [#117](https://github.com/jimeh/connectrpc-ruby/issues/117)
* keep connectrpc gems out of RBS manifests for rbs collection users ([#121](https://github.com/jimeh/connectrpc-ruby/issues/121)) ([9caf3be](https://github.com/jimeh/connectrpc-ruby/commit/9caf3bed7027d0fa8b57bca8935941e01cfa25d9))
* let a graceful HTTP/2 drain finish post-delivery work after the peer leaves ([#146](https://github.com/jimeh/connectrpc-ruby/issues/146)) ([d914dbf](https://github.com/jimeh/connectrpc-ruby/commit/d914dbf7ac8a38b45c241a42d8b3e45b18324fcb))
* let a graceful HTTP/2 drain finish when a control frame write sees the peer leave first ([#151](https://github.com/jimeh/connectrpc-ruby/issues/151)) ([bd9ae72](https://github.com/jimeh/connectrpc-ruby/commit/bd9ae727d8a0194b25f1eb15152396bb25e25f9d))
* **otel:** keep client cancellation off server errors and honor the global propagator ([#130](https://github.com/jimeh/connectrpc-ruby/issues/130)) ([6df1027](https://github.com/jimeh/connectrpc-ruby/commit/6df1027673f88ac85bcdd55cc21ebc26f1af30dd))
* refuse HTTP/2 streams at HEADERS when host admission is full ([#144](https://github.com/jimeh/connectrpc-ruby/issues/144)) ([9e2dbfd](https://github.com/jimeh/connectrpc-ruby/commit/9e2dbfde88997de78d530c15bd790e706a31c528)), closes [#137](https://github.com/jimeh/connectrpc-ruby/issues/137)
* renew the HTTP/2 write watchdog while the peer keeps acknowledging data ([#150](https://github.com/jimeh/connectrpc-ruby/issues/150)) ([2a19f1a](https://github.com/jimeh/connectrpc-ruby/commit/2a19f1aeec91f01866cf0c1dddde9b8d1d23f3fe))
* retry connectrpc-hyper streams above a GOAWAY's last stream id ([#182](https://github.com/jimeh/connectrpc-ruby/issues/182)) ([2435153](https://github.com/jimeh/connectrpc-ruby/commit/2435153b1ff91fc24924392a8410bd985e7ae513))
* **sentry:** send one set of Sentry baggage on NetHTTP and match URL propagation targets ([#136](https://github.com/jimeh/connectrpc-ruby/issues/136)) ([80cb291](https://github.com/jimeh/connectrpc-ruby/commit/80cb291c02bdf272aab431568187bb4a398ccba0))
* stop concurrent HTTP/2 responses resetting when connection credit runs out ([#156](https://github.com/jimeh/connectrpc-ruby/issues/156)) ([823365c](https://github.com/jimeh/connectrpc-ruby/commit/823365c406ec9f2622d8a1b1b57eede9ba0e5c93))
* stop conformance telemetry deadlocking native server adapters on Ruby 4 ([#168](https://github.com/jimeh/connectrpc-ruby/issues/168)) ([d521b60](https://github.com/jimeh/connectrpc-ruby/commit/d521b6064215eb3a02e8e5ca528a5d7e90ccf07e))
* synchronize connectrpc-hyper specs on peer and dial barriers ([#179](https://github.com/jimeh/connectrpc-ruby/issues/179)) ([42fde41](https://github.com/jimeh/connectrpc-ruby/commit/42fde41938ba93512f5b863e768cac43c8c2c0e4)), closes [#177](https://github.com/jimeh/connectrpc-ruby/issues/177)
* write HTTP/2 control frames without yielding per frame on the Async and Falcon hosts ([#143](https://github.com/jimeh/connectrpc-ruby/issues/143)) ([014cdc3](https://github.com/jimeh/connectrpc-ruby/commit/014cdc34dc84443d6bd4b675fa0c1fc2ddf974ed))

## [0.2.1](https://github.com/jimeh/connectrpc-ruby/compare/v0.2.0...v0.2.1) (2026-11-17)


### Bug Fixes

* reset cancelled H2 uploads with CANCEL and pass host errors explicitly ([#96](https://github.com/jimeh/connectrpc-ruby/issues/96)) ([358e3e1](https://github.com/jimeh/connectrpc-ruby/commit/358e3e19ee527aa39c622691f6e178cb7a615009))

## [0.2.0](https://github.com/jimeh/connectrpc-ruby/compare/v0.1.2...v0.2.0) (2026-11-16)


### ⚠ BREAKING CHANGES

* TransportRequest#cancellation and StreamRequest#cancellation are now a read-only view instead of ConnectRPC::CallCancellation. The typed SPI (_Cancellation) is unchanged, but custom transports that called commit! or close on request.cancellation must stop; core completes the call.

### Features

* add Rails interceptor hook and document interceptor host coverage ([#95](https://github.com/jimeh/connectrpc-ruby/issues/95)) ([d41f5fb](https://github.com/jimeh/connectrpc-ruby/commit/d41f5fb0edbe67121c5531b8a8dfff614291e287))
* add typed streaming client and server interceptors ([#94](https://github.com/jimeh/connectrpc-ruby/issues/94)) ([31d5fa9](https://github.com/jimeh/connectrpc-ruby/commit/31d5fa957818b231c1a304931ee8343c68a99c79)), closes [#32](https://github.com/jimeh/connectrpc-ruby/issues/32)
* add typed unary client and server interceptors ([#89](https://github.com/jimeh/connectrpc-ruby/issues/89)) ([ca03d6e](https://github.com/jimeh/connectrpc-ruby/commit/ca03d6ecbc6c47903449860e1e83bab2b461ab8b))
* **async:** add HTTP/2 keepalive, ping enforcement and connection age limits ([#76](https://github.com/jimeh/connectrpc-ruby/issues/76)) ([1756faa](https://github.com/jimeh/connectrpc-ruby/commit/1756faa84f367cdbc2aba64e2a314094bae08eb6))
* **async:** fail require when upstream Async contracts change ([#88](https://github.com/jimeh/connectrpc-ruby/issues/88)) ([83b817e](https://github.com/jimeh/connectrpc-ruby/commit/83b817ee451b64746d23d9604a764ce304c39438))


### Bug Fixes

* preserve lifecycle request metadata and caller baggage ([#81](https://github.com/jimeh/connectrpc-ruby/issues/81)) ([54d55fb](https://github.com/jimeh/connectrpc-ruby/commit/54d55fb10f40766b063dbe5cb0ebefc98dccaa7c))
* **rails:** drop the rescued cause from normalized controller errors ([#87](https://github.com/jimeh/connectrpc-ruby/issues/87)) ([66a03a3](https://github.com/jimeh/connectrpc-ruby/commit/66a03a38722fb0ad883bad3d7972220f9c9df4eb))
* resolve audit generator, tooling and packaging findings L13-L16 ([#79](https://github.com/jimeh/connectrpc-ruby/issues/79)) ([915af39](https://github.com/jimeh/connectrpc-ruby/commit/915af39ea54cdc9788676ab351d903f8512446cb))
* resolve audit normalization and transport SPI findings L1-L3, L5 and L6 ([#84](https://github.com/jimeh/connectrpc-ruby/issues/84)) ([712aace](https://github.com/jimeh/connectrpc-ruby/commit/712aace9557bce5c8d1f3a32dbcc8d9c3182bec4))

## [0.1.2](https://github.com/jimeh/connectrpc-ruby/compare/v0.1.1...v0.1.2) (2026-11-16)


### Features

* add connectrpc-sentry native Sentry tracing package ([#74](https://github.com/jimeh/connectrpc-ruby/issues/74)) ([57d806a](https://github.com/jimeh/connectrpc-ruby/commit/57d806af4723bfee7feb2ba5e9e7c32951d83b26))
* add the standard gRPC health service ([#75](https://github.com/jimeh/connectrpc-ruby/issues/75)) ([af231c4](https://github.com/jimeh/connectrpc-ruby/commit/af231c4034784e3cb9cca3047fc7630a58b274b2))

## [0.1.1](https://github.com/jimeh/connectrpc-ruby/compare/v0.1.0...v0.1.1) (2026-11-16)


### Features

* add Prometheus and Yabeda metrics packages ([#66](https://github.com/jimeh/connectrpc-ruby/issues/66)) ([6928ef9](https://github.com/jimeh/connectrpc-ruby/commit/6928ef9edc113855b2e1e175c8fd195b4d396a24))
* **async:** add Connect server streaming and native gRPC to ThreadedTransport ([#67](https://github.com/jimeh/connectrpc-ruby/issues/67)) ([9b1d643](https://github.com/jimeh/connectrpc-ruby/commit/9b1d6433e945f9d620f6d328890b0c97f2e1ea1c))
* **async:** add ThreadedTransport for Connect unary from any thread ([#56](https://github.com/jimeh/connectrpc-ruby/issues/56)) ([1372528](https://github.com/jimeh/connectrpc-ruby/commit/1372528bed02077ef575df3dce60af298e67f213))
* **async:** replace draining GOAWAY connections and retry refused unary calls ([#63](https://github.com/jimeh/connectrpc-ruby/issues/63)) ([38ccfaf](https://github.com/jimeh/connectrpc-ruby/commit/38ccfaf5110d799421d21598d7fa64a04d66f876))


### Bug Fixes

* **async:** finish H2 stream output locally once retirement starts ([#60](https://github.com/jimeh/connectrpc-ruby/issues/60)) ([fc80614](https://github.com/jimeh/connectrpc-ruby/commit/fc806145483f1441c7f33d8d72bcb5807a6a9667))
* **async:** skip stream window updates during retirement and pin reset-stream frame completion ([#72](https://github.com/jimeh/connectrpc-ruby/issues/72)) ([8c2dd4b](https://github.com/jimeh/connectrpc-ruby/commit/8c2dd4b0a0990bf44203ddaf51303613b0b675a8))
* **grpc:** bound rejected-media drains and surplus unary requests ([#61](https://github.com/jimeh/connectrpc-ruby/issues/61)) ([544d320](https://github.com/jimeh/connectrpc-ruby/commit/544d32079c60d42db0161c5c04d3c8f8ff35300c))

## 0.1.0 (2026-11-15)


### ⚠ BREAKING CHANGES

* rename connectrpc-rails to connectrpc-on-rails ([#55](https://github.com/jimeh/connectrpc-ruby/issues/55))

### Features

* add Async HTTP/1.1 Connect streaming client ([#44](https://github.com/jimeh/connectrpc-ruby/issues/44)) ([1b4870e](https://github.com/jimeh/connectrpc-ruby/commit/1b4870ef2bb48957752e6077aeb5fe7968943b97))
* add bounded unary gzip compression ([#6](https://github.com/jimeh/connectrpc-ruby/issues/6)) ([158954f](https://github.com/jimeh/connectrpc-ruby/commit/158954fad475785f2ac21af66cb6353d814022f2))
* add native Connect streaming ([#20](https://github.com/jimeh/connectrpc-ruby/issues/20)) ([bbd14a7](https://github.com/jimeh/connectrpc-ruby/commit/bbd14a72322958f3b759b08166f26946d6cc030c))
* add native HTTP application, managed TLS and Falcon hosting ([#11](https://github.com/jimeh/connectrpc-ruby/issues/11)) ([25a50b0](https://github.com/jimeh/connectrpc-ruby/commit/25a50b07f726e284b357f6d708be10678b73660c))
* add optional Async HTTP/2 host and transport ([#7](https://github.com/jimeh/connectrpc-ruby/issues/7)) ([b43349c](https://github.com/jimeh/connectrpc-ruby/commit/b43349cd494106d5e3ae1dcc1ff39d760521575b))
* add optional in-process testing transport ([#10](https://github.com/jimeh/connectrpc-ruby/issues/10)) ([504eccd](https://github.com/jimeh/connectrpc-ruby/commit/504eccd8ebb99c0d0e78ae35bc7b5fd914160f04))
* add optional Rails controller integration ([#5](https://github.com/jimeh/connectrpc-ruby/issues/5)) ([38eb980](https://github.com/jimeh/connectrpc-ruby/commit/38eb980a9e388868f7b6f037910fda7e1ebdb994))
* add optional RBS signatures and service generation ([#12](https://github.com/jimeh/connectrpc-ruby/issues/12)) ([c268ea6](https://github.com/jimeh/connectrpc-ruby/commit/c268ea6b26e9e491b7aba0a3ae21a2da68096eec))
* add RPC lifecycle instrumentation and optional OpenTelemetry traces ([#13](https://github.com/jimeh/connectrpc-ruby/issues/13)) ([38fa460](https://github.com/jimeh/connectrpc-ruby/commit/38fa4603250aaa56fc75bb206aaae3da30cf5109))
* add runnable server and client examples ([#52](https://github.com/jimeh/connectrpc-ruby/issues/52)) ([0a85d32](https://github.com/jimeh/connectrpc-ruby/commit/0a85d32adf872ee8fd1fd044b44f140734bf118e))
* add typed Connect unary client and Rack server ([#2](https://github.com/jimeh/connectrpc-ruby/issues/2)) ([f34fe51](https://github.com/jimeh/connectrpc-ruby/commit/f34fe5131ef7c226248ebb4071993ea8fef0e99e))
* **async:** manage H2 client connections with shared attempts and backoff ([#54](https://github.com/jimeh/connectrpc-ruby/issues/54)) ([a64d44f](https://github.com/jimeh/connectrpc-ruby/commit/a64d44fb6765c6df16ade7340076eb4ae1487ac4))
* extract optional Rack middleware package ([#9](https://github.com/jimeh/connectrpc-ruby/issues/9)) ([88cdfe9](https://github.com/jimeh/connectrpc-ruby/commit/88cdfe9c3d0173e9622c8fef5417abe78a5395cb))
* generate unary Connect services and clients from protobuf ([#4](https://github.com/jimeh/connectrpc-ruby/issues/4)) ([f9be2d1](https://github.com/jimeh/connectrpc-ruby/commit/f9be2d17082d01a3819c38253bafb63e5b540f63))
* serve Connect HTTP/1.1 streaming with Falcon ([#41](https://github.com/jimeh/connectrpc-ruby/issues/41)) ([298ce60](https://github.com/jimeh/connectrpc-ruby/commit/298ce60f3546d77ddc4d9a419f9c6338d3e5f1c6))
* support browser clients with gRPC-Web ([#37](https://github.com/jimeh/connectrpc-ruby/issues/37)) ([4806f94](https://github.com/jimeh/connectrpc-ruby/commit/4806f94f872507e8c448a96f3663fe1815514d78))
* support explicit unary RPC cancellation ([#16](https://github.com/jimeh/connectrpc-ruby/issues/16)) ([35127f9](https://github.com/jimeh/connectrpc-ruby/commit/35127f93475d09e47481d4667f6d21b0ceece0fd))
* support native gRPC across all RPC shapes ([#25](https://github.com/jimeh/connectrpc-ruby/issues/25)) ([011fc99](https://github.com/jimeh/connectrpc-ruby/commit/011fc9994f6e8854e681c80654258e91d1111ea4))
* support safe Connect unary HTTP GET ([#15](https://github.com/jimeh/connectrpc-ruby/issues/15)) ([e3a3262](https://github.com/jimeh/connectrpc-ruby/commit/e3a3262122b84e1b641b1a544025718693e35bc9))
* type supported public APIs and check core implementation ([#14](https://github.com/jimeh/connectrpc-ruby/issues/14)) ([2551f4f](https://github.com/jimeh/connectrpc-ruby/commit/2551f4fe13460aa9f0dfcb82449f36aef1b06641))


### Bug Fixes

* account for cancellation across conformance call stages ([#17](https://github.com/jimeh/connectrpc-ruby/issues/17)) ([9ace45b](https://github.com/jimeh/connectrpc-ruby/commit/9ace45bed026221b2c7ad9fc37ffb9b6c1cb6ab0))
* bound native HTTP/2 ingress by consumption ([#19](https://github.com/jimeh/connectrpc-ruby/issues/19)) ([d361a91](https://github.com/jimeh/connectrpc-ruby/commit/d361a91225d7aa936c35c76b3d68b9bce349cc69))
* canonicalize gem archive input permissions ([#40](https://github.com/jimeh/connectrpc-ruby/issues/40)) ([1fa07b1](https://github.com/jimeh/connectrpc-ruby/commit/1fa07b1dd2455e641e77514ea4c3eff5e038466a))
* defer gRPC-Web HTTP/1 rejection heads until input cleanup ([#42](https://github.com/jimeh/connectrpc-ruby/issues/42)) ([a5dafbc](https://github.com/jimeh/connectrpc-ruby/commit/a5dafbce217f685ac26f45971e1033e68b0835e7))
* disable Falcon fallback caching by default ([#47](https://github.com/jimeh/connectrpc-ruby/issues/47)) ([073f95a](https://github.com/jimeh/connectrpc-ruby/commit/073f95ad4460464e490c6c816790d748dec96e31))
* join shared resource retirement before completion ([#49](https://github.com/jimeh/connectrpc-ruby/issues/49)) ([2d08080](https://github.com/jimeh/connectrpc-ruby/commit/2d08080274c72653b4f6ca7326619e7417fb7ef8))
* preserve gRPC-Web HTTP/1 rejection delivery ([#38](https://github.com/jimeh/connectrpc-ruby/issues/38)) ([143040b](https://github.com/jimeh/connectrpc-ruby/commit/143040b488866c35c5ac1f85d813b300c64a578a))
* preserve lifecycle ownership across Ruby unwinds ([#39](https://github.com/jimeh/connectrpc-ruby/issues/39)) ([3d34adb](https://github.com/jimeh/connectrpc-ruby/commit/3d34adbbb4b48ee92d33efce2c2453802f25cdca))
* recover transient Async Host accept failures ([#50](https://github.com/jimeh/connectrpc-ruby/issues/50)) ([95ecf9f](https://github.com/jimeh/connectrpc-ruby/commit/95ecf9ffb4fd750f7d73caa84c7eb3f0bb79a4d3))
* unwind observer tokens after escaping detach callbacks ([#48](https://github.com/jimeh/connectrpc-ruby/issues/48)) ([63b70f4](https://github.com/jimeh/connectrpc-ruby/commit/63b70f4319198151084b61551cbf032df88d9da2))


### Performance Improvements

* reduce RBS CI startup and dependency setup ([#18](https://github.com/jimeh/connectrpc-ruby/issues/18)) ([819824e](https://github.com/jimeh/connectrpc-ruby/commit/819824ec7dcc90431dd704a0dd287c78f50ad5b3))


### Code Refactoring

* rename connectrpc-rails to connectrpc-on-rails ([#55](https://github.com/jimeh/connectrpc-ruby/issues/55)) ([de07050](https://github.com/jimeh/connectrpc-ruby/commit/de0705046b414ee45965ed96a5efa763550c02ec))

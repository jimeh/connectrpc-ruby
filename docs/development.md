# Development

## Setup

Use [Mise](https://mise.jdx.dev/) >= 2026.9.14. CI pins 2026.10.19.
Install the [Ruby source-build prerequisites](https://github.com/rbenv/ruby-build/wiki#suggested-build-environment)
for your OS first; setup does not change system packages or global tool config.
Network access is required on first setup.

```sh
mise run setup
mise exec -- ruby --version
mise exec -- bundle --version
```

`mise.toml` pins CRuby 3.4.12 and 4.0.9, actionlint, and zizmor. Both Rubies
compile from upstream source. Local setup installs both, with 3.4.12 first on
PATH. CI uses official prebuilt runtimes instead; see
[CI](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/ci.md). Run a
targeted local check on the other version with:

```sh
MISE_RUBY_VERSION=4.0.9 mise run test
```

The source-build installer is pinned to [ruby-build v20261023](https://github.com/rbenv/ruby-build/releases/tag/v20261023)
by commit in `ruby.ruby_build_repo`. Review its release age and commit alongside
Ruby updates. Compilation uses the host's compiler and system libraries, so
these locks do not promise bit-identical Ruby binaries across machines.

Setup installs only the declared project tools, then Bundler 4.0.23 into the
active Ruby, then the root bundle into ignored `vendor/bundle/`. This project
ships gems, so no development lock is committed: the first setup resolves the
newest versions the Gemfile and gemspecs allow (subject to the cooldown below)
and writes an ignored local `Gemfile.lock`. Later setups reuse that local lock.
Root Bundler user state is scoped to `vendor/bundler/`; optional bundles set
their own user directories and ignored locks.
Re-running setup is safe. Bundler config files are ignored so user-level
settings cannot silently change the bundle location or resolution behavior.
`mise.lock` currently locks Linux x64 downloads and checksums, including both
Ruby source archives. Add and review locks for other development platforms
with `mise lock --platform <platform>` before installing there.

## Commands and evidence

`mise tasks` is the command index. Ruby operations use Rake where useful;
Mise owns setup ordering and verification composition.

| Command | Purpose |
| --- | --- |
| `mise run setup` | Install locked tools, pinned Bundler and the root bundle. |
| `mise run format` | Apply RuboCop Layout fixes. |
| `mise run format:check` | Check Layout without writing. |
| `mise run lint` | Run remaining RuboCop cops. |
| `mise run syntax` | Parse maintained library, specs, scripts, gemspec, Gemfile, Rakefile. |
| `mise run test -- spec/connectrpc_spec.rb` | Run focused RSpec examples; accepts `file:line` and RSpec options. |
| `mise run test` | Run all specs and generate coverage. |
| `mise run fuzz` | Run only the seeded [property tests](#property-tests); accepts spec paths and RSpec options. |
| `mise run fuzz:campaign` | Run the non-gating [fuzz campaign](#fuzz-campaign): every property test with a random recorded seed and 100 times the case count, supervised, without coverage. |
| `mise run lint:workflows` | Run actionlint and offline zizmor. |
| `mise run bench -- --list` | List the non-gating [benchmark](#benchmarks) matrix; `mise run bench -- GROUP` measures one group. |
| `mise run ci:scope -- BASE HEAD` | Print the CI jobs and lowest-allowed leaves a commit range selects, with each file's class; see [scoped jobs](ci.md#scoped-jobs). In CI it reads the event range instead. |
| `mise run ci:result` | CI only: decide the aggregate `CI result` check from `NEEDS` and the run's job list. |
| `mise run ci:alert` | Open, comment on or close the alert issue of the scheduled workflow that ran `RUN_ID`, matching its newest scheduled run; `ALERT_DRY_RUN=1` previews. See [scheduled run alerts](ci.md#scheduled-run-alerts). |
| `mise run check:static` | Run format, lint, and workflow checks once. |
| `mise run check` | Run static checks and Ruby syntax checks. |
| `mise run build` | Build `pkg/connectrpc-<version>.gem`. |
| `mise run check:package` | Build, install, and require the gem in isolation. |
| `mise run setup:generation` | Install task-local protoc 36.2 and development-only Buf 1.75.0. |
| `mise run generation:build` | Regenerate checked-in official messages and service glue using protoc; verify actual Buf glue parity/runtime. |
| `mise run generation:check` | Regenerate into temp trees, compare fixture bytes/glue parity, exercise both protoc and Buf output. |
| `mise run example:generated` | Compile the greeting proto and run its generated localhost client/handlers in both codecs. |
| `mise run example` | Run a typed ephemeral localhost Rack/NetHTTP example in both codecs. |
| `mise run example:server -- NAME [--mtls]` | Serve a [runnable example](../examples/README.md) server until Ctrl-C; `PORT` overrides 8080. `--mtls` (Async, Falcon) requires client certificates. |
| `mise run example:client -- NAME [RPC [ARGS...]]` | Call the running example server; `--list` prints servers, clients, RPCs and options. |
| `mise run example:push -- NAME [ARGS...]` | Run a [push example](../examples/README.md#push-to-a-fleet): `hub` with `appliance ID [URL]`, or `direct-appliance` with `direct MESSAGE URL...`. |
| `mise run example:verify` | Run every supported example pairing, the push examples and representative refusals on ephemeral ports. |
| `mise run fixture:build` | Rebuild the shared descriptor fixture from its explicit Ruby schema builder. |
| `mise run fixture:check` | Compare the checked-in descriptor bytes to the builder. |
| `mise run setup:interop` | Install task-local Go 1.27.3 and download checksum-locked modules. |
| `mise run test:interop` | Run the Go-to-Go reference baseline and both cross-language directions/codecs, 18 original identity cases, the generated path, then 40 separate gzip cases. |
| `mise run setup:conformance` | Install task-local official runner 1.0.6 and protoc 36.2 with locked checksums. |
| `mise run conformance:build` | Generate descriptors from unchanged official schemas using protoc. |
| `mise run conformance:check` | Verify schema hashes and byte-for-byte descriptor regeneration. |
| `mise run test:conformance` | Run the declared identity and gzip client/server profiles with strict accounting; see the [conformance guide](../conformance/README.md). |
| `mise run verify` | Run core checks, specs, packages, generation, Go interop, official conformance, the selected Rails lane and the independent HTTP/2 and Falcon backends. |

Every entry point installs missing prerequisites through the same task graph.
During Ruby iteration, use focused tests and relevant static checks. Run
`check` for fast static feedback and `verify` for package/tooling changes and
final implementation handoff. Run `mise run verify` and then `mise run rack:verify`
for final handoff; moved middleware specs have their own canonical gate.
[CI](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/ci.md) splits the same
canonical component tasks into nine core, two Rails, four optional HTTP/2,
two optional Rack, two optional testing, two optional RBS and four optional Falcon
checks, plus the optional OTel, metrics, health, Sentry and hyper leaves, with syntax, specs, package isolation,
interop and official conformance on both Rubies. A `CI scope` job runs only the
checks a change can affect, and the single `CI result` check fails unless every
selected check passed. Hosted clean-environment and
matrix results remain CI evidence; a local pass cannot establish them.

Markdown is maintained manually: check relative links, commands, and fenced
examples when changing prose. There is no automatic Markdown formatter or
Node toolchain. Mise parses TOML, while actionlint and zizmor check workflows.
Docs-only edits do not require a test rerun unless an example changes behavior;
packaged-doc changes can be checked with `check:package`.

### Official conformance

[The conformance harness](../conformance/README.md) documents exact pins,
provenance, supported axes, lifecycle, named selectors and result artifacts.
`test:conformance` accepts an optional `client` or `server` direction and then
one exact case name from `conformance/cases.json` for troubleshooting. CI runs
every configured case in both directions on both pinned Rubies; `verify` runs
both directions on the active Ruby.
The 18-case independent Go identity fixture and generated baseline stay separate.
Focused tasks are `test:interop:identity`, `test:interop:gzip`,
`test:conformance:identity` and `test:conformance:gzip`. Exact conformance selectors
automatically choose their inventory; explicit profile tasks keep runs bounded.

Identity requires 96 actual client and 90 server passes, including two exact
GET names per direction. The disjoint gzip profile requires 88 client and 82
server passes, for 184/172 in total. There are no expected-failure manifests or
waivers. All four caller-cancellation cases use the original 5 ms timer armed
before the blocking call, the original 200 ms response request, and no deadline.
Their causal ledger distinguishes positively observed cancellation before
transport, during setup and during exchange using closed call/transport scope
counts, source transition and the actual library canceled/nil-cause result.
Missing dispatch alone cannot establish an early cancellation. A separately
proved `response_observed` branch allows explicit cancellation before Client's
terminal commit after a complete transport response, without claiming Client
validated/decoded it or interrupted its socket. Completed writes
retain actual byte/body/name/no-timeout checks; interrupted writes leave byte
delivery unknown. Dedicated synchronized real-wire tests prove request progress,
interruption/retirement and cleanup separately from the official timer scenario.
Lifecycle close-call telemetry leaves interruption causality unknown because
NetHTTP can independently close the socket; it still requires observed closure
and retirement for attached sockets.
Never gate/restart the official timer after wire progress.
Actual wire coding, byte counts, lengths and digests remain independently
checked. Ordinary reference error responses may use identity for gzip requests.
Timeouts, duplicate metadata and remote canceled errors must also pass normally.
Raw runner logs, JSON telemetry and strict JSON summaries are preserved under
ignored `vendor/conformance/results/`. An accounting mismatch fails even if
the official runner exits successfully. This evidence is distinct from full
conformance or unsupported configuration-space totals.

### Coverage

SimpleCov 1.3.2 starts in `spec/spec_helper.rb` before loading the library.
All `lib/**/*.rb` files, including unloaded files, are in scope; specs and
tooling are outside that scope. The test command prints line and branch
summaries and writes an ignored local HTML report to `coverage/index.html`.
Reports describe the current run, without merging prior focused runs. There is
no coverage threshold, upload, external service, or artifact job. A skeleton
with no branches may report zero total branches; its high line percentage
proves no protocol behavior. Coverage is regression evidence, not interoperability or production-readiness
proof. The separate Go peer tests establish the advertised unary subset.

### Property tests

`spec/fuzz_*_spec.rb` holds seeded property tests for the envelope reader, for
terminal and end-of-input handling, for the gRPC-Web request reader and
response, for gzip decoding, its callers and its deadline reporting, for
NetHTTP's [CONNECT reply reader](#connect-head-properties), for the Connect GET
query, for header fields and for Connect JSON error objects, specified in the
[fuzzing plan](plans/fuzzing.md). Each property compares the code with a model
in `spec/support/fuzz/` that is not the code under test, over generated
inputs, chunkings, limits, peer terminals, base64 flush groups, Web handlers,
gzip members and proxy replies. The runner, generators and shrinker live in
`spec/support/fuzz.rb`; the specs load it with `require_relative` and are
tagged `:fuzz`. No gem is involved. Loading `spec/support/fuzz/gzip_model.rb`
prepends recorders to `Zlib::Inflate#inflate` for its outputs and native
errors. They only record while a gzip case sets their fiber-local logs, so
other specs see the native behaviour.

The properties are part of `mise run test`, so `specs` runs them on both Rubies
with the fixed default seed. Case counts are sized so they add about 14
seconds to `mise run test` on Ruby 3.4 and 15 on Ruby 4.0 locally, at the
plan's 15-second budget per lane. `mise run fuzz` runs
only the `:fuzz` examples, by default every `spec/fuzz_*_spec.rb`; pass spec
paths or RSpec options after `--`. Its coverage report covers only those specs.

| Variable | Default | Meaning |
| --- | --- | --- |
| `CONNECTRPC_FUZZ_SEED` | 20261210 | Run seed. Each property derives its own seed from it and the property name, so adding a property leaves the others' cases unchanged. |
| `CONNECTRPC_FUZZ_CASES` | 1 | Multiplier for every property's generated case count, such as `0.1` or `20`. |
| `CONNECTRPC_FUZZ_ONLY` | all | Comma-separated property names to run; the others are skipped and listed as skipped in the summary. |
| `CONNECTRPC_FUZZ_CASE` | none | Run only this generated case index of each selected property, without the corpus. |
| `CONNECTRPC_FUZZ_REPLAY` | none | Run only the cases in this JSON lines file, such as a failure file, instead of the corpus and generated cases. The run fails when it replays no row, when a row names no property the loaded specs declare, or when a property that ran skipped one of its rows. |
| `CONNECTRPC_FUZZ_LOG` | none | Append one line per case (property, case label, case digest) to this file. Two runs with the same seed log the same lines per property; RSpec's random example order interleaves properties differently unless `--seed` is also fixed. |

Each run first replays the property's corpus cases, then its generated cases,
and prints a per-property summary: corpus cases, pending cases, generated
cases, generated cases discarded because the model could not decide them, and
properties skipped by `CONNECTRPC_FUZZ_ONLY`. A property also fails when it
executes fewer than half its planned generated cases, when a corpus row names
no property its target declares, or when its generator misses its coverage
floor for the outcome class it targets. A generated failure is minimized over the
input bytes and then the read chunking, with a 30-second cap; a hang or a read
budget violation is reported unshrunk. The failure
message shows the property, seed, case, configuration, original and minimized
input in hex, the expected and observed outcomes and two replay commands, for
example:

```sh
CONNECTRPC_FUZZ_SEED=20261210 CONNECTRPC_FUZZ_ONLY=envelope.fragmentation CONNECTRPC_FUZZ_CASE=33 mise run fuzz -- spec/fuzz_envelope_spec.rb
CONNECTRPC_FUZZ_REPLAY=vendor/fuzz/failures/envelope/envelope.fragmentation-20261210-33.jsonl CONNECTRPC_FUZZ_ONLY=envelope.fragmentation mise run fuzz -- spec/fuzz_envelope_spec.rb
```

The failure file under `vendor/fuzz/failures/<target>/` (the report's
`failures/<target>/` in a [campaign](#fuzz-campaign)) holds the minimized
and original cases in corpus form, plus their observed outcomes. Each case
runs in a thread under a 5-second deadline. A case that does not finish writes
its failure file, is killed and fails without shrinking; if its thread
survives the kill, the process aborts. A shrink attempt that hangs ends
shrinking and is kept in the failure file as a separate case. Scripted inputs
also fail a case that keeps reading after end of input.

The corpus lives in `spec/fixtures/fuzz/<target>.jsonl`, one JSON object per
line: `property`, `config`, `input` (hex), `chunks` (read caps; empty for one
read, and the last cap repeats), `outcome`, `note` (what it guards and the
source of the expectation), `found` and optionally `pending`. To promote a
failure, copy its minimized line from the failure file, drop `observed`, check
the `outcome` against the cited source rather than the code, write the `note`
and keep the case after the fix. Remove a case only when the behaviour it pins
changes deliberately, and say why in the PR.

A `pending` marker keeps an unfixed finding without failing the run:
`{"issue": N, "outcome": OBSERVED}`, where `outcome` is the current wrong
outcome, compared by plain equality, and an optional `"predicate"` names one
of the property's `predicates`. The case must reproduce `outcome` exactly; passing or failing in
any other way fails the run, so a fix that leaves the marker behind is
caught. A generated case counts as pending only when it matches the predicate
and reproduces the same outcome; any other failure inside the predicate fails.

### CONNECT head properties

Three readers parse the reply to an HTTP CONNECT: core NetHTTP, the Async
package's `ProxyTunnel` and connectrpc-hyper's `proxy::tunnel`. Each has its own
property against the head model in `spec/support/fuzz/connect_head.rb`:
`connect_head.net_http` in `spec/fuzz_connect_head_spec.rb`,
`connect_head.async` in the [Async property tests](#async-property-tests) and
`connect_head.hyper` in the [hyper property tests](#hyper-property-tests). All
three read `spec/fixtures/fuzz/connect_head.jsonl`. Each row names one reader's
property, and a run accepts rows for the other readers without running them.

A case's `config` holds the mode (`strict` for a TLS origin, `h2c` for a
cleartext HTTP/2 one, which NetHTTP never tunnels to), the origin's host and
port, whether the proxy URL carries credentials, a write schedule (`writes`)
and the head cap (`max_head`), which is 10 MiB or a smaller value swapped in for
the case. `chunks` is the arrival schedule. A positive entry delivers the next
that many bytes as one piece, and `0` makes the next read or peek wait once.
After the list, the last positive entry repeats, and an empty list delivers the
whole input at once. `writes` caps successive request writes the same way.
Each read or peek returns the front piece clipped to the reader's window, at
most 16 KiB or the room left under the cap. NetHTTP's read takes the whole
clipped piece; Async and hyper peek, then consume only through the head's end.

The `outcome` is the reader's result (`ok`, `auth`, `refused` or `failed`) and
the number of bytes it consumed. Every case also checks that the reader wrote
exactly the CONNECT request the model expects. A second read at end of input,
more reads or peeks than the input has bytes (plus a small slack), a wait
the schedule did not ask for, or a read or write retried after a would-block
result without waiting first fails the case. hyper's failures must also carry
their kind's fixed message, so no proxy bytes reach the error. The model follows D3 item 9 of the
[fuzzing plan](plans/fuzzing.md), including the recorded bare-CR divergence:
hyper strips a bare CR left at the end of a status-only head, and the Ruby
readers reject it. [RFC 9112 section 2.2](https://www.rfc-editor.org/rfc/rfc9112.html#section-2.2)
lets a recipient treat a bare CR as invalid or replace it with SP, which
classifies these heads as hyper does. The Async property also runs NetHTTP's reader on every strict
case and fails when the two results differ. The core spec checks that every
corpus case has a row for each reader that supports its mode, with the model's
result.

### Fuzz campaign

`mise run fuzz:campaign` runs every `spec/fuzz_*_spec.rb` property with a
random seed and a much larger case count. It is non-gating and belongs to no
`test` or `verify` task; [`fuzz.yml`](../.github/workflows/fuzz.yml) runs it
nightly (see [CI](ci.md#fuzz-campaign)). Extra task arguments go to RSpec, and
the `CONNECTRPC_FUZZ_*` variables above apply, for example
`CONNECTRPC_FUZZ_ONLY=envelope.direction mise run fuzz:campaign`.

[`scripts/fuzz_campaign.rb`](../scripts/fuzz_campaign.rb) is the supervisor. It
starts RSpec in its own process group with
`spec/support/fuzz/campaign.rspec`, which replaces `.rspec`: its pattern
matches only the fuzz spec files and it loads
`spec/support/fuzz/campaign.rb` instead of `spec_helper`, so SimpleCov never
starts and the campaign is not coverage evidence. The helper checks at the
start and at the end that neither `spec_helper` nor SimpleCov is loaded, and
the run fails if either is, or if the suite never records its end.

A worker that exits 0 must also have run a property. Before any case runs, the
helper records the declared properties, their spec files and the run's
filters, and it fails at once when `CONNECTRPC_FUZZ_ONLY` names a property no
spec declares. A property counts as run only when it executed a case, so a
hook that skips every example does not pass. The run then fails when no
property ran and, when it has no RSpec arguments and no
`CONNECTRPC_FUZZ_ONLY`, `_CASE` or `_REPLAY`, when a declared property did not
run. A property recorded as `failed` or `aborted` fails the run whatever the
worker's exit status, for example under `--failure-exit-code 0`. The summary
lists these problems. A property whose example ends with an exception RSpec
does not rescue, such as the `SystemExit` from a case thread that survived its
kill, is recorded as `aborted`.

The runner appends a start record before every case and shrink attempt and a
finish record after it, whatever the outcome, to the report's
`progress.jsonl`; the start comes before the case is generated. The finish
record carries the case's final disposition: `pass`, `fail`, `pending`,
`discarded`, `hang` or `error`. A failing case finishes before it is shrunk,
and each shrink attempt has its own pair with its attempt number. A hung case
or shrink attempt stays open until its failure file is written, then finishes
as `hang` before its thread is joined. If the failure file or the finish record
of a hung case or shrink attempt cannot be written, the thread is still
stopped, the record finishes as `error` if it can, and the first write error
propagates; a thread that survives its kill still aborts the run. When a case
has started without finishing within the stall deadline, which must exceed
the in-process 5-second case deadline plus its 2-second kill bound, the
supervisor kills the process group, for example a worker stuck in native code
or stopped with `SIGSTOP`. At the run deadline it kills the group whatever the
worker is doing, before reading further records; a read already under way
when the deadline passes finishes first. An exit counts, passed or failed,
only when the supervisor observed it before the deadline; any later exit
reports the deadline.
The report then names the case, with its seed, case index and replay command:
as stalled (the case open when the supervisor decided to kill), as incomplete
(the case open when the deadline's kill landed), or, when the worker exited
non-zero on its own with a case open, for example after a segfault or the OOM
killer, as running when the worker crashed. A deadline in setup or between
cases names no case. A forced kill keeps the case's identity and seed, not a
backtrace or a minimized input. Failures, hangs, crashes, a stall and either
deadline exit non-zero.

The replay command for an interrupted case passes the property's spec file,
with paths shell-escaped.
For a generated case it sets the seed, `CONNECTRPC_FUZZ_ONLY` and
`CONNECTRPC_FUZZ_CASE`; for a corpus case it sets `CONNECTRPC_FUZZ_ONLY` and,
when the run read a `CONNECTRPC_FUZZ_REPLAY` file, that file.

| Variable | Default | Meaning |
| --- | --- | --- |
| `CONNECTRPC_FUZZ_SEED` | random | Run seed; always recorded |
| `CONNECTRPC_FUZZ_CASES` | 100 | Case count multiplier, about 1,230,000 generated cases per run |
| `CONNECTRPC_FUZZ_DEADLINE` | 1200 | Run deadline in seconds |
| `CONNECTRPC_FUZZ_STALL` | 30 | Seconds a started case may run without finishing; must exceed 7 |

The supervisor rejects a case multiplier or run deadline that is not a positive
number, and a stall deadline of 7 seconds or less, then exits non-zero without
starting a worker.

On a local Linux x86-64 machine, clean default runs took 859 seconds on Ruby
3.4.12 and 731 seconds on Ruby 4.0.9, under three quarters of the run deadline;
`web.output` and `connect_head.net_http` together take about a quarter of that,
and the GET query, header and JSON targets about a fifth. The margin covers
slower CI runners and the 30-second shrink cap of each failing property.

The report goes to `vendor/fuzz/campaign/<Ruby>/` and the next run on that
Ruby replaces it, so copy it aside first to keep it:

- `campaign.jsonl`: the environment (Ruby, zlib, seed, case multiplier,
  filters, declared properties and their spec files), the coverage checks, one
  record per property with its status, its corpus, pending, generated,
  discarded and targeted counts, its coverage floor, elapsed time and a
  histogram of how its passing generated cases ended, and the supervisor's
  record with the result, exit status or signal, elapsed time, settings, any
  problems and any interrupted case;
- `progress.jsonl`: the start and finish records;
- `failures/<target>/`: failure files, in the corpus format above;
- `output.log`: the RSpec output, which the supervisor also prints. A closed,
  slow or unencodable console loses output only on the console, never in the
  log or by blocking the worker, and the supervisor prints a kill's warning
  after the report is written;
- `summary.md`: the result, the reproduce command, any problems, the
  interrupted case and a table of the properties, rendered from the JSON lines
  also after a kill.

Reproduce a run with its seed and multiplier, such as
`CONNECTRPC_FUZZ_SEED=651542448 CONNECTRPC_FUZZ_CASES=100 mise run fuzz:campaign`,
or replay one case with the command the summary or failure message prints.
`spec/campaign_supervisor_spec.rb` drives the supervisor with scripted workers
through a pass, a stopped worker, a stalled shrink attempt, a crash, records
that change between a stall decision and the kill, exits after the deadline,
deadlines during a case, in setup and between cases, a closed or full
console, runs missing properties or with failed, aborted or caseless property
records, replay escaping and the settings checks. It runs the real worker on
two selections that run no property and on probe properties that fail under
`--failure-exit-code 0` or abort. `spec/campaign_progress_spec.rb` drives
`Fuzz::Runner` with a probe property and checks the progress records, their
dispositions and the order of a hang's writes, finish and stop.

### Package isolation

Canonical builders share `scripts/package_build.rb`. It loads each gem's exact
manifest and metadata in its owning source directory, then builds from a private
temporary copy with executable files set to `0755` and ordinary files to `0644`.
Checkout permissions and bytes remain unchanged, and each package lane builds
its own archives in its existing output directory. `spec/package_build_spec.rb`
checks real archive headers, complete file bytes, manifests and metadata under
umasks `002` and `022` using group-writable fixture inputs.
Gemspec manifests resolve from the gemspec's own directory, so loading one does
not depend on the working directory. RubyGems still reads payload files relative
to its own working directory, so run a direct `gem build` from the owning
directory, for example `gem -C gems/connectrpc-async build connectrpc-async.gemspec`.

`check:package` asserts an explicit reviewed package manifest, zero runtime
dependencies, MIT metadata and complete license bytes, and the push host. It runs `gem install --norc --local`
from a separate temporary working directory inside `Bundler.with_unbundled_env`,
with fresh `GEM_HOME`/`GEM_PATH` and cleared Ruby/Bundler options. It verifies
core require without Google/Rack, an ordinary missing `connectrpc/rack` file
error, and useful missing Google/generator dependency errors.
It independently builds the optional Rack archive under `vendor/package/rack`,
stages it and only the required runtime archives in the external cwd, and uses
normal offline dependency resolution. It installs the cached, bundle-resolved optional
artifacts, including native
`bigdecimal`, Google protobuf and its `rake` dependency, Rack, rackup and
WEBrick. The installed gem performs real typed Rack/NetHTTP calls with both
binary and JSON scalar-wrapper payloads with identity and gzip, including errors. The helper scripts are copied to the
external cwd; library code loads exclusively from the fresh installed gem.
The installed executable first proves missing Google fails helpfully with empty
stdout. The task retains its task-local compiler activation, and the check
requires `protoc --version` to report `libprotoc 36.2`. Missing executables and
failed commands report the command and failure status. After the optional
artifacts are installed, actual protoc invokes only
`GEM_HOME/bin/protoc-gen-connectrpc-ruby` outside the checkout with cleared
Ruby/Bundler source paths. The generated tree performs typed success/error,
metadata/trailers, nested imported types and presence calls in both codecs.
Google package and explicit Ruby package fixtures import ordinary WKTs, assert
exact official message-class identity and perform typed calls in both codecs.
The check does not install the development JSON gem: it exercises the Ruby
default JSON and Net::HTTP gems. All installs are offline and temporary files
are removed. Nothing is published.

Core ships no `lib/connectrpc/rack.rb`. Core `sig/`, the explicitly selected
`rbs/google_protobuf_4_36/` bridge, remaining `lib/**/*.rb`,
`exe/protoc-gen-connectrpc-ruby`, `LICENSE`, `README.md`, and the
design/development/[RBS guide](rbs.md) documents ship. The executable metadata and packaged execute
bits are checked; syntax and RuboCop include the extensionless executable.
The optional Rack, Rails, Async, testing and Falcon packages carry byte-identical copies of the root
`LICENSE`; their package checks verify both the copies and archived notices.
Keep these copies in sync when updating the canonical notice.
The exact manifest in `scripts/check_package.rb` must be deliberately updated
when library files are added. Specs, fixtures, examples, peer code, tooling,
coverage and installed development dependencies do not ship.

### Generator provenance and tools

Ordinary Specs load unique checked-in official outputs without installing
protoc, Buf, Go or the conformance runner. `spec/fixtures/generation/proto/`
owns unique schemas; `ruby/` contains protoc 36.2 message output and this
plugin's glue. `echo/` contains official outputs for the existing shared
`echo.proto`; these run in a separate process to avoid duplicate descriptor-pool
registration with `EchoExample`. Never hand-edit generated files.

`generation:check` regenerates messages/glue with protoc 36.2 and runs real Buf
1.75.0 local plugins, including the official protoc Ruby builtin. Service glue
must be byte-identical between compilers. Their official message descriptor bytes
can differ, so each output tree is independently loaded and exercised. Compiler
version, comments and source-code info do not affect glue. Official `_pb.rb`
files alone are excluded from RuboCop; glue remains checked, with scoped naming
and named-forwarding exceptions for the specified generated API.

Mise locks Buf's Linux x64 archive SHA256
`7168a06e29bd5eb8d1530848f242264f7a86b9b8af3b2e811570fbea0c929a30`,
verified against upstream [sha256.txt](https://github.com/bufbuild/buf/releases/download/v1.75.0/sha256.txt).
The stable [release API](https://api.github.com/repos/bufbuild/buf/releases/tags/v1.75.0)
reports publication on 2026-10-22T01:02:29Z, over seven days before the
2026-11-02 audit. Existing protoc and all other pins remain unchanged. Buf is
development-only and uses ignored `vendor/buf/cache`, never global config/cache.
Package CI installs both tools; Interop consumes checked-in output and needs
neither compiler. `example:generated` generates temporary greeting output and
cleans it up after observable localhost shutdown.

### Independent interoperability and fixture provenance

`test:interop` builds a reference peer with Go 1.27.3,
`connectrpc.com/connect` v1.21.1 and `google.golang.org/protobuf` v1.36.12.
Go is task-local, with its Linux x64 download checksum in `mise.lock`;
ordinary setup/focused Ruby checks do not need it. `GOTOOLCHAIN=local`,
`GOWORK=off`, `GOFLAGS=-mod=readonly` and checked-in `go.sum` prevent implicit
toolchain/module updates. Go's module/build caches are project-local under
ignored `vendor/interop/`. Setup downloads the pinned modules; tests run
`go mod verify` and a readonly build.

The 18 fixture cases are success, deliberate error/details/metadata, and a
request limit, for both codecs across Go-to-Go, Ruby-to-Go and Go-to-Ruby.
They use the actual connect-go Client and Handler with dynamic message
initialization. The Go-to-Go baseline runs while the existing Go host is alive,
using the same client scenarios and configured limits as Go-to-Ruby. Twelve
cases establish cross-language interoperability; six validate the reference
baseline. Success compares typed messages semantically, covering optional
presence, int64, enum, timestamp and bytes. The Go baseline asserts separate raw
request/response metadata, trailers and error metadata. Go-to-Ruby keeps exact
WEBrick coalescing expectations for those known fixture fields. Raw repeated Go
response values remain separate at NetHTTP. NetHTTP joins outgoing request
arrays with comma+space, and the WEBrick host also coalesces incoming and
response values. Assertions preserve those observed semantics without splitting
arbitrary comma-containing values. The separate generated process adds Ruby->Go
success/error calls and reuses
the Go client's six existing success/error/limit scenarios against generated
Ruby handler registration. Both codecs execute, retaining the original 18-case
fixture result unchanged. This is not the Connect conformance suite.

`spec/fixtures/echo.proto` documents the schema. `scripts/build_fixture.rb`
explicitly builds a matching `FileDescriptorProto`; it is not protoc output or
a protobuf parser. The checked-in `echo.bin` is the single descriptor used by
both peers. `fixture:check` compares it byte-for-byte with a rebuilt descriptor,
Ruby mapping specs exercise its types, and Go reflection checks presence,
int64, enum and timestamp fields. If changing the schema, update both the
`.proto` and builder and regenerate the bytes with `fixture:build`.

Localhost tests/examples use port 0 and bounded readiness/shutdown signals.
Socket lifecycle tests establish request progress, then exercise stalled body,
aggregate response-header trickle and blocked outbound writes. Header-trickle
pacing measures real elapsed network behavior, not readiness. The Ruby 3.4
stdlib may lazily retain its process-wide Timeout service thread; tests exclude
that named service from call-owned worker checks. ConnectRPC watchdogs and
peer/host workers must all stop, and sockets must close.
Pre-dispatch race tests use a controlled monotonic clock and peer-observed EOF
before resuming dispatch, then check for queued replacement connections after
the call completes. Wire timeout assertions consume budget during preparation
and connection. Huge finite budgets exercise real localhost I/O, with capped
native waits and an unchanged logical deadline. Scaled-cap socket tests verify
`unavailable` before logical expiry and `deadline_exceeded` after actual expiry,
with closure and no replacement connection. Huge-budget tests exercise native
conversions, not the full elapsed native-operation ceiling. Proxy configuration assertions
set hostile proxy environment variables and restore their previous state.

## Dependency and action updates

### Gem dependency constraints

Users resolve our gemspec requirements, never our development locks, so the
gemspecs are the dependency contract. Each third-party runtime dependency falls
into one of three tiers, and internal gems follow the train:

1. **Floor and cap.** For dependencies whose public API is all we use, the
   floor is the release the project currently tests, for example
   `rack >= 3.2.7` or `falcon >= 0.57.0`. Pre-1.0 dependencies are capped
   below 1, and 1.x+ gems below their next major.
2. **Guarded coupling.** A dependency whose internals we rely on may take a
   floor-and-cap range only when all of the following hold:
   - `require` detects the coupling at boot. A contract check runs before any
     request, fails loudly with a named error (`UpstreamContractError`) and has
     no opt-out. A row for a method we only call ends its shape in `...`, which
     accepts added arguments that a caller can omit, except an optional
     positional next to a listed one; a row for a method we replace or wrap
     matches exactly.
   - An `upstream_contract_spec.rb` example pins each relied-on behavior and
     each worked-around behavior.
   - The daily newest-allowed CI run exercises it.

   Coupling does not qualify when a boot check cannot observe it: ordering
   under concurrency, flow-control accounting or eager-start races. Neither do
   replaced methods whose failure mode is a hang or silent misbehavior under
   load, nor anything checked only by its shape.

   async (connectrpc-async, `>= 2.46.0, < 3`) is in this tier. Its retirement
   joins use only the public task API, but `Internal::ListUnlink` prepends a
   private `remove!` to `Async::List` that clears a removed node's `tail`, so a
   finished task that something still holds does not keep the siblings removed
   after it ([async#485](https://github.com/socketry/async/issues/485)). At
   require, the contract checks the shapes of the list and node methods that the
   patch and its checks use. A probe then installs the patch only while async
   leaves the tail set. Two behavioral checks follow on plain `Async::Node`
   trees, through the `Node#consume`, `Node#remove_child` and `Children#remove`
   a finishing task's removal also reaches; shape rows pin that tasks and the
   scheduler still inherit them. A consumed child must end detached with a nil
   `tail` and its siblings still linked, and `Children#each` must visit every
   child once while the current one is consumed. The checks run with the patch
   active on their own fiber only, and it becomes active for the process once
   they pass. `upstream_contract_spec.rb` pins the leak itself as worked around.
   It also fails require under a `Children` that bypasses the patch and under an
   iteration that follows a removed node's `tail`. Every CI run and the daily
   pins-lifted canary resolve the newest allowed async. The coupling retires
   when async clears the tail itself: the probe then installs nothing, and the
   worked-around example names what to delete. A future async that reads a
   removed node's `tail`, or removes a finished task, on a path the checks do
   not drive would not fail at boot.
3. **Patch-pinned.** Everything else coupled to private internals keeps a
   patch-only `~> x.y.z` requirement, named with its reason in the gemspec
   comment:

   | Gem | Package | Requirement | Reason | What would unblock it |
   | --- | --- | --- | --- | --- |
   | async-http | connectrpc-async | `~> 0.107.0` | Own copies of `read_in_background` and `Output#start` publish their task before the eager first pass; an `Output` subclass calls the private `stream`/`passthrough`; the `Stream` module writes `@input`/`@output` and reads `@length`; `Server#each` is an owned loop. The require guard checks their shape, but not the eager-start ordering or ivar roles they replace, and reverting them hangs the suite. | Upstream ask U2 in [issue #68](https://github.com/jimeh/connectrpc-ruby/issues/68): publish the reader and output tasks before their first run, a stream-class hook, and a `Stream#length` reader. |
   | protocol-http2 | connectrpc-async | `~> 0.30.0` | Receive-window enforcement (`consume_local_window` and the stream `receive_data` check) and recording credit before writing WINDOW_UPDATE replace its flow-control accounting. `update_local_settings` keeps the configured connection window target, and streams take the advertised stream window before SETTINGS ACK. Bounded header decoding (`Internal::HeaderList`) replaces `decode_headers` on the client and the server and reads its private `@decoder` HPACK context. Upstream's own limit, 32 KiB by default, fails the whole connection, where ours fails one stream. | Upstream ask U3 in issue #68: enforce receive flow control and expand the local window before writing WINDOW_UPDATE. |
   | protocol-http2 | connectrpc-http2 (unreleased) | `~> 0.30.0` | The model relies on which payload checks each frame class makes and which it leaves to the caller. Only `spec/contract_spec.rb` checks that. | Upstream documentation of what each frame class validates. |
   | protocol-hpack | connectrpc-async, connectrpc-http2 (unreleased) | `~> 1.7.0` | `HeaderList::Decompressor` bounds decoding through the readers of protocol-hpack's `Decompressor` that it overrides, and relies on how they call one another. A release that changes that would lift the bounds without an error. connectrpc-async's require guard checks only the readers' shapes, and connectrpc-http2 has no guard. connectrpc-http2's `HTTP2::Huffman` also walks the decoding table. | An upstream decoder that takes our input bounds and can pause within a string. |
   | io-stream | connectrpc-async | `~> 0.15.0` | The HTTP/1.1 disconnect watcher (`Internal::ReadAhead`) appends the bytes it reads ahead of the parser to `Buffered`'s private `@read_buffer`, which every parser read consumes first. The require guard checks that a new stream holds a mutable String there, but not that every read consumes it first, and a change would hand a pipelined request's bytes to the wrong reader or lose them. connectrpc-falcon's `HTTP1Stream` relies on the same pin: it subclasses `Buffered`, replaces the protected `sysread` to bound a request body read's waits and the protected `syswrite` to bound every write's waits, calls `sysread_nonblock`, and takes over the read buffer of the stream that protocol detection used. Its own require guard checks the shape of these methods, but not that every refill calls `sysread` and every write `syswrite`. | A public io-stream API to push bytes back into the read buffer, or a nonconsuming peek for EOF, and one to bound a refill's wait. Not filed upstream for now. |

   connectrpc-falcon has no patch pins of its own. Its `HTTP1Connection`
   subclasses async-http's `HTTP1::Server`, and Falcon's `UpstreamContract`
   checks its `Endpoint` hooks at require; connectrpc-async's async-http pin
   holds that coupling. `HTTP1Stream` subclasses io-stream's `Buffered`, whose
   `sysread`, `sysread_nonblock` and `syswrite` the same guard checks. Its
   writes sample `TCP_INFO` with connectrpc-async's private `WriteWatchdog`.
   `HTTP1Connection` also overrides ten public protocol-http1 `Connection`
   methods: `read_request` and `read_line?`, which count and limit the request
   head; `read_request_body`, which frames the body of a request that offers
   `Upgrade` with normal Content-Length or chunked framing, and takes the
   message version, which decides how it frames a transfer coding; `read_fixed_body`,
   `read_chunked_body` and `read_remainder_body`, which return `Fixed`,
   `Chunked` and `Remainder` subclasses whose `read` reports a completed or
   failed request body read for disconnect detection and ends persistence after
   a failed one, `read_remainder_body` always ending persistence as upstream's
   does; `close_read`, which ends only the read state after forced retirement;
   `write_body`, which observes the response body's final flush and a failed
   write; `write_response`, which can read the unread request input before
   writing the head, refuses a 101 status and observes a failed write; and
   `write_interim_response`, which also refuses a 101 status and observes a
   failed write. The overrides also call the public `read_body`,
   `receive_end_stream!`, `state` and `persistent=`, and touch no protocol-http1
   instance variables. The `head_size_limit:` and `field_count_limit:` options
   raise protocol-http1's own limits past the host's. All of these are
   public, so protocol-http1 keeps its floor and cap. The overrides rely on
   protocol-http1's reader and writer calling them, which the Falcon suite,
   including `upgrade_spec.rb`, `rejected_input_spec.rb`,
   `http1_disconnect_reads_spec.rb` and `upstream_contract_spec.rb`, exercises
   on every fresh resolution. The disconnect watcher's io-stream coupling lives
   in connectrpc-async, whose io-stream pin also holds `HTTP1Stream`'s.
   `request_body_timeout_spec.rb` and `response_write_timeout_spec.rb` exercise
   that one.
4. **Internal gems** keep the train's `~> M.m.0` requirement.

Raise a floor only when code needs a newer release, and prove it in the
lowest-allowed lane below. To bump a patch pin, update the gemspec requirement
and its comment, `UpstreamContract::TESTED` and the package check's expected
requirement strings (`gems/<gem>/scripts/package.rb`). A green
[pins-lifted canary](#pins-lifted-canary) run at the new release is the
evidence. Moving a dependency between tiers updates the gemspec comment and
this list.

### Fresh resolution and the lowest-allowed lane

Own-gem development locks (`Gemfile.lock`, each optional package's
`Gemfile.lock` and the Rails lane lock) are ignored. A fresh checkout and
every CI run resolve the newest versions the Gemfiles and gemspecs allow. Only
tools keep exact Gemfile pins: rake, rspec, rubocop, simplecov, appraisal,
webrick, rackup, and google-protobuf 4.36.2, which matches pinned protoc 36.2
and the `google_protobuf_4_36` RBS bridge. The tool-only `typecheck/` and
`release/` bundles keep committed, frozen, checksummed locks.

Setup reuses an existing local lock, so a stale local resolution persists
until you refresh it. Run `mise exec -- bundle update` for the root bundle, or
delete the owning ignored lock and re-run its setup task, for example:

```sh
rm gems/connectrpc-async/Gemfile.lock && mise run async:setup
rm gems/connectrpc-on-rails/gemfiles/rails_8.1.gemfile.lock && mise run setup:rails
```

`CONNECTRPC_DEPENDENCY_FLOORS=1` selects the lowest-allowed lane. Each launcher
then writes an ignored wrapper beside the owning Gemfile (`Gemfile.floors`, or
`gemfiles/rails_8.1.floors.gemfile`). The wrapper evaluates the real Gemfile
through [`scripts/dependency_floors.rb`](../scripts/dependency_floors.rb), which
pins every third-party runtime dependency of the loaded connectrpc gemspecs to
the lowest version its requirement admits (`>= 3.3` becomes 3.3.0 and
`~> 0.107.0` becomes 0.107.0). Bundler derives a separate ignored
`*.floors.lock`, so normal locks stay untouched, and a missing floor release
fails resolution. Real Gemfiles, `Appraisals` and generated lane Gemfiles carry
no floors logic. The Ruby 3.4.12 floors tasks delete their floors lock, resolve
the bundle fresh, assert every floor resolved exactly, and run specs and package
checks:

```sh
mise run floors:async
mise run floors:falcon
mise run floors:rack
mise run floors:rails   # Rails 8.1 lane, directly under the wrapper bundle
mise run floors:otel
mise run floors:prometheus
mise run floors:yabeda
mise run floors:health
mise run floors:sentry
mise run floors:hyper   # rb_sys 0.9.130 for the source gem
mise run floors         # all ten
```

Floors do not apply to development tools or transitive-only dependencies. A
launcher can add a floors-only constraint on a transitive gem through
`DependencyFloors.gemfile(..., constraints: { ... })`; the wrapper declares it,
and real Gemfiles never do. No launcher needs one today. The installed package
checks expect the release RubyGems activates, which can be a newer Ruby default
gem (for example Ruby 3.4's openssl 3.3.x) than the floor.

Floors and the canary below use every connectrpc gem from the checkout, so they
cannot show whether a package works with a published gem of another
[release unit](releasing.md#release-units). `mise run release:compatibility`, the
last step of `floors:async`, does that against the lowest and the newest version
the package's requirement admits. No package needs another unit's gem today.

A new optional gem under `gems/connectrpc-<name>/` follows the same model:

- Its `Gemfile` uses `source "https://rubygems.org", cooldown: 3`, the gemspec,
  core as a relative `path:` gem, and exact pins for tools only. The
  `.gitignore` already covers `gems/*/Gemfile.lock` and floors files.
- Its launcher sets `BUNDLE_GEMFILE` through
  `DependencyFloors.gemfile(...)`, clears `BUNDLE_LOCKFILE`, sets
  `BUNDLE_COOLDOWN=3`, and offers a `floors` subcommand, as
  `gems/connectrpc-rack/scripts/run.rb` does.
- Add a `floors:<name>` task and CI leaf when the gem has third-party runtime
  dependencies. Package checks resolve archives from the bundle it resolved,
  never from hard-coded versions.

### Pins-lifted canary

The pins-lifted canary is a non-gating daily lane for the patch pins above. It
resolves each local package's third-party `~> x.y.z` pin at its newest release
below the next major (`< 1` for 0.x), runs the Async or Falcon upstream contract
spec and suite, and reports which contract broke, before anyone bumps a pin:

```sh
mise run canary:async
mise run canary:falcon
mise run canary:hyper   # cargo update in a temporary copy; see below
mise run canary         # all three
```

`CONNECTRPC_DEPENDENCY_CANARY=1` makes the launcher write an ignored
`Gemfile.canary` beside the package Gemfile. It evaluates the real Gemfile
through [`scripts/dependency_canary.rb`](../scripts/dependency_canary.rb),
which first prepends a module onto `Gem::Specification` that widens the patch
pins of every local gemspec loaded afterwards. That includes connectrpc-async
inside the Falcon bundle and the `bundle exec` children. Bundler derives an
ignored `Gemfile.canary.lock`, and the bundle and Bundler user state (including
its index cache) live in `vendor/<pkg>/canary/`, so normal and floors bundles,
locks and caches never see the lifted requirements. Canary and floors mode
cannot be combined, and canary mode allows only the launcher's `setup`, `test`,
`exec` and `canary` commands, never `build` or `package`.

Each task deletes the canary lock, installs the bundle (a resolution failure
fails here), then runs [`scripts/canary_driver.rb`](../scripts/canary_driver.rb)
outside Bundler:

1. A report lists each lifted dependency (its pin, lifted range, resolved
   version, and whether that is within or beyond the pin) and the resolved
   socketry stack: the newest eligible releases after the three-day cooldown.
   It checks that the canary lock recorded the lifted requirements, and it
   fails when nothing was lifted, which means the lane should be retired or
   retargeted.
2. `spec/upstream_contract_spec.rb`, then the rest of the suite. Each phase
   runs in its own process group under a wall-clock deadline (5 and 30
   minutes); on expiry the driver kills the group, so a hang is still reported
   and the other phase still runs. A process the phase leaves behind holding
   its output fails the phase a few seconds after the command exits, and the
   driver kills its group.

The summary classifies each phase as passed, a timeout (hang), a contract guard
failure (the `UpstreamContractError` raised at require, with each broken
contract), a boot failure (another load error, or an error before any example
ran, such as a removed upstream file or class), or example failures with their
ids and any error raised outside examples, such as in an `after` hook. A failed
"worked around" example can mean upstream fixed that behavior; delete the
workaround it names rather than treating it as a break. In GitHub Actions the
report and summary are also appended to the job summary. CI runs the lane on
Ruby 3.4.12 only; it has no Ruby 4.0.9 leg.

### Newest-releases canary

The three-day cooldown protects development and CI from a compromised release
that is found and removed soon after publication. Users have no such cooldown by
default, so they can get a breaking upstream release up to three days before our
other bundles do. This non-gating daily lane runs the Async and Falcon upstream
contract specs and suites on the async-family releases a user gets today:

```sh
mise run canary:newest:async
mise run canary:newest:falcon
mise run canary:newest         # both
```

Only the gems in `FAMILY` in
[`scripts/newest_releases.rb`](../scripts/newest_releases.rb) skip the cooldown:
async, async-http, falcon, the protocol and io gems and their companions, which
the same maintainer owns on rubygems.org. Nothing else skips it. An index entry
without a publication time bypasses Bundler's cooldown here, as it does in every
other bundle.

`CONNECTRPC_DEPENDENCY_CANARY=newest` selects the lane. It works like the
pins-lifted canary, with its own ignored `Gemfile.newest`, `Gemfile.newest.lock`
and `vendor/<pkg>/newest/`, but it keeps the patch pins of published packages,
because users have them. It lifts only those of connectrpc-http2, an unreleased
development gem that no user's bundle contains. The launcher rejects `setup` in
this lane, because a plain install would resolve it under the cooldown. The tasks
also select the `upstream` HTTP/2 engine, whatever the shell exports.

Bundler applies one cooldown to a whole source and cannot exempt single gems, so
the `resolve` phase builds the lock in steps:

1. `bundle lock` under the cooldown gives the baseline.
2. `bundle lock --update <family> --conservative --cooldown 0` moves the family
   gems to their newest releases.
3. If step 2 also moved or added a gem outside the family, another
   `bundle lock --update` puts that gem back under the cooldown.

Bundler does not report an error when it has to leave a family gem behind. The
phase therefore also locks a bundle of the package alone without any cooldown,
which it never installs, and requires the same family versions in both locks. It
then reports the versions and installs the checked lock frozen. The report gives
the publication time of each family release that the baseline lacks. It also names
gems outside the family that are on another version than in a user's bundle, most
often because the cooldown holds them back. Those do not fail the run.

The driver then runs the contract and suite phases of the pins-lifted canary,
but stops each after 25 failures. A broken release can make most HTTP/1.1
examples wait for a timeout, and the summary could not name them if the suite
reached its deadline first. A red run means one of these:

- **A failed contract or suite phase**: a release that users already get breaks
  the code on `main`, unless the same spec also fails in the normal bundle. The
  report names the family releases that the normal bundle does not have yet. The
  lane does not test the last published gems, so check whether they break too.
- **A `resolve` failure that names family versions**: the bundle could not take
  the versions a user gets, and no spec ran. If a family release needs a gem that
  is still inside the cooldown, wait for it. If the same maintainer owns that gem,
  check its owners on rubygems.org and add it to `FAMILY`. Otherwise a development
  dependency holds the family gem back; the lock steps in the log show which
  versions moved.
- **Any other `resolve` failure**: Bundler could not resolve, download or build a
  gem, or did not finish within ten minutes. The summary gives the reason, or the
  last output line after a timeout. After a registry outage, the next successful
  run closes the alert.

After a run has installed the bundle, rerun one spec in the lane through the
launcher, with a path relative to the gem:

```sh
CONNECTRPC_DEPENDENCY_CANARY=newest CONNECTRPC_ASYNC_H2_ENGINE=upstream \
  mise exec -- ruby gems/connectrpc-async/scripts/run.rb test spec/upstream_contract_spec.rb
```

Its [scheduled workflow](ci.md#newest-releases-canary) has its own alert issue,
so a failure here is not hidden by an open pins-lifted canary alert.

### Cooldowns and updates

Bundler's source cooldown is three days (`BUNDLE_COOLDOWN=3` and Gemfile
`cooldown: 3`), so fresh resolution can pick a release three days old. Old
registries or index entries lacking timestamps may not enforce it. See
[Bundler cooldown](https://bundler.io/man/bundle-config.1.html). CI runs daily
to catch upstream releases that break the newest or lowest allowed versions.
Report such a break; fix it if it is our bug, otherwise tighten that one
gemspec requirement with a reason rather than pinning the development Gemfile.

Keep exact tool pins. Check release dates against the
[primary RubyGems API](https://guides.rubygems.org/rubygems-org-api/) or upstream
GitHub releases before updating: stable tool and action releases must be at
least seven days old. Verify Ruby requirements for both supported Rubies. For
actions, resolve the upstream release tag to its commit and retain a full SHA
with a tag comment. Mise's minimum age filters fuzzy resolution, not explicit
pins; review pinned release ages manually.

The tool bundles update their committed locks with frozen mode temporarily
disabled. Keep the generic Ruby platform and checksums, and do not add a `ruby`
Gemfile directive or `RUBY VERSION` field that excludes the other CI Ruby:

```sh
mise exec -- env BUNDLE_GEMFILE=typecheck/Gemfile BUNDLE_FROZEN=false bundle lock --update --add-platform ruby --add-checksums
mise lock --platform linux-x64
```

For an urgent security fix inside the cooldown window, obtain an explicit
maintainer exception, record the advisory/version/reason in the PR, and
override cooldown only for that resolution (for example,
`mise exec -- env BUNDLE_COOLDOWN=0 bundle update <gem>`).
Do not weaken the persistent policy. Original project work is [MIT licensed](../LICENSE).
The invalid push host remains an accidental-push guard, not a security boundary
against someone editing metadata. Publishing, releasing or deploying requires
separate, explicit authorization.

## Hooks and pull requests

Local hooks: deferred (`n/a`). This repository has only a tiny library and
canonical checks; automatic hooks add installation and partial-staging
semantics before there is evidence of recurring missed checks. Run `check`
while working and rely on CI for required verification. Reconsider a small,
non-writing pre-commit check if contributors repeatedly miss checks, after
measuring warm runtime and validating worktree/partial-staging behavior. No
pre-push hook is installed.

Keep PRs scoped, and their size in proportion to the bug; see
[proportionate fixes](#proportionate-fixes). Describe the concrete result, relevant design boundaries,
commands and results (including RSpec example counts), and remaining limits.
Approved merges use squash merging; merge authorization remains separate.
Reuse valid evidence. Design changes should update [design.md](design.md).
Releases use a Release Please PR on main, local candidate tasks and a
tag-triggered publishing workflow. See the
[release guide](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/releasing.md)
for App and trusted-publisher setup, synchronized versions and recovery.
Project MIT licensing is approved. Releasing still needs separate, explicit authorization.

Guides on main describe the next release. When a PR documents a feature,
option, event or metric that the latest release lacks, mark it "Since X.Y.Z"
in the prose with the version the next release will have:

- Use the version of the open Release Please PR of the gem's
  [release unit](releasing.md#release-units). The rest of this list describes the
  train.
- When no release PR is open, use the next patch after the version in
  `.github/.release-please-manifest.json`. A merged release PR sets that
  version even while its tag waits to be published. Before 1.0, the release
  config (`bump-patch-for-minor-pre-major`) releases `feat:` commits as a
  patch.
- A breaking change makes the next release a minor (`bump-minor-pre-major`),
  such as 0.3.0 after 0.2.1 in the manifest. Mark it with that version, and update any markers
  on main that name the superseded patch version.

Keep markers out of headings, so anchors stay stable, and keep them after the
release, so readers on older installs can tell what they lack. Fixes and behavior changes to existing
features need no marker; breaking minors also need migration notes in
[upgrading.md](upgrading.md).

### Proportionate fixes

A bug fix covers what can realistically happen, with the least code that does
it. It does not have to be right for every input that a reviewer can construct.

1. For each case, name what triggers it in real use and what it costs then. A
   hang, crash, leak, security problem, wrong or lost data, protocol violation or
   regression with a plausible trigger needs a fix. The hosts are exposed
   directly, so what a hostile client can do is plausible. That includes a hang
   or a leak that a client can bring about at will once an application has
   ordinary code such as a cleanup that raises. Rare timing alone is no reason to
   skip a case: load makes it common, and a client can choose the order of its
   streams. That it takes an unusual combination of application code usually is
   one.
2. Build the smallest fix first, starting with the direction in the issue, and
   test it. List what it leaves uncovered. Design something larger only if a case
   on that list passes the test in step 1.
3. Fix our side of a boundary. Do not repair or emulate the semantics of Async or
   another dependency for all cases. That belongs upstream.
4. Hold review findings to step 1 as well. A true finding is not always one to
   fix. Document the others as limits or file them, and list them in the PR, so
   the maintainer can disagree.
5. If a review finds bugs in machinery that the fix added, question the design
   before you patch it. If that happens twice, or the change has grown far beyond
   the bug, stop. Compare it with the smallest fix and give the maintainer both
   options.

[#419](https://github.com/jimeh/connectrpc-ruby/pull/419) is why this is written
down. A cancelled handler whose cleanup raised left its child tasks running, and
the connection waited for them. The issue suggested a small fix in the code that
ends a connection. The first version instead tracked every task to repair Async's
cancel in all cases, down to tasks that move between parents and to exact cancel
counts. Four rounds of review each found real defects, mostly in the tracking
itself, and each correction added more of it, up to about 2,500 lines. The small
fix was only tried after the maintainer asked whether this was overcomplicated.
It took about 70 lines of library code.

## Optional Rails development

The self-contained [Rails adapter guide](../gems/connectrpc-on-rails/README.md)
owns controller setup, lifecycle/security limits and generated-code placement.
Root `Gemfile`, lock, runtime dependencies, setup and specs do not require Rails.
Discover adapter commands with `mise tasks`:

```sh
RAILS_LANE=8.1 mise run verify:rails
MISE_RUBY_VERSION=4.0.9 RAILS_LANE=8.1 mise run verify:rails
mise run generation:check:rails
mise run build:rails
mise run check:package:rails
```

The launcher prints Ruby, the selected lane, Bundler and Gemfile. Specs assert
that the loaded Rails belongs to the lane and the actual Bundler. The tested
combinations are the newest Rails 8.1.x on Ruby 3.4.12 or 4.0.9, plus the
Action Pack floor 8.1.4.1/Ruby 3.4.12 in `floors:rails`. 8.1 is the only lane.
`verify` includes the lane on the current Ruby, not all three combinations; CI
runs all three independently. Adapter setup depends on `setup:bundler`, not root
`setup`, and uses the root ABI-specific `vendor/bundle` cache.

Actual Appraisal 2.5.0 generates the lane Gemfiles from `Appraisals`, which
admit any `~> 8.1.0` Rails release. Its parser cannot accept a
source cooldown keyword, so the adapter development source is plain and tasks
and CI enforce `BUNDLE_COOLDOWN=3`. There is no adapter base lock: each lane
resolves its own ignored lane lock for actual `appraisal <lane>` execution. Do
not run `appraisal install` in CI. The launcher checks Bundler 4.0.23 is
installed before Appraisal can invoke its legacy installer fallback.
`generation:check:rails` runs the actual generator in a temporary relative-layout
copy and byte-compares both outputs without touching checked-in Gemfiles.

Adapter SimpleCov includes every adapter `lib/**/*.rb` file before requires
and writes to `vendor/rails/coverage`, separate from core. Real app tests use
matching Rails defaults, native Base/API dispatch and CSRF/session behavior,
Rack::Lint, eager load/reload and synchronized concurrent requests.
`build:rails` builds core, Rack and Rails exact archives into `vendor/rails/pkg` independently
of root build output. `check:package:rails` checks all three manifests, guards and
conventional runtime dependency requirements, stages only their runtime closure, installs offline into fresh
GEM_HOME/GEM_PATH outside the checkout, and exercises installed generated
binary/JSON clients against native Rails callbacks and structured failures.
The adapter README, `LICENSE`, library files and its owned `sig/` manifest/signatures ship in its archive. No dependencies
or fixtures are vendored into either package, and nothing is published.

## Optional HTTP/2 development

The [backend guide](../gems/connectrpc-async/README.md) owns its public API,
reactor affinity, TLS/mTLS lifecycle, backend normalization and resource limits.
Use `mise run async:setup`, then focused `mise run async:test -- spec/tls_spec.rb`
or `async:check` while iterating. `async:build` builds its own core and backend
archives under `vendor/async/pkg`; `async:package` installs cached normal runtime
dependencies in a fresh outside-checkout GEM_HOME and performs generated
h2c/mTLS calls with identity and gzip plus core NetHTTP TLS/JSON in both encodings.
That process asserts it activates the OpenSSL and JSON releases the development
bundle resolved, and its TLS trust fixture is passed only to the child process.
`async:example` runs the same generated localhost scenarios from development
sources. `async:interop` uses the existing pinned Go module graph and toolchain
with a separate peer executable. `async:verify` combines backend checks, product
specs, package isolation and independent Go interoperability; root `verify`
includes it alongside the existing core and selected Rails verification.

The backend Gemfile and its ignored local lock are independent; do not resolve
it into root or Rails bundles. Keep its root dependency as a development-only
relative path. Bundle installation and
native caches use `vendor/async/bundle`; Bundler user state uses
`vendor/async/bundler`. Only the observed generated backend `.bundle/` directory
is ignored. SimpleCov starts before backend/core requires, includes every
backend library file and writes `coverage/async/<Ruby>/`. Green coverage does
not establish interoperability or hosted clean-environment success.

### HTTP/2 engine probes and selections

Async and Falcon server specs reach an HTTP/2 engine's internals only through
`gems/connectrpc-async/spec/support/engine_probe.rb`, so that they can run on
more than one engine. `engine_probe/upstream.rb` in the same directory knows
today's engine and documents each probe. Add a probe to it rather than reading
an engine's instance variable or stubbing its method in a spec. The client
examples that still reach in directly are
[listed in the plan](plans/http2-engine.md#phase-0b-specs-on-the-seam).

`spec/engine_inventory.yml` in each gem classifies every example, and a new
spec file needs an entry. The classification also sets RSpec tags:

```sh
mise run async:test -- --tag h2_owned                           # what the owned engine serves
mise run async:test -- --tag h2_engine:any --tag '~h2_role:client'  # the dual-engine server set
mise run async:test -- --tag h2_engine:upstream                 # today's engine only
```

Combine one selecting tag with excluding ones: RSpec runs an example that has
any of several selecting tags, and keeps only the last of two filters on the
same tag. An example in the dual-engine server set fails unless the selected
engine served every server connection it made. An example whose entry says
`engine: owned` or `engine: upstream` runs only when that engine is selected.

`CONNECTRPC_ASYNC_H2_ENGINE` requests the engine. It is development tooling, not
a supported setting. The gem reads it once, when it is required, and raises
`ArgumentError` for a name it has no engine for. `upstream`, the default, serves
both roles on async-http and protocol-http2 and loads no engine gem. `owned`
serves the server role on [the engine gem](#http2-engine-development) through
the `Owned` adapter and leaves the client role on `upstream`. Where it differs
from `upstream` is listed in
[the plan](plans/http2-engine.md#phases-2a-and-2b-server-parity). The Async,
Falcon, OpenTelemetry and health bundles have the engine gem as a path gem. No
gemspec names it, and an installation without it raises a `LoadError` that names
it when `owned` is selected.

The probe of each engine is in `engine_probe/`, and `EngineProbe::ENGINES` lists
them. An example of the dual-engine server set whose expectation differs by
engine names a `change:` kind in the inventory, which tags it `h2_change`, and
branches on `engine_change?(kind)`. The `changes:` map at the top of
`spec/engine_inventory.yml` describes each kind. These tasks run the owned engine:

```sh
mise run async:test:owned      # the h2_owned set on the owned engine
mise run falcon:test:owned
mise run async:h2spec:owned    # h2spec against the host on the owned engine
mise run falcon:h2spec:owned
```

Tools that start a ConnectRPC host or client check the selection before any
expensive setup (`scripts/h2_engine.rb`). They print
`HTTP/2 engine: server=NAME client=NAME` to stderr, refuse `owned` when they run
only the client role or an HTTP/1 host, and fail when a process they start
reports another engine than the one selected. Under `owned`, a run of both roles
has its client half on `upstream`, so `mise run async:conformance server` leaves
that out.

### Async property tests

`gems/connectrpc-async/spec/*_fuzz_spec.rb` holds the package's property tests,
now only `connect_head.async` (see [CONNECT head properties](#connect-head-properties)).
They use the core runner in `spec/support/fuzz.rb`, its `CONNECTRPC_FUZZ_*`
variables and its fixed seed, and `async:test` runs them. `mise run async:fuzz`
runs only them, under the Async bundle. Spec paths and RSpec options follow
`--`, with paths relative to the gem, as in
`mise run async:fuzz -- spec/connect_head_fuzz_spec.rb`. A relative
`CONNECTRPC_FUZZ_REPLAY` is taken from the repository root. Failure files go to
`vendor/async/fuzz/failures/<target>/`, and the printed replay commands use
`async:fuzz`.

### Async fuzz campaign

`mise run async:fuzz:campaign` is the Async lane of the
[fuzz campaign](#fuzz-campaign), run by the same supervisor with
`--lane async` ([`scripts/fuzz_campaign_async.rb`](../scripts/fuzz_campaign_async.rb)).
It is non-gating; [`fuzz.yml`](../.github/workflows/fuzz.yml) runs it nightly
on both Rubies. It runs after `async:setup`, under the Async bundle, with
`gems/connectrpc-async/spec/support/fuzz_campaign.rspec`, which replaces the
package's `.rspec`, so neither `spec_helper` nor SimpleCov loads. Extra task
arguments go to RSpec, with spec paths relative to the gem, and the
`CONNECTRPC_FUZZ_*` variables apply. The case multiplier defaults to 150, or
225,000 generated cases.

The deadlines, progress records, checks and report work as in the core lane.
The report goes to `vendor/async/fuzz/campaign/<Ruby>/`, and its replay
commands use `async:fuzz` with gem-relative spec paths. On a local Linux x86-64
machine, clean default runs took 210 seconds on Ruby 3.4.12 and 200 seconds on
Ruby 4.0.9, about a sixth of the run deadline. Reproduce a run with its seed and
multiplier, such as
`CONNECTRPC_FUZZ_SEED=651542448 CONNECTRPC_FUZZ_CASES=150 mise run async:fuzz:campaign`.

## Optional Rack development

The [middleware guide](../gems/connectrpc-rack/README.md) owns installation,
mounting and lifecycle limits. Run `mise run rack:setup`, focused
`mise run rack:test -- spec/rack_spec.rb`, and `mise run rack:check` while iterating.
The Gemfile reuses the root tool pins with core as a development path
dependency; Rack floats within the gemspec requirement. Bundle, Bundler user state, lint cache and build
outputs are isolated under `vendor/rack`; SimpleCov starts before requires and
covers every package source in `coverage/rack/<Ruby>/`.

`rack:build` builds its own core and middleware archives, avoiding root/Rails
output races. `rack:package` checks exact manifests/dependencies/guards, installs
core alone to prove middleware is unavailable, then resolves the Rack package
normally offline using staged runtime archives in an external fresh GEM_HOME.
It runs real Google proto/JSON identity/gzip success, errors/details and metadata
under Rack::Lint over ephemeral localhost NetHTTP, asserting installed core and
Rack source ownership. Root installed checks also retain default JSON/NetHTTP
and the actual installed generator. Rails checks all three local owners.

Final local handoff requires `mise run verify` followed by `mise run rack:verify`.
Rack verification stays separate from root `verify`. CI runs the core checks and
two Rack specs/check/package lanes on the existing Rubies; clean-environment
matrix evidence remains a hosted responsibility. No runtime savings are claimed.

See the optional [in-process testing package](../gems/connectrpc-testing/README.md) for real encoded client/server round trips without sockets.

## Optional RBS development

[The RBS guide](rbs.md) covers official message generation, opt-in service RBS,
strict Steep configuration, the explicit protobuf bridge and nominal alternatives.
`mise run rbs:setup` installs the independent frozen checksummed tool
bundle. `rbs:check` checks protoc/Buf parity, unchanged default Ruby and official
message RBS, deterministic output, real generated runtime calls, RBS validation
and positive/negative strict consumers. It also runs the strict core
implementation target defined by `typecheck/source.rb`, reviewed source inventory
and per-package API callers.
Discover the focused `rbs:source`, `rbs:api`, `rbs:inventory` and capture-only
`rbs:proof` leaves with `mise tasks`. `rbs:package` checks every installed package
and composed optional environments outside the checkout, using the existing
scoped optional setups to populate offline archives. RubyGems resolves the
installed closure from the running Ruby ABI's cached archives. Run both on each pinned Ruby.
Locally, that closure comes from the union of the scoped bundle caches, so
`rbs:package` assumes those bundles were refreshed recently: stale ignored local
locks can leave packages on different versions. CI resolves every bundle fresh.
These leaves keep their Bundler state, caches, bundle and package outputs under
`vendor/rbs/` and add no runtime or root-bundle dependencies.

## Optional Falcon development

The [Falcon guide](../gems/connectrpc-falcon/README.md) owns the listener,
worker-local TLS provider and Rack/Rails fallback contracts. Start with
`mise run falcon:setup`, then use focused `falcon:test` selectors and
`falcon:check`. `falcon:build` writes separate core/Async/Falcon archives to
`vendor/falcon/pkg`. `falcon:package` installs normal dependencies offline in an
isolated GEM_HOME and runs the actual Falcon DSL/service outside the checkout.
`falcon:interop` runs identity and gzip against the pinned independent Go peer,
including actual Falcon process workers. `falcon:verify` combines these leaves;
root `verify` includes it. CI runs separate Falcon specs/package and Go checks
across Ruby 3.4.12 and 4.0.9.

Keep its Gemfile and ignored local lock, `vendor/falcon/bundle`, Bundler user
state and `coverage/falcon/<Ruby>/` independent. Actual worker,
TLS, retirement and installed-caller tests establish different properties;
green coverage or baseline probes do not substitute for them.

## Optional OpenTelemetry development

`mise run otel:setup` installs the independent API/SDK and integration bundle
under `vendor/otel`; the SDK and instrumentations float like runtime dependencies. Use `otel:test -- spec/tracing_spec.rb` for generated
in-process traces, `spec/native_spec.rb` for real Async/Falcon boundaries, and
`spec/rack_rails_spec.rb spec/rails_spec.rb` for Rack/NetHTTP and native Rails.
`otel:check`, `otel:build`, `otel:package`, `otel:example` and `otel:verify` are
discoverable leaves. Repeat `MISE_RUBY_VERSION=4.0.9 mise run otel:verify` for the
second pinned runtime. Coverage starts before requires and includes core and all
local integration libraries under `coverage/otel/<Ruby>/`. The two OTel CI leaves
run independently of the other package jobs. Runtime bundles never gain an SDK.
Package checks install normal dependencies offline into a fresh external
GEM_HOME, then run copied generated callers with actual SDK in-memory exports.
See the [package guide](../gems/connectrpc-otel/README.md) for the precise trace
baseline and the unknown-method `rpc.method_original` limitation.

## Optional metrics development

Core's backend-neutral `connectrpc/metrics` layer is covered by the root suite
(`mise run test -- spec/metrics_spec.rb spec/message_events_spec.rb`). The sinks
have independent bundles that resolve the newest allowed versions, and
`floors:prometheus` / `floors:yabeda` repeat specs and package checks at the
gemspec floors. `mise run prometheus:setup` installs
prometheus-client with the local Rack, Async, Falcon and testing packages under
`vendor/prometheus`, and `mise run yabeda:setup` installs Yabeda with the testing
package under `vendor/yabeda`. Each has discoverable `test`, `check`, `build`,
`package`, `example` and `verify` leaves, coverage under
`coverage/{prometheus,yabeda}/<Ruby>/`, and one CI leaf per pinned Ruby. Use
`prometheus:test -- spec/hosts_spec.rb` for real Rack, Async and Falcon host
completion and `spec/direct_file_store_spec.rb` for forked workers. The Yabeda
bundle deliberately excludes yabeda-prometheus, whose `prometheus-client < 5`
is below the range connectrpc-prometheus supports. Package checks
install normal dependencies offline into a fresh external GEM_HOME and run the
copied generated example. See the
[Prometheus](../gems/connectrpc-prometheus/README.md) and
[Yabeda](../gems/connectrpc-yabeda/README.md) guides for metric semantics.

## Optional health development

`mise run health:setup` installs the health service bundle with the local Rack,
Async, Falcon and testing packages under `vendor/health`. Its discoverable
`test`, `check`, `build`, `package`, `interop` and `verify` leaves write
coverage under `coverage/health/<Ruby>/`, and `floors:health` repeats specs and
package checks at the gemspec floors. Use `health:test -- spec/registry_spec.rb`
for Watch concurrency with a controllable writer and `spec/async_host_spec.rb`
for cancellation, connection loss, retirement and drain on the real Async host.
`health:interop` builds the existing `interop/grpc` peer, whose `health.go`
drives grpc-go's standard health client, and runs it against the Async Host,
real Falcon workers and grpc-go's reference server. Core's `Context#on_cancel`
is covered by `mise run test -- spec/context_on_cancel_spec.rb`. The vendored
schema and generated files belong to `generation:build`/`generation:check`.
See the [health guide](../gems/connectrpc-health/README.md).

## HTTP/2 engine development

`gems/connectrpc-http2/` is the standalone HTTP/2 engine that
[the plan](plans/http2-engine.md) introduces in phases. It is unreleased, and
no other gem depends on it or loads it. It is its own
[release unit](releasing.md#turn-the-engines-releases-on) with releases off, so
its version stays 0.0.0 until its first release PR. Only connectrpc-async may
load it, when `CONNECTRPC_ASYNC_H2_ENGINE=owned` selects it
([selections](#http2-engine-probes-and-selections)). Today it holds a protocol
model for both roles and a server on sockets. `mise run http2:setup` installs its
bundle under `vendor/http2`. `http2:verify` runs the `test`, `check`, `build` and
`package` leaves, with coverage under `coverage/http2/<Ruby>/`.

Two more tasks test the gem against other implementations, and CI runs both:

- `mise run http2:interop` builds the Go client in
  `gems/connectrpc-http2/interop/` (x/net's HTTP/2, Go 1.27.3) and runs it over
  h2c and TLS against `scripts/echo_server.rb`, a server on the gem alone. It also
  runs the server example of the gem's README, taken from the file as written.
- `mise run http2:h2spec` runs [h2spec](#http2-conformance-baseline) against the
  same echo server.

`spec/server/` drives a real connection from a raw-frame peer in the same reactor
(`spec/support/socket_peer.rb`). Deadlines there run on `ManualClock`. A peer that
stops reading needs small socket buffers (`connect(buffer: 16_384)`), and content
of at most about 400 KB, because TCP is slow with such buffers.

`mise run http2:fuzz` is not a gate, and CI does not run it. It serves random
blocks and ends each connection with a random mix of cancels of `run`, closes,
stops, drains, aborts, resets and disconnects. A run fails if it leaves a
block waiting for its second cancel when `run` returns, or a block, task, writer
or open socket behind at the end. It runs for 30 seconds from a random seed, some
thousands of connections, and prints the seed of each failure:
`mise run http2:fuzz -- SECONDS SEED RUNS` repeats one, such as `-- 10 1234 1`.
Timing varies, so a seed repeats the calls but not always their interleaving.
Run it after changing how the engine or `run` shuts down.

`spec/frame_sequence_spec.rb` drives random frame sequences through the model
and through `spec/support/reference_model.rb`, which is written from RFC 9113
and the plan's tables, not from the model. When the two disagree, decide from
the RFC which one is wrong; never copy one into the other. A failure prints its
seed and the shortest failing sequence found. `CONNECTRPC_HTTP2_SEED` repeats a
seed and `CONNECTRPC_HTTP2_RUNS` sets the number of sequences (2,000 per role).

`header_list.rb` and `fields.rb` started as copies of files in connectrpc-async.
Until the plan's phases 5 and 8 delete the originals, a fix to either copy must
be checked against the other.

## Optional hyper development

`gems/connectrpc-hyper/` is a Rust extension (hyper, h2, rustls with
aws-lc-rs, tokio; bound with magnus and rb-sys). Besides the pinned Rubies it
needs Rust 1.98.0 (the rb-sys-dock image's), which `hyper:toolchain` (a
`hyper:tools` dependency) installs from `mise.lock` with rustfmt, clippy,
cargo-deny 0.20.2 and cargo-audit 0.23.0; libclang for
bindgen; a C compiler; and Go 1.27.3 for the peer. On distributions whose
libclang lacks clang's resource headers, the launcher points bindgen at the C
compiler's include directory. Tasks:

| Command | Purpose |
| --- | --- |
| `mise run hyper:setup` | Install the bundle under `vendor/hyper/bundle` and compile the extension into `lib/connectrpc/hyper/<minor>/` (ignored), one per Ruby minor. |
| `mise run hyper:peer` | Build the disposable grpc-go/connect-go/raw HTTP/2 Go peer into `vendor/hyper/peer`. |
| `mise run hyper:test -- spec/pool_spec.rb` | Run specs (paths relative to the gem); coverage goes to `coverage/hyper/<Ruby>/`. |
| `mise run hyper:check` | Ruby syntax and RuboCop, `cargo fmt --check`, `cargo clippy -D warnings`, `cargo test --lib`, `cargo deny check`, `cargo audit` and the third-party notices check. |
| `mise run hyper:interop` | The grpc-go/connect-go interop matrix (`--tag interop`). |
| `mise run hyper:package` | Build the source gem, fetch its locked crates into `vendor/hyper/cargo`, install it offline (`CARGO_NET_OFFLINE=true`) into a fresh GEM_HOME and run `scripts/smoke.rb`. |
| `mise run hyper:verify` | All of the above. |
| `mise run hyper:fuzz` | Only the Rust [property tests](#hyper-property-tests), which `hyper:check` also runs, printing each property's counts; arguments go to the test binary. |
| `mise run hyper:fuzz:campaign` | Non-gating: the [hyper fuzz campaign](#hyper-fuzz-campaign). |
| `mise run hyper:msrv` | Build the extension with Rust 1.85.0, the declared `rust-version`. |
| `mise run hyper:cross -- <platform>` | Cross-build one platform gem (or `ruby` for the source gem) into `vendor/hyper/cross/<platform>/`; `PLATFORM=<platform>` also works. `HYPER_CROSS_TWICE=1` rebuilds from empty caches at the same paths and fails unless the SHA256 match. |
| `mise run hyper:smoke:source -- vendor/hyper/cross/ruby [EVIDENCE.json]` | Install the built source gem into a fresh GEM_HOME, compiling with Rust 1.98.0 and fetching its locked crates, then smoke it. |
| `mise run hyper:cargo:update` | `cargo update` (or `-- -p <crate>`), then regenerate `THIRD_PARTY_NOTICES.md`. |
| `mise run canary:hyper` | Non-gating: the specs against `cargo update`'s newest crates. |

Repeat a lane on the other Ruby with `MISE_RUBY_VERSION=4.0.9`. The offload
specs need Ruby 4.0's fiber-scheduler blocking-operation hook and skip
on 3.4.12; the DNS shim specs need Linux and glibc, and the fork specs skip
where `fork` is unavailable.

Cargo policy: `Cargo.lock` is committed and every build passes `--locked`,
including `extconf.rb`, cross builds and the source gem's install. Update it
only with `hyper:cargo:update`, and check that each new crate release is at
least seven days old, as for tools; the daily
[canary](ci.md#pins-lifted-canary) shows whether the newest crates still pass.
A hyper or h2 update also rereads the internals that D16 in the
[hyper plan](plans/hyper.md) lists, as no spec guards all of them.
`deny.toml` limits licenses and sources. `THIRD_PARTY_NOTICES.md` lists every
crate linked on any target with its license texts and ships in the gem; a
stale file fails `hyper:check` and `hyper:package`.

Cross builds use rb-sys-dock and the `rbsys/<platform>:0.9.130` images pinned
by digest in `HyperPlatforms::IMAGES` (Docker required; the image compiles, and
host Rust 1.98.0 only runs a `cargo metadata --locked` preflight). The image tag
must equal the bundled rb_sys version, so update both together. `hyper:cross`
copies the package's tracked and unignored files into
`vendor/hyper/cross-work/<platform>`, builds there for Ruby 3.4 and 4.0, fails
if the build changed `Cargo.toml`, `Cargo.lock` or the extension's
`Cargo.toml`, checks the gem and moves it to `vendor/hyper/cross/`, so several
platforms can build from one checkout and the checkout stays clean. Cross
builds keep a Cargo home and rb-sys-dock cache per platform,
`vendor/hyper/cross-cargo/<platform>` and `vendor/hyper/rb-sys-dock/<platform>`;
run one build per platform at a time. With `HYPER_CROSS_TWICE=1` it
deletes the work copy and both caches and rebuilds at the same absolute paths,
because darwin binaries embed the build's absolute object paths. The `ruby` leaf requires Ruby
3.4.12 and the commit time as `SOURCE_DATE_EPOCH`, so its archive equals the
release candidate's source gem.
`ruby gems/connectrpc-hyper/scripts/install_smoke.rb vendor/hyper/cross/<platform> [EVIDENCE.json]`
installs a built gem offline into a fresh GEM_HOME with a core gem built from
the checkout, runs the smoke calls and optionally records release evidence; CI
uses it on each platform. The source
gem needs Rust 1.85+, libclang and a C compiler on the installing host. See the
[package guide](../gems/connectrpc-hyper/README.md) and [the plan](plans/hyper.md).

### Hyper property tests

The `fuzz_*` tests in `gems/connectrpc-hyper/ext/connectrpc_hyper/src/` are
the Rust counterpart of the core [property tests](#property-tests), specified
in phase 5 of the [fuzzing plan](plans/fuzzing.md). They cover the HTTP/2
frame tap in `wire.rs` with two properties in `src/wire/fuzz.rs`:

- `frame_tap.read` feeds generated server frames, damaged frames and read
  splits to `Frames::read` and to the tap's `poll_read`. A scripted socket
  checks each poll's result, the bytes delivered into a caller buffer that
  already holds data, and the number of polls.
- `frame_tap.write` first reads an optional server SETTINGS and GOAWAY
  through the tap, then drives the client's stream through scripted writes:
  offers, partial accepts, `Pending`, errors and vectored slices. After every
  write it checks the tap's record and the `unprocessed` and `unsent` stream
  lists.

`connect_head.hyper` in `src/conn/proxy/fuzz.rs` is hyper's
[CONNECT head property](#connect-head-properties). `proxy::tunnel` and its
`read_head` take any socket that implements the crate's `Peek` trait (peek,
then consume) and `AsyncWrite`. The property passes a scripted socket and runs
`tunnel` on a current-thread runtime, so it checks the request `tunnel` writes
and the reply decision after `check_status` and the strict-mode surplus check.

The model follows RFC 9113 sections 4.1 and 6.8 and the rules that
`wire.rs`'s comments state, and never calls `Frames`. The harness in
`src/fuzz/` mirrors `spec/support/fuzz.rb`. It uses the same
`CONNECTRPC_FUZZ_*` variables, seed derivation, corpus format, `pending`
markers, coverage floors and 30-second ddmin shrinking (over the input bytes,
then the split list). These directories sit outside the gemspec's `src/*.rs`
glob, so the source gem ships no test code. The frame tap's corpus is
`spec/fixtures/fuzz/frame_tap.jsonl`. Its `chunks` are read caps for the read
property, where `0` is a `Pending` poll and the last cap repeats. For the
write property, each `chunks` entry is one write `[offer, result, slices...]`,
where `result` is the accepted byte count, `-1` for `Pending` or `-2` for an
error, and the slices split the offer for `poll_write_vectored`. A corpus
row's `outcome` is the tap's final record. A failure compares traces
step by step, so a `pending` marker's `outcome` is the failure's `observed`
value, the first step that differs from the model, as the failure file
records it.

`hyper:check` runs the properties inside `cargo test --lib` with the fixed
seed: 1,000 generated cases for each frame tap property and 1,500 for
`connect_head.hyper`. `mise run hyper:fuzz` runs only them (it builds the
test binary with `cargo test --locked --lib --no-run` on `hyper:check`'s
target directory and runs it with `fuzz_ --nocapture`) and prints a line per
property with its corpus, pending, generated and discarded counts. To run one
property, name it in `CONNECTRPC_FUZZ_ONLY`, as in
`CONNECTRPC_FUZZ_ONLY=frame_tap.write mise run hyper:fuzz`. Test binary
arguments follow `--`. A test name there does not narrow the run, since the
task passes its own `fuzz_` filter and libtest runs every test that matches
any filter; `--skip fuzz_frame_tap_read` does. A relative
`CONNECTRPC_FUZZ_REPLAY` is taken from the repository root. The run writes
campaign records to a temporary directory and, once the test binary exits 0,
checks them as the [campaign lane](#hyper-fuzz-campaign) does. It fails when
`CONNECTRPC_FUZZ_ONLY` names no declared property, when test binary arguments
leave no property test to run, when a replay runs no row or skips a row of a
property that ran, and when a property did not run its planned cases.
libtest runs the properties on parallel threads, so a
`CONNECTRPC_FUZZ_LOG` file interleaves them unless `--test-threads=1` is
passed. Each property's lines are the same for the same seed.

A failure prints the property, seed, case, configuration, original and
minimized input, expected and observed step, and two replay commands:

```sh
CONNECTRPC_FUZZ_SEED=20261210 CONNECTRPC_FUZZ_ONLY=frame_tap.write CONNECTRPC_FUZZ_CASE=6 mise run hyper:fuzz
CONNECTRPC_FUZZ_REPLAY=vendor/hyper/fuzz/failures/frame_tap/frame_tap.write-20261210-6.jsonl CONNECTRPC_FUZZ_ONLY=frame_tap.write mise run hyper:fuzz
```

Failure files go to `vendor/hyper/fuzz/failures/frame_tap/`, or to the
report's `failures/frame_tap/` in a campaign. A panic in `wire.rs` is a crash
of the tap, and any other panic is the harness's; the failure kind names the
role and the panic's file and line. Each case runs on its own thread under a
5-second deadline. libtest cannot stop a stuck thread, so a case that misses
its deadline writes its failure file and its `hang` finish record, prints the
case and its replay commands on stderr and exits the test process with status
1, before any later case starts. Everything after the deadline uses writes
that may fail, with stdout last, so a closed or full stdout cannot keep the
process from exiting. A hung shrink attempt ends the process the
same way. The failure file keeps the attempt as a separate case, and a second
`-hang` file holds it alone, with its own replay command.

### Hyper fuzz campaign

`mise run hyper:fuzz:campaign` is the hyper lane of the
[fuzz campaign](#fuzz-campaign), run by the same supervisor with
`--lane hyper` ([`scripts/fuzz_campaign_hyper.rb`](../scripts/fuzz_campaign_hyper.rb)).
It is non-gating; [`fuzz.yml`](../.github/workflows/fuzz.yml) runs it nightly.
Before the run deadline starts, it builds the test binary with
`cargo test --locked --lib --no-run` on `hyper:check`'s target directory and
logs the build to `build.log`. A failed build fails the run without starting a
worker, and the summary names the log. The worker is that binary, run
serially (`--test-threads=1`) in its own process group through
`gems/connectrpc-hyper/scripts/fuzz.rb`, which appends a `finished` record
once the binary exits 0. Extra task arguments go to the test binary, and the
`CONNECTRPC_FUZZ_*` variables apply. The case multiplier defaults to 300, or
1,050,000 generated cases.

The stall and run deadlines, progress records, interrupted-case naming and
report work as in the core lane. The report goes to
`vendor/hyper/fuzz/campaign/`, with `build.log` beside the core lane's files.
Without RSpec hooks or a coverage helper, a worker that exits 0 passes only
when:

- its environment record matches the run's seed, case multiplier and
  `CONNECTRPC_FUZZ_ONLY`, `_CASE` and `_REPLAY`;
- the launcher recorded the end, and every case and shrink attempt that
  started also finished;
- each selected property has exactly one `passed` record. The selected
  properties are those `CONNECTRPC_FUZZ_ONLY` names, or every declared
  property, or, with test binary arguments, the properties that ran;
- each property's record plans its base case count at the run's multiplier,
  rounded up, or one case for `CONNECTRPC_FUZZ_CASE`; every planned generated
  case ran, generated or discarded; and at least half were executed. For a
  replay, the property ran every row of the file that names it, and the
  replay ran at least one row.

On a local Linux x86-64 machine, a clean default run took 385 seconds, about a
third of the run deadline; `connect_head.hyper` took 187 of them, and the run
took 224 seconds before it was added. A cold build of the test binary took
64 seconds, before and outside the run deadline. The progress
file of such a run is about 180 MB. Reproduce a run with its seed and multiplier, such as
`CONNECTRPC_FUZZ_SEED=651542448 CONNECTRPC_FUZZ_CASES=300 mise run hyper:fuzz:campaign`.
`spec/campaign_supervisor_spec.rb` drives the hyper lane with scripted test
binaries through the real launcher: a pass, a missing environment record, a
selection mismatch, a missing or repeated property, a short run, a run that
discarded every case, plans other than the base count at the multiplier or one
case for `CONNECTRPC_FUZZ_CASE`, a case or shrink attempt left open on exit 0,
also behind later ones that finished, replays that skip rows or run none, a
failed binary, a stall and a failed build. It drives the focused launcher with
a scripted `cargo`: a pass, a failing binary, no property run, replays that
skip rows or run none, and a wrong plan.

## Optional Sentry development

`mise run sentry:setup` installs the independent Sentry bundle under
`vendor/sentry`: sentry-ruby, sentry-rails with Rails and in-memory SQLite
ActiveRecord, sentry-opentelemetry, the OpenTelemetry SDK and the local Rack,
Rails, Async, Falcon, testing and OTel packages. They float like runtime
dependencies; only tools are pinned. Every example initializes a real SDK with
`Sentry::DummyTransport`, no background worker threads and a `.invalid` DSN, and
closes it afterwards, so specs never send events. Use
`sentry:test -- spec/rails_spec.rb` for sentry-rails nesting and exception
reporting, `spec/native_spec.rb spec/threaded_spec.rb` for real Async, Falcon and
ThreadedTransport boundaries, and `spec/lifetime_spec.rb` for promotion and the
finish scope. `sentry:check`, `sentry:build`, `sentry:package`, `sentry:example`
and `sentry:verify` are discoverable leaves; repeat
`MISE_RUBY_VERSION=4.0.9 mise run sentry:verify` for the second pinned runtime.
Coverage lives under `coverage/sentry/<Ruby>/`. `floors:sentry` runs the same
specs and package checks with sentry-ruby 6.7.0 (sentry-rails and
sentry-opentelemetry follow it). Package checks install the archive offline into
a fresh external GEM_HOME, require it without Rails and run the copied generated
example. See the [package guide](../gems/connectrpc-sentry/README.md) for the
lifetime model and its limits.

## Native streaming verification

`async:test` and `falcon:test` include the incremental
shape/codec/coding/security matrix, bounded output/ingress, healthy
same-connection siblings and cancellation. `otel:test` includes actual SDK
processor-task identity, mTLS peer identity, codec/handler cleanup and separate
processing/HTTP completion evidence. Falcon H1 focused specs distinguish the
read of up to 256 KiB of unread input before the response head, bounded by
`request_body_timeout`, `request_body_deadline` and the Connect deadline, from
the cooperative 500 ms total final-close expiry anchored at actual final HTTP
flush. They check the read before the head, delayed callbacks spending the same
budget, no reads or pipeline parsing during remaining grace, admission joins
before host cleanup, owner interruption and real worker shutdown. Timings may
overshoot under reactor delay; they are not hard real-time bounds. SDK specs
preserve completed delivery after later hygiene/grace failure.

`async:interop:streaming` uses the unchanged pinned connect-go graph in both
directions for all three streaming shapes, both codecs and codings over
h2c/TLS/mTLS. `falcon:interop:streaming` runs the Go client against actual Falcon
process workers and checks worker shutdown. These supplement the original unary,
GET, generated, cancellation and tail-drain leaves; they do not replace them.

`async:conformance` executes native client and Async server profiles.
`falcon:conformance` executes only Falcon server profiles. Exact inventories are
290/262 identity client/server and 268/246 gzip client/server, with zero expected
failures. Every run checks actual runner discovery, scheduled/received names,
passes and closed library/transport/server lifetimes. Source transitions and
actual canceled library results are recorded; socket interruption remains unknown
without controlled wire evidence. Original unary profiles and their 5 ms before-call,
200 ms response-delay and nil-deadline semantics remain independent and unchanged.
Both native conformance and streaming Go leaves belong to each backend's verify
aggregate and the existing two-Ruby CI jobs. No test results are cached.
`async:conformance:threaded` adds separate Connect and gRPC unary/server-stream
client profiles through `ThreadedTransport` from plain threads; see
[conformance](../conformance/README.md#threadedtransport-client-profiles).
`async:conformance:per-call` runs the same inventories through `PerCallTransport`
from plain threads and inside a reactor; see
[conformance](../conformance/README.md#percalltransport-client-profiles).
The Falcon-only `falcon:conformance:http1` leaf adds separate SS/CS server
profiles requiring 174 identity and 160 gzip passes. Root `verify` includes this
complete H1 gate, so use that pass for full-profile confirmation. Fresh exact
oversized CS selectors can be run separately for focused regression evidence;
do not weaken their original assertions or inventories.

`rbs:check` includes concrete generated streaming positives and exact negative
fixtures. `rbs:package` runs generated streaming network callers and a custom
streaming SPI under normal installed discovery outside the checkout, in both
package load orders. The [streaming guide](streaming.md#completion-policy)
documents the Connect tail policy and its compatibility tradeoff.

## HTTP/2 conformance baseline

This optional check measures changes in HTTP/2 behavior. A match includes
known failures and makes no claim of full compliance. It runs separately from
`verify` and the official Connect and gRPC profiles.

```sh
mise run h2spec
MISE_RUBY_VERSION=4.0.9 mise run h2spec
mise run async:h2spec
mise run falcon:h2spec
```

The tasks install their independent backend bundles and run `setup:h2spec`.
Mise locks the Linux x64 archive for
[summerwind/h2spec 2.6.0](https://github.com/summerwind/h2spec/releases/tag/v2.6.0)
by the SHA-256 observed through both release and API downloads. The release
does not supply a publisher digest. Only setup needs external network access.

[The runner](../scripts/h2spec.rb) starts one process per host and mode in
parallel. Each binds `127.0.0.1:0` and uses the assigned port. Both the standalone
Async Host and the in-process Falcon Server serve a native Connect echo. The
runner verifies it with a local RPC, then runs the full `--strict --timeout 2`
suite once on `/`. The two-second timeout applies to h2spec waits within a case.
Only TLS adds `-t -k` for a fresh self-signed certificate. Generic HTTP requests
need a fallback because they lack RPC framing. The native Protocol::HTTP and
Rack fallbacks return enough uncompressed data for the flow-control cases.
The 180-second target deadline covers startup, the suite and shutdown.

Each run prints a fresh directory under `vendor/h2spec/<Ruby>/`. Compare
`dryrun.log` with each target's `observed.json`, `h2spec.log`, `junit.xml`,
`exit` and `listener.log`. The listener logs the resolved backend gem versions.
The console report gives section and ordinal. The parser counts both
assertion failures and per-case `Error:` results as failures. JUnit labels
assertion failures as errors. The runner checks for the closing JUnit tag
because h2spec writes XML after printing the summary. It checks case titles
against `--strict --dryrun`, the failure recap and the summary. The runner
accepts exit 1 from h2spec only with a complete report that includes failures.
Missing, duplicate, malformed or skipped results, abnormal exits and signals
fail the task. All targets run even if one differs. The comparison flags
added and removed IDs and either direction of a pass/fail change.

### Reading the failures

[The inventory](../scripts/h2spec/baseline.json) combines common IDs with one
target-specific result. Both Rubies must match the same 147 cases. Async in
both modes and Falcon TLS pass 137 and fail 10. Falcon h2c passes 136 and
fails 11. All failures below belong to the
[`http2` group](https://github.com/summerwind/h2spec/tree/70ac2294010887f48b18e2d64f5cccd48421fad1/http2).
Numbers after the last slash are case ordinals. Classifications use the
observed async-http 0.107.0 and protocol-http2 0.30.0 sources, our
[connection](../gems/connectrpc-async/lib/connectrpc/async/connection.rb)
and [ingress](../gems/connectrpc-async/lib/connectrpc/async/ingress.rb).
The last frame h2spec prints need not be the frame that caused the failure.

Since 0.5.7, `5.1.1/2` and the 14 request-field cases (`8.1.2/1`,
`8.1.2.1/1–4`, `8.1.2.2/1–2` and `8.1.2.3/1–7`) pass. For an absent
stream below the highest ID seen, the server treats a request pseudo-header
as an attempt to open a new request. That fails the connection with
`PROTOCOL_ERROR`. Late trailers carry no pseudo-headers, so the server can
decode and discard them without keeping a history of stream IDs.
[Request field validation](support.md#http2-request-fields) resets malformed
requests with a stream `PROTOCOL_ERROR`. In `8.1.2.1/3` the second HEADERS
lacks END_STREAM. The [raw-frame specs](../gems/connectrpc-async/spec/server_request_fields_spec.rb)
also cover malformed trailers with END_STREAM.

**Our bugs**

- `8.1.2.6/1–2` declare one byte and send four or eight. Our
  `Stream#process_data` and `Ingress` defer the length check until the
  consumer reads EOF. The fallback can finish without reading the body,
  so neither mismatch produces the stream `PROTOCOL_ERROR` required on
  detection by [§8.1.1](https://www.rfc-editor.org/rfc/rfc9113#section-8.1.1).
  An early response itself is permitted.

**Upstream bugs**

- `5.1/8,11` send DATA after a peer reset or completed exchange.
  protocol-http2's `Connection#receive_data` accounts for the window and
  ignores closed IDs. We conservatively apply the DATA-specific
  [§6.1](https://www.rfc-editor.org/rfc/rfc9113#section-6.1) requirement
  for a `STREAM_CLOSED` stream error here. There is tension with §5.1's
  general permission to process closed streams minimally. Neither case
  tests racing DATA after the server sent a reset.
- `6.3/1–2` exercise stream zero and a four-byte PRIORITY frame.
  protocol-http2's `FRAMES` table ignores type 2. Despite deprecation,
  [§6.3](https://www.rfc-editor.org/rfc/rfc9113#section-6.3) still requires
  a connection `PROTOCOL_ERROR` and a stream `FRAME_SIZE_ERROR`, respectively.

**h2spec expectations that differ from RFC 9113**

- `3.5/2` fails only on Falcon h2c. The test sends an invalid preface.
  [ServerSession](../gems/connectrpc-async/lib/connectrpc/async/server_session.rb)
  uses async-http's `HTTP#protocol_for`, which selects HTTP/1 without the
  cleartext HTTP/2 signature. h2spec reads that response as HTTP/2 and
  reports unexpected EOF. [§§3.3–3.4](https://www.rfc-editor.org/rfc/rfc9113#section-3.3)
  allow identification by preface. This test assumes an HTTP/2-only
  connection before the listener has identified one.
- `5.1/9,12` send HEADERS after reset or completion. h2spec expects
  `STREAM_CLOSED`. [§5.1](https://www.rfc-editor.org/rfc/rfc9113#section-5.1)
  says an endpoint "MAY treat receipt of any other type of frame on a
  closed stream as a connection error ... of type STREAM_CLOSED" and
  permits minimal processing instead. Our server decodes the headers
  to keep HPACK synchronized, then discards them.
- `5.3.1/1–2` expect `PROTOCOL_ERROR` for self-dependency in HEADERS and
  PRIORITY. [§5.3.2](https://www.rfc-editor.org/rfc/rfc9113#section-5.3.2)
  deprecates the old scheme and §§6.2–6.3 omit that dependency check.
  protocol-http2 strips HEADERS priority data and ignores PRIORITY.

### Refreshing the inventory

Keep the first reports. Repeat the four targets on both Rubies and compare
IDs, outcomes and diagnostics. Investigate unstable results without retries
in the task or per-Ruby exceptions. Review each change against the pinned
cases, RFC and resolved backend sources. Edit the inventory and rationale
together only for verified changes, including fixes. For tool updates,
review the download hash, task pins, strict dry run and console format first.
Run `mise run test -- spec/h2spec_spec.rb`, `mise run check` and both full
h2spec commands again. The [manual workflow](ci.md#http2-conformance-baseline)
keeps the reports for comparison.

### The standalone engine

`mise run http2:h2spec` runs the same cases against the
[HTTP/2 engine](#http2-engine-development) over h2c and TLS, on its echo server
and without other ConnectRPC code. The listener waits 0.1 seconds before it
answers a request. Case `6.3/2` sends a malformed PRIORITY right after a whole
request, and a stream that already closed would ignore it. The results have an
entry of their own in the inventory, `http2`, which replaces the common list.
Each target passes 145 cases and fails only `5.3.1/1–2`, the self-dependency
check that RFC 9113 dropped ([target](plans/http2-engine.md#h2spec-target)). The
`h2spec` task and its workflow leave this engine out, as the engine's own CI job
runs it.

`mise run async:h2spec:owned` and `mise run falcon:h2spec:owned` run each host's
h2c and TLS targets with `CONNECTRPC_ASYNC_H2_ENGINE=owned`. Their results are
complete entries, such as `async-h2c-owned`, that take the place of the common
list. Three of them equal the engine's own: 145 pass, and `5.3.1/1–2` fail.
`falcon-h2c-owned` passes 144, as `3.5/2` fails there too: Falcon serves HTTP/1.1
on the same cleartext port and tells HTTP/2 by its preface. The CI jobs
`async_owned` and `falcon_owned` run both tasks on both Rubies.

## Lifecycle campaign

For event frequencies under sustained load, see the local
[load soak](#sustained-load-soak). The lifecycle campaign owns the assertions
about resource retirement.

The long-running lifecycle campaign repeatedly drives the native clients and
servers through connection churn and faults, then checks that everything they
own retires. It is non-gating and belongs to no `test` or `verify` task:

```sh
mise run async:soak     # Async H2 Transport, ThreadedTransport, PerCallTransport and Host
mise run falcon:soak    # Falcon HTTP/2 and HTTP/1.1 (HTTP1Transport, Net::HTTP)
mise run soak           # both, Async then Falcon
```

The campaign is exercised on Linux, locally and in CI. It counts descriptors
through `/dev/fd`, but RSS and the TCP ports and states in its diagnostics come
from `/proc`; without `/proc` it reports RSS as missing and descriptor targets
without socket details. Other platforms are untested.

[`scripts/soak.rb`](../scripts/soak.rb) runs `scripts/run.rb soak` for each
named package in turn, each in its own process group. A failed package does not
stop the next one, and the script exits non-zero if any package failed.
`scripts/run.rb soak` runs RSpec over `soak/**/*_soak.rb` with `soak/.rspec`,
which loads `soak/soak_helper.rb` instead of `spec_helper`, so SimpleCov never
starts. The scenarios (churn, GOAWAY drains, stream retirement,
stuck frames, slow peers, peer failure, TLS rotation, shutdown, keepalive and
refusal) and their invariants are specified in the
[campaign plan](plans/lifecycle-campaign.md). Shared HTTP/2 scenarios live in
`gems/connectrpc-async/soak/support/scenarios/` and run against both the Async
Host and Falcon; every private-state read lives in
`gems/connectrpc-async/soak/support/sampler.rb`, the one file to update when
library internals move.

Each scenario runs warmup rounds until two consecutive post-cleanup samples of
threads, `/dev/fd` entries and unfinished Async tasks (harness, peer and
ThreadedTransport owner reactors) are identical, at most three. Every measured
round must then settle its owned objects (client and server resources retired,
owner threads joined, registries and shared cancellation listeners empty) and
return exactly to that sample. Every call without its own cancellation source
carries the campaign's shared, never-cancelled token, also when it is expected
to fail. Admission, byte, socket, server connection and stream-buffer peaks are
sampled under established load against their configured caps, and a handler
ledger proves at-most-once execution. There are no tolerance bands. RSS and GC
live slots are reported, never asserted.

| Variable | Default | Meaning |
| --- | --- | --- |
| `CONNECTRPC_SOAK_ROUNDS` | 5 | Measured rounds per scenario |
| `CONNECTRPC_SOAK_DEADLINE` | 900 | Run deadline in seconds; raise it for runs well above the default rounds (CI uses 2,700 for 50) |
| `CONNECTRPC_SOAK_CLEANUP` | 60 | Seconds after the deadline before the process group is killed |
| `CONNECTRPC_SOAK_SEED` | random | Seed for scenario choices and RSpec order; always recorded |
| `CONNECTRPC_SOAK_ONLY` | none | Ruby regular expression matched against example descriptions |

Extra task arguments go to RSpec, for example
`mise run async:soak -- soak/drains_soak.rb` or
`CONNECTRPC_SOAK_ONLY="2a age drain|7 rotation" mise run falcon:soak`.

Reports go to `vendor/<pkg>/soak/<Ruby>/`: `campaign.jsonl` gains one line per
environment record, baseline, round and scenario as they happen, and the
supervisor renders `summary.md` from it, also after a hang. At the deadline the
supervisor sends TERM; the child records thread backtraces, Async task trees and
descriptor targets (TCP sockets with their ports and state) and exits with 124.
After the cleanup budget the supervisor kills the process group. Any failure,
deadline or kill exits non-zero. Reproduce a run with its recorded seed. Keep the
first failure of an intermittent result and its report; do not replace it with a
later pass. The next run for the same package and Ruby replaces the report, so
copy `vendor/<pkg>/soak/<Ruby>/` aside before rerunning.

`spec/soak_harness_spec.rb` runs in `async:test`. It plants a leaked descriptor,
thread, Async task, cancellation registration, unretired resource (also one
that only looks superseded), open round-scoped client, replaced reused
connection, duplicate handler execution, transient socket-cap overshoot,
over-cap retained stream bytes, ingress growth after a saturated window and a
leak in every warmup in small real
campaigns, and requires each to fail at its intended check. Only the poll that
detects a planted leak is shortened. Another control requires teardown to run
every cleanup after a failing one and report the first error.

## Benchmarks

The benchmark harness implements phases 1 and 2 and the fleet groups (D10) of
the [benchmark plan](plans/benchmarks.md). It is non-gating: CI runs its
self-test and the Go peer's tests, never a measurement.

```sh
mise run bench -- --list                       # groups, kinds and run counts
mise run bench -- warm-connect-16b-c8          # one group, 3 rounds
mise run bench -- warm-connect-1k-c8           # a primary group, 5 rounds
mise run bench -- primary                      # every primary comparison
mise run bench -- --rounds 1 --warmup 1 --window 2 'warm-*'
mise run bench -- --ruby 4.0.9 --yjit warm-connect-1k-c8
mise run bench -- --ruby 3.4.12,4.0.9 phase1   # both Rubies, one results directory
mise run bench -- --cpus client=0-1,server=2-3,driver=4-5 phase1
mise run bench -- --cpus server=0-1,driver=2-3 phase2   # the Ruby hosts
mise run bench -- --variant falcon-h1,falcon-h1-rack host-connect-1k-c8
mise run bench -- demo-grpc-web-hosts           # gRPC-Web against the hosts
mise run bench -- --plant driver=gzip_request host-connect-16b-c1
mise run bench -- --ruby 3.4.12,4.0.9 fleet     # one process, up to 1,000 peers
mise run bench -- --rounds 1 --warmup 1 --window 2 fleet-call-n100 push-one-n100
mise run bench -- --render vendor/bench/<dir>  # rerender summary.md
mise run bench:components                      # in-process component costs
mise run bench -- falcon-h1-16b-c1             # HTTP/1 watcher ablation
```

For a quick Falcon HTTP/1.1 check, run the native route alone in one short
round:

```sh
mise run bench -- --rounds 1 --warmup 1 --window 2 --variant falcon-h1 host-connect-16b-c1
```

Add `falcon-h1-rack` to `--variant` for the Rack fallback. This replaces the
retired `falcon:bench:http1`
([#318](https://github.com/jimeh/connectrpc-ruby/issues/318)).

`bench` builds the Go peer through `bench:peer`, which pins the same Go,
connect-go, grpc-go and protobuf versions as `interop/`, shares its module
cache and builds into `vendor/bench/go/`. The Ruby sides need the bundles of
the packages a selection uses: `setup`, `async:setup`, `hyper:setup` and
`falcon:setup`, with `MISE_RUBY_VERSION=4.0.9` for `--ruby 4.0.9`. Before
starting, the harness runs each requested Ruby (`ruby -v`) and loads each
needed package's library through the same launcher and bundle its sides use
(`bench/ruby/preflight.rb`), so an incomplete bundle or a missing hyper
extension fails up front with the task that fixes it. `--ruby` takes a comma
list: every selected group runs on the first Ruby, then on the next,
including its Go references and open-loop calibration, into the same
directory.

`phase1`, `phase2` and `fleet` select one matrix, `all` all three, and
`primary` the primary groups of all three; demonstrations run only by name.
Phase 2's hosts are `falcon-h1` (Falcon's native route over HTTP/1.1, Connect
only), `falcon-h1-rack` (Falcon's Rack fallback, Connect only), `falcon-h2`
(the same Falcon listener over HTTP/2) and `async-host`
(`ConnectRPC::Async::Host`), each under its package launcher's
`bench host_server` command (`bench/ruby/host_server.rb`) with its documented
defaults. `--variant` takes host ids too and keeps the Go references and pairs
the remaining entries need. `--no-references` leaves the Go reference runs out.

`--cpus` pins each role with `taskset`. The Go server, the Falcon host and
every phase 2 host take the `server` set; a Ruby client and the Go reference
client that stands in for it take the `client` set; the Go driver in the
Falcon and host groups and its Go reference driver take the `driver` set, or
the `client` set without one. The sets must not overlap, and each Go
process's `GOMAXPROCS` is its set's CPU count.

Each invocation writes `vendor/bench/<UTC timestamp>-<label>/`: the
`results.jsonl` records (run environment, every run, side and process
environment, group, calibration and supervisor records, each naming its
Ruby) and a rendered `summary.md` with one section per Ruby, since results
from different Rubies never merge. Its primary-comparison count sums every
Ruby's, and the supervisor record holds each Ruby's elapsed time and the
total. Records carry no hostname, user name or absolute path; a user or host
name shorter than three characters is redacted only as a whole token. Side
records keep counts and reconciliation aggregates; per-call records, server
ledgers, connection and dial lists and raw stderr go to
`vendor/bench/.work/<UTC timestamp>-<label>/`, beside the results directory
rather than inside it, and are removed once each run is reconciled. The
command exits 1 unless every run passed; the summary still lists the passed
runs and every failure with its side, calibration runs included. SIGINT and
SIGTERM stop the current run's processes and record the supervisor as
`interrupted`; any other error reaching the supervisor records it as
`aborted` with the reason. An error while building or reconciling one run
fails that run, naming its side or the supervisor, and the next run goes on.
`--out DIR`, here and on `bench:load-soak` and `async:hardening`, writes to a new
or empty directory instead.

Connection evidence comes from the scenario entry: a Go reference pairs each
call's local port with the server's connection (`port-paired`), a Ruby client
relies on the Go server's request ledger alone (`server-side`), and the
Falcon and host groups use the Go driver's dials (`driver-side`): each
per-call dial names the call whose transport made it and must carry exactly
that call, and a host's lifetime request total, counted by its entry hook,
must equal the driver's on-wire calls. Over HTTP/1.1 the Go driver caps its
pool at one connection per worker (`MaxConnsPerHost`). The cap applies to
every HTTP/1.1 driver, including phase 1's `go:h1-*` references and the
Falcon watcher groups' driver, so a phase 1 rerun no longer uses the driver
behind the committed phase 1 baseline, which ran uncapped. A run that records
no call, or completes none inside its window, fails. The Go server records
each request when it arrives and keeps one it has not finished as
`unfinished` after a bounded drain. Every ledger entry is checked, a call id
recorded twice fails the run, and each connection's request total must
match the entries that name it.

Throughput and latency count calls completed inside the nominal window. A
side's CPU, GC and allocation figures per call instead cover its resource
interval: each side reads its process CPU clock, GC counters and own
counters at both window marks in one bracket and divides by the calls it
completed between the two brackets' midpoints. A read can run late, for
example while a busy reactor holds the GVL, so the side records each
bracket's width and skew from the boundary, and the summary's "Resource
intervals" table shows the largest. Result tables show each run's slowest
call as `max`. User and system time come from
`/proc/self/stat` in a bracket of their own. The Falcon group's watcher
check compares lifetime totals: the unpatched server must start one watcher
per request it served, and the patched server none. A phase 2 host checks
every request in its Peer handler (`bench/lib/host_check.rb`) and records
each request's encoding at the core `Server` entry it reaches; the hook count
must equal the handler count, and each call id must reach the handler once.
A host request counts as served once its handler has built the response
message, before the host encodes and writes it, and the summary shows the
host's CPU per 1,000 calls beside the Go driver's.

Open-loop groups run their calls on a worker pool the size of the smallest
admission budget among the group's variants (128, from `ThreadedTransport`),
so a budgeted variant never rejects a call another would queue. A group
without a budgeted variant, such as hyper alone after `--variant`, uses the
calibration group's concurrency, and the run record says which applied. The
open-loop table reports facts only: offered and achieved rates, the backlog
at the window's end (queued for a worker or in flight), late starts (calls
that started more than 1 ms after their intended start, with the median and
maximum of those delays), outcome counts and percentiles. Each call's
deadline is an absolute expiry from its intended start, so neither the queue
nor request preparation extends it. A calibration that fails or completes no
calls in its window fails the open-loop groups it calibrates, with its
reason.

The summary claims a difference only from complete groups with at least
three rounds whose ranges do not overlap. A primary comparison, and an
attribution pair in a primary group, with fewer than five rounds is labelled
exploratory and carries no finding.

`phase1`, `phase2` and `fleet` each take hours with the default windows, so
use short `--warmup`/`--window` values and `--rounds 1` for smoke runs.

The fleet groups measure one Ruby process with 100, 500 or 1,000 peers. In the
`fleet-*` groups a Ruby client calls every server of a Go fleet
(`connectrpc-bench-peer fleet`), each on its own loopback port; in the `push-*`
groups a Ruby host pushes to held streams opened by a Go subscriber
(`connectrpc-bench-peer subscribe`). Completion and reconnect times are per
broadcast or cycle, and lower is better. `async-idle` and the
`fleet-streams-*` groups measure the memory of connectrpc-async's `Transport`
for the [engine gate](#http2-engine-gate) and are not compared with hyper. Each
group has its own warm-up and
window, which `--warmup` and `--window` override; the idle groups need a window
longer than their 10 s PING interval, and the broadcast and one-client push
groups one that holds a scheduled push. `--variant` also takes the entry ids
`--list` prints, such as `hyper-warm-t32`. A run fails unless every server or
client got every message exactly once, and the failure names the server or
client. A selection the machine's open-file or listen-queue limits cannot hold
is refused before anything starts. With `--cpus`, the Go fleet and the Ruby
push host take the `server` set, the Ruby client the `client` set and the Go
subscriber the `driver` set.

`--engine NAME` (`upstream`, the default, or `owned`) requests the HTTP/2 engine
of the connectrpc-async sides. The harness sets `CONNECTRPC_ASYNC_H2_ENGINE` for
every Ruby side, so a value in your shell has no effect. The variable is
development tooling, not a supported option. Each side reports the engine it
really uses for its role. The preflight refuses a package that uses another one,
and a run fails, naming the side, if its measured side does. A run record has
`engine` when its measured side uses connectrpc-async's HTTP/2: the Async client
variants, including the fleet's `async-idle` and `async-streams`, `async-host`
and `falcon-h2`. `owned` serves the server role only, so under it a server side
reports `owned` and a client side `upstream`, and the preflight expects that
pair. `bench:load-soak` takes the same option and runs every lane on either
engine.

`--plant ROLE=KIND` (repeatable, development only) injects a fault into every
selected run to check that the harness catches it on real sides:
`server=corrupt` or `server=status` (the Go server or Ruby host corrupts a response or fails
every call; the Go driver or Ruby client is named) and
`driver=corrupt_request` or `driver=gzip_request` (the Go driver corrupts or
gzips its requests; a Ruby host's request check names the host, and a Go
reference run names its driver). The fleet groups take `server=corrupt` and
`server=status` on the Go fleet, `client=miss`, `client=duplicate` and
`client=extra_connection` on the Ruby client, `server=miss` and
`server=duplicate` on the Ruby push host, and `driver=missing_stream` on the
Go subscriber. When both sides fail, the run keeps both
failures and names the side whose request check failed. The settings record
the plant, and the summary marks the run as planted and not a baseline. Not
every side takes a plant: a Ruby client's run has no Go driver, so it takes
only `server` plants, and the Falcon watcher host takes only `driver` plants.
A selection with any run that a requested plant cannot reach, after
`--variant`, is rejected before anything starts, with the groups, entries and
role it misses.

Committed baselines belong in `bench/results/<YYYY-MM-DD>-<label>/`, with
the phase's D8 findings in `findings.md` beside them and the evidence runs
those findings cite (demonstrations, component measurements) in sibling
directories; pass a baseline with `--baseline` to list version drift. Other ad hoc runs stay in
`vendor/bench/`.

`spec/bench_harness_spec.rb` is the harness self-test. It drives the real
supervisor against stub sides that plant wire, control-protocol, connection
and timing faults, and requires each to fail with the right side and kind.
It also signals a stub supervisor (`bench/stubs/runner.rb`): after SIGTERM the
record says `interrupted` and no side process survives, and after SIGKILL the
results directory holds only `results.jsonl`. It runs in the ordinary `test`
task in about two minutes. `spec/bench_fleet_spec.rb` does the same for the
fleet groups in about another minute. `bench:peer` runs the Go
peer's own tests, which count and assign connections against the real
connect-go and grpc-go servers.

### Sustained load soak

The [load soak](plans/load-soak.md) measures how often HTTP/2 events overlap
under loopback traffic. It also runs a steady HTTP/1.1 Rack echo for memory
observations. Run it locally on Linux with the core, Async and Falcon bundles
installed for the selected Ruby. The task builds the pinned Go peer and runs
real-socket probe controls in separate package processes before any load.
These processes suppress SimpleCov output so the controls leave the Async
and Falcon coverage reports intact.

```sh
mise run setup ::: async:setup ::: falcon:setup
mise run bench:load-soak
MISE_RUBY_VERSION=4.0.9 mise run setup ::: async:setup ::: falcon:setup
MISE_RUBY_VERSION=4.0.9 mise run bench:load-soak -- --duration 300 --roll-every 60 --seed 342
```

The default checks operation with 20 seconds per workload and a roll every
6 seconds. Both options take positive whole seconds, with the roll interval
shorter than the duration. The second invocation measures 20 minutes in
total. Use a clean checkout and a quiet machine for a recorded run. Each
workload warms up for one second and joins the clients. The clients switch
to fresh counters. The server waits up to four seconds for outstanding
warm-up work to finish before clearing its counters. The relay keeps the
initial socket pairs.

Call deadlines are four seconds. Listener retirement has three seconds of
grace and a separate seven-second supervisor deadline to observe completion.
A forced drain is recorded. A hung process, failed control, corrupt payload,
missing evidence or a caller group that starts no new calls for more than
five sampled seconds stops the run with a nonzero exit.

Deadlines can free callers to start more calls even when none succeed.
The summary flags each caller group whose cumulative successes stay flat
for more than five seconds across consecutive measurement samples. It
shows the first and last flat sample and the next sample if it shows
recovery. Counts span generation switches. Warm-up, gaps in the samples
and post-load completions do not extend an interval. These observations
do not fail the run.

The task prints its directory under `vendor/bench/load-soak-*/`. It streams
sanitized events to `events.jsonl` and writes `summary.md` even on failure.
The summary checks the settings, controls, workload schedule, samples
and final counts before reporting a pass. A partial run retains the last
readable observations.
Private stderr stays in `vendor/bench/.work/<run>/`. For a recorded run,
copy the events and summary to `bench/results/<date>-load-soak/` and add
findings, limits and the reproduction commands.

Read the results with these boundaries in mind.

- A single Async Transport sends 5% three-message client streams against
  connect-go. The other calls are unary. The Go driver sends unary Connect
  protobuf directly through `net/http` so it can cancel immediately after
  headers, including on its dedicated 192 KiB fallback GETs. Falcon HTTP/2
  splits its 64 callers evenly between the two clients. HTTP/1.1 uses a
  separate pool of one connection per Go caller, without injected faults.
- Each HTTP/2 server generation counts its actual traffic. The client starts
  a new counting interval when notified of a relay switch. Calls stay with
  their start interval, stream observations with the attempt and GOAWAYs
  with their arrival interval. A retry decision counts against the refused
  attempt. The retry head counts in the interval when the retry starts.
  Rates use the recorded switch times. Calls can cross a switch and finish
  after the window. A repeated Go acquisition is distinct from a repeated
  header write. Neither proves handler execution.
- For Ruby HTTP/2 fallback responses, `pending` counts bodies from wrapping
  through the end of close, including reads and writes. `closing` counts
  only bodies inside close, which can outlast END_STREAM. Each sample gives
  the current counts for each listener. `retiring_pending` and
  `retiring_closing` capture the listener when shutdown starts. The
  `_at_drain` and `_at_expiry` counters sum the corresponding observations
  on each connection at drain start and grace expiry, before forced cleanup.
  Preflight holds a read and a close separately through expiry.
  The HTTP/1.1 Rack workload has no stream or fallback body gauges. The
  summary omits the placeholder zeros in older Rack records.
- The seed selects synthetic faults by call ID. Selection, injection, resets
  observed by Ruby and logical outcomes have separate counts. The same seed
  cannot reproduce scheduling. Zero events with no opportunities give no
  frequency estimate. Credit waits can repeat on one output. The last
  refused stream ID and GOAWAY cutoff are examples within a connection.
- Samples include RSS in KiB, Ruby live slots and old objects or Go heap
  bytes, and GC counts. The last sample follows a full GC. On x86-64 glibc
  with Fiddle and `mallinfo2`, `uordblks` and `fordblks` give allocated and
  free arena bytes, and `hblkhd` the large blocks that glibc maps one by one.
  Ruby's heap pages are in none of them; `live_slot_bytes` is the part of those
  in use. Missing fields are marked unavailable. RSS alone cannot
  establish retention. There are no memory or error-rate thresholds.

CI checks the core accounting and Go peer only. The relay, probes and
synthetic faults affect throughput, so use the benchmark matrix for
comparisons.

### Hardening probes

The [hardening probes](plans/hardening-probes.md) send bounded hostile HTTP/2
and HTTP/1.1 traffic to this repository's own Async and Falcon hosts on
localhost and record whether each pass condition held. They run locally on Linux
and are not gating. Failed conditions are expected on today's engine, and the
task still exits 0 unless a probe could not be measured.

```sh
mise run async:hardening -- --list
mise run async:hardening -- --probe rapid-reset --host async --configuration default
mise run async:hardening -- --cpus "server=0-1,driver=2-3" --label baseline   # about 45 minutes
mise run async:hardening -- --ruby 3.4.12,4.0.9 --strict                       # fail on a failed condition
mise run async:hardening -- --render vendor/bench/<dir>                        # rerender summary.md
```

`--ruby 4.0.9` needs `MISE_RUBY_VERSION=4.0.9 mise run setup ::: async:setup :::
falcon:setup` once. `--engine` works as it does for `bench`. Results go to
`vendor/bench/hardening-<UTC timestamp>-<engine>/`. Run nothing else heavy
meanwhile, because the latency condition compares windows a few seconds apart.

`spec/bench_hardening_spec.rb` tests the verdicts and the supervisor with stub
sides, and the Go peer's `bench/peer/hardening_test.go` tests the bounds and
outcomes. Neither starts a Ruby host.

### HTTP/2 engine gate

`bench:gate` measures what the
[engine gate](plans/http2-engine.md#gono-go-gate-for-flipping-the-default) asks of
the benchmarks, and compares the engines. It runs locally and is not gating.

```sh
mise run bench:gate -- run --list                        # every unit, with estimated times
mise run bench:gate -- run vendor/bench/gate-baseline \
  --cpus "client=0-1,server=2-3,driver=4-5" --machine desk
mise run bench:gate -- run vendor/bench/gate-baseline \
  --cpus "client=0-1,server=2-3,driver=4-5" --machine desk --settle
mise run bench:gate -- run vendor/bench/gate-server \
  --cpus "client=0-1,server=2-3,driver=4-5" --machine desk \
  --engines upstream,owned,owned,upstream \
  --items server,memory,soak,hardening --groups "host-*,push-*"
mise run bench:gate:report -- vendor/bench/gate-baseline # writes gate.md, also from a partial run
```

`--engines` names the engine of each pass. `upstream,upstream`, the default, is
a baseline, which shows how far two equal passes drift apart.
`upstream,owned,owned,upstream` is a comparison. The passes of one group run back
to back, then those of the next. A pass covers these items on each Ruby (both by
default), and `--items` selects some of them:

| Item | Measures |
| --- | --- |
| `server` | `async-host` and `falcon-h2` in the `host-*` and `host-fresh-*` groups |
| `client` | `threaded` in the `warm-*` groups and `per-call` in the `fresh-*` groups |
| `memory` | both hosts in `push-idle-*` and `push-broadcast-*`, and the Async client in `fleet-idle-*` and `fleet-streams-*` |
| `soak` | `bench:load-soak`, for both servers' memory after the final GC; each round is one soak of 20 s |
| `hardening` | the whole `async:hardening` matrix, once per engine |

`server` and `client` measure only the groups that the gate
[compares](plans/http2-engine.md#compared-groups), 12 of each. `--full` adds the
rest of the matrix, 26 of each, and the report names the set. A `gate.json` without
a `full` setting is from before the smaller set and measured the whole matrix. A
baseline takes about 6.5 hours and a comparison of both roles about 13, or 9.5 and
19 with `--full`, so a run can be interrupted and
continued by repeating the command. The passes of a group count only together: if
one fails or is interrupted, the next run measures all of them again. Every
attempt has its own directory, `DIR/attempts/<block>/<attempt>/<unit>/`, where a
block is all passes of a group's first rounds, of its added rounds or of one
repeat, or one probe run. Nothing in it is overwritten, and a complete block is
never measured again, except a probe run by name (below). `DIR/gate.json` records
the settings, the source, the machine, and every attempt with its times, load
average, outcome and a digest of its results. If results go missing or change,
also those of a failed or killed unit, neither `run` nor the report continues.
After a kill in the second before a tool writes its first record there are none to
keep, and the message says what to do. Leave `DIR` alone while a gate runs: results
deleted within about half a second of their start are not missed.

A gate runs from one clean checkout. It records the revision, the ignored
`Gemfile.lock` files and the built Go peer, checks them before and after every
unit, and refuses a checkout with local changes or another machine. Leave the
checkout alone until the run is done. A tool's results count only when they show
a finished run of that unit on that source, engine and CPU set, with every figure
(`bench/lib/gate/evidence.rb`). The soak's figures include `mallinfo2`, which needs
glibc on x86-64. Go reference runs are left out, since nothing here depends on
them.

The report compares a cell only with itself: one Ruby, group, variant and TLS
mode. The [measurement rules](plans/http2-engine.md#measurement-rules) say when a
group needs more rounds or has to be repeated. `--settle` applies them to the
results so far and then measures what they ask for, so nobody chooses the groups.
Run it once everything is measured, and again for as long as the report prints
its command.

| Cell | Meaning |
| --- | --- |
| `pass`, `fail` | Final; `kept` if the group was then repeated for another cell, and the report says if the repeat contradicts it |
| `baseline` | Both passes are upstream, so there is nothing to compare |
| `needs more rounds` | The group drifted or is close to a limit with 3 rounds |
| `inconclusive` | An engine's passes still differ by over 5% with the added rounds |
| `not measured` | Evidence is missing or was refused; the report says why |

The limits are in `bench/lib/gate/verdict.rb`. The soak's RSS and its number of
live slots are shown as `not judged`. The hardening section lists the
probes' own verdicts, every sibling p99 before and during the attack for both
engines side by side, and which conditions differ between the engines, without a
verdict of its own. A probe run can be repeated only by name and with a written
cause, for example `--rerun-probes pass1-3.4.12-hardening --cause "the VM paused"`.
The report then shows the cause beside the probes that had failed before.

`--rounds` other than 3, or no separate CPU sets for client and server, is fine
for a smoke run. The report says that the result is then no gate evidence, and
names what `--ruby`, `--items` or `--groups` left out.

Once started, a run needs no network. The task itself checks the Go modules
first, which needs none either when they are in the module cache.

`--groups` limits the bench items to some groups, for a smoke run or for one
role. It selects from the gate's groups, or from all of them with `--full`. A pass on `owned` is refused before it starts if a selected role has no
owned engine yet. The `memory` item covers both roles (the `push-*` groups are
the server's), and so does `soak`. The load soak has no CPU pinning.

`spec/bench_gate_spec.rb` tests the order, resuming, the evidence check and the
verdicts with stub tools and synthetic results.

## Official browser development

`mise run browser:setup` installs development-only tools under `vendor/browser`;
ordinary core setup installs no JS runtime or browser. Linux x86_64 on Ubuntu
24.04 is the audited platform. Python 3's standard ZIP support and tar extract
checksum-verified official archives without OS dependency installation. Exact
artifact hashes and primary publication dates live in `browser/artifacts.json`.
Bun 1.4.4 manages a frozen five-package lock and bundles an ESM entry to IIFE.
Node 24.22.1 executes Playwright 1.64.1 with Chromium 156.0.8078.4. grpc-web 2.1.1
and google-protobuf 4.0.3 are development-only. All pins exceed seven days.

`browser:generation:build` and `browser:generation:check` use official protoc
36.2, protoc-gen-grpc-web 2.1.1 and protoc-gen-js 4.0.3 binaries. Generated
binary/text clients, protobuf messages and canonical Any/Status remain untouched
by hand. `browser:test` exercises actual cross-origin generated browser clients
against real Async, Falcon and native Rails fixtures. `browser:verify` combines
generation parity and the collected browser suite. The two Browser gRPC-Web CI
leaves run on Ruby 3.4.12 and 4.0.9 without replacing existing checks.

Playwright explicitly uses `chromiumSandbox: false` for its owned local process
and `ignoreHTTPSErrors: true` for fixture TLS. No host security or trust setting
changes. These browser TLS calls do not establish verified authentication; the
SDK/mTLS focused specs separately verify peer identity on native H2 and Falcon
H1. No screenshots, shared browser sessions or uploads are required.

The separate `browser/reference` Go module wraps the existing official generated
grpc-go service with improbable-eng/grpc-web 0.15.0 for independent text browser
controls. Audited compress 1.20.1/cors 1.11.1 pins keep its old default graph out
of use; core and existing Go graphs are unchanged. The same executable uses
existing connect-go 1.21.1 for independent binary unary/stream wire controls.
Caches, executables, browser output and fixture logs stay in `vendor/browser`.

`async:conformance:web`, `falcon:conformance:web` and `rack:conformance:web` run
separate exact binary inventories of 138 H2 unary/SS, 276 H1/H2 unary/SS and 37
portable plain-H1 unary cases. Each validates actual runner names, dispatch,
wire arrivals, processing, observer completion and shutdown. The official runner
has no text axis. Existing Connect/native-gRPC inventories remain independent.

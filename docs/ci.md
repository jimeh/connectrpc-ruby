# CI

The workflow runs on pull requests, pushes to `main`, manual dispatch and a
daily schedule (04:37 UTC), on Ubuntu 24.04 unless a row names another runner.
It has 86 checks: `CI scope`, nine core, two optional Rails, four optional
HTTP/2, two optional Rack, two optional in-process testing, two optional RBS,
four Falcon, two OpenTelemetry, two Prometheus, two Yabeda, two health, two
Sentry, two browser gRPC-Web, ten lowest-allowed dependency checks, one
runnable-examples check, 36 [hyper transport](#optional-hyper-lanes) checks and
`CI result`. Every check after `CI scope` waits for it and runs only when it
selects that check (see [scoped jobs](#scoped-jobs)), and `CI result` waits for
every other job. There is no serial cache primer. Apart from those two, only
the hyper archive workflow's smoke, candidate and `Verified` jobs and the
Windows job wait for other jobs, because they need the cross-built gems:

| Check | Ruby | Canonical commands |
| --- | --- | --- |
| CI scope | 3.4.12 | `mise run ci:scope` |
| Static | 3.4.12 | `mise run check:static` |
| Specs | 3.4.12, 4.0.9 | `mise run syntax`, then a separate `mise run test` step |
| Package | 3.4.12, 4.0.9 | `mise run generation:check`, then `mise run check:package` |
| Go interoperability | 3.4.12, 4.0.9 | `mise run fixture:check`, then `mise run test:interop`, then `mise run bench:peer` |
| Official conformance | 3.4.12, 4.0.9 | `mise run test:conformance` |
| Rails 8.1 | 3.4.12, 4.0.9 | `mise run test:rails`, `generation:check:rails`, `check:package:rails` with `RAILS_LANE=8.1` |
| Lowest allowed async, falcon, rack, rails, otel, prometheus, yabeda, health, sentry, hyper | 3.4.12 | `mise run floors:<leaf>` |
| Async specs/package | 3.4.12, 4.0.9 | `mise run async:test`, `mise run async:package`, `mise run async:conformance`, `async:conformance:grpc`, `async:conformance:http1`, `async:conformance:threaded`, `async:conformance:per-call` |
| Async Go interoperability | 3.4.12, 4.0.9 | `mise run async:interop`, `mise run async:interop:streaming`, `async:interop:http1`, `async:interop:grpc`, `async:interop:keepalive` |
| Rack specs/check/package | 3.4.12, 4.0.9 | `mise run rack:test`, `mise run rack:check`, `mise run rack:package` |
| In-process testing | 3.4.12, 4.0.9 | `mise run testing:verify` |
| RBS source/API/package | 3.4.12, 4.0.9 | `mise run rbs:check`, then `mise run rbs:package` |
| Falcon specs/package | 3.4.12, 4.0.9 | `mise run falcon:test`, `mise run falcon:package`, `mise run falcon:conformance`, `falcon:conformance:grpc`, `falcon:conformance:http1` |
| Falcon Go interoperability | 3.4.12, 4.0.9 | `mise run falcon:interop`, `mise run falcon:interop:streaming`, `falcon:interop:grpc` |
| OpenTelemetry integration/package | 3.4.12, 4.0.9 | `mise run otel:verify` |
| Prometheus metrics | 3.4.12, 4.0.9 | `mise run prometheus:verify` |
| Yabeda metrics | 3.4.12, 4.0.9 | `mise run yabeda:verify` |
| Health service | 3.4.12, 4.0.9 | `mise run health:verify`, then `health:interop` on the owned HTTP/2 engine |
| Sentry tracing | 3.4.12, 4.0.9 | `mise run sentry:verify` |
| HTTP/2 engine | 3.4.12, 4.0.9 | `mise run http2:verify`, `mise run http2:interop`, `mise run http2:h2spec` |
| Async on the owned HTTP/2 engine | 3.4.12, 4.0.9 | `mise run async:test:owned`, `mise run async:h2spec:owned`, `async:conformance server`, `async:conformance:grpc server`, `async:conformance:web`, `async:interop`, `async:interop:streaming`, `async:interop:grpc`, `async:interop:keepalive` |
| Falcon on the owned HTTP/2 engine | 3.4.12, 4.0.9 | `mise run falcon:test:owned`, `mise run falcon:h2spec:owned`, `falcon:conformance`, `falcon:conformance:grpc`, `falcon:conformance:web`, `falcon:interop`, `falcon:interop:streaming`, `falcon:interop:grpc` |
| Browser gRPC-Web | 3.4.12, 4.0.9 | `mise run browser:verify`, then `browser:test` on the owned HTTP/2 engine, `async:conformance:web`, `falcon:conformance:web` and `rack:conformance:web` |
| Runnable examples | 4.0.9 | `mise run example:verify` |
| Hyper specs, interop and package | 3.4.12, 4.0.9 | `mise run hyper:verify` |
| Hyper MSRV | 3.4.12 | `mise run hyper:msrv` (Rust 1.85.0) |
| Hyper gems / Build, per archive (8 platform gems and the source gem) | 3.4.12 | `HYPER_CROSS_TWICE=1 mise run hyper:cross` with `PLATFORM`, uploaded as `connectrpc-hyper-<platform>` |
| Hyper gems / Smoke, Linux glibc (x86_64 and native arm64 runners) | 3.4.12, 4.0.9 | `scripts/install_smoke.rb` against the downloaded gem |
| Hyper gems / Smoke, musl (x86_64 and arm64) | `ruby:3.4-alpine`, `ruby:4.0-alpine` | `scripts/install_smoke.rb` inside the image |
| Hyper gems / Smoke, darwin (macOS 15 arm64 and Intel) | 3.4.12, 4.0.9 | `scripts/install_smoke.rb` |
| Hyper gems / Smoke, mingw-ucrt (Windows Server 2025 x64, Windows 11 arm64) | 3.4.12, 4.0.9 | `scripts/install_smoke.rb` |
| Hyper gems / Smoke, source gem | 3.4.12, 4.0.9 | `mise run hyper:smoke:source` (Rust 1.98.0) |
| Hyper gems / Check the release candidate | 3.4.12 | `mise run release:build` against every downloaded archive and smoke record |
| Hyper gems / Verified | none | Fails unless every build, smoke and candidate job succeeded |
| Hyper gem x64-mingw-ucrt and aarch64-mingw-ucrt on Windows (Windows Server 2025 x64, Windows 11 arm64) | 3.4, 4.0 | Install smoke, then the applicable specs and Go interop subset against the artifact |
| CI result | 3.4.12 | `mise run ci:result` |

Each matrix has `fail-fast: false`. Every check runs its commands on cache
hits too. Package isolation still installs cached `.gem` artifacts offline and
exercises default JSON and Net::HTTP. Interop still verifies modules and builds
with readonly dependencies before its 18 original identity cases, separate generated
Ruby path and 40 gzip cases. Conformance regenerates descriptors and separately
executes the identity profile (96 client/90 server actual passes, including GET)
and gzip profile (88 client/82 server actual passes). All 184 client and 172 server
cases must pass with zero expected failures; cancellation uses actual source,
request-write and socket cleanup evidence. Existing canonical commands
cover both portions without new jobs or matrix axes. Product, generator and harness specs remain
part of Specs; CI guard specs cover task and runtime boundaries.

## Scoped jobs

The `CI scope` job runs [`scripts/ci_scope.rb`](../scripts/ci_scope.rb)
through `mise run ci:scope` and writes two outputs: `jobs`, a JSON list of the
selected job ids, and `floors`, the selected lowest-allowed leaves. Every other
job needs `scope` and has `if: contains(fromJSON(needs.scope.outputs.jobs),
'<job id>')`; the lowest-allowed matrix expands from `floors`, and its `if`
skips the job before an empty list reaches the matrix. Static is always
selected. The job summary lists each changed file with the jobs it selects;
a path with control characters or invalid UTF-8 prints escaped and quoted so
it cannot break the table, and inside Actions the printed selection sits
between `::stop-commands::` markers, so no path can issue a workflow command.

The changed files come from the event:

- `pull_request`: the checkout (`fetch-depth: 2`) is GitHub's merge commit.
  It must have exactly two parents, and the diff runs from its first parent,
  the base, to the merge commit.
- `push`: the diff runs from `github.event.before` to `github.sha`. When the
  checkout lacks `before`, the script fetches that one commit from `origin`.
- `schedule`, `workflow_dispatch` and any other event select every job.

The script reads `git diff --raw -z --no-renames`, so a rename is a deletion
and an addition. It selects every job, failing open, for an unknown path, a
zero or malformed `before`, a `before` it cannot fetch, a pull request checkout
that is not a two-parent merge, an empty diff, a status other than added,
modified or deleted, a symlink or submodule on either side of the change
(including a deleted one), a path that is not valid UTF-8, and any git
failure. A bug that
makes the script raise fails `CI scope` instead, which skips every gated job
and fails `CI result`.

Each changed path selects jobs by the first matching class:

| Paths | Jobs |
| --- | --- |
| Added or modified `docs/**`, root `*.md`, `img/**` and `gems/<package>/README.md` | Static; also Specs for the installation guides of every [release unit](releasing.md#release-units), which root specs read |
| Top-level `spec/*_spec.rb` | Static, Specs |
| `typecheck/**` other than `archive.rb` | Static, Specs, RBS; `typecheck/cache_platform.rb` also Runnable examples, whose cache key uses it |
| `browser/**` | Static, Specs, Browser gRPC-Web |
| `.github/.release-please-manifest.connectrpc-http2.json` | Static, Specs |
| `bench/**` | Static, Specs (the harness self-test), Go interoperability (`bench:peer`) |
| `gems/<package>/**` | Static, Specs, RBS and every job that exercises an affected package |
| Everything else, including `lib/`, `sig/`, `exe/`, gemspecs, Gemfiles, Mise configuration, `Rakefile`, `scripts/`, `.github/`, `conformance/`, `interop/`, `rbs/`, `third_party/`, `examples/`, spec support and fixtures, `typecheck/archive.rb`, `gems/connectrpc-hyper/scripts/platforms.rb` (ReleaseTrain loads it), deleted docs, and any `gems/` path outside a package directory (an unknown directory, its README, or `gems/connectrpc/`) | Every job |

A deleted doc runs everything because gemspecs list docs and READMEs by name.
Package checks assert shipped doc names, not content, and Static's
`release:check` checks guide snippets, so edited docs need neither.

`CIScope::JOBS` maps each job to the packages its bundles or files exercise:
`Package` covers core and the health gem's vendored schema, Browser gRPC-Web
the OTel, Async, Falcon and Rack bundles, and Runnable examples the Rack,
Async, Falcon and Rails 8.1 lane bundles. A package change affects that package
and every package whose transitive `path:` dependencies include it. The script
derives that graph from each package's `Gemfile` and `gemfiles/*.gemfile`,
never from a hand-written list, and fails on a `path:` it cannot resolve to a
package. The root Gemfile's development dependency on Rack means a Rack change
also runs the core jobs. Edges into the core gem are dropped, because a core
change already runs everything. Each affected package with a lowest-allowed
leaf runs that leaf.

A release PR that bumps at least one version file and changes only
`CHANGELOG.md`, `.github/.release-please-manifest.json` and version files,
where each version file changes only its numeric `VERSION = "x.y.z"` literal, runs Static,
Package, Rails, RBS and Hyper gems. Those cover the train agreement (`release:check`), the core and
Rails package checks, `rbs:package` (every gem's archive offline) and the hyper
archive builds and release candidate. Any other file in the diff classifies
every file by the rules above, so a minor release PR, which also prepares the
installation guides, runs everything. Without a version file the normal rules
apply too: `CHANGELOG.md` alone runs Static, and the manifest runs everything
as a `.github/` path.

The HTTP/2 engine's release PR needs no such set. It changes the engine's own
manifest, which has a path rule, and its changelog and version file, which are
package files. Together they run Static, Specs, RBS, HTTP/2 engine and the jobs
that name the engine: `async_owned`, `falcon_owned`, `health` and
`browser_grpc_web`. The Async, Falcon, OpenTelemetry and health bundles have the
engine as a path gem that only `CONNECTRPC_ASYNC_H2_ENGINE=owned` loads, so
`CIScope::OPT_IN_PATHS` keeps an engine change from selecting every Async
dependent.

`CI result` runs with `if: always()` after every job and is the check to
require. It runs `mise run ci:result`
([`scripts/ci_result.rb`](../scripts/ci_result.rb)), which fails unless
`CI scope` succeeded with a job list that includes Static, every selected job
succeeded, and every unselected job was skipped or succeeded. Besides `scope`,
its `needs` must name exactly the jobs in `CIScope::JOBS`. When Hyper gems is selected, its
`verified` output must be `true`. Because a job's `needs` result can read
success while one of its matrix legs was cancelled, it also lists the run's
jobs from every attempt through the REST API (`actions: read`) and fails if
the newest attempt of any job other than itself ended other than success or
skipped. A job can appear under several attempts (a re-run of failed jobs
also lists the jobs it did not repeat under its new attempt), and only each
job's newest attempt counts. Records older than the newest `CI scope` attempt
are ignored, because re-running the scope re-runs or re-skips every gated job.
It re-reads that
list for up to 60 seconds while jobs are still pending, then fails with the
last observed state. Each page request is retried twice after a server error
or a dropped connection. A page that still fails with a server error is
requested again at half the page size, down to 25 jobs per page, because a
re-run run's list can make one page of 100 fail every time while smaller pages
of the same jobs succeed. The table it prints, also in the job summary, shows each
job's selection, result and verdict.

To force a full run, dispatch the workflow manually or change a path that
selects every job, such as a file under `.github/`. Preview a range locally with
`mise run ci:scope -- BASE HEAD`. A new CI job or gem needs a `CIScope::JOBS`
(and, for a lowest-allowed leaf, `CIScope::FLOORS`) entry; `spec/ci_scope_spec.rb`
fails until the mapping, the job's `needs` and `if`, and `CI result`'s `needs`
agree with the workflow.

## Fresh dependency resolution

Own-gem development locks are not committed, so every job resolves the newest
versions its Gemfile and gemspecs allow, within the three-day Bundler cooldown
(`cooldown: 3` in the Gemfiles and `BUNDLE_COOLDOWN=3` for Appraisal lanes and
adapter jobs). No job sets `BUNDLE_FROZEN`; the runtime guard rejects
`BUNDLE_FROZEN`, `BUNDLE_DEPLOYMENT` and `BUNDLE_LOCKFILE`. Generated locks are
ignored, so the workspace-clean steps still pass. The daily schedule catches
upstream releases that break either the newest or the lowest allowed versions.
The concurrency group includes the event name, so a scheduled run and a push
to `main` do not cancel each other. GitHub disables scheduled workflows in a
public repository after 60 days without repository activity; if that happens,
re-enable the workflow in the Actions tab.

The lowest-allowed matrix runs `floors:async`, `floors:falcon`, `floors:rack`,
`floors:rails` (Rails 8.1 lane), `floors:otel`, `floors:prometheus`,
`floors:yabeda`, `floors:health`, `floors:sentry` and `floors:hyper` on Ruby
3.4.12. Each task sets
`CONNECTRPC_DEPENDENCY_FLOORS=1`, generates its ignored wrapper Gemfile,
installs it, asserts every runtime dependency resolved exactly at its declared
floor, then runs
that package's specs and installed-package check. `floors:async` ends with
`release:compatibility`, which has
[nothing to check yet](releasing.md#order-between-units). Because the
wrapper does not exist before the task runs, these jobs disable the setup-ruby
bundle cache and install from the registry each time. The hyper leaf alone adds
libclang, a C compiler and setup-go (steps gated on the leaf) and installs the
pinned Rust through `hyper:toolchain`, which `hyper:tools` depends on. See
[development](development.md#fresh-resolution-and-the-lowest-allowed-lane).

## Pins-lifted canary

A separate workflow, [`canary.yml`](../.github/workflows/canary.yml), runs
daily at 05:17 UTC and on manual dispatch only, so it never gates a pull
request or `main`. Its three-leaf matrix runs `mise run canary:async`,
`mise run canary:falcon` and `mise run canary:hyper` on Ruby 3.4.12, with
`fail-fast: false` and a 60-minute job timeout. It uses the same pinned actions and environment as the
lowest-allowed jobs and disables the setup-ruby bundle cache, because each task
generates its ignored `Gemfile.canary` and installs into `vendor/<pkg>/canary/`.

Each leaf lifts the remaining third-party patch pins (async-http and
protocol-http2 today) to their newest releases below the next major, prints
which dependencies resolved beyond their pin, then runs the upstream contract
spec and the rest of the suite under separate wall-clock deadlines. The job
summary names the result of each phase: passed, timeout (hang), contract guard
failure with each broken contract, boot failure, or the failing examples. A red
canary run is a signal to investigate before bumping a pin, not a CI failure to
fix on `main`. A failing scheduled run also opens or updates a
[scheduled run alert](#scheduled-run-alerts) issue.

The hyper leaf has no gem pins to lift. It copies the checkout into
`vendor/hyper/canary/tree`, runs `cargo update` on that copy's `Cargo.lock`,
reports every crate it changed (also in the job summary), then compiles the
extension and runs the hyper specs in the copy. The tracked tree stays clean;
a green run is the evidence for `hyper:cargo:update`, subject to the seven-day
age rule. See [development](development.md#pins-lifted-canary). Like the CI
schedule, GitHub disables this scheduled workflow after 60 days without
repository activity.

## Newest-releases canary

[`canary-newest.yml`](../.github/workflows/canary-newest.yml) runs daily at
05:47 UTC and on manual dispatch only, so it never gates a pull request or
`main`. Its matrix runs `mise run canary:newest:async` and
`mise run canary:newest:falcon` on Ruby 3.4.12, with the pins-lifted canary's
pinned actions, environment, read-only token and 60-minute job timeout.

Every other bundle waits three days before it takes a new release, so other CI
can miss a release that already breaks users. This workflow resolves the
async-family gems without that cooldown, within the published gemspec ranges, as
a user's `bundle install` does. Every other gem keeps the cooldown. It then runs
the upstream contract spec and the rest of the suite. It tests the code on
`main`, not the last published gems.

The job summary lists the resolved family versions, marks those that a bundle
under the cooldown does not resolve, and gives the result of each phase. A
failed `resolve` phase means no spec ran. See
[development](development.md#newest-releases-canary) for what each result means.
A failing scheduled run opens or updates its own
[scheduled run alert](#scheduled-run-alerts) issue, so an open pins-lifted alert
cannot hide it. GitHub disables this scheduled workflow after 60 days without
repository activity.

## HTTP/2 conformance baseline

[The h2spec workflow](../.github/workflows/h2spec.yml) runs only on manual
dispatch with read-only contents access. Each Ubuntu job runs `mise run h2spec`
for both hosts over h2c and TLS. There is one job for each HTTP/2 engine on Ruby
3.4.12 and 4.0.9, with independent backend bundles, a 15-minute timeout and
`fail-fast: false`. This workflow is
outside the pull request and push gates.

Even on failure, each job checks for unexpected workspace changes and uploads
`vendor/h2spec/<Ruby>/` as `h2spec-ruby-<Ruby>-<engine>` for 14 days. A green job means
the exact pass and failure sets matched. On drift, compare the observed JSON
and raw logs across the artifacts before considering a
[baseline update](development.md#http2-conformance-baseline).

## Lifecycle campaign

A separate workflow, [`soak.yml`](../.github/workflows/soak.yml), runs nightly
at 02:43 UTC and on manual dispatch only, so it never gates a pull request or
`main`. Its matrix runs `mise run async:soak` and `mise run falcon:soak` on Ruby
3.4.12 and 4.0.9, with `fail-fast: false`, the lane's `CI_EXPECTED_RUBY_VERSION`
and a 60-minute job timeout. Each lane runs 50 rounds per scenario under a
2,700-second run deadline and a 120-second cleanup budget. It uses the canary's
pinned actions and environment and disables the setup-ruby bundle cache, because
each package setup task installs its own bundle.

Whatever the outcome, every lane appends the campaign's `summary.md` to the job
summary and uploads `vendor/<pkg>/soak/<Ruby>/` (the JSON lines and summary) as
the `soak-<pkg>-ruby-<Ruby>` artifact for 14 days. A red run is an investigation
signal: download its artifact, then rerun locally with the recorded seed. A
failing scheduled run also opens or updates a
[scheduled run alert](#scheduled-run-alerts) issue. See
[development](development.md#lifecycle-campaign). GitHub disables this scheduled
workflow after 60 days without repository activity.

## Fuzz campaign

[`fuzz.yml`](../.github/workflows/fuzz.yml) runs nightly at 03:13 UTC and on
manual dispatch only, so it never gates a pull request or `main`. Its matrix
runs `mise run fuzz:campaign`, the core property tests only, on Ruby 3.4.12 and
4.0.9, with `fail-fast: false`, the lane's `CI_EXPECTED_RUBY_VERSION` and a
30-minute job timeout. Each lane uses a random seed, which the report records,
100 times the gating case count and a 1,200-second run deadline, which leaves
about ten minutes for setup and the upload. It uses the `Specs` job's pinned
actions, environment and bundle cache, because the campaign runs on the root
bundle.

Its `hyper` job runs `mise run hyper:fuzz:campaign`, connectrpc-hyper's Rust
property tests, on Ruby 3.4.12 only, because they do not depend on the Ruby
version. It installs libclang and a C compiler and uses the environment and
bundle of `ci.yml`'s `hyper` job, with the same runtime guard. It runs
300 times the gating case count under the same 1,200-second run deadline and
30-minute job timeout. See [development](development.md#hyper-fuzz-campaign).

Its `async` job runs `mise run async:fuzz:campaign`, the Async package's
property tests, on Ruby 3.4.12 and 4.0.9 with `fail-fast: false`. It uses the
environment and bundle of `ci.yml`'s `async_specs` job and runs 150 times the
gating case count under the same 1,200-second run deadline and 30-minute job
timeout. See [development](development.md#async-fuzz-campaign).

Whatever the outcome, every lane appends the campaign's `summary.md` to the job
summary and uploads `vendor/fuzz/campaign/<Ruby>/` (the JSON lines, progress
records, failure files, RSpec output and summary) as the `fuzz-ruby-<Ruby>`
artifact for 14 days. The `hyper` job uploads `vendor/hyper/fuzz/campaign/`,
which adds the build log, as the `fuzz-hyper` artifact, and the `async` job
uploads `vendor/async/fuzz/campaign/<Ruby>/` as `fuzz-async-ruby-<Ruby>`. A red run is an
investigation signal: download its artifact, then replay the failure file or the interrupted case locally with the
command the summary prints, or rerun the whole campaign with the recorded seed.
A failing scheduled run also opens or updates a
[scheduled run alert](#scheduled-run-alerts) issue. A new workflow can be
dispatched only once it is on the default branch; after that, a dispatch can
target another branch. See [development](development.md#fuzz-campaign). GitHub
disables this scheduled workflow after 60 days without repository activity.

## Scheduled run alerts

[`scheduled-alerts.yml`](../.github/workflows/scheduled-alerts.yml) watches the
scheduled runs of CI, the lifecycle campaign, the fuzz campaign, the
pins-lifted canary and the newest-releases canary, the only workflows with a `schedule` trigger. It runs on every completion of those
workflows on a branch named `main`, but its `Scheduled run alert` job runs only
for `schedule` events, so push, dispatch and pull request completions show up as
skipped alert runs. A pull request run reaches the workflow only from a branch
named `main`, such as a fork's. The job calls `mise run ci:alert`
(`scripts/scheduled_alert.rb`), which reads the completed run by id through the
REST API.

Each workflow has at most one open alert issue, labelled `ci-alert`, with a
fixed title: `Scheduled CI run failing`, `Scheduled lifecycle campaign failing`,
`Scheduled fuzz campaign failing`, `Scheduled pins-lifted canary failing` or
`Scheduled newest-releases canary failing`. The script keys titles by workflow
path, so renaming a workflow keeps its issue. A duplicate that a race opens is
closed by a later completion, as described below.

The completed run only tells the script which workflow to check. The script
then reconciles the issue with that workflow's newest scheduled run, the one
with the highest run number, using its latest attempt. It finds that run in the
workflow's list of scheduled runs, counting the completed run even when the
list omits it, then reads the newest run by id:

- When that run concluded `failure`, `timed_out`, `startup_failure` or
  `cancelled`, the script opens the issue, creating the label if it is missing,
  or comments on the open one. The issue and each comment name the run and
  attempt, the conclusion, the commit and each failed job; an attempt without
  jobs reads "No jobs ran".
- When that run succeeded, the script comments on the open issue and closes it
  as completed.
- When that run is queued, running or being re-run, the script does nothing.
  The run's own completion reconciles the issue.
- Other conclusions change nothing.

Because every completion applies the newest outcome, a delayed completion of an
older run cannot reopen or close the issue against newer evidence, and a
completion that GitHub drops from the alert job's queue is covered by the next
one. GitHub keeps only one pending alert job per workflow, so this can happen
when completions arrive close together. A successful re-run of the newest run's
failed jobs closes its own alert.

Each issue body and failure comment ends with a hidden
`<!-- scheduled-alert run=<id> attempt=<n> -->` marker. The script does not
comment when the open issue's body, or one of its comments by the issue's
author, already carries the marker for the newest run and attempt. The newest
run's own completion therefore does not repeat a report that an older run's
completion already posted, and a marker someone else pastes does not suppress
one.

GitHub's issue and run lists can lag behind a change that just happened. The
script decides on by-id reads of the completed run and the newest run, so a
run list that omits the completed run, or shows an older state of either run,
does not change the decision. The issue list can lag a just-created issue, so a
completion that runs right after another one can open a duplicate issue, or
miss a just-opened issue and leave it open after a recovery. The next scheduled
completion of that workflow corrects both: it keeps the oldest open issue and
closes each newer one as a duplicate of it, even when it has nothing else to
write, and a success closes the issue.

The lifecycle campaign, the fuzz campaign and both canaries, like CI, put the
event name in their
concurrency group, so a manual dispatch on `main` does not cancel a running
scheduled run. Cancelling a scheduled run by hand still counts as a failing
outcome and opens or updates the issue until the next successful scheduled
run.

GitHub notifies new issues only to people who watch the repository's issues
(Watch, then Custom with Issues, or All Activity); comments notify the issue's
subscribers. To silence an alert while fixing it, unsubscribe from the issue or
disable the scheduled workflow in the Actions tab. Closing the issue by hand is
fine, but the next scheduled completion of that workflow opens a new one while
its newest scheduled run is still failing.

Preview the decision and text without writing anything. The id of any scheduled
run of a watched workflow selects that workflow, and the preview reports on its
newest scheduled run. A push or dispatch run's id previews nothing, because the
script stops at the event check:

```sh
GH_TOKEN=$(gh auth token) GITHUB_REPOSITORY=jimeh/connectrpc-ruby \
  RUN_ID=<run id> ALERT_DRY_RUN=1 mise run ci:alert
```

`workflow_run` always runs the default branch's copy of the alert workflow, so
changes to it take effect only after they merge. To watch another scheduled
workflow, add its `name:` to the `workflows:` list and its path and title to
`ScheduledAlert::WATCHED`, and put `${{ github.event_name }}` in its
concurrency group. `spec/scheduled_alert_spec.rb` fails until the list and the
map match every workflow with a `schedule` trigger and each watched workflow's
group names the event.

## Runtime boundary

CI pins `ruby/setup-ruby` v1.335.0 and `actions/setup-go` v7.0.0 by full commit,
with exact Ruby 3.4.12/4.0.9, Bundler 4.0.23 and Go 1.27.3. These official
actions use prebuilt runtimes instead of compiling Ruby in each job. Go is
installed in interoperability and browser reference jobs. The action runtime
downloads trust upstream HTTPS/release assets. Observed archive digests are audit evidence,
not enforced runtime checksum pins in these actions. This differs from local
Mise source/archive installs, which retain their reviewed locks/checksums.

`MISE_ENV=ci` loads `mise.ci.toml`, disabling Ruby/Go resolution and nested
`mise exec` auto-installation. Local `setup`, `check`, `test` and aggregate
`verify` keep their source-build behavior. No `system` tool override or unlocked
installation is used. `setup:tools` validates exact Ruby/Bundler and the real
Ruby path under `RUNNER_TOOL_CACHE`. `setup:interop` additionally validates Go,
GOROOT, working directory, module mode and actual cache paths before downloading
modules. The guard prints runtime paths, actual bundle path, CPU count,
OS/architecture and runner image to support timing analysis.

A command-bearing Mise override replaces the entire task. The CI interop
setup therefore repeats the local task's `tools.go`, environment and directory;
keep those fields aligned when changing the local task. Its only behavioral
change is replacing the runtime installer with validation. The CI
`bench:toolchain:go` override does the same for `bench:peer`, which shares the
interop module cache and keeps its build cache in `vendor/bench/go/build`. The Mise action
adds neither shims nor tool/environment PATH exports, so it cannot hide the
action runtimes. Canonical tasks still activate their task-local static,
generation and conformance tools. Each job rejects tracked changes and unexpected untracked
files, including accidental `mise.ci.lock` creation. Ignored bundle, package,
coverage and harness outputs are allowed.

## Native caches and invalidation

RBS uses an explicit dependency-bundle cache described below, and Runnable
examples adds one for its optional bundles. Other lanes use their native
setup-action caches. No lane caches test results.
Cache misses, eviction or denied saves leave installation and verification
required. Shared-key save reservation collisions are safe: saves happen only
after complete installs/builds, with no partial primer job.

- Outside RBS and the lowest-allowed lanes, Ruby caches `vendor/bundle`. Absolute workflow `BUNDLE_PATH` points there
  before the action runs, with ignore-config/shared-gem settings matching
  Mise. This matters because `BUNDLE_IGNORE_CONFIG` ignores the action's local
  Bundler config. Without a committed lock the action runs `bundle lock` first,
  without deployment mode, and keys on that fresh lock. The native key includes
  full Ruby/engine, OS version, architecture, working directory, dependency
  groups and lockfile hash, so a new upstream release produces a new key. Explicit
  `cache-version: bundler-4.0.23-v1` also invalidates on an independently changed
  Bundler input or schema. `BUNDLED WITH` is already part of the lock hash.
  Same-Ruby jobs share complete bundles; native extensions cannot cross Ruby
  or OS/architecture keys. The action always runs `bundle install` before saving.
  Offline package checks require cached `.gem` files as well as installed gems.
- Go caches the actual `go env GOMODCACHE` and `GOCACHE`. Job environment sets
  these to workspace `vendor/interop/mod` and `vendor/interop/build` before
  setup-go, matching the task environment. Its key includes OS, Linux image
  family (`ImageOS`), architecture, exact Go and the `interop/go.sum` and `bench/peer/go.sum` hashes. Both Ruby jobs may share it;
  Go's content-addressed build cache handles source changes. The post action
  saves after a successful job; module verification and readonly builds always
  run. Unused global Go caches are not archived.
- Mise caches its data directory, including its binary and installed tools.
  Static installs only `actionlint zizmor`; conformance installs only the exact
  runner/protoc backends. Package installs the exact protoc 36.2/Buf 1.75.0
  set for regeneration parity/runtime and installed-plugin checks. Specs and
  Interop disable Mise installation and caching. Buf cache is project-local
  under ignored `vendor/buf/cache`.
  `install: true` runs even after restores and saves only after all requested
  installs complete. The default key with prefix `connectrpc-ci-tools-v1`
  includes platform/runner image family (`ImageOS`), Mise version, `MISE_ENV`,
  normalized tool set and config/lock hashes, including `mise.ci.toml`. Its default 30-day period
  bounds cache reuse even without configuration changes. Distinct tool sets
  prevent an incomplete static subset winning the conformance cache key.
  Locked checksums govern fresh downloads; restored extracted tools are trusted
  cache contents, not freshly checksum-verified archives.

`ImageOS` identifies the image family, such as `ubuntu24`. A new weekly
`ImageVersion` within that family does not itself invalidate these Go or Mise
cache keys.

These behaviors are grounded in the pinned action sources:
[ruby bundle install/key](https://github.com/ruby/setup-ruby/blob/7f797815d8adceb1c412e7abefdd1ab4abc47a5f/bundler.js),
[Go cache paths](https://github.com/actions/setup-go/blob/b7ad1dad31e06c5925ef5d2fc7ad053ef454303e/src/package-managers.ts),
[Go key](https://github.com/actions/setup-go/blob/b7ad1dad31e06c5925ef5d2fc7ad053ef454303e/src/cache-restore.ts),
[Mise install/save/key](https://github.com/jdx/mise-action/blob/82a612c5ab8bcda7cc5db6b7e81a8e7584c3dc6e/src/index.ts),
and [Mise config hashing](https://github.com/jdx/mise-action/blob/82a612c5ab8bcda7cc5db6b7e81a8e7584c3dc6e/src/config-hash.ts).

## Timing evidence

Measure the first hosted run for new keys, then one rerun on the same head for
warm evidence. Record run/attempt, actual checkout SHA/base, queue latency,
job/setup/check/cache-save times, runtime paths, cache hits/misses, runner image
and CPU count. The first run's setup timings count even if a later check fails:
Ruby or Mise may already have saved valid caches. A later attempt is not cold
for those keys. PR caches are merge-ref scoped; a future first `main` run can
be cold, and other PRs reuse main caches rather than this PR's caches directly.

Historical private-repository jobs took 459s/303s, including 401s/264s setup.
The repository is now public, so runner hardware allocation can differ.
Compare observations with that qualification; do not attribute the entire
historical difference to the workflow. Local probes establish task/runtime
contracts, not hosted action success, cache hits or a guaranteed speedup.
Original project work is MIT licensed. The invalid gem push guard stays in place;
publishing, releasing or deploying requires separate, explicit authorization.

## Optional Rails lanes

Rails uses the same official pinned Ruby/Bundler action and root ABI-specific
`vendor/bundle` cache. The setup-ruby step selects its generated Appraisal
Gemfile explicitly, so each lane key includes the lane lock the action resolves.
Mise then propagates `RAILS_LANE` deliberately through the launcher, asserts
actual Rails in the specs, and preserves action-provided runtimes with the
existing CI guard. Rails setup depends on `setup:bundler`, avoiding root
development-bundle installation in those lanes. `BUNDLE_COOLDOWN=3` is effective
in setup-ruby and every adapter task. CI resolves fresh lane locks and executes
actual `appraisal <lane>` commands, never `appraisal install`. The nine core
checks retain their commands and evidence scope; no aggregate verify job is
added. Local Appraisal generation and package checks do not prove hosted cache
behavior or clean exact-head CI success.

## Optional HTTP/2 lanes

Two independent Ruby matrix jobs add four checks, preserving the nine core and
two Rails checks explicitly. Backend specs/package and independent connect-go
interop run on both exact Rubies. They reuse the pinned official Ruby/Bundler
and Go actions, with lock-keyed native backend caches under
`vendor/async/bundle` and the existing pinned module/build caches. Their selected
Gemfile is `gems/connectrpc-async/Gemfile`; Bundler user state is separate under
`vendor/async/bundler`, and the three-day cooldown applies.
Core setup/spec jobs install no backend dependencies. Backend jobs never reach
root `setup`: `async:interop:grpc`, `async:interop:keepalive` and
`falcon:interop:grpc` run the official gRPC peer generation check through their own backend bundle instead of root
`grpc:generation:check`, so the job's `BUNDLE_GEMFILE` is never installed into
the root `vendor/bundle`.

`async:tools` has a complete CI override preserving its task environment and
working directory while replacing local runtime preparation with exact
runtime/PATH/config validation. It reuses the unchanged root runtime guard in a
separate process and checks the actual backend bundle/Gemfile itself. Task-local
Go activation stays on `async:interop`; its command runs directly without a
nested Mise execution dropping Go. CI still disables exec auto-install and
rejects tracked/unexpected untracked changes after every lane. The sole observed
backend `.bundle/` output from local Bundler configuration is ignored, matching
the setup-ruby behavior without hiding Gemfiles or locks. Local guards and
product/Go/package passes do not prove hosted cache behavior or exact-head CI.

## Optional Rack lanes

The Rack matrix adds two independent checks while preserving the original 16.
It selects `gems/connectrpc-rack/Gemfile`, `vendor/rack/bundle` and
`vendor/rack/bundler` before setup-ruby, with the existing exact Ruby/Bundler,
ignore-config settings and three-day cooldown. No Go or compiler tool is needed.
`rack:tools` validates actual middleware Gemfile, bundle path, user home and
working directory, then reuses the unchanged root runtime/PATH guard. Its CI
replacement retains the whole local task context. Specs, lint and normal
offline installed-package calls run on both Rubies, including source-owner
assertions. Rack verification stays separate from root `verify`; local handoff also runs
`mise run rack:verify` for the moved middleware coverage.


## Optional in-process testing lanes

The [testing package](../gems/connectrpc-testing/README.md) has a separate
bundle and native cache under `vendor/testing/bundle`, with Bundler
user state under `vendor/testing/bundler`. Both Ruby lanes run package syntax,
lint, behavior specs, the generated example and isolated offline installation.
The complete `testing:tools` CI override validates the action runtime and actual
testing Gemfile/cache directly, without assuming the root bundle path. Testing verification stays separate from root
`verify`. These calls do not provide network or
independent-peer interoperability evidence.

## Optional RBS lanes

The independent RBS matrix adds two checks, one per exact Ruby. Each runs real
protoc/Buf service RBS generation, unchanged official message RBS, strict
positive and per-file asserted negative Steep consumers, and installed
gem/executable discovery outside the checkout. Root runtime-generation fixtures
remain under the existing Package job. The RBS tools use a separate frozen
checksummed `typecheck/Gemfile.lock` and worktree-local `vendor/rbs/` bundle,
Bundler state, caches and per-Ruby package outputs. No additional runtime
dependency enters core, Rails or Async bundles.

The pinned Ruby/Bundler action prepares the runtime with its bundle cache disabled
only in this lane. One explicit `actions/cache` v6.1.0 step, pinned to
`55cc8345863c7cc4c66a329aec7e433d2d1c52a9`, owns `vendor/bundle` and the independent
`vendor/{rbs,rack,testing,async,falcon,otel,prometheus,yabeda,health,sentry,hyper}/bundle` directories. Rails Appraisal
needs the root bundle directory. There are no overlapping bundle-cache owners or
bundle-specific setup-action environment overrides. The action release was
published on 2026-06-26, satisfying the seven-day age policy.

Its key includes OS, architecture, exact Ruby, Bundler 4.0.23, actual runner
`ImageOS`/`ImageVersion`, every affected Gemfile, committed tool lock and
gemspec, and a versioned cache schema. Own-gem locks are not committed, so a
restored bundle can predate newer upstream releases; it only seeds the install.
There are no fallback restore keys or cross-OS restores. Weekly
image changes invalidate native extensions too. Restored extracted gems are
trusted cache contents; bundle installs still run unconditionally and resolve
fresh.
Misses and eviction require normal setup, and a successful job saves a complete
bundle union. Generated files, diagnostic results, Bundler configuration and the
fresh external GEM_HOME are never cached.

The existing pinned Mise action also caches the exact protoc/Buf tool set used
by Package, under the same platform/tool/config/lock invalidation rules above.
Each source and installed negative set shares one fresh single-worker Steep
invocation while requiring the same exact diagnostic for every separate file.
All positive, strict source, inventory, RBS validation, Falcon-only, normal
installed discovery and runtime checks still execute on cache hits. The
[workflow](../.github/workflows/ci.yml) defines the job matrix. These checks remain
independent of aggregate local `verify`. See the [RBS guide](rbs.md) for parser
guards and proof boundaries.

The cache behavior is grounded in the pinned action's
[restore implementation](https://github.com/actions/cache/blob/55cc8345863c7cc4c66a329aec7e433d2d1c52a9/src/restoreImpl.ts),
[save implementation](https://github.com/actions/cache/blob/55cc8345863c7cc4c66a329aec7e433d2d1c52a9/src/saveImpl.ts)
and [successful-job post condition](https://github.com/actions/cache/blob/55cc8345863c7cc4c66a329aec7e433d2d1c52a9/action.yml).

## Optional Falcon lanes

The two Ruby lanes run separate Falcon specs/package and Go checks. They
select `gems/connectrpc-falcon/Gemfile`, `vendor/falcon/bundle` and
`vendor/falcon/bundler` before setup-ruby. The pinned Ruby/Bundler actions
and three-day cooldown apply independently of core, Rack,
Rails and Async bundles. `falcon:tools` retains its complete task environment
and directory in CI while validating the action runtime and actual bundle.

Specs/package checks exercise native requests, TLS/provider lifecycle, real
process workers, Rack/Rails fallback and isolated installed service hosting.
Separate Go jobs use the existing pinned toolchain/module caches and run the
independent peer against actual Falcon workers. Every lane checks workspace
cleanliness. Local verification does not establish hosted exact-head success.

## Optional metrics lanes

Prometheus and Yabeda each run one `<name>:verify` leaf per pinned Ruby. Like
OTel, each selects its own `gems/connectrpc-<name>/Gemfile`, `vendor/<name>/bundle`
and `vendor/<name>/bundler` before setup-ruby, resolves fresh within the gemspec
constraints under the three-day cooldown, and validates the action runtime
through `<name>:tools`. `floors:prometheus` and `floors:yabeda` cover their
lowest allowed versions.
The Prometheus lane includes real Rack, Async and Falcon hosts and a forked
`DirectFileStore` check; the Yabeda lane records through `yabeda/testing`. Both
install their archives offline into a fresh external GEM_HOME and check
workspace cleanliness.

## HTTP/2 engine lane

The `http2` job runs `http2:verify` once per pinned Ruby with its own
`gems/connectrpc-http2/Gemfile`, `vendor/http2/bundle` and
`vendor/http2/bundler`, validated through `http2:tools` like the metrics lanes.
It then runs `http2:interop`, for which setup-go provides Go 1.27.3 as in the
Async interoperability lane, and `http2:h2spec`, whose checksum-locked runner
mise installs as in the h2spec workflow.
The gem is unreleased, so it has no `floors` leaf. It is a
[release unit](releasing.md#release-units) of its own whose releases are off, and
`rbs:package` checks its installed signatures without core.

The `async_owned` and `falcon_owned` jobs run each host's server role on the
owned engine, once per pinned Ruby, with that host's bundle: the specs that the
engine serves, h2spec, conformance and Go interoperability. They are required
like every other job. `CONNECTRPC_ASYNC_H2_ENGINE=owned` is set for the whole
job. They are jobs of their own, not a matrix dimension of the Async and Falcon
jobs, so that an engine change does not run those on the default engine as well.
The `health` and `browser_grpc_web` jobs run their HTTP/2 hosts on the owned
engine in one more step each. [The engine plan](plans/http2-engine.md#d8-migration)
has the reasons.

## Optional Sentry lane

The `sentry` job runs `sentry:verify` once per pinned Ruby with its own
`gems/connectrpc-sentry/Gemfile`, `vendor/sentry/bundle` and
`vendor/sentry/bundler`, validated through `sentry:tools` like the OTel and
metrics lanes. It runs the real SDK with an in-memory transport against
sentry-rails, Rack, native Async/Falcon h2c and ThreadedTransport, installs the
archive offline into a fresh external GEM_HOME and checks workspace
cleanliness. `floors:sentry` covers sentry-ruby 6.7.0.

## Optional hyper lanes

The `hyper` job runs `hyper:verify` once per pinned Ruby with
`gems/connectrpc-hyper/Gemfile`, `vendor/hyper/bundle` and
`vendor/hyper/bundler`, validated through `hyper:tools`, which checks `rustc`
after its `hyper:toolchain` dependency installs Rust 1.98.0, cargo-deny and
cargo-audit from `mise.lock` and adds rustfmt and clippy to that toolchain
(runners' rustup uses the `minimal` profile, which omits them). The install
runs in its own task because mise resolves a task's tools before the task's
commands run.
apt provides libclang for rb-sys's bindgen and a C compiler for the DNS shim.
setup-go provides Go 1.27.3; the CI override of `hyper:toolchain:go`
validates it (`ci_runtime.rb hyper`, in `hyper:peer`'s context) instead of
installing Go, so `hyper:peer` is the same task locally and in CI and keeps
the module and build caches under `vendor/hyper/go`. `hyper:verify` compiles the extension,
runs the specs, Ruby and Rust lint, cargo-deny and cargo-audit, the grpc-go and
connect-go interop matrix, and the offline source-gem install with a smoke
call. `hyper_msrv` builds the extension with the declared `rust-version`
(1.85.0) against `Cargo.lock`.

`hyper_gems` calls the reusable
[hyper-gems workflow](../.github/workflows/hyper-gems.yml) with
`contents: read`; the release workflow calls the same workflow before it may
publish (see [releasing](releasing.md#connectrpc-hyper-archives)). A called
workflow does not inherit the caller's `env`, so it declares the same
workflow-level settings. Its jobs use no caches. GitHub shows its checks as:

- `Hyper gems / Build connectrpc-hyper <platform>` for the eight platforms and
  `ruby`. Each runs `hyper:cross` with `HYPER_CROSS_TWICE=1`: the platform gem
  builds in its digest-pinned `rbsys/<platform>:0.9.130` image, in a disposable
  copy of the package so the checkout stays clean, after a `cargo metadata
  --locked` preflight, and fails if the build changed the crate manifests or
  lock. It then deletes the work copy, Cargo home and rb-sys-dock cache,
  rebuilds from empty caches at the same absolute paths and fails unless both
  SHA256 match. The paths stay the same because darwin linkers embed the
  absolute object paths of the build (and an LC_UUID derived from them) in the
  binary, and CI always builds at the same workspace path. It then checks the
  gem's platform, both Ruby minors and the dropped `rb_sys` dependency, and
  uploads it for 14 days. The `ruby` leaf builds the source gem twice the same
  way on Ruby 3.4.12.
- `Hyper gems / Smoke connectrpc-hyper <platform> / Ruby <version>` installs the
  glibc, darwin and mingw-ucrt gems offline into a fresh GEM_HOME with a core gem
  built from the checkout, then runs real cleartext and TLS calls, on
  `ubuntu-24.04`, native `ubuntu-24.04-arm`, `macos-15`, `macos-15-intel`,
  `windows-2025` and `windows-11-arm` runners.
- `Hyper gems / Smoke connectrpc-hyper <musl platform> / ruby:<minor>-alpine`
  does the same inside the official Alpine Ruby images with `docker run`,
  because JavaScript actions cannot run inside arm64 Alpine job containers.
- `Hyper gems / Smoke connectrpc-hyper source gem / Ruby <version>` installs the
  downloaded source gem with its rb_sys closure from the hyper bundle cache,
  compiling with Rust 1.98.0, libclang and a C compiler and fetching the locked
  crates, then smokes it.
- `Hyper gems / Check the release candidate` needs the build and every smoke
  job. Without secrets or an OIDC token, it downloads the archives and smoke
  evidence into the same directories as the release publish job and runs
  `mise run release:build` at the run's checkout, so a pull request proves the
  inputs the publish job would check.
- `Hyper gems / Verified` runs with `if: always()` and succeeds, setting the
  workflow's `verified` output, only when every build, smoke and candidate job
  succeeded.

Every smoke leg checks the installed platform and the loaded extension's Ruby
minor, prints the archive's SHA256, and uploads a
`hyper-smoke-<platform>-<minor>` evidence record that the release candidate
checks. All of these jobs gate. Every smoke job needs the whole build matrix,
so one failing build leg skips every smoke leg, the candidate job and the
release publish job, and `Verified` fails.

`hyper_windows` (x64 on `windows-2025`, aarch64 on `windows-11-arm`) needs
`hyper_gems`, and a failing leg fails the run. It places the artifact's
extension into the checkout, builds the Go peer and runs the specs that apply
off Linux, excluding the tags `fork`, `dns_shim` (the `LD_PRELOAD` shim) and
`linux_only` (`/proc` and accept-backlog probes), then the interop subset.

## Public API typing gates

The two RBS jobs run strict implementation checks for the core files and private
state listed in `typecheck/source.rb`. They validate that source list, enforce
the reviewed source/signature inventory, and check application callers for all
twelve packages of the train and for the HTTP/2 engine. `rbs:package` compiles the hyper source gem offline from a
locked crate cache fetched in the same run, so the job installs libclang and a
C compiler first and `hyper:toolchain` (through `hyper:tools`) installs the pinned Rust. Generated positive, exact per-file negative and nominal/bridge
checks remain.
Installed checks use normal RBS discovery in a fresh external GEM_HOME, validate
each optional dependency closure and both composition orders, and exercise API-only
OTel without loading an SDK. Scoped optional setups supply offline archives,
and RubyGems resolves the installed closure from the running Ruby ABI's caches;
no tool pin, runtime dependency or job/matrix axis is added. The
[workflow](../.github/workflows/ci.yml) defines the complete job matrix. Local
`rbs:proof` verifies representative source and drift failures in an independent
capture. A passing consumer alone does not establish strict source checking or
backend interoperability. See the [RBS guide](rbs.md).

## Native streaming leaves

The existing Async and Falcon specs/package jobs additionally run exact named
native official profiles on each pinned Ruby. Async owns the native client once
and its server profiles; Falcon runs separate server profiles. Their Mise action
always installs the already pinned runner/protoc pair and caches only tools under
the existing platform/image/config/lock key scheme. Existing check names, matrix
axes, bundle setup and clean-workspace assertions remain unchanged.

Both Falcon specs/package lanes also run `falcon:conformance:http1` after the
existing conformance tasks. The required H1 server identity/gzip profiles retain
their strict inventories: 174 identity and 160 gzip cases must all pass,
including the original oversized CS assertions. There is no allowed-failure
setting. The profiles exercise the read of up to 256 KiB of unread input before
the response and the cooperative total 500 ms final-close policy. Local results
do not establish clean-environment or exact-head CI success. Historical Web
failures were diagnosed as an early-head/upload race and addressed by the
separate baseline repair #42. The integrated branch must still pass both strict
hosted Web lanes, with the Web publication gate excluded from Connect
retirement. See the [H1 conformance
status](../conformance/README.md#connect-http11-server-profiles).

The existing backend Go jobs additionally run `async:interop:streaming` and
`falcon:interop:streaming`. The latter exercises real process workers. Original
unary identity/gzip, GET, generated, native cancellation and typed tail-drain
commands remain. OTel jobs collect the SDK streaming tests through their existing
`otel:verify`; RBS jobs retain strict sources, batched exact per-file negatives,
ABI/platform/image cache keys, unconditional installs and fresh external consumers.
No result cache or known-failure selection is introduced. See
[development](development.md#native-streaming-verification) for exact evidence
ownership and the [streaming guide](streaming.md) for completion policies.

The two Browser gRPC-Web leaves also receive Go 1.27.3 from the pinned
`setup-go` action. Their reference task validates the action-owned runtime,
`browser/reference/go.mod`, and `vendor/browser/go/{mod,build}` cache paths
before downloading, verifying and building the independent reference. The local
`browser:reference:setup` task explicitly installs locked Mise Go instead.
Both task definitions retain `GOTOOLCHAIN=local`, `GOWORK=off` and
`GOFLAGS=-mod=readonly`; CI does not install Go through Mise.

## Runnable examples

One check on Ruby 4.0.9 runs `example:verify`. It starts each
[runnable example](../examples/README.md) server on an ephemeral plaintext port,
runs every supported client, RPC and option combination against it plus
representative refusals, and stops it with INT or TERM. The Async and Falcon
servers then run again with `--mtls` and generated throwaway certificates for a
representative set of calls, and renew those certificates to check that each
server presents the new one without a restart. The push examples run last, except
the direct sender: it needs the Rust extension, so `hyper:test` runs it. Every client and
server process has a bounded deadline with TERM then KILL escalation. The
setup-ruby cache covers the root `vendor/bundle`; the selected Rails 8.1 lane
installs its remaining gems into that path on each run. An explicit cache keyed
by the Ruby ABI/platform/image (`rbs:cache-platform`) and the Rack, Async and
Falcon Gemfiles and gemspecs restores `vendor/{rack,async,falcon}/bundle`; the
example setups still install fresh resolutions. Existing example
tasks keep their current jobs.

## Release workflows

The separate `release-please.yml` workflow runs on pushes to main and manual dispatch.
It runs one job per [release unit](releasing.md#release-units), which opens or
updates that unit's release PR using an existing GitHub App from the
`release-please` environment. After a release PR merges, it tags the commit and
creates a draft GitHub release. The tag starts `release.yml`, whose `tag` job
checks the tag and finds its unit before anything is built or approved, and which
publishes from the `release` environment.
The CI checks above retain their mapping; a patch release PR runs the
[release set](#scoped-jobs). `check:static` also runs the offline
`release:check` invariant for every release unit: gem versions, release
configuration and installation guides. For the train, `release.yml` calls the
same hyper-gems workflow as CI and
publishes only after its `verified` output is `true`. See [release preparation](releasing.md) for the candidate procedure and
remaining App/account setup.

## Optional health lane

The health service runs one `health:verify` leaf per pinned Ruby. It selects
`gems/connectrpc-health/Gemfile`, `vendor/health/bundle` and
`vendor/health/bundler` before setup-ruby and validates the action runtime
through `health:tools`. The pinned setup-go action provides Go 1.27.3 for
`health:interop`, whose task keeps the grpc-go module and build caches under
`vendor/grpc`. The leaf runs registry and real Rack, Async and Falcon host specs,
the offline installed-package check and grpc-go's standard health client
against the Async Host and real Falcon workers over h2c, TLS and mTLS, plus the
reference-server control. `floors:health` covers google-protobuf at its floor.

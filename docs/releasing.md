# Releasing

The first release, **0.1.0**, shipped nine gems with alpha maturity;
`connectrpc-health` and `connectrpc-sentry` joined the train later, and
`connectrpc-hyper` joins it in 0.3.0. Every train release now includes all twelve
gems at one version, as twenty archives: one `.gem` per gem, plus eight prebuilt
platform gems for `connectrpc-hyper` (see [connectrpc-hyper archives](#connectrpc-hyper-archives)).
Versions are numeric, such as `0.1.0`, not RubyGems prereleases such as `0.1.0.alpha`.
Release 0.4.0 adopts the [supported 0.x contract](support.md); earlier
releases were experimental and did not adopt it.

The HTTP/2 engine, `connectrpc-http2`, is a separate [release unit](#release-units)
with its own version. Its releases are off, and it has never been released.

The pipeline has three stages:

1. Every push to main runs Release Please once per release unit, which opens or
   updates one release PR for that unit. For a minor release, the same run then
   commits the prepared installation guides to that PR.
2. Merging that PR makes Release Please push the unit's tag, `vX.Y.Z` for the
   train, and create a draft GitHub release with the changelog.
3. The tag starts the [release workflow](../.github/workflows/release.yml). It
   checks the tag and, for the train, builds and tests the nine connectrpc-hyper
   archives on native runners. It then builds the unit's canonical candidate,
   checks the tested archives against it, uploads the `.gem` files and
   `candidate.json` to the draft, pushes each archive to RubyGems.org with a
   Sigstore attestation using trusted publishing, and publishes the GitHub
   release last.

Merging a release PR is the release decision. Every gemspec pins
`allowed_push_host` to `https://rubygems.org` and sets `rubygems_mfa_required`,
so a manual push needs the owner's MFA. Trusted-publisher keys are exempt from
that requirement. The strict package checks enforce both. A successful build
or verify command grants no release authority.

## Release units

A release unit is a set of gems that share one version, changelog, tag and
release PR. `ReleaseUnit::DEFINITIONS` in
[`scripts/release_unit.rb`](../scripts/release_unit.rb) is the one table that
describes them, and every release script takes a unit from it:

| | `connectrpc` (the train) | `connectrpc-http2` (the engine) |
| --- | --- | --- |
| Gems | Twelve, as twenty archives | One, as one source archive |
| Tag | `v0.x.y` | `connectrpc-http2-v0.x.y` |
| Changelog | `CHANGELOG.md` | `gems/connectrpc-http2/CHANGELOG.md`, which Release Please creates with the first release |
| Release Please files in `.github/` | `release-please-config.json`, `.release-please-manifest.json` | `release-please-config.connectrpc-http2.json`, `.release-please-manifest.connectrpc-http2.json` |
| Release PR branch | `release-please--branches--main--components--connectrpc` | `release-please--branches--main--components--connectrpc-http2` |
| GitHub release | Marked latest | Never marked latest |
| Releases | On | Off until [the switch](#turn-the-engines-releases-on) |

Each unit has its own config and manifest. With one shared manifest, both
release PRs edit the same file, so merging one leaves the other in conflict, and
Release Please does not rebuild a release PR whose body is unchanged. The
engine also has its own pull request labels, because Release Please updates no
release PR while a merged one still has its pending label. It uses the `simple`
release type, because the `ruby` type always separates a component from its
version with `/` in the tag.

### Which commits release a unit

Release Please assigns a commit to a unit by the files it touches:

- A commit releases the engine if it touches `gems/connectrpc-http2/`.
- A commit releases the train unless every file it touches is under
  `gems/connectrpc-http2/`, `typecheck/` or `docs/plans/`, the train's
  `exclude-paths`. A commit confined to `typecheck/` or `docs/plans/` therefore
  no longer releases the train.
- A commit that touches the engine and any other file, such as `mise.toml` or
  `docs/ci.md`, counts for both units and appears in both changelogs. Split it
  when that is wrong.
- A commit that touches no file never releases the train, because of its
  `exclude-paths`, and does release the engine once its releases are on. So an
  empty commit with a `Release-As:` footer cannot set the train's version. Put the
  footer, or any other releasing message, on a commit that changes a file of the
  unit it is meant for.

### Order between units

When a train gem depends on `connectrpc-http2`, the engine version it needs must
be on RubyGems.org before the train release that introduces or raises it. None
does today. Nothing orders the two release runs, so these checks do:

- `release:check` runs offline. It requires one `~> 0.x.y` requirement per
  dependency on another unit, a recorded release of that unit, and a floor no
  newer than its version in the checkout. The unit's releases may be off.
- The publisher requires each floor version on RubyGems.org, in a gem `jimeh`
  owns, before it uploads or pushes anything. Otherwise it fails with "publish
  connectrpc-http2 first". Publish the engine, then re-run the train's failed
  `publish` job.
- `mise run release:compatibility` runs the dependent package, installed outside
  the checkout, against the lowest and the newest published version its
  requirement admits. It is the last step of `floors:async` and passes with
  "nothing to check" until a dependency exists.

An engine minor release also needs a higher range in the gem that depends on
it, because `~> 0.1.x` does not admit 0.2.0. Repository bundles use
the engine by path, so no order of two PRs keeps them resolvable: raising the
range first fails while the checkout has 0.1.x, and the engine's release PR fails
the same bundles once it sets 0.2.0. The procedure for now is:

1. Merge the engine's release PR although the jobs that bundle connectrpc-async
   cannot resolve, and publish the engine.
2. At once, merge a PR that sets the range to `~> 0.2.0` and adapts the code.
   Those jobs fail on main until then.
3. Release the train.

Phase 4 of [the engine plan](plans/http2-engine.md) must settle whether to keep
this procedure, before connectrpc-async declares the dependency.

### Turn the engine's releases on

The switch is one line in `.github/release-please-config.connectrpc-http2.json`:

```diff
-  "packages": {}
+  "packages": { "gems/connectrpc-http2": { "component": "connectrpc-http2" } }
```

While it is off, Release Please opens no release PR for the engine, and
`release:tag`, `release:build` with `RELEASE_TAG`, and `release:publish` refuse
its tags. They also refuse version 0.0.0, the placeholder of a unit that was
never released. Reverting the line turns releases off again.

Once it is on, the next run opens a release PR if main has a releasing commit
(`feat:`, `fix:` or a breaking change) that touches `gems/connectrpc-http2/`, or
a commit there with a `Release-As: 0.1.0` footer. An [empty
commit](#which-commits-release-a-unit) with such a message counts too. Otherwise
it waits for one. Commits from before the switch count as well; none of them is a
releasing one at the time of writing.

For the first release, in this order:

1. Finish the gem. Remove the "not released" wording from its `README.md`,
   gemspec description and `sig/connectrpc-http2.rbs` comment, and from
   [development](development.md#http2-engine-development) and
   [CI](ci.md#http2-engine-lane).
2. Add a `floors:http2` task with its CI leaf. The gem has third-party runtime
   dependencies, and an unreleased gem needed no check of their lowest versions.
3. Jim adds a `connectrpc-http2-v*` tag pattern to the deployment policy of the
   GitHub `release` environment. It allows only `v*` today, so GitHub would
   reject the engine's `publish` job. Only Jim can change it.
4. Merge the switch, with or before a commit that releases the engine.
5. Check the release PR: version 0.1.0, the tag format
   `connectrpc-http2-v0.1.0`, the new `gems/connectrpc-http2/CHANGELOG.md`, and
   no train file. The first changelog can reach back over the gem's whole
   history. Run `mise run release:check` and
   `mise run release:build -- connectrpc-http2` at its final head.
6. Confirm that `https://rubygems.org/api/v1/gems/connectrpc-http2.json` still
   returns 404. Within 12 hours before the release, create the pending trusted
   publisher for `connectrpc-http2` with the values in
   [the account setup](#one-time-account-setup).
7. Merge the release PR, which publishes the gem, and check it on RubyGems.org.
8. Only then merge a PR in which connectrpc-async depends on
   `connectrpc-http2 ~> 0.1.0`, and release the train after it.

### What only a real release tests

The specs cover the scripts and evaluate the workflow's conditions, but not
GitHub, RubyGems.org or the App. Watch these in the first run of each:

- The first train release after this change: the `tag` job outputs `connectrpc`,
  the Hyper matrix runs, and the release is marked latest.
- Release Please's engine run: the App creates its two labels and its release PR
  on the branch in the table above, while the train's release PR stays open and
  mergeable.
- The engine's first tag: it starts one release run, `hyper_gems` is skipped,
  and `publish` still starts. A deployment rejected for its tag means step 3
  above is missing.
- The trusted publisher exchange for a new gem name, and the GitHub release of
  the engine, which must not take the latest mark from the train.

## One version train

The train is the release unit of every gem that shares core's version. One root
Release Please Ruby component covers the repository except the paths above,
including changes confined to one optional gem. It updates the core version and uses
explicit annotated extra files for the eleven optional `version.rb` files,
including connectrpc-hyper's. Each
gemspec reads its owning static version without requiring runtime code. OTel uses
its same owning constant for instrumentation. The root `CHANGELOG.md` describes the entire train.
The tag convention is one `v0.x.y` tag, not twelve component tags.
The unit's `gems` entry lists the twelve gems in publication order and drives the
version files, version and dependency checks, the Release Please `extra-files`
inventory, the candidate and the publisher. Its `platforms` entry names the
gems that also publish platform archives: `connectrpc-hyper`, with
`HyperPlatforms::NATIVE`. `ReleaseTrain` exposes both as `NAMES` and `PLATFORMS`.

`.github/.release-please-manifest.json` records the last released version, and
each release PR updates it. The config's `initial-version` of `0.1.0` only
seeded the first release, when the manifest was empty. There is no permanent
`release-as` override or history cutoff.

Before 1.0, `fix:` and compatible `feat:` commits increment the patch. A breaking
commit (`!` or a `BREAKING CHANGE:` footer) increments the minor. Breaking
minors require migration notes explaining affected calls, options, defaults,
wire behavior, tracing and generated code. Keep migration notes on main in
[upgrading.md](upgrading.md), with a summary in the breaking commit footer.
Bot-generated release branches are not durable homes for hand-edited migration
notes.

The train uses matching package versions. Internal gem dependencies keep the
existing pessimistic minor-series range, `~> M.m.0`; a patch does not narrow
that floor. External dependency constraints and tool pins are unchanged by
release preparation. Development locks are not committed, so a release carries
no lock changes. The [support policy](support.md#match-the-connectrpc-package-versions)
requires matching versions, but adds no runtime enforcement mechanism.

## Prepare a release PR

The [Release Please workflow](../.github/workflows/release-please.yml) runs on
every push to main, and on manual dispatch from main, with one job per release
unit. A failure in one unit's job does not stop the other's. Each opens or
updates its unit's release PR, ready for review rather than as a draft PR. After
a release PR merges, the next run pushes its tag and creates a draft GitHub
release. The configuration sets `draft` and `force-tag-creation`: GitHub creates
no tag for a draft release until it is published, and without the tag Release
Please cannot find the previous release.
This workflow has no publishing job or OIDC permission.

After Release Please, the same job prepares the open release PR:

1. It looks up the open PR from the unit's `release-please--branches--main--components--<unit>`
   branch of this repository into main. Release Please reports no PR when the body is
   unchanged, so the lookup does not depend on its output. Forks are excluded.
2. It checks out main for tooling, then the PR head SHA into `release-pr` as
   data. Nothing from the release branch runs: `mise run release:prepare:pr`
   reads only the release tree's version file and the unit's installation guides
   as text, and applies the same transformation as `release:prepare`.
3. If any guide changes, it commits exactly those guides to the release branch
   through the GraphQL `createCommitOnBranch` mutation with the App token, so
   GitHub signs the commit as the App. `expectedHeadOid` is the checked-out
   SHA, so a branch that moved since the lookup fails the run instead of being
   overwritten.

Patch releases and runs without an open release PR change nothing. A failed
preparation is retried by the next push to main, or by manually dispatching the
workflow from main. The App-token push starts the PR's normal CI.

The job runs in the `release-please` environment, whose deployment branch
policy allows only `main`. The existing release GitHub App needs these
references, as in the pinned
[Airplan workflow](https://github.com/jimeh/airplan/blob/f70df0f43404f07808e56613a4511b53160c2bbd/.github/workflows/release-please.yml):

| Reference | Required setup |
| --- | --- |
| `vars.RELEASE_BOT_CLIENT_ID` | The existing App's client ID, as a `release-please` environment variable. |
| `secrets.RELEASE_BOT_PRIVATE_KEY` | The existing App's private key, as a `release-please` environment secret. |
| App installation | Installation access to `jimeh/connectrpc-ruby`, with contents, issues and pull requests write permissions. |

The workflow requests an installation token scoped to the current repository
and those three permissions. Contents write also covers the guide preparation
commit, so it needs no new permission. Its `GITHUB_TOKEN` has no permissions.
App-created PRs can trigger normal downstream CI. Missing references fail the
run with an actionable error; there is no fallback token. Do not print, copy
into the checkout, or ask for private-key values in chat.

Both reference names were listed in the `release-please` environment on
2026-11-14. App installation and token permissions are verified only by the
first run on main. Publishing uses the separate `release` environment, so its
tag policy never gates PR preparation. Tags pushed with the App token start the
release workflow; tags pushed with `GITHUB_TOKEN` would not.

Both action pins meet the seven-day age policy: release-please-action v5.0.0,
published 2026-04-22, and create-github-app-token v3.3.0, published 2026-10-12.
Their tag commits were checked against GitHub. The pinned release action embeds
release-please 17.6.0. Review new pins and their embedded behavior before updates.

For each release PR:

1. Inspect the generated release PR. For a unit's first release, verify that the
   proposed version is exactly `0.1.0`. Every train release includes all twelve
   gems.
2. A patch release needs no preparation: the bot's version files, manifest and
   changelog are the whole change, and `release:check` accepts them. A minor
   (breaking) release changes the internal `~> M.m.0` requirement that the
   installation guides quote. The workflow commits that guide update
   automatically; review its diff. If the workflow cannot, dispatch it again or
   use the local fallback: check out the release branch, run
   `mise run release:prepare`, review the guide diff and commit it with the
   existing signing configuration. Preparation does not resolve dependencies or
   download anything.
3. Run `mise run release:check`, focused tests and the candidate procedure below.
   Capture the exact head and CI/review evidence after the final bot update.
4. Merge the PR once the release decision is made. **The merge is the release
   gate:** the tag, the build and the publication follow from it without another
   approval.

**Validate the final head after every bot regeneration of a minor release.**
Release Please rebuilds its branch from main when its generated body changes,
which drops the preparation commit; the same workflow run then commits it
again. Hand edits in the release PR are still discarded. Wait for the run to
finish, then validate the final head; a quiet main during that window helps. Do
not present earlier CI/review evidence as covering a later regenerated head.

## Validate a local candidate

Use `mise tasks` for the task index:

| Task | Evidence and writes |
| --- | --- |
| `release:check` | Offline version, dependency, configuration, guard and installation-guide checks for every release unit. No writes or setup dependencies. |
| `release:tag` | Checks that the tag in `RELEASE_TAG` may be released from this checkout and prints its unit. First job of `release.yml`. |
| `release:compatibility` | Runs packages that need a gem of another unit against its lowest and newest allowed published versions. Reads RubyGems.org; nothing to check today. |
| `release:prepare` | Deterministic installation-guide requirement updates for every unit, needed only for a minor release. No registry resolution. Local fallback for the workflow. |
| `release:prepare:pr` | CI only. Refuses to run outside `release-please.yml` on main. Commits the prepared guides of the checked-out release PR as the App. |
| `release:build` | A unit's canonical archives with a two-build hash comparison. `-- connectrpc-http2` selects the engine; the default is the train, which also needs the eight tested connectrpc-hyper platform archives and their smoke evidence (`RELEASE_HYPER_ARTIFACTS`, `RELEASE_HYPER_EVIDENCE`), and `candidate.json`. No installation or publication. |
| `release:hyper:collect` | Copies connectrpc-hyper archives and smoke evidence into the flat `vendor/hyper/release-artifacts` and `vendor/hyper/release-evidence` directories that `release:build` reads. |
| `release:candidate` | For the train: existing installed-package/generation/RBS checks followed by the canonical archive build. Uses normal scoped setup prerequisites. |
| `release:tools` | Installs the frozen Sigstore signing bundle (`release/Gemfile`) into `vendor/sigstore`. |
| `release:publish` | CI only. Refuses to run outside `release.yml` on a release tag. |

Run the focused release specs and workflow checks first:

```sh
mise run release:check
mise run test -- spec/release_unit_spec.rb spec/release_train_spec.rb spec/release_compatibility_spec.rb spec/release_preparation_spec.rb spec/release_publisher_spec.rb spec/release_candidate_spec.rb spec/hyper_cross_spec.rb spec/package_build_spec.rb spec/ci_runtime_spec.rb
mise run lint:workflows
```

Package/tooling handoff requires the normal graph **once per pinned Ruby**,
with `rack:verify` following `verify`:

```sh
mise run verify
mise run rack:verify
MISE_RUBY_VERSION=4.0.9 mise run verify
MISE_RUBY_VERSION=4.0.9 mise run rack:verify
```

These cover core generation/installation, Rails 8.1,
Async and Falcon. Add the distinct missing leaves, rather than re-running all
of `release:candidate` after them:

```sh
mise run testing:package
mise run otel:package
mise run prometheus:package
mise run yabeda:package
mise run health:package
mise run sentry:package
mise run rbs:check
mise run rbs:package
mise run grpc:status:check
mise run floors
MISE_RUBY_VERSION=4.0.9 mise run testing:package
MISE_RUBY_VERSION=4.0.9 mise run otel:package
MISE_RUBY_VERSION=4.0.9 mise run prometheus:package
MISE_RUBY_VERSION=4.0.9 mise run yabeda:package
MISE_RUBY_VERSION=4.0.9 mise run health:package
MISE_RUBY_VERSION=4.0.9 mise run sentry:package
MISE_RUBY_VERSION=4.0.9 mise run rbs:check
MISE_RUBY_VERSION=4.0.9 mise run rbs:package
MISE_RUBY_VERSION=4.0.9 mise run grpc:status:check
```

`release:build` for the train (and so `release:candidate`) also needs the tested
connectrpc-hyper archives and one smoke evidence record per archive and Ruby
minor, in two flat directories named by `RELEASE_HYPER_ARTIFACTS` and
`RELEASE_HYPER_EVIDENCE`. Without them it stops and names both variables. The
complete set comes from a hyper-gems run, and the local checkout must be the
exact commit that run checked out. The source gem and the canonical build both
take `SOURCE_DATE_EPOCH` from the checked-out commit, and the candidate rejects
a tested source gem whose bytes differ from its own build ("Tested source gem
differs from the canonical build"), which a different commit normally causes.
A pull request run checks out GitHub's synthetic merge commit (`refs/pull/<number>/merge`,
`GITHUB_SHA` for the `pull_request` event), not the PR head. Read the commit
from the checkout step's log of the run that produced the artifacts, which
prints `HEAD is now at <sha>` and then the full SHA, and check it out detached
(`git fetch origin <sha>`, or `refs/pull/<number>/merge` while it still points
there). Runs on a push to main check out the pushed commit, and tag-triggered
release runs check out the tag's commit in every job. Download the run's
`connectrpc-hyper-*` and `hyper-smoke-*` artifacts, flatten them with
`release:hyper:collect` and build:

```sh
git switch --detach <checked-out-sha>
gh run download <run-id> --pattern 'connectrpc-hyper-*' --dir vendor/hyper/downloaded/archives
gh run download <run-id> --pattern 'hyper-smoke-*' --dir vendor/hyper/downloaded/evidence
mise run release:hyper:collect -- vendor/hyper/downloaded/archives vendor/hyper/downloaded/evidence
RELEASE_HYPER_ARTIFACTS=vendor/hyper/release-artifacts RELEASE_HYPER_EVIDENCE=vendor/hyper/release-evidence \
  mise run release:build
```

The `Hyper gems / Check the release candidate` job runs the same
`release:build` in every hyper-gems run, at that run's checkout, so a green job
is the hosted equivalent of this procedure.

Locally, `HYPER_CROSS_TWICE=1 mise run hyper:cross -- <platform>` builds one
archive into `vendor/hyper/cross/<platform>/`, and
`ruby gems/connectrpc-hyper/scripts/install_smoke.rb vendor/hyper/cross/<platform> vendor/hyper/evidence/<platform>-<minor>.json`
smokes it and records evidence (use `mise run hyper:smoke:source -- vendor/hyper/cross/ruby vendor/hyper/evidence/ruby-<minor>.json`
for the source gem). Run `mise run release:hyper:collect` with no arguments to
collect those outputs. A host can only smoke its own platform, so a complete
local candidate still needs the other platforms' archives and evidence from CI.

Hosted CI owns its clean matrix evidence; it is separate from local results.
Preserve unexplained failures and resolve them before broadening validation.
Run `release:candidate` instead when starting a bounded package-only
qualification, not as an extra duplicate graph after full verification.

The existing package checks validate independently reviewed exact manifests,
MIT notices, third-party notices and descriptor bytes, signatures and push hosts.
They install archives offline into fresh `GEM_HOME`/`GEM_PATH` outside the
checkout. Their generated consumers cover core alone, Rack, Rails with Rack,
Async, Falcon with Async, testing, API-only OTel, Prometheus, Yabeda, Sentry and
the health service with its Apache-2.0 schema notice.
Installed RBS checks cover all gem-discovered signature libraries, the
engine's without core,
composed framework opt-ins and
real generated runtime consumers. Here "signatures" means RBS, not cryptographic
gem signing; published gems carry Sigstore attestations instead. Generator checks reproduce fixtures; never hand-edit generated
Ruby or RBS files.

The canonical build requires a clean Git checkout and Ruby 3.4.12. It derives
`SOURCE_DATE_EPOCH` from the source commit timestamp, records the Ruby/RubyGems
versions, and uses the existing private staging builder. Executables have mode
0755 and ordinary files 0644; checkout modes remain untouched. Every archive's
manifest, bytes, notices and modes are checked against its owning source, and
a second temporary build must produce identical SHA256 hashes for all of them.
This proves repeatability in the recorded lane, not cross-Ruby bit identity.

Output is `vendor/release/<unit>/<version>/<commit>/`, so two units at the same
version and commit stay apart. It holds exactly the unit's `.gem` files, twenty
for the train, and `candidate.json`, which records the unit, source revision,
epoch, tool versions, and each archive's file, platform, member inventory and
hash. The directory must be missing or empty. The candidate is assembled in a
private sibling directory and moved into place only after every check passes, so
a failed build leaves the output untouched. Smoke evidence is attempt-specific,
so `candidate.json` leaves it out and stays deterministic for a revision.
Preserve an existing candidate; use a new reviewed commit for a changed
candidate instead of mixing or overwriting artifacts. Local lane builds retain
their established isolated package directories. Stale older archives are not
selected by glob.

## Publish a release

The release workflow runs only on `v*` and `connectrpc-http2-v*` tags. Its first
job, `tag`, has only `contents: read` and runs `release:tag`: the tag must be
the exact tag of one unit at the checkout's version, that unit's releases must
be on, and its manifest must record the version. So a wrong tag fails before
anything is built. `hyper_gems` runs only for the train. `publish` runs for the
train only after `hyper_gems` succeeded and verified its archives, and for the
engine only when `hyper_gems` was skipped.

`publish` runs in the `release` environment, with job-scoped `contents: write`
and `id-token: write`. It uses no dependency caches. RubyGems trusted publishers
match its filename and environment, so renaming either breaks publication.
`release:publish` runs these steps:

1. It repeats the tag check and requires the checkout to be the tagged commit. It
   then verifies that `candidate.json` is for this unit, version and commit, that
   it records each of the unit's expected archives exactly once with its platform
   and hash, and that each gem's internal dependencies precede it in publication
   order.
2. It finds the GitHub release for the tag, polling for up to five minutes
   because Release Please creates the draft just after the tag. If that release
   is already published, it only verifies its assets and archives.
3. It checks that RubyGems.org has every version the unit needs from [another
   unit](#order-between-units), and then checks all of the unit's archives on
   RubyGems.org before uploading or pushing anything. A gem name that already
   exists must be owned by `jimeh`, even when its bytes match (checked once per
   name), and an archive that already exists must have the candidate's SHA256.
   One versions snapshot per gem name is matched by version and platform; more
   than one matching row, or one without a SHA256, stops the run. Pending
   publishers do not reserve names. RubyGems.org does not list yanked versions,
   and pushing a yanked version fails, which stops the run for a maintainer
   decision.
4. It uploads any missing assets to the draft. An existing asset must be fully
   uploaded and match the candidate's SHA256, and an unexpected asset stops
   the run.
5. It pushes the archives in dependency order. For the train:
   1. `connectrpc`.
   2. `connectrpc-rack`, `connectrpc-async`, `connectrpc-testing` and
      `connectrpc-otel`.
   3. `connectrpc-on-rails` after Rack, and `connectrpc-falcon` after Async.
   4. `connectrpc-prometheus`, `connectrpc-yabeda`, `connectrpc-health` and
      `connectrpc-sentry`, which depend only on core.
   5. `connectrpc-hyper`, which depends only on core: its eight platform
      archives in `HyperPlatforms::NATIVE` order, then its source gem last, so
      Bundler never resolves the source gem while a platform gem is missing.

   For each archive missing from RubyGems.org, it signs the archive with
   `sigstore-cli` using the job's GitHub OIDC identity and pushes it with
   `gem push --attestation`. Each push exchanges a fresh OIDC token for a
   15-minute RubyGems key. The exchange asserts owner `jimeh`, which RubyGems
   requires before a pending publisher can create a new gem. Each archive gets
   its own Sigstore bundle and push. Archives found in step 3 are skipped.
6. It publishes the draft, and marks it latest for the train only. With
   immutable releases enabled, GitHub then locks the tag and assets and adds its
   release attestation.

RubyGems' own action, `configure-rubygems-credentials` v2.1.0, cannot assert an
owner, so the script performs the exchange itself. `sigstore-cli` is pinned to
0.2.3, the signer that `rubygems/release-gem` uses against RubyGems.org;
0.3.0 adds Rekor v2 signing and needs separate review. The bundled RubyGems
3.6.9 accepts `--attestation` but does not sign on its own. Archives that are
already published are matched by SHA256 only; their attestations are not
re-verified, for connectrpc-hyper as for the other gems.

### connectrpc-hyper archives

`connectrpc-hyper` publishes nine archives under one gem name: a platform gem
for each of `x86_64-linux`, `aarch64-linux`, `x86_64-linux-musl`,
`aarch64-linux-musl`, `arm64-darwin`, `x86_64-darwin`, `x64-mingw-ucrt` and
`aarch64-mingw-ucrt`, each carrying the extension for Ruby 3.4 and 4.0, plus the
source gem. The release workflow's `hyper_gems` job calls the reusable
[hyper-gems workflow](../.github/workflows/hyper-gems.yml), which PR CI also
runs, so a release builds and tests exactly what CI does:

- Its jobs have only `contents: read`: no `id-token`, no environment and no
  caches. They finish before `publish` starts.
- `build` runs `HYPER_CROSS_TWICE=1 mise run hyper:cross` for each platform and
  the source gem. Platform gems build in rb-sys-dock images pinned by OCI index
  digest (`HyperPlatforms::IMAGES`, whose tag must equal the bundled rb_sys
  version). A host `cargo metadata --locked` preflight rejects a stale
  `Cargo.lock`, and the build fails if the copy's `Cargo.toml`, `Cargo.lock` or
  extension `Cargo.toml` changed. The MinGW builds link without PE timestamps or
  COFF symbol tables (`HyperPlatforms::MINGW_RUSTFLAGS`). The job then moves the
  archive out, deletes the work copy, Cargo home and rb-sys-dock cache, rebuilds
  from empty caches at the same absolute paths, and fails unless both SHA256
  match. The paths must stay the same: rb-sys-dock mounts the work copy at its
  host path with the cargo target directory under it, and darwin linkers embed
  those absolute object paths (and an LC_UUID derived from them) in the binary.
  Every CI run builds at the same workspace path, so a release rebuild
  reproduces the bytes CI tested. The source gem builds on Ruby 3.4.12 with the
  commit time as `SOURCE_DATE_EPOCH`, as the candidate does.
- The smoke jobs install every platform gem offline into a fresh `GEM_HOME` on
  a native runner for its OS and architecture (Ubuntu x86_64 and arm64, Alpine
  images for musl, macOS 15 arm64 and Intel, Windows Server 2025 x64 and
  Windows 11 arm64), with Ruby 3.4 and 4.0, check that the installed platform
  and the loaded extension's Ruby minor are right, and make real cleartext and
  TLS calls. The source gem compiles at install time with Rust 1.98.0 on
  Ubuntu. Each leg uploads a `hyper-smoke-<platform>-<minor>` record of the
  archive's file name, SHA256 and platform with the Ruby that exercised it.
- The darwin gems build on Linux in the osxcross-based rb-sys-dock images,
  which contain Apple's `MacOSX11.1.sdk`. The deployment targets, not the SDK,
  set the floors: macOS 11 for `arm64-darwin` and 10.13 for `x86_64-darwin`.
  Apple's Xcode and SDK agreement licenses the SDK for use on Apple-branded
  computers running macOS; osxcross leaves that question to its users. This was a maintainer
  decision for #174: the digest-pinned images rebuild darwin binaries bit for
  bit, while native macOS builds would follow each runner image's Xcode.
  Building on native macOS runners is the alternative if that changes.
- The `x86_64-darwin` smokes run on `macos-15-intel`, which GitHub announced
  as supported until about August 2027
  ([runner-images #13045](https://github.com/actions/runner-images/issues/13045)).
  `macos-26-intel` has been generally available since February 2026
  ([changelog](https://github.blog/changelog/2026-02-26-macos-26-is-now-generally-available-for-github-hosted-runners/))
  and is the move when `macos-15-intel` retires. Without any Intel runner,
  `x86_64-darwin` would keep building but lose its native smoke; decide then
  whether to ship it untested natively or drop it.
- `candidate` ("Check the release candidate") needs the build and every smoke
  job. With no secrets or `id-token`, it downloads the archives and evidence
  into the same flat directories as `publish` and runs `release:build` (below)
  at the run's checkout. In pull request CI this proves the publish inputs
  before a release; in a release run it checks them before `publish` starts.
- `verified` runs after the others with `if: always()` and sets its output to
  `true` only when every other job succeeded. No other job is conditional or
  `continue-on-error`. Every smoke job needs the whole build matrix, so one
  failing build leg skips every smoke leg and `candidate`, and `verified`
  fails.

For the train, `publish` runs only when the result of `hyper_gems` is `success`
and its `verified` output is `true`. A failed or skipped job skips every job that
needs it unless that job sets a conditional such as `always()` or `!cancelled()`
([`jobs.<job_id>.needs`](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax#jobsjob_idneeds)).
`publish` needs `!cancelled()` to run for the engine after a skipped
`hyper_gems`, so its condition names every accepted result for each unit, and a
spec evaluates that condition for all of them. It never runs Docker. It downloads
the nine archives and eighteen evidence records into separate flat directories,
and `release:build`:

1. requires exactly the tested source gem and one archive per platform, and
   requires the tested source gem to equal the canonical source build byte for
   byte;
2. checks each platform archive: name, version and platform, no extension
   build, exactly the `connectrpc ~> M.m.0` runtime dependency (no `rb_sys`),
   Ruby `>= 3.4, < 4.1.dev`, RubyGems `>= 3.3.22` for musl and `>= 0`
   otherwise, `lib` as the only require path, the source gem's metadata, push
   host, MFA flag, licenses and project URIs, a gemspec file list equal to the
   archive members, and members equal to the source gem's files without
   `Cargo.toml`, `Cargo.lock` and `ext/`, plus one non-empty 0755
   `lib/connectrpc/hyper/<minor>/connectrpc_hyper.<so|bundle>` per Ruby minor,
   with every other member's bytes equal to the source and mode 0644;
3. requires one evidence record per archive and Ruby minor whose file name,
   SHA256 and platform match, rejecting missing, extra, duplicate or
   mismatched records.

Any failure stops before `candidate.json` is written. The `verified` gate stops
`publish` from starting; the evidence check ties the published bytes to the
tested ones even if a gate is misconfigured.

### One-time account setup

These settings live outside the repository. They are not verified by CI.

| Where | Setting |
| --- | --- |
| RubyGems.org, `jimeh` account | One pending trusted publisher per gem name (one covers all of a gem's platform archives): repository owner `jimeh`, repository `connectrpc-ruby`, workflow `release.yml`, environment `release`. |
| GitHub `release` environment | Deployment policy allowing only `v*` tags, plus `connectrpc-http2-v*` before the [engine's first release](#turn-the-engines-releases-on). No required reviewer, on purpose: [the release PR is the gate](#the-release-gate). |
| GitHub repository settings | Enable immutable releases. Optionally add a tag ruleset that lets only the release App create `v*` and `connectrpc-http2-v*` tags. It restricts tag creation only: anyone with write access can still dispatch the workflow on an existing tag. |

**Pending publishers expire 12 hours after creation**, and a pending publisher
does not reserve a gem name. Create each one shortly before merging the release
PR that first ships its gem. After the first publication each one becomes a
normal trusted publisher on its gem. On 2026-11-14 the original seven gem names
returned 404 from the RubyGems.org API, on 2026-11-15 so did
`connectrpc-prometheus` and `connectrpc-yabeda`, and on 2026-11-16 so did
`connectrpc-health`, and on 2026-11-19 so did `connectrpc-hyper`. On 2026-12-20
so did `connectrpc-http2`. `connectrpc-sentry` is already published. A release
that first ships a gem needs its pending publisher created within 12 hours
before that release.

### Before 0.3.0

0.3.0 is the first release with `connectrpc-hyper`. Before merging its release
PR:

1. Confirm a green hyper-gems run (`Hyper gems / ...` checks) on the release
   PR's final head.
2. Within 12 hours before the release, create the pending trusted publisher for
   `connectrpc-hyper` on RubyGems.org (owner `jimeh`, repository
   `connectrpc-ruby`, workflow `release.yml`, environment `release`), after
   confirming the name still returns 404 from
   `https://rubygems.org/api/v1/gems/connectrpc-hyper.json`.
3. Recommended: make `Hyper gems / Verified` a required status check on main,
   so a PR cannot merge with a failing or skipped archive leg.
4. Review the build, smoke and candidate logs of that hyper-gems run before
   merging. The release run repeats those jobs, and `publish` starts by itself
   once they succeed.

### The release gate

Merging a release PR is the only approval of a release. The `release`
environment has no required reviewer, by the maintainer's choice, so check
everything before the merge. The environment still limits which tags can
publish. A person with write access who pushes a tag that matches its checkout's
version, or dispatches the workflow on such a tag, also publishes without a
further approval.

## Partial failure recovery

RubyGems publication is not atomic across archives, and the GitHub release
stays a draft until every archive is on RubyGems.org. If the job fails, fix the
cause, then resume in one of two ways:

- Re-run the failed `publish` job. GitHub keeps the successful `hyper_gems`
  jobs and their outputs from the earlier attempt
  ([re-running jobs](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/re-run-workflows-and-jobs)),
  so `publish` reuses the run's tested archives and evidence and rebuilds only
  the canonical source archives. A re-run of the whole workflow, or a failed
  `hyper_gems` job, rebuilds and retests the hyper archives first.
- Dispatch the release workflow on the same tag. That is a new run: for the
  train, it rebuilds and retests all nine hyper archives before `publish`.

Each unit recovers on its own: its tag selects its candidate, draft release and
archives, so a partly published engine does not affect a train release, and the
reverse. The only link is a train gem that needs an engine version. Finish that
engine release first, then re-run the train's `publish` job.

The hyper-gems artifacts are kept for 14 days. A publish-only re-run more than
14 days after the build fails at the download step before it uploads or pushes
anything. If a publish-only re-run is skipped or cannot download the run's
artifacts, dispatch the workflow on the same tag to rebuild and retest them.

Either way the candidate is rebuilt from the tagged commit, and its bytes must
match every asset already on the draft and every archive already on
RubyGems.org, so a retained artifact is never replaced or mixed with a
different build. For connectrpc-hyper this relies on reproducible platform
builds: a rebuilt platform archive that differs from a retained draft asset or
registry archive stops the run. Already-published archives are skipped, and
missing ones are pushed in publication order.

A mismatch stops the run before it uploads or pushes anything more. This
covers a conflicting registry version or gem owner, a conflicting, unexpected
or incomplete draft asset, and a rebuild that no longer matches retained bytes.
It requires a maintainer decision. Do not automatically yank, retag or replace
versions.

The draft's assets may be deleted only while none of the unit's archives exists
on RubyGems.org at the tagged version, for example when a later runner image
rebuilds different bytes before any push. A draft release is not public, so
that version has not been released yet. Once any archive at that version is
published, including a single platform gem with the source gem still absent,
the retained bytes are the only valid candidate. An interrupted upload leaves an incomplete asset, which is always
safe to delete. When repair requires a new version, release a new version of
the whole unit and document the partial release and its migration implications.

Release Please creates its commits and tags, and the workflow creates the
guide preparation commit, through the GitHub API as the App, not with a local
GPG key. GitHub signs App commits made without a custom author or committer.
Normal source commits, including a local `release:prepare` fallback, stay
signed.

## Primary references

- [Release Please manifest/bootstrap behavior](https://github.com/googleapis/release-please/blob/v17.6.0/docs/manifest-releaser.md).
- [Generic version annotations](https://github.com/googleapis/release-please/blob/v17.6.0/docs/customizing.md#updating-arbitrary-files).
- [Pinned action inputs](https://github.com/googleapis/release-please-action/blob/45996ed1f6d02564a971a2fa1b5860e934307cf7/action.yml).
- [Draft releases and `force-tag-creation`](https://github.com/googleapis/release-please/blob/v17.6.0/docs/manifest-releaser.md).
- [Pre-1.0 bump implementation](https://github.com/googleapis/release-please/blob/v17.6.0/src/versioning-strategies/default.ts).
- [RubyGems trusted and pending publishers](https://guides.rubygems.org/trusted-publishing/).
- [RubyGems owner assertion for new gems](https://github.com/rubygems/rubygems.org/blob/master/app/models/pusher.rb) (`notify_missing_pending_owner`).
- [Sigstore Ruby CLI](https://github.com/sigstore/sigstore-ruby/tree/v0.2.3).
- [GitHub immutable releases](https://docs.github.com/en/code-security/supply-chain-security/understanding-your-software-supply-chain/immutable-releases).
- [GraphQL `createCommitOnBranch`](https://docs.github.com/en/graphql/reference/mutations#createcommitonbranch).
- [Signature verification for bots](https://docs.github.com/en/authentication/managing-commit-signature-verification/about-commit-signature-verification#signature-verification-for-bots).
- [Triggering a workflow from a workflow](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/trigger-a-workflow#triggering-a-workflow-from-a-workflow).
- [`jobs.<job_id>.needs` and skipped dependents](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax#jobsjob_idneeds).
- [Re-running workflows and jobs](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/re-run-workflows-and-jobs).

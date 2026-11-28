# Build composition

The [root build](../build.zig) selects the target, optimization and registration
profile. Package build files own their libraries and tests.

| Owner | Registered work |
| --- | --- |
| [runtime.zig](runtime.zig) | Runtime applications, Board assets and shared package/build objects |
| [checks.zig](checks.zig) | Cross-component checks, consumer examples, benchmarks and development exporters |
| [test_modules.zig](test_modules.zig) | Explicit native fixture imports across test domains |
| [native_fixtures.zig](native_fixtures.zig) | Immutable client and authority prefixes assembled from actual runtime artifacts |

Development builds register both graphs. `-Dchecks=false` registers only runtime
targets and does not access `tests/` or SDK source. Nix runtime and SQL gateway
packages use this profile with those trees excluded from their input source.
Requesting a disabled check fails as an unknown step; enabling checks requires
their actual inputs. Missing fixtures must never silently remove a target.

Both graphs share the same runtime modules and artifact objects. Test registration
adds dependencies to those objects instead of reconstructing runtime binaries.
The local `transit` executable imports the registered node, query host, SQL
gateway and Board entry-point modules. The standalone artifacts and private
local roles share those modules and package identities. Board assets are linked
into the executable; the supervisor launches independent role processes from it.

Artifact composition, process placement and durable partition authority are
separate decisions. A single `transit` executable can start several role
processes; installing a standalone role does not give it shared-data or
replication semantics. The [nightly container campaign](../tests/performance/load/containers.md)
measures the published runtime image without rebuilding these targets. Build
profile and distributed-runtime follow-up is tracked in
[issue #378](https://github.com/spoke-sh/transit/issues/378).

The CLI's streaming executable hash directly links the pinned OpenSSL crypto
library already used by SQL TLS. Runtime CPU dispatch accelerates full SHA-256
verification without raising the portable binary's CPU requirement. The CLI
lifecycle checks include known digest vectors and independent Zig SHA-256
comparisons across streaming boundaries.

The fixture registry declares shared Zig modules and their direct imports.
Scenario implementations live under their [test owners](../tests/README.md).
The registry creates each shared module once, then connects imports so every
consumer in a graph sees the same types, including mutually dependent fixtures.
Package modules come from the composing build; fixtures do not import sibling
package source files.

Use `zig build test-build` in `nix develop` to compile integration probes.
Run the affected [test task](../tasks/test.just) to qualify actual behavior;
compilation alone does not exercise a service, provider or failure schedule.
The disk-backed catalog policy tests run through `just test::local-catalog` in the
required `storage-query` lane. The component aggregate does not repeat that same
workload in `core`; the standalone catalog assertions and workload are unchanged.

For an explicit native fixture prefix, run the harness resolver inside the pinned
shell:

```sh
python3 -B tests/runner/launch.py tests/harness/native_artifacts.py prepare clients --optimize Debug
python3 -B tests/runner/launch.py tests/harness/native_artifacts.py prepare authority --optimize ReleaseSafe
```

The command prints a complete prefix in Zig's build cache. Pass it explicitly to
the consuming package builder or scenario; do not modify its files. The build
graph owns dependency caching and keeps optimization profiles separate. Each
local invocation asks Zig for current outputs and records source identity, resolved CPU,
target, compiler, definition and file hashes under `.cache/native-artifacts/`.
Changed source during compilation, missing output or a mismatched set/profile
prevents publication of a successful record. Build-graph timing includes cache
lookup and collection; it is not a measurement of compilation alone.

Hosted SDK preparation can instead consume an explicit `CI_NATIVE_BUNDLE_DIR`
publication from the same source revision. The producer builds portable baseline
CPU artifacts through this graph, transports only its declared files, and retains
executable permissions. Import verifies source/Git identity, compiler, target,
profile, definition and every output hash before returning the prefix. A missing
or mismatched publication fails. This shares builds across machines; it never
shares mutable installed consumers or successful test results.

The client set contains both native libraries, their hosts, the administration
client and HTTP/gRPC workers. The authority set contains the node. These helpers
do not reuse mutable installations or test outcomes. Existing task consumers that
still use install prefixes retain their own build steps until migrated explicitly.

## Changing the release version

All Transit-owned packages use the root [VERSION](../VERSION). The build captures
Git provenance once per configuration; ordinary Git builds recheck it on every
invocation, while `-Dsource-revision` supplies explicit metadata to isolated
builders. See the [release policy](../docs/handbook/reference/versioning.md#software-releases).

Coordinate a version change with transit-sdks. Update `VERSION`, package manifests, exact Transit dependency
pins, embedded SDK version resources, loader expectations, consumer fixtures and
current installation examples together. Preserve upstream dependency versions and
historical evidence. Regenerate package-manager locks using the pinned tools;
`python3 -B tasks/version.py` checks owned versions and dependency pins. Add new
package formats to that check when introducing them. The binding archive builders
read `VERSION` directly.

Commit and qualify the release set before tagging that exact clean commit
`v<version>`. `python3 -B tasks/version.py --tag v<version>` checks tag identity as
well as package consistency. CI applies this gate to tag pushes. Never move a
published tag or replace an artifact with different bytes under the same version.


Nightly builds create a source-bound identity with
`python3 -B tasks/release_identity.py create --channel nightly --date YYYYMMDD --output PATH`.
Set `TRANSIT_RELEASE_IDENTITY` to that absolute path for packaging. The record
contains the base version, effective version, immutable tag, full source SHA,
source epoch and per-language package versions. Consumers reject a record from
another checkout. Pass its effective version through `-Drelease-version` for Zig
or `releaseVersion` for the Nix runtime derivation. Package builders transform
owned pins and loader version literals in temporary staging trees; source
manifests and third-party dependency versions remain unchanged.

The release workflow retains each qualified native runtime archive before
starting container export, SDK packaging and downloaded-installer checks. The SDK workflow at the commit in `build/sdk-source.json` builds the language archives and tests their loaders and installed consumers against those runtime artifacts. The assembler verifies both source commits and the checksums before combining the assets.
Those jobs report independent results; publication still requires every runtime,
container, SDK, documentation and Homebrew gate plus ordinary CI. Container
conversion failures retain public image configuration diagnostics separately
from installation state. Retrying an image job reuses the original runtime
archive and source identity rather than rebuilding the runtime.
Release artifact downloads make at most three attempts, waiting 5 and 15 seconds
between failures, including failures while obtaining the signed download URL.
Every attempt selects the same named artifact from the same workflow run. An
exhausted download fails its job and blocks publication; build and qualification
steps retain their original failure behavior.
Pull requests build nightly candidates without publishing, so installed SDK
checks exercise prerelease dependency pins and native-loader version markers.
Manual candidates can select stable or nightly versions; tag publication uses
the exact stable version in `VERSION`.
New PR commits cancel their obsolete candidate runs so qualification follows the
latest source. Nightly and stable publication runs stay serialized and are never
automatically cancelled by an update. Cancelled candidates retain their failed
or incomplete outcome; they supply no passing release evidence.

Downloaded runtime archives also supply the Board onboarding gate on both native
Linux architectures. The workbench schedule runs the single installed executable
with its embedded roles and assets from a private directory, using explicit
proof-only catalog and SQL credentials. API checks cover paginated discovery,
exact-definition previews, complete/empty results, write refusal and revocation.
Chromium checks Catalog, column profiles and temporary Workbook cells and rejects
external asset requests. This job installs browser tooling but does not build the
frontend or runtime; ordinary source-built Board checks remain separate.
The installed runtime gate also runs the real controlling-terminal transcript
and external-editor schedule with no executable discovery through `PATH`. After
a clean retained restart, it accepts another row, kills the supervisor, joins
all owned children and checks the retained rows and replacement generation.
The same schedule applies to native x86_64 and ARM64 downloads.

Board's authorization checks provision test profiles through the private
`operation-fixture` driver. Use `nix develop .#release-checks --command just
test::release PREFIX` to build it against the pinned static musl/OpenSSL inputs
and qualify it alongside its matching runtime. The helper's musl target requires
static linkage; the installed proof rejects an ELF interpreter or shared-library
dependency in either runtime binaries or this helper. CI retains the qualified
driver as a separate artifact.
Downloaded and public-release checks restore that architecture's driver from the
same workflow and select it explicitly through `TEST_TRANSIT_OPERATIONS`, so
they require no Nix installation or inherited checkout build outputs. The driver
stays outside the distributed runtime archives and public release assets.

### Public registry setup and retry

GHCR package visibility is separate from the public repository and the workflow's
`packages: write` permission. GitHub initially creates organization packages as
private. After the first upload, a package administrator must open each package's
**Package settings**, choose **Change visibility**, and select **Public**.
GitHub makes this visibility change permanent. See its
[package visibility guide](https://docs.github.com/en/packages/learn-github-packages/configuring-a-packages-access-control-and-visibility#configuring-visibility-of-packages-for-an-organization).

The current release set contains `transit`,
`transit-query-host`, `transit-board`, and the separate `transit/charts/transit` Helm
package in [spoke-sh's package list](https://github.com/orgs/spoke-sh/packages).
The image inventory is owned by [package_release.py](../tasks/package_release.py).
Adding a new image also requires configuring its package visibility; subsequent
versions of an existing public package retain that setting.

The `published` jobs deliberately use empty registry credential stores. An
`unauthorized` response after successful upload requires checking public package
access; logging into the verification job would hide the installation failure.
The public GitHub Release can already exist while these checks fail, and the
nightly channel does not advance. After correcting access,
[retry the failed jobs](https://cli.github.com/manual/gh_run_rerun) of that same run:

```sh
gh run rerun RUN_ID --repo spoke-sh/transit --failed
```

This reuses the captured source and published artifacts. Both architectures must
pass the anonymous download checks before nightly promotion. Preserve immutable
tags and versioned bytes; do not replace the release to repair its access settings.
See the [distribution contract](../docs/handbook/reference/distribution.md#publication-and-retries)
for publication and retry guarantees.

## Standalone SQL frontend distribution

`python3 -B tasks/compiler_frontend.py --write` creates the deterministic
`build/artifacts/transit-sql-frontend.tar.gz` package from the four authoritative
SQL frontend, protocol, memory and spatial packages. The fast gate regenerates
it in memory and rejects drift. Its root manifest exposes only those modules;
it contains no runtime, Arrow, compiler or development-flake dependency.
Standalone consumers pin the immutable archive URL and Zig content hash. The
archive is a generated distribution, never another source owner. Refresh it
with any change to its source packages or the root release version.

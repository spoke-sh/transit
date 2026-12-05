# 47. Release distribution

[Roadmap](README.md) · **Status:** In Progress

[Design](#design) · [Delivery](#delivery-checklist) · [Acceptance](#acceptance-checklist) · [Evidence](#delivered-scope-and-evidence)

## Outcome and scope

Distribute immutable verified artifacts with matching documentation and runnable installed onboarding.

**Next delivery:** Close the platform, installation and artifact dependencies, then compose M46 evidence at the release revision.

**Planning review target:** 2026-12-11. Set or revise the completion forecast
after reviewing the next delivery unit, its blockers and the remaining acceptance
work. No implementation completion date is asserted by this documentation review.

## Design

### Scope boundaries

Publish a qualified tagged revision with one artifact/compatibility manifest.
Existing [Nix packages](../../nix/README.md) and
[source onboarding](../handbook/guides/quickstart.md) are the baseline, not a release pipeline.

Consume the qualified [operations and upgrade procedures](27-operations-and-recovery.md).
This milestone packages and verifies their installation experience; operational
recovery, compatibility and conversion semantics remain with that owner.

### Remaining dependencies

- After [M12](12-application-modules-compilation-and-testing.md) is qualified,
  distribute `transitc build` and `transitc test` with their exact compiler/contract
  identity and the common `.transit`/`build.transit` language. Exercise installed
  recursive builds, pinned package fetching and frozen offline rebuilds; verify
  that generated `.sql` executes on the declared compatible runtime without
  source packages. Keep build-tool and runtime artifact profiles distinct, and
  preserve the current interface compiler until its explicit cutover is qualified.

- Deliver explicit local/node/edge/worker and development-tool artifact profiles
  under [tracker #378](https://github.com/spoke-sh/transit/issues/378). Retain one
  implementation per role and keep the convenient embedded `transit` distribution.
  Narrow build inputs, isolate Board asset preparation from headless artifacts
  and separate generators/examples/proofs from normal runtime outputs. Measure
  compilation, linking, frontend preparation and image size independently;
  source-module reuse does not prove executable-link reuse. Preserve exact
  versions, definitions and matched upgrade inventories across profiles.
- Qualify the [nightly container workflow](../../tests/performance/load/containers.md)
  twelve hours after release scheduling. Consume the existing promoted channel
  and immutable OCI digest; never rebuild the measured server or implicitly use
  an unpromoted candidate. Missing promotion is a failed prerequisite. Keep
  campaign publication separate from release/channel promotion, and preserve
  driver and runtime identities when the performance checkout is newer.

- Qualify and publish the first tagged release, including anonymous registry
  visibility. Preserve any failed or incomplete hosted result in the PR handoff.
- macOS requires replacements for Linux terminal/inotify handling, parent-death
  supervision and the synchronized authority clock. Windows additionally needs
  its process, terminal and native I/O integration. Packaging cannot remove those
  runtime safety requirements. Linux ARM64 SDK and container jobs are part of the distribution matrix;
  successful native hosted execution remains required before advertising that release set.
- Board catalog discovery, dataset previews and temporary workbooks are
  implemented; the release workflow now exercises them from installed packages.
  Saved/shared workbooks and governed review still depend on the remaining
  [workbench scope](32-board-reimplementation.md), and cannot yet complete those
  capability-dependent onboarding criteria.
- Installed MCP business-resource/App checks depend on
  [the planned MCP service](33-mcp-service-and-apps.md). There is no endpoint
  or App package to distribute yet.

Static/component checks and a running server do not complete the milestone's
remaining capability-dependent onboarding matrix.

### Desktop implementation follow-ups

Nightly publication and Linux ARM64 distribution land first. Desktop ports are
separate changes, in this order:

1. Define and test platform owners for parent/child lifetime, trusted clock
   sampling, terminal input, editor save detection, private files and durable
   replacement. Preserve uncertainty bounds and failure/recovery gates; a precise
   wall-clock timestamp alone does not establish a bounded time sample.
2. Port macOS ARM64, then Intel. Qualify native startup, SQL, retained restart,
   abrupt supervisor loss, interactive console/editor behavior and installed SDK
   consumers before adding archives and Homebrew selection to publication.
3. Port Windows x64, then ARM64. Supply target OpenSSL dependencies, process job
   containment, console/signal handling and private/durable filesystem operations;
   qualify the same runtime and SDK schedules before adding archives and a
   checksummed PowerShell installer.

Initial cross-compilation found a Windows stderr-handle initializer that is now
resolved at runtime. Further Windows work includes private spill-file creation
and target TLS libraries. macOS ARM64 SDK fixtures cross-compile with the pinned
compiler; this does not qualify execution, native packaging or the local server.
These probes do not add desktop targets to the supported distribution matrix.

## Delivery checklist

### Required capability coverage

- [ ] Inventory executables, libraries, SDKs, contracts, embedded assets and deployment
   packages with owners, dependencies, notices and supported OS/architecture.
   External MinIO/Substrate artifacts retain their identities.
- [ ] Build archives, checksums, provenance and manifests for GitHub Releases. Pin
   exact contract/ABI identifiers; shared v1 labels do not prove compatibility.
- [ ] Publish version-pinned Nix outputs, a verified HTTPS installer, Homebrew,
   Docker/OCI and Helm packages where qualified. Define cache trust, registry
   ownership and failure/rollback policy.
- [ ] Package SDKs/libraries with generated resources and native dependency closure.
   Test consumers outside the checkout, including the qualified
   [direct-client, Station and mixed programming models](36-programming-model.md).
   An ordinary data-client installation must not require the optional Station
   runner artifact; each release advertises its actual operation/language matrix.
- [ ] Publish matching handbook/specifications and test installed startup, SQL access,
   the first-dataset walkthrough, declared computation and policy inspection,
   application installation and compatible worker replacement. State the released
   object kinds and lifecycle capabilities explicitly; an installed server alone
   does not complete onboarding.
   Include the qualified [Board workbench](32-board-reimplementation.md) and
   its embedded assets: exercise catalog discovery, bounded preview, a saved
   workbook and configured review capabilities from the installed package
   without checkout assets, a frontend development server or CDN dependencies.
- [ ] Package the qualified MCP endpoint and App assets with their shared contracts,
   identity configuration and exact host/extension support matrix. Exercise one
   published business resource from an installed agent host without repository
   state. Preserve the public `transit server` / `transit console` command boundary;
   any separately justified stdio bridge has an explicit packaging owner.

## Acceptance checklist

- [ ] Execute the milestone-specific caller or experiment criteria below; retain
  failures, incomplete outcomes and the limits of each profile.
- [ ] Verify the required dependency, authorization, recovery and resource boundaries
  through their owning checks before declaring the profile complete.
- [ ] Link executed results, update the public owners, and review every delivery
  and acceptance item before changing the milestone and index to Completed.

### Release gate

Tag automation qualifies before publishing. Partial publication is visible and
retryable without replacing immutable artifacts. Installed commands work at the
documented prefixes without development-shell state.

Require matching artifacts, platform smoke tests, notices and the selected
[qualification evidence](46-qualification-and-benchmarks.md). Explain fresh
installation versus incompatible upgrade, preserve revocations and reject
mismatches before execution. Application revisions remain separate from runtime
upgrades.

## Delivered scope and evidence

### Delivered foundation

- Server and console help end after their options; component guides retain the
  configuration and operating instructions.
- One `VERSION` baseline (`0.0.1`) aligns runtime, SDK and package metadata.
  The CLI embeds Git provenance; Nix passes its source revision explicitly.
  CI checks package consistency and exact clean release tags. See the
  [release policy](../handbook/reference/versioning.md#software-releases).

- Tag automation builds the static Linux x86_64 bundle and per-executable images,
  packages the existing Helm chart, and gates GitHub Releases/GHCR publication on
  ordinary CI plus installed/container checks. PR/manual runs only build.
  The repository installer checks downloads before selecting a versioned prefix.
  See the [distribution reference](../handbook/reference/distribution.md).

- Distribution automation also builds Linux ARM64 executables on a native runner,
  installs downloaded archives without Nix, and checks embedded Board assets,
  inspection, SQL and retained restart. The curl installer supports a verified
  offline download directory. Post-publication checks exercise anonymous Release,
  image and chart downloads.
- GitHub Release SDK archives cover the nine language packaging families and a
  Zig source dependency closure. ReleaseSafe native bindings target Linux x86_64 and ARM64
  with glibc 2.28; their loader/dependency checks reject Nix linkage. The workflow
  runs existing installed raw/Station consumers, plus the archived Zig
  application's installation, interruption and compatible replacement schedule.
  Public language registries are deferred by the repository owner.
- The artifact assembly includes a source-pinned handbook/specification archive
  and a generated Linux Homebrew formula with exact executable archive hashes.
  The Homebrew gate installs the actual candidate and exercises its runtime.

These are executable publication gates, not a record that every new job has
passed or that a public release exists. First publication and the new platform,
SDK and installer matrix must complete before closing their acceptance items.

- Nightly distribution uses a source-bound prerelease identity, per-language
  package version mappings, the shared publication matrix, and an explicit
  installer channel. The channel advances only after anonymous checks pass;
  immutable tags and assets are retained. Executed hosted publication remains
  a separate acceptance requirement.
- Native Linux x86_64 and ARM64 jobs build and exercise every SDK family and
  container image. Assembly verifies both image closures and publishes one OCI
  index per executable; installed and anonymous checks run on both architectures.
- Downloaded release executables run Board's catalog/result API schedule and a
  native Chromium onboarding gate on both Linux architectures. These reuse the
  workbench's explicit catalog/SQL connections, bounded previews and temporary
  workbook scenarios. Runtime and frontend assets come from the release archive;
  source-built Board checks remain separate. The added jobs still require
  successful hosted execution before this onboarding item is qualified.
- Installed native downloads also run the existing controlling-terminal and
  editor interaction scenarios. A supervisor-death schedule joins its children,
  restarts against retained disk data and checks accepted rows and activation
  fencing. Successful execution of these additional platform gates remains
  required; registering them does not qualify a release.

[Planning provenance and earlier records](../history/roadmap.md#m47)
retain the original source, decisions and qualification limits. The checklists
above own current delivery; earlier plans do not add another execution sequence.

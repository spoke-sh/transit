# Development workflow and test ownership implementation

[Roadmap](../roadmap/README.md) · **Status: Completed**

This supporting engineering plan completes the test organization and development
feedback work begun in PRs #175–#181. It does not insert or renumber a product
milestone. The intended outcome is that contributors can find a declaration's
checks, run the appropriate scope, and inspect complete, attributable results
without unnecessary compilation, packaging or environment setup.

The foundation is merged in [PR #185](https://github.com/spoke-sh/transit/pull/185)
from `refactor/test-workflow-foundation`, frozen at `6f6fbc521`. The remaining
implementation and qualification are delivered in
[PR #186](https://github.com/spoke-sh/transit/pull/186) from
`refactor/test-workflow-completion`. This split follows the user's request to
submit the foundation before completing the plan. The checklist records the
implemented changes, executed scopes and retained limits; neither registered
commands nor partial runs count as completed qualification.

## Source basis and scope

The starting revision is `a610ecd5dcff22f2d0177b61b905a8e985252c13` (PR #181).
Its tracked inventory contains 1,405 files under `tests/`, including 487 root
files: 276 Python and 107 Zig files. Ordinary CI selects 103 tasks in seven lanes.
The cost budgets at the start qualify an earlier 33-task inventory. The final
[calibration](qualification/verification.md#test-ownership-and-development-workflow--2026-10-27)
establishes separate limits for the expanded suite. These counts describe the starting revision, not a future quota.
The [source and execution baseline](../../tests/runner/development-workflow-baseline.json) preserves
every tracked test file's size/hash and the original check/lane/nesting catalogs.
It is a migration audit record, not another live execution inventory or a passing
qualification result. The [file disposition map](../../tests/runner/development-workflow-migration.json)
records every original file's destination, role and original reference consumers.
The [ownership audit](development-workflow-audit.md) records current task/artifact
boundaries, dynamic consumers and explicitly unregistered helpers.

The user paused the separate storage milestone work so this branch can migrate
the storage/query test owners as well as the other domains. Preserve any work
outside this checkout. The local Argon review transcript is an untracked input;
do not commit it or treat its proposed speedups and task counts as measurements.

Current ownership references are the [test index](../../tests/README.md),
[contributor guide](../handbook/guides/contributing.md),
[verification limits](../handbook/reference/verification.md),
[task guide](../../tasks/README.md), and [toolchain guide](../../nix/README.md).
Current semantics continue to belong to the handbook and owning packages.

### Delivered foundation

- [x] Preserve the former root test ledger, rewrite its inbound links and make
  `tests/README.md` a navigation index ([PR #175](https://github.com/spoke-sh/transit/pull/175)).
- [x] Run formal feedback independently of SDK qualification
  ([PR #176](https://github.com/spoke-sh/transit/pull/176)).
- [x] Establish listing defaults for `just check` and `just ci`, explicit check
  scopes, clean-source checking and a shared contract-exporter build graph
  ([PR #177](https://github.com/spoke-sh/transit/pull/177)).
- [x] Group orchestration and check tools under their current `tests/tooling/`
  owner ([PR #178](https://github.com/spoke-sh/transit/pull/178)). This owner moves
  to `runner/` below; the earlier change does not complete the final layout.
- [x] Remove the second ordinary execution of the SDK catalog aggregate while
  checking the required nested language schedules
  ([PR #179](https://github.com/spoke-sh/transit/pull/179)).
- [x] Separate generic service helpers from the explicit Ursula fixture and add
  package/interface contribution instructions
  ([PR #180](https://github.com/spoke-sh/transit/pull/180)).
- [x] Separate frontend dependency, Board asset and runtime Nix inputs, with
  source-invalidation controls and clean package builds
  ([PR #181](https://github.com/spoke-sh/transit/pull/181)). Runtime source still
  contains executable tests; runtime/test build separation remains below.

## Required final layout

Only `README.md` and `AGENTS.md` remain as tracked files at the test root. The
allowed immediate directories are exactly the following owners. Create nested
directories for real groups of work; package units and SDK language-only units
remain with their implementations outside this tree.

```text
tests/
  README.md
  AGENTS.md
  runner/
  harness/
  catalog/
  storage/
  query/
  runtime/
  interfaces/
  sdk/
  verification/
    README.md
    AGENTS.md
    models/
    simulation/
    mutations/
  fixtures/
  performance/
  evidence/
```

| Owner | Responsibility and migration sources |
| --- | --- |
| `runner/` | Selection, execution inventories, timing, reporting, layout checks and orchestration controls; current `tooling/`, CI budgets and execution bookkeeping |
| `harness/` | Processes, readiness, explicit provider/environment setup, faults and artifact mechanics; reusable parts of mixed server/ABI fixtures |
| `catalog/` | Object/definition identities, schemas, dependencies, lifecycle declarations and current policy |
| `storage/` | Direct WAL/Table acceptance, objects, segments, physical codecs, retention and recovery; explicit local and Ursula profiles |
| `query/` | Planning, execution, logical values, source cuts and result semantics; independent SQL/relational oracles |
| `runtime/` | Station, delivery, supervision, application execution and recorded effects |
| `interfaces/` | Native wire, SQL protocols/sessions, CLI, Board, HTTP/gRPC, Flight, reactive interfaces, installation, launchers and public diagnostics |
| `sdk/` | Installed consumers, language peers, shared conformance, ABI/host boundaries and interoperability |
| `verification/` | Semantic invariants and limits, formal models, deterministic schedules and mutation campaigns; task execution metadata belongs to `runner/` |
| `fixtures/` | Shared independent test inputs; canonical contract fixtures keep their existing contract/package owner |
| `performance/` | Workloads, benchmark drivers, comparisons and active budgets from the existing benchmark families |
| `evidence/` | Navigation and specifically justified reproducibility records; ordinary run output belongs in ignored runner output and CI artifacts |

Classify by assertion and boundary, not a filename prefix. For example,
`storage.py` exercises Ursula, `fixtures.py` verifies canonical signing vectors,
and `operations/` contains both drivers and domain behavior. The latter must not
become a generic-harness dumping ground. Direct data-plane tests do not acquire
Station actors merely because they share process helpers.

## Execution rules

- Preserve required scenarios, assertions, seeds, bounds, deadlines, backend
  profiles, language coverage and current-policy/recovery gates. Removal or
  consolidation requires an explicit coverage mapping and executed replacement.
- Keep pure moves/path fixes, harness refactors, behavior fixes and performance
  changes in distinct commits. Move all active callers with their owner; do not
  leave forwarding scripts, fallback imports or duplicate implementations.
- Use existing Just modules. Defaults list commands; do not add top-level
  aliases such as `check-fast` or `ci-clean`. Keep focused commands executable.
- Keep independent expected values independent of production implementations.
  Share mechanics and immutable build outputs, not another scenario's state.
- A new fast/unit profile must be audited for disk, process and external-service
  work, including tests embedded inside packages. Preserve the broad aggregate.
- Compilation caches distinguish profiles. Measure compilation, installation
  and packaging separately; do not assume every profile switch recompiles code.
- Retain standalone package-manifest checks and actual packaged-runtime builds.
  A root module build or static import check establishes a different boundary.
- Never skip missing test inputs to make a runtime package build succeed.
  Separate the build graphs explicitly and fail missing inputs in their owner.
- Retained observations and live benchmark budgets have different owners. Never
  move active inputs into evidence-only CI selection or Nix exclusions.
- Preserve existing evidence hashes, failures and original attribution. When
  removing routine generated output from the current tree, link its immutable
  archived source revision. Keep original commands and identities intact. Do not
  treat manually authored pass records as a substitute for runner results.
- Do not mark models planned in later milestones as implemented or proved.
  Keep finite exploration, implementation correspondence, disk recovery,
  process death and power-loss claims distinct.

## Feedback targets and remaining cost priorities

The workflow must reduce waiting time as well as organize ownership. Working
feedback targets are under one minute for the fast profile, 5–15 minutes for
ordinary focused PR feedback, and 20–30 minutes for warm ordinary full
qualification. These are directional targets, not achieved results, mandatory
time ceilings for this PR or a replacement for qualified regression budgets.
Missing a target does not authorize runtime redesign within this workflow plan.
Report cold costs, aggregate runner time and complete/browser/external profiles
separately. Preserve the same required
coverage when comparing costs; sharding alone can reduce elapsed time while
increasing aggregate work.

The [hosted run at `fd2adf7f0`](https://github.com/spoke-sh/transit/actions/runs/40425464863),
before the latest reuse changes, supplies the initial cost priorities:

| Cost | Observed time |
| --- | --- |
| Each SDK lane, including setup | 71–72 minutes |
| C/C++ SDK aggregate | 32.2 minutes |
| Cross-language interoperability aggregate | 17.1 minutes |
| Core check aggregate | 22.8 minutes |
| SDK development-shell preparation | 7–9 minutes per lane |

These costs overlap: aggregates and setup are parts of lane totals. Other lanes
fail before finishing, so their durations understate complete work. The
[comparison run at `cbf04c0e7`](https://github.com/spoke-sh/transit/actions/runs/40423756480)
also records a completed 39-task growth lane taking 100.1 minutes. That is a
different source basis, not a same-revision comparison or a successful full run.
Retain both elapsed time and aggregate runner cost when evaluating changes.

Large sequential aggregates, repeated preparation and live scenario execution
all contribute. For example, one Elixir query schedule in the SDK run takes
87 seconds across 275 rounds; compilation caching cannot remove that execution
cost. Broad code-change selection also repeats work unrelated to many PRs.
Attribute costs to phases before selecting an optimization.

Work through the following priorities using the existing checklist. Each session
should record which cost it addresses and the executed comparison; a new
performance idea does not automatically expand the branch's scope.

| Priority | Bounded work in this branch | Checklist and completion evidence |
| --- | --- | --- |
| 1. Prepare matching artifacts once | Reuse immutable native and package outputs within each source/toolchain/target/profile. Reuse across jobs only where measured transfer and preparation costs justify it. | P10.2–P10.4, P10.8: matching consumers pass; preparation work decreases; incompatible or incomplete artifacts reject. |
| 2. Shorten sequential aggregates | Split independent scenarios in the largest C/C++, interop, core and growth aggregates using existing tasks and bounded workers/jobs. Share preparation before splitting where possible. | P10.6, P11.5, P12.4: scenario coverage is unchanged; report elapsed time, total runner work and resource pressure. |
| 3. Remove repeated setup and proven duplicate execution | Audit nested builds, installed-consumer compilation and provisioning. Retain independent language, package, physical-disk and recovery boundaries. | P9.4, P10.3, P10.5: map each removed execution to an executed replacement; separate setup from scenario time. |
| 4. Narrow ordinary PR selection safely | Start with reviewed dependency groups in the current inventory. Run proposed selections alongside full qualification before enabling them. | P11.1–P11.4: changed dependency, rename/deletion and unknown-path controls pass; shared or unknown changes retain full coverage. |
| 5. Reduce measured harness overhead | Change fixture setup or polling only for a demonstrated cost with a small, isolated fix and behavior controls. | P2.3–P2.5, P10.5: preserve deadlines, recovery schedules, private mutable state and observed outcomes. A measured decision to retain existing behavior is valid. |

### Scope boundary for this branch

The user's scope clarification on 2026-10-26 limits this work to durable workflow
improvements that remain useful through the storage cutover. Finish the ownership
migration, automatic result capture, matching build reuse, bounded scheduling,
conservative selection and their qualification. Prefer the existing Zig/Nix build
graphs and runner metadata; do not build a general cache service, universal
dependency analyzer or new scheduling framework. Documentation caching and shared
fixtures may conclude with a recorded decision to keep the current implementation
when the measured saving does not justify added invalidation or isolation risk.

[Milestone 2](../roadmap/02-storage-and-query-performance.md) owns local WAL/object/segment
mechanisms and bounded readers. [Milestone 3](../roadmap/03-live-storage-and-sql-cutover.md)
owns the remaining installed storage/SQL wiring and retirement of superseded
Table staging. This branch does not optimize actor mailbox batching, Table
fragmentation, durable-operation round trips or storage synchronization merely
to accelerate tests. The direct data plane uses WAL-backed Table and segment
owners; Station actors remain the application/process/effect plane. Preserve
Station's runtime and recovery checks after the data-plane cutover.

Some existing data-path schedules and provider setup may become unnecessary as
those milestones replace their implementations. Keep them until the owning
cutover identifies and executes replacement coverage; then remove the superseded
implementation and checks together. Future savings are an expectation to measure,
not a reason to claim current speedups or drop coverage now. Re-measure full lanes
after the cutover rather than building elaborate reuse around a retiring path.

Stop a performance investigation here when it requires product architecture
changes, a new general-purpose subsystem or weaker assertions. Record the measured
residual cost and its owning milestone/issue. Correct regressions introduced by
this migration; distinguish pre-existing product failures with reproducible
evidence and explicit ownership. An unresolved required check remains failed.
This scope boundary changes neither the qualification sample requirements below
nor the rule that failed, skipped or incomplete work cannot pass a gate.

## Implementation checklist

Checkbox identifiers are stable review references. Record completion with the
implementing commit and a concise validation reference in the progress table.
Detailed execution logs belong in ignored run artifacts, then selected evidence;
this plan is not another chronological test transcript.

### P0 — Establish the plan and qualified baseline

- [x] P0.1 Inspect current task/build/source ownership and the Argon review;
  reconcile its suggestions against current code and the agreed directory tree.
- [x] P0.2 Create the implementation branch and this acceptance checklist.
- [x] P0.3 Capture a tracked file/task baseline, existing nested executions,
  language/backend coverage and retained-evidence hashes at the starting revision.
- [x] P0.4 Diagnose and repair the existing collation-cutover qualification gaps
  in separate commits: the unified SDK Table source and independent query-plan
  fingerprint oracle. Audit other affected callers of the same contract.
  Source serializers, new bundle plans and lookup consistency checks preserve
  the declared vector across all ten Station SDKs; four independently encoded
  collation fixtures exercise every installed consumer.
- [x] P0.5 Establish a comparable successful baseline for the current inventory
  before performance changes. Record source, toolchain, workload, profiles,
  machine and cache conditions. Failed or incomplete runs remain incomplete.

### P1 — File inventory, runner and layout enforcement

- [x] P1.1 Map every tracked test file to destination, owner and role: executable,
  helper, oracle, input, model, active budget or retained observation. Identify
  its scenario/task, consumers, required artifacts and qualification boundary.
- [x] P1.2 Move `tooling/` to `runner/`; move execution inventory, task ownership
  checks and CI budget/report machinery there. Keep semantic invariants and
  classified limits with verification; keep one current authority per catalog.
- [x] P1.3 Add a layout check to the existing fast inventory. Initially permit
  only enumerated unmigrated root files/directories, shrinking those exceptions
  per batch. Reject new root files, unknown owners and stale inventory entries.
- [x] P1.4 Test the check with actual added/moved files, missing owners, duplicate
  destinations and stale exceptions. Verify nested task ownership after moves.
- [x] P1.5 Update workflow callers, Just recipes, Python roots, formatter globs,
  docs and build references. Run runner regressions and committed-source fast
  checks before continuing.

### P2 — Shared harness and invocation boundaries

- [x] P2.1 Audit reusable mechanics in `server.py`, ABI/host helpers and native
  operation drivers. Extract process/environment/artifact ownership while
  leaving assertions and expected outcomes in their domains.
- [x] P2.2 Standardize an explicit Python test import root and supported launch
  convention. Update nested scripts and example consumers together; remove
  accidental working-directory and per-file depth assumptions.
- [x] P2.3 Give fixtures explicit matching binary paths and explicit backends.
  Keep mutable installations, ports, credentials and durable state private to
  their scenarios. Preserve failed installations when investigation needs them.
- [x] P2.4 Preserve bounded startup, child-exit detection, signal/restart behavior
  and joined cleanup. Execute failure controls and real local/Ursula schedules.
- [x] P2.5 Measure setup separately. Share a running service only if reset and
  isolation are demonstrated, including grants, quotas, snapshots and background
  work; run independent/order controls. Keep destructive recovery isolated.

### P3 — Verification organization and evidence integrity

- [x] P3.1 Group formal runners with their models/configurations; keep canonical
  Lean contract specifications with their owning contract where appropriate.
- [x] P3.2 Move deterministic drivers, replay corpora and implementation schedules
  into `simulation/`, with explicit domain subgroups.
- [x] P3.3 Move mutation campaigns and negative controls into `mutations/`.
  Preserve source-edit matching, committed clone isolation and detection rules.
- [x] P3.4 Make verification README/AGENTS navigational and instructional. Move
  reusable methods beside their owners and historical accounts to history.
- [x] P3.5 Execute affected models, replay/determinism controls and mutation
  campaigns at their existing bounds. Compiler failures do not detect mutations.

### P4 — Performance inputs, automatic results and archival references

- [x] P4.1 Consolidate benchmark families under `performance/`, separating
  drivers, workloads, active budgets and tests from recorded observations.
- [x] P4.2 Audit existing records by purpose. Remove routine generated run output
  from the current tree after preserving immutable source-revision links and
  hashes. Keep active inputs and specifically justified reproducibility data with
  their owners; moving every historical log into a new folder is insufficient.
- [x] P4.3 Update consumers of active budget/reference data, source selectors,
  CI routing, artifact publication paths and current documentation links.
- [x] P4.4 Verify that executable inputs still invalidate owning builds/checks
  while inert evidence does not. Exercise renamed-file and unknown-input controls.
- [x] P4.5 Run benchmark runner/oracle checks and affected real workloads. Keep
  old driver hashes intact and establish current baseline identities explicitly.
- [x] P4.6 Standardize automatic per-task result, log and artifact capture across
  local, clean and hosted runs. Preserve failure and interruption status, source,
  command, toolchain and completion metadata. Test missing/incomplete artifacts;
  ordinary results must not require manually authored evidence files or commits.
- [x] P4.7 Publish runner-generated summaries and artifacts with an explicit
  retention policy. Long-lived scientific or regression references need a stable
  archived identity; a temporary CI URL alone does not replace a required input.

### P5 — Installed SDK ownership

- [x] P5.1 Move shared conformance schedules and language-specific peers into
  `sdk/`, retaining installed-consumer separation from SDK implementation units.
- [x] P5.2 Update all package builders, native fixture inputs, language compiler
  commands, temporary projects, examples, interop and scenario catalogs.
- [x] P5.3 Preserve every required SDK family, direct catalog nested execution,
  incompatible-definition rejection, ownership/lifetime and uncertain-call check.
- [x] P5.4 Execute migrated installed consumers outside the source tree against
  explicit matching artifacts. Run actual example binaries and interop schedules.

### P6 — Public interfaces

- [x] P6.1 Move native/wire checks, SQL sessions and protocols into interface
  owners; move SQL planning/result oracles to query rather than protocol folders.
- [x] P6.2 Group CLI/console, Board, HTTP/gRPC, reactive and Flight peers and
  schedules with their owning interface. Preserve read-only inspection gates.
- [x] P6.3 Group installation, launcher, configuration and reference deployment
  checks. Keep reusable provisioning in harness and installation assertions here.
- [x] P6.4 Execute affected protocol, installed, browser, launcher and external
  provider profiles. Record unavailable infrastructure as unqualified, not passed.

### P7 — Catalog and query semantics

- [x] P7.1 Move identity, definition, dependency, schema and current-policy
  scenarios into catalog, with their independent contract validators.
- [x] P7.2 Move planning, logical values, execution, snapshot and result scenarios
  into query, including SQL/relational oracles and their native drivers.
- [x] P7.3 Split mixed operation modules by responsibility using explicit Zig
  module interfaces where needed; preserve test executable targets and behavior.
- [x] P7.4 Execute declaration, authorization, snapshot, bounded query, complete
  result, lifetime and recovery scenarios affected by the moves.

### P8 — Storage and application runtime

- [x] P8.1 Move WAL, object, segment, codec, retention and direct Table recovery
  checks into storage with explicit local/provider ownership.
- [x] P8.2 Move Station, delivery, supervision, application lifecycle and effect
  scenarios into runtime. Assign mixed core tests by the boundary they assert.
- [x] P8.3 Preserve supported provider tests and retained actor-runtime checks.
  Remove superseded data-path checks only with an identified, executed replacement.
- [x] P8.4 Execute local and Ursula disk/restart/fault coverage and affected
  application runtime schedules. Keep tmpfs and physical-disk evidence distinct.
- [x] P8.5 Reach the exact final root/owner layout. Remove all migration exceptions,
  old directory aliases and temporary forwarding mechanisms.

### P9 — Honest test profiles and runtime build inputs

- [x] P9.1 Inventory the root test graph and package-embedded tests by component,
  disk integration, process faults, external services and contract validation.
- [x] P9.2 Establish truthful focused profiles, retaining the complete aggregate
  and assigning every moved check to required CI execution. Keep package-local
  checks discoverable without inventing redundant root task aliases.
- [x] P9.3 Separate runtime and test build registration explicitly so runtime
  packaging can omit test source. Missing requested test inputs must still fail.
- [x] P9.4 Audit remaining exporter/validator duplication against exact commands,
  arguments, input definitions and validators before consolidating executions.
- [x] P9.5 Qualify runtime/gateway packages from committed source without tests or
  SDKs; test invalidation for runtime, assets, manifests, fixtures and evidence.
- [x] P9.6 Execute every redistributed disk/fault/contract check and prove full
  inventory coverage. A smaller fast profile does not establish an overall speedup.

### P10 — Artifact reuse and phase measurements

- [x] P10.1 Record relevant source/input identity, compiler, target/CPU, options,
  optimization profile, ABI/definition and output hashes for shared artifact sets.
  Prefer existing Zig/Nix artifacts to a new general-purpose cache framework.
- [x] P10.2 Keep Debug and ReleaseSafe sets distinct. Pass immutable outputs to
  SDK builders and scenarios instead of depending on mutable `zig-out` contents.
- [x] P10.3 Avoid repeated native/package work only for matching inputs. Never
  reuse test outcomes, mutable installations or incomplete build publications.
  Start with nested C/C++ and interop preparation; map duplicate executions before
  removing them. Cross-job artifact transfer must save measured total work.
- [x] P10.4 Add wrong-source/profile/definition and interrupted-build controls;
  verify concurrent callers cannot observe partial or mismatched artifact sets.
- [x] P10.5 Record compilation, installation, packaging, provisioning, scenario
  execution and teardown separately, including failures and incomplete work.
- [x] P10.6 Measure bounded concurrency for independent package checks while
  retaining each package's own manifest boundary and controlling resource use.
- [x] P10.7 Evaluate local documentation cache reuse with clean production checks
  retained. Verify generated references/search/specification invalidation before
  adopting it; record a measured decision if no safe improvement is established.
- [x] P10.8 Run the same required SDK schedules and compare work/time against the
  qualified baseline. Do not equate a profile switch with a compilation cache miss.
  Report C/C++, interop and development-shell preparation separately; retain
  residual scenario costs for the owning storage/runtime milestone.

### P11 — Dependency-aware selection and resource scheduling

- [x] P11.1 Extend current execution metadata with reviewed input/dependency and
  resource ownership, including shared fixtures, generated contracts and consumers.
  Use bounded, audited groups; unmodeled dependencies retain full qualification
  rather than requiring a universal dependency analyzer before delivery.
- [x] P11.2 Compute affected PR coverage transitively; shared/unknown inputs and
  unavailable comparison data must never silently select less qualification.
  Keep main/release full qualification and preserve both rename endpoints.
- [x] P11.3 Exercise changed package, SDK, fixture, budget, model, contract, build,
  harness, evidence, deletion, rename and unknown-path selection controls.
- [x] P11.4 Compare proposed scoped selections with full runs before enabling
  them. Document selection limits; a directory match is not a dependency proof.
- [x] P11.5 Schedule heavy disk/build workloads within measured resource limits;
  keep formal feedback early and mutable outputs isolated. Preserve all scenarios.
  Evaluate scenario splits in C/C++, interop, core and growth using existing
  tasks/jobs, accounting for repeated preparation and total runner cost.

### P12 — Qualification and final PR

- [x] P12.1 Audit the complete migration map, final directory policy, task/scenario
  coverage, current links and immutable evidence hashes. Account for every original
  file and required execution, including deliberate replacements/consolidations.
- [x] P12.2 Freeze the qualification inventory and relevant source/toolchain/
  workload profiles. Run affected complete/browser and external profiles as well
  as ordinary CI; state each scope and actual result explicitly.
- [x] P12.3 Collect at least three successful ordinary warm samples and one
  dependency-cache-miss sample. Record GitHub cache and upstream Nix substitute
  conditions separately; one cold run does not establish cold variance.
- [x] P12.4 Report first useful feedback, required completion, aggregate runner
  time, phase costs, cache transfer and relevant peak memory/disk pressure.
  Compare like workloads and publish remaining bottlenecks and regressions.
  Distinguish measured workflow gains from unmet feedback targets and anticipated
  storage-cutover savings; record residual costs without expanding this branch
  into runtime redesign.
- [x] P12.5 Establish current regression budgets from that evidence. Preserve
  the old 33-task qualification as historical; do not silently certify 103 tasks.
- [x] P12.6 Finish owner README/AGENTS, contributor/task/toolchain documentation,
  and one concise qualification account with selected raw evidence. Keep current
  workflows discoverable without this plan or a chat transcript.
- [x] P12.7 Clean up only this work's temporary clones, artifacts requiring no
  retention and stale branches/worktrees. Preserve user notes and unrelated work.
- [x] P12.8 Submit the review-ready completion PR after the foundation snapshot
  in #185, with completed checklist, logical commit map, executed evidence and
  comparison results. Mark this plan Completed only when every required acceptance
  item is satisfied.

## Validation and completion policy

Use the pinned Nix environment. During each batch run the smallest meaningful
owning checks, then affected real callers/fault schedules from committed source.
Run clean check/lane qualification through `just ci clean`; a selected check is
not the complete suite. Preserve original failures and diagnostics before retry.
Do not increase deadlines, drop scenarios or weaken a budget to hide a regression.

Timing samples must identify their source, workload, toolchain, profile, backend,
machine and cache conditions. Compare a frozen scenario inventory. When a
necessary baseline bug fix changes behavior, apply the same fix to the comparison
basis before attributing a performance difference to this work.

Failure, cancellation, missing completion, skipped checks and unavailable external
infrastructure remain distinct. Unmet required gates keep this plan In Progress;
they are not automatically deferred to a later milestone or follow-up PR.

## Progress and evidence

The [earlier detailed checkpoints](https://github.com/spoke-sh/transit/blob/8dd62c8db/docs/roadmap/development-workflow.md#progress-and-evidence)
preserve intermediate file counts, failed runs, corrections and original source
attribution. The final [qualification account](qualification/verification.md#test-ownership-and-development-workflow--2026-10-27)
and [selected automatic records](../../tests/evidence/development-workflow-2026-10-27/README.md)
reconcile the checklist below. An earlier pass does not qualify a later source
automatically; failed manual profiles retain their outcomes.

| Stage | Implementation and executed evidence | Outcome and limits |
| --- | --- | --- |
| P0 — Baseline | Collation fixtures, the independent plan fingerprint, shared HTTP cancellation and terminal logging are corrected on both comparison and candidate sources. All ordinary and browser tasks pass at `40e70d202` in [run 40441691526](https://github.com/spoke-sh/transit/actions/runs/40441691526). The run takes 98.1 elapsed / 400.4 aggregate runner minutes with partial dependency-cache reuse. | Complete. These conditions are not a warm baseline. |
| P1 — Inventory/layout | All 1,405 original files are accounted for: 670 domain-owned files and 735 archived observations with original hashes. The root has two files and twelve owners, with no migration exceptions. The import/task audit includes dynamic SDK, example and fixture consumers. | Complete. |
| P2 — Harness | Shared process, readiness, immutable-artifact and private-installation mechanics have real child/isolation/exit/restart controls. Drivers use one explicit import root; installed children do not inherit a test PYTHONPATH. Six SQL ports are allocated together after reproducing duplicate independent discoveries. Ursula keeps distinct admin/public ports across restart; child-process controls and the complete installed Rust SDK pass at `ab7150250`. | Complete: three warm full runs, final cold run and the corrected provider fixture's full Rust recovery task pass. The separate generic server failures remain below. |
| P3 — Verification | Formal inputs, deterministic schedules and mutation campaigns have explicit owners. All 24 replay inputs retain their hashes. Authority/WAL/Console/Delivery and four Lean theorems pass; all 19 production mutants are detected. Native schedules retain authority/resource/delivery/scheduler/component correspondence. | Complete within the recorded finite bounds. |
| P4 — Results/performance | Automatic records retain commands, source/toolchain identity, outcomes, bounded logs, completion and nested phases. Current workload/oracle checks execute; successful vector, typed-pipeline and frozen-file runs contain 80, 320 and 324 samples. The mutation decoder now checks the current completion envelope and preserves uncertain outcomes. | Complete execution/reconciliation. Mutation and generic server schedules remain failed; running a workload does not turn its failure into a pass. |
| P5 — SDK ownership | All ten installed Station SDKs retain shared lifecycle/query/codec schedules and the interoperability ring; raw Go has its separate installed-client boundary. Debug/ReleaseSafe packages and immutable native inputs remain distinct. Both SDK lanes pass in all three warm samples and [cold run 40465924045](https://github.com/spoke-sh/transit/actions/runs/40465924045); the earlier browser failure remains separately attributed. | Complete: both SDK lanes pass in all four full samples. The account compares C/C++, interop and shell preparation, including slower observations. |
| P6 — Interfaces | Native, CLI, Board, SQL, serving, Flight and deployment callers follow their owners. Real SQL clients, TLS and bootstrap receipt-loss recovery pass. The corrected relational browser schedule passes locally at the `28ad2c80e` tree; contracts, strict checks and 102 frontend tests pass. Available external profiles are recorded below. | Complete within available profiles: all seven browser tasks pass in the final cold sample. Reference deployment infrastructure remains unavailable and unqualified. |
| P7 — Catalog/query | Compiler/oracle scopes retain 174 AST, 142 plan/Arrow, 72 unified-result, 280 DDL and 44 DML cases plus parameter controls. Current growth/interface lanes and external query lifecycle/expiry/session profiles execute through their moved owners. | Complete in the successful warm/cold samples, with separate external query evidence below. |
| P8 — Storage/runtime | All redistributed native scopes pass: 34 component roots, 14 fixture groups, four fault groups, 92 WAL/Table crash boundaries, 15 collection cases and three 12-race object-publication schedules. Local direct Tables pass 1,942 typed calls; provider-backed growth/recovery remains separate. | Complete execution of the moved scopes in the full samples. Broader bootstrap/uncertain-operation investigation remains in #124/#173. |
| P9 — Build boundaries | All 188 named build steps and 52 original aggregate edges are preserved. Actual runtime/gateway packages build and run without test/SDK source at `d326243ac`; disabled/missing test inputs reject and 23 Nix invalidation controls pass. All 34 standalone manifests retain their own checks. | Complete. |
| P10 — Reuse/phases | Lazy C/C++ peer preparation reduces six installations from 24 peer compilations to ten. Matching native/package reuse, distinct profiles, automatic interop phases and two-worker package compilation are implemented. Mutable fixtures and clean production documentation builds remain isolated. | Complete: package compilation 293.8 to 153.1 seconds, peer builds 24 to ten. Whole-SDK speedup is not established; no further reuse framework is planned. |
| P11 — Selection/resources | Reviewed formal-model and Go dependencies select their actual consumers; shared/unknown paths remain full. Rename/deletion, missing source, foreign format, omitted/duplicated tasks and child-environment controls pass. The 39-task growth lane is split 20/19 within seven jobs. Formal uses substitutes rather than a Nix archive that exceeded cache capacity. | Complete: four-CPU hosted observations, bounded two-worker package compilation and seven-job ceiling. Largest-child RSS is not aggregate peak memory. |
| P12 — Qualification/PR | The migration audit is complete. Clean committed-source fast qualification passes all 39 groups at `49546a3f4` in 28.6 seconds of check execution, excluding clone/shell setup. The successful comparison, available external profiles and scoped corrections retain exact source identities. | Three warm and one cold full sample pass; current budgets, account and owned cleanup are complete. Submitted in [PR #186](https://github.com/spoke-sh/transit/pull/186). |

### Measured preparation and selection boundaries

At clean `8333fdfcd`, fresh workspaces restricted to CPUs 0–3 compile all 34
package manifests in 293.8 seconds with one worker and 153.1 with two. Child CPU
totals are 426.9 and 422.1 seconds; largest child RSS is 544,280 and 544,396 KiB.
This single sequential pair retains dependency caches; it does not isolate
cache-order effects or establish aggregate peak memory or cold variance.

The C/C++ preparation observation falls from 140.9 to 91.9 seconds after lazy
peer compilation; the full owning aggregate and both Document schedules pass.
This is a setup measurement under concurrent host work, not a whole-lane speedup.
The ten-language interop ring passes in 810.5 seconds at the `50555d3c1` tree
with installation/pair phases; the checkout changes during that focused run, so
it is not a clean full-suite cost sample. Keep its ordered history together.

Private grants, quotas, snapshots and destructive recovery justify separate
installations. Documentation generation measures 64.5 seconds after clearing
generated state and 10.8 with it retained, but correct reference/search/specification
invalidation is not established for the retained state. Keep clean production
checks. These are bounded decisions to retain isolation, not unfinished cache work.

Actual selection-aware execution at `27b8d5a97` passes four formal tasks in
40.5 seconds and installed Go in 29.0 seconds. These manually supplied reviewed
inputs use warm workspace artifacts; they are not hosted focused-PR timings.
Their tasks also occur in the successful full comparison. The final selection
uses one source-bound v1 format; missing/foreign source or policy rejects before
children start. The runner consumes its selection variable before invoking
applications whose strict configuration rejects unknown `TRANSIT_` settings.

### Current full-run qualification

All three warm samples pass every ordinary and browser task at `93503e966`.
Each restores matching GitHub cache keys and transfers 22.01 GiB across its jobs.

| Sample | Full feedback, minutes | Aggregate runner minutes | First completed lane, seconds |
| --- | ---: | ---: | ---: |
| [40455488048](https://github.com/spoke-sh/transit/actions/runs/40455488048) | 75.2 | 363.3 | 226 |
| [40455490500](https://github.com/spoke-sh/transit/actions/runs/40455490500) | 82.0 | 416.1 | 205 |
| [40455492918](https://github.com/spoke-sh/transit/actions/runs/40455492918) | 74.7 | 375.0 | 230 |
| [Cold: 40465924045](https://github.com/spoke-sh/transit/actions/runs/40465924045), `ab7150250` | 85.7 | 463.5 | 226 |

Full feedback is shorter than the successful comparison's 98.1 minutes, but its
partial dependency-cache reuse prevents attributing the whole reduction to code.
Aggregate cost ranges from below to above the comparison's 400.4 runner-minutes;
there is no demonstrated consistent aggregate saving. C/C++ takes 30.5–33.2 minutes
versus 26.8 in the comparison despite compiling fewer peers. Keep these slower
observations alongside the controlled preparation gains. The 20–30-minute full
feedback target remains unmet; it does not expand this branch into runtime redesign.

The original [cache-miss attempt](https://github.com/spoke-sh/transit/actions/runs/40453741480)
fails the browser's first-response assertion: HTTP 429 is a pre-dispatch refusal
that the existing client retries identically. `28ad2c80e` instead observes the
final response, injects one refusal, verifies identical requests within the
unchanged three-retry bound and waits for the settled UI. Persistent refusal
still fails. The real disk-backed schedule passes locally with 504 public
requests. Production behavior and deadlines are unchanged. The failed run's
unfinished jobs are cancelled; it is not a qualification sample.

Replacement [cache-miss run 40459344495](https://github.com/spoke-sh/transit/actions/runs/40459344495)
at `722ae22df` fails when Ursula exits with `Address already in use` during the
Rust SDK's deliberate store restart. The log does not identify the socket owner.
The pinned provider binds admin first; the fixture leaves admin ephemeral, allowing
it to consume the selected public port. `ab7150250` allocates distinct admin/public
ports together and preserves them across restart. Child-process collision,
restart and occupied-endpoint controls pass, as does the complete installed Rust
SDK task with disk recovery, HTTP/gRPC and direct catalog checks. This removes a
reproduced self-collision mechanism without proving the hosted socket's owner.
The failed cold attempt cannot qualify P12.3.

The final implementation [cache-miss run 40465924045](https://github.com/spoke-sh/transit/actions/runs/40465924045)
passes every ordinary lane, all seven browser tasks and the aggregate gate at
`ab7150250`, with zero GitHub restored bytes and upstream Nix substitutes available. It includes the browser transport-fault control, stricter
cost reporting and listener correction. The warm samples retain their earlier
source and do not claim these added controls ran there. Later documentation and
reporting-budget edits retain that implementation-source boundary.

The active budget allows 100 elapsed / 500 aggregate runner minutes for warm
runs and 105 / 560 for cold, with 27 GiB / zero GitHub restore respectively.
These initial reporting thresholds use the largest successful observation in
each profile plus 20% headroom, rounded up to five minutes or one GiB. They are
separate from improvement targets and correctness gates. One cold sample does
not establish cold variance. The old 33-task limits retain their historical source.

The [cache-seeding attempt](https://github.com/spoke-sh/transit/actions/runs/40453738558)
also fails: Station bootstrap completes, but the initial direct Table total does
not reach its expected value within the existing deadline. Its private hosted
installation is not in the uploaded artifacts; the available task log establishes
the failure, not its cause. Remaining jobs are cancelled after preserving completed
results. This run had partial cache reuse and never qualified as a warm sample.

The repository reports a 10 GB Actions-cache limit. One generation of the former
four Nix archives totals approximately 10.5 GiB before Zig or duplicate branches.
Formal now uses upstream substitutes; three Nix archives plus the Zig cache occupy
about 9.5 GiB in the observed generation. No quota or runner class changes.
Future unrelated cache keys can still evict entries. The reporter requires matching
run-source task/lane/browser identities; the old 33-task budget never qualified
this expanded inventory. The new limits use the measured eight-lane inventory. Missing, conflicting or echoed policy text cannot
establish warmth.

### External and manual execution limits

Available external profiles pass with their own sources and scopes:

| Profile | Executed evidence |
| --- | --- |
| Application | [40441787577](https://github.com/spoke-sh/transit/actions/runs/40441787577), `8333fdfcd`; two stages, 576.5 seconds |
| Discovery | [40441786385](https://github.com/spoke-sh/transit/actions/runs/40441786385), `8333fdfcd`; all 13 stages, 2,172.3 seconds |
| Reactive lifecycle | [40445518654](https://github.com/spoke-sh/transit/actions/runs/40445518654), `04d37829a`; 519.8 seconds |
| Query | Clean local `c78be2f79`; lifecycle 67.2 seconds, disk expiry/restart 193.6 and SQL sessions 401.5 |
| External SDK | Local `87ce7b164`; Python/Node fault stages, 47.5 seconds |

The generic installed-server task still fails locally on bootstrap/confirmation
timeouts. Corrected mutation drivers retain 17 default and five wide-profile
samples before `SqlOutcomeUnknown`; those complete schedules remain failed.
Private original installations are preserved and uncertain writes are never
resubmitted as replacements. These symptoms overlap the broader investigations
in [#124](https://github.com/spoke-sh/transit/issues/124) and
[#173](https://github.com/spoke-sh/transit/issues/173); identical causes are not
established. The hosted initial-total failure occurs after bootstrap and must
not be described as the diagnosed bootstrap-reopen failure in #173.

Successful vector, pipeline, file-query, page-layout, console and offered-load
workloads establish their recorded scopes only; they do not recalibrate all
historical performance budgets or qualify unavailable reference infrastructure.
No actor/data-path optimization or deadline extension is added to hide these
outcomes. Required failed or incomplete full runs remain ineligible for P12.3.

Owned cleanup is complete: obsolete measurement branches, temporary comparison
worktrees and successful clean clones are removed. The comparison source branch
is retained as a reproducibility reference. User notes, the original unpublished
SQL/storage branch, unrelated world-simulator worktrees and private failed
installations remain intact. Reusable build caches and diagnostic run records
remain available for review.

[PR #186](https://github.com/spoke-sh/transit/pull/186) submits the completed
workflow plan, including the required samples, calibration and qualification account. The 20–30-minute
full feedback target remains unmet; re-measure live SDK/query/runtime costs after
the storage cutover, preserving Station's application/effect coverage. This does
not reopen completed workflow implementation or close the broader runtime issues.

# 46. Qualification and complete benchmarks

[Roadmap](README.md) · **Status:** Planned

[Design](#design) · [Delivery](#delivery-checklist) · [Acceptance](#acceptance-checklist) · [Evidence](#delivered-scope-and-evidence)

## Outcome and scope

Qualify the combined workload, failure and performance matrix at one committed revision.

**Scheduling:** Start after the specific prerequisite outcomes below are available.
Set a completion forecast when the first implementation unit is scoped.

## Design

### Scope boundaries

Turn component coverage into complete workload and release evidence. The
[verification reference](../handbook/reference/verification.md),
[benchmark inventory](../handbook/reference/benchmarks.md) and
[test ledger](../../tests/README.md) own current results. Focused qualification
remains a gate for every preceding milestone.

### Scientific, media and evidence workload qualification

Combine the dedicated workload owners at the same committed revision. Each
must first pass its own installed caller and recovery gates; this matrix does
not defer focused checks or infer support from schemas, parsers or fixtures.

| Owner | Required common-revision journey and independent evidence |
| --- | --- |
| [Scientific arrays and measurements](37-scientific-arrays-and-measurements.md) | Forecast/asset analysis at the original knowledge cut; axis/unit/calendar/quality/calibration fidelity, sparse-zero versus missing semantics, halo/retraction equivalence and conservative numerical pruning |
| [Video](38-video-and-multimodal-timelines.md) | Select and inspect an aligned media interval; independent frame/timing oracles, key/reference dependency decoding, gaps, bounded surfaces and current rights on previews/preroll/export |
| [ML/AI](39-ml-ai-and-experiment-provenance.md) | Compare baseline/successor features and models on an exact evaluation basis; future-knowledge leakage, model/transform identity, partial backfills, authorized cache reuse and explicit reproducibility class |
| [Robotics](40-robotics-and-sensor-replay.md) | Calibrated sensor/camera replay, revised calibration and changed features; clock drift/reset, transform validity, restart, retention gaps and zero physical effects during replay |
| [Software evidence](41-software-build-and-deployment-evidence.md) | Source/dependency/build/test/artifact/deployment investigation; exact-candidate checks, forged attestations, incomplete negative queries, stale evidence and an independently qualified Platform exchange when claimed |
| [Constrained planning](42-constrained-planning-and-optimization.md) | Frozen scheduling problem through feasible candidate, bounds, interruption and reviewed publication; independently checked feasibility/optimality scope and unknown-versus-infeasible outcomes |
| [Deductive rules, Datalog and equivalence graphs](43-deductive-rules-datalog-and-equivalence-graphs.md) | Multi-stratum mutually recursive fixpoints, WCOJ cyclic bodies, monotonic lattice aggregations, Union-Find / `e-graph` equivalence classes, incremental DBSP retraction equivalence, derivation witnesses and negative-cycle / budget-truncation refusals |
| [Hardware design, RTL and EDA verification](44-hardware-design-rtl-and-eda-verification.md) | Elaborated Verilog/SystemVerilog RTL, netlist, `VCD`/`FST` waveform and `.layout_manhattan` (`GDSII`/`OASIS`/`LEF`/`DEF`) verification; Datalog information-flow/taint and CDC checks, incremental DBSP `DRC`/`LVS`, IP spatial-RLS compartmentalization and branch-isolated ECO / tape-out provenance |

Run the calibrated-sensor demonstrator across scientific, media and robotics
owners with lost replies, worker replacement, calibration changes and revocation
during buffered disclosure. Compare every result to its original source basis;
newer data or a healthy worker cannot substitute for completion. Keep predicted,
simulated and observed outcomes separate throughout the observation loop.

Record hardware, toolchain/model/codec/solver versions, inputs, formats, budgets,
equality/tolerance, raw samples and negative controls. Measure source/decode bytes,
resident/spill/accelerator memory where used, warm allocations, first useful
output, complete-result latency, catch-up and control progress under mixed load.
Report a supported-profile matrix and failed/unexecuted cases; no aggregate
score establishes universal speed, accuracy, codec coverage or physical safety.

### Terrestrial and orbital logistics qualification

Close [issue #358's workload coverage](https://github.com/spoke-sh/transit/issues/358)
only with composed evidence from M12, M18, M19 and M41 at one committed revision.
These are planned checks. Each owner must first pass its local contract, numerical,
caller and recovery gates; component helpers alone do not qualify either journey.

| Journey | Required independent evidence |
| --- | --- |
| FLIGHTPLAN terrestrial/intermodal cold chain | Declare SRID 4979 airways and SRID 0 yard/docking frames; capture weather and delayed ADS-B/AIS observations at a knowledge cut; route across runway/berth windows, air/road transfers, fuel/battery, HOS resets and thermal limits; inspect each transition and a verified candidate/bound/termination outcome. Compare small routes with exhaustive enumeration and numerical resource traces with an independent high-precision oracle. |
| D.A.L.E cislunar/interplanetary logistics, sharing SAGA interpretation | Declare inertial, Moon/Mars body-fixed, parent-relative and synodic frames with pinned time/model artifacts; combine Hermite states and two-body arcs, impulsive burns, conservative conjunction screening and light-time visibility; route through launch windows and fuel depots with dry-mass and boil-off constraints. Compare frame/state/light-time results with pinned independent reference kernels and conjunctions with interval/root-isolation fixtures; prove small-route parity with independent enumeration. |

Execute through installed SQL and typed callers for each admitted operation;
bind definitions, source cuts, ephemerides, time conversions, transition models
and solver versions in the result evidence. Exercise wrong frames/units/clocks,
expired model coverage, malformed/foreign definitions, impulse boundaries,
non-FIFO overtaking, waiting/reset-dependent feasibility and late telemetry.
Distinguish finite results from maintained successors and feasible candidates
from certified optima; incomplete search/refinement must not become no-route or
safe-separation evidence.

Lose admission/publication replies, kill and resume workers, revoke access after
buffering, change a parent trajectory/forecast and remove required retained
history. Preserve original accepted identities and prior complete results; replay
dispatches no physical effects. Run beyond-RAM inputs/frontiers under fixed
scratch/resident/spill quotas, check heap leaks on success/failure/cancellation
and steady-state allocation attempts after declared warmup. Report time to first
feasible candidate, verified completion, labels/refinements, numerical error,
conservation residuals, peak memory, spill and recovery cost. Freeze numeric
performance targets from these baselines rather than inheriting O(1) claims.
Publish failed, unsupported and unexecuted cells; this evidence is scoped
computation qualification, not certification of real-world flight safety.

### Observation and consequence evidence

Qualify the product thesis behind the
[observation and feedback loop](../handbook/reference/collaborative-decisions.md#the-observation-and-feedback-loop):
better infrastructure makes relevant evidence available before decisions and
consequences inspectable afterward. The following measures are planned evaluation
criteria. They add no runtime metric, benchmark result or new supported behavior.
Each owning milestone supplies scoped evidence; this milestone assembles the
complete comparison without deferring earlier correctness gates.

Define a workload's business question, permitted audience, expected observations,
source/delivery semantics, freshness requirements and feedback window before
running it. Use an independent source/action oracle and retain original operation
identities, evidence versions and timestamps. An initial snapshot, every change
and a coalesced latest result have different coverage obligations.

| Measure | Definition and reporting obligation |
| --- | --- |
| Initial observation coverage | Required observations available to the authorized application with the declared meaning, source basis, completeness and freshness, divided by all observations required by the fixed workload |
| Consequence observation coverage | Accepted actions with the declared business consequence established by qualifying later evidence within the feedback window, divided by all accepted actions requiring that evidence; report success and known failure separately |
| Observation latency | Time from source publication to the qualifying evidence being available through the application's read interface; separately report event-to-source delay where measurable |
| Feedback latency | Time from original action acceptance to qualifying consequence evidence being available; separate action execution, real-world/source delay, ingestion, computation and disclosure so transport timing cannot stand in for the whole interval |
| Evidence fidelity and cost | Agreement with independent expected values, definitions, versions and uncertainty states, plus CPU, I/O, resident memory, retained bytes and activation count for the same workload |

Report both coverage measures together. Preserve their relationship per decision:
identify cases with an adequate initial basis and an observed consequence, cases
missing either, and cases missing both. A tool receipt establishes only the
outcome its contract specifies; a successful allocation update is insufficient
evidence that a shipment arrived. An observed business failure counts as feedback,
not as business success. Evidence insufficient to settle the declared question
does not count as complete coverage. Missing inputs, stale data and unresolved
contradictions retain their recorded states. A question about absence or conflict
can be answered by evidence establishing that condition; silence alone does not
establish that an action had no effect.

Fix cohorts and denominators before comparison. Keep pending, timed-out and
disconnected actions in the accepted-action denominator; report age and follow
each through its declared window. Report rejected or policy-denied attempts
separately, without treating them as accepted actions. Never filter to the cases
that returned data. Publish latency distributions with coverage and unresolved
counts, plus clock assumptions and uncertainty; unobserved or incomparable times
are not zero. Authorization violations or loss of evidence fidelity fail the
qualification regardless of latency or coverage gains.

Start with the delivery-assessment story using controlled native and external
observations, then qualify selected live sources independently. Preserve a
prediction, an authorized allocation action and a later delivery observation;
exercise late, absent, duplicate and contradictory evidence, revocation and
restart. Keep model/agent version, prompts, decision policy, inputs, access policy
and budgets fixed when comparing infrastructure variants. Use deterministic
decision fixtures first; report variability separately for agent-driven trials.
Record incremental baselines and regressions in the existing proof ledger with
their source revision and supported profile. Choose workload-specific acceptance
bounds before execution; this plan supplies no universal numerical target.

Business outcome quality and causal benefit need separate application evaluation.
Observation provenance makes an explanation inspectable; correlating an action
with a later event does not establish that the action caused that event.

### Documentation publication

The handbook is deployed through GitHub Pages; the
[publication evidence](../history/qualification/interfaces.md#published-handbook-observations-2026-10-21)
records successful deployments and direct public-content checks. Remaining work
is qualification of that existing service, not implementing publication again:

1. Verify live direct navigation/refresh, canonical URLs, assets, sitemap, search,
   exact schema downloads and a nonexistent route's HTTP 404 across public guides,
   SDKs, Internals and generated references.
2. Exercise desktop/mobile navigation, diagrams and keyboard access on the live
   site. Confirm individual roadmap/design/history records remain outside search.
   Keep these results separate from local production-browser checks.
3. Use a controlled content change and reviewed revert through `main` to exercise
   recovery. Verify the recovered revision publicly and test that a superseded
   workflow rerun cannot replace newer content. Record cache observations without
   inferring a general GitHub CDN guarantee.

These checks do not claim runtime qualification. Release-versioned documentation
and immutable release links remain part of [release distribution](47-releases.md).

## Delivery checklist

### Remaining work

- [ ] Own the combined [nightly container scorecard](15-data-structures-and-performance.md#nightly-container-scorecard-and-distributed-handoffs)
  tracked by [#378](https://github.com/spoke-sh/transit/issues/378). Require one
  digest-pinned promoted nightly across the scenario matrix, exact source/driver
  attribution, raw failures and verified complete outcomes. Establish reviewed
  regression budgets from matched repeated campaigns; exploratory distributions
  alone are not budgets. Keep single-authority, independent-authority, replicated
  and clustered/multi-host coverage separate, with unavailable topologies explicit.
  Include offered-load saturation, maintenance debt, control progress, resource
  bounds and retained recovery before claiming sustained capacity. Build/image
  costs remain separate from operation timings.

- [ ] Execute the [SQL grammar, standards comparison and dialect ergonomics corpus](45-sql-grammar-and-dialect-ergonomics.md)
  at the common committed revision: verify zero ANTLR/production grammar
  conflicts, byte-identical `FQP1`/`FDM1`/`FTS1` plan lowering for ergonomic
  desugarings (`FROM`-first queries, `SELECT * EXCLUDE/REPLACE`, `GROUP BY ALL`,
  `ORDER BY ALL`, multi-head deductive/recursive rule blocks, trailing commas and numeric underscores), stateful dataflow
  lifecycle DDL (`ACTIVATE`, `SUSPEND`, `RESUME`, `REFRESH`, `RETIRE`),
  2-way/3-way `DIFF(...)` and `DIFF_SCHEMA(...)` over `.tseg` segment skipping
  and 5-state `IS CONFLICT` cells, `REMOTE`/`FETCH`/`MIRROR` incremental sync
  and reviewed foreign-dialect diagnostic hints.
- [ ] Execute the [formal semantics and correspondence suite](24-formal-semantics-and-correspondence.md)
  with its selected provider, replication, recovery, placement, policy and review
  extensions at the common committed revision. Retain finite bounds, theorem
  premises/axioms, fairness and storage assumptions, implementation projections,
  negative controls and complete tool reports. Recheck each profile's assumptions;
  report unmodeled or deferred claims explicitly. Model exploration, deductive
  proofs, concrete replay and physical experiments remain distinct evidence.
  The local milestone and later owners deliver their focused checks earlier;
  this exercise establishes their combined revision and workload correspondence.

- [ ] Compose [index lifecycle](11-indexing-and-access-paths.md) evidence across
  transactions, retained history, branches, providers, failover, backup/PITR and
  moving placements. Include partial/covering reads, unique-key conflicts,
  index-backed `FOREIGN KEY` and `CHECK` enforcement, fine-grained key-range/predicate
  Serializable Snapshot Isolation (SSI), online phased table rewrites,
  segment-backed BM25 full-text and vector/hybrid search, interrupted builds,
  branch-aware compaction and retirement under current authorization.
- [ ] Repeat the [data structures, query and runtime scorecard](15-data-structures-and-performance.md),
  [first-class strings, perfect hashing and vectorized search scorecard](16-vectorized-strings-and-search.md),
  [data-centric compilation and specialization scorecard](17-data-centric-compilation-and-specialization.md)
  and [geospatial and spatio-temporal computing scorecard](19-geospatial-and-spatio-temporal-computing.md)
  at the common revision with installed callers, concurrent maintenance and
  durable runtime workloads. Include zero-steady-state-allocation hot-path
  verification, per-morsel CPU/memory/IOPS metering, LeanStore/Umbra-style
  pointer-swizzled variable size-class buffer slabs (with admission-only SHA-256
  verification), CedarDB-style ~10-instruction directory-tagged join hash tables
  and Worst-Case Optimal Joins (WCOJ), 16-byte collation-prefixed Umbra/German
  strings, 16-byte inline 2D/3D spatial headers, `.geoarrow`/`.twkb_delta`/`.mesh_edgebreaker`/`.topo_arc`/`.topo_face`/`.s2_roaring`/`.octree_roaring`/`.scene_dag`/`.pcloud_hilbert`
  2D/3D spatial codecs and DBSP Z-set incremental `ST_Union`, `ST_3DUnion`, Discrete Divergence Theorem linear 3D volume aggregates and 2D/3D spatial/clash joins, compressed-domain `.dictionary`/`.fsst` evaluation, `comptime`/immutable
  perfect hashing, vectorized 256-doc Block-Max BM25 and hybrid search, HyPer-style
  data-centric push pipeline fusion, per-row-group dense non-null specialization,
  Flying-Start Adaptive Morsel Tier-Up, `transitc build` AOT-compiled queries/views,
  leveled/tiered `.tseg` compaction bounds, `.tdel` tombstone reclamation,
  declarative partitioning/multi-dimensional clustering (`PARTITION BY`,
  `CLUSTER BY`), scan-resistant caching, external NVMe spill for window/join/sort
  operators and bitemporal `AS OF JOIN` merge execution. Preserve numeric
  budgets, matched competitor versions/configurations (including HyPer, Umbra,
  CedarDB, DuckDB and ClickHouse baselines on the VLDB 2018
  compiled-versus-vectorized microbenchmarks, the Join Order Benchmark (JOB),
  ClickBench and the HTAP CH-benCHmark), raw samples and visible
  failures/regressions. Report leadership only for reproduced equivalent workload
  profiles; a component win or reduced TPC workload is not a universal
  database/runtime ranking.

- [ ] Qualify [M12's source-to-SQL toolchain](12-application-modules-compilation-and-testing.md)
  at the common revision: recursive root/child `build.transit` composition,
  monorepo and pinned repository dependencies, explicit local overrides, frozen
  offline rebuilds, deterministic SQL and cache invalidation. Execute emitted
  SQL through installed ordinary clients with source packages absent. Include
  capability/visibility failures, bounded evaluation, migration drift, dependency
  upgrades and replay of original migration bytes after source/compiler changes.
  `transitc test` must use the production emitter; report simulation coverage
  separately from provider and physical-durability evidence.

- [ ] Qualify full declaration lifecycles: define data and computation, apply policy,
  inspect publication/results/progress, evolve dependencies and recover accepted
  work after faults. Use independent data/result oracles at exact source bases;
  process health and parser coverage cannot substitute for fulfilled intent.
- [ ] Execute required suites at a common committed revision: installed SDKs, protocol
  peers, browsers and selected physical placements. Distinguish failures and
  unexecuted checks from passing evidence.
- [ ] Extend deterministic schedules and external faults at new storage, historical,
  branching and distributed boundaries. Save reproducible counterexamples and
  check forbidden outcomes as well as eventual success.
- [ ] Qualify [transactions and atomic composition](05-transactions-and-atomic-composition.md)
  across the selected local, provider, replicated and distributed profiles at one
  revision. Use independent history/business-invariant oracles for write skew,
  predicates, partial participants, lost commit replies, savepoints after spill,
  current authorization and outbox recovery. Include retained investigations,
  branch publication, complete dataflow commits and backup/PITR cuts. Earlier
  transaction correctness gates remain required; this is combined qualification.
- [ ] Compose the [result-set](04-statement-results-and-consumption.md),
  [replication](26-replication-and-failover.md) and
  [operations](27-operations-and-recovery.md) evidence at the same revision:
  complete/incomplete result delivery, failover, verified backups, restore
  activation and upgrades during real caller workloads and placement changes.
  Their focused acceptance gates remain required before this combined exercise.
- [ ] Qualify [direct-client, Station and mixed applications](36-programming-model.md)
  through real installed language packages, including cross-language typed service
  calls, original-operation recovery, explicit commit scopes and bounded host
  scheduling. Compare the same data/outcomes across modes; shared native code
  does not substitute for language-specific ownership and lifecycle evidence.
- [ ] Qualify the shared enterprise journey across SQL, SDK, MCP and browser callers:
  delegated identity, authorized resource discovery, security-barrier Row-Level
  Security (RLS) and dynamic column masking, KMS envelope encryption, GDPR/CCPA
  crypto-shredding and audited cross-branch purge, Hierarchical Workload
  Management (WLM) isolation under concurrent OLTP + analytical + MCP agent load,
  one retained investigation basis, isolated branch proposals, denied merges and
  reviewed publication. Include identity-provider outages, stale membership,
  offboarding, side-channel `type_error` non-leakage on RLS-filtered rows, agent
  attempts to approve their own work, destination movement and lost acceptance
  replies.
- [ ] Compose the installed [Board workbench](32-board-reimplementation.md) with
  those shared callers at the same revision. Compare catalog/preview/workbook,
  lineage and change-review evidence with independent public-operation results;
  include current authorization, uncertain transaction/publication recovery,
  retained bases and the supported private inspection profile. Repeat bounded
  browser work, accessibility and packaged-asset checks. Board's focused
  acceptance closes in its own milestone rather than waiting for this exercise.
- [ ] Verify MCP host/version/extension combinations independently, including useful
  text-only results, Apps, subscriptions and tasks. Compare every representation
  with the same typed result and source basis. Measure result correctness,
  freshness, disclosure boundaries and bounded activation cost; tool counts and
  successful connections are not outcome evidence.
- [ ] Build full benchmark drivers after prerequisites exist: generators/scales,
  variants, schemas, result/transaction oracles, load/refresh/concurrency schedules
  and disk recovery.
- [ ] Cover inventoried TPC-C, TPC-E, TPC-H and TPC-DS operations without presenting
  component measurements as compliant full-suite scores. Keep standard versions
  and workload semantics explicit.
- [ ] Measure hosted setup/build/fixture/scenario/cleanup costs before changing CI
  lanes. Reuse artifacts without sharing authority or dropping coverage; local
  timings do not establish hosted budgets.

## Acceptance checklist

- [ ] Execute the milestone-specific caller or experiment criteria below; retain
  failures, incomplete outcomes and the limits of each profile.
- [ ] Verify the required dependency, authorization, recovery and resource boundaries
  through their owning checks before declaring the profile complete.
- [ ] Link executed results, update the public owners, and review every delivery
  and acceptance item before changing the milestone and index to Completed.

### Completion evidence

Record source/toolchain/binary provenance, workload configuration, ordinary versus
instrumented measurements, samples and host-variance limits. Require full oracles,
negative controls, nonzero coverage gates, bounded resources and explicit failures.
Publish reproducible commands and limits with claims instead of delivery history.

## Delivered scope and evidence

This milestone claims no additional passing evidence from this consolidation.
Current behavior belongs to the linked public owners; proposed checks remain open.

[Planning provenance and earlier records](../history/roadmap.md#m46)
retain the original source, decisions and qualification limits. The checklists
above own current delivery; earlier plans do not add another execution sequence.

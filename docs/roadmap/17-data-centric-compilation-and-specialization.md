# 17. Data-centric pipeline fusion, AOT query compilation and adaptive specialization

[Roadmap](README.md) · [Performance #76](https://github.com/spoke-sh/transit/issues/76) · **Status:** Planned

[Design](#design) · [Delivery](#delivery-checklist) · [Acceptance](#acceptance-checklist) · [Evidence](#delivered-scope-and-evidence)

## Outcome and scope

Qualify compiled and specialized query execution against vectorized baselines, including its compilation and activation cost.

**Scheduling:** Start after the specific prerequisite outcomes below are available.
Set a completion forecast when the first implementation unit is scoped.

## Design

### Scope boundaries

Combine vectorized morsel execution with [HyPer](https://hyper-db.de/)-style
data-centric pipeline fusion, per-row-group adaptive kernel specialization,
sub-100µs ad-hoc query specialization and true Ahead-of-Time (AOT) Zig code
generation for declared application queries, views and functions. Eliminate
interpreter instruction-dispatch loops, intermediate scratch-array round-trips
and dynamic schema-type switches while avoiding heavyweight runtime LLVM JIT
compilation latency.

### Prerequisites and scope

The proposed [issue #194 implementation plan](15-data-structures-and-performance.md#allocation-and-resource-implementation-units)
defines the shared allocation contract and sequences this milestone's fusion,
specialization and compilation gates in phase I. This milestone retains
ownership of those capabilities and their prerequisites; the plan does not
establish support.

Consume the qualified [local engine](02-storage-and-query-performance.md),
[installed cutover](03-live-storage-and-sql-cutover.md),
[results](04-statement-results-and-consumption.md),
[transactions](05-transactions-and-atomic-composition.md),
[collations and historical catalogs](10-standards-and-catalogs.md),
[indexing](11-indexing-and-access-paths.md),
[recursive source compilation and builds](12-application-modules-compilation-and-testing.md),
[analytical SQL and dataflows](14-sql-and-dataflows.md),
[data structures and resource metering](15-data-structures-and-performance.md)
and [first-class strings and perfect hashing](16-vectorized-strings-and-search.md).
Start from [query mechanisms](../handbook/internals/query-engine.md),
[storage mechanisms](../handbook/internals/storage-runtime.md),
[declarative applications](../handbook/reference/applications.md),
[`transit-fuze`](../../packages/zig/transit-fuze/README.md) and the
[planned source-to-SQL boundary](../handbook/internals/query-engine.md#planned-source-to-sql-compilation).
M12 owns `.transit`, `build.transit`, dependency resolution and executable SQL
emission. This milestone adds optional AOT outputs to that same `transitc build`
graph and preserves correspondence with its SQL; it introduces no separate
module system or Station dependency for database compilation.

The existing interpreted [`VectorKernel`](../../packages/zig/transit-fuze/src/VectorKernel.zig)
and [`RelationalKernel`](../../packages/zig/transit-fuze/src/RelationalKernel.zig)
remain the reference semantic oracle. Every fused, specialized or AOT-compiled
pipeline must produce identical ordered outputs, five-state error attribution
([ordered failure frontiers](../handbook/internals/query-engine.md#column-execution-and-ordered-failure-frontiers)),
checkpoint bytes, post-buffer revocation behavior and per-morsel resource
accounting as the reference interpreter.

### Candidate techniques and selection evidence

| Work and candidate | Evidence required before selection |
| --- | --- |
| Data-centric push fusion + vectorized morsels (HyPer + CedarDB + VectorWise synthesis) | Register pressure, L1d/L2 cache misses, ~10-instruction directory-tagged join probe filtering, LLC miss hiding via `@prefetch` on hash joins (TPC-H Q3, Q9 and JOB), arithmetic/aggregation throughput (TPC-H Q1, Q6, Q18) and exact ordered-failure-frontier preservation |
| Per-row-group dense non-null specialization | Branch misprediction reduction (`perf` branch-misses), throughput on clean (`null_count == 0`) versus dirty/nullable `.tseg` blocks, and zero regression when falling back on overflow or five-state errors |
| Ad-hoc SQL specialization: Fused Superinstructions + Adaptive Morsel Tier-Up (Flying Start / Copy-and-Patch stencil JIT) | Tier-0/1 startup latency ($0\,\mu\text{s}$), stencil tier-up latency ($\le 50\text{–}100\,\mu\text{s}$), morsel threshold calibration, W^X security/sandbox compliance, cross-platform support (`x86_64-linux`, `aarch64-linux`, `aarch64-macos`) and binary size impact |
| AOT application query/view compilation (`transitc build`) | Equivalence with emitted SQL, end-to-end latency and throughput versus ad-hoc SQL plans, UDF inlining speedup, build-time compilation budget, and catalog definition-digest verification on schema evolution |
| Projection-specialized storage decoders and wire serializers | End-to-end query throughput across `.tseg` scans into `transit-sql-client`, Flight SQL and PostgreSQL binary clients; allocation/copy counts |

[HyPer's data-centric query compilation](https://www.vldb.org/pvldb/vol4/p539-neumann.pdf)
(Neumann, VLDB 2011),
[Morsel-Driven Parallelism](https://db.in.tum.de/~leis/papers/morsels.pdf)
(Leis et al., SIGMOD 2014),
[Compiled versus Vectorized Queries](https://www.vldb.org/pvldb/vol11/p2209-kersten.pdf)
(Kersten et al., VLDB 2018),
[Umbra](https://umbra-db.com/) (Neumann & Freitag, CIDR 2020),
[Tidy Tuples and Flying Start](https://www.vldb.org/pvldb/vol14/p1175-kersten.pdf)
(Kersten, Leis & Neumann, PVLDB 2021),
[CedarDB](https://cedardb.com/) and
[Copy-and-Patch Compilation](https://dl.acm.org/doi/10.1145/3485513)
(Xu & Kjolstad, OOPSLA 2021) are named architectural inputs. Keep upstream
algorithms and license attribution separate from evidence for Transit's Zig
implementations.

### Source basis and responsibilities

The starting repository review is Transit `5cdb41ff518308f3d2bf6685ee722257478417fb`,
including the merged Datalog and hardware milestones. Follow the current
[data model](../handbook/reference/data-model.md),
[query lifetimes and limits](../handbook/reference/queries.md),
[application installation](../handbook/reference/applications.md),
[Nix packaging](../../nix/README.md) and
[verification limits](../handbook/reference/verification.md). Their executable
profiles take precedence over proposed interfaces in this plan.

| Concern | Owner and boundary |
| --- | --- |
| Computation identity, inputs, progress and result publication | [M14](14-sql-and-dataflows.md), [data lifecycle](../../contracts/DATA_LIFECYCLE_V1.md) and [SQL results](../../contracts/SQL_RESULTS_V1.md). A captured source vector is atomic only when its owning contract establishes a common cut. |
| Native execution and specialization | [M15](15-data-structures-and-performance.md) and [M17](17-data-centric-compilation-and-specialization.md) own resource metering, planning and compiled Zig execution. |
| Deductive rules and equivalent expressions | [M43](43-deductive-rules-datalog-and-equivalence-graphs.md) owns native Datalog, admitted lattice/equivalence operators and witnesses; [M24](24-formal-semantics-and-correspondence.md) owns selected formal correspondence. |
| Hardware inputs and evidence | [M44](44-hardware-design-rtl-and-eda-verification.md), [M20](20-multi-model-and-foreign-relations.md) and [M19](19-geospatial-and-spatio-temporal-computing.md) own RTL/netlist projections and qualified graph/spatial checks. Applications select EDA tools and domain rules. |
| Candidate and experiment attribution | [M39](39-ml-ai-and-experiment-provenance.md), [M41](41-software-build-and-deployment-evidence.md) and [M42](42-constrained-planning-and-optimization.md) supply exact experiment/build/problem identities and scoped outcome evidence. |
| Proposed changes and activation | [M22](22-branches-merges-and-restore.md), [M29](29-control-and-policy-plane.md) and [M31](31-reviewed-data-collaboration.md) own branches, policy and reviewed publication. [M48](48-declarative-language-context-and-synthesis.md) may consume the workflow for speculative synthesis. |

Datalog is a proposed native computation surface over versioned relations.
Verilog is hardware-design source consumed by an elaborator, simulator,
synthesizer or formal toolchain. One application can use both: elaborate RTL,
capture netlist facts, derive findings, then request a stronger property check.
An external Soufflé run is a separately selected workload with a pinned dialect;
it is not an implicit implementation or fallback for Fuze Datalog.

Relational operators and recursive delta evaluation provide useful foundations,
but do not establish M42's full semantics. A DBSP circuit is a computation graph,
not a synthesized electronic circuit. AOT Zig compilation produces software;
generating Verilog from an admitted computation would require its own lowering,
semantic correspondence and target qualification. Hardware analysis can begin
with user-authored RTL independently of that compiler research.

### Freeze each experiment before searching

Use existing definition, snapshot, operation, artifact and publication identities;
settle any missing shared contract before adding an adapter or public syntax.
The following is an evidence checklist, not a new wire schema:

- **Meaning:** exact query/rules/source revision, bound definitions, input
  snapshots or explicitly non-atomic source vector, dependencies and retention
  references needed to reproduce the run.
- **Semantics:** types, collations, five-state behavior, multiplicity, ordering,
  overflow and failure behavior; numerical tolerance only where explicitly
  declared. For RTL, bind top module, parameters, defines, libraries, clocks,
  reset, timing and `0`/`1`/`X`/`Z` interpretation separately from SQL cell state.
- **Objective:** baseline, permitted changes, cost units, freshness/latency/memory
  constraints and decision threshold. Select these before observing winners;
  “fastest” without a workload and target is not an objective.
- **Execution:** source and `flake.lock` digests, selected output, build and host
  systems, executable/image digest, engine/dialect, parameters, seed and
  hardware/OS profile. A hardware synthesis target is separate from its build host.
- **Limits and authority:** search/build/verification/run budgets, bounded result
  and witness sizes, current grants, destination expectations and permitted
  effects. Record problem, candidate, run and attempt identities separately.
- **Evidence method:** independent oracle or property checker, premises and
  coverage, tuning versus held-out workloads, repetitions and raw measurement
  locations. Availability of a Nix package is not a successful build or run.

Start with synthetic public fixtures and finite computations. Branch isolation
protects proposed data changes; it does not sandbox executable code. Keep the
application's candidate generator and selection policy above the Transit kernel.

### Optional specialization research

The following method preserves the earlier research proposal. Selecting these
experiments is optional and adds no milestone or release gate. M17 owns CPU
specialization; M43 owns maintained deductive analysis, M44 hardware artifacts
and optional devices, and M48 speculative synthesis. Platform owns hosted build
and execution qualification. The milestone’s implementation and acceptance checklists remain separate from
these optional investigations.

### Research execution loop

- **Declare and admit.** Validate the requested profile and freeze its original
   identity and source basis. Record unsupported semantics or unavailable inputs
   explicitly; source changes create a successor experiment.
- **Derive bounded candidates.** Enumerate a small set of plans, compiled CPU
   implementations or admitted rewrites before exploring larger searches.
   Datalog can derive dependencies and applicable conditions; equivalence graphs
   can retain alternatives under qualified rewrite rules. Neither supplies a
   universal optimizer or a correct arbitrary hardware compiler.
- **Verify meaning.** Compare candidates with an independent finite oracle;
   use formal checks for the properties and domains they actually cover. Record
   disagreement, counterexamples, unsupported cases and unknown outcomes.
   A derivation witness proves a rule consequence under its inputs, not faithful
   extraction or complete hardware behavior. Structural taint/CDC findings are
   not automatically executable counterexample traces or silicon sign-off.
- **Measure qualified candidates.** Run matched workloads and constraints on the
   recorded target. Separate search, verification, cold/warm build, startup,
   input/output transfer, steady-state execution and result-publication costs.
   Preserve failed runs and variation, and evaluate held-out distributions.
- **Publish a candidate.** Retain the exact artifact, inputs, evidence and
   termination reason. “Best observed within this budget” is distinct from
   proven optimal. A build success, process exit or incomplete fixed point cannot
   establish a complete result, absence of a violation or an optimal implementation.
- **Activate through the owning policy.** Artifact promotion, reviewed data
   publication and execution authorization are separate operations. Recheck the
   exact candidate and destination expectations. Replacing a maintained executor
   requires qualified checkpoint compatibility or an explicit fenced handoff and
   recomputation; never reinterpret old progress or reset accepted data.
- **Observe and revise.** Attribute actual outcomes to the selected artifact and
   workload. Drift or a changed definition can motivate a new experiment, without
   rewriting old evidence or automatically granting a new deployment. Retiring
   an implementation preserves accepted data and independently retained results.

At every step distinguish pending, completed, failed, cancelled and unresolved
operations according to the owning contract. A worker restart does not make an
uncertain write or external action safe to repeat. Keep the last complete result
visible with its original basis while a successor is incomplete. Recheck current
authorization for results and supporting facts, including buffered witnesses.

### Experiments and decision gates

Run the smallest independent experiment whose prerequisites are executable.
Numbering below is research sequencing, not new roadmap milestones. An external
EDA capture experiment need not wait for native Datalog or a hosted build service.

| Experiment | Method and prerequisite | Evidence required to proceed |
| --- | --- | --- |
| R0 — Finite baseline and attribution | Select one supported finite computation, small enumerable fixtures and an independent oracle. Record the experiment fields above and actual reproduction commands before running. | Complete attributed results; malformed inputs, cancellation, budget exhaustion and interrupted publication remain explicit. No new language support is inferred. |
| R1 — CPU specialization | Compare the baseline with a bounded set of specialized implementations over the identical admitted semantics. Use M16 where executable, or label a separately compiled research worker as external. | Agreement on values, multiplicity, ordering and failure behavior; cold/warm and held-out measurements establish whether compilation and activation amortize over expected use. A faster inner loop alone fails the gate. |
| R2 — Hardware artifacts as data | Pin an elaborator and CPU simulator for a small RTL design and testbench. Capture netlist, source mappings, waveforms and tool outcomes; optionally run an explicit external Datalog profile over extracted facts. | Reproduce a known defect and corrected revision. Preserve black boxes, unsupported constructs, X/Z behavior and truncated traces. Scope structural findings separately from simulation and formal claims. |
| R3 — Maintained deductive analysis | Once the selected M43 profile is executable, compare native finite and incremental analysis after insertions, removals and rule changes. An external engine is an oracle only for the qualified shared subset. | Full recomputation agrees at each committed basis, including multiple derivations, recursive cycles and equivalence splits. Complete coverage, bounded witnesses, restart and revocation hold; unsupported updates refuse or use an explicitly admitted rebuild. |
| R4 — Hosted publication and replacement | Consume qualified Platform artifact/execution/data interfaces. Run the same identified worker locally and hosted, recording environment differences. | Installed cross-repository evidence covers exact input/artifact attribution, lost replies, worker replacement, stale review, denied access and retained results after retirement. A local container test does not qualify hosting. |
| R5 — Optional FPGA specialization | First select a device, toolchain/license profile and supported computation subset. Separately qualify any software-to-RTL lowering, bitstream production and physical device provider. | Correctness under declared arithmetic/clock/I/O assumptions, real device measurements including transfers and programming, isolation and fenced recovery. Simulation or synthesis reports alone do not establish deployed hardware performance. |

R1 should start with an exact integer/Boolean workload whose overflow and error
semantics can be checked. Extend to floating-point or approximate algorithms only
with explicit equivalence/tolerance rules. R2 should start with synthetic RTL and
a public toolchain; proprietary PDK access and commercial sign-off are separate
profiles. Neither a Datalog rule language nor unrestricted Verilog guarantees
finite, synthesizable or affordable execution.

For each measurement publish workload sizes, target, resource limits, repetitions,
raw samples and failures. Report time to first verified candidate, complete-result
latency/throughput, peak resident memory, scratch/storage usage, search/build cost
and recovery cost. Include energy or monetary cost only with an explicit metering
basis. For a stable repeated workload, estimate break-even only when per-run savings
are positive: additional setup cost divided by measured per-run savings, using
consistent units and uncertainty. Re-evaluate under workload drift and mixed load.

### Research record and promotion

Each experiment should retain a compact record with links to immutable artifacts:

- Question, hypothesis, baseline, admitted semantics and predeclared decision gate.
- Source/definition/input/artifact identities, target, grants and resource budgets.
- Exact commands, lockfile, fixtures/seeds, environment and independent oracle.
- Candidate generation and verification outcomes, counterexamples and coverage.
- Raw repeated measurements, variation, incomplete runs and held-out outcomes.
- Recovery/disclosure evidence and unresolved assumptions or unsupported cases.
- Decision: reject, continue research or propose a scoped capability to its owner.

No experiment has been executed for this workflow yet. Put executed checks and
raw evidence under the existing [qualification ownership](../history/qualification/README.md)
when they exist; do not turn this plan into a passing proof ledger. Keep active
investigations in issues/PRs and consolidate newly established mechanisms with
their public owners following the [scientific standard](../handbook/internals/standard.md).

Prefer the existing engine when specialization does not amortize, bounded
recomputation when incremental state costs more, and ordinary CPU execution when
hardware setup/transfer dominates. Keep negative results. Promote an experiment
only after it shows a useful advantage at matched semantics and budgets, actual
caller/recovery/disclosure evidence and a maintainable contract owned by the
affected milestone. An application may select a different cost/freshness tradeoff;
there is no universal winning implementation or implicit autonomous deployment.

## Delivery checklist

### Required capability coverage

- [ ] **Deliver HyPer-inspired data-centric push pipeline fusion inside vectorized `Batch` morsels.**
   Follow the hybrid synthesis of compiled and vectorized execution (Kersten et
   al., VLDB 2018) and [CedarDB's](https://cedardb.com/) join probe architecture:
   - Retain **vectorized morsel stages (`Batch`)** where SIMD and out-of-order
     memory parallelism dominate: `.tseg` column scans, compressed-domain
     filtering, SIMD selection bitmasks and **staged vectorized software
     prefetching (`@prefetch`)** combined with **CedarDB-style ~10-instruction
     directory-tagged hash-join probes** (filtering non-matching probe keys via
     embedded 16-bit Bloom/tag signatures in the directory slot before chasing
     tuple pointers across L3/RAM).
   - Replace instruction-major temporary-array materialization inside each morsel
     with **data-centric push pipelines** up to the next pipeline breaker (hash
     build, group-by aggregation, sort or result batch output): keep active
     tuple/lane attributes in CPU scalar and `@Vector` SIMD registers across
     multi-atom predicates, checked arithmetic, projections and aggregate
     accumulators instead of writing and re-reading `temporary` and `scratch`
     slices for every AST node.
- [ ] **Specialize kernel dispatch dynamically per `.tseg` row group based on physical block invariants.**
   Emit paired `comptime` kernel variants in `Fuze`—a **Dense Non-Null Fast Path**
   and the **Five-State Tagged General Path**:
   - Inspect each 256/1024-row `.tseg` row-group header and active `.tdel`
     deletion vector once before entering the inner loop.
   - When a row group has `null_count == 0`, no `missing`/`type_error`/`conflict`
     cells and an empty `.tdel` bitmask, dispatch the branchless Dense Non-Null
     Fast Path that executes straight-line `@Vector` SIMD arithmetic, comparisons
     and aggregations over raw 64-bit words or 16-byte string headers with zero
     per-row state-tag switches (`switch (state)`).
   - When a row group contains non-value states, `.tdel` tombstones or checked
     arithmetic overflow candidates, dispatch or fall back to the Five-State
     Tagged General Path while preserving exact source-ordered first-failure
     attribution.
- [ ] **Deliver sub-100µs "Flying Start" ad-hoc SQL specialization and Adaptive Morsel Tier-Up.**
   Eliminate expression-interpreter overhead on ad-hoc interactive SQL queries
   without embedding a 100 MB LLVM JIT runtime or paying 10–100 ms compilation
   stalls, adapting [Umbra](https://umbra-db.com/) and
   [CedarDB's](https://cedardb.com/) multi-tier *Flying Start* strategy (Kersten,
   Leis & Neumann, PVLDB 2021):
   - **Zero-latency Tier 0/1 start (`Plan.bind()` Fused Superinstructions):**
     Start every ad-hoc query immediately with $0\,\mu\text{s}$ code-generation
     latency by pattern-matching multi-node predicate and projection subtrees
     into pre-compiled `comptime` fused superinstructions, including
     `RangeFilter(T)` (`(x -% low) <= (high -% low)`),
     `FusedFilterAggregate(T, op, agg)` (single-pass predicate + `SUM`/`COUNT`/`MIN`/`MAX`
     without selection-vector materialization), `FusedHashKeyCombine` (composite
     key hashing across multiple columns in one register pass) and
     `DictEqBitsetFilter`.
   - **Adaptive Mid-Query Morsel Tier-Up & Copy-and-Patch stencils (evaluated candidate):**
     Use the per-morsel CPU cycle and row counters from
     [Milestone 15](15-data-structures-and-performance.md) to monitor query
     runtime cost; only when a query exceeds a morsel/tick threshold ($> K$
     morsels), tier up cleanly at the next `Batch` morsel boundary to a fully
     fused pipeline stitched from pre-compiled Zig object-code stencils
     (Copy-and-Patch compilation in $< 50\,\mu\text{s}$ into a bounded W^X slab),
     so short OLTP queries finish instantly while long analytical scans run at
     full compiled speed.
- [ ] **Deliver Ahead-of-Time (AOT) Zig compilation through `transitc build` targets.**
   Extend M12's shared build graph with AOT outputs for schemas, named queries,
   maintained views, streams and functions. Consume the same typed semantics as
   emitted `.sql`, preserving that inspectable SQL output and exact definition
   bindings. AOT is a later backend, not a prerequisite for source-to-SQL builds:
   - Monomorphize scan, filter, join, group-by and incremental delta (`+row`/`-row`)
     operators to the exact `TableSchema`, column types ($\tau$), physical codecs
     ($\epsilon$) and collations ($\kappa$) at build time, eliminating all runtime
     type/column switches.
   - Inline deterministic Zig UDFs ([Milestone 14](14-sql-and-dataflows.md))
     directly into the fused morsel register loop with zero per-row call or
     serialization overhead.
   - Bake `comptime` perfect hash tables ([Milestone 16](16-vectorized-strings-and-search.md))
     for constant `IN (...)` sets and static lookup tables directly into `.rodata`.
   - Verify the compiled module's schema/definition digest against the active
     catalog cut at pin acquisition; reject incompatible bindings before
     execution. An interpreted alternative must use the same validated semantics
     and source basis, never recompile accepted work against a changed schema.
- [ ] **Specialize storage page decoders and wire result encoders to bound projections.**
   Generate projection-specialized `.tseg`/WAL decoders and result encoders
   (native `transit-sql-results` binary columns, Arrow IPC and PostgreSQL binary
   frames) that decode only referenced columns directly into `Batch` vectors and
   serialize output batches directly from column vectors without intermediate
   row-struct allocation or per-cell dynamic dispatch.

## Acceptance checklist

- [ ] Execute the milestone-specific caller or experiment criteria below; retain
  failures, incomplete outcomes and the limits of each profile.
- [ ] Verify the required dependency, authorization, recovery and resource boundaries
  through their owning checks before declaring the profile complete.
- [ ] Link executed results, update the public owners, and review every delivery
  and acceptance item before changing the milestone and index to Completed.

### Benchmark baseline and acceptance criteria

- [ ] Set **HyPer, Umbra and CedarDB** (alongside DuckDB and ClickHouse) as
  comparative reference baselines under matched hardware, durability, thread
  count and memory budgets on:
  1. **The Kersten et al. (VLDB 2018) Compiled-vs-Vectorized Micro-Benchmark Suite**
     (TPC-H **Q1** fixed-point arithmetic/aggregation, **Q3** & **Q9** multi-way
     hash joins with software `@prefetch`, **Q6** selective multi-predicate scan,
     and **Q18** high-cardinality group-by).
  2. **The Join Order Benchmark (JOB, Leis et al., VLDB 2015)** (113 complex
     multi-join queries over skewed real-world IMDb relations, testing `DPhyp`
     join ordering, ~10-instruction directory-tagged hash joins and WCOJ).
  3. **The HTAP CH-benCHmark** (concurrent TPC-C transactional OLTP turns +
     TPC-H analytical OLAP scans over the same live `TablePartition`s), measuring
     both OLTP p99 tail-latency isolation under per-morsel resource metering and
     OLAP fresh-snapshot scan throughput.
- [ ] Every fused, per-block-specialized and AOT-compiled query plan passes
  differential fuzzing against the reference `Fuze` interpreter across all
  five-state cell tags (`missing`, `null`, `type_error`, `conflict`, `value`),
  checked arithmetic overflows, `LIMIT` short-circuits, `.tdel` tombstones and
  mid-stream permission revocations.
- [ ] Ad-hoc plan binding/specialization completes within a bounded memory slab with
  zero steady-state heap allocations during morsel execution and respects the
  per-morsel CPU cycle, memory and IOPS budgets established in
  [Milestone 15](15-data-structures-and-performance.md), providing the compiled
  stratum-loop foundation consumed by
  [Milestone 43](43-deductive-rules-datalog-and-equivalence-graphs.md) for
  Soufflé-class AOT Datalog fixpoints and
  [Milestone 44](44-hardware-design-rtl-and-eda-verification.md) for compiled
  hardware verification rules.

## Delivered scope and evidence

This milestone claims no additional passing evidence from this consolidation.
Current behavior belongs to the linked public owners; proposed checks remain open.

[Planning provenance and earlier records](../history/roadmap.md#m17)
retain the original source, decisions and qualification limits. The checklists
above own current delivery; earlier plans do not add another execution sequence.

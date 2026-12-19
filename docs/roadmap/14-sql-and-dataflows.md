# 14. Managed computations and WAL-activated dataflows

[Roadmap](README.md) · [Issue #31](https://github.com/spoke-sh/transit/issues/31) · **Status:** In Progress

[Design](#design) · [Delivery](#delivery-checklist) · [Acceptance](#acceptance-checklist) · [Evidence](#delivered-scope-and-evidence)

## Outcome and scope

Publish and activate managed computations, consume complete changes and recover attributable finite and incremental results.

**Next delivery:** Admit and publish lowered Queue DATAFLOW SQL through migrations and activation; retain the finite Table and SOURCE capture obligations before incremental expansion.

**Planning review target:** 2026-12-11. Set or revise the completion forecast
after reviewing the next delivery unit, its blockers and the remaining acceptance
work. No implementation completion date is asserted by this documentation review.

## Design

### Source compilation handoff

The [lowered DATAFLOW units](#lowered-dataflow-implementation-sequence)
retain the delivery order reviewed at `5df71dc89`: connect ordered Queue DATAFLOW SQL
to the delivered typed application runtime through ordinary publication,
migration, activation, recovery and inspection owners. It preserves finite Table
dataflows and sequences their remaining history/incremental work separately.
The plan incorporates the recent source/compiler/test, application-runtime,
Stream-slice and storage-admission increments without treating their union as
completed qualification. Earlier dated reviews retain their source attribution in the evidence and
planning-history sections.

The [first implementation slice](#delivery-checklist)
connects standalone public-data Queue SQL to that runtime, with exact native
bindings, frozen SQL recovery, explicit role controls and publisher inspection.
Migration binding, independent inspection and protected host composition remain
separate gates; this does not complete the milestone.

The transitc repository owns recursive `.transit` composition, `build.transit`,
SQL emission and the shared build/test graph.
[M12](12-application-modules-compilation-and-testing.md) owns the Transit runtime
handoffs and joint acceptance.
Consume its generated `.sql` through the same managed-definition and lifecycle
operations as handwritten SQL. The runtime must not fetch packages or evaluate
source-only build constructs. Preserve exact definition revisions, current
authorization and accepted continuation identities across compilation and
replacement. This planned integration does not change the delivered runtime
profile or make M12's unfinished toolchain a prerequisite for handwritten SQL.

### Managed computation sequence

Consume the durable catalog/snapshot contract in
[#125](https://github.com/spoke-sh/transit/issues/125) and logical feed/retention
contract in [#127](https://github.com/spoke-sh/transit/issues/127). Storage-level
subscriptions and history preservation belong to milestone 2; this milestone
owns service scheduling, consumer-specific activation and observable freshness.
Connections/sources/sinks remain separate declarations whose publication does
not authorize external work.
Consume [statement results](04-statement-results-and-consumption.md) for finite
reads, explanation and command outcomes; continuous/maintained computation keeps
its own activation, progress and revision lifecycle. Consume
[transaction decisions](05-transactions-and-atomic-composition.md) for multi-object
changes: computation activation and published successors must respect complete
commits, even when participant records arrive separately. Do not publish a
half-committed transaction as a completed result.

1. **Bind computation declarations to catalog and storage watermarks:** define a
   computation declaration's bound inputs (`CatalogId`, `DefinitionId`), lifetime,
   output sink/table, policy references (`policy_epoch`), budget and desired
   activation revision. Publish/alter definitions separately from authorizing
   work. Bind accepted work to its exact definition; a rename or newer definition
   cannot relabel it.
2. **Drive activation from `TransitLog` delta streams and manifest watermarks:**
   implement a service owner that subscribes to source partition `TransitLog`
   tails (`+row`/`-row` change vectors and manifest commits) from the
   computation's last checkpointed source position. Select each consumer's
   contract explicitly: complete ordered changes, net relation changes, or
   finite recomputation at a new basis. A slow consumer requiring every change
   must recover from retained/archived logical history; snapshot diffs cannot
   recover intermediate `A -> B -> A` events. Use manifest reconciliation or
   recomputation only where the consumer's semantics permit it. Define the
   snapshot-to-live handoff and explicit unavailable-history outcomes; never
   silently downgrade complete capture. Record recoverable intent and progress,
   fence competing owners via epoch leases, and preserve pending work across service
   replacement. Admission pressure must not discard accepted work; reserve
   control capacity.
3. **Expose completed source vectors, result revisions, pending successor and attributable failure/blocked reasons:**
   compare progress with authorized observed input positions (`manifest/v{N}`,
   `lsn`) and define freshness at that observation. A completed result remains
   complete for its own basis while later changes are pending.
4. **Define the five-state computation lifecycle (`Published`, `Authorized`, `Active`, `Suspended`, `Retired`) and explicit DDL controls (`ACTIVATE`, `SUSPEND`, `RESUME`, `REFRESH`, `RETIRE`):**
   rather than collapsing dataflow state into an ambiguous boolean `ENABLE` / `DISABLE`
   toggle, keep definition publication, authorization (`policy_epoch` binding),
   active background scheduling, operational suspension and permanent retirement
   distinct:
   - **`ACTIVATE`:** transitions an authorized definition revision into active
     `TransitLog` delta scheduling under a fenced owner lease.
   - **`SUSPEND`:** pauses background delta consumption and external effect
     dispatch while preserving the computation's checkpointed source watermarks
     (`manifest/v{N}`, `lsn`) and continuing to serve reads from the last
     completed result revision (with its exact frozen source basis visible).
   - **`RESUME` (`WITH (on_resume = 'replay_history' | 'recompute_snapshot')`):**
     resumes scheduling according to the consumer's declared recovery profile—either
     replaying every intermediate `+row`/`-row` delta from the checkpointed
     `TransitLog` position (failing explicitly if required history was compacted
     during the suspension) or establishing a fresh snapshot-to-live handoff at
     the current manifest cut.
   - **`REFRESH` and `RETIRE`:** trigger an explicit bounded recomputation, or
     permanently close a definition revision to new activation and scheduling while
     retaining historical provenance and receipts. Preserve the last complete
     result while any successor is incomplete, and define dependency/schema
     changes, revocation, unavailable history and policy expiry without inventing
     cross-owner atomicity. When a computation or connector sink depends on a
     catalog `SECRET` ([Milestone 29](29-control-and-policy-plane.md)) whose
     OAuth 2.1 / PKCE challenge-response flow or lease refresh is pending, the
     computation records `BlockedReason.credential_pending` in `Suspended` and
     resumes from its checkpointed source watermark when the secret's
     `rotation_epoch` advances in `TransitLog`. Stateful security challenge
     games (such as OAuth 2.1 Authorization Code + PKCE `S256` verification,
     single-use anti-replay joins and proactive lease-refresh timing wheels) run
     as deterministic WAL-activated dataflows that emit governed outbox intents
     while keeping entropy generation, remote token exchange and raw token
     storage inside the connector and secret-vault boundaries.
5. **Adapt the qualified lifecycle to SQL views/subscriptions and typed SDK operations:**
   expose the same typed lifecycle state machine and DDL verbs across SQL
   (`CREATE` / `ALTER MATERIALIZED VIEW` / `DATAFLOW` / `SUBSCRIPTION`), SDKs and
   Board; [SQL grammar and dialect ergonomics](45-sql-grammar-and-dialect-ergonomics.md)
   audits these forms against PostgreSQL (`ENABLE`/`DISABLE`) and Snowflake
   (`SUSPEND`/`RESUME`/`REFRESH`) dialects. Inspection and `EXPLAIN` do no work.
   Board consumes the same definitions and evidence through its explicit
   capabilities; it adds no hidden scheduler or administrative authority.

### Remaining work

Consume [index coverage and access paths](11-indexing-and-access-paths.md) without
changing source cuts or completed-revision meaning. Preserve durable ordered
operator roots, checkpoint/input progress and retained versions when adding
mutable working-state acceleration. Establish finite/maintained correctness,
spill and freshness baselines here; the
[structure/planner/runtime owner](15-data-structures-and-performance.md) then
compares optimized structures and integrated local workloads. Its later delivery
cannot defer this milestone's bounded execution or activation/recovery gates.

- **Deliver the complete analytical and relational SQL surface in Fuze:** expand
  beyond two-table equijoins to multi-way joins ($>2$ tables), non-equi/range
  joins, `SEMI` (`EXISTS`/`IN`), `ANTI` (`NOT EXISTS`) and `LATERAL` joins with
  universal dependent-join (`D-Join`) correlated subquery unnesting (Neumann &
  Kemper, BTW 2015) so arbitrary correlated subqueries lower algebraically to
  set-oriented hash or merge joins rather than $O(N \times M)$ nested loops;
  **Window Functions** (`OVER (PARTITION BY ... ORDER BY ... ROWS/RANGE/GROUPS
  BETWEEN ...)`), ranking/lag/lead/frame functions and `QUALIFY`; **Common Table
  Expressions** (`WITH` and bounded `WITH RECURSIVE` with cycle detection and
  explicit work budgets) and set operations (`UNION [ALL]`, `INTERSECT`,
  `EXCEPT`); **Rich Aggregates** (`AVG`, `MIN`, `MAX`, `STDDEV`, exact and
  approximate quantiles/`PERCENTILE_CONT`, `ARRAY_AGG`/`STRING_AGG`);
  temporal/interval arithmetic; **compile-time (`comptime`) and plan-bound
  perfect-hash lookup tables** for SQL keywords and constant `WHERE col IN (...)`
  string literal sets (paired with 16-byte SIMD vector comparisons inside the
  `Batch` arena); and **deterministic, resource-bounded scalar and
  table User-Defined Functions (UDFs)** (SQL expression macros and sandboxed
  in-engine Wasm UDFs executing directly over vectorized `Fuze` column batches
  without round-tripping through `128 KiB` `Station` actor mailboxes). Preserve
  five-state values, checked arithmetic, explicit collations, source identities,
  output types and bounded operator state (with Tier 2 NVMe spill for large sorts,
  window frames, joins and aggregations).
- **Deliver first-class bitemporal SQL (`AS OF JOIN` and application-time periods) and linear DBSP Z-set interval-depth / state-book maintenance:**
  combine system-time knowledge cuts (`FOR SYSTEM_TIME AS OF`) with declarative
  application/valid-time periods (`PERIOD FOR valid_time` backed by
  [Milestone 10's](10-standards-and-catalogs.md) canonical `RANGE<TIMESTAMPTZ>`
  type) and native streaming **`AS OF JOIN`** (matching each left observation to
  the nearest prior or exact valid-time right row per entity key—and supporting
  [Milestone 19's](19-geospatial-and-spatio-temporal-computing.md) piecewise-linear
  4D `TRAJECTORY` interpolation—without $O(N^2)$ inequality joins). In addition,
  exploit DBSP Z-set linearity for **1D interval-depth / genomic pileup coverage**
  (encoding `[start_pos, end_pos)` intervals as $+1$ at `start_pos` and $-1$ at
  `end_pos` so `RANGE_UNION`, coverage depth and overlap joins maintain via
  Abelian prefix sums) and **discrete event-sourced state / Limit-Order-Book
  (`LOB`) depth reconstruction**. Price-level quantity deltas over
  `(resource_id, side, price_tick)` support L2 aggregation; L3 additionally needs
  individual order identity, lifecycle and feed-defined ordering. Qualify
  add/cancel/execute/delete/replace semantics, sequence gaps, duplicate messages
  and corrections before aggregation. VWAP needs its own trade-price/volume
  basis and correction rules. Measure update work and indexed maintenance costs
  rather than assuming every event is constant work. Keep domain/trading policy
  in applications; the [ITCH specification](https://nasdaqtrader.com/content/technicalsupport/specifications/dataproducts/NQTVITCHSpecification.pdf)
  is a scoped protocol reference, not an implicit venue selection. Ensure
  point-in-time research, backtesting and decision auditing evaluate what was
  valid in the domain *and* known to the system at the decision cut, preventing
  later backfill corrections from leaking into earlier simulated decisions.
- **Expose first-class SQL `CHANGES(...)` and `STREAM_SLICE(...)` table-valued functions for CDC egress and side-effect-free relational stream queries:**
  allow SQL, Arrow Flight and SDK callers to query committed Table logical changes
  (`+row`/`-row` or net upserts/deletes with transaction, LSN and manifest
  provenance) between two snapshot cuts or watermarks (`SELECT * FROM CHANGES(table, ...)`)
  and to project bounded historical `.tseg` ranges from declared
  [Streams](06-streams-queues-and-durable-runtime.md) into relational joins and
  bitemporal `AS OF JOIN` backtests (`SELECT * FROM STREAM_SLICE(stream, OFFSET ? TO ?)`
  or `STREAM_SLICE(stream, TIMESTAMP ? TO ?)`) without advancing consumer-group
  offsets, preserving 5-state cells and current `policy_epoch` access checks.
- Provide logical/physical explanation and output-schema inspection without
  source disclosure, mutation or external work.
- Implement general `MERGE`/upsert and prepared-plan lifetime through shared SQL
  composition. The [transaction owner](05-transactions-and-atomic-composition.md)
  owns session control, atomicity/isolation, DDL/constraint interactions and
  transaction-bound plan invalidation; those features do not all become transaction
  syntax merely because they can execute in a transaction. SQL `MERGE` is separate
  from branch merge. [Foreign relations](20-multi-model-and-foreign-relations.md)
  now owns typed `COPY`/import/export and streaming CDC ingress together with its
  actual format adapters.
- Extend the common dependency lifecycle to connections, sources and sinks,
  including conditional alteration and retirement. SQL, SDK and Board use the
  same administrative operations.
- Optimize incremental maintained computation over `TransitLog` (`+row`/`-row`
  Z-set/delta vectors) against the complete finite-recomputation oracle,
  providing the Z-set arrangement and operator foundation extended by
  [Milestone 19](19-geospatial-and-spatio-temporal-computing.md) for algebraic
  half-edge `ST_Union` and `INTERIOR`/`BOUNDARY` cell-covering spatial joins.
  Unify `ManagedTable` materialized result revisions (`DFR1`) and `FuzeDelta`
  indexed DBSP operator arrangements on standard `.tseg` segments carrying a
  native **`@weight: i64` multiplicity system column** (retiring bespoke `DFP1`
  64-row result page blobs under the coordinated `.tseg` v1 cutover) so dataflow
  state shares the exact same LSM `.tseg` writer, sparse fence index, Split-Block
  Bloom filters, net-zero (`@weight == 0`) compaction pass ([Milestone 15](15-data-structures-and-performance.md))
  and zero-copy incremental branch view maintenance ([Milestone 22](22-branches-merges-and-restore.md))
  as `TABLE` and `KV`. Event-time windows and bitemporal views require explicit
  timestamps, watermarks, allowed-lateness bounds and retraction rules.
- Bind outputs to recorded connector effects through independently authorized
  activation. Compiling, explaining, reading and replaying never dispatch a
  dataflow.

### Rich-workload computation handoff

Keep one shared computation lifecycle as the later workload profiles arrive.
[Scientific computation](37-scientific-arrays-and-measurements.md) extends
operator traits with point/window/halo/graph/global dependency extent, numerical
fidelity and valid update/retraction or bounded-rebuild behavior.
[ML/AI](39-ml-ai-and-experiment-provenance.md) binds feature/model/experiment
identity; [Robotics](40-robotics-and-sensor-replay.md) binds calibrated replay;
[software evidence](41-software-build-and-deployment-evidence.md) binds exact
build/test/deployment observations;
[constrained planning](42-constrained-planning-and-optimization.md) adds domain
candidate/bound/termination evidence;
[deductive rules and Datalog fixpoints](43-deductive-rules-datalog-and-equivalence-graphs.md)
extend `WITH RECURSIVE` and DBSP $\mathcal{Z}$-sets with Tarjan-SCC mutual
recursion, monotonic lattice aggregations, Union-Find equivalence classes and
derivation witnesses; and
[hardware design and EDA verification](44-hardware-design-rtl-and-eda-verification.md)
applies incremental Datalog and spatial dataflows to elaborated Verilog/RTL
taint, CDC and `DRC`/`LVS` checks. Each reuses original accepted identity,
source basis, bounded progress and complete publication rather than introducing
another job authority. SQL completion, solver optimality, model accuracy and
physical consequences remain different facts. These later extensions do not
defer this milestone's existing finite/incremental equivalence gates.

### Propagation delay and knowledge-time joins

[Issue #358](https://github.com/spoke-sh/transit/issues/358) adds a planned
R6/P4 temporal composition gate for terrestrial ADS-B/AIS observations and
cislunar/interplanetary telemetry. Define emission time, reception time,
application validity and system-time knowledge cut separately. Support declared
fixed/measured latency windows and model-derived propagation predicates using
[M19's frame/trajectory profile](19-geospatial-and-spatio-temporal-computing.md#celestial-frames-and-orbital-logistics--issue-358).
The light-time model solves
`t_recv - t_emit = norm(r_receiver(t_recv) - r_emitter(t_emit)) / c`
with both positions expressed in the declared common inertial frame and time
scale. Pin the propagation model, speed/units, ephemeris and transform revisions,
tolerance, iteration budget and transmission/reception convention; a constant
timestamp subtraction cannot implement the moving-endpoint case.

Select only observations available at the requested knowledge cut and physically
eligible at reception, with explicit ties, endpoint inclusivity and unmatched
rows. Late corrections create a new result basis without rewriting earlier
knowledge. Geometric state, light-time-corrected apparent state and optional
aberration/relativistic corrections are distinct profiles. Use pinned
[NAIF reception/transmission light-time semantics](https://naif.jpl.nasa.gov/pub/naif/toolkit_docs/C/cspice/spkezr_c.html)
as a reference, not an implicit default or runtime dependency.

Qualify missing ephemeris, clock mismatch, nonconvergence, late/out-of-order
telemetry, latency-window boundaries and revocation after buffering through
finite SQL and shared typed callers. Unknown propagation or missing history
cannot become a complete negative match. A variable delay can break ordering;
prove monotonicity before reusing a merge sweep, otherwise use bounded candidate
search/refinement and account for its work. This does not inherit the simple
ordered AS OF join's O(N + M) bound. M12 can deliver ordinary temporal joins
first; celestial evaluation waits for M18 S9 and their composed oracle gate.

### Formal model follow-through

Own the [T5/T8 dataflow lifecycle and DDL interaction models and A3 incremental delta proofs](24-formal-semantics-and-correspondence.md#t8-catalog-ddl-evolution-and-dataflow-lifecycle-state-machines)
as the computation and phased-DDL contracts settle. Verify that `ACTIVATE`,
`SUSPEND`, `RESUME WITH (on_resume = 'replay_history' | 'recompute_snapshot')`,
`REFRESH` and `RETIRE` preserve last-completed-revision invariants when racing
in-flight worker leases (`_lease_epoch`), upstream `ALTER TABLE` schema
evolutions (`DefinitionId v1 -> v2`), `TransitLog` (`TWAL1`) compaction and
`policy_epoch` revocations, and replay the finite state-graph edges against the
production Zig catalog and dataflow state reducers.

### Delivery profile and decisions

Keep the delivered single-Table finite profile usable while extending it. The
next history profile begins in the same local branch-one domain. Admit multiple
sources only after common-cut handoff and delayed-participant recovery are
qualified. Cross-domain vectors remain explicitly independent; requests for
unsupported atomicity reject before admission. Add Stream inputs using M6's
retained readers and native transaction participants. Add KV/Document projections
only after their direct query/change adapters establish the same contracts.
Retained historical results use the delivered immutable manifest contract;
explicit release/expiry and physical collection require additional contracts.
These increments preserve all analytical, temporal,
UDF, connector and interface completion requirements.

1. **Preserve ownership and dependency direction.** `transit-protocol` owns neutral bindings;
   `transit-catalog` owns names, definitions, current policy, operations and
   conditional lifecycle controls; `transit-storage` owns durable roots, pins and
   recovery. Fuze owns pure plans/operators, `transit-query-direct` owns retained
   source/result execution, and the cohosted database runtime owns scheduling.
   Station/connectors consume recorded effects. No database package imports
   Station to implement the new lifecycle.
2. **Persist the computation independently of its worker.** Freeze scope, object and
   definition, bound plan/function digests, exact source identities/columns,
   consumer mode, output identity, execution principal, policy references and
   budgets. Store desired lifecycle revision separately from observed worker
   lease, pending successor and last complete result. Names, worker slots and
   notifications cannot supply identity or authority.
3. **Publish one successor decision.** Use the M5/M6 transaction owner for
   checkpoint metadata in direct KV, materialized Table/output state and optional
   Stream/Queue outbox appends. Immutable arrangement/result roots must be durable
   and reachable through that same accepted decision before source progress moves.
   Add the necessary definition/control-epoch and retained-root guards to this
   owner; do not approximate atomicity with sequential commits or an in-memory
   assignment. A new generic participant is justified only by an obligation the
   existing participants cannot represent, and must satisfy the same protocol.
4. **Bind positions to their domains.** A checkpoint is a paged vector of exact
   source/partition positions, definitions and verified common-decision evidence.
   A physical WAL LSN, logical change position, Stream offset, manifest version
   and transaction identity are different coordinates. Never take their maximum
   to manufacture a global watermark. A completed result is `Q(B)` for its
   recorded basis `B`; freshness compares that basis with separately authorized
   observations, with their observation times and coverage visible.
5. **Make consumer mode enforceable.** Complete ordered capture retains every
   committed transition, including no-op coverage where promised and `A → B → A`.
   Net changes may consolidate only within their declared completed-cut interval.
   Finite recomputation evaluates an explicitly selected basis. Missing retained
   logical history blocks ordered capture; a snapshot reset requires a profile
   that permits it and an explicit new basis. Physical WAL trim is not a gap when
   complete archived logical history still covers the range.
6. **Fence lifecycle races at publication.** `Published` starts no work;
   `Authorized` records an explicit binding but never substitutes for current
   rights. `ACTIVATE`/`RESUME` acquire fenced execution; `SUSPEND` closes new
   progress and outbox staging at its accepted control boundary. `REFRESH`
   records a bounded original request with a fixed target and preserves the last
   complete revision. `RETIRE` permanently prevents new activation of that
   definition. Specify every transition and exact retry in R0, including
   outstanding refreshes, definition replacement and accepted sink work.
   Suspend/retire cannot recall an already dispatched remote request; dispatch
   cancellation and unknown outcomes remain connector semantics.
7. **Preserve meaning across optimization and evolution.** Keep logical types,
   collations/rounding/timezones and physical codecs separate. Preserve bag
   multiplicity, stable contributor identity/order, five-state errors and
   canonical failure witnesses. Compatible source projection needs verified
   interpretation evidence; it cannot rewrite an accepted definition in place.
   Incompatible type/collation changes and incomplete phased rewrites block the
   successor while authorized readers retain the old complete result.

### Accepted architectural decisions

1. **D1 — Decouple managed computations and dataflows from `Station` `STATE_V1` actor turns into the Direct Data & Control Plane:**
   Managed computations (`MATERIALIZED VIEW`, `DATAFLOW`, `SUBSCRIPTION`) are
   first-class database declarations owned by `DirectCatalog` and executed in
   the Direct Data Plane over `TransitLog` (`TWAL1`) and `.tseg` segments—never
   stored in `Station` `STATE_V1` 28-byte `\x00rm` KV keys (`RMH1`/`RMW1`/`NRC1`
   with 21-byte name and 256-byte value limits) or driven by `128 KiB` actor
   mailbox turns. `NamedRelational` (`NRC1`/`NRD1`/`NRA1` in
   `transit-station-app`) and `Station`-coupled `RelationalMaintenance`
   (`RMH1`–`RMC1`) are replaced through a single current-v1 hard cutover by
   `contracts/DATAFLOW_V1.md` (`DFL1` declarations,
   `DFW1` checkpoint watermarks, `DFR1` completed revisions and `DFA1` Z-set
   arrangements) in `transit-catalog`, `transit-storage`, `transit-fuze` and
   `transit-sql`. External connector effect delivery remains in the Process &
   Effect Plane, consuming committed outbox records from direct-plane `QUEUE` /
   `STREAM` partitions.
2. **D2 — Five-state computation lifecycle (`Published`, `Authorized`, `Active`, `Suspended`, `Retired`) with explicit DDL verbs:**
   Every managed computation revision transitions through an explicit five-state
   machine persisted in `DirectCatalog`:
   - `Published`: definition (`CatalogId`, `DefinitionId`, bound input
     `(Object, DefinitionId)` vector, consumer contract, output target, work
     budget) is validated and durably recorded; no background scheduling or
     external effects are authorized.
   - `Authorized`: bound to an explicit `policy_epoch` and principal grant (via
     `AUTHORIZE` or `CREATE ... WITH (authorize = true)`), ready for activation.
   - `Active`: transitioned via `ACTIVATE`; a service-owned dataflow worker
     acquires a fenced `_lease_epoch` lease and subscribes to source partition
     `TransitLog` (`TWAL1`) delta streams and `ManifestCut` commits from the
     last checkpointed source vector.
   - `Suspended`: transitioned via `SUSPEND` (or automatic suspension on
     revocable policy/budget pause); background delta consumption and external
     sink outbox staging stop immediately, the checkpointed source watermark
     (`manifest/v{N}`, `lsn`, `tx_cut_id`) is preserved, and read queries
     continue to serve the last completed result revision with its exact frozen
     source basis and freshness lag visible in `Observation` provenance.
   - `Retired`: transitioned via `RETIRE`; permanently closes the definition
     revision to new activation or scheduling while preserving historical
     provenance, completed revision receipts and lineage.
   - `RESUME WITH (on_resume = 'replay_history' | 'recompute_snapshot')`
     transitions `Suspended -> Active` using the caller's or declaration's
     explicit recovery profile: `'replay_history'` replays every intermediate
     `+row`/`-row` delta from the checkpointed `TWAL1` position and fails closed
     with `error.DataflowHistoryExpired` if any required `TWAL1`/`.tseg` history
     was compacted during suspension; `'recompute_snapshot'` establishes a fresh
     atomic snapshot-to-live handoff (`T5`) at the current `ManifestCut`.
   - `REFRESH` triggers a bounded one-shot catch-up or snapshot recomputation to
     a target or current `ManifestCut` while preserving the last completed
     revision until the successor commits. Dialect aliases such as PostgreSQL
     `ENABLE` / `DISABLE` lower explicitly to `ACTIVATE` / `SUSPEND` (`M43`)
     without collapsing the underlying 5-state machine.
3. **D3 — Transaction-consistent multi-source `TransitLog` consumption, explicit consumer contracts and atomic snapshot-to-live handoff (`T5`):**
   Each managed computation declares one of three consumer contracts:
   - `complete_ordered_changes`: processes every committed intermediate
     transition (including `A -> B -> A` and insert-then-delete within a flush
     window) in commit order; compaction of unread `TWAL1` history blocks the
     computation with `BlockedReason.history_expired` and never silently
     downgrades to a snapshot diff.
   - `net_relation_changes`: consumes net `+row`/`-row` Z-set deltas between
     committed cuts, coalescing cancelling intermediate updates within a batch
     while preserving exact multiset weights.
   - `finite_recomputation`: evaluates the query over a consistent snapshot cut
     on `REFRESH` or scheduled cadence.
   Multi-object computations align source partition changes to
   [Milestone 5's](05-transactions-and-atomic-composition.md)
   `TransactionDecisionLog` (`0x54584331`) and `ManifestCut` boundaries: when a
   transaction spans tables $T_1, T_2$, the dataflow scheduler buffers or
   advances per-partition `TWAL1` readers to the common committed
   `Transaction.Cut` before firing the operator graph and publishing a successor
   revision. Aborted transactions and uncommitted workspace records (`0x54585731`)
   are never exposed. Initial activation and `'recompute_snapshot'` execute an
   atomic snapshot-to-live handoff (`T5`): pin the source `SnapshotHandle` /
   `ManifestCut` at cut $C_0$, compute the initial Z-set state at $C_0$, and
   attach the `TWAL1` tail reader at `lsn > C_0` with deduplication across the
   cut boundary so zero committed records are missed or double-counted.
4. **D4 — Incremental DBSP / Z-set operator algebra (`FuzeDelta`) with durable `.tseg` arrangements and finite-oracle equivalence (`A3`):**
   `transit-fuze` implements an incremental Z-set circuit engine (`FuzeDelta.zig`)
   where changes are vectorized batches of rows paired with signed `i64`
   multiplicity weights (`+1` insertion, `-1` retraction/deletion). Linear
   operators ($\sigma$, $\pi$, `UNION ALL`, stateless `MAP` / UDF) stream
   statelessly over Z-set batches; bilinear and stateful operators (`JOIN`,
   `D-Join` unnested subqueries, `SEMI`/`ANTI`, `DISTINCT`, `GROUP BY`
   aggregates, window frames, `EXCEPT`/`INTERSECT`) maintain durable indexed
   Z-set **arrangements** (`Arrangement.zig`) backed by `.tseg` sorted runs and
   bounded Tier 2 NVMe spill slabs. Incremental evaluation preserves Transit's
   5-state cell lattice (`value`, `null`, `missing`, `type_error`, `conflict`)
   and ordered checked arithmetic failure witnesses: every incremental step
   $\Delta Q(I, \Delta I)$ is verified against the finite recomputation oracle
   $Q(I \oplus \Delta I) \ominus Q(I)$ (`A3`). The arrangement and bilinear
   Z-set join traits expose clean extension hooks for
   [Milestone 19's](19-geospatial-and-spatio-temporal-computing.md) algebraic
   2D half-edge `ST_Union` ($\partial_2$), 3D half-face `ST_3DUnion`
   ($\partial_3$), Discrete Divergence Theorem volume sums, and
   `INTERIOR`/`BOUNDARY` cell-covering spatial joins.
5. **D5 — Complete analytical and relational SQL in `Fuze` with universal `D-Join` unnesting, bounded NVMe spill and in-engine vectorized UDFs:**
   `transit-fuze` (`LogicalQuery`, `Relational`, `RelationalExecution`) is
   expanded to a complete relational and analytical engine over `Batch` vectors:
   - **Joins and universal correlated subquery unnesting:** multi-way joins
     ($>2$ inputs), `INNER`, `LEFT`, `RIGHT`, `FULL OUTER`, `CROSS`,
     `SEMI` (`EXISTS` / `IN`), `ANTI` (`NOT EXISTS`), non-equi/range joins, and
     `LATERAL` joins. Correlated subqueries in `SELECT`, `WHERE`, `HAVING` and
     `FROM LATERAL` lower through Neumann & Kemper's universal dependent-join
     (`D-Join`) rewrite rules into duplicate-eliminated domain scans ($D$) and
     set-oriented hash/merge joins—eliminating $O(N \times M)$ per-row nested
     subquery execution.
   - **Window functions, CTEs, set operations and rich aggregates:** `OVER
     (PARTITION BY ... ORDER BY ... ROWS | RANGE | GROUPS BETWEEN ... EXCLUDE
     ...)`, ranking (`ROW_NUMBER`, `RANK`, `DENSE_RANK`, `NTILE`, `PERCENT_RANK`,
     `CUME_DIST`), navigation (`LAG`, `LEAD`, `FIRST_VALUE`, `LAST_VALUE`,
     `NTH_VALUE`), `QUALIFY`, non-recursive `WITH` and cycle-checked
     work-budgeted `WITH RECURSIVE` (`USING KEY`), `UNION [ALL]`,
     `INTERSECT [ALL]`, `EXCEPT [ALL]`, `ORDER BY`, `LIMIT`/`OFFSET`,
     `DISTINCT`, `HAVING`, and rich aggregates (`AVG`, `MIN`, `MAX`,
     `STDDEV_POP`/`STDDEV_SAMP`, `VAR_POP`/`VAR_SAMP`, exact and T-Digest
     `PERCENTILE_CONT`/`PERCENTILE_DISC`, `BOOL_AND`/`BOOL_OR`, `ARRAY_AGG`,
     `STRING_AGG`) across all scalar and companion types (`DECIMAL` with
     $\kappa_{\text{numeric}}$, `TIMESTAMPTZ` with $\kappa_{\text{tz}}$,
     `INTERVAL`, `RANGE`).
   - **Perfect-hash `IN (...)` sets and bounded Tier 2 NVMe spill:** constant
     `WHERE col IN (lit1, ..., litN)` clauses and SQL keyword tables compile into
     zero-collision `comptime` or plan-bound displacement perfect hash tables
     paired with 16-byte SIMD prefix/equality checks inside the `Batch` arena.
     Sorts, hash joins, window partitions and group-by tables enforce explicit
     per-operator memory budgets via `MeteredAllocator` and spill partitioned runs
     to encrypted/checksummed Tier 2 NVMe scratch segments when resident memory
     reaches its quota.
   - **Deterministic scalar and table UDFs:** `CREATE FUNCTION` supports two
     deterministic, effect-free (`EffectSet.read_only`) execution profiles that
     run directly inside `Fuze` morsel pipelines without `Station` actor
     messages: (a) typed SQL expression and table macros inlined during plan
     lowering, and (b) sandboxed in-engine Wasm vectorized UDFs operating over
     pinned `Batch` column slices under strict instruction-fuel and
     `MeteredAllocator` memory caps.
6. **D6 — Bitemporal SQL combining `FOR SYSTEM_TIME AS OF` (`ManifestCut`) with `PERIOD FOR valid_time` (`RANGE<TIMESTAMPTZ>`) and streaming $O(N + M)$ `AS OF JOIN`:**
   Tables and views can declare `PERIOD FOR valid_time (valid_from, valid_to)`
   or a native `RANGE<TIMESTAMPTZ>` valid-time column (using
   [Milestone 10's](10-standards-and-catalogs.md) canonical `[lower, upper)`
   `Range.zig` representation). `Fuze` implements a dedicated streaming
   `AsOfJoin` physical operator (`AS OF JOIN ... MATCH_CONDITION (left.ts >=
   right.valid_from)` with optional tolerance and period containment predicates)
   that sweeps partitioned, valid-time-ordered runs in $O(N + M)$ time and
   bounded per-key state—exposing a pluggable interpolation callback so
   [Milestone 19](19-geospatial-and-spatio-temporal-computing.md) can evaluate
   4D `TRAJECTORY` dead-reckoning / linear interpolation at the matched
   timestamp. Combining `FOR SYSTEM_TIME AS OF <cut>` with `AS OF JOIN`
   evaluates both knowledge time (`ManifestCut`) and domain validity time
   (`valid_time`), preventing post-facto backfills from leaking into historical
   audits or backtests.
7. **D7 — Side-effect-free `CHANGES(...)` and `STREAM_SLICE(...)` table-valued functions and transactional SQL `MERGE INTO`:**
   - `SELECT * FROM CHANGES(table_name, FROM <cut_or_lsn> TO <cut_or_lsn> [, MODE => 'ALL' | 'NET'])`
     projects committed Table changes from `TableChangeReader` / `TransitLog` as
     a relational row stream with system metadata columns (`_change_op`,
     `_change_weight`, `_tx_id`, `_commit_lsn`, `_manifest_version`,
     `_definition_id`), enforcing current `policy_epoch` grants on every batch.
   - `SELECT * FROM STREAM_SLICE(stream_name, OFFSET <start> TO <end> | TIMESTAMP <start> TO <end>)`
     projects bounded historical `.tseg` and `TWAL1` ranges from
     [Milestone 6's](06-streams-queues-and-durable-runtime.md) `StreamPartition`
     into relational queries, joins and bitemporal `AS OF JOIN` backtests as a
     pure `EffectSet.read_only` scan—never mutating or advancing stateful
     `CONSUME ... FROM` consumer-group offsets.
   - General SQL `MERGE INTO target USING source ON ... WHEN MATCHED ... WHEN NOT MATCHED ...`
     executes atomically inside [Milestone 5's](05-transactions-and-atomic-composition.md)
     `TableTransaction` / `DirectTransaction` with deterministic single-join-match
     cardinality verification (`error.MergeMultipleMatches`), 5-state `CHECK`
     enforcement, and automatic prepared-plan invalidation whenever a bound
     object's `DefinitionId` or `policy_epoch` changes.
8. **D8 — Governed `CONNECTION`, `SOURCE` and `SINK` catalog lifecycle and atomic watermark-plus-outbox effect recording:**
   `CONNECTION`, `SOURCE` and `SINK` declarations are stored as first-class
   versioned objects in `DirectCatalog` with `DirectCatalogDependencies` edges
   (`DROP CONNECTION RESTRICT` fails while referenced by any `SOURCE` or `SINK`;
   `DROP SINK RESTRICT` fails while targeted by an non-retired `DATAFLOW`).
   Publishing a `CONNECTION`, `SOURCE` or `SINK` never opens a socket or
   authorizes external network I/O. When an `Active` dataflow targets a `SINK`,
   each completed delta step commits the updated source watermark (`DFW1`),
   result revision (`DFR1`) and recorded sink effect intent (`QUEUE` / `STREAM`
   outbox record bound to `(DataflowId, RevisionNumber, SinkDefinitionId,
   policy_epoch)`) in a single atomic commit. Connectors in the Process & Effect
   Plane claim and dispatch those outbox intents under current authorization;
   compiling, `EXPLAIN`, reading and replaying never dispatch external effects.

```mermaid
flowchart TD
  subgraph ControlPlane["Control & Policy Plane (DirectCatalog)"]
    Catalog["Dataflow & View Declarations (CatalogId, DefinitionId, ConsumerMode)"]
    Lifecycle["5-State Lifecycle (Published -> Authorized -> Active <-> Suspended -> Retired)"]
    ConnCat["Governed CONNECTION / SOURCE / SINK Catalog + Dependency Graph"]
    Policy["Current Authorization (policy_epoch + Fenced _lease_epoch)"]
    HistCut["HistoricalCatalog ManifestCut (FOR SYSTEM_TIME AS OF)"]
  end

  subgraph DataPlane["Direct Data Plane (TransitLog + TransitObjectStore + Fuze)"]
    WAL["Source Partition TransitLog (TWAL1) + M5 Transaction.Cut (0x54584331)"]
    StreamSeg["StreamPartition + TablePartition .tseg Segments"]
    TVF["Read-Only TVFs: CHANGES(table, ...) & STREAM_SLICE(stream, ...)"]
    SqlEngine["Fuze Analytical Engine (Multi-Way/D-Join, Windows, CTEs, Bitemporal AS OF JOIN, Wasm/Macro UDFs)"]
    DeltaEngine["FuzeDelta DBSP Z-Set Circuit (+1/-1 Multiplicity Weights)"]
    Arrangements["Durable .tseg Indexed Z-Set Arrangements + Tier 2 NVMe Spill"]
    MatTarget["Materialized View TablePartition / Completed Revision (DFR1 + DFW1)"]
    Outbox["Transactional Sink Outbox (QueuePartition / StreamPartition)"]
  end

  subgraph EffectPlane["Process & Effect Plane (Connectors & Viewers)"]
    Scheduler["Fenced Dataflow Scheduler (TWAL1 Tail Subscription + Snapshot-to-Live Handoff T5)"]
    Connector["Authorized Sink Connector Worker (CLAIM / Dispatch / ACK)"]
    Clients["SQL / Flight / SDK / Read-Only Board Inspection (Freshness, Lineage, Zero-Work EXPLAIN)"]
  end

  Catalog --> Lifecycle
  Lifecycle -->|"ACTIVATE / RESUME (_lease_epoch)"| Scheduler
  Policy -->|"Recheck per Batch & Step"| Scheduler
  HistCut --> SqlEngine
  WAL -->|"Committed Cut Alignment"| Scheduler
  StreamSeg --> TVF
  TVF --> SqlEngine
  Scheduler -->|"Snapshot C0 + Tail LSN > C0"| DeltaEngine
  DeltaEngine <--> Arrangements
  SqlEngine --> DeltaEngine
  DeltaEngine -->|"Atomic Commit: Watermark + Revision + Outbox"| MatTarget
  DeltaEngine -->|"Recorded Effect Intent"| Outbox
  ConnCat --> Outbox
  Outbox -->|"Independent Connector Grant"| Connector
  MatTarget --> Clients
  Lifecycle --> Clients
```

### Outcome and language decision

An application declares an external source and an existing retained destination.
It can inspect what was published, authorize an execution identity, activate
bounded ingestion, and recover each original observation after disconnection or
worker replacement. SQL submission never waits for the lifetime of the poller.

Adopt `CREATE SOURCE ... FROM ... INTO STREAM ...`: SOURCE owns the ingestion
lifecycle, CONNECTION owns reusable connector configuration, and STREAM owns the
retained schema-bound observations. This intentionally replaces the existing
reference-only meaning of SOURCE as a query adapter over captures. A source name
is not also a relation or an instruction for SELECT to perform network I/O.
Queries and consumers read its declared destination through their supported
interfaces. Latest-success selection, JSON decoding and complete replacement of
a derived Table remain separate computations.

The first installed profile is HTTP GET polling, one existing single-partition
Stream, one catalog/branch-one scope, and one outstanding poll per source.
Capture complete HTTP responses without application decoding. Use the existing
cohosted native SQL/console deployment first; qualify PostgreSQL/MySQL adapters
separately before advertising those entry points. General connector families,
partition routing, CDC, overlapping polls, pagination, redirects, automatic
request retries, arbitrary request bodies and schema inference are later profiles.
SMTP, branch review, JSON_TABLE and alert triggers retain their owners in #398.

Target journey: declarations, EXPLAIN, inspection and RETIRE are implemented in
the native cohosted profile. AUTHORIZE, ACTIVATE, SUSPEND and RESUME remain
proposed execution steps and reject before admission:

```text
CREATE STREAM quake_captures (
  capture_id UUID NOT NULL,
  source_sequence UINT64 NOT NULL,
  observed_at TIMESTAMPTZ NOT NULL,
  http_status INTEGER NOT NULL,
  body_ref BINARY NOT NULL,
  body_bytes UINT64 NOT NULL,
  body_sha256 BINARY NOT NULL
);

CREATE CONNECTION usgs TO HTTP (
  endpoint = 'https://earthquake.usgs.gov'
);

CREATE SOURCE quake_feed
  FROM HTTP CONNECTION usgs
  INTO STREAM quake_captures
  WITH (
    method = 'GET',
    path = '/earthquakes/feed/v1.0/summary/all_day.geojson',
    poll_interval = '5m',
    request_timeout = '10s',
    response_max_bytes = 4194304
  );

EXPLAIN CREATE SOURCE quake_feed
  FROM HTTP CONNECTION usgs
  INTO STREAM quake_captures
  WITH (method = 'GET', path = '/earthquakes/feed/v1.0/summary/all_day.geojson',
        poll_interval = '5m', request_timeout = '10s',
        response_max_bytes = 4194304);
AUTHORIZE SOURCE quake_feed;
ACTIVATE SOURCE quake_feed;
SHOW SOURCE quake_feed;
CONSUME capture_id, http_status, body_ref FROM quake_captures LIMIT 10;
SUSPEND SOURCE quake_feed;
RESUME SOURCE quake_feed;
RETIRE SOURCE quake_feed;
```

Keep the numeric budget typed; parse durations into bounded integer units with
the shared duration rules. Require all five options in this first profile rather
than choosing a polling cadence or response budget implicitly. Reject unknown,
duplicate or mistyped options before publication. `path` is a validated
origin-relative target, never an alternate authority. `method` must be GET.
`poll_ms`, `timeout_ms`, `capture_stream` and `read_mode` are not aliases in the
new source grammar. CONNECTION retains its own option schema; changing source
options must not broaden every connection/sink option to arbitrary expressions.

Require an exact connector output envelope, resolved by field name to stable
ColumnIds and checked logical types/nullability. Schema order need not match the
example's order. Refuse missing/extra fields, defaults, partition hashing and key
compaction in this first profile. `body_sha256` is exactly 32 bytes, verified by
the connector output validator; BINARY alone does not impose that length.
`body_ref` is an opaque, current-v1 capture descriptor, not a URL, filesystem path
or bearer capability. Its committed manifest binds the source/connection/output
definitions, original poll and effect attempt, completion evidence, body pages,
length and digest. Keep its encoding small enough for the ordinary Stream row.

Do not auto-create the Stream, overwrite its schema, change its grants or adopt
its lifetime. Restrict registered source writers to one per destination in this
profile. As with managed Table output, ordinary object privileges remain in
force: operators grant append only to the intended publisher if they require
exclusive provenance. Readers validate source capture references; arbitrary rows
with a matching schema cannot masquerade as verified connector observations.

### Existing owners and prerequisites

| Boundary | Reuse and exact missing work |
| --- | --- |
| Grammar and typed SQL | [Current SOURCE](../handbook/reference/sql/create-source.md), [reference grammar](../../contracts/sql/TransitExtensions.g4) and `SourceSql` cover the mandatory destination, typed HTTP options and SOURCE lifecycle roots. Native cohosted declaration lowering, resolution and inspection are implemented; activation and HTTP execution remain absent. |
| Identity, definitions and dependencies | [Catalog](../../packages/zig/transit-catalog/README.md) and [data lifecycle](../../contracts/DATA_LIFECYCLE_V1.md) own stable identities, exact definitions and current rights. Extend their object/dependent variants and persisted operations; do not store a second name registry in a poller. |
| Control and scheduling | Reuse [managed lifecycle obligations](../../contracts/DATAFLOW_V1.md), direct KV/progress/token ownership and the paged discovery/wakeup patterns in [DatabaseRuntime](../../packages/zig/transit-sql/src/DatabaseRuntime.zig). Source has its own typed state and poll records, not a fake finite Table query. |
| Atomic decisions | [M6 R5](06-streams-queues-and-durable-runtime.md#delivery-checklist) and the [direct transaction owner](../../contracts/DIRECT_TABLE_V1.md#signed-transaction-action) must compose source KV, intent/completion Queue work and Stream appends with exact retry. A sequence of standalone SQL writes is not a substitute. |
| Connector handoff | [M6 R8](06-streams-queues-and-durable-runtime.md#delivery-checklist) owns Queue consumers, effect attempt fencing and outcome settlement. [HTTP](../../packages/zig/transit-station-http/README.md) already supplies bounded transport and capture validation, but its current service/capture composition uses Station turns. Qualify this consumer seam before source activation; do not import Station into Catalog, SQL or Fuze. |
| Body storage and capture evidence | [M18](18-document-profiles-and-gateway-exchange-lifecycle.md) owns exchange capture and its eventual Document representation. Reuse immutable paged records and transaction-owned staging for the selected raw-body envelope. Existing [DirectRecord](../../packages/zig/transit-catalog/src/DirectRecord.zig) guards cover Table/KV reads; Stream-bound raw-body disclosure and collection reachability need explicit extensions and proofs. |
| Permissions, secrets and network route | Use current [security](../handbook/reference/security.md) and [connector admission](../../contracts/CONNECTOR_ADMISSION_V1.md) owners. Secret references and endpoint/credential policy are separate from a configured transport route. The first HTTP transport uses a provisioned IPv4 route and TLS hostname; an endpoint URL alone does not provide DNS/proxy support. |
| Public callers and evidence | Shared [SQL results](../../contracts/SQL_RESULTS_V1.md), [SQL sessions](../../contracts/SQL_SESSION_V1.md), data-client operations and inspection own completion/disclosure. Board consumes public reads; it does not resolve bodies or activate ingestion implicitly. |

Implement the narrowly required M6/M17 seams with their owners. They need not
wait for all Station behavior migration or every Document profile, but missing
attempt fencing, body retention or common-decision participation blocks executable
activation. Do not ship an unqualified Station bridge to bypass those gates.

### Durable identity and publication contract

Add neutral source/connection/capture types under `transit-protocol`; exact
format specifications and generated resources follow the owning public types.
A dedicated [SOURCE_V1](../../contracts/SOURCE_V1.md) contract now records these
semantics. Its definition identity follows the repository's current-v1 policy;
it is not a parallel legacy profile or a replacement for the HTTP, Stream or
transaction contracts.

Persist four distinct records:

1. **Declaration:** stable object, immutable definition, namespace/name, connector
   kind and typed options, exact CONNECTION and destination STREAM definitions,
   stable output columns, configured execution/publisher identities, policy
   references and admitted resource budgets. Resolve names once, then bind IDs.
2. **Control:** desired lifecycle, control epoch, execution authorization binding,
   fenced scheduler ownership, durable next due time, pending original operation
   and last publication. Worker liveness is an observation, not execution rights.
3. **Poll:** unique capture ID, monotonically increasing source-local sequence,
   frozen request/definitions, scheduled and actual times, original dispatch
   identity, attempt state, outcome or explicit uncertainty, retained capture
   candidate and pending publication decision. Never derive identity from time.
4. **Published observation:** exact Stream partition/offset and common decision,
   capture manifest and original poll. Preserve failure/closure records even when
   no Stream row exists. Last settled poll and last complete capture are distinct.

CREATE publication and dependency registration must be one recoverable Catalog
operation: no executable declaration without its CONNECTION, Stream and required
secret/policy dependencies protected. Where staging spans operations, reserve
original ownership first and keep the publication pending until all exact edges
are verified. DROP RESTRICT, retirement cleanup and uncertain publication must
follow the original identity. Use paged durable directories and bounded pages;
the number of declarations and historical polls cannot be a resident array limit.

Binding a name or publishing configuration grants no dispatch authority.
AUTHORIZE requires current source-control rights and an explicitly configured
execution identity; expose that identity in preview and inspection. It neither
creates grants nor defaults to an administrator. ACTIVATE rechecks the exact
binding, destination append rights, connector/secret policy and execution-host
availability. Recheck current rights at request admission, immediately before
send, at common output publication, and before every read disclosure. A lease,
queued intent or stale authorization state cannot preserve revoked rights.

A changed connection/destination definition blocks new polls until a newly bound
declaration is authorized. Do not auto-follow names or rotate an admitted
request's immutable credential version. Credential rotation supplies a wakeup
and a fresh policy check, not permission to resend old work. Conditional ALTER,
rename and replacement can follow this first immutable-declaration profile;
DROP SOURCE is allowed only after retirement and settlement of original work,
under dependency checks, and does not erase retained captures or the Stream.

### Poll scheduling, completion and failure behavior

Use fixed-delay polling: the first poll is due at the accepted activation's
trusted time; each subsequent due time is the terminal settlement time plus the
declared interval. Persist that decision using trusted time outside deterministic
transition code. Only one poll
per source may be outstanding, including capture/output recovery. Downtime and
suspension do not create a catch-up burst or fictional historical observations.
Resume first resolves original work, then schedules one current observation.
Clock rollback must not duplicate admission; overflow rejects explicitly.

There are three independent durable boundaries:

- **Schedule:** atomically reserve the original poll/sequence and enqueue its
  frozen intent with source progress. A lost reply recovers the same operation.
- **Attempt and capture:** an authorized connector claims intent and records its
  original attempt before external I/O. Reuse strict HTTP framing, TLS checks,
  omission rules and [completion evidence](../../contracts/STATION_HTTP_V1.md#captured-records).
  Queue redelivery never authorizes another send. Network EOF, status headers,
  successful writes and sealed body prefixes cannot establish a complete capture.
- **Publish:** verify retained terminal evidence and seal a destination-owned
  capture candidate, then atomically attach its root, append one observation,
  record the publication/checkpoint and settle the original completion work.
  A crash after commit must recover the original offset without a second append.

The first profile has one remote attempt per poll, no automatic redirects or
retry, and no conditional-request cache. A complete 4xx/5xx response is retained
with its actual status; it is not application success. A complete 204/empty body
is explicit. A 304 does not inherit an earlier body. Malformed, truncated,
oversize or incomplete responses retain diagnostic/outcome evidence without
publishing a complete-body row. Never turn a failed capture into an empty JSON
collection or remove the previous complete observation.

An uncertain dispatch enters the existing bounded reconciliation/closure policy.
Until its original identity is settled or explicitly closed unknown, block later
polls. The next scheduled GET after closure is a new authorized observation with
new identity, not recovery of the unknown response. Show the gap; do not promise
observation of every upstream revision between polls. Storage or authority
unavailability that prevents authoritative closure leaves the source blocked.

SUSPEND fences new poll admission and unstarted dispatch. In-flight work may
record terminal capture evidence, but cannot initiate a new Stream publication
after that fence; an already committed publication still completes normally.
RESUME may publish the retained original candidate under current rights before
scheduling another poll. RETIRE permanently prevents new polls/publications and
records cancellation or retained outcome disposition for unfinished work; it
never turns a sent request into a rollback or discards its evidence. Define the
retirement-versus-publication ordering in the common decision so each race has
one inspectable result. Budget, authorization and dependency blocking are
observed reasons separate from the user's desired Active/Suspended state.

### Large bodies, disclosure and lifetime

Keep response bytes outside the Stream row. A 4 MiB capture must traverse bounded
chunks and reusable scratch buffers; store a paged manifest with content lengths,
digests, order, completion and the exact interpretation. The deployment caps
response bytes, stage bytes, concurrent sources, timers, outstanding work and
publication work. Account for encoding/manifest overhead separately from the raw
HTTP body budget. Do not raise `TableRow` limits to make the example fit.

Own staging before writing bytes. Extend the existing transaction-owned candidate
mechanism and storage graph for the capture format so private pages survive
uncertainty and published roots survive restart, Stream retention and collection.
The publication decision retains the complete root; a hash or Stream BINARY cell
alone is not a retention pin. Stream segments/manifests, retained reads and source
recovery records must preserve the associated capture graph. Explicit retention
eligibility, logical release and physical collection remain separate. Unlimited
retention remains default; source retirement grants no deletion authority.

Expose a bounded shared capture reader over public data-client operations. Bind
its raw-record authorization to the exact destination Stream and the declared
capture disclosure policy; enforce those guards even through generic record
reads, repeated/empty terminal reads and buffered chunks. Publishing from a
connector's private capture into this destination requires explicit disclosure
rights. A caller with only source-control/inspection rights receives no raw body
by implication. Credential values and disallowed headers never enter the payload
or diagnostics exposed by this profile.

Existing Station exchange finalization and the direct output decision are not
one transaction. The connector adapter must hold the original capture while
verifying/copying permitted bytes into owned destination staging. Record the
hold, staged candidate and handoff under original identities; preserve both
sides until the direct decision is authoritative, then release the connector
hold explicitly. Prove restart between each step. If the selected M17 capture
owner already participates in the same decision, reuse that qualified owner
instead. Neither path may depend on a temporary URI, ambient provider access or
an unretained reference after publication. A durable executor assertion records
attribution, not a proof that an untrusted worker computed honestly.

### Inspection and consumer boundary

Provide `SHOW SOURCES`, `SHOW SOURCE name`, `DESCRIBE SOURCE name` and EXPLAIN
through shared typed metadata results. Report exact definitions/dependencies,
destination/schema, execution identity, desired and observed lifecycle, current
control epoch, next due time, pending poll/attempt, last settled outcome, last
published capture/Stream position, byte counts, blocked reason and observation
time. Distinguish never run, no complete capture yet, failed latest poll and an
older retained complete capture. Counts/positions retain their domains; do not
subtract unrelated LSNs into lag. Redact endpoint/credential details according to
current inspection policy and keep responses paged.

Metadata inspection and reads cause no dispatch or cleanup. ACTIVATE completes
when the control transition is accepted, not when a poll returns. CONSUME retains
its finite positional semantics; LIMIT is not newest-first ordering. Use the
shared capture reader to verify body content rather than teaching each SQL/UI
renderer to decode opaque references. An HTTP completion does not validate
GeoJSON. The separately tracked latest-success/JSON computation must choose a
complete capture, validate the entire document and publish a complete Table
successor; this source plan supplies the attributable input and no hidden
`read_mode` transformation.

### Contracts to freeze before persistence

Extend SOURCE_V1 and the [direct catalog contract](../../contracts/DIRECT_TABLE_V1.md)
with canonical declaration artifacts, saved requests, publication receipts,
inspection pages, retirement and DROP. Define a non-self-referential digest:
hash the canonical immutable definition payload including object/revision and
dependencies, excluding its own digest field; construct and verify the full
`DataLifecycle.Definition` from that result. Keep definition identity, catalog
position, operation identity and control epoch distinct.

Store the original name/namespace, native authorization binding, owner, exact
connection and destination definitions, executor, typed HTTP options and seven
ColumnIds. Control changes reference that immutable definition instead of
recomputing its identity. Preserve original receipts and tombstones after DROP
and name reuse. A retry with the same token and different content must fail;
another token for an occupied name is a conflict, not an identical-create success.

Use separately owned bounded artifacts, with a proposed 64 KiB encoded ceiling
and an independent maximum-value encoding proof. Preserve the current 16 KiB
Catalog WAL record bound by storing content references and bounded metadata,
not repeated origin/path strings. Charge staging and index overhead before work;
do not increase existing row, mailbox or WAL limits. Per-operation bounds may be
fixed; durable declaration/receipt cardinality must use paged indexes and quotas.

Changing persisted Catalog roots/entries and authorization configuration requires
a coordinated **current-v1 hard cutover**. Replace the shared definition ID;
regenerate schemas, signed fixtures, ABI/host resources and affected consumers
together. Inventory every exhaustive decoder, registration/configuration path,
launcher, catalog walker, collector and metadata adapter before wiring execution.
Reject foreign or missing definitions and old stored roots before use; no default
new fields, fallback decoder, old-request reinterpretation or silent reset.

### Authority and executor binding

Use the existing native authorization graph, with separately registered
CONNECTION and SOURCE domains and mandatory, distinct domain IDs in the Catalog
profile. Map metadata to `inspect`, CONNECTION binding to `use`, and declaration
administration to ownership; CREATE additionally requires schema CREATE.
Per-object registration follows the original request and existing registrar.
Native registration alone never publishes the declaration. Migrate provisioners,
configuration fixtures and generic grant callers in the same cutover.

SOURCE publication requires the publisher's current CONNECTION `use` and Stream
`inspect`/`append` rights, plus namespace and ownership-selection checks. Neither
edge confers those rights on the executor. Recheck exact dependencies and the
combined current authorization fence at the acceptance boundary; revocation after
preparation prevents publication. Inspecting a receipt after acceptance also
requires current disclosure rights, even if its final response was lost.

The typed request requires an explicit executor identity. For native SQL, add an
explicit per-database SOURCE executor binding to the existing account/host
configuration, including its digest and saved-request validation. An omitted
binding rejects CREATE SOURCE before admission; never substitute the submitting
caller, account's Table principal or administrator. Validate that the identity is
valid and admitted by that configuration. Publication grants it no role membership,
Stream privileges, credentials or dispatch authority. Route/TLS configuration and
current executor/connector authorization remain activation prerequisites for S3/S4.

Independent readers can inspect published source metadata through their own
grants; they do not acquire the publisher's private token-recovery rights.
Source metadata may expose its bound reference identities, but resolving related
names/configuration checks those objects' rights. Endpoint details require
CONNECTION inspection; no renderer performs a raw-record bypass or resolves secrets.

### Original publication, dependencies and cleanup

Use one recoverable sequence, driven by public typed operations:

1. **Prepare/preview:** parse and resolve the current namespace, connection and
   Stream; load its exact schema/policy and call `SourceBinding`. Return owned
   metadata and refusal reasons. Perform no publication or connector I/O.
2. **Reserve original work:** bind the caller token, fingerprint, immutable
   resolved request and object identity. Atomically reserve the name, staging
   ownership and destination-writer slot under the Catalog's pending operation.
   Retries return this reservation; they do not resolve replacement names or
   allocate another object. A frozen reservation is not a visible declaration.
3. **Stage and register:** create only bytes owned by that reservation; verify
   canonical content and complete original native permission registration.
   Record bounded progress. Missing/corrupt bytes cannot be normalized into an
   accepted declaration. A crash or uncertain registration keeps the original
   discoverable and resumable, without conferring activation authority.
4. **Publish:** recheck dependencies, schema, exact expectations and current
   policy; accept one Catalog decision containing the visible declaration,
   initial control, both forward/reverse dependency edges, writer ownership and
   original operation outcome. No interval exposes a source without its edges.
5. **Observe or close:** a lost acceptance response resolves the original receipt.
   Rejection/cancellation closes only unaccepted work and releases its private
   reservations through an authoritative decision. Collection follows recorded
   ownership and terminal disposition; timeout or quota pressure cannot delete
   unresolved work. Reserve enough control budget for observation and closure.

The two source edges bind SOURCE to CONNECTION and destination STREAM. The
writer index is keyed by the destination's **stable object**, with the exact
definition recorded in its value: changing a definition cannot evade exclusivity.
Competing reservations must have one winner without scanning all sources.
This is exclusivity among registered SOURCE writers, not a new restriction on
ordinary Stream producers; ordinary append grants remain the policy mechanism.

DROP CONNECTION and DROP STREAM must reject while the source's edges remain.
Preserve existing permitted Stream ALTER/RENAME behavior: a changed dependency
invalidates an unpublished frozen request, while a published source retains its
original definition and reports `definition_changed` on inspection. It never
silently follows the new name/definition. Destination maintenance that changes no
definition does not invalidate the binding.

RETIRE SOURCE leaves its name, dependency edges and writer slot retained. DROP
requires retirement, no dependents and authoritative absence of pending work;
it removes live visibility, edges and writer reservation in one decision while
retaining the original definition/control/receipt graph. Only then can a new
source claim that Stream. S1 admits no polls, but the DROP precondition must be
explicit so later attempted work cannot accidentally pass an empty implementation.
Neither operation drops or expires the destination Stream.

### Installed callers and inspection

Install the bounded native cohosted SQL/console profile through `SourceSql`,
the service's shared command routing, `SourceOperations` and the Catalog owner.
Reject these mutations inside explicit transactions in this slice. Add explicit
capability rejection to PostgreSQL/MySQL, Flight and standalone/inspection
profiles until their own journeys execute; parser acceptance cannot enable them
incidentally through shared routing. Board continues to use read-only operations.

Use [SQL_RESULTS_V1](../../contracts/SQL_RESULTS_V1.md) and the existing shared
SQL client for command completion and SHOW/DESCRIBE/EXPLAIN results. Commands
report authoritative applied/rejected/cancelled outcomes and original identity;
do not invent affected data-row counts for declaration changes. Admission is not
completion, stopping a wait is not rollback, and a disconnected console cannot
erase accepted publication. Recovery executes the saved typed request, not SQL
text reparsed against new names or settings.

Listings scan at most 32 Catalog entries and emit at most four owned summaries
per page; exact lookups may return the bounded full artifact. Bind continuation
to principal/role, namespace, kind/selector and last **scanned** object. Support
empty nonterminal pages under filtering. Check current rights after buffering and
before repeated, empty or terminal disclosure. Report live catalog observation
positions and metadata provenance; these pages are not an atomic data snapshot
or a promise of complete coverage of concurrent inserts before the cursor.
Preserve output memory independently from reusable scratch.

### Contract decisions before persistence

Extend SOURCE_V1 and the direct transaction/record contracts before exposing
dependent operations. Define neutral types and independently encoded fixtures
for the candidate, manifest, attachment, original receipt and reader continuation.
Use the shared current-v1 hard cutover for incompatible persisted/wire changes;
migrate generated schemas, host resources, signing fixtures and affected consumers
together. Reject missing or foreign definitions before reading saved work.

Freeze these identities separately:

- Exact SOURCE, CONNECTION and destination Stream definitions; stable output
  column IDs; original poll operation, UUID, sequence and admitted control epoch.
- Original finite exchange/effect attempt and its complete coverage commitment;
  the authenticated verifier/adapter and its versioned interpretation. A signed
  executor assertion establishes attribution, not honest remote computation.
- Candidate owner/token, byte commitment and manifest root; output transaction,
  decision and exact Stream partition/offset. An identical body in two polls
  remains two observations with different originals.

Use a canonical bounded root and a paged ordered inventory of chunk offset,
length and SHA-256. Retain the terminal HTTP evidence and the exact source capture
reference with that root. Separate whole-body SHA-256 from manifest commitment.
An empty body has zero data chunks, an explicit verified terminal record and the
SHA-256 of empty bytes; absence of a page is never evidence of an empty response.
Missing, duplicate, reordered, overlapping, extra or inconsistent chunks reject.

The proposed `body_ref` encoding is an opaque descriptor bounded to 4 KiB,
containing identity/commitment references rather than the page inventory. Prove
its maximum encoding and the complete seven-column envelope fit the existing
Stream budgets. Keep 64 KiB raw chunks and the current 16 KiB Catalog WAL ceiling;
charge base64/wire encoding, manifests, index updates and closure separately.
No change raises the existing TableRow or actor-message limits.

For this profile, destination Stream READ is the published raw-body disclosure
policy, alongside current database CONNECT and schema USAGE. Source inspection,
control, CONNECTION use and Stream metadata inspection confer no body access.
Private candidate reads additionally require the original owner. The importing
adapter needs current source-capture read/disclosure authority and destination
append authority; downstream readers need no credentials or private connector
resource access. Any stronger disclosure policy requires an explicit contract,
not an ambient provider credential or a new implicit permission bit.

### Ownership, publication and recovery

1. **Hold the original.** Persist an import/handoff identity before requesting
   an Exchange consumer hold. Resolve an uncertain hold through the same token
   and holder. The adapter must prove its current disclosure rights; the hold
   grants lifetime protection only. Do not release the finite caller's existing
   hold before the new ownership is authoritative.
2. **Verify the retained input.** Read the complete sealed exchange using the
   existing HTTP replay validator and shared coverage checks. Derive status,
   body length and whole-body digest only after terminal verification. Freeze
   those results with the exact exchange commitment. A status line, HTC1 alone
   or a body hash without exchange coverage cannot authorize publication.
3. **Reserve and stage.** Reserve the destination candidate and its aggregate
   byte/work budget before writing. Make a second bounded replay pass to copy
   permitted body bytes into sequential chunks, reserving each chunk before its
   put and publishing readiness afterward. Recheck current rights and the frozen
   commitment throughout. This deliberate two-pass profile uses an already
   sealed input; it avoids pretending the existing fixed-content Document source
   API can accept an unknown live body. Charge both passes and repeated recovery.
4. **Seal the candidate.** Recompute complete ordered coverage and the body hash,
   then publish readiness for the bounded root. Seal is not a Stream append or
   source progress update. A ready retry verifies existing bytes; it cannot repair
   accepted missing content from a caller's replacement bytes.
5. **Attach in the original transaction.** Freeze the ready root, exact envelope
   and Stream participant in one saved request. Register capture ownership before
   accepting the common decision. Commit makes the attachment, one envelope and
   its authoritative position visible together. Refuse incomplete registration,
   wrong definitions/columns, an unrelated output row, a competing original or
   authority loss. A lost reply resolves the same decision/offset; it never
   creates another transaction or append. S4 later adds source progress and Queue
   completion to this same owner, rather than following publication with a
   separately accepted checkpoint.
6. **Transfer or close.** Persist the authoritative destination result before
   releasing the original Exchange hold. A release timeout retains the same
   pending acknowledgement. Abort permits private-byte cleanup only after its
   authoritative decision and complete participant cleanup; an uncertain decision
   preserves both sides. A revoked permission or failed inspection is not an
   abort. Late writes cannot reopen a closed candidate or attach it elsewhere.

Give the handoff a paged durable directory and bounded recovery steps using the
existing original-token/progress owner. Each stored phase names the original
hold, candidate and transaction; a process-local hash continuation is only an
optimization. Reopen may rehash from the start under the accepted work budget.
Exhaustion refuses further data work while preserving control capacity for
original inspection and closure. The initial implementation admits one unfinished
handoff per original, without a total-cardinality in-memory array.

### Reachability and reader contract

Use an explicit capture attachment entry keyed by the accepted destination
partition/offset and original decision. Verify its exact envelope and root;
ordinary appends with lookalike binary values do not install attachments.
Copying a valid descriptor preserves its original provenance and cannot certify
a different row, poll or destination. Readers resolve the authoritative attachment
before disclosing bytes; arbitrary provider paths and unattached candidates reject.

Uncertain candidates retain their graph through their original owner. Committed
attachments retain it through current Stream data, retained reads and required
recovery/history roots. Abort cleanup, logical payload expiry and physical
collection are separate decisions. Preserve original operation commitments after
payload release without keeping every expired body alive through a permanent
receipt. Do not change the existing lifetime of unrelated committed TXR1 managed
results: capture attachment/release needs its own explicit ownership semantics.

Reuse the Stream's declared retention and read-pin machinery. Default retention
is unlimited. With explicit age expiry, a retained reader continues to protect
its original attachment; a new reader below the retained boundary receives a gap.
Retire/DROP of SOURCE or CONNECTION does not release destination-owned bytes.
Destination DROP/name reuse cannot retarget historical reads. Walk manifests and
chunks in bounded collector steps, preserving allocation-epoch and reader-grace
fences, including objects created after a collection cut.

The shared reader has open, bounded next/read, original observation and explicit
close operations. Open acquires the required durable retention before disclosure;
failed/uncertain acquisition recovers its original pin rather than retrying with
a new identity. Bind continuation to caller/effective role, exact publication,
retained root, position and budget. Own returned bytes independently of the next
scratch reset. Return at most one 64 KiB raw chunk per call and mark prefixes
provisional until verified terminal coverage; distinguish empty completion from
EOF, cancellation, budget exhaustion and missing content.

Recheck current rights after buffering and before every disclosure, including
duplicate, empty and terminal calls. Clear pending output on failure; restoring
rights does not splice a new publication into an invalidated reader. Explicit
early close releases only that reader's pin, using control capacity and the same
original identity after lost replies. It does not roll back publication or release
another reader or the upstream handoff hold.

### Execution boundary and acceptance journey

Two SQL profiles already have different owning semantics:

| Lowered SQL | Current boundary | M14 responsibility |
| --- | --- | --- |
| `CREATE DATAFLOW name INTO output AS SELECT ...` | Installed native cohosted SQL; one ordinary Table source, finite recomputation and retained completed revisions | Preserve its lifecycle and readers; qualify combined faults/resources, then add admitted history and incremental profiles |
| `CREATE DATAFLOW name FROM QUEUE input AS item ... AS BEGIN ... END` | Fuze parser, typed declarations, native invocation/transaction owners and bounded service discovery exist; SQL installation and deployed host composition remain incomplete | Connect ordinary SQL admission, migration planning, lifecycle controls, inspection and the configured host to those owners |

The [managed computation contract](../../contracts/DATAFLOW_V1.md) owns shared
identity and lifecycle. The [ordered program contract](../../contracts/APPLICATION_PROGRAM_V1.md)
owns instruction, Queue, continuation, transaction and effect semantics. Use a
typed computation-kind distinction through preparation, saved operations,
inspection and recovery; never try one executor after another on failure.
Shared lifecycle does not make a Queue invocation a recomputed relation.

The first installed acceptance case is a synthetic, public-data Queue program
submitted as SQL. It uses a predicate, a typed read, `LET`, `REQUIRE`, one
`BEGIN ATOMIC` block, a conditional state mutation and a Stream append. The first
committed checkpoint settles the exact input lease. An independent reader verifies
the mutation, append, original invocation and common decision. Restart during an
uncertain decision resumes the same input and instruction identities. A second
program body changes the computation's behavior, proving the service executes
the declaration rather than a fixed test handler.

Subsequent increments add multiple atomic boundaries, failure continuations,
explicitly composed effects and response handoff. The existing
[application SQL corpus](../../tests/fixtures/application-programs/README.md)
is a conformance input with frozen provenance, not a currently runnable example.
Use its real bodies once their owners are installed; do not simplify that fixture
or substitute provider-specific orchestration to obtain a pass. The full browser
journey has additional ingress/publication gates owned by the downstream plan.

### Source audit and recent milestone context

| Delivered foundation or source finding | Reuse and remaining integration gate |
| --- | --- |
| [M12](12-application-modules-compilation-and-testing.md), #437/#438/#441: recursive Table builds, isolated Table tests and independent source grammar checks | Generated SQL executes through ordinary owners. Current `transitc build` rejects Queue/effect programs; do not claim it already emits the broader DATAFLOW profile. M14 can qualify handwritten canonical SQL first, then M12 adds emission and emitter/runtime correspondence for that same profile. |
| [Application foundation](14-sql-and-dataflows.md), #435 | `ApplicationProgram` parses, binds and encodes ordered instructions; `ManagedApplication`, `ApplicationInvocation`, `ApplicationExecution` and `ApplicationRecovery` retain and execute original work. `DatabaseRuntime.applicationStep` already discovers it. Extend service composition; do not implement another invocation scheduler or instruction interpreter. |
| [`ManagedSql`](../../packages/zig/transit-sql/src/ManagedSql.zig) and [`ManagedOperations`](../../packages/zig/transit-sql-service/src/ManagedOperations.zig) | SQL CREATE currently requires `INTO ... AS SELECT`; controls have no executor-role operand. Saved `DFS1` requests contain `ManagedTable.Declaration`. Add ordered-program variants and role binding before admitting Queue SQL. |
| [`MigrationRunner`](../../packages/zig/transit-sql-service/src/MigrationRunner.zig) and [`MigrationDataflow`](../../packages/zig/transit-sql-service/src/MigrationDataflow.zig), #404/#435 | Finite DATAFLOW migrations and compound framing exist. A Queue body is framed as one step but is not installed by that fact. Extend exact dependency evidence beyond source/output Tables; preserve original step receipts and reviewed-plan drift checks. |
| [M4](04-statement-results-and-consumption.md) and [M5](05-transactions-and-atomic-composition.md), Completed for their recorded profiles | Use existing command outcomes, finite result readers, common decisions, original transaction recovery and provisional statement semantics. SQL activation completion is not invocation completion. M5's local Table proof does not independently qualify every mixed participant. |
| [M6](06-streams-queues-and-durable-runtime.md), #428/#436 | Native acquisition predicates, mixed participants and finite `STREAM_SLICE` over hot WAL/sealed `.tseg` are present. Reuse `QueuePredicate`, exact lease ACK and `DirectStreamSliceScan`. Mixed SQL, bounded Queue metadata checkpoints and the full Station migration retain their own gates. A finite Stream pin does not establish continuous history coverage. |
| [M7](07-document-storage-and-station-decoupling.md), native row Document integration | `ApplicationTransaction` admits the supported row Document profile with native policy/read guards. Qualify those exact operations when exposed; do not wait for every Document feature or infer general ordered-tree/change-feed support. |
| [M3 allocation admission](03-live-storage-and-sql-cutover.md#allocation-boundary-delivery--2026-11-08), #431 | Charge integration to `DirectStorageMemory`/`DirectRequestMemory` and preserve separate control, maintenance and collection reserves. This is a delivered allocation boundary, not evidence that application continuations, protected bodies and every query buffer are covered. |
| [M8](08-gateway-architecture-and-protocol-ingress.md) and [M9](09-client-foundation-and-language-apis.md) | Reuse cohosted SQL, account activation fences, operation recovery, shared client contexts and command lifetimes. Complete inherited whole-program deadlines and host cancellation where required; no per-dataflow timer/thread pool or client-side workflow coordinator. |
| [M10](10-standards-and-catalogs.md) and [M11](11-indexing-and-access-paths.md) | Exact historical interpretation and current constraints are foundations; secondary access paths and phased rewrites remain separately gated. Bounded scans can establish semantics without waiting for all index work. |
| [Finite dataflow contract](../../contracts/DATAFLOW_V1.md) | Reuse SOR1 original staging/closure, CPR1 progress, TXR1 candidates, DFR1 retained manifests and forward DFL1 links. `ManagedTable.evaluate` still drains an executor within one step. Batching is not a fairness or allocation proof. |
| [SOURCE/SINK contract](../../contracts/SOURCE_V1.md), #410/#419/#435 | Declarations, owned capture storage/readers and sink profiles exist. `ApplicationEffectRuntime` is a physical HTTP component requiring explicit composition. SOURCE polling and installed application dispatch are separate unfinished journeys; do not label either absent component work or installed execution. |
| [`FuzeDelta`](../../packages/zig/transit-fuze/src/FuzeDelta.zig), [`AnalyticalSql`](../../packages/zig/transit-fuze/src/AnalyticalSql.zig), [`VectorUdf`](../../packages/zig/transit-fuze/src/VectorUdf.zig) | Fixed-size Z-sets, spill counters and an instruction-array Wasm helper remain component mechanisms. They do not establish durable arrangements, production analytical SQL or a validated Wasm binary runtime. |

Existing proof accounts retain their exact revisions and limits: [finite managed
Tables](../history/qualification/query.md#managed-finite-table-lifecycle--2026-11-01),
[owned original closure](../history/qualification/query.md#owned-original-staging-and-closure--2026-11-03),
[SOURCE capture storage](../history/qualification/catalog.md#owned-source-capture-storage-and-readers--2026-11-07),
[storage admission](../history/qualification/storage.md#aggregate-local-storage-allocation-admission--2026-11-08)
and [isolated Table tests](../history/qualification/interfaces.md#isolated-application-table-tests--2026-11-10).
Merged implementations and those source-specific passes do not establish a
combined pass at this plan's baseline. The earlier failed managed-performance
campaigns remain part of the [measurement baseline](#delivered-scope-and-evidence).

### Contracts to settle before exposing SQL

1. **Typed dispatch and names.** Define how one scoped DATAFLOW name resolves its
   computation kind, immutable definition and control owner. Concurrent attempts
   to publish both kinds under the same name must conflict at native acceptance.
   Use the existing catalog/dependency boundary; do not search both token accounts
   and choose the first match. Define SQL operation and inspection variants before
   changing durable `DFS1` requests or migration evidence.
2. **Exact publication and role authorization.** Resolve the lowered body's native
   resources and selected capabilities before publication. Freeze actual object,
   definition, schema, input predicate, limits and source/instruction commitments.
   `AUTHORIZE ... AS ROLE` selects a nonzero role for ordered programs through
   `ManagedApplication.prepareControl`. Resolve any admitted public `SETTING(...)`
   operand in the reviewed context and save the resolved role. Rechecks use current
   policy; accepted invocations preserve their original role after replacement.
3. **Control meaning by profile.** Preserve Published, Authorized, Active,
   Suspended and Retired. Queue programs cannot `REFRESH` by replaying an input;
   the existing typed owner rejects refresh and SQL must preserve that refusal.
   Document the existing cancel-before-control-CAS behavior: a lost control race
   can leave its original invocation cancelled, and retry cannot cancel a newer
   one. Permanent retirement waits for original cleanup before removing edges.
4. **Publication, readiness and execution.** CREATE and EXPLAIN perform no Queue
   acquisition or effect. ACTIVATE records desired control; unavailable host
   capabilities produce attributable blocked readiness. Explicitly decide which
   profiles may be published before placement is available, while rejecting
   unsupported syntax/types before acceptance. Readiness grants no future rights.
5. **Instruction and transaction boundaries.** Preserve exact instruction identity,
   lexical scope, nullable/cardinality rules, TRUE-only guards and checked values.
   A proposed continuation becomes committed only through its native decision.
   First commit includes the input ACK; later blocks retain progress without
   another ACK. Resolve an uncertain transaction before failure handling.
6. **Bounded input and output.** Reuse the delivered 64 KiB program-source and
   native SQL envelopes, separate migration-file/codec limits, 4,096-node and
   depth limits, and current dependency/authorization budgets. Check all service,
   persisted-request and encoded-envelope ceilings together. Oversized programs
   refuse before publication; no global limit increase substitutes for ownership.
7. **Effects, responses and deadlines.** An intent, a fresh dispatch permission,
   a complete response, unknown outcome and response delivery are distinct facts.
   Replay only observes. Freeze the invocation deadline and carry remaining time
   through native decisions and external work; missing protected input is not
   permission to reconstruct credentials or resend. Response handoff needs native
   commit evidence, current disclosure rights and one live response owner.
8. **Definition replacement.** M12 owns source-level replacement/migration
   synthesis; M14 supplies runtime fencing/draining and original continuation
   semantics for any admitted lowered replacement. Keep replacement unsupported
   until that joint contract lands. A changed SQL body cannot overwrite accepted
   instructions, and resume never recompiles an original with the latest compiler.

Extend [DATAFLOW_V1](../../contracts/DATAFLOW_V1.md),
[APPLICATION_PROGRAM_V1](../../contracts/APPLICATION_PROGRAM_V1.md),
[SQL_SESSION_V1](../../contracts/SQL_SESSION_V1.md),
[MIGRATION_V1](../../contracts/MIGRATION_V1.md) and the affected native owners
together. Any incompatible persisted, ABI or wire change replaces the shared
current-v1 definition and all generated consumers/fixtures. Reject missing or
foreign definitions before execution; keep original builds available to settle
incompatible accepted work. Add no fallback decoder or automatic data reset.

### Handoffs to upcoming milestones

| Owner | M14 supplies | Owner retains |
| --- | --- | --- |
| [M15 performance](15-data-structures-and-performance.md) | Charged work units, bounded retained/spill state, correctness oracle and measured complete-operation/foreground-interference baseline | Physical structure selection, shared LSM compaction, statistics and integrated regression budgets; no deferred M14 correctness or memory gate |
| [M16 strings/search](16-vectorized-strings-and-search.md), [M17 compilation](17-data-centric-compilation-and-specialization.md) | Exact typed plans, owned string/key lifetimes, failure order and checkpoint/continuation semantics | Shared collation/membership/search primitives and optional fused/AOT implementations; M17 reuses M12's build graph and cannot change SQL meaning |
| [M18 profiles](18-document-profiles-and-gateway-exchange-lifecycle.md), [M19 spatial](19-geospatial-and-spatio-temporal-computing.md), [M20 foreign relations](20-multi-model-and-foreign-relations.md), [M21 assets](21-game-asset-pipelines-and-simulation-streaming.md) | Definition-bound adapters, operator traits, replay/retraction versus bounded-rebuild contracts and atomic complete publication | Actual profile decoding, spatial/asset semantics and foreign import/CDC qualification. A codec or pure helper is not an admitted SQL source. |
| [M22 branches](22-branches-merges-and-restore.md) | Branch-qualified source/definition/result identity and retained roots | Writable histories, merge/restore and shared arrangement roots; copying a definition never activates it or recreates effect rights |
| [M23 coverage](23-service-and-sdk-coverage.md), [M24 correspondence](24-formal-semantics-and-correspondence.md) | Shared SQL/native operations, representative installed evidence and production transition/operator traces | Broader language/platform matrix and systematic proof composition. M14 still migrates affected callers and supplies its own negative controls. |
| [M25–M25 distributed operations](25-storage-providers-and-concurrency.md) | Local original-decision recovery and explicit lease/cut assumptions | Provider, replication, disaster-recovery and placement qualification; multiple local workers are not distributed authority evidence |
| [M29 policy](29-control-and-policy-plane.md), [M30 publication](30-published-resources-and-investigations.md), [M32 Board](32-board-reimplementation.md), [M34 activation](34-reactive-context-and-agent-activation.md) | Current native policy checks, exact outcomes, read-only inspection and deliberate trigger/effect boundaries | Broader secret/identity/publication/workbench/agent behavior. M14 supplies generic execution, not hardcoded authentication or agent policy. |

### Contract decisions to review first

These are recommended resolutions and explicit implementation gates. The
consumer files establish desired behavior, not an already sound or finalized
grammar. Any necessary syntax change must be reconciled with Platform's source
and contract; never silently skip or rewrite an applied migration.

| Decision | Proposed resolution and required evidence |
| --- | --- |
| Computation lifetime | Keep finite relational recomputation and ordered Queue programs distinct in the shared typed computation model. An invocation freezes input, program definition, policy observations and step identities. No automatic snapshot recomputation can recover a lost ordered invocation. |
| Type and expression semantics | Define scalar versus zero/one/many-row `LET` results, missing KV keys, nullable fields, `_revision`, record updates, exact integer conversions and helper bounds. `REQUIRE` succeeds only on TRUE. Specify safe field access and Boolean evaluation so a missing record cannot become an accidental success or untyped host error. |
| Atomic boundaries | Each block commits its exact state/log changes plus continuation/checkpoint and any response handoff through the common transaction owner. Do not keep a database transaction open across HTTP. Add an enforceable Document policy read guard before using `signin_policy` in a decision; a preliminary read is insufficient. |
| Input settlement | Define which boundary ACKs each source lease, how later continuation work is discovered, and how permanent refusal settles. For callback admission, claim + exchange enqueue + receipt + source ACK + handoff must share one decision. For earlier blocks that have more work to do, persist the continuation before releasing the input. |
| Canonical browser state | `native_binding` binds exact typed objects to the existing browser authority and enforces schema/transition invariants under native authorization. Typed browser inspection/restriction and declared execution see the same records. Ordinary writes cannot forge sessions or bypass binding restrictions. No shadow BRC1 store or dual-write bridge. |
| Protected values | Distinguish a durable non-authorizing handle from the transient protected bytes it references. A Queue may retain a purpose/owner/expiry binding, never credential bytes or a generally redeemable bearer value. Reject SELECT/export/cast/log/capture leakage and unauthorized redemption; allow only explicitly typed sink/response use. |
| Time and randomness | Entropy and trusted time enter through native observations. Freeze non-secret step observations under original identity; protected random material stays transient. If its loss prevents continuation, record the original unresolved outcome and require a new login. Never regenerate a session token or replay a transaction to hide an uncertain decision. |
| Effects and guards | Bind one original effect per step. Only a fresh accepted dispatch decision may send; replay observes. Check current definition, authority, secret and lifetime guards at dispatch and disclosure. A Queue retry budget is not an effect deduplication protocol. Profile exchange must respect the same remaining five-second lifetime as token exchange. |
| Response ownership | Handoff transfers exactly one response owner with its durable decision. Buffer responses until the producing transaction commits; reauthorize immediately before disclosure. Socket loss, restart or capability expiry cannot reverse committed state or permit a second effect/session. Define failure when no response owner remains. |
| Failure semantics | Every operation needs a typed default refusal/terminal path, not only `complete_github_signin`'s explicit handler. Distinguish pre-claim refusal, unknown claim/commit, known provider refusal and unknown remote outcome. Resolve pending decisions before executing `ON FAILURE`; a handler cannot overwrite a committed success. |
| Routing and activation | Validate route labels and consumer dependencies before ingress activation. Define ambiguity/missing-consumer behavior; do not depend on a competing-consumer race. Shared predicate acquisition is reusable, but does not itself provide installed subscription ownership. |
| Paging, publication and retention | Provider listing must consume the original `after` cursor and preserve current page semantics. Reuse publication encoders, invalid-session rejection and watermark behavior. The seven-day receipt Stream policy does not expire unresolved effects, canonical sessions or required recovery evidence. |

`NATIVE_SESSION_CURRENT`, `NATIVE_IDENTITY_ALLOWED` and `NATIVE_BINDING_ACTIVE`
must be narrow authoritative predicates over those bound stores and native
rights. Their names must not conceal another GitHub workflow. Exact issuer,
client and provider subject determine identity; login creates no grants.

### Roadmap and tracking boundaries

The [Phase I serving milestone](13-declarative-serving-and-reactive-dataflows.md)
now owns the general API/publication/subscription contracts behind P4/P5. This
application integration retains the protected sign-in/application journey and its existing
evidence; it consumes the shared Station-independent owners rather than defining
a separate browser API authority.

| Owner | Contribution to this plan |
| --- | --- |
| [M5 transactions](05-transactions-and-atomic-composition.md) / [M6 streams, queues and runtime](06-streams-queues-and-durable-runtime.md) | Common decision, lease settlement and continuation recovery; reuse delivered mixed participant work |
| [M7 Documents](07-document-storage-and-station-decoupling.md) | Exact policy revision/read-guard integration; no requirement to finish every Document format |
| [M8 gateway](08-gateway-architecture-and-protocol-ingress.md) / [M9 clients](09-client-foundation-and-language-apis.md) | Cohosted ingress, shared operation/results and public caller surfaces |
| [M13 serving](13-declarative-serving-and-reactive-dataflows.md) | API publication, declared transport bindings, subscription lifecycle and installed browser/REPL consumption without Station |
| [M14 managed computations](14-sql-and-dataflows.md) | Primary coordination for installed programs, sources/sinks, lifecycle and migration integration |
| [M29 control and policy](29-control-and-policy-plane.md) | Protected credentials, canonical identity/session policy and separate execution/dispatch rights |
| [M30 publication](30-published-resources-and-investigations.md) | Enriched resource/disclosure models and retained investigations; basic SQL publication and snapshot/watch serving use M13 |
| [M36 programming model](36-programming-model.md) / [M45 grammar](45-sql-grammar-and-dialect-ergonomics.md) | Shared typed language semantics and later host-language composition; broad SDK expansion is not an initial prerequisite |

[Platform #120](https://github.com/spoke-sh/platform/issues/120) owns downstream
delivery and adoption. [Transit #284](https://github.com/spoke-sh/transit/issues/284)
is the earlier browser runtime tracker: its historical missing-runtime assessment
must not be reused as a current gap claim. [Transit #31](https://github.com/spoke-sh/transit/issues/31)
owns the broader multi-model/dataflow direction; [#9](https://github.com/spoke-sh/transit/issues/9)
owns installed worker workflows. This plan focuses on the concrete declarative
program and its cross-owner contract gaps. It does not require general incremental
DBSP, distributed transactions, an OAuth refresh vault, every SDK, or new cloud
infrastructure before the selected single-authority application can qualify.

[consumer-app]: https://github.com/spoke-sh/platform/blob/e79691c9972084965bf4a777e7cca6939b6ad815/transit/README.md
[consumer-contract]: https://github.com/spoke-sh/platform/blob/e79691c9972084965bf4a777e7cca6939b6ad815/contracts/github-signin-application-v1.md
[consumer-proof]: https://github.com/spoke-sh/platform/blob/e79691c9972084965bf4a777e7cca6939b6ad815/docs/qualification/native-dataflow-migrations.md
[identity]: https://github.com/spoke-sh/platform/blob/e79691c9972084965bf4a777e7cca6939b6ad815/transit/migrations/0001-identity.sql
[signin]: https://github.com/spoke-sh/platform/blob/e79691c9972084965bf4a777e7cca6939b6ad815/transit/migrations/0002-github-signin.sql
[publication]: https://github.com/spoke-sh/platform/blob/e79691c9972084965bf4a777e7cca6939b6ad815/transit/migrations/0003-publication.sql

## Delivery checklist

### Work packages and dependencies

| Package | Reviewable outcome | Start gate | Exit evidence |
| --- | --- | --- | --- |
| R0 | Extend delivered contract/capability work for retention, modes and migration | Merged finite profile | Reflected types/fixtures, negative compiler cases, owner and cutover inventory agreed before each extension |
| R1 | Preserve immutable revisions/TXR1 candidates; finish private work ownership and cleanup | Delivered retention/ownership contracts; R0 closure extension | Disk reopen, exact operation retry, paged growth and storage-graph reachability |
| R2 | Connect verified source cuts to durable snapshot-to-history handoff | R0; R1 for durable cursors/roots | No gap/duplicate application across writes, archive/trim and delayed transaction participants |
| R3 | Complete installed finite faults/resources, then integrate history scheduling and multi-source execution | Delivered finite owner; R1; R2 for history modes | Fair bounded work, current authorization, full crash matrix and atomic complete successors through actual callers |
| R4 | Durable incremental execution and event-time semantics | R2/R3; qualified finite operator oracle | Independent finite equivalence, persistent arrangements, bounded spill/recovery |
| R5 | Production analytical planner and executor | R0; proceeds alongside R1–R3 | Actual SQL multi-way/subquery/CTE/set/window/aggregate execution with typed results and resource limits |
| R6 | Retained change/Stream SQL, bitemporal execution and MERGE | R2; R5 as each operator requires; M6/M10/M11 owner gates | Real retained-source TVFs, exact historical interpretation and one original MERGE decision |
| R7 | Catalog-bound SQL macro and real sandboxed Wasm UDFs | R0/R5; descriptor/type gates from M10 | Module/function binding, fuel/memory isolation, recovery and actual SQL/maintained invocation |
| R8 | Governed connections/sources/sinks and durable effect outbox | R1/R3; M6 mixed transactions and connector consumer seam | Atomic progress/output/intent decision, independent dispatch policy and uncertain-outcome recovery |
| R9 | Complete caller migration, inspection and current-v1 cutover | Starts with R0/R3; finishes after exposed R4–R8 slices | Shared SQL/native/SDK/Flight/Board contracts, installed caller proofs and removed superseded paths |
| R10 | Formal correspondence, integrated faults and qualification | Begins with R0; closes after R1–R9 | One committed revision with required evidence, public documentation and explicit limits |

The next path is **R3a finite qualification → R2/R3 history consumption
→ R4 incremental execution**. This slice implements R1b original closure.
Finish R3a's combined-source regression, collection/crash/resource matrix and
measurement baseline before enabling history consumption. R5 can
proceed alongside it after contract review; each operator enters R4 only after
its finite semantics are qualified. R6 splits by feature, and R8 can consume the
finite profile before every incremental operator is ready. R9 and R10 accompany
each slice. Full closure still requires all R0–R10 exit gates; finishing the
first path alone will not complete the milestone.

The handoffs are executable gates, not whole-milestone waits:

| Work that can start now | Integration gate |
| --- | --- |
| R3a closure qualification and T8 lifecycle correspondence | Existing finite owner, TXR1/CPR1/SOR1 ownership, batched pages and current Catalog/storage APIs |
| R2 Table-history contract/adapter work and T5 schedules | Reuse the delivered retained reader; enable service mode only after durable lease/cursor ownership and R3a safety gates |
| R5 plan DAG and independent finite operators; a separate constant-membership slice | Share exact bindings, typed cells, budgets and the result owner; coordinate M15 hashing/preparation without waiting for its search indexes |
| R4 durable arrangements and operator experiments | Enable each production operator only after its finite oracle and R2/R3 coverage/publication gates pass |
| R6 Stream composition, Document sources, R8 effects | Respectively M6's executable finite reader; M7's direct revision/change/query adapter; M6's qualified mixed transaction and connector seam |

M11 contributes optional eligible access paths; bounded scans/arrangements remain
the correctness path. M14/M16 optimization must consume the same checkpoints,
failure order and budget boundaries. Their later delivery cannot defer M12's
spill, memory, authority or recovery obligations.

#### R0 — Freeze contracts and the migration inventory

Extend the delivered [DATAFLOW_V1 contract](../../contracts/DATAFLOW_V1.md) and
protocol-owned types before dependent storage or adapters. Preserve its finite
profile while specifying retained-result access, owned staging closure and
executable ordered/net consumers. Extend the [direct operation contract](../../contracts/DIRECT_TABLE_V1.md)
and [result contract](../../contracts/SQL_RESULTS_V1.md) where their owners need
new typed operations/observations. Define exact dependency registrations,
publication expectations, authorization/activation controls, lease fencing,
consumer modes, source-history retention grants, revision completeness and
original-attempt recovery. Specify recursive/cyclic dependency rejection before
admission; later recursive SQL is bounded computation, not implicit scheduling
of a cyclic dataflow graph.

Resolve the control/transaction boundary explicitly: source bindings and result
identity, internal state/output participants, prepared root retention, current
source/output rights, definition/control epoch validation and final decision
ordering. Freeze suspend/refresh/retire race outcomes and retained-result access;
result retention, computation retirement and physical collection are separate.
Specify named captured-definition migration as well as maintained definitions:
deleting all of `NamedRelational` would otherwise remove supported captured
publication and original result attribution.

Audit [`standards-ledger.json`](../../contracts/sql/standards-ledger.json) against
the actual parser, lowering, execution, recovery and transport paths. Correct
overstated helper coverage with positive and negative service cases. Grammar-only
forms stay labelled as such; fixture declarations are not execution evidence.
Reserve the new record formats only after their full identities and ownership
are defined. Use the shared current-v1 definition cutover, not a parallel legacy
service or a permissive decoder.

**Exit:** generated contracts and rejection fixtures bind complete content;
unsupported source/type/operator/consumer combinations reject before acceptance;
an inventory names every affected captured/maintained caller and persisted
artifact. T5/T8/A3 assertions are assigned to production owners now.

#### R1 — Persist the control lifecycle and retained graph

Keep the delivered paged declarations, dependency edges, original operations,
control epochs, pending directory, DFR1 manifests and `ManagedRevision` reader.
R1a already attaches exact definition/source attribution and immutable result
pages to the output/checkpoint decision. R1b's TXR1 candidate mechanism is also
delivered. Its remaining work extends ownership to private declaration/work
staging and closes superseded work safely through the same retained graph.
Never acquire the current output Table after commit and label that potentially
newer snapshot as the historical revision.

Generic [DirectRecord](../../packages/zig/transit-catalog/src/DirectRecord.zig)
records remain excluded from collection; TXR1 candidates already have their own
inventory. Define explicit ownership, creation fences and durable closure for
`DFD1`/`DFW1` staging before making those private bytes collectible. A staged
record awaiting a lost admission reply is still live work.
Protect original token requests, pending/prepared transactions, retained results,
shared content and historical recovery references; a terminal head alone is
insufficient deletion evidence. Refuse late acceptance through a closed staging
identity. Keep other DirectRecord formats protected until their owners register
complete lifetimes. Put neutral dependencies in the catalog/storage boundary so
the collector never imports a query executor to decode application meaning.

The first contract extension should bind a neutral, paged staging inventory to
the original managed publication/work operation before creating bytes. Pre-head
staging cannot borrow a transaction that does not yet exist. Reuse Catalog's
operation namespace and conditional acceptance: attachment must validate the
same open ownership generation, while closure permanently fences later stage or
attach retries. Keep a discoverable recovery entry across the head-before-token
window. Retain compact original outcome/closure evidence after private payload
cleanup. Specify these transitions in the owning contract before choosing new
record encodings; do not repurpose an in-memory timeout as abandonment.

Reclaim only abandoned publication bundles and superseded work payloads whose
head, token, prepared transaction, retained revision and original-retry references
are closed. Published declarations referenced by retained DFR1 manifests remain
live indefinitely. This slice adds no completed-result expiry or wholesale
declaration deletion on retirement.

Register definition bundles, source/history pins, arrangement manifests, result
segments, pending preparations, receipts and cleanup continuations in the
retained graph through
[`DirectStorageGraph`](../../packages/zig/transit-catalog/src/DirectStorageGraph.zig)
and the existing backend collector. Cleanup is paged, idempotent and separately
authorized; denied cleanup remains visible. Disk pressure must block admission or progress without
expiring accepted history. Bound resident caches and active workers independently
of the number of definitions, revisions, dependencies and queued successors.
Unlimited result retention remains the default. Retirement closes execution and
dependencies; releasing retained results requires its own authorized policy.

**Exit:** reopen after every acceptance/publication boundary, recover lost
responses by original identity, preserve DROP restrictions, and exceed the old
32/64/256 component capacities with a one-page resident cache. Prove reachable
objects survive real collection and abandoned private objects become collectible
only after their recovery obligations close.

#### R2 — Build source adapters and a durable handoff

Extend [`TableChangeReader`](../../packages/zig/transit-query-direct/src/TableChangeReader.zig)
and the owning retained-history operations. Each adapter supplies a frozen
definition, source cut, exact snapshot/history pin, bounded records, terminal
coverage, original cursor and current authorization. Acquire history protection
before concurrent changes can escape the initial retained snapshot. Persist the
handoff basis and resume point before backfill; consume after the exact logical
acceptance boundary, including unflushed WAL rows. A notification is only a wake
hint: reconcile from durable history after duplicate/lost notifications or restart.

Reuse the reader's existing `progress`, `change`, `transaction` and `caught_up`
events. Its `transaction` event offers a checkpoint only after one complete
acceptance, and reopening repeats an incomplete acceptance from its start.
Persist the exact history acquisition request, original lease, backfill basis,
exclusive upper bound and last committed cursor with the managed work. Apply
rows privately; save the offered cursor only with the successor decision. The
reader's local close does not release the durable lease. If lease advancement
needs a new storage operation, retain the old protection until the replacement
and checkpoint are durably attached and original uncertainty is resolved.
Suspension preserves these obligations; schema drift or expired coverage blocks
instead of resetting the cursor. Net-mode snapshot recovery must record a new
basis explicitly and cannot be exposed as recovered ordered history.

Join participant evidence to the real M5/M6 decision and selected common cut.
Do not publish until every relevant participant is known committed and covered;
abort/private records contribute no rows. Persist pending transaction references
and page them under a work budget rather than buffering arbitrary payloads in
RAM. A later ready transaction must not advance a checkpoint over earlier
unresolved required input. Distinguish source logical changes, accepted no-ops
and physical flush/compaction records according to the consumer contract.

Stream adapters consume M6's retained partition/offset bounds without advancing
consumer groups for finite reads. Direct KV/Document require their own qualified
change/projection adapters. Do not route the new database executor through a
Station source merely to make those kinds appear supported.

Reuse M10's historical catalog for retained interpretation and verified
common-cut transfer. It does not replace the source history lease. The current
guarded DirectRecord envelope names three objects (source/output/control);
multi-source publication must first replace that fixed disclosure conjunction
with a bounded, completely checked policy/dependency representation. Specify
policy-epoch fencing across paged checks and recheck before buffered/terminal
disclosure. Raising the array size or checking only contributing inputs does
not qualify a general source vector.

**Exit:** disk-backed snapshot-to-tail tests cover writes during backfill,
duplicate delivery, archived history after trim, true history gaps, independent
LSN domains, aborted work and delayed participants of one mixed transaction.
Every-change cases preserve oscillations and insert/delete within one flush;
net-change cases prove exactly the permitted consolidation.

#### R3 — Complete installed lifecycle recovery and history scheduling

Extend the delivered service owner in `DatabaseRuntime`. Preserve its independent
pending-work scan: prepared control-KV barriers must not prevent discovery of
the transaction that can release them. Reconcile durable work in bounded pages
on activation, then wait on source/control generations and real lease deadlines.
Use bounded fair worker slots, per-computation morsels and reserved control/recovery capacity;
idle computations must not poll storage or each create an OS thread. Shutdown
joins active tasks and leaves accepted progress recoverable.

The current `ManagedTable.evaluate` drains its finite executor within one work
step. Multi-row pages bound staging buffers, but do not by themselves establish
fair scheduling or control latency. Make evaluation yield at charged bounded
morsel/page boundaries through an executor continuation bound to the same retained
cut. Define exact page/ordinal recovery before persisting a continuation, and
keep partial output private. Measure long evaluation alongside suspend, revoke,
foreground reads and a second small computation; do not solve interference by
raising worker counts or per-request deadlines.

First finish finite-profile resource/fault qualification. Then integrate R2's
history basis and multi-source coverage with the same owner. Evaluate the finite
plan at that exact basis before adding incremental operators. Stage output and
delta coverage privately. Commit the new checkpoint, result manifest, retained
roots and completion receipt through the
common state/output decision. Revalidate current source/output grants and the
dataflow definition/control/lease guards at that decision. If a reply is lost,
resolve the same operation; if a worker is replaced, resume its accepted work.
Never publish partial pages or silently recapture a different basis.

Expose source-consumption mode separately from execution strategy. A finite
executor can establish the result oracle at a selected complete acceptance, but
coalescing several acceptances is valid only for a mode that permits it. Ordered
capture must preserve each acceptance's promised changes/no-op coverage before
advancing; announcing that a finite result is fresh does not fulfill that
contract. Use a paged durable backlog when admissions outpace workers, with
notifications only marking work to discover. Record bounded retry/backoff and
the event that unblocks a deterministic refusal; failed work must not spin.

Extend the delivered typed/SQL controls through the shared compiler and result
lifecycle, adding retained revision reads and exact mode/coverage observations.
Preserve metadata-only EXPLAIN, first-result pending state, last-completed reads
and explicit blocked reasons. A command's accepted activation is distinct from
its first completed result. Closing a client result or session does not retire
the computation. Output chaining stays rejected until a separately qualified
acyclic dependency traversal and common-cut rule can admit it.

**Exit:** installed typed/SQL callers publish, activate, read, mutate sources,
observe a successor, suspend/resume/refresh, replace the node, revoke rights and
retire. Kill before/after output staging, prepare, decision and finalization;
fresh readers see the previous or new complete revision and the original
decision. A stale lease never publishes after an accepted suspension.

#### R4 — Add qualified incremental operators

Keep the existing finite executor as the reference semantics and add an
independent small interpreter/property oracle. Convert `FuzeDelta` into typed
batch operators with checked multiplicities, durable indexed arrangements,
bounded consolidation, actual segment I/O and separately bounded local spill.
Retained arrangement roots are checkpoint data; disposable scratch is not.
Reuse the shared paged/segment structures and integrate M11 access paths only
when their coverage and interpretation match the requested cut.

Start with filter/projection/UNION ALL, then joins with both-side cross terms,
outer/semi/anti match-count transitions, distinct/set multiplicities and groups.
Add windows, subquery/temporal and UDF operators as their finite contracts land.
For ordered checked SUM, `[MAX_INT64, 1, -1]` must still fail at its original
overflow witness even though a widened final total fits. Preserve contributor
order/error evidence or explicitly use the admitted finite-recomputation mode;
do not advertise an unproved incremental aggregate. Compare complete results,
ordered deltas where promised, errors and completion at every committed basis.

Define event timestamps, per-input watermarks, idle-input policy, allowed
lateness, late corrections and finality before admitting event-time windows.
Persist them with the operator checkpoint. A watermark may permit disposal of
reconstructible working state under that contract; it is not retention consent
for accepted input, results or effect receipts.

Qualify the roadmap's interval-depth and discrete event-sourced state workloads
on these operators: interval endpoints, prefix depth and correction/retraction
rules; entity/order identity, ordering, duplicates and sequence-gap outcomes for
state-book reconstruction. Trade-derived measures require a separately defined
trade/correction basis. Keep these as generic workload proofs with measured
update/index work; select no venue or trading policy. M18 supplies spatial and
trajectory semantics when its own operators are qualified.

**Exit:** randomized insert/update/delete/retraction histories and adversarial
five-state/collation/overflow cases match independent finite evaluation. Workloads
exceed RAM, restart from actual arrangement objects, hit disk/memory/work quotas
without corrupting the last result, and meet measured allocation and catch-up
budgets. Unsupported incremental profiles reject explicitly.

#### R5 — Integrate analytical SQL into the real planner

Replace the fixed two-source plan boundary through one current-v1 plan/codec
cutover. Use a bounded typed operator DAG with source bindings and explicit
scratch/output lifetimes. Extend the production
[`RelationalSql`](../../packages/zig/transit-sql-frontend/src/RelationalSql.zig),
[`Relational`](../../packages/zig/transit-sql-frontend/src/Relational.zig) and
[`DirectRelationalQuery`](../../packages/zig/transit-query-direct/src/DirectRelationalQuery.zig)
paths, reusing actual
[`RelationalSpill`](../../packages/zig/transit-query-direct/src/RelationalSpill.zig)
I/O. Integrate, in separately reviewable slices:

- [ ] Multi-way inner/outer/cross/range joins, semi/anti joins, scalar/quantified and
  LATERAL subqueries through dependent-join lowering. Verify decorrelation over
  duplicate correlation keys, NULL/unknown states, empty inner inputs and scalar
  cardinality failures. Do not infer universal unnesting from an equality helper.
- [ ] Nonrecursive CTE sharing, bounded recursive fixpoints with cycle/work limits,
  UNION/INTERSECT/EXCEPT bag semantics, DISTINCT, HAVING and ORDER/LIMIT/OFFSET.
- [ ] Ranking/navigation and aggregate windows with ROWS/RANGE/GROUPS, peer groups,
  exclusions and QUALIFY; rich numeric, boolean, ordered-set and collection
  aggregates. Define empty/all-null, overflow, approximation and output-byte rules.
- [ ] Temporal arithmetic over M10's admitted descriptors and pinned timezone data;
  collation-correct constant-set predicates using M15's shared hashing/string
  owners rather than a competing keyword or comparison implementation.

Deliver constant `IN`/`NOT IN` admission as an independent early R5 unit, shared
with M15's membership plan. Freeze typed instructions, plan-owned literals,
NULL/unknown/empty-set behavior, collation normalization and canonical error
order across interpreted and encoded paths. Membership does not require the
multi-source DAG; membership subqueries still depend on R5b. Keep plan and
arrangement string data owned across batch resets; durable keys store canonical
values and semantic descriptors, never borrowed Batch pointers.

Use real external sort/join/group/window spill files with byte/work quotas,
integrity checks and deterministic close/failure cleanup. Explain the selected
plan and limits without data reads, pins or execution. Do not promise linear
join work for arbitrary predicates or constant-time arbitrary window frames;
record the supported algorithm and measured worst cases.

**Exit:** actual SQL compilation, service execution and shared result readers
agree with independent logical cases, including empty/multi-batch results,
scratch reuse, early close and buffered revocation. Spill tests verify actual
I/O and peak resident memory rather than tracker counters. Promote capability
entries only for the tested path/type/transport.

#### R6 — Compose retained history, temporal SQL and atomic MERGE

Deliver `CHANGES` over R2 with explicit all-change/net-change mode, finite lower
and upper bounds, row/transaction/source-definition provenance and verified
terminal coverage. The [M6 finite Stream bridge](06-streams-queues-and-durable-runtime.md#delivery-checklist)
owns executable `STREAM_SLICE`; share its grammar, source reader and result
adapter rather than build another bridge. M12 composes that reader in joins,
bitemporal queries and managed plans. Timestamp selection must state its index,
scan budget and exact offset coverage; it never commits consumer progress.

Reuse M10's delivered RANGE/MULTIRANGE, semantic descriptors and retained catalog
operations. Define application-time period constraints and temporal knowledge
cuts before admitting bitemporal syntax. Today's `AS OF SNAPSHOT` selects an
explicit retained catalog; it is not `FOR SYSTEM_TIME AS OF`, which remains
reserved for temporal semantics. Do not restore the removed ambiguous integer
selector or invent a second manifest identity. Compose actual durable historical
selection with ordered AS OF execution with defined ties, nulls, tolerance,
period endpoints and unmatched rows. Include sorting/spill cost in measurements.
Backfilled corrections must remain invisible at earlier knowledge cuts.
M18 supplies trajectory interpolation later; a callback does not qualify it.
The [propagation-delay profile](#propagation-delay-and-knowledge-time-joins)
adds explicit physical-causality predicates when those operators are qualified.

Implement SQL MERGE through the existing transaction workspace: freeze source
and target definitions, evaluate predicates/cardinality/constraints, stage all
mutations, then recover one original decision. Prepared plans cannot silently
rebind accepted work after rename, definition change or revocation. Distinguish
future preparation from already accepted execution. This is DML, not M21 branch
merge; M10/M11 own constraint and index enforcement prerequisites.

**Exit:** retained history/Stream service queries preserve cuts and complete
coverage under trim/denial; temporal backfill tests use actual stored versions;
duplicate-match, constraint, savepoint, lost-response and restart cases establish
all-or-none MERGE without resubmitting SQL as fresh work.

#### R7 — Publish deterministic functions and isolate execution

Add immutable catalog function definitions, exact module/body digests, argument
and result schemas, dependencies, allowed effects and trap/budget policy. Plans
and accepted computations retain those bindings through replacement/retirement.
SQL macros use the actual typed AST with hygienic substitution and bounded
expansion. Table functions have bounded streaming output and owned batch data.

Select and document the supported Wasm binary subset and validation/runtime
implementation before exposing it. Supply a real decoder/validator, deterministic
execution, bounded linear memory, instruction fuel and a five-state vector ABI.
Reject ambient clock/random/network/WASI imports and malformed or unsupported
modules before acceptance. Borrowed host slices cannot survive batch reset or be
modified outside the declared output. The current `WasmInstr` tests remain useful
component cases but do not qualify arbitrary uploaded binaries.

**Exit:** execute persisted SQL macro/scalar/table Wasm functions through actual
finite and admitted maintained paths; prove module replacement attribution,
malformed imports, loops, traps, memory growth, early close and restart behavior.
No function dispatches through Station or an external connector.

#### R8 — Govern connector declarations and atomic effect intents

The [CREATE SOURCE implementation plan](#delivery-checklist)
defines the first bounded HTTP ingestion slice with an explicit retained Stream
destination. It consumes the connector and capture gates below without claiming
the remaining sink or full R8 lifecycle is delivered.

Persist CONNECTION/SOURCE/SINK objects through the common catalog/dependency
owner, with conditional alteration, retirement, exact secret references and
DROP restrictions. Compilation, publication, explanation and inspection open no
external connection. Use the existing secret/policy owner; M28's broader OAuth,
RLS/masking and workload governance are separate delivery gates. Credential
unavailability records a durable blocked reason and retains progress; a rotation
notification only wakes a fresh authorized check.

Bind each outbox intent to computation/definition, completed revision, exact
sink definition, trigger semantics and original operation identity. Commit it
with source progress and output through M6's native mixed transaction owner.
Preserve ordered versus net triggers: a retracted relation is not a retracted
HTTP request. Connectors claim/dispatch under independently current authority,
record outcomes and settle the original work. Unknown remote outcomes require
the connector's explicit retry/idempotency/compensation policy; local atomicity
does not provide external exactly-once delivery.

**Exit:** crash before/after the common decision and connector attempt; recover
one durable intent and preserve unknown remote outcomes. Exercise denied/full
destinations, secret rotation, suspend/retire races and stale claims. Replay,
EXPLAIN and result reads dispatch nothing. Consume M6's connector migration seam
without making all Station migration a prerequisite of the core scheduler.

#### R9 — Complete callers, inspection and the hard cutover

Extend the delivered Catalog/SQL/Board independent inspection; do not replace it
with executor-owned decoding. Expose shared typed lifecycle commands and paged
observations through `transit-data-client`, SQL submission/settlement through `transit-sql-client`,
and finite result/revision consumption through the existing result owner. Report
definition, desired/observed state, last complete basis, separately observed
heads, pending successor, blocked reason, retained-history availability and
budget usage. Counts/lag need units and coverage; unrelated LSNs cannot be
subtracted into a global freshness claim. Recheck current rights for cached
metadata, repeated/empty batches and terminal counts.

Specify SQL historical-row selection as a separate finite reader adapter over
the exact saved revision. `SHOW DATAFLOW ... REVISION` remains metadata-only
until that contract is implemented. Preserve one schema, bounded batches and
verified terminal coverage; a closed session neither releases the revision nor
retires the computation. Coordinate the syntax/capability entry with M44 before
exposing it, without waiting for the full dialect audit.

Migrate existing captured and maintained naming consumers, ABI/ports, generated
resources, SDKs, fixtures and examples together. Build ordinary data operations
on M9's independent boundary; adding them to Station bindings is not the target
architecture. Qualify SQL native/console and the applicable PG/MySQL adapters.
Flight admits each new relational/type profile only through its actual gateway
tests. Board inspection uses public read operations and never schedules or
authorizes work. [M23](23-service-and-sdk-coverage.md) coordinates broader
coverage with [transit-sdks](https://github.com/spoke-sh/transit-sdks/blob/main/docs/roadmap/README.md).
[M32](32-board-reimplementation.md) owns the Board workbench. Existing affected
APIs must migrate with this dataflow cutover.

**Exit:** representative installed callers complete the R3/R8 journeys, retained
results preserve old definition attribution, and foreign/missing definition IDs
reject. Remove superseded execution paths when their replacement is qualified;
do not retain a parallel decoder, silently reset old state or delete captured
functionality with the maintained owner. Public references describe the precise
new profile and its incompatible-artifact handling. Upgrade preflight detects
incompatible outstanding work; resolve it with the original build before
replacement instead of reinterpreting or resetting accepted history.

#### R10 — Prove correspondence and qualify one revision

Develop T5 handoff and T8 lifecycle/DDL models alongside R0–R3, in the current
[`tests/verification/models`](../../tests/verification/models/README.md) owner.
Model partition-scoped positions, history protection, the real commit decision,
control/policy/lease races and permanent retirement. Replay exported state-graph
edges against the production reducers with negative controls that remove each
critical guard. For A3, mechanize the admitted Z-set laws and connect them to
real operator traces; conditional mathematical laws cannot justify reordering
fallible SQL arithmetic. Preserve all original model bounds and assumptions.

| Qualification boundary | Required cases and forbidden outcome |
| --- | --- |
| Publication and recovery | Lost admission/control/decision responses and process death at staging, preparation and finalization; no new operation identity, partial successor or lost accepted work |
| Source coverage | WAL-only rows, alias deduplication, two unrelated LSN domains, delayed/aborted participants, no-op commits, `A → B → A`, snapshot/tail races and archive/trim; no skipped committed change or invented common cut |
| Authority and lifecycle | Suspend/refresh/retire/ALTER/revoke against an in-flight lease, denied source that contributes no rows, buffered/empty/terminal disclosure; no stale publication, resurrected definition or unauthorized cached read |
| Operator truth | Independent finite versus incremental bags, prescribed order, duplicate weights, five cell states, collation and ordered-overflow witnesses; no numeric final-total shortcut or omitted failure |
| Resources and storage | More durable objects/work than resident slots, larger-than-RAM joins/groups/windows, full spill disk, allocation/I/O faults, collection and restart; no truncation, unbounded queue or loss of retained roots |
| External effects | Atomic checkpoint/output/intent, current dispatch rights, lost remote response and replay; no dispatch from compilation/read/recovery or claim of remote cancellation |
| Caller completion | Native/SQL/SDK and admitted Flight/Board profiles, empty/multi-batch data, repeated fetch, incomplete EOF, early close and session loss; no finite completion inferred from transport closure |

Measure source-acceptance-to-complete-revision lag separately from notification
and connector latency. Record backlog/catch-up rate, cold restart work, control
latency during saturation, steady-state allocations, peak resident bytes,
spill/read/write bytes and retained amplification. Set numeric budgets from a
matched baseline before optimization, then compare finite and incremental runs
on the same workload, hardware, durability and semantics. Do not invent SLOs or
an incremental speedup from component counters. Use sealed counting-allocator
controls for hot operators after warmup, targeting zero backing allocations;
report each qualified path and any remaining allocation separately.

Use the [task index](../../tasks/README.md) and
[test inventory](../../tests/README.md) to select checks. In `nix develop`,
package-local `zig build test` in the affected Fuze, catalog, storage, direct
query, SQL and client owners provides component coverage; `just check contracts`
and `just check fast` check generated definitions and drift. Add real service,
fault and caller tasks to the existing runner before naming them as runnable
qualification. Execute affected committed-HEAD clean lanes: `core`,
`storage-query`, `interfaces-sql`, `interfaces-relational`, `formal`, and the
connector, SDK and installation/UI lanes for their exposed changes. Run complete
clean integration for milestone closure; selected lanes are not a full pass.

Record executed evidence with source, definition, toolchain, topology, workload,
logs, failures and omissions in [qualification history](../history/qualification/README.md).
Promote supported behavior into the [data model](../handbook/reference/data-model.md),
[queries](../handbook/reference/queries.md), [SQL inventory](../handbook/reference/sql/grammar-surface.md),
[query internals](../handbook/internals/query-engine.md), storage/retention,
connector and caller owners. Update milestone and index status together only
when every scope and qualification gate is met.

Include a public-owner consistency pass in each capability PR: older overview
language about host-only maintained scheduling must distinguish the delivered
finite managed service, and architectural manifest-diff descriptions must not
imply complete ordered capture. The contract and topic reference should state
the executable profile without requiring this plan to discover it.

### Reviewable implementation sequence

- [ ] **Shared service composition and capability coverage.** Place migration
   orchestration with the SQL session service, above database owners. Share
   statement admission and operation lookup/status/resume with ordinary SQL.
   Require exhaustive migration decisions for prepared statement variants and
   native plan variants, with executable coverage that prevents newly added
   SQL owners from silently bypassing migration review. Unsupported operations
   fail during planning with file, step and location evidence.
- [ ] **Reviewed definitions and dependency planning.** Extend the migration
   contract and direct ledger with dataflow declaration/control evidence and
   operation kind. Plan against the ordered working Table schemas without
   publishing them. Existing sources bind exact identities and definitions;
   sources introduced by earlier steps bind those steps and their accepted
   receipts. Detect definition, target and control drift before new dispatch.
   Publication does not authorize or activate computation.
- [ ] **Original-operation execution and verification.** Admit through the shared
   service using deterministic migration tokens. Recover original dataflow
   publication/control operations after missing replies and process replacement.
   Verify immutable declarations and the final requested lifecycle state while
   preserving later legitimate migration steps and background result progress.
   Activation completion is distinct from the first complete result. Unchanged
   repeat apply must not create another declaration or advance control epochs.
- [ ] **Caller contracts and qualification.** Apply the current-v1 cutover to
   incompatible ledger/wire semantics, regenerate reflected resources and
   preserve foreign/missing-definition rejection. Update the migration contract
   and public usage owner. Extend the installed migration lifecycle proof with
   same-file dependencies, explicit activation, output attribution, repeat apply,
   drift, competing attempts, interruption/restart and current-policy denial.

Each implementation increment is committed separately. Completion requires the
affected owner/caller tests, fast and handbook gates, contract checks, installed
SQL type and console latency gates, and affected committed-source CI lanes.
Planned checks above are not execution evidence. The final PR records commands,
outcomes and remaining capability boundaries; this plan does not claim general
connector publication or definition replacement support.

### Implementation sequence and reviewable increments

`transit-protocol/Source.zig` and `transit-sql/SourceSql.zig` now provide neutral
declarations/evidence and typed statements. The next slice proposes
`transit-catalog/DirectSource.zig` for catalog requests and observations and
`transit-sql-service/SourceOperations.zig` for original SQL admission/settlement;
`transit-catalog/ManagedSource.zig` remains a later scheduling/lifecycle target.
Each belongs in its package's existing `src/` directory. Expose source handles and
the bounded capture reader through `transit-data-client`; extend the existing
`DatabaseRuntime` composition for scheduling. Connector I/O remains in its effect
host. The remaining module names are implementation targets, not existing modules
or a proposal for another standalone server.

| Increment | Implementation owners and scope | Required exit evidence |
| --- | --- | --- |
| S0 — Contract and cutover | `transit-protocol`, source/HTTP/Stream/direct-transaction contracts, neutral fixtures and capability ledger. Freeze identities, output envelope, schedule/unknown/lifecycle rules, authority, retention graph and M6/M17 handoff obligations above. | Independent transition/encoding fixtures, foreign/missing-definition rejection, explicit proof obligations and consumer inventory. No runtime exposure. |
| S1 — Typed declarations and Catalog lifecycle | The [next SOURCE slice](#delivery-checklist): CONNECTION/SOURCE variants, atomic dependencies, original-token publication, declaration/control records, paged inspection and narrow native SQL lowering. Poll records remain with S3/S4. | CREATE/EXPLAIN/inspect/recover through typed callers; duplicate names/tokens, wrong schema, denied rights, DROP conflicts and crash during publication. These operations issue no connector requests. Activation reports unsupported until S2–S4 qualify. |
| S2 — Owned capture storage and reader | The [next capture slice](#delivery-checklist), Catalog/storage/data-client with M17: paged raw-body manifest, transaction-owned candidate attachment, Stream read guards, graph traversal and explicit original capture handoff. | 4 MiB and empty bodies, corrupt/missing/reordered chunks, restart at staging/commit/hold release, revoked buffered reads, retention/GC and growth beyond cache. No orphan accepted output or raw-read bypass. |
| S3 — Fenced connector consumer | HTTP/effect host and M6 Queue owner: configured route/TLS/secret binding, original attempt, one bounded GET, terminal evidence and completion handoff. Keep I/O outside database/query packages. | Independent HTTP/TLS peers; kill before/after send and final seal; duplicate claims, expired leases, revoked policy/secret, timeout, non-2xx, unsupported compression and unknown closure. Replay sends nothing. |
| S4 — Durable source scheduler and atomic output | Catalog/source owner plus cohosted `DatabaseRuntime`: paged discovery, fixed-delay timers, one pending poll, common KV/Queue schedule and KV/Stream/completion publication, suspend/resume/retire fencing. | Full lost-reply/crash matrix, original offset recovery, no duplicate append, no overlapping request, no catch-up burst, bounded idle/recovery work and settlement under pressure. Enable typed activation only after S2/S3 gates. |
| S5 — SQL and caller composition | `transit-sql`, `transit-sql-service`, session/result types, `transit-sql-client`, `transit-data-client`, console, diagnostics and generated bindings. Share typed operations; do not copy retry logic into adapters. | Installed native/console declare → inspect → authorize → activate → consume/read → suspend/resume → retire journey; session close leaves active ingestion intact, exact accepted-token recovery and current disclosure. Unsupported gateways reject explicitly. |
| S6 — Publication and qualification | Public SOURCE/CONNECTION/streaming/connector references, component guides, executable example, tests/runner registrations, qualification record and #398. | One committed-revision proof set and a correctly labeled website example. Qualify PG/MySQL separately if exposed. No claim that JSON_TABLE, reviewed branches or SMTP work follows from this slice. |

S0 precedes dependent implementation. S2 and S3 can develop independently against
its frozen fixtures; S4 integrates both with the qualified M6 common-decision
owner. S1/S5 may land nonexecuting adapters earlier with accurate capability
labels. First executable milestone is one manually activated GET publishing one
verified retained capture through typed callers; scheduling and SQL follow using
the same owner. This orders implementation without introducing a second public
one-shot SOURCE dialect or bypassing authorization.

### Implementation sequence and exit evidence

| Commit group | Scope and owners | Required executed evidence |
| --- | --- | --- |
| P0 — Contracts and independent fixtures | Freeze identities, capture admission trust, body/ref encodings, Stream read policy, attachment/release lifecycle, bounds and current-v1 migration inventory in the existing owners. | Independent empty/maximum encodings, wrong definition/kind/scope/attempt and all capability refusals; explicit list of affected schemas/SDK consumers. |
| P1 — Owned paged candidates | Factor shared chunk/index mechanics in storage; implement Catalog reservation, sequential staging, seal, original inspection and closure without Station dependencies. | Disk reopen and lost replies before/after reservation, put, readiness and seal; corrupt/missing/duplicate/reordered chunks; zero/exact-bound/over-budget inputs; no visible accepted root from a prefix. |
| P2 — Atomic attachment and collection | Extend the transaction owner, Stream attachment directory, accepted output validation and DirectStorageGraph. Keep unrelated TXR1 lifetimes intact. | Commit/abort/lost decision replies yield exactly one original offset or no row; incomplete registration and forged rows reject; uncertain work survives collection; explicit expiry plus final read release permits cleanup while original receipts remain attributable. |
| P3 — Shared guarded reader | Typed Catalog/data-client operations, signed native read dispatch, retained-pin recovery, independent output buffers and bounded continuation. | Independent reader without producer credentials; source-inspect-only denial; raw generic-read bypass controls; revocation after buffering and on repeated/empty terminal reads; early close, uncertain pin acquisition, incomplete prefixes and cross-principal/cross-publication cursors. |
| P4 — Retained HTTP handoff | Adapter above HTTP/Exchange and the data client, durable hold/copy/attach/release phases and two-pass complete replay. No dispatch or scheduler. | Already sealed finite capture; restart/lost replies at every hold, pass, candidate, decision and release boundary; revoked source disclosure, expired original availability, closure races and zero replay network requests. |
| P5 — Combined qualification and public owners | Test-host component journey, installed public reader, unchanged SOURCE execution refusals, contracts/SDK migration and current capability documentation. | One committed-revision proof set combines a 4 MiB capture, exact hashes/bytes/offset, two independent readers, original recovery, pressure, retention and collection. Publish exact supported profile and remaining S3/S4 admission gates. |

P0 precedes persisted implementation. P1/P2 establish ownership before the public
reader; P4 composes those operations with the existing finite capture owner.
Every group includes its owning positive and negative tests. P5 is integration
evidence, not the first time storage, authorization or recovery is exercised.

### Lowered DATAFLOW implementation sequence

These are review units within M14, with mappings to the existing R packages.
Contract, implementation, negative admission cases, callers and public documentation
travel together. Every unit adds real SQL evidence; helper tests alone cannot
close it. R9 caller migration and R10 correspondence accompany every unit.

#### 1. Admit and publish lowered Queue DATAFLOW SQL — R0/R1/R9

Extend `ManagedSql` and `Session` preparation with a typed ordered-program
variant. Delegate body parsing/type checking to `ApplicationProgram` and native
binding to `ApplicationDeclaration`/`ApplicationBinding`; do not create a second
procedural grammar in the service. Keep `SqlScript`'s whole-body framing and source
locations, including nested blocks, strings, comments and failure handlers.

Extend `ManagedOperations`' frozen request and original-operation recovery to
publish through `ManagedApplication`. Preparation reads authorized metadata;
publication reserves ownership before bytes, binds dependency edges and initializes
control through the existing owner. Classify terminal refusals separately from
transport uncertainty. The same client token returns its original publication,
even after the SQL session disappears. Changing its content conflicts.

Add native cohosted SQL controls with exact expected definition/control and saved
role binding. Keep interactive transaction, PostgreSQL/MySQL and standalone
remote admission explicitly unsupported until their own adapter proofs land.
Existing finite controls and retained revisions remain regressions.

**Exit:** installed SQL can publish, authorize, inspect and retire a public-data
Queue program. CREATE, EXPLAIN and metadata reads perform zero acquisitions and
zero network effects. Denied dependencies, wrong role, name-kind collisions,
unsupported body features and changed-token retries reject through typed outcomes.
Lost publication/control replies and restart recover the original operation.

#### 2. Review and apply the same SQL through migrations — R0/R9

Extend `MigrationDataflow`'s Table-specific source/output evidence into a bounded
typed dependency plan. Existing resources bind exact definitions; resources
created earlier in the history bind producer step identities and their accepted
receipts. Extend the planning overlay only for native declaration owners actually
needed by the selected program: Queue, Stream, KV and the admitted Table/Document
profiles. All steps and unsupported dependencies are checked before admission.

Apply through the same statement/managed-operation owner as interactive SQL.
Retain complete CREATE bodies as single migration steps; instruction identities
remain internal to their immutable program. Freeze public settings/roles and
verify final definition/control postconditions without treating later invocation
progress as migration drift. Do not add a migration-only execution path.

**Exit:** a fresh SQL history declares input/state/output objects and the program,
then authorizes it. Repeated apply makes no new definitions or control changes.
Lost replies, competing apply, failed preparation and producer-definition drift
preserve original step identity and explicit resume. The same definition results
from ordinary SQL and migration execution. Source packages are absent at runtime.

#### 3. Activate the installed public-data program — R3/R8

Compose the existing `DatabaseRuntime.applicationStep`, `ApplicationRecovery`
and default public `ApplicationHost` into the installed SQL journey. Qualify
single-partition Queue acquisition and predicate routing first. Keep explicit
multi-partition refusal; do not consume only partition zero. Preserve saved empty
acquisitions, bounded retry timing and publication wakeups instead of creating a
new durable attempt per poll.

Exercise `ApplicationExecution.tick` and `ApplicationTransaction` through the
native owners, including Table/KV/Stream and the supported row Document profile
as separately admitted cases. Persist input and proposed successors before
dispatch; join the original transaction decision before adopting a checkpoint.
Supply multiple-block and failure-handler cases after the one-block journey.
An unresolved block cannot be treated as an abort or enter replacement work.

Qualify fairness between application recovery, finite managed Tables, ordinary
SQL and controls. Charge reusable scratch, detached proposals, retained records
and active tasks to explicit owners. M3's allocator coverage must be measured at
the actual integration boundary. Yield at bounded work units, preserve reserved
settlement/cleanup capacity, and join tasks before reusing host memory.

**Exit:** after client disconnect, SQL-submitted input produces exactly the
declared state and Stream outputs, with the original input ACK and checkpoint
in one decision. Process death at claim, input retention, prepare, commit and
finalization recovers the same invocation. Competing owners, stale leases,
revocation, suspend/retire, empty acquisition and allocation pressure cannot
publish a duplicate or partial outcome. A long invocation cannot starve controls.

#### 4. Expose independent progress and exact outcomes — R3/R9

Extend shared Catalog inspection with ordered-program definition, executor-role
attribution, desired control, host readiness, input identity, current instruction,
pending original transaction/effect and terminal disposition. Keep payloads and
protected environments out of ordinary metadata. Define a typed observation
whose empty, blocked, failed and uncertain states cannot be mistaken for success.

`SHOW DATAFLOW`, EXPLAIN and client/Board readers consume this same read operation.
An invocation outcome does not have a fabricated relational result revision.
Preserve finite `SHOW DATAFLOW ... REVISION` and its existing row reader; reject
that selector for a program unless a distinct outcome-selection contract is
explicitly added. No metadata read acquires input, advances progress or repairs
work. Recheck independent reader rights after buffering and at terminal delivery.

**Exit:** an independently authorized observer can explain a stalled invocation
and verify a completed one without executor/write privileges. Revoked, empty,
buffered and repeated reads fail closed. Board uses the signed read seam and
continues to perform zero mutation/settlement requests.

#### 5. Compose effects, protected responses and deadlines — R8/R9

Reuse `ApplicationEffect`, `ApplicationReadSet` and the physical
[`ApplicationEffectRuntime`](../../packages/zig/transit-serving-http/src/ApplicationEffectRuntime.zig).
Configure their host in the node/SQL deployment explicitly; do not enable all
program capabilities merely because the worker can be constructed. Share the
existing CONNECTION/SINK operations, exact secret references and native policy
checks. Preserve guard validation after connection establishment and before the
first request write.

First qualify a generic program with one explicitly declared sink against an
independent synthetic HTTP peer. Carry the same effect identity, frozen operands,
executor role and invocation deadline through lost admission/settlement replies.
Only live fresh admission permits a send. Replacement observes or records unknown;
it cannot turn missing response bytes into another attempt. Suspend/retire fences
future work while preserving actual in-flight outcome evidence.

Then compose protected request reservations, response intents and atomic handoff
with their [serving/browser owners](#p4--add-protected-ingress-sink-effects-and-response-handoff).
Bind exactly one response owner to the accepted handoff decision; disclose only
after commit and a current guard check. Socket loss and protected-body expiry
must preserve durable state/outcomes and bounded failure continuations. Enforce
whole-program deadlines across successive blocks; the earlier experimental
deadline proof is not a pass.

**Exit:** real lowered SQL selects the request, branch and effect operands.
Independent peer request counts, native receipts and response observations agree
under crash, denial, expiry and cancellation. No credentials appear in retained
public state, metadata or logs. The full application corpus remains gated on
ingress/publication/migration integration; a passing sink case does not close it.

#### 6. Qualify the lowered-SQL contract with M12 — R9/R10

Once M12 can emit the admitted program profile, run emitted SQL and an independently
reviewed canonical SQL fixture through the same service and compare definitions,
ordered instructions, guarded effects, refusal outcomes and native decisions.
Run with the source repository/compiler absent, then repeat after restart.
Source-only imports, build declarations and test directives must reject at runtime.

M12 extends `transitc test` with its own subject/clock/effect facilities; until those
exist, use real service and fault fixtures. Do not add fake passing workflow tests
to the delivered Table-only runner. Extend its independent source grammar and
lowering correspondence with each admitted language construct, while M14 owns
runtime transition replay. Generated expectations from the same compiler are
insufficient as the only oracle.

**Exit:** the admitted source construct and its SQL preserve exact identities,
guards, transaction boundaries and outcome uncertainty. The installed SQL journey
also works independently of source compilation. Broader browser adoption remains
with the downstream plan and its qualified deployment artifacts.

#### 7. Complete relational WAL activation and incremental state — R2/R3/R4

This track preserves the other executable DATAFLOW profile. Finish the
[finite fault/resource gate](#delivery-checklist)
without rebuilding delivered SOR1/CPR1/TXR1 ownership. Add bounded finite executor
continuations so large evaluations yield while retaining their exact source cut.
Do not claim a new batching gain without matched complete-successor measurements.

Extend `TableChangeReader` into a durable snapshot/history handoff: protect history
before backfill, save the original pin/cursor and commit offered complete-acceptance
coverage only with output/checkpoint. Notifications only wake discovery. Keep
`finite_recomputation`, `net_relation_changes` and `complete_ordered_changes`
distinct; true history loss blocks ordered capture. Archived logical coverage
can bridge WAL trim, but snapshot differences cannot recover `A -> B -> A`.

Add multiple sources only with paged definition/policy bindings and actual common
transaction decisions. Delayed participants must not expose half a commit; aborts
contribute no committed rows. Unrelated LSNs have no global maximum. Reuse M6's
finite Stream reader for its admitted composition, with explicit multi-source
consistency; a Stream offset is not a Table commit LSN or a consumer-group ACK.
Output chaining needs qualified acyclic dependency traversal and complete cuts.

Replace DFP1 result payloads and fixed-size delta arrangements through one planned
current-v1 `.tseg` cutover with native signed `@weight: i64` multiplicities.
Preserve DFR1's logical attribution, result ordering/coverage and current disclosure
guards; migrate all readers and reachable roots together. Stage durable arrangement
and result roots before the common output/checkpoint decision. Scratch spill is
disposable; checkpoint arrangements remain retained recovery state. M15 supplies
shared compaction improvements, while M14 must deliver a bounded usable baseline.

Start incremental filter/projection and admitted bag union, then join cross terms,
outer/semi/anti match counts, distinct and groups. Qualify against independent
finite evaluation at each completed basis, including five-state values,
collations and checked failure order. `[MAX_INT64, 1, -1]` cannot become a
successful SUM because its widened final total fits. Event-time windows require
persisted watermarks, lateness, retractions and finality before admission.

**Exit:** actual SQL, retained readers and restart prove complete-commit coverage,
independent finite/incremental agreement and bounded real segment/spill I/O.
Missing pages, exhaustion, quota failure and incomplete prefixes never complete
a revision. Unlimited retention remains the default; retirement and watermarks
do not authorize deletion.

#### 8. Close the remaining SQL and connector surface — R5/R6/R7/R8

Keep the milestone's full scope, with each feature admitted through the same
lowered SQL and typed owners rather than helper-only coverage:

| Review boundary | Required implementation and exit |
| --- | --- |
| Analytical plans | Production typed plan DAG, multi-way/non-equi/semi/anti/LATERAL joins and dependent-join unnesting; independent scalar-cardinality, NULL, multiplicity and error-order oracles. Constant IN/NOT IN can land independently through M16's shared owned predicates. |
| CTEs, sets, windows and aggregates | Bounded recursive CTEs, set/bag operations, ROWS/RANGE/GROUPS frames, QUALIFY and rich aggregates through the real parser/executor. Real sort/join/group/window spill and explicit exact/approximate semantics; no spill-counter substitute. |
| Historical and temporal SQL | `CHANGES` over retained complete intervals, composition of delivered `STREAM_SLICE`, application-time periods and knowledge-cut AS OF joins using M10 definitions. Qualify late corrections, ties, endpoints and unavailable history; SQL MERGE uses one original transaction and remains distinct from branch merge. |
| Functions | Immutable function/body/schema bindings, hygienic SQL macros and an explicitly admitted real Wasm binary/validation/runtime profile with fuel, memory and vector ownership. No ambient effects or Station mailbox dispatch for query UDFs. |
| SOURCE activation | Reuse delivered capture ownership/readers; add fenced original HTTP admission and durable fixed-delay scheduling before enabling SOURCE controls. The raw-body ingestion profile differs from application protected-JSON sinks; reuse transport mechanics without conflating their retention, dispatch or disclosure contracts. |
| Governed relational sinks | Bind output/checkpoint and a stable effect intent to one common decision, then dispatch under current connector authority. Ordered/net trigger semantics are explicit; retracting a relation cannot retract an HTTP request. |

These units can proceed when their specific contracts are ready. They do not block
Units 1–4's public-data program, and finishing that program does not complete M14.
Retain the milestone's interval-depth/state-book workload, temporal propagation,
larger-than-RAM and caller-migration obligations in the linked R packages.

### Downstream application integration units

P0–P6 coordinate the protected sign-in and publication journey across its named
owners. Compiler work is consumed from transitc through M12; serving uses M13
and policy uses M29. These units do not introduce another compiler, browser API
or execution authority in M14.

Each slice is independently reviewable. Contract definitions and rejection
controls precede persistent/runtime changes. Package ownership below is proposed
within existing boundaries, not a mandate to add a new package for every slice.

#### P0 — Freeze the consumer contract and conformance inventory

Owners: protocol, SQL, browser and application migration maintainers.

- [ ] Inventory every declaration, statement and helper in the three files with
  source locations, exact definitions, required privileges and budgets. Record
  current acceptance separately from runtime qualification.
- [ ] Resolve the decision table above in the owning contracts: DATAFLOW, MIGRATION,
  BROWSER, SOURCE, direct transactions, serving and effect/secret boundaries.
  Add neutral types before exposing text or host bindings. Preserve one current
  v1 definition; coordinate incompatible record, wire and generated-schema changes.
- [ ] Freeze the exact-input fixture and a synthetic configuration that never
  contains real secrets. Reconcile any accepted language changes with Platform
  before treating a revised fixture as the target.

Exit: reviewed semantics, explicit unsupported profiles and an executable test
inventory. A parser inventory is not an application pass.

#### P1 — Compile complete programs and build reviewable migration plans

Owners: Fuze lexer/parser, `transit-sql`, `transit-sql-protocol`,
`transit-sql-service` and `transit-sql-client`; depends on P0.

- [ ] Separate file, statement, compiled-program, nesting and execution budgets.
  Preserve finite-query limits while admitting bounded larger declarations
  through the owning protocol. Reject excess input before partial publication.
- [ ] Parse compound bodies structurally, preserving strings/comments, `END IF`,
  `CASE`, internal semicolons and exact source locations. Treat a whole CREATE
  DATAFLOW body as one installation step; its runtime steps use a separate
  stable identity space.
- [ ] Lower bindings, expressions, guards and control flow to shared typed plans.
  Validate protected-value flows, exact object dependencies and operator support;
  do not interpret SQL strings dynamically inside a worker.
- [ ] Extend staged planning to data objects, connections, sinks, programs and
  publications declared earlier in the history. Freeze public `SETTING` values,
  role identities and secret references into the reviewed plan. Apply/resume
  rejects changed bindings and follows accepted producer receipts.

Exit: the complete input can be parsed and a dependency/authority plan inspected
without effects. Apply remains explicitly unsupported for owners not yet wired.
Include malformed nested blocks, limit boundaries, missing bindings, wrong
types, attempted secret disclosure and forward/replaced dependency negatives.

#### P2 — Supply guarded data and canonical browser bindings

Owners: `transit-catalog`, `transit-storage`, Fuze data types and browser
administration; depends on P0 and typed declarations from P1.

- [ ] Add typed structured KV values and exact conditional revision operations;
  reuse the direct partition's bounded batches and original-operation recovery.
- [ ] Bind identity, binding, challenge and session objects to one browser authority.
  Implement declared Document policy observations and guards through a supported
  common decision boundary; do not quietly substitute a Table or a stale check.
- [ ] Enforce native schema/identity/transition constraints and current role rights.
  Support authoritative absent reads, revision conflicts and exact identity
  insertion/assertion under concurrency.

Exit: concurrent claims have one winner; conflicts publish no partial state;
same-definition restart preserves identity, sessions and revocation. Typed and
SQL access agree. Negative tests reject forged canonical records and bootstrap
bindings. Retained populations exceed resident caches without fixed user arrays.

#### P3 — Execute managed Queue programs and transactional continuations

Owners: managed computation service above the direct database APIs, shared
transaction and Queue owners; depends on P1/P2.

- [ ] Install immutable programs with separate publication, authorization and
  activation. Reuse the qualified Queue predicate/lease owner for route selection.
- [ ] Persist original input, definition, step, observations, transaction references,
  continuation and terminal disposition in bounded, paged native records.
  Event-driven wakeups are hints; retained discovery recovers missed wakeups.
- [ ] Commit mixed state/appends/receipts/checkpoints and exact lease settlement
  together. Recover the original transaction before choosing a new branch.
  Fence replaced workers and suspended/retired definitions at decision time.
- [ ] Execute typed refusals and bounded failure continuations without a client
  poller, private workflow ledger or Station actor admission for SQL/database work.

Exit: an installed generic Queue-to-state/Stream program recovers across every
decision boundary. Duplicate delivery, revocation, stale leases, changed
definitions, quota pressure and suspension cannot duplicate outputs or strand
accepted work without inspectable progress. Existing finite dataflows still pass.

#### P4 — Add protected ingress, sink effects and response handoff

Owners: `transit-serving-http`, shared effect owners, secret resolution and
program runtime; depends on P2/P3 and P0's capability contract.

- [ ] Implement inbound HTTP source publication over native listener placement,
  exact Host/Origin/proxy checks and bounded admission. Keep outbound SOURCE
  ingestion a distinct typed mode. Do not expose backing SQL rights to callers.
- [ ] Implement protected request/credential values, restricted transformations and
  authenticated handoff. Persist only allowed references/commitments; wipe
  transient buffers on release. Define crash and deadline outcomes explicitly.
- [ ] Publish and authorize sinks separately. Bind dispatch to the original effect,
  current secret/policy and remaining deadline. Reuse native HTTP/TLS machinery;
  replay cannot send or resolve missing protected outcomes into a new attempt.
- [ ] Implement post-commit response intents, fixed redirects, cookie operations,
  guarded disclosure and failure mapping through the existing browser wire owner.

Exit: independent peers observe at most one token dispatch per original claim,
including lost dispatch/response evidence. Unknown stays unresolved; no secret
appears through ordinary rows, diagnostics or captures. Policy rotation,
capability theft/loss, duplicate credentials and late responses fail closed.

#### P5 — Install browser publications and complete lifecycle inspection

Owners: catalog/browser publication, SQL service, shared client and migration
runner; depends on P1/P2, with final application readiness depending on P3/P4.

- [ ] Lower CREATE/AUTHORIZE/ACTIVATE PUBLICATION to existing typed projection
  preparation and conditional publication. Bind source definitions, audience,
  publisher role, routes and budgets; publication creates no grants.
- [ ] Supply explicit SQL lifecycle/inspection for source, sink and program owners,
  and a read-only view of definitions, dependencies, desired controls, current
  activation, original work, blocked/refused/unresolved outcomes and completion.
  Reuse public read operations for Board; add no hidden mutation authority.
- [ ] Extend migration owner receipts, resume and verify for these declarations and
  controls. Check final definitions/settings/control drift across versions.
  Keep migration completion, active consumers and a completed user request distinct.
- [ ] Gate ingress on ready dependencies, with consumers installed first as the
  consumer source requests. Test interrupted activation without admitting work
  into an unserviceable program.

Exit: all three files apply and verify on fresh state; lost migration replies
resume original work. Public snapshots/watches preserve complete cuts, lossless
values, current rights and no rescans for unchanged watermarks.

#### P6 — Qualify the complete journey and cut over consumers

Owners: runtime/interface tests, release/distribution and Platform adoption;
depends on P1–P5.

- [ ] Run the actual three-file program through real listeners against an
  independent synthetic GitHub peer. Verify behavior by changing a declared
  policy/program in a later migration and observing the changed behavior and
  old-work attribution; a fixed-handler wrapper cannot satisfy this test.
- [ ] Retain existing browser provider/transport regression coverage. GitHub is this
  plan's first declared provider; Google/Facebook declared programs are follow-up
  work, not an excuse to remove currently supported native behavior.
- [ ] Replace fixed GitHub orchestration at the coordinated cutover. Migrate affected
  typed admin, fixtures, examples and consumers together; no legacy decoding
  fallback or second route/state owner. Incompatible histories reject and retain
  their matching recovery artifacts; no automatic reset or assumed importer.
- [ ] Publish the exact supported interfaces, limitations and evidence. Qualify the
  matching promoted runtime/admin/client artifacts, then hand Platform the
  revision, definition, digest, commands and proof record.
- [ ] Platform removes replaced provider/publication construction from `operate.py`,
  supplies only required placement/settings/secrets/role bootstrap, repins and
  reruns its independent tests. Production consent, cloud routing and retained
  production transition remain separately reviewed deployment work.

Exit: Platform's application executes from its reviewed migration history on the
qualified artifact. A merged PR, local compiler pass or finite projection alone
does not close the tracking issue.

## Acceptance checklist

- [ ] Execute the milestone-specific caller or experiment criteria below; retain
  failures, incomplete outcomes and the limits of each profile.
- [ ] Verify the required dependency, authorization, recovery and resource boundaries
  through their owning checks before declaring the profile complete.
- [ ] Link executed results, update the public owners, and review every delivery
  and acceptance item before changing the milestone and index to Completed.

### Prerequisites and completion

The later [reactive context milestone](34-reactive-context-and-agent-activation.md)
uses this scheduling and completed-result evidence for business conditions,
durable application interests and MCP subscriptions/tasks. This owner supplies
computation progress; a changed source or delivered notification alone cannot
establish that an agent ran or a business action completed.

Historical operations consume [catalog contracts](10-standards-and-catalogs.md).
Branch merge and SQL `MERGE` remain distinct. Fuze owns relational and incremental
vector computation; Station and application owners coordinate stateful workflows
and external effects above a generic kernel.

Require independent finite/maintained equivalence at completed source bases,
current grants, lost responses, interrupted publication, retained-history and
snapshot-to-tail handoff, bounded NVMe spill and larger-than-RAM workloads. Test
`A -> B -> A`, insert/delete within one flush, schema changes and compaction
without a logical mutation for every admitted consumer profile. Include
multi-object transactions with delayed participant records and aborted work;
completed maintenance must consume the selected committed cut without omissions
or partial publication. Qualify
actual callers for each exposed slice.

The acceptance journey declares a derived relation, observes its first complete
result, ingests streaming source changes over `TransitLog`, evolves the schema,
inspects catch-up or blocking, replaces the service and recovers the same
accepted work. Exercise pause, revocation and retirement without reporting a
partial successor as a complete result. Measure freshness lag and control
latency under load separately from correctness.

### Acceptance matrix and verification schedule

| # | Acceptance scenario | Exercised packages | Required observable evidence |
| --- | --- | --- | --- |
| 1 | **Complete analytical SQL & universal `D-Join` unnesting** | `P1`, `P2` | Multi-way joins ($>2$ tables), correlated `EXISTS`/`NOT EXISTS`/scalar/`LATERAL` subqueries unnested via `D-Join`, window functions (`ROWS`/`RANGE`/`GROUPS`, `LAG`/`LEAD`/`RANK`, `QUALIFY`), recursive CTEs with cycle detection, set operations, rich aggregates (`STDDEV`, `PERCENTILE_CONT`, `ARRAY_AGG`, `STRING_AGG`) and SIMD perfect-hash `IN (...)` return exact 5-state results and pass `EXPLAIN` plan checks |
| 2 | **Bounded Tier 2 NVMe spill under memory pressure** | `P2`, `P5` | Larger-than-RAM external sort, hash join, window partition, group-by and Z-set arrangement workloads complete within their `MeteredAllocator` ceiling by spilling checksummed runs to Tier 2 NVMe and cleaning up scratch files on completion or cancellation |
| 3 | **Deterministic SQL macro & sandboxed Wasm vectorized UDFs** | `P3` | SQL macros inline into `Fuze` plans; vectorized Wasm UDFs execute directly over `Batch` slices without actor-mailbox hops; ambient imports are rejected at `CREATE FUNCTION`; fuel/memory traps surface deterministic errors or 5-state `type_error` cells |
| 4 | **Bitemporal `FOR SYSTEM_TIME AS OF` + `PERIOD FOR valid_time` + streaming `AS OF JOIN`** | `P4` | Point-in-time query combining `FOR SYSTEM_TIME AS OF <ManifestCut>` with `PERIOD FOR valid_time` (`RANGE<TIMESTAMPTZ>`) and streaming $O(N + M)$ `AS OF JOIN` matches the exact row valid in the domain and known at the decision cut, isolating earlier cuts from later backfill corrections |
| 5 | **Side-effect-free `CHANGES(...)` and `STREAM_SLICE(...)` TVFs & SQL `MERGE INTO`** | `P4` | `SELECT * FROM CHANGES(table, ...)` emits committed deltas with transaction/LSN/manifest provenance; `SELECT * FROM STREAM_SLICE(stream, ...)` joins historical stream ranges without mutating consumer-group offsets; `MERGE INTO` commits atomically and rejects duplicate source matches |
| 6 | **Incremental DBSP Z-set equivalence with finite recomputation oracle (`A3`)** | `P5`, `P9` | Streaming `+row`/`-row` updates including `A -> B -> A` oscillations, insert/delete within one flush, 5-state `null`/`missing`/`type_error`/`conflict` cells and checked-arithmetic overflows produce identical materialized results via `FuzeDelta` and finite recomputation |
| 7 | **Multi-object transaction-cut alignment** | `P6` | A dataflow joining tables $T_1$ and $T_2$ updated in a single M5 multi-Table transaction with delayed participant WAL records or aborted work never publishes a half-committed state and advances atomically to the committed `Transaction.Cut` (`0x54584331`) |
| 8 | **Five-state lifecycle (`Published`, `Authorized`, `Active`, `Suspended`, `Retired`) & DDL controls** | `P0`, `P6`, `P8` | `CREATE` publishes without running; `AUTHORIZE` + `ACTIVATE` starts fenced `TWAL1` scheduling; `SUSPEND` pauses ingestion and sink effects while serving the last completed revision with frozen watermarks; `RESUME` catches up; `REFRESH` recomputes boundedly; `RETIRE` permanently closes scheduling while preserving receipts |
| 9 | **Snapshot-to-live handoff (`T5`) & compacted-history failure protection** | `P6`, `P9` | Initial activation and `RESUME WITH (on_resume = 'recompute_snapshot')` hand off from `ManifestCut` $C_0$ to `TWAL1` `lsn > C_0` without gaps or duplicates; if `TWAL1` history is compacted while `Suspended`, `RESUME WITH (on_resume = 'replay_history')` fails explicitly with `error.DataflowHistoryExpired` and `BlockedReason.history_expired` |
| 10 | **Upstream schema evolution (`ALTER TABLE`) & service crash/lease recovery** | `P6`, `P9` | Compatible Class A `ALTER TABLE` (`RENAME`/`ADD COLUMN`) projects seamlessly into active dataflows; incompatible DDL or Class B phased rewrite records `BlockedReason` while preserving the last completed revision; killing and replacing the node fences the old `_lease_epoch` and recovers accepted work without loss or duplicate publication |
| 11 | **Governed `CONNECTION` / `SOURCE` / `SINK` & atomic outbox effect bindings** | `P7` | `DROP CONNECTION`/`SINK RESTRICT` blocks while referenced; active sink dataflows commit watermark + outbox intent atomically; compile/`EXPLAIN`/read/replay never dispatch; `policy_epoch` revocation fences both dataflow execution and connector outbox claims |
| 12 | **End-to-end acceptance journey & separation of freshness lag from correctness** | `P6`, `P7`, `P8`, `P9` | Declare derived relation $\to$ observe first complete result $\to$ stream `TWAL1` changes $\to$ evolve schema $\to$ inspect catch-up/blocking via SQL/SDK/Board $\to$ suspend/resume $\to$ replace service $\to$ revoke and retire, measuring freshness lag and control latency separately from correctness |

### Verification and completion gates

Register source-specific compiler, lifecycle, capture-reader, HTTP-poll and
installed-source cases with the existing runner inventories. These are new
required tests, not claims that tasks already exist. Use independent HTTP fixtures
and a controllable clock for deterministic correctness; a manual USGS observation
is optional interoperability evidence and cannot replace those tests.

| Gate | Required negative and recovery controls |
| --- | --- |
| Definition and binding | Omitted INTO, old capture option, unsupported connector/method, duplicate options, invalid duration/overflow, wrong kind/scope/schema, changed definitions, rename/recreate and absent executor configuration reject without dispatch. |
| Permissions | Deny source publication/control, destination append, secret use, dispatch and raw-body reads independently; revoke between preparation/send/publication/disclosure. A name, row reference or old lease grants nothing. |
| Capture coverage | Complete 200, 204/empty and non-2xx; truncated framing, wrong counts/digest, missing terminal, bad TLS, oversized body and capture-store failure. Partial or unknown outcomes never masquerade as complete rows. |
| Original identity | Crash after schedule commit, attempt registration, remote response, chunk seal, candidate attachment, output commit and before Queue settlement/hold release. Verify original poll/attempt/offset and exact row counts. No automatic network retry. |
| Lifecycle and time | Duplicate ACTIVATE, timer/lease races, suspend before send/during capture/at publication, retire while uncertain, repeated resume, clock rollback, missed intervals and destination full. Accepted work is retained; closure is authoritative. |
| Retention and bounds | More sources/polls/chunks than resident cache, paged recovery fairness, body byte boundaries including overhead, unlimited retention, explicit expiry with retained readers, orphan staging and collection after authoritative abort. No steady-state per-chunk heap churn. |
| Callers and inspection | Separate reader identity, empty/multi-batch/repeated terminal results, denial after buffering, lost command response and disconnected session. Explain/read/replay produce zero external requests; active polling outlives the console. |

For implementation PRs, run the repository baselines plus contracts/generated
bindings, SQL grammar/diagnostics and affected Catalog/storage/transaction/
connector/caller tests. SQL service and startup changes also require the pinned
console-latency and server-SQL-types gates; wire changes require their registered
interface checks. Run affected committed-HEAD clean lanes using the
[runner inventory](../../tests/runner/README.md), and record exact commands,
revision, configuration and outcomes in the qualification owner. Planned tests,
installation and skipped checks are not passes.

For this planning change, run the shared documentation source-link/fence check
and diff whitespace check. Before opening or updating a PR, also run all three
[repository baseline gates](../../AGENTS.md#required-checks-before-opening-or-updating-a-pr).
Keep capability labels and current public behavior unchanged until execution is
proved. The source slice completes when S0–S6 establish the installed journey and
all gates above; general R8 and #398 remain open for their other workloads.

### Validation, handoff and completion

For the implementation, run repository fast and handbook gates, contract/schema
generation checks, affected protocol/Catalog/SQL/service/data-client package
checks, grammar/diagnostic checks and registered native caller/recovery proofs.
SQL service/startup integration additionally requires `console-latency-gate`
in the pinned `ci-experience` shell and `server-sql-types`. Run committed-HEAD
clean `core` and affected caller/SDK lanes selected from the
[runner inventory](../../tests/runner/README.md); public host/ABI cutovers include
dependent binding consumers. Preserve explicit adapter rejection tests without
claiming those adapters now execute SOURCE. Record commands, revision, budgets,
raw evidence and terminal results in the qualification owner.

The registered `source-declarations` installed journey and Catalog publication,
fault, growth and collection controls pass at the integrated revision in the
[combined qualification](../history/qualification/catalog.md#owned-source-capture-storage-and-readers--2026-11-07). This closes C6 for the scoped
declaration/inspection behavior; M12 remains `In Progress`, and #398 remains open
for the remaining workload.

After C1–C6, S2 implements owned paged captures and Stream-scoped disclosure;
S3 implements the fenced original HTTP attempt and retained handoff. S4 joins
those owners through the mixed transaction boundary before activation is exposed.
G3 can then select and validate a complete GeoJSON capture for atomic current-Table
replacement; G4–G7 retain their own composition, reviewed-policy, delivery and
installed-workload gates. No closure of those gaps follows from declaration
publication alone.

### Acceptance matrix and validation

Use independently constructed binary bodies with known hashes: empty, one byte,
64 KiB minus/at/plus one, multiple manifest pages, exactly 4,194,304 bytes, and one
byte over the configured budget. Split HTTP records across capture chunks and
body chunks across storage boundaries. Cover complete 200/204/4xx/5xx responses,
missing final coverage, truncated/extra bytes, wrong lengths/digests and unsupported
framing. Failure cannot become an empty observation or overwrite a previous one.

Run a real process-death schedule around reservation, readiness, sealing, common
decision and hold release in addition to deterministic lost-reply injection.
For each boundary verify original identities, exact bytes/offset, retained roots
and cleanup, not only final row counts. Label process death, disk reopen and
injected I/O faults separately; none establishes physical power-loss durability.

Create more captures, chunks, receipts and readers than the configured caches.
Measure peak capture working memory separately from storage caches and transport
buffers, charge every active owner across accounts, and refuse before exceeding
the declared limits. Use reusable chunk buffers and bounded scratch, with
counting-allocator controls for the steady-state storage loop. No allocation may
scale with the full body or retained history. Exhaust data admission and prove
inspection, original decision recovery and closure still have reserved capacity.

`just test::source-capture` now runs the importer components and real process-death
oracle in the `interfaces-connectors` lane. `test::local-catalog` includes the
signed native capture reader, and `test::source-declarations` preserves the
installed declaration-only journey with zero HTTP requests and zero capture rows.
Run focused storage/Catalog/HTTP/caller proofs, then affected committed-HEAD clean
`core`, `storage-query`, `interfaces-sql`, `interfaces-connectors`,
`installation-ui` and dependent SDK lanes according to the final changed surface. Extend model checks when ownership
or decision transitions change. SQL service/startup changes require the pinned
console latency and server SQL type gates; adapter changes require their owning
wire checks. Generated browser contracts require Board and affected browser
proofs. Preserve the existing budgets and rejection/recovery cases.

Before opening or updating the implementation PR, run all repository baseline
gates and `just check contracts`; record exact commands, revisions, terminal
outcomes and limits in the qualification owner. Promote delivered behavior into
SOURCE_V1, the direct contract, Stream/retention references and component/client
guides. Keep future scheduling and M17's Document-backed exchange cutover in their
owners; this raw-body representation does not complete either.

P0–P5 now qualify the bounded storage/read seam, with exact executed gates and
limits in the [combined qualification](../history/qualification/catalog.md#owned-source-capture-storage-and-readers--2026-11-07).
S3 must supply fenced original-attempt admission, and S4 must join schedule,
progress and output through the common decision before activation is exposed.
This completion does not close G2 or make the earthquake script run.

### Lowered DATAFLOW verification gates

| Boundary | Required real-path cases | Forbidden result |
| --- | --- | --- |
| SQL and migration admission | Whole compound bodies, exact types/resources, role/settings drift, malformed/oversized programs, source-only constructs and both computation kinds | Partial publication, parser fallback, execution from CREATE/EXPLAIN or changed-content token reuse |
| Original invocation | Lost claim/input/proposal/decision replies; process death before/after each native boundary; multiple blocks and failure handlers | New input/effect identity, double ACK, duplicated output, adopted uncommitted continuation or failure before original settlement |
| Control and policy | Competing activation, stale service/invocation fences, cancel-before-CAS race, revoked dependency, suspend/retire and host unavailability | Resurrected definition, substituted executor role, unauthorized publication or cancelled original forgotten during cleanup |
| Effects and responses | Independent HTTP peer, lost send/outcome evidence, secret rotation, response expiry, handoff race, deadline across blocks and joined cancellation | Replay send, unknown relabeled as refusal/success, secret disclosure, duplicate response owner or socket loss treated as rollback |
| History and delta execution | Concurrent backfill, archive/trim, true gaps, no-ops, oscillations, empty results, delayed/aborted participants and compaction without mutation | Skipped committed input, fabricated common frontier, half-transaction result or finite prefix called complete |
| Resource and collection | Durable populations beyond resident slots, bounded active work, real spill, allocation/I/O failures, collection with pending/retained roots and cold restart | Unbounded resident backlog, starvation of controls, missing accepted bytes recreated, or quota pressure used as expiry consent |
| Independent readers | Metadata and finite rows through shared clients; denied buffered/empty/terminal reads; source-free installed execution | Inspection mutates work, authorization inferred from ownership, or command acceptance presented as application completion |

Extend the current test owners rather than inventing successful placeholder
commands. Existing starting points include `test-application-programs`, the
signed native application cases, `tests/interfaces/installation/server_managed_tables.py`,
the migration/fault suites, source declaration/capture tasks and Board computation
inspection. Add installed lowered-Queue SQL cases to the appropriate owners and
register their actual tasks in `tests/runner/suite.json` before treating them as
gates. Existing `managed-tables` tests do not already prove ordered program SQL.

For every PR, including this plan, run the repository baseline:

```sh
nix develop --command just check fast
nix develop .#docs --command just transit-docs::install
nix develop .#docs --command just transit-docs::check
```

For implementation units, select affected package, protocol, SQL and installed
checks from the [task inventory](../../tasks/README.md), including:

```sh
nix develop --command just check contracts
nix develop --command just test::managed-tables
nix develop --command just test::source-declarations
nix develop --command just test::source-capture
nix develop .#ci-experience --command just test console-latency-gate
nix develop --command just test server-sql-types
```

Run source/capture tasks when those boundaries change; retain finite managed
regressions for shared DATAFLOW changes. Browser/contracts changes also require
`just transit-board::check` and affected browser proofs. SQL types or wire adapter
changes require the complete [SQL interface validation loop](../../tasks/README.md#sql-interface-validation),
including `just test sql-wire-contracts` and `just test sql-wire-types`.
Before pushing implementation/test-infrastructure changes, run affected
`just ci clean --lane NAME` checks against committed HEAD, with dependent lanes
for shared authority/contracts. Documentation-only work adds no runtime suite.
Final integrated qualification must use one committed revision; installation,
task listings, skipped runs and unions of older passes are not that gate.

Develop T8 lifecycle/DDL and T5 history-handoff correspondence with the owning
reducers; add A3 incremental equivalence as operators land. Reuse the existing
model/trace harness and independent fixtures. Negative controls must expose a
removed fence, early checkpoint or unauthorized dispatch. M12's selected lowering
proofs and M24's wider models cannot substitute for installed behavior.

Measure invocation-to-verified-outcome and source-acceptance-to-complete-revision
latency separately from HTTP response/notification latency. Record backlog,
catch-up, foreground/control latency, recovery work, allocations after warmup,
peak owned memory, spill bytes and retained amplification. Set regression budgets
from matched complete runs before optimization, preserving failures and unknown
metrics. Keep performance windows separate from heavy builds and proofs.

Units 1–4 complete the first lowered Queue DATAFLOW SQL slice only when its
installed publication-to-outcome journey and faults pass. Units 5–6 establish the
admitted effect/response and source-emission handoffs with their adjacent owners.
Units 7–8 and the existing R0–R10 acceptance obligations remain necessary for full
M14 completion. Promote supported semantics and limits to the query/application,
SQL, caller and storage owners as code lands; record executed evidence in
qualification history and update milestone status only when its full gates pass.

### Acceptance and verification

| Boundary | Required executable evidence |
| --- | --- |
| Installation | Exact files and bindings; no planning I/O; complete block parsing; ordered staged dependencies; changed checksum/target/settings refusal; interrupted apply/resume/verify with original receipts |
| Application behavior | Login → one-use challenge → callback claim → two effects → stable identity/session → session read/logout; provider paging; surface snapshot/watch; declared policy/program change alters behavior |
| Atomicity and recovery | Crash/lost replies around claim, enqueue, ACK, handoff, effect dispatch, final state transaction and response; one outcome per original identity, no partial publication and no failure handler overwriting success |
| Authority | Concurrent/cross-browser/expired callbacks; wrong Host/Origin/proxy; duplicate state/code/cookies; unbound sign-in without grants; forbidden bootstrap binding; current secret/provider/session/binding/native-grant revocation at dispatch and buffered disclosure |
| Protected material | No token/code/cookie/PKCE leak through SQL, captures, logs, receipts or errors; cross-purpose/cross-owner handle redemption denied; restart loss retains unresolved original work |
| Publication | Supplied invalid session rejected even on public reads; complete empty/multi-page results; exact definitions; source replacement/withdrawal; wide values; idle revocation; slow watchers and unchanged-watermark scan counts |
| Resources and evolution | Bounded active work, compilation, memory and control capacity with durable history larger than cache; lease loss and shutdown; explicit retention; old-definition rejection and same-definition restart |

During implementation use existing task owners in
[the suite inventory](../../tests/runner/suite.json): `migrate-lifecycle`,
`managed-tables`, `source-declarations`, `declarative-browser`,
`direct-state-transaction`, `direct-mixed-transaction`, `sql-log-declarations`
and `sql-transactions`, plus the affected parser/package checks. Add the missing
program, capability and crash schedules to their owning suites; task names above
do not imply those new cases already exist.

Before each implementation PR, run the repository's required fast and handbook
gates. Contract changes additionally require `just check contracts` and dependent
callers; SQL/server/startup changes require `console-latency-gate` in the pinned
`ci-experience` shell and `server-sql-types`. Changed wire/scalar adapters require
the SQL interface loop. Run affected committed-HEAD clean lanes (including the
owning storage/query, interface, connector and caller lanes) before pushing.
Board/browser changes require their checks/proofs. Record exact commands,
revision, bounds and outcomes; a missing or skipped proof is not a pass.

Initial planning validation: `nix develop --command python3 -B tests/runner/docs.py`
passed (11,888 local links across 737 files); whitespace checks passed. Runtime
suites and the pre-PR fast/handbook gates were not run for this local planning
deliverable. Implementation validation is recorded separately; the final PR must
still qualify the complete changes against committed HEAD.

## Delivered scope and evidence

### Owned progress implementation slice — 2026-11-03

This R1b increment adds Catalog-owned `CPR1` replacement work records and
moves managed `progressWork` to the shared signed `client_progress.advance`
operation. Each original token has one durable candidate slot. Reservation
precedes byte creation; readiness replaces the current record, and exact retries
never recreate missing accepted bytes. Current/candidate payloads share the
work token's 64 KiB reservation. Collection marks both at its accepted cut and
can reclaim superseded progress without loading obsolete payloads during catalog
recovery. The current-v1 cutover makes the candidate slot mandatory, including
explicit null, and migrates generated callers and signing fixtures together.

PR #361 delivered replacement-record closure. The original-staging slice below
replaces its retained generic `DFD1`/initial `DFW1` admission path with explicit
pre-head ownership and closure; it preserves the CPR1 replacement contract.
The combined installed fault/resource matrix, fair executor yielding, complete
history consumers and R5 analytical execution remain separate gates. Current
semantics and limits are in the [managed computation contract](../../contracts/DATAFLOW_V1.md).

### Original staging and closure implementation slice — 2026-11-03

This R1b increment wraps initial DFD1/DFW1 payloads in Catalog-owned `SOR1`
records. The existing paged client-token owner reserves identity, commitment and
quota before bytes exist. A managed declaration becomes permanently retained
before initialization can publish references. Work staging precedes its pending
head: the owner reserves the exact KV attachment identity, records the intent,
and executes it under the Catalog's exclusive lock. Ordinary KV routes reject
that reserved identity, including after closure.

Explicit closure releases unreferenced staging or terminal originals while
keeping their compact token, operation commitment, attachment fence and terminal
CPR1. A missing attachment receipt can close only under the serialized owner;
an accepted attachment must first reach terminal progress. Recovery resumes the
saved work after a control change, then fences an impossible attachment and
advances past its closed attempt. Collection follows latest open SOR1 roots and
preserves creation epochs and grace. It never collects generic `direct-records/`.

Published/retained declarations, completed revisions and permanent identity/quota
charges remain retained. Conservatively retaining a declaration before
initialization can retain an incomplete publication too; this slice provides no
retirement expiry or automatic timeout cleanup. The [qualification record](../history/qualification/query.md#owned-original-staging-and-closure--2026-11-03)
separates executed owner/installed cases from the remaining combined R3a
process-death, growth, fairness and measured-resource gates. M6/M7 extensions and
M11 indexing remain independent feature gates; they are not assumed to be landed.

### Installed Table implementation slice — 2026-11-01

Merged PR #318 delivers the installed finite Table lifecycle across R0–R3. It
replaces the capability ledger's lifecycle-helper claim with the actual
cohosted native SQL and typed profile: publication, authorization, activation,
suspension, resume, refresh, retirement, metadata-only EXPLAIN and observed state.
Paged catalog tokens and a named direct KV hold definitions, original work,
control epochs and completion checkpoints. The existing serializable Table/KV
transaction pins the source cut and commits output plus checkpoint together.
Publication generations wake a service-owned reconciler; startup scans durable
work and settled computations park. No Station turn owns this path.

The [public profile](../handbook/reference/queries.md#managed-table-computations)
and [DATAFLOW_V1 contract](../../contracts/DATAFLOW_V1.md) own its current limits:
one ordinary Table source, one existing schema-matched output, the finite
projection/filter/grouped COUNT/SUM compiler, and one local connection/namespace.
Output chaining and multiple managed writers reject. The output remains an
ordinary Table; service-only write grants are needed for exclusive managed writes.
Source definition replacement blocks and requires a new declaration. PostgreSQL,
MySQL and standalone remote gateways reject these declarations.

PR #318 alone does **not** close every R1/R2/R3 exit gate below. It does not add
ordered/net change consumers, snapshot-to-tail history handoff, historical output
retention (subsequently delivered by PR #324), collectible abandoned immutable
request records, the full crash-point matrix or a growth proof beyond the former
helper capacities. Apart from delivered retention, those remain explicit
follow-up gates, alongside T5/T8 implementation correspondence. The
finite consumer recomputes at a retained common cut and may coalesce intervening
source changes. Incremental algebra and later SQL/connector packages remain
separate work.

Executable acceptance owners are
[`managed_table.zig`](../../tests/catalog/tables/managed_table.zig) and
[`server_managed_tables.py`](../../tests/interfaces/installation/server_managed_tables.py),
registered as `just test::managed-tables`. Their assertions cover exact output
rows, process replacement with a prepared head barrier, original decisions, control
races, dependency-cycle and budget refusal, empty successors, restart while
suspended and idle parking. The
[executed record](../history/qualification/query.md#managed-finite-table-lifecycle--2026-11-01)
also records constraint and ordered SUM failures preserving the old output.
Its evidence belongs to its named revisions, not automatically to this plan's
newer base. Full crash, growth, installed revocation and T5/T8 correspondence
remain open. The later retained-revision record includes a complete
pre-M6-integration installation lane passing the previously failing TLS case;
it neither explains that earlier failure nor qualifies this combined source.
Use the source-specific recovery failures and rerun requirements in the
[current qualification baseline](#delivered-scope-and-evidence) below.

### Retained completed Table revisions — 2026-11-01

Merged PR #324 delivers R0/R1a: `DFR1` manifests published with the original
output/checkpoint transaction. Each manifest retains its exact declaration,
source/output definitions, common cut, output schema and immutable result pages.
`ManagedRevision` consumes one fixed revision with explicit row/byte bounds,
caller-owned rows and current source/output/control read checks. The catalog
enforces those reads on raw manifest/page requests too. SQL exposes
`SHOW DATAFLOW name REVISION number` metadata through the existing statement
result lifecycle. Output edits and retirement do not rewrite saved results.

This is the first review unit below, not completion of R0 or R1 as a whole.
The current-v1 cutover replaces the old checkpoint-only revision value and
migrates schemas, signatures and binding resources together. Existing
ordinary `DirectRecord.Reference` roots retain indefinitely outside collection
authority. PR #328 subsequently adds transaction-owned `TXR1` result
pages/manifests: paged registration precedes creation, commit refuses unfinished
registration, and frozen owners cannot create or resurrect bytes. The storage
graph preserves uncertain and committed candidates and releases aborted payloads
only after authoritative transaction cleanup. The later SOR1 slice above adds
explicit original-work closure while preserving retained declarations and
permanent ownership metadata. The full combined collection/crash matrix remains
R3a work.
Historical SQL row fetching, history consumers, multi-source
execution, the full fault/growth matrix and T5/T8 correspondence remain open.
The [qualification record](../history/qualification/query.md#retained-managed-table-revisions--2026-11-01)
records executed checks and their source-specific limits.

### Integrated progress since the previous plan

| Merged increment | Reuse now | Remaining acceptance |
| --- | --- | --- |
| [#328](https://github.com/spoke-sh/transit/pull/328), transaction-owned candidates | `DirectTransactionRecord` registers `TXR1` pages/manifests before creation, requires readiness before commit and fences frozen owners. Real collection preserves active/committed roots and reclaims closed abort payloads | SOR1 now owns original declaration/work staging alongside CPR1 replacement progress. Preserve those owners and finish the combined installed crash/resource matrix; do not implement candidate ownership again |
| [#339](https://github.com/spoke-sh/transit/pull/339) / [#340](https://github.com/spoke-sh/transit/pull/340), computation inspection | Catalog `ManagedInspection`, shared `ManagedTableRecords`, SQL SHOW and Board use independent current read grants for exact current/retained metadata | Extend this owner for source vectors, history coverage and budgets. Board metadata inspection does not read result pages, acquire pins or execute controls; general SDK and historical SQL row adapters remain open |
| [#348](https://github.com/spoke-sh/transit/pull/348), diagnostic instrumentation | Fixed-cardinality counters separate managed phases, record reservations/readiness and observed returns | Preserve failed campaigns and missing allocation/physical-I/O observations. Counters neither establish durable acceptance nor qualify successor latency |
| [#356](https://github.com/spoke-sh/transit/pull/356), current-cut capture and managed batching | `ManagedTable` packs up to 64 rows and 128 KiB of encoded rows into a `DFP1` page, stages one INSERT per page, and retains the original transaction. `ManagedRevision` validates page sequence/ordinals and current disclosure | Qualify row and byte boundaries, exact retries, full envelopes/quotas, collection and foreground interference. The old one-row-per-page cost model is historical. M8's broader batching/performance objectives are not closed by the code change |
| [#359](https://github.com/spoke-sh/transit/pull/359), SQL/session/storage repairs | Original-work admission wakeups, pending outcome handling, cached Table owner routing and bounded collector batching are on the base | Re-run their affected managed, retained-read and collection schedules at the implementation revision. A merged repair does not resolve every earlier timeout or qualify this combined base |

The shared definition at this base is
`1a81487b17b998cf1e5c89eaf621d7c97cbecb389f13fedfc3c0691125beb141`
([owner](../../packages/zig/transit-protocol/src/Growth.zig)). It incorporates
ordered Documents, immutable forks, current-cut capture and multi-row pages.
Use fresh fixtures for this definition; preserve failed older installations with
their matching builds. No old DFP1 decoder or inferred compatibility is part of
this plan.

### Source assessment at the plan baseline

| Boundary | Present at the plan baseline | Work identified by the plan |
| --- | --- | --- |
| Installed managed Tables | [`ManagedTable`](../../packages/zig/transit-query-direct/src/ManagedTable.zig), [`ManagedRevision`](../../packages/zig/transit-query-direct/src/ManagedRevision.zig), [`DatabaseRuntime`](../../packages/zig/transit-sql/src/DatabaseRuntime.zig), [`ManagedSql`](../../packages/zig/transit-sql/src/ManagedSql.zig) and [`ManagedOperations`](../../packages/zig/transit-sql-service/src/ManagedOperations.zig) implement durable declarations, original work, control fencing, atomic output/checkpoint/immutable revision publication, batched pages/statements, bounded retained reads and publication-driven recovery | Complete declaration/work-record cleanup, historical SQL row consumption, full recovery/resource qualification and history-driven consumers. Preserve the DFR1 manifest, original batched work and raw-record disclosure guards |
| Saved-record lifetime | [`DirectTransactionRecord`](../../packages/zig/transit-catalog/src/DirectTransactionRecord.zig) and [`DirectStorageGraph`](../../packages/zig/transit-catalog/src/DirectStorageGraph.zig) own candidate registration/readiness and abort payload collection. Generic [`DirectRecord`](../../packages/zig/transit-catalog/src/DirectRecord.zig) records remain excluded | Add durable creation/closure and reference ownership specifically for declaration/work staging. A guarded read envelope or terminal token is not collection authority; never enable collection for the entire shared prefix |
| Independent inspection | [`ManagedInspection`](../../packages/zig/transit-catalog/src/ManagedInspection.zig) verifies committed current/retained metadata; [`ManagedTableRecords`](../../packages/zig/transit-catalog/src/ManagedTableRecords.zig) owns shared codecs; SQL and Board already consume the signed read | Extend this exact operation with new progress/coverage fields and its bounded policy checks. Do not duplicate the codecs in the executor or build a separate Board scheduler |
| Historical interpretation | [`DirectHistory`](../../packages/zig/transit-catalog/src/DirectHistory.zig), historical SQL and versioned catalog definitions now retain selected names, Table definitions and independent or transferred common cuts | Compose the actual M10 owner in R2/R6. A catalog snapshot is not a protected ordered change interval; temporal periods and AS OF joins still need their own semantics |
| Earlier captured/maintained queries | [`RelationalMaintenance`](../../packages/zig/transit-query/src/RelationalMaintenance.zig), [`RelationalHistory`](../../packages/zig/transit-query/src/RelationalHistory.zig) and [`NamedRelational`](../../packages/zig/transit-station-app/src/NamedRelational.zig) preserve their [supported host-driven profile](../handbook/reference/queries.md#maintained-table-revisions) | Migrate only after the direct owner preserves captured definitions, retained revisions/deltas, ordered failures, original attribution and cleanup. Their independent Table vectors do not establish common-cut semantics |
| Prototype lifecycle | [`ManagedDataflow`](../../packages/zig/transit-catalog/src/ManagedDataflow.zig) has five-state helpers, 32 endpoint slots, 64 pending/outbox slots and caller-supplied decision labels | This remains separate from the installed owner. Reuse qualified semantics, not its fixed capacities or one maximum LSN for all sources; remove superseded helpers/claims when their production replacements are qualified |
| Incremental algebra | [`FuzeDelta`](../../packages/zig/transit-fuze/src/FuzeDelta.zig) supplies weighted bags, join cross terms, group helpers and watermark cases | Z-sets have 256 resident entries. Arrangement run counts do not write `.tseg` objects. The finite join helper shares the join implementation; the widened aggregate total does not establish equivalence with canonical ordered checked SUM. Supply durable arrangements and independent semantic oracles |
| Analytical operators and spill | [`AnalyticalSql`](../../packages/zig/transit-fuze/src/AnalyticalSql.zig) and [`PerfectHashIn`](../../packages/zig/transit-fuze/src/PerfectHashIn.zig) provide bounded typed-array cases | These are not wired into the production SQL planner. `SpillTracker` counts bytes/runs without disk I/O. Extend the actual plan/executor and reuse [`RelationalSpill`](../../packages/zig/transit-query-direct/src/RelationalSpill.zig); component counters cannot qualify larger-than-RAM execution |
| Temporal, changes and MERGE | [`BitemporalAndTvf`](../../packages/zig/transit-fuze/src/BitemporalAndTvf.zig) evaluates caller-provided history/Stream/target arrays | No retained catalog binding or transaction publication follows from these helpers. The AS OF helper scans right history for each left probe; it does not establish the proposed merge-sweep complexity. Build real source adapters, SQL lowering and atomic mutations |
| Functions | [`VectorUdf`](../../packages/zig/transit-fuze/src/VectorUdf.zig) validates macro trees and a small caller-built `WasmInstr` stack machine with fuel/memory counters | This is not a general Wasm binary loader, persisted function catalog or SQL function service. Validate the actual admitted module format, memory isolation and vector ABI before exposing Wasm UDFs |
| Neutral contract, SQL and callers | [`Dataflow.zig`](../../packages/zig/transit-protocol/src/Dataflow.zig), [DATAFLOW_V1](../../contracts/DATAFLOW_V1.md), reflected schema, native SQL lifecycle and fixed-revision metadata are delivered; [result](../../contracts/SQL_RESULTS_V1.md) and [named relational](../../contracts/NAMED_RELATIONAL_V1.md) contracts remain separate owners | Extend owned cleanup and consumer contracts before enabling new modes. Shared data-client/SDK lifecycle, SQL historical rows, broader gateway/Flight exposure and captured/maintained migration remain open; unsupported syntax/profile tests must accompany each exposure |
| Verification | Real typed and installed managed fixtures now supplement component tests and [`managed_dataflows.py`](../../tests/catalog/tables/managed_dataflows.py) | The latter is still a fixture/source check. Complete faults, growth, revocation, T5/T8 production correspondence, A3 mechanization and common-revision qualification remain open |

The [query qualification ledger](../history/qualification/query.md) and
[verification limits](../handbook/reference/verification.md) remain the basis for
existing captured/maintained guarantees. Reuse their executable schedules and
record the new owner separately; neither a helper's comment nor a passing fixture
drift check expands the public profile.

### Delivered implementation evidence — 2026-10-30

| Work package | Delivered modules and contracts | Executable tests and verification oracles |
| --- | --- | --- |
| `P1`, `P2` — Analytical SQL joins, universal `D-Join` unnesting, windows, recursive CTEs, set operations, rich aggregates, Tier 2 NVMe spill & SIMD perfect-hash `IN (...)` | [`packages/zig/transit-fuze/src/AnalyticalSql.zig`](../../packages/zig/transit-fuze/src/AnalyticalSql.zig), [`packages/zig/transit-fuze/src/PerfectHashIn.zig`](../../packages/zig/transit-fuze/src/PerfectHashIn.zig), [`packages/zig/transit-fuze/src/StandardsLedger.zig`](../../packages/zig/transit-fuze/src/StandardsLedger.zig), [`contracts/sql/standards-ledger.json`](../../contracts/sql/standards-ledger.json) | [`packages/zig/transit-fuze/src/analytical_sql_test.zig`](../../packages/zig/transit-fuze/src/analytical_sql_test.zig), [`tests/query/logical/standards_ledger.py`](../../tests/query/logical/standards_ledger.py) |
| `P3` — Hygiene-checked SQL macros & sandboxed vectorized Wasm UDFs | [`packages/zig/transit-fuze/src/VectorUdf.zig`](../../packages/zig/transit-fuze/src/VectorUdf.zig) | [`packages/zig/transit-fuze/src/analytical_sql_test.zig`](../../packages/zig/transit-fuze/src/analytical_sql_test.zig) |
| `P4` — Bitemporal `AS OF JOIN`, `CHANGES(...)` / `STREAM_SLICE(...)` TVFs & transactional `MERGE INTO` | [`packages/zig/transit-fuze/src/BitemporalAndTvf.zig`](../../packages/zig/transit-fuze/src/BitemporalAndTvf.zig) | [`packages/zig/transit-fuze/src/bitemporal_and_delta_test.zig`](../../packages/zig/transit-fuze/src/bitemporal_and_delta_test.zig) |
| `P5`, `P9` (`A3`) — Incremental DBSP Z-set engine (`FuzeDelta`) & finite recomputation equivalence oracle | [`packages/zig/transit-fuze/src/FuzeDelta.zig`](../../packages/zig/transit-fuze/src/FuzeDelta.zig) | [`packages/zig/transit-fuze/src/bitemporal_and_delta_test.zig`](../../packages/zig/transit-fuze/src/bitemporal_and_delta_test.zig), [`tests/catalog/tables/managed_dataflows.py`](../../tests/catalog/tables/managed_dataflows.py) |
| `P0`, `P6`, `P7`, `P8`, `P9` (`T5`, `T8`) — 5-state WAL-activated dataflow lifecycle, multi-object M5 `Transaction.Cut` barrier, `T5` snapshot-to-live handoff, `EXPLAIN` zero-work invariant & governed `CONNECTION`/`SOURCE`/`SINK` catalog | [`packages/zig/transit-catalog/src/ManagedDataflow.zig`](../../packages/zig/transit-catalog/src/ManagedDataflow.zig), [`contracts/catalog/managed-dataflow-fixtures.json`](../../contracts/catalog/managed-dataflow-fixtures.json) | [`packages/zig/transit-catalog/src/managed_dataflow_test.zig`](../../packages/zig/transit-catalog/src/managed_dataflow_test.zig), [`tests/catalog/tables/managed_dataflows.py`](../../tests/catalog/tables/managed_dataflows.py) |


The delivered module and fixture tests above establish component behavior. Their
integration with durable declared Streams and Queues depends on
[Milestone 6 R5](06-streams-queues-and-durable-runtime.md#delivery-checklist)
for common state/append/settlement decisions and
[R6](06-streams-queues-and-durable-runtime.md#delivery-checklist)
for finite retained Stream reads through the SQL result lifecycle.
`evaluateStreamSliceTvf` currently consumes a caller-provided array;
`DataflowRuntime` keeps pending records and outbox intents in bounded resident
arrays. Neither component establishes durable outbox publication or the installed
Stream SQL bridge. Preserve their finite semantic oracles while supplying paged
owners, current authorization, exact source cuts and process-death recovery at
those boundaries. The P9 formal correspondence and common-revision qualification
gates still require their specified executed proofs.

The downstream acceptance journey is Platform’s GitHub sign-in and surface
publication through an ordered SQL migration history.

The recorded application review coordinates existing milestones; it adds no milestone or
completion claim. The reviewed delivery scope is a foundation PR, followed by
the remaining application runtime tracked in #430. The foundation includes bounded
source framing, ordered program trees, static schema/protected-value checks,
typed transactional Queue execution and an explicitly composed HTTP effect worker.
It does not install or run the complete consumer through the SQL service.
The remaining runtime and qualification gates below still apply.

The state foundations now include typed KV rows with retained field constraints and
per-key conditional revisions through the shared direct client and transaction
workspace. Disk recovery, lost replies and stale revisions have focused storage
coverage. Native browser declarations bind exact schemas to canonical resource
identities; browser handlers still need to use them. Versioned SQL row Document
policies now belong to immutable definitions, with a native revision adapter for
the common transaction's retained read guards. Managed Queue execution and the
remaining integration below are still required to qualify the consumer.

Retained program environments and native data-operation adapters now preserve
instruction identity, lexical scope, exact KV revisions and single-record read
coverage. Typed application declarations publish through the catalog's owned
records, with explicit control-head role authorization, native dependency readiness checks and
fenced controls. Input predicates compile to the existing Queue acquisition
format. These are implementation foundations; they do not yet install the
complete three-file application.

The invocation input owner now attaches work before acquisition, retains exact
Queue claim receipts and protects initial environments with native read guards.
Service and invocation progress fences compose on native requests. Saved suspend
and retire controls fence the original pending invocation before updating its
head. The typed invocation runner now composes Table/KV/Stream instructions,
original input ACK and guarded checkpoints through native serializable
transactions. Signed component coverage includes mixed commit/abort, failure
handler termination and cancellation cleanup. The database service now has
bounded original discovery and coordinator-fenced execution for single-partition
input Queues. Effect/response settlement and the remaining installation/browser
phases are unfinished; this
does not qualify the downstream journey.

The protected-value boundary now has a distinct native `CAPABILITY` handle,
exact Queue record encoding, owned/borrowed lifetimes and recursive rejection at
ordinary SQL value, display, comparison and JSON/Arrow export boundaries. The
HTTP reservation component checks original Queue record ownership, current
authority on cached access, purpose-specific redemption and observed handoff
commit evidence. It bounds active request memory, preserves accepted values on
capacity refusal and erases protected bytes on expiry/loss. These component
checks do not yet establish the live native verifier, HTTP source/sink execution
or browser authority cutover; those remain part of the complete PR.

The native expression host now binds each evaluation to its original enqueue
operation/row, current invocation fence and transaction view. Document
`CURRENT_REVISION` uses the existing primary-key point owner and common read
guard. Public JSON/URL helpers preserve integer tokens and reject ambiguous,
oversized or protected inputs. These additions still require the live protected
host, effect dispatch, response settlement and canonical browser integration.

The protected helper component now checks cached material authority, preserves
original random secrets, performs domain-separated derivation and exact bounded
JSON projection, and erases private scratch on every return. Its component
proofs cover duplicate request fields, revocation, protected scalar operations,
cookie/header purposes and capacity refusal. Canonical secret-reference metadata
now uses an exact native KV schema and separate `use_secret` privilege. Program
declarations include its implicit read dependency, and common-decision tests
cover rotation, disable and privilege revocation after preparation. A private
mount adapter now supplies scoped secret callbacks, checks exact content and
erases failed reads. A bounded effect pool and physical HTTP worker now preserve
original dispatch/outcome identity, final current-authority checks and joined
cleanup. Native transactions also accept an immutable optional commit deadline.
Whole-program deadline enforcement, including native preflight and successive
atomic blocks, remains unfinished; it is not enabled by the default application
host. The experimental five-second two-block proof has not passed and is outside
this foundation PR.

Remaining work in #430 includes SQL/node host composition, ingress publication,
atomic response handoff and post-commit disclosure, canonical browser runtime
state, migration/publication integration, retained dispatch-role evidence and
the complete downstream journey. This PR does not close the tracker or authorize
Platform adoption. The protected effect components remain explicit host APIs.

[Planning provenance and earlier records](../history/roadmap.md#m14)
retain the original source, decisions and qualification limits. The checklists
above own current delivery; earlier plans do not add another execution sequence.

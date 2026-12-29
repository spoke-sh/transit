# 3. Executable data lifecycles and live storage/SQL cutover

[Roadmap](README.md) · [Installed cutover #122](https://github.com/spoke-sh/transit/issues/122) · [Performance #76](https://github.com/spoke-sh/transit/issues/76) · **Status:** In Progress

[Implementation sequence](#implementation-sequence) · [First test](#first-installed-proof) · [Design](#design) · [Delivery](#delivery-checklist) · [Acceptance](#acceptance-checklist) · [Evidence](#delivered-scope-and-evidence)

## Outcome and scope

An application can declare a Table, write and query it through one installed
`transit server`, evolve its schema and recover the original result after a lost
reply or restart. An authorized operator can explain which rows still depend on
the WAL, which immutable segments serve a retained read, why maintenance is
pending and what prevents reclamation. Foreground work and recovery must remain
bounded as retained data outgrows memory.

**Next delivery:** [Reuse a direct key during pending deletion](#reuse-a-direct-key-during-pending-deletion)
in P4.5d. After a restart, the installed collector must consume the old
inventory entry once, preserve the newer allocation and its bytes, and
still remove unrelated orphans. A retained Table reader must recover the
same rows and history. This fault test can proceed while the
[ordinary controls](#repeat-the-installed-control) await a reserved host.
The [Table read measurement](#table-read-attribution) informs P5.2 after
review units 1 and 3.

The [implementation sequence](#implementation-sequence) has seven review units.
P1–P3 and P7 supply the owners and regression cases. The first two units
remain open until P0 and P4.2a have a reproducible comparison. P4–P6 need
combined installed evidence and fixes for measured gaps. P8 requires all
four acceptance matrices on one candidate. The [source review](#starting-point-for-the-remaining-work)
distinguishes prior results from these gates.

**Planning review target:** 2026-12-30. Check isolated disk availability
with the P0 and P5 owners, compare the repeated controls and estimate
the remaining fault runs with the P4 owner.
The observed timing variability and remaining maintenance faults prevent
a completion forecast. Revisit the estimate with measured lane times, disk
admission delays, runner availability and engineering capacity. If still
blocked, name the outstanding dependency and set the next review date.
A missing operation or incompatible format needs an explicit scope and
forecast review before dependent work.

## Design

### Starting point for the remaining work

Reviewed at [`c9b1570e5`](https://github.com/spoke-sh/transit/tree/c9b1570e534245e3e262cc26a3b2ac7bb6792623)
on 2026-12-19. The dated implementation notes under P0–P7 describe their own
revisions. Use the following boundaries when selecting new work.

| Area | Reuse | Remaining decision or proof |
| --- | --- | --- |
| Installed data and SQL | [Direct Table operations](../../contracts/DIRECT_TABLE_V1.md), [cohosted SQL](../handbook/reference/sql.md), [statement results](../../contracts/SQL_RESULTS_V1.md) and the [single executable](../../apps/transit-node/README.md#server-composition) | Correlate original operation, exact definition, retained placement, verified bytes and terminal rows. Keep remote gateway and focused native fixtures separately identified. |
| Maintenance and memory | [Automatic work](../handbook/reference/storage.md#direct-table-data), [shared allocation admission](#allocation-boundary-delivery--2026-11-08) and [retained graph](../handbook/internals/storage-runtime.md#retained-graph-obligations) | Exercise simultaneous workloads, physical collection after reader grace and interruption under pressure. The allocation ledger excludes several process costs. |
| Reads and waiting | [Resident owners](../../apps/transit-node/LocalTableHost.zig), [projected reads](../handbook/reference/queries.md#physical-execution) and [server-hosted Queue waits](../history/qualification/runtime.md#server-hosted-transactional-worker-activation-queuewait-and-saturation--2026-12-16) | Measure the current cohosted path, including contention and eviction. Compare ordinary query-host waiting separately from the transactional worker profile. |
| Inspection | [Node and Table SQL observations](../handbook/reference/sql/show.md#table-storage-progress), [Board reads](../handbook/reference/board-api.md#storage-inspection) and [retained placement](../../contracts/DIRECT_TABLE_V1.md#retained-projection-coverage) | Verify agreement at the correct scope, fill gaps in retention and collection evidence and define bounded physical accounting across supported owners. |

The exit covers the local WAL and immutable store. Preserve the existing
installed named-resource, computation, delivery, Station and artifact-retirement
obligations below. [M4](04-statement-results-and-consumption.md) and
[M5](05-transactions-and-atomic-composition.md) supply result and transaction
contracts. [M6](06-streams-queues-and-durable-runtime.md) and
[M7](07-document-storage-and-station-decoupling.md) own further Station and
Document migration. Exercise their active storage roots here without requiring
new execution profiles. [M25](25-storage-providers-and-concurrency.md#prerequisites-and-transferred-scope)
owns provider and concurrent-writer expansion. Retain the applicable external
deployment regressions for server changes.

### Accepted decisions and scope boundaries

**D1 — Accept the paged manifest as the local publication representation
(accepted scope clarification).** The live Table uses a WAL-accepted
`TablePartitionRecord.Root` and immutable paged indexes as its manifest. Deletes
change that accepted live-row mapping; retained roots preserve previous rows.
The [current storage contract](../../contracts/TRANSIT_STORAGE_V1.md#table-acceptance-records-and-indexes)
explicitly rejects an independently published latest-manifest authority.
Standalone `TableManifest`/`.tman` and `TDel` components exist, but the live owner
does not use them. Requiring those filenames would add another format integration
project to this milestone.

The accepted local gate qualifies actual `.tseg` content, accepted paged
manifest roots, deletion visibility and retained-history recovery. It replaces
the earlier requirement for standalone `.tdel`/manifest files, preserving those
semantic and recovery obligations. Do not create decorative files or claim
`.tdel` integration. Future standalone segment membership/deletion coverage must
reference the same WAL acceptance and qualify exact snapshot retention, pruning,
compaction, GC and crashes through its owning milestone and current-v1 cutover.
No independent CAS may become a second visibility decision.

**D2 — Deliver one local executable without merging execution authorities.**
Keep the existing single-binary target in scope. The implementation is
one `transit` executable with internal node, SQL gateway, query-host and Board
roles, reusing their implementation modules and embedded assets. It may spawn
itself in separate processes. Retain the exclusive node owner and cohosted SQL
in the default profile. The separately supported gateway, query host and Board
placements use the same modules. The node is internal to `transit`. Application
workers and external connectors remain separately installed applications.
Release signing, platform expansion and distribution channels remain in
[milestone 47](47-releases.md).

**D3 — Limit lazy evolution to edits with a proved projection.** Include
non-key column rename, nullable/constant-default ADD COLUMN and supported
non-key DROP COLUMN where dependencies and validation permit. Bind projections
to stable column identity and exact original definitions, including unflushed
WAL rows. Freeze the ADD-time default for old rows; later default changes must
not reinterpret them. Preserve `missing`, SQL NULL, errors and conflicts rather
than converting every absent historical value to NULL. Key, type, codec,
collation and constraint changes that require validation/reindexing retain an
explicit bounded existing path or explicit refusal. General online rewrites,
new constraints and arbitrary historical SQL remain in milestones
[10](10-standards-and-catalogs.md) and [11](11-indexing-and-access-paths.md).

**D4 — Compose maintenance; do not widen logical retention.** Automatic flush,
archive/checkpoint, bounded compaction and safe collection operate within
existing acceptance, quota, pin and epoch rules. History remains unlimited by
default. Physical WAL trimming needs recoverable archive/checkpoint coverage;
logical expiry needs explicit policy; deletion additionally needs a complete
retained graph and read-lifetime fences. These are separate transitions.
Automatic computation activation stays in
[milestone 14](14-sql-and-dataflows.md), distributed providers/writers in
[milestone 25](25-storage-providers-and-concurrency.md), and general cache/index/group-commit
optimization in [milestone 15](15-data-structures-and-performance.md).

The existing [SQL session contract](../../contracts/SQL_SESSION_V1.md) remains
the result boundary. Fix storage/read ownership, current-policy disclosure and
bounded consumption needed for this cutover, but leave the shared
result reader and console presentation with milestone 4.
Multi-object transactions, global snapshot atomicity, new SDK families and a
Board redesign are outside this plan.

**D5 — Decouple SQL here; retain private Station turns until their transactional
replacement (scope reconciliation after PRs #196 and #197).** The
[database/runtime separation](https://github.com/spoke-sh/transit/pull/196)
assigns declarative Streams/Queues and the Station rebuild to
[milestone 6](06-streams-queues-and-durable-runtime.md). The subsequent
[sequencing refinement](https://github.com/spoke-sh/transit/pull/197) pulls SQL
account-ledger and read-pin replacement forward into this milestone's P5,
before the [transaction coordinator](05-transactions-and-atomic-composition.md).
General catalog Tables already use the direct owner; remaining private Station
Tables retain callers and accepted-work obligations. SQL coordination now uses
the database-owned runtime described in the [cutover handoff](06-streams-queues-and-durable-runtime.md#delivery-checklist).
Its remaining control-path costs still need the matched P5 performance gate.

| Existing requirement | Work retained here | Replacement owner |
| --- | --- | --- |
| P1.5 private Station Tables | Audit callers and ownership, remove unused adapters, preserve current native atomic-turn recovery and document the remaining boundary | Milestone 6 migrates private Table/Query APIs, SDKs, examples and inspection records together onto declared data and transaction-backed turns |
| P5 SQL admission and read pins | Replace `AccountRuntime`, `Ledger`, `Coordinator` and per-query durable `ReadPins` with database-owned idempotency, snapshot cuts and lease fencing; preserve original outcomes and qualify matched costs | Milestone 6 Step 1 is pulled forward into this milestone's P5 bridge, before milestone 5 coordinator implementation |
| P5.4 query-host/courier waiting | Preserve current wakeup, cancellation, fencing and shutdown behavior in affected installed checks; record remaining idle overhead | Milestone 6 replaces the polling runtime with Queue lease consumption and transactional outboxes; do not build a new scheduler around the superseded runtime here |

Do not replace an atomic private Table turn with a direct Table write followed
by a native turn: those are separate decisions until the transaction owner
qualifies composition. Do not optimize old Table staging, SQL-text fragmentation
or courier throughput as a substitute for the planned cutover. P1.4's current
resource/recovery matrix, P4's safe maintenance, P5's SQL decoupling, direct
storage cost and lifetime gates, P6 inspection and P8 common-revision
qualification remain here.
The measured SQL timeouts remain failures; moving the architectural replacement
does not turn them into successful latency samples or complete this milestone.

### Installed lifecycle integration

This section records the 2026-10-26 lifecycle checkpoint. The implementation plan
above incorporates the subsequent milestone 2 foundation acceptance.

The merged lifecycle work supplies direct Table, named KV/Document and explicit
computation owners, migrated callers and a coordinated current-v1 cutover. The
[final lifecycle acceptance review](01-declarative-data-lifecycle.md#final-lifecycle-acceptance-review--2026-10-26)
links delivered caller/recovery outcomes, exact sources and the separate open
logging, launcher and browser checks. Preserve those lifecycle guarantees through
subsequent integration. This milestone remains In Progress: the remaining
storage/maintenance integration, packaging and matched performance/installed gates
below are not completed by that lifecycle review. [#173](https://github.com/spoke-sh/transit/issues/173)
owns temporary launcher bootstrap recovery when the native WAL owner requires
reopening; exact saved-request recovery must preserve accepted identity and
exclusive ownership. The lifecycle review establishes no new qualification of
the storage changes and current-v1 definition subsequently merged in PR #172.

The sequencing review transfers executable lifecycle delivery from milestone 1
to this installed integration owner. Preserve #108's original acceptance gates:

- Complete the direct Table slice from #111: validate/preview, CREATE/ALTER/DROP,
  point and bounded batch mutations, inspect and exact recovery. Retire redundant
  actor staging without introducing a second writable authority.
- Complete #119's named KV/Document provisioning and initialization through
  existing service owners. Expose interpretation, partial/failed initialization,
  bounded recovery, cleanup, rename, retirement and same-name replacement. A
  catalog record alone cannot establish usability or cross-owner atomicity.
- Complete #120's named computation dependencies and inspection: exact input
  identities, requested lifetime, actual result evidence and data-source
  freshness. SQL/SDK and Board projections reuse qualified operations; reading
  or explaining a declaration activates no work. Automatic scheduling stays
  with [managed computations](14-sql-and-dataflows.md).

Original lifecycle acceptance, retained from milestone 1:

- An application can create a Table, inspect its definition, write/query rows,
  alter the schema and recover the original accepted change after losing a reply
  without routing bulk row data through multi-turn actor mailbox loops.
- Named KV and Document objects expose explicit interpretation, initialization
  state, current rights and lifecycle outcomes through the qualified typed path.
- Repeating an inspection or loading a definition starts no work. Applying a
  competing change rejects the stale expectation; recreating a name never
  retargets an earlier operation or dependent definition.
- Independent caller fixtures agree on definitions, outcomes and permission
  failures. Test revocation, interrupted provisioning/publication, missing
  dependencies and object/dependency counts beyond resident caches.
- Snapshot/transaction fixtures distinguish consistent from independent cuts,
  include accepted unflushed data, and establish the selected isolation profile
  under concurrent data/schema changes without promising unsupported atomicity.
- The handbook states each object's executable lifecycle and demonstrates how
  to distinguish defined, published, pending, complete and unavailable evidence.
  These are review questions; the implementation must define exact status types.

Distributed-provider and concurrent-writer integration transfers explicitly to
[milestone 25](25-storage-providers-and-concurrency.md), retaining #117/#121 and
their #124 proof gates. This milestone remains In Progress. #108's delivered
lifecycle acceptance is recorded separately; #110 retains the remaining installed
storage, maintenance and performance obligations. Neither the split nor the
lifecycle acceptance completes those broader gates.

### Native local persistence implementation contract

The contract below records the earlier local-adapter delivery. The current
baseline above and milestone 2 acceptance distinguish subsequently delivered
payload/collection components from their remaining installed integration.

The local adapter keeps the existing deterministic native authority engine and
its paged copy-on-write catalogs. This delivery changes persistence, not the
meaning of a native turn or its one-KV-resource boundary. The adapter owns one
exclusive local directory and serializes access to its local WAL handle. Native
control/process transitions initially retain their current shared sequencing;
direct Table data partitions have a separate acceptance owner. A Table-only
mirror cannot satisfy this contract.

| Durable owner | Local representation | Visibility / recovery authority |
| --- | --- | --- |
| Native catalog, policy, sequences and operation receipts | Immutable verified native pages | Roots in the accepted native WAL entry |
| Process input progress, outputs, effects and retirement | Existing core records in the same paged catalog | The same native entry atomically publishes the complete transition |
| KV and Document state | Existing resource roots and immutable blocks | Native resource mutations and input/output progress retain their existing commit boundary |
| Captured versions and views | Existing durable records and referenced roots | No object collection without accounting for these retained roots |
| Staged pages/blocks | Private immutable objects | Staging never publishes a resource; failed/conflicting candidates remain unreachable |

Each accepted native entry uses partition zero of `TransitLog`; the latest
complete entry supplies the published catalog/policy roots. Epochs and expected
LSNs bind append. Log trim requires the already accepted native history floor,
retains the latest entry, and does not collect referenced objects. Restart opens
the existing authority; missing, corrupt or incompatible history is an error.
Replay reads state and never dispatches effects.

Pages and blocks use bounded verified object reads and a configured page cache.
Operation candidate bounds and an explicit physical allocation quota apply
before staging. A control reserve remains available after ordinary data
admission stops. Uncertain writes retain their reservation until restart can
recount actual files; quota pressure never permits expiry or cleanup. Staged and
superseded objects remain until a separately qualified retained-root collector
can reclaim them. The adapter and `transit-node` `local_directory` composition
pass native turn/restart and signed public-caller fault proofs. The local CLI
now selects that backend with maintenance inside the node; its bundle no longer
includes Ursula or MinIO. P1–P3 and P7 subsequently integrated standalone payload
recovery, automatic point flushing, lazy projection and single-executable
packaging. P4–P6 and P8 qualify the combined profile. Application workers
may record dispatch and result evidence for direct operations. The direct
catalog and Table partition retain acceptance authority independently of
those application turns.
See the scoped
[executed evidence](../history/qualification/storage.md#native-authority-over-local-storage--2026-10-22).

### Decisions for review

The following retirement and service decisions are the basis for the P7
regressions in P8. The server now owns these roles. Preserve the deployment
and removal checks when changing their composition.

1. **Keep the node implementation and its process boundary.** The server already
   embeds it. Remove its separate production executable without merging the
   authority into the supervisor or changing storage, SQL or Station ownership.
2. **Use the server for product integration.** SDK consumers, runnable examples,
   release proofs and deployment workflows start `transit server`. Focused
   authority tests may use an internal fixture when they need an independently
   controlled bootstrap, failure schedule or resource budget.
3. **Retire the public node override.** Remove `executables.node` and the
   `transit-node` executable-name alias. Retain private server role dispatch.
   Compile fault variants in the test graph instead of preserving a public
   override or adding a replacement `transit node` command for test injection.
4. **Use an explicit compatibility cutover.** Removing the public configuration
   field changes the current-v1 configuration contract. Update its definition and
   consumers together; do not silently reinterpret an existing installation.
   This scope covers fresh matching installations and their retained restart,
   not conversion of component-era data or cross-definition upgrades.
5. **Limit retirement to this artifact.** Keep other published components,
   application workers and Substrate controllers under their existing owners.
   Preserve historical releases, image digests and versioned installation bundles.

Decision 3 is the main scope choice beyond removing a release entry: it closes
the public configuration path that selects a standalone node. Decision 4 makes
its compatibility cost explicit. Existing installations must retain their
matching artifacts; this plan adds no automatic migration or reset.

### Implementation boundary refinement

The ordinary counter, byte-log, exchange and Document examples use the server.
Serving, Flight, SQL-wire, state-query and work-item physical placement scripts
remain component qualifications: their restricted caches, independently attached
Tables and stalled-delivery schedules are explicit inputs to their proofs.
They build `native-authority-fixture` through the check graph instead of creating
a production node artifact. Their standalone images remain local test outputs.
Installed server/browser/application and launcher checks separately qualify the
product composition. SDK product consumers use the server; the isolated ABI and
cross-language interop schedules retain their original authority-cache budgets.

### Contract and lifecycle requirements

Use the [CLI contract](../../contracts/TRANSIT_CLI_V1.md),
[application installation contract](../../contracts/APPLICATION_INSTALLATION_V1.md),
[native delivery contract](../../contracts/TRANSIT_V1.md),
[service authorization](../../contracts/SERVICE_V1.md) and
[streams reference](../handbook/reference/streams.md#commit-and-transport-are-separate)
as the owners. Update these explanations before adding any changed behavior.

1. **Activation and scope.** The server derives the required internal work from
   its supported configuration and installed applications. Newly installed roles,
   self-messages and inter-role outputs need no separate courier launch or manual
   destination update. Internal process boundaries remain an implementation choice.
2. **Authority and identity.** Retain a dedicated sequencer and scoped credentials.
   Current delivery/send permission, recorded destinations, route ordering and
   output identity remain authoritative. Associations and process ownership grant
   no additional access. Restart never regrants revoked rights.
3. **Uncertain results and recovery.** Retry frozen signed requests while they are
   pending. After process loss, reconcile authoritative sequence and unresolved
   outputs before new work. Do not replay the originating application operation,
   discard accepted work or invent a replacement destination.
4. **Readiness and failure.** Required delivery must pass current signed access
   checks and any existing initialization-dependent progress gates. An alive child
   or readable config is insufficient. Readiness does not mean an empty backlog.
   Define which affected admission/readiness gates withdraw when required delivery
   fails; preserve independent SQL/core status and safe inspection. Terminal denial
   of one output must remain distinct from loss of the service's delivery authority.
5. **Bounded work and shutdown.** Preserve bounded discovery, one original pending
   operation per sequencer, wait/backoff limits and finite recovery budgets. Cancel
   and join owned waits/processes. Accepted outputs survive graceful stop, forced
   stop and storage unavailability; none authorizes expiry or reset.

No wire/storage semantic change is expected from artifact removal itself. If a
necessary role/configuration change alters persisted compatibility, apply the
current-v1 cutover policy with explicit rejection and regenerated affected
contracts. Do not silently reinterpret old installations or weaken artifact hashes.

### Selected profile

Keep `station.Controller` as the framework owner. Compose its observer and
lifecycle roles inside the `transit` executable, supervised by `transit server`
with separate credentials and one active sequencer per mutation identity.
Use the existing public client operations; the kernel, direct database and SQL
execution must acquire no Station dependency from this work.

Cover both trusted local application hosting and the external-worker server
profile used by Local, Compose and Kubernetes/Substrate launchers. Internal
subprocesses may remain separate for credential and failure containment. Their
role selection, configuration, startup, recovery and shutdown belong to the
server; there is no replacement public daemon or controller command.

Preserve ordinary application workers and `transit-runtime-controller`. The latter
reconciles Substrate placement and provider bootstrap; Station records logical
retry/stop intent through native operations. This change does not move workers
into the database, grant provider access to Station services, introduce a global
application registry, implement high availability, or replace timers with Queues.
Existing historical GHCR versions and versioned installation bundles remain
available; deleting published history is a separate administrative action.

### Contract decisions before runtime changes

The owners are the [CLI/server contract](../../contracts/TRANSIT_CLI_V1.md),
[application installation contract](../../contracts/APPLICATION_INSTALLATION_V1.md),
[Station contract](../../contracts/STATION_V1.md),
[service authorization](../../contracts/SERVICE_V1.md),
[native protocol](../../contracts/TRANSIT_V1.md),
[lifecycle controls](../../contracts/LIFECYCLE_V1.md) and
[provider contract](../../contracts/RUNTIME_SUBSTRATE_V1.md).
Publish implemented behavior in their public references with each delivery slice.

#### Registration and bootstrap

Define one typed registration model owned by the server installation layer.
It identifies the installation/realm, stable registration identity and revision,
mode, principal/credential reference, watched writer PID and resource, optional
child restriction and bounded polling/request settings. Configuration expresses
desired service scope; only current native grants authorize reads or actions.
Do not decode opaque application configuration to guess subscriptions.

For local installed applications, extend the existing declaration and bootstrap
contracts with explicit Station service requirements and observer bindings.
Resolve named roles/resources to their recorded native identities. Provision
service identities through the existing exact-operation journal before handlers
can create waits or child records referring to those observers. Application
workers receive identity references, never controller signing credentials.
Installing another application must register its declared services without a
manual daemon launch. Worker replacement alone cannot change service scope.

For external workers, use an explicit server configuration reference to a typed
registration manifest, accepted into the retained installation journal. The implementation uses
`station.file`, the same service validator and the same process owner as local
application registration. The launcher may
produce the manifest after native provisioning; it must not own the service loop.
The first authenticated manifest is frozen by its canonical digest in the
installation. Additions, changes and removal reject on restart. Live updates are
outside this implementation; they require a separately defined update contract.
Private credential file references remain deployment-owned and must be retained.

The reference deployment starts authority before watched PIDs/resources exist.
Preserve that bootstrap order: establish native authority, provision application
identities, accept service registrations, verify current access, then release
dependent application activation. Initial authority readiness must be distinct
from Station service readiness. Restart of an installation with accepted
registrations cannot claim those services ready while their manifest, credential
or recovery evidence is missing.

#### Authority and original outcomes

Keep observer send/inspect rights separate from lifecycle admin/inspect rights;
scope lifecycle administration to the child and grant watched resource reads
explicitly. An association supplies no implicit permission. Never use the root,
courier or application-worker credential for the controller loop. Persist initial
provisioning requests and receipts once; restart checks current grants and never
restores a revoked grant.

Retain one serialized request sequence per principal. Pending requests keep their
exact signed bytes through transport uncertainty. After role loss, reconcile
current authoritative state before preparing another operation. Repeated timeout
or failure observations may be admitted after loss; the existing mailbox
transitions must still close a wait once and charge a retry once. An accepted
administrative retry is recognized through its changed generation and original
failure, not inferred from a process exit or replayed as new work.

Provider-bound retry must retain the sequence: recorded retry intent, requested
stop, confirmed stopped binding, native retry, fresh provider activation. Pending
or unknown placement, stale generations, suspension, expiry and permanent
retirement remain distinct. A service cannot manufacture readiness or restart a
retired PID to make an obligation appear fulfilled.

#### Compatibility and retained installations

Keep existing Station wait/child encodings and native operations unless a concrete
contract defect requires a separate change. Extending canonical application
declarations, bootstrap or persisted installation records may still be an
incompatible change. Resolve that classification before implementation and apply
the [current-v1 cutover policy](../handbook/reference/versioning.md), including the
shared definition identifier, schemas, signing fixtures and foreign/missing
definition rejection where required. Never default an old persisted record to the
new service interpretation or bypass runtime artifact pins.

The default delivery target is a newly provisioned, matching installation plus
retained restart of that installation. Existing installations remain pinned to
their original artifacts until a supported transition is qualified. If transferring
an existing controller identity into server ownership is included, require a
recorded handoff: quiesce the old sequencer, resolve its pending operation, preserve
the observer principal referenced by durable records, validate current grants,
then activate exactly one replacement owner. Missing handoff evidence rejects;
copying keys or changing image tags is insufficient. This decision must be explicit
before removing a deployment's old service configuration.

#### Bounded progress and observable readiness

Keep paged resource reads and independent cursors; restart expired read
continuations without stitching revisions. Preserve the current per-controller
watch bound initially. Bound active controllers, requests, pending operations,
scan work, retry/backoff and shutdown through explicit deployment budgets.
Growing registrations must use retained records with bounded activation; do not
turn the current four-watch limit into a global application-cardinality limit or
load all retained waits into memory.

Readiness must check current signed identity, watched-resource access and required
child inspection, including while idle. A successful access check establishes
service availability, not completed timers or an empty retry backlog. Expose
registration, readiness, last completed scan and blocked/failure state through
the existing server status/diagnostic owners, separately from durable application
outcomes. Clock failure, revoked access, unavailable storage and exhausted restart
budgets must be visible. Withdraw affected service/application readiness while
preserving the meaning of native and SQL status. Join owned work on shutdown.

## Delivery checklist

### Implementation sequence

The table orders the delivery checklist. Each row identifies what the next
reviewer needs. Mark a checklist item complete only when its full scope passes.

| Order | Work and prerequisites | Hand off for review |
| --- | --- | --- |
| 1 | [P0](#p0--freeze-the-contracts-and-baseline), [P5.1a attribution](#measure-the-storage-work-of-one-table-read) and the first [P8.1 case](#first-installed-proof), using P1–P3 and P7 unchanged | Frozen control, compatibility inventory, executable WAL-to-segment test and a failing control for false attribution |
| 2 | [P4.2 retained history](#retained-history-across-restart), [P4.3 collection](#collect-unreachable-objects-across-restart), [P4.5a flush recovery](#recover-an-interrupted-table-flush), [P4.5b–c compaction](#release-a-pin-during-compaction) and remaining [P4.5 faults](#p4--schedule-archival-checkpoints-compaction-and-collection) | Check interrupted maintenance against the original receipts, reads and allocation identities. Closing this unit still requires the controls in 1. |
| 3 | [P4.4](#combined-resource-test) after 2 | Mixed-workload pressure test, bounded work and cost measurements with a verified recovery path under saturation |
| 4 | [P5.1–P5.3 and P5.5](#p5--qualify-and-reduce-the-remaining-live-read-and-wait-costs) using 1 and 3 | A measured reduction in work and latency for the selected bottleneck, with matched controls and intact read and recovery guarantees |
| 5 | [P5.4](#waiting-and-readiness) can start after 1 | Measured wait, wakeup, readiness and shutdown behavior for each installed role |
| 6 | [P6.1–P6.3](#p6--publish-one-authorized-storage-view-and-configuration-surface) can start with the contract inventory in 1 and needs 2–3 for final values | Shared observations, explicit limits and independent SQL, signed caller and Board checks |
| 7 | [P8](#p8--qualify-document-and-close-the-milestone) after 1–6 | One frozen candidate, complete evidence for every acceptance row, public limits and tracker reconciliation |

### First installed proof

The [installed Table schedule](../../tests/interfaces/installation/server_direct_tables.py)
and its [independent verifier](../../tests/interfaces/installation/server_direct_projection.py)
join SQL completion, [retained projection reads](../../contracts/DIRECT_TABLE_V1.md#retained-projection-coverage)
and physical segment contents. Keep these assertions together in
`server-direct-tables` when extending P4 and P8.

1. Match the two-row INSERT receipt to the Table object, immutable definition,
   accepted position, original row identities and logical change position.
   With flushing disabled, compare both WAL digests and the complete signed
   scan to independently encoded rows. Recheck the original pin after SIGKILL.
2. After UPDATE and five compatible column changes, verify that key 1 has
   value 11 in a segment and key 2 still has its original WAL location and
   value 20. Check the frozen ADD default, rename and DROP followed by reuse
   of the name with a different column ID. Release the intermediate pin.
3. Restore default flushing. Require complete, zero pending rows and bytes at
   the same logical frontier. The physical log can advance during observation.
   Acquire each pin once with the observed lower bound and exact interpretation,
   then require its actual accepted position on every page. Walk definitions,
   locations and rows through exhaustion. Check schema revisions independently
   of definition revisions and attribute the initial value 42 to its ADD.
4. Resolve the referenced segments under the private native root by digest
   and length. Verify footer, object, layout, segment ID, row identity, ordinal
   and column values. Only the second row moves to a newly created segment.
   Reject a valid segment from another Table and incomplete location coverage.
   After another SIGKILL compare the original rows `(1, 10)`, `(2, 20)` with
   the retained current rows `(1, 11, 42)`, `(2, 20, 42)`. Revoking SELECT
   must deny locations while metadata stays readable. Restore access, verify
   the same locations and release the pin.
5. In the separate [installed fault schedule](../../tests/interfaces/installation/server_direct_faults.py),
   discard the INSERT reply body and independently witness acceptance. Restart
   the matching installation and resolve the saved token. Require the same
   operation, one terminal outcome, one changed row and exact final values
   without resubmitting the mutation.

Run `just test server-direct-tables`, `just test server-direct-faults` and
`just test direct-table-maintenance` against matching artifacts. Keep the
[signed node schedule](../../tests/storage/tables/direct_table_maintenance.py)
separate from the installed SQL result. P8.1 still requires the other callers,
larger workloads and failure schedules.

### P0 — Freeze the contracts and baseline

- [ ] P0.1 Freeze a clean pre-change runtime and the test driver separately.
  Record Git revisions, [shared definition](../../packages/zig/transit-protocol/src/Growth.zig),
  lockfile, compiler, ReleaseSafe binary and driver digests, task inventory,
  installed client versions, filesystem, machine limits, maintenance settings,
  cache sizes and durability. Run the first installed proof and the control
  below on physical disk. Preserve failed attempts separately.
- [x] P0.2 Resolve D1–D4 in this owner and #110/#122. Reconcile milestone 2's
  acceptance with component issues and obsolete milestone-number references.
  Preserve historical evidence; distinguish remaining local obligations from
  explicitly transferred provider/transaction/index work.
- [x] P0.3 Specify the maintenance contract before wiring it: eligible work,
  Table discovery, fairness, trigger accounting, per-step and aggregate budgets,
  backpressure, retry/recovery, shutdown and public progress. Define current
  privileges for configuration, requested maintenance and read-only observation.
  Use existing storage/catalog policy owners, not an independent admin service.
- [x] P0.4 Define accurate observations: accepted physical position, logical
  change position, oldest live WAL dependency/flush coverage, pending rows/bytes,
  archive/recovery coverage, logical history floor, retained pins, collection
  phase and bounded failure information. Do not invent one contiguous
  "flushed LSN" if the layout contains gaps or non-row records. Directory-wide
  summaries must state whether observations are independent.
- [x] P0.5 Map changed fields and formats to
  [current-v1 cutover](../handbook/reference/versioning.md), generated contracts,
  binding resources, signing fixtures and installed configurations. Every
  incompatible merged slice must rotate the shared definition and migrate its
  consumers together. Never default missing persisted fields or run mismatched
  binaries against retained installations. Use separate candidate installations;
  preserve older data with its matching build. This plan promises no automatic
  conversion of an incompatible installation. The [test inventory](#compaction-readers)
  changes no v1 surface. Repeat the review for each new diff.

#### Repeat the installed control

The [December control](../history/qualification/storage.md#installed-table-history-and-stream-expiry--2026-12-20)
completed the isolated mutation runs but missed 49 console budgets. Fresh
readiness took 19,511 ms against 6,661 ms. The cause remains open.

The previous pair used [`25ae0ea17`](https://github.com/spoke-sh/transit/tree/25ae0ea179e4521a92c9f86d99ee1ee71c8d0c43).
Keep those transcripts with their own runtime and driver identities.

- [ ] On the [new baseline](#measure-the-storage-work-of-one-table-read),
  freeze P0.1 inputs and rerun the [first installed proof](#first-installed-proof)
  before changing fixtures. Use one otherwise idle physical host with
  [coordinated disk access](../../tests/runner/README.md#concurrent-local-disk-proofs).
  Record disk wait and compilation separately. The console gate acquires
  the exclusive lock automatically. Reserve the same isolation for mutations.
- [x] Run the following pair twice, sequentially, from the repository root.
  Use a fresh directory and installation each time. Preserve a failed arm
  with its original operation identities. Resolve an uncertain result on
  that installation before interpreting its timing.

```sh
mkdir -p .cache/milestone3
run_dir="$(mktemp -d .cache/milestone3/control-XXXXXX)"
nix develop --command just test::mutation-latency --output "$run_dir/mutations.json" --rows 8 --repeat 3 --read-repeat 3
nix develop .#ci-experience --command just test::console-latency-gate --output "$run_dir/console"
```

- [x] Compare the two uninstrumented runs by phase. Use the
  [gate report and transcripts](../../tests/performance/README.md) to separate
  fresh and retained readiness, first verified result, recurring statements
  and process resources. Reassess each saved set with the
  [gate](../../tests/performance/console/gate.py) using
  `--check-only --from-dir "$run_dir/console" --output "$run_dir/recheck"`.
  Keep the original [budgets](../../tests/performance/console/budgets.json),
  deadlines and synchronous writes. If a failure repeats, isolate the first
  failing phase in a separate diagnostic run. Retain the failing control and
  repeat both arms after any fix. A driver change requires equivalent inputs
  and assertions on both binaries.
- [x] Record observed spread, missing counters and the workload, repetitions,
  allowed variance and improvement criteria for [P5](#p5--qualify-and-reduce-the-remaining-live-read-and-wait-costs).
  These small mutation runs cannot support tail percentiles. If the controls
  disagree, identify the next measurement and its owner at the planning
  review. The disk and query cases can proceed once the original controls
  are preserved. Their results cannot clear a failed comparison.

The [repeated controls](../history/qualification/storage.md#repeated-installed-controls)
completed but missed the same read budget. The median no-op UPDATE varied
by 153 ms. The worst installation's median Table read after write varied
by 142 ms. The shared machine does not establish a stable noise allowance.

- [ ] Repeat both arms on a reserved host, retaining
  synchronous writes and the same cache and worker settings. For each
  baseline and candidate run five fresh installations with 15 cycles per
  installation. Compare the gate's `refresh_read` statistic across three
  alternating baseline/candidate pairs. Measure successful sync calls and
  bytes per verified refresh in separate matched diagnostic runs. Attribute
  calls to the request, distinguishing concurrent maintenance. Reject
  incomplete traces. Use the full range across unchanged repeats as the
  noise allowance for each measure. Require a reduction beyond that range
  in both time and work in every pair with all existing budgets passing.
  Track startup provisioning and PSS growth separately.

Use the [P5.1a diagnostic](#measure-the-storage-work-of-one-table-read)
to define the work measure before choosing a candidate. First establish
repeatability on the unchanged build. Reserve the improvement comparison
for a change with a stated mechanism. A diagnostic-only build has no
performance improvement to claim.

To pass P0, map each acceptance row to its caller, owner, command, scheduled fault,
independent assertion and evidence location. Resolve P0.5 for each proposed
change, including an explicit unchanged-contract result for test-only work.

The issue reconciliation closes foundation trackers #113–#115 against merged
PR #187 and its final local acceptance/evidence. #116 remains open with explicit
P2/P4/P5/P6/P8 installed-runtime work. Group commit, broader indexes and remote
providers retain the already assigned later milestones; this changes no scope.

**Frozen baseline (27 October 2026):** runtime source
`c2d665e5ec7e4095f70f5b0c0d92a17e8497d8f6`, `ReleaseSafe`, pinned Zig
`0.17.0-dev.2267+48abf1a34`, Linux x86_64, physical disk under `/var/tmp`.
The private `.cache/milestone3/baseline-identity.json` records executable,
driver and inventory hashes; `.cache/milestone3/baseline-mutation.json` records
the three-repeat, eight-row control and original failure. It completed sixteen
samples before an `update_same` submission returned `SqlOutcomeUnknown` after
30 seconds. The original report records retention of the matching installation.
This incomplete control supplies no p95/p99 evidence. Locate its saved identity
and matching build, then inspect the original result before drawing comparisons.
If they cannot be recovered, record the unresolved outcome and missing evidence.
The later three-row INSERT recovery in P5 concerns a different operation.
Never rerun the UPDATE as a way to resolve that uncertainty.

#### Maintenance contract verification

P0.3 and P0.4 specify the contract. Verify the following obligations in the
indicated delivery items and repeat them in P8.

- [ ] **P4.4** Verify one joined executor per exclusive owner, independent
  lifecycle and physical scans, resumable directory pages and fair progress
  across hot and cold Tables. Publication takes the exclusive directory lock.
  Table work shares the directory and request lock stripe. Release native
  authority during private I/O, then recheck policy, lifetime and epoch before
  acceptance. Join all borrowers before replacement.
- [ ] **P4.2–P4.5** Exercise byte, row and age eligibility separately from
  per-unit deadlines, I/O and memory limits. Preserve targets on refusal, back
  off the failed class, keep control progress and replace a poisoned WAL owner.
  Explicit flush uses the caller's saved exclusive cut. Later writes cannot
  extend it, overwrites and deletes can remove current obligations, and old
  readers retain independent dependencies.
- [ ] **P6.1–P6.3** Check authority for configured maintenance, caller-requested
  work and inspection separately. Report physical and logical positions,
  earliest current WAL dependency, pending rows/bytes with coverage, archive,
  recovery, history, pins, collection phase and bounded failures. Inspecting
  independent observations must never trigger maintenance or grant retention.
- [ ] **P0.5 and P8.2** Check mandatory fields, regenerated resources and
  rejection of missing or foreign definitions with isolated fresh and retained
  installations. Earlier incompatible builds keep their own data.

### P1 — Complete live ownership, reopen and payload recovery

Owners: [Local](../../apps/transit-node/Local.zig),
[native server](../../apps/transit-node/NativeServer.zig),
[local backend](../../packages/zig/transit-backend-local/README.md),
[server lifecycle](../../apps/transit-cli/server/Server.zig),
[launcher recovery](../../launchers/common.py).

- [x] P1.1 Document and enforce startup, exclusive directory ownership,
  readiness, cancellation/join and shutdown for native, catalog, Table and
  maintenance owners. Borrowed handles and request memory must not outlive their
  owners; no detached worker may use a closed WAL/object store.
- [x] P1.2 Implement bounded replacement after recovery-required refusal,
  covering temporary bootstrap and supervised runtime ownership. Stop admission,
  drain/join the old owner, reopen and validate its original directory, then
  resolve the exact saved request. Preserve principal/sequence/content, current
  authorization and fencing. Corruption/incompatibility must remain errors;
  exhausted recovery must report an unresolved outcome, not reinitialize.
- [x] P1.3 Compose accepted standalone payload declaration, authenticated byte
  publication/read, original verification after uncertainty, readiness and
  opted-in reclamation. Reuse the component's one-attempt marker and reserved
  namespace; do not repeat a PUT merely because its reply or bytes are missing.
  Define any missing service boundary before implementing its adapters.
- [x] P1.4 Exercise named KV/Document provisioning, native input/state/output,
  captured blocks and effect records in the installed local profile after owner
  replacement. Replay dispatches no external effect. Keep the existing native
  one-KV-resource turn boundary and direct Table acceptance separate.
- [x] P1.5 Audit and resolve the retained Station Table implementation and its
  public bindings. The general actor-backed catalog/service and query-host Table
  role are removed, but `TableCreation`, `TableWrite`, `TableStatement`,
  `TableReader`, `TableData` and `TablePages` still implement application-private
  Tables within native turns, including through `TableBridge` SDK bindings.
  Inventory actual consumers, remove obsolete query/cache adapters, and hand off
  migration/removal of superseded Table storage and caller surfaces to milestone
  6 under D5. Catalog
  Tables must have one direct data owner. Any retained application-private KV
  helper needs an explicit application-state purpose and must not become another
  general Table engine. Preserve or explicitly replace the existing atomic
  turn/input/output contract before migrating callers; two separate commits
  cannot silently replace one atomic turn. The milestone 6 replacement must move
  affected contracts, SDKs, examples, tests and documentation together under the
  current-v1 policy; this milestone preserves their current installed behavior.

**Retained caller audit — 2026-10-28:** the source inventory at `05fda5b01`
confirms that SQL's database runtime, SQL service and gateway do not invoke the
private Station Table engine. `transit-sql` also rejects a Station dependency in
its build graph. The following active consumers remain; removing them in this
milestone would change existing native-turn atomicity or caller contracts.

| Owner and consumers | Current boundary and migration obligation |
| --- | --- |
| Station `TableCreation`, `TableWrite`, `TableStatement`, `TableAlter`, `TableCleanup`, `TableReader`, `TableData`, `TablePages` and retained history/change helpers | Application-private native-resource state; final head, receipt, input progress and outputs share the native turn. Replace with declared data and a transaction envelope preserving those decisions. |
| Station `Query`, its stored records and `Metadata` interpretation; `growing_query` and application-runtime fixtures | Captures read the private Table at a current or retained native cut. Move stored capture/progress records and inspection together; reading direct catalog Tables already uses separate direct readers. |
| Station bindings `TableBridge`, `GrowingActions` and `GrowingAbi`; Python, TypeScript, Rust, C and C++ Table wrappers | Foreign handlers call the shared Zig turn implementation. Migrate actions, generated ABI declarations, language APIs and ownership/revocation checks as one definition cutover. |
| Station SDK query example, `sdk_table_work`, Station unit/integration checks and the declarative benchmark | Exercise the application-state profile, not direct SQL acceptance. Preserve their exact result/commit assertions until replacement callers are executable. |

The shared Fuze schemas/codecs and the catalog's `DirectTableBridge` are separate
owners and are not removal targets. No remaining private query/caching adapter
can be deleted merely because ordinary SQL no longer uses it: the consumers
above still require its current profile. The
[milestone 6 migration owner](06-streams-queues-and-durable-runtime.md#inherited-station-cutover-obligations)
retains coordinated replacement of these storage, capture and SDK surfaces,
including the native input/state/output boundary. P1.5 closes this audit and
handoff only; it does not certify that replacement or the broader installed gates.

**Gate:** deterministic recovery-required injection completes the original
bootstrap request exactly once, the complete launcher schedule passes, payload
recovery/reclamation passes on disk, and stop/restart preserves each durable
owner without an external storage daemon. Close #173 only against those proofs.

The owner/reopen slice passes `test-local-owner-recovery`, `test-local-native`
and `test-local-native-service` in `ReleaseSafe`. The first injects lost sync
outcomes in the real node on physical disk, checks exact original receipts and
the three-reopen budget, then resolves the saved request after process restart.
The existing service schedule also passes signed reads/turns, malformed reply,
abrupt restart, local maintenance and current revocation on one CPU. P1's full
installed durable-owner gate remains open.

The payload slice adds authenticated local publication/verification/reads and
current-authorized opted-in deletion through native maintenance. The installed
node route passes the independent signed HTTP schedule and shared Zig client
read, including a discarded creation reply, restart, permanent attempt fence,
current revocation and an unlimited-retention neighbor. The seven backend
payload failure/integrity tests pass in `ReleaseSafe`; the protocol package
passes 60 tests in `Debug`, and all 18 reflected contract checks pass. The full
Station local launcher passes bootstrap, registry/call/Arrow exchange, worker
replacement, upgrades and persistent restart without changing deadlines. The
Document local recovery schedule passes with a one-page recovery cache.
Committed-source fast qualification passes all 39 selected checks at
`9cc0c99c6403`. One concurrent installed SQL run failed during authorization
bootstrap, before SQL submission; its original installation subsequently resumed
to readiness with identical binaries. Preserve that failure while diagnosing
contention and qualifying the installed lifecycle. These results do not close
P1.4 or establish the final common-revision acceptance gate.

A serial rerun of the installed direct SQL schedule passes direct CRUD, schema
and namespace lifecycle, stopped application workers, stale preparations,
dependency protection, abrupt owner restart and original outcomes after name
reuse. The earlier bootstrap failure remains recorded; a later successful run
does not establish its cause.

The obsolete Station Table index cache in `transit-query.Interactive` and its
unused `TableAuthority.Source.tableIndexCache` forwarding method are removed.
The general query path no longer reserves eight native Table index-node buffers
per interactive reader. Twelve selected query checks pass, including KV and
Document source semantics and current Table caller authentication. This removes
an unused adapter only: the active private-turn `TableBridge` and its SDK
consumers still require P1.5's atomicity-preserving migration or removal.

The retained caller audit identifies the following migration units for
[milestone 6](06-streams-queues-and-durable-runtime.md#inherited-station-cutover-obligations).
These remain active interfaces, not aliases for the direct catalog:

| Owner | Retained callers and obligation |
| --- | --- |
| [Station exports](../../packages/zig/transit-station/src/root.zig) | `TableCreation`, `TableWrite`, `TableStatement`, `TableReader`, `TableData`, `TableCandidate`, `TablePages`, head/history/change records, ALTER and cleanup implement private KV-backed Tables. Replace the family together; keep unrelated native KV/Document behavior intact until its own replacement. |
| [Private query capture](../../packages/zig/transit-station/src/Query.zig) | Captures through `TableReader` under native read versions and stores result progress/fragments in bounded turns. Rebind source retention, capture/publication and result cleanup explicitly; removing the Table reader alone breaks this caller. |
| [Foreign turn actions](../../packages/zig/transit-station-bindings/src/GrowingActions.zig) and [Table bridge](../../packages/zig/transit-station-bindings/src/TableBridge.zig) | Public `turn.table`, creation/mutation, retained-source Table reads and query actions feed the language SDKs. The direct catalog's `DirectTableBridge` is a different owner and must remain. |
| [SDK examples](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/examples/station-sdk/README.md) and [installed consumers](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/tests/sdk/README.md) | Table services persist input/queue progress, then stage mutations and outcomes through private turns. Migrate their exact retry, retained-version and output assertions to the transaction-backed replacement; do not simply delete conformance coverage. |
| [Station metadata](../../packages/zig/transit-station/src/Metadata.zig) | Decodes private `TableHead` records for inspection. Move reflected metadata, bindings and Board interpretation with the stored-format cutover, preserving current read-only access. |
| [Private query schedule](../../tests/query/execution/growing_query.zig) and [Station Table tests](../../packages/zig/transit-station/src/table_pages_test.zig) | Preserve source/cursor identity, retained values, finite staging, atomic publication, crash/retry and current-authorization assertions in identified replacement checks before retiring the old fixtures. |

The general [query Table reader](../../packages/zig/transit-query-direct/src/DirectTableScan.zig)
already uses `DirectTableReader`; matching the word `Table` does not identify an
actor-backed storage dependency. SQL account coordination is a separate,
explicit D5 handoff even though its eventual target writes already use the
direct Table owner. P1.5's final acceptance still requires the affected current
caller qualification, rather than treating this inventory as executed evidence.

The physical-disk `just test local-owner-recovery` schedule also loses the
native journal sync acknowledgment for an atomic turn that changes one KV
resource and immutable block, retains the previous read version, consumes its
input, and records output/effect intents. Exact retry after in-process owner
replacement and another process restart preserves one receipt, both block
versions, two consumed inputs and one still-pending output/effect pair. The
existing allocation-queue fault and three-reopen-budget checks also pass. This
qualifies native acceptance and replay, not connector dispatch. The current
`ed98a1fb` resource matrix additionally passes named provisioning/dependency
faults, all 139 KV/Document resources and original receipts after SIGKILL, and
the Document worker/node crash schedule with a one-page recovery cache.
[Source-attributed execution and limits](../history/qualification/storage.md#installed-named-resources-and-native-owner-recovery--2026-10-27)
close P1.4; complete SDK and final clean qualification remain P8 work.

### P2 — Make point flushing automatic and inspectable

Owners: local Table host/service, `TablePartition`, shared storage settings and
the installed server configuration.

- [x] P2.1 Discover eligible partitions through bounded persisted directories,
  including after restart and for Tables absent from a resident cache. Use a
  bounded worker set and fair resumable enumeration; do not allocate a queue or
  owner for every durable Table. Define lock order with catalog/policy changes.
- [x] P2.2 Implement configurable pending-byte/row and maximum-age triggers
  with explicit work/time/memory limits. Select numeric defaults from P0/P2
  measurements and publish them before enabling the default. WAL acceptance
  remains the durability boundary; ordinary INSERT does not wait for a flush.
- [x] P2.3 Reuse one bounded `TablePartition.flush` unit per selected turn of
  the maintenance scheduler. Publish its exact replacement through the Table
  WAL, preserve the logical change frontier and return capacity to foreground
  work between units. This scheduler is direct runtime work, not Station actors.
- [x] P2.4 Preserve pending work through crash or uncertain publication. Reopen
  when required and inspect accepted coverage before retrying; never infer
  completion from staged objects. Reserve control capacity and surface disk,
  quota or persistent failure without silently dropping accepted rows.
- [x] P2.5 Expose the minimal shared observations from P0 and a deterministic
  qualified flush trigger/configuration for tests. An inspection starts no
  maintenance. A requested flush has a target cut and inspectable completion;
  continuing writes cannot make its completion criterion move forever.

**Gate:** public SQL point writes are visible and survive restart before flush;
crossing the documented trigger produces verified segment-backed rows, which
also survive restart. A pre-flush pin reads its original rows throughout.
Exercise competing Tables, a hot writer, paused I/O and quotas without losing
control progress. Do not count private orphan segments as accepted data.

The bounded discovery/fixed-cut foundations are committed at `f354ade44`.
Focused tests pass fixed high-water enumeration, current-policy cursor fences,
late writes, old pins and lost flush replies. The live maintenance integration
is being qualified: a selected small Table flushed in 128 ms with 29,396,604
private peak bytes, but a real-node 256-row unit exceeded the five-second
maintenance deadline on physical disk. Keep that failure; thresholds alone do
not bound a turn's work. The candidate now separates eligibility thresholds
from a 32-row work limit. That candidate passes the real signed node proof on
physical disk: 258 WAL rows across three competing Tables become 10 independently
verified segments in 12.701 seconds including owner restart, with the installed
two-second per-turn deadline. This fixture uses a 50 ms scheduler interval; it
does not measure the installed server's one-second interval. Original WAL pins
and later segment-backed pins both survive another abrupt restart. The original
failed preparation separately recovers with identical binaries and exact saved
operation identities. The cause of that earlier preparation failure is unproved.
The installed SQL schedule also passes WAL-only point readback, abrupt restart
with flushing disabled, and automatic relocation after removing that explicit
override. The remaining WAL row has accepted segment coverage 0.822 seconds
after readiness; that observation is not a latency distribution. All existing
CRUD/DDL, namespace, stale-preparation, stopped-worker, RESTRICT, restart and
name-reuse checks pass in the same run. `transit server` now enables flushing;
bare nodes still require explicit configuration. The paused-private-I/O check
passes: a native storage-fence publication progresses while a Table's private
object sync is paused, the stale flush fails before acceptance, and a later fair
turn preserves and flushes the pending row. Original receipts and pins survive
restart. The competing-Table schedule also observes both small Tables completing
while the large Table still has pending rows; all 258 rows then have verified
segment coverage and survive restart (10.285 seconds including owner restart).
Shared storage observations and explicit fixed-cut units have passing focused
denial, partial-count, later-write, original-receipt and lost-reply checks.
An explicit flush executes one bounded unit and returns accepted coverage; it
does not acknowledge an asynchronous work request or create a second durable
queue. Callers retain the original target while automatic work may also fulfill it.

### P3 — Project compatible schema changes lazily

Owners: [TableDeclaration](../../packages/zig/transit-storage/src/TableDeclaration.zig),
[TablePartitionRecord](../../packages/zig/transit-storage/src/TablePartitionRecord.zig),
[TablePartition](../../packages/zig/transit-storage/src/TablePartition.zig),
Fuze schema/evolution/readers, catalog and query adapters.

- [x] P3.1 Bind each physical row/segment interpretation to retained immutable
  definition and stable column identities. Specify bounded mapping lookup and
  retention across repeated edits; do not make read cost or resident state grow
  with an unbounded schema ancestry chain. Update the collector's dependencies.
- [x] P3.2 Qualify D3's exact edit matrix. Publish compatible definition changes
  without traversing/re-encoding all rows; preserve old cuts, old operation
  receipts, default-at-add semantics and rename/drop/recreate identity.
- [x] P3.3 Apply the same projection to WAL rows, segments, point/key-range reads,
  filtered scans and predicate writes. Evaluate filters and pruning under the
  requested logical definition and declared collation; historical physical
  metadata may prune only where the mapping proves it sound.
- [x] P3.4 Normalize selected groups during later bounded flush/compaction,
  preserving identities, logical change positions, history and old readers.
  New writes use the new definition. Missing/corrupt interpretation fails;
  guessing the current schema is forbidden.
- [x] P3.5 Check repeated ADD/default changes/rename/DROP, NULL versus missing,
  denied or revoked reads, old receipts after ALTER, and restart between DDL
  acceptance and physical maintenance. Compare results against an independent
  eager projection oracle.

**Gate:** supported compatible ALTER does no row-count-proportional rewrite on
the interactive path, measured through storage counters. Mixed old/new physical
data returns exact values under both retained and current interpretations.
Unsupported edits have explicit unchanged bounds or refusal, not partial DDL.

The pure `TableSchemaProjection` foundation maps exact physical/logical schemas
by stable column ID and requires explicit frozen initial values. Focused checks
cover original and intermediate physical rows, repeated default changes, dropped
column name reuse, NULL, incompatible layouts and validation of dropped values.
`TableEvolution.canProject` classifies the approved narrow edit matrix. The live
Table owner now uses a paged physical-schema directory with live-locator counts
and a separate active column-origin directory. The final locator removal drops
the current physical mapping; old roots keep their exact dependencies. This
avoids permanently accumulating unused schema mappings after normalization.
Focused storage checks pass metadata-only ALTER over 1,028 segment rows (three
object range reads, two staged index pages, no segment reads or row-index changes), mixed
WAL/segment reads, repeated defaults/rename/drop/name reuse, original receipts,
retained point/range/filtered reads, predicate writes with lost replies, disk
restart and bounded normalization. The collector follows both new directories.
An isolated collector walk preserves both interpretation dependencies without
receipt/history roots masking missing edges. Allocation-failure enumeration
preserves the original head before acceptance and performs no fallible visibility
allocation afterward. The mandatory root directories and revision-bearing row
locators use shared definition
`654ca199c506604af21873605129e34e18c1c349a42643ece06ed0da9dca7a93`;
native/binding/browser contracts and independent binary/signing fixtures are
regenerated together. All 39 fast and 18 contract checks pass. The installed SQL
schedule passes mixed WAL/segment schema edits, frozen defaults, name reuse,
restart before flushing, and exact projected values after default automatic
flushing (0.987 seconds after readiness, not a latency distribution). The same
run passes namespace lifecycle, stale preparation, RESTRICT and original
outcomes. The native collector composition also passes with 1,165 graph steps
and one confirmed unreachable allocation reclaimed; current-policy, quota,
paused-private-I/O/control progress and retained receipt/pin checks pass in the
same schedule. The selected physical flush uses 29,396,584 peak private bytes
and 127 ms. These are scoped observations, not the final common-revision
performance gate.

### P4 — Schedule archival, checkpoints, compaction and collection

Owners: [GrowingMaintenance](../../apps/transit-node/GrowingMaintenance.zig),
local node composition, `TablePartition`,
[DirectStorageGraph](../../packages/zig/transit-catalog/src/DirectStorageGraph.zig)
and the backend's native/direct/payload maintenance owners.

- [x] P4.1 Extend the live scheduler with independently bounded work classes
  for Table archive/recovery checkpoints/compaction and native/direct collection.
  Resume accepted progress after restart, including an unfinished collection;
  do not start a replacement pass over an incomplete durable one. Record source
  allocation activity separately from collection's own mark pages, retained-item
  carries and FIFO progress. Persist the activity covered by a completed pass so
  bookkeeping cannot trigger collection forever. Finish physical inventory WAL
  cleanup before starting another eligible pass.
- [ ] P4.2 Qualify [retained history across restart](#retained-history-across-restart).
  Require uninterrupted snapshot-to-tail coverage, original receipts and
  exact old and current rows after physical maintenance. Check explicit Table
  history expiry at the component boundary and opted-in Stream expiry on the
  installed server.
- [x] P4.3 [Collect unreachable objects across restart](#collect-unreachable-objects-across-restart).
  Pair known orphans with protected native and direct objects in the
  [collection schedules](../../tests/storage/local/direct_collection.zig).
  Hold a pre-flush pin across owner loss. Retain projection metadata, catalog
  history, pending operations, original receipts, captured roots and independent
  payload ownership. Interrupt marking, reader grace, persisted delete intent
  and inventory advancement. Require a complete graph, current authority,
  creator/reuse checks and accepted epoch and time fences before deletion.
  On installed disk, wait through the real reader grace and prove reclamation
  of both orphans while every protected value remains readable. Releasing one
  pin leaves other retention obligations intact.
- [ ] P4.4 Bound CPU, bytes, allocations, outstanding I/O and total concurrent
  maintenance memory across **all active direct owners in `DirectStorageGraph`**
  (`TablePartition`, `KVPartition`, `StreamPartition`, `QueuePartition`—including
  `.tack` and `QueueTimeRun` merges—`DocumentPartition`, and catalog/dataflow
  `TXR1`/`CPR1`/`SOR1`/`DFR1` records), not only `TablePartition`. Test aggregate
  budgets across many multi-workload partitions and foreground readers, not just
  each component's allocator. Back off failures without a busy retry loop or
  permission bypass; retain enough control reserve to recover. Qualify compaction
  eligibility and total bytes rewritten for packed segments, sparse updates and
  deletes. Select useful compaction work through bounded metadata inspection
  before relocating rows, preserve restartable progress over skipped candidates,
  and measure foreground latency and segment/write amplification. Keep Decision
  D1's WAL-published `TablePartitionRecord.Root` and paged `TreeStore` indexes
  intact to close Milestone 3; the cutover from per-turn global `TreeStore`
  (`TDIX`) B-tree row indexes to a leveled LSM `.tseg` manifest with sparse
  fence footers, Split-Block Bloom filters and WiscKey value separation is owned
  by [Milestone 11](11-indexing-and-access-paths.md) and
  [Milestone 15](15-data-structures-and-performance.md).
- [ ] P4.5 Exercise process death during archive, checkpoint,
  [flush](#recover-an-interrupted-table-flush),
  [compaction](#release-a-pin-during-compaction) and deletion.
  Test races with policy changes, pin release, new allocations and reuse.
  Inject corrupt metadata, clock failure, I/O errors and quota refusal.
  Compaction must preserve logical history and computation freshness.

Extend the [storage fault schedules](../../tests/storage/README.md)
for P4.5. Inject a failure before and after each publication. On reopen the
original target must be pending at verified progress or durably complete.
Missing coverage, corruption, unavailable time or lost authority must block
unsafe progress. After restoring the prerequisite, require bounded convergence
without a second publication of the logical change. Run `table-archives`,
`table-checkpoints`, `table-compaction`, `local-storage-faults`,
`local-native-collection`, `local-data-collection` and `storage-io-faults`.
Keep the controlled-clock [node checks](../../apps/transit-node/local_collection_test.zig)
distinct from the installed test.

#### Retained history across restart

At [`b7d720f57`](https://github.com/spoke-sh/transit/tree/b7d720f57268c4dab439d36c0f3aca259bce95bb),
the [first installed proof](#first-installed-proof) checks row placement. The
[signed receipt test](../history/qualification/verification.md#table-receipt-retention--2026-12-19)
separately follows an INSERT through checkpoint replacement, trim and collection
on a private node. P4.2 joins installed SQL writes to the signed Table history
reader. Comparing only the initial and final value would miss both updates.

The [installed qualification record](../history/qualification/storage.md#installed-table-history-and-stream-expiry--2026-12-20)
covers [history replay](../../tests/interfaces/installation/server_direct_history.py)
and [Stream expiry](../../tests/interfaces/installation/server_direct_expiry.py).
The checks below distinguish observed behavior from the open comparison.
P0.5 found no changes to v1 operations, signing inputs, stored fields, generated
bindings or installation formats. The shared definition stays unchanged.

- [ ] **P4.2a — Establish the control.** Complete review unit 1 on a clean,
  matching ReleaseSafe installation. Keep the [December control failures](../history/qualification/storage.md#installed-sql-row-placement-and-reply-recovery--2026-12-19)
  and [subsequent hosted and local runs](https://github.com/spoke-sh/transit/pull/506)
  distinct. Use the [disk coordination rules](../../tests/runner/README.md#concurrent-local-disk-proofs)
  for the repeated P0 runs. Record the runtime and driver separately. Expect
  a test-only change with unchanged v1 operations, storage, signing, bindings
  and configuration. Recheck P0.5 against the actual diff before sign-off.
- [x] **P4.2b — Freeze the reader and expected changes.** Add a fresh case to
  [`server-direct-tables`](../../tests/interfaces/installation/server_direct_tables.py)
  using `LifecycleFixture` and the [independent row verifier](../../tests/interfaces/installation/server_direct_projection.py).
  Preserve the existing default-flush and schema case. Start with flush,
  archive and compaction disabled. Use the [local SQL client](../../tests/interfaces/sql_sessions/local.py)
  to submit each statement with a token saved before dispatch. Insert
  `(1,10), (2,20)` into `items` and retain the ordinary WAL snapshot.
  Read storage again after pinning. Use a
  distinct owner for [`retain_history`](../../contracts/DIRECT_TABLE_V1.md#retained-reads-and-binary-payloads)
  at that exact partition and frontier. The snapshot's `current` selection is
  invalid for a history lease. Save the handle, `history_start` point,
  commitment, definition and original row identities before changing either row.

For each statement, join its account operation to the Table binding, position and
receipt through [operation inspection](../../tests/interfaces/installation/server.py).
Compare terminal counts and exact rows with the following expectations. Resolve
uncertainty by the saved token. Never submit a replacement write.

| SQL action in order | Matched / changed | Rows at the accepted point | Reader boundary |
| --- | --- | --- | --- |
| Insert both keys | 2 / 2 | `(1,10), (2,20)` | Complete the initial snapshot, with one row per page |
| Set key 1 to 11 | 1 / 1 | `(1,11), (2,20)` | First update under the original row identity |
| Set key 1 back to 10 | 1 / 1 | `(1,10), (2,20)` | Distinct receipt and later `changed_lsn` |
| Set key 1 to 10 again | 1 / 0 | `(1,10), (2,20)` | One acceptance with unchanged `changed_lsn` |
| Delete key 2 after fixing the first tail and archive target | 1 / 1 | `(1,10)` | Only the second tail includes the delete |

- [x] **P4.2c — Interrupt physical work.** Change only the named
  [maintenance settings](../handbook/reference/configuration.md#immutable-storage)
  on retained restart. Poll signed [storage observations](../../contracts/DIRECT_TABLE_V1.md#physical-storage-observations-and-fixed-flush-targets)
  under a fixed deadline per phase. Record the last observation on timeout.
  After each boundary, SIGKILL the manager, join its children and reopen the
  same directory with the relevant class disabled. Check accepted progress,
  original receipts, the WAL snapshot, `history_start` and current SQL rows
  before resuming. Keep the logical history floor at zero throughout.
  If work raced the stop, require the same target with monotone progress or
  proof that its source completed. Record missed boundaries as incomplete.

| Boundary | Required independent observation |
| --- | --- |
| Flush | Enable flush alone after the no-op. Verify key 1's replacement and key 2's flushed row occupy distinct live segments. Pin that cut. |
| Compaction | Enable compaction and require a merge. Extend the one-row segment verifier to check both identities, ordinals and values in the referenced output. Verify both older pins keep their placements and `changed_lsn` stays fixed. |
| Archive target | Freeze the first tail's exclusive `through` from `pin_status`. Enable archive with `work_frames = 1`. Capture `source_lsn` and `through_lsn` on the first active target. Issue the delete while that target is paused. |
| Archive publication | Resume the same target. Check that `archive_through` reaches its original cut and record the publication's `checkpoint_lsn`. The next pass must cover the delete. |
| Recovery checkpoint | Require `recovery_through >= checkpoint_lsn`. Verify the [capsule](../../contracts/TRANSIT_STORAGE_V1.md#table-recovery-checkpoints) selected by the latest accepted root against the partition, definition, frontier, length and digest. Require the target to clear with its original source covered. |
| WAL cleanup | Adapt the [WAL metadata checks](../../tests/storage/tables/token_retention.py) to the resolved native directory and observed partition. With the owner stopped, verify the checksum and `cleaned <= floor <= archive_through < next_lsn`. After the final pass require `cleaned == floor` covering the delete, with `history_floor == 0`. |

Trim can progress independently as soon as the archive covers a prefix. A
[partially covered WAL file](../../contracts/TRANSIT_STORAGE_V1.md#local-wal-persistence)
can remain. Use the [segmented disk faults](../../tests/storage/local/local_storage_faults.py)
to prove actual whole-file removal and interruption within publication.

- [x] **P4.2d — Replay both intervals.** Resume the original lease after trim.
  Read `history` one frame at a time from the original point up to the saved
  first bound, then from there to a second `pin_status` position frozen after
  cleanup. Require `next` to advance by
  `scanned` without crossing `through`, including on empty physical pages.
  Resolve every point with `history_source` and exhaust `history_scan` against
  the expected rows above. Match the receipts in order, exactly three logical
  entries then one. Interrupt delivery after one row of the first update and
  replay from the last complete reader checkpoint. Test the verifier with
  a missing middle update, duplicate receipt, substituted point and truncated
  final page. Each must fail even when the final SELECT agrees. Revoke
  SELECT, require denial even for an empty interval, then restore and reopen
  the same point. Release the lease, verify historical reads fail and both
  independent snapshots still read correctly, then release them.
- [x] **P4.2e — Verify expiry at each owner.** Rerun the [Table floor tests](../../packages/zig/transit-storage/src/table_partition_test.zig)
  for missing coverage, `TableHistoryPinned` beyond the oldest lease, advancement
  after release, lost reply and `TableHistoryExpired` below the floor even for
  an empty range. Keep [explicit Table expiry](../handbook/reference/retention.md#checkpoints-trimming-and-cleanup)
  at the storage component. In a separate `server-direct-tables` case, declare
  two single-partition [Streams](../handbook/reference/sql/streaming.md#stream-and-queue-declarations)
  without groups, one with `retention = '1s'` and one unlimited. With flushing
  and archival disabled, append the same two rows to each and retain both
  finite reads. Enable flushing and poll signed [Stream observations](../../contracts/DIRECT_TABLE_V1.md#stream-payload-and-consumer-progress)
  under a fixed deadline until `retained_from` reaches 2 only on the timed
  Stream. With the server stopped, verify the accepted
  [expiry record](../../packages/zig/transit-storage/src/LogPartitionRecord.zig)
  binds the original append and its trusted lower time bound is at least
  1,000 ms past the append's upper bound. Missing [trusted time](../handbook/reference/streams.md#declarative-streams-and-queues)
  leaves the expiry check incomplete. After restart, require a fresh signed
  read from offset zero to return `HistoryReclaimed` on the timed Stream and
  both rows on the unlimited one. Verify the original append receipts and
  retained rows on both, then release all reads.

**P4.2 acceptance.** Run `just test NAME` for `server-direct-tables`,
`server-direct-faults`, `direct-table-maintenance`, `table-archives`,
`table-checkpoints` and `table-compaction`. The last three include
`local-storage-faults`. Keep [typed history replay](../../tests/storage/tables/direct_table_history.zig)
and `token-retention` in the signed `direct-table-service` control. Register
the installed coverage alongside `STORAGE-04`–`STORAGE-06` in the
[invariant inventory](../../tests/verification/invariants.json). Apply the
[validation gates](#validation-and-delivery-gates), including affected clean
`installation-ui` and `storage-query` lanes on committed HEAD. Link the
observed cuts, ordered receipts, recovery results, failed attempts and cleanup
in [storage qualification](../history/qualification/storage.md). A missing
transition, timeout or unresolved operation keeps P4.2 open. Hand the verified
retained roots to P4.3. Collection, the wider P4.5 faults, matched performance
and P8's common candidate remain separate gates.

#### Collect unreachable objects across restart

An application holding an old Table read must still see its original rows
after the installed server removes unrelated immutable objects. Prove this
with one fresh local installation and one automatic pass per collector.
Use the [retained graph](../handbook/internals/storage-runtime.md#retained-graph-obligations)
and [collection contract](../../contracts/TRANSIT_STORAGE_V1.md#local-direct-data-collection)
to decide what can disappear. The [installed driver](../../tests/interfaces/installation/server_direct_collection.py)
changed only fixture settings for the [local pilot](../history/qualification/storage.md#installed-collection-with-retained-table-history--2026-12-20).
That change preserved the v1 operations, stored formats and shipped defaults.
The later [Table reset cutover](../history/qualification/verification.md#single-table-reset-on-local-disk--2026-12-20)
changed the shared definition. Start from a fresh installation built with
the candidate's [definition](../../packages/zig/transit-protocol/src/Growth.zig).
Use any retained installations and saved requests only with their matching build.

- [x] **P4.3a — Identify each allocation independently.** Share the
  [marker and checkpoint checks](../../tests/storage/local/collection.py)
  and [WAL reader](../../tests/storage/local/wal.py)
  across the disk tests. Validate the bounded, checksummed
  `.native-collection` and `.data-collection` records against the installed
  definition and genesis. For each candidate, record the inventory owner,
  cursor, epoch, key, length and digest. Verify the matching allocation
  marker, descriptor, immutable bytes and any checksum sidecar before the
  pass. Derive paths and epochs from the fixture. Reject a substituted key,
  mismatched digest, corrupt checkpoint or missing initial allocation.
  Keep these private observations in the test driver.
- [x] **P4.3b — Prepare one retained installation.** Freeze the P0 runtime
  and driver identities separately. Reuse [LifecycleFixture](../../tests/interfaces/installation/server_direct_tables.py)
  and split [history replay](../../tests/interfaces/installation/server_direct_history.py)
  from handle release so the original short case still runs independently.
  Keep `storage.maintenance.collection_every_records` above the seed workload
  on every reopen. Check the resolved node settings and that neither pass
  started. Run the P4.2 two-row sequence through physical WAL cleanup. Save
  the signed native caller identity, original operation tokens, observed
  tail bounds, WAL snapshot, pre-merge and merged segment pins, history
  lease and [verified row placements](../../tests/interfaces/installation/server_direct_projection.py).

  Stop the server and join all children. The
  [test-only Zig helper](../../tests/storage/local/installed_collection.zig) must open
  only this fixture's existing local backend with matching genesis and
  definition. Recover the current epoch. Follow the [staging example](../../tests/storage/local/local_native_collection_faults.zig)
  to write one unique block through `PageStore` and one unique
  `table-segments/*.tseg` through `Backend.put`. Publish neither into a
  logical root. Verify both inventory entries with P4.3a. Preserve an
  unrelated object outside collectible namespaces as a control. Never
  bootstrap over the installation, inject time or edit storage files.
- [x] **P4.3c — Interrupt automatic collection.** Lower the threshold to
  one on retained restart. Let [LocalCollection](../../apps/transit-node/LocalCollection.zig)
  accept each fence. For each owner independently, save the cut position
  and epoch, pre-fence `source_activity`, `inventory_end` and `grace_until_ms`.
  Require the candidate's cursor below that end and its epoch before the cut.
  SIGKILL the manager during marking and again during reader grace. Join
  its children and reopen the same directory each time. Restore the high
  threshold on the first restart after both passes start. Require the same
  targets and monotone durable progress even if the owners reach different
  phases. Record the last verified state on timeout.

  | Boundary | Required observation |
  | --- | --- |
  | Mark | The owner's candidate stays intact. Require completed native traversal for the block and complete direct discovery with no queued or active graph work for the segment. |
  | Reader grace | Observe intact bytes before the deadline. Verify the deadline against the accepted fence time's upper bound plus five minutes of snapshot life and 60 seconds of request grace. Check the persisted native time floor beyond it before sweep. A later time fence preserves the original target. |
  | Sweep and completion | Match the delete intent for each orphan to its saved allocation and cursor. After a joined stop, require the corresponding descriptors, payloads, sidecars and markers absent, both FIFO cursors through their fixed ends and both passes complete without abort. Check bounded inventory WAL cleanup separately. |

  Use the real installed clock and scheduler. The [fixture](../../tests/interfaces/README.md#installed-collection)
  shortens the interval between bounded steps while the installed node
  marks and sweeps. Keep the manager's one-second interval during grace,
  synchronous writes and the two-second operation limit.
  A sleep, aggregate byte count or later successful pass cannot prove
  these transitions. If marking
  consumes the whole grace period, record the missed boundary and use a
  smaller seed for that observation while retaining the full readback case.

The [disk fault driver](../../tests/storage/local/local_native_collection_faults.zig)
stops on both sides of intent publication. The
[node test](../../apps/transit-node/local_collection_test.zig) withdraws
authority and time during grace and after reopening with a pending deletion.
See the [observed outcomes](../history/qualification/storage.md#interrupted-local-collection-and-fixed-cut-table-flush--2026-12-21).

- [x] **P4.3d — Interrupt deletion before the first unlink.** Extend the
  existing [SIGKILL schedules](../../tests/storage/local/local_native_collection_faults.py)
  for both owners and both payload sizes. Stop setup in `sweep` with the FIFO
  cursor on the known orphan. Arm the child's rename hook for the matching
  collection checkpoint only. Kill and join a fresh child at each stop.
  Compare the original cut, fixed end, allocation and files using the
  [independent reader](../../tests/storage/local/collection.py) before recovery.

  | Stop | State required on disk | Next authorized step |
  | --- | --- | --- |
  | Just before checkpoint replacement | `sweep`, no pending item, original cursor and intact bytes | Select the same allocation and persist its intent before any removal |
  | Just after replacement | `deleting`, exact pending cursor, key, epoch, length and digest, intact bytes | Resume that intent under the creator fence and recheck the marker |
  | Existing stops between unlinks | Same intent and cursor, with only the expected prefix of descriptor, payload, optional checksums and marker removed | Finish the remaining unlinks and consume once |
  | After FIFO consumption, before checkpoint replacement | Old intent, files absent and cursor advanced by one | Honor the advanced cursor without consuming the next item or releasing quota twice |

  In the node test, reopen each owner with its orphan pending. Separately
  revoke the maintenance grant and fail the clock before the next
  [scheduler step](../../apps/transit-node/LocalCollection.zig). Require
  denial or clock failure with the pending checkpoint, consumed prefix and
  candidate bytes unchanged. Restore the prerequisite and finish the same
  pass. Grant changes can append allocations beyond the fixed end. Check
  that those remain eligible and that bookkeeping alone returns to idle.
  Retain the controls that block sweep until both the trusted lower bound
  and the persisted time floor exceed the grace deadline. Keep controlled
  time separate from the installed six-minute grace.
- [x] **P4.3e — Qualify the registered case.** [#511](https://github.com/spoke-sh/transit/pull/511)
  added `server-direct-collection` to the [build](../../build/checks.zig),
  [Just tasks](../../tasks/test.just), [installation-ui lane](../../tests/runner/suite.json)
  and [STORAGE-01](../../tests/verification/invariants.json). Reuse that
  single entry and its phase deadlines. On failure retain the last verified
  cut, phase, cursor and pending identity per owner. Compare disk wait, execution
  and total lane time separately under [exclusive admission](../../tests/runner/README.md#concurrent-local-disk-proofs).
  Review scheduling if the lane exceeds its budget. Preserve the shorter
  regression tasks, synchronous writes and existing deadlines.

#### Recover an interrupted Table flush

The [disk harness](../../tests/storage/local/local_storage_faults.py)
extends the [in-memory lost-reply case](../../packages/zig/transit-storage/src/table_partition_test.zig)
to process death between staging the segment and accepting replacement row
locations. The caller retains the [exclusive target](../../contracts/DIRECT_TABLE_V1.md#physical-storage-observations-and-fixed-flush-targets)
across reopens of the same [Table partition](../../packages/zig/transit-storage/src/TablePartition.zig)
used by automatic maintenance.

- [x] **P4.5a — Add a fixed-cut disk case.** Extend the
  [Zig child](../../tests/storage/local/local_storage_faults.zig) and its
  Python parent. Reuse `table-init` on partition 17 with one resident page.
  Key 1 arrives at WAL LSN 0, its pin at 1 and key 2 at 2. Save the exclusive
  cut at 2 before the second insert. Call `flushThroughRows(2, 2, guard)`
  so both rows fit the budget and only the cut excludes key 2. Return each
  key's placement, pending rows and oldest LSN, both original receipts,
  pinned row and logical frontier from a fresh owner.
- [x] Probe only the number of staging syncs before the final guard.
  Reuse the parent's bounded stop handshake and require actual SIGKILL at
  every staging sync, before acceptance, during the partial WAL write,
  after each acceptance sync, at metadata publication and before the reply.
  Independently deny the final guard after staging and require no acceptance.
  Derive the expected state from the stop, never from the child's result.

| Recovered state on this one-frame-per-file fixture | Exclusive tail / next segment | Current locations for keys 1 and 2 | Complete pending count / oldest LSN | Rows moved by retry at 2 |
| --- | --- | --- | --- | --- |
| Staging, denial, before append or torn frame | 3 / 1 | WAL 0, WAL 2 | 2 / 0 | 1 |
| Complete synced frame, including recovery beyond stale WAL metadata | 4 / 2 | Segment 1, WAL 2 | 1 / 2 | 0 |

- [x] Reopen before retry. Repeat the original target, reopen again and
  require zero work and a stable tail of 4. In both paths the pin reads key 1
  from WAL 0, current values remain 1 and 2, `changed_lsn` stays 3 and the
  history floor stays zero. Read history through the **recovered tail**,
  including the physical frame. Require exactly the two original logical
  receipts at positions 1 and 3. Feed the verifier a substituted later cut,
  duplicate publication and staged file presented as accepted coverage.
  Each must fail even if both rows still read correctly. This schedule
  tests process death on local disk. The installed driver separately checks
  automatic work. Neither simulates host power loss.

#### Release a pin during compaction

The [installed history test](../../tests/interfaces/installation/server_direct_history.py)
keeps the old segments pinned until after the merge. The
[disk schedule](../../tests/storage/local/local_storage_faults.py) exercises
explicit compaction and an automatic pass whose one-row budget skips both
dense inputs. Keep both controls. Add a two-row automatic pass that has to
move the rows. The [Table owner](../../packages/zig/transit-storage/src/TablePartition.zig)
serializes publications. Exercise both orders between bounded units without
introducing a second writer or a production fault hook.

- [x] **P4.5b — Preserve an independent reader.** Extend the
  [disk child](../../tests/storage/local/local_storage_faults.zig) from
  `table-compact-init`. Partition 17 has keys 1 and 2 in segments 1 and 2,
  with an original pin on key 1. Use `copySnapshot` with a distinct owner.
  Save both handles outside the child. Call `compactionMaintenanceUnit` with
  `rows = 2` to accept the [fixed target](../../packages/zig/transit-storage/src/TableMaintenanceState.zig).
  At exclusive tail 5 require `source_lsn = 3`, `before_segment = 3` and
  `after_segment = 0`. Keep the copy live for the whole schedule.
- [x] In separate directories run the orders below. Interrupt one publication
  per run with the [flush stop protocol](#recover-an-interrupted-table-flush).
  Cover staging syncs, final guard denial, torn append, each acceptance sync,
  metadata replacement and lost reply for release and merge. Reopen before
  continuing. The parent derives which prefix survived from the stop and
  checks it against the recovered root, pin state and row locations.

| Order after target acceptance | Tail 6 | Tail 7 | Tail 8 |
| --- | --- | --- | --- |
| Release then merge | Original released, current segments 1 and 2 | Both current rows in segment 3 | Target cleared, source 3 covered |
| Merge then release | Both current rows in segment 3, original readable | Original released, same merged locations | Target cleared, source 3 covered |

- [x] Finish the specified order, retrying `releaseSnapshot` with the saved
  original handle and resuming the same target. After another reopen require
  an idle maintenance call and an idempotent release at tail 8. Throughout recovery,
  read key 1 from segment 1 through the copy. After release, the original
  must return `TableSnapshotReleased`. Check history through each recovered
  tail, including the physical records. Release the copy after final readback.
- [x] Check the public boundary in a separate arm of `server-direct-tables`.
  Acquire a second signed pin on the separate segments before enabling
  compaction. Use `History.phase` to stop at a non-null target and reopen
  with compaction disabled. Require the same unfinished target, release one
  handle, resume compaction and inspect both handles after restart. Record
  the order from the stopped WAL. A target that completed before the pause
  is a missed boundary. Preserve the existing history lease and both
  [fixed replay intervals](#retained-history-across-restart).
- [x] **P4.5c — Check computation freshness.** Extend the
  [named query schedule](../../tests/query/execution/direct_captured_query.py)
  and its [typed caller](../../tests/query/execution/direct_captured_query.zig).
  With automatic compaction disabled, insert keys 0 and 1 separately on the
  left and flush at each saved cut. Complete the capture and save the
  result identity, source definitions, captured positions and initial
  `changed_lsn` values. Before consuming the result, call
  [`RelationalResult.freshness`](../../packages/zig/transit-query/docs/relational-capture.md)
  under the reader's grant.
- [x] Reopen the same node with compaction enabled. Compare signed
  [projection locations](../../contracts/DIRECT_TABLE_V1.md#retained-projection-coverage)
  before and after the merge. Require two input segments and one new output
  segment with both original identities at distinct ordinals.
  Reopen the original result and repeat the observation before exhaustion.
  Compare the self-join with the independent right Table. Keep the existing
  no-op delete of key 999, real delete of key 1, rename, denial and unavailable
  source controls. The join filters on key 0, so its count stays one even
  when the left source becomes stale. Read the captured output through
  verified terminal completion.

#### Remaining maintenance faults

- [x] **P4.5d inventory.** Compare the [maintenance obligations](#maintenance-contract-verification)
  with the [test recipes](../../tasks/test.just) at
  [the #523 merge](https://github.com/spoke-sh/transit/tree/5a8683af868c131c3e0cb71cc58fe8ba8cf1365d).
  Each of `table-archives`, `table-checkpoints` and `table-compaction` nests
  `local-storage-faults`. Count each distinct stop once. The links to
  qualification history identify executed revisions. Source inspection
  alone leaves the corresponding installed fault open.

| Boundary | What the checks establish | Missing schedule and owner |
| --- | --- | --- |
| Policy or writer changes after staging | [Flush denial](../history/qualification/storage.md#process-death-and-recovery) and [merge denial](../history/qualification/storage.md#both-publication-orders-on-disk) preserve the accepted prefix. [Archive and checkpoint fencing](#publication-fence-results) covers both epochs on disk and native authority separately. | Component races covered. Keep installed regression results separate from the injected changes. |
| Reuse while deletion is pending | [Process stops](../history/qualification/storage.md#process-death-and-recovery) preserve the intent and consume the candidate once. The [direct owner](../../packages/zig/transit-backend-local/src/data_collection_test.zig) preserves newer reuse. The [native owner](../../packages/zig/transit-backend-local/src/collection_test.zig) joins a paused creator. [Node tests](../../apps/transit-node/local_collection_test.zig) refuse clock loss and revocation with deletion pending. [Installed recovery](../history/qualification/storage.md#installed-collection-and-retained-readers) stops during mark and grace. | [Combine reuse and both refusals](#reuse-a-direct-key-during-pending-deletion) on the same installed pass and [verify the two allocation epochs](#pending-deletion-acceptance). |
| Metadata, sync or quota failure | [Collection components](../../packages/zig/transit-backend-local/src/data_collection_test.zig) reject corrupted progress and quota exhaustion. `storage-io-faults` injects disk errors. The [installed workload](../../tests/storage/tables/maintenance.md) observes convergence and retained reads. | Use the [maintenance caller](../../tests/storage/tables/direct_table_service.py) and a test-only storage owner to inject each refusal. Check the blocked target, continued control service, recovery of the original receipts and replacement of a poisoned owner before retry. |

- [ ] After the reuse case, exercise metadata, sync and quota failures.
  Keep P4.5 open until all three rows pass, including the outstanding
  [publication checks](#archive-and-checkpoint-fencing-acceptance).
  Keep [P4.4](#combined-resource-test) behind unit 2.

#### Fence archive and checkpoint publication

- [x] Specify the [recovery states](#archive-and-checkpoint-fencing-acceptance)
  for the original two-row fixture. Compare both receipts, the complete pin
  handle and the accepted prefix. Reject five controls with unchanged values.
- [x] Fence the writer through the real partition 17 WAL after staging.
  Keep the third acquisition for automatic work separate from the second
  acquisition for direct calls. Require stale append rejection and recovery
  before more Table work.
- [x] Repeat with a policy fence and cover both changes during checkpoint
  publication. Verify staged objects before retry and the selected archive
  directory or checkpoint after acceptance.
- [x] Exercise native storage fencing, revocation and a still-authorized
  policy change separately at both publications.
- [x] Record the [test cases](../../tests/storage/README.md#archive-and-checkpoint-publication-after-a-fence),
  [verification owners](../../tests/verification/invariants.json) and
  [qualification limits](#publication-fence-results). Recheck P0.5.

#### Reuse a direct key during pending deletion

Start from [the #525 merge](https://github.com/spoke-sh/transit/tree/87b50ff8aefd59c2224f54250a689b816b90ea6a).
The [direct collector](../../packages/zig/transit-backend-local/src/DataCollection.zig)
records its choice in one step and rechecks the latest marker under the
creator fence in the next. A PUT between those steps can leave the key,
length and digest unchanged while ownership moves to a newer epoch.
[Native block locations](../../packages/zig/transit-backend-local/src/PageStore.zig)
include the candidate epoch and nonce. Keep native deletion as a control
and exercise same-key reuse through the [direct inventory](../../contracts/TRANSIT_STORAGE_V1.md#local-direct-data-collection).

- [ ] **1. Establish the comparison.** Freeze the [P0.1 inputs](#p0--freeze-the-contracts-and-baseline)
  and run the unchanged `server-direct-collection` on synchronous local
  disk. Extend that [driver](../../tests/interfaces/installation/server_direct_collection.py)
  in a fresh installation. Track multiple candidates under one direct
  `Pass`. Preserve the original native block and direct segment for removal
  and `table/untouched.data` for readback. Have the [staging helper](../../tests/storage/local/installed_collection.zig)
  add a distinct unpublished `table-segments/reused.tseg` containing 65,537
  bytes of `r`. Save each FIFO position from the actual append. Derive both
  expected markers and the shared descriptor, payload and chunk checksums
  independently with the [disk reader](../../tests/storage/local/collection.py).
- [ ] **2. Interrupt the installed sweep.** Keep the [mark and grace stops](#collect-unreachable-objects-across-restart),
  real six-minute grace, persisted time fence and high restart threshold.
  Check scheduler health before arming the stop in `resume_node`. During
  sweep with 40 ms between steps, watch for `.data-collection` in `deleting`
  with the original cursor and allocation for `reused.tseg`. Immediately
  SIGKILL and join the node before any further status query. Re-read the
  checkpoint and [committed FIFO](../../tests/storage/local/wal.py) after
  exit. Require the same pending item at the head with all files intact.
  A missed stop, early unlink or advanced cursor fails the run.
- [ ] **3. Reuse the key on the stopped installation.** Add a reuse mode
  to the helper. Check the private path, definition, genesis, saved intent
  and current head on exclusive reopen. Call [`Backend.put`](../../packages/zig/transit-backend-local/src/Backend.zig)
  with the same key and bytes at the recovered storage epoch. Repeat the
  exact PUT and reject different bytes with `ImmutableObjectConflict`.
  Report the before and after inventory heads for independent comparison.
  Leave the native journal head and Table roots unchanged. Never bootstrap,
  edit storage files or run collection in the helper.
- [ ] **4. Withhold each prerequisite separately.** On the same directory,
  use a private node configuration with maintenance and its dependent
  automatic work disabled for signed grant changes. Revoke the configured
  [maintenance principal](../../apps/transit-cli/server/Installation.zig)
  through the root caller. Restart with the scheduler enabled and a working
  clock. Observe denial, stop and join, then explicitly restore the original
  key and permissions through the same control path. Preserve the signed
  request and resolve its original outcome if a reply is lost.

  With authority restored, use the [installed fault role](../../tests/interfaces/installation/node_fault_role.zig)
  wired through [the test build](../../build/checks.zig). Build it alongside
  the ordinary executable and helper from the same revision and definition.
  Supply a failing clock source only for the matching direct intent at
  [`LocalCollection.unit`](../../apps/transit-node/LocalCollection.zig)
  after authorization. Record the selected cursor and `ClockUnavailable`
  privately on each attempt until shutdown. Keep inspection on real time.
  Supply no artificial timestamp, host clock change or shipped fault switch.
  Join every owner before reopening. Keep the two-second operation limit
  and existing phase deadlines across these stops.
- [ ] **5. Finish under the ordinary executable.** Resume both original
  passes with current authority and trusted time. Apply the
  [acceptance checks](#pending-deletion-acceptance) through cleanup and
  another server restart. Keep the newer allocation eligible for a later
  pass. This test gives unpublished bytes no permanent retention right.

#### Combined resource test

Extend the [maintenance workload](../../tests/storage/tables/maintenance.md)
and [server saturation checks](../../tests/runtime/station/server_activation.py)
for P4.4. Keep an installed cohosted SQL run alongside the signed node control.
Use a finite write plan with saved identities, known values and a fixed memory
limit. Exceed resident slots, then increase retained bytes beyond the cache and
the available RAM budget without increasing those limits. Start with the
[recorded 256/1/1-row control](../history/qualification/storage.md#aggregate-local-storage-allocation-admission--2026-11-08)
and its 48-write phase. Retain a corresponding maintenance-disabled writer
run to isolate interference. Freeze row width, retention and hot/cold access
mix for each growth step.

| Exercise in one owner | Required observations |
| --- | --- |
| One hot Table and cold Tables, packed segments, sparse updates and deletes, concurrent retained scans and foreground writes | Demonstrate actual overlap of completed reads, accepted writes and advancing maintenance. Compare bytes examined, retained, skipped and rewritten. Preserve logical positions, small-Table progress and eventual idle convergence. |
| KV and Document roots, Stream append and consumer progress, Queue claims, timers, sidecars and transfers, transaction and dataflow records | Inventory active [graph work](../../packages/zig/transit-catalog/src/DirectStorageGraph.zig) against reachable operations. Exercise live producers where supported and seed other retained roots through their component owners. Require correct retained reads after collection and restart. Check scheduling only for supported classes. |
| Slow HTTP delivery, held typed responses, cancellation, injected quota and disk exhaustion | Demonstrate ordinary refusal with reserved inspection, settlement, pin release and maintenance progress. Join abandoned requests and verify charges return to the retained-owner baseline. Resume original work after capacity returns. Test actual ENOSPC separately from allocator refusal. |

Use [`DirectStorageMemory`](../../apps/transit-node/DirectStorageMemory.zig)
for backing reservations. At the defaults, check ordinary, control, maintenance
and collection against 512, 128, 128 and 64 MiB respectively. Verify the parent
limit at allocation time. Independent peaks cannot establish simultaneous use.
Record per-class CPU time, bytes and in-flight I/O,
allocator attempts and peaks, spill, process RSS and foreground and control
latency separately. Compare maintenance disabled, active and saturated on equal
data. Derive each class's maximum work and concurrent borrowers from its actual
limits. For any uncovered path, add bounded admission or resumable progress at
its owner and a test that exceeds it. Missing resource bounds or unobserved
overlap keep P4.4 open. Use `local-catalog`, `direct-table-maintenance`,
`direct-mixed-transaction`, `server-activation` and the applicable
[capacity proofs](../../tests/storage/README.md).

#### Earlier maintenance evidence

The request probe at `74b555d84` measures up to 9,613,056 live handler bytes at
response time for seven-row scans. `c15ddd1f5` releases request scratch before
transmission; all observed live bytes then equal the independently received
response size, at most 3,335 bytes for scans in the active-flush arm. All six
catalog/maintenance checks and the installed retained-row/restart schedule pass,
including receipt inspection after output allocation fails on an accepted INSERT.
The old exact binaries fail the new lifetime oracle. The
[allocation and lifetime account](../history/qualification/storage.md#direct-request-allocation-and-response-lifetime--2026-10-28)
preserves the additional allocation cost and unchanged observed CPU/latency.
Working peaks in that source remain around 9 MiB; the aggregate admission gate stays open.

At `26051844f`, reclaimable temporary dispatch/catalog owners reduce the installed
active-flush scan peak from 9,229,679 to 2,598,328 bytes, with identical caller,
drivers and configuration. Allocation attempts increase from 5,252 to 56,884
across 624 scans, with no clear CPU, median scan time or node RSS benefit.
All six catalog/maintenance checks, the installed retained-row/restart schedule,
the handbook and all 41 committed-source clean fast checks pass. The
[temporary ownership account](../history/qualification/storage.md#temporary-dispatch-ownership-after-the-sql-runtime-cutover)
preserves the negative control, per-arm measurements and limitations. This
reduces working memory without closing aggregate admission or latency gates.

At `d39d5a2d4`, direct request parsing, private work and successful serialized
responses share a 256 MiB ordinary ceiling, with 128 MiB per request and an
independent 64 MiB Table-control reserve. All seven local catalog/maintenance
tests pass, including refusal of ordinary allocation while original-operation
inspection and pin release retain control capacity. A held response consumes
shared capacity until freed. The
[request admission account](../history/qualification/storage.md#direct-request-admission-and-reserved-recovery-memory)
records exact source and evidence. Installed slow-write/cancellation exhaustion,
combined foreground/maintenance pressure and whole-owner memory remain open;
this partial result does not close P4.4 or the common-revision P8 gate.

The next [installed pressure schedule](../history/qualification/storage.md#installed-slow-clients-and-reserved-recovery)
passes incomplete-body and blocked-response exhaustion, disconnect and request
deadline cleanup, and reserved inspection of the unchanged original operation.
All 2,128 typed calls in its direct Table service schedule pass. Node observations
and configured request budgets share the native contract; these observations
distinguish unavailable data, independently sampled owner counters and durable
Table progress. The rebased combined definition passes clean fast/contract
checks. Whole-owner resources, combined maintenance pressure, matched latency
and final dependent lanes remain required; the installed SQL SELECT conflicts
remain integration blockers owned by the SQL continuation.

**Gate:** the installed owner converges on eligible maintenance under a finite
workload, resumes it after process death and preserves every retained obligation.
Reclaim only objects proved unreachable; storage pressure never authorizes expiry.

Implementation sequencing: first separate bounded WAL cleanup from publishing a
trim floor, then schedule archive/checkpoint/trim and native/direct collection
with independent resumable work classes. Each Table class needs its own catalog
cursor; rotating a class on a single cursor can permanently skip work when Table
count aligns with the rotation. Keep fixed archive and compaction cuts and avoid
maintenance records endlessly triggering further maintenance. Collection resumes
incomplete durable progress before starting another pass, preserves the existing
six-minute reader grace, and publishes the required native time fence before
deletion. Cold owner replay/directory costs remain explicit P5 work; bounded
cleanup alone cannot establish the complete P4 resource gate.

The local native owner now yields between accepted-floor WAL cleanup units and
rotates trim, collection and Table work independently of lifecycle scans. The
target remains fixed until physical cleanup completes; failed or unfinished trim
cannot consume every storage turn. The installed signed service schedule passes
trim, restart and current revocation. Five local catalog/maintenance checks pass,
including a deliberately unfinished trim, an injected trim failure, fair progress
of the other classes, and the existing retained-graph and flush checks. Four
selected backend checks pass bounded native trimming and reopen. Automatic
archive/checkpoint/compaction and collection remain unfinished; these scheduler
and backend results do not close P4.1 or the aggregate resource gate.

The Table component now records bounded archive and compaction targets in each
accepted Table root. Archive work captures an exclusive physical cut and the
foreground/relocation activity that triggered it. Completion requires accepted
archive coverage and a recovery checkpoint covering that archive publication.
Compaction captures an exclusive segment boundary and its original source
activity. Later writes leave both targets fixed. Separate completed activity
frontiers prevent archive/checkpoint bookkeeping and compaction output from
restarting the same work forever. These scalar fields add no independent queue,
visibility decision or retention authority. The shared current-v1 definition is
replaced by `ef7cde665365ee22944e7e6161c32748ec7afbecaaa5dc4e25e4d40ecd47db62`,
after integrating the binary SQL result contract from main, with regenerated
contracts, bindings and independent signing/encoding fixtures.
The four selected package checks pass disk reopen after every unit, lost replies,
late writes, exact current/pinned rows, retirement and fabricated-completion
rejection. All 18 contract checks pass. Live scheduler cursors, installed process
death/convergence and aggregate resource qualification remain open; these
component results do not close P4.

The local owner now rotates separate flush, archive/checkpoint, archived WAL trim
and compaction cursors under one private workspace budget. `transit server`
enables these classes by default. The WAL persists completed physical cleanup
separately from its authorized trim floor, avoiding repeated cleanup after
rotating requests, descriptor eviction or restart. This configuration and WAL
layout use shared definition
`8ff47b20d7761074cdb7c086959a7d205b304477cee8f5d910f9502ab6717675`,
including the merged binary SQL result semantics. Six selected WAL checks cover
bounded work, convergence across 17 partitions, retained suffixes and uncertain
completion publication; 18 contract checks, 14 SQL client checks, 14 SQL protocol
checks and 40 fast checks pass. The five-test disk node aggregate passes: four
Tables settle in 215 units with 33,575,190 peak private bytes, preserving logical
positions, receipts and retained rows. Its later graph collection verifies 122
reclaimed allocations. All 101 storage SIGKILL schedules pass, including cleanup
completion metadata publication and sync. These results qualify this shared
definition; they do not establish the installed maintenance or aggregate P4 gates.

The live executor now also schedules native and direct object collection with
independent cursors. Each persisted allocation FIFO counts source activity
separately from mark pages, retained-item carries and fence bookkeeping. The
scheduler captures that activity before accepting the collection fence, so later
allocations remain eligible for another pass. An unfinished pass resumes before
a new one starts, and completed passes drain bounded FIFO cleanup before idling.
Current maintenance authority, retained roots, creator epochs and the six-minute
reader grace continue to own deletion decisions. This stored-format cutover uses
shared definition
`068aa25ef2626855f313426665bc773ee43efd5e6260183a03753cc368497271`.
All 54 backend checks pass, including the four selected activity checks, eight
deletion sync failures and 35 marking sync failures. The 18 contract checks and
40 fast checks also pass.
The six-test disk node aggregate also passes: automatic collection survives
revocation and reopen, removes both native and direct orphans, and settles after
162 units without further fences or progress writes across repeated idle checks.
The same aggregate retains the Table maintenance and retained-graph assertions
above; the production node builds. Installed process-death/convergence,
foreground contention and aggregate resource qualification remain open. These
results do not close P4.

At shared definition `fe92bb37f7e18a8f4cf00b60ad7d21198b130a623376d87ee92a0bd6108cd388`,
the real-node `just test direct-table-maintenance` schedule passes on physical
disk. Three competing Tables flush 258 WAL rows into ten segments, then settle
archive/checkpoint and compaction after SIGKILL during accepted work. With those
classes disabled immediately after reopen, inspection verifies that each
interrupted target either survives unchanged or has recorded completion. Original
WAL, post-flush and post-compaction snapshots survive another restart. Repeated
inspection observes no further Table publications after the fixed targets finish.
Flush convergence takes 10.344 seconds; archive/compaction convergence and row
verification take 38.233 seconds on this host. These are workload observations,
not latency guarantees. Together with the six runtime checks and collection
fault schedules, this closes P4.1's scheduling/restart scope. This installed
Table schedule uses no trusted expiry clock; the runtime's controlled-clock
collection checks remain distinct from installed reader-grace qualification.
The aggregate resource and broader failure/retention matrix remain open.
The full storage package also passes all 134 tests in `ReleaseSafe` at
`960791aef`, covering the current WAL cleanup and Table maintenance formats.

Selective compaction is delivered at `1b826f09f` under shared definition
`ed98a1fb80bc80e2534856d1eea5caeae705df1bff8e0347aa20009c935f58de`.
Automatic units retain packed/oversized inputs, rewrite whole sparse inputs or
merge two whole adjacent inputs that fit their budgets. Accepted skip progress
survives restart and cannot jump over an unexamined live segment. Ten focused
storage checks, four selected response checks, 18 contract checks and 40 fast
checks pass. The installed physical-disk schedule retains all ten original
segments byte-for-byte through SIGKILL, convergence and three generations of
retained reads. The [qualification account](../history/qualification/storage.md#selective-automatic-table-compaction--2026-10-27)
records the controls, timings and limits. This closes the known healthy-segment
rewrite/splitting flaw. At `e9aee40c9`, all 149 local storage SIGKILL schedules
pass, including 48 new automatic archive/compaction target and skip-progress
publication cases. Aggregate contention, matched foreground latency and the
broader failure/retention matrix still keep P4.4 and P4.5 open.

At `aa8b68bae`, all six local catalog/maintenance checks pass with a new
trusted-clock failure and missing-clock case while both collectors wait for
reader grace. Accepted positions, persisted progress and orphan objects remain
unchanged until a clock is available; the existing revocation, restart and
eventual-collection schedule then completes. The [source-attributed result](../history/qualification/storage.md#collection-progress-across-clock-failure--2026-10-28)
adds evidence for P4.5 without closing its installed failure/resource matrix.

At `6e6f9dc44`, all seven local catalog/maintenance checks pass with a reusable
private Table workspace. One admitted 128 MiB reserve serves 121 subsequent
work units and sixteen idle units with its backing allocator sealed; a bypass
negative control detects attempted fallback. The
[allocation comparison](../history/qualification/storage.md#reusable-private-table-maintenance-workspace--2026-10-28)
also records increased retained capacity and full-test peak RSS.
Its installed maintenance schedule passes, but active RSS rises by about
128 MiB without a clear latency/CPU improvement. Avoiding eager slab-capacity
initialization passes 18 memory-package tests and the installed schedule at
`bcaecb701`, reducing active RSS to about 92 MB. That still exceeds the
approximately 54 MB baseline without a clear timing/CPU benefit. The retained
maintenance workspace is therefore not adopted; the existing per-unit budget
and backing-allocation measurements remain. The shared slab-initialization fix
retains full capacity accounting and erasure. P4.4's aggregate admission,
installed resource and foreground contention gates remain open.

### P5 — Qualify and reduce the remaining live read and wait costs

Owners: local Table service/catalog, direct query readers, shared SQL service,
[query host](../../apps/transit-query-host/main.zig) and readiness supervisor.

- [ ] P5.1 Trace a persistent console SELECT and a one-row INSERT from
  admission through verified completion. Split catalog/token reads and writes,
  Table opens, replayed frames, directory/footer ranges, cache hits, WAL appends
  and syncs, locking, authorization, snapshot acquisition/release, serialization
  and delivery. Count typed local calls as well as remote requests. Check that
  the database-owned path avoids the retired Station ledger and durable SQL
  read-pin journal. Record startup, cold, warm and maintenance-active work
  separately. Use Debug for diagnosis and matched ReleaseSafe for decisions.
- [ ] P5.2 Use the trace to select the dominant avoidable cost. For repeated
  recovery, compare stable definitions under token, `CPR1`, `SOR1`, `TXR1` and
  `DFR1` churn with equivalent reads without churn. Check the existing
  [resident slots](../../apps/transit-node/LocalTableHost.zig) and
  [catalog recovery](../../packages/zig/transit-catalog/src/DirectCatalog.zig)
  before extending caches. Isolate unrelated progress updates if they cause
  cold partition-zero recovery. Validate exact roots, definitions and epochs,
  discard hints on uncertainty or replacement, and force eviction, policy
  change and stale-root failures. Eviction cannot release a durable pin.
- [ ] P5.3 Exercise point, range, projected, filtered and relational reads
  over WAL, mixed, flushed and compacted cuts with small caches and spill
  limits. Measure the eight-row direct page separately from compute and result
  batches. Verify page-scoped scratch reuse and detached output lifetime
  across eviction and close. Remove any remaining per-row heap arenas on the
  hot path. Check skipped rows, ordered failures, empty pages with continuations,
  LIMIT, revoked buffered results, cancellation and incomplete prefixes.
  Use `table-projection`, `table-filtering`, `relational-callers`,
  `sql-result-allocations` and `server-sql-lifetimes`.
- [ ] P5.4 Resolve the [waiting and readiness](#waiting-and-readiness) cases
  independently for the default server and the selected worker placements.
- [ ] P5.5 Run the frozen workload on fresh installations through the console,
  PostgreSQL/MySQL, direct client and applicable Flight reads. Include point
  and staged bulk writes, key/range/full reads, metadata, compatible ALTER,
  startup and retained restart. Compare against P0 after each isolated change
  and on the combined candidate. Verify exact values, matched/changed counts
  and terminal coverage before accepting a timing.

Use the [console and mutation runners](../../tests/performance/README.md).
Vary history at fixed row count, then cardinality at fixed cache and spill
limits. Run uninstrumented pairs sequentially on the same host with alternating
order. Keep diagnostic probes separate. Preselect a statement class, wall-clock
statistic and attributable unit of work per completed operation from P0.
Require both work and elapsed cost to decrease beyond observed control noise
with the [existing budgets](../../tests/performance/console/budgets.json)
intact. Report every regression and timeout. An inconclusive result leaves the
item open. The mutation runner needs at least 20 samples per case for p95 and
100 for p99. Its small read controls cannot establish beyond-memory behavior.

#### Measure the storage work of one Table read

**P5.1a** supplies [per-statement counts](#table-read-attribution) for one
persistent local console session. The [two controls](../history/qualification/storage.md#repeated-installed-controls)
reported 432 and 290 ms for `refresh_read` against 99.6 ms. Five of six
warm one-row reads overlapped no syncs. The nine reads after writes each
overlapped 48–57. Those windows include unrelated tasks, and the debug
trace dropped events. The [gate](../../tests/performance/console/gate.py)
groups the first SELECT with reads after INSERT, UPDATE and DELETE. Keep
that statistic intact and also report each case separately. The first
question is whether replacing a stale
[read-cache entry](../../packages/zig/transit-sql/docs/runtime.md) accounts
for that difference. A result that rules this out is useful.

Implement the following in commit order. Limit the first pass to the
co-hosted SQL service, the local disk owner and the existing `items`
workload. Preserve the ordinary gate, v1 operations, cache size, sync order,
worker cadence and all deadlines. Cache changes, batching and new public
metrics require separate review.

- [ ] **1. Freeze the input and the expected sequence.** Start with a clean
  [merge of #523](https://github.com/spoke-sh/transit/tree/5a8683af868c131c3e0cb71cc58fe8ba8cf1365d).
  Record [P0.1 inputs](#p0--freeze-the-contracts-and-baseline) for the
  ordinary executable, diagnostic executable and driver separately.
  Establish the [installed proof](#first-installed-proof) and repeat both
  [control arms](#repeat-the-installed-control) twice on fresh installations
  on one reserved host. Measure admission and build time outside statement
  timing. Preserve readiness, verified first result and PSS separately.
  Preserve failed arms. The diagnostic and its tests can proceed if host
  isolation is unavailable. The comparison stays open.
- [x] **2. Define the diagnostic record and its verifier first.** Extend
  [statements.py](../../tests/performance/console/statements.py) and the
  [console tests](../../tests/performance/console/console_latency_test.py).
  Identify an installation, SQL activation, session, cycle and statement
  ordinal. Distinguish repeated warm reads in one cycle. Join attempts and
  terminal observations by an opaque, run-local identifier. Propagate
  it with the work across task switches. Lane, thread and time alone
  cannot identify the caller. Keep the driver's expected rows, matched and
  changed counts and completion checks independent of the counters.
  Reject duplicated, missing or reordered
  statements, changed executables and observations from another activation.
- [x] **3. Follow the local call.** Carry the private diagnostic context
  from [SQL session](../../packages/zig/transit-sql-service/src/Session.zig)
  submission through fetch and close. In
  [ReadCache](../../packages/zig/transit-sql/src/ReadCache.zig) distinguish
  an unchanged borrow, first binding, idle replacement and restart cleanup.
  Count slot inspection, record staging, token bind/update, pin, scan,
  release and authorization separately. Follow typed invocations through
  [local dispatch](../../apps/transit-node/NativeServer.zig) and the
  [Table service](../../apps/transit-node/LocalTableService.zig).
  Separate admission wait, owner work and delivery. Include failed attempts.
  One dispatch observed at both ends counts once.
- [x] **4. Account for writes at their owners.** Follow
  [DataStore](../../packages/zig/transit-backend-local/src/DataStore.zig)
  calls through [publication](../../packages/zig/transit-backend-local/src/Backend.zig)
  with private request scopes. The shared [diagnostics](../../packages/zig/transit-backend-local/src/Diagnostics.zig)
  keep their existing fields.
  Separate catalog, Table and allocation inventory appends from immutable
  object writes. Count bytes successfully written, file and directory sync
  attempts, successes and failures in [DiskWal](../../packages/zig/transit-storage/src/DiskWal.zig)
  and [DiskObjects](../../packages/zig/transit-storage/src/DiskObjects.zig).
  Include work delegated to [SyncBatch](../../packages/zig/transit-storage/src/SyncBatch.zig)
  and join its children before publishing totals. A sync has no byte count
  of its own. Report logical payload bytes and physical write requests
  separately. Do not sum overlapping durations.
- [x] **5. Export and check bounded results.** Extend the
  [instrumented fixture](../../tests/performance/console/console_latency.py)
  with an opt-in diagnostic that emits one summary per completed or
  interrupted statement. Keep this path out of the ordinary timing run.
  Use fixed-size counters per active request,
  explicit background and unassigned totals, a bounded output buffer and
  loss indicators. A reset, overflow, missing child or lost record invalidates
  attribution. Collection failure must leave service behavior unchanged.
  Process-wide [placement counters](../../tests/harness/sql_placement.py)
  and timestamps are cross-checks only. Preserve the
  [privacy rules](../handbook/reference/observability.md#correlation-and-privacy).
  Exclude SQL text, credentials, tokens, row bytes and durable handles from
  the new output. Recheck P0.5 against the final diff.

Use the [recorded owner split](#table-read-attribution) to investigate
whether staging a recovery record and updating its slot can share a
bounded allocation and object publication batch. Before changing any
barrier, prove the original owner remains recoverable after each lost
reply. Larger reads, recovery and maintenance-active measurements remain
open in P5.

#### Waiting and readiness

Measure idle CPU and requests, the empty poll after progress in the
[query host](../../apps/transit-query-host/main.zig), wake-to-first-work time,
completion time and readiness on cold start and restart. Exercise work arriving
just before registration, while parked and immediately after progress. Run
`server-single-executable`, `server-faults`, `server-application-faults` and
`server-activation`. Require prompt work discovery within the existing budgets,
current fencing, readiness withdrawal on denial, disconnect and cancellation
cleanup, and joined shutdown. Record the residual poll cost and its M6
disposition under D5. A missed wakeup or failed budget stays open here.
Courier-free QueueWait evidence covers only its configured services.

**Gate:** independently verified installed results, bounded memory at retained
sizes above caches, and measured reduction in the selected live amplification
and latency costs. Report regressions and uncertain samples. A component cache
benchmark or shorter polling interval alone cannot pass this gate.

#### Earlier read and mutation evidence

The storage continuation uses the shared allocation probe in the
[owner measurement harness](../../tests/performance/storage/storage_benchmark.md),
including failed backing attempts and balanced acquired/released bytes. Read-page
sizing now counts canonical bytes without a maximum-sized temporary row buffer;
the focused snapshot/range/filter regression retains simultaneous owned outputs
within a 128 KiB caller budget. This does not bound the complete storage owner or
establish allocation-free reads: page ownership, cache/recovery allocations,
maintenance-active measurements and installed latency qualification remain open.
The correction to PR #198's independent DDL digest fixture preserves production
JSON and hash semantics; the complete catalog package passes all 90 tests.

At `22f17efae`, bounded scan/range/filter paths reset one candidate arena and
share immutable output storage per admitted page. Detached rows survive sibling
release, cache replacement and Table closure; the last row releases the page's
storage. Lazy point projection releases discarded physical values. Caller-arena
row decoding has a sealed allocation-probe check: 32 decodes after warmup issue
no backing allocation attempts. This is a decoder result, not a whole-read claim.
The focused storage schedules cover ownership failures, byte limits, current
revocation, filtered coverage and lazy schema interpretation; installed caller
and common-revision qualification remain required for P5.3.

The same committed source passes the owner measurement smoke matrix (32 Table
rows, 1 KiB payloads, warm files, one measured repetition plus warmup). Against
the previous counted probe, matching Table fixtures and I/O show scan allocation
calls falling from 82 to 56, acquired bytes from 154,508 to 140,196, and peak
tracked live bytes from 68,543 to 64,957. The four-row interval uses two-row pages:
allocation calls remain 36, but resize attempts rise from 22 to 33 and peak
tracked bytes from 54,487 to 54,931. Keep that small-page tradeoff visible. The
candidate binary SHA-256 is
`a2923a225025df752d35a91c9660cd1542aedde7401409dcfe0db56b43036050`;
the earlier counted binary is
`dac21098aca1106ac8affbb37391b507b06260e518e422278869af9205c9750b`.
The unchanged owner driver records raw phase/allocation counters and independent
value checks. These small component samples, collected alongside other checks,
establish no latency improvement, installed result or native-owner comparison.

Clean Debug qualification also exposed heap-layout-dependent allocation ordinals
in the compaction failure sweep. `8345452a6` forces growth through allocation in
that test so every injected failure is deterministic; root-preservation and leak
checks remain intact. The focused Debug case passes. The earlier full run at
`eeac33a8780cde4c6465b4fd96ab38e9c2430d00` finished with two failures (that sweep
and the subsequently corrected DDL digest fixture), not a completed pass.

The post-merge close-out also fixes two independent executable regressions:
`109baad72` defers all Table maintenance classes until initial provisioning has
established their owner, and `b6e10a3c4` emits console timing through a live I/O
owner. All 193 CLI diagnostic cases pass. The read-page integration assertion
at `ff9d2036e` checks the retained WAL source with a point read and compares its
value with page-owned output; the six-test local catalog aggregate passes.

At `ebab1ded6`, native grants batch their private policy-index changes before the
unchanged conditional publication. The exact saved grant from a failed installed
startup stages 14 pages / 13,799 bytes instead of 20 / 24,878. Core checks pass
in Debug and ReleaseSafe, including failure and lost-acknowledgement injection
at every staged page for new and replacement grants. The installed server
logging/restart/admission-pressure schedule and the full handbook check pass.
This changes no Station turn architecture or wire/stored format.

The startup timeout investigation remains relevant to P4.4: the original binary
also exceeds its two-second request deadline with maintenance disabled while
disk syncs take about 9–10 ms. Later controls pass with both binaries after load
eases. The original failed installation reaches readiness without reset or new
request identity. These observations do not establish a latency improvement or
resolve sustained contention. Production deadlines remain unchanged. Earlier
clean core/experience failures stay recorded as failures; fresh committed-source
qualification is still required before this continuation's PR.

The continuation is rebased onto `fbbaeae12` (PR #205), retaining PR #203's
SQL result, transport and TLS allocation work and the database-owned client-token
contract. The bootstrap maintenance fix is also present upstream. Storage's new
[foreground maintenance schedule](../../tests/storage/tables/maintenance.md)
adds sixteen independently verified retained scans with Table maintenance
disabled and during automatic flushing. It records node CPU, I/O and resident
memory beside raw read durations and requires observed concurrent progress.
At frozen source `4d778efa9`, its physical execution passes, including 258 rows
flushed into ten segments and fixed-target archive/compaction recovery after
SIGKILL. The first active retained scan takes 5.085 seconds, compared with
1.602–1.780 seconds for control scans; node lifetime peak RSS reaches
121,298,944 bytes. The [qualification account](../history/qualification/storage.md#foreground-reads-during-automatic-table-flushing--2026-10-28)
records all scopes and limits. The clean core lane passes all 28 tasks at this
source. Clean experience passes five tasks, then the single-executable console
exceeds its 90-second deadline; later experience tasks and growth do not run.
The original accepted ALTER completes after reopening the preserved installation
with the identical binary and identity. A separate fresh control passes the
unchanged default workflow, but does not establish the timeout's cause or
replace the failed lane. The [packaging recovery account](../history/qualification/storage.md#installed-packaging-recovery-and-repository-qualification--2026-10-28)
preserves those distinct outcomes. This adds no
latency target, deadline increase or claim that aggregate maintenance or the
installed zero-allocation gate is complete.

At `89e88a39b`, the direct Table service allocates the encoded response size
instead of a 16 MiB buffer for every request. A count pass preserves the exact
wire limit, followed by serialization and the existing current-authority fence.
All 64 protocol tests, six local catalog/maintenance tests and 41 fast checks
pass. The installed foreground schedule also passes with the same saved source,
driver hashes and configuration. Node lifetime peak RSS is 60,338,176 bytes in
the control and 75,059,200 bytes during flushing; median scans are 1.319 and
1.208 seconds respectively. The [follow-up account](../history/qualification/storage.md#response-allocation-follow-up)
retains both runs and their uncontrolled-host limits. This is a measured
allocation reduction, not closure of P4/P5's aggregate or latency gates.

**Post-integration priority — 2026-10-27:** after merging PR #188, the user
reports slow single-row INSERT and roughly 0.5-second queries against `items`.
These are user observations, not an attributed benchmark. Start P5.1's ordinary
console SELECT/INSERT measurements before extending maintenance. Source review
at merge `5962c10d2` confirms per-open Table recovery and SQL's durable read-pin
journal; determine their measured contribution before choosing the optimization.
The remaining P4 recovery checkpoints and P5 bounded owner/cache reuse must be
qualified together. Result batching belongs to milestone 4, but completing it
does not discharge these storage/recovery costs. Preserve current authorization,
retained cuts, exact outcomes and pin cleanup while reducing repeated work.

**P5 continuation evidence — 2026-10-27:** ReleaseSafe runtime binaries from
`8b19eaebb` are frozen under ignored local qualification output. The persistent
console mutation run (`--repeat 3 --rows 8 --read-repeat 3`) completed six
measured mutations at roughly 8.7–10.7 seconds, then its three-row INSERT reached
the 30-second submission deadline with `SqlOutcomeUnknown`. A separate
instrumented run with one repetition failed at the same case. Both original
installations and request identities remain retained; neither run passes the
mutation or recovery gate. The probe now classifies direct `/table/v1` calls
without retaining their payloads. One successful instrumented INSERT observed
1,307 total fixture requests, including background work, and 16 native turns.
Direct Table history replay and the SQL account ledger's 128-byte reference
upload are distinct costs; cumulative overlapping request durations cannot be
added to infer statement latency. Diagnose that failed original operation and
attribute ledger, storage-lock and read-pin costs before claiming the issue fixed.

An independent read-only measurement after eight seed rows (plus the fixed
zero-key row) completed all 15 exact-value controls. Three observations per case
gave medians of 696 ms point, 983 ms range, 1,024 ms full, 736 ms empty and 707 ms
LIMIT zero. These describe this physical-disk fixture, not tail percentiles or
a product latency guarantee. `30ccc4f45` adds bounded same-owner Table history
hints with boundary validation and request-failure invalidation. Eleven focused
storage checks, four selected catalog checks and the four native policy/maintenance
checks pass, including the 1,165-step retained-graph collection. Its matched live
comparison, complete owner/cache resource gate and final qualification remain
open. This is a component delivery within P5.2, not completion of P5.

The node-only comparison at `13d36a3bd`, with the other runtime roles frozen at
`8b19eaebb`, passes the same 15 read controls. Medians are 589 ms point, 786 ms
range, 776 ms full, 581 ms empty and 612 ms LIMIT zero. The slowest point sample
regresses from 778 ms to 1,167 ms. These three-sample, shared-host observations
establish neither tail improvement nor the final same-source packaging gate.

The original failed baseline installation was preserved before reopening with
its original binaries. Public operation inspection finds the three-row INSERT
terminal with three matched/changed rows under its original identity; an
independent SELECT verifies those rows and all nine earlier retained rows. No
replacement INSERT was submitted. The original completion deadline remains a
failure even though recovery identifies the accepted result.

`ff2d2e45e` separates private native allocation/object syncs from the shared journal
mutex. A paused-sync negative control failed before the fix and passes after it;
ten selected backend checks pass, including collection joining a creator paused
before object publication. The same three-repetition mutation schedule with that
node passes its first three-row INSERT, but reaches another 30-second submission
deadline on the second cycle's single-row UPDATE. Its eight successful measured
samples remain approximately 8.3–10.6 seconds. This is not a resolved live latency
or completion gate. `6e649fc69` also includes direct catalog/Table WAL and object
attempts in request diagnostics; earlier provider counters omitted that work.

`5f96afeb1` also reuses validated Table history for name lookup through the same
fixed-size host hint slots. Current authorization remains independent: the
policy check observes eight WAL frames for the cold lookup and three for the
warm lookup, then denies disclosure after revocation. Two fresh, unproxied
installed runs each pass 100 independent persistent-console read controls
(20 per case), comparing node `601c2db6d` with `5f96afeb1` while other roles stay
at `8b19eaebb`. Point median/p95 changes from 1,159/1,397 ms to 669/784 ms; full
scan from 1,370/1,635 ms to 857/996 ms. Range, empty and LIMIT-zero medians also
improve. These shared-host, node-only measurements are encouraging but do not
establish final same-source packaging or tail guarantees.

The complete-native-submission sequencer removes the competing private staging
seen in the earlier diagnostic, but does not resolve mutation latency. Its
three-repetition uninstrumented run reaches another submission deadline on the
second cycle's single-row INSERT. After preserving that installation, reopening
with its original binaries finds all 15 original operations terminal; the final
INSERT is applied with one matched/changed row. Independent readback verifies
the exact ten expected rows without a replacement write. A separate instrumented
two-repetition run completes all 14 mutations and 15 read controls with no native
conditional conflicts, but some mutations take 23–39 seconds. Neither successful
recovery nor the diagnostic run erases the original deadline failure. An
instrumented read-only control also failed during bootstrap before measurement;
its proxy obstructed the launcher's subsequent port preflight. That failed
control remains retained separately from the successful unproxied comparison.

The original failed `ff2d2e45e` mutation installation also resumes with its
original binaries: all 16 saved operations are terminal, and the second-cycle
UPDATE has one matched/changed row. Independent readback verifies key -1 at 200
and keys 0–8 at 100, without submitting another UPDATE. Its original deadline
failure remains part of the latency investigation.

The separate instrumented baseline's failed three-row INSERT is also recovered
under its original identity: eleven terminal operations and the exact twelve
expected rows. The instrumented `ff2d2e45e` diagnostic instead retains an
incomplete upload for its second `delete_absent` operation. Original-identity
public cancellation durably abandons that upload, without inventing a Table
outcome; nineteen preceding operations and all nine expected rows survive another
restart. The [qualification account](../history/qualification/storage.md#original-sql-diagnostic-outcome-recovery--2026-10-27)
preserves both failed latency controls, matching binary identities and distinct
settlement evidence. Neither recovery closes P5's current-source performance gate.

The [earlier bridge plan](https://github.com/spoke-sh/transit/blob/c9b1570e534245e3e262cc26a3b2ac7bb6792623/docs/roadmap/03-live-storage-and-sql-cutover.md#p5--qualify-and-reduce-the-remaining-live-read-and-wait-costs)
records the handoff from the 16-turn actor upload and per-query read-pin
journal. Keep those diagnostic samples separate from today's cohosted path.

**2026-10-28 cutover:** SQL token/progress recovery, activation fencing and read
cache slots now belong to the Catalog, with a Station-free `transit-sql` package.
The native fault proof exercises exact acceptance and commit recovery, terminal
counts, stale request rejection and result revocation with zero Station sends or
turns. Single-partition DML uses one Table WAL append; warm SELECT borrows a
cached exact cut. Catalog token acceptance/settlement remain separate control
writes. This removes the actor prerequisite for milestone 5 without claiming
completion of the broader P5 measured-cost and storage lifetime matrix. Follow
[the current handoff](05-transactions-and-atomic-composition.md#database-runtime-handoff)
and [qualification](../history/qualification/sql.md#database-owned-sql-runtime--2026-10-28).

### P6 — Publish one authorized storage view and configuration surface

Owners: shared protocol/catalog/client operations, server settings, CLI/SQL
inspection adapters, Board API and its existing inspection UI.

- [ ] P6.1 Inventory the signed [node](../../contracts/SERVICE_V1.md)
  and [Table](../../contracts/DIRECT_TABLE_V1.md#physical-storage-observations-and-fixed-flush-targets)
  observations against P4's independent records. Keep the existing backend,
  resolved root, quota, failure, accepted/change, backlog, archive, checkpoint
  and history fields. Specify missing retained-pin evidence and collection
  phase at the owner that can establish each fact. Bind paged evidence to its
  source and coverage. Refuse changed cursors and label partial totals.
- [ ] P6.2 Test realm-wide inspection for paths, aggregate counters and
  collector state separately from Table metadata and SELECT for row placement.
  Verify denial for PID-only or unrelated access and revoke after buffering,
  including empty, repeated and terminal reads. Limit failure categories and
  exclude credentials, payloads and object-key dumps.
- [ ] P6.3 Carry agreed fields through [shared SQL inspection](../../packages/zig/transit-sql-service/src/SessionStorage.zig),
  the console, database adapters and [Board](../handbook/guides/inspect-board.md).
  Use `SHOW STORAGE`, `SHOW STORAGE FOR name` and the existing read-only
  Board operations for their supported scopes. Define any additional syntax
  through the [grammar owner](../../contracts/sql/README.md) before exposing it.
  Apply P0.5 to changed contracts before migrating consumers together.
- [x] P6.4 Register settings with the existing configuration owner, validation,
  retained generation and restart/dynamic-setting rules. Publish defaults,
  units, limits and failure behavior in the public storage/configuration guides.
  Demonstrate why an accepted point write may have no newly flushed segment.

For Table, KV, Document, Stream, Queue and dataflow evidence, record the
supported operation, identity, unit, authority, lifetime and verification
fixture for each proposed measure. The names below are planning terms.
Reuse existing fields wherever they already carry the required meaning.

| Proposed measure | Basis to verify before exposure |
| --- | --- |
| `wal_backlog_bytes`, `sealed_segments` | Use accepted current locators or the owner's sealed partition directory. Deduplicate segment identities within the stated cut. `next_segment` cannot supply a count. |
| `archive_frontier`, `checkpoint_lsn`, `retention_floor` | Identify partition and position units. Distinguish accepted coverage from physical cleanup and logical expiry. |
| `live_bytes`, `reclaimable_bytes` | Define shared-object attribution, pin protection, completed graph coverage and epoch/grace eligibility. Never subtract logical row bytes from quota usage to infer reclaimable bytes. |

Provide a bounded implementation for applicable current owners. Record unavailable
facts explicitly and name the missing owner or contract. Unsupported future
profiles keep their milestone handoffs. A required missing fact keeps P6 open.
Compare signed reads, native/driver results and Board at a fixed basis for
durable values. For independent live samples compare scope and invariants.
Exercise fresh execution versus repeat fetch, nulls, lower bounds, owner restart,
name reuse and clearing stale Board data on denial. With maintenance paused,
repeated inspection must leave targets, pins and operation history unchanged.

Run `sql-sessions`, `server-sql-types`, `transit-board::check` and the affected
Board browser and workbench proofs. Include `sql-wire-contracts` and
`sql-wire-types` for changed wire mappings. **P6 passes** when an authorized
operator can explain placement, pending work, failures and retained history
without raw provider access or an implicit mutation.

#### Earlier inspection evidence

The [allocation and disclosure proofs](../history/qualification/storage.md#aggregate-local-storage-allocation-admission--2026-11-08)
and [Board storage proof](../history/qualification/interfaces.md#board-readable-storage-and-deferred-features--2026-11-02)
extend the initial Table-only delivery below.

The [initial Table inspection work](https://github.com/spoke-sh/transit/blob/c9b1570e534245e3e262cc26a3b2ac7bb6792623/docs/roadmap/03-live-storage-and-sql-cutover.md#p6--publish-one-authorized-storage-view-and-configuration-surface)
added fixed archive and compaction targets under definition
`fe92bb37f7e18a8f4cf00b60ad7d21198b130a623376d87ee92a0bd6108cd388`.
The earlier `sessions-basic` run at `78ca34357` with `72e5f59cf` artifacts
covered fresh execution, buffered repeats and post-buffer revocation across
native, PostgreSQL and MySQL clients. The source record preserves the
exclusive-frontier and NULL-tag oracle corrections.

At `cf0209275`, the installed `just test server` schedule passes all fourteen
storage-setting defaults, normalized byte/duration inputs, rejected out-of-range
reloads, unchanged active node settings while restart is pending, and matching
node values after restart. The same run preserves configuration generations,
original reload outcomes, history-index recovery and missing-checkpoint refusal,
then passes the complete server lifecycle. This closes P6.4 together with the
published configuration owner and P2's WAL-only/automatic-flush observations.
The [qualification account](../history/qualification/storage.md#installed-storage-settings--2026-10-28)
retains the earlier fixture failure and exact sources. P8 still requires all
applicable P6 observations on the combined candidate.

### P7 — Deliver the single executable local profile

Owners: [runtime build](../../build/runtime.zig), app entry modules, CLI
process supervision/configuration and source-bundle fixtures.

The server-owned courier, Station service registration and standalone node/controller
retirement are implemented at their recorded sources. Preserve the separate
[delivery evidence](../history/qualification/deployment.md#server-delivery-ownership--2026-11-14)
and the retirement acceptance requirements below. Their unresolved latency and
combined qualification remain open; executable removal does not complete the
M6 transactional runtime or M25 provider profiles.

- [x] P7.1 Factor reusable role entry points into explicit build modules with
  direct dependencies. Compose them in `transit`; do not copy implementations,
  embed/extract child executable blobs or introduce another storage owner.
- [x] P7.2 Self-spawn the selected internal roles with existing process
  isolation, signals, readiness and bounded shutdown. Retain the one exclusive
  WAL owner. SQL and query workers use public direct operations, even when the
  executable bytes are shared.
- [x] P7.3 Bind installation/configuration identity to role plus executable
  definition/hash. Migrate incompatible bootstrap/configuration artifacts using
  the current-v1 policy; never silently reuse an incompatible installation.
  Keep explicit standalone deployment roles as the same implementation, not a
  fallback decoder or legacy data path.
- [x] P7.4 Run the default profile and `--no-ui` with only `transit` installed
  in an isolated directory and without ambient Transit/Ursula/MinIO executables.
  Prove console, Board, opt-in PostgreSQL/MySQL, role death/restart and orderly
  shutdown. Downstream application binaries remain explicit external inputs.

**Gate:** one copied executable starts and restarts the qualified local system,
including embedded Board assets when enabled, without sibling runtime artifacts
or external storage daemons. Its accepted history and authorization behavior
match the qualified standalone-role composition.

At runtime source `40b9894a1`, both the ReleaseSafe source executable and the
Nix `transit-local` package pass the copied-binary schedule on physical disk.
Bare `transit server` starts default Board and the internal roles with no
configuration file, sibling runtime executables or usable runtime PATH. Bare
`transit console` creates and mutates a Table, applies lazy ADD/default changes,
and reads the original ADD-time value. Automatic flushing produces `.tseg`
objects; exact values and installation identity survive restart and equivalent
default/YAML/environment configurations. Board assets, role death, manager death,
`--no-ui`, re-enablement and orderly child shutdown pass. Switching a retained
role from built-in to explicit invocation is refused even with identical bytes.

The packaged local SQL schedule passes both real PostgreSQL/MySQL CLIs,
plaintext/trust bootstrap, optional and required TLS, password-policy checks and
persistent revocation. An injected lost owner-binding response followed by
SIGKILL recovers the exact accepted publication and usable login. The default
human readiness event now waits for local console discovery; machine core
readiness remains separately observable. CLI lifecycle checks pass 33/33 and
command diagnostics pass 193 cases in Debug without increasing deadlines.
The separate packaged SQL recovery schedule passes verified TLS Unicode/NULL
readback, explicit writer/reader grants, single-listener modes, password rotation,
native fencing and revocation. A lost response recovers by its original operation
identity with both database listeners disabled and no PEM access; expired trust
refuses new admission while preserving recovery, then explicit TLS replacement
restores admission (126.23 seconds for this schedule, not a latency distribution).
The package contains only `bin/transit`; explicit standalone deployment roles
remain available from their owning packages over the same implementation modules.

This packaging cutover replaces the P3 definition with
`47c035195248bf570ed52323112b2a32622ee69714ffb7719124218e034b1b2b`.
Generated contracts, ABI resources and signed fixtures move together;
incompatible retained installations are refused without conversion or reset.
Clean committed-source checks pass all 39 fast checks at `40b9894a1` and all
18 contract checks at `fd675f492`; the latter already uses this definition.
The committed-source runtime boundary passes its 23 input-invalidation controls,
evaluation controls, actual Nix runtime/gateway builds without tests or SDK
sources, executable entry points and disabled/missing-check refusals. The
handbook's formatting, strict types, nine content tests and production link build
also pass. Full SDK, browser and ordinary CI inventories have not been rerun for
this early integration checkpoint.
Earlier P1–P3 checks retain their recorded revisions and limits. These P7 results
do not qualify the unfinished P4–P6 work or complete P8's combined inventory.

### P8 — Qualify, document and close the milestone

- [ ] P8.1 Extend the [first installed proof](#first-installed-proof) to the
  full [lifecycle matrix](#acceptance-and-measurement-matrix) on one committed
  candidate. Include a keyless Table, bounded staged ingestion, WAL rollover
  past 64 MiB and replay beyond 4,096 frames in the owning disk schedules.
  Keep cold-replay evidence separate from checkpoint-based reopen. Verify the
  [node retirement](#acceptance-criteria), [delivery](#acceptance-matrix) and
  [Station service](#station-service-acceptance-matrix) matrices on the same
  source and matching definition.
- [ ] P8.2 Run `just check all` and `just ci clean --complete` with the
  selected [SDK sources](09-client-foundation-and-language-apis.md#sdk-handoff).
  Reconcile every expected task in the [suite inventory](../../tests/runner/suite.json)
  with a verified result, including formal negative controls, the browser
  lane and all four SDK lanes. Execute focused disk failures, performance,
  packaging and external placement checks outside that inventory separately.
  A runtime fix requires a new candidate and renewed common-source evidence.
- [ ] P8.3 Publish matched performance and resource measurements under #76/#124,
  including latency distributions, throughput, phase work, restart time and
  maintenance interference. Measure both elapsed CI time and aggregate runner
  cost with the existing runner; update cost budgets only with matching inventory
  and evidence, never merely to accept a slow regression.
- [ ] P8.4 Update public storage/query/schema/retention/configuration/launcher
  and component owners with every supported behavior and concrete limit. Keep
  scientific mechanisms in Internals and source-attributed results in
  qualification history. Keep `tests/README.md` an index; raw logs/reports remain
  generated artifacts unless selected immutable evidence is needed.
- [ ] P8.5 Reconcile issues and PR descriptions, close only satisfied local
  scopes, and record later obligations with their actual owners. Update this
  milestone and the roadmap index to Completed together only after acceptance.
  Clean only task-owned stale worktrees/branches; preserve user notes and
  unrelated work. Submit the final mergeable close-out PR with exact validation.

## Acceptance checklist

- [ ] For every matrix row below, link an executed result with the exact
  runtime and driver commits, shared definition, artifact digests, placement,
  configuration and limits, workload or fault, expected and observed values,
  terminal outcome, cleanup and raw evidence reference. Record which independent
  caller checked the result. Keep failed, skipped and incomplete cases visible.
- [ ] Confirm that installed proofs reached the intended boundaries. A component
  fault schedule cannot establish server wiring, and a readiness event cannot
  establish statement settlement. Verify the P4 resource bounds and P5 matched
  improvements separately from the correctness checks.
- [ ] Reconcile the [required gates](#validation-and-delivery-gates), published
  limits, unresolved original operations and [tracker scope](#tracking-issues-and-closure-policy).
  Keep both status entries In Progress until all required items are satisfied.

### Interrupted maintenance acceptance

The [qualification record](../history/qualification/storage.md#interrupted-local-collection-and-fixed-cut-table-flush--2026-12-21)
ties [P4.3d–e](#collect-unreachable-objects-across-restart) and
[P4.5a](#recover-an-interrupted-table-flush) to one source revision. It
separates the interrupted local lanes from the complete hosted reruns.
The earlier [Exchange failure](https://github.com/spoke-sh/transit/actions/runs/50681567455/job/156388239644)
remains attributable to that test merge.

- [x] Freeze the [P0.1 inputs](#p0--freeze-the-contracts-and-baseline)
  before the first run. Match the ReleaseSafe executable, staging helper,
  driver and definition on synchronous physical disk. Recheck P0.5 on the
  final diff. Expect test and evidence changes only. If a case exposes a
  runtime defect, retain the failing case, fix its owner and repeat affected
  checks on the new candidate.
- [x] Run `just test NAME` for `local-storage-faults`, `local-native-collection`,
  `local-data-collection`, `storage-io-faults` and `local-catalog` in the pinned
  shell. Match every planned stop to its observed state. After two reopens
  require exact orphan removal, one FIFO advance per consumed item and
  cleanup through both fixed ends. Preserve the [native](../../packages/zig/transit-backend-local/src/collection_test.zig)
  and [direct](../../packages/zig/transit-backend-local/src/data_collection_test.zig)
  controls for stale creators, newer markers, unfinished reuse, incomplete
  marking, corruption and quota refusal. Verify retained captures, independent
  payloads, catalog history, projection metadata, pending work and original
  settlements through their [owning schedules](../../tests/storage/README.md).
- [x] Run `server-direct-collection`, `server-direct-tables`, `server-direct-faults`,
  `direct-table-maintenance` and the full `direct-table-service`. After both
  collections verify caller and catalog identity, the unrelated object, WAL
  and segment bytes, all five SQL outcomes and both fixed history intervals.
  Require two updates, the no-op and the delete exactly once, current row
  `(1,10)`, unchanged `changed_lsn` and zero history floor. Releasing the merged
  pin must yield `QueryExpired` only for that handle. Recheck remaining reads,
  revoke SELECT, require `AccessDenied` even on empty history, then restore
  access, verify the original point and release all handles.
- [x] Update [STORAGE-01 and STORAGE-02](../../tests/verification/invariants.json)
  and the [storage test guide](../../tests/storage/README.md). Run
  `python3 -B tests/runner/test_task_coverage.py` and
  `python3 -B tests/runner/launch.py tests/verification/check.py`. Apply the
  [validation gates](#validation-and-delivery-gates). Run
  `just ci clean --lane NAME` sequentially for `core` (native faults),
  `storage-query` (node and signed callers) and `installation-ui` (installed
  recovery) on committed HEAD. Use a persistent private `--work-root` on
  physical disk. If the [Exchange lifecycle](../../tests/storage/exchange_capture.py)
  fails again, preserve the original capture, stage and fault observations.
  Reproduce with `just test exchange-storage` and trace the original outcome
  before attributing the failure. A focused pass cannot clear a failed lane.
- [x] Link the source, artifacts, cuts, exact files, readbacks, timings,
  failures and cleanup in [storage qualification](../history/qualification/storage.md).
  Missing stops, unresolved identities or incomplete lanes keep the affected
  items open. Report P4.3 and the flush case separately.
- [ ] Carry the measured steps and bytes into [P4.4](#combined-resource-test)
  after review unit 2.
  P4.5 still requires the wider publication races with policy changes,
  allocation and reuse. P8 still requires the common candidate.

### Control and compaction acceptance

- [ ] **P0 and P4.2a.** For each [control pair](#repeat-the-installed-control)
  verify all 21 mutations and 15 reads, exact outcomes, startup, two retained
  restarts and five complete statement installations. For each run, match
  the transcript hashes to its report and require both assessments to pass.
  Attach the P0.5 inventory and acceptance-row mapping. Require the installed
  verifier to reject a foreign segment and incomplete location coverage
  before signing off review unit 1.
- [x] **P4.5b.** Run `just test local-storage-faults` and `just test table-compaction`.
  Match every stop to the [expected prefix](#release-a-pin-during-compaction).
  Require exactly the original receipts at positions 1 and 3, `changed_lsn = 3`,
  zero history floor and final `next_segment = 4`. Make the verifier reject a
  resurrected handle, a missing copy, staged bytes substituted for accepted
  locations and a second merge, even with correct current values.
- [x] Run `server-direct-tables`, `server-direct-faults`, `server-direct-collection`
  and `direct-table-maintenance` with `just test`. Require `QueryExpired` only
  for the released handle. Check the surviving pin's original segment bytes
  and the merged rows with the [independent verifier](../../tests/interfaces/installation/server_direct_projection.py).
  Recover all five SQL outcomes. Replay both updates, the no-op and the
  delete exactly once. Revoking SELECT must deny even an empty history read.
- [x] **P4.5c.** Run `just test named-relational` and `just test relational-maintenance`.
  Verify the following observations against the signed source positions.
  Reject a skipped merge, a substituted capture or a reader that reports
  freshness from the output count alone.

| Observation before exhaustion | Expected result |
| --- | --- |
| Accepted merge, then no-op | Physical position advances at each step. Both entries stay `fresh` with the original definitions, cuts and logical change positions. |
| Delete key 1 | Left `changed_lsn` passes its captured cut. Both aliases become `stale`. An independent right source stays `fresh`. |
| Denied or unavailable observation | Return the corresponding error without a partial vector. Restoring access preserves the original result identity. |
| Rename after restoring access | Report `definition_changed` for the affected source. The original reader delivers count 1 and verified end of output. |

- [ ] Record each outcome, failed attempt and remaining gap in
  [storage qualification](../history/qualification/storage.md). Apply the
  [validation gates](#validation-and-delivery-gates) to each final diff.
  Run the [affected clean lanes](../../tests/runner/suite.json) on committed
  HEAD, including `core` for disk faults, `installation-ui` for installed
  recovery and `interfaces-relational` for the typed readers. Include
  `storage-query` for changes to the shared Table fixture. If a test exposes
  a runtime defect, preserve the failing case, fix its owner and repeat the
  affected controls. Reconcile the remaining P4.5 faults before starting
  [combined pressure](#combined-resource-test). P8 still requires one candidate.

### Archive and checkpoint fencing acceptance

Use the two-row partition 17 fixture in [P4.5d](#fence-archive-and-checkpoint-publication).
The pin follows the first insert and precedes the second. The table below
uses exclusive WAL positions. The target's source and through positions
both remain 3 until completion.

| Last accepted action | Tail | Archived through | Target checkpoint | Recovered checkpoint | Completed source |
| --- | ---: | ---: | ---: | ---: | ---: |
| Begin archive, including a refused archive publication | 4 | 0 | Unset | 0 | 0 |
| Archive, including a refused checkpoint publication | 5 | 3 | 5 | 0 | 0 |
| Recovery checkpoint | 6 | 3 | 5 | 5 | 0 |
| Complete, reopen and run an idle unit | 7 | 3 | Target cleared | 5 | 3 |

- [x] Require 12 distinct new SIGKILL stops in addition to the baseline.
  Check the definition,
  checksum, partition, epochs and frontier in `part-17.meta` independently
  of the child. A fence changes only the selected epoch. Check the original
  WAL prefix byte for byte, the Table actions and the epoch pair on each
  new frame. A refused attempt leaves the accepted root and chain unchanged.
  After a lost reply recover the accepted step without repeating it.
  Require one archive, one recovery publication and one completion.
- [x] On each authorized reopen require the original definition, receipts
  at positions 1 and 3, pin at 1 reading only row 1, current rows 1 and 2,
  exactly two logical changes through exhaustion and `changed_lsn = 3`.
  Keep both the WAL and history floors at zero. Reopen again after completion
  and require no work and no new frame. Reject missing or extra stops and
  count repeated executions of a nested schedule only once.
- [ ] Run the [P4 fault checks](#p4--schedule-archival-checkpoints-compaction-and-collection),
  `local-catalog`, `direct-table-maintenance` and `server-direct-tables`.
  Run `python3 -B tests/runner/test_task_coverage.py` and
  `python3 -B tests/runner/launch.py tests/verification/check.py` in the
  pinned shell. Apply the [baseline gates](#validation-and-delivery-gates)
  and run affected clean lanes on committed HEAD, including `core` and
  `storage-query`. Record physical disk admission separately. Report
  controlled disk faults, native authorization and installed regressions
  separately. The installed regression alone cannot establish an injected
  authority change. Keep incomplete checks and the reserved-host comparison open.

### Pending deletion acceptance

For the [P4.5d installed case](#reuse-a-direct-key-during-pending-deletion),
let `c` be the original direct FIFO position, `E` the pass's exclusive
`inventory_end` and `j` the tail immediately before the reuse PUT. Compare
the full cut, grace deadline, source-activity target and `E` across every
reopen. Read the latest marker separately from the saved deletion intent.

| Observation | Required result |
| --- | --- |
| Joined stop before unlink | `c < E <= j`. The FIFO item at `c`, pending allocation and marker agree on key, length, digest and epoch. That epoch precedes the cut. |
| Reuse, exact retry and conflicting PUT | One new entry at `j` and one source-activity increment. The latest marker matches that entry at the current epoch, at or above the cut. The checkpoint still names the old epoch at `c`. Neither retry nor conflict adds an entry. |
| Revoked grant, then unavailable time | On each fresh owner require `failed_steps > 0` and `last_failure` of `denied` or `clock`, respectively, from [signed storage inspection](../../contracts/SERVICE_V1.md). Require the matching clock attempt. Each stop preserves the direct checkpoint, consumed prefix, newer marker and all files for the reused key. Grant changes may append native allocations. |
| Authorized recovery | Find exactly one FIFO transition from `c` to `c + 1` with no carried item. The old intent clears. The newer entry at `j`, its marker, descriptor, payload and checksum sidecar survive. Check the committed frames across the transition even if the old prefix has since been trimmed. |
| Completion and cold reopen | Both passes complete without abort. Each cursor, trim floor and physical cleanup frontier reaches its own fixed end. The two original orphans are absent, the independent object is intact and the newer entry remains outside the consumed prefix. |

- [ ] Reject altered observations with the old marker but identical bytes,
  a substituted pending cursor, a replaced cut, a missing or duplicate
  consume and a missing sidecar. Keep `failed_steps == 0` on normal runs.
  A timeout, idle node or aggregate reclamation count cannot establish
  refusal or physical survival.
- [ ] Repeat the [installed reader checks](#interrupted-maintenance-acceptance)
  against the same caller, Table and definition. Verify all five original
  outcomes, pinned WAL and segment rows, both complete history intervals,
  current row `(1,10)`, unchanged logical frontier, revocation and release.
- [ ] Run `just test NAME` for `local-data-collection`, `local-native-collection`,
  `local-catalog`, `server-direct-collection`, `server-direct-tables`,
  `server-direct-faults` and `direct-table-maintenance`. Keep the existing
  [task registration](../../tests/runner/suite.json). Update the
  [installed test guide](../../tests/interfaces/README.md#installed-collection),
  [collection checks](../../tests/storage/README.md#collection-recovery)
  and [STORAGE-01](../../tests/verification/invariants.json).
  Run `python3 -B tests/runner/test_task_coverage.py` and
  `python3 -B tests/runner/launch.py tests/verification/check.py` in the
  pinned shell. Recheck P0.5 against the final diff. Expect no change to
  v1, signing, stored formats, bindings or installed settings.
- [ ] Apply the [validation gates](#validation-and-delivery-gates), including
  affected server and startup checks. Run `just ci clean --lane NAME` on
  committed HEAD sequentially for `core`, `storage-query` and `installation-ui`.
  Record [disk admission](../../tests/runner/README.md#concurrent-local-disk-proofs)
  separately from execution. Link the runtime, fault binary, helper and
  driver revisions and digests, verified stops, FIFO transitions, readbacks
  and cleanup in [storage qualification](../history/qualification/storage.md).
  Distinguish the injected clock failure from ordinary installed recovery.
  Preserve failures and the last verified state privately. If a case reveals
  a defect, retain the failing schedule, fix its owner and rerun affected gates.

### Acceptance for Table read attribution

- [x] **P5.1a correctness.** Run a three-cycle diagnostic using the existing
  statement schedule with one repetition, two warm reads and the 10 ms
  worker interval. Verify all 159 statements. Require complete foreground
  attribution for the Table cases below on one connection with no competing
  writer. In a separate correctness run, use the existing signed Table
  observations and the cache's recorded owner to check the definition,
  logical change position and snapshot identity. Keep those extra requests
  outside the measured sequence.

| Transition in the existing schedule | Required observation |
| --- | --- |
| First empty SELECT, then two warm reads | Verify empty completion each time. Identify the first acquisition and two borrows of the same cut. Closing a borrow leaves the cached pin live. |
| INSERT key 1 with value 10, then read and repeat | Verify one matched and changed row. Read exactly `(1, 10)`. Account for the stale idle pin release, slot update and new acquisition. Neither warm read may acquire another pin or rewrite the slot. |
| UPDATE to 100, repeat it and update an absent key | Observe counts `1/1`, `1/0`, `0/0`. The post-change SELECT and later typed read must agree on `(1, 100)`. The no-ops must leave the logical change position and reusable cut intact. |
| DELETE, read empty, then delete the absent row | Require `1/1` then `0/0`. Verify empty completion on the new cut and reuse after the second DELETE. |

- [ ] **P5.1a isolation.** In a deterministic test, submit a known mix
  of foreground and maintenance writes with overlapping syncs. Check the
  split against an independent counting I/O fixture, including short
  writes, a failed sync and a joined sibling. Reject a report that charges
  background work to the SELECT even when its aggregate total is correct.
  In separate cases inject a lost pin reply, denial after buffering and an
  interrupted result. Preserve the original owner for recovery. No prefix,
  retry or telemetry event can establish successful completion.
- [ ] **Verification.** Run the [console verifier](../../tests/performance/console/console_latency_test.py)
  through `python3 -B tests/runner/launch.py`. Run `just test NAME` for
  `sql`, `sql-sessions`, `sql-result-allocations`, `server-sql-lifetimes`,
  `server-sql-faults`, `local-catalog`, `storage-io-faults` and
  `local-storage-faults`. Run the [validation gates](#validation-and-delivery-gates)
  on the final changes, including the ordinary console and SQL type checks
  in the pinned experience shell and affected clean lanes on committed HEAD.
  Reassess the original uninstrumented reports from their own transcripts.
- [x] **Decision.** Record the diagnostic results, unavailable counters,
  failed runs and ordinary controls separately in
  [performance qualification](../history/qualification/performance.md).
  Rank the work per verified read by owner. If pin replacement dominates,
  identify the redundant operation and its recovery requirement before
  changing it. If mandatory writes dominate, investigate their measured
  storage costs. If the split is incomplete, fix the measurement first.
  Check P0 and P4.2a only against the [full control criteria](#control-and-compaction-acceptance).
  This slice cannot establish a speedup, complete P5 or start P4.4.

### Acceptance and measurement matrix

The last column in each of the four matrices assigns the existing test to
run or extend for P0. Use `just test::NAME` for unqualified names and
`just` with the displayed module path for other recipes. Supply the arguments
and placement from the [task guide](../../tasks/README.md). A task can cover
part of a row. Keep any missing fault, caller or observation open for P8.

For each row retain the [runner records](../../tests/runner/README.md)
and link the original evidence from the corresponding qualification topic.
Use [storage](../history/qualification/storage.md) for the lifecycle rows,
[SQL](../history/qualification/sql.md) for result safety,
[performance](../history/qualification/performance.md) for measured costs,
[deployment](../history/qualification/deployment.md) for packaging and the
three retirement matrices, and [runtime](../history/qualification/runtime.md)
for delivery and service behavior. Include the separate SDK and placement
checks from the [validation gates](#validation-and-delivery-gates).

| Required outcome | Public/installed scenario | Evidence and principal failure schedules | Test owners |
| --- | --- | --- | --- |
| WAL-only durability | `transit console`, typed direct caller and installed PostgreSQL/MySQL write/read before any flush | Same accepted identity and independently known rows after lost reply and process restart; no required segment per INSERT | `server-direct-tables`, `server-direct-faults`, `sql-wire-types` |
| Accepted physical storage | Cross documented flush threshold, inspect progress, then query point/range/full scans | Verified referenced segment and paged manifest at the accepted cut; delete/update and old pin survive flush/restart. D1 records the accepted paged-manifest/deletion gate | `direct-table-maintenance`, `server-direct-tables` |
| Lazy compatible ALTER | Mix WAL-only and segment rows, acquire old pin, ADD/rename/DROP, write new rows, compact and restart | Independent old/current schema oracles, stable identities/defaults, no row-proportional compatible DDL rewrite, revoked metadata/row disclosure denied | `server-direct-tables`, `table-projection` |
| Maintenance safety | Active readers/writers, unlimited history and explicitly opted-in expiry | Archive/checkpoint/trim crash boundaries, A→B→A history, snapshot-to-tail continuity, no logical mutation from compaction, complete retained graph before deletion | `local-storage-faults`, `server-direct-tables`, `server-direct-collection`, `named-relational` |
| Native owners and payloads | Named KV/Document, process input/state/output, captured results, effect outcomes and standalone payload lifecycle | Disk restart, conflicts/tombstones, trim/pin retention, no redispatched effect, one-attempt payload verification and opted-in deletion | `local-payload-service`, `direct-kv`, `document-local`, `exchange-storage` |
| Original operation recovery | Bootstrap, DML/DDL, large saved intents and interrupted publication | Exact original request across owner replacement; no new SQL/identity, duplicate allocation or timeout-as-rejection; bounded recovery exhaustion stays explicit | `server-faults`, `server-direct-faults` |
| Authorization and fencing | Revoke before publication and after buffering; retire/drop/recreate | Final current-policy fence, original object/definition bindings, old creators rejected, no reads from stale authorization cache | `authorization-tables`, `direct-table-service`, `server-sql-lifetimes` |
| Bounded data plane | Many Tables/objects and datasets exceeding cache/resident limits, oversized direct requests through supported staged operations | Fixed operation/cache/spill/scheduler budgets, independent complete readback, disk/allocation/RSS accounting, control progress under pressure; no native actor frame dependence | `direct-table-maintenance`, `table-build-memory`, `server-activation` |
| Result safety | SQL, Flight and affected SDK consumers, including empty and multi-page results | Same retained basis, owned buffer lifetimes, current access after buffering, cancellation/early close, no successful completion from EOF or incomplete prefix | `server-sql-lifetimes`, `sql-result-allocations`, `flight-faults` |
| Installed packaging and observation | Single executable, default Board and headless profiles, public inspection | Resolved root/backend and pending/error state are accurate; denied inspection stays denied; no sibling runtime or external storage daemon required | `server-single-executable`, `server-board`, `server-logging` |
| Performance and waiting | Matched old/new ReleaseSafe installed SQL/typed/Flight paths, cold/warm and maintenance-active arms | Independent values/counts; WAL syncs, bytes, page/range reads, requests, CPU/RSS/spill, idle polling and bootstrap/restart latency; report regressions | `mutation-latency`, `console-latency-gate`, `server-activation` |

Use the current [test owners](../../tests/README.md),
[task inventory](../../tests/runner/suite.json) and
[performance runners](../../tests/performance/README.md). Extend the existing
installed Table/SQL/fault fixtures under `tests/interfaces/installation/`, direct
storage schedules under `tests/storage/`, semantic oracles under `tests/query/`
and formal/simulation owners under `tests/verification/`. Register every new
scenario and dependency; package units stay beside the implementation. Do not
copy complete launchers or rerun an expensive scenario under several wrappers.

During iteration use `just check fast`, focused owner tests and affected clean
lanes (`just ci clean --lane NAME`). Existing relevant tasks include
`just test::local-storage-faults`, `just test::storage-io-faults`,
`just test::local-data-collection`, `just test::table-compaction`,
`just test::table-projection`, `just test::table-filtering`,
`just test::server-direct-tables`, `just test::server-direct-faults`,
`just test::server-sql-lifetimes`, `just test::server-sql-local` and
`just test::sql-gateway`. These are starting owners, not claims that their
current assertions cover all proposed behavior. Formal checking uses the
existing authority/WAL models and relevant negative controls; add correspondence
schedules for new transitions rather than asserting a model proves all Zig I/O.

P0 freezes baseline budgets; P5/P8 must show improvement on selected bottlenecks
without worsening correctness or hiding aggregate work. Use equal dataset,
operation/retention policy, durability, cache budget, hardware, client versions
and build profile. Use enough recorded observations for stated percentiles;
retain raw distributions and failures. Separate cold startup, warm execution,
accepted work, result delivery and asynchronous maintenance. A 20–30 minute full
CI run remains a development-workflow target, not a new prerequisite or achieved
claim. Conversely, the existing cutover's matched improvement and bounded-read
gates remain here even as [M15](15-data-structures-and-performance.md) expands
performance coverage. Process death establishes no device power-loss guarantee.
[M25](25-storage-providers-and-concurrency.md) owns distributed storage proofs.

### Completion evidence

Record installed local baselines for durable data operations and native runtime
work, separating admission, WAL sync, execution/turn commit, recovery and result
delivery. Include candidate segments, range-read bytes and peak resident memory.
The later [performance scorecard](15-data-structures-and-performance.md) extends
these measurements; it cannot replace this cutover's existing matched controls
with library-only timings or defer a missing bounded access path.

Require passing end-to-end proofs through `transit server` with its internal
node and cohosted SQL, the supported gateway and query-host placements and
`psql`/`mysql`/`transit console` callers,
preserving exact recovery, fencing, permission revocation and bounded resumable
direct ingestion for oversized statements while demonstrating measured
wall-clock improvement under matched controls.

The reopening adds an explicit review gate: show the installed public SQL path
creating native `.tseg` artifacts and accepted paged-manifest roots under the resolved storage root
after a documented flush condition, querying independently verified rows, and
recovering the exact accepted results after process restart and lost replies.
Qualify complete CRUD and schema changes,
bounded datasets beyond RAM/cache and the native local deployment profile. Large
statements must retain bounded recoverable progress through the resolved direct
operation contract; the earlier actor fallback cannot remain the bulk data path
and still satisfy the transferred lifecycle acceptance. Return this milestone to
`Completed` only after those executable acceptance paths, accurate public
documentation and the linked proof review are complete.

A successful INSERT need not create a `.tseg` immediately: WAL durability and
memtable visibility precede asynchronous flushing in the point-write profile.
Do not flush every INSERT just to satisfy the artifact test. Qualification must
distinguish accepted WAL-only state from flushed state and exercise both recovery
paths, with observable progress explaining the difference.

### Acceptance criteria

Verify node retirement against the installed and external-worker profiles.
Use the [native cutover assertion map](../history/qualification/native-storage-cutover.md)
to trace former Ursula cases to their replacement checks. Keep optional MinIO
testing separate from the default local path and record unsupported remote
shared-WAL assumptions with M25.

| Scenario | Required observation | Test owners |
| --- | --- | --- |
| Installed local server | One copied `transit` supports console, Board, enabled SQL listeners, application hosting and retained restart with no sibling node executable | `server-single-executable`, `server-sql-types` |
| External native server | External workers using the exclusive native disk owner preserve signed access, maintenance, required delivery, readiness withdrawal and original outcomes after server/child loss | `local-owner-recovery`, `server-applications` |
| Authority and failure controls | Lost replies recover the original accepted identity; revocation remains effective after restart; stale owners and incompatible artifacts reject | `server-direct-faults`, `server-faults` |
| Component schedules | Cache pressure, independent bootstrap, paused progress and injected SQL/browser failures retain original assertions through internal fixtures | `local-catalog`, `server-sql-faults`, `server-board` |
| Application test command | Listener-free `LocalRuntime` ownership, bounded execution and deterministic cleanup remain intact | `application-test-host` |
| Removed override and alias | Old configuration and incompatible installation records fail visibly; no fallback selection, record rewriting or data initialization | `server-single-executable`, `runtime-upgrade` |
| Build and fixture boundaries | Runtime builds without test/SDK sources; fixture inputs are verified; missing artifacts fail; no fault hooks ship | `bindings::runtime-boundary`, `packages-build` |
| Distribution | x86_64 and aarch64 archives and OCI manifests omit `transit-node`; installer and SDK release tests work against the reduced bundle | `release`, `release-install` |
| Published image | The `transit` image starts the server, accepts and reads real data, and recovers retained data after replacement/restart | `standalone-chart` |
| Cleanup | Graceful stop, forced stop and failed startup join owned children; installation data and unresolved work remain recoverable | `server-faults`, `server-single-executable` |

### Validation and delivery gates

Apply these gates to the installed lifecycle and all three retirement matrices.
Use the [repository checks](../../AGENTS.md#required-checks-before-opening-or-updating-a-pr)
for each change and retain the inventory and executable tests for each artifact set.

For every PR, including a plan-only PR if opened, run the final-content baseline:

```sh
nix develop --command just check fast
nix develop .#docs --command just transit-docs::install
nix develop .#docs --command just transit-docs::check
```

Implementation additionally requires these owners and affected scenarios. Use the
[task guide](../../tasks/README.md) and [suite inventory](../../tests/runner/suite.json)
for exact selection and required arguments:

| Area | Required checks |
| --- | --- |
| Contract/configuration cutover | `just check contracts`, generated definition/signing fixtures, configuration diagnostics, affected package and caller checks |
| Shared authority | Native service, growing/local service, authorization, concurrency, direct Table, maintenance and recovery suites whose fixture or build input changed |
| Installed runtime | `test::server-single-executable`, `test::server`, `test::server-faults`, `test::server-direct-faults`, `test::server-applications`, `test::server-application-faults`, `test::server-sql-lifetimes`, `test::application-runner`, `test::application-test-host` |
| Startup and SQL | `nix develop .#ci-experience --command just test console-latency-gate` and `nix develop .#ci-experience --command just test server-sql-types`; affected SQL wire/component placements |
| Browser and wire consumers | `just transit-board::check` and affected browser proofs for Board changes. Follow the [SQL validation loop](../../tasks/README.md#sql-interface-validation) for scalar or PostgreSQL/MySQL changes. |
| SDKs and examples | Every consumer of the changed authority/server fixture, installed release SDK tests, real affected example binaries and Compose profiles |
| Deployment | Local launcher, both chart renderings, affected Compose and Kubernetes/Substrate lifecycle proofs; rendering alone cannot qualify provider recovery |
| Distribution | Static release build, `test::release`, `test::release-install`, `test::standalone-chart`, image construction, publication/installer negative controls and runtime build-boundary checks |

Before pushing implementation or test-infrastructure changes, run affected
`just ci clean --lane NAME` checks against committed HEAD. The migration reaches
`core`, `storage-query`, `installation-ui`, `launchers`, SDK and interface lanes;
select every affected lane from the final consumer inventory. Include `browser`
when its harness or fault fixtures change. External Compose/reference checks
remain separate gates. Exercise both release architectures; unavailable
architecture or infrastructure checks remain incomplete.

Preserve the [Station installation/UI failures](../history/qualification/deployment.md#server-ownership-of-station-services--2026-11-14).
The failed `managed-verify` cases used 30-second leases. The
[current fixture](../../tests/catalog/tables/managed_table.zig) uses 120 seconds
for non-expiry cases. A [later clean pass](../history/qualification/runtime.md#bounded-atomic-table-results-and-iteration--2026-11-23)
at `d65f7c656` establishes its own profile. The cause of the earlier delay
remains unproved. Run both parts of `managed-tables` and the complete
`installation-ui` lane. On `ClockUnavailable`, preserve the original invocation,
lease epoch, deadline and trusted interval at the decision where available.
Distinguish missing time from overlap with expiry under the
[Queue time contract](../../contracts/QUEUE_V1.md#lease-identity-and-time).
Inspect the original settlement before retrying. Retain explicit expiry and
fencing controls and keep the current budgets unchanged.

Record executed source, artifact, storage and topology identities in the owning
[qualification history](../history/qualification/README.md), with original failures
and limits. Update current public behavior with implementation. Completion
requires the acceptance matrix and retirement inventory to pass; this plan does
not authorize registry deletion, publication or channel promotion.

### Acceptance matrix

Verify server-owned delivery wherever the profile requires a courier. Exercise
courier-free transactional services separately through `test::server-activation`.

| Scenario | Required observation | Test owners |
| --- | --- | --- |
| Fresh server, default and `--no-ui` | Existing initialization completes, SQL/query use works, required roles need no sibling runtime binaries | `server-single-executable`, `server` |
| Application installed after startup | Self-messages and inter-role outputs deliver without adding destinations or starting services manually | `server-applications` |
| Lost or malformed delivery acknowledgement | Retry preserves the original signed identity; destination admission and source provenance occur once | `server-application-faults`, `callers` |
| Kill delivery role with pending output; restart manager | Retained work reaches its original outcome; no source-operation replay, changed destination or duplicate admission | `server-application-faults`, `server-faults` |
| Revoke destination send or service delivery rights | Authoritative denial/blocked or terminal service failure follows the owning contract; restart does not restore rights | `server-application-faults`, `authorization` |
| Ordered outputs and competing delivery | Per-route order and original output identity hold; any difference between standalone and query-host error handling is resolved in the owning semantics | `callers`, `station` |
| Authority/storage interruption and pressure | Bounded retry and current recovery gates preserve accepted work; existing control progress and provider-specific evidence remain covered | `server-application-capacity`, `server-activation` |
| Large retained output history and idle server | Discovery and resident work stay bounded; notifications are hints with authoritative rechecks; no backlog-sized memory or permanent busy loop | `server-capacity`, `server-activation` |
| Graceful stop, manager SIGKILL and exhausted restart budget | Owned children/waits are joined or killed under the existing lifecycle; failure is visible and original history remains recoverable | `server-faults` |
| Local, Compose and reference replacement | Stable application identities, current grants and the actual placement's recovery/isolation guarantees survive | `launchers::local::test-station`, `launchers::compose::test-station`, `launchers::reference::test-station` |
| New release and installer upgrade | No delivery publication; installed server works; only obsolete managed links are removed after success | `release`, `release-install` |

### Validation and review units

The [server delivery evidence](../history/qualification/deployment.md#server-delivery-ownership--2026-11-14)
records the original migration and latency limits. Recheck server obligations
and fault coverage with `test::callers`, `test::station`, `test::vortex`,
`test::scheduler-simulation`, `test::deployments` and the installed server
checks above. Verify consumer and reference placements before signing off
on release and installer removal. Include both architecture inventories and
retain the standalone chart's supported amd64 scope. Preserve any failed
control or candidate latency run separately from a later passing gate.

### Station service acceptance matrix

| Scenario | Required observation | Test owners |
| --- | --- | --- |
| Server without Station declarations | Default and headless startup, SQL and existing delivery/maintenance remain functional; no speculative application scanning | `server-single-executable`, `server-activation` |
| Fresh and later local application installation | Observer identity is bound before dependent initialization; declared services activate without a separate command | `server-applications`, `launchers::local::test-station` |
| External staged provisioning and restart | Authority can bootstrap before watches exist; accepted service obligations survive restart and gate their own readiness | `server-applications`, `launchers::reference::test-station` |
| Timeout across worker, service and manager loss | Original correlation/deadline/observer survive; late or duplicate evidence cannot reopen a wait or invoke its callback twice | `station`, `server-application-faults` |
| Failed child and backoff | Supervisor retains policy and attempt count; only recorded intent permits retry; the same failed head input is preserved | `server-application-faults` |
| Lost/malformed administrative acknowledgement | Exact pending request or authoritative recovery establishes the original result; replacement never charges a second retry | `server-application-faults` |
| Observer/lifecycle revocation while active or idle | Current access fails visibly; service and manager restart do not restore grants; identities cannot substitute for one another | `server-application-faults`, `authorization` |
| Provider stop, unknown placement and stale failure | Retry waits for confirmed stop and exact generation/failure; fresh activation uses the runtime controller | `launchers::reference::test-station`, `runtime-upgrade` |
| Exhausted retries, suspension and permanent retirement | Distinct inspectable outcomes; no silent discard, automatic PID replacement or resurrection | `station`, `runtime-upgrade` |
| Concurrent resource changes and many retained records | Complete paged scans reach records beyond the first page; stale cursors restart safely; active memory and work remain bounded | `server-application-capacity`, `server-activation` |
| Clock/storage failure and admission pressure | Explicit unavailable/blocked observations and bounded retry; no expiry, skipped work or fabricated success | `server-application-capacity`, `local-storage-faults` |
| Graceful stop, SIGKILL and restart-budget exhaustion | Owned children terminate/join; original data and registration evidence remain recoverable; no competing sequencer | `server-faults`, `server-application-faults` |
| Missing, changed or incompatible registration/artifact | Startup/update rejects before dependent execution; no silent adoption, observer reassignment or empty reset | `runtime-upgrade`, `server-application-faults` |
| Release installation and image inventory | Both architecture manifests omit the artifact; the installed single executable serves real timers/retries; obsolete managed links retire safely | `release`, `release-install` |

### Validation and review gates

Apply the [shared validation gates](#validation-and-delivery-gates) to the
registration, credential, bootstrap, service and retirement cases. Include
`test::runtime-upgrade`, `launchers::local::test-station`,
`launchers::compose::test-station` and `launchers::reference::test-station`.
Confirm the recorded stop and fresh provider binding in the reference run.
Check each removed executable against its actual release and installer inventory.
Record unexecuted platforms separately. Preserve historical artifacts and
pinned retained installations.

## Delivered scope and evidence

### Publication fence results

The [disk and native results](../history/qualification/storage.md#archive-and-checkpoint-publication-fences--2026-12-24)
cover 12 additional process stops and six changes of native authority.
The fixed target survived rejection and recovered each accepted publication
once after a lost reply. P0.5 keeps the shared definition. Only tests,
verification records and documentation changed. Reuse during pending
deletion and maintenance under metadata, sync and quota failures remain
[open in P4.5](#remaining-maintenance-faults).

### Table read attribution

The [installed diagnostic](../history/qualification/performance.md#storage-work-per-verified-table-read--2026-12-23)
verified 159 statements on each of two fresh installations at
[7f79b54a2](https://github.com/spoke-sh/transit/tree/7f79b54a242750101e15472113eef7497c02f6b8).
Nine reads after changes each issued 48–57 foreground syncs. All 23
unchanged borrows reused their cut without writing. Allocation tracking
and immutable objects accounted for 381 of 462 replacement syncs.
A separate run confirmed all 33 Table snapshots using the original owner.

P0.5 keeps the shared definition. The [fixture](../../tests/interfaces/installation/ReadWork.zig)
uses private files and compile-time hooks. No public operation, stored
format, signing input, schema, ABI or generated binding changed. The
[ordinary controls](#repeat-the-installed-control) still require a reserved
host. This result establishes work counts only.

### Compaction readers

The [storage record](../history/qualification/storage.md#snapshot-release-and-query-freshness-across-compaction--2026-12-22)
covers 56 additional process stops and four denied publications across both
orders of release and merge. A signed reader retained the original segments
after another reader released its snapshot. Captured joins stayed fresh
through compaction and detected a real change outside the predicate.
The [test sources](https://github.com/spoke-sh/transit/tree/cc8f40a9a794591afe741a5cd41938ab3b731a96)
change no operation, stored field, wire format, signing input, generated
binding or installed setting. P0.5 retains the shared definition. The
[acceptance matrices](#acceptance-and-measurement-matrix) map the required
checks to their owners. The failed local comparison keeps P0 and P4.2 open.
The [clean checkout results](../history/qualification/storage.md#clean-checkout-results-for-the-compaction-tests)
record the remaining gap in local storage qualification.

### Interrupted collection and Table flush

The [storage results](../history/qualification/storage.md#interrupted-local-collection-and-fixed-cut-table-flush--2026-12-21)
separate automatic collection with retained readers from controlled clock and
process-death schedules. At [`9d393aa42`](https://github.com/spoke-sh/transit/tree/9d393aa42b7f670998a832acd8aed37aeb7d839c),
each collector recovered 37 stops. The Table recovered 18 flush stops and a
denied final guard without moving the row at the exclusive cut. P0.5 found
no change to v1 operations, stored formats, signing inputs, bindings or
installation settings. P4.4 still needs concurrent resource measurements.
The [compaction cases](#compaction-readers) extend the earlier flush evidence.

### Installed SQL row placement and reply recovery

The [first installed proof](#first-installed-proof) extends existing installation
tasks without changing an operation, stored field, wire type, signing input,
generated binding or installed configuration format. P0.5 therefore keeps the
shared definition for this test-only change. Every future incompatible slice
still requires its own cutover review. The [qualification record](../history/qualification/storage.md#installed-sql-row-placement-and-reply-recovery--2026-12-19)
separates the local two-row case, the fault build and the controls. P0 and P8.1
remain open.

### Allocation boundary delivery — 2026-11-08

**Implementation status: the allocation boundary is delivered; broader combined
qualification remains open.** The planning source was main
`6f92f32f44d7b26d9c2028e8b7229fd9ad81085d`, including the unified storage
roadmap review and predicate-aware Queue acquisition. The implemented boundary
and exclusions belong to the [storage reference](../handbook/reference/storage.md#direct-storage-allocation-admission)
and [allocation ledger](../handbook/internals/storage-runtime.md#local-direct-storage-allocation-ledger).
The [executed qualification account](../history/qualification/storage.md#aggregate-local-storage-allocation-admission--2026-11-08)
records exact sources, paired measurements, pressure/recovery results and failed
attempts. The current-v1 definition becomes
`936374f85eeaa6e27db5a81ef298caf5ff0da2dfc6439ff32fca73b1cc1eab49`.
Milestone 3 remains **In Progress**; neither this allocation increment nor the
earlier dated approvals close its full P4/P5/P6/P8 gates.

**Delivered outcome: compose direct-storage allocation admission and prove recovery
under simultaneous foreground and maintenance pressure.** An application can
keep its declared data, retained reads and original operation outcomes while
ordinary allocation capacity is exhausted. An authorized operator can inspect
the refusal and recover or release the original work; admitted maintenance can
resume without losing accepted progress. Capacity refusal never authorizes
history expiry, releases a durable pin, or turns an uncertain write into a new
operation.

This evidence covers the P4.4 allocation boundary and selected P4 recovery and
P6 inspection cases. It does not establish whole-owner CPU, I/O or RSS bounds,
matched P5 improvement or the complete mixed workload. The
[2026-12-16 activation evidence](../history/qualification/runtime.md#server-hosted-transactional-worker-activation-queuewait-and-saturation--2026-12-16)
adds an installed reserved-control case at `b0ba6f6fa` for Queue ACK, releases
and transaction recovery during data saturation.

### Tracking issues and closure policy

Tracker states were reviewed on 2026-12-19. The roadmap owns the delivery
checklist. P8.5 reconciles issue scope against executed results.

| Issue(s), reviewed state | Planned disposition |
| --- | --- |
| [#110](https://github.com/spoke-sh/transit/issues/110) — closed | Preserve the [early integration record](https://github.com/spoke-sh/transit/issues/110#issuecomment-6452415744). Its closure left the installed acceptance gates open. |
| [#122](https://github.com/spoke-sh/transit/issues/122) — open | Reconcile P1–P7 against the remaining installed gates at P8. Apply D1 to artifact verification and account for the [M25 transfer](25-storage-providers-and-concurrency.md#prerequisites-and-transferred-scope) before closing local scope. |
| [#173](https://github.com/spoke-sh/transit/issues/173) — open | Compare the P1 reopen and original-request evidence with the complete launcher run. Close only after verifying both against the issue. |
| [#126](https://github.com/spoke-sh/transit/issues/126) — open | Complete installed native/payload obligations in P1/P4/P8. Reconcile milestone 2's delivered foundation. Keep the broader provider obligation open until explicitly accounted for under M25. |
| [#113](https://github.com/spoke-sh/transit/issues/113), [#114](https://github.com/spoke-sh/transit/issues/114), [#115](https://github.com/spoke-sh/transit/issues/115) — closed | Foundation scopes were reconciled against PR #187. Preserve their local WAL, object publication and retained-Table evidence; qualify changed runtime integration here |
| [#116](https://github.com/spoke-sh/transit/issues/116) — open | P2's automatic point flushing is delivered. Retain P4/P5/P6/P8 aggregate resource, inspection and installed qualification obligations; broader indexes and providers keep their assigned later owners |
| [#118](https://github.com/spoke-sh/transit/issues/118), [#125](https://github.com/spoke-sh/transit/issues/125), [#127](https://github.com/spoke-sh/transit/issues/127), [#128](https://github.com/spoke-sh/transit/issues/128) — open | Consume the delivered local contracts, qualify changed projection/history/reader integration here, and retain broader historical/transaction/managed-computation/provider requirements with their numbered owners |
| [#123](https://github.com/spoke-sh/transit/issues/123), [#124](https://github.com/spoke-sh/transit/issues/124), [#76](https://github.com/spoke-sh/transit/issues/76) — open | Complete and link the milestone 3 documentation, installed evidence and selected matched controls. Each tracker retains its own remaining scope after #110 closed. |
| [#117](https://github.com/spoke-sh/transit/issues/117), [#121](https://github.com/spoke-sh/transit/issues/121) — open | Retain distributed provider and concurrent-writer qualification with M25. Require independent execution for these profiles. |
| [#108](https://github.com/spoke-sh/transit/issues/108), [#109](https://github.com/spoke-sh/transit/issues/109), [#111](https://github.com/spoke-sh/transit/issues/111), [#112](https://github.com/spoke-sh/transit/issues/112), [#119](https://github.com/spoke-sh/transit/issues/119), [#120](https://github.com/spoke-sh/transit/issues/120), [#171](https://github.com/spoke-sh/transit/issues/171) — closed | Preserve delivered lifecycle/foundation/cutover/logging evidence. Exercise affected regressions; reopen only for an identified unmet original criterion, not to reuse their numbers for new scope |

Milestone completion means an independently checked installed local lifecycle,
including automatic maintenance and exact recovery, with understandable public
observations and measured costs. It does not mean every future provider,
application actor workload or database optimization has been completed.

### Principal risks and containment

| Risk | Required containment |
| --- | --- |
| Projection changes stored interpretation and reachability | Resolve exact definition/default binding before changing readers; migrate the definition and retention graph together; keep independent eager/retained-cut controls |
| Maintenance contends with foreground authority or exposes a stale root | Specify lock order and bounded work; preserve final policy/epoch fences; measure control latency with paused I/O and active collection |
| Reuse hides stale recovery or permissions | Cache immutable content and exact validated roots, never permission; invalidate on uncertain I/O/reopen and qualify changed roots/revocation after buffering |
| Single executable changes installation/process identity | Reuse role implementations, retain process isolation, bind role/definition/hash and test isolated startup plus role replacement |
| Broad qualification becomes another open-ended project | Add one owning scenario per invariant, reuse matching artifacts, run focused checks while iterating and freeze a final matrix; separate later provider and general performance scope explicitly |

### Delivered scope and remaining qualification

The registration/current-v1 cutover, server ownership, Local/Compose/reference
migrations, and executable/publication removal are implemented. Local
applications register explicit services in their signed declaration. External
workers use `station.file`; the first authenticated manifest is frozen across
retained restart. Separate observer and lifecycle credentials preserve the
framework boundary. Provider retry still requires confirmed stop and fresh
placement supplied by the deployment.

The [Station service record](../history/qualification/deployment.md#server-ownership-of-station-services--2026-11-14)
retains the failed clean lane and separate constituent passes. The
[validation gates](#validation-and-delivery-gates) distinguish the later fixture
and new candidate run. Existing installations stay pinned. Live controller
migration, manifest updates and new provider authority remain outside the exit.

[Planning provenance and earlier records](../history/roadmap.md#m03)
retain the original source, decisions and qualification limits. The checklists
above own current delivery; earlier plans do not add another execution sequence.

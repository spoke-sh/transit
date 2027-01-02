# 8. Gateway architecture, sans-I/O wire protocols and direct-plane ingress

[Roadmap](README.md) · [Write lifecycle and I/O #211](https://github.com/spoke-sh/transit/issues/211) · [Cutover #110](https://github.com/spoke-sh/transit/issues/110) · [Maintenance & Packaging #122](https://github.com/spoke-sh/transit/issues/122) · [Foundation #125](https://github.com/spoke-sh/transit/issues/125) · [Performance #76](https://github.com/spoke-sh/transit/issues/76) · [Allocation Guidance #194](https://github.com/spoke-sh/transit/issues/194) · **Status:** In Progress

[Design](#design) · [Delivery](#delivery-checklist) · [Acceptance](#acceptance-checklist) · [Evidence](#delivered-scope-and-evidence)

## Outcome and scope

Provide shared protocol ingress with bounded connection work, inherited deadlines and measured local and remote execution.

**Next delivery:** Carry one command deadline through the shared service,
client and local path with joined cancellation before changing worker
sizing. Refresh startup controls and [measure installed SQL operations](#installed-sql-latency-plan)
on the same definition before selecting a read or publication change.

**Planning review target:** 2027-01-04, alongside [M6's review](06-streams-queues-and-durable-runtime.md#outcome-and-scope).
Reassess the [nine reviews](#delivery-order-and-independently-reviewable-changes)
using the deadline matrix, the first matched SQL control and the measured
cost of synchronous publication. A completion estimate depends on the
remaining cancellation and recovery proofs and the number of publication
changes the control justifies.

## Design

### Prerequisites and architectural rationale

The [nightly container performance tracker #378](https://github.com/spoke-sh/transit/issues/378)
connects this milestone's ingress/scheduler work to the
[local-to-distributed scorecard](15-data-structures-and-performance.md#nightly-container-scorecard-and-distributed-handoffs).
Measure current connection-driven worker sizing, admission waits and complete
statement costs before replacing the host driver. Runnable capacity must follow
effective CPU budgets; parked connection state has a separate bound. Preserve
control/recovery capacity under pressure. Qualify the existing coarse remote
statement plan before adding an independently placed protocol-edge campaign;
local console pipes do not measure remote SQL latency. Build profiles compose the
same owners and cannot introduce a second token, recovery or permission authority.

Build on [data identities](01-declarative-data-lifecycle.md),
[local storage](02-storage-and-query-performance.md),
[live storage/SQL integration](03-live-storage-and-sql-cutover.md),
[statement results](04-statement-results-and-consumption.md) and the completed
local Table profile in [transactions](05-transactions-and-atomic-composition.md).
[M6](06-streams-queues-and-durable-runtime.md) now supplies database-owned SQL,
named direct KV, typed Stream/Queue operations and maintenance, native mixed
transactions, automatic DLQ transfer and declaration/workload SQL, including
grouped consumption, offset settlement and unfiltered Queue `WAIT`. Stream `WAIT`, acquisition predicates,
finite `STREAM_SLICE`, mixed transaction SQL and transactional Station remain open.
The public Document cutover in [M7](07-document-storage-and-station-decoupling.md)
is still an incoming gate. These dependencies apply to their particular adapters;
they do not block improvements to existing Table SQL. The
[current audit](#current-implementation-and-evidence) distinguishes storage
foundations from installed caller support.

Current semantics remain with [SQL sessions](../handbook/reference/sql-sessions.md),
[Table transactions](../handbook/reference/sql/transactions.md),
[callers](../handbook/reference/callers.md), [security](../handbook/reference/security.md),
[Documents](../handbook/reference/documents.md), [Flight](../handbook/reference/flight.md),
[Serving](../handbook/reference/serving.md) and [reactive APIs](../handbook/reference/reactive.md).
Start contract changes in [SQL_SESSION_V1](../../contracts/SQL_SESSION_V1.md),
[SQL_RESULTS_V1](../../contracts/SQL_RESULTS_V1.md),
[SQL_GATEWAY_V1](../../contracts/SQL_GATEWAY_V1.md),
[DIRECT_TABLE_V1](../../contracts/DIRECT_TABLE_V1.md) and
[SERVICE_V1](../../contracts/SERVICE_V1.md). Flight and Serving retain their
[Flight](../../contracts/FLIGHT_V1.md), [Serving](../../contracts/SERVING_V1.md)
and [reactive](../../contracts/REACTIVE_V1.md) contracts. The co-hosted browser
listener retains its separate [browser contract](../../contracts/BROWSER_V1.md).

#### Grounded baseline in real relative terms

These are **recorded experiments at their cited revisions**, not measurements
rerun for this plan or a combined benchmark of current HEAD. The
[performance ledger](../history/qualification/performance.md#shared-content-directory-barrier--2026-10-29)
and [SQL ledger](../history/qualification/sql.md#database-owned-sql-runtime--2026-10-28)
retain source, fixture, raw evidence and limits.

| Evidence | Recorded result | Consequence for this plan |
| --- | --- | --- |
| Earlier instrumented TLS INSERT | 1,573 ms; 58 upstream POSTs in its window, including overlapping background work; 105 ms staging, 551 ms token binding, 833 ms direct commit | Separate foreground dependencies, overlapping recovery and publication costs. Neither the 58 requests nor nested timers form an additive serial path. |
| Earlier native SELECT/recovery experiments | 183–191 internal requests for a one-row SELECT; earlier 67-row and bootstrap attempts failed | Preserve historical failures and their original uncertain operations. Do not describe these figures as the current baseline. |
| PR #233 matched default installed console | Control/candidate INSERT p50 279 → 260 ms; warm SELECT 104 → 99 ms; SELECT after INSERT 383 → 382 ms; UPDATE/DELETE mixed | Both bootstraps and all 47 statements passed without residency/deadline overrides. Five mutation samples on a shared host establish neither tails nor 10×. |
| PR #233 separate matched TLS component fixture | INSERT 1,668 → 1,519 ms; warm SELECT 78 → 77 ms | Keep this fixture separate from installed-server results. Its residency/request budgets differ. |
| PR #233 unchanged native recovery schedule | 67-row atomic INSERT and full schedule pass in 29.64 s, with 1,329 Table requests and zero Station sends/turns | This pass does not explain earlier failures, settle their retained operations or prove a complete interfaces-lane pass. |
| Physical publication contribution | Payload/checksum names share a directory barrier: five sync calls per new object instead of six | Preserve the qualified barrier change. Cross-object batching, reconstructible coordination state and a combined token/commit envelope remain #211 work. |

The former sub-millisecond in-process estimates and 160×–5,000× comparisons
were not matched controls for these installed workloads. Establish a direct-owner
control with the same data, authorization and durability before publishing such
ratios. Keep device synchronization, application sync calls, logical WAL appends
and gateway RPC counts distinct.

#### Pre-implementation source audit and recent work

Source audit at `b8aab78fbdd8595429e9e9d68ea63cee1792715e`, including
[PR #232](https://github.com/spoke-sh/transit/pull/232) Table transactions,
[PR #233](https://github.com/spoke-sh/transit/pull/233) publication work and
[PR #234](https://github.com/spoke-sh/transit/pull/234) Document foundations:

| Boundary | Implemented owner | Remaining work |
| --- | --- | --- |
| SQL admission and execution | [`DatabaseRuntime`](../../packages/zig/transit-sql/src/DatabaseRuntime.zig), `DirectClientToken`, `DirectCatalog`, `TablePartition`; transitive Station exclusion in `transit-sql` | Runtime and query execution still run in the SQL gateway through HTTP-backed direct clients. Logical database decoupling is complete for this path; physical co-hosting is not. |
| DML completion/accounting | Foreground `submit`/`execute` return the original verified Table terminal; `advance` settles the Catalog pending token | Foreground paths unconditionally notify recovery. Removing the timer without covering settlement would leak pending capacity. |
| Transactions | `TransactionWork`, `SessionTransaction`, Catalog common cuts/private workspaces/decisions, native/console/PG/MySQL controls | Preserve the delivered serializable local multi-Table profile, savepoints, provisional counts, explicit reattachment and post-decision cleanup. These controls are no longer future syntax. |
| Recovery | [`main.zig`](../../apps/transit-sql-gateway/src/main.zig) runs `runAccount` with 2–100 ms backoff, `recoverSessions` every 100 ms and `expireSessions` every 100 ms | Park settled owners; use reliable notifications, bounded retries and actual lease deadlines. |
| Read pins | [`ReadCache`](../../packages/zig/transit-sql/src/ReadCache.zig) retains bounded exact cuts; startup/dirty cleanup stops after successful route sweeps | Wire dirty/failed acquisition/release to reliable scheduling. There is no current wall-clock cache expiry to replace with a timer heap. |
| External SQL operations | [`Registry.recover`](../../packages/zig/transit-sql-service/src/Registry.zig) scans Catalog and creates a fresh `wire.Client`; captured/configuration operations retain separate owners | Persistent bounded recovery clients, complete paged discovery and explicit notifications; preserve original signed requests. |
| Local owner | [`LocalTableHost`](../../apps/transit-node/LocalTableHost.zig) retains resident owners, locks and recovery state; [`LocalTableService`](../../apps/transit-node/LocalTableService.zig) validates policy and returns serialized responses | Extract typed authorized dispatch. Calling this JSON-producing method in-process alone leaves unnecessary serialization and ownership coupling. |
| Direct caller seam | [`DirectTableClient`](../../packages/zig/transit-catalog/src/DirectTableClient.zig) holds wire clients and returns parsed responses; `Session` owns concrete wire clients | Introduce typed request/response dispatch below SQL and a coarse SQL service boundary above it. Moving a listener alone is insufficient. |
| Protocols | `transit-sql-protocol` is pure; PG/MySQL have frame decoders and host-supplied session engines | Complete incremental transport/event separation. Application [`Connection.zig`](../../packages/zig/transit-sql-host/src/Connection.zig) is a TLS/socket wrapper, not a pure state machine. |
| Memory/I/O | Admitted worker/result/frame/TLS reserves and cleanup barriers exist; `boundedHandle` and HTTP `deadline` still race work against timers | Reuse reserves and joined ownership. Core-bounded workers require runnable I/O scheduling, not a smaller constant. |
| Flight/Serving | Flight uses durable Query/Station requesters; `transit-serving-http` owns effectful signed HTTP/SSE/WebSocket hosting | Split codecs from hosting and qualify shared ingress. Co-location does not make their durable owners direct database owners. |

#### Document decoupling and caller gate

This inventory records the October 28 source audit, before M7 D0–D4 landed.
The [current inventory](#current-implementation-and-evidence) supersedes its
implementation status while preserving the public caller cutover gate.

**Document callers have not been decoupled. Neither has installed Document
acceptance.** PR #234 delivered deterministic semantics and private candidate
storage; it did not deliver `DocumentPartition` or its public route.

[`transit-document`](../../packages/zig/transit-document/README.md) owns the
unchanged change codec and merge evaluator over an owner-supplied immutable
index. [`DocumentIndex`](../../packages/zig/transit-storage/docs/document-index.md)
stages private `.tseg` candidates with bounded directories. It supplies no WAL
acceptance, original-operation receipt, accepted-head recovery, retained-root
collection or database authorization. The eight-operation/96-byte scalar profile
is unchanged. A sealed candidate root is not an accepted Document revision.

| Remaining coupling | Current source | Required owner before cutover |
| --- | --- | --- |
| Accepted head, writer jobs, checkpoints, remote replies | [`transit-station-document`](../../packages/zig/transit-station-document/README.md): `Service`, `Checkpoint`, `Remote`, `Caller`, `Client` | M7 direct durable owner, receipts/revisions and recovery; M6/M7 common-decision participation for state/input/reply actions |
| Named initialization | [`DirectResource`](../../packages/zig/transit-catalog/src/DirectResource.zig), [`NamedResource`](../../packages/zig/transit-station-app/src/NamedResource.zig) | M7 replaces Document writer/native-allocation initialization and publication checks; native KV keeps its separate lifecycle |
| Query projections | [`transit-query`](../../packages/zig/transit-query/src/root.zig) imports `transit_station_document` | M7 accepted-revision reader with current authorization, exact cuts and five-state projections |
| Shared bindings/host actions | [`DocumentCodec`](../../packages/zig/transit-station-bindings/src/DocumentCodec.zig), [`DocumentBridge`](../../packages/zig/transit-station-bindings/src/DocumentBridge.zig), ABI/host schemas | M7 neutral direct contract; M9 reusable client infrastructure without another merge/recovery implementation |
| Public SDKs | [`sdks/zig`](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/sdks/zig/README.md) exports `transit_station_document`; ten non-Zig Document APIs use the Station boundary | Coordinated binding and language API migration; importing the neutral evaluator is not a caller cutover |
| Inspection/deployment | [`Board Document adapter`](../../packages/zig/transit-board-api/src/Document.zig), [`station-document` example](../../examples/station-document/README.md), workers, launchers and placement proofs | Public read-only metadata, real direct callers and a worker/courier-free create/edit/read/recover proof |

M7 owns its existing P0–P5 contract/storage/catalog/consumer sequence. M8 owns
host integration once that boundary qualifies. M9 must not make completion of
every language package a circular prerequisite for defining the M7 direct
contract: the minimal shared Zig caller/ABI seam belongs with that cutover;
broader client consolidation can follow.

Table P0–P6 work below can proceed now. Do not advertise direct `DOCUMENT`,
`STREAM` or `QUEUE` ingress, invent runnable SQL, or route private candidates
around Station acceptance while their owners remain incomplete. Existing
Document callers retain their contract until one coordinated current-v1
replacement. The full M8 data-kind handoff stays open until its required owner
gates pass; a Table-only qualification must be named as such.

### Source findings and scope

| Current owner | Finding at the planned base | Change in this slice |
| --- | --- | --- |
| [`transit-client`](../../packages/zig/transit-client/src/root.zig), [`LocalEndpoint`](../../packages/zig/transit-client/src/LocalEndpoint.zig) | `boundedCall` captures an absolute per-call deadline and includes concurrency admission, but `perform` and `Invocation` receive no deadline. A nested call starts from `timeout_ms` again. | Add an inherited absolute cap; compute the earlier parent/per-call deadline once before scheduling and carry it into dispatch. Preserve single-attempt transport and joined owned-response cleanup. |
| [`Session`](../../packages/zig/transit-sql-service/src/Session.zig), [`DatabaseRuntime.Deadline`](../../packages/zig/transit-sql/src/DatabaseRuntime.zig) | `begin` starts a new service budget; runtime checks use start plus whole milliseconds. Session native/settings transports have their own request timeouts. | Bind the active command's timestamp to foreground native, Table, observer and settings calls. Use exact absolute comparisons at the shared boundary and restore scoped state when the command ends. |
| [`SQL host`](../../packages/zig/transit-sql-host/src/root.zig), [`WireSessionDriver`](../../packages/zig/transit-sql-host/src/WireSessionDriver.zig) | Wire command transport and service deadlines are captured separately. Continued PG cycles reconstruct the socket deadline from rounded remaining milliseconds. `boundedHandle` still owns cancellation of synchronous host work. | Capture once at command entry, before scheduling, and pass the same timestamp to the service and transport. Reuse it across a PG extended cycle and output; retain the cancellation owner. |
| [`Native`](../../packages/zig/transit-sql-host/src/Native.zig), [`Registry`](../../packages/zig/transit-sql-service/src/Registry.zig) | HTTP already has a total request deadline, but Registry begins a separate service command without that cap. The same adapter serves the private Unix and remote HTTP/TLS listeners. | Pass the server-local HTTP cap through request dispatch and authentication/control paths; effective service work uses the earlier request or command bound. No new wire deadline field. |
| [`NativeServer`](../../apps/transit-node/NativeServer.zig), [`LocalTableHost`](../../apps/transit-node/LocalTableHost.zig) | Local lanes and owner locks depend on outer cancellation. Queue/Stream waits have their own bounded attempt deadlines and release partition locks while parked. | Check the inherited cap before and after admission and before dispatch/disclosure; bound eligible condition/notification waits by it without changing durable wait policy. Preserve reserved wait/control lanes and existing lock order. |

The operation still belongs to the database's Control & Policy and Direct Data
Plane owners. No new operation log, Station turn, transaction coordinator or
permission authority is introduced. M4/M5 result and transaction lifecycles,
current Table capture and M12 owned staging are regression inputs. M7 now has
component logical deletion and partition-aware transaction guards; protected
staging, public direct lifecycle and Document transaction participation remain
incoming gates. M9 settlement/API redesign, coarse remote SQL, configuration-owner
composition and Flight/Serving integration retain their separate delivery gates.

### Contract decisions before wiring

Update the public [SQL gateway contract](../../contracts/SQL_GATEWAY_V1.md),
[SQL session contract](../../contracts/SQL_SESSION_V1.md) and
[client ownership guide](../../packages/zig/transit-client/README.md) alongside
implementation. Keep [HTTP phase semantics](../../contracts/HTTP_SERVING_V1.md)
and the [existing ownership matrix](../../packages/zig/transit-sql-host/README.md)
explicit:

- **Budget representation:** use a small process-local absolute deadline value
  built on `std.Io.Clock.Timestamp` with the awake clock, owned below SQL so the
  signed client and node can share it without an upward dependency. An optional
  inherited cap preserves standalone caller behavior. Compute
  `effective = min(parent, call_start + configured_limit)` once, before task or
  lane admission. Keep exact timestamps through nested calls and spurious wakes;
  never round a remainder into a newly started duration.
- **Phase boundaries:** authentication, idle wait, first-byte frame reception,
  command execution, HTTP total request, output and native session leases remain
  distinct. Preserve the current finite frame budget and configured idle
  behavior. Capture the command budget when a complete command enters execution;
  a PG extended cycle retains it across subsequent messages. `Session.begin`
  adopts that budget instead of extending it. Output takes the earlier active
  deadline and write cap. HTTP command work also inherits the original total
  request cap, including time already spent reading its body.
- **Placement and lifetime:** `Invocation` borrows its deadline/context only
  through joined dispatch. Bind foreground clients, including a separate settings
  client, with scoped restoration on success, error and cancellation. Do not
  mutate the account's shared background/recovery client or leave an expired
  foreground cap on the next command. Never serialize an awake timestamp or
  assume clocks agree across processes; remote peers retain their own server
  limits and the caller's joined transport timeout.
- **Cancellation and cleanup:** preserve task cancellation, explicit SQL query
  cancellation and durable operation cancellation as separate signals. Use timed
  condition/notification waits where supported. Keep outer cancellation for
  mutex, credential, storage, query and `std.http.Client` paths without a complete
  deadline-aware replacement. Mandatory release/join work must finish after
  expiry; network cleanup/control gets its own bounded scope, with no new data
  execution or budget renewal. A timestamp check is not preemption of arbitrary
  synchronous work.
- **Outcomes and disclosure:** expiry before dispatch invokes no owner. Once
  dispatch may have accepted work, preserve uncertainty and original identity.
  Propagate timeout/cancellation through local error translation without forging
  an authority rejection or permitting HTTP fallback. Recheck current permission
  before protected metadata, buffered rows and terminal counts; completion of
  local work or socket readiness alone authorizes no disclosure.

The intended change is internal propagation under the current v1 contracts,
without saved-request, ABI or signed-envelope changes. Audit that assumption
before implementation: any incompatible public or persisted semantic change
requires the repository's full current-v1 definition cutover and dependent
fixtures/bindings, not a silent reuse of this base's definition.

### M6 Stream and Queue WAIT integration

Preserve the delivered [Queue wait-attempt contract](../../contracts/SQL_SESSION_V1.md#queue-wait-attempts)
and [Stream wait-attempt contract](../../contracts/SQL_SESSION_V1.md#stream-wait-attempts).
The saved 1–1000 ms wait duration and immutable native binding stay unchanged.
The active caller cap can interrupt the foreground attempt sooner; it cannot
rewrite the saved duration, synthesize native `timed_out` evidence or turn
interruption into `CLAIM 0`, `CONSUME 0`, rollback or a durable rejection.

First admission performs at most one attempt. Status, background recovery and
same-token execute only observe original work; only explicit workload resume
may start another bounded attempt under the same identity. Already accepted
claims return their original rows/lease handles without reselection or renewal.
Arrival racing cancellation resolves through the original native owner. Preserve
M6's `unresolved(reason=waiting)` handoff and operation IDs in PG/MySQL errors.
Foreground locks/claims needed by recovery must be released on unwind, and
partition locks must remain released while parked. Keep the existing bounded
wait lane rather than introducing a queue or a worker per waiter.

[Stream WAIT](06-streams-queues-and-durable-runtime.md) arrived in the rebased
main. The installed deadline proof now runs the same original-operation schedule
for both Stream and Queue waits, preserving Stream cut/group semantics and Queue
lease semantics from their M6 owners.

### Milestone dependencies and handoffs

| Owner | Available input and immediate M8 use | Incoming gate or later responsibility |
| --- | --- | --- |
| [M3–M3](03-live-storage-and-sql-cutover.md), [M4](04-statement-results-and-consumption.md), [M5](05-transactions-and-atomic-composition.md) | Stable definitions, local durability, logical `StatementOutcome`/`ResultSet`, common Table cuts, provisional counts/savepoints and original decisions | M3 remains In Progress; M4/M5 completion has their selected scope. Preserve bootstrap/recovery and Table transaction semantics through placement and scheduling. |
| [M6](06-streams-queues-and-durable-runtime.md#delivery-checklist) | Current direct KV/log SQL, authenticated progress, native waits/mixed decisions/DLQ and #386's Queue WAIT/pending-result contract are regression inputs | Stream WAIT and the remaining M6 verbs consume the qualified host seam. M6 supplies selection/settlement and Station semantics; M8 supplies deadlines and resumable scheduling. M6 R9 and M8 P2 jointly retain account-token/commit and #211 latency closure. |
| [M7](07-document-storage-and-station-decoupling.md#remaining-work-packages-and-gates) | Retained collection cuts, #388's logical deletion and partition-aware guards provide component lifetime semantics; coordinate staging/borrow/cancellation interfaces now | Remaining C0 staging/discovery contracts, protected staging, C4 signed lifecycle/discovery, C5 participants, C6 SQL and C7/C8 consumer qualification gate direct Documents. A component root or independent partition vector grants neither acceptance nor an atomic cut. |
| [M9](09-client-foundation-and-language-apis.md#delivery-checklist), [M23](23-service-and-sdk-coverage.md) | Context leases, bounded admission, `LocalRecoveryStore`, frozen SQL/KV attempts and shared result readers | Define remote handles/authority together. M9 supplies principal coordination, ordinary settlement, managed handles and the data ABI. M23 coordinates wider coverage. M8 still requires every affected consumer to migrate with its cutover. |
| [M10](10-standards-and-catalogs.md), [M11](11-indexing-and-access-paths.md) | Historical catalogs/cuts, exact scalar/collation descriptors and current policy checks constrain all metadata and data output | Index-backed execution, online maintenance and narrower conflict tracking remain M11. Cached preparation cannot invent current coverage or remove existing conflict guards. |
| [M14](14-sql-and-dataflows.md#delivery-checklist) | Batched finite results and `TXR1`/`CPR1`/`SOR1` owned work; typed relational execution and independent inspection | Provide bounded execution/yield/cancel seams; M12 owns complete-history activation, incremental processing and finite recovery/fairness. A gateway connection is not a durable subscription or history cursor. |
| [M15](15-data-structures-and-performance.md#nightly-container-scorecard-and-distributed-handoffs), [M16](16-vectorized-strings-and-search.md), [M17](17-data-centric-compilation-and-specialization.md) | Existing scorecards and execution-owned predicate/buffer interfaces | M8 proves ingress allocations, queues and CPU-sized progress. General metering, storage/cache work, search and compilation stay with these owners; future meters cannot excuse an unbounded M8 queue. |
| [M18](18-document-profiles-and-gateway-exchange-lifecycle.md) | Offline JSON/XML/MIME codecs, construction, framing and commitments can consume pure byte/event interfaces | Profile expansion and gateway/connector capture require M7 acceptance and explicit effect contracts. Reuse pure libraries; do not migrate `STATION_EXCHANGE_V1` or dispatch effects in a codec. |
| [M22](22-branches-merges-and-restore.md), [M24](24-formal-semantics-and-correspondence.md), [M28](28-clustered-execution.md) | Immutable branches/forks and mixed pending directories must survive discovery; finite scheduler traces support correspondence | Branch mutation/merge, general refinement, replication/failover and distributed transaction behavior remain separate. A remote protocol frontend and three independent container authorities establish none of them. |
| [M32](32-board-reimplementation.md), [M47](47-releases.md) | Read-only public inspection, computation/retained-result views, installed artifacts and filesystem publication | Preserve Board/browser control progress and source-bound output; UI work and hosted filesystem qualification retain their owners. Keep build/package cost separate from runtime startup. |

Native SQL retains its rejection of browser Origin/cookie/forwarded identity.
Browser listeners retain Host/Origin, provider, session and publication checks.
Shared hosting supplies no new permission, settings or retention authority.

### Performance objectives and experiment design

Use #211's actual-console targets as the primary scorecard. They are engineering
objectives with unchanged durability and authorization, not established SLOs.

| Workload | Target and attribution |
| --- | --- |
| Small sequential INSERT | First p50 ≤190 ms, then ≤19 ms. These correspond to approximately 10×/100× against #211's historical 1,912 ms TLS baseline. The earlier 260 ms installed sample is a different fixture/revision. |
| Small warm SELECT | p50 ≤10–20 ms through the persistent console; separate connection setup/authentication. |
| Small SELECT after mutation | p50 ≤20–50 ms with a fresh authorized cut and exact readback. Warm reuse cannot stand in for this case. |
| UPDATE/DELETE | Separate point, changed/no-op, zero-match and bounded multi-row/all-row baselines, exact matched/changed counts and retained-reader checks. |
| TRUNCATE | Model proposed semantics under #211; no runnable benchmark/support claim until its execution contract lands. |
| Installed local orchestration | Zero loopback database RPCs for the selected co-hosted SQL path; zero recovery upstream calls when obligations are settled. |
| Remote SQL | One coarse submission per statement/transaction command; separately bounded preparation, fetch, cancellation, reattachment and recovery exchanges. |
| Resources | No per-header/per-command racing timer tasks; core-bounded runnable workers; zero warmed backing allocations in qualified codec/connection paths; bounded queues and recovery debt. |

Report two comparisons: progress toward the historical absolute targets, and
speedup against a newly frozen matched control at the implementation base.
For example, 260 → 19 ms would be about 14× against that installed sample, not
100×. Rerun both arms before publishing a ratio. Preserve the previous local-wire
ambitions of 1–5 ms reads and 2–10 ms writes as stretch goals requiring measured
synchronization floors and further publication work. Co-hosting alone cannot
promise them.

The [installed SQL latency plan](#installed-sql-latency-plan) turns those
stretch goals into separate experiments for the native Zig SQL client
and PostgreSQL wire. Keep the console scorecard and its existing limits.

Use [`console_latency.py`](../../tests/performance/console/console_latency.py)
and the persistent statement workload, with exact values, typed completion,
authoritative counts and independent final readback. Run default installed
`transit server` separately from the TLS component fixture. Alternate frozen
control/candidate binaries; record toolchain, optimization, definition,
binary/driver hashes, host load, CPU quota, filesystem/device, residency and
budgets. Five-sample runs are iteration probes; obtain sufficient samples for
tail claims. Keep uninstrumented timing separate from diagnostics.

Attribute each operation across queue/lock wait, validation, freeze/staging,
token admission, data/transaction decision, pending settlement, pin acquisition,
execution and delivery. Count foreground/background requests, retries,
serialization bytes/CPU, file/directory syncs, WAL/inventory/object bytes,
allocations, resident memory and maintenance/recovery backlog. Bound telemetry
and expose omitted events. Do not sum overlapping spans or infer device writes
from application call counts.

### Coordination with in-progress and upcoming milestones

| Owner | Required coordination |
| --- | --- |
| M3 / M4 / completed local M5 | Preserve bootstrap, logical results and Table transactions while changing placement. Source-bound and captured operations remain explicit adapters. |
| M6 / M7 | Preserve named direct KV, typed Stream/Queue owners, native mixed decisions/DLQ and executable declaration/workload SQL including groups/offsets. Gate remaining SQL waits/predicates/TVF/mixed transactions, Station composition and public Documents individually. Retained Document collection cuts do not establish the installed caller cutover. |
| #211 W5a | Bounded native/direct page groups share directory barriers; later single-chunk sidecar elision, allocation batching and pipelining also landed. Keep each recorded sync count scoped to its revision/object profile; installed latency closure remains open. |
| #211 W5b/W6 | Make coordination/index/outcome state reconstructible where justified; define an account-wide token/commit envelope. Co-hosting preserves today's separate decisions until that contract lands. |
| #211 W7 / M14 | Reduce fresh-cut cost and allocations after attribution. Preserve exact open-result cuts and bound deferred maintenance. |
| M9 / M23 | Reuse coarse execution and typed transport for language/service consumers; do not duplicate settlement, decoding or result protocols. |
| M17 | Pure protocol/Document transformations use shared ingress; durable capture uses separately qualified Document/effect owners. A codec neither accesses storage nor dispatches effects. |
| M23 / #211 IO-1–IO-6 | Compose framing, buffer, recovery, database and publication obligations; replay failures against production owners. Evaluate io_uring, direct I/O, mmap and partition affinity after attribution/safety gates. |
| M27 / packaging and Board | Preserve remote placement, the combined `transit` distribution and standalone roles. Board remains a public-client read-only inspector. |

### Accepted architectural decisions

**D1 — One database execution owner, two placement adapters.** Put parsing,
authorization, token admission, Fuze execution, transaction work, retained
cursors and settlement beside `DirectCatalog`/`TablePartition` by default.
A remote gateway forwards coarse operations to that service; it does not
orchestrate `/table/v1` or run a second account recovery loop. One request need
not be one durable decision or physical sync.

**D2 — Recovery follows explicit obligations.** Startup/activation discovers
pending work through complete bounded scans. Foreground success settles its
bookkeeping or transfers an obligation. Uncertain binds, accepted commands,
transaction publication/cleanup, external operations and dirty pins all have
wake/retry paths. Settled owners park. Lease expiry uses actual deadlines;
cached pins acquire no new TTL.

**D3 — Codecs are pure; hosts own effects.** Byte/frame transducers consume
borrowed input and host-supplied completion/authentication events, producing
bounded protocol events/output slices. They own no sockets, TLS, clocks, threads
or storage. Move effectful Flight/Serving code behind host interfaces before
applying a pure-module import gate. Reuse PG/MySQL engines and TSR1 results.

**D4 — Admission and I/O scheduling have independent bounds.** Worker count
scales with available CPU/quota and a fixed service allowance; connection count
bounds buffers/state. Park blocked sockets without consuming every runnable
worker. Reserve control/recovery progress through downstream queues and owner
locks. Overload may still produce a typed refusal; boundedness is not a promise
that capacity errors can never occur.

**D5 — Shared hosting does not merge authorities.** Database, native process,
Serving, reactive, captured Query and connector operations retain their owners.
Optional adapters share listener/TLS/admission machinery. The kernel does not
import SQL execution or application handlers; Fuze/storage remain independent
of Station. M17 codecs transform bytes/Document values; only the authorized host
submits those values or external intents.

```mermaid
flowchart TD
  Wire["PG / MySQL / native SQL codecs"] --> Host["Shared ingress: TLS, admission, buffers, deadlines"]
  Host --> Local["Local SQL service: sessions, results, recovery"]
  Host --> Remote["Optional remote adapter: coarse operations"]
  Remote --> Local
  Local --> DB["DatabaseRuntime / Fuze / transaction work"]
  DB --> Typed["Typed authorized owner dispatch"]
  Typed --> Owners["DirectCatalog / TablePartition / TransitLog / objects"]
  Optional["Flight / Serving / reactive adapters"] --> Host
  Host --> Existing["Explicit native / captured / effect owners"]
  Future["Qualified M6/M7 adapter handoffs"] -.-> Typed
```

### Later owners and execution gates

[Shared clients](09-client-foundation-and-language-apis.md) and
[service/SDK coverage](23-service-and-sdk-coverage.md) consume qualified boundaries.
[M15](15-data-structures-and-performance.md),
[strings/search](16-vectorized-strings-and-search.md) and
[compilation](17-data-centric-compilation-and-specialization.md) extend workload
scorecards. [Document profiles/exchange lifecycle](18-document-profiles-and-gateway-exchange-lifecycle.md)
add pure grammars and qualified capture over the Document owner.
[Clustered execution](28-clustered-execution.md) extends placement/lease handoff
with its own failure evidence. Sharing the gateway host confers neither broader
support nor performance guarantees.

## Delivery checklist

### Logical commits and acceptance controls

The implementation follows this commit sequence, with focused tests and owner
documentation. The acceptance controls remain obligations until their owning
checks pass on the rebased source.

| Commit | Implementation and reviewable result | Required negative controls |
| --- | --- | --- |
| 1. Define and propagate a client call budget | Add the shared absolute-cap helper, signed-client inheritance and `Invocation` context. Document the phase/error/lifetime contract before dependent wiring. | Earlier parent, earlier child, already expired, exact equality, spurious wake and concurrency exhaustion; zero dispatch after expiry; one transport attempt; partial owned output freed only after join; next call reusable. |
| 2. Apply the cap at local owner admission | Thread it through `NativeServer` and eligible lane/notification waits; preserve all data/control/wait bounds, owner locks and local refusal evidence. | Delay lane acquisition beyond expiry, expiry immediately after acquisition, cancellation while holding/awaiting an owner lock, no local-to-HTTP fallback, no false rejection metadata, control progress and full lane/ticket/arena release. |
| 3. Share host and service command deadlines | Wire PG/MySQL entry and native HTTP/Unix Registry dispatch to `Session`/`DatabaseRuntime`; bind foreground native/settings clients; eliminate remaining-duration reconstruction within the active phase. | Time spent scheduling/authenticating is charged to its owning budget; a slow body cannot reset HTTP total time; PG extended messages and output cannot renew the active command; idle/reused sessions get only their legitimate next phase; cancellation joins before slot reuse. |
| 4. Prove original outcomes across expiry | Extend installed native/PG/MySQL and Queue WAIT schedules plus retained-write/read recovery controls. Publish executed results and remaining scheduler blockers. | Expiry before/after possible acceptance, lost replies, arrival/cancellation races, denied observation, service replacement, original claim lease reuse, independent control/status progress, buffered-result revocation and complete/incomplete result distinction. |

For the budget/admission tests, use deterministic clocks and explicit scheduling
barriers wherever possible. Assert the exact timestamp and dispatch count,
instead of relying only on elapsed wall time. Real socket/TLS and installed
tests then establish that the adapters honor those decisions. Keep joins and
resource counters observable: no task, lane, wait ticket, response arena or
borrowed pointer may survive its owner. A completed cancellation must leave the
session reusable or explicitly closed, never partially recycled.

### Delivery order and independently reviewable changes

The P0–P6 inventory remains the full acceptance scope. This order replaces the
older instructions to implement startup continuations, current capture and
single-row managed-page reductions. Each review includes its owner documentation,
negative controls and applicable gates; do not combine all host and protocol
changes into one cutover.

| Review | Scope and owners | Entry gate | Reviewable exit |
| --- | --- | --- | --- |
| 1. Refresh controls and freeze remaining contracts | P0/P5; SQL host/service/protocol, I/O and existing measurement drivers | This source audit, M4/M5 and current M6 profiles | Versioned authority/borrow/deadline/handle matrix; reproducible current-definition control and explicit numeric resource/progress budgets |
| 2. Propagate absolute deadlines | P3; TLS transport, HTTP server, signed client and SQL host | Review 1 cancellation matrix | Converted sockets use one active-operation deadline; non-socket work has bounded cancellation/join; eligible outer timer races removed without weakening timeouts |
| 3. Prove a resumable host driver | P3/P4; existing startup/command engines, `WireSessionDriver`, `transit-io` | Reviews 1–2; pinned backend capability audit | More idle/slow peers than workers, partial TLS/output and delayed owner completions progress with bounded state and no held-lock deadlock; default sizing unchanged until this passes |
| 4. Switch runnable sizing and fair admission | P3; all co-hosted pools and node lanes | Review 3 installed progress proof | Workers scale with effective CPU capacity, parked sessions are separately bounded, and control/data/recovery make measured progress under saturation |
| 5. Finish local configuration/lifecycle composition | P2a/P2b; node, CLI supervisor, `ConfigurationOperations` | Review 1 ownership contract; independent of review 4 | One settings/reload authority, typed local calls where possible, explicit bounded supervisor handoff, fingerprint-fenced activation and joined replacement/shutdown |
| 6. Replace standalone orchestration | P2c; SQL service, gateway and shared client | Remote contract from review 1 and review 5 lifecycle seam | Server owns runtime/Registry/cursors/recovery; frontend owns protocol state; one coarse execute plus explicitly counted auth/prepare/fetch/control/disclosure exchanges |
| 7. Integrate Flight/Serving framing and hosting | P4; neutral protocol modules and effectful service hosts | Reviews 2–5 and each service's authority/lifetime contract | Pure codec import gates, shared bounded ingress and independent clients preserve the selected ticket, capture, session and disclosure profiles |
| 8. Integrate each newly qualified data capability | P2/P4; existing SQL/typed owner adapters | Current M6 operations now; future M6/M7 operations only after their owner gates | Local/remote create/use/inspect/recover parity; WAIT parks; no implicit ACK/offset advance and no actor fallback for direct Documents |
| 9. Close publication/startup and common-revision gates | P0/P2/P5/P6; existing S0–S6 and F0/R1/M3/C4/D5/S6/E7/Q8 tracking | Attributed candidates and applicable exits above | Matched complete-outcome measurements, required clean lanes, reconciled original failures and explicit closure/open status for every acceptance obligation |

**First three implementation PRs:** remaining contracts/current-definition
controls, deadline/cancellation propagation, then the resumable-driver proof.
Change worker defaults only in the following review. Contract design for remote
authentication and local configuration can begin immediately; coarse transport
implementation consumes the agreed server owner. Measured read/write publication
and retained-history startup fixes can land separately after attribution. Heavy
proofs and timing campaigns run sequentially on a shared host.

### 1. Freeze contracts, controls and budgets

Extend [SQL_GATEWAY_V1](../../contracts/SQL_GATEWAY_V1.md),
[SQL_SESSION_V1](../../contracts/SQL_SESSION_V1.md) and
[SQL_RESULTS_V1](../../contracts/SQL_RESULTS_V1.md) only where the remaining
boundary needs fields. Keep the existing typed result and transaction owners.
Resolve these decisions before dependent implementation:

- [ ] **Lifecycle and memory:** identify the owner of credential scratch, command
  input, prepared metadata, row batches, TLS buffers and partially drained output.
  Carry connection generation/event sequence through suspension; late completion
  cannot mutate a reused slot. Abort fences output, then cancellation joins every
  borrower before erasure, close or deallocation. Accepted work survives that close.
- [ ] **Deadline matrix:** distinguish idle connection wait, first-byte frame budget,
  authentication, active statement, control request and session lease. Preserve
  existing idle semantics; partial frames, TLS retries, queueing and output cannot
  renew an active deadline. Socket waits use the remaining absolute budget;
  owner locks, crypto, storage and query work require their own cancellable or
  bounded steps. A deadline after possible dispatch retains original uncertainty.
- [ ] **Scheduler/backend:** inventory the pinned Zig I/O/TLS capabilities and nested
  synchronous calls. Select a readiness/completion driver with bounded task and
  blocking-work lanes only after a real TLS/database progress prototype. Do not
  prescribe io_uring or assume a smaller `Threaded` pool makes blocking calls park.
- [ ] **Admission:** freeze per-account data/auth/control/recovery slots and queued
  bytes, parked connections, TLS/frame/output memory, blocking-work capacity and
  downstream lock order. Define effective CPU affinity/quota handling and numeric
  cancellation/control-latency thresholds from controls before changing defaults.
  Record every co-hosted pool; reserve progress beyond the listener itself.
- [ ] **Remote session authority:** bind original principal/role, account, credential
  revision, destination, session and activation. Native SCRAM is destination-bound;
  a PG/MySQL login cannot be forwarded as an asserted account. Specify the scoped
  frontend/service exchange and current checks at both output boundaries. No
  gateway superuser or retained buffer may stand in for caller authorization.
- [ ] **Coarse service handles:** map prepare/describe/release, direct/prepared execute,
  bounded fetch/repeat/close, status/resume/cancel and transaction attach/controls
  to the shared service. Handles bind generation; accepted tokens bind immutable
  content/scope. Freeze disconnect and expiry behavior without silently recapturing
  SELECT or replaying mutations. Count extra authorization exchanges explicitly.
- [ ] **Incoming waits:** M6 owns selection, accepted identity and authenticated
  coverage. Preserve #386's Queue WAIT pending/result handoff and explicit
  original-operation resume contract as Stream WAIT arrives. Reuse native
  notifications and `WorkloadRead`, not a timer loop, replacement claim or
  SQL-specific durable queue. Deadline propagation cannot manufacture a native
  timeout observation or authorize a new attempt.

Freeze a ReleaseSafe control at the implementation base with matching runtime,
SDK/generated definitions, binary/driver hashes, toolchain, CPU/quota, filesystem,
cache, maintenance and durability. Preserve existing deadlines and admission.
Use persistent console, native SQL and independent PG/MySQL callers for empty,
0/1/32/33/65-row results, exact scalar/prepared metadata, warm/fresh reads,
changed/no-op/zero-match writes, the unchanged 67-row INSERT, Table transactions,
log workloads and original recovery. Separate cold authentication from statements.
Include historical/branch observations and finite managed successors as distinct
cases; no one read profile substitutes for another.

Attribute queue/lock wait, current authorization, preparation/cut acquisition,
execution, output, token admission, publication and pending settlement. Separate
foreground/recovery/observer traffic, logical appends, physical syncs, allocation
and resident/retained bytes. Missing counters remain unavailable, and overlapping
spans are not an additive cost breakdown. Instrumented diagnostics do not replace
matched uninstrumented timing.

Run the existing latency gate before selecting an optimization; it supplies the
checked-in regression budgets, not proof of the separate #211 absolute targets.
For performance acceptance retain at least three alternating pairs and 50 samples
per arm/case, every failed attempt and verified terminal values/counts. Startup
retains its separate fresh/restart schedule. Small probes guide iteration; neither
small empirical p99 nor a failed campaign with resampled wins establishes a tail
or capacity claim. Current-definition failures get their own original-identity
investigation, independently of historical failures kept with matching binaries.

### Next performance implementation after milestones

**Historical plan/implementation record:** retain the source and evidence below.
The [November 5 inventory and delivery order](#delivery-checklist)
supersede its next-action instructions, including already delivered capture,
managed batching and startup-continuation work.

**Status: In Progress; implementation sequence approved.** The first F0 packet
implements bounded owner attribution and diagnostic controls. The initial audit
followed PR #330 at `095544060e2cdf99fa7088210610255cdc3ab024`; integration now
includes `origin/main` at `444cd1e85` (through PRs #342–#346). It retains the F0/R1/M3/C4/D5/S6/E7/Q8
work packages below, the existing numerical goals and issue
[#211](https://github.com/spoke-sh/transit/issues/211), coordinated with
[#76](https://github.com/spoke-sh/transit/issues/76). M8 remains In Progress.
Qualification remains source-attributed; an implementation or source audit alone
establishes no latency claim. The first
[F0 diagnostic scorecard and failure inventory](../history/qualification/performance.md#managed-staging-and-sdk-diagnostic-baselines--2026-11-02)
records owned-record/statement amplification and the failed managed/SDK profiles;
physical-I/O, allocation/workspace and retention-debt attribution remains open.

The next application outcome is a reliable complete read and a substantially
cheaper complete managed successor under ordinary maintenance, followed by lower
interactive write latency and faster recovery with retained history. Qualify the
fresh-read lifecycle first, then batch managed results and statements to remove
repeated durable work at the measured boundary. Preserve the original transaction,
complete revision, current permissions and cleanup ownership throughout.

#### What recent milestones change

| Merged change | Implemented boundary | Consequence for this plan |
| --- | --- | --- |
| [#330](https://github.com/spoke-sh/transit/pull/330), SDK initialization/recovery | Generated Node validators and renewal of definitively rejected expired view opens; source-specific import/metadata comparisons and selected clean checks | V2 is delivered. Preserve its checks and remeasure regenerated packages; prioritize full reads, writes and cleanup instead of repeating schema-compilation work. Default SDK acquisition conflicts and earlier console cancellation remain open. |
| [#328](https://github.com/spoke-sh/transit/pull/328), M12 owned staging | `TXR1` result pages/manifests belong to the original transaction; reservations precede bytes, readiness precedes commit, and authoritative abort cleanup permits payload collection | M3 must batch inside this ownership protocol. Measure reservation/readiness publications, workspace charges, collector work and retained/aborted inventory growth in addition to elapsed refresh time. Declaration/work-record closure and completed-result expiry remain separate M12 work. |
| [#329](https://github.com/spoke-sh/transit/pull/329), M15 encoded predicates | One encoded column traversal serves multiple atoms, with active-width dictionary scratch and shared FSST validation; projection still reads separately | Establish installed benefit across codecs, atom counts, selectivity and projection. The next candidate is shared page/literal ownership, not another implementation of the delivered traversal. |
| [#327](https://github.com/spoke-sh/transit/pull/327), M17 construction | Offline bounded JSON/XML writers and compound commitments, with caller-owned workspace and independent semantic/byte oracles | Add parse, construct, drain and commitment component measurements now. Installed Document publication, exchange migration, SIMD/AOT and other formats retain their milestone dependencies. |
| [#331](https://github.com/spoke-sh/transit/pull/331), qualification repairs | Corrected physical-rewrite refusal fixtures and rendered Board pagination checks; recorded clean core/storage/SQL and separate browser results | Investigate its reported intermittent Board `UnsupportedQuery` on `empty_metrics`. Retain the separately recorded M17 service-wait and M12 publication/observation failures; unrelated successful reruns do not explain them. |
| [#332](https://github.com/spoke-sh/transit/pull/332), Board observation ownership | Bounded scheduling, visibility/reconnect controls, original result correspondence and independent connection profiles | Add visible/hidden/reconnect and admission-pressure controls to interactive Board measurements. Keep its recorded managed restart/authorization failure separate from later successful schedules. |
| [#333](https://github.com/spoke-sh/transit/pull/333), M6 Queue recovery | Reuse of verified provider pages, bitmap buffers and eligibility prefixes; selected profile-4 recovery and separate integration evidence | Measure first original-operation lookup and retained-page recovery separately from readiness across all supported profiles, cache bounds and retained histories. Its earlier-definition profile-4 timings are not a current-definition or all-profile baseline. |
| [#334](https://github.com/spoke-sh/transit/pull/334), recovery qualification | Distinguishes storage-epoch fencing from authorization changes; preserves native SQL rejection diagnostics and original Board recovery identities | Requalify the original failure schedules before attributing old conflicts to current policy handling. Exact SDK capture semantics remain unchanged; diagnostics do not authorize resubmission. |
| [#335](https://github.com/spoke-sh/transit/pull/335), automatic local Board data | Default local read-only data binding, with a one-time Board restart when account enrollment completes; explicit workbench configuration overrides automatic binding | Measure first verified catalog/query result and binding activation separately from readiness. Include disabled/explicit-override and revoked-original-binding controls; earlier Board boot timings predate this default. |
| [#336](https://github.com/spoke-sh/transit/pull/336), SQL Queue NACK | Receipt-bound retry settlement and original-token recovery through the SQL service | Include NACK settlement and first original-outcome lookup in Queue measurements, preserving lease fencing, requested visibility and delayed FIFO behavior. Do not count recovery as a fresh settlement. |
| [#338](https://github.com/spoke-sh/transit/pull/338), Board storage and deferred features | Readable retained-storage evidence, split public clients/validators and deferred feature imports, with bundle guards | Measure cold bootstrap, first Catalog/Workbook result, deferred transfer/parse time and browser heap separately. The recorded bootstrap-byte reduction is not time-to-interactive or an SDK latency gain. |
| [#339](https://github.com/spoke-sh/transit/pull/339), [#340](https://github.com/spoke-sh/transit/pull/340), computation inspection | Shared persisted-record codecs and signed independent-reader metadata inspection, reused by SQL SHOW and Board Computations | Measure current/retained metadata observation separately from retained-row consumption and execution. Include independent-reader rights, after-buffer revocation and visible/hidden polling under active work. The F0 SHOW timings predate this owner; absence of pending work is not proof of source freshness. |
| [#341](https://github.com/spoke-sh/transit/pull/341), SQL Queue renewal results | Receipt-returning `EXTEND LEASE`, exact original renewal-result recovery and a shared-definition cutover | Measure settlement, original-handle recovery and verified terminal delivery separately from current lease liveness. Use fresh installations and matching regenerated SDKs; the `c3cbdfe9…` F0 diagnostics do not qualify this definition. |
| [#342](https://github.com/spoke-sh/transit/pull/342), [#345](https://github.com/spoke-sh/transit/pull/345), qualification ownership | Joined fault-proxy handlers, independent signing files, original retained-cut/flush recovery and independent-reader Board checks | Retain these assertions in affected checks. Measure original settlement and after-buffer authorization separately from steady reads; a later passing schedule does not explain a prior timeout or watch cancellation. |
| [#343](https://github.com/spoke-sh/transit/pull/343), [#346](https://github.com/spoke-sh/transit/pull/346), Document profile composition | Bounded offline candidate commitments and incremental MIME entity framing | Extend M17 component cases to candidate verification and chunked MIME framing, including caller workspace and exact source/coverage checks. These do not measure installed Document publication or gateway exchange. |
| [#344](https://github.com/spoke-sh/transit/pull/344), immutable Table branches | Paged discovery and explicit retiring/retired lifecycle, preserving creation receipts while closing reads and releasing retention | Measure discovery growth, retirement progress, restart and retention release separately from physical reclamation. Preserve current authorization and original identities; branch merge/restore remains outside this implemented boundary. |

PR #337 repairs release prerequisites without supplying a new performance baseline.
The F0 diagnostic matrix predates these integrations. Preserve its frozen sources
and failed requests; final integration checks do not renew its timing claims.

The current shared definition is
`efb0898e71235f3014fde2d4c964d133d7c86a26ea36975853e61671e46dcba8`.
The preceding integrated checks used `3981a6a9…`, `1a81487b…`, `28dd54cf…` and
`fa88766a…` and cannot qualify this cutover.
The first F0 diagnostics used `c3cbdfe9…`; the prior SDK performance campaign used
`afac2bd8…`. Keep each campaign's frozen binaries for original-outcome inspection;
never open those failed installations with this new
build. Previous 9.21× import and
7.39× first-metadata gains remain scoped to their recorded experiments. Earlier
19–27-second managed successors, roughly 590 ms INSERT and 739–741 installation
threads identify hypotheses, not a current-main score or a common denominator.

#### F0 refresh — Establish the comparison and expose amplification

Owners: existing [installed workload runner](../../tests/performance/load/installed.md),
[SDK driver](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/tests/performance/sdk/README.md), console/startup runners and
domain-owned telemetry. Deliver this as the first reviewable measurement PR.

- [ ] Freeze one clean ReleaseSafe control at the reviewed main revision, with
   matching runtime, native libraries and installed SDKs. Record definition,
   executable/package/driver hashes, compiler/runtimes, CPU quota, filesystem,
   maintenance, durability, cache state and all admission/resource limits.
   Separate build/link/package time from process startup and first verified work.
- [ ] Run diagnostic controls before long timing campaigns: the full console
   operation sequence, default-maintenance Zig/Python sync/Python async/Node
   cases, managed 3/16-row workloads, connection pressure and fresh/retained boot.
   Preserve failures, original identities and cleanup results. An expected
   exact-cut conflict is not a successful query sample.
- [ ] Add bounded owner counters for managed evaluation, rows per page, record bytes,
   reservation/readiness publications, statement preparation/execution, checkpoint,
   common decision and cleanup. Separate physical object/log writes and syncs from
   HTTP attempts and observation traffic. Report unavailable counters explicitly;
   do not subtract overlapping spans to manufacture an exclusive cost breakdown.
- [ ] Report live allocations, peak resident/workspace bytes, logical quota charges,
   retained bytes and reclaimable cleanup debt separately. Instrumentation stays
   outside deterministic transitions, excludes payloads/credentials and cannot
   block progress. Use instrumented runs for diagnosis and matched uninstrumented
   runs for elapsed-time comparisons.
- [ ] Extend reporter controls for every new profile: reject missing cases, failed
   samples, changed admission outcomes, incomplete result/cleanup and mismatched
   conditions. Current reporters reject different definitions. Before comparing
   a persisted-format cutover, define an explicit reviewed migration-comparison
   manifest with each arm's real definition, separate fresh installations and
   the same public workload/oracle. Keep ordinary mismatch rejection; never
   rewrite identities or reuse retained state across incompatible arms.

**Exit:** a source-attributed scorecard and failure inventory that can select the
next change. A failed profile remains usable diagnostic evidence but supplies no
accepted latency budget. Independent component work can continue while a specific
installed lifecycle is being repaired.

#### R1/C4a — Give fresh SDK reads an explicit recoverable lifecycle

There is a concrete API distinction to resolve before optimizing the SDK matrix.
[`DirectCatalogRetention`](../../packages/zig/transit-catalog/src/DirectCatalogRetention.zig)
exposes exact acquisition: a lookup followed by an advanced frontier can legitimately
conflict. The native [`CaptureSelection`](../../packages/zig/transit-catalog/src/DirectTableProtocol.zig)
also defines current capture, but [DIRECT_TABLE_V1](../../contracts/DIRECT_TABLE_V1.md)
permits that mode only for delegated snapshot acquisition. Setting a flag in a
language adapter would not provide an authorized ordinary SDK implementation.

- [ ] Preserve the existing exact-cut API and its conflict tests. Specify a separate
   explicit fresh retained-read journey in the shared catalog/client owner:
   interpretation, lower-bound frontier, saved capture identity, first accepted
   cut, complete result and original-handle release. Reuse delegated capture where
   its authority model applies; define and prove the direct-caller admission
   extension before exposing it through SDKs. A per-page `read_current` call does
   not replace a retained multi-batch result.
- [ ] Persist the selected semantics before dispatch. Lost replies inspect/recover
   that owner and cut. No later lookup may replace an accepted pin, and a missing
   observation does not authorize a new operation. Metadata/rows after buffering
   still require current authorization. Release uncertainty preserves the original
   handle and remains distinct from successful row consumption.
- [ ] Deliver the owner and neutral fixtures first, then generated bridge contracts
   and Zig/Python/Node surfaces together. Assess saved-intent/ABI changes under the
   current-v1 cutover policy; never default old persisted requests to new meaning.
   Keep lifecycle logic in Zig rather than separate language retry loops.
- [ ] Inject maintenance between lookup/capture, acquisition/release reply loss,
   mutation after acceptance, restart, revoke, DROP/recreate, empty and multi-batch
   results, early close and cancellation. Verify stable accepted cuts, exact
   values, bounded memory and original cleanup. Retain exact-acquisition and
   fresh-read profiles as different operations in the report.
- [ ] Investigate console cancellation, M12 post-restart observation failures and
   Board's empty-Table rejection by original operation, authorization basis and
   cancellation/deadline owner. Share a fix only after a controlled schedule
   establishes a common cause. Keep historical original-outcome obligations open
   independently of new-fixture success.

**Exit:** the ordinary fresh-read profile completes under default maintenance,
the exact API retains its semantics, and lost replies resolve without replacement
work. Latency comparisons use the same lifecycle in both arms; changing the read
contract is not itself a speedup. Expand to other language bindings when the
shared boundary changes, following the
[SDK capability matrix](https://github.com/spoke-sh/transit-sdks/blob/main/docs/roadmap/01-language-contracts-and-packages.md).

#### M3 — Batch transaction-owned managed work

Source inspection confirms two linear costs still present after #328:
[`ManagedTable.evaluate`](../../packages/zig/transit-query-direct/src/ManagedTable.zig)
creates one guarded record per output row, and staging prepares/executes one
insert statement per row. The catalog's new
[`stageTransactionRecord`](../../packages/zig/transit-catalog/src/DirectCatalog.zig)
publishes a reservation and readiness around each newly created record.
[`DirectTransactionRecord`](../../packages/zig/transit-catalog/src/DirectTransactionRecord.zig)
also charges 32 KiB of metadata allowance per record. That is a logical quota
charge, not a measured physical write size. Measure all these costs before tuning.

Deliver the optimization in two implementation PRs, each with its own controls:

- [ ] **M3a: bounded multi-row result pages.** Define page sequence, first ordinal,
   row count, previous/root links, schema/source commitments and terminal coverage.
   Select a byte budget after accounting for guarded/owned envelopes and wire
   encoding; row count is a second bound, not a replacement for bytes. Preserve
   empty results, rows spanning different page sizes, wide-row refusal and exact
   logical traversal. Keep one reservation/readiness pair per page through the
   existing `TXR1` owner. Update `ManagedRevision`, collector graph decoding,
   quota accounting and independent fixtures in the same current-v1 cutover.
- [ ] **M3b: bounded transaction statement batches.** Reuse verified schema and
   preparation state within the original transaction, stage several output rows
   per DML statement and checkpoint exact batch sequence/ordinal progress.
   Retry the same frozen batch after uncertainty. Output replacement, checkpoint,
   retained revision manifest and completion still use one common decision;
   no independently visible partial output or per-batch commit is introduced.
   Bound work and yield between recovery units so foreground/control work advances.

For both PRs, preserve reservation-before-bytes, unfinished-reservation commit
refusal, frozen-owner refusal, no reconstruction of lost accepted bytes, current
source/output/control checks and collection only after authoritative abort cleanup.
Test reply loss and process death around reservation, object creation, readiness,
statement preparation/execution, common decision and cleanup. Include collector
mark/grace/sweep races, revoke/suspend/retire, constraint failure and overflow.
Keep the previous complete output readable when a successor fails.

Compare 3/16/64/256 output rows, short/wide values, empty successors and separately
1/10/100 retained revisions within declared public budgets. Oversized profiles
produce typed refusals and diagnostic results, not increased limits. Verify every
output value and original retained revision after replacement and output edits.
Measure complete successor time, foreground latency, publications/row, records,
statements, quota/resident/retained bytes and abort-to-reclaim work.

**Exit:** fewer records/statements/publications and lower complete successor time,
with no hidden cleanup debt or foreground/recovery regression. A 10× improvement
is a candidate goal for the larger fixed workloads, not a forecast. Do not promise
100× from batching: if evaluation or unavoidable synchronization dominates, report
the measured floor and hand the remaining work to M12/M14. WAL-driven incremental
execution remains M12 R2–R4, not part of this finite batching change.

#### C4b, D5 and S6 — The next measured reductions

| Review unit | Concrete implementation after attribution | Required exit |
| --- | --- | --- |
| C4b: small durable writes | Select one redundant intent/token/publication/settlement boundary in the current console path. Reuse the shared SQL executor and database transaction owner; extend the existing write-lifecycle/WAL/publication models before changing barriers or accepted-state layout. | Complete INSERT/UPDATE/DELETE outcomes and matched latency, physical sync/publication counts, original-token recovery after later writes, revocation, 67-row atomic write and unchanged durability. No batch-fill delay for a lone interactive writer. |
| D5a: absolute deadlines | Replace eligible socket timer races in `transit-sql-host` and `transit-http-server`; specify non-socket cancellation/join separately. Preserve remaining time across TLS, fragmented frames and slow output. | Real stalled-login/header/reader schedules, bounded cancellation and joined buffer/connection ownership, with equal admitted load and current authorization. |
| D5b: runnable pool sizing | After resumable progress is proved, size the combined host pools from usable CPU capacity and reserve control progress. Account separately for unavoidable blocking work and resident session/TLS/stack state. | Lower complete-installation threads/RSS/idle CPU with no starvation or foreground regression under partial clients and overload. Fewer configured workers alone is not acceptance. |
| S6: retained-history boot | Measure journal/catalog opening, transaction-record inventory, unfinished reservation/decision recovery, managed activation, artifact verification and pool startup. Remove only proven duplicate work; reuse validated recovery evidence through its owner. | Readiness and first verified retained output, graceful/unclean restart, interrupted provisioning and unavailable storage, with paged bounded memory and original work recovery. No earlier readiness declaration to defer work into the first request. |

Use a one-dimension-at-a-time startup grid before selected mixed cases: 1/4
accounts, 1/64/256 catalog objects, 0/1/4 managed computations and 1/10/100
revisions; include settled, uncertain and aborted-but-uncollected transactions.
Freeze feasible combinations and budgets in F0. Measure default Board-enabled
and headless profiles separately. Keep developer compile/link/frontend preparation
outside runtime boot metrics. Begin this measurement alongside M3 so later
inventory growth or reclamation changes cannot hide a startup regression.
After #333, include the first original Queue-operation lookup and retained-page
read in recovery profiles: readiness alone does not establish that their bounded
replay has completed. Preserve original identities and recovery-progress counts;
do not combine its older-definition observations with the current Table timings.

#### E7 — New measurement coverage

| Workload | New dimensions and oracle | Implementation owner / boundary |
| --- | --- | --- |
| Owned managed results | Active/pending/committed/aborted ownership, reservation/readiness counts, inventory cardinality, cleanup debt, collection work and retained-reader latency | Installed managed runner plus catalog/storage fault owners; reclamation excludes committed revisions and retained declaration/work records |
| Encoded strings | Plain/dictionary/FSST; 1/2/4/6 atoms; same/multiple columns; filter-only versus projecting the predicate column; cardinality, selectivity, long strings, five admitted collations; WAL-only/flushed/mixed/historical cuts | M15 independent string oracle and real direct/SQL readers; count range reads, checksum/decode work, copy/allocation bytes and total completion. Preserve malformed-suffix failures and lossless spelling. |
| JSON/XML construction and compound commitments | Parse versus construct/drain/hash, one-byte and practical output windows, nesting, long scalars, part count and external references; cold setup and warmed reuse | M17 pure package and independent Python/Expat oracle. Fixed workspace and exact bytes/commitments; no installed ingestion, external-part availability or SIMD claim. |
| Catalog/history and Stream/Queue | Object/column/history growth, retained selection/release, empty/terminal reads; hot/sealed/cold logs, key skew, waits, lease expiry/redelivery and original settlement | M10/M6 public owners and existing log-runtime/Station-turn runners; report actual supported caller surfaces separately from pending SQL/Station composition |
| Board and published watches | Polling/reconnect/freshness, empty tables, active watches, policy-progress delay, admission refusal, grant/revoke latency, idle CPU and foreground interference; first verified read after retained restart for independent and combined catalog/SQL profiles | Existing read-only Board and real HTTP/WebSocket fixtures. Preserve the failed combined-profile read at `bf1ad51fa` with its two-second request budget and the separate watch closure (`1011` / `Canceled`) before verified changed-row delivery. Readiness and console success do not establish watch delivery. Observer requests are counted separately; no pin, mutation or additional policy authority is added. |
| Original control operations | Declaration/provider publication, native admission/work time, deadline failures and original-outcome inspection under background observation; distinguish accepted mutation, response delivery and pending-quota settlement | The retained F0 browser-provisioning failure supplies an original request, not a successful latency sample. Use the real administrative/native owners; preserve its mutation and ordinary budgets. Do not replay as new work or infer rejection from transport timeout. |

After M15's baseline, choose plan-owned literal preparation and shared
filter/projection page ownership as separate measured candidates. Preserve eager
structural/semantic failure ordering, borrowed lifetimes, current disclosure
checks and the existing decoded-memory budget. Do not combine packed dictionary
formats, new search semantics, ANN or AOT into this optimization review.

#### Review sequence and acceptance

The recommended first three PRs are **F0 attribution and current-definition
controls**, **R1/C4a shared fresh-read lifecycle**, then **M3a owned multi-row result
pages**. Follow with M3b statement batches. M15/M17 component baselines and S6
history measurements can progress independently; serialize heavy builds, disk
proofs and timing campaigns on the shared host. C4b and D5 candidates follow their
measured cost and correctness gates, rather than a speculative implementation.

Within each PR, make logical commits for: owner contract/neutral fixtures when
needed; implementation and migrated consumers; deterministic fault/oracle checks;
matched measurement and owner documentation/evidence. Keep failing original runs
and unresolved identities. Update #211 when implementation changes its delivered
status; the first F0 packet does not close the subsequent optimization gates.

Retain the [existing numerical goals](#delivery-checklist):
small durable INSERT p50 at most 190 ms, then 19 ms; warm SELECT 10–20 ms;
fresh read-after-write 20–50 ms; server readiness p50 5 s fresh / 1 s retained,
with empirical p95 10 s / 2 s for the declared small profiles. History-bearing
startup, SDK operations and managed successors get explicit workload-specific
budgets after F0. Derive speedup from matched controls, not the historical goal
denominator, and never multiply import, query and storage gains together.

Before accepting a timing claim, freeze at least three alternating pairs and 50
successful samples per arm/case with every failed attempt retained; the complete
campaign must meet its declared outcome gate, not resample until it has 50 wins.
Startup uses the existing separate 50 fresh/50 restart schedule per arm/profile.
Report p50, empirical p95, maxima, errors/refusals, CPU, memory, warmed backing
allocations, I/O and recovery debt; these sample counts do not establish p99 or
sustained offered-load capacity. Keep instrumented attribution separate.

Run meaningful owner tests and original-outcome/fault controls first, then affected
clean-source lanes on committed code. Shared snapshot/ABI changes require generated
contracts and dependent SDK lanes; owned page/transaction changes require catalog,
storage/query, SQL and installed managed checks; deadline/pool changes require
native/TLS/gateway and browser/installation progress checks. Preserve the suite
selector's broader dependencies. Full integration/release qualification remains
separate from selected local checks. Keep executed checks and performance campaigns
with their exact source in the [qualification account](../history/qualification/performance.md).

### 2. Close the measured installed read/write path

Current capture and managed page/statement batching are delivered. Reuse them
with `TXR1`/`CPR1`/`SOR1` ownership; measure the new path before selecting another
publication change. Keep M12's finite fault/fairness gates and M6's retained Queue
maintenance/result-setup investigations separate from #381's foreground-conflict
fix. A matching failure schedule is required to establish a shared cause.

Preserve the already delivered immutable-publication optimizations. Select the
next read change from measured cost in `Session`, `Registry`, `ReadCache`, direct
preparation and `LocalTableHost`. A cached definition is not a cached current
frontier or permission. Reusing a prepared handle must observe later committed
writes while an already open cursor retains its exact old cut. Cover empty,
repeated and terminal batches, metadata-only EXPLAIN, rename/DROP/recreation,
credential/role revocation, pin-reply loss and transaction workspace invalidation.
Do not remove local signing or widen lock scope without an equivalent explicit
authority contract.

For writes, start from [M6's combined decision](06-streams-queues-and-durable-runtime.md#g1b-acceptance)
for eligible single-partition DML. Inventory the remaining serial work
from frozen intent through publication. Trace separate Catalog binding
and pending settlement on the split path. Preserve token uniqueness
across Tables, content conflicts, quotas, cancellation, current policy
and activation, exact counts and M5 decisions. Coordinate any further
change of persisted meaning with M6 and supply current-v1 cutover and
migration or rejection fixtures.

Each barrier removal needs a publication-model negative control and actual disk
fault/reopen proof at that boundary. A lone writer must progress without waiting
for another writer to fill a batch. Measure publication bytes, file/directory
syncs and maintenance debt separately. Keep the ≤190 ms then ≤19 ms INSERT
objectives and warm/fresh read objectives open until paired complete-outcome
measurements pass; do not reinterpret the loaded October 30 run as a speedup.

#### Installed SQL latency plan

Measure installed callers for the
[local storage publication work](15-data-structures-and-performance.md#local-storage-publication).

M8 coordinates these experiments under reviews 1 and 9. Start the
measurement work now. Keep the [deadline and worker sequence](#delivery-order-and-independently-reviewable-changes)
intact. Report these stretch goals separately from release criteria.

Use the existing [`items` workload](../../tests/performance/console/statements.py)
with one initial row `(1, 10)` for reads and updates.
Keep the persistent console as a control. Add a runner using the public
Zig SQL client and an independent PostgreSQL simple-query client against
the same installed Transit server. Pin the SDK package, Transit definition
and binaries. Use the same account authority, namespace, data, SQL, isolation
and synchronous durability. Record transport and authentication differences.
Time open separately, then measure from the first client call through
checked terminal delivery and result release. Include client pauses
between calls in the whole transaction timer.

| Proposed local target | p95 | Required observation |
| --- | ---: | --- |
| Warm `SELECT id, value FROM items WHERE id = 1` | ≤1 ms | One expected typed row, complete coverage and release. Check an absent key separately. |
| `BEGIN READ ONLY`, one such read, `COMMIT` | ≤5 ms | One authorized cut, correct row, terminal decision and reusable session. |
| One changed row in autocommit | ≤10 ms | Report INSERT and UPDATE separately. Require the original durable decision and exact counts. Time the first independent readback separately. |

Aim for the supported native SDK call to beat PostgreSQL wire at both
p50 and p95 in each matched case. Compare both against the absolute
target. Preserve all stronger native evidence. A client can win the
comparison while both miss the target.

The [installed SQL driver](../../tests/performance/console/installed_sql.py)
compared `d2a626d28` with `9d20a8ee2` on shared ext4 NVMe storage.
Warm runs checked 100 reads per client and revision. Mixed runs used
two rounds of ten sweeps twice in opposite build order. Pool the 40
raw observations per mixed case, including release. All restarts passed.

| p50 / p95 (ms) | Native base | Native candidate | PostgreSQL base | PostgreSQL candidate |
| --- | ---: | ---: | ---: | ---: |
| Warm point read | 26.29 / 33.35 | 17.26 / 21.69 | 20.09 / 29.46 | 14.46 / 17.90 |
| One-read transaction | 1,464 / 1,645 | 1,339 / 1,844 | 1,454 / 1,579 | 1,334 / 1,757 |
| Changed INSERT | 174 / 203 | 165 / 191 | 169 / 198 | 165 / 233 |
| Changed UPDATE | 214 / 237 | 210 / 276 | 206 / 232 | 210 / 295 |

Warm reads improved. A separate probe saw eight local Table calls and
zero foreground syncs on that path. Transaction p95 moved in opposite
directions across the two comparisons. BEGIN and COMMIT consumed a
median 94% of the candidate one-read interval on both clients. Prioritize
these boundaries and preserve independent readback timings. All absolute
targets remain open. The earlier nested inventory sync trial hit an
authority timeout and was withdrawn. Retain the ordered barrier.

The [local session](../../packages/zig/transit-sql-service/src/Session.zig)
can check identity in a fresh signed schema response when both routes
share one local owner. Cold and split routes retain the identity query.
At `8ae6e00eb` the warm probe counted zero separate identity requests
on both clients, down from one at `9d20a8ee2`. Table calls remained at
eight native and seven PostgreSQL. In opposite build orders on shared
ext4 NVMe, 200 ordinary warm reads per client and revision gave native
p95 of 23.27 → 22.30 ms and PostgreSQL 18.82 → 18.51 ms.

[Read-only settlement](05-transactions-and-atomic-composition.md#publication-cost)
at `4c4ed94ce` saved one catalog publication for a single Table.
A separate one-read probe counted 208 → 187 foreground sync calls at
native COMMIT and 196 → 178 on PostgreSQL. Both finished cleanup.
Counts include concurrent calls. Use uninstrumented runs for latency.

Warm reads also repeatedly decoded grants and required associations
on verified page hits. Reusing the existing record cache at the exact
root (`3245942bc` → `04eb150a7`) reduced native p50/p95 from 18.09/22.17
to 16.74/20.48 ms and PostgreSQL from 13.90/17.36 to 12.86/16.26 ms.
Each revision ran 200 ordinary warm reads per client on shared ext4
in opposite build orders. Both still exceed the 1 ms target.

**First review — attribute before changing the path**

- [ ] Extend the [installed read counters](03-live-storage-and-sql-cutover.md#measure-the-storage-work-of-one-table-read)
  to complete commands on both adapters. Correlate by run-local ordinal.
  Measure client CPU and elapsed time, request and response bytes, service
  admission, token lookup, preparation, snapshot or workspace open,
  batch production, disclosure, encoding, release and transaction settlement.
  Count owner calls, page reads, allocations, records, WAL appends and
  file and directory barriers. Track background and unassigned work.
  Reject lost, overlapping or unmatched samples. Report unmeasured time
  separately. Keep credentials, SQL, values and handles out of traces.
- [ ] Separate empty transactions from one and several reads on a single
  attachment. Vary the authorized catalog size while holding accessed
  rows fixed, then vary rows with a fixed catalog. Include first reads,
  unchanged borrows, first reads after each mutation, private updates,
  rollback and changed versus unchanged writes. Restart and verify the
  committed result independently. Use an idle window to detect background
  work and split foreground critical paths from aggregate counters.
- [ ] Run the ordinary builds first and repeat with probes. Use elapsed
  samples from ordinary builds for ranking. If a stage alone exceeds
  the whole budget, split it at the next owner boundary. Prioritize
  the largest reproducible cost. For each candidate, subtract only its
  non-overlapping critical path time per sample and recompute p95. If
  even removing that cost would miss the target, identify the next
  required change before starting the first. Verify gains with the
  complete path. Reject work shifted to cleanup, the next call or
  recovery without a lower total.

**Read experiments — one change per review**

- [ ] **Admission.** [`Executor.execute`](../../packages/zig/transit-sql-client/src/Executor.zig)
  sends a token. [`Registry.execute`](../../packages/zig/transit-sql-service/src/Registry.zig)
  searches for an earlier decision before preparation. `Executor.read`
  checks the prepared description but also prepares and releases a
  handle for each call. Compare those paths with a retained handle and
  identical fixed SELECTs sent with and without a token using the same
  decoder. Count prepares, executes, fetches and releases separately.
  Require evidence of a saved exchange or lookup before adding an API.
- [ ] **One read submission.** Start with a local, single-Table SELECT.
  Require the service to classify the bound operation before execution.
  Reuse the [native session contract](../../contracts/SQL_SESSION_V1.md)
  only if it can enforce read intent. Otherwise review the contract,
  rejection fixtures and SDK binding together with [M9](09-client-foundation-and-language-apis.md).
  Reject mutations, transaction control and effectful workloads before
  dispatch, including misleading text and changed bindings. Never remove
  tokens from general execution or infer authority from SQL spelling.
  Preserve [ordinal retry and completion](../../contracts/SQL_SESSION_V1.md#logical-results-and-fetch-acknowledgement).
  A lost interactive read cannot silently select another cut.
- [ ] **Client and wire cost.** If the native gap persists with equivalent
  owner work, count round trips, frame copies and allocations per result.
  Execute already carries batch zero. For a known final data batch verify
  zero successor fetches and time `close_result` separately. Test reusing
  bounded decode buffers, then reducing frame writes per exchange.
  Check short writes, lost batches, repeated fetches, terminal release,
  cancellation and a slow reader. Bound retained bytes per session and
  verify that a second command cannot consume the first command's result.
- [ ] **Local reads.** Count the calls made by [`Session.current`](../../packages/zig/transit-sql-service/src/Session.zig),
  binding and [`ReadCache`](../../packages/zig/transit-sql/src/ReadCache.zig).
  If repeated local calls dominate, test one bounded owner observation
  for compatible checks at the same authority point. Preserve signing,
  credential and policy checks, activation fencing and revalidation
  before disclosure. Race revocation and a changed frontier with buffered
  output. A prepared handle must see a later write on a new execution.
  A retained cursor must keep its original cut.
- [ ] **Private reads.** [Preparation](../../packages/zig/transit-query-direct/src/DirectTablePrepared.zig)
  obtains metadata. `Session.acquireTransactionPin` looks up the binding
  again. Count repeated [workspace recovery](../../packages/zig/transit-catalog/src/DirectTransactionRead.zig)
  through [catalog resolution and overlay](../../packages/zig/transit-catalog/src/DirectCatalog.zig).
  First test reusing freshly checked private metadata within one command.
  Then test one bounded reconstruction per owner dispatch if it still
  dominates. Require the exact transaction, revision, definition, source
  pin, private root and current rights. Reject pending work and stale
  revisions. Exercise savepoint rollback, conflicting updates, cancellation,
  schema replacement and memory exhaustion against the original path.

**Transaction and storage experiments**

- [ ] **Control cost.** [BEGIN](../../contracts/SQL_SESSION_V1.md#table-transactions-and-recovery)
  acquires the authorized catalog set even when no rows are read.
  Separate selection and pinning from [binding, advancing and observing](../../packages/zig/transit-sql/src/DatabaseRuntime.zig)
  the frozen call and [attaching its result](../../packages/zig/transit-sql-service/src/SessionTransaction.zig).
  If repeat inspection dominates, test returning verified current state
  from the same owner operation for a fresh completion. Keep the original
  inspection on replay or uncertainty. A replayed BEGIN must never
  reattach a closed transaction. If catalog size dominates, test bounded
  acquisition batches over the identical selected set. Never defer
  selection to first use or substitute an autocommit read.
- [ ] **Settlement steps.** [`TransactionWork.advance`](../../packages/zig/transit-sql/src/TransactionWork.zig)
  requests eight steps. [`settleTransactionBounded`](../../packages/zig/transit-catalog/src/DirectCatalog.zig)
  spends that allowance across preparation and cleanup, including
  read participants. Check 1, 4, 5, 8, 9 and 16 participants to cross
  both the two-pass and preparation limits. Record steps consumed,
  repeated opens, page publications and follow-up calls. Time the
  original decision, client completion and end of cleanup separately.
  If page reads dominate, test sharing immutable participant pages
  within one advance. If resuming dominates, test a bounded continuation
  from the durable cursor without reopening unrelated participants.
  Preserve the work limit. Compete with another session and interrupt before
  and after the decision with cleanup still due.
- [ ] **Transaction floor.** If binding and settling an empty transaction
  already exceed the read-only budget, count serial decisions and barriers
  separately at BEGIN and COMMIT. With [M5](05-transactions-and-atomic-composition.md),
  test combining adjacent records under one durable owner where the
  same original outcomes remain independently recoverable. Prove recovery
  after each lost reply and crash before extending the change to reads.
- [ ] **Durable changes.** Trace eligible single-partition DML separately
  from split commands and explicit transactions.
  Measure the synchronous floor with one writer on the target device.
  For post-write reads, [prior storage attribution](../history/qualification/performance.md#storage-work-per-verified-table-read--2026-12-23)
  found 48–57 syncs on replacement and none on unchanged borrows.
  Repeat that distinction before testing [M3's publication batching](03-live-storage-and-sql-cutover.md#measure-the-storage-work-of-one-table-read).
  Prove original pin and decision recovery at every changed barrier.
  If the floor exceeds the target, keep the miss visible and review
  the publication protocol or device profile with its owner. Async
  acknowledgement and waiting for another writer cannot qualify.

### 3. Complete connection continuations and preserve pure command engines

**Startup and command engines are delivered; host scheduling remains open.**
Reuse `StartupSession`, `Session`, `Wire.Startup` and `Wire.Session` in
[`transit-postgres`](../../packages/zig/transit-postgres/README.md),
[`transit-mysql`](../../packages/zig/transit-mysql/README.md) and
[`transit-sql-protocol`](../../packages/zig/transit-sql-protocol/README.md).
Their transitive import gates already exclude transport, storage, timers and
execution. `WireSessionDriver` and the host own effects; an engine invokes no
host callback. Pure credential/crypto helpers do not authorize a session.

The next change replaces blocking host progress around these events. First drive
one complete startup, authenticated statement, partial output, cancellation and
close through the proposed scheduler with delayed host completions. Then cover
both wire protocols and native HTTP, preserving logical sessions independently of
HTTP sockets. Do not reduce the production pool after a codec-only prototype:
TLS, credential/native admission, owner waits, final authorization and cleanup
must all run through the bounded implementation.

Retain fragmented/coalesced handshake, failed TLS upgrade, exact MySQL capability,
PG SCRAM single-use and native destination-binding tests. Inject credential
rotation between challenge and admission, delayed completion after abort/slot
reuse, short drains and disconnect before session publication. Reserve command
state before login success. Erase credential buffers only after the last borrower
joins, independently of ordinary frame/output reuse. Failed output cannot retry a
prefix or append an error frame to a possibly transmitted response.

Preserve PG deferred writes until valid Sync, failed-cycle draining and suspended
portal cuts; MySQL sequence/capability/parameter-type state and `CLIENT_FOUND_ROWS`;
and TSR1 commitments, ordinal retries, Stream progress and verified completion.
After parking, reacquire current disclosure authority before buffered metadata,
rows or terminal counts leave the host. Re-observe a write's original outcome;
never execute it again to regain an output guard.

Keep the 32-row SQL wire batch, encoded byte budget, storage page and caller
window distinct. Cover the current scalar widths/decimals and 0/1/32/33/65-row
boundaries, prepared/empty metadata and strict unsupported-type refusal. Seal
backing allocators around actual warmed startup/command/reset/refusal/drain cycles;
measure TLS, execution, libc and OS allocations separately. Existing framing or
TLS-reserve checks do not establish installation-wide zero allocation.

### 4. Replace timer races, then bound runnable workers

Audit [`transit-client`](../../packages/zig/transit-client/src/root.zig)'s nested
request deadlines as well as `boundedHandle`, HTTP header/handler deadlines and
TLS read/write paths. Reuse the existing `Transport` socket `operateTimeout`
implementation; the missing work is end-to-end propagation and outer-race removal.
Include the host's 5 ms authentication-progress loop and its separate timer task. Use `io.operateTimeout` for absolute socket deadlines;
partial reads/writes, TLS retries and queueing cannot restart the budget.
Compute, owner-lock, storage and upstream waits need bounded interruption or
explicit bounded work units. Do not remove a timer before its non-socket work
has a replacement cancellation path.

Build readiness-driven socket scheduling around step 3 continuations, with
separate bounded blocking-storage/crypto work where required by the pinned
runtime. Reuse `transit-io.Notification` registration/recheck/generation semantics
for eligible waits; notifications never establish acceptance. Choose the backend
from measured pinned-platform support, without making io_uring a prerequisite.
Account for all co-hosted pools and worker stacks, not only SQL's pool.

Make the scheduler change in two reviews: first prove a bounded host driver can
park input/output and outstanding owner work while retaining exact event tokens;
then change worker sizing and admission defaults. Derive runnable capacity from
effective CPU affinity/quota plus a documented fixed service allowance. Connection
limits size state/buffers, not runnable threads. Inventory nested synchronous
local calls and mutex ordering; a parked SQL task must not hold an owner lock
needed by its completion or control request. A separate bounded blocking lane
must not become one hidden thread per connection. Preserve the #362 bounded local
lane waits and #381 foreground-claim release: recovery must be able to run when
the foreground awaits an original accepted conflict. A parked task cannot retain
the data/control lane or execution claim required by its completion.

Freeze fair per-account data/auth/control/recovery admission in bytes and slots.
Reserve control progress through downstream queues and locks; give data and
recovery nonzero service under control load. Before reducing workers, demonstrate
more idle/slow connections than workers, blocked storage, handshake load,
request-record exhaustion, cancellation and shutdown. Join every borrower before
slot reuse and run OpenSSL cleanup on each worker before freeing its reserve.
Report CPU, memory, task records, queue tails and refusals alongside latency.

### 5–6. Complete local ownership and coarse remote placement

Finish configuration integration at its existing
[`ConfigurationOperations`](../../packages/zig/transit-sql-service/src/ConfigurationOperations.zig)
owner. Add typed dispatch where the owner is in process; where the installation
supervisor must remain separate, use an explicit bounded owner command/read
handoff. Preserve original reload identity, expected generation, partial and
pending-restart outcomes. Never give the node a second installation configuration
authority or relabel an unavoidable supervisor exchange as a database loopback.
Qualify readiness, disabled-account recovery, fingerprint-fenced replacement,
listener/certificate changes and joined shutdown with the existing CLI lifecycle.

For remote placement, the database-side service owns Registry, DatabaseRuntime,
prepared metadata, result cursors, transaction context, pins and recovery. The
standalone gateway owns protocol/authentication attachment and bounded output
only. Map PG names/portals and MySQL statement IDs to generation-bound server
handles. A simple statement makes one coarse execute submission; prepare,
authentication, fetch/repeat, transaction attachment/control and disclosure
checks remain explicit exchanges. Do not equate that count with WAL commits.

Reuse native SQL carriage and shared result consumption where possible. Native
mutations retain their original SQL/token fingerprint even with prepared
metadata. PG/MySQL still lack a caller-carried durable token: allocate/retain
one attempt at the owning service and expose authorized operation inspection;
reconnect must never replay the SQL automatically. Missing initial responses,
server/edge replacement and uncertain commits resolve by original identity.
Interactive cursor loss is incomplete, not permission to splice a new SELECT;
captured reopening follows its own contract. Remove the superseded remote
fine-grained execution path in the same cutover while retaining public direct
HTTP APIs for actual direct callers.

**Exit:** local/HTTP dispatch equivalence and local/remote statement histories
agree on values, counts, cuts, definitions, denial and original outcomes. Check
revocation after server materialization and after frontend buffering, duplicate
and conflicting tokens, transaction savepoints/reattachment, lost commit and
settlement replies, startup, control saturation and the unchanged native recovery
schedule. No second recovery owner and no automatic local-to-remote fallback.

### 7–8. Integrate service and data-kind adapters behind their owners

Extract Flight protobuf/Arrow framing from query/ticket/service effects, and
Serving HTTP/SSE/WebSocket framing from signed dispatch and attachment tasks.
Share admitted buffers, deadlines and runnable scheduling while retaining the
supported capability matrix. Flight remains finite and read-only with its
original requester, sequence, retained manifest and ticket lifetime until an
explicit owner-contract cutover qualifies direct SQL execution. No implicit
DoPut, transaction, broad type or ephemeral-cursor support follows from hosting.

Preserve browser `BROWSER_V1` one-use claims, original mutation recovery,
provider/JWKS freshness, secret commitments, session expiry/logout, source
publication identity and final bounded disclosure. Activation reconciliation
must not retry OAuth exchange. Keep current 500 ms reactive/browser checks and
trusted-time/lease checks unless their own contract gains an equivalent
notification mechanism. Zero settled-idle SQL requests is not zero traffic for
active watches or required lease maintenance. No socket closure cancels an
accepted Serving command or confers physical cleanup authority.

Gate each direct KV/Stream/Queue/Document adapter on its public signed operation,
authorization, exact receipt/cut, paging and recovery contract plus the actual
SQL lowering when SQL is exposed. Reuse M4 results and M6/M7 participants;
reading/closing a result must not ACK a Queue or commit a Stream offset.
The current regression set includes named KV, native Queue waits, mixed
transactions/paired transfers and automatic DLQ; SQL DDL/inspection,
PRODUCE/ENQUEUE, positional/grouped CONSUME, COMMIT OFFSET, CLAIM, ACK/NACK and
renewal. Preserve the exact group generation and authenticated coverage even when
LIMIT completes a SQL result before the retained native interval is exhausted.
Wire row counts/command tags cannot substitute for native progress descriptors.
Exercise typed pending discovery with interleaved Table, log, transaction and branch records,
including pages containing only work excluded from SQL recovery. Keep Table-only
SQL transaction selection unchanged until M6 supplies mixed SQL. Add remaining
SQL WAIT, acquisition predicates, mixed SQL and finite
`STREAM_SLICE` only when R6 qualifies them; no adapter-local claim retry or
automatic offset settlement is permitted.
Require independent caller, after-buffer revocation, lost-reply and restart
proofs. For the Document/Station handoff, include the shared ABI/SDK, Query,
Board and deployment migration and worker/courier-free direct lifecycle.
Unsupported combinations reject explicitly; there is no actor fallback that
pretends to satisfy the new direct profile.

### 9. Qualify, publish and decide completion

Build on the [existing layered wire tests](../../tests/interfaces/sql_wire/README.md)
and [registered suite](../../tests/runner/suite.json). Map every existing fault
assertion to its retained/replacement test before decomposing `gateway.py`.
Add event/buffer and scheduler models with negative controls and selected actual
owner replay; a model pass does not prove socket scheduling or disk durability.
Keep SCRAM defaults and full security checks; timing fixtures may only use
already permitted explicit settings identically in both arms.

| Gate | Required evidence |
| --- | --- |
| Semantic regression | Owning package checks; `just test::sql-wire-contracts`, `sql-gateway`, `sql-sessions`, `sql-log-declarations`, `sql-transactions`, `sql-wire-gateway`, `sql-wire-types`, `sql-wire-tls` and `sql-result-allocations` via the existing `test::` namespace; independent native/PG/MySQL callers, empty/multi-batch/repeated/incomplete results and exact transaction outcomes |
| Installed composition | Run `just test console-latency-gate` in the pinned `ci-experience` shell, then `just test server-sql-types`; retain the [SQL validation loop](../../tasks/README.md#sql-interface-validation) for scalar/adapter changes. Existing `test::server-sql`, `server-sql-local`, `server-sql-lifetimes`, `server-direct-tables`, `server-direct-faults` and `declarative-browser`; unchanged defaults, recovery schedules and original operation identities |
| Existing direct data owners | `just test::direct-kv`, `direct-state-transaction`, `direct-mixed-transaction`, `direct-queue-transfer` and `direct-log-token` in the `test::` namespace; Queue waits and typed pending pagination, including non-SQL branch entries. These native checks do not qualify mixed SQL or direct Documents. Extend existing SQL session/log suites for original grouped results, offset settlement and renewal, including empty, partial-LIMIT and after-buffer revocation. |
| Adapter migration | Registered Flight/ADBC, Serving/reactive/browser and affected direct SDK/ABI tests; actual clients, explicit unsupported capabilities and disclosure revocation |
| Storage/authority changes | Relevant contract/core/storage/retained-graph and model/disk fault checks, including original token and pin recovery; logical publication and physical durability evidence reported separately |
| Resource/performance | Paired uninstrumented console runs plus separate bounded traces; zero settled-idle SQL calls, zero local database loopback calls, counted coarse remote exchanges, warmed allocation boundary, core-bounded workers and fair progress under saturation; sustained maintenance debt measured |
| Common revision | Select complete affected clean lanes from the current suite, including `just ci clean --lane interfaces-sql` and `--lane installation-ui`; add core/storage/bindings/browser lanes when affected. Run deployment placement separately. Record skipped/incomplete cases and source/binary identity. |

Run these through pinned `nix develop` and the registered task-specific shells.
Before opening/updating any implementation or documentation PR, run the separate
baseline gates from the repository root:

```sh
nix develop --command just check fast
nix develop .#docs --command just transit-docs::install
nix develop .#docs --command just transit-docs::check
```

Dependency installation is preparation, not a check. Public contract/ABI changes
also require `just check contracts` and affected caller/binding checks. Browser
changes require `just transit-board::check` and affected browser proofs. Before
pushing implementation/test changes, run the affected `just ci clean --lane NAME`
checks against committed HEAD; choose dependencies from the current suite rather
than relying on historical lane contents. A failed/incomplete required gate blocks
PR publication, not investigation. This planning-only edit needs no runtime suite
and establishes no runtime pass.

Fully qualified local changes can ship before remote/service/data-kind gates,
but cannot close M8. Promote implemented behavior and limits into SQL/session,
security, caller, Flight/Serving/browser references; host/node/CLI guides and
service/storage Internals as each slice lands. Record executed evidence in the
existing qualification ledgers, with raw artifacts and explicit omissions.

The final review must reconcile every P0–P6 obligation, each required M6/M7
handoff and each performance objective below. Preserve earlier failures and
unresolved accepted work; fresh successful fixtures do not settle them. Mark the
milestone and index Completed only when their required gates actually pass.

## Acceptance checklist

- [ ] Execute the milestone-specific caller or experiment criteria below; retain
  failures, incomplete outcomes and the limits of each profile.
- [ ] Verify the required dependency, authorization, recovery and resource boundaries
  through their owning checks before declaring the profile complete.
- [ ] Link executed results, update the public owners, and review every delivery
  and acceptance item before changing the milestone and index to Completed.

### Installed SQL latency decisions

- [ ] Freeze the [workload and targets](#installed-sql-latency-plan) before
  timing. On an otherwise idle host use at least three alternating
  control/candidate pairs with 100 measured operations per arm and case
  per pair. Rotate client order within both arms. Share an unchanged
  installation for warm reads. Give mutations equivalent fresh stores
  and verify identical starting state. Separate the first read after
  restart or change, warm-up, and steady samples. Record every attempt.
- [ ] Report paired and pooled p50 and p95 using nearest rank, maxima,
  failures and [resource costs](#performance-objectives-and-experiment-design).
  Compare complete transactions directly. Require the absolute limit in
  every candidate arm. For each percentile first measure the largest
  absolute gap between identical control runs with reversed client order.
  Require the native lead over wire to exceed that gap in every pair
  before claiming a win. Mixed results leave the relevant goal open.
  Keep memory-backed diagnostics separate from the physical disk gate.
- [ ] Reject any improvement with incomplete coverage, a wrong count,
  stale disclosure, an unresolved outcome or a regression in durability,
  deadline enforcement, control progress or bounded cleanup. Inject lost
  replies before and after admission, restart, then resolve by original
  identity. Check that a rival token binding cannot publish a second
  result. Rerun the [validation gates](#validation-and-completion) and
  [M6 console checks](06-streams-queues-and-durable-runtime.md#acceptance-on-the-sdk-pin)
  on the qualifying pair. Record remaining misses by owner.

### Validation and completion

For implementation, execute the existing package `test` steps for
`transit-client`, `transit-sql`, `transit-sql-service`, `transit-sql-host`,
`transit-http-server` and affected TLS code with ReleaseSafe. Extend existing
test owners rather than creating an unregistered parallel harness. Run the
affected node-concurrency, native wait and original-operation checks through
their registered [test tasks](../../tasks/test.just). In particular, use:

```sh
nix develop --command just check fast
nix develop .#docs --command just transit-docs::install
nix develop .#docs --command just transit-docs::check
nix develop --command just check contracts
nix develop --command just test sql-wire-contracts
nix develop --command just test sql-wire-types
nix develop --command just test sql-sessions
nix develop --command just test sql-log-declarations
nix develop --command just test sql-wire-tls
nix develop .#ci-experience --command just test console-latency-gate
nix develop .#ci-experience --command just test server-sql-types
```

The existing focused `sessions-wait` selection in the
[SQL session proof guide](../../tests/interfaces/sql_sessions/README.md)
supports iteration; it does not replace the complete installed log/session
proofs. Preserve ordinary/prepared queries, empty and multi-batch results,
scalar parity, original accepted-write recovery and disk restart. Exercise the
fragmented native HTTPS header schedule added in #387, as well as its expired
ready-socket and buffered-TLS controls.

Before pushing implementation, commit the final source and execute
`nix develop --command just ci clean --lane NAME` for `core`, `storage-query`,
`interfaces-sql`, `interfaces-relational` and `installation-ui`, which own the
changed client/node/SQL paths and original-write recovery helper. Record
the revision, commands, exact outcomes and evidence paths; required failures or
incomplete runs block opening/updating the implementation PR. Run heavy lanes
and timing gates sequentially on the shared host. Keep latency workloads and
thresholds unchanged. The prior PR's startup-gate failure and diagnostic rerun
remain attributed to their original attempts; merged source and older-definition
passes do not qualify this base or explain those failures.

Runtime acceptance requires all four
commit exits and applicable gates at the final implementation revision. Record
the exact remaining timer owners and cancellation limitations in the public
component guides and link executed evidence from qualification history.

M8 remains **In Progress** after this slice. The next implementation unit is the
bounded resumable host proof using these same deadline/borrow boundaries, then
CPU-based worker sizing and fair admission. This slice makes no throughput,
allocation-reduction, scheduler-fairness or #211 latency-closure claim.

### Measurement handoff and completion decisions

The [container campaign](../../tests/performance/load/containers.md) is an
additional scheduler-pressure control after owning correctness and latency gates.
Freeze the last successfully promoted image's digest, channel commit and release
checksums once; record the driver separately. Run one-node then three-node profiles
with the same aggregate budgets and no competing build/campaign. Never rebuild
the measured runtime from the driver checkout or silently substitute a candidate.
An explicitly labeled candidate investigation is separate from scheduled evidence.

Persistent console pipes include client overhead and do not measure TCP/TLS;
three client-routed independent authorities on one Docker host do not establish
replication, shared data or multi-host scaling. Report exact values/counts, complete
sample inventory, original uncertain writes, retained restart and joined cleanup.
PIDs/RSS snapshots do not prove allocations or physical syncs. #378/M14 own expanded
topologies and regression-budget review; M8 still owns ingress progress and latency.

Keep these decisions explicit at review boundaries:

| Decision or risk | Required resolution before proceeding |
| --- | --- |
| Pinned I/O backend cannot park a nested operation | Demonstrate a bounded offload/completion path or retain current sizing for that profile; do not claim core-bounded hosting from pure codec tests. |
| Reentrant local calls or recovery compete for the same lane/claim | Document lock and lane ownership, inject saturation plus post-acceptance conflict, and prove cancellation/recovery complete before switching the driver. |
| Remote credential translation or buffered disclosure is underspecified | Settle the authority contract and negative fixtures before enabling remote delegation. Additional current-policy exchanges stay visible in the one-submission scorecard. |
| Unqualified M6/M7 adapter is unavailable | Ship the qualified existing profile and keep the full handoff open. No actor fallback, invented SQL, implicit release/ACK or new retention TTL. |
| New definition or filesystem changes invalidate old controls | Freeze matching fresh control/candidate installations; keep old failed histories with their original binaries. Qualify EFS/Fargate separately through the deployment owner. |
| Latency improves by deferring settlement, readiness or cleanup | Reject the comparison unless terminal truth, first verified result and bounded recovery/maintenance debt meet the same workload contract. |

For each P0–P6/S0–S6 gate, record the implementation revision, public owner,
executed command/profile, artifact identity, result and remaining limitation.
Retain historical failures and record whether their original operations were
resolved, only their cause was explained, or neither. A milestone closure needs
the required service/data-kind handoffs and measured objectives as well as local
Table correctness. Broader deployment, SDK and release claims remain with their
owners. Do not replace an unmet numerical target with a source-level proxy.

### Compatibility and rollout gates

Internal factoring preserving bytes/stored meaning needs no invented version.
Every incompatible authentication, configuration, session, wire, ABI or stored
semantic change follows the current-v1 hard cutover: replace the shared definition,
regenerate schemas/signing/ABI fixtures, migrate consumers/installations together
and reject missing/foreign definitions before execution. Align package versions
and internal pins; run `python3 -B tasks/version.py` after manifest changes.

Local/remote modes are placements of the same current contract, not legacy
profiles. Preserve pending operations and retained data without reset or
reinterpretation; match old artifacts with their original build for resolution.
Remove superseded gateway-only execution/recovery after qualification. Retain
direct HTTP APIs used by public typed callers even when SQL no longer needs them.

### Completion evidence

M8 closure requires evidence for each selected capability:

- [ ] **Execution/authority:** zero co-hosted database loopback calls, coarse remote
  submission, exact operations/current rights/fences and M4/M5 semantics; default
  bootstrap and unchanged native recovery pass.
- [ ] **Recovery:** zero settled-idle SQL traffic; execution, accounting, external
  requests, transaction cleanup and pins survive wake/park, restart, denial and
  lost replies. No in-memory queue replaces durable pending history.
- [ ] **Protocol/resources:** pure codecs, bounded buffers through I/O/cancellation,
  scoped warmed-allocation evidence and core-bounded workers with control progress.
- [ ] **Service/Document handoffs:** Flight/Serving hosting preserves supported
  lifetimes/authority. Direct Documents require M7 owner, caller/ABI/SDK, Query,
  Board and deployment migration, with worker/courier-free recovery. Stream/Queue
  routes require M6 equivalents. Keep these open if only the Table slice ships.
- [ ] **Performance:** report ≤190 ms and ≤19 ms INSERT goals separately as achieved
  or open, with matched console ratios and independent readback. Include refreshed
  reads, UPDATE/DELETE, resources/control latency and bounded maintenance debt.
  Unmet #211 publication targets retain explicit ownership; component completion
  cannot close 10×/100× qualification.
- [ ] **Publication:** one committed revision has required checks and public semantics;
  milestone/index status agree. Documentation checks establish no runtime guarantee.

## Delivered scope and evidence

### Current implementation and evidence

**First deadline slice after this audit:** the HTTP owner now sets absolute
socket deadlines for plain and native TLS headers without a header timer/work
pair. Buffered parsing checks the same deadline; body, output and joined
non-socket handler cancellation use the original request budget. PG/MySQL
authentication shares one timestamp across startup I/O and an event waiter,
replacing the five-millisecond polling loop. Output caps use exact timestamps.
Socket and TLS guards also reject expired operations when the socket is ready
or decrypted bytes are buffered, before consuming input or advancing TLS output.
The [SQL host ownership matrix](../../packages/zig/transit-sql-host/README.md)
records the affected borrows, authority and cancellation owners; the
[HTTP](../../contracts/HTTP_SERVING_V1.md) and
[wire](../../contracts/SQL_GATEWAY_V1.md) contracts retain their existing limits.
These are implementation changes within the current definition.

Package controls cover expired buffered input, stalled headers without timer
tasks, body/handler cancellation and joins, pipelined reuse, spurious event wakes,
expiry, cancellation and exact output caps. The independent native TLS schedule
adds fragmented-header expiry before ordinary authenticated session use. The TLS
probe covers expired buffered reads/writes and unchanged byte/record sequencing
through both protocol upgrades and TLS versions. PR
validation records the executed integration and clean-checkout outcomes.
P3 remains open: command/handler cancellation tasks, signed-client propagation,
resumable host progress, fair queues and CPU-sized worker defaults still require
their remaining contracts and proofs. This slice does not close P0/P5 measurement
controls, local configuration handoff, remote authority, or M6/M7 incoming gates.

The public [runtime owner](../../packages/zig/transit-sql/docs/runtime.md),
[SQL host](../../packages/zig/transit-sql-host/README.md),
[wire contract](../../contracts/SQL_GATEWAY_V1.md) and
[Stream/Queue SQL profile](../handbook/reference/sql/streaming.md) define current
behavior. The following source inventory separates it from remaining delivery.

| Boundary at this source | Delivered work to preserve | Remaining M8 obligation |
| --- | --- | --- |
| SQL placement and authority | Installed SQL runs in the node; signed typed `LocalEndpoint` calls use the same native/Table owners, policy, locks and final disclosure fences as HTTP. The local dispatcher has four data, two control and four wait lanes. | Complete configuration-owner handoff and common-revision local/HTTP lifecycle evidence. Lane counts are current admission bounds, not the target runnable-worker formula. |
| SQL recovery | `DatabaseRuntime`, Registry and `ReadCache` retain original tokens/cuts, foreground settlement, complete paged discovery, wake generations and actual session leases. Settled owners park. | Preserve execution claims, scan-to-park correctness and separate execution/accounting/pin obligations under the new scheduler and every typed pending kind. |
| Connection protocols | #295/#299/#315 deliver pure `Wire`, PG/MySQL `Session` and `StartupSession`, partial input/output and generation-fenced host completions. Credential/TLS effects remain hosted. TSR1 is pure. | Drive those engines without a blocking task per connection; extend pure boundaries to the selected HTTP/Flight/Serving framing. No repeated startup extraction. |
| Socket deadlines | [`transit-tls-server.Transport`](../../packages/zig/transit-tls-server/src/root.zig) already uses `io.operateTimeout` for socket reads/writes, including partial TLS records. | Remove eligible outer `connectionDeadline`/`boundedHandle`, HTTP header/handler and signed-client timer races only after their non-socket cancellation responsibilities have replacements. Socket support alone does not make the host resumable. |
| Worker residency | [`transit-sql-host`](../../packages/zig/transit-sql-host/src/root.zig) sizes `Threaded` with account count, eight workers per wire slot and further native-listener reserves. [`transit-io`](../../packages/zig/transit-io/README.md) owns bounded task slabs and joined worker cleanup. | Effective-CPU-bounded runnable work across the entire installation, separately bounded parked state and blocking work, fair admission and measured progress before reducing defaults. |
| Fresh reads and finite managed work | #356 delivers explicit current Table capture and bounded multi-row `DFP1` pages/output statements. #361/#365 add Catalog-owned `CPR1` replacement progress and `SOR1` original staging/closure above `TXR1` candidates. | Remeasure complete results and successors with normal maintenance; preserve original cuts, staging ownership and collection. M12 owns remaining finite recovery/fairness and incremental execution. |
| Foreground contention | #362 bounds local lane acquisition; #381 releases a foreground wire claim after an accepted-operation conflict and waits for original recovery. #384 moves activation-reply-loss injection to the actual co-hosted boundary. | Carry the same cancellation/deadline through admission and recovery. Force conflicts before and after commit, revocation and activation loss without redispatching SQL or holding the claim needed by recovery. |
| M6 ingress | Declarations, PRODUCE/ENQUEUE, positional/grouped CONSUME, COMMIT OFFSET, CLAIM, ACK/NACK and renewal are executable through shared SQL owners. #367 adds exact group/progress descriptors. Native mixed transactions and automatic DLQ owners exist. | SQL WAIT, payload-aware Queue acquisition, finite `STREAM_SLICE`, mixed SQL and transactional Station remain M6 handoffs. Group assignment/read release stay native; wire row counts cannot fabricate authenticated progress. |
| M7 Documents | #319/#354 integrate causal maps, ordered trees, BP inspection and verified JSON/XML/MIME candidates; #370 adds retained partition membership and bounded head pages. | Protected staging, public direct lifecycle/discovery, transaction participation and the coordinated consumer cutover remain M7 gates. Component collection cuts are not installed direct Document ingress. |
| Types, catalogs and queries | #351 adds selected psql catalog inspection; #355/#377 extend/correct historical evidence; #374 admits scalar widths and exact decimals across native/PG/MySQL; #383 adds typed relational grouping, HAVING, ORDER BY/LIMIT and forward revision semantics. | Preserve exact schema/collation, empty/prepared/binary values, historical bindings and original revisions. These do not widen Flight's int64 profile or establish every SQL dialect/analytical combination. |
| Startup and storage publication | Earlier startup reductions remain; #384 publishes immutable files and recoverable installation assemblies without requiring `RENAME_NOREPLACE`. | Requalify startup/replacement under the new I/O owner, including interrupted assembly and retained history. Local injected syscall tests do not qualify EFS/Fargate or cross-client lock-loss behavior. |
| Other ingress placements | Standalone SQL still runs Registry/runtime with fine-grained HTTP direct clients. Flight retains durable Query/Station requesters; Serving/browser hosts retain signed native/effect owners. | P2c server-owned remote execution; shared Flight/Serving host integration and pure codecs with unchanged authority/capture lifetimes. |

Merged source does not certify a combined pass. Retain these evidence boundaries:

- [Startup continuation qualification](../history/qualification/sql.md#connection-startup-continuations--2026-11-01)
  records a complete clean SQL lane and separate failed/incomplete installation,
  workbench and browser attempts at its named revisions. Do not reopen delivered
  codecs or treat later fresh passes as explanations of those failures.
- [Scalar parity](../history/qualification/sql.md#scalar-parity-across-sql-interfaces--2026-11-04)
  records the copied ReleaseSafe server, all 23 installed smoke stages, independent
  driver matrix and unchanged latency gate at `1c2d29038…`, plus the bounded-error
  follow-up. It is not a complete clean-lane or current-HEAD qualification.
- [Owned original staging](../history/qualification/query.md#owned-original-staging-and-closure--2026-11-03)
  records scoped owner/installed checks. Combined process-death, growth, fairness
  and resource evidence remains with M12.
- The [older F0 scorecard](../history/qualification/performance.md#managed-staging-and-sdk-diagnostic-baselines--2026-11-02)
  predates current capture, page batching and later definitions. Its failed
  operations and timings remain historical controls, not this source's results.
- The [nightly container campaign](../../tests/performance/load/containers.md)
  and console latency gate are now implemented measurement infrastructure.
  Registration, a successful build or a promoted image alone is not an executed
  campaign. #378 tracks publication prerequisites and incomplete profiles.

[Planning provenance and earlier records](../history/roadmap.md#m08)
retain the original source, decisions and qualification limits. The checklists
above own current delivery; earlier plans do not add another execution sequence.

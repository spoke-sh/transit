# 9. Shared client runtime and native bindings

[Roadmap](README.md) · **Status:** In Progress

[Design](#design) · [Delivery](#delivery-checklist) · [Acceptance](#acceptance-checklist) · [Evidence](#delivered-scope-and-evidence)

## Outcome and scope

Expose bounded data and SQL operations through shared Zig clients and a Station-independent ABI and port, preserving original outcomes across caller loss.

**Next delivery:** Finish principal coordination and aggregate resource accounting
in the existing context. Use those bounds for ordinary settlement and managed
result handles before exposing the data bridge. Direct Documents depend on M7.

**Planning review target:** 2026-12-19 for the repository handoff. Revisit the
completion forecast when the P0 capability inventory identifies the remaining
ABI changes and the P2 resource baseline is available. The independent data
bridge and M7 participant contract still block an end-to-end estimate.

## Design

### SDK handoff

The [original M9](https://github.com/spoke-sh/transit/blob/21fa4c15537f98a7bf2a8240b980bf161dc41cb6/docs/roadmap/09-client-foundation-and-language-apis.md)
records the decisions and evidence before this split. Transit owns the shared
Zig implementation, protocol, native ABI and hosts, runtime consumers and domain
proofs. The [transit-sdks roadmap](https://github.com/spoke-sh/transit-sdks/blob/main/docs/roadmap/README.md)
owns the public language packages, generators for their resources, examples,
installed tests and performance campaigns. The transfer leaves the original
acceptance gates open. Transit builds without checking out the SDK repository.

| Original work | Transit handoff | SDK delivery owner |
| --- | --- | --- |
| P0, P1, P3 | Neutral operation matrix, shared data dependencies, reflected ABI and bounded port | [1. Language contracts and independent packages](https://github.com/spoke-sh/transit-sdks/blob/main/docs/roadmap/01-language-contracts-and-packages.md) |
| P2, P4 | Scoped admission, joined ownership, settlement and original-operation recovery | [2. Direct calls and recovery](https://github.com/spoke-sh/transit-sdks/blob/main/docs/roadmap/02-direct-calls-and-recovery.md) |
| P5 | Verified readers and transaction controls over the existing owners | [3. Results and transactions](https://github.com/spoke-sh/transit-sdks/blob/main/docs/roadmap/03-results-and-transactions.md) |
| P7 | Per-kind caller and transaction contracts as M6 and M7 qualify them | [4. KV, Streams, Queues and Documents](https://github.com/spoke-sh/transit-sdks/blob/main/docs/roadmap/04-data-facets.md) |
| P0, P6, P8 | Native baseline, coordinated cutover and evidence for the same runtime revision and definition | [5. Installed qualification and performance](https://github.com/spoke-sh/transit-sdks/blob/main/docs/roadmap/05-installed-qualification.md) across SDK milestones 1–4 |

P0/P1/P2/P4/P5 remain In Progress. P3/P6/P7/P8 remain Planned. The first
integration checkpoint covers Tables, finite SQL and local Table transactions.
It can proceed before the Document handoff. A Table-only checkpoint leaves P7
and P8 open. [M23](23-service-and-sdk-coverage.md) coordinates broader service,
language and platform coverage. [M36](36-programming-model.md) retains full mixed
programs with subscriptions, recorded effects, typed calls and Station behaviors.

### Prerequisites and split ownership

Consume the [installed data lifecycle](03-live-storage-and-sql-cutover.md),
[statement results](04-statement-results-and-consumption.md),
[transactions](05-transactions-and-atomic-composition.md),
[declarative streams, queues and durable runtime](06-streams-queues-and-durable-runtime.md),
[logical document storage and Station decoupling](07-document-storage-and-station-decoupling.md)
and [gateway architecture, sans-I/O wire protocols and direct-plane ingress](08-gateway-architecture-and-protocol-ingress.md).
Use each executable operation as it qualifies. M7 and M8 must still migrate
their existing affected consumers with their own cutovers.
[M13](13-declarative-serving-and-reactive-dataflows.md) owns publication and
subscription semantics and browser/REPL journeys. Board and browser packages
remain in Transit. Current behavior belongs to the
[caller reference](../handbook/reference/callers.md),
[SDK reference](../handbook/reference/sdks.md) and
[client/framework account](../handbook/internals/client-framework.md).

### Package and contract decisions

Catalog imports the low-level `transit-client`. Keep the dependency one-way.
The proposed data bindings and separate data host preserve the raw-only
artifact's dependency closure. P0 checks the build graph and loaded artifacts
before the public cutover.

| Package or boundary | Intended responsibility |
| --- | --- |
| Existing `transit-protocol`, Fuze types and domain contracts | Canonical identities, values, definitions, cells, collation/encoding descriptors and operation evidence. One reflected source per neutral type. |
| Existing `transit-client` | Low-level signed native operations, signatures, exact frozen requests and application-owned native loops. Preserve raw-only use. |
| Existing Catalog, direct Query, storage and Document owners | Their current data operations and reusable mechanisms. Extract only genuinely shared code from Station into the appropriate existing owner; create another library only when the dependency audit demonstrates a separate reusable responsibility. |
| Existing `packages/zig/transit-data-client` | Extend the explicit Catalog caller into a bounded client context over public Catalog/native callers and `transit-sql-client`, with operation preparation/settlement and recovery-store hooks. No new execution authority or application workflow scheduler. |
| Proposed `packages/zig/transit-data-bindings` | Shared data context/operation/result ABI and native port schemas, consuming the data client. Extract ordinary catalog/query/logical codecs from Station bindings; behavior and turn actions stay with Station. |
| Existing `apps/transit-client-host`; proposed `apps/transit-data-host` | Preserve the lightweight raw port. Compose all data facets, with optional raw operations, in one data host per application context. `transit-station-host` retains behavior composition and consumes shared types/bindings. These are local host artifacts, not additional network services. |

Audit remaining Station Table, publication and immutable index uses and
[`CatalogAbi`, `QueryAbi` and codecs](../../packages/zig/transit-station-bindings/src/Abi.zig).
Extract reusable data mechanisms through real package interfaces with their
own manifests and checks. Keep behavior and turn adapters in Station.
Retain existing native-turn paths until their atomic replacements qualify.
Preserve raw-only use, pure codecs without I/O and one shared type identity
across all consumers.

Define the neutral context, handle and recovery-store contract before exposing
the ABI. Keep domain semantics in [data lifecycle](../../contracts/DATA_LIFECYCLE_V1.md),
[direct Table](../../contracts/DIRECT_TABLE_V1.md),
[SQL results](../../contracts/SQL_RESULTS_V1.md) and
[SQL sessions](../../contracts/SQL_SESSION_V1.md). Generate ABI declarations
for ownership and transport from those owners.

### Proposed neutral client-context contract

These P0 decisions constrain future P2–P6 work. Existing Zig operations have
their own published limits. The proposed ABI still needs reflected types
and failure fixtures.

#### Identity, configuration and operation classes

A context has one local generation, explicit transport/trust configuration and
credential providers. A facet binds a complete authority instance/realm and its
own account or principal/role scope. Configuring two facets does not equate their
identities or grant permissions. Context creation validates local configuration
and reserves capacity; network negotiation is explicit and reports the selected
server definition/capabilities. Pure values require neither a context nor I/O.

| Operation | Identity and authority | Observable outcome and recovery owner |
| --- | --- | --- |
| Pure codec/type/plan conversion | Current format definition and supplied logical type; no permission claim | Owned output or local refusal; no durable recovery record |
| Metadata-dependent preparation | Complete facet scope, current rights and exact observed definition | Immutable prepared work, observation and definition; preparation is an authorized read |
| Independent Catalog change | Original operation binding, content and current permission | Domain acceptance/progress/terminal evidence; frozen intent/reference survives uncertainty |
| SQL statement | Account, service instance, original client token and session | Existing command/result/unresolved outcome; no SQL-text classification or new-token retry |
| Transaction statement/control | Original transaction handle and serialized command tokens | Provisional statement counts, final decision and cleanup separately; attach is explicit |
| Captured/native turn proposal | Existing requester/turn owner and recorded destinations | Existing commit/replay semantics; not admitted as an independent database commit |
| Recorded external effect | Owning connector intent and authorization | Connector outcome/uncertainty; no effect dispatch or callback replay from generic recovery |

Coordinate native sequences across handles by authority instance, realm and
principal. Direct Catalog, KV and log operations use their own signed proofs
without consuming native principal sequences. Keep domain operation IDs
separate from SQL client tokens. Cross-process sharing requires an explicit durable
allocator/lease or exclusive ownership; a local mutex establishes neither.
Uncertainty quarantines only a scope whose owner forbids sequence advancement.
Credential refresh never substitutes a different principal or accepted identity.

#### Admission, memory and lifetime

The configuration supplies finite counts/bytes for active data operations,
pending admission, transports, outstanding responses, result leases and control
work. A zero control reserve is invalid. Reuse `transit-io` and existing SQL
reserves; charge stacks, task records, transport storage, retained values and
spill separately. Do not infer process-wide bounds from one allocator counter.
A slow result holds only its charged leases. Cancellation, close, renewal and
original-operation observation retain admission capacity independent of data
work; none may wait for an unbounded data queue to drain.

Admission returns a generation-bound permit, an explicitly deadline-bounded
wait, or a typed capacity refusal before dispatch. Preserve oldest-eligible
ordering within each lane and fair progress across eligible facets. Neither control nor data
can consume the other's reserve.
Only one request borrows a mutable transport, SQL attachment or result handle.
A retained SQL result does not imply that its control connection is available
for simultaneous callers without a separate permit.

Owned values survive the next call and context closure. A batch borrow ends on
advance/close; retaining it requires a bounded copy or a charged lease. Stale
handle generations fail before dereference. Collection limits stop collection,
not the logical result, and never establish terminal coverage. Existing source
and post-buffer authorization checks run before every disclosure.

The close transition is `open -> closing -> joined`. Closing refuses new data
admission. The host must join active work before freeing buffers or I/O.
Keep libraries mapped until a thread-exit fence proves unloading safe. Control cleanup has a bounded budget and reports
unresolved cleanup separately. Close does not silently roll back a transaction,
release an explicit durable pin, forget an uncertain operation or assert that a
remote effect was cancelled. Cancelling the host task awaiting close leaves a
retained native close owner responsible for the join.

#### Recovery-store hook and failure ordering

The explicitly configured store needs atomic insertion and conditional update,
exclusive recovery ownership, bounded enumeration and policy-controlled removal.
The first Linux profile uses a process-held exclusive lock. A shared store
would need separately fenced claims. Records bind format and definition,
immutable original scope and operation key, exact prepared
bytes, subsequent owner references and observed receipt/transaction evidence.
They never include signing keys/passwords. Payload-bearing stores require private
permissions. Keys reused with different scope/content reject before dispatch.

Persist prepared bytes before staging or the first potentially accepting send.
Persist each returned staging/reference handle before the next dependent send.
A failed pre-dispatch insert sends nothing. A failed update after possible
acceptance returns the original record and uncertainty; it cannot authorize a
replacement operation. Receipt persistence failure reports the known outcome
and store failure separately. It must not demote a verified commitment to a
rejection or tell the caller to rerun its transaction callback.

Recovery uses current credentials to observe or repeat only
owner-permitted actions against the original binding. It never rebuilds SQL,
re-resolves a renamed object, acquires a replacement snapshot or dispatches an
external effect. Missing/corrupt/incompatible records fail closed. Uncertain
records remain enumerable after cancellation or process loss; storage quota
pressure cannot delete them. Receipt retention follows the domain owner and an
explicit store policy, independently of local handle/session expiry.

Without a store the API returns owned recovery material and preserves identity
while that material survives. It promises no recovery after all such material
is lost. The reference durable implementation must prove atomic replacement,
file and directory synchronization, lock fencing, disk-full handling and bounded
paging before it can claim process-loss recovery. Browser credentials/storage
require a separate profile; they cannot reuse a Node filesystem assumption.

## Delivery checklist

- [ ] **P0 and P1.** Reconcile the [context](../../packages/zig/transit-data-client/docs/context.md)
  and [recovery](../../packages/zig/transit-data-client/docs/recovery.md)
  contracts with the operation matrix above. Inventory build and load dependencies.
  Freeze positive and negative fixtures for identities, definitions, collation,
  wide integers, decimal scale, five-state cells, refusal, uncertainty and cleanup.
  Separate local capability, server negotiation and current authorization.
- [ ] **P2.** Extend existing bounded admission with aggregate byte and lease
  accounting. Include the 40 MiB per SQL facet, transport buffers, stacks,
  queues, pending operations and retained batches. Reuse `transit-io` across
  facets. Prove control progress under
  saturation, including parked waits. Use exclusive principal ownership first.
  A store lock cannot allocate native sequences across processes.
- [ ] **P4.** Complete ordinary Catalog, KV and log settlement over public
  prepare/save/stage/admit/observe operations with bounded deadlines. Reuse
  `LocalRecoveryStore` and the owner-specific adapters. Budget the full encoded
  record before dispatch. Observe the original SQL token without replay.
  Stop polling on settlement. Keep exact acquisition separate from
  [M8 fresh retained reads](08-gateway-architecture-and-protocol-ingress.md#r1c4a--give-fresh-sdk-reads-an-explicit-recoverable-lifecycle).
- [ ] **P5.** Manage `Executor`, `ResultSet`, `Window` and `Pending` through
  generation-checked SQL leases with independent control capacity. Preserve
  schema, counts, observation basis, fetch order and terminal evidence. Expose
  explicit transaction controls, savepoints, inspection and reattachment.
  Keep native mixed work separate from SQL BEGIN. Preserve provisional counts,
  workspace invalidation, durable checkpoints, original decisions and cleanup.
- [ ] **P3 and remaining P1.** After P2/P4/P5, implement the proposed data
  bindings and data host. Generate declarations from Zig types. Bound request
  IDs, frames, in-flight work, responses and diagnostics. Demultiplex controls
  under slow output, preserve machine stdout and join the host. Document native
  borrows, Arrow leases and bounded port copies independently.
- [ ] **P6.** Migrate every affected runtime, browser and native consumer with
  the corresponding SDK changes. For incompatible ABI or stored semantics,
  replace the shared definition, schemas and signing fixtures under the
  [current-v1 policy](../handbook/reference/versioning.md). Reject missing and
  foreign definitions before dispatch without erasing saved work. Preserve
  existing raw and Station capabilities without forwarding shims.
- [ ] **P7.** Integrate the operation and recovery paths below as their owners
  qualify them. Standalone operations and transaction participants have separate
  acceptance gates.
- [ ] **P8.** Compare upstream and installed evidence for the same pair of
  commits and definition. Publish supported limits with the public owners.

### Data integration and later handoffs

| Facet or later owner | Required M9 integration or preserved extension point | Gate retained by the owner |
| --- | --- | --- |
| Direct KV | Extend `Context.callKV` and `KVRecovery` to cover ordinary declaration, resolution, mutation, reads and pin lifecycle. Qualify values above native-turn limits and distinguish missing from NULL. | Reuse the implemented M6 direct caller and native transaction profile. Native resource associations/grants are not direct KV authorization. |
| Stream | Compose append, finite retained reads/waits, assignment, offset settlement and explicit read release with the same context/store. | Reading or iterator close never commits an offset. Continuous subscriptions and snapshot-to-tail delivery remain with M13, M34 and M36. |
| Queue | Compose enqueue, original claim/wait recovery, pages, ACK/NACK/extension and payload-read release. Preserve exact lease identities through the ABI. | Wait timeout is not an accepted empty claim; payload-read release is not NACK. Stale leases cannot settle. Automatic DLQ scheduling stays in M6. |
| Native mixed work | Expose the existing state/append/settlement participant vocabulary and exact decision recovery; add paired transfer after its installed gate. | M6 owns remaining mixed fault qualification and Station/effect consumer migration. A typed variant alone does not qualify an installed transfer. |
| Document | Integrate M7's shared direct caller, accepted revisions, five-state cells, exact recovery and qualified participant when delivered. | M7 owns public dispatch, the acceptance/consumer cutover and atomic Document participation. Private candidate bytes are not accepted revisions. |
| [M10](10-standards-and-catalogs.md#delivered-implementation-evidence--2026-10-30) / [M11](11-indexing-and-access-paths.md) | Preserve exact definitions, comparison/type descriptors, operation progress and metadata observation through generated/native APIs. | Standards/helper tests do not establish executable historical catalogs, constraints or indexes. Their durable runtime/SQL integrations stay with those owners. |
| [M14](14-sql-and-dataflows.md#delivered-implementation-evidence--2026-10-30)–[M17](17-data-centric-compilation-and-specialization.md) | Bounded batch/lease APIs and measured bridge costs must accept later operators without changing logical completion. Preserve finite, captured and maintained lifetimes. | Component dataflow/string helpers do not establish durable activation, a metered service, integrated search or AOT execution. Scheduling stays with the execution owner. |
| [M18](18-document-profiles-and-gateway-exchange-lifecycle.md)–[M22](22-branches-merges-and-restore.md) | Keep typed codec and kind/definition/branch attribution extensible; retain the implemented immutable Table branch profile. | Document profiles, spatial/foreign adapters, asset pipelines, writable branches, merge and restore require their own current-v1 integration and proof. |

[Distributed placement](28-clustered-execution.md) must preserve instance,
audience, definition and original identity across failover. Keep transitions
replayable for [formal correspondence](24-formal-semantics-and-correspondence.md).
[Governance](29-control-and-policy-plane.md) and [Board](32-board-reimplementation.md)
consume authorized public observations. A native host confers no browser
credentials, storage guarantees or inspection rights.

## Acceptance checklist

- [ ] Run package tests, allocation failures and deterministic multi-principal
  admission, sequence, stale-handle, close and cancellation races. Bound memory
  as retained data exceeds caches. Prove zero new steady-state backing allocations
  on admitted shared hot paths after warmup. Record OS/I/O costs separately.
- [ ] Exercise failed sync, torn or oversized records, disk full, concurrent
  writers and receipt-save failure. Kill a real caller before send, after
  acceptance and before receipt persistence. Lose staging and decision replies,
  replace the caller and reconcile only the original work on real disk.
  Preserve existing Ursula checks. Process death cannot establish power-loss safety.
- [ ] Run SQL result and gateway schedules, `just test::sql-transactions`,
  `just test::direct-kv`, `just test::direct-state-transaction` and
  `just test::direct-mixed-transaction` through the composed client. Include
  empty, nested and multi-batch results, duplicate fetches, early close,
  retained copies, malformed completion, session loss and commit racing cancel.
  Reject stale readers, unsupported participants and snapshot splicing.
- [ ] Extend `just test::direct-table-service` cases for Tables, Queues and
  Stream maintenance and `just test::sql-log-declarations` to cover P7. Revoke
  access after preparation, acceptance and buffering, including repeated,
  metadata, empty and terminal reads. Verify original leases and cleanup.
- [ ] Run `just check contracts` and independent
  [native ABI and port consumers](../../tests/interfaces/README.md) against
  malformed frames, incompatible peers, slow readers, cancellation and joined
  shutdown. Check actual dependency closure with Station absent and combined.
- [ ] Run affected committed-source runtime and gateway lanes and obtain the
  [installed SDK evidence](https://github.com/spoke-sh/transit-sdks/blob/main/docs/roadmap/05-installed-qualification.md)
  for public Zig, Python sync/async, Node and all affected existing consumers.
  Match the SDK and Transit revisions, contract definition, release identity,
  toolchain, target, profiles and artifact hashes. Require the direct application,
  bounded read, two-Table outbox, lost-commit and per-kind journeys, measured
  resource budgets and no idle recovery traffic. Preserve failed, skipped and
  incomplete profiles. Independent SDK publication cannot close this gate.
- [ ] Link executed reports from [qualification history](../history/qualification/README.md),
  carry measured native and installed costs into [M15](15-data-structures-and-performance.md)
  and update the caller, SDK and component guides with actual support. Review all
  exits before updating the milestone and index. [M46](46-qualification-and-benchmarks.md)
  and [M47](47-releases.md) retain broader qualification and release responsibility.

## Delivered scope and evidence

### Shared transaction reads and batching

The [November 12 read schedules](../history/qualification/transactions.md#shared-owned-transaction-reads--2026-11-12)
cover owned Table and KV reads, revocation and workspace invalidation.
The [November 18 batching schedules](../history/qualification/transactions.md#shared-multi-statement-batching-and-claim-read-closure--2026-11-18)
exercise bounded mixed writes, checkpoint recovery and explicit Queue payload
release. These Zig results leave installed language handles and P7 integration open.

### Implemented context and KV recovery increment — 2026-11-01

This increment added `Context.callKV` with the direct owner's data/control
classification and optional bounded admission waits for Catalog, KV, log,
Stream, Queue and SQL leases.
Queue metadata is preallocated, lanes remain separate, eligible waiters keep FIFO
order and cancelled/expired/closing data waiters release their facet ownership.
Control waits survive closing until joined. Queue counts bound metadata, not the
host's stacks, borrowed buffers or whole-process memory.

`KVRecovery` reuses `LocalRecoveryStore` and the existing saved-mutation codec.
It persists before dispatch, observes the original binding under current rights,
validates accepted evidence with the storage owner and keeps receipt-storage
failure separate from the known service outcome. The installed KV schedule now
kills the caller after acceptance and before reply delivery, removes the old
standalone fixture save, and replaces both caller and node before recovery from
the store. The [executed qualification](../history/qualification/sdk.md#bounded-admission-and-direct-kv-recovery--2026-11-01)
records the passing scoped checks and failed/incomplete broad lanes separately.

### Earlier installed measurements

The [installed measurements](../history/qualification/performance.md#integrated-performance-measurement-packet--2026-11-01)
and [validator and recovery follow-up](../history/qualification/performance.md#sdk-validator-initialization-and-captured-read-recovery--2026-11-02)
retain the default-maintenance release failure, acquisition conflicts and limits
of the Node startup improvements. Installed performance work continues in
transit-sdks. [Planning history](../history/roadmap.md#m09) preserves the earlier
decisions and evidence.

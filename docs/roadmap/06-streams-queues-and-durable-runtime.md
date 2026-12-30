# 6. Declarative streams, queues and durable runtime architecture

[Roadmap](README.md) · [Foundation #125](https://github.com/spoke-sh/transit/issues/125) · [Feeds #127](https://github.com/spoke-sh/transit/issues/127) · [Performance #76](https://github.com/spoke-sh/transit/issues/76) · **Status:** In Progress

[Design](#design) · [Delivery](#delivery-checklist) · [Acceptance](#acceptance-checklist) · [Evidence](#delivered-scope-and-evidence)

## Outcome and scope

Run declarative Streams, Queues and transactional Station behaviors over database primitives independent of actor turns.

**Next delivery:** [Separate admission, preparation and commit time for provisioning commands](#time-the-provisioning-command-path).
All three callers [recovered the original Table decisions](../history/qualification/verification.md#signed-table-recovery-on-the-sdk-pin--2026-12-29)
without a second Table decision. G.1b remains open because the installed
console missed 46 of 70 limits on the [SDK pin](#acceptance-on-the-sdk-pin).
In [three debug starts](../history/qualification/verification.md#fresh-provisioning-on-the-sdk-pin--2026-12-30),
53 command submissions took about five seconds per installation.

The [installed E6 checkpoint](#e6-server-activation-and-unit-f-removal-handoff)
leaves three outcomes open. [G](#g-finish-single-wal-table-commit-composition-truncate-and-latency)
can proceed now. [F](#f-cut-over-public-consumers-sdks-and-board-reads-and-remove-legacy-station-paths)
can stage the public Station replacement now, with activation gated by
[M7's Document lifecycle, participant and consumers](07-document-storage-and-station-decoupling.md#first-delivery-unit).
[H](#h-qualify-one-final-revision-and-close-milestone-6) requires both,
including the synchronous-durability latency targets and deployment proofs.

**Planning review target:** 2027-01-04 (proposed).

At the next review use the [matched command timings](#provisioning-command-acceptance)
to select one change to test or identify the unresolved interval.
A forecast for the [seven remaining reviews](#delivered-units-and-remaining-effort)
depends on the console results, a matching build for any fix and M7's
Document handoff.

## Design

### Prerequisites and architectural rationale

Follow the [declarative data lifecycle](01-declarative-data-lifecycle.md),
[local storage hierarchy](02-storage-and-query-performance.md),
[live storage/SQL cutover](03-live-storage-and-sql-cutover.md),
[statement results](04-statement-results-and-consumption.md) and
[transactions](05-transactions-and-atomic-composition.md). Start from the
[data model](../handbook/reference/data-model.md),
[streams reference](../handbook/reference/streams.md),
[state contract](../../contracts/STATE_V1.md),
[Station reference](../handbook/reference/station.md),
[storage runtime](../handbook/internals/storage-runtime.md) and
[execution model](../handbook/internals/execution-model.md).

Measured diagnostics in [Milestone 3 P5](03-live-storage-and-sql-cutover.md#delivery-checklist)
establish two structural bottlenecks in the pre-cutover architecture:

1. **Durable runtime concerns leaked into the database:** `transit-sql` routed
   ordinary SQL DML admission, idempotency token binding and outcome recovery
   through an account operation ledger ([`AccountRuntime.zig`](https://github.com/spoke-sh/transit/blob/fbbaeae12/packages/zig/transit-sql/src/AccountRuntime.zig),
   [`Ledger.zig`](https://github.com/spoke-sh/transit/blob/fbbaeae12/packages/zig/transit-sql/src/Ledger.zig) and
   [`Coordinator.zig`](https://github.com/spoke-sh/transit/blob/fbbaeae12/packages/zig/transit-sql/src/Coordinator.zig))
   implemented as a `Station` `GenServer` actor over a native KV state resource.
   Because [`STATE_V1`](../../contracts/STATE_V1.md) restricts each turn to four
   256-byte hex-encoded KV mutations, one instrumented 1-row `INSERT` observed 16
   native actor turns and 1,307 total fixture requests, including background
   work. That request count is not an isolated statement cost or a universal
   lower bound. The accepted data ultimately belongs to
   [`TablePartition`](../../packages/zig/transit-storage/src/TablePartition.zig),
   while `SELECT` persisted durable [`ReadPins`](https://github.com/spoke-sh/transit/blob/fbbaeae12/packages/zig/transit-sql/src/ReadPins.zig)
   and re-ran Table/catalog recovery on every request. In a distributed
   deployment where network hops carry millisecond latency, multi-turn actor
   mediation on the database path is untenable.
2. **The durable runtime (`Station`) was built without first-class `STREAM` and `QUEUE` database primitives:**
   Because the [data model](../handbook/reference/data-model.md) previously
   declared only `TABLE`, `KV` and `DOCUMENT` objects, `Station` actors had to
   rely on low-level PID sequence journals and copy-on-write `TPG1` B-tree pages
   inside [`growing.zig`](../../packages/zig/transit-core/src/growing.zig) (capped
   at 1–32 byte keys, 0–256 byte values, 4 mutations per turn and 8 records per
   page) plus external polling loops (`courier` in
   [`transit-query-host`](../../apps/transit-query-host/main.zig)) to move
   messages between outboxes and mailboxes.

This milestone resolves both problems in order: first, sever every dependency of
the database and SQL gateway on `Station`; second, introduce first-class
declarative `STREAM` and `QUEUE` catalog primitives with dedicated grammar and a
literature-backed `TransitLog`/`.tseg` storage and execution engine; third,
rebuild `Station` actors, workflows, supervision and connector effect queues as
consumers and producers over declared `QUEUE`s, `STREAM`s, `TABLE`/`KV`/`DOCUMENT`
state and [Milestone 5 atomic transactions](05-transactions-and-atomic-composition.md).

### Experience and workload boundaries

| Primitive / Plane | Primary workload | Declarative SQL & caller verbs | Storage & execution authority |
| --- | --- | --- | --- |
| `TABLE` / `KV` / `DOCUMENT` (Direct Data Plane) | Mutable versioned state, relational queries, point lookups and causal documents | `CREATE TABLE`, `INSERT INTO`, `UPDATE`, `DELETE FROM`, `SELECT ... FROM` | `DirectCatalog`, `TablePartition`, `TransitLog` (`TWAL1`), `.tseg` segments and `.tdel` vectors with zero `Station` involvement |
| `STREAM` (Direct Data Plane) | High-throughput append-only ordered event logs, pub/sub fan-out, CDC and replayable histories | `CREATE STREAM`, `PRODUCE INTO`, `CONSUME ... FROM`, `COMMIT OFFSET` (plus read-only `STREAM_SLICE(...)` for relational `SELECT` joins) | `StreamPartition`: partitioned `TransitLog` (`TWAL1`) tail + immutable `.tseg` segments in `TransitObjectStore` + consumer-group watermark log |
| `QUEUE` (Direct Data Plane) | Point-to-point competing consumers, delayed tasks, retries/DLQ and key-ordered (`key_fifo`) work leasing | `CREATE QUEUE`, `ENQUEUE INTO`, `CLAIM ... FROM ... WITH LEASE`, `ACK`, `NACK`, `EXTEND LEASE` | `QueuePartition`: `StreamPartition` payloads + `.tack` Roaring-bitmap ack vectors + fenced in-memory `_lease_epoch` heap + `key_fifo` affinity table + hierarchical timer wheel |
| `Station` (Process & Effect Plane) | Stateful virtual actors, durable workflows, supervision trees and governed external connector effects | Behavior handlers, typed `client.service` RPC and transactional turns | Layered over declared `QUEUE` (inbox with `key_fifo` lease), `TABLE`/`KV`/`DOCUMENT` (state), `STREAM`/`QUEUE` (journal & outbox) and Milestone 5 transactions |

### Required capability coverage

1. **Decouple the database and SQL service from `Station` (`transit-sql` $\perp$ `Station` — pulled forward to close [Milestone 3 P5](03-live-storage-and-sql-cutover.md#delivery-checklist) before [Milestone 5](05-transactions-and-atomic-composition.md) coordinator implementation).**
   Remove `Station` `GenServer`, `AccountRuntime`, `Ledger` and `Coordinator` from
   `transit-sql`, `transit-sql-gateway` and `transit-query-host`. Move client
   operation idempotency (`(AccountId, ClientToken) -> OperationId, CommitLSN, OutcomeReceipt`),
   active lease fencing (`policy_epoch`) and snapshot cut pins directly into the
   database's own partition and transaction coordinator (`DirectCatalog`,
   `TablePartition` and [Milestone 5 transaction logs](05-transactions-and-atomic-composition.md)).
   Execute this decoupling as the immediate bridge closing [Milestone 3 P5](03-live-storage-and-sql-cutover.md)
   so [Milestone 5](05-transactions-and-atomic-composition.md) (`BEGIN`/`COMMIT`/`ROLLBACK`)
   is never built on top of `AccountRuntime` or `Ledger`:
   - A single-partition autocommit SQL `INSERT`, `UPDATE` or `DELETE` must commit
     in **one round-trip** from the SQL gateway to the partition owner's
     `TransitLog` (`TWAL1`), without chunking SQL text into 128-byte KV parts or
     invoking actor turns.
   - A SQL `SELECT` must acquire its consistent snapshot cut (`manifest/v{N}`,
     `lsn_cut`) in the query/transaction read header against hot resident catalog
     and partition state bound to the partition's fenced lease epoch, eliminating
     per-query disk-flushed `ReadPins` and cold manifest replay when the epoch is
     unchanged.
   - Preserve exact original-operation recovery, lost-reply settlement, current
     authorization checks on disclosure and bounded batch streaming from
     [Milestone 4](04-statement-results-and-consumption.md).

2. **Define the declarative `STREAM` grammar and execution contract.**
   Add `STREAM` as a first-class catalog object kind sharing `CatalogId`,
   `DefinitionId`, typed column schemas ($\tau$), physical codecs ($\epsilon$),
   collations ($\kappa$), retention policies and `policy_epoch` grants. Keep
   stream append and consumption grammar explicitly distinct from relational
   table `INSERT` and `SELECT` so stream-specific partitioning, offset cursors,
   watermarks and tailing semantics never collide with relational snapshot rules:
   - **Declaration (`CREATE STREAM` / `ALTER STREAM` / `DROP STREAM`):**
     ```sql
     CREATE STREAM events (
       event_id UUID NOT NULL,
       tenant_id STRING COLLATE utf8_binary NOT NULL,
       payload JSON,
       event_ts TIMESTAMP NOT NULL
     ) PARTITION BY HASH (tenant_id) PARTITIONS 16
     WITH (
       retention = '7d',
       compaction = 'none' | 'key',
       timestamp_column = 'event_ts'
     );
     ```
   - **Production (`PRODUCE INTO`):**
     ```sql
     PRODUCE INTO events (event_id, tenant_id, payload, event_ts)
     VALUES (?, ?, ?, ?)
     RETURNING _partition, _offset, _timestamp;
     ```
     `PRODUCE INTO` appends immutable records to the target stream partition's
     `TransitLog` (`TWAL1`) without primary-key uniqueness scans or row-level MVCC
     conflict checks, supporting producer idempotency sequences (`PRODUCER ID`,
     `SEQUENCE`) and high-throughput Arrow IPC batch appends.
   - **Consumption (`CONSUME ... FROM` and `COMMIT OFFSET`):**
     ```sql
     CONSUME _partition, _offset, _timestamp, event_id, payload
     FROM events
     WHERE _partition = 0 AND _offset >= 1000
     LIMIT 500 WAIT '250ms';

     CONSUME event_id, payload
     FROM events
     GROUP 'billing_workers'
     LIMIT 256 WAIT '500ms';

     COMMIT OFFSET ON STREAM events GROUP 'billing_workers'
     PARTITION 0 OFFSET 1255;
     ```
     `CONSUME` returns a typed [Milestone 4 `ResultSet`](04-statement-results-and-consumption.md)
     whose terminal completion metadata carries the observed partition
     high-watermark offset, next continuation offset and consumer watermark lag.
     Filter and projection predicates push down into vectorized `Fuze` batch
     readers over both hot `TWAL1` tail buffers and historical `.tseg` segments.
   - **Explicit read-only bridge for relational queries over historical stream segments (`STREAM_SLICE`):**
     While `PRODUCE INTO` and `CONSUME ... FROM` own operational stream append
     and stateful cursor/watermark progression, analytical `SELECT` queries that
     join or aggregate historical `.tseg` stream data with relational Tables
     (such as bitemporal `AS OF JOIN` backtesting in [Milestone 14](14-sql-and-dataflows.md))
     use an explicit, side-effect-free table-valued function bridge
     (`SELECT * FROM STREAM_SLICE(events, OFFSET ? TO ?)` or
     `STREAM_SLICE(events, TIMESTAMP ? TO ?)`), keeping stateful stream
     consumption (`CONSUME`) and side-effect-free relational queries over a
     pinned cut (`SELECT`) strictly separated.

3. **Define the declarative `QUEUE` grammar and lease lifecycle contract.**
   Add `QUEUE` as a first-class catalog object kind for point-to-point competing
   consumers, scheduled/delayed work and key-ordered (`key_fifo`) execution:
   - **Declaration (`CREATE QUEUE` / `ALTER QUEUE` / `DROP QUEUE`):**
     ```sql
     CREATE QUEUE tasks (
       task_id UUID NOT NULL,
       entity_key STRING COLLATE utf8_binary NOT NULL,
       attempt INT32 NOT NULL DEFAULT 0,
       payload JSON NOT NULL
     ) PARTITION BY HASH (entity_key) PARTITIONS 16
     WITH (
       mode = 'competing' | 'key_fifo',
       lease_duration = '30s',
       max_attempts = 5,
       backoff = 'exponential(1s, 60s)',
       dead_letter_queue = 'tasks_dlq'
     );
     ```
   - **Enqueueing (`ENQUEUE INTO`):**
     ```sql
     ENQUEUE INTO tasks (task_id, entity_key, payload)
     VALUES (?, ?, ?)
     WITH (dedup_key = 'order-42-charge', visible_at = TIMESTAMP '2026-10-28T00:00:00Z')
     RETURNING _partition, _offset, _message_id;
     ```
   - **Leased claiming and settlement (`CLAIM ... FROM`, `ACK`, `NACK`, `EXTEND LEASE`):**
     ```sql
     CLAIM _message_id, _receipt_handle, _lease_epoch, _attempt, task_id, entity_key, payload
     FROM tasks
     WHERE entity_key = 'order-42'
     LIMIT 16 WITH LEASE '30s' WAIT '250ms';

     ACK ON QUEUE tasks RECEIPT ?;
     NACK ON QUEUE tasks RECEIPT ? WITH (delay = '5s', reason = 'upstream_timeout');
     EXTEND LEASE ON QUEUE tasks RECEIPT ? BY '30s';
     ```
     Every claimed message carries a cryptographic/fenced `_receipt_handle` and
     monotonic `_lease_epoch`. An `ACK`, `NACK` or transactional commit from a
     worker whose lease has expired and been reassigned rejects with a typed
     stale-lease error (`QueueLeaseExpired`) before any side effect can commit.

4. **Implement the `TransitLog` + `.tseg` storage and execution engine for Streams and Queues.**
   Ground physical storage and execution in proven log-structured and streaming
   systems literature ([Apache Kafka](https://kafka.apache.org/) /
   [KIP-932 Share Groups](https://cwiki.apache.org/confluence/display/KAFKA/KIP-932%3A+Queues+for+Kafka),
   [Apache Pulsar](https://pulsar.apache.org/) `Key_Shared` subscriptions,
   [Apache RocketMQ](https://rocketmq.apache.org/),
   [WarpStream](https://www.warpstream.com/) object-tiered logs and
   [Varghese & Lauck's Hashed Hierarchical Timing Wheels, SOSP 1987](https://dl.acm.org/doi/10.1145/41457.37504)):
   - **Shared physical partition architecture (`TablePartition`, `StreamPartition` and `QueuePartition`):**
     Share the segment writer, LeanStore/Umbra buffer slabs, `NvmeCache` and
     Roaring-bitmap machinery across all three partition types in `transit-storage`:
     - **`TablePartition`:** `TWAL1` + `.tseg` + `.tdel` (Roaring bitmap of deleted
       row IDs) + primary-key index.
     - **`StreamPartition`:** `TWAL1` + `.tseg` indexed by monotonic `_offset` and
       `_timestamp` zone maps. Fold delivery and key-compaction metadata
       (`_offset`, `_timestamp` / `visibility_time`, `_tombstone`) directly into
       native `.tseg` system columns and `.tdel` Roaring compaction vectors under
       the coordinated `.tseg` v1 cutover (retiring separate `LBMETA01` and
       row-oriented `LOGVIEW1` sidecars so sealing a stream batch writes a single
       `.tseg` object and enables direct zero-copy vectorized `Fuze` scans for
       both `CONSUME` and `STREAM_SLICE(...)`). Active tail pages stay resident in
       the LeanStore/Umbra RAM buffer pool so live `CONSUME` readers stream
       zero-copy slices directly from memory while catch-up consumers and
       `STREAM_SLICE(...)` scans read sealed `.tseg` segments in
       `TransitObjectStore` without disturbing tail writers.
     - **`QueuePartition`:** Composes `StreamPartition`'s `TWAL1` + `.tseg`
       append-only payload storage with a **`.tack` Roaring-bitmap state vector**
       (sharing the Roaring bitmap foundation introduced for `.tdel` in R1
       to track per-offset `Available`, `Acquired`, `Acked` and `Archived/DLQ`
       states as compact `TWAL1` delta frames and sealed sidecars). Keep
       foreground `CLAIM`, `ACK`, `NACK` and lease-renewal transitions in
       append-only `TWAL1` frames plus in-memory `QueueLeaseHeap`,
       `QueueTimingWheel`, `QueueAffinity` and Roaring bitmap state, coalescing
       `.tack` (`TACK0001`) and `QueueIndex` `TDIX` metadata staging onto bounded
       flush/checkpoint intervals rather than issuing per-ACK object `PUT`s on EFS
       or cloud object storage. Instead of mutating and vacuuming B-tree heap
       pages on every queue claim or acknowledgement, payloads are written once
       and never rewritten; when all offsets in a sealed `.tseg` queue segment
       are marked `Acked` in `.tack` and retention allows, the entire segment is
       reclaimed in $O(1)$ without per-row deletes.
   - **Lock-free `key_fifo` key-affinity table:** For `mode = 'key_fifo'` queues,
     each `QueuePartition` tracks active leases by `entity_key` hash alongside an
     in-memory fenced `_lease_epoch` min-heap ordered by `lease_expiry_ns`. While
     a message for `entity_key = K` is `Acquired`, later offsets for `K` wait in
     strict FIFO order while messages for other keys on the same partition remain
     immediately claimable by concurrent workers.
   - **Hierarchical Timing Wheel for `visible_at`, lease expiry and retry backoff:**
     Manage delayed messages (`visible_at`), retry backoff deadlines and active
     lease expirations through an in-memory Hashed Hierarchical Timing Wheel
     backed by time-bucketed `.tseg` runs on disk, achieving $O(1)$ timer
     insertion/cancellation and bounded tick advancement without full-queue index
     scans.

5. **Re-architect `Station` (the durable runtime) on top of Queues, Streams, Tables/KV and Transactions.**
   Following the virtual-actor and durable-execution literature
   ([Restate](https://restate.dev/), [Temporal](https://temporal.io/),
   [DBOS](https://www.dbos.dev/) and [Orleans Virtual Actors](https://www.microsoft.com/en-us/research/project/orleans-virtual-actors/)),
   replace the bespoke `STATE_V1` 256-byte/4-mutation B-tree turn kernel and
   external `courier` polling loop with a declarative execution layer over the
   database:
   - **Actor and workflow inboxes are declared `QUEUE`s (`mode = 'key_fifo'`):**
     A `Station` behavior's inbox is a partitioned `key_fifo` Queue keyed by
     `(behavior_id, actor_key)`. Workers issue batched `CLAIM` requests; the
     Queue's `key_fifo` lease (`_lease_epoch`) provides single-writer fenced
     execution per actor instance without pre-allocating a persistent kernel PID
     or B-tree root per idle actor.
   - **Actor state lives in standard `TABLE`, `KV` or `DOCUMENT` objects:**
     Handlers read and mutate rich relational tables, KV namespaces or JSON
     documents under their turn transaction, removing the legacy 256-byte value
     and 4-mutation per-turn ceilings.
   - **Deterministic replay journals and effect outboxes are declared `STREAM`s and `QUEUE`s:**
     Suspension points, durable timers (scheduled via Queue `visible_at`) and
     recorded HTTP/gRPC/MCP connector intents enqueue into declared Streams and
     Queues.
   - **A `Station` turn is a single [Milestone 5 database transaction](05-transactions-and-atomic-composition.md) with zero bespoke turn-commit protocol:**
     Because [Milestone 5's](05-transactions-and-atomic-composition.md) transaction
     commit envelope natively unifies `(1) TABLE/KV/DOCUMENT state mutations and
     conflict guards`, `(2) STREAM PRODUCE / QUEUE ENQUEUE log appends`, and
     `(3) _lease_epoch-guarded QUEUE ACK / STREAM COMMIT OFFSET settlements`,
     completing a handler turn requires no separate actor commit protocol—it
     executes one standard database commit that validates the inbox Queue's
     `_lease_epoch` and `policy_epoch`, `ACK`s the consumed inbox message,
     commits `TABLE`/`KV`/`DOCUMENT` state mutations, and `PRODUCE`s/`ENQUEUE`s
     outbound actor messages and connector effect intents in **one client commit
     round-trip** (participant preparation and physical WAL writes remain separate
     costs unless a qualified common-log path combines them),
     eliminating external `courier` polling and unifying database and runtime
     durability.
   - **Inspectable via standard SQL and Board:** Because `Station` inboxes, dead-
     letter queues, active leases, replay journals and actor state are catalog-
     declared Queues, Streams and Tables, operators and agents inspect queue
     depth, stuck leases, retry history and state through standard SQL and
     [Board](32-board-reimplementation.md) under current `policy_epoch` grants.

### Inherited Station cutover obligations

The [milestone 3 boundary and caller inventory](03-live-storage-and-sql-cutover.md#p1--complete-live-ownership-reopen-and-payload-recovery)
records the 2026-10-28 source audit at `05fda5b01` and identifies the still-active
private Station Table engine, `Query` capture,
`TableBridge`/foreign turn actions, SDK examples and consumers, and inspection
metadata. Their removal belongs with this replacement, after the transaction
foundation can preserve or explicitly replace native input/state/output
atomicity. Ordinary catalog Tables already use the direct owner. Do not route
them back through the private engine or remove the catalog's separate
`DirectTableBridge` because it has a similar name.

- Migrate private `TableCreation`/`TableWrite`/`TableStatement` and retained
  `TableReader`/query consumers to declared data and the selected transaction
  domain. State whether each input acknowledgment, mutation and output intent
  shares one decision. Two independently recoverable commits cannot silently
  replace one native turn.
- Move stored Table/query metadata, public bindings, language APIs,
  examples, Board interpretation and their recovery/authorization checks
  together under one current-v1 cutover. Remove superseded storage/SDK surfaces;
  do not retain a parallel writable engine or rename it as a generic KV helper.
- Carry the original SQL latency failures and saved-operation settlement
  evidence into matched before/after measurements of database-owned idempotency
  and snapshot cuts in Step 1, now pulled forward into milestone 3 P5. Request totals including
  background work must remain distinguishable from statement-attributable work.
  Preserve the distinction between [an accepted INSERT recovered by its original
  receipt and an incomplete SQL upload durably abandoned through original-identity
  cancellation](../history/qualification/storage.md#original-sql-diagnostic-outcome-recovery--2026-10-27).
  Neither settlement converts its original submission deadline into a passing
  latency sample.
- Replace query-host/courier polling through Queue waits and transactional
  outboxes, retaining disconnect/cancellation, wakeup-race, current-policy,
  fencing and shutdown checks. Measure idle requests/CPU and first-work latency;
  eliminating a polling loop in source is not evidence of correct wakeups.

Milestone 3 continues to own direct storage maintenance, read lifetimes,
original-operation recovery, installed inspection and its final qualification,
and now includes Step 1's SQL/database decoupling bridge. The private Station
Table/Query migration and Queue-based runtime replacement remain here.
These inherited tasks neither complete that milestone nor claim the replacement
runtime is implemented.

### Later owners and execution gates

- [Logical document storage, `.tseg` trees and Station decoupling](07-document-storage-and-station-decoupling.md)
  severs the remaining `STATION_DOCUMENT_V1`/`SIX1` actor-turn dependency so
  `DOCUMENT` joins `TABLE`, `STREAM` and `QUEUE` in `transit-storage`
  (`DocumentPartition`) before client foundation extraction.
- [Shared client runtime](09-client-foundation-and-language-apis.md) supplies
  the direct bindings for [SDK data operations](https://github.com/spoke-sh/transit-sdks/blob/main/docs/roadmap/04-data-facets.md).
  [Service and SDK coverage](23-service-and-sdk-coverage.md) coordinates wider
  language and Station worker coverage. Ordinary data calls stay independent
  of Station.
- [Managed computations and WAL-activated dataflows](14-sql-and-dataflows.md)
  connect declarative `STREAM`s and Table `CHANGES(...)` CDC feeds directly to
  continuous `Fuze` pipelines and materialized views, advancing consumer-group
  watermarks atomically with materialized output commits.
- [Data structures and runtime performance](15-data-structures-and-performance.md)
  enforces zero steady-state heap allocations after warmup, LeanStore/Umbra
  buffer residency and per-morsel resource metering across Stream/Queue tail
  readers, Roaring-bitmap ack vectors and `Station` turn commits.
- [Storage providers](25-storage-providers-and-concurrency.md),
  [replication](26-replication-and-failover.md) and
  [clustered execution](28-clustered-execution.md) extend partitioned Stream/Queue
  leases, timer wheels and fenced `Station` worker placement across distributed
  nodes.

### Durable write lifecycle and interactive latency

[Implementation tracker #211](https://github.com/spoke-sh/transit/issues/211)
orders contract/model work, concrete replay, exact console measurement, resident
owners, bounded publication batches, combined single-partition commitment and
read-after-write qualification. The [finite models](../../tests/verification/models/README.md#finite-sql-write-lifecycle-models)
cover separate and combined decisions. The [direct contract](../../contracts/DIRECT_TABLE_V1.md#durable-client-token-bindings)
defines the single-partition Table profile and the remaining split bindings.

The resident-owner/direct-completion implementation delivers part of W4: bounded
catalog and Table workspaces, suffix validation on changed history, exact proof
verification reuse, principal projections tied to the complete native head, and
foreground INSERT/UPDATE/DELETE completion through the original accepted intent.
Successful foreground writes return authoritative counts without client polling.
Eligible autocommit Table decisions leave no pending entry. Current authorization,
activation fencing, recovery and control capacity remain independent gates.
Repeated immutable publication can reuse an acknowledged object within the same
exclusive owner epoch; first-publication durability barriers remain required.

The installed persistent-console comparison observes warm SELECT medians of
90.5–92.5 ms versus 216.5–250.5 ms in its controls, and INSERT medians of
338–362 ms versus 501–2,055 ms. Write variation, slow post-DELETE reads and a
separate installed-startup timeout prevent a general latency guarantee. The
[qualification account](../history/qualification/performance.md#resident-owners-foreground-completion-and-snapshot-acquisition)
preserves all samples and failures. Snapshot preparation now reconciles a raced
pin only after proving the original acquisition absent and unable to succeed;
accepted or uncertain cuts never change identity.

W3/W7 qualification remains open alongside W5/W6 publication batching and a
combined single-partition commit. Startup and recovery-triggered pending scans,
separate Catalog acceptance/settlement, cold snapshot replacement and first-publication work still
cost time. The 190 ms then 19 ms INSERT targets and 10–20 ms warm SELECT target
are not met by these samples. These measurements predate Table resets.

#### TRUNCATE contract and qualification

The [executable SQL profile](../handbook/reference/tables.md#clearing-a-table)
covers one autocommit Table. G.2 requires the following properties on a
matching Transit and SDK definition before qualification can close.

- Publish an empty successor of the existing Table. Preserve object, definition,
  schema, grants and original operation receipts; never implement it as DROP and
  CREATE or immediate object deletion.
- Bind the exact definition and data basis before acceptance. A concurrent data
  change causes the original frozen attempt to reject; retry does not rebind or
  reselect. The command requires the current Table mutation/delete authority,
  with execution fencing and separate current inspection rights for its outcome.
- Derive matched/changed counts from the authoritative predecessor's live-row
  count. Both counts equal the number removed. Empty TRUNCATE reports zero counts
  while advancing the logical data frontier, making the ordering with concurrent
  writers observable without inventing a row change.
- Preserve retained snapshots and logical history with an explicit reset event
  and predecessor coverage. Logical removal grants no physical expiry permission.
  A later INSERT followed by retry of the old TRUNCATE returns the original
  receipt and leaves the new row intact.
- Do not reset operation-derived row identities. SQL sequence reset, CASCADE,
  trigger dispatch and dependent-object rewriting are outside the initial
  profile; reject requested unsupported options. Do not introduce sequence or
  constraint features simply to implement this operation. Future constraints
  must define their own admission checks before Tables using them qualify.
- Start with the existing one-Table atomic domain. Multi-Table transaction
  composition depends on Milestone 5's common decision/visibility contract;
  TRUNCATE must not add a separate coordinator.

The model covers empty successors, frontier ordering, retained history and
original retry identity. It does not deliver parser support, native action tags,
stored reset/history records, shared result command kinds or runtime execution.
Those require one coordinated v1 contract/consumer migration and concrete disk,
console and caller qualification. The 10×/100× INSERT targets remain measurement
gates, not consequences of a model check.

### Proposed lifecycle and authority contract

#### Definitions and retained identities

Specify the binding and transition fixtures before adding the runner. These are
proposed record roles, not new public API names:

| Record | Identity and contents | Lifetime and inspection |
| --- | --- | --- |
| Actor binding | Realm/PID, exact behavior definition, catalog/branch, inbox routing key, state objects, journal and outbox interpretations, explicit dependency registrations | Immutable binding plus permanent retirement evidence; neither name reuse nor collectible progress can recreate it |
| Activation observation | Native owner principal, generation, lifecycle and executable binding used to authorize this attempt | Observation of native authority, never a grant or a locally renewable lease |
| Input binding | Original enqueue operation and row ordinal, Queue object/partition, complete claim and lease, retained payload reference and authenticated origin | Retain before handler dispatch; release payload only after original decision and required replay retention are settled |
| Pending turn | Actor/definition/input binding, exact transaction begin/token, participant set, staged statement identities and frozen commit request | Discoverable by the replacement worker before it claims or executes fresh work; protected originals and replaceable progress use their existing distinct owners |
| Committed journal and output | Original turn/input/definition, resulting state basis, journal payload and immutable destinations/output identities | Published by the same decision as ACK and state; a post-commit inspection joins the original transaction receipt rather than embedding a not-yet-known commit LSN |

Declarations and dependency registration do not activate a worker. Bootstrap
must recover original partial publication and register dependencies explicitly.
Changing a name cannot rebind accepted work. State initialization and the first
input's state/output transition commit together; recovery cannot initialize it
again. Default retention remains unlimited. Explicit actor retirement, dependency
removal, payload closure and physical collection are separate operations.

#### Execution condition at the common decision

Extend the neutral transaction contract with a frozen native execution condition
binding the actor's realm/PID, owner principal and generation, together with the
behavior binding needed to reject a different executable. Freeze it before
transaction admission; include it in canonical request, token fingerprint,
persisted begin, attempt and decision verification. Ordinary database transactions
remain independent of Station and need no actor condition.

The pending-turn binding must require that exact condition on every saved turn
attempt. Removing or substituting it conflicts with the original commitment.
Ordinary authorized data writes cannot manufacture actor-turn or actor-origin
evidence merely by writing similarly shaped application rows.

The native authority owns the validation. Compose it through the existing
`PublicationGuard` and the decision's verification callbacks; core, Catalog and
storage must not import Station. Reuse the existing native process eligibility,
current execution grant, ownership, suspension/retirement and lifetime checks.
Do not copy selected checks into the worker or accept its cached observation.
Add any missing neutral guard interface to its owning contract first.

Prove that ownership/lifecycle changes cannot interleave between the final
check and `TXDEC1` publication. The local implementation must document the lock
order and hold the native authority fence for that interval; a preflight read or
policy epoch alone is insufficient when an ownership change leaves policy
unchanged. Preserve the existing participant, statement-privilege, Queue lease,
trusted-time and `Transaction.Deadline` checks under that same publication
boundary. No mailbox turn or native scalar-state mutation coordinates this work.

A committed decision remains committed after replacement, retirement or later
lease expiry. An authorized recovery owner finalizes that decision without
running the handler or demanding the old activation be live. If no decision
exists, stale activation cannot commit the prepared attempt. Explicitly resolve
or abort that original attempt before retry policy permits fresh work. Current
authorization still governs every protected inspection and payload disclosure.

Specify recovery authorization separately from the original executor identity.
Reuse the existing delegated executor/control facilities where their contracts
permit inspection, abort and finalization; add a narrowly scoped native recovery
operation if they cannot cover a rotated worker. Prove replacement with a new
principal/key, not only a restarted process using the old key. Recovery must not
re-sign an uncertain original, rewrite its principal or use administrative
credentials to bypass original data permissions for a new commit.

#### Authenticated inputs and detached handlers

The first harness accepts external cast-like Queue inputs. Derive caller
provenance from the original authority-accepted enqueue evidence, not a row's
claimed sender/PID. Reject forged or inconsistent attribution. Actor-origin
calls/replies require Batch 6's destination and correlation contract; do not
pretend a generic Queue payload already supplies that protocol.

The handler receives bounded typed input, private Table/KV reads and writes,
and journal/output builders. It receives no signing key, raw provider access,
transaction settlement handle or network dispatcher. Current native trust limits
still apply: this interface is not a sandbox for arbitrary native code.
Any read failure poisons the entire draft even if application code catches it.
Track source cuts and read-your-writes through the shared transaction workspace.

Before dispatch, persist the original claim and transaction binding in protected,
discoverable records. Stage all statements under that transaction, then freeze
and save its commit operation before sending it. Host loss after any dispatch
resolves the original operation. Loss of the reply cannot cause a new token,
changed participant selection or recomputation of a possibly committed turn.

For handler failure, preserve the existing distinction between `block_input` and
`stop` in the replacement contract. A failed body publishes none of its state,
journal, outputs or ACK. Record a bounded, recoverable blocked disposition only
after a proved abort; include that record in recovery discovery. Queue expiry
does not clear the actor's blocked status. An explicit authorized retry may
select new work only after original settlement. A stopped host retains unresolved
work and does not claim that stopping rolled back the transaction.

#### Resource and collection boundaries

Budget active actors, input bytes, read/statement/output counts, workspace bytes,
pending recovery pages and per-tick work. Use the existing M3 data/control/
maintenance/collection admission owners. Backpressure must leave control and
original-decision recovery able to progress. Growing actor count or inbox backlog
must not allocate a resident entry per retained actor or message.

Reuse scratch arenas across bounded turns/pages with `.retain_capacity`; retained
handler outputs and saved work must own their bytes beyond scratch reset.
Meter the runner and native service separately. Freeze actual numeric budgets
with the baseline fixture before measuring; do not raise them or relax durability
to obtain a passing result.

Use `TXR1` only for transaction-owned candidates, `CPR1` for replaceable progress,
and `SOR1` for protected original work where their contracts apply. A durable
actor identity is not replaceable progress. Register every new retained root
with the owning traversal before collection can see it. Include staging after
the collector cut, late writes after closure, open claim payloads, pending
preparations, committed journals and old readers in mark/grace/sweep tests.

### Scope and dependency direction

The dependency direction remains application → shared data API → Catalog/database
owners, with Station above the same shared data API. No database package imports
Station, and no ordinary read requires an actor identity, handler or actor journal.

Include typed KV point reads, Table primary-key lookup and finite unfiltered
Table scans. Reuse the existing typed schema, row decoding, collation-aware key
encoding, page budgets and completion validation. Preserve missing values, logical
NULL and empty results distinctly. Both context callers and native embedding
hosts use one neutral read implementation; embedding hosts may supply their
existing signed client without exporting it through the ordinary facade.

Do not add general relational query execution, new projection/filter/range APIs,
Document participation, independent language bindings or a replacement SQL result
protocol. SQL and managed programs retain their existing readers and recovery
owners; only migrate a helper they already share if necessary for this slice.
Multi-statement batching, Queue claim payload release, common-path optimization
and durable calls/services remain subsequent slices.

### Contract decisions before implementation

The [private read contract](../../contracts/DIRECT_TABLE_V1.md#transaction-scoped-private-reads),
[KV read contract](../../contracts/DIRECT_TABLE_V1.md#direct-kv),
[caller semantics](../handbook/reference/callers.md) and
[context ownership](../../packages/zig/transit-data-client/docs/context.md)
remain authoritative. Extend the shared client guide with the following proposed
composition before implementing its adapters. API spellings below are illustrative.

| Proposed operation | Result and ownership |
| --- | --- |
| `Context.readTransactionKV` | One owned decoded value or absence, with the exact definition, public source frontier and private read evidence |
| `Context.openTransactionTable` | An owned reader bound to a selected object/definition and one active workspace revision; resolve names only through the frozen transaction catalog |
| Reader `readKey` | Typed primary-key cells encoded through the retained schema and collation; an owned row or absence, independent of scan progress |
| Reader `next` | One bounded owned batch with coverage/completion and the original read basis; no whole-result accumulation |
| Reader `deinit` | Joined local disposal only; no network call, decision, ACK or source-pin release |

#### Read admission and revision changes

Hold the transaction's exclusive local call guard for the entire admitted read,
including response validation and copying. The current `privateClient` guard ends
when it returns a client value; the new facade must not allow another operation
on the same transaction to race that read locally. Different transactions retain
the context's existing concurrency rules.

Reader open obtains one verified active revision. Subsequent fetches use that
exact binding and the existing server checks; they do not inspect and silently
attach to a newer workspace. A successful statement or savepoint control can
invalidate the reader even when the original common cut is unchanged. Pending
statements/rollback, settlement and a remote revision change must refuse further
disclosure. The caller may explicitly open a new reader after resolving pending
work in an active transaction, but cannot splice its rows onto an earlier result.

Reads use data admission, including metadata, terminal checks and repeated
end-of-stream calls. They obey immediate refusal or the existing finite admission
wait. An idle reader holds no Catalog transport borrow or active-call permit.
Each operation validates the original context handle generation and full scope;
closing/reopening a slot cannot retarget a reader. Transaction inspection,
settlement and recovery retain their independent control reserve while readers
exist or context closure is in progress.

#### Memory and disclosure

The reader owns its schema, immutable basis and cursor. It retains no borrowed
transport response or per-call scratch allocation. Returned rows, KV values and
batches own their data and survive the next fetch and local reader disposal.
Expose explicit destruction and the existing bounded row/byte limits; reuse
scratch between calls rather than adding a heap arena per row.

Context capacity bounds active I/O, not all application-retained results. Reader
construction uses an explicit caller allocator and bounded schema/buffer sizes;
the host bounds the number of idle readers and retained output batches through
its allocator/resource budget. Do not claim an aggregate process-memory or zero
steady-state-allocation guarantee from a per-reader bound. M9 owns aggregate
native handle accounting. [Language clients](https://github.com/spoke-sh/transit-sdks/blob/main/docs/roadmap/02-direct-calls-and-recovery.md)
must also bound their own workers and retained values.

Recheck current authority through the owning read operation before each API
disclosure, including metadata, absence, an empty terminal batch and repeated
completion. Avoid a cache-only terminal shortcut. Already returned copies are
values from an earlier observation, not continuing read permission or proof of
the current workspace. Preserve server policy-epoch checks after buffering.

#### Failure, recovery and cleanup

A private Table snapshot handle is a descriptor over transaction-owned pins,
not an independently acquired durable pin. Its `release` does not release those
pins. Reader disposal must therefore be local even after revocation or revision
change. Only the existing transaction settlement/cleanup owner releases the
retained source pins; preserve `cleanup_complete` as a separate observation.

An invalid page, failed exchange or failed output allocation must not advance
the scan cursor or manufacture completion. Preserve the owning reader's exact
retry rules and error distinctions. Reject changed identity/basis; never restart
the scan automatically. A denied read does not erase saved transaction work or
establish abort. A cancelled local await does not roll back the transaction.

This slice adds no durable read cursor format. After caller loss, the existing
`TransactionRecovery` restores the original transaction and pending write/control
identities. The application may explicitly start a new read of the recovered
active workspace; it cannot call an earlier partial result complete or continue
it under a replacement cut. Database recovery remains independent of readers
and Station callbacks.

Keep the existing wire and persisted transaction/actor formats. If implementing
these semantics actually requires an incompatible format or ABI change, include
the current-v1 definition cutover and dependent fixture/consumer migration in the
same review unit, and revise the estimate before expanding scope.

### Architectural design and exact contracts

#### 1. Neutral `Transaction.Origin` provenance on `Execution`-fenced log appends (`Unit C.1`)

In legacy `GenServer`, `Session.Delivery.input.origin` came from the native
kernel mailbox (`origin.process.pid`). Over declarative `QUEUE` partitions, raw
payload bytes inside a Queue row can **never** establish which actor PID sent a
message: multiple principals may hold `APPEND` privileges on a shared inbox
Queue, and a single worker principal may execute turns for multiple actor PIDs
or hold non-actor `Queue.enqueue` rights. Meanwhile,
[`DirectTableProtocol.zig`](../../packages/zig/transit-catalog/src/DirectTableProtocol.zig)
restricts `DirectTransactionRequest.inspect` to the transaction's own principal,
and adding a cross-principal lookup RPC on every message would penalize turn
latency.

Solve this once at the neutral storage/protocol boundary without importing
Station into `transit-protocol`, `transit-storage` or `transit-catalog`:

- **Protocol type (`Transaction.Origin`):** Add a compact, self-validating
  `Origin` struct to [`Transaction.zig`](../../packages/zig/transit-protocol/src/Transaction.zig):
  `{ realm: u64, pid: u64, principal: u64, generation: u64, code: u32, workload: ?[32]u8, transaction: DataLifecycle.Operation }`.
  Derive it deterministically from `(Begin.execution.?, Begin.identity.begin)`
  while deliberately omitting `Execution.input` (so a sender's private inbound
  Queue claim/predicate metadata is never disclosed to downstream callees).
- **Commit-time recording (`LogPartition` and `LogEvidence`):** During
  `LogPartition.prepareTransaction` / `evaluateTransaction`, `binding.begin` is
  already verified under `LocalCatalogPolicy` and `PublicationGuard`. When
  `binding.begin.execution != null`, attach `Origin` to the batch descriptor and
  `LogEvidence.Record.outcome.append` for each `LogAction.append` and
  `LogAction.queue_transfer_append` committed by that `TXDEC1` decision. Direct
  non-transactional `Queue.enqueue` / `Stream.append` calls and ordinary
  transactions with `Begin.execution == null` always record `execution = null`.
  Store `Origin` once per batch in `LogPartitionRecord` metadata—never repeated
  per row in `.tseg` column blocks.
- **Read surface (`DirectQueue.Row` and `DirectStream.Row`):** Surface
  `execution: ?p.Transaction.Origin` alongside `operation: d.Operation` on
  [`DirectQueue.Row`](../../packages/zig/transit-catalog/src/DirectQueue.zig) and
  `DirectStream.Row`. Validate `origin.realm == row.operation.scope.realm` and
  `origin.principal == row.operation.principal`.
- **Station origin verification matrix:**
  - `call`, `reply`, `cancel`: **must** have `row.execution != null`. Sender PID
    is `row.execution.?.pid` (never payload bytes). Any `call`, `reply` or
    `cancel` with `row.execution == null` is rejected before handler execution.
  - `timeout` (`TMO1`) and `Supervisor.Observation` (`SUP1`): **must** have
    `row.execution == null` and `row.operation.principal == expected_observer`,
    proving an external observer service principal produced the observation
    rather than an actor turn.
  - `cast`: accepts either external principal origin (`row.execution == null`,
    authenticated `row.operation.principal`) or actor origin
    (`row.execution != null`, authenticated `row.execution.?.pid`).

#### 2. Durable calls, wait records, atomic reply turns and conflict retry (`Unit C.2`–`C.3`)

Build transactional request-reply semantics inside
`packages/zig/transit-station/src/transactional/` (`Envelope.zig`, `Wait.zig`,
and updates to `Actor.zig`, `Turn.zig` and `Runner.zig`):

- **Multi-mailbox participant selection:** Extend `Actor.Declaration` with a
  bounded slice `mailboxes: []const p.StreamQueue.Partition` (`0..4` peer or
  service inbox partitions in addition to the actor's own `inbox`, `state`,
  `table`, `journal` and `outbox`, deduplicated and canonically sorted in
  `Actor.targets()`). Colocated actors sharing one `key_fifo` `inbox` partition
  need `mailboxes = &.{}` (5 participants total); actors calling across separate
  service or shard Queues declare those target partitions explicitly (`<= 9`
  participants total) and register `LogAuthority.append` dependencies during
  `Runner.bootstrap()`.
- **Transactional `Envelope` and correlation IDs:** Define `Envelope` (`STE1`
  binary header: magic `STE1`, 1-byte `Kind` `{ cast, call, reply, cancel,
  timeout }`, `correlation: u64`, `visible_ms: u64` metadata checked against
  row schedule where applicable, and bounded payload up to `Turn.Limits.bytes`,
  replacing `STATE_V1`'s 243-byte `STN1` limit while preserving all `Kind`
  distinctions). Allocate correlation IDs deterministically per caller turn and
  outbound call ordinal: `correlation = (turn << 16) | call_ordinal` (allowing
  up to `Turn.Limits.outputs` concurrent calls per turn without collisions across
  actor history).
- **Durable `Wait` records in `state` KV:** Reserve `\x00` key prefix in
  transactional `Turn.put`/`Turn.delete` (`error.ReservedFrameworkKey`, matching
  `STATION_V1`). Store `Wait` records under `\x00w<correlation:u64be>` encoding
  `{ version = 1, phase: enum { waiting, replied, timed_out, cancelled },
  target_pid: u64, target_inbox: StreamQueue.Partition, deadline_ms: ?u64,
  observer: ?u64, created_turn: u64, resolution_turn: u64 }`.
- **Atomic caller and callee turns via `write_batch`:**
  - **Caller `turn.call` / `turn.callWithTimer`:** Validates target mailbox
    membership in `Actor.Declaration`, checks lifetime bounds, stages the `\x00w`
    `Wait` KV write, stages the outbound `call` append (`key = target_pid`) to
    `target_inbox` (plus the Timer `Queue` ticket when `deadline_ms != null`),
    and commits everything with the caller's state, journal and inbound `ACK` in
    one `write_batch` + `TXDEC1` decision.
  - **Callee `turn.reply`:** Requires inbound `Envelope.kind == .call` and
    `row.execution != null`. Routes the `reply` (`correlation = inbound.correlation`)
    exclusively to `row.execution.?.pid` on the declared return mailbox,
    committing `[callee_state, callee_journal, reply_append, callee_inbox_ack]`
    in one `TXDEC1` decision.
  - **Caller reply / cancel / late-outcome handling:** Before invoking the
    behavior handler on `Envelope.kind == .reply`, `Runner` loads
    `\x00w<correlation>`:
    - Missing correlation -> `error.UnknownCorrelation` (follows failure policy).
    - `row.execution == null` or `row.execution.?.pid != wait.target_pid` ->
      `error.UnexpectedReplySource`.
    - `wait.phase != .waiting` -> transitions nothing in application state,
      writes `\x00disposition` (`station.closed-reply.v1`), appends a journal
      disposition record and `ACK`s the late/duplicate reply in one internal
      turn **without** invoking the application callback a second time.
    - `wait.phase == .waiting` -> updates `wait.phase = .replied` and
      `wait.resolution_turn = turn` in the private workspace, then invokes the
      handler with the verified reply; all handler mutations and the `Wait`
      closure commit together.
    - `Waiting.cancel(turn, correlation)` transitions an open `.waiting` record
      to `.cancelled` (`resolution_turn = turn`) and stages an advisory `cancel`
      envelope to `(wait.target_pid, wait.target_inbox)`. Local host cancellation
      (dropping or stopping `Runner.advance` before `TXDEC1`) never mutates
      durable `Wait` state; replacement recovery resolves any in-flight turn
      before processing successor messages.
- **Optimistic `TransactionConflict` retry vs `.block_input`:** Fix the
  multi-writer Queue contention hazard in `Runner`: when `tx.settle(.commit)`
  aborts with `pending.failed == false` due to a serializable participant
  conflict (`TransactionConflict`—for example, another caller enqueuing into a
  shared or active `inbox` partition between `acquire` and `commit`) rather than
  a handler failure, identity violation or revoked grant, clear `pending`
  **without** setting `head.blocked = true`. The un-ACKed inbox lease remains
  live (or re-acquirable) so the next `advance()` retries cleanly against the
  updated cut, bounded by an explicit per-input conflict-retry ceiling before
  falling back to `.block_input`. When `pending.failed == true` (handler error,
  caught poisoned read, or `TurnCapacity`), `.block_input` sets
  `head.blocked = true` and records `head.failure = turn` and
  `head.blocked_generation = activation.generation`.

#### 3. Durable Timer Queue (`visible_ms`), Observer `TMO1` and idle-actor parking (`Unit D.1`)

Eliminate `Controller`'s `100 ms` O(keys) KV page-scan loop while preserving
trusted-observer time semantics and zero-worker idle actor storage:

- **Atomic delayed Timer `Queue` tickets:** Declare an optional `timers:
  ?p.StreamQueue.Partition` (`QUEUE` with `ordering = .fifo`) on actors and
  supervisors that schedule timed waits or retry backoffs. When `callWithTimer`
  (or `Waiting.schedule`) stages a finite `deadline_ms` with `observer`, the
  same `write_batch` appends a `TimerTicket` (`TMR1`: `{ target_pid,
  target_inbox, correlation, deadline_ms, observer, kind: enum { wait_timeout,
  supervisor_backoff } }`) to `timers` with **`visible_ms = deadline_ms`**.
  `QueuePartition`'s `QueueTimingWheel` holds the ticket unclaimable until the
  authoritative `LogClock` proves `earliest_ms >= deadline_ms`, with **zero**
  resident actor state and **zero** KV scans.
- **Observer `TMO1` verification and idempotent delivery:** In `observe` mode,
  the transactional Station service waits on `timers` via `DirectQueueClient`
  (`QueueWait` `1..1000 ms` on `NativeServer`'s dedicated `wait` lane pool). On
  claiming a due `TimerTicket`, it:
  1. Verifies `ticket.observer == self.principal` and queries authoritative Queue
     `current_time` (`earliest_ms >= ticket.deadline_ms`), refusing without
     settlement if clock bounds are unavailable or regressed
     (`QueueTimeUnavailable` / `LogTimeRegression`).
  2. Checks native `g.Process(ticket.target_pid)` is `.running` (if `.terminated`
     or `.expired`, `ACK`s the obsolete ticket cleanly without enqueueing).
  3. Enqueues `Envelope{ .kind = .timeout, .correlation = ticket.correlation,
     .payload = TMO1(observed_ms) }` to `ticket.target_inbox` under deterministic
     `d.Operation` derived from the ticket's `RecordIdentity`, then `ACK`s the
     ticket. Crash/restart between enqueue and `ACK` replays the identical
     `d.Operation`, which `QueuePartition` deduplicates via `LogEvidence`; even
     if two tickets existed, `Wait.phase` closes once in inbox order.
- **Zero-worker idle actor parking (`ActorPool` / `QueueWait`):** Add a bounded
  multiplexed `Pool` runner in `transit-station/src/transactional/` parameterized
  by `max_active_runners` (e.g., `1..16` reusable `Runner` slots) over an
  arbitrary population of durable actors (`1,000+` in paged `KV`/`Table`/`Queue`
  storage). Idle actors hold **zero** resident `Runner` allocations, **zero**
  open transactions, and **zero** OS timers: a shared `key_fifo` inbox partition
  parks on one bounded `DirectQueueClient` `wait` request (`<= 1000 ms`),
  instantiating or rebinding a `Runner` slot only when a claim returns a visible
  message or recovery cursor finds unresolved `pending` work, and joining
  cleanly on shutdown.

#### 4. Transactional `Registry` and `Supervisor` over declared data (`Unit D.2`)

Port [`Registry.zig`](../../packages/zig/transit-station/src/Registry.zig) and
[`Supervisor.zig`](../../packages/zig/transit-station/src/Supervisor.zig) into
`packages/zig/transit-station/src/transactional/` with full semantic parity:

- **Transactional `Registry` (`Registry.zig`):**
  - Preserves scoped `(registry_pid, scope: u32)` naming, binary `RGS1` scope
    descriptors (`\x00s<scope:u32le>`), `RGR1` bindings
    (`\x00n<scope:u32le><name>`), and explicit `Subject` (`principal` / `process`)
    `lookup` and `mutate` grants (`\x00g...`) in the registry actor's declared
    `state` KV (with optional read-your-writes mirror in its declared `Table`
    when SQL inspection is configured).
  - Authenticates caller identity from `row.execution` (for `.process` callers)
    or `row.operation.principal` (for `.principal` callers).
  - Enforces `expected_revision` CAS on `register`, `rebind` and `unregister`,
    retaining durable tombstones (`pid = null`, `revision + 1`) so stale
    revisions never resurrect deleted names and unbounded name populations stay
    in paged KV storage.
  - **`Registry.route`:** Consumes a verified `reply` (`row.execution.?.pid ==
    registry_pid`), records `{ registry_pid, scope, revision, resolved_pid }` in
    the caller's journal/state, and stages the outbound `call` or `cast` to
    `resolved_pid` in that **same** caller transaction. Later `rebind` or
    `unregister` mutations never redirect accepted messages or retries.
- **Transactional `Supervisor` (`Supervisor.zig`):**
  - Preserves one-for-one child supervision (`<= 4` `SUC1` child records at
    `\x00c<pid:u64le>\x00` in supervisor `state` KV), `0..16` retry limit and
    `0..60_000 ms` fixed backoff. Registration is conditional on absence so
    supervisor restart never duplicates children.
  - Consumes observer-authenticated `SUP1` (`Supervisor.Observation`) casts
    (`row.execution == null` and `row.operation.principal == child.observer`).
    Records distinct phases (`watching`, `retry_wait`, `retry_requested`,
    `exhausted`, `retired`, `suspended`, `placement_unavailable`,
    `initializing`).
  - When `kind == .failed` (`failure != 0`, derived from native failure or
    transactional `Actor.Head.failure`) and `attempts < max_attempts`:
    - If `backoff_ms > 0` and `observed_ms < retry_at_ms`, writes `phase =
      .retry_wait`, `retry_at_ms = observed_ms + backoff_ms` and enqueues a
      delayed `TimerTicket` (`visible_ms = retry_at_ms`, `kind =
      .supervisor_backoff`) to `timers`.
    - Once `backoff_ms == 0` or `observed_ms >= retry_at_ms`, increments
      `attempts` once and writes `phase = .retry_requested`.
    - Stop-before-retry intermediate generation updates preserve `retry_requested`
      without double-charging `attempts`; `attempts == max_attempts` transitions
      to `.exhausted` and leaves the child visibly blocked.
  - Never automatically resurrects `.terminated` or `.expired` PIDs (`phase =
    .retired`); explicit `Supervisor.replace` conditionally binds a newly
    provisioned `successor` PID against the exact retirement observation.

#### 5. Server-embedded observer and lifecycle cutover (`Unit D.3`)

Extend `#460`'s [`StationServices.zig`](../../apps/transit-cli/server/StationServices.zig),
[`StationRole.zig`](../../apps/transit-cli/server/StationRole.zig) and
[`Applications.zig`](../../apps/transit-cli/server/Applications.zig) rather than
introducing any external daemon:

- **Explicit watch contract:** Extend `Controller` / `StationServices.Service`
  watches so a watch entry declares either a legacy `state_v1` resource watch
  (kept working for existing consumers until `Unit F`) or a `transactional`
  target binding `{ supervisor_pid, supervisor_state, supervisor_inbox, timers,
  child: ?struct { pid, control, worker_principal } }`. Manifest validation
  preserves strict separation between `observe` principals (`inspect | send`
  plus `Queue` claim/settle/append on `timers`/inboxes and read on `control` /
  `supervisor_state`) and child-scoped `lifecycle` principals (`inspect | admin`
  scoped to `child.pid` plus conditional unblock rights on `child.control`).
- **Readiness `check()` without sequence consumption:** `check()` verifies native
  identity/permissions, process visibility and Catalog object read/queue access
  without advancing native `principal_sequence` or mutating data, preserving
  `StationServices.Group`'s `status.json` boot-nonce and freshness contract.
- **Stop-before-retry lifecycle actuation:** In `lifecycle` mode on a
  `transactional` watch, the actuator point-reads `\x00c<child.pid>\x00` from
  `supervisor_state` and `actor/<child.pid>` from `child.control`, and queries
  native `g.Process(child.pid)`:
  1. Verifies `child.phase == .retry_requested` and matching `(generation,
     failure)` against `Actor.Head` (`blocked == true`, `failure ==
     child.failure`, `blocked_generation == child.generation`).
  2. Enforces the **exact** Substrate and local-worker stop gates before
     touching generation or `blocked`: if `process.binding` is present, submits
     `runtime_intent(.desired = .stopped)` and waits for `binding.phase ==
     .stopped`; if `local_stop` is configured, writes `stop.json` and waits for
     `StationServices.joinStops` to publish matching `stopped.json`.
  3. Advances native ownership generation (`own` with `expected_generation =
     child.generation` to `child.worker_principal`, fencing any stale worker
     `Transaction.Execution` at the native authority!) and conditionally updates
     `Actor.Head` (`expected_revision`, clearing `blocked = false` only for that
     exact `failure` and `blocked_generation`, and releasing or allowing
     re-acquisition of the head Queue item) under deterministic control tokens.
     Crash recovery between step 3a (native `own`) and step 3b (`Actor.Head`
     clear) observes `process.generation > head.blocked_generation` with
     matching `head.failure == child.failure` and completes step 3b idempotently
     without issuing a second generation bump.
- **M3 `control`-pool isolation:** Route transactional `Controller` `Actor.Head`
  reads/unblocks and `Supervisor` state point-reads over `control`-lane
  requests where applicable so `data`-pool saturation on application Tables or
  Streams cannot starve child failure observation, stop-before-retry fencing or
  transaction recovery.

### Architecture, ownership and current removal inventory

The dependency direction remains **application → Station behavior API → shared
database transaction API (`transit-data-client` / `DirectTransactionSession`) →
database transaction owners (`DirectCatalog` / `transit-storage`)**. Ordinary
data callers, SQL sessions and managed Queue programs use the neutral database
owners directly without importing `Station`. Accepted database transactions
recover and finalize without invoking application callbacks or a Station runner.

| Package / app at `c1f2680d9` | Current `Station` coupling | Closeout destination and owner |
| --- | --- | --- |
| [`transit-station`](../../packages/zig/transit-station/README.md) (`GenServer`, `Turn`, `Frame`, `Waiting`, `Registry`, `Supervisor`, `Controller`, `Publication*`, `ImmutableIndex`, `BlockRecord`, `Table*`, `Query*`) | Public `GenServer`/`Turn` over `STATE_V1` 256-byte/4-key turns and private `SIX1`/Table pages; internal `transactional/` module uses shared transactions | Promote transactional behavior, calls (`C`), timers/names/supervision (`D`) as the sole `Station` engine in `F`; delete legacy `GenServer`/`Turn`, `Publication*`, `ImmutableIndex`, `BlockRecord` and private `Table*`/`Query*` helpers |
| [`transit-station-bindings`](../../packages/zig/transit-station-bindings/README.md), [`transit-station-host`](../../apps/transit-station-host/README.md) and `sdks/{zig,beam,c,cpp,dotnet,go,java,python,ruby,rust,ts}` | Shared C ABI (`station_abi`), port protocol, `TableBridge` and foreign turn actions target legacy `GenServer`/`Turn` | Cut over C ABI, port messages, host runner and all 11 SDKs together under one `Growth.current_definition` in `F`; delete `station_bindings.TableBridge` while preserving `DirectTableBridge` in `transit-catalog` |
| [`transit-exchange`](../../packages/zig/transit-exchange/README.md), [`transit-station-http`](../../packages/zig/transit-station-http/README.md) (`http-worker`), [`transit-station-grpc`](../../packages/zig/transit-station-grpc/README.md) (`grpc-worker`, `grpc-bindings`), [`transit-station-flight`](../../packages/zig/transit-station-flight/README.md), [`transit-source-import`](../../packages/zig/transit-source-import/README.md) | Persist intents, `STATION_EXCHANGE_V1` captures and observations through legacy `Station` turns/blocks | Migrate to declared Queue/Stream/Table/KV intents, attempts, captures and unknown-outcome closure over the shared transaction API in `E` (reusing neutral `transit-http` / `transit-grpc`) |
| [`transit-query`](../../packages/zig/transit-query/README.md) and [`transit-query-host`](../../apps/transit-query-host/README.md) (embedded in `transit server`) | Retains Station-captured query adapters and runs the server-owned native outbox `courier` loop | Move remaining private Station Table/Query consumers to `transit-query-direct` and direct catalog owners, and replace native courier polling with transactional outboxes and Queue `WAIT`s in `E` |
| [`transit-board-api`](../../packages/zig/transit-board-api/README.md) and [`transit-board`](../../apps/transit-board/README.md) | Decode legacy `Station`, `Exchange`, HTTP/gRPC and Document resource metadata for read-only operator views | Update read-only inspection projections in `F` to show declared actor bindings, Queue leases/retries/DLQ, Stream lag and transactional turn/effect outcomes; Board hosting consolidation stays in [M13](13-declarative-serving-and-reactive-dataflows.md) |
| [`transit-serving`](../../packages/zig/transit-serving/README.md) and [`transit-station-app`](../../packages/zig/transit-station-app/README.md) (`transit-app`) | Legacy `SV1` command/reactive routes and UI/application declaration compiler | Owned by [M13](13-declarative-serving-and-reactive-dataflows.md): generic serving drops `Station`, UI declarations retire in M13 P7, and optional Station call invocation uses `C`'s replacement adapter |
| [`transit-station-document`](../../packages/zig/transit-station-document/README.md) (`document-worker`) | `STATION_DOCUMENT_V1` / `SIX1` actor-turn Document service | External prerequisite owned by [M7 `C4`/`C5`/`C7`](07-document-storage-and-station-decoupling.md): `DocumentPartition` lifecycle and mixed transaction participant must land before `F` deletes `transit-station-document` and legacy `Turn` |
|Runnable examples in [`examples/`](../../examples/README.md) | `station-ledger`, `station-sdk`, `station-http`, `station-grpc`, `station-document`, `work-items`, `exchange`, `flight`, `state-query`, `counter` exercise legacy Station/connectors | Migrate real example binaries and launcher topologies (`local`, `compose`, `reference`) in `F` (with `station-document` gated on M7 `C7`) |

### Diagnosed turn cost and shared-path optimization target

This is the pre-Unit-B diagnosis. Unit B has landed; retain the measurements
as historical controls and measure the replacement path before further tuning.

The [November 12 comparison](../history/qualification/performance.md#private-transactional-station-comparison--2026-11-12)
at `b24c048d2` measured **12,015.7 ms median / 19,272.0 ms p95** (27,836 client
allocations, 18.39 MiB peak budget usage, growing from **5.84 s** median on the
first five turns to **18.48 s** on the last five) for the five-participant
transactional Station workload versus **67.0 ms / 80.5 ms** on the narrower
single-KV native control. Inspecting
[`Runner.zig`](../../packages/zig/transit-station/src/transactional/Runner.zig)
and [`DirectTransactionSession.zig`](../../packages/zig/transit-catalog/src/DirectTransactionSession.zig)
at `c1f2680d9` shows the concrete structural causes to measure and eliminate in
**Unit B**:

1. **Per-step `actor.control` KV write-and-readback amplification (~17 KV mutations + readbacks per turn):**
   `Runner.save` executes a synchronous `DirectKVClient` mutation (`KV.apply`)
   and immediately performs a signed `self.load()` KV readback and JSON re-hash.
   A single five-participant turn invokes `Runner.save` on `begin`, `claim`,
   `input`, `acquire`, `draft`, twice per staged statement inside `Journal.save`
   (`.statement` and `.statement_complete` × 5 statements = 10 saves),
   `.settlement`, and `finish`. Across 23 turns against the benchmark's
   1-resident-page native cache, ~391 growing `actor.control` revisions explain
   both the multi-second base cost and the `5.84 s → 18.48 s` per-turn drift.
2. **Unbatched per-statement `inspect` + stage + execute round-trips:**
   `DirectTransactionSession.apply(.write)` calls `tx.inspect(key)` before every
   single statement, stages one statement payload, checkpoints, executes that one
   statement, and checkpoints again—turning `Runner.publish`'s known completed
   draft (KV puts, Table DML, journal append, outbox appends and inbox `ACK`)
   into $O(N)$ serial signed HTTP round-trips.
3. **Uncached per-read Table schema/open sequence:**
   `Runner.Reader.row` opens a fresh `DirectTransactionReader`, calls
   `describe` to fetch the schema, and reads one key on every handler row lookup
   rather than reusing the validated workspace reader and frozen schema across
   consecutive reads at the same workspace revision.

Resolving these in **Unit B**—in the shared `DirectTransactionSession` /
`DirectTransactionCall` (`TXI1`) batching contract and the runner's pre-dispatch
checkpoint boundaries without weakening exact crash recovery—is a hard gate
before building `C`–`F`.

### Dependencies and implementation order

```mermaid
flowchart LR
  A["A: Log baselines & actor/GC pressure"] --> B["B: Shared batching, claim release & turn cost"]
  B --> C["C: Authenticated calls & replies"]
  B --> D["D: Timers, Registry & Supervisor"]
  C --> E["E: Effect admission, capture, connectors & Query"]
  D --> E
  C --> F["F: Public SDK/example/Board cutover & Turn deletion"]
  D --> F
  E --> F
  M7["M7 C4/C5/C7: DocumentPartition participant"] -.-> F
  M13["M13: Generic serving & UI-compiler boundary"] -.-> F
  G["G: Single-WAL Table commit, TRUNCATE & 19ms/10-20ms SQL"] --> H["H: Single-revision qualification & M6 closeout"]
  M8["M8: Cohosted SQL ingress"] -.-> G
  F --> H
```

Solid arrows show M6's internal ordering. Dashed arrows show external milestone
boundaries. A–E supply the internal foundation. M7 gates F activation. M8
coordinates ingress costs with G while M6 retains the write and latency gates.

#### Key decisions for review

| Decision | Recommendation | Consequence if changed |
| --- | --- | --- |
| Table admission | Review G.1a's account sequence and exclusive local Catalog fence for G.1b | Per-partition deduplication alone allows two owners to accept the same token |
| Immediate Track 1 priority | Stage one installed non-Document Station caller through the shared ABI and host | Exposes ownership, recovery and revocation gaps before migrating all consumers |
| Service hosting boundary | Reuse `transit server`'s `#460` Station service supervisor and `#465` `transit-http` | Avoids inventing new controller/courier daemons while keeping kernel/SQL packages free of `Station` |
| Serving & Board scope | Keep `/serving/v1`, `/reactive/v1`, `transit-station-app` UI retirement and Board hosting in M13 | M6 updates Board's read-only Station/Queue/effect metadata projections without blocking on M13's full frontend cutover |
| M7 Document dependency | Stage non-Document `F` migrations early; hold final `GenServer`/`Turn` deletion for M7 `C4`/`C5`/`C7` | Preserves the single-writable-engine rule; closing M6 earlier would require an explicit roadmap split moving `transit-station-document` consumer cutover solely to M7 |
| Track 2 Table latency | Run `G` in parallel and keep the `19 ms` `INSERT` / `10–20 ms` warm `SELECT` gates | Meeting `19 ms` under synchronous disk durability carries real engineering risk and must not wait until the end of Track 1 |

### Scope and delivery boundary

Unit E covers the shared Exchange lifecycle, HTTP/gRPC/Flight connector
workers, sealed SOURCE import, non-Document captured query progress and the
server's corresponding activation paths. It does not implement DocumentPartition,
generic serving, continuous SQL, automatic SOURCE polling, interactive outbound
RPC, distributed transaction authority or a new compiler. M7, M13, M14, M18 and
the separate `transitc` repository retain those owners.

Keep development behind the internal transactional composition until a complete
consumer family can cut over. Do not expose a second supported writable Station
engine or an engine selector. Final public ABI/SDK activation and legacy
`GenServer`/`Turn` deletion remain **Unit F**, jointly gated with M7's Document
consumer replacement. Unit E can remove native delivery from its test composition;
global native courier removal must wait for the last supported producer and
consumer. Existing accepted native outputs must remain recoverable until that
explicit incompatible cutover.

### Contract decisions before adapter changes

#### Effect intent admission and recovery

The proposed replacement commits **application state, inbox ACK, immutable
request/capture commitment and an effect outbox intent in one ordinary database
transaction**. Actual native effect admission and attempt authorization follow
through the existing authority domain. This replaces the current same-native-turn
effect creation contract; it must be specified explicitly under current v1.

Prefer an idempotent admission operation for an already committed intent over
adding external dispatch to the database transaction or retaining a hidden
GenServer bridge. Unit E1 must define and implement the following boundary before
any transport migrates:

- Bind the original realm, declaring actor and execution origin, exact Queue
  definition/partition/offset, committed transaction, immutable request digest,
  endpoint/policy references, deadline and lineage to one effect identity.
  Define the canonical admission key and conflict behavior in the shared
  protocol. Repeated admission returns the original effect; changed content
  rejects, including after worker/key replacement.
- Verify committed evidence through its owning authority. A client-supplied
  origin tuple, Queue payload or successful claim is insufficient. Put I/O and
  committed-source verification in the service composition; keep deterministic
  authority validation and storage independent of Station and connector parsers.
  Specify the proof's trust assumptions and replay binding before coding it.
- Preserve independent current actor, Queue, effect-admission, dispatch,
  observation and read rights. `Transaction.Origin` authenticates provenance;
  it grants no permission to send. Preserve PID/generation/code fences and
  permanent retirement. Denial cannot erase a previously accepted intent.
- Persist admission identity before requesting it. After a lost reply,
  inspect/retry that identity; never infer absence from a timeout. A replacement
  must distinguish no accepted attempt from an authorized, possibly in-flight
  attempt. Only the latter's explicit connector reconciliation policy can
  permit new external work.
- Settle the scheduling Queue input only with the durable record needed to
  recover the admitted effect and eventual outcome. Retain a paged pending
  directory so a crash after scheduling ACK cannot strand work. Queue leases
  schedule work; they neither revoke a remote attempt nor make redelivery safe.

**Contract gate:** approve the precise admission/dispatch state machine, proof
format, retention edge and crash table in
[`TRANSIT_V1`](../../contracts/TRANSIT_V1.md),
[`STATION_EXCHANGE_V1`](../../contracts/STATION_EXCHANGE_V1.md) and the relevant
direct/Station contracts. If authenticated original admission cannot be provided
without a new participant, resolve that change in E1 and revise this sequence
before E2. Do not substitute two unlinked commits or a caller-asserted effect.

#### Capture publication and lifetime

Use declared KV/Table metadata and Stream-backed bounded immutable chunks for
request and response capture. Reuse log/segment and current authorized reader
owners. Do not expose raw `TransitObjectStore` credentials to workers or retain
`Publication`/`SIX1` as a renamed capture backend.

E2 must specify original capture/member/chunk identities, exact definition and
retained cut, ordinal and digest coverage, explicit empty segments, quotas and
terminal protocol evidence. Staging may span transactions; only a complete seal
can publish a complete reference. The chunk append and its descriptor/progress
update share a decision, or have an explicit recoverable preparation before
publication. A prefix, socket EOF or HTTP status alone is never completion.

Caller, SOURCE-import and descendant holds are durable, separately authorized
dependencies. Define their acquisition/release originals, how they protect
Stream cuts and how they enter the storage graph before publication. Retiring
availability, releasing holds, policy-authorized expiry and physical collection
are separate transitions. Default retention remains unlimited; ACK and terminal
bits alone authorize no deletion. Bound reads and collection independently of
total capture size and recheck current rights after buffering.

Preserve the existing distinction between capture completion, native observation
and closure. A complete capture that loses to effect closure remains evidence,
not a successful reply. Late results cannot reopen `closed_unknown`. The
[SOURCE import owner](../../packages/zig/transit-source-import/README.md) is a
consumer and a useful bounded-storage precedent; its trusted capture seam does
not already provide general installed Exchange admission.

#### Query retention and activation

Move job definitions, original uploads, source-acquisition records, cancellation,
result coverage and closure progress to declared data. Preserve the full
[`UNIFIED_QUERY_V1`](../../contracts/UNIFIED_QUERY_V1.md) lifecycle and
[`captured-retention`](../../packages/zig/transit-query/docs/captured-retention.md)
ordering: save the original pin intent before acquisition, record closing before
release, and retain uncertain acquisitions/releases for exact recovery.

Execute through `transit-query-direct`/Fuze with the original schema and source
vector. Never reacquire a newer cut to finish an interrupted result, label
independent cuts atomic, or treat a page limit as terminal coverage. Table and
direct KV adapters can move first; native Document adapters stay explicitly
gated on M7. Reuse neutral result/capture storage below Station; Station provides
optional behavior activation, not a required database execution owner.

Use Queue waits and bounded active-worker slots for migrated consumers. Preserve
the check/register/recheck wakeup sequence, delayed visibility, cancellation,
lease expiry, replacement and shutdown join. Queue WAIT currently has a bounded
timeout; renewing a wait is not evidence of zero idle requests. Measure request
counts and wakeup latency before claiming an improvement. `transit server`
remains the service host; add no controller or courier executable.

## Delivery checklist

### Execution checkpoints

The G.1b plan starts at [`a866c10d3`](https://github.com/spoke-sh/transit/commit/a866c10d3694ee10919f0dbacbe5af618c0a9244)
after [#500](https://github.com/spoke-sh/transit/pull/500). The earlier plan at
[`21fa4c155`](https://github.com/spoke-sh/transit/commit/21fa4c15537f98a7bf2a8240b980bf161dc41cb6)
set out four checkpoints. The [HTTP journey](#e3-installed-transactional-http-checkpoint)
and [server activation](#e6-server-activation-and-unit-f-removal-handoff)
completed checkpoints 1 and 2 for the recorded local profiles. Checkpoint 3
is one public replacement in F. Checkpoint 4 requires both F and G before H.
The earlier proofs retain their original revisions and limits.

| Review | Entry condition | Evidence for the next review |
| --- | --- | --- |
| G.1a — token routing and recovery | [Model and replay merged](#g1a-prove-account-wide-routing-and-recovery) | Three candidate counterexamples to reproduce against the real owners |
| G.1b — Table commit | [Single-decision path](https://github.com/spoke-sh/transit/pull/501), [recovery checks](https://github.com/spoke-sh/transit/pull/510), [saved-run verifier](https://github.com/spoke-sh/transit/pull/516), [SET completion](https://github.com/spoke-sh/transit/pull/517) and [matching SDK pin](#sdk-handoff-after-storage-qualification) merged. All five [recovery groups](../history/qualification/verification.md#core-and-installed-sql-on-the-sdk-pin--2026-12-30) passed | [Separate command preparation and commit costs](#console-failures-on-the-sdk-pin), then resolve startup and statement misses. Require all 70 comparisons on the qualifying pair |
| G.2 — `TRUNCATE TABLE` | [Reset implementation](https://github.com/spoke-sh/transit/pull/513) and [installed races](https://github.com/spoke-sh/transit/pull/514) merged | Qualify the four callers, retention, crash recovery and matching SDKs on one reset candidate |
| G.3 — interactive latency | G.1b and G.2 on the measurement build | Matched persistent-console results for fresh, warm and post-write reads and writes under synchronous durability |
| F.1 — one installed Station behavior | E6 and the shared transaction runner | Host replacement settles the original inbox, state, journal and reply through the proposed binding |
| F.2 — remaining consumers | F.1 fixes the shared caller contract | Installed SDKs, examples, launchers and read-only Board paths exercise the staged replacement. Track Document consumers through F.3 |
| F.3 — public activation | F.2 and joint M7 C4/C5/C7 integration | One compatible runtime and consumer set, with every legacy dependency accounted for |
| H — final qualification | Both tracks complete | All acceptance rows, performance campaigns and external deployment proofs on one frozen source pair |

Prioritize G.1b because G.2 needs its receipt and retention rules and G.3
needs the resulting write path. Neither dependency requires M7. If the design
needs revision, advance F.1 while the authority question is resolved.
F.1 and F.2 can also proceed in parallel with G.
Rebuild staged consumers after each incompatible contract change. Reserve
isolated measurement windows for G.3 and H. Review counts exclude M7's own work
and describe decisions that can be reviewed separately, independent of PR size.

### E Migrate connectors, retained Query consumers and courier polling

The [E1–E6 delivery units](#e1e6-connector-and-query-units) put authenticated
original effect admission and transactional capture before adapters. The
migrated compositions run without native courier delivery. Remove the global
legacy service only with F/M7's final consumer cutover.

Replace legacy `Station` effect turns and native outbox courier polling while
preserving every [connector guarantee](../handbook/reference/connectors.md):

- [x] **Connector workers as transactional Queue consumers (`HTTP`, `gRPC`, `Flight`, `Exchange`):**
   Migrate [`transit-exchange`](../../packages/zig/transit-exchange/README.md),
   [`transit-station-http`](../../packages/zig/transit-station-http/README.md)
   (`transit-station-http-worker`, atop `#465`'s neutral `transit-http`),
   [`transit-station-grpc`](../../packages/zig/transit-station-grpc/README.md)
   (`transit-station-grpc-worker` and `transit-grpc-bindings`),
   [`transit-station-flight`](../../packages/zig/transit-station-flight/README.md)
   and [`transit-source-import`](../../packages/zig/transit-source-import/README.md)
   from legacy `Turn`/block persistence to declared Queue/Stream/Table/KV
   intents, authorized attempt records, immutable byte-exact captures (with
   secret references withheld) and explicit `unknown` / `closed_unknown`
   reconciliation through `B`'s shared API. Only a committed, currently
   authorized intent permits dispatch; replay and transaction finalization
   dispatch zero external I/O; Queue lease redelivery never authorizes repeating
   an attempt whose remote outcome is unknown. (Rich MIME/protocol Document
   exchange profiles remain [Milestone 18](18-document-profiles-and-gateway-exchange-lifecycle.md)
   scope.)
- [x] **Retained Query consumers and courier polling retirement:**
   Migrate remaining private `Station` Table/Query capture consumers in
   `transit-query` and `transit-query-host` to `transit-query-direct` and direct
   catalog/result owners, preserving exact source definitions, pins and
   post-buffer authorization. Replace `transit-query-host`'s server-embedded
   native outbox `courier` polling loop with transactional outbox Queues,
   bounded Queue `WAIT`s and event-driven activation/saturation discovery,
   joining all waiters cleanly on shutdown.

**Exit:** installed HTTP, gRPC, outbound Flight and query fault suites preserve
recorded destinations, byte-exact captures, admission rejection diagnostics,
`unknown`/`closed_unknown` outcomes, late cancellation and source attribution
across worker and server replacement with zero replay dispatch and zero polling
courier loops.

### F Cut over public consumers, SDKs and Board reads and remove legacy Station paths

Stage F.1 and F.2 against the private transactional implementation. Publish
the whole replacement in F.3 through one coordinated current-v1 cutover.

- [ ] **F.1 — Exercise one installed non-Document behavior.** Specify shared
   fixtures for declaration identity, activation generation, original claim,
   bounded handler input/output ownership, cancellation and settlement in
   [the binding and port](../../packages/zig/transit-station-bindings/README.md).
   Drive the [transactional runner](../../packages/zig/transit-station/README.md#private-transactional-behavior-composition)
   through [the host](../../apps/transit-station-host/README.md) with one
   installed caller. Extend the [replacement schedule](../../tests/runtime/station/transactional.py)
   to interrupt a turn before and after its decision. Check the exact Table/KV
   state, one journal entry, one reply and the original Queue ACK on commit.
   A proved abort publishes none of these. Fence the old activation, recover
   an uncertain decision before retry, and release the original payload read
   after inspection. Recovery must invoke no handler or external dispatch.
- [ ] **F.2 — Migrate the public Station API, C ABI/port, host and 11 SDKs.**
   Promote the transactional `Station` behavior/call/timer/supervision API as
   the public `transit-station` interface above `transit-data-client` (keeping
   the private fault-injection harness test-only). Update
   `transit-station-bindings` (`station_abi` and port protocol),
   `transit-station-host`, all 11 SDKs in the sibling `spoke-sh/transit-sdks`
   repository (`zig`, `beam`, `c`, `cpp`, `dotnet`, `go`, `java`, `python`,
   `ruby`, `rust`, `ts`), local application
   installation/bootstrap and runnable examples (`station-ledger`, `station-sdk`,
   `station-http`, `station-grpc`, `station-document`, `work-items`, `exchange`,
   `flight`, `state-query`, `counter`) across `local`, `compose` and
   Kubernetes/Substrate `reference` launchers.
   Prepare runtime and SDK changes against the same contract definition, then
   update the exact revision in [`build/sdk-source.json`](../../build/sdk-source.json)
   with installed-consumer evidence. Runtime apps/packages must not import the
   SDK repository. Record the installed package, contract definition, recovery
   fixture and result for each consumer. Keep Document-dependent rows open
   until F.3.
- [ ] **F.2 — Prove read-only inspection.**
   Update `transit-board-api` and `transit-board` to project declared actor
   definitions, activation generations, Queue counts/leases/retries/DLQ, Stream
   consumer lag and transactional turn/effect outcomes through authorized public
   reads without claiming, `ACK`ing or decoding opaque application payloads.
   Revoke access after buffering a page and check that neither the page nor
   terminal counts leak. Verify inspection leaves the Queue and Stream unchanged.
- [ ] **F.3 — Integrate the [M7 handoff](07-document-storage-and-station-decoupling.md#first-delivery-unit).**
   The [protected source component](../handbook/reference/documents.md#protected-source-staging-component)
   still needs installed integration and candidate attachment. Require C4
   signed lifecycle and original recovery, then C5 common cuts, savepoints and
   prepare/decision/finalize faults across Table, Document, Queue ACK and Stream
   append. Integrate C7 callers with F.2 and exercise replacement of the real
   Document behavior. Require all four effects or none and zero handler replay.
- [ ] **F.3 — Activate one replacement and remove legacy owners.**
   Reconcile the [removal inventory](#unit-f-producer-consumer-symbol-contract-and-fixture-removal-inventory)
   against the staged build, including `transit-station-document-worker` and
   every remaining native courier producer and consumer.
   Delete superseded `GenServer`, `Turn`, `Publication*`, `ImmutableIndex`,
   `BlockRecord`, `TableCreation`/`TableWrite`/`TableStatement`/`TableReader`/`TableData`/`TablePages`
   and `station_bindings.TableBridge` (preserving `transit-catalog`'s
   `DirectTableBridge` and M13's separate serving/UI-compiler cutover). Advance
   `Growth.current_definition`, regenerate all schemas/ABIs/signing fixtures via
   `just check contracts`, and verify fail-closed rejection of pre-cutover
   artifacts.

Before activation, attach a symbol/package/contract/fixture inventory to the F
review. Each surviving legacy dependency needs either removal in F, a precise
M7/M13 handoff, or an explicit scope decision; an unexplained survivor blocks
closure. Existing accepted work must remain recoverable with its matching build.
No automatic data reset, reinterpretation or fallback decoder accompanies the
incompatible cutover.

#### Unit F producer, consumer, symbol, contract and fixture removal inventory

Source-verified at E6 closeout across `packages/zig/`, `apps/`, `contracts/`,
`examples/`, `launchers/` and `tests/`:

| Disposition | Packages, apps, symbols, contracts and fixtures | Action and gate owner |
| --- | --- | --- |
| **Delete in `F`** | Legacy [`transit-station`](../../packages/zig/transit-station/README.md) root modules (`GenServer`, `Turn`, `Frame`, `Waiting`, `Registry`, `Supervisor`, `Controller`, `Metadata`, `BlockRecord`, `Publication*`, `ImmutableIndex`, `Query`, `TableData`, `TableCandidate`, `TablePages`, `TableHead`, `TableHistory`, `TableChanges`, `TableReader`, `TableCreation`, `TableWrite`, `TableStatement`, `TableCleanup`, `TableAlter`); `station_bindings.TableBridge`; legacy [`transit-exchange`](../../packages/zig/transit-exchange/README.md) (`Exchange`, `Worker`, `Client`); legacy `GenServer` drivers in [`transit-station-http`](../../packages/zig/transit-station-http/README.md), [`transit-station-grpc`](../../packages/zig/transit-station-grpc/README.md), [`transit-station-flight`](../../packages/zig/transit-station-flight/README.md) and [`transit-source-import`](../../packages/zig/transit-source-import/README.md); legacy `UnifiedBehavior`, `UnifiedUpload`, `UnifiedCapture`, `UnifiedResult`, `UnifiedClient`, `CapturedTablePin` and `RelationalCapture` in [`transit-query`](../../packages/zig/transit-query/README.md); legacy `unified_source`, `unified_requester`, `finite_service` and `courier` roles in [`transit-query-host`](../../apps/transit-query-host/README.md); `Installation.courier`, `Server.courier` and `external.courier` in [`transit-cli`](../../apps/transit-cli/docs/server.md); legacy `watches` mode in `StationServices`; and superseded native-turn contract sections/fixtures in `STATION_V1`, `STATION_EXCHANGE_V1`, `STATION_HTTP_V1`, `STATION_GRPC_V1`, `TABLE_QUERY_V1` and `UNIFIED_QUERY_V1` | Remove in `F`'s coordinated `Growth.current_definition` replacement once M7 `C4`/`C5`/`C7` satisfies the Document prerequisite; verify fail-closed refusal of pre-cutover definitions |
| **Migrate in `F`** | Promote `packages/zig/transit-station/src/transactional/` as public `transit-station`; cut over [`transit-station-bindings`](../../packages/zig/transit-station-bindings/README.md) (`station_abi` + port protocol), [`transit-station-host`](../../apps/transit-station-host/README.md), `transit-grpc-bindings`, [`transit-flight`](../../packages/zig/transit-flight/README.md) and [`transit-flight-gateway`](../../apps/transit-flight-gateway/README.md) (moving from `UnifiedClient`/`UnifiedResult` to `transit_query_direct.retained` + `transit_query_transactional.Command`), all 11 SDKs in `spoke-sh/transit-sdks` + [`build/sdk-source.json`](../../build/sdk-source.json), [`transit-board-api`](../../packages/zig/transit-board-api/README.md) / [`transit-board`](../../apps/transit-board/README.md) read-only projections, `Applications.zig` local installer, standalone `transit-station-http-worker` / `transit-station-grpc-worker` / `transit-query-host` default profiles, and runnable examples (`station-ledger`, `station-http`, `station-grpc`, `work-items`, `exchange`, `flight`, `state-query`, `counter`) across `local`, `compose` and `reference` launchers | Cut over under one new `Growth.current_definition`, regenerate schemas/ABIs/signing fixtures via `just check contracts`, and qualify installed SDK, Board and launcher suites |
| **Joint M7 `C4`/`C5`/`C7` prerequisite** | [`transit-station-document`](../../packages/zig/transit-station-document/README.md), `transit-station-document-worker` (`STATION_DOCUMENT_V1` / `SIX1`), `DirectCatalog` named-resource Document handshake, Document query source adapter in `transit_query_direct.retained` (replacing `unsupported_document_source`), `transit-board-api` Document metadata projection, and `examples/station-document` | Joint integration gate with [M7 `C4`/`C5`/`C7`](07-document-storage-and-station-decoupling.md) (`DocumentPartition` direct lifecycle + common-decision `DirectTransaction` participant) before `F` deletes legacy `Turn` |
| **Explicit M13 handoff** | [`transit-serving`](../../packages/zig/transit-serving/README.md) (`/serving/v1` and `/reactive/v1` Station routes), [`transit-station-app`](../../packages/zig/transit-station-app/README.md) (`transit-app`), `transit-serving-client`, `examples/serving`, `examples/declarative-browser`, and Board hosting consolidation | Owned by [Milestone 13](13-declarative-serving-and-reactive-dataflows.md); optional Station call invocation adopts `C`'s transactional call/reply envelope during `F` without widening M6 into generic serving or UI retirement |
| **Preserve unchanged** | [`transit-catalog`](../../packages/zig/transit-catalog/README.md) (`DirectTableBridge`, `DirectCatalog`, `DirectKV`, `DirectStream`, `DirectQueue`, `DirectTransaction*`), [`transit-data-client`](../../packages/zig/transit-data-client/README.md), [`transit-query-direct`](../../packages/zig/transit-query-direct/README.md), `transit-sql*`, [`transit-storage`](../../packages/zig/transit-storage/README.md), [`transit-http`](../../packages/zig/transit-http/README.md) and [`transit-grpc`](../../packages/zig/transit-grpc/README.md) | Neutral data, query, SQL, storage and transport owners remain free of `Station` imports across and after `F` |

**Exit:** every installed SDK family, runnable example, launcher profile
(`local`, `compose`, `reference` on Substrate) and read-only Board inspection
passes on the replacement runtime; `build/runtime.zig` and package manifests
contain zero unexplained legacy `Turn`/private-Table survivors; and incompatible
definitions reject before execution.

### G Finish single-WAL Table commit composition, TRUNCATE and latency

Coordinate Track 2 with [M3](03-live-storage-and-sql-cutover.md),
[M8](08-gateway-architecture-and-protocol-ingress.md) and
[issue #211](https://github.com/spoke-sh/transit/issues/211).

#### G.1a Prove account-wide routing and recovery

The [joint routing model](../../tests/verification/models/README.md#account-wide-token-routing)
and [selected replay](../history/qualification/verification.md#account-wide-token-routing--2026-12-19)
support a **conditional design for G.1b**. Keep admission under one fenced
local Catalog authority. Give each account an ordered operation ID shared
across Table and Catalog decisions. Record the ID in the owner's durable
decision. Complete index recovery before serving history or accepting a rival.
The installed write path stays unchanged in G.1a.

- [x] **Identify the current boundary.** [`DatabaseRuntime`](../../packages/zig/transit-sql/src/DatabaseRuntime.zig)
  binds the frozen intent, invokes `commit_saved` and settles pending work.
  The first and last decisions use the Catalog WAL. Both
  [`Progress.id()`](../../packages/zig/transit-catalog/src/DirectClientToken.zig)
  and SQL admission use the Catalog receipt's `position.next_lsn`. A Table
  position cannot supply this identity across owners.
- [x] **Exercise split and candidate decisions.** The
  [TLA+ model](../../tests/verification/models/WriteRouting.tla) interleaves
  staging, winner selection, durable publication, lost replies, replacement
  and interrupted rebuild. The controls expose collisions from partition-local
  IDs, lost winners from missing recovery pages and double acceptance if Queue
  admission ignores an outstanding Table claim.
- [x] **Replay the shared schedules.** The
  [driver](../../tests/verification/models/write_lifecycle_model.py) exercises
  the [production owners](../../tests/verification/models/write_lifecycle_state.zig)
  through both admission orders, same-token conflicts, independent accounts,
  refused quota, fencing, late cancellation and revocation. The three candidate
  controls remain model-only. [SQL-WRITE-02](../../tests/verification/invariants.json)
  and [the formal lane](../../tests/runner/suite.json) own the regression.

**Proposed decision and recovery protocol for G.1b**

| Required input | Durable source and check |
| --- | --- |
| Winner and scope | Preserve the [signed key](../../contracts/DIRECT_TABLE_V1.md#durable-client-token-bindings) scoped by Catalog, authenticated principal, account and token. Store the full connection, request fingerprint and frozen intent reference with the decision. Recheck current execution and disclosure rights separately. A route or role change cannot create another winner. |
| Order and lookup | Allocate the next account ID under the same fence for every route, including DDL, Queue, configuration and transaction commands. Recover the high-water mark from the last complete index plus retained decisions. Keep SQL ID, data-operation ID and typed owner position distinct. Migrate both direct receipt readers and [SQL status/history](../../contracts/SQL_SESSION_V1.md#durable-admission-and-recovery) together. |
| Table result | The selected partition's single record must bind the account ID and token to the original data operation, stable object, exact definition and basis, mutation or rejection, terminal outcome and matched/changed counts. Keep immutable dependencies durable before publication. A retry after a later write returns those original counts. |
| Charges and progress | Retain accepted budgets, cancellation and settlement evidence. Derive token, ordered operation, pending and usage indexes together. Charge an operation once, leave a joined terminal write out of pending and preserve every unresolved split operation. Test exhaustion without blocking original recovery. |
| Inventory and retention | Keep a paged inventory of every owner that can hold a receipt, including dropped and renamed objects. Protect the last complete index, per-owner replay positions, newer WAL records and immutable references through [the storage graph](../../packages/zig/transit-catalog/src/DirectStorageGraph.zig). Allow trim only after a replacement checkpoint durably covers them. |

Serialize the last absence check, quota check and ID assignment through the
owner's durable decision and publication to the live index. An uncertain append
blocks new admissions for that account until reconciliation. Resolve only the
original request. An abandoned volatile claim confers no execution right.
On takeover, fence the old writer first. Load the last complete checkpoint,
scan each retained suffix in bounded pages and build a private paged index.
Restart an interrupted build from the complete checkpoint. Check identities,
ordering, duplicate charges and missing evidence before publishing the rebuilt
index. If coverage is uncertain, withhold admission, history and absence claims.
Foreground success must require no second synchronous Catalog decision.

**Gate for extending the receipt.** The finite model assumes complete, durable
owner records and checks an empty starting checkpoint. G.1b must prove a
nonempty checkpoint, retention through DROP and trim, ambiguous append recovery,
bounded restart and actual lock ordering under process loss. If a required
owner can bypass the fence or the Table path needs a second synchronous
decision, stop G.2 and revisit G.1. Preserve all durability barriers.

#### G.1b Commit eligible Table work in one WAL decision

**Local decision.** Use the [G.1a protocol](#g1a-prove-account-wide-routing-and-recovery)
for fully staged, single-partition autocommit `INSERT`, `UPDATE` and `DELETE`
under one fenced local Catalog. The signed direct service accepts the binding
and decides the Table work together through `client_token.commit_table`. This replaces
the foreground sequence of Catalog bind, Table `commit_saved` and Catalog
settlement for eligible writes.

Keep DDL, explicit M5 transactions, configuration and other data kinds on their
own decision paths. All routes must share the same token check, account sequence
and quota accounting. Defer `TRUNCATE` to G.2 and latency qualification to G.3.
The checkpoints below belong to one current-v1 cutover.

The [disk recovery account](../history/qualification/verification.md#table-decision-recovery--2026-12-19)
covers competing owners and process interruption. The [installed schedules](#interrupted-table-wal-append)
exercise append interruption. The [retention checks](#table-receipt-retention)
cover local collection and name reuse. The [capacity checks](#table-token-authorization-and-capacity)
exercise local admission and recovery budgets. The [decision counts](#table-decision-counts)
cover the signed and SQL paths on one local authority.

##### First checkpoint on local disk

- [x] **Specify the receipt and fixtures.** Define the change across the
  [direct](../../contracts/DIRECT_TABLE_V1.md#durable-client-token-bindings),
  [SQL](../../contracts/SQL_SESSION_V1.md#durable-admission-and-recovery) and
  [storage](../../contracts/TRANSIT_STORAGE_V1.md) contracts. Allocate an
  operation ID within the account independently of the data operation and
  typed owner position. Audit every use of `receipt.position.next_lsn`.
  Change history cursors and `Progress.id()` to use the ID. Keep transaction
  coordination, branch cuts and progress revision checks tied to their owners.
  Specify pre-admission refusal, uncertain submission and terminal success or
  rejection separately.
- [x] **Record one decision.** Start with a frozen `INSERT` in
  [TablePartition](../../packages/zig/transit-storage/src/TablePartition.zig).
  Extend [record validation](../../packages/zig/transit-storage/src/TablePartitionRecord.zig)
  and [recovery](../../packages/zig/transit-storage/src/TableRecovery.zig)
  with the G.1a receipt fields. Keep storage independent of SQL and Catalog
  implementation types. Validate the immutable intent, claim its data identity,
  fit the encoded record within existing limits and prepare all required pages
  before the guarded `TWAL1` append. Preserve first-publication barriers. A
  staged object or an identity claim alone cannot establish token acceptance.
- [x] **Make both owners searchable.** Replace the Catalog-only log offset in
  [DirectCatalogStore](../../packages/zig/transit-catalog/src/DirectCatalogStore.zig)
  with a typed receipt locator. Recover the account sequence, tokens, ordered
  operations, pending work and usage from paged checkpoint data and subsequent
  Catalog and Table decisions. Persist the covered position of each owner
  with the checkpoint. A later Catalog update must account for each Table
  decision exactly once. Keep the previous checkpoint and all
  uncovered decisions reachable through
  [DirectStorageGraph](../../packages/zig/transit-catalog/src/DirectStorageGraph.zig)
  until the replacement is durable. Traverse stable owner identities even
  after rename or DROP.
- [x] **[Serialize admission across routes](#table-token-authorization-and-capacity).** Reuse
  [LocalTableHost](../../apps/transit-node/LocalTableHost.zig)'s exclusive
  directory lock for the combined action and every competing Catalog bind.
  Acquire it after staging and before selecting a resident. Recheck the
  winner, current rights, writer epoch, Catalog quota and account budgets
  before assigning the ID. Hold the fence through append and publication
  of a shared index generation to control and data residents, even when the
  Catalog `root.next_lsn` stays unchanged. Release it before sending the
  response. On ambiguous append or failed publication, block competing
  admission and absence claims until reconciliation. Withhold Catalog
  readiness if the affected scope or total charge is unknown.
- [x] **Account for terminal decisions.** Update
  [DirectClientToken](../../packages/zig/transit-catalog/src/DirectClientToken.zig)
  so a terminal receipt retains its operation and byte charges without a
  pending entry. Preserve reservations, cancellation and settlement for
  existing split work. Reject ID exhaustion before append.
- [x] **Verify the fence on the installed path.** Run the
  [competing admissions](#installed-token-contention) from a nonempty disk
  checkpoint. Require one winner, one charge and no extra synchronous Catalog
  decision for a Table winner.

##### Complete the shared path and cut over

- [x] **Cover all eligible outcomes.** Extend the same decision to `UPDATE`,
  `DELETE`, zero matches, unchanged rows and durable statement rejection.
  Return the saved counts or rejection reason on retry, including after a
  later change to the same key. Refuse invalid or unauthorized submissions
  before acceptance.
- [x] **Route direct and SQL callers.** Connect the signed
  [protocol](../../packages/zig/transit-catalog/src/DirectTableProtocol.zig),
  dispatch, response and client to the fenced owner. In
  [DatabaseRuntime](../../packages/zig/transit-sql/src/DatabaseRuntime.zig),
  dispatch eligible work after staging without a separate Catalog bind.
  If a prior binding won, use only its original intent and state. Return the
  recorded terminal result from prepared and ordinary submissions. Resolve
  uncertainty by the original token and fingerprint even when no ID reached
  the caller. Never retry via a different route, recompile accepted work or
  let a background scan repeat a terminal decision.
- [ ] **[Qualify one definition](#matching-definition-qualification).** Verify the definition, generated schemas,
  bindings and signing fixtures from [Transit #501](https://github.com/spoke-sh/transit/pull/501)
  and [transit-sdks #5](https://github.com/spoke-sh/transit-sdks/pull/5).
  Reject missing or foreign definitions before execution. Run
  [G.1b acceptance](#g1b-acceptance) against that build and affected SDK checks
  separately in `transit-sdks`. Document matching-build recovery for accepted
  work, update the public write and recovery guides and record executed
  evidence before release.

##### Installed token contention

The [reviewed plan](https://github.com/spoke-sh/transit/blob/f9e7d72639fbae81c00a78843417a0fc0e7897a8/docs/roadmap/06-streams-queues-and-durable-runtime.md#installed-token-contention)
extends the [disk replay](../history/qualification/verification.md#table-decision-recovery--2026-12-19)
and [installed SQL reply fault](../../tests/interfaces/installation/server_direct_faults.py)
with two signed, different requests competing for one account token.

- [x] Stage both requests, observe the rival at the held directory lock and
  withhold the first successful reply in both Table/Queue orders and both
  orders of two Tables at equal positions.
- [x] Recover the original receipt by token and ID after process loss.
  Compare the rows, old snapshots, Queue offsets, pending work, account
  charges and every page of history with the saved inputs.
- [x] Register the [installed schedules](../../tests/storage/tables/token_contention.py)
  under [SQL-WRITE-02](../../tests/verification/invariants.json). Check the
  observed events and on-disk WAL separately. The
  [local evidence](../history/qualification/verification.md#installed-account-token-contention--2026-12-19)
  covers a contested insert. Keep the other terminal outcomes and the
  remaining [G.1b checks](#g1b-acceptance) open.

##### Interrupted Table WAL append

The [reviewed plan](https://github.com/spoke-sh/transit/blob/410fead4219a6c0a62771d4bb9f311ce1c0049a7/docs/roadmap/06-streams-queues-and-durable-runtime.md#interrupted-table-wal-append)
extends [installed contention](#installed-token-contention) into the write
itself. The [local evidence](../history/qualification/verification.md#interrupted-table-wal-append--2026-12-19)
covers eight fresh installations and a separate SQL reply-loss run.

- [x] Interrupt an insert before and during the frame write, at the segment
  and metadata barriers, and before index publication. Kill a replacement
  during token reconstruction. Check the WAL before reopening and compare
  recovered receipts, charges, rows, snapshots and history.
- [x] Refuse lookup, history and competing admission on the uncertain owner.
  Fail recovery sync and reject corrupt or truncated acknowledged history
  before readiness. Verify recovery with the original files.
- [x] Register the [disk driver](../../tests/storage/tables/append_interruption.py)
  under [SQL-WRITE-02](../../tests/verification/invariants.json). Correlate
  each lost SQL reply with the exact operation and token. Confirm the
  original DELETE retry preserves a reinserted row.

The process-loss result is limited to one local node. The next
[retention check](#table-receipt-retention) covers collection separately.

##### Table receipt retention

The [reviewed plan](https://github.com/spoke-sh/transit/blob/7e28e36b1f5e71437e0a909f9f7fdaecf6d9bd5c/docs/roadmap/06-streams-queues-and-durable-runtime.md#table-receipt-retention)
extends [#504](https://github.com/spoke-sh/transit/pull/504) through
physical collection and retirement. The [local evidence](../history/qualification/verification.md#table-receipt-retention--2026-12-19)
distinguishes controlled-clock page checks from installed service recovery.

- [x] Compare the [four client directories](../../packages/zig/transit-catalog/src/direct_storage_graph_test.zig)
  required by the current Table, checkpoint and replay. Prove that
  [physical collection](../../tests/storage/local/direct_collection.zig)
  reclaims an orphan while preserving those pages until replacement.
- [x] Recover the lost insert after a later Catalog bind, archive, checkpoint
  replacement, trim, collection, rename, DROP and name reuse. In the
  [signed schedule](../../tests/storage/tables/token_retention.py) verify
  the retired owner, pinned reads, replacement row and original retry
  before and after exceeding the host's recovery slots.
- [x] Block readiness on independently damaged pages and an incomplete
  acknowledged suffix. Check lookup, history and admission refusal in
  the [Catalog fixture](../../packages/zig/transit-catalog/src/direct_catalog_test.zig).
  Restore the original files and recover the same winner. Register the
  schedule under [SQL-WRITE-02](../../tests/verification/invariants.json).

##### Table token authorization and capacity

The [reviewed plan](https://github.com/spoke-sh/transit/blob/4717c5107c1d5e5769f91fae57bc126e2e6c67af/docs/roadmap/06-streams-queues-and-durable-runtime.md#table-token-authorization-and-capacity)
extends [#505](https://github.com/spoke-sh/transit/pull/505). The
[local evidence](../history/qualification/verification.md#table-token-authorization-and-capacity--2026-12-20)
covers one fenced Catalog and the signed [token contract](../../contracts/DIRECT_TABLE_V1.md#durable-client-token-bindings).

- [x] Compare the winner and charges in two ordinary residents and a warmed
  control resident after the Table generation changes at a fixed Catalog
  position. Revoke CONNECT and the original Table right separately before
  execution and after buffering. Restore access and recover one original
  write through the [signed caller](../../tests/catalog/tables/direct_token_contention.zig).
- [x] Race distinct accounts for the last Catalog slot in both Table and
  Queue orders. Verify exact retries, conflicts and isolated operations,
  byte and pending limits. Preserve transaction reservations through
  restart and terminal cancellation refusal. Release them once on settlement.
- [x] Measure cold recovery and resident reconciliation with one and 67
  contributing partitions. Refuse startup when recovery cannot allocate.
  Recover the same files and finish reserved transaction inspection under
  ordinary pressure. Register the [installed schedules](../../tests/storage/tables/token_capacity.py)
  and negative controls under [SQL-WRITE-02](../../tests/verification/invariants.json).

##### Table decision counts

The [reviewed plan](https://github.com/spoke-sh/transit/blob/c904b59944798d85bac599199d7eb0c796a57f60/docs/roadmap/06-streams-queues-and-durable-runtime.md#table-decision-counts)
after [#507](https://github.com/spoke-sh/transit/pull/507) asks whether a
caller can recover the same result after losing a reply and changing the key.
The [local evidence](../history/qualification/verification.md#table-decision-counts--2026-12-20)
covers 11 decisions per installation under synchronous durability.

- [x] **Count the records.** Reconcile attempts and returns with every
  [decoded frame](../../tests/storage/local/table_decisions.zig) in the
  stopped Catalog and Table logs. Distinguish a saved rejection from a
  checkpoint and report file syncs and immutable puts by phase.
- [x] **Check the original outcome.** The [disk cases](../../packages/zig/transit-storage/src/table_statement_test.zig)
  and [signed schedule](../../tests/storage/tables/token_decisions.py) cover
  mixed, unchanged, missing and duplicate keys. The signed caller also
  checks a pinned snapshot, current rows, account usage, history and
  conflicts after reopening.
- [x] **Observe recovery.** The [SQL sessions](../../tests/interfaces/sql_sessions/decisions.py)
  lose every combined reply on separate ordinary and parameterized runs.
  Preparation verifies the types. Tokenized writes carry the original SQL
  text. A separate proxy observes the replacement gateway scan and settle a
  pending CREATE in the same account. Neither recovery nor retry adds a
  decision for any of the 11 terminal tokens.

These checks cover [decision count](#g1b-acceptance) on local disk.
Matching-definition qualification still gates G.1b.

##### Matching definition qualification

The [reviewed plan](https://github.com/spoke-sh/transit/blob/8e8ef530fb75af59a1ce556a5588739b71410e1f/docs/roadmap/06-streams-queues-and-durable-runtime.md#matching-definition-qualification)
followed [#509](https://github.com/spoke-sh/transit/pull/509).
[Transit `cc8817bcc`](https://github.com/spoke-sh/transit/commit/cc8817bccb5831254f79da4b1a797e35dbb060d0)
and the [SDK lock at `0df844c0`](https://github.com/spoke-sh/transit-sdks/blob/0df844c01267c3b785a6f8e8a07ab8cc1c403b7d/flake.lock)
select one Transit source and the existing v1 definition.
The [recorded runs](../history/qualification/verification.md#table-recovery-with-a-matching-definition--2026-12-20)
include the signed [combined INSERT](../../packages/zig/transit-catalog/src/fixtures/direct-commit-table-v1.json),
the [split binding](../../packages/zig/transit-catalog/src/fixtures/direct-client-token-v1.json),
incompatible inputs, refusal to open damaged copies and recovery with the
matching build. All three installed callers recovered the same 11 outcomes
per installation. The [caller guide](../handbook/reference/callers.md#recovering-a-table-write)
explains how to recover after a lost reply.

- [x] **1. Verify the signed decision.** Extend the [independent generator](../../tests/catalog/tables/direct_table_contract.py)
  with a fully staged single-partition `INSERT` and its `client_token.commit_table`
  request. Keep the split binding as a control. In the [Catalog tests](../../packages/zig/transit-catalog/src/DirectClientToken.zig)
  verify the signature, key, fingerprint and saved intent. Exercise committed
  and `duplicate_key` receipts. Choose distinct account operation ID, data
  operation and owner position. Reject omitted required fields, altered
  signed content and inconsistent receipt positions. Check generated output
  with `just contract::direct-table-check` and `just check contracts`.
- [x] **2. Prove refusal and recovery together.** Extend the [signed schedule](../../tests/storage/tables/token_decisions.py)
  and [native SQL cases](../../tests/interfaces/sql_sessions/decisions.py).
  Independently omit the definition and supply the retired definition at
  the request, saved binding and token key boundaries where each is required.
  Test fresh admission and recovery of an existing token separately.
  Use otherwise valid inputs and check the actual refusal at each boundary.
  A malformed signature alone cannot establish definition rejection.
  Require no new receipt, charge, row change or decision. After a lost reply,
  deny disclosure under revoked rights, restore access and recover by the
  original token and ID after restart. Preserve intervening writes and the
  original counts or rejection. Extend the [disk refusal tests](../../packages/zig/transit-storage/src/disk_wal_test.zig)
  to isolated copies of accepted Table history. Check directory, partition and
  frame mismatches independently. Withhold readiness and preserve history,
  then recover the untouched installation with its matching build.
- [x] **3. Freeze the Transit candidate.** Commit the tests and any required
  fixes. Record the clean full revision, base version, [current definition](../../packages/zig/transit-protocol/src/Growth.zig),
  schema and fixture digests, build profiles and binary hashes. Keep the
  current v1 definition for compatible changes. If an incompatible change
  proves necessary, stop qualification and follow the [cutover policy](../handbook/reference/versioning.md)
  before selecting another candidate. Never rewrite accepted history.
- [x] **4. Pin and verify the SDK consumer.** In a separate `transit-sdks` PR,
  update `flake.nix` and `flake.lock` together to that exact commit. From a
  fresh checkout run `just prepare` without `SDK_TRANSIT_REVISION`. Verify the
  prepared source, version and generated binding resources against Transit.
  Compare both copies of `sdk-operations-v1.json` and exercise native
  preparation, export, import and rejection of incompatible saved operations.
  Run `just ci::checks` and all four [installed SDK lanes](https://github.com/spoke-sh/transit-sdks/blob/bc0a03aafa07a3646dd16d9f0a48b11f9302a798/tasks/ci.just)
  with their normal native artifacts. Report the actual SDK surfaces tested.
  Transit owns the signed direct and SQL proofs. Each repository keeps its
  own CI, nightly and release inputs.
  The pin, binding checks, [raw client vectors](https://github.com/spoke-sh/transit-sdks/blob/0df844c01267c3b785a6f8e8a07ab8cc1c403b7d/tests/sdk/client_abi_growing.py)
  and [four installed lanes](../history/qualification/verification.md#installed-sdk-checks-for-table-recovery--2026-12-20)
  passed on the SDK tree merged in [#6](https://github.com/spoke-sh/transit-sdks/pull/6).
- [ ] **5. Pass the full local acceptance matrix.** Run the [G.1a and G.1b checks](#validation-required-for-review-and-implementation)
  on the frozen Transit source, including the clean `formal`, `core`,
  `storage-query` and `interfaces-sql` lanes. Reproduce all five
  [acceptance groups](#g1b-acceptance) with observed faults, exact history,
  charges, row and WAL counts. Include all 11 outcomes on each of the three
  installed decision runs. Keep provider calls and latency separate.
  A changed candidate or SDK pin requires new evidence for the affected pair.
  The [hosted jobs](../history/qualification/verification.md#installed-table-recovery-on-the-pr-test-merge--2026-12-20)
  covered all 22 installed records on the PR test merge. On the exact pin,
  [local formal and core](../history/qualification/verification.md#local-table-recovery-qualification--2026-12-20)
  passed. Storage, SQL and the console gate stayed open on `cc8817bcc`.
  For [`5b30b916a` and its SDK lock](#sdk-handoff-after-storage-qualification),
  all four clean lanes passed. The [console gate](../history/qualification/verification.md#console-qualification-on-the-sdk-pin--2026-12-30)
  failed on fresh startup and statement latency.
- [x] **6. Record the decision.** The [SDK pin review](#acceptance-on-the-sdk-pin)
  keeps both recovery items open. [Tables](../handbook/reference/tables.md) explains
  how to distinguish a split binding from a terminal Table receipt.
  [Caller recovery](../handbook/reference/callers.md#recovering-a-table-write)
  covers what to save before submission, how to inspect an uncertain write with
  current rights and when to resume with the original build. Record both
  revisions, the lock, artifact identities, commands, failures and scope in
  [qualification history](../history/qualification/verification.md). Link the
  SDK evidence. Close G.1b and [account-wide decision recovery](#completion-evidence)
  only when the pair passes. A missing, skipped or failed check leaves them open.

##### Local qualification of Table recovery

For reproductions of the original [steps 5 and 6](#matching-definition-qualification),
keep Transit `cc8817bcc` and
[SDK `0df844c0`](https://github.com/spoke-sh/transit-sdks/blob/0df844c01267c3b785a6f8e8a07ab8cc1c403b7d/flake.lock)
fixed. The [local record](../history/qualification/verification.md#local-table-recovery-qualification--2026-12-20)
covers `formal` and `core`. The [four installed SDK lanes](../history/qualification/verification.md#installed-sdk-checks-for-table-recovery--2026-12-20)
cover the matching consumer tree. Use the [hosted run](../history/qualification/verification.md#installed-table-recovery-on-the-pr-test-merge--2026-12-20)
as a comparison only. It ran on a different commit. Preserve the gaps below
on that pair. The [new candidate](#table-recovery-on-the-merged-settings-build)
requires its own complete matrix.

- [x] **Build an independent check for saved runs.** The [read-only verifier](../../tests/storage/README.md#verify-saved-table-recovery-runs)
  checks preparation, artifact hashes, source, lock and task order against
  the pin. It matches each [expected case](#local-table-recovery-acceptance)
  by profile and schedule. [Fast controls](../../tests/storage/tables/test_recovery_runs.py)
  cover conflicting identities, incomplete or damaged logs, duplicate and
  missing schedules, changed counts and extra retry appends. A failed lane
  can report completed Table cases but cannot pass.
- [ ] **Complete storage and query execution.** Run
  `nix develop --command just ci clean --lane storage-query` from a clean
  checkout of the pin. Keep a persistent work root and an idle proof disk.
  The [repeat](../history/qualification/verification.md#pinned-table-recovery-runs--2026-12-21)
  passed Growing Station and the 20 direct records, then timed out again in
  [Query scenario 4](../../tests/query/execution/query_transactional.py).
  The isolated trace reached all three terminal observations and verified
  the self-join pin, replies, rows and both revocation checks. Compare
  enqueue and terminal timings for [jobs 401–403](../../tests/query/execution/query_transactional.zig)
  on an idle disk. Keep the original deadlines and require the full lane to finish.
- [ ] **Complete SQL sessions and transactions.** Run
  `nix develop --command just ci clean --lane interfaces-sql` separately.
  [Isolated sessions and transactions](../history/qualification/verification.md#pinned-table-recovery-runs--2026-12-21)
  passed. In the clean run native assistance returned the setting, then
  [interactive SET completion](../../tests/interfaces/sql_sessions/native.py)
  reported unavailable. Follow the [settings completion plan](#settings-completion-in-the-installed-sql-session)
  before repeating the full lane.
  The earlier [MySQL transaction start](../../tests/interfaces/sql_sessions/transactions.py)
  remains unresolved without its original installation.
  For a lost start reply, preserve the [private installation and binaries](../../tests/interfaces/sql_wire/gateway.py).
  Correlate the outer account token and operation ID with the frozen
  [child BEGIN](../../contracts/DIRECT_TABLE_V1.md#durable-transaction-caller-commands).
  If the WAL requires recovery, stop the writers, preserve the files and
  [reopen with the matching build](../../contracts/TRANSIT_STORAGE_V1.md#local-wal-persistence)
  before trusting the frontier. Under current rights compare native status
  with the original cut or typed refusal. Status cannot advance or attach
  work. Resume only the original accepted call and explicitly settle an open
  test transaction through its [recovered handle](../../contracts/SQL_SESSION_V1.md#table-transactions-and-recovery).
  Verify cleanup and release of its reservation. If the original identity
  is unavailable, leave that attempt unresolved. The [fresh diagnostic](../history/qualification/verification.md#pinned-table-recovery-runs--2026-12-21)
  matched the signed bind to the child BEGIN on a separate installation.
  Never issue a fresh BEGIN to test the old one's fate.
- [ ] **Run the console gate alone.** After the lanes finish, run
  `nix develop .#ci-experience --command just test console-latency-gate`
  on the pin without competing builds, faults or benchmarks. Preserve the
  budget digest, startup transcript, five statement transcripts and report.
  The [repeat](../history/qualification/verification.md#pinned-table-recovery-runs--2026-12-21)
  passed the memory growth budget but still missed two startup, nine
  statement class and 33 individual statement budgets.
  Keep synchronous durability and all budgets fixed. G.3 owns the separate
  matched latency experiment.

For a recurring failure, capture the first divergent observation and add
a regression test with the owning fixture. Keep diagnostic changes off the
pinned checkout. Preserve the failed result. A fix to the tested build
requires a new matching source pair and fresh affected evidence under the
[qualification procedure](#matching-definition-qualification). A G.2 run
cannot fill a gap in G.1b.

##### Settings completion in the installed SQL session

In the [failed run](../history/qualification/verification.md#pinned-table-recovery-runs--2026-12-21),
a separate native request returned `query.statement_timeout` in 838.875 ms.
The later terminal edit reported unavailable. A unique remote suggestion
requires both acquisition and fresh validation in
[EditorState](../../apps/transit-cli/EditorState.zig). Each [request](../../apps/transit-cli/AssistanceRequest.zig)
has the smaller of one second and the connection timeout. The terminal
test's ten-second observation window cannot extend either request.

- [x] **1. Locate the cost and the failure.** On the
  [merged control](../history/qualification/verification.md#installed-settings-completion-timing--2026-12-21)
  the first request timed out before validation. [Settings assistance](../../packages/zig/transit-query/src/SettingsAssistance.zig)
  read 17 pages. Both native checks on every page observed an unchanged
  position. Saving the checkpoint 34 times took 1,064 ms in total.
- [x] **2. Avoid redundant saves on settings reads.** The
  [configuration owner](../../apps/transit-cli/server/Configuration.zig)
  keeps one confirmed checkpoint under its mutex. It still checks current
  rights before work and before disclosure and persists every advance.
  Replacement requires fresh confirmation, even on the same boot.
  The [comparison](../history/qualification/verification.md#installed-settings-completion-timing--2026-12-21)
  observed 68 guard checks across acquisition and validation, zero unchanged
  saves and a completed edit. The wire and stored definitions are unchanged.
- [ ] **3. Prove the edit and the durable boundary.** Add the
  [negative controls](#settings-completion-acceptance) alongside the
  terminal and configuration fixtures. Test a stable position and an
  advance between the two guards independently. Compare the control and
  candidate with identical inputs, host placement and budgets. Repeat
  the uninstrumented installed task from a clean build. Keep every failure
  and record the exact source, binaries and observations in
  [qualification history](../history/qualification/verification.md).
- [ ] **4. Qualify the changed build.** The fix changes the runtime, so
  [start a new qualification](#table-recovery-on-the-merged-settings-build).
  Repeat the affected evidence with a matching SDK lock before closure.

##### Table recovery on the merged settings build

The [frozen candidate](https://github.com/spoke-sh/transit/commit/7ba7b89415272dd81f3b55e43b773d5e17735696)
contains the reset schedules and the settings fix. The
[SDK lock at review](https://github.com/spoke-sh/transit-sdks/blob/ac87b2a2047081454de0cd865a1c733d6828f804/flake.lock)
selects `3aa8d583c`. A shared v1 definition alone cannot qualify that pair.

- [x] **1. Bind the review to the tested source.** Extend the
  [offline verifier](../../tests/storage/tables/recovery_runs.py) with an
  explicit selection for this immutable commit and its
  [definition](https://github.com/spoke-sh/transit/blob/7ba7b89415272dd81f3b55e43b773d5e17735696/packages/zig/transit-protocol/src/Growth.zig)
  (`c91aa27a…`). Read its lane inventory and flake lock from Git. Keep
  the original invocation fixed to `cc8817bcc` and its 22 records. Never
  infer the expected revision or definition from a submitted log. Share
  preparation, task order, exit status, digest and completeness checks.
- [x] **2. Match the installed schedules.** Check the
  [31 expected records](#merged-build-acceptance) by task, profile and
  case. Key [WAL interruptions](../../tests/storage/tables/append_interruption.py)
  by action and point. Check the [retained receipt](../../tests/storage/tables/token_retention.py)
  across the reset. Explicitly collect [`installed_table_truncate`](../../tests/interfaces/sql_sessions/truncate.py),
  which the existing `installed-` filter skips. Check each recorded binary
  by role and compare the shared node and gateway with both SQL decision
  runs. Report G.1b and G.2 observations separately, including the verifier's
  own revision.
- [x] **3. Exercise rejection paths.** Extend the
  [fast controls](../../tests/storage/tables/test_recovery_runs.py) and
  [capture guide](../../tests/storage/README.md#verify-saved-table-recovery-runs).
  Test both complete inventories. Mutate one field at a time and swap
  records while keeping totals constant. Run the controls through
  `tests/runner/launch.py` and the [baseline gates](#validation-required-for-review-and-implementation).
- [x] **4. Capture and review the candidate.** The [two reports](../history/qualification/verification.md#merged-settings-build-and-table-recovery--2026-12-23)
  pair each storage attempt with the complete SQL run on `7ba7b8941`.
  Both rejected the incomplete storage lane. Query scenario 4 passed twice.
  The host was shared during parts of the runs. Keep an idle disk for the
  repeat and exclude diagnostic runs from qualification.
- [x] **5. Decide the SDK handoff.** Keep the existing pin after the
  incomplete runs on `7ba7b8941`. The [later storage runs](#storage-lane-timeouts)
  identified a different source for the [SDK handoff](#sdk-handoff-after-storage-qualification).
  G.2 retains its own caller and recovery gates.

##### Storage lane timeouts

The [plan after #522](https://github.com/spoke-sh/transit/blob/3fa9b38917a53de34eaa42c8a6ac582be9fb89c6/docs/roadmap/06-streams-queues-and-durable-runtime.md#storage-lane-timeouts)
required complete Station and Exchange schedules before recommending
a source to the SDKs. The [review](../history/qualification/verification.md#table-recovery-and-complete-storage-schedules--2026-12-25)
keeps the two tested revisions and the diagnostic builds separate.

- [x] **1. Verify full task coverage.** The [saved-run verifier](../../tests/storage/tables/recovery_runs.py)
  checks the [Station and Exchange schedules](#storage-repeat-acceptance)
  in their own complete task logs. A [Station subset](../../tests/runtime/README.md#private-transactional-station)
  can exit zero and still fail verification. The [fast controls](../../tests/storage/tables/test_recovery_runs.py)
  cover both reset builds and the original `cc8817bcc` invocation.
- [x] **2. Repeat the unmodified candidate.** Verify the earlier SQL
  digests and review each storage attempt on `7ba7b8941` separately.
  Two further clean attempts stopped at Query scenario 4. Neither
  established the original job outcome. This source remains unqualified.
- [x] **3. Investigate the first failing task.** Compare fresh
  installations, retained binaries and timed diagnostics. Query bypassed
  [disk admission](../../tests/runner/README.md#concurrent-local-disk-proofs)
  and Exchange and Station used shared access. Reserve the disk before
  starting each driver and [test waiting and release](../../tests/runner/test_launch.py).
  Preserve the fixture deadlines and internal concurrency. Use the
  [diagnostic schedule](#storage-timeout-diagnostics) if the original
  failure recurs. The cause of each earlier timeout remains uncertain.
- [x] **4. Decide the handoff.** Freeze [`5b30b916a`](https://github.com/spoke-sh/transit/commit/5b30b916a6a0466658e66dd11ecc94e404c2a212)
  after the launcher change and run both full lanes again. Use the
  [explicit revision](../../tests/storage/README.md#verify-saved-table-recovery-runs)
  for every comparison. The verifier accepted only the complete pair.
  Nominate that exact revision for the SDKs.

###### Storage timeout diagnostics

**Station.** Compare `just test::station-transaction` with the
[driver](../../tests/runtime/station/transactional.py) restricted to
`TRANSIT_STATION_TRANSACTION_CASES=timers_pool` on the same binaries.
Time provisioning and restart separately from the 180-second caller budget.
In the [timer and pool caller](../../tests/runtime/station/transactional.zig)
mark the observer crash after enqueue, lease expiry and redelivery, both
reply races, obsolete and mismatched tickets, the two KV batches, four
occupied slots, eight completed turns and shutdown.

**Exchange.** Compare `just test::exchange-storage` with the
[installed driver](../../tests/storage/tables/direct_table_service.py)
in `exchange-lifecycle-gc` mode. In [lifecycle setup](../../tests/catalog/exchange_lifecycle.zig)
mark declaration, staged append, hold, seal, release, retirement and
retained reader preparation. Correlate each [client attempt](../../packages/zig/transit-client/src/root.zig)
with proxy and authority observations. Distinguish the 5,000 ms default
request budget from the [600-second setup limit](../../tests/storage/exchange_capture.py)
and subsequent collection deadline.

For an uncertain mutation, preserve the exact saved operation and consult
its owner under current rights. A broken pipe or elapsed timer cannot settle
the operation. Leave the outcome unknown if the original identity or
authoritative result is missing. Never issue a fresh write to infer it.

##### SDK handoff after storage qualification

The [plan after #526](https://github.com/spoke-sh/transit/blob/cf891290e93c490b71aa8add30dcd95d73eb81b9/docs/roadmap/06-streams-queues-and-durable-runtime.md#sdk-handoff-after-storage-qualification)
selected the commit that passed both recovery lanes. [SDK #8](https://github.com/spoke-sh/transit-sdks/pull/8)
moved the [previous pin](https://github.com/spoke-sh/transit-sdks/pull/7) from
`3aa8d583c` to `5b30b916a`. Both use version `0.0.1` and the same v1
definition.

- [x] **Pin the consumer build.** The [SDK change](https://github.com/spoke-sh/transit-sdks/commit/4046fd7e6d4761a3153cd77d4af20b911210ad9f)
  updated only `flake.nix` and `flake.lock`. Transit's [SDK source selection](../../tasks/README.md#sdk-source-boundary)
  for tooling and handbook sources stayed unchanged.
- [x] **Verify preparation and generated resources.** A fresh checkout
  prepared the exact clean upstream without an override. The contracts,
  language resources, Node validators and signed fixtures passed.
- [x] **Exercise the installed packages.** The [installed lanes](#sdk-pair-acceptance)
  passed with verified client and authority bundles. Both client profiles
  preserved signed operations and rejected incompatible definitions.
- [x] **Record the decision.** The [qualification record](../history/qualification/verification.md#installed-sdks-on-the-storage-recovery-build--2026-12-29)
  ties the PR checks to the merged SDK tree. Repeat affected checks if
  either source changes. [G.1b](#matching-definition-qualification) and
  G.2 retain their independent Transit checks.

##### Transit checks on the SDK pin

The [review plan](https://github.com/spoke-sh/transit/blob/e2b839ef3473ffc3157bd67b814842e70c7521df/docs/roadmap/06-streams-queues-and-durable-runtime.md#transit-checks-on-the-sdk-pin)
applied [steps 5 and 6](#matching-definition-qualification) to
[Transit `5b30b916a`](https://github.com/spoke-sh/transit/commit/5b30b916a6a0466658e66dd11ecc94e404c2a212)
and [SDK `0f509bf2`](https://github.com/spoke-sh/transit-sdks/blob/0f509bf29f1a9c1d0b4dd7d54720ad347515caaa/flake.lock).
Execution used clean detached checkouts of that Transit revision.
[Changes since the pin](https://github.com/spoke-sh/transit/compare/5b30b916a6a0466658e66dd11ecc94e404c2a212...32dd8dd16fbab02488265d2198badb8e87406a33)
affect the server, WAL and console driver. Keep their results separate.

- [x] **Confirm the inputs.** Both commits, the version, definition and
  lock digests matched the [installed SDK record](../history/qualification/verification.md#installed-sdks-on-the-storage-recovery-build--2026-12-29).
  The [saved-run verifier](../../tests/storage/README.md#verify-saved-table-recovery-runs)
  matched storage attempt I and its SQL run. Only the verifier identity
  differed from the original report.
- [x] **Check the signed operations.** The [generator and Catalog tests](../history/qualification/verification.md#signed-table-recovery-on-the-sdk-pin--2026-12-29)
  reproduced the schema and both signed fixtures and checked terminal
  receipts against the original binding.
- [x] **Run the clean lanes.** Independent [complete runs](../history/qualification/verification.md#core-and-installed-sql-on-the-sdk-pin--2026-12-30)
  passed 15/15 `formal` and 30/30 `core` tasks. The verifier checked each
  retained run against the [pinned inventory](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/runner/suite.json).
- [x] **Measure the installed console.** The [isolated measurement](../history/qualification/verification.md#console-qualification-on-the-sdk-pin--2026-12-30)
  completed. Both the gate and its reassessment failed 46 comparisons.
- [x] **Reconcile the SQL checks and report.** The [SQL interface checks](../../tasks/README.md#sql-interface-validation)
  passed in `core`, the saved `interfaces-sql` lane and a separate
  `server-sql-types` run outside the measurement window. The executable
  matched the one in the [qualification decision](#acceptance-on-the-sdk-pin).

##### Console failures on the SDK pin

Fresh readiness [missed its limit by 5,186.695 ms](../history/qualification/verification.md#console-qualification-on-the-sdk-pin--2026-12-30).
Both restart medians passed. The [paired comparison](../history/qualification/verification.md#fresh-provisioning-on-the-sdk-pin--2026-12-30)
attributes about 75% of fresh provisioning to command submissions. Each
submission span includes the wait for the node to respond.

- [x] **Account for work within each phase.** The [offline reader](../../tests/performance/console/startup_review.py)
  joins work to phases and attempts, reconciles exclusive time and
  preserves failed attempts. Info runs leave operation detail unknown.
- [x] **Repeat the installed comparison.** The [collector](../../tests/performance/README.md#compare-fresh-provisioning-with-retained-starts)
  ran the original pinned driver and executable. Preserve the first
  collection with competing workloads separately from the three pairs
  in the quiet window.
- [x] **Select the next measurement.** The 53 submissions took
  5,034–5,041 ms per fresh debug launch. All 141 provisioning journal
  checkpoints together took 1,483–1,524 ms. The first of two consecutive
  checkpoints after each authorization publication accounted for only
  168–175 ms in total per launch. Defer changes to that recovery boundary.

##### Time the provisioning command path

**G.1b question.** How much of the five seconds goes to waiting for
admission, preparing catalog changes and conditionally appending the
native record? The [supervisor](../../apps/transit-cli/server/Server.zig)
starts an owned node and submits over loopback HTTP, even with one
executable. In [`NativeServer`](../../apps/transit-node/NativeServer.zig),
`Context.handle` acquires a lane before starting the request span.
The existing work timer covers several steps. Neither observation alone
can answer the question.

Implement in commit order on the [merge of #529](https://github.com/spoke-sh/transit/tree/dfcafdd16b1ed53b6237377ae791c5181aa86096).
Limit this slice to the default local installation and commands issued
inside `provisioning`. Keep the SQL setup, Board provisioning and
maintenance observations separate. Leave batching, journal order,
durability, deadlines, grants, budgets and the SDK pin unchanged.

- [ ] **1. Define the accounting and tests.** Extend the
  [offline review](../../tests/performance/console/startup_review.py)
  and [controls](../../tests/performance/console/console_latency_test.py)
  with a private diagnostic record. Join launch, supervisor attempt,
  phase, submission span, HTTP attempt and ordered node attempts.
  Preserve the existing 2,048 startup records and 16-level nesting
  limits. Give the additional records explicit count and byte bounds.
  Report calls, outcomes, elapsed nanoseconds and unexplained time for
  `native_submit`, `authorization_begin`, `authorization_advance` and
  `authorization_publish`. Include `authorization_abandon` if it occurs.
  Reconcile with the actual submission spans in each capture. Explain
  any change from the earlier 53 calls before comparing costs.
- [ ] **2. Connect the supervisor to the HTTP handler.** In a diagnostic
  build only, scope the [client's parent context](../../packages/zig/transit-client/src/root.zig)
  to the [startup work span](../../apps/transit-cli/server/Startup.zig)
  for the submission inside [`Installation.flush`](../../apps/transit-cli/server/Installation.zig).
  Restore it on every exit. Use the existing `traceparent`
  on the isolated fixture's [trusted internal boundary](../../apps/transit-node/docs/operations.md#service-diagnostics).
  Keep `accept_trace_parent` off by default. Scope trace and span IDs
  to the run and node instance. They convey no authority or proof of
  acceptance. Keep signed bytes and the public protocol unchanged.
  Measure lane acquisition, decode and validation, `submitCommand`
  and response handling separately. Preserve errors before admission
  and client timeouts without inventing a corresponding node result.
- [ ] **3. Split each engine attempt.** Follow
  [`submitVerified`](../../packages/zig/transit-core/src/growing.zig)
  through the [local submission lock](../../packages/zig/transit-backend-local/src/Store.zig),
  refresh, authentication and duplicate lookup, `prepareCurrent`
  (including page staging and flush), and `commit` (including
  `appendControlled`). Use a diagnostic observer owned by the request
  lane. Keep clocks and emission outside deterministic transitions.
  Record each conflict and reprepare within the existing eight-attempt
  limit. A recovered receipt skips preparation and append. Keep a lost
  acknowledgement uncertain until the original request is resolved.
  Separate provider attempts from their enclosing operations.
- [ ] **4. Measure and decide.** Collect the diagnostic records after
  [shutdown and log flush](../../tests/performance/console/startup.py)
  before fixture cleanup. Bind their digests to the corresponding
  launch and executable. Run the [matched comparison](#provisioning-command-acceptance).
  In [qualification history](../history/qualification/verification.md)
  report each run's exclusive totals, costs per call and residuals.
  Select one change at the largest repeatable cost, predict which
  measurement should fall and state what would disprove it. If costs
  move between stages or the residual dominates, name the narrowest
  remaining probe. Elapsed append time alone cannot establish sync counts.

Any later fix must preserve the signed pending request before dispatch,
the original [lost-reply recovery](../../tests/interfaces/installation/server_faults.py),
current authorization and durable receipts before advancing. Develop it
on current `main` and qualify a new matching Transit and SDK pair.

**Separate statement investigation.** All five installations exceeded
the same nine class and 35 case limits. Compare Table INSERT and the
first SELECT after it with warm reads using [M3's read attribution](03-live-storage-and-sql-cutover.md#measure-the-storage-work-of-one-table-read).
Trace Document, KV, Stream and Queue independently. A startup improvement
cannot settle those 44 comparisons.

#### G.2 and G.3 Complete Table commands and measure latency

- [ ] **Executable `TRUNCATE TABLE` (`G.2`):**
   Qualify the [`TRUNCATE` contract](#truncate-contract-and-qualification)
   across grammar, `transit-sql`, `DirectCatalog`, `TablePartition`,
   `SQL_RESULTS_V1` and the native SQL, console, PostgreSQL and MySQL callers
   under a coordinated `Growth.current_definition` cutover.
   Publish a frozen empty Table successor
   preserving object ID, schema, grants, retained historical cuts and original
   token receipts, returning authoritative removed-row matched/changed counts
   (`0` on an already empty Table while still advancing the logical frontier)
   without `DROP`/recreate or physical expiry authorization. Prove empty Tables,
   concurrent writers, historical `AS OF` snapshots and retry after a subsequent
   `INSERT` through the original native token. Preserve the
   [gateway's lost-reply semantics](../../contracts/SQL_GATEWAY_V1.md)
   without transparent SQL resubmission.

   Review the following work together for one current-v1 cutover. Share the
   [new candidate](#table-recovery-on-the-merged-settings-build) with G.1b
   while keeping the two sets of assertions separate. A later build cannot
   supply a missing result for an earlier pair.

   - [x] **Contract and controls.** Specify one qualified Table name in
     autocommit, current DELETE authority, exact object and definition,
     frozen data position and a distinct reset action. Reject unsupported
     options, non-Table targets and private transaction use before admission.
     Exercise empty and nonempty resets, stale data and original-token
     replay against the write lifecycle model.
   - [x] **Storage and recovery.** Derive both counts from predecessor
     metadata. Clear the live indexes without a scan or per-key tombstones.
     Check the empty reset's frontier during publication and replay alongside
     a no-op UPDATE control. Preserve definitions, receipts, grants, leases,
     operation identities and retained predecessors through collection.
   - [x] **Admission and completion.** Use the fenced account token and one
     Table decision. Race a concurrent writer, revoke access before publication
     and after buffering, lose the terminal reply and recover by token and ID.
     Verify the original counts after reinsertion and reject attempts to
     retarget a prepared command after name reuse.
     The [installed qualification](../history/qualification/verification.md#table-reset-admission-and-disclosure--2026-12-20)
     matched 13 charged SQL decisions to the Table logs, including three stale
     rejections. Denial before publication left the account and Table unchanged.
   - [ ] **Consumers and evidence.** The [SDK handoff](#sdk-handoff-after-storage-qualification)
     and [installed reset proof](../../tests/interfaces/sql_sessions/README.md)
     now share Transit `5b30b916a`. The earlier [four-caller checks](../history/qualification/verification.md#table-reset-admission-and-disclosure--2026-12-20)
     span several revisions.
     Reconcile the later PostgreSQL BEGIN failure
     separately from the successful Queue lease controls. Repeat the
     [interruption and retention schedules](../history/qualification/verification.md#single-table-reset-on-local-disk--2026-12-20)
     and verify populated and empty counts through all four callers, 13 charged
     SQL decisions, three stale rejections and both DELETE revocation points.
     Record the clean lane and console results for that pair before closure.

- [ ] **Read-after-write refinement and matched `19 ms` / `10–20 ms` latency qualification (`G.3`):**
   Eliminate remaining redundant cohosted control/cut overhead while preserving
   `#356`/`#359` snapshot capture, policy-epoch fencing and first-publication
   barriers. Execute matched persistent-console fresh, warm and post-write
   campaigns on unloaded hardware (retaining the [November 4 `server-scenarios` observations](../history/qualification/performance.md#installed-scenario-qualification--2026-11-04)
   of `109.4 ms` `INSERT` and `41.2–56.6 ms` warm `SELECT` and earlier
   five-sample medians separately) until eligible single-row `INSERT` meets
   **`≤ 19 ms`** (retaining the **`190 ms`** intermediate checkpoint) and warm
   `SELECT` meets **`10–20 ms`** under unchanged synchronous durability.
   Use the [persistent console procedure](../../tests/performance/README.md)
   to measure run-to-run variation before comparing a candidate with its
   control. Keep setup, first Table reads, warm reads and refreshes separate.

**Exit:** finite token/write-lifecycle models and concrete Zig trace replays
pass; `TRUNCATE TABLE` passes four-caller SQL session, snapshot-retention and
crash-recovery suites; and matched persistent-console measurements satisfy the
`19 ms` `INSERT` and `10–20 ms` warm `SELECT` gates without weakened durability
or discarded failures.

### E1–E6 connector and query units

Each row is a review boundary with executable acceptance. E1–E3 form the first
useful checkpoint; E4 and E5 can develop independently after their shared owners
land. Incompatible changes require a fresh definition at each independently
landed cutover; never reuse a fingerprint after changing stored semantics.

#### E1 Accept the existing original effect-admission foundation

Owners: protocol/core, installed Queue service, catalog client and private Station
adapter. Implementation landed in `ff62ed8fa`; start with evidence reconciliation,
not another admission design. The current definition comes from
[`Growth.zig`](../../packages/zig/transit-protocol/src/Growth.zig), not an earlier
definition fingerprint quoted in this milestone's historical records.

- [x] Map the committed-row verification, permanent source mapping, replacement,
  revoked/forged source and collected-effect cases to the existing core tests,
  [`direct-table-service`](../../tests/storage/tables/direct_table_service.py)
  fault driver and [`station-transaction`](../../tests/runtime/station/transactional.py)
  installed journey. Record executed source/definition evidence and any uncovered
  case in the E1 review; rerun affected checks when changing this boundary.
- [x] Specify E2's consumer obligations: preserve `Effect.Saved` before submission,
  resolve the original effect after lost replies/key rotation and keep its source
  dependency until recovery no longer requires the row. E2 owns their storage
  implementation and integrated proof. Admission and inspection perform zero
  network effects; neither ACK nor release is implicit.

**Exit:** one committed intent retains one original effect through uncertainty,
competing workers and replacement; aborted, forged or denied work cannot acquire
fresh dispatch authority. E1 acceptance is distinct from E3 connector acceptance.

#### E2 Implement transactional capture, pending work and retained holds

Owners: `transit-exchange`, neutral catalog/data-client capture operations and
storage graph/maintenance. Extend the existing shared transaction, protected
original (`SOR1`) and replaceable progress (`CPR1`) owners. The
[`CaptureOwner`](../../packages/zig/transit-data-client/src/CaptureOwner.zig),
[`CaptureReader`](../../packages/zig/transit-data-client/src/CaptureReader.zig)
and [`DirectSourceCapture`](../../packages/zig/transit-catalog/src/DirectSourceCapture.zig)
provide reusable storage/read mechanisms, but their trusted, already-sealed
SOURCE profile is not installed Exchange capture. Specify the needed extension
without importing Station or connector policy into the database.

- [x] **E2.1 Contract and independent fixtures:** implement the bounded records,
  transition model and independent fixtures in the [next-slice plan below](#e21-next-slice-capture-records-and-recovery-model).
  Specify atomic publication, saved recovery and required authorization before
  wiring storage or workers; include the current-v1 cutover if existing stored
  semantics change.
- [x] **E2.2 Storage and owned reads:** store bounded immutable request/response
  chunks through declared Stream storage with KV/Table metadata and one complete
  coverage seal. Publish each chunk with its descriptor/progress, or recover its
  original preparation before publication. Reuse neutral retained-read and graph
  owners; remove Publication/SIX1 dependence from the internal replacement path.
  Return owned bounded pages with current authorization after buffering,
  explicit empty members, ordered digests and verified terminal coverage.
  Follow the [storage slice below](#e22-next-slice-durable-capture-storage-and-owned-reads),
  including its distinction between committed preparation and verified coverage.
- [x] **E2.3 Recovery, holds and collection:** persist original admission work and
  paged pending discovery before requesting E1 admission. Record the recoverable
  effect binding before scheduling ACK; retain or release original claim payload
  reads separately. Add durable caller, SOURCE and descendant holds with saved
  acquisition/release identities. Extend E2.2's storage roots to every
  pending/held dependency before it can become collectible. Keep capture completion,
  native observation, closure, retirement and policy-authorized expiry distinct.
- [x] Prove E2 with independent exact-byte/coverage oracles, disk restart and
  interrupted append/seal/hold/release/collection schedules. Include missing and
  corrupt chunks, empty bodies, secret redaction, denied terminal reads,
  larger-than-cache history and control progress under capacity refusal.
  Partial capture and a late result after `closed_unknown` remain incomplete or
  closed evidence; they cannot manufacture a successful response.

**Exit:** a transport-free capture/recovery composition can preserve exact request,
response and unknown evidence across restart and GC within frozen budgets.
No HTTP worker migration or public SDK activation is claimed by this checkpoint.

##### E2.1 Next slice: capture records and recovery model

**Implemented offline profile, 2026-12-05.** This slice delivers a
transport-free Zig record/transition module and independently derived fixtures.
Its observable result is deterministic acceptance or rejection of capture and
recovery histories, with exact original identities and coverage commitments.
This closes E2.1; durable storage, installed authorization and restart/GC proof
remain E2.2/E2.3, followed by HTTP dispatch in E3. Reconcile E1's existing evidence
before finalizing its consumer bindings; do not redesign admission here.

**Selected design.** Keep connector record semantics in a private transactional
module within `transit-exchange`, compiled independently against
`transit-protocol`. Add that direct dependency and a separate test root; importing
the existing Exchange root would pull in Station/Publication. Reuse neutral
`DataLifecycle`, `StreamQueue`, `Transaction` and `EffectAdmission` identities.
The database stores and protects records through its existing generic owners;
it must not import this module or interpret connector policy. Preserve the
HTTP-specific, already-complete `SourceCapture.Evidence` profile.

| Record | Binding and invariant to implement |
| --- | --- |
| Original capture/request | Scoped capture operation, caller/input, exact object definitions, protocol, destination/policy references, deadline, lineage and frozen limits. Request coverage is immutable before the actor commits its intent. |
| Member/chunk and seal | Capture identity, direction/member kind, ordinal, byte offset/length, content digest and exact Stream definition/read cut. The seal commits ordered coverage, total counts/bytes and protocol terminal evidence; an explicit empty member differs from an absent member. |
| Pending admission/attempt | Original committed Queue source and its E1 commitment, reference to exact saved admission bytes, admitted effect and observed attempt identities. Join these to the original request after the outbox row exists; never derive a new capture identity from a replacement worker. |
| Progress/outcome | Expected revision, monotone work counters, immutable receipts and separate capture, native-outcome and availability states. A sealed capture cannot manufacture native observation or reopen `closed_unknown`. |
| Hold/release | Capture and retained-cut dependency, holder, permanent token, original acquire/release operations and their observed outcomes. A lost release reply cannot establish that a hold was released; a released token cannot be reused. |

Persist references to credentials and policy, never secret material. Separate
record validation from verification of authoritative receipts: this module
checks bindings and transitions; the installed adapters must obtain evidence and
enforce current rights through their existing owners.

**Publication and recovery order to freeze in the contract:**

1. Save original request preparation and retain its dependencies. Publish a
   complete request commitment with application state, inbox ACK, journal and
   outbox intent in one actor transaction; staging bytes may precede that decision.
2. Save exact admission work and discoverable pending progress before E1
   submission. Resolve a lost reply with the original identity. Persist the
   recoverable admitted-effect binding before scheduling ACK; payload-read
   release is a separate recoverable operation.
3. Require native attempt authorization before transport work. Commit each
   captured chunk with its prepared head in one common transaction. Recover the
   original receipt and retained cut, then publish descriptor and coverage with
   one saved atomic KV mutation. Seal only contiguous verified coverage and the
   adapter's terminal witness.
4. Resolve native observation or closure before application completion. Release
   dependencies and retire availability through their own recorded operations;
   neither completion nor ACK authorizes expiry or collection.

**Implementation order and review artifacts:**

- [x] **Commit 1 — contract and fixtures:** extend the transactional foundation
  in [`STATION_EXCHANGE_V1`](../../contracts/STATION_EXCHANGE_V1.md) with the record
  table, transition/crash table, authorization-owner matrix and atomic boundaries.
  Mark this profile as offline until activation. Define canonical bytes and
  domain-separated coverage commitments with an independent fixture generator;
  retain its inputs and expected decisions, not only round-trip examples.
- [x] **Commit 2 — executable records and model:** implement bounded canonical
  codecs, identity/conflict checks, incremental coverage and a pure transition
  validator in `transit-exchange`. It performs no clock, storage or network I/O
  and cannot grant dispatch permission. Validate immutable originals separately
  from replaceable progress; repeat matching operations without changing state
  and reject changed content under the same identity.
- [x] **Commit 3 — adversarial proof and integration handoff:** execute the
  independent byte/state fixtures, replay interrupted/duplicated observations,
  and compile the module with only its declared neutral dependency. Record the
  exact SOR1/CPR1, Stream transaction, retained-read and storage-graph operations
  E2.2/E2.3 must supply, including any missing primitive and its owner. Update
  the package README, test inventory and milestone with the actual proof scope.

This slice's executed qualification profile uses **64 KiB maximum raw chunk,
64 KiB maximum encoded control record, 1 MiB scratch and 1 MiB owned output per
step**. Process one chunk/transition at a time; keep coverage state independent
of total bytes/members and reject arithmetic overflow. Freeze total byte/member
and followup budgets in each original declaration, without imposing a fixed
durable collection cardinality. Specify active-owner and recovery-page limits
as required runtime configuration; E2.2/E2.3 must select and qualify those values
before activating concurrent owners. These are offline record/model bounds, distinct from deployed
Exchange limits and measured runtime capacity.

**Acceptance for this slice:**

- [x] Independent fixtures agree on canonical encodings, domain hashes, explicit
  empty capture, multi-chunk coverage and terminal outcomes. Reject foreign or
  missing definitions, scope/cut substitution, gaps, reorderings, corrupt/truncated
  bytes, changed originals and counter overflow.
- [x] Interruption traces preserve the original admission/effect/attempt across
  lost replies and replacement. Queue redelivery cannot authorize another send;
  complete capture racing with native closure remains closed evidence. Duplicate
  observations are inert; progress cannot regress or refund followup budgets.
- [x] Hold traces reject publication without its required dependency, unresolved
  release treated as success, token reuse and retirement with active dependents.
  These are model obligations; storage graph enforcement remains unproved here.
- [x] Long incremental traces and limit-boundary fixtures stay within the fixed
  scratch/output budgets, reject oversized inputs before unbounded allocation,
  and keep returned data valid after scratch reuse. Coverage validation does not
  retain the complete transcript.
- [x] Run the Exchange package tests and register `test::exchange-transactional`
  in the core lane, with the independent generator in fast checks.

The implementation PR records the repository baseline and committed-HEAD core
qualification separately. Those gates do not establish installed capture proof.

**Compatibility and stop condition.** Keep this unused internal module separate
from the current deployed profile. Any change to existing wire, stored or ABI
semantics requires the current-v1 definition replacement and all affected
consumers together; do not add a parallel public compatibility profile. E2.1 is
complete when the contract, independent fixtures and executable model agree and
the storage handoff is explicit. Do not widen this PR into HTTP/RPC workers,
SOURCE migration, Query, SDK cutover, Document work or latency tuning. The next
review is E2.2's durable append/seal/read implementation against these records.

##### E2.2 Next slice: durable capture storage and owned reads

**Private storage implementation, 2026-12-06.** The Exchange adapter saves
request/response chunks, publishes one verified seal per direction and owns finite
reads through signed direct-data operations. Its qualification target exercises
local disk and replacement with transport dispatch absent. E2.1 supplies the
record/model basis; E1's installed acceptance remains open. The acceptance items
below require the complete executed storage schedule, not just adapter tests.

**Publication contract.** E2.1's `Chunk` commitment includes the
accepted Stream offset and retained cut. The shared transaction's
[`log work summary`](../../packages/zig/transit-catalog/src/DirectTransactionLogWork.zig)
deliberately supplies no public append receipt before commitment. Therefore the
final chunk descriptor cannot be an input to that same append transaction.
The Exchange contract now distinguishes **atomic append/preparation** from
**atomic descriptor/coverage publication after original-result recovery**. The
E2.1 final descriptor/hash stays intact; explicit preparation states and crash
fixtures cover the publication boundary. Existing native Exchange consumers and
the shared current-v1 definition are unchanged.

| Data and owner | Selected layout and authority |
| --- | --- |
| Original work — Exchange over `SOR1` | Save exact declaration, chunk preparation, terminal witness, original transaction work and read acquisition/release work before dependent I/O. Bind scope, definitions, capture/direction/ordinal, digests and original operations; changed reuse rejects. Guard saved payload reads with their source-object rights. |
| Bytes — declared Stream | One immutable row per bounded chunk, including explicit empty chunks. Bind capture/member attribution and content digest; read the exact original append, never search for matching bytes and accept a substitute. |
| Manifest — declared KV | Bounded head, finalized descriptor and seal keys; the head holds the one outstanding preparation. Verify the complete expected head at the append transaction's cut and fence its row revision. Descriptor plus coverage/head updates use one saved atomic KV mutation. The head is authoritative for visible capture progress. |
| Recovery — `CPR1` and existing pending directory | Track original outstanding work, transaction checkpoints and cleanup. Reconcile with the manifest/common decision after uncertainty; a replaceable checkpoint is not a second publication authority or an atomic participant by itself. |
| Retention — neutral Stream/KV pins and storage graph | Protect saved preparations, live data, fixed metadata views and retained cuts through their existing owners. Opaque content references or KV rows alone do not register a storage dependency. |

Keep the pure transactional test root protocol-only. Put the storage adapter in
a separate private build root using `transit-data-client`; any missing database
operation belongs to the neutral catalog/data-client owner. Neither catalog nor
storage imports Exchange/Station or interprets connector policy. Preserve the
existing HTTP-only, already-sealed `SourceCapture.Evidence` profile.

**Write and read sequence:**

1. Save original preparation and recovery discovery before submission. Commit
   the Stream row and a prepared manifest/head transition in one shared
   transaction, fencing the expected head so competing writers cannot both
   append the same next member. Prepared bytes do not count as readable coverage.
2. Resolve that original transaction and append receipt. Acquire and durably bind
   the original retained read before constructing the final descriptor; protect
   bytes throughout the append-to-pin interval. Publish descriptor and coverage
   with one guarded atomic KV mutation, saving its exact request before dispatch.
   Both keys share that owner's atomic boundary; no second multi-object
   transaction or new attempt is needed for unrelated KV writes. Recover either
   decision with its saved identity; an absent reply never causes a fresh append.
3. Seal only finalized contiguous coverage with the exact terminal witness and
   no unresolved member. Atomically publish the immutable seal and terminal
   manifest state; later appends and a different repeated seal reject. Response
   storage preserves supplied native evidence bindings without granting attempt
   authority or converting capture completion into native success.
4. Open against one saved seal and retained metadata view. Read bounded member
   pages through authenticated Stream reads; verify attribution, offsets,
   digests, ordered totals and terminal coverage. Recheck current metadata and
   Stream rights after buffering, including repeat, empty and terminal results.
   An incomplete prefix or failed read cannot resume against a different cut.
5. Save and resolve original reader-release work on exhaustion, early close or
   failure. Acquisition and release have distinct saved identities and receipts;
   keep unresolved cleanup discoverable. Saved cleanup payloads require both
   source read grants; after revocation cleanup remains pending until those
   grants are restored. Capture storage roots remain
   live independently of reader closure; business holds, retirement and expiry
   policy are E2.3 work. Use unlimited retention for this initial profile and
   reject incompatible retention configuration; quotas cannot delete accepted
   bytes. Prove physical maintenance preserves every live root, including the
   interval before final coverage publication.

**Bounds.** Process one chunk and one outstanding mutation per capture; enforce
the latter durably, not only with a process-local lock. Keep E2.1's 64 KiB raw
chunk/control-record and 1 MiB model scratch/output limits. Bound recovery and
descriptor pages to 32 entries and 256 KiB, whichever is reached first; return
at most one raw chunk per data page. Reuse adapter scratch and release each
owned page explicitly. Account for encoded rows, journals and shared transport
buffers separately under their existing limits; the model's 1 MiB is not a
whole-client memory claim. Exercise one active capture plus a competing writer;
durable history may grow beyond cache without growing the resident directory.
Concurrent service pools remain an activation decision after E2.3.

**Logical commits and review artifacts:**

- [x] **Commit 1 — publication contract and storage mapping:** amend the offline
  contract and independent fixtures for prepared/committed/finalized states,
  define KV keys and saved identities, and specify every root and authorization
  requirement. Map these to shared transaction, original/progress and pin APIs.
  Add any required neutral primitive before its adapter; incompatible existing
  wire/stored semantics require the repository's full current-v1 cutover.
- [x] **Commit 2 — durable writer and recovery:** implement original staging,
  common append/preparation, receipt recovery, fenced descriptor publication and
  sealing. Use paged pending recovery and preserve uncertain outcomes through
  restart. Keep stale `CPR1` checkpoints from regressing the authoritative head.
- [x] **Commit 3 — retained reader and storage lifetime:** implement owned pages,
  fixed seal/cut verification, current authorization and saved cleanup. Verify or
  extend generic graph traversal for all live preparation/read roots before
  claiming the writer collectible; do not defer this safety boundary to E2.3.
- [x] **Commit 4 — disk/fault qualification and public owners:** add an executable
  storage integration target alongside the offline test, register it in the
  appropriate runner lane, and update the Exchange/data-client guides and
  contract with the implemented profile. Record executed results and remaining
  E2.3 obligations without checking off the whole E2 unit.

**Acceptance for this slice:**

- [x] Compare real stored/read bytes and ordered coverage with an independent
  oracle for explicit empty, single and multi-chunk request/response captures.
  Inject missing, corrupt, reordered and substituted rows; no prefix reports a
  complete seal. Native-attempt fixtures establish storage attribution only.
- [x] Kill/restart across preparation, common commit, append observation, pin
  acquisition, descriptor publication, seal and release; also lose their replies.
  Recover one original append/seal/acquire/release, with no duplicate rows or
  false completion. Include checkpoint failure after a verified common decision.
- [x] Race two writers and repeat saved work; stale revisions, changed bytes,
  foreign definitions/scopes and altered seals reject without advancing coverage.
- [x] Revoke rights after buffering and before repeated/empty/terminal reads;
  both metadata and saved-original reads remain protected. Returned pages survive
  scratch reuse, and failure/early close retains recoverable cleanup evidence.
- [x] Run actual local compaction/collection between each publication boundary
  and through restart. Live captures and uncertain acquisitions/releases remain
  readable/protected; physical cleanup never infers retirement from completion.
- [x] Process at least 16 MiB and multiple captures beyond the configured cache
  with bounded pages and measured allocator high-water marks. Inject allocation,
  storage and quota refusal; preserve accepted work and independent control/
  cleanup progress. Do not claim remote object-tier or installed HTTP coverage.

**Implementation validation and exit.** Merged in [PR #492](https://github.com/spoke-sh/transit/pull/492) (`681d0738e`) with `test::exchange-storage` in `storage-query` (`tests/catalog/exchange_storage.zig` and `tests/storage/exchange_capture.py`). Exact sealed bytes, 16 MiB multi-chunk growth, nine retained publication/read boundaries across physical GC, after-buffer revocation and saved cleanup recovery pass on local disk. E2.3 below owns native admission/pending scheduling, caller/SOURCE/descendant holds, retirement and opted-in Stream expiry; E3 owns actual HTTP dispatch and application completion.

##### E2.3 Next slice: admission recovery, holds, retirement and collection

**Active implementation slice, 2026-12-06.** Complete the transport-free E2
foundation in `transit_exchange_storage` by coupling `Publication.Head` and
`Model` atomically in metadata KV, persisting pre-submission E1 admission work
and scheduling `ACK` / `QueueRead.Release` recovery, backing `caller`,
`consumer` (`SOURCE`) and `descendant` (`followup`) holds with real `StreamRead`
pins, closing completed chunk-staging `SOR1` payloads (`attach_original` ->
`close_original`), and draining per-chunk capture pins after `retire` so
opted-in Stream `retention.max_age_ms` expiry and `DirectStorageGraph` sweep can
reclaim retired segments while unlimited retention remains the default.

**Reconciled E1 baseline (`ff62ed8fa`..`681d0738e`).** Core admission, permanent
`(pid, row_key)` mapping, lost acknowledgement, generation bump, `EffectSourceConflict`,
transactional `observe` without legacy mailbox delivery, and `EffectCollected`
refusal are proved in [`growing_test.zig`](../../packages/zig/transit-core/src/growing_test.zig);
installed service row verification, forged digest refusal, revoked Queue/native
rights, worker generation replacement and external-row `UnverifiedEffectIntent`
rejection are proved in [`local_catalog_policy_test.zig`](../../apps/transit-node/local_catalog_policy_test.zig)
and [`direct_table_service.py`](../../tests/storage/tables/direct_table_service.py);
and saved-original `Effect.Saved` admission plus separate `QueueRead.Release` across
node replacement are proved in [`transactional.zig`](../../tests/runtime/station/transactional.zig).
E2.3 satisfies E1's consumer persistence, key-rotation/generation recovery,
scheduling `ACK` and claim-release obligations inside `transit_exchange_storage`
with zero `Station` import.

**Logical commits and review artifacts:**

- [x] **Commit 1 — lifecycle, hold and retirement contract and fixtures:** reconcile
  E1 and E2.2 (`#492`) evidence, extend [`STATION_EXCHANGE_V1`](../../contracts/STATION_EXCHANGE_V1.md)
  with `.state`/`.hold`/`.pending`/`.failure`/`.lineage`/`.staging` KV keys and
  chunk-staging `SOR1` attachment/closure rules, and add `Lineage`, `cancelled`
  outcome and `consumer`/`descendant` hold trace vectors to `fixtures.py` and
  `model_test.zig`.
- [x] **Commit 2 — durable E1 admission, outcomes and chunk original closure:** add
  Station-free `Admission` and `Lifecycle` runners over `SOR1`/`CPR1`, keep
  `Publication.Head` and `Model` atomic in `Store`, switch chunk `.append`
  staging to `attach_original` -> `close_original`, recover `admit_effect` across
  lost replies and rotated worker keys/generations via `effect_admission`, settle
  scheduling `ACK` and separate `QueueRead.Release`, and persist `not_dispatched`,
  `Attempt` and `Outcome` (`observed`, `closed_unknown` + `late-seal`, `cancelled`).
- [x] **Commit 3 — caller, consumer and descendant holds and retirement cleanup:** add
  `Holds` and `Retirement` runners pairing fenced `Model` + `StoredHold` KV
  updates with `StreamRead` acquisition/release, enforce followup `Lineage` +
  `descendant` holds, refuse new `Reader`/`Hold`/`followup` work after `retire`
  while preserving open pinned readers, and drain retired `Descriptor.read` pins
  in bounded (`<= 8`/step) batches with opted-in Stream `max_age_ms` support.
- [x] **Commit 4 — disk/fault/GC qualification and public owners:** extend
  `exchange_storage.zig`, `exchange_capture.py` and `direct_table_service.py`
  with real outbox E1 admission/rotation faults, scheduling `ACK` and claim-read
  release faults, secret-redacted `not_dispatched` diagnostics, `late-seal` vs
  `closed_unknown`, concurrent `caller`/`consumer`/`descendant` holds and lost
  release replies, and opted-in Stream age expiry + `DirectStorageGraph` physical
  reclamation after retirement. Update component/handbook owners and close E2.

**Acceptance for this slice:**

- [x] Persist `Pending` and `Admission.Saved` before E1 submission; survive
  `SIGKILL`, lost replies and worker principal/key + `generation` rotation with
  one original effect, zero duplicate attempts on Queue redelivery, scheduling
  `ACK` only after `Model.admitted`, and independent `QueueRead.Release`.
- [x] Preserve `not_dispatched` preparation failures (with secret references
  withheld), unattempted `cancelled` outcomes, recovered attempts on lost
  dispatch bindings, and `late-seal` racing with `closed_unknown` without
  manufacturing a successful response.
- [x] Exercise `caller`, `consumer` (`SOURCE`) and `descendant` (`followup`) holds
  across restarts and lost release replies; unresolved releases and unsettled
  children block `retire`, released tokens cannot be reused, and new reads/holds
  after `retire` reject with `ExchangeRetired`.
- [x] Prove that opted-in Stream `max_age_ms` expiry and `DirectStorageGraph`
  collection preserve unretired and held captures across restart, and physically
  reclaim retired chunk `.tseg` segments and closed chunk-staging `SOR1` objects
  once holds and bounded pin-drain complete within the 32 MiB allocator budget.

#### E3 Qualify one installed transactional HTTP journey

Owners: `transit-station-http`, its actual worker, the private transactional caller
and `transit server` application/service composition. Prerequisite: E1 acceptance
and E2's storage, pending-directory and hold proofs.

- [x] Add an internal caller that atomically commits more than four state
  mutations, a value above 256 bytes, inbox ACK, journal and an immutable HTTP
  intent. Bind its sealed request, destination/policy references, deadline and
  correlation before commitment. Reuse the existing Station runner and ordinary
  transaction API.
- [x] Adapt the actual worker to recover E2 pending work, use E1 admission,
  obtain native attempt authorization and dispatch through `transit-http`.
  Persist capture, resolve native observation/closure and publish one correlated
  transactional completion. The database commit, native admission, remote
  attempt and application completion remain separate observed boundaries.
- [x] Execute the installed caller/server/worker against an independent HTTP
  peer. Inject loss before/after admission, authorization, peer receipt, capture
  seal, observation and reply; rotate the worker key and replace the server.
  Assert original identities and exact state/capture through public reads, use
  peer counters to detect duplicate sends, and prove replay dispatches nothing.
  An authorized attempt whose outcome is unknown is never blindly resent.

**Exit:** one real HTTP success path plus its rejection, cancellation and unknown
paths survives replacement with native courier disabled for this composition.
This is the first end-to-end checkpoint and the basis for re-estimating E4–F.

#### E4 Migrate finite RPC, Flight and SOURCE consumers

Owners: `transit-station-grpc`, the RPC worker, `transit-station-flight` and
`transit-source-import`. Enter after E3 qualifies the shared lifecycle.

- [x] Port all four finite RPC shapes and outbound Flight to E2's shared
  capture/diagnostic/hold interfaces while preserving frozen outgoing batches,
  exact status/half-close evidence, explicit followup policy and no reconnect or
  prefix resend. Run the actual workers against independent peers; Flight replay
  must work with peer and credentials unavailable.
- [x] Move SOURCE import's retained Exchange input and hold operations to the
  replacement. Preserve original publication, cancellation, release and bounded
  two-pass verification across faults. The importer still dispatches no network
  work; this unit does not add automatic SOURCE polling or activation.

**Exit:** each existing finite consumer preserves its supported behavior and
unknown-outcome rules on the shared transactional capture owner.

#### E5 Migrate retained Query jobs through direct data owners

Owners: `transit-query`, `transit-query-direct` and `transit-query-host`. Work can
proceed alongside E4 after E2's reusable retained storage/read boundary is accepted.

- [x] Replace native-turn job/upload/progress and source-pin records with declared
  data and saved original operations. Preserve upload identity, cancellation,
  complete result coverage and closing-before-release order; acquire no newer
  source cut to finish an interrupted job.
- [x] Execute and reopen Table/KV results through direct/Fuze owners, using
  independent-caller disk/fault tests for lost acquisition/release replies,
  rename/DROP/name reuse, cancellation and revocation after buffering. Metadata,
  empty and terminal pages have the same current-authority checks as rows.
  Keep Document adapters explicitly in the M7/F joint migration inventory.

**Exit:** migrated non-Document captured jobs survive replacement without native
turns, handler replay or fabricated complete coverage; source cleanup is separately
observable and recoverable.

#### E6 Integrate server activation and hand off public removal

Owners: server roles/provisioning, bounded workers/waiters and installed fixtures.
Enter after E3–E5's required consumer profiles pass.

- [x] Host the migrated roles under `transit server`, with bounded Queue WAITs,
  active slots and paged recovery discovery. Prove check/register/recheck wakeups,
  delayed visibility, slot exhaustion, disconnect/cancellation and joined shutdown;
  retain independent control/recovery capacity under data saturation.
- [x] Run installed HTTP/RPC/query compositions with native courier disabled,
  measure idle requests/CPU and first-work latency, and attach the remaining
  producer/consumer/symbol inventory to F. A bounded WAIT renewal is not zero
  idle traffic; the current native courier already uses pending-index waits.

**Exit:** migrated compositions need no native delivery loop. Public consumers
remain supported until F/M7 replaces their complete compatible set; E6 alone
does not remove the global legacy courier or complete M6.

The E1–E3 sequence established the first HTTP checkpoint. E4–E6 established
the internal basis for F. The public cutover still depends on M7.

```mermaid
flowchart LR
  CD["Implemented A-D foundations"] --> E1["E1 effect admission"]
  E1 --> E2["E2 capture storage"]
  E2 --> E3["E3 installed HTTP proof"]
  E3 --> E4["E4 RPC Flight and SOURCE import"]
  E2 --> E5["E5 retained query migration"]
  E4 --> E6["E6 server activation and handoff"]
  E5 --> E6
  E6 --> F["F public cutover and legacy deletion"]
  M7["M7 direct Document and consumer gates"] -.-> F
  F --> H["H one-revision qualification"]
  G["G Table commit TRUNCATE and latency"] --> H
```

M7 consumer migration and F are a **joint integration gate**, not a circular
requirement that either final deletion land first. Develop against the private
transactional foundation, then integrate and qualify their compatible consumers
before publishing the replacement.

## Acceptance checklist

- [ ] Execute the milestone-specific caller or experiment criteria below; retain
  failures, incomplete outcomes and the limits of each profile.
- [ ] Verify the required dependency, authorization, recovery and resource boundaries
  through their owning checks before declaring the profile complete.
- [ ] Link executed results, update the public owners, and review every delivery
  and acceptance item before changing the milestone and index to Completed.

### Completion evidence

Require executable proof through real SQL and typed callers in the
[proof ledger](../history/qualification/README.md):

- [ ] **Database decoupling and single-round-trip latency:** Verify that `transit-sql`
  and `transit-sql-gateway` execute DDL, autocommit DML (`INSERT`/`UPDATE`/`DELETE`)
  and `SELECT` with zero imports or runtime calls to `Station` (`AccountRuntime`,
  `Ledger`, `GenServer`), reducing local 1-row `INSERT` coordination from 16
  native turns to 1 partition commit and `SELECT` to 1 snapshot-cut batch read
  while preserving exact duplicate-token idempotency and lost-reply recovery.
- [ ] **Account-wide decision recovery.** Pass [G.1b acceptance](#g1b-acceptance)
  through installed direct and SQL callers on the [qualified source pair](#matching-definition-qualification).
  Retain the original requests, observed effects and per-owner WAL counts
  alongside the recovery evidence.
- [ ] **Stream correctness and watermark recovery:** Exercise `CREATE STREAM`,
  `PRODUCE INTO` (single, batch and idempotent-producer sequences), positional and
  consumer-group `CONSUME ... FROM` across `TWAL1`-only tails, `.tseg` flush
  boundaries, compaction and process restart, and verify `COMMIT OFFSET`
  monotonicity and lag reporting.
- [ ] **Queue lease fencing, `key_fifo` ordering and timer wheels:** Exercise
  `CREATE QUEUE`, `ENQUEUE INTO` (immediate, deduplicated and `visible_at`
  delayed), competing and `key_fifo` `CLAIM ... FROM ... WITH LEASE`, `EXTEND LEASE`,
  `ACK` and `NACK` with exponential backoff and DLQ routing. Prove that expired
  leases fence late worker `ACK`s/commits (`QueueLeaseExpired`), that `key_fifo`
  strictly serializes claims per `entity_key` without blocking other keys on the
  same partition, and that sealed `.tseg` queue segments reclaim only after
  explicit retention permits expiry and all retained read/recovery dependencies
  close. Terminal ACK bits alone never authorize deletion.
- [ ] **Transactional `Station` turns over Queues, Streams and Tables:** Prove that a
  `Station` runner first acquires a `key_fifo` inbox lease, then atomically ACKs
  that lease with declared `TABLE`/`KV` state changes (> 256 bytes and > 4 keys),
  journal and outbound messages/connector intents in one database transaction.
  A proved abort publishes none of that state/output/settlement; the separately
  accepted claim remains subject to explicit settlement or lease expiry.
  Resolve uncertain decisions before retry, and prove later redelivery under a
  higher `_lease_epoch` cannot duplicate committed output intents or require
  external `courier` polling. External attempts retain
  their connector-specific unknown-outcome and retry policy; Queue redelivery
  does not establish exactly-once remote effects.

### G.1b acceptance

Compare a test-owned record of both clients' inputs and expected outcomes with
the committed rows or Queue entries, old snapshots, token and ID lookups, and
every page of history. Run the [disk tests](../../packages/zig/transit-storage/src/table_statement_test.zig)
and the [installed direct](../../tests/storage/tables/direct_table_service.py)
and [SQL](../../tests/interfaces/sql_sessions/native.py) schedules separately.
Each checked item records its own evidence. [Qualifying one definition](#matching-definition-qualification)
requires all five to pass on the same Transit revision and the installed SDK
checks to use that revision.

- [x] **[Competing owners](#installed-token-contention).** Pause after the last
  absence check and submit the same token through the other route. Exercise
  both Table/Queue orders and two Tables at equal local log positions.
  Require one winner, an identical retry result and a conflict for changed
  content. Interleave distinct tokens across more than eight entries. Require
  strictly increasing operation IDs across pages within each account, exact
  pending lists and isolation between accounts.
- [x] **[Process loss](#interrupted-table-wal-append).** Kill the writer before
  append, after durable append but before index publication, and during
  rebuild. Fence the old writer.
  Require absence before append and the exact original outcome after durable
  append. Interrupt the append itself and require reconciliation before retry.
  Extend the [reply fault](../../tests/interfaces/sql_sessions/faults.py)
  beyond `commit_saved` and assert it fired on the combined action. Retry a
  lost `DELETE` after reinserting the key. The new row must survive and the
  original matched and changed counts must remain unchanged.
- [x] **[Coverage and retention](#table-receipt-retention).** Repeat after a later Catalog append,
  checkpoint replacement, trim, collection, rename, DROP and name reuse.
  Remove or corrupt one required owner page or WAL suffix. Require no ready
  signal, absence answer, partial history or rival admission. Restore the
  evidence and recover the same winner with more owners than resident slots.
- [x] **[Authorization and capacity](#table-token-authorization-and-capacity).**
  Switch control and data residents without moving the Catalog log.
  Revoke before execution and again after buffering to test disclosure.
  Race the final Catalog slot across accounts and exhaust account
  operations, bytes and pending capacity separately.
  Check exact totals, original retries, late cancellation, preserved M5
  reservations, peak recovery memory against the configured budget and
  progress of reserved control work under contention.
- [x] **[Decision count](#table-decision-counts).** For each eligible terminal write observe one Table
  WAL decision, zero foreground Catalog bind or settlement appends and zero
  new decisions on retry. Check that background recovery adds no settlement.
  Report physical syncs and immutable publications separately. Repeat the
  publication negative controls for every changed barrier. Record latency
  separately for [G.3](#g2-and-g3-complete-table-commands-and-measure-latency).

#### Local Table recovery acceptance

- [ ] Verify all 34 storage and query tasks and eight SQL tasks on the
  original `cc8817bcc` pin when reproducing that pair.
  Require the 20 direct records and two SQL records below, alongside the
  [five groups' full assertions](#g1b-acceptance). A total count alone
  cannot establish coverage.

  | Installed schedule | Required records |
  | --- | --- |
  | Contention | One each for `aq`, `qa`, `ab` and `ba`, with one winner and no retry append |
  | Append interruption | One each for `before`, `partial`, `written`, `synced`, `temporary`, `replaced`, `returned` and `fail_sync`. Only the first two find no decision before retry |
  | Retention | One history through collection and name reuse, with the original receipt and all 65 inventory entries |
  | Authorization and capacity | One each for `memory`, `account`, `connect`, `table`, `aq` and `qa` |
  | Decision counts | Signed direct, ordinary SQL and parameterized SQL each match the [11 expected outcomes](https://github.com/spoke-sh/transit/blob/cc8817bccb5831254f79da4b1a797e35dbb060d0/tests/storage/tables/token_decisions.py). Each SQL run loses 11 replies and settles one unrelated pending CREATE |

- [ ] Verify all 70 console comparisons pass. Reconcile the remaining
  [required checks](#validation-required-for-review-and-implementation)
  with the source pair and publish the commands, artifact digests, failures
  and limits in [qualification history](../history/qualification/verification.md).
  Close G.1b and [account-wide decision recovery](#completion-evidence)
  together only after every required result is present and passing. Keep
  G.2, G.3, Station replacement and final deployment qualification separate.

##### Merged build acceptance

- [ ] Require all 34 `storage-query` tasks and eight `interfaces-sql` tasks
  in the [candidate inventory](https://github.com/spoke-sh/transit/blob/7ba7b89415272dd81f3b55e43b773d5e17735696/tests/runner/suite.json).
  Count only records from complete, successful, untruncated owning tasks.
  Reject mixed revisions, definitions, locks, conflicting executable hashes
  within a task, damaged logs and missing or duplicate cases. A failed lane
  may report earlier completed tasks for diagnosis and must exit nonzero.
- [x] Match **28 direct records** in `test::direct-table-service`. Preserve
  the [four contention orders, six capacity and authorization cases and
  signed 11-decision run](#local-table-recovery-acceptance). Require all
  eight interruption points once for `insert` and once for `truncate`.
  Only `before` and `partial` may lack a decision on reopen. Check the
  recorded barriers, one Table decision and zero retry appends in each.
  In the single retention run, require three checkpoints, the reset
  position between the last two, both `cleared` observations around
  collection, both sweeps, name reuse and the 65-entry inventory.
- [x] Match **three SQL records** in `test::sql-sessions`. Ordinary and
  parameterized requests each recover all 11 original results after 11
  lost replies with zero retry appends and one unrelated CREATE settlement.
  Require one separate reset summary with 13 charged decisions, three stale
  rejections, both DELETE revocation checks, one lost reply, original counts
  of 2 matched and 2 changed, retained row counts of 2 and 0, surviving row
  `[3]`, stale handle rejection and PostgreSQL, MySQL and console coverage.
  Keep the [installed WAL and charge assertions](../../tests/interfaces/sql_sessions/reset_decisions.py)
  in the owning task. The saved summary cannot independently prove disk history.
- [x] Reject an INSERT substituted for a reset, a missing reset summary,
  a displaced checkpoint, changed counts, false denial flags and evidence
  taken from a failed task. Verify the historical invocation still rejects
  candidate captures. A passing report establishes this slice's two lanes
  only. It cannot close [account-wide recovery](#completion-evidence),
  G.2 or the G.3 latency campaign.

##### Storage repeat acceptance

The [passing pair](../history/qualification/verification.md#table-recovery-and-complete-storage-schedules--2026-12-25)
used `5b30b916a` with the same task inventory and installed schedules as
`7ba7b8941`. The earlier source still lacks a complete storage run.

- [x] In a successful `test::station-transaction` log, require exactly
  one `private_transactional_station` summary with the tested source, lock,
  three binary identities, `complete=true` and `passed=true`. Require the
  [22 cases in order](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/runtime/station/transactional.py),
  all passed with the original bindings preserved. In particular,
  `timers_pool` must be followed by `services` and `server_services`.
- [x] In a successful `test::exchange-storage` log, check the ordered
  [phase records](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/storage/exchange_capture.py)
  across retention, lifecycle collection, lifecycle setup, growth,
  access and tamper checks. Require `lifecycle-gc-setup`, expiry wait,
  a complete, unaborted `lifecycle_collection` reclaiming at least three
  objects and `lifecycle-verify-gc` in order. Check that each phase reports
  a positive peak of at most 32 MiB and zero live bytes. The installed
  task owns fault assertions and physical verification of expired and
  held segments.
- [x] Exercise complete synthetic captures and reject a successful subset,
  missing or duplicate cases, reordered phases, an aborted collection and
  truncated logs even when artifact hashes match. A failed or unreached
  task contributes no passing record. On the original runs A and B, the verifier
  must exit nonzero, identify the failure and preserve completed Table
  records. Of those two runs, only A completed Exchange.
- [x] Meet the [inventory and Table requirements](#merged-build-acceptance)
  on the new source with one 34/34 storage run, one 8/8 SQL run and
  verifier exit zero. Never splice attempts or count diagnostic builds.

Run the [PR checks](#validation-required-for-review-and-implementation)
and clean `core` and `storage-query` lanes separately on the final verifier
branch. Those checks cannot qualify a different Transit or SDK pin.
The [SDK handoff](#sdk-handoff-after-storage-qualification) covers the
tested storage source. G.2 closure and G.3 latency measurements remain open.

##### SDK pair acceptance

- [x] The [merged SDK lock](https://github.com/spoke-sh/transit-sdks/blob/0f509bf29f1a9c1d0b4dd7d54720ad347515caaa/flake.lock),
  clean upstream, native imports and [Transit recovery results](../history/qualification/verification.md#table-recovery-and-complete-storage-schedules--2026-12-25)
  identify `5b30b916a` and its [client ABI definition](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/packages/zig/transit-client/abi-v1.json).
  The candidate, test merge and merged SDK commit share one tree.
- [x] The [SDK vectors](https://github.com/spoke-sh/transit-sdks/blob/4046fd7e6d4761a3153cd77d4af20b911210ad9f/tests/sdk/sdk-operations-v1.json)
  matched [Transit's copy](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/fixtures/native/sdk-operations-v1.json)
  byte for byte. In Debug and ReleaseSafe, `growing_command` and
  `growing_query` preserved signed bytes and metadata through preparation,
  export, import and re-export. Missing and foreign definitions failed
  independently in the saved envelope and signed body.
- [x] `just ci::checks` and the four [installed recipes](https://github.com/spoke-sh/transit-sdks/blob/4046fd7e6d4761a3153cd77d4af20b911210ad9f/tasks/ci.just)
  passed in the [PR workflow](https://github.com/spoke-sh/transit-sdks/actions/runs/52606286783).
  The [evidence review](../history/qualification/verification.md#installed-sdks-on-the-storage-recovery-build--2026-12-29)
  matched phase reports and imports to the source, family, target,
  compiler, profile and file digests. Missing, skipped or partial runs
  cannot qualify a replacement pair.

| SDK command inside `nix develop` | Installed coverage |
| --- | --- |
| `just ci::sdks-conformance` | Native ABI, logical types, interop, connector checks and downstream Zig |
| `just ci::sdks-scripting` | Python, Node and Ruby |
| `just ci::sdks-systems` | Rust, Go and C/C++ |
| `just ci::sdks-managed` | Java, .NET and BEAM |

This decision covers the exercised SDK surfaces. The [signed direct and
SQL schedules](#merged-build-acceptance) own Table receipts and reset
counts. The [Transit checks](#transit-checks-on-the-sdk-pin) verified
the signed fixtures, clean lanes and installed SQL on the same source.
The [console gate](#console-failures-on-the-sdk-pin) still blocks G.1b.
The [four-caller reset checks](#g2-and-g3-complete-table-commands-and-measure-latency),
G.3 measurements and [final integration](#h-qualify-one-final-revision-and-close-milestone-6)
retain their own acceptance criteria.

##### Acceptance on the SDK pin

**Decision on 2026-12-30.** Keep G.1b and [account-wide recovery](#completion-evidence)
open. The [console report](../history/qualification/verification.md#console-qualification-on-the-sdk-pin--2026-12-30)
passed 24/70 comparisons. Keep the [earlier results](../history/qualification/verification.md#pinned-table-recovery-runs--2026-12-21)
on `cc8817bcc` separate, including both failed local console runs.

- [x] **[Receipt identity](../history/qualification/verification.md#signed-table-recovery-on-the-sdk-pin--2026-12-29).**
  The combined INSERT bound account operation 31 and data operation 12
  to partition 9 at `next_lsn` 11. Both terminal outcomes and the
  rejection controls passed. A split binding alone cannot establish a
  terminal Table result.
- [x] **[Model and implementation](../history/qualification/verification.md#table-routing-and-replay-on-the-sdk-pin--2026-12-29).**
  The review matched all 41 safety profiles, three conditional progress
  checks and 30 negative controls. Replays covered nine split traces,
  six additional memory histories, six disk histories and three process
  kills. Ordering, readiness and serialization controls remain model-only.
- [x] **[Core and callers](../history/qualification/verification.md#core-and-installed-sql-on-the-sdk-pin--2026-12-30).**
  All 18 contract validators, invariant and task coverage checks, native
  collection faults and SQL wire checks passed. All 30 installed cases
  passed through the console, PostgreSQL and MySQL including restart.
  That task alone cannot qualify the full `installation-ui` lane.
- [x] **[Recovery coverage](../history/qualification/verification.md#core-and-installed-sql-on-the-sdk-pin--2026-12-30).**
  The [34 storage and eight SQL tasks](#storage-repeat-acceptance),
  31 Table records and [installed SDKs](#sdk-pair-acceptance) cover the
  [five recovery groups](#g1b-acceptance) on the same source. The signed,
  ordinary SQL and parameterized SQL callers each recovered 11 outcomes
  with zero foreground Catalog appends and zero new decisions on retry.
  The [charge review](../history/qualification/verification.md#sql-account-charges-on-the-sdk-pin--2026-12-30)
  matched all 77 SQL usage observations.
- [ ] **Console regression gate.** Verify the source, clean tree, driver,
  helpers and executable hashes across `startup.jsonl` and
  `statements-0.jsonl` through `statements-4.jsonl`. Require fresh startup
  and two restarts, then five fresh installations with all 15 cycles on
  four CPUs. Check `report.json` against the [pinned budgets](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/performance/console/budgets.json)
  and six transcript digests. Require exit zero, completion and all 70
  comparisons passing (4 startup, 12 classes, 50 statements, 4 resources).
  In the same shell, reassess the saved run without overwriting it.
  Use `python3 -B tests/runner/launch.py tests/performance/console/gate.py --check-only --from-dir "$capture" --output "$review"`
  with a fresh review directory. Match every comparison and preserve
  every miss and incomplete attempt.
  Never recalibrate, drop slow samples or substitute a diagnostic run.
- [ ] **Closure.** Close G.1b and [account-wide recovery](#completion-evidence) together
  only when all required evidence passes on the pair.

If a check fails or lacks evidence, keep both items open. Identify the
first divergence, its owner and the smallest reproducer. Preserve the
original identities and private artifacts. Diagnose console misses by
metric and installation outside the qualifying run. A source fix requires
a new matching pair and fresh affected checks. Keep [G.2 and G.3](#g2-and-g3-complete-table-commands-and-measure-latency)
separate, including four-caller reset coverage and matched latency targets.

##### Fresh provisioning acceptance

- [x] **Accounting.** The [console controls](../../tests/performance/console/console_latency_test.py)
  separated failed attempts and repeated labels across phases. They
  rejected inconsistent spans, telemetry loss, missing fresh debug
  work, wrong profiles, altered captures and nonzero exits.
- [x] **Installed evidence.** The [second collection](../history/qualification/verification.md#fresh-provisioning-on-the-sdk-pin--2026-12-30)
  completed six fresh starts and twelve retained restarts. Each verified
  the expected readback. Restarts preserved installation identity, root,
  provisioning receipts and authorization steps. Independent calculations
  matched the operation counts and times. Replaying both collections
  reproduced both reports byte for byte.

##### Provisioning command acceptance

- [ ] **Accounting and isolation.** Use independent fixtures with known
  durations, repeated labels, interleaved unrelated requests and a
  supervisor retry. Reconcile each node attempt with its stages plus
  remainder. Subtract only immediate children. Keep client and server
  durations separate when their lifetimes overlap, especially after
  timeout. Never subtract timestamps from different processes.
  Reject ambiguous or missing links, duplicate records, malformed
  context, negative remainders, missing terminal outcomes and loss.
  Test the record, byte and nesting limits and a full sink. Overflow
  invalidates the measurement without blocking a command. Export only
  bounded aggregates. Keep raw identifiers, requests and keys private.
- [ ] **Recovery and refusal.** Exercise the [lost provisioning reply](../../tests/interfaces/installation/server_faults.py).
  Independently verify byte-identical replay, one accepted record and
  the original receipt. Require separate attempts and no second append
  on a duplicate. Force a conditional conflict and recheck current
  authorization on retry. Verify rejection before acceptance, exhausted
  retries and an interrupted observation without manufacturing success.
  Compare outcomes with diagnostics disabled.
- [ ] **Installed comparison.** Freeze ordinary and diagnostic ReleaseSafe
  binaries from one clean implementation commit. Run the
  [three alternating pairs](../../tests/performance/README.md#compare-fresh-provisioning-with-retained-starts)
  separately for each binary with CPUs 0–3, exclusive disk admission
  and no competing builds or proofs. Preserve both executable digests,
  driver and helper hashes, logging modes, host conditions, exits and
  transcript digests. Keep all failures. Require six fresh starts and
  twelve verified restarts per build. Compare like logging levels for
  overhead. The [startup checks](#fresh-provisioning-acceptance) and
  independent offline replay must agree. Retained starts can have zero
  provisioning commands.
- [ ] **Validation.** Run the [implementation gates](#validation-required-for-review-and-implementation)
  on committed HEAD. Keep the [70 original comparisons](#acceptance-on-the-sdk-pin)
  on the ordinary build. Diagnostic results cannot close G.1b, settle
  the 44 statement misses or establish a speedup.

##### Settings completion acceptance

- [ ] In the [installed terminal](../../tests/interfaces/sql_sessions/native.py),
  one Tab on `SET query.statement_t` inserts `query.statement_timeout` as
  one undoable edit. Exclude `query.statement_timeout_ceiling` because
  sessions cannot change it.
  Observe no submission, settings mutation or automatic retry. Both replies
  must be [complete and ready](../../contracts/SQL_SESSION_V1.md#assistance-coverage)
  with the same single candidate, draft, cursor, replacement range,
  `configuration_v1` resource, contract, generation and policy revision.
  Keep the per-request timeout and ten-second terminal expectation unchanged.
- [ ] Use the [editor peer](../../tests/interfaces/cli/console_editing.py)
  to delay validation, dismiss a request and change the draft or metadata.
  Join cancelled work before reusing the client. Connect the existing
  [settings fault proxy](../../tests/interfaces/sql_sessions/faults.py) to
  the [session fixture](../../tests/interfaces/sql_wire/gateway.py) only
  for page and continuation faults. Revoke inspection after buffering,
  change generation or policy between pages and exercise both the
  eight-candidate and 128-page bounds with controlled replies. Verify each
  fault fired. Stale, denied, failed or limited replies must never trigger
  automatic insertion. A failed read must report unavailability.
- [ ] If checkpoint writes change, use the [configuration](../../tests/interfaces/installation/server_configuration.py)
  and [gateway](../../tests/interfaces/sql_wire/settings.py) fixtures to verify
  68 fresh authority checks and zero checkpoint writes for two complete
  walks at an already confirmed, unchanged position. Advance the position
  at each guard separately and verify it survives reopen. A lower position
  must raise `AuthorityRollback`. Interrupt replacement before directory
  sync and restart with the same boot ID. Require fresh durability evidence
  before skipping a save. A failed checkpoint or history write must prevent
  disclosure and fence the owner. Recover pending indexes and verify the
  original reload outcome and generation before serving new work.
- [ ] Run `just test::console-history`, `just test::server`,
  `just test::sql-wire-gateway` and `just test::sql-sessions` inside
  `nix develop`. Require the uninstrumented clean `interfaces-sql` lane to
  pass all eight tasks on committed HEAD, including the [ordinary and
  parameterized decision checks](#local-table-recovery-acceptance). Record
  the current build's `TRUNCATE` results separately. Run the affected
  `core` and `installation-ui` lanes and the [required checks](#validation-required-for-review-and-implementation),
  including `server-sql-types` and the isolated console gate. Keep G.1b open
  until the full matrix passes on one matching source pair.

### Batch 9 — qualify one revision and promote supported behavior

Freeze one committed runtime revision, its pinned SDK source and matching
definitions/binaries. Execute the [completion criteria](#completion-evidence) and the matrix
below, retaining explicit component, installed, formal and deployment scopes.
A failure remains open; neither unioning historical passes nor testing an easier
replacement workload establishes this revision's completion.

| Gate | Required observation | Starting regression owners |
| --- | --- | --- |
| Declaration/policy | Validate/apply/inspect/change/recover; denied access, rename/DROP and original tokens | `catalog`, `direct-log-token`, `sql-log-declarations` |
| Stream/read/results | Producer deduplication; hot/sealed/reopened finite coverage; groups/WAIT/offset; empty/multi-batch/partial LIMIT/early-close; authenticated handoff and after-buffer revocation | `direct-workload-token`, `direct-workload-result` and signed Stream/SQL suites extended for 4a/4c |
| Queue/scheduling | Original claim, ACK/NACK/renewal, FIFO/predicates, deadline/wakeup races, exhaustion/DLQ and exact receipt recovery; timed-out waits never become background empty claims | `direct-table-service queues`, `sessions-log` installed profile, owner/maintenance tests |
| Admission uncertainty | Pre-binding failure versus lost binding reply; original token without observed operation ID; workload pending/closed/result distinctions after service replacement | SQL session fault driver and `direct-workload-token`, extended from #359's exact boundary |
| Mixed decisions | Faults at every prepare/decision/finalize boundary; savepoints; stale lease/current-policy guards; no half-visibility | `direct-state-transaction`, `direct-mixed-transaction`, `direct-queue-transfer`, `direct-automatic-queue-transfer`, `sql-transactions` |
| Retention/resources | Missing/corrupt objects, checkpoint/trim, open claims/preparations, larger-than-cache data, bounded allocation/work and reserved control | `local-storage-faults`, `storage-io-faults`, storage/native maintenance suites |
| Owned candidates and retained revisions | Registration/creation/mark/grace races, prepared barrier/decision/abort cleanup, no late recreation; multi-row candidates, independent fork pins and runtime roots survive changed collection | Transaction-record catalog/native tests, `local-catalog`, `managed-tables` and mixed-decision fixtures extended for runtime roots |
| Runtime/effects | Real handler/services, replacement, retirement, recorded destinations, no replay dispatch and retained unknown outcomes | `station`, actual SDK/example/connector/launcher suites, new transactional runtime schedules |
| Formal correspondence | Stream progress, multi-key Queue/lease/DLQ, mixed/runtime transitions with negative controls and stated progress assumptions | `transaction-workspace-model`, `queue-lease-transaction-model`, new concrete replay bridges |
| Performance | Matched Table targets; all required log profiles; saved/replacement Station comparison and measured budgets | `console-latency`, `log-runtime-baseline`, `station-turn-baseline` |
| Compatibility/inspection | Current-definition rejection, generated resource parity, old artifact refusal and authorized read-only inspection | Contract/binding fixtures, affected SDK families, Board, installed binaries and provider proofs |

Commands in the table are existing `just test::` recipes unless described as an
owner/profile. `sessions-log` is a profile of the existing SQL session driver,
not a newly invented task. Extend/register missing proofs with their owning
domain and independent oracle before claiming coverage. Run them inside the
pinned development shell. Preserve the underlying driver's actual options,
normal deadlines and existing failure fixtures.

During implementation run the smallest owning checks, then affected committed-
source `just ci clean --lane NAME` checks before pushing. Final closure uses the
repository's complete required lane inventory at the same revision, including
core/storage-query, formal, interfaces, SDK families, browser, installation and
launchers, plus explicit applicable provider/deployment checks outside those
lanes. An incomplete lane or unavailable provider proof is not a pass. Performance
runs remain separate from heavy qualification workloads.

Every PR, including a plan-only update, first runs the repository's independent
baseline gates from the root:

```sh
nix develop --command just check fast
nix develop .#docs --command just transit-docs::install
nix develop .#docs --command just transit-docs::check
```

The install command prepares dependencies; only the check supplies a handbook
pass. The fast gate includes source links but cannot replace the production
handbook build. For implementation review units, add the checks selected by the
actual diff before opening/updating the PR:

| Changed boundary | Required additions |
| --- | --- |
| Public types, saved work, wire/ABI or generated resources | `just check contracts` plus dependent package/caller checks and affected clean lanes |
| SQL wait/source/transaction, console, server or gateway startup | `just test console-latency-gate` in the pinned `ci-experience` shell and `just test server-sql-types`, plus owning installed workload/fault checks and `interfaces-sql` |
| SQL scalar or PostgreSQL/MySQL adaptation | The [SQL interface validation loop](../../tasks/README.md#sql-interface-validation), including `just test sql-wire-contracts` and `just test sql-wire-types` |
| Storage/participant/runtime behavior | Owning disk/fault/model checks, then affected `core`/`storage-query` and caller/installation/provider lanes; a unit test does not qualify replacement or physical recovery |
| Board/browser contracts or handbook behavior | `just transit-board::check` and affected browser proofs, or the [handbook browser proof](../handbook/README.md#validation-and-hosting) for navigation/rendering/hosting changes |

Run added commands inside their pinned Nix shells with locked dependencies.
Record commands, source/definition, outcomes and omissions in each PR. Rerun
affected gates after further edits; do not push/open/update a PR with required
checks failing or incomplete. Planning alone needs no runtime suite and provides
no runtime evidence.

For every delivered slice, update its public reference/component/contract owner:
Streams, SQL streaming/results, Station, state, callers, retention, storage,
connectors and inspection as affected. Put mechanisms/reasoning in their existing
Internals topics under the scientific standard; do not require a roadmap to
understand supported behavior. Reconcile stale broad unsupported statements with
actual executable scope, while preserving dated historical evidence.

**Final review artifacts:** capability and removal inventory; shared-definition
and generated-consumer inventory; source-attributed raw proof records; resource
budgets and comparative reports; public behavior/limits and explicit refusals;
and a checklist mapping every delivery exit and acceptance-matrix row to executed
evidence. Reconcile the earlier R0–R10 identifiers through
[planning provenance](../history/roadmap.md#m06), so no inherited obligation is
lost behind the changed numbering. Mark the milestone
and index `Completed` together only when no required behavior, consumer migration,
fault/provider schedule or performance gate remains open. This plan's link and
whitespace checks establish no runtime guarantee.

### Required acceptance matrix

| Scenario | Required oracle |
| --- | --- |
| Actor-origin and observer provenance (`C.1`) | Direct `Queue.enqueue` or unguarded SQL `ENQUEUE INTO` claiming an actor `call`/`reply`/`cancel` rejects (`row.execution == null`). A worker for `pid = 9` sharing principal `101` with `pid = 8` cannot forge `row.execution.pid == 8`. An actor turn (`row.execution != null`) cannot forge an observer `TMO1` or `SUP1` message. |
| Atomic request-reply and crash recovery (`C.2`) | Kill caller and callee workers at every `Runner.Point` (`begin`, `claim`, `input`, `acquire`, `dispatch`, `draft`, `staged`, `executed`, `decision`, `cleared`) and rotate worker keys. Replacement workers reconcile original `TXDEC1` decisions without re-running committed handlers, producing exact Table/KV state, one journal entry per turn, one reply and settled inbox `ACK`s. |
| Late/duplicate replies, cancellation and conflict retry (`C.3`) | Reply arriving after `TMO1` timeout or `Waiting.cancel` records `station.closed-reply.v1` and `ACK`s without invoking the handler callback; local host abort before `TXDEC1` leaves durable `Wait` open; concurrent caller enqueues during an active turn trigger clean optimistic `TransactionConflict` retry without setting `head.blocked`, while handler exceptions and poisoned reads enforce `.block_input` / `.stop`. |
| Scheduled timers, clock fences and idle parking (`D.1`) | `callWithTimer` fires `TMO1` only after authoritative `earliest_ms >= deadline_ms` with zero KV page scans; injected clock uncertainty/regression withholds `TMO1` without corrupting tickets; Observer crash between `TMO1` enqueue and ticket `ACK` deduplicates cleanly; `1,000` durable actors with `4` active pool slots hold `<= 4` resident `Runner`s (`<= 64 MiB` per active runner) and zero per-actor OS timers, waking within bounded `QueueWait` latency. |
| `Registry` rebinding and `Supervisor` stop-before-retry (`D.2`–`D.3`) | `Registry` enforces `Subject` `lookup`/`mutate` rights, `expected_revision` CAS and unregister tombstones; `Registry.route` delivers to the originally resolved PID even if `rebind`/`unregister` commits before callee consumption; `transit server` lifecycle service enforces Substrate `runtime_intent(.stopped)` and local `Gate.stopped` before bumping native `generation` and clearing `Actor.Head.blocked`, caps retries at `max_attempts` (`.exhausted`), refuses to resurrect `.retired` PIDs, and progresses on M3 `control` reserves while `data` is saturated. |

### H Qualify one final revision and close Milestone 6

Freeze **one committed runtime `HEAD` revision** and the exact SDK revision in
[`build/sdk-source.json`](../../build/sdk-source.json), with matching
`Growth.current_definition` and ReleaseSafe/Debug artifacts. Record both source
hashes, the definition, artifact identities and run links for each result.
Requalify any affected result when the frozen pair changes.

- [ ] **Execute the complete clean-lane and external deployment matrix:**
   Account for [all 13 clean lanes](../../tests/runner/suite.json).
   Transit owns `formal`, `core`, `storage-query`, `installation-ui`, `launchers`,
   `browser`, `interfaces-sql`, `interfaces-relational` and `interfaces-connectors`.
   [`transit-sdks`](https://github.com/spoke-sh/transit-sdks) independently
   qualifies `sdks-conformance`, `sdks-scripting`, `sdks-systems` and
   `sdks-managed` against the matching runtime. Preserve the explicit local
   [complete tier](../../tasks/README.md) for cross-repository verification.
   Keep [nightly and release workflows](../../build/README.md) independent.
   Run external Compose, Kubernetes/Substrate reference placement and pinned
   MinIO collection/recovery suites and every row in the
   [Batch 9 acceptance matrix](#batch-9--qualify-one-revision-and-promote-supported-behavior).
- [ ] **Run isolated final performance campaigns:**
   Execute `test::log-runtime-baseline` (all six core profiles + cold/group/delay/wait/expiry/offered-load extensions),
   the replacement `test::station-turn-baseline` comparison (both `128 B` and
   `> 256 B` / `> 4` keys), `console-latency-gate` and matched `G.3` Table
   latency campaigns in dedicated measurement windows with zero overlapping
   builds or fault suites.
- [ ] **Promote documentation and close trackers:**
   Promote final supported behavior and exact limits to the handbook references,
   component READMEs and `contracts/`, record commands/hashes/raw reports in
   `docs/history/qualification/`, and update
   [Milestone 6](06-streams-queues-and-durable-runtime.md),
   [the roadmap index](README.md) and linked issues (`#125`, `#127`, `#76`,
   `#211`) to `Completed` together.

**Exit:** every delivery exit, completion criterion and acceptance-matrix row
maps to executed, source-attributed evidence for that frozen source set, including
the reconciled inherited R0–R10 obligations, with zero unexplained legacy Station
survivors or open required gates. A failed latency target or unavailable M7/provider
proof keeps M6 open; changing scope requires an explicit roadmap decision.

### Validation required for review and implementation

Before opening or updating any PR—including this plan—pass all three baseline
gates from the repository root:

```sh
nix develop --command just check fast
nix develop .#docs --command just transit-docs::install
nix develop .#docs --command just transit-docs::check
```

Implementation PRs add the owning checks below inside `nix develop` (using
`.#ci-experience` for the console latency gate):

| Changed boundary | Required checks and evidence |
| --- | --- |
| Shared transaction batching, claim `release` & private runner (`B`) | `just test direct-state-transaction`, `direct-mixed-transaction`, `station-transaction`, `local-data-collection`, standalone Zig SDK build gate, and `test::station-transaction-baseline` / `test::station-turn-baseline` |
| Stream/Queue baselines & collector pressure (`A`, `E`) | `just test direct-table-service`, `direct-workload-token`, `direct-workload-result`, `direct-queue-transfer`, `direct-automatic-queue-transfer`, `local-native-collection`, `local-data-collection`, `tier-data-collection`, `queue-lease-transaction-model` and `test::log-runtime-baseline` |
| Station calls, timers, names, supervision & connectors (`C`–`F`) | `just test station`, `station-transaction`, `direct-mixed-transaction`, `server-activation`, `server`, `server-faults`, `server-applications`, `server-application-faults`, HTTP/gRPC/Flight connector fault suites, affected `sdks-*` lanes in `transit-sdks` and `launchers::{local,compose,reference}::test-station` |
| Public wire/ABI/stored definitions (`B`–`G`) | `just check contracts`, foreign/missing-definition rejection tests and all dependent SDK/browser/caller checks |
| Token routing model and replay (`G.1a`) | `just test::write-lifecycle-model`, `python3 -B tests/runner/launch.py tests/verification/check.py`, `python3 -B tests/runner/test_task_coverage.py`, `just test catalog`, `storage` and `direct-workload-token`. Preserve configuration hashes, state and edge counts, complete failing traces and replay results. Run the affected `formal`, `core` and `storage-query` lanes |
| Table decision and recovery (`G.1b`) | Repeat G.1a against the combined implementation. Run `just test wal-model`, `resident-owner-cache-model`, `object-publication-model`, `local-catalog`, `local-data-collection`, `direct-table-service`, `direct-mixed-transaction` and `node-concurrency`. Extend [SQL-WRITE-02](../../tests/verification/invariants.json) with the [installed schedules](#g1b-acceptance) and retain proof that each fault fired |
| Offline startup attribution (`G.1b`) | Run `python3 -B tests/runner/launch.py tests/performance/console/console_latency_test.py`, the [paired installed workload and replay](../../tests/performance/README.md#compare-fresh-provisioning-with-retained-starts) and `just ci clean --lane core` on committed HEAD |
| Provisioning commands (`G.1b`) | Include the offline controls and [installed comparison](#provisioning-command-acceptance). Run `just test NAME` for `telemetry`, `node-concurrency`, `growing-service`, `server-logging`, `server-single-executable`, `server-faults` and `server-sql-types`. Run `nix develop .#ci-experience --command just test console-latency-gate` on the ordinary build and the `core`, `storage-query` and `installation-ui` clean lanes |
| Table commands and SQL (`G.1b`–`G.3`) | Include the Table decision and recovery checks above. Run `just test sql-sessions`, `sql-history`, `sql-transactions`, `transaction-decision-model`, `transaction-workspace-model`, `server-sql-types`, [SQL interface validation loop](../../tasks/README.md#sql-interface-validation) (`sql-wire-contracts`, `sql-wire-types`), `nix develop .#ci-experience --command just test console-latency-gate` and matched `console-latency` runs |
| Board read-only inspection (`F`) | `just transit-board::check` and affected browser inspection proofs |
| Pre-push & final closure (`A`–`H`) | Run affected `just ci clean --lane NAME` gates against committed `HEAD` per PR. [H](#h-qualify-one-final-revision-and-close-milestone-6) requires the complete matrix across both repositories and external deployments |

Use final PR contents as the validation basis, keep performance runs isolated
from heavy builds and fault suites, and report incomplete or skipped checks
explicitly. Validating this documentation plan establishes no new runtime
evidence.

### Failure and resource acceptance matrix

| Schedule | Required observation |
| --- | --- |
| Abort or lose the actor's common-decision reply | A proved abort publishes no state/journal/intent/ACK; uncertainty is resolved through the original transaction. A committed intent appears once, with its original provenance. |
| Lose effect-admission/authorization reply; restart with a new generation/key | One immutable admission mapping and attempt identity. No replacement host dispatches an already authorized attempt merely because its Queue lease was redelivered. |
| Peer acts, then connection or worker dies before durable completion | Preserve unknown or the actually accepted terminal evidence. Retry/status/cancel requires explicit policy and a separately recorded authorized attempt. Peer request counters expose duplicate sends. |
| Race lease expiry, revocation, timeout, cancellation and late response | Stale workers cannot settle Queues or advance state; previously accepted database decisions still finalize. Current rights gate fresh dispatch/disclosure; terminal closure cannot reopen. |
| Crash during capture seal, native observation, reply or consumer release | No missing chunk becomes an empty chunk, no prefix becomes complete, no capture-only success bypasses effect closure, and no unresolved hold is collected. |
| Alter/drop/reuse a query source name; interrupt upload, pin acquisition or result delivery | Frozen source identity/cut persists; original upload and pin operations recover; incomplete results remain incomplete and cleanup never creates a replacement query. |
| Deny reads after buffering; corrupt/miss a chunk or terminal record | Current-authorized reads fail explicitly without disclosing buffered rows, secrets or fabricated complete coverage. Include empty results and metadata reads. |
| Enqueue at waiter registration, exhaust active slots, drop transport and shut down | Eligible work remains discoverable; no lost wakeups or unjoined tasks. Control/recovery capacity progresses under data saturation. |
| Grow history and hold old captures while checkpoint/collection run | Durable cardinality grows without resident arrays; measure peak resident memory, request/page budgets and post-warmup allocations. Retained dependencies survive; explicitly eligible objects eventually collect. |

Keep byte/row/chunk, attempt, deadline, active worker and memory limits in the
owning contract and deployment configuration. Reuse bounded scratch and owned
outputs; do not buffer a whole transcript or retain pointers into reused pages.
Measure the cost of each commit, admission, authorization and read separately.
The earlier ~6-second private Station turn median remains a source-specific
baseline, not an acceptable connector latency target or a new result.

### Verification and documentation delivery

Every implementation unit updates its public reference/component owner and
exact contract with executable behavior and limits. Use the existing current-v1
hard-cutover policy, regenerate schemas/ABIs/signing fixtures, and reject missing
or foreign definitions before execution. No automatic reinterpretation, storage
reset, fallback decoder or public dual-engine option is part of this plan.

For this documentation change and every PR, run from the worktree root:

```sh
nix develop --command just check fast
nix develop .#docs --command just transit-docs::install
nix develop .#docs --command just transit-docs::check
```

During implementation, select owning tasks from
[`tasks/test.just`](../../tasks/test.just) and
[`suite.json`](../../tests/runner/suite.json); new schedules must be registered
and executed, not represented by proposed command names:

| Boundary | Existing regressions and additional proof |
| --- | --- |
| E1–E2 authority, transactions and storage | `just check contracts`; `just test authorization`, `direct-mixed-transaction`, `station-transaction`, `direct-workload-token`, `direct-workload-result`, `local-data-collection` and affected MinIO collection tests. Add original effect-admission and capture/hold fault schedules plus finite-model negative controls with concrete owner replay. |
| E3–E4 connectors | `just test http-transport`, `http-worker`, `grpc-worker`, `grpc-faults`, `grpc-control`, `flight-outbound`, plus owning Exchange/SOURCE-import component and process-fault checks. Extend actual binaries/independent peers to exercise the transactional composition. Legacy passing fixtures alone do not qualify it. |
| E5 captured queries | `just test public-query`, `unified-query` and affected Table/query/retention tests. Keep native Document regressions until their replacement qualifies; add direct Table/KV original-pin, cancellation, revocation and incomplete-result schedules. |
| E3/E6 server integration | `just test server`, `server-faults`, `server-applications`, `server-application-faults`, `server-sql-types`; run `nix develop .#ci-experience --command just test console-latency-gate`. Extend installed single-executable/worker-replacement and waiter shutdown tests. |
| F/G/H | Follow the [integration validation matrix](#validation-required-for-review-and-implementation), including affected SDK/browser/SQL-wire gates and deployment profiles. |

The comma-separated entries above are separate `just test NAME` invocations.
Before pushing implementation, run affected committed-HEAD clean lanes:
`formal`, `core`, `storage-query`, `interfaces-connectors`, `installation-ui`
and any dependent SQL, SDK, browser or launcher lanes selected by the final diff.
H requires all 13 lanes across both repositories and the external profiles.

Run performance campaigns in isolated measurement windows without concurrent
builds or fault suites. Preserve failures, original identities, exact counts,
coverage, hardware/configuration and raw records. Publish executed evidence to
the [qualification ledger](../history/qualification/README.md); a documentation
check, model result or successful dependency install establishes no installed
connector or milestone qualification.

## Delivered scope and evidence

The [merged settings build review](../history/qualification/verification.md#merged-settings-build-and-table-recovery--2026-12-23)
established the [direct and SQL observations](#merged-build-acceptance)
on `7ba7b8941`. After the disk admission change the
[complete storage and SQL pair](../history/qualification/verification.md#table-recovery-and-complete-storage-schedules--2026-12-25)
passed on `5b30b916a`. The [saved-run verifier](../../tests/storage/README.md#verify-saved-table-recovery-runs)
accepted all 42 tasks and rejected each incomplete pair. The
[installed SDKs](#sdk-pair-acceptance), [formal, core and installed SQL checks](../history/qualification/verification.md#core-and-installed-sql-on-the-sdk-pin--2026-12-30)
passed on that source. [G.1b](#matching-definition-qualification) remains
open on [console latency](#console-failures-on-the-sdk-pin).
[G.2](#g2-and-g3-complete-table-commands-and-measure-latency) still needs
its four-caller reset checks.

The 2026-11-21 completion review
reconciles remaining work at `origin/main` revision `aa52980ad`. Units A/B landed
in PR #471 (12-profile log baseline, actor/DLQ/GC pressure, shared batching and
claim-read release). PR #475 (`1fab91d7c`) implemented Units C/D's
[transactional calls, timers, names and supervision](06-streams-queues-and-durable-runtime.md)
behind the internal API boundary. Preserve their source-specific proof limits
and final integration obligations.

The original 12–14 review units included capture storage and the installed
HTTP journey. E1 (`ff62ed8fa`) implemented committed Queue effect admission
and the private recovery adapter. The
[E6 activation proof](#e6-server-activation-and-unit-f-removal-handoff) closes
the [connector and captured-query units](#e1e6-connector-and-query-units).
M6 remains **In Progress** through the public cutover, independent Table work
and final qualification listed [below](#delivered-units-and-remaining-effort).

The private Station review of 2026-11-11
records **Batch 5: one private transactional Station behavior**. The native
actor execution guard, retained turn recovery, real Table/KV handler and
installed worker-replacement proofs are implemented. The
[executed qualification](../history/qualification/runtime.md#private-transactional-station-behavior--2026-11-12)
and [retained performance comparison](../history/qualification/performance.md#private-transactional-station-comparison--2026-11-12)
keep the tested sources and limits explicit. Broader actor-population/collection
qualification and turn cost remain open; public service/consumer migration
remains Batches 6–7.

### Implemented ownership and later consumer cutover

The [private package composition](../../packages/zig/transit-station/README.md#private-transactional-behavior-composition)
implements the neutral execution condition and one detached Table/KV behavior.
Its public authority is the current native PID; the declaration and progress row
are data. No public Station selector or SDK action exposes this composition.
The current-v1 definition changes to
`cca0376c55733fd553a43a187fee9e8c379ab1b14007009a06bfcab3a517fec2`
(`transit.v1.native-transaction-execution.2026-11-11`). Signed outer request
prerequisites and persisted BEGIN conditions are required nullable fields;
missing old fields do not acquire the current definition implicitly.

| Existing owner / stored boundary | Replacement and remaining contract | Consumers and required handoff proof |
| --- | --- | --- |
| [GenServer](../../packages/zig/transit-station/src/GenServer.zig), [native Turn](../../packages/zig/transit-station/src/Turn.zig), native mailbox/view/state records | Private Actor declaration (`STA1` within protected `SOR1`), control KV discovery, ordinary transaction workspace and `TXDEC1`; native ownership remains authoritative | Public Station host, bindings, every language SDK and ledger/work-items examples require one coherent Batch 7 cutover. Installed pending/decision recovery must precede removal of native turn persistence |
| [Frame](../../packages/zig/transit-station/src/Frame.zig), [Waiting](../../packages/zig/transit-station/src/Waiting.zig), [Registry](../../packages/zig/transit-station/src/Registry.zig), [Supervisor](../../packages/zig/transit-station/src/Supervisor.zig) | Batch 6 correlations, authenticated actor-origin evidence, durable calls/replies, waits, timers, names and supervision over declared data | Duplicate/late replies, receiver replacement, timer registration/expiry, saturation and joined shutdown remain distinct from generic Queue rows |
| [Station Table reader](../../packages/zig/transit-station/src/TableReader.zig), [Table write](../../packages/zig/transit-station/src/TableWrite.zig), [Query](../../packages/zig/transit-station/src/Query.zig) and framework block records | Use direct Table/KV and query owners for replacement consumers; preserve the separate Catalog `DirectTableBridge` | Migrate old private Table consumers and their retained-reader/publication proofs before removing their formats; the new handler does not migrate existing stored framework data |
| [Document service](../../packages/zig/transit-station-document/README.md) and native Document records | M7 C4/C5/C7 supply public lifecycle, partition-aware transaction participation and consumer replacement | Document workers, query adapters, connectors and installation must pass those gates; a Table-backed SQL Document does not substitute |
| [Station bindings](../../packages/zig/transit-station-bindings/README.md), [host](../../apps/transit-station-host/README.md) and language SDKs | Generated current-v1 definitions change together now; public handler APIs remain native until Batch 7 | Shared conformance and scripting/systems/managed lanes preserve current consumers. Future changes must move API, ABI, fixtures, examples and documentation together |
| [Delivery](../../apps/transit-query-host/README.md), Station HTTP/gRPC connectors and captured effect records | The private runner publishes an immutable output intent only. Batch 6 supplies dispatch, destination/correlation and original remote-outcome recovery | Duplicate dispatch, replay, cancellation and uncertain remote outcomes need connector-specific qualification before courier removal |
| [Runtime controller](../../apps/transit-runtime-controller/README.md), provider bindings and installation | Native code/workload/generation conditions already fence data publication; provider observations remain physical lifecycle evidence | Managed activation, worker scheduling and bootstrap/replacement profiles need their own installed proofs before public activation |

The [installed runner driver](../../tests/runtime/station/transactional.py),
[decision model](../../tests/verification/models/README.md#finite-transaction-decision-model)
and [comparison](../../tests/performance/load/station_turn.md#private-transactional-comparison)
keep their own execution scopes. Current behavior and numeric limits live with
the package and handbook, while executed results belong in qualification history.
Broader actor scheduling, automatic accepted-claim payload release, native-origin
call correlation and public replacement remain later work; M6 stays In Progress.

The executed [runtime qualification](../history/qualification/runtime.md#private-transactional-station-behavior--2026-11-12)
and [retained comparison](../history/qualification/performance.md#private-transactional-station-comparison--2026-11-12)
record the tested sources, failures, recovery boundaries and measured cost.

### Implementation status

The shared read boundary is implemented in `DirectTransactionReader` and
`Transaction.Read`, exposed through `Context.readTransaction` and native
`Transaction.read`. Station's private KV/Table helpers consume it. The independent
transaction proof has its own executable and a transitive Station-import gate.
The [current caller guide](../../packages/zig/transit-data-client/docs/transaction-reads.md)
owns supported semantics; the design and acceptance matrix below retain the
reviewed scope. No wire or persisted definition changed.

Catalog and data-client package tests, runner ownership controls, the fast checks,
handbook check, independent Table/KV and mixed Stream/Queue journeys, and all 18
Station schedules pass. The [scoped qualification account](../history/qualification/transactions.md#shared-owned-transaction-reads--2026-11-12)
records source identities, faults, memory observations and limits. Clean lane
results are separate PR evidence; these installed checks do not complete unit B
or the wider runtime replacement.


**Source basis:** `origin/main` at `f31673bbd` (`2026-11-19`), shared definition
[`f311e893f8d2f4c21f426790172fadfebe7eb2364615eb1566c09f11d39bb0bb`](../../packages/zig/transit-protocol/src/Growth.zig)
(`transit.v1.multi-schema-application-bindings.2026-11-18`). Since the
earlier completion review was drafted at
`c1f2680d9`, `main` has merged:

- [PR #471](https://github.com/spoke-sh/transit/pull/471) (`70dc36d57`):
  Milestone 6 **Units A and B**—shared 1–16 statement transaction batching
  (`stage_batch`/`batch` and `Transaction.write_batch`), recoverable claim
  payload-read closure (`QueueRead.Release` and `Runner.releaseClaimRead`),
  direct `KV.singlePutRevision`, workspace `TableReader` reuse across read-only
  turns, 12-profile [`log-runtime-baseline`](../history/qualification/performance.md#batched-transactional-station-comparison-and-12-profile-streamqueue-baseline--2026-11-18),
  actor/DLQ/GC pressure checks, and a 49.9% median / 56.6% p95 private Station
  turn reduction (`6,018.2 ms` / `8,355.6 ms`).
- [PR #472](https://github.com/spoke-sh/transit/pull/472) (`e74343063`):
  multi-schema application bindings.
- [PR #473](https://github.com/spoke-sh/transit/pull/473) (`616c2d266`):
  nightly launcher build-budget adjustment.
- [PR #474](https://github.com/spoke-sh/transit/pull/474) (`f31673bbd`):
  standalone `transitc` repository extraction.

Milestone 6 remains **In Progress**. Keeping these transactional call and
service modules behind `transit-station`'s internal transactional boundary and
`transit server`'s explicit service manifest avoids churning the 11 language
SDKs before **Unit F**'s single public consumer cutover.

### Delivered units and remaining effort

The previous estimate of 6–8 reviews grouped G.1 design and implementation.
The [proposed sequence](#execution-checkpoints) separates those decisions
and groups F into three reviews. G.1a has executed model and replay evidence.
Seven implementation reviews remain subject to G.1b recovery feasibility,
available capacity and the joint Document handoff with M7.

| Unit | Track | Deliverable | Review units remaining | Status or entry gate |
| --- | --- | --- | ---: | --- |
| **A** | 1 | Log baselines and actor/DLQ/GC pressure | 0 | Delivered in #471; retain source-specific evidence |
| **B** | 1 | Shared batching, claim-read release and turn-cost reduction | 0 | Delivered in #471 |
| **C** | 1 | Authenticated transactional calls and replies | 0 | Implemented in #475; internal API |
| **D** | 1 | Timer Queue, Registry, Supervisor and server services | 0 | Implemented in #475; carry installed acceptance gates into integration |
| **E** | 1 | Original effect admission, capture, connectors, retained queries and activation | 0 | [E1–E6 complete on local disk](#e6-server-activation-and-unit-f-removal-handoff) |
| **F** | 1 | Public ABI/11-SDK/example/Board cutover and legacy deletion | 3 | F.1 and F.2 can stage now. F.3 needs M7 C4/C5/C7 |
| **G** | 2 | Single-WAL Table commit, TRUNCATE and SQL latency | 3 | Finish [G.1b qualification](#g1b-acceptance) on its pinned definition alongside G.2, then measure G.3 with M8 |
| **H** | Closeout | One-revision full qualification and public documentation | 1 | F and G complete |
| **Total** | | Remaining M6 implementation reviews, excluding M7 implementation | **7** | Re-estimate F against the M7 handoff |

---

### E1 implementation for review

The first implementation unit adds committed Queue effect admission to the
installed service, deterministic native authority, shared catalog client and
private transactional Station adapter. The service reads the retained original
Queue selection and verifies its stored transaction origin and row digest before
admission. A permanent source mapping resolves the original effect across lost
replies and owner replacement, including after terminal effect collection.
Current Queue and native rights still gate admission and disclosure. The
[native contract](../../contracts/TRANSIT_V1.md#committed-queue-effect-admission)
owns the exact proof, identity, recovery and retention rules.

This replaces the source definition above with
`ad3bc9aef1bc97a05c8a1ce5ea511a1d5185ebbb00f256eeec1ef287517e83ff`
(`transit.v1.committed-queue-effect-admission.2026-11-21`) through the current-v1
cutover. Schemas, bindings, signing fixtures and consumers change together;
existing installations require their matching build for recovery.

The new schedules cover core admission/recovery, installed disk source
verification and revocation after buffering, and the private Station `large`
case's saved original across node replacement. The PR records executed gates
and failures; this implementation entry is not a final common-revision or
milestone qualification claim.

At E1, capture publication, durable pending directories and source/capture
holds remained consumer obligations. The adapter alone could neither save
originals, ACK scheduling inputs nor dispatch network effects. E2–E6 took up
these obligations while existing native-turn Exchange consumers stayed
supported pending F.

### E2.1 offline records and recovery model

The [private transactional Exchange module](../../packages/zig/transit-exchange/src/transactional/root.zig)
implements bounded canonical records, incremental byte/cut coverage and a pure
transition model using only `transit-protocol`. The
[contract](../../contracts/STATION_EXCHANGE_V1.md#offline-transactional-capture-records)
owns exact encoding, atomicity/authority obligations and the E2.2/E2.3 handoff.
The public profile and shared native definition are unchanged.

Executed component checks include the full Exchange package tests and
`test::exchange-transactional`: independent Python canonical/hash fixtures,
four explicit success/failure/replacement traces, changed-identity/corrupt-cut
controls, checked overflow and 16 MiB incremental capture using bounded scratch
and output. The fixture generator, task-ownership regressions and CI runner
controls pass. The implementation PR records final baseline/clean-lane results;
these component checks do not establish disk, installed authorization or GC proof.

E1 source reconciliation identifies the original-attempt/replacement/collection
case in [core tests](../../packages/zig/transit-core/src/growing_test.zig), physical
admission/completion faults in the [installed direct service driver](../../tests/storage/tables/direct_table_service.py),
and the private behavior replacement schedules in
[`station-transaction`](../../tests/runtime/station/transactional.py). E2.1 reuses
E1's exact neutral commitment and source types; its byte fixtures do not substitute
for those installed schedules or close E1 acceptance.

The remaining seam is concrete: generic SOR1/CPR1 storage and pending discovery
exist, but atomic Stream append/metadata publication, per-token hold/count
updates, exact retained reads and graph registration still need their Exchange
composition. Model restoration is an in-memory serialization test; no worker,
public SDK or installed capture path is activated by this slice.

### E3 installed transactional HTTP checkpoint

[Private transactional HTTP](../../packages/zig/transit-station-http/src/transactional/root.zig),
[`transit-station-http-worker`](../../apps/transit-station-http-worker/main.zig)
(`profile: "transactional_http_v1"`), `transit server` (`external.courier: false`),
and [`just test::http-transactional`](../../tests/runtime/effects/http_transactional.py)
close **Checkpoint 1: One recoverable HTTP effect** without changing
`Growth.current_definition` or churning the 11 public language SDKs before Unit F:

- The internal transactional caller stages and seals request chunks with a
  `.caller` hold over `transit_exchange_storage`, then commits five KV keys, one
  `BYTEA` Table row, a 1,024-byte value, inbox `ACK`, journal, correlated
  `Wait.Record` and `Intent.Record` (`transit.station.http.intent.v1`) in one
  `DirectTransaction`; pre-commit `SIGKILL` aborts cleanly with zero outbox rows.
- `Executor` recovers active captures across worker principal/key and
  `generation` rotation (`101 -> 102 -> 101`) and `transit server` `SIGKILL`
  restart, coordinates committed-Queue `admit_effect` across dropped replies and
  unexpired pre-`ACK` leases, gates single-attempt HTTPS/TLS sends with
  `Transport.WriteGate` and private secret resolution, captures `HTT1`/`HTO1`/`HTC1`,
  and atomically commits `Model.completed = true` with the execution-fenced
  `STE1` `.reply` (`Intent.Completion`).
- Executed schedules prove `peer_counts == {"/orders/ok": 1, "/orders/hang": 1}`
  across lost `admit_effect`, `observe` and completion-settlement replies,
  mid-flight `SIGKILL` after peer receipt (`closed_unknown` with zero resend),
  pre-admission policy and credential rejections (`not_dispatched`), unattempted
  caller termination (`cancelled`), and offline secretless `Replay.readExchange`
  followed by `.caller` hold release and multi-principal pin retirement.

### E4 finite RPC, Flight and SOURCE consumer migration

[Private transactional gRPC](../../packages/zig/transit-station-grpc/src/transactional/root.zig),
[`transit-grpc` `WriteGate`](../../packages/zig/transit-grpc/src/root.zig),
[`transit-station-grpc-worker`](../../apps/transit-station-grpc-worker/main.zig)
(`profile: "transactional_grpc_v1"`),
[private transactional Flight replay](../../packages/zig/transit-station-flight/src/transactional/root.zig),
[private transactional SOURCE import](../../packages/zig/transit-source-import/src/transactional.zig),
[`just test::grpc-transactional`](../../tests/runtime/effects/grpc_transactional.py),
[`just test::flight-transactional`](../../tests/interfaces/flight/flight_transactional.py)
and [`just test::source-capture`](../../tests/catalog/source_capture_process.py)
complete Unit E4 without changing `Growth.current_definition` or churning the 11
public language SDKs before Unit F:

- `transit_station_grpc_transactional` and `transit-station-grpc-worker`
  (`transactional_grpc_v1`) stage canonical `Request.provenance`, `GRB1` batch
  parts (including 0-byte empty protobuf messages) and canonical
  `Policy.Prepared` JSON over `transit_exchange_storage`, commit `Intent.Record`
  atomically with five KV keys, one `BYTEA` Table row, a 1,024-byte value, inbox
  `ACK`, journal and `Wait.Record`, enforce post-connect HTTP/2 `WriteGate`
  revalidation and private secret resolution, capture `GRH1`/`GRM1`/body
  parts/`GRS1`/`GRT1`/`GRO1`/`GRC1` across all four shapes (`unary`,
  `server_streaming`, `client_streaming`, `bidi`) and non-OK status `7`
  (`PERMISSION_DENIED`), recover across dropped `admit_effect`/`observe`/completion
  replies, worker rotation and `transit server` `SIGKILL` replacement with
  `external.courier: false`, settle `closed_unknown` with zero resend, and pin
  root captures via `.descendant` holds during explicit idempotent `.retry`
  followups (`ExchangeDependency` until child completion releases the hold).
- `transit_station_flight_transactional` executes TLS PyArrow `DoGet` through
  the real `transactional_grpc_v1` worker and reconstructs all six Arrow IPC
  batches / 41 full-width `int64`/null rows after peer shutdown, secret deletion
  and `transit server` `SIGKILL` restart, followed by `.caller` hold release and
  capture retirement.
- `transit_source_import_transactional` (`SHT1` / `SHTP`) streams sealed
  `transit_exchange_storage` HTTP captures through two bounded passes and an
  independent `.consumer` `StreamRead` hold into protected `source_capture`
  Stream storage, surviving 7 `SIGKILL` boundaries (`reservation`, `hold`,
  `readiness`, `seal`, `decision`, `release_pending`, `release_accepted`) on a
  4 MiB capture against a live `transit server` (`external.courier: false`)
  within the 7 MiB data and 2 MiB adapter memory budgets while leaving SQL
  `SOURCE` polling and activation uninstalled.

### E5 retained Query migration

[`DirectKV` retained snapshot/scan delegation](../../packages/zig/transit-catalog/src/DirectKV.zig),
[Station-free retained Query storage/execution](../../packages/zig/transit-query-direct/src/retained/root.zig)
(`transit_query_direct.retained`),
[transactional Queue activation](../../packages/zig/transit-query/src/transactional/root.zig)
(`transit_query_transactional`),
[`transit-query-host` `transactional_query_v1`](../../apps/transit-query-host/main.zig)
and [`just test::query-transactional`](../../tests/query/execution/query_transactional.py)
complete Unit E5 without changing `Growth.current_definition` or churning the 11
public language SDKs before Unit F:

- `DirectKV` and `DirectKVClient` add `capture_pin` (`exact` and `current`
  frontier selection, refusing `transit.secret_references` under
  `DirectReadDelegation`), `snapshot`, `read_authority` across
  `RENAME`/`DROP`/name reuse, bounded 1–8 entry lexicographic prefix `scan` with
  `after` cursor validation, `closeOriginalPin` and `DirectReadDelegation` /
  `DirectReadDelegation.Closure` verification.
- `transit_query_direct.retained` (`Records`, `StreamStaging`, `Upload`, `Pin`,
  `Source`, `Capture` and `Result`, compiled with zero `transit_station*`
  dependencies) stages chunked `Bundle` uploads and 64 KiB Arrow result segments
  onto a catalog-declared `DirectStream` (`retention.max_age_ms == null`) with
  point-revision-guarded `DirectKV` state, permanent upload/job/pin-owner
  tombstones, strict `acquiring` -> `acquired` -> `closing` -> `closed` pin
  ordering across single-Table, direct-KV (`raw_kv` and `typed_kv`) and
  multi-Table `independent_table_snapshots` plans, explicit native `Document`
  refusal (`unsupported_document_source`) for the joint M7/F cutover, and
  mandatory pre- and post-buffer live `read_authority` checks across metadata,
  empty, row and terminal pages (zeroing temporary Arrow buffers on post-buffer
  revocation).
- `transit_query_transactional.Executor` and `transit-query-host`
  (`role.transactional_query_v1` in `step`, `drain` and `QueueWait`-driven
  `service` mode) drive active jobs and `work_queue` claims (retaining
  in-flight `PendingClaim` leases across transient authority retries) and
  deliver correlated `STE1` `.reply` completions in a single-Queue
  `DirectTransaction` against a real `transit server` with `external.courier: false`.
  Independent disk, DDL and HTTP-proxy fault schedules verify exact multi-page
  results across Table `INSERT`/`RENAME`/`ALTER`/`DROP`/name-reuse and KV
  `put`/`remove`/`RENAME`/`DROP`/name-reuse, dropped Table/KV pin and release
  replies, worker/requester credential rotation with
  `DirectReadDelegation.Closure`, mid-capture cancellation, all four post-buffer
  revocation hooks with zeroed buffers and zero `SafeAllocator` leaks, and
  `StreamRead` pin release on upload/job retirement alongside finite-age
  `payload_stream` rejection and permanent tombstone enforcement.

### E6 server activation and Unit F removal handoff

[`StationServices.zig`](../../apps/transit-cli/server/StationServices.zig),
[`StationRole.zig`](../../apps/transit-cli/server/StationRole.zig),
[`DiskWal.zig`](../../packages/zig/transit-storage/src/DiskWal.zig) (8-slot LRU
partition descriptor retention), bounded `QueueWait` / `max_active_slots` / paged
recovery discovery across
[`transit_station_http_transactional`](../../packages/zig/transit-station-http/src/transactional/Executor.zig),
[`transit_station_grpc_transactional`](../../packages/zig/transit-station-grpc/src/transactional/Executor.zig)
and [`transit_query_transactional`](../../packages/zig/transit-query/src/transactional/Executor.zig),
and [`just test::server-activation`](../../tests/runtime/station/server_activation.py)
complete Unit E6 (closing Unit E and **Checkpoint 2**) at unchanged
`Growth.current_definition`
(`dd6352c075f480dabbc2d1349cc79c9a5c85687ecafd33055d6a2d56f28251d0`):

- `transit server` (`external.courier: false`, with zero `courier.seed`,
  `courier.json` or `courier` child process) supervises `http_worker`,
  `grpc_worker` (gRPC + outbound Arrow Flight) and `query_worker` alongside
  transactional `observe` and `lifecycle` services in one `station.file`
  manifest. It checks current native and catalog access and readable TLS and
  credential files at startup, then probes access periodically.
- The [installed server proof](../history/qualification/runtime.md#server-hosted-transactional-worker-activation-queuewait-and-saturation--2026-12-16)
  records idle traffic, CPU use and first-work latency for all five services.
  The three-second sample shows unchanged observed WAL, KV and Queue positions
  and no native command writes or legacy delivery polls.
- Four HTTPS requests exercise two occupied slots and worker loss mid-dispatch.
  The interrupted request closes as `closed_unknown`. In a separate restart,
  nine active captures span two `HTAC` pages. The peer sees each request once.
  The schedule also covers waiter exhaustion, delayed visibility, disconnect,
  credential rotation, joined shutdown and retained restart. Under ordinary
  data saturation, reserved Queue, Stream, Table, KV and transaction recovery
  operations complete with zero control refusals.
- The source-verified [Unit F removal and handoff inventory](#unit-f-producer-consumer-symbol-contract-and-fixture-removal-inventory)
  is attached under Unit F; Track 2's independent Unit G (`G.1`) and staged Unit
  F / M7 `C4`–`C7` integration proceed next.

### Delivered foundation and remaining gaps

The [calls and services slice](06-streams-queues-and-durable-runtime.md) has
implemented its five units: authenticated log origin, transactional calls and
replies, Timer Queue observation, Registry/Supervisor and server service hosting.
These remain behind the internal transactional boundary. The public Station
API, SDKs and several installed consumers still use native turns. Preserve the
slice's installed fault and performance acceptance obligations; its implementation
status does not establish the final common-revision pass.

| Boundary at the source revision | Evidence and implication |
| --- | --- |
| Shared transactions and private Station | [`transit-data-client`](../../packages/zig/transit-data-client/README.md) and [`transactional/Runner.zig`](../../packages/zig/transit-station/src/transactional/Runner.zig) already own batching, original recovery, inbox ACK and state/journal/output composition. Reuse them; do not implement another transaction runner. |
| Effect admission | [`Exchange.commitIntent`](../../packages/zig/transit-exchange/src/Exchange.zig) writes `turn.decision.effect` and freezes coverage in the native turn. [`Worker.effectForOnce`](../../packages/zig/transit-exchange/src/Worker.zig) finds the effect by that native publication revision. [`Transaction.Participant`](../../packages/zig/transit-protocol/src/Transaction.zig) has state, log and Document variants, with no effect-admission participant. A Queue row cannot simply replace this authority link. |
| Capture storage and consumers | [`transit-exchange`](../../packages/zig/transit-exchange/README.md) uses Station Publication and native resource revisions. HTTP, gRPC, outbound Flight, [`transit-source-import`](../../packages/zig/transit-source-import/README.md), SDK diagnostics and Board reads share that identity and coverage. Replace the owner and its consumers together when public activation occurs. |
| Captured queries | [`UnifiedBehavior`](../../packages/zig/transit-query/src/UnifiedBehavior.zig) uses `GenServer`/`Turn`; [`CapturedTablePin`](../../packages/zig/transit-query/src/CapturedTablePin.zig) journals original acquisition and closure through native state. Finite direct Table execution already belongs to `transit-query-direct`; execution extraction alone does not migrate retained jobs. |
| Delivery | [`transit-query-host`](../../apps/transit-query-host/main.zig) already consults the native pending-output index and uses bounded `waitForChange`, plus error backoff. The gap is migration off native outbox delivery and remaining worker polling, not absence of all notifications. Legacy SDK/Document consumers still need native delivery. |
| Document prerequisite | [M7 C4/C5/C7](07-document-storage-and-station-decoupling.md#remaining-work-packages-and-gates) still owns direct Document lifecycle, common-decision participation and consumer replacement. M6 must not delete their working native owner early. |

Current semantics remain with [Station](../handbook/reference/station.md),
[Streams](../handbook/reference/streams.md), [connectors](../handbook/reference/connectors.md),
[queries](../handbook/reference/queries.md) and their linked contracts. Their
supported profiles must change with executable implementations, not this plan.

[Planning provenance and earlier records](../history/roadmap.md#m06)
retain the original source, decisions and qualification limits. The checklists
above own current delivery; earlier plans do not add another execution sequence.

### Review baseline after PR #303 — 2026-11-01

The earlier completion plan was based on merge `997fbfda9`, PR head `5ccf1493e`.
It identified the failing
[formal job](https://github.com/spoke-sh/transit/actions/runs/41281486165/job/124774306697),
where the workspace replay adapter treated `head.pending` as a state-only request,
and ordered budgets, mixed/DLQ proof, workload outcomes/SQL, Station/services,
consumer removal and Table latency closure. The source now contains the adapter
repair and the additional implementations assessed above. Its failure and other
incomplete runs retain their original attribution; the repair is not a combined
qualification pass.

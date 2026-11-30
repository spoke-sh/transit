# Milestone 6 completion implementation plan

[Milestone 6](06-streams-queues-and-durable-runtime.md) · **In Progress** · Review draft, 2026-11-28

An application can now commit its state and a prepared HTTP intent in one
transaction. The private Exchange records the intent's original native effect,
bounded capture and caller hold. After the peer receives the request, a
replacement can resolve that effect and return the evidenced outcome to the
actor. The finite worker accepts an explicit admitted row binding. A private server
service can also discover one actor’s HTTP requests through bounded Queue
waits and recover its selected effect from the actor’s control KV. The same admitted
binding now supports finite RPCs and Flight replay. SOURCE can acquire its own
hold on an observed HTTP poll and recover publication and release after restart.
[Exchange storage and recovery](../../contracts/STATION_EXCHANGE_V1.md#private-transactional-admission-directory)
· [Installed HTTP profile](../../apps/transit-station-http-worker/README.md#transactional-http-worker)

**Source basis.** Transit `49dd4fe3eb96ccb0abfe6eb3a92a6f24e969fea5`,
including #478 (Queue effect admission), #480 (bounded atomic iteration) and
#481 (SDK extraction). The v1 definition at the source basis was
`dd6352c075f480dabbc2d1349cc79c9a5c85687ecafd33055d6a2d56f28251d0`.
The SDK source at that basis was `c2b12343781c69d5535c39cf1917ffe46cb66040`.
These identify the inputs to this review. Executed results below retain their
original revisions. [Protocol definition](../../packages/zig/transit-protocol/src/Growth.zig)
· [SDK source pin](../../build/sdk-source.json)

| Reuse at this revision | Evidence and remaining limit |
| --- | --- |
| Declarative Streams and Queues | SQL and typed callers already declare objects, append, consume or claim, wait and settle progress. Finite `STREAM_SLICE` reads retained history. Mixed transactions compose Table/KV state, log appends and exact input settlement. Preserve the Queue checkpoint, DLQ and replay proofs. [Stream and Queue reference](../handbook/reference/streams.md) · [SQL streaming](../handbook/reference/sql/streaming.md) |
| Private transactional Station | A behavior commits its fenced inbox ACK, state, journal and outbox in one database decision. A/B (#471) supplied shared batching, claim-read release and a 12-profile baseline. C/D (#475) supplied private calls/replies, timers, names, supervision and server roles. Public Station and retained Document consumers still use native turns. [Executed baseline](../history/qualification/performance.md#batched-transactional-station-comparison-and-12-profile-streamqueue-baseline--2026-11-18) · [C/D proof obligations](station-calls-services-implementation.md) |
| Verified effect admission (E1) | #478 verifies a committed Queue row and binds it permanently to its original native effect. The private adapter prepares, serializes, admits and inspects a saved command. Its caller owns persistence, scheduling ACK, capture and completion. Current HTTP/RPC workers use Publication-backed Exchange. [Admission contract](../../contracts/TRANSIT_V1.md#committed-queue-effect-admission) · [Adapter](../../packages/zig/transit-station/src/transactional/Effect.zig) · [Exchange contract](../../contracts/STATION_EXCHANGE_V1.md#transactional-admission-foundation) |

## How much work remains

The review includes the runtime, the sibling SDKs and the direct Document
replacement. E2–E6, the Document work below, F, G and H are logical commit
boundaries within this delivery. The runtime and SDK pull requests identify
each other and the exact revisions tested together. A–D and E1 supply
implementation inputs whose fault and cost checks run again on the final pair.

| Order and dependency | Implementation owner and review outcome | Evidence needed to exit |
| --- | --- | --- |
| **E2 · Exchange capture**, private implementation | `transit-exchange`, the shared data client and direct storage owners implement the pending directory, chunk publication, holds and authorized reader described below. | A replacement discovers the original from disk. It recovers the same effect, exact sealed prefix and outstanding holds across lost replies and collection. |
| **E3 · Installed HTTP**, explicit finite binding | Connect the transactional HTTP worker to the existing server service host and HTTP transport. Commit more than four state mutations including a value over 256 bytes with input ACK, journal and intent. | A counting peer receives one request on success. Kill the worker after peer receipt and before durable observation. Replacement reports the evidenced outcome or uncertainty. Reopening and replay leave the peer count unchanged. |
| **E4 · Other consumers**, after E3 | Port gRPC, outbound Flight and SOURCE import to the same Exchange storage and hold APIs. | Exercise all four finite RPC shapes with exact status/trailers. Replay Flight with credentials and peer unavailable. Interrupt SOURCE publication and hold release, then resolve their original identities. |
| **E5 · Retained queries**, can start after E2 | Move non-Document job progress, source acquisition/closure and results from `UnifiedBehavior` and `CapturedTablePin` to declared data. Keep finite execution in `transit-query-direct`. | After an interrupted upload or replacement, an independent caller recovers the same job and source cut. Cancellation preserves its actual terminal disposition. Denial after buffering withholds rows, schema and terminal counts. Test empty results and incomplete prefixes. |
| **E6 · Activation**, after E4 and E5 | Run migrated workers under `transit server` with bounded Queue waits, paged recovery, separate data/control capacity and joined shutdown. | Disable the native courier in the migrated composition. Enqueue during waiter registration, saturate workers and restart the host. Every eligible original remains discoverable. Inventory surviving native-turn consumers for F. |
| **F · Public cutover**, E6 with M7 | Stage public Station, native ABI/port and host, consumer SDKs/examples, and Board reads. Integrate these with M7 direct Document lifecycle (C4), transaction participation (C5) and consumer replacement (C7). | Execute the installed caller, replacement and read-only Board journeys at matching runtime/SDK revisions. Reject foreign or missing definitions before execution. Remove the legacy turn, private Table helpers and global delivery service when the last supported consumer migrates. [M7 gates](07-document-storage-and-station-decoupling.md#remaining-work-packages-and-gates) |
| **G · Table writes**, independent | Prove account-wide token routing before combining token, mutation and outcome in one eligible partition WAL decision. Implement the frozen empty successor for `TRUNCATE`. | Race token reuse across partitions and operation kinds. Crash after commit, insert another row, then retry the original truncate. Its count and historical cuts survive and the new row remains. Prove native SQL, console, PostgreSQL and MySQL, then measure the inherited ≤19 ms INSERT and 10–20 ms warm SELECT with synchronous durability. [Table contract and cost gates](#g-finish-single-wal-table-commit-composition-truncate-and-latency) |
| **H · Qualification**, after F and G | Freeze a runtime commit, definition and compatible SDK revision. Map every R0–R10 exit to the source, command, workload, independent observations and raw artifacts. | Pass the clean lanes, local/Compose/Substrate and pinned MinIO recovery profiles, 12-profile log baseline and isolated Station/SQL comparisons. Keep each failed or incomplete run in the record. [Full closure matrix](#h-qualify-one-final-revision-and-close-milestone-6) |

### Retained Table query checkpoint

E5 now has a private single-Table path below Station. A requester can recover
a partial SQL upload, run the original finite SELECT against its retained cut,
and reopen complete Arrow results after pin release and credential rotation.
A concurrent cancellation preserves the original job disposition and closes
the acquisition. The disk fixture loses four accepted replies, replaces the
source name, restarts the authority and withdraws SELECT while a publication
or disclosure is buffered. The installed query host recovers the original job after its admission is
removed from the configuration. The pinned MinIO proof reopens 41 rows in
six Arrow batches after disk restart and cache eviction. An independent
PyArrow reader checks the original row order, nested values and SQL nulls. A KV job can
acquire an exact binary prefix with a signed read grant, page the retained
keys in order and publish results after a live overwrite and insertion. The
installed proof compares all five original keys across two-row pages and
checks revocation before publication and after buffering. The partition proof
also covers empty and all-FF prefixes across restart.
A registered retained-query Queue now drives an installed service. The
replacement test hides the worker's Queue ACK and claim-release replies,
restarts the authority, and checks the original Arrow rows and the idle worker.
The public captured-query interface retains its existing owner through the
planned cutover.
[Retained Table implementation](../../packages/zig/transit-query-direct/README.md)
· [Replacement and revocation proof](../../tests/query/execution/retained_table_input.zig)

The installed database now opens the catalog and runs SQL before any query
actor or native delivery principal exists. Its restart proof checks the same
maintenance receipt, Table data and schema changes after abrupt replacement.
The registered SQL fixture also binds a parameterized two-Table join, replaces
the gateway, checks both snapshot coordinates and verifies rejection when the
second Table advances before its pin is acquired. It races two Document jobs at
one frontier. It verifies
both original outcomes after restart, including the rejection, and decodes the
winning Arrow result. The independent native KV proof pages 41 entries across
six pages after replacement. Board inspects Tables through the signed catalog.
[Database installation proof](../../tests/interfaces/installation/server_direct_tables.py)
· [Registered capture](../../packages/zig/transit-sql-service/src/RegisteredCapture.zig)

### Direct Document and Table write checkpoints

The signed Document fixture exercises declaration, exact retained cuts and
read-your-writes across savepoint rollback. Its common transaction includes two
Documents, an audit Table, a Queue ACK and a Stream append. Moving the Queue
clock across the deadline first produces an uncertain observation, then a
recorded abort that a repeat commit recovers without changing any participant.
[Signed native fixture](../../apps/transit-node/local_catalog_policy_test.zig)
· [Document data contract](../../contracts/DOCUMENT_V1.md)

The Table owner now accepts a frozen empty successor for `TRUNCATE TABLE`.
Its storage proof retains historical rows, the original removed-row count and
a later insert across restart. The installed SQL tests check both populated and
empty resets over console, PostgreSQL and MySQL. The native SQL session checks
recover the original token after a subsequent insert and restart.
[Table compiler and contract](../../contracts/TABLE_DML_V1.md#truncate-table)
· [Installed caller tests](../../tests/interfaces/installation/server_sql_types.py)
· [Native session proof](../../tests/interfaces/sql_sessions/native.py)

Catalog token receipts now have a permanent directory operation ID. Token
lookup and pagination use that ID after subsequent Catalog progress and
recovery. Foreground Table DML now uses the Table WAL for the token and its
terminal evidence. The disk fixture interleaves 13 decisions on two Tables and
the Catalog, checks quotas, conflicts, exact append counts and lost replies,
then repeats inspection after reopening the stores. G.3 and H require measurements and qualification on the final
runtime and SDK pair.
[Token storage contract](../../contracts/DIRECT_TABLE_V1.md)

### HTTP Queue activation checkpoint

The installed service accepts an actor and route before the actor commits its
request. The disk fixture interrupts the service after the owner's claim,
native admission and claim-read release, hides each reply, and restarts the
authority. A replacement finishes the original call. The peer receives one
POST and the actor reads the retained 8,193-byte response. A further restart
returns to an idle Queue wait. The external installation fixture provisions
actor outbox delivery, checks that the native courier has no key or grant, and
restarts the entire server after delivery. It also rejects a native watch and a
subsequent change of delivery profile. The peer can hold its response while
the worker publishes fresh, authorized readiness with zero completed passes.
The finite gRPC and Flight worker also discovers its original admitted request
through the actor’s Queue. Its replacement resolves an interrupted delivery
and replays the retained result with the peer offline. A registered query Queue
now discovers finite retained SELECTs. The installed worker recovers the original
ACK and claim release across two lost replies and authority restarts. A further
replacement returns to an idle wait. SOURCE activation, fairness across actors
and saturation of database admission remain E6 exit requirements. [Service registration](../../apps/transit-cli/docs/server.md#station-services)
· [Installed replacement fixture](../../tests/runtime/station/transactional.py)
· [External server fixture](../../tests/runtime/station/server_outbox.py)

### Coordinated Document and SDK checkpoint

The installed configuration registers a separate native Document domain. Signed
tree declarations reserve a stable Catalog identity and a contiguous partition
range before publication. The partition adopts rename, policy changes and
retirement under its writer and policy fence. Old receipts and retained reads
keep their original definition on disk. Signed data operations cover logical
edits, head inspection and retained revision or collection pages. A reader with
its own grant can inspect an author's resulting head and read ordered text.
The shared data client records original Document calls in its durable recovery
store. An isolated consumer build exercises the same saved-call type through
the Zig SDK. The runtime definition for this checkpoint is
`b242aa1b1186bc9b9111a083f4b2da29ca1f47559d30dad1df7582fadef4c04f`.
Mixed transaction decisions, installed Station caller replacement and the
coordinated final SDK qualification remain open.
[Document contract](../../contracts/DOCUMENT_V1.md)
· [Signed data and lifecycle](../../contracts/DIRECT_TABLE_V1.md)
· [Caller recovery](../../packages/zig/transit-data-client/README.md)

The partitioned catalog declaration now owns named Document initialization and
publication. The current definition rejects the retired resource operation and
stored catalog shape. The disk schedules recovered two named collections across
interrupted publication and verified all 139 collections, values and pins after
authority loss. The captured-query and public SDK cutovers remain separate
review gates. [Executed partition recovery](../history/qualification/storage.md#partitioned-document-catalog-recovery--2026-11-30)

### Signed Station capture callers and inspection

At runtime `36925f89d` and SDK `2a910481`, the installed Python and Node
callers prepared an original unary RPC through the signed catalog. Both
repeated each member ordinal, froze the request in the originating Queue turn
and settled the caller notification. The peer checked a binary metadata value
and resolved credential. After removing the peer and credential, a separately
authorized reader verified the response bytes and terminal chain. Each schedule
observed one external call. The signed HTTP caller and the Board Chromium
capture inspection also passed at this runtime revision. The Board proof
checked the observed native attempt, protocol status, foreign digest rejection
and denial after grant revocation.

The installed direct-catalog gates for Python and Node also ran the four actor
replacement schedules on this pair. These results cover those callers and
schedules. F still requires the remaining SDK and example migrations, legacy
authority removal and the launcher matrix. H requires qualification on the
final paired revisions.

### Installed actor and Exchange recovery

At runtime `36925f89d`, the installed C, C++, Java, Ruby, Rust and .NET
callers prepared an authenticated unary gRPC request, repeated each original
member and rejected a changed trust digest. With the peer offline, a separate
principal read the retained response and verified terminal status, byte count
and chain. Each run observed one network request. The SDK validation pin
`a20bf190` includes these callers. [Installed Exchange schedule](https://github.com/spoke-sh/transit-sdks/blob/a20bf1909c76d2c05468de901d4d694849909094/tests/sdk/station_capture.py)

The C/C++ and Java applications also ran seven signed turns in separate host
processes. Independent database reads after restart verified the saved call
correlation, the counter value `9007199254740993`, and a Table row through
insert, nullable update and deletion. The recovery fixture at `1805dd59f`
additionally checked exception, explicit stop and poisoned-read paths. KV,
Table, journal and outbox writes were absent after abort. A staged Document
was absent after the throwing handler. [Runtime failure schedules](../../tests/runtime/station/behavior_abi.py)
· [Installed applications](https://github.com/spoke-sh/transit-sdks/blob/a20bf1909c76d2c05468de901d4d694849909094/tests/sdk/station_examples.py)

### Signed installed result and actor recovery

At runtime `b62a349f0` and SDK `d69b7db8`, all ten installed language
requesters signed and sent reads across process boundaries. For each of ten
rotations they recovered 41 exact rows in six Arrow batches after worker loss,
key rotation, name reuse and source pin release. A second job ended with an
empty terminal batch after two data rows. Every caller checked repeated
terminal counts and the original cancellation outcome. An independent PyArrow
reader verified signed extremes, nulls and nested UTF-8 values.
[Installed result schedule](https://github.com/spoke-sh/transit-sdks/blob/d69b7db8656b224a9dbd625fd9ea175769e8143d/tests/sdk/retained_results.py)
· [Arrow row oracle](../../tests/query/arrow/retained_table_result.py)

The separate actor ring executed 70 signed turns across ten pairs, including a
lost read response and a lost committed response on every pair. The replacement
recovered the original transaction and the requester observed the full-width
unsigned counter. Independent Table reads checked insert, nullable update and
deletion. All 128 Rust failure schedules verified the joined worker lifetime
and original blocked input. The coordinated migration still requires the
remaining Station and maintained-query hosts and final paired qualification.
[Installed actor ring](https://github.com/spoke-sh/transit-sdks/blob/d69b7db8656b224a9dbd625fd9ea175769e8143d/tests/sdk/station_examples.py)
· [Rust lifetime schedule](https://github.com/spoke-sh/transit-sdks/blob/d69b7db8656b224a9dbd625fd9ea175769e8143d/tests/sdk/consumers/rust/rust_station_lifetime.py)

### Installed supervision and query submission

The signed Ledger schedule at `fffa781e2` dropped successful BEGIN and provisional
batch replies and refused the first pinned registry read. The live worker
recovered both original outcomes and completed the call. A replacement then
read the original query balance of 12 after the current Table had changed to
10. The expiry schedule separately exercised suspended ownership, expiry,
reclamation and restart. [Ledger proof](../../tests/runtime/station/declared_ledger.py) · [Lifetime proof](../../tests/runtime/station/station_lifetime.py)

The retained query schedule with the submission change in `b7eb3db42` saved a
signed Table admission and the first 4 KiB of SQL, restarted the requester,
rejected changed SQL at that offset and completed the original three-part
upload. Repeated Queue publication returned the original receipt. The installed
service recovered the result across settlement and release reply loss. The
same run recovered row, causal and ordered Document results after replacement
and pin reply loss. [Signed query schedule](../../tests/query/execution/retained_table_input.zig) · [Installed recovery driver](../../tests/storage/tables/direct_table_service.py)

The installed supervision run exposed repeated serializable aborts while a
service rotated between a child and an idle Timer Queue. Each immediate empty
claim advanced the timer participant. The service now checks that Queue with
a bounded wait. The signed service proof compares the accepted position before
and after a full idle rotation. Installation, launcher and final paired
qualification are tracked separately. [Service controller](../../packages/zig/transit-station/src/transactional/ServiceController.zig) · [Installation schedule](../../tests/runtime/station/station_local_services.py)

### Finite requester cutover

The [state query example](../../examples/state-query/README.md) now uses a
signed, retained SELECT and a registered Queue worker. The local Table and KV
schedules recovered 41 original rows in eleven verified batches. The Document
schedule recovered twelve rows in four. Each schedule killed its requester
after the first durable upload write, recovered the same Queue receipt before
placing the worker, restarted the authority and compared the entire result.
A changed intent, a missing local original and revoked source access were
each rejected. The local results cover the signed external server profile.
Compose and reference placement have their own physical recovery schedules.

### Retained two-source query recovery

At runtime `cae524ec9` and SDK `431cadbf`, an installed replacement
query host recovered a Table/KV join from its partial result using the signed
worker binding alone. Its Table name had been reused and one binary KV prefix
was selected. The worker committed the original joined row, verified its
terminal count and closed both pins. Removing the KV grant prevented a
buffered write and later withheld the terminal count from the requester.
Restoring access reopened the original cursor. A separate PyArrow process
decoded the joined integer as 9. All ten installed requesters signed and
exchanged the joined data page, the empty terminal batch and the original
cancellation in rotation. [Source and restart schedule](../../tests/query/execution/retained_table_input.zig)
· [Installed requester schedule](https://github.com/spoke-sh/transit-sdks/blob/431cadbfb5252926deac1638c83677c9bc229b22/tests/sdk/retained_results.py)

The subsequent runtime schedule at `7fde66878` recovered a parameterized join
over two Tables through gateway replacement, including the rejected job whose
second source advanced before acquisition. It also exercised signed status
before acquisition, exact KV pin rejection and retained Document projections.
[Executed query and Document recovery](../history/qualification/storage.md#retained-query-admission-and-exact-source-recovery--2026-11-30)

### Account-wide Table write routing checkpoint

A foreground single-partition Table write now publishes its original token,
mutation or refusal, and exact counts in one Table WAL decision. Its token,
operation and quota index roots travel with that decision. DDL and deferred
admission still bind through the Catalog. Under a replacement writer the service
checks the retained Table inventory, including renamed and retired owners, in
bounded steps before arbitrating another token. The disk fixture recovers
interleaved Catalog and Table decisions, including a lost successful reply.
Both Catalog-first and Table-first submissions also execute through the signed
service. The [hosted console checkpoints](../history/qualification/performance.md#direct-table-token-and-wal-checkpoint--2026-11-29)
met both SQL latency targets on their measured revisions. Final paired
qualification remains open. [Direct Table contract](../../contracts/DIRECT_TABLE_V1.md) ·
[Finite routing models](../../tests/verification/models/README.md#finite-sql-write-lifecycle-models)

## First implementation unit — transactional Exchange capture

The disk-backed E2 proof exercises the capture with external dispatch disabled. Use the committed row key and digest verified by E1
as the join between the actor's transaction and the recoverable Exchange.
Before admission, stage the permitted request bytes in bounded chunks. The
actor's transaction must freeze their exact coverage and caller hold with the
application state, inbox ACK, journal and outbox intent. An aborted decision
leaves no published intent. Retain a recoverable preparation for staged chunks
until commitment or explicit abandonment. The following steps start from that
committed intent.

| Step | Proposed durable operation | Crash or refusal that decides the review |
| --- | --- | --- |
| 1. Save and admit | Store the exact signed admission and original selection in a paged pending directory before admission. Retain the claim's payload-read dependency. Use the existing native mapping to resolve admission. | Kill after admission commits and before the response. A fresh worker finds the directory entry, resolves the original effect under current rights and detects a changed binding or collected effect explicitly. |
| 2. Settle scheduling | Record the verified mapping and outstanding capture obligation durably before, or in the same database decision as, the exact lease ACK. Save the settlement original before dispatch. Release the claim read separately once the remaining work can recover without its bytes. | Race ACK receipt loss with expiry/redelivery. A stale epoch cannot settle the new lease. Restart discovers one pending effect even when the scheduling input is already ACKed. |
| 3. Capture the response | Put descriptor, progress and holder records in declared KV/Table state. Store bounded immutable chunks in a Stream. Bind each append to its ordinal, digest and progress decision. Extend the frozen request coverage with ordered response members, lengths, redactions and explicit empty records. Require terminal protocol evidence before publishing complete coverage. | Kill on either side of chunk commit and seal. Compare recovered bytes and coverage with an independent fixture. A missing chunk, changed digest or absent terminal record leaves an explicit gap or error. Measure resident bytes while the transcript grows beyond one page. |
| 4. Observe and release | Save the native observation original. Publish the caller's transactional completion against the recorded effect disposition. Register caller, descendant and SOURCE holds before exposing a reference. Make their exact cuts and pending records visible to the storage graph. | Race closure with a late seal, revoke reads after buffering and run collection while a hold is live. Preserve sealed evidence, the original terminal disposition and protected bytes. Explicit release, policy-authorized expiry and collection have separate outcomes. |

Write the proposed storage identities, budgets, crash outcomes and current-v1
fixtures in the Exchange contract before adapting workers. Keep public native
Exchange consumers on their supported contract until the coordinated cutover.
Use `transit-data-client` for database decisions, retain the signed native owner
for attempt authorization and observation, and leave HTTP/gRPC terminal framing
with each adapter. The installed E3 review adds the peer counter and process
kills before authorization, after dispatch, after seal and before reply delivery.
A replacement must be able to report an unknown outcome without sending again.
[Shared transaction client](../../packages/zig/transit-data-client/README.md)
· [Storage graph](../../packages/zig/transit-catalog/src/DirectStorageGraph.zig)
· [E1 disk controls](../../apps/transit-node/local_catalog_policy_test.zig)
· [Consumer fault matrix](station-consumer-migration-implementation.md#failure-and-resource-acceptance-matrix)

## Delivered basis and remaining closeout obligations

The following audit describes `c1f2680d9` on 2026-11-18. A–D completion and
the current remaining sequence are reconciled above; references to pending A–D
work in this historical basis are not new implementation tasks.

Current public behavior is owned by [Streams](../handbook/reference/streams.md),
[SQL streaming](../handbook/reference/sql/streaming.md),
[SQL transactions](../handbook/reference/sql/transactions.md),
[Station](../handbook/reference/station.md),
[connectors](../handbook/reference/connectors.md) and
[application builds](../handbook/reference/applications.md#application-source-builds).
Exact wire and caller boundaries live in
[`STREAM_V1`](../../contracts/STREAM_V1.md),
[`QUEUE_V1`](../../contracts/QUEUE_V1.md),
[`DIRECT_TABLE_V1`](../../contracts/DIRECT_TABLE_V1.md),
[`STATION_V1`](../../contracts/STATION_V1.md),
[`transit-data-client`](../../packages/zig/transit-data-client/README.md) and
[`transit-station`](../../packages/zig/transit-station/README.md).

| Area | Implemented at `c1f2680d9` | Remaining closeout obligation |
| --- | --- | --- |
| **Database independence** | `transit-catalog`, `transit-query-direct`, `transit-sql`, `transit-sql-service` and `transit-data-client` build and run with zero `Station` imports or actor turns; named direct `KVPartition` (`> 256 B` values, `> 4` keys, retained cuts) is live | Preserve acyclic package gates through consumer migration (`E`/`F`); complete single-WAL token/commit composition and matched SQL latency (`G`) |
| **Streams and Queues (`R0`–`R4`, `R6`)** | Catalog declarations/permissions, `StreamPartition`/`QueuePartition`, `.tack` Roaring bitmaps (`transit-bitmap`), `key_fifo`, predicate-aware `CLAIM`, bounded `WAIT`, `COMMIT OFFSET` (`SPH1`), `ACK`/`NACK`/`EXTEND LEASE`, explicit and automatic `LocalQueueTransfers` DLQ, native `.tseg` log columns and finite `STREAM_SLICE` | Complete all six `log-runtime-baseline` profiles at one current revision plus sealed/cold reads, group offsets, delayed visibility, wakeups, lease expiry and offered-load concurrency (`A`, `H`) |
| **Queue checkpoints & GC (`Storage Unit 3`, `Batch 2`)** | Foreground Queue transitions append `TWAL1` `LOGPART1` frames with zero foreground `TransitObjectStore` `PUT`s; incremental `QueueLeaseHeap`/`QueueTimingWheel`/`QueueAffinity` caches; standalone `LCHECK01` checkpoints; concrete `QueueLeaseTransaction.tla` Zig replay | Prove combined large actor-population, uncheckpointed backlog and `DirectStorageGraph` mark/grace/sweep GC pressure with M3 pool isolation (`A`, `H`) |
| **Mixed transactions (`R5`, `Batch 4d`)** | Native and interactive SQL `BEGIN ... COMMIT` transactions compose `TABLE`, `KV`, `STREAM` (`PRODUCE`, `COMMIT OFFSET`) and `QUEUE` (`ENQUEUE`, `ACK`, explicit DLQ transfer) with `SAVEPOINT` and `Transaction.Deadline`; `.document` fails closed | Integrate M7 `C5`'s `DocumentPartition` participant before cutting over Document-dependent Station consumers (`F`); retain full prepare/decision/finalize fault coverage (`H`) |
| **Shared transaction client (`Unit B.1–B.2`)** | `DirectTransactionSession`, `transit-data-client.Transaction`, `Context.callTransaction`, `TransactionRecovery`, and owned `DirectTransactionReader` (`Context.readTransaction` / `Transaction.read`) with standalone Station-free caller and runner adoption | Add bounded multi-statement staging/execution, coalesce redundant `inspect`/checkpoint round-trips, wire recoverable Queue claim `release` closure, and meet a reviewed turn-cost budget (`B.3–B.4`) |
| **Transactional `Station` (`Batch 5`)** | Native `Transaction.Execution` PID/generation/code fence at `TXDEC1`, `SOR1` actor declaration, private Table/KV/Queue/Stream runner (`station_transaction_internal`), and 18 installed worker-kill/restart/key-rotation schedules | Keep only actor semantics in Station; build authenticated calls/replies (`C`) and durable timers/names/supervision (`D`) over declared data before public exposure |
| **Runtime & storage consolidation** | `transit-delivery`, `transit-station-controller`, standalone `transit-node` and `transit-backend-ursula` are retired; `transit server` supervises courier and Station services; `transit-http` is Station-free; M13 owns generic serving | Re-execute replacement proofs against `transit server`, native local storage, MinIO S3 tiering and Kubernetes/Substrate without obsolete Ursula/daemon assumptions (`E`–`H`) |
| **Effects, Query & SDK consumers (`Batches 6–7`)** | Public `Station` apps, `transit-station-bindings`, 11 SDKs, `transit-station-{http,grpc,flight}`, `transit-exchange`, `transit-query` capture and `transit-query-host` courier still use legacy `GenServer`/`Turn` and native outboxes | Migrate connectors, retained query consumers and courier polling to declared data and Queue waits (`E`); cut over public bindings, SDKs, examples and Board reads, then delete legacy `GenServer`/`Turn` and private Table helpers (`F`) |
| **Table write lifecycle & `TRUNCATE` (`Batch 8 / R9`)** | `DatabaseRuntime` foreground Table DML still executes `DirectClientToken.bind` (Catalog WAL) → `commit_saved` (`TablePartition` WAL) → `DirectClientToken.update` (Catalog WAL); `TRUNCATE` has [no execution path](../handbook/reference/sql/grammar-surface.md) | Combine account-wide single-partition token identity, mutation and outcome in one WAL commit, implement empty-successor `TRUNCATE TABLE`, and satisfy `19 ms` `INSERT` / `10–20 ms` warm `SELECT` (`G`) |

## Architecture, ownership and current removal inventory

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
| [`transit-serving`](../../packages/zig/transit-serving/README.md) and [`transit-station-app`](../../packages/zig/transit-station-app/README.md) (`transit-app`) | Legacy `SV1` command/reactive routes and UI/application declaration compiler | Owned by [M13](declarative-serving-cutover.md): generic serving drops `Station`, UI declarations retire in M13 P7, and optional Station call invocation uses `C`'s replacement adapter |
| [`transit-station-document`](https://github.com/spoke-sh/transit/blob/420822e0f77d0bb0ccf5cc552583cc2b1be7281a/packages/zig/transit-station-document/README.md) (`document-worker`) | `STATION_DOCUMENT_V1` / `SIX1` actor-turn Document service | External prerequisite owned by [M7 `C4`/`C5`/`C7`](07-document-storage-and-station-decoupling.md): `DocumentPartition` lifecycle and mixed transaction participant must land before `F` deletes `transit-station-document` and legacy `Turn` |
|Runnable examples in [`examples/`](../../examples/README.md) | `station-ledger`, `station-sdk`, `station-http`, `station-grpc`, `station-document`, `work-items`, `exchange`, `flight`, `state-query`, `counter` exercise legacy Station/connectors | Migrate real example binaries and launcher topologies (`local`, `compose`, `reference`) in `F` (with `station-document` gated on M7 `C7`) |

## Diagnosed turn cost and shared-path optimization target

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

## Review units and effort estimate

The original estimate counted 11–13 units of M6 work. It omitted the direct
Document implementation. The following additional work belongs to this review.

| Dependency | Implementation and acceptance |
| --- | --- |
| C4 partition declaration and genesis | Bind the creating principal, original operation, logical object, native authorization object and physical partition before publishing the name. Verify the accepted genesis and current rights on recovery. Reopen retained reads with the installation's original cursor authority. Test interruption between allocation, genesis and publication, a changed original and unavailable key material. |
| C4 signed callers and retained data | Route creation, mutation, independent observation, original discovery, retained paging and exact release through the direct service and shared data client. Recheck grants after buffering, including for an empty page. Exercise two independent principals and a restart with a live pin. |
| C5 mixed decisions | Add typed Document work and saved completions to the existing workspace. Accumulate multiple logical documents on a shared partition, preserve statement identities through savepoint rollback, and bind the Queue lease, Document head, state and outputs to the common decision. Read immediately after decision and before participant finalization. |
| C7 installed consumer replacement | Switch the public Station runtime, ABI, port, host, examples and existing SQL, query and Board Document consumers to direct operations. Replace the shared definition, generated artifacts and signing vectors in the same cutover. Exercise all 11 installed SDK families, including raw Go, with a runtime built independently of the SDK checkout. |
| F, G and H | Remove the superseded writable paths, qualify Table token routing, truncate and latency, then run the full [qualification matrix](#h-qualify-one-final-revision-and-close-milestone-6) on the frozen runtime and SDK pair. |

The [Document packet owners](07-document-storage-and-station-decoupling.md#remaining-work-packages-and-gates)
describe the existing storage pieces. The versioned-row SQL Document profile
uses Table storage. The direct tree migration must preserve its supported
SQL results and authorization alongside retained tree and collection reads.

---

## A Reconcile baselines, actor-population GC pressure and the removal inventory

Establish one clean baseline and gap ledger at the current definition before
changing transaction batching or service contracts:

1. **Complete the Stream and Queue runtime baselines (`log-runtime-baseline`):**
   Re-run all six profiles in [`log_runtime.md`](../../tests/performance/storage/log_runtime.md)
   at one committed revision (resolving the status left open by the
   [November 1 Profile 4 `ClockRollback` stop](../history/qualification/performance.md#installed-streamqueue-partial-baseline-and-clock-refusal--2026-11-01)
   now that `LocalLogClock` fixed kernel-error-shrinkage rollback and `#443`
   eliminated foreground Queue metadata object `PUT`s). Extend the harness with
   the six still-missing baseline cases required by `R9`: sealed/cold `.tseg`
   reads, consumer-group `COMMIT OFFSET` progress, `visible_at` delayed
   visibility, Stream/Queue `WAIT` wakeups, lease-expiry recovery and multi-worker
   offered-load concurrency. Retain all earlier failed campaigns separately with
   their original SHA-256 evidence.
2. **Run combined actor-population, DLQ and `DirectStorageGraph` pressure schedules:**
   Exercise mixed prepare/decision/finalize faults, competing
   `LocalQueueTransfers` DLQ workers, `LCHECK01` Queue checkpoint/trim and
   `DirectStorageGraph` mark/grace/sweep collection together with transactional
   actors. Grow idle actors, `key_fifo` inbox backlogs, pending turns and
   retained journals beyond resident page caches; race candidate staging after
   the collector cut, abort/closure, policy revocation and worker replacement;
   prove that a known unreferenced orphan is reclaimed while open claims,
   journals, `#419` `SOURCE` captures and pending decisions survive, and that M3
   `control` and `collection` pools remain unstarved under `data`/`maintenance`
   saturation.
3. **Freeze the post-`#467` removal checklist:**
   Lock the concrete file/symbol/route checklist from the table above so every
   legacy `transit-station*`, `transit-exchange`, `transit-query-host` courier,
   SDK and Board consumer has a named target unit (`C`–`F` or M7/M13) with zero
   surviving references to retired `transit-delivery`,
   `transit-station-controller`, standalone `transit-node` or Ursula artifacts.

**Exit:** all six core `log-runtime-baseline` profiles and their cold/group/delay/wait/expiry/offered-load extensions execute cleanly at one source with independent digest verification; combined actor/DLQ/collector pressure schedules pass within unchanged M3 memory budgets; and the removal inventory is frozen.

## B Extract the shared transaction API and migrate Station to it

**Delivered (`B.1`–`B.2`, PRs [#451](https://github.com/spoke-sh/transit/pull/451) and [#452](https://github.com/spoke-sh/transit/pull/452)):**
[`DirectTransactionSession`](../../packages/zig/transit-catalog/src/DirectTransactionSession.zig)
owns neutral statement sequencing, durable request checkpoints, savepoints and
bounded settlement; [`transit-data-client`](../../packages/zig/transit-data-client/README.md#shared-transactions)
exposes owned `Transaction` handles, `Context.callTransaction` admission,
`TransactionRecovery` local journals, and [`DirectTransactionReader`](../../packages/zig/transit-data-client/docs/transaction-reads.md)
(`Context.readTransaction` / `Transaction.read`) with [scoped installed evidence](../history/qualification/transactions.md#shared-owned-transaction-reads--2026-11-12).
Both the standalone Station-free caller and the private Station runner consume
this API. Do not re-plan or rewrite those delivered layers.

**Remaining (`B.3`–`B.4`):** finish bounded multi-statement batching, recoverable
claim payload-read closure and shared-path cost optimization:

1. **Add bounded multi-statement batching to `DirectTransactionCall` (`TXI1`) and `DirectTransactionSession` (`B.3a`):**
   Allow a caller with multiple ready mutations/appends/settlements (such as a
   completed detached handler draft or a batched data-client unit) to stage and
   execute a bounded ordered slice of statements (`state` and `log_statement`)
   in one `TXI1` batch request and one pre-dispatch journal checkpoint,
   preserving deterministic per-statement sequence numbers, provisional
   outcomes, savepoint boundaries and exact idempotent resume after a lost reply.
   Eliminate redundant pre-statement `inspect` round-trips when the session
   already holds the verified monotonic cursor.
2. **Coalesce actor progress persistence and reuse workspace readers (`B.3b`):**
   Remove the redundant post-mutation `self.load()` round-trip inside
   `Runner.save` by returning the authoritative committed KV revision/digest
   from the `DirectKV` mutation receipt, and collapse per-turn `actor.control`
   writes to the true recovery boundaries (pre-dispatch claim/begin binding and
   pre-commit frozen batch/settlement, plus terminal cleanup) so every crash
   boundary still recovers the exact original claim, transaction and decision
   without ~17 control-KV mutations per turn. Reuse an open
   `DirectTransactionReader` and cached `TableSchema` across consecutive handler
   reads while the workspace revision is unchanged.
3. **Wire recoverable Queue claim payload-read closure (`B.4a`):**
   Expose explicit, recoverable Queue `release` (`releaseRead`) operations
   through the shared data/transaction lifecycle so a consumer or Station runner
   releases retained claim payload pins only after the turn decision and any
   configured replay-retention dependencies settle—keeping `ACK`, local buffer
   `deinit` and durable payload-read release strictly separate.
4. **Qualify shared-path cost and post-warmup allocations (`B.4b`):**
   Instrument phase timings (pending discovery, claim, cut acquire, reads,
   batched staging/execute, `TXDEC1` commit, finalization and cleanup) and
   counting-allocator probes after warmup on both the standalone data-client
   fixture and the 20-turn Station runner (`128 B` baseline plus the `1 KiB` /
   6-key profile), verify elimination of per-turn latency drift as retained
   history grows, and freeze a reviewed Station turn regression budget before
   proceeding to `C`–`F`.

**Exit:** standalone data callers (with zero `Station` imports) and the Station
runner pass lost-reply, conflict, revocation, stale-generation, expired-lease,
savepoint, claim-payload `release` and restart-recovery schedules over the
batched shared API; phase-attributed timings and post-warmup allocation counts
satisfy the reviewed replacement budget without `5.84 s → 18.48 s` history
degradation.

## C Implement authenticated durable calls and replies

Freeze the replacement for [`STATION_V1`](../../contracts/STATION_V1.md)
request-reply correlation and waits before touching language bindings:

1. **Bind actor-origin provenance at the common decision:**
   Persist call correlation IDs, original authenticated sender/reply
   destinations, wait records and terminal dispositions in declared Table/KV/Queue
   data. Derive actor-origin evidence from the caller turn's verified
   `Transaction.Execution` condition and `TXDEC1` commit receipt; an application
   payload's claimed PID or an unguarded table row can never authenticate a
   `Station` call or reply.
2. **Compose receiver turn, `ACK` and reply in one transaction:**
   Use `B`'s batched shared transaction API so a callee atomically `ACK`s its
   inbox claim, mutates Table/KV state, appends its replay journal and enqueues
   its correlated reply/outbound intents in one `TXDEC1` decision. Resolve any
   uncertain prior turn before invoking a handler again.
3. **Preserve failure, cancellation and name-rebinding invariants:**
   Keep `block_input`, `stop`, poisoned reads and explicit `retryBlocked`
   semantics intact. Separate local host await cancellation from durable wait
   closure and from receiver execution; late or duplicate replies after timeout
   or closure record deterministically without invoking a callback twice. Keep
   accepted call destinations immutable across concurrent `Registry` rebinding.

**Exit:** installed caller/callee worker replacement, rotated credentials,
duplicate/late replies, timeout-versus-reply races, local await cancellation and
revoked disclosure preserve one original outcome with zero duplicate handler
callbacks, and all generated contract fixtures match.

## D Migrate timers, names and supervision over server-owned services

Build on [PR #460](transit-server-station-implementation.md)'s server-owned
Station service supervision (`transit server` + `station.file` / local
application declarations) rather than re-introducing external controller
daemons:

1. **Durable timers and idle-actor parking:**
   Replace `STATE_V1`-backed `Waiting` timer polling with declared timer records
   and scheduled Queue `visible_at` / `WAIT` wakeups composed through `B`'s
   shared transaction API, bounded register/recheck ordering, saturation
   recovery and joined shutdown. Idle actors must consume zero resident workers
   or per-actor OS timers while retaining paged durable state and inbox ordering.
2. **Conditional `Registry` names and `Supervisor` child intents:**
   Migrate `Registry` conditional name registration/rebinding/stale-cleanup and
   `Supervisor` child policy, attempt counters, backoff and retry intents off
   legacy KV turns onto declared data transactions. Native PID ownership,
   suspension, permanent retirement and `transit-runtime-controller` Substrate
   stop-before-retry reconciliation remain authoritative; provider observations
   and restored rows never grant execution authority or resurrect retired PIDs.
3. **Server embedded observer/lifecycle cutover:**
   Update `transit server`'s embedded Station service roles to advance the
   declared-data timer and lifecycle records under their scoped observer and
   child-admin credentials, preserving readiness checks, clock-uncertainty
   refusals and M3 control-pool progress under data pressure.

**Exit:** server/worker restart, downtime, clock uncertainty, enqueue/registration
races, duplicate wakes, saturated queues, lost spawn/stop replies and Substrate
runtime-controller replacement preserve exact identities and retry counts;
measured idle CPU/requests and first-work wakeup latency stay bounded.

## E Migrate connectors, retained Query consumers and courier polling

The [consumer migration design](station-consumer-migration-implementation.md)
records the E1–E6 contracts and fault schedules. E1 landed in #478. E2 supplies
the capture and recovery records that the remaining consumers need. The native courier
already uses pending-index notifications and bounded waits. Remove native
courier dependence from migrated compositions here; remove the global legacy
service only with F/M7's final consumer cutover. The scope below is retained,
with those contract and sequencing refinements.

Replace legacy `Station` effect turns and native outbox courier polling while
preserving every [connector guarantee](../handbook/reference/connectors.md):

1. **Connector workers as transactional Queue consumers (`HTTP`, `gRPC`, `Flight`, `Exchange`):**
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
2. **Retained Query consumers and courier polling retirement:**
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

## F Cut over public consumers, SDKs and Board reads and remove legacy Station paths

Execute one coordinated pre-1.0 current-v1 hard cutover across the public
framework, language bindings, examples and read-only inspection:

1. **Direct Document implementation ([M7 `C4`/`C5`/`C7`](07-document-storage-and-station-decoupling.md)):**
   Before deleting `transit-station-document` (`transit-station-document-worker`)
   and legacy `GenServer`/`Turn`, implement M7's `DocumentPartition` direct
   lifecycle, common-decision `DirectTransaction` participant (`C5`, including
   common cuts, prepare/finalize, savepoints and original recovery) and Document
   consumer replacement (`C7`). Non-Document SDK/host/example adapters can be
   built and tested in staging branches while M7 `C5` finishes, so `F`'s final
   activation lands as one clean replacement with no dual writable Station
   engines.
2. **Public `Station`, C ABI/port, host and 11-SDK migration:**
   Promote the transactional `Station` behavior/call/timer/supervision API as
   the public `transit-station` interface above `transit-data-client` (keeping
   the private fault-injection harness test-only). Update
   `transit-station-bindings` (`station_abi` and port protocol),
   `transit-station-host` and the runtime's native fixtures in Transit. Migrate
   consumer packages, SDK examples and installed language proofs in
   `spoke-sh/transit-sdks`. Exercise each of the 11 SDK families through its
   supported surface, including the raw Go caller. Pin the compatible SDK
   commit in both the SDK source manifest and the reusable CI workflow.
   Exercise the runtime-only build with the SDK tree absent.
   Test local application installation/bootstrap and runnable examples (`station-ledger`, `station-sdk`,
   `station-http`, `station-grpc`, `station-document`, `work-items`, `exchange`,
   `flight`, `state-query`, `counter`) across `local`, `compose` and
   Kubernetes/Substrate `reference` launchers.
3. **Read-only Board inspection and legacy code deletion:**
   Update `transit-board-api` and `transit-board` to project declared actor
   definitions, activation generations, Queue counts/leases/retries/DLQ, Stream
   consumer lag and transactional turn/effect outcomes through authorized public
   reads without claiming, `ACK`ing or decoding opaque application payloads.
   Delete superseded `GenServer`, `Turn`, `Publication*`, `ImmutableIndex`,
   `BlockRecord`, `TableCreation`/`TableWrite`/`TableStatement`/`TableReader`/`TableData`/`TablePages`
   and `station_bindings.TableBridge` (preserving `transit-catalog`'s
   `DirectTableBridge` and M13's separate serving/UI-compiler cutover). Replace
   `Growth.current_definition`, regenerate schemas/ABIs/signing fixtures and run
   `just check contracts`. Exercise missing/foreign-definition rejection before
   execution. Preserve the matching old build and its retained data for
   recovery of pre-cutover work.

**Exit:** every installed SDK family, runnable example, launcher profile
(`local`, `compose`, `reference` on Substrate) and read-only Board inspection
passes on the replacement runtime; `build/runtime.zig` and package manifests
contain zero unexplained legacy `Turn`/private-Table survivors; and incompatible
definitions reject before execution.

## G Finish single-WAL Table commit composition, TRUNCATE and latency

Run **Track 2** in parallel with `A`–`F` across `DirectCatalog`,
`DirectClientToken`, `TablePartition` and `DatabaseRuntime`, coordinated with
[Milestone 3](03-live-storage-and-sql-cutover.md),
[Milestone 8](08-gateway-architecture-and-protocol-ingress.md) and
[issue #211](https://github.com/spoke-sh/transit/issues/211):

1. **Account-wide single-WAL Table token and mutation commit (`G.1`):**
   Today `DatabaseRuntime` executes three separate WAL writes per foreground
   autocommit Table DML statement (`DirectClientToken.bind` in Catalog WAL →
   `commit_saved` in `TablePartition` WAL → `DirectClientToken.update` in
   Catalog WAL). Model and enforce account-wide `(AccountId, ClientToken)`
   uniqueness and routing across partitions, object kinds, reconnects and
   statement types first; then commit eligible single-partition token identity,
   row mutation and authoritative outcome together in **one `TablePartition`
   `TWAL1` decision**, reconstructing secondary Catalog pending/token indexes
   only from sufficient accepted evidence while keeping non-joining DDL and
   configuration on their explicit Catalog boundaries.
2. **Executable `TRUNCATE TABLE` (`G.2`):**
   Implement the [modeled `TRUNCATE` contract](06-streams-queues-and-durable-runtime.md#proposed-truncate-contract-for-implementation)
   across grammar, `transit-sql`, `DirectCatalog`, `TablePartition`,
   `SQL_RESULTS_V1` and all four SQL callers under a coordinated
   `Growth.current_definition` cutover: publish a frozen empty Table successor
   preserving object ID, schema, grants, retained historical cuts and original
   token receipts, returning authoritative removed-row matched/changed counts
   (`0` on an already empty Table while still advancing the logical frontier)
   without `DROP`/recreate or physical expiry authorization. Prove empty Tables,
   concurrent writers, historical `AS OF` snapshots and retry after a subsequent
   `INSERT`.
3. **Read-after-write refinement and matched `19 ms` / `10–20 ms` latency qualification (`G.3`):**
   Eliminate remaining redundant cohosted control/cut overhead while preserving
   `#356`/`#359` snapshot capture, policy-epoch fencing and first-publication
   barriers. Execute matched persistent-console fresh, warm and post-write
   campaigns on unloaded hardware (retaining the [November 4 `server-scenarios` observations](../history/qualification/performance.md#installed-scenario-qualification--2026-11-04)
   of `109.4 ms` `INSERT` and `41.2–56.6 ms` warm `SELECT` and earlier
   five-sample medians separately) until eligible single-row `INSERT` meets
   **`≤ 19 ms`** (retaining the **`190 ms`** intermediate checkpoint) and warm
   `SELECT` meets **`10–20 ms`** under unchanged synchronous durability.

**Exit:** finite token/write-lifecycle models and concrete Zig trace replays
pass; `TRUNCATE TABLE` passes four-caller SQL session, snapshot-retention and
crash-recovery suites; and matched persistent-console measurements satisfy the
`19 ms` `INSERT` and `10–20 ms` warm `SELECT` gates without weakened durability
or discarded failures.

## H Qualify one final revision and close Milestone 6

Freeze **one committed `HEAD` revision** with matching `Growth.current_definition`
and ReleaseSafe/Debug artifacts; unioning passes from earlier commits cannot
close the milestone:

1. **Execute the complete clean-lane and external deployment matrix:**
   Execute all 13 lanes for the selected pair. The runtime owns nine lanes and
   the [pinned SDK workflow](../../.github/workflows/ci.yml) owns the four
   installed SDK lanes. Use the lane inventory in [`suite.json`](../../tests/runner/suite.json)
   (`formal`, `core`, `storage-query`, `installation-ui`, `launchers`,
   `sdks-conformance`, `sdks-scripting`, `sdks-systems`, `sdks-managed`,
   `browser`, `interfaces-sql`, `interfaces-relational`,
   `interfaces-connectors`), plus the external Compose, Kubernetes/Substrate
   reference placement and pinned MinIO object-tier collection/recovery suites
   and the complete [Batch 9 `R0`–`R10` checklist](06-streams-queues-and-durable-runtime.md#batch-9--qualify-one-revision-and-promote-supported-behavior).
2. **Run isolated final performance campaigns:**
   Execute `test::log-runtime-baseline` (all six core profiles + cold/group/delay/wait/expiry/offered-load extensions),
   the replacement `test::station-turn-baseline` comparison (both `128 B` and
   `> 256 B` / `> 4` keys), `console-latency-gate` and matched `G.3` Table
   latency campaigns in dedicated measurement windows with zero overlapping
   builds or fault suites.
3. **Promote documentation and close trackers:**
   Promote final supported behavior and exact limits to the handbook references,
   component READMEs and `contracts/`, record commands/hashes/raw reports in
   `docs/history/qualification/`, and update
   [Milestone 6](06-streams-queues-and-durable-runtime.md)
   and [the roadmap index](README.md) to `Completed` together. Record the M6
   outcomes in the linked trackers under their respective scopes.

**Exit:** every `R0`–`R10` requirement maps to executed, source-attributed
evidence at that single revision with zero unexplained legacy Station survivors
or open required gates.

## Dependencies and implementation order

```mermaid
flowchart LR
  E1["Merged A–D and E1"] --> E2["E2 · Exchange capture"]
  E2 --> E3["E3 · Installed HTTP"]
  E3 --> E4["E4 · gRPC, Flight and SOURCE"]
  E2 --> E5["E5 · Retained queries"]
  E4 --> E6["E6 · Server activation"]
  E5 --> E6
  E6 --> F["F · Public Station cutover"]
  M7["M7 · Direct Document, transaction and callers"] --> F
  F --> H["H · Qualify the runtime and SDK revision pair"]
  G["G · Table commit, TRUNCATE and SQL latency"] --> H
```

G can start alongside E2. Coordinate its SQL ingress measurements with M8.
M13 owns generic serving and Board hosting. F changes the authorized read-only
Station projections in Board.

### Key decisions for review

| Decision | Recommendation | Consequence if changed |
| --- | --- | --- |
| Immediate Track 1 priority | Use E1 for admission. Build E2 on disk and exercise it with one installed HTTP peer in E3. | The crash after peer receipt distinguishes recoverable capture evidence from an uncertain remote outcome. |
| Service hosting boundary | Reuse `transit server`'s `#460` Station service supervisor and `#465` `transit-http` | Avoids inventing new controller/courier daemons while keeping kernel/SQL packages free of `Station` |
| Serving & Board scope | Keep `/serving/v1`, `/reactive/v1`, `transit-station-app` UI retirement and Board hosting in M13 | M6 updates Board's read-only Station/Queue/effect metadata projections without blocking on M13's full frontend cutover |
| Direct Document delivery | Include C4, C5 and C7 in the coordinated runtime and SDK review. | The single writable replacement must support retained reads, mixed transactions and recovery before retiring the installed Station Document worker. |
| Track 2 Table latency | Run `G` in parallel and keep the `19 ms` `INSERT` / `10–20 ms` warm `SELECT` gates | Meeting `19 ms` under synchronous disk durability carries real engineering risk and must not wait until the end of Track 1 |

## Validation required for review and implementation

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
| Station calls, timers, names, supervision & connectors (`C`–`F`) | `just test station`, `server`, `server-faults`, `server-applications`, `server-application-faults`, HTTP/gRPC/Flight connector fault suites, affected `sdks-*` lanes and `launchers::{local,compose,reference}::test-station` |
| Transactional Exchange and installed consumers (E2–E6) | Extend the [consumer checks](station-consumer-migration-implementation.md#verification-and-documentation-delivery) with E2 capture/hold recovery, E3 peer-counted worker loss, E4 protocol replay, E5 original source closure and E6 waiter/replacement schedules. |
| Public wire/ABI/stored definitions (`B`–`G`) | `just check contracts`, foreign/missing-definition rejection tests and all dependent SDK/browser/caller checks |
| Table token/commit composition, `TRUNCATE` & SQL (`G`) | `just test sql-transactions`, `transaction-decision-model`, `transaction-workspace-model`, `server-sql-types`, [SQL interface validation loop](../../tasks/README.md#sql-interface-validation) (`sql-wire-contracts`, `sql-wire-types`), `nix develop .#ci-experience --command just test console-latency-gate` and matched `console-latency` runs |
| Board read-only inspection (`F`) | `just transit-board::check` and affected browser inspection proofs |
| Pre-push & final closure (`A`–`H`) | Affected `just ci clean --lane NAME` gates against committed `HEAD` per PR; all 13 clean lanes plus external Compose, Substrate and MinIO profiles at one frozen revision in `H` |

Use final PR contents as the validation basis, keep performance runs isolated
from heavy builds and fault suites, and report incomplete or skipped checks
explicitly. Validating this documentation plan establishes no new runtime
evidence.

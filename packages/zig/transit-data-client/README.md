# Shared data client

`transit_data_client.Catalog` declares, changes and inspects direct catalog data
through the public Catalog operations. It owns endpoint strings, signing state,
transports and one local immutable intent. It uses no Station handler, activation
or native Station artifact. The existing catalog ABI composes this same caller
with its native buffer and host scheduling boundary.

The package depends on `transit-catalog` and `transit-sql-client`; the low-level `transit-client` remains
below Catalog. The build rejects transitive Station imports. Consumer Zig
applications import this module through the [Zig SDK](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/sdks/zig/README.md).

`Context` composes Catalog and SQL facets over caller-owned I/O, with bounded
handle/data/control capacity, optional deadline-bounded admission waits and joined
local closure. It exposes the same
explicit Table, KV, log, Stream and Queue calls and an exclusive lease over the
existing SQL executor. See the
[context guide](docs/context.md) for handle lifetimes, reserved control capacity,
close cancellation and remaining boundaries.

`LocalRecoveryStore` supplies explicit, bounded Linux local-file recovery storage.
`SqlRecovery` persists the SQL executor's original attempt before dispatch and
keeps receipt-storage errors separate from verified command outcomes. `KVRecovery`
saves direct KV mutations before dispatch and observes their original receipts
through the context. `QueueClaimRelease` saves explicit Queue claim payload-read
releases before dispatch and observes or resumes their original release receipts
independently of lease `ACK`/`NACK` settlement. See the
[recovery guide](docs/recovery.md) for ownership, atomic publication, original-token
observation and qualification limits.

## Direct Document operations

Use `Context.callDocumentTree` for declaration preview, admission, execution and
lookup. `Context.callDocument` uses the signed Document data API with owned
results. Original-work observation and pin release use reserved control leases.
`DocumentRecovery.execute` persists the canonical original in a
`LocalRecoveryStore` before submitting it. `observe` looks up the same work and
preserves a validated receipt. Its result distinguishes a local persistence
failure from the observed database outcome. Closing the caller releases local
resources while preserving accepted work and its pins.
[Public contract](../../../contracts/DIRECT_TABLE_V1.md#document-partition-data)

`Context.callDocumentSource` reserves an original protected input, uploads its
exact chunks and verifies it in bounded steps. Each step takes the observed
Catalog revision. Repeating a step with an earlier revision returns current
progress. A replacement restarts the incremental hash over the retained original
bytes. Read, discovery and explicit closure preserve the original account and
Document authorization scope. [Protected sources](../../../contracts/DIRECT_TABLE_V1.md#protected-document-sources)

## Shared transactions

`Transaction` owns a database transaction's original Begin, settlement operation
and statement/control cursor. It uses `DirectTransactionSession` in Catalog;
neither package imports Station. SQL command preparation and managed program
execution use the same neutral helpers. Their service-owned command and
continuation records remain their persistence owners.

Call `Context.callTransaction(handle, transaction, action)` with `begin`,
`acquire`, `write`, `write_batch`, `savepoint`, `advance`, `inspect`, `settle` or native `recover`.
Writes accept prepared Table work, a KV mutation, or Stream/Queue work and its
optional payload. `write_batch` stages and executes 1 to 16 mixed Table, KV and
Stream/Queue writes in one `stage_batch` request, one durable `StagedBatch`
checkpoint and one `batch` workspace publication, stopping at the first
provisional statement rejection while preserving deterministic per-statement
sequence numbers and idempotent lost-reply replay. The API selects the next statement from the current workspace,
stages it, checkpoints the exact request, executes it and checkpoints completion.
It refuses new work while a saved statement/control is unresolved or settlement
has begun. Savepoints use the same sequence, persistence and bounded-resume rules.
Use `Context.readTransaction` for typed KV reads and owned Table point/scan readers.
Native embedding hosts use `Transaction.read` over the same implementation.
Readers bind one exact workspace revision; returned values own their memory
independently. See [transaction reads](docs/transaction-reads.md) for admission,
current authorization, invalidation, output budgets and local cleanup.

Supply a durable `Transaction.Journal` callback, or use
[`TransactionRecovery`](docs/recovery.md#transaction-adapter) over the local store.
`Transaction.init` copies explicit selection targets; `borrowed` lets an embedding
host lend targets it already owns. Inputs, journal and client must outlive their
calls. Keep the context at a stable address, serialize access to its state and
join calls before `deinit`. Deinitialization neither commits nor rolls back.

`advance(steps)` resumes the saved request with its original identity. It never
reruns an application callback or invents a replacement operation. A
`checkpoint_failed` result preserves the verified statement/savepoint completion
and the local storage error separately; the cursor remains pending. Reload after
uncertain local publication, then resume the original. All native statement
outcomes remain provisional until the database's common decision.

`settle` uses the frozen settlement operation and at most 1–256 steps (default 8).
Commit requires resolved statement/control progress. Explicit abort can close an
uncertain prefix; a recorded commit decision still wins. `cleanup_complete`
separately reports release of pins and barriers. Inspection, settlement and
native recovery use reserved control admission during context closure. Ordinary
callers use saved-request advancement and explicit settlement. Native `recover`
requires the original execution binding and current recovery authority; it
cannot request a new commit. Absence, timeout and local close do not prove abort.

## Construction and ownership

Supply an allocator, `std.Io`, explicit endpoint, native catalog connection and
32-byte signing seed to `Catalog.init`. Construction validates local inputs and
copies endpoints and key state without contacting the authority, discovering
credentials or starting a thread pool. The seed supplied by the application
remains application-owned. `deinit` erases the retained key.

`Config.service_url` defaults to `url`. URLs are bounded to 2048 bytes and reject
user information, queries and fragments. `timeout_ms` defaults to 5000 and must
be in 1–60000. Trust and current authorization follow the existing
[native transport](../transit-client/README.md) and
[direct catalog contract](../../../contracts/DIRECT_TABLE_V1.md).
Local construction and local capability values establish no running-service
support or permission.

`Catalog.call(.definitions)` returns owned view, property-graph and foreign-layout
interpretations through the same metadata and current-authorization boundary.
Lookup, exact revision inspection and current/historical pages use
`DirectCatalogDefinitions`; each page contains at most four entries and its
continuation binds the connection, namespace and optional retained selector.
These reads do not acquire retention or execute the definition. Native typed
publication and its original-operation recovery remain in `DirectDefinition`.
See [versioned catalog interpretations](../../../contracts/CATALOG_DEFINITIONS_V1.md).

The caller supplies I/O shared with other admitted work. It must outlive the
client. Keep each client at a stable address during calls and join active calls
before destruction or changing its observer. One call can use a handle at a
time; overlap returns `Busy`. This client does not supply a concurrency queue,
principal sequence allocator, SQL session or joined asynchronous host lifecycle.
Those remain the embedding application's responsibility.

## Operations and outcomes

`Catalog.call(output, action)` accepts the existing
[`DirectTableBridge.Action`](../transit-catalog/src/DirectTableBridge.zig):
local load/forget, typed or SQL preparation, preview/stage/admit, bounded
execute/inspect/cancel, metadata, administration, dependency, resource and
retention operations. These are explicit operations, not an automatic settlement
API. Metadata-dependent preparation performs authorized reads. Importing a
saved operation does not supply a new identity or grant.

`history` actions expose selected historical catalog acquisition, explicit
advancement/abandonment/release, metadata lookup and bounded listing through the
same handle. Save the original key and selection intent before acquisition;
resume them after uncertainty. Results own copied full-width host values in
`output`. Neither closing the handle nor closing a SQL result releases history.
See the [historical catalog contract](../../../contracts/HISTORICAL_CATALOG_V1.md#shared-host-operations).

`Catalog.callLog(output, action)` exposes the shared `DirectLogClient.Action`
for Stream/Queue lifecycle preview, admission, bounded execution/inspection/
cancellation, lookup, paged listing and caller-scoped pending discovery. A declaration contains an explicit
schema, partitioning, retention, scheduling policy and operation budgets.
Use `DirectLogClient.save` before admission and `load` for original-operation
recovery; both require the exact connection and current contract definition.
`LogOutcome` preserves the same mutation-attempt evidence as other catalog calls.
Lookup schemas belong to the output arena. No log payload or SQL operation is
implied by creating a declaration.

`Catalog.callStream(output, action)` exposes `DirectStreamClient.Action` for
one-partition append, original-operation inspection, finite retained reads,
consumer assignment, offset settlement and read release. Append payloads use
the shared `LogBatch` encoder. Save exact mutation bytes with
`DirectStreamClient.save` before dispatch; `load` checks the required definition,
connection and payload commitment. No request invents a retry identity.
`StreamOutcome` preserves mutation-attempt uncertainty. Pages carry the pinned
schema and decoded rows owned by output; their coverage distinguishes an empty
page from completion. Releasing a read or closing the client does not settle
consumer progress. See the [Stream contract](../../../contracts/DIRECT_TABLE_V1.md#stream-payload-and-consumer-progress)
for current service budgets and grants.

`Catalog.callQueue(output, action)` exposes `DirectQueueClient.Action` for enqueue,
claim, bounded claim waits, original-operation inspection, bounded original-claim pages and explicit
ACK/NACK/extension settlement. `DirectQueueClient.save` preserves exact mutation
bytes before dispatch; `load` verifies the mandatory definition, connection and
payload commitment. `QueueOutcome` preserves the original mutation identity and
unknown-outcome evidence. Decoded rows retain their original leases and payloads;
the separately observed status is not authority to execute or settle them.
Pages use selection ordinals and explicit completion, including empty terminal
pages. Closing the client or output arena performs no ACK, NACK or renewal.
Wait timeout accepts no empty claim. Save the underlying claim before waiting;
its original identity survives cancellation, lost replies and changed wait duration.
The [Queue action contract](../../../contracts/DIRECT_TABLE_V1.md#queue-payloads-claims-and-settlements)
owns current standalone limits and grants. The shared
[`DirectTransactionClient`](../transit-catalog/src/DirectTransactionClient.zig)
composes Queue ACK/enqueue and explicit DLQ transfers with other native transaction
participants. Automatic blocked-transfer scheduling remains unfinished.

Pass a separate output arena. Successful results and their strings/collections
belong to that arena and remain valid across subsequent calls and client close.
Reset it only after all associated borrows end. Retained local intents use the
client's allocator independently; a failed replacement preserves prior work.
The existing Catalog request, intent, page and work budgets still apply. The
embedding allocator/I/O owner supplies aggregate memory and concurrency limits;
this extraction does not establish zero steady-state allocation.

An `Outcome` contains a result or a failure with the original error, native
rejection and diagnostic. Its per-call `attempt` records whether a mutation
route was entered. `mutationAttempted()` remains available after success: if an
adapter then fails to copy or deliver the result, it must preserve uncertainty
instead of claiming rejection. A failing credential read before dispatch is
separate from a possibly accepted mutation. Evidence from an earlier call is
never reused to classify a later one.

Persist exact saved intent bytes before staging and the returned original
reference before admission when recovery after caller loss is required. This
client retries nothing, creates no hidden store, and starts no recovery loop.
`deinit` only releases local ownership; it neither cancels accepted operations
nor releases explicitly acquired durable pins. See
[caller semantics](../../../docs/handbook/reference/callers.md) and
[direct catalog recovery](../transit-catalog/docs/direct-catalog.md).

## Checks

In the pinned development shell, run `zig build test` from this package.
Allocation-failure tests cover constructor cleanup and retained local work;
ownership checks cover input release, output survival, conflicting saved scope,
overlap and fresh attempt diagnostics. `zig build check` separately compiles
through this package's manifest and Station exclusion gate.

The root `test-direct-catalog-abi` schedule exercises the existing ABI/port
consumer of this implementation against the real direct owner, including lost
replies and saved recovery. Package checks alone do not establish installed
language coverage or physical durability.

The root `test-direct-table-service -- tables` schedule also uses this package's
typed Stream/Queue lifecycle over signed HTTP, corrupts admission and publication
replies, and recovers saved original work after a disk-backed node restart.

`Catalog.callKV` uses the signed [named direct KV API](../transit-catalog/docs/direct-kv.md).
Its output owns decoded values independently of response cleanup; failures retain
per-attempt mutation identity and uncertainty. The call does not retry, rebind,
release pins or start a recovery loop implicitly.

## Connector metadata and publication

`Catalog.callSource` uses `DirectSource.Action` and returns an owned
`SourceOutcome`. Preserve the saved typed request and original identity when a
publication outcome is uncertain. `prepare` validates a proposal without
allocating identities or writing; lists may return an empty filtered page with a
continuation. CONNECTION/SOURCE are metadata objects, not query relations.
See [SOURCE declarations](../../../contracts/SOURCE_V1.md) for authority,
destination binding, retirement and restricted DROP. No action in this profile
executes HTTP or produces capture rows.

`Catalog.callCapture` and `CaptureReader` consume accepted destination-owned raw
SOURCE captures. Save the reader's exact `Saved` open/release operations before
dispatch. Open acquires an original Stream read pin; next returns at most 64 KiB
of independently owned bytes. Prefixes remain provisional until an explicit
terminal page and whole-body SHA-256 agree. Empty completion is explicit. A
failed reader cannot resume a prefix after permissions are restored. `close`
observes/cancels uncertain acquisition and releases its original pin; `deinit`
only frees local memory. Preserve saved originals when close is unresolved.

Readers require current destination READ, database CONNECT and schema USAGE,
including repeated and empty terminal calls. They need no connector credentials.
The server binds continuations to the exact publication, caller, effective role
and live pin. Explicit Stream expiry rejects new reads below the retained
boundary; existing pins retain body storage until release. Permanent publication
receipts remain inspectable after collection. These reader operations do not
install capture mutation or SOURCE activation.

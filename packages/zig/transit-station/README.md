# transit-station

Station runs application behaviors over declared database resources. Its public Zig module
exports the actor declaration, detached turn, runner, calls, timers, registry and
supervision. The database and kernel enforce the transaction, current grants and
native execution condition.

## Transactional behavior composition

Import `transit_station` to declare an actor and run its behavior.
`ResourceInstaller` binds each requested Table, KV, Stream or Queue to an explicit
namespace, object ID and creation operation. A repeat installation settles the
original creation and returns the published definition and authorization object.
Its installed behavior binding uses a catalog client handle to run a scoped
callback against a declared actor. The [runner](src/transactional/Runner.zig)
uses the [shared data transaction API](../transit-data-client/README.md#shared-transactions)
for sequencing, staging, saved requests, private Table/KV reads and settlement.
The shared reader owns schema/key encoding and exact workspace checks; Station
adds actor definition checks and handler value conversion. When a private point read
or Table preparation receives an admission-capacity refusal, the runner retries
the read at the original statement basis within the existing client deadline.
The active callback stays in place during the wait. Station supplies an adapter
for its existing actor control row and owns handler dispatch, inbox selection,
replay/output construction and failure policy. The database and native authority
do not import or invoke this runner. Ordinary database callers use the same
transaction API without an actor or Station activation.

A native host can use `openTurn` to acquire one input, then use `turnBody`
and `finishTurn` or `failTurn` across callback boundaries. The returned scope
identifies the live host handle, declaration, execution principal, generation and turn. Its runner
owns the transaction, reader and bounded body arena until settlement. Destroying
the runner releases those local resources. A replacement reads the pending
original and settles it under the existing recovery rules. The synchronous
`advance` callback uses the same operations.

An immutable declaration binds one native PID and code, a workload policy, a control KV, one
state KV, one Table, an inbox Queue, replay Stream and output Queue. A declaration
may also name a direct Document partition. A callback can read a logical ID's
head, stage a change or conditionally delete the head it read. Reads see earlier
writes in the same turn. The shared statement sequence records the original
Document operation, and the transaction decides its visibility together with
the KV, Table, input settlement and outputs. Bootstrap
retains that declaration as an original `SOR1` record and registers explicit
Catalog dependencies. It creates no worker. A control KV row holds discoverable
pending work; the row is progress, while native PID ownership and current grants
remain execution authority. Each host request carries the current signed native
execution prerequisite, so an old generation cannot publish delayed progress or
claim work after takeover. A fixed policy pins the declared workload. With
`provider_activation`, the native provider binding identifies the permitted
workload for that generation. The saved turn keeps the exact hash under which
it was accepted.

A turn saves its original token, BEGIN, input claim and commit operation before
dispatch. Control-row mutations derive their committed KV revision directly from
the insert identity without a follow-up readback round-trip. It acquires one input and then a common transaction cut. The handler
gets private KV reads/writes, typed Table primary-key reads and Table DML, plus
journal/output builders. Table statements stage in the shared private workspace
before subsequent handler reads, and consecutive handler Table lookups at the
same workspace revision reuse the open `TableReader` and validated schema; KV reads see buffered writes. Original statement
work is retained before execution. Binary input, KV and output data use owned
base64 envelopes in retained progress. No handler receives a signer, settlement
handle or external effect dispatcher; this is not a native-code sandbox.

The completed draft's buffered KV mutations, one replay entry, output intents
and input ACK stage and execute together through `write_batch` before settling in
one ordinary transaction. The frozen native condition and original Queue claim
are independent decision requirements. Journal attribution joins the original
transaction receipt; an application row alone proves no actor origin. `advance`
performs one bounded turn or one recovery page. A failed or interrupted call
leaves discoverable original work. Recovery aborts undecided work or finalizes
its existing decision without invoking the handler, including under a replacement
principal. Missing BEGIN cannot clear discovery under the same activation:
absence does not cancel a delayed request. Acquire a new native generation first.

A caught read/write failure poisons the body. `block_input` records the blocked
disposition only after a proved abort. `stop` leaves unresolved work for recovery.
Queue lease expiry cannot clear a block; `retryBlocked` is an explicit authorized
choice after settlement. Permanent native retirement continues to fence all new
work. Recovery cancellation closes a missing original claim, while accepted claim
payload retention and lease settlement retain their separate owner semantics;
call `Runner.releaseInputRead(claim_turn)` to resolve the original claim and dispatch explicit
Queue claim payload-read closure after a settled turn's post-turn inspection ends.

One runner has one active actor, a 64 MiB allocator ceiling, reusable scratch and
output arenas, a 128 KiB progress-record ceiling, and a 64 KiB handler-data ceiling.
A body admits at most 16 reads, 16 combined KV/Table writes and four outputs;
declarations can lower those bounds. Each claim selects one row. Idle actors and
inbox backlog remain in paged durable storage. The control KV is deliberately
outside the turn's five data participants so progress writes cannot invalidate
the turn's source cut. Private control-data writers are trusted host infrastructure;
handlers have no control-KV capability. All payload roots are ordinary KV, SOR1,
transaction workspace and Queue roots, with unlimited retention by default.

Run the package's `zig build test-transactional` for detached builder checks and
`just test station-transaction` from the repository root for the installed signed
caller/fault schedules. Alongside basic actor turns, `transit_station`
composes authenticated `STN1` calls/replies/cancels over log `Transaction.Origin`
provenance, optimistic `TransactionConflict` retry, `visible_ms` Timer Queue
tickets (`Observer`), zero-idle-worker `Pool` multiplexing, conditional
`Registry` names, bounded `Supervisor` child policies and the server-embedded
`ServiceController` (`observe` and `lifecycle`). The production runner has no stored fault callback. The native recovery fixture enables the callback in its own executable.

The private `Effect` adapter prepares admission from an authenticated actor outbox
page without a native turn. `Saved.encode`/`load` preserve the exact signed
sequence, source and claim cursor; the consumer persists those bytes before
`admit`. `inspect` uses current credentials to recover the permanent row-to-effect
mapping after replacement or claim release. Neither method dispatches, ACKs or
releases the source. The consumer must retain a discoverable pending record and
source dependency until its capture/outcome owner can finish recovery. See the
[admission contract](../../../contracts/TRANSIT_V1.md#committed-queue-effect-admission).

### Captured turn reads

GenServer reuses up to 64 validated committed point reads within the same
captured turn, including absent keys. Private writes take precedence; committed
sources exclude them. A new turn/view has a new cache. Optional bounded prefetch
requests at most eight keys through native `read_entries` against that exact
view with current authority and lifetime checks. Read failures poison the proposal, including cached reads after
failure. Native commit still rechecks current ownership, grants, fencing and
revision; the cache is not an authorization cache or a retained version.

## Process-based consumers undergoing migration

[Publications](docs/publications.md) stage larger immutable records with explicit
quotas, one final visibility decision and resumable cleanup.
[Ordered indexes](docs/indexes.md) use bounded path copying and resumable candidate
nodes. [General Table candidates](docs/table-data.md) compose typed rows and
collision-safe key indexes with bounded private overlays and resumable KV pages,
without publishing a Table head.
[Services](docs/services.md) provide scoped names, timed waits and supervision
with a separately authorized controller. [Query capture](docs/queries.md) retains
source cuts and publishes verifiable Arrow pages in the query worker’s declared KV.
The [lifetime guide](docs/lifetimes.md) explains suspension and permanent retirement.

The [behavior and paging guide](docs/growing.md) owns the execution loop, captured
views and retained sources. All callers use this implementation; resident page
and operation bounds do not limit total retained application state.
The [binding package](../transit-station-bindings/README.md) composes the shared C ABI
and port for [language SDKs](../../../docs/handbook/reference/sdks.md). Its
[binding guide](../transit-station-bindings/docs/bindings.md) defines detached handlers,
explicit dispatch and ownership. Document and finite KV/Table/Document queries
compose above Station through their own packages.

The package also exports the `station_frame` module for consumers needing only
the versioned frame codec. It has the same `Frame` implementation and client
protocol types, without a Fuze/Arrow dependency. The bounded codec fuzz target
uses this interface; it does not substitute a test copy of the wire format.

`GenServer.step(handler, proposed_read_deadline_ms)` does bounded client work,
returning `idle`, `progress`, `committed`, or `blocked`. A handler receives a
detached `Turn`, with reads, private writes, sends and replies. It receives no
client or signing key. This API separation is not native-code sandboxing.

The required named association resolves to a resource written by this PID.
Initialization and the first input commit together; initialization is not rerun
after worker recovery. Handler errors discard all private work and commit a
kernel failure, leaving the input visible and blocking further execution.
Administrative lifecycle control remains independent of the handler.

If concurrent journal progress expires an inspection cut while loading
associations or a captured view, the next poll restarts the complete page read.
No handler sees a partial snapshot. This read retry preserves the captured view;
it does not retry or discard a conflicting mutation or renew an expired view.

When the host separately observes that a captured view has expired, it discards
the private proposal and renews the view only after resolving any outstanding
signed operation. Renewal reobserves the same durable input and current command
sequence; an earlier accepted view-open command has already consumed its sequence.
This worker recovery rule does not reopen an interrupted SQL result cursor.

A host can call `GenServer.retryExpiredOpen(failure, now_ms)` after dispatch
fails. It permits another view-open proposal only for an explicit
`DeadlineExpired` rejection after the proposed read deadline. Native receipt
lookup precedes deadline validation, so this rejection establishes that the
original open was not accepted. Transport loss, another rejection, a deadline
still in the future, or a pending turn commit leaves the exact proposal intact.
The next poll reobserves current metadata and the same durable input before
proposing a new read window. Local clock passage alone never permits renewal.

An unresolved operation stays ahead of the next handler as an exact signed
proposal. The same host retries those bytes. After host loss, acquire fresh
ownership before recomputation: the previous activation is fenced and the
public view reveals whether the prior turn committed. Never discard an uncertain
operation and recompute under its old activation.

Calls write correlation state and an outgoing request in one turn. Replies are
new ordered inputs; their authority-derived source must match the recorded
destination. Closed replies do not invoke application code. Waiting records
remain until an application explicitly selects a reclamation policy. A host
disconnection does not cancel a durable call.

See the [wire/layout contract](../../../contracts/STATION_V1.md) and the
[Station ledger example](../../../examples/station-ledger/README.md).
Run `just test::station` for the real-service recovery proof and
`just check::native` for the private proposal checks.

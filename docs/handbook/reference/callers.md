# Caller and SDK semantics

Application handlers run in callers outside the authority. The public client
owns canonical encoding, signatures, response validation and exact recovery;
Station adds private turns and behavior semantics. Language packages own native
types, codecs, dispatch and scheduling. Use the [SDK index](sdks.md) for install
commands and target-language APIs.

## Language-neutral boundary

The shared implementation is Zig. Host APIs use its generated ABI or bounded
native port rather than reimplementing protocol transitions. Generated wire types
are not the public language API. Raw Transit and Station are independently usable
packages; importing either does not discover credentials, connect or start work.

Select the profile and credentials explicitly, check native ABI/operation support,
then read the running authority's capabilities under current permission. A
local library feature does not imply the server supports it. Realm-qualified
process/resource references keep identity separate from grants.

Zig applications can use the shared
[direct Catalog caller](../../../packages/zig/transit-data-client/README.md)
through the public SDK without a Station runner. It accepts caller-owned
allocator/I/O, owns local saved work and returns arena-owned outcomes with
per-call mutation evidence. Preparation, staging, admission and settlement
remain explicit; this interface does not supply automatic recovery or a shared
SQL session. Its optional [client context](../../../packages/zig/transit-data-client/docs/context.md)
bounds scoped Catalog/SQL facets and concurrent calls with separate data/control capacity.
Direct KV uses the same context. Optional finite admission waits use bounded queues
and oldest-eligible ordering within each lane; the default refuses immediately.
SQL leases own explicit negotiation and must outlive their executor/results.
Close joins local work without cancelling durable operations; timeout or
cancellation of close leaves ownership intact. Existing foreign-language Catalog APIs retain their current
Station package entry points.

The [SQL executor](../../../packages/zig/transit-sql-client/README.md#persisting-an-original-attempt)
can invoke an application persistence callback before its first execute send.
It supplies the original token and nonsecret scope/content; separately
authenticated recovery observes that token without replaying SQL. Saving an
attempt does not establish acceptance. The data client's optional
[local recovery store and domain adapters](../../../packages/zig/transit-data-client/docs/recovery.md)
persist original submissions and command evidence on Linux. Receipt-storage
failure remains separate from a known command outcome. The KV adapter saves exact
mutations before dispatch and observes their original binding under current rights.
`QueueClaimRelease` similarly persists explicit Queue claim payload-read release
operations before dispatch and observes or resumes their original receipts
independently of lease settlement. None of these adapters resubmit work without
an explicit saved identity.

The data client's [shared transaction API](../../../packages/zig/transit-data-client/README.md#shared-transactions)
owns single-statement and bounded 1–16 statement (`write_batch`) sequencing,
savepoints, durable request checkpoints and
bounded settlement over the database transaction owner. Ordinary callers use
`Context.callTransaction` and an explicit journal; `TransactionRecovery` provides
a local-file adapter. Station supplies an actor journal above the same API.
`Context.readTransaction` exposes typed private KV values and owned Table readers.
Readers retain an exact workspace revision, use current rights for every call
and return independently owned data. Writes/savepoint controls invalidate older
readers. Disposal is local; transaction cleanup owns source-pin release. See
[transaction read ownership](../../../packages/zig/transit-data-client/docs/transaction-reads.md).
SQL commands and managed programs reuse its neutral preparation/execution helpers
with their existing service-owned records. A saved request can be resumed only
under its original identity and current authorization; a local checkpoint failure
preserves any verified completion separately. Closing a context does not decide
the transaction or release its durable pins.

Catalog descriptions carry six authorization domain identifiers: database,
schema, table, stream, queue and KV. Each must be a positive native counter, and all
six must be distinct. The current definition requires all six domains; missing
fields do not acquire defaults for an older profile. These observed bindings grant
no access and do not enable unsupported Stream or Queue operations.

The Zig SDK also exports `transit_query_direct` for finite retained-Table queries,
relational sessions and history readers, and `transit_fuze.QueryValues` for pure
neutral value/plan conversion. These modules do not depend on Station. Callers
retain the exact source pins and own explicit release; closing a reader only
releases its local work. The [direct query package](../../../packages/zig/transit-query-direct/README.md)
defines borrowed dependencies, page ownership and disclosure checks.

Protocol counters use their validated safe-integer ranges; application u64 and
correlations retain full 64-bit values. Follow each neutral contract's decimal
string/byte representation at JSON boundaries. Do not coerce wide values into
JavaScript numbers or silently narrow them in another language.

## Private turns and owned values

The runner presents the next input with authority-derived origin. A handler reads
scoped views and returns a private proposal. State changes, consumed input and
outputs become durable only at accepted commit. Exceptions and abandoned drafts
must not leak a partial proposal into a later turn.

Borrowed turns, views and Arrow buffers are valid only within their declared
scope. Copy or retain through the owning API before storing values elsewhere;
close/release owned native resources. Handler fields, host futures and in-memory
queues are volatile. Persist durable call identity, workflow progress and result
evidence in the application's state resource.

One active operation per handle and one handler per runner bound overlap in the
public SDK profile. Unsupported concurrent use rejects rather than creating an
unbounded background queue. Separate handles sharing a principal still need a
coordinated principal sequence allocator.

## Frozen mutations and retry

Prepare a mutation with an explicit sequence and persist its exact recovery
material before relying on recovery after process loss. The saved operation binds
the identity, original content and signature. A transport error means unknown
until reconciled; reconstructing a similar payload with a new sequence is new
work. Do not mutate a pending draft or replace its original reply route.

A durable receipt can survive caller loss. Current permission controls whether
it can be read. Cancelling an async await does not establish cancellation of the
native operation or its accepted work. Close must join active native ownership
according to the binding contract; freeing buffers while native I/O still uses
them is invalid.

### Recovering a Table write

**Before sending**, retain the matching build and definition, the original
connection and account, and the token. For a signed direct write, also keep
the request fingerprint, the exact proposal and its staged intent. For
[native SQL](../../../contracts/SQL_SESSION_V1.md#durable-admission-and-recovery),
save the instance, database and source, exact SQL text, typed parameters and
execution mode. A prepared handle expires with its session.

**After a lost reply**, reconnect with current rights. Use direct
`client_token.lookup` with the original key or SQL `status` with the token.
Save the account operation ID when available and check that lookup by ID
agrees. A denial leaves the outcome unknown. Restore access before inspecting
again. If the owner reports an uncertain append, allow it to recover before
relying on an absence answer. Absence can still race an in-flight acceptance.
Any retry must use the original request and token. Changing the token can
apply a second write.

**On recovery**, distinguish [acceptance from a terminal Table result](tables.md).
For example, a repeated delete may report one changed row after another writer
has reinserted the key. The count belongs to the first delete. The new row
survives. SQL `status` observes work without advancing it. For an accepted
Table operation in `ready`, use `resume` with the original operation identity
to request progress on the published intent. For `terminal`, read the
recorded counts or rejection. If you lost the token and ID, page the account's
`operations` history and identify the operation explicitly. Similar SQL text
alone cannot establish which write you sent.

The same rule applies to [TRUNCATE TABLE](tables.md#clearing-a-table).
A recovered native `truncate` command returns the original removed-row
count in both fields. The console shows both counts. PostgreSQL clients
receive the Transit command tag `TRUNCATE TABLE <n>`. Read the raw status
if a driver does not extract this count. MySQL exposes `n` as affected rows.
A dropped wire connection can leave the outcome unknown. Neither adapter
supplies a native recovery token. Do not automatically repeat the command.

**If definitions differ**, preserve the installation and original saved work.
Use the [matching build](versioning.md#durable-data-and-pending-operations)
to reconcile outstanding operations. Editing a definition, signing new work
or resetting storage destroys the basis for that reconciliation.

## Calls, pages and results

Station calls have durable correlation and recorded reply destinations. A timeout
is distinct from a committed reply or a closed call; late evidence follows the
call's protocol. Registry rebinding cannot redirect a pending reply. Pure payload
codecs cannot forge authenticated origins or broaden the runner's authority.

Use bounded KV/Table/Document pages rather than loading an entire retained
collection. Query frames are provisional until their declared completeness and
digest checks pass. Arrow ownership is explicit; an owned IPC object or C release
callback must outlive consumers. See [queries](queries.md) and [Arrow](arrow.md).

The local application supervisor hosts separately compiled Zig workers. The SDK
packages expose client and framework APIs independently of that supervisor. Native Node
SDKs are distinct from browser query/reactive/application clients and their
credential scopes. See [installation](applications.md) for that boundary.

Exact native/ABI ownership lives in the [client binding guide](../../../packages/zig/transit-client/docs/bindings.md)
and [Station binding guide](../../../packages/zig/transit-station-bindings/README.md).

## Local transport denial

A local socket or firewall denial has cause `AuthorityTransportDenied`; it is
separate from a validated authority `AccessDenied` response. Reads are unavailable.
A command attempt remains uncertain unless its original outcome is established
separately; retain and reconcile the exact signed work. The native ABI preserves
these read/command distinctions, and query, mutation, catalog, application, Board
and serving diagnostics identify the local connection policy as the failed boundary.


## Transaction callers

The [Zig SDK](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/sdks/zig/README.md#table-transactions) exposes signed Table
transaction controls and the shared SQL client. Native SQL, the console and
PostgreSQL/MySQL use the same [local Table transaction semantics](sql/transactions.md).
Successful private DML is provisional. Preserve the original begin handle and
command tokens through uncertain replies; current permissions are required to
observe and settle them. `attachTransaction` is an explicit temporary attachment,
not a new transaction or an automatic effect retry. Other language/Flight APIs do
not acquire transaction support merely by sharing the current protocol definition.

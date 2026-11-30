# SQL session v1

This contract defines the native SQL session interface above Fuze and public
native clients. The [types](../packages/zig/transit-sql-protocol/src/root.zig)
own message shapes; the [generated route and message description](sql-session-v1.schema.json)
is derived from those types.
The shared [definition](../packages/zig/transit-protocol/src/Growth.zig) is
mandatory on every request and response. Its exact spelling is checked before
execution. A version number alone does not establish compatibility.

The native, PostgreSQL and MySQL adapters use the shared SQL execution package.
The database wire contracts remain
in [SQL gateways](SQL_GATEWAY_V1.md).
The [logical result contract](SQL_RESULTS_V1.md) defines statement outcomes and
consumption independently of this carriage.

`SHOW STORAGE FOR name` prepares an exact Table definition in the selected
database/schema and returns its storage observation through the same signed
direct Table operation as typed callers. Each execution acquires a fresh
observation, without creating a retained data cut or invoking maintenance.
The result has metadata kind `catalog`, consistency `independent_observations`
and the prepared definition. Its typed row identifies the observed exclusive
accepted frontier; later physical or logical progress does not change an already
buffered result. Preparation, disclosure, repeat fetch and terminal responses
retain current inspection checks. Definition replacement invalidates the
prepared binding. Backlog inspection counts at most 1,024 pending rows, with
bounded manifest lookahead to establish completeness. Incomplete counts are
lower bounds, never an estimate of the whole Table. Backend paths,
quota use and maintenance failures are not inferred from these durable facts.

`SHOW STORAGE` uses the native signed node storage read. It requires current
realm-wide inspection in addition to the session's database/schema access.
Its one typed row exposes backend/root, conservative physical admission bytes,
direct request/control allocation counters and live maintenance state, limits
and failure category. Unavailable fields are SQL NULL. The metadata observation
has no Table definitions and declares `independent_observations`; it is not a
data snapshot. Preparation, final disclosure, repeated batches and terminal
responses recheck current realm-wide inspection. Each execution observes new
counters; a repeated fetch preserves the original buffered values.

## Transport and authentication

Requests use HTTP/1.1 POST with `application/json`, bounded Content-Length and
no content encoding. `/v1/sql/session` admits data and authentication work;
`/v1/sql/control` independently admits cancellation, observation, non-workload resume and
closure. Workload resume uses the data lane because it may park a bounded wait. The body action must match the selected lane. Duplicate security or
framing headers, ambiguous framing, redirects, browser Origin and forwarded
identity headers are rejected. Responses carry `Cache-Control: no-store`.
Control responses use `application/json`. Result batches use
`application/vnd.transit.sql-result` with the binary framing below. Both require
an exact bounded Content-Length and identity content encoding. Content type
selects the decoder; a JSON batch is invalid. Compression is not supported by
this profile.
There is no cookie authentication, automatic redirect or automatic SQL replay.
The original HTTP total request deadline caps service admission, authentication,
commands and nested foreground native/settings calls on both Unix and HTTP/TLS
listeners. The service command limit, including the session's statement timeout,
can shorten that cap. Reading the body or waiting for a slot does not renew it.
Each control request has its own budget and admission reserve; it does not inherit
an expired data command. These are server-local timestamps, not new message fields.
Expiry after possible acceptance retains the original token and operation for
inspection; it cannot establish a rejection, empty claim or native wait-timeout cut.
If expiry suppresses encoded result data, its cursor closes before the session
can be reused. An execute failure retains its original-token recovery guidance;
a bounded diagnostic can use the remaining HTTP output budget.
Connection reuse is an optimization, never a session identity. Idle HTTP headers
have a one-second deadline; clients replace a quiescent transport before sending
new work. This does not replay a request. Fixed byte identities and SQLSTATE use
JSON integer arrays even when their bytes form printable text. Text fields use
JSON strings. The canonical authentication binding uses a compact JSON array of
its five fields with these same rules.

Remote exposure is explicitly configured. HTTPS uses verified certificates and
system roots or a configured CA. Password accounts authenticate with
SCRAM-SHA-256, using the existing printable-ASCII password/verifier profile.
`hello` reports the exact definition, persistent server instance and bounds.
`open` selects account, database and optional service-owned source binding.
The SCRAM challenge includes `b=<lowercase SHA-256 hex>` in its server-first
message. This commits the authenticated transcript to the canonical encoding
of definition, instance, account name, database and source. The client verifies
this binding and the server-final proof. Authentication challenges expire,
consume bounded slots, and can be completed once. Credentials are revalidated
before opening and on subsequent protected operations.

Explicit trust authentication is restricted to configured loopback listeners.
Local native carriage uses HTTP on a private Unix socket. Peer authentication
uses the operating system's socket peer credential and the configured owner UID;
request fields and forwarding headers cannot assert that UID. Peer accounts do
not permit TCP trust or password login implicitly.

`opened` returns a random 256-bit secret session handle, account identity and
selected database. Handles are credentials and must not appear in logs, URLs or
error text. Subsequent requests name the persistent instance and session.
A mismatched instance rejects before account work. Restart invalidates temporary
handles, even when it preserves the persistent instance and operation history.

## Lifetimes and concurrency

A logical session belongs to the SQL service, independently of any HTTP socket.
Its settings, prepared metadata and read cursor survive transport replacement.
The finite idle lease uses the gateway's `limits.session_lease_ms` (30 seconds
by default), configured locally as `sql.native.session_lease_ms`. It is independent
of `sql.idle_ms`, which controls PostgreSQL/MySQL wire connections.
`touch` renews the idle lease after checking current credentials and database
authority; it does not reset settings or replace an active result.
Closing an HTTP socket does not close the session. Closing/resetting a session,
its idle lease expiring or the service restarting releases temporary state.
PostgreSQL and MySQL adapters tie logical session closure to their wire connection.

Each enrolled account has one active fenced runtime, a Catalog activation revision
and paged database recovery. Sessions share this owner, never its private keys.
One session has one borrower of each native transport and at most one active
interactive result. Concurrent commands on that session return busy; commands on
other sessions retain their own bounded execution slots. A cancellation request
can set the current query's cancellation flag without borrowing its transport.
A query target of 32 zero bytes means the current request of this authenticated
session, including execution before its first response. Other query targets
identify that session's result cursor.
Tasks are joined before releasing their sockets, allocator, snapshot or spill.

Preparation discloses authorized metadata without opening a snapshot. `prepare`
returns a temporary statement handle, result schema and parameter descriptors;
`describe` rechecks authority. `release` closes a prepared handle. `execute`
accepts SQL directly or a prepared handle, and typed bound parameters. Native
mutations require an admission token and SQL text so retries remain meaningful
after a session disappears. INSERT, UPDATE and DELETE attempt foreground
completion within the request's existing budgets. An `operation` response may
already be terminal with verified owner counts; Catalog pending-index settlement
can finish separately. Interrupted execution retains the same accepted operation
for recovery. Status reads do not execute pending work. The client can retain preparation for reads without
making it durable. Adapter-specific admission restrictions remain in the wire
adapters; the native codec preserves Fuze logical types.

Existing native Stream/Queue workload tokens appear as operation kind `workload`.
Status observes the original native receipt or recorded closure under current
rights, preserving its saved intent and binding in `workload` evidence. Missing
receipts and bounded owner recovery remain pending. Database recovery executes
or cancels only that saved work, except waited claims described below and discharges pending accounting through the
Catalog terminal-evidence gate; it never recompiles saved SQL. Native group
assignment and explicit native read-release tokens are outside this SQL profile.

`result_kind` specifies command or retained rows. `result` accepts a workload
operation in the same account, selects its original authorized database route,
and opens its frozen projection against the original append/consume/claim/renewal.
Post-buffer disclosure, repeat fetch and empty/terminal responses recheck current
rights. A new result cursor starts a new consumption of that same selection;
it cannot renew a lease, ACK, NACK, commit an offset or release native retention.
Result/recovery messages never admit another workload operation. `execute`
separately supports single-partition `PRODUCE INTO` and `ENQUEUE INTO`, with a
required client token. Preparation binds the exact declared schema; admission
freezes the bound native request and optional RETURNING projection in its
workload intent. RETURNING exposes the original result through this same
operation/result lifecycle. Positional `CONSUME` also requires a client token;
its exact source, typed predicate and nullable logical LIMIT are frozen in the
workload intent. The native owner retains the upper cut once at acceptance.
Returned rows may complete at LIMIT before native exhaustion; the final cursor
preserves that distinction. Its prepared descriptor has a row schema and the
mutation-admission flag because accepting the read retains native history.
Partition-routed `CLAIM` also requires a client token and retains its exact
original lease selection. Its positive LIMIT is an acquisition maximum; result
delivery has no filtering or limit. The frozen duration must satisfy the declared
lease policy before admission; native time, FIFO and capacity checks remain.
A multi-partition Queue requires a predicate that establishes one exact partition.
The saved claim also owns its typed payload/metadata predicate. Native readiness,
selection and replay evaluate it before acquisition; original-result delivery
exposes every selected lease. Predicate scan limits and refusal semantics belong
to [Queue acquisition](QUEUE_V1.md#predicate-aware-acquisition). CLAIM may
project the exact original binary `_receipt_handle`. `ACK ON QUEUE ... RECEIPT`
and `NACK ON QUEUE ... RECEIPT` each require a new client token, freezes that lease and completes as a command with
verified native settlement evidence and no relational counts. Its current
preparation metadata may follow a compatible declaration change while its lease
retains the original interpretation. NACK optionally binds an absolute UTC
`WITH (visible_at = ...)` timestamp at whole-millisecond precision; omission
freezes zero. Native retry/backoff, FIFO and exhaustion policy remain authoritative.
Original recovery never recalculates that visibility request or releases the
claim payload pin. `EXTEND LEASE ON QUEUE ... RECEIPT ... BY ...` freezes an
extension of the supplied expiry and a descriptor-only result plan. On accepted
settlement it returns one binary `_receipt_handle` row, with original renewal
selection and completion evidence. Reopening preserves that exact renewed handle
even after later lease changes; it does not assert current liveness. Disclosure
requires current settle rights, including repeated and terminal batches, without
additional payload READ rights. Data appends, consumption and acquisition
still require their exact preparation interpretation. GROUP binds an explicit
native assignment/checkpoint binary descriptor. COMMIT OFFSET binds the original
read receipt and authenticated completion progress, using the same workload
token and command-result lifecycle. Inside an attached serializable read/write
transaction, non-`RETURNING` `PRODUCE INTO` and `ENQUEUE INTO`, `COMMIT OFFSET`
and `ACK` execute as provisional workspace statements; `PRODUCE`/`ENQUEUE
RETURNING`, `CONSUME`, `STREAM_SLICE`, `CLAIM`, `NACK` and `EXTEND LEASE`
refuse with SQLSTATE `0A000` without implicit autocommit.

### Queue wait attempts

`CLAIM ... WITH LEASE ... WAIT ...` freezes a positive whole-millisecond wait
duration of 1–1000 ms in the canonical saved intent. Its exact native claim,
source, projection and wait policy share the SQL token fingerprint and saved
content commitment. Missing policy fields or foreign definitions reject before
execution; null policy means ordinary non-waiting work.

A first admission makes at most one native wait attempt. The native owner retains
its waiter, worker, declaration, FIFO, lease, capacity and publication checks.
SQL owns no partition lock while parked. A native timeout leaves the original
SQL operation `ready`, with no outcome, authoritative counts or accepted workload receipt.
Its optional `wait` observation identifies the saved content, native binding,
duration and nullable timeout cut. Only a response to an actual timed-out attempt
contains that cut. Status after timeout or replacement carries null `timed_out`;
it cannot reconstruct a lost timeout observation. A cut confers neither acceptance
nor retained payload coverage.

Passive recovery and same-token execute only inspect waited claims or perform
an explicitly requested cancellation. They never issue a plain claim or restart
a wait. `resume` of the original workload identity explicitly requests at most
one more attempt through the data lane and current account/database rights. It
uses the same saved request and fixed duration with a new transient native
deadline. Lost replies and interrupted waits require original-outcome inspection;
they authorize no automatic attempt. Already accepted empty/nonempty claims or
closures return the original receipt without reselection or lease renewal.
Cancellation races resolve through the native original-operation owner.

The shared client returns `StatementOutcome.unresolved` with reason `waiting`
and this typed observation. `Executor.resumeWorkload` explicitly resumes that
original account/instance/token/operation, then either returns another pending
observation or opens its original result. PostgreSQL returns SQLSTATE 57014;
MySQL uses its existing error 1317 / SQLSTATE 70100 mapping. Both include the
original gateway operation ID when no claim completed; neither
returns `CLAIM 0` or successful empty rows. The console reports a nonzero outcome
and includes original recovery identity in JSON. These callers may use native
status/resume/cancel under current authorization; repeating SQL creates new work.

### Stream wait attempts

`CONSUME ... WAIT ...` uses the same saved-policy, initial-attempt, passive
observation, explicit resume and cancellation lifecycle as Queue WAIT above.
The saved native work is exactly a Stream consume, and the pending command is
`consume`. Duration is 1–1000 whole milliseconds, owned by the canonical SQL
intent; it does not change the underlying native consume identity.

SQL fixes one partition and positional start or binary group assignment/checkpoint.
The native request has `until = null`: a fresh wait becomes ready when
`from < next`. SQL upper-offset comparisons remain output predicates and do not
set a native upper frontier. Payload predicates and LIMIT, including LIMIT 0,
do not affect readiness. Native acceptance selects one finite cut; filtering may
then yield an empty result. Later appends cannot extend that accepted cut.
An observed timeout carries no read receipt, retained pin or authenticated progress.
Current rights, retention, definition and group generation/checkpoint checks
apply on every native attempt and before disclosure. A final authorized check
can accept ready work even at the deadline. Native `recovering`, timeout and
missing/lost replies remain nonterminal observations, not permission to recapture.

Resume and result reopening return the original receipt or closure. Successful
grouped completion retains authenticated progress for a separate `COMMIT OFFSET`;
row counts, closing a result and waiting never settle progress or release a pin.
PostgreSQL/MySQL and console pending outcomes carry the same original identity
and diagnostics as Queue WAIT; they never report a timeout as `CONSUME 0`.

Prepared descriptions always include `schema`. It is null when the statement
returns no rows, including DML and schema commands; parameters and the mutation
flag remain explicit. Row-returning statements have a logical schema even when
execution returns zero rows. No empty logical structure stands in for command
completion.

The description's mutation flag also covers row-returning effects such as
`SELECT transit_reload_conf()`. Row shape alone never establishes read-only
admission. Ordinary command-versus-row execution dispatch remains separate.

The native profile accepts CREATE SCHEMA, ALTER SCHEMA ... RENAME and DROP SCHEMA
RESTRICT through the direct catalog. Preparation freezes the expected schema and
requested owner without allocating IDs or publishing work. Catalog accepts a SQL operation ID bound to the complete frozen intent.
CREATE retains its independently prepared schema ID in that original intent. Its `GIR1` reference carries the session's selected
namespace separately from the changed namespace binding. Current database/schema
ownership and requested-owner SET eligibility are checked by the existing native
authority. Registration, direct acceptance and SQL recovery settlement remain
separate recoverable decisions. Namespace completion has zero matched/changed
rows and a catalog position; the shared completion kinds are `create_schema`,
`alter_schema` and `drop_schema`. Current rights govern all outcome disclosure,
including retired schemas. A prepared schema cannot follow name replacement or
definition drift. Rejected and cancelled schema outcomes include an owner-projected
diagnostic; dependency rejection does not disclose the blocking object's identity.
These forms do not execute through the PostgreSQL/MySQL profile
and do not change a session's configured namespace.

## Table transactions and recovery

The service accepts BEGIN [WORK|TRANSACTION] and START TRANSACTION, with optional
ISOLATION LEVEL SERIALIZABLE and READ ONLY or READ WRITE, COMMIT, ROLLBACK,
SAVEPOINT name, RELEASE [SAVEPOINT] name, and ROLLBACK [WORK|TRANSACTION] TO
[SAVEPOINT] name. Defaults are serializable read/write. Other isolation levels,
chaining, nested transactions and multiple statements in one request reject.
The [transaction reference](../docs/handbook/reference/sql/transactions.md) defines
the supported local mixed-participant domain and exclusions.

BEGIN acquires the current authorized catalog object set (`authorized_catalog_objects`:
accessible Tables, row Documents, direct KV stores, and partitioned Streams/Queues
under their mode-specific rights) under one stable
name/definition basis. Table/KV reads, Table DML, KV `PUT`/`DELETE`, and
non-`RETURNING` `PRODUCE INTO`/`ENQUEUE INTO`, `COMMIT OFFSET` and `ACK` use the
exact private workspace revision; append-only and settle-only principals can
stage transactional Stream/Queue work without Stream/Queue `READ` grants.
DDL, `PRODUCE`/`ENQUEUE RETURNING`, `CONSUME`, `STREAM_SLICE`, `CLAIM`, `NACK`,
`EXTEND LEASE`, captured/source queries and configuration mutations cannot join
it and fail with SQLSTATE `0A000` without implicit commit. Statement
completion is provisional as defined in [logical results](SQL_RESULTS_V1.md).
Savepoints preserve original statement identities and conflict dependencies.
A statement error leaves the attachment failed; ROLLBACK or ROLLBACK TO an existing
savepoint can recover it. Failed or pending work never implicitly commits.

Each control or private state/log statement first binds the caller account/token to its exact
native child command through `DirectTransactionCall`. The outer operation receipt,
child statement/control identity and transaction decision remain distinct.
Bounded retries and database recovery advance that frozen command; neither
recompile SQL nor allocate replacement work. Generic cancellation records a stop
request without aborting a transaction or rewriting its eventual decision.
An uncertain command blocks unrelated new work on the same attachment until its
original command is resolved. Status is observation only; explicit execution and
session reconciliation may update that session's temporary attachment.

`context.transaction` is null or the current handle. `attach_transaction` on the
data lane validates an original handle against current credentials, connection,
transaction identity and durable status, and returns `attached`. An already active
session cannot attach another transaction. Reattachment does not reopen a decided
transaction. No status lookup implicitly attaches it. Native callers retain the
handle and original command tokens across session/gateway replacement. Wire
adapters report original recovery material for uncertain commands.

Session expiry, socket closure and gateway replacement release temporary cursors
and prepared state but do not imply rollback or expiry of durable history. This
profile has no transaction lifetime timeout. Explicit COMMIT/ROLLBACK closes the
transaction; bounded account reservations backpressure abandoned transactions
until an authorized caller recovers and settles them. Database recovery continues
accepted decision and cleanup work independently of the initiating socket.
Transaction pins and provisional roots remain retained until that owner releases
them. Resetting or changing the selected database while attached rejects.

Every private result fixes its workspace revision. Disclosure rechecks that
revision and current permissions after buffering, including repeats, metadata,
empty results and terminal counts. A later statement/savepoint control or decision
invalidates the old cursor; it cannot be silently reopened against another basis.

A row Document SELECT reports a `document` observation with the acquired
collection receipt. A private read reports `transaction_document` with the
transaction handle, common cut, frozen source pin and exact staged actions.
The gateway records the collection acquisition and release identities in a
durable read slot before dispatch. Buffered rows and terminal counts require
current access to the same definition and source.

## Logical results and fetch acknowledgement

The selected result encoding is `transit.sql.result.v1.binary-columns`. Result
schemas carry raw FTY1 descriptors and values use binary columns. Integer and
decimal values do not pass through JSON floating-point conversion. Nested
containers, binary, NULL, missing, type errors and conflicts retain their logical
distinction. Prepared metadata descriptors and standalone FVL1 parameters still
use canonical lowercase hexadecimal in their JSON control messages. Their
existing recursion, child and byte bounds apply.

Every result body starts with this 192-byte header. Integers are unsigned,
little-endian; byte identities retain their exact bytes.

| Offset | Bytes | Meaning |
| --- | --- | --- |
| 0 | 4 | `TSR1` |
| 4 | 32 | Shared current definition, decoded from its hex identifier |
| 36 | 16 | Persistent server instance |
| 52 | 32 | Result cursor |
| 84 | 8 | Batch ordinal |
| 92 | 4 | Logical rows in this batch |
| 96 | 4 | Flags: 0 for data, 1 for verified terminal |
| 100 | 8 | Cumulative terminal row count, zero unless terminal |
| 108 | 32 | SHA-256 of the canonical FTY1 schema |
| 140 | 32 | SHA-256 of the canonical observation JSON |
| 172 | 4 | Schema byte length |
| 176 | 4 | Observation byte length |
| 180 | 4 | Column count |
| 184 | 4 | Workload completion JSON byte length, zero when absent |
| 188 | 4 | Zero reserved bytes |

Ordinal zero includes the schema immediately after the header, followed by
canonical observation JSON. Subsequent ordinals set both lengths to zero and
retain the two commitments. The reader validates the initial descriptors against
those commitments before exposing rows. Schema is at most 16 KiB, observation at
most 64 KiB. Observation JSON uses the shared type's declared field order and
compact serialization. A descriptor commits meaning; it does not grant access
or retain a source.

When present, workload completion JSON follows the schema and observation bytes
and precedes the column directory. It is bounded to 16 KiB and is permitted only
on a terminal frame. It carries the shared result model's original intent and
native delivery position; the terminal row count remains in the header. The
reader checks it against the original workload observation before recording
completion. Ordinary results have zero workload completion bytes. These shared
codec shapes do not themselves enable workload SQL or service result reopening.

The descriptors are followed by one eight-byte directory entry per column:
absolute `u32` offset and `u32` byte length. Zero padding aligns the first column
and each following column to 64 bytes relative to the body. Columns appear in
schema order, without gaps other than canonical zero alignment padding. The last
column's padding ends the body exactly. Each column is a current-definition
plain TCP1 page, using the [physical column layout](TRANSIT_STORAGE_V1.md#qualified-plain-value-buffers)
without acquiring storage identity. Its row count must match the frame. Common
scalar types use aligned Arrow-compatible validity, offset and value buffers;
other types use canonical schema-bound cells. State tags and error/conflict
details are always retained. The decoder validates every lane and the logical
field's optionality, nullability and type before disclosure.

A nonempty batch has one column per schema field. An empty terminal batch has
zero columns and retains the schema/observation commitments. At most 32 rows and
1 MiB of canonical schema-bound cell bytes are admitted per batch, independent of
physical framing. The full HTTP body remains bounded at 4 MiB. HTTP receivers
allocate the body at 64-byte alignment; borrowed columns remain valid only while
that response owner lives. There is no hex decoding or row matrix required for
common scalar result columns. Receiving bytes from the socket and constructing
server columns still involve copying; this is not an end-to-end zero-copy claim.

An interactive row-returning execute returns its schema, cursor and initial batch numbered
zero. Fetch requests name the next desired batch. Requesting the last returned
batch repeats its exact retained data after a fresh authorization check.
Requesting its successor acknowledges that batch and advances the same iterator;
all other ordinals reject. At most one unacknowledged batch is retained per
cursor. A duplicate concurrent fetch cannot advance the iterator twice.
The final batch remains repeatable until closed or expired. Every batch carries
the same observation commitment and an explicit terminal flag. The shared API
projects that flag into nullable `completion`. Completion contains the cumulative unsigned 64-bit
logical row count; checked arithmetic rejects overflow. Repetition does not add
to this count. The client compares it with uniquely received rows before exposing
successful completion. Empty terminal batches are valid after earlier data and
do not begin another result. Missing completion, EOF and closure never establish
exhaustion. A known final data batch carries completion directly.

Each data result carries an `observation.data` basis: an explicit source cut, a retained
Table cut, or an ordered independent-Table snapshot vector. A Table basis binds
its catalog/branch/object, exact definition, physical and logical frontiers,
retained pin content, source commitment and schema. Independent Table cuts do
not establish a common catalog-wide snapshot; repeated aliases share one pin.
`observation.metadata` distinguishes catalog, settings, prepared plan and probe
observations. DESCRIBE and EXPLAIN identify their exact prepared definitions;
source inspection identifies its declared source contract and schema. Paged
catalog relations declare independent observations, with no invented global cut.
Settings identify the observed configuration revision, when a page was read, and
the session-settings commitment. A metadata descriptor is not a retained data
snapshot. Observation and schema remain identical throughout a cursor, including
repeats and terminal responses. A basis identifies observed data; it grants no access.

Command replies carry `CommandCompletion`: typed command kind, domain outcome,
applicable matched/changed counts, original operation identity where applicable,
pending-restart state and an authorized diagnostic. Session SET, RESET and empty
statements have no durable operation or row counts. Empty statements complete
unchanged without fabricating a zero-column relation. Durable Table/schema
commands expose their original owner's counts, including authoritative zero
counts for declarations. Configuration and captured commands have no row counts.

Lost/expired session or cursor state reports an incomplete result. The server
never reopens a snapshot or silently skips to a new cut. A new session cannot
resume an ordinary interactive SELECT. Explicit captured execution uses its
separate durable query owner and operation reference.

Before an ordinary Table result opens, snapshot preparation may race a Table
publication. A conflict alone does not permit changing the acquisition identity.
The service may prepare again only after current owner inspection proves that
the original pin is absent and its exact frontier is permanently past. It records
closure before the next acquisition, validates the same object/definition and
bounds preparation to four attempts. Accepted or uncertain pins keep their
original identities; an opened result never changes its observation basis.

## Durable admission and recovery

The account-scoped token is a caller-generated 128-bit value. Its durable index
commits the request fingerprint and original operation identity. The fingerprint
covers instance, account, database/source binding, SQL text, canonical logical
parameter encodings and execution mode. The Catalog binding fixes the signing
principal and role; changing the binding does not inherit an existing operation.
Concurrent identical tokens bind to one operation. Different content conflicts.
SQL text equivalence is never inferred.

For eligible foreground Table mutations the Table decision records the token
and the mutation or refusal in one WAL frame. Native, console, PostgreSQL and
MySQL use this owner. A foreground caller can receive the original matched and
changed counts in that response. Explicit deferred admission retains its
separate Catalog binding. Both routes honor the first accepted token.

Admission has distinct observations:

- `ready`: complete validated intent and its token are durably accepted.
- `uploading`/`active`: an explicit captured Query owner is progressing its work.
- `terminal`: the original domain outcome is recorded and currently authorized.

Database admission never exposes a reserved or partial-upload SQL operation.
Complete intent staging precedes token acceptance. Unreferenced staged content
is not accepted work.

Only a complete frozen intent can become accepted execution. Retries return the
original identity and state; they never compile fresh SQL for an existing token.
A reservation interrupted before publication can remain incomplete. Status does
not turn incompleteness into absence or dispatch new work. Explicit resume and
the recovery worker act only on the original published intent reference. Complete
content staging, reference publication, committed dispatch eligibility, direct
admission and terminal evidence are separate boundaries. A private native control
receipt alone does not establish Table acceptance.

Operation status requires a nullable `command` field. Table commands derive it
from the retained typed intent once published; it is absent while that intent is
unavailable. A terminal operation supplies it. Configuration and captured owners
report `reload` and `capture`. Neither a client nor a renderer reparses SQL to
guess the command kind. Terminal status projects to the same command completion
whether observed immediately, through the original token, or after replacement.

Operation identity includes the persistent server instance in the envelope,
account identity, owner kind and durable ID. `status` accepts a known operation
or token. `operations` pages account-scoped history by its append-only ID.
A caller that lost all correlation can inspect this history and select an
operation explicitly. The server never matches operations by similar SQL.
The index stores Table, configuration and captured-query references together.
Configuration references retain the original 128-bit reload identity, selected
binding and expected configuration generation. `owner_operation` exposes that
identity; `configuration_phase` distinguishes applying, applied, pending restart,
rejected and partial. Observation does not reload. Resume submits the original
owner request; configuration cancellation is unsupported. This does not create a
cross-domain transaction.

A database with a registered finite-query Queue accepts a native SELECT over a
current Table, two joined current Tables, or a single-partition SQL-row Document.
Use `execute` with `captured: true` and an original caller token outside a transaction.
Admission freezes the source definitions, frontiers, typed operands, output
schema, signed acquisition requests, job and Queue append. For a join, the
account stores the relational SQL, dialect and budgets with both ordered source
grants. The executor binds those operands against the two retained schemas.
The SQL token binds this work before upload. A replacement gateway resolves the same
publication and Queue append. A pending cancellation can close before dispatch.
Once dispatch has started, recovery settles the original enqueue and requests
cancellation of that job. A missing reply leaves the outcome unresolved.

A joined result reports both independent Table snapshot coordinates in query
source order. The result reader verifies the ordered member commitments against
the original job and checks current SELECT rights on both sources. If an exact
Table frontier becomes irreversibly unavailable before acquisition, the worker
records the missed original and closes the other pin. A transport error alone
leaves the query pending.

The Queue executor retains the input and Arrow result in its registered KV.
Status and result reads require the requester's current database, schema and
source grants. The result service verifies the original source and cursor before
returning a page. The SQL result carries the Table cut commitment and logical
source schema fingerprint for a Table. For a Document, SQL retrieves the original
collection or single-revision receipt by its acquisition identity and verifies its
commitment against the retained result. A projected logical revision carries a
`document_revision` observation with its target, exact revision and signed read
cut. This lookup also works after the worker releases the pin.
Empty and repeated terminal batches carry the same
coverage and authorization obligations. The SQL account reserves 64 KiB for
this operation's recovery record. The saved request supplies its execution
budgets. The worker can record a rejected result when a signed observation
proves that the original Table pin is absent and its required frontier or
definition has advanced. Exhausting the saved request, result or relational
memory budget also rejects the job. The Queue can then process its successor.
A rejected operation has no readable result, including any pages it staged
before rejection. Historical Tables, projected schemas and views require their
own capture support.

For an explicitly selected Query source, captured execution requires its
service-owned binding and a token. Catalog accepts the exact compiled bundle and original Query namespace before native
Query admission. Each complete signed upload/control request is published in a
Catalog recovery record before dispatch. A CAS source lane retains that request
through uncertain sends and records receipt and processed-input evidence before
allowing its successor. Status does not create a lane. A replacement resumes the
same published bytes; it never recompiles the token's SQL.

A captured Table bundle freezes its direct data interpretation, expected cut,
executor and pin operation before Catalog publication. The native source resource
holds computation progress independently of the catalog's data resource. Recovery
uses the published delegation; observing or resuming an operation does not capture
current data again. Interactive Table sources use Catalog-owned cached direct pins whose
original connection and current configured credential govern cleanup.

`result` opens a new temporary result cursor for a complete captured operation in
the selected source binding. Current Query-owner authorization and its complete
manifest determine disclosure and coverage. Fetch acknowledgements are identical
to interactive results. After disconnect/restart, a caller can authenticate again,
inspect the original token and open the retained result from its beginning.
Cancellation first settles any published request, then uses the Query owner's
cancel operation; it does not continue an unfinished upload.
An operation can carry its currently authorized owner diagnostic, including the
captured query's failure stage, source witness and budget dimension. This is
recorded domain evidence, distinct from a transport error or a pending status.

`context` lists currently authorized service-owned source names for the selected
database. Source bindings contain the server's connection, key reference, decoder
or Table/Document definition, SQL alias and budgets. Clients supply only the name.
A source entry selects either a `workspace` route or a `document_revision`
route. The latter supplies a direct database connection and a named projection
over one Document target, with an optional fixed revision and bounded Fuze
execution limits. An interactive read journals its pin and release identities
before acquisition. The `document_revision` observation identifies the signed
request, original cut, selected revision and retained source. Repeated and
terminal batches require current permission to disclose that pin.

Capturing that same SELECT uses the database's registered Query Queue. SQL
persists the source name and binding fingerprint, the compiled projection and
its typed operands under the original token. A replacement resolves the
recorded requester and checks its current identity, login role and source
authorization before reporting status or reading retained pages. The account
can inspect the token from a fresh session without selecting that source again.
Changing the source binding prevents use of the old token through the new
binding.

The source caller has a dedicated principal sequence and the SQL account's login
role and selected database role. A declaration alone grants no native access.

Accepted work survives session closure, transport loss, idle expiry and service
replacement. Cancellation follows the owning domain's publication rules and
does not promise rollback or external cancellation. Sending the same SQL again
through PostgreSQL or MySQL creates new work; their wire protocols do not carry
this native admission token.

## Authority, bounds and failure

Errors before durable admission, including invalid session settings and SQL
validation, do not request operation observation. Errors while locating an
existing token, admitting work or observing accepted work can require checking
the original token. A conflicting token is rejected and never substitutes the
original statement's result for different SQL.

Current account enablement, credential epoch, selected role and object rights
are checked before protected metadata, each result batch (including repeats and
empty results), and terminal counts. The service clears protected buffered state
when validation fails. Knowledge of a handle does not transfer account authority.
Session expiry does not retire the account or expire durable history.
Metadata batches retain bounded authority subjects for their catalog rows and
configuration-origin fields. Their checks run again after materialization and
before repetition; the enclosing session grant alone is insufficient.

Messages are at most 4 MiB, SQL at most 1 MiB, batches at most 1 MiB of encoded
logical payload and 32 rows, and parameters at most 65. Prepared handles, active
sessions, per-account sessions, handshakes, in-flight data/control requests,
resident memory, spill, execution time and idle leases have explicit bounds.
Durable quotas reserve space before admission and do not bound collection size
with resident arrays. Pressure cannot delete accepted operations.

The server batch builder has independent row/byte limits and copies borrowed
source rows before another pull can reset scratch memory. It can span storage
pages or execution vectors. A row that does not fit the remaining byte budget
stays with its bounded source state for the next batch. A row too large for an
empty batch fails explicitly. Builder rows, retained source state, replay data
and serialization all remain charged to the session's resident allocator.
Each selected-source captured operation reserves 1 MiB of retained recovery content, with at most
1024 finite publication attempts; incomplete proposals consume that reservation.
This is an operation bound, not a bound on account history. Source declarations
are limited to 32 per account. An account's capture lane serializes submission
steps; query execution and result reads remain with their independent owners.

Errors contain a bounded code, SQLSTATE, safe message, retry classification and
optional original operation observation and structured owner diagnostic. They do not contain SQL text, stored value payloads,
passwords, session secrets or private paths. A transport failure cannot establish
whether a mutation was accepted. Clients recover by the original token on the
same instance; arbitrary request retries are not a transport policy.

## Assistance coverage

`assist` is read-only grammar and currently authorized metadata acquisition.
Its required `coverage` is `complete` or `limited`; `status` is `ready`,
`inside_text` or `unsupported`. Empty limited results do not establish absence.
Only a complete, ready one-item result establishes a unique matching candidate.
At most eight ranked candidates and 128 catalog pages are retained/acquired per
request. The range uses UTF-8 byte offsets in the original input; context is the
active statement at the cursor, including its suffix. Completion never executes
statements, samples row values or grants permission to execute a suggestion.
Settings contexts use the authorized configuration owner. Transport failure is
unavailable acquisition, never an empty complete result.

The assistance coverage cutover replaces the shared native definition. Missing
coverage/status and foreign definitions reject; there is no fallback decoder.

## Application schema and data migrations

`migrate` on `/v1/sql/session` executes reviewable, resumable application schema
and data migration actions (`plan`, `inspect`, `apply`, `status`, `resume`,
`verify`) in the session's authenticated account and namespace, returning a
typed `migration` report (`migration_result_v1`). The exact ledger layout,
deterministic step tokens, schema drift reconciliation and recovery rules are
specified in [Application schema and data migration v1](MIGRATION_V1.md).

## Selected historical catalogs

The [historical catalog contract](HISTORICAL_CATALOG_V1.md) owns selection,
original-operation acquisition, publication, current disclosure and bounded
release. It reuses `DataLifecycle.Snapshot` and the direct Table authority.
SQL `AS OF SNAPSHOT` binds that catalog before names and schemas; optional
`IN SCHEMA name` resolves the namespace within that retained catalog and freezes
its stable ID without changing session settings; historical
SELECT observations carry its immutable identity and exact source evidence.
Metadata observations retain catalog attribution without claiming row execution.
An independent source vector is not an atomic cross-Table cut.

Historical SELECT, DESCRIBE and EXPLAIN also accept the explicit projection
suffix defined in the historical catalog contract. Source catalog and data
provenance remain unchanged; target definition, schema, acceptance frontier and
mapping policy are separate observation fields. Prepared CURRENT targets resolve
once. Metadata preparation has zero data reads, pin acquisitions or mutations.

## Native Queue dataflows

Native cohosted sessions accept the public-data Queue program profile described
in [APPLICATION_PROGRAM_V1](APPLICATION_PROGRAM_V1.md#installed-sql-profile).
CREATE and controls produce ordinary `dataflow` command outcomes. Applied CREATE
means the immutable declaration and dependency/control state were published;
applied ACTIVATE means the control transition completed, not that input was
consumed. The original SQL token, fingerprint, declaration identity and saved
control bytes remain the recovery basis. A different body cannot reuse that
token. No request timeout or lost result creates a replacement operation.

AUTHORIZE requires an explicit role operand for Queue programs. The service
resolves it before saving the native control request; recovery cannot resolve it
again against changed names or settings. Publication and controls require the
native cohosted profile outside an explicit transaction. PostgreSQL/MySQL,
source-backed sessions and standalone remote gateways do not admit this profile.

SHOW and EXPLAIN use the shared result lifecycle. Their metadata observations
list exact resource definitions with `independent_observations`, not an atomic
data cut. SHOW additionally names the computation definition and currently uses
the publisher's original connection. It rechecks current resource metadata and
control KV read permission at preparation, advancement, buffered disclosure and
terminal repetition. EXPLAIN does not publish, acquire Queue input or dispatch
effects. Queue checkpoints are not accepted by the finite `SHOW ... REVISION`
interface. Unsupported host facilities and multi-partition input reject before
SQL admission. Migration planning recognizes the computation owner and rejects
Queue programs until its dependency-evidence adapter is implemented.

## Native connector declarations

Native cohosted sessions admit CREATE CONNECTION, CREATE SOURCE, RETIRE SOURCE
and restricted DROP through the shared Catalog owner. SQL resolves the CONNECTION
under its inspection permission, then checks USE when binding it. SOURCE requires an explicit
`source_executor` in the selected database binding. The binding commitment and
saved request include that selection; recovery cannot replace it with the caller
or a new configuration value. Omission disables source creation and EXPLAIN.
PG/MySQL/Flight, standalone services, source-backed query sessions and explicit
transactions do not admit these declarations. Execution controls remain rejected
before admission even through a typed Catalog caller.

The SQL operation kind is `connector`. Initial admission uses the Catalog's
owned original-record protocol: reserve the token/content commitment before
writing a complete typed `DirectSourceClient.Saved` request inside the SQL
initial envelope. Recovery retains that original, uses its frozen request and
publishes owned progress through `client_progress.advance`. It never reparses
SQL, generates replacement identities or treats an unavailable observation as
rejection. A failure before original bytes become ready remains unresolved;
the native owned-record closure protocol can fence that unready original. A
missing or corrupt retained request cannot be replaced by resubmitting SQL.

SHOW CONNECTIONS/SOURCES, singular SHOW/DESCRIBE and EXPLAIN use the shared result
lifecycle. Lists follow live directory continuations, including empty filtered
pages, and recheck buffered object permissions before disclosure or repetition.
Each result permits at most 10,000 native page requests. Exhaustion reports
`QueryPageBudget` and cannot establish completion for an emitted prefix.
Their metadata observation is independent, not a data snapshot. EXPLAIN resolves
and validates the proposal without selecting identities, reserving, registering,
staging or dispatching. Metadata reports `execution_supported=false`,
`never_run`, and absent poll/publication positions.

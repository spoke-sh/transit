# transit-query-direct

Finite SQL query execution over authorized direct Tables, exported as
`transit_query_direct`. The package depends on Catalog, Fuze and the public
protocol. Its compiled dependency graph excludes Station.

The direct package owns the Table source declaration, its retained scan and
the observation used for coverage checks. A reader compares the exact Table
interpretation and partition before comparing accepted positions. The same
types are available through the public query package.

A private retained query host can record one Table, KV-prefix or Document input in a declared,
worker-owned, non-null binary KV. `RetainedTableInput` commits a signed
acquisition and a permanent pin-owner claim together. The purpose binds the
job, source ordinal, frozen request and exact KV definition. Each acquisition
uses the original caller grant through `DirectTableRetention` or `DirectDocumentRetention`. A replacement
can recover the accepted schema, frontier and pin after an ambiguous reply.
The host records closing before trying to release that pin. A freshly
authorized closure can settle the same original after credential rotation.
The requester can save its finite SELECT submission in a separate declared KV
using `RetainedSelectUpload`. A 4 KiB page and the next ordinal commit in one
mutation. An exact retry after a lost reply returns the saved ordinal. Sealing
requires all pages and the original SQL length and digest. A worker with KV
read access revalidates the sealed bytes before execution. Abandoning a
partial upload preserves its terminal state. The SQL frontend's statement size
limit bounds materialization for compilation.

A retained query can reserve both input slots of a two-source plan in one KV
decision. Each ordinal has its own signed delegation and permanent pin owner.
A replacement can reopen a partially acquired vector, including a Table cut
paired with a binary KV prefix. The two cuts can have independent acquisition
times. A result writer includes both input revisions and the requester's
combined current read privileges in its page decision. Closing changes both
slots together, then releases each original pin independently.

For a finite single-source SELECT, `RetainedTableSelect` checks the original
statement, source name and execution limits before opening the retained cut.
`fill` buffers one bounded batch. `disclose` verifies the active input,
original signed delegation and fresh requester access before handing back
schema, rows or a terminal count. A replacement can execute against the same
cut from the beginning. For a KV source, its signed request binds the exact binary
prefix and the reader resumes its original cut in key order. Its cursor and previously delivered prefix are local.
An interactive Document requester can open its own signed receipt with
`RetainedDocumentQuery.openOriginal`. A bound Fuze plan must match the
receipt's declaration, frontier and acquisition identity. Every batch,
including repeated completion, checks the live pin. Hosts that buffer rows
use `schemaCurrent` to recheck the requester before sending rows or metadata.

For a Document source, `RetainedDocumentQuery` executes against one exact
SQL row collection or projects a typed row from a single revision. The projection pairs
each schema field with its causal path or ordered node. The fields share one
revision pin and one traversal budget. A single-source job can also seal a bound
Fuze plan. Its typed parameter values, source declaration, frontier and pin
identity survive worker replacement. The executor checks the retained schema
and column collations before executing the plan. The worker recovers the signed request and original cut after
replacement. The source authority supplies the collection’s original row
schema and validates its read receipt before disclosure.
A host can persist this traversal with `RetainedTableResult.Writer`. Each
decision writes a canonical logical Arrow page, advances the verified prefix
and fences the input revision under the original requester's Table SELECT, KV READ or Document READ rights. A
replacement traverses the same cut, verifies committed pages and resumes at
the first missing page. It adopts the recorded page size when its budget
permits. Cancellation competes with the next page on the same head revision.
`Reader` opens complete results with a fresh requester identity, checks source
rights around each read, and verifies page order, schema, counts and content.
This works after original pin release and requester credential rotation.
The worker owns a private results KV and the requester owns the upload KV.

For a finite Table SELECT, `RetainedTableQueue.prepareTable` observes the declared
Table, its position and its namespace-specific read authority together. Save the
returned admission and read authority before the first write. On restart,
`submitSelect` resumes the original SQL upload at its recorded offset, verifies
the sealed statement and publishes with the caller’s original enqueue identity.
A changed job commitment rejects before upload progress advances.
For an already observed Table, KV prefix or Document source, `Slot.admitSelect`
binds that position, the requester and executor, and the selection in the SQL
upload. A Document admission also names its exact read and release operations.

A `RetainedTableQueue` registration binds one Queue partition, a worker-owned
binary KV, a requester upload KV, a worker connection, a lease duration and a
result page size. Its Queue schema has one non-null BINARY column named
`request`. After sealing an upload, call `enqueue` with the original job slot,
signed read delegation and a stable append operation. The registered worker
claims one row at a time, reopens the original job and releases its pin after a
terminal result. Its KV cursor records the exact acknowledgement and claim
before Queue settlement and advances only after release. The resulting Arrow
pages use the same requester disclosure checks as explicitly activated jobs.

A SQL caller can publish a two-Table join with bound operands through the
registered Queue. Each Table contributes an exact cut and read grant.
The worker takes both cuts into its bounded spill workspace and returns
Arrow pages under both current grants. Each page identifies the ordered
source commitments, including after release of both pins.

The [public captured job](../transit-query/docs/captured-retention.md) owns
its submission, result authorization and lifecycle.

`ApplicationData` connects Fuze's ordered-program operands to native typed
values, KV point reads and exact revision-guarded mutations, retained single-row
SELECTs, Table row assertions and Stream/Queue append preparation. SELECT keeps
the caller's original snapshot, bounds scanned rows and requests, rejects a
second matching row and checks current read authority after buffering. A
Document result carries the fingerprint of the selected logical head, including
its Document ID, merge epoch, accepted revision and state commitment. A Table
result carries its source fingerprint. KV revisions remain point-value identities.
`CURRENT_REVISION` resolves a single primary key directly in the declared
Document partition. An absent key returns NULL. Inside an atomic block the
lookup uses the same serializable workspace as SELECT. An external guard
records the exact collection cut, including for a missing key, and rechecks
current read authorization and logical changes before the operand is used.
`DO ASSERT SAME ROW` compares every typed value in a serializable transaction;
an existing key alone cannot satisfy it. Prepared mutations preserve the original
operation and use the existing common transaction API. These adapters do not
install, schedule or recover an application. Managed Queue integration remains
tracked by [#430](https://github.com/spoke-sh/transit/issues/430).

`ApplicationBinding` reconstructs immutable native resource definitions, keeping
row positions and current grants out of the compiled identity.
Sink bindings preserve the complete immutable transport profile and exact
connection dependency. Binding requires inspection for retained continuation
disclosure and separate dispatch use. Both remain current native requirements; sinks
are excluded from common data transaction participants. A retained sink binding
does not grant dispatch permission or establish a current activation state.
`ApplicationDeclaration` retains the typed instruction tree, publication connection,
exact dependencies and per-invocation budgets. `ManagedApplication` publishes that
definition through owned records and the shared catalog/KV lifecycle. Its saved
controls separate publication, explicit role authorization and activation;
authorization selects a nonzero executor role without changing the definition.
Every admitted invocation freezes that role, including its transaction, input and
effect identities. Execution checks it against current control; recovery and
cleanup use the original role and never substitute a later one. The permanent
token fingerprint commits the invocation's declaration, role, lease and input
claim; loading, advancing and executing progress verify it even after original
payload closure. Readiness
rechecks current dependency actions through the native owner. `ApplicationSql`
resolves lowered SQL resource operands through their public metadata owners,
binds the complete program and checks the installed host profile before
publication. The cohosted SQL service composes these operations with the default
public-data host; see the [installed profile](../../../contracts/APPLICATION_PROGRAM_V1.md#installed-sql-profile).

Programs using `SECRET` or `SECRET_CURRENT` must bind the canonical
`transit.secret_references` KV definition. Compilation records that requirement;
executable declaration binding rejects missing or duplicate native owners and
merges the implicit read with any explicit use. Readiness requires KV READ and
`use_secret`; common transactions include the secret resource as a read-guarded
participant. An unrelated KV with identical columns cannot satisfy the binding.

`ApplicationInvocation` attaches original work before Queue acquisition and
retains the original claim receipt before reading its input. An immutable input
record contains the initial typed environment and original enqueue operation,
row ordinal and Queue partition behind current input/control read guards.
Recovery metadata contains only identities, receipts and references.
Every data call composes the invocation progress fence with the service lease;
suspend and retire cancel the saved pending token before changing the head.
Input retention does not ACK the Queue message or execute the program.

`ApplicationExecution.tick` advances one persisted invocation phase with a
caller-supplied native expression host. It retains proposed successor values
before dispatching native work. A proposal is not a committed checkpoint.
The host binds separately for each evaluation, after opening any transaction
view, with the current fenced client, original input, invocation and step.
Borrowed binding values cannot outlive that evaluation.
`Context.requireCurrent` rechecks the invocation fence, active control head and
registered dependency rights through the exact executor role. Control checks
observe current state even during an atomic block; data helpers keep their
private transaction view. Each successful bind returns a `BoundHost` with its
expression context and mandatory release callback. Cleanup runs on that exact
context after candidate retention or any failure. Factories serving concurrent
evaluations return distinct borrowed contexts; cleanup cannot select another
request through shared factory state. Failed binding releases any partial borrow. A current observation does not authorize later dispatch
or disclosure without another check.
`ApplicationTransaction` selects exact Table, row Document, KV and log partitions
under the existing serializable transaction owner; read access is required for
write participants as well as declared reads. Native provisional statement
completions and terminal decisions remain the evidence for their original work.
The first committed boundary includes the exact input ACK and a transaction-owned
checkpoint. Later boundaries retain that checkpoint without another ACK.
Single-record SELECT outside an atomic block uses a bounded original read
transaction and releases it before adopting the retained observation.

Failure entry follows verified native abort and drops the failed body's locals.
Guard refusals preserve `EffectGuardRefused` and `ResponseGuardRefused` from the
original typed instruction, alongside application-written `REQUIRE` codes.
A lost or expired transient request enters that failure path while retaining
its distinct reason. It does not cancel the durable input or replace the
original transaction. Public failure-handler state and receipts can still settle
after protected bytes disappear; response delivery remains a separate outcome.
A failed failure handler terminates without recursive entry. Cancellation resolves
the original transaction before deciding whether it committed; it cannot replace
a committed success with refusal. The control head retains its pending invocation
until the original input read is released, so retirement cannot remove its
dependencies early. Cancelled acquisition closes the original claim and releases
any accepted read without ACKing its input. Terminal progress retains native
decision evidence; hosts must retry closing an attached original even when its
progress already says `pending = false`.

`ApplicationEffect` supplies effect bookkeeping through the same native owned
records and conditional progress operations. Its key binds one invocation step;
changed operands conflict with the frozen descriptor. Admission permanently
binds a fresh nonce in the original receipt. Only the successful live admission
returns an attempt; replay and lost admission replies cannot return another one.
Admission first verifies that the exact guarded request is durably retained.
The caller must still verify current sink, program, secret, guard and deadline
authority before sending. This component performs no HTTP and does not establish
honest computation by a caller holding the native identity.

Recorded outcomes distinguish unsent refusal, unknown remote outcome and a
complete response, including loss of its transient protected body. Cancellation
preserves a known response. After a worker fence changes, recovery may record
unknown but cannot authorize another send. An interrupted outcome publication
resumes its exact saved bytes; missing bytes remain unresolved. Closing an
unretained original races retention under the native revision and establishes
that no fresh attempt escaped only when closure wins. The host must withdraw
and join the live task before using that closure path.

The ordered runner retains each effect's pre-step environment and typed operands
before admitting a task. Recovery reconstructs the instruction from that frozen
request without evaluating entropy or protected operands again. A task receives
fixed native references and the exact invocation/service fences; `openEffect`
reopens and validates those originals. Waiting leaves the progress revision
unchanged. A separate result candidate advances the environment only after native
settlement and verification of its protected response handle.

`ApplicationReadSet` retains the actual public Table/KV bases, program head,
dependency checks and native policy revision used by one guard evaluation.
Missing Document/secret rows contribute their read basis. Repeated reads may
advance acceptance bookkeeping, but logical drift or a changed policy revision
refuses the evaluation. The native `check_set` verifies all recorded bases under
publication exclusion. After verification, protected-operand checks may repeat
those reads but cannot introduce another source. The existing 16-check budget
applies; overflow refuses before dispatch. Private transaction results cannot
be used as public effect evidence.

The deployment supplies nonblocking poll, withdrawal/join, release and protected
response callbacks. It must keep a known completion through lost native replies
and release it only after joined, terminal settlement. Cancellation joins the
task before trying to reopen protected operands. An abandoned task becomes
unsent only when native evidence excludes a dispatch; a retained dispatch becomes
unknown. Failure handlers receive that original outcome. These interfaces do not
supply a physical HTTP worker or enable service effect readiness by themselves.

Frozen limits bound each SELECT's requests/scanned rows/result bytes, native
transaction participants/statements/work, each continuation payload and cumulative
retained input/proposal/checkpoint bytes. The request limit also bounds partition
expansion; it is not a count of transport retries. These typed owners currently
execute data instructions and failure continuations. `ApplicationRecovery`
reopens frozen declarations and invocations for bounded service scheduling,
including interrupted final closure and defeated attachment cleanup.
The compiler derives required host functions and facilities from all branches,
failure handlers and the input schema. A deployment-supplied host must report
ready before the service creates or acquires an invocation. Unavailable placement
parks the existing original; accepted transaction settlement and cancellation
cleanup do not depend on host availability. The default host admits public data
programs and refuses protected inputs, effects, responses, handoffs, paging and
deadlines until the corresponding implementation is supplied. These checks
describe placement and support, and confer no native rights.
`ApplicationHost` supplies native public time, entropy, duration, digest and
Document revision observations; the runner retains their original candidate
before advancing. Its JSON/URL helpers share Fuze's bounded lossless parser,
reject duplicate fields and protected values, and preserve exact integer tokens.
See the [program contract](../../../contracts/APPLICATION_PROGRAM_V1.md#protected-values)
for admitted JSON paths, conversions and URL construction.
An explicit physical HTTP effect host is available from `transit-serving-http`.
SQL installation, deployment composition, ingress and response/handoff operations
remain integration work in [#430](https://github.com/spoke-sh/transit/issues/430).
`NOW()` uses the host wall clock; it does not supply trusted native policy time.

`DirectTablePrepared` binds a typed SELECT to an immutable Table definition.
`DirectTableQuery` executes it over an explicitly retained snapshot with bounded
rows, bytes and source requests. `DirectRelationalCompilation` and
`DirectRelationalQuery` supply finite joins and grouped aggregation over explicit
source cuts. Independent Table cuts remain an independent source vector.

The historical preparation entry points bind names and schemas through a
published `DirectHistory` catalog before compiling. Prepared bindings retain
the exact catalog identity as well as each source cut. Historical executors
scan those retained sources and validate current access on every disclosure;
they never substitute a live-name lookup or a newer physical index. Their
borrowed catalog pins remain owned by the original acquisition. The
[historical SQL reference](../../../docs/handbook/reference/sql/as-of.md)
defines the admitted selector and read-only scope.

The caller owns snapshot acquisition and release. Closing an executor releases
its local buffers and spill work; it does not release the caller's retained pin.
Current authorization is checked after computation and before disclosure,
including empty results and terminal batches. Cancellation or failure preserves
an incomplete prefix and never recaptures a different snapshot.

`ComputePool` owns bounded reusable workers and vector scratch. `RelationalSpill`
provides bounded disk scratch for the relational executor. Neither supplies
application scheduling, durable operation admission or an execution authority.
The SQL service and captured-query integration both use these same executors.

`RelationalBridge` exposes neutral requests and a retained-Table session over
the relational executor. It borrows clients, I/O and the spill directory from its
host, which serializes calls and joins them before destruction. Only the current
page can be repeated; each disclosure rechecks current source rights.
`TableChangeReader` supplies snapshot backfill and bounded change handoff over
an explicitly retained direct history lease. Its checkpoint names a complete
acceptance, and reopening repeats an incomplete transaction from its beginning.
Local closure never releases that durable lease. `transit_query` re-exports
these exact modules for captured/interactive composition, and the public Zig
SDK exports `transit_query_direct` independently.

Run `zig build check` and `zig build test` from this directory in `nix develop`.
`-Dtest-filter=<substring>` selects focused existing component schedules.
The [query reference](../../../docs/handbook/reference/queries.md) describes
supported SQL and source semantics; the [SQL service](../transit-sql/README.md)
owns sessions, operation recovery and read-pin cleanup.

`DirectView` expands an accepted single-Table projection/filter over the exact
source declaration. Historical preparation resolves the retained view before
compiling the outer SELECT. Source filtering precedes outer expressions, and
view identity participates in the binding fingerprint and disclosure guard.
DESCRIBE and EXPLAIN use the same metadata bindings. General graph/foreign
execution, view joins, captured views, explicit schema projection and transaction
composition over views remain unavailable. See the
[catalog interpretation contract](../../../contracts/CATALOG_DEFINITIONS_V1.md).

`ManagedTable` composes immutable catalog records, named direct KV control and
common Table/KV transactions for finite recomputation. Save the complete
`Declaration` before `publish`, and save `prepareControl` bytes before
`applyControl`; retries use those original bytes. `inspect` returns lifecycle,
source coverage and the committed transaction decision. The service drives
`start`/`step` with bounded workers and an owned spill directory. Hosts serialize
a work token and retain it until completion. On activation, page pending tokens
with `DirectClientToken.list(client, ManagedTable.workAccount(), after, true)`
and resume their exact `step` calls before discovering new work with `start`.
Declaration and initial work staging reserve original tokens before creating
`SOR1` payloads. Publication retains declarations permanently. Work attachment
saves and executes the exact pending-head KV operation through Catalog; recovery
can discover it before any head write. `closeOriginal(progress)` explicitly
abandons unattached staging under the Catalog fence. A reserved payload needs
the saved staging request to complete creation. Terminal work closes its original
payload after transaction cleanup; closure never releases retained revisions.
Subsequent `DFW1` progress uses Catalog-owned `CPR1` records, with one durable
candidate reservation before byte creation. The open original, current and candidate records
share a 64 KiB token reservation. Superseded progress and closed originals are
collectible; permanent receipts retain their commitments and closure. A terminal work
record stays retained, independently of result-page retention.
A prepared control participant can refuse `inspect` or `start`; recovery must
not depend on reading that participant to discover its pending transaction.

`ManagedRevision.open(manager, declaration, revision, limits)` reads one completed
revision from its immutable schema and row pages, independently of later output
Table writes. `next(&output)` copies each row into a caller-owned arena; reset
that arena only after consuming its rows. Rows follow ascending evaluation ordinal
through a bounded forward page-reference chain, including across page boundaries.
An unordered SQL read of the mutable output Table has no such ordering guarantee. Call `validateDisclosure` after buffering
and before exposing schema, metadata or rows. Reads recheck current source, output
and control access, including empty and terminal results. Defaults bound consumption
to 10,000 rows and 16 MiB of encoded manifest/link/page bytes. Budget stops and failures
do not establish completion. `deinit` frees local memory without releasing the
retained revision or retiring the computation. Result pages and manifests use
transaction-owned immutable records. Their original transaction retains them
through uncertainty; completed abort cleanup permits physical candidate
collection. Committed records retain indefinitely.

See [managed Table computations](../../../docs/handbook/reference/queries.md#managed-table-computations)
for supported SQL, current-policy checks and retention limits.

`ManagedInspection.apply` provides bounded, read-only computation metadata with
lossless host values. It calls Catalog's signed `managed_inspection` action and
never opens a retained row reader. Requests explicitly select namespace/name,
optionally fence the computation definition, and optionally select one positive
revision. SQL SHOW uses that same native owner. An independent reader needs the
current source/output/control read conjunction, not publisher credentials.

`ManagedTable.diagnostics` provides opt-in, fixed-cardinality process observations
of recovery phases and successful result-page staging. Hosts configure it before
starting workers and never reset it during work. The private SQL deployment
inspection composes it with the catalog's owned-record counters; neither supplies
completion or cleanup authority. See the [measurement semantics](../../../docs/handbook/reference/observability.md).


### Retained Document scalar reads

The relational bridge's `project_document` action accepts a route, an exact
single-revision receipt, a selector and a Fuze field descriptor. A selector
identifies either a causal map path or a preorder ordinal in an ordered tree.
An ordinal identifies one node even when sibling names repeat. It uses
the signed cursor to assemble one cell in a bounded arena and checks the live
pin again after assembly. Paths can return boolean, int64, uint64, float64,
UTF-8 or binary values and lists of these types, including nested lists.
A causal text object projects to UTF-8. List elements preserve explicit nulls,
type errors and the complete identity of each conflicting alternative. Traversal
through a scalar reports its observed kind.
An ancestor conflict retains the identities of the competing assignments.
Request, work, resident-memory and result-byte limits apply to the entire
projection. Ordered numeric lexemes and explicit ordered conflict containers
are available through the ordered reader. Scalar projection refuses them.
The caller owns the revision pin and its release.

Use `RetainedTableQueue.prepareRevision` with a read operation, expected cut,\nSQL parameters and release operation to prepare a signed job. Save its\nstatement and admission before calling `submitSelect`.\n\nFor a retained job, set the Document projection's `expand` to the path of
a causal list. An `element_identity` selector projects the insertion's 16-byte
replica as binary, or its sequence or ordinal as an unsigned 64-bit integer.
The identity survives a later assignment to that element. The `element_path` selectors address the current element
with an empty path, or fields inside that map with a nonempty path. A
`causal_path` selector still starts at the revision's root. The reader
produces one row per visible element in sequence order, carries all conflicting
assignments and checks the same live pin through terminal coverage. The
request and traversal budgets cover the whole scan. A missing, null,
conflicted or incorrectly typed list rejects the retained job. Its signed
status inspection retains that cause after the worker releases the pin.

A requester can submit a signed `RetainedResultService.Request` to a query
Queue's configured result endpoint. Create the read proof with
`RetainedTableResult.Access.read` using the original slot, source authority
references and cursor. The first cursor is empty. Call `send`, decode the
returned Arrow page and advance to its verified cursor. Keep the original
basis and schema throughout the traversal. The terminal page supplies the
total, and repeating the terminal cursor authenticates that count again.
`Access.cancel` binds cancellation to the same slot and the original database.
After a lost reply, repeat the original request. Only the service opens the
worker-owned result KV.

`RegisteredRevision.prepare` accepts a declared Queue, a named Document
projection, typed parameters and four caller-chosen operation identities for
the job, pin, release and append. It returns an owned publication, result slot
and source policy objects in the caller's result arena. Preparation reads
current source metadata and signs the exact compiled statement and destination.
Persist the publication before calling `publish`. An interrupted publisher can
submit those bytes again and recover the original Queue receipt. The retained
query bridge exposes these operations as `prepare_revision` and
`publish_revision`. Wide identifiers in host values use decimal strings.

Use `RetainedTableResult.Access.status` with the original source references to observe the job.
After the worker records the admission, a status request can report `running`
before it acquires a pin. The service checks the requester's current rights on
every admitted source, including after cancellation. If an exact source cut
became unavailable before acquisition, the worker records the failed source
ordinal and closes all the job's inputs in the same decision. A later status
request reports `rejected`. An eligible cut or a pending source does not
establish that outcome.

A temporarily contended authority read or a result with outstanding pages
returns HTTP 409. A transport outage returns HTTP 503. A caller can repeat
its signed read at the same cursor after either response.

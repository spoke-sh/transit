# Direct catalog owner

`DirectCatalog` provides an internal lifecycle owner for Table definitions and
names. It accepts complete frozen DDL work into a control log, then publishes
the definition through the Table's acceptance log. The local node exposes this
owner through its optional `table` setting and signed `/table/v1` route. The
default launcher and shared SQL runtime use this direct owner. Captured and
maintained query owners retain its sources through original-caller grants.
Execution of admitted declarations remains explicit.

Stream/Queue declarations use the same names, stable object IDs, original
operation bindings and dependency graph. Their typed `DirectLogClient`
lifecycle reserves partitions privately and publishes one catalog definition
after native registration and every partition's genesis are verified. Original
intents, declaration revisions and initialized partitions remain reachable
through `DirectStorageGraph`, including cancelled prefixes and retired names.
See the [Stream/Queue lifecycle contract](../../../../contracts/DIRECT_TABLE_V1.md#stream-and-queue-lifecycle)
for ALTER limits, pending discovery, DLQ dependencies and current privileges.
Signed Stream payload operations and finite notification waits use
`DirectStream` and the same global operation namespace. `DirectQueue` uses that
namespace for standalone enqueue, claim, original payload pages and fenced
settlements. Both share current native policy and declaration serialization.
The local node schedules bounded Queue expiry under its maintenance authority.
Native mixed transactions and explicit paired DLQ transfers share the common
decision owner. Stream/Queue SQL declarations and inspection use this catalog;
their workload verbs remain unavailable. Protected exhausted-item transfer
transactions use internal admission/recovery methods. The local node's optional
`table.queue_transfers` worker calls them under its own current database identity;
native maintenance authority alone grants no transfer rights.

`DirectBranch` adds named immutable single-Table cuts through the same service.
The paged `branches`, `branch_names` and `branch_owners` catalog directories point
to the original client-token owner. Admission reserves identity/name; one later
catalog acceptance publishes the exact head and terminal outcome. The Table pin
is protected from ordinary release. Explicit cancellation records abandonment,
releases preparation and then frees its name. Published heads retain their data
and interpretation under current source authorization. See the
[branch contract](../../../../contracts/BRANCH_V1.md#installed-immutable-table-branches)
and [Table guide](../../../../docs/handbook/reference/tables.md#immutable-table-branches)
for caller recovery and the read-only profile's limits.

The internal `maintenanceNext` traversal inspects one current object entry per
step under a host-supplied native maintenance guard. A pass fixes the largest
accepted object ID at its start; later insertions beyond that boundary wait for
the next pass. Its two scalar hints do not retain a directory snapshot or an
owner per Table. Restart may discard them and start another pass. Unregistered
and named native-resource entries consume a bounded step without opening a Table.
The host holds shared directory access, acquires the selected Table's usual lock,
then calls `maintenanceOpen` to revalidate the entry and recover its accepted
owner. These internal methods recheck current authority before returning; they
are not an application metadata or maintenance request endpoint.

`logMaintenanceNext(kind, ...)` uses the same fixed object boundary plus a
logical partition ordinal to visit one complete Stream or Queue partition per
step. Other kinds and unfinished declarations consume a bounded discovery step
without opening a log owner. `logMaintenanceDefinition(kind, ...)` revalidates the current definition
under the host's directory/object locks. Retired definitions remain discoverable
for archive and closure. The local node composes these internal operations with
storage units under its native maintenance authority.

Public `storage` and `flush` actions use the same signed direct client and
catalog permission checks. Inspection reports bounded current WAL backlog and
separate accepted, logical-change, archive, checkpoint and history frontiers.
It also reports fixed archive/compaction targets and completed source activity
from the same accepted root, so callers can distinguish eligible work, an active
pass and a caught-up class without inferring completion from elapsed time.
The compaction target's `after_segment` records skipped inputs; a completed pass
can retain dense or oversized segments under its work budgets.
Explicit flush executes one unit at a saved exclusive acceptance cut; repeating
that cut recovers physical coverage without creating a separate work queue or
logical mutation. See the [storage action contract](../../../../contracts/DIRECT_TABLE_V1.md#physical-storage-observations-and-fixed-flush-targets)
for permission, partial counts and uncertain outcomes.

The [direct request contract](../../../../contracts/DIRECT_TABLE_V1.md) defines
signed declaration, row-operation and retained-read envelopes. Its node
dispatcher calls this owner with current native policy and rechecks disclosed
requirements after response buffering. The SQL coordinator dispatches exact
retained references through this same owner.

`DirectTableDispatch` composes the typed actions over these catalog and storage
owners. Its embedding host validates signed requests/delegations, coordinates
access, supplies native registration execution and checks the accumulated
permissions again after buffering. The local node supplies those boundaries in
`LocalTableService` and `LocalCatalogRunner`. The dispatcher is an implementation
interface, not an authenticated endpoint or another policy store.

Returned values borrow the dispatch output allocator. Temporary read owners,
staged-intent decoding and row/schema encoding buffers use the catalog allocator
and are released before dispatch returns. Embeddings that retain an output arena
should give the catalog a reclaimable backing allocator so temporary work does
not accumulate in that arena. The local node uses the request arena's backing
allocator for catalog work, then releases the arena before transmitting its
separately owned serialized response. Both allocations remain request-accounted;
these lifetime boundaries do not establish an aggregate request memory limit.

`DirectTableClient.signed` binds a typed action to the caller's current native
credential; `call` makes one owned HTTP exchange and validates the response
against that exact request. It checks result kind, operation attribution,
definition/schema identity, counts, cursor progress and binary page budgets.
It does not retry a mutation, renew a pin or settle work implicitly. This client
uses the configured local node route.

An embedding caller can attach a fresh `DirectTableClient.Attempt` to record
whether a validated mutation entered the direct transport. Credential/signing
failure leaves it empty. Later reads do not clear it. On a failed host action,
`Attempt.failure` returns an unknown-outcome diagnostic with the original
operation identity, including when the service returns AccessDenied or Conflict:
either can follow accepted work and a failed final disclosure check. Preserve
the saved binding and inspect its owner. Reset this per-invocation evidence
explicitly; it is neither an operation receipt nor a durable recovery journal.

`DirectTableDiagnostic` projects failures at the shared host action boundary.
It retains SQL compiler locations and distinguishes failed reads
(`not_applicable`) from preparation failures (`not_submitted`). Its reviewed
direct caller codes cover changed directories and interpretations, malformed
bindings, limits and current credential changes. A recorded mutation attempt
always takes precedence and preserves `unknown`, including errors encountered
while constructing a response. A selected operation identity is a recovery
target, not evidence that the operation exists or has completed.

`DirectTableValues` converts exact prepared bindings and saved-intent references
to host values without rounding full-width storage identities. Those identities
use decimal strings and commitments use lowercase hex. Conversion performs no
I/O and validates the corresponding direct owner type. Allocate foreign values
in a request arena; returned strings and partial allocations belong to it.
The [host value contract](../../../../contracts/DIRECT_TABLE_V1.md) and generated
schemas define these representations. The general catalog ABI and native port
dispatch these shared actions directly. Language wrappers use the same generated
contract; each installed language still requires its consumer qualification.

`DirectCatalogRetention` exposes explicit exact snapshot acquisition, owner
status, retained metadata and release. Save the acquisition's mandatory
definition, complete connection, stable object, operation and expected position
before dispatch. A lost acquisition reply is resolved through its original owner,
not a new pin. Status labels the Table's **current** interpretation and position
separately from the recovered snapshot. Reading that snapshot returns its original
accepted position, stored interpretation and schema under current rights,
including after Table retirement and name reuse. This proves accepted historical
metadata through retained evidence; an arbitrary staged declaration is not an
accepted historical definition.

Release names the original snapshot owner and immutable content. Uncertain
release retains that same reference for inspection or exact retry. Destroying a
local handle releases no durable pin. These operations neither opt into expiry
nor claim physical reclamation. Each action makes one bounded public request and
does not replace the session's loaded Table work.

`DirectTableBridge.Session` uses those values for SQL compilation and explicit
saved-work recovery. Serialize access to the handle and persist the returned
saved work before staging, then persist the complete reference before admission.
Loading and forgetting perform no I/O; destruction does not cancel remote work.
Inspection, execution and cancellation take the full reference and work after the
local intent is forgotten. Output states and counts come from the direct owner.
Its `catalog` actions expose local capabilities, the current catalog description,
an exact namespace ID, and bounded namespace/Table directory pages through
`DirectCatalogInspection`. Pages return up to eight entries. Their continuation
binds the connection, selection and directory position; a directory change
rejects continuation instead of combining observations. Table positions remain
independently observed, and a directory cursor retains no Table data. Inspection
does not replace loaded work or initialize a catalog.
The `administration` actions use `DirectCatalogAdministration` for namespace SQL
preparation, preview and explicit admission/execution/recovery. Save the complete
returned binding before admission; stale namespace definitions reject without
resolving a replacement. Policy SQL returns the exact native action, policy
revision and selected role. `prepare_policy` returns the existing native
`AuthorizationChange` preview and signed record; save it before using that
owner's submission/recovery operations. Preparation changes no policy. SET ROLE
plans describe connection selection and are not policy-publication requests.
An uncertain response requires observation of that original reference. The
shared caller currently supports lookup, unparameterized DDL/DML compilation and
those recovery operations. Its `prepare` action also accepts typed declarations,
column changes and INSERT/UPDATE/DELETE batches through `DirectTableTyped`.
Existing objects bind to the exact prepared definition; typed values use Fuze's
shared schema, cell, predicate and assignment admission. INSERT supports up to
1024 rows within the 4 MiB encoded mutation budget and point/bulk ingestion.
Saved work owns its values independently of the request arena. `preview` returns
the owning DDL, row or conditional-name observation without staging or admission.
The general catalog ABI, native port and language SDKs dispatch these shared
actions; the [catalog caller guide](../../transit-station-bindings/docs/catalog.md)
defines result ownership and uncertain-outcome recovery.

The `observe` action reads an exact current interpretation and optionally its
first bounded row page. It returns definition, data position, row count and
checked native authority references together. It requires current SELECT even
without rows. `DirectCatalog.observe` and `TablePartition.observeRows` write no
operation or pin; returned rows own their memory. A partial page has `more`,
without a continuation. Use a durable pin to preserve a cut through later writes.
The [current-observation contract](../../../../contracts/DIRECT_TABLE_V1.md#current-observations)
defines budgets, rejection and disclosure checks.

`read_current` performs a point lookup or bounded identity-ordered suffix under
the original exact interpretation and Table position. `DirectCatalog.readCurrent`
returns owned rows from the same authorized current root as its metadata.
`TablePartition.readCurrent` and `scanCurrent` permit physical/no-op progress
but reject an intervening logical change. Every continuation keeps the original
expectation; the returned current position does not renew it. A seek key alone
proves no prior coverage. Applications completing a scan must begin at null,
check strictly increasing identities and the original total row count, and
reject the traversal on any failed page. These reads publish no retention state.

`read_authority` checks current source rights by stable object identity and
returns their native references. `DirectCatalog.currentReadAuthority` (and
`DirectCatalog.kvCurrentReadAuthority` for direct KV objects) also works
after DROP/name reuse, so retained diagnostics and result readers can enforce
current rights without reading a replacement definition or acquiring a pin.
Returned references grant no authority; a mediating service must separately
check its original caller.

`closeOriginalPin` (and `DirectKVClient.closeOriginalPin` for retained KV pins)
explicitly reconciles an original acquisition or release with
an uncertain reply. Persist the decision to close before calling it, and retain
that record until success. It uses at most three exchanges: status, exact original
acquisition if needed, and release. A later frontier proves that an absent pin
cannot still be acquired; at the original frontier, acquisition plus release
establishes a terminal pin record. Current denial or unavailable storage leaves
cleanup pending. This operation does not decide whether work has finished or
whether a restart permits cleanup; the caller owns that lifecycle decision.

For explicitly delegated reads, the original caller prepares a
`DirectReadDelegation` naming one executor, exact Table or direct KV
definition/frontier and pin owner (`transit.secret_references` KV specifications
reject delegation). It acquires nothing. The executor sets that delegation on its
`DirectTableClient` and supplies its own key while preserving the original
connection. Only the bound pin's acquisition, recovery, metadata snapshot,
bounded reads/scans, authority checks and release are permitted (`DirectReadDelegation.Closure`
restricts a rotated caller's cleanup authorization to status, exact-original
reconciliation and release). Both credentials and the original caller's current
Table or KV rights are fenced by native authority. A worker credential supplies no missing source
permission. Retained delegation bytes are immutable recovery evidence; a revoked
caller proof cannot be replaced implicitly. See the
[delegated-read contract](../../../../contracts/DIRECT_TABLE_V1.md#delegated-retained-reads)
for exact scope and signing contexts. Captured-query integration must retain that
binding through its own admission and cleanup journal.

`DirectAuthorizationSql.compile` resolves role, membership, grant/revoke,
default-privilege and ownership statements through this direct catalog and the
native authorization client. It returns the shared `AuthorizationSql.Plan` for
explicit native preparation/publication. The caller's CONNECT, USAGE and Table
metadata rights govern name resolution; an administrator role alone does not
grant data discovery. Names become stable native object references before the
plan leaves the compiler. Every lookup must agree on the policy revision, and
publication retains that revision as its precondition. SET/RESET ROLE returns a
checked selection without changing a session.

Compilation admits no Table work and publishes no policy. It allows 128 service
or native read operations by default; `Limits.requests` changes this per-call
budget without limiting durable namespace count. Namespace traversal retains at
most one page and rejects a changed directory position.
`DirectAuthorizationSql.compileNamespace` lowers CREATE, ALTER ... RENAME and
DROP SCHEMA to `DirectNamespace.Binding`, with an explicit operation identity
and, for CREATE, a new namespace identity. It resolves and freezes the complete
expected schema for changes and invokes read-only preview. Save the binding,
then use `namespace_operation` to admit and explicitly execute it. The policy
compiler remains separate because native grant publication and catalog namespace
publication have different acceptance owners. `prepareNamespace` freezes the
same interpretation and owner without allocating IDs; its `bind` method supplies
the explicit operation and new namespace IDs. The native SQL service uses this
plan, retains the binding in its control ledger and dispatches through the same
namespace owner. Role and grant publication stays with native administration.

The namespace owner reserves names at admission, provisions native schema
authority through the existing registrar and publishes through the catalog WAL.
DROP scans a bounded object page per execution and retains its cursor across
recovery, while fencing new Table DDL in that namespace. Live Tables and pending
Table declarations reject DROP; generic dependency evidence reveals no denied
Table metadata. Cancelling retains the namespace identity claim and any native
registration already completed. Logical retirement preserves the native
permission references used by retained Table reads and receipts. See the
[namespace contract](../../../../contracts/DIRECT_TABLE_V1.md#namespace-lifecycle)
for exact phases, authority and recovery semantics.

`dependency_operation` registers, removes, inspects or cancels an exact
`DirectDependency.Binding`. Save the complete binding before dispatch. Acceptance
publishes forward and reverse graph indices with its terminal receipt in one
catalog WAL record; a retry returns that receipt even after a later removal.
`dependencies` scans a bounded page in either direction, filtering inaccessible
metadata and binding continuation to one catalog position. Table DROP preview,
admission and execution reject registered blockers. ALTER and RENAME preserve
their original exact definitions. Registration is a separate conservative step
before dependent publication; it does not publish a consumer or acquire a pin.
The [dependency contract](../../../../contracts/DIRECT_TABLE_V1.md#explicit-definition-dependencies)
defines source/metadata rights, explicit administrator cleanup and recovery.
The shared bridge's `dependencies` action exposes this owner through
`DirectCatalogDependencies`, with lossless saved bindings and four-edge pages.
Its `state` action observes current membership separately from a retained
registration receipt. Cursor connection, selection, authority and position stay
fixed; current authorization still governs every operation and disclosure.
This adapter neither publishes a dependent nor replaces the session's loaded work.

`DirectCatalogResources` exposes named Document declarations through the
bridge's `resources` actions. Save the complete binding before explicit
admission; inspect, execute or cancel that binding to recover its original
allocation and publication phases. Preview admits nothing. CREATE execution
signs only the already persisted native allocation through `DirectResourceClient`;
application initialization stays with `transit-station-app.NamedResource`.
Lookup and eight-entry directory pages expose published definitions under current
metadata rights. Their cursors retain the exact connection, namespace and catalog
position. Native data grants remain independent. The
[named resource contract](../../../../contracts/DIRECT_TABLE_V1.md#named-native-resources)
defines the initialization evidence and separate cleanup/lifetime boundaries.

`DirectTableProtocol.Ddl.digest` computes the same canonical intent digest used
by admission; decoded child values belong to the supplied request arena.
Hashing an already decoded DDL intent streams canonical JSON through a 1 KiB
stack buffer, preserving the domain prefix and byte limit without reserving the
maximum log payload size. Intent decoding and execution retain their own budgets.
`DirectTableReader.open` inspects an existing durable pin and owns its original
schema. Keep the pin handle separately while opening: a failed inspection does
not release the pin. `next` checks every page against the exact retained
interpretation, accepted/logical-change positions and total row count, then
decodes all rows under that original schema. It checks strictly increasing row
identities across pages and binds the continuation to the last returned identity.
Failed requests or decodes leave
the cursor unchanged. Returned batches own their values independently of the
reader. Completion requires exact source consumption; it establishes no completed
query result or consistent cut across independently retained Tables.

Before traversal, `selectColumns` chooses increasing unique column ordinals,
including every primary-key column. `next` and `readAfter` then use `column_scan`
and decode its projected FTR1 layout; the owned source schema and metadata remain
complete. Continuations bind the original source and column set. Selection cannot
change after traversal starts and is unavailable for historical-lease readers.
`readKey` and `readRange` retain their complete-row representations. See the
[retained-read contract](../../../../contracts/DIRECT_TABLE_V1.md#retained-reads-and-binary-payloads)
for the exact column and cursor encoding.

`readAfter` seeks an ordered suffix on the retained identity index without
changing sequential coverage. `readKey` performs a collision-checked lookup with
the retained schema's physical storage key and returns one owned row or absence.
For keyed Tables, encode the complete key with `Collation.encodePrimaryKeySortKey`;
keyless Tables use the canonical row identity. The reader validates exact source
attribution and the returned row's actual key. Neither operation advances `next`'s
cursor or establishes complete Table consumption.

Before disclosing a result computed from cached rows, call the reader's `check`
to recheck current rights and source attribution. Reading beyond the end also
rechecks rights before returning no batch. The reader remains bound to its
original connection and principal. `release` explicitly releases the original
pin and can be repeated after an uncertain reply; `deinit` frees only local
memory. There is no implicit renewal, replacement cut or remote cleanup.

## Identity, admission and publication

`DirectTableProtocol.Statement` binds a complete typed Fuze UPDATE/DELETE plan
to an immutable definition and a required data frontier. `admit_statement` uses
the same Table admission, outcome and cancellation directories as concrete row
batches. Execution selects privately under the action privilege, preserving row
identity and committing one complete successor. It never loads the whole Table
into the caller or requests SELECT on its behalf. INSERT uses `Rows` with exact
operation-derived identities and a point/bulk ingestion choice. The
[wire contract](../../../../contracts/DIRECT_TABLE_V1.md) defines binary payloads,
digest binding, collation restrictions and statement work limits.

`preview` performs read-only DDL checks through the same policy and expectation
rules as admission. It reports current independently observed directory/Table
positions, conflicts and metadata/validation/rewrite work, with the proposed
schema fingerprint. It does not claim the operation identity, stage an intent,
reserve a name, provision native authority or publish a declaration. Existing
identity claims must still match. Row-dependent constraints and final permission
checks remain execution work; preview cannot promise their later success.

`preview_rows` and `preview_statement` check the frozen definition and data
expectations under current mutation/inspection rights and acceptance
prerequisites. They report the current interpretation, Table position and row
count, plus stale-definition, stale-data or pending/retired-object conflicts.
They do not scan rows, predict affected counts, stage payloads or admit work.
`name_preview` checks a frozen conditional declaration under its original rights
and returns its current match and catalog position without accepting an outcome.
All previews describe current conditions; recover past outcomes with the
original operation reference.

The configuration fixes one catalog, branch one, its native authorization
profile and an exclusive control partition. Each reserved Table receives a
distinct partition above that control partition. The service must reserve this
partition range for this catalog. Multiple catalog allocators cannot share it.
The control and data log/object handles must address the same physical namespace;
separate handles classify quota use, rather than create independent storage.

An operation binds the original principal, operation ID, object, definition/data
expectations and canonical intent. `OperationBinding` prevents reuse against a
different target. `admit` stores the complete request and its name reservation
before returning an admitted record. That record publishes no Table. `perform`
uses the retained request; it never resolves the current name again.

An optional binding `prerequisite` retains an additional native authorization
guard for application-originated work. The caller still needs its own current
Table rights. `Policy.make_guard` must check both guards under one authority
fence for admission and acceptance, including after private staging. Preview
and CREATE registration also check the condition. Inspection and cancellation
pass no prerequisite to the policy callback and retain the original binding;
they use the inspecting caller's current rights. This permits recovery and
closure after the original input's credential or privilege is revoked without
granting permission to perform its mutation. The local native adapter implements
that shared fence; alternate policy providers must reject unsupported conditions.

A name resolves only when the target's accepted, non-retired declaration contains
that namespace and name. CREATE, RENAME and DROP therefore become visible at
their Table acceptance record, without a second catalog visibility decision.
Cancelled CREATE reservations free the name but retain the allocated object
identity. Recreating the name requires another object and partition.

CREATE freezes the requested owner role, without requiring a native registration
ID in the user's intent. Admission reserves the object and partition first.
`registration` inspects the required native action and the policy revision checked
for the original caller. The service registrar submits it through existing signed
native administration. `AuthorizationClient.registrationAt` preserves that
checked revision; it refuses to prepare work under a later policy basis. Native
BEGIN and candidate publication enforce the policy precondition.

`attachRegistration` verifies the accepted native binding and records the Table's
initial declaration under the reserved partition. This advances CREATE from
`admitted` to `ready`; both are pending states. Neither records a successful
Table outcome. A lost attachment reply recovers that same declaration. Cancelling
before registration still records a terminal operation and frees the name. A
native object already created by interrupted work remains retained; cancellation
does not silently retire an independently accepted native identity.

The node's internal `LocalCatalogRunner` composes these operations with the
public native registration helper. An explicit run performs a bounded number
of native steps and then attaches and accepts the Table when ready. It rechecks
the original caller after preparing each native candidate, including resource
retirement. Native publication compares that candidate's original authority
position; the runner does not reprepare behind the check. Lost replies resume
through the native registration ledger. The local node calls it for explicit
execution requests; no background scheduler invokes it.

`status` inspects actual Table evidence before returning a pending catalog phase.
After a lost reply, it returns the original accepted definition and result even
if the Table has since changed or retired. `cancel` returns committed evidence
when cancellation is too late. `settle` explicitly removes completed work from
the pending directory; it does not publish the Table or change its outcome.
Inspection alone performs none of these transitions.

`assertName` owns conditional outcomes that require no Table mutation. The
binding freezes either an exact existing definition for CREATE IF NOT EXISTS or
an absent name for DROP IF EXISTS, with a commitment to the complete proposed
declaration. Its `inspect` command admits no work. `accept` serializes the final
condition check and catalog record, returning unchanged or rejected; `cancel`
records cancellation only if no prior terminal outcome exists. Every outcome
retains its catalog position and current native authorization requirements.
This path never advances a Table frontier. A later rename, drop or name reuse
does not redirect retries. A condition that changes before acceptance rejects
instead of switching to a Table mutation.

Known constraint or expectation failures can become durable rejection records.
Storage failure and uncertain append do not prove rejection. The owner recovers
accepted history before further work and rejects a terminal operation that
reappears as pending. Missing admitted intent is unavailable evidence: the owner
does not replace it with a new request or infer cancellation.

## Authorization and concurrency

`inspectNamespace` returns current namespace metadata under CONNECT/USAGE.
`checkAccess` validates current action rights against an exact Table definition
without provisioning, admission, a read pin or raw resource access. The signed
client exposes it as `require` and returns the verified native subject. This
supports preparing an UPDATE without granting SELECT on its private selection.
`DirectTableBinding` retains immutable interpretation and caller scope; ordinary
row progress leaves it valid, while alteration, retirement and replacement do
not silently change its target. A retained binding carries no permission.

The service supplies independently allocated guards backed by current native
authority. Guards verify the configured database/schema/Table registrations,
CONNECT, USAGE and the requested privilege or ownership. CREATE also requires
ownership of a registered target and the ability to select the frozen owner
role. Registration is a separate native operation after admission; these
callbacks cannot grant authority or manufacture a native identity.

The caller serializes catalog directory, DDL and admission methods. It also
serializes each Table owner and coordinates row admission with pending DDL.
Independent row operations publish their own partition records without a
catalog-root update. No distributed writer or cross-owner transaction contract
is implemented here. Use request-bound signed subjects at a transport boundary;
the injected policy in the component tests is not a native authorization proof.

`list` reads at most eight directory entries per call. It checks each included
Table and rechecks their combined rights before returning metadata. Filtered
pages can be empty and still have a continuation. Its directory position and
Table positions are independent observations, not a consistent catalog snapshot.
Retained Table snapshots use the storage owner's separate durable-pin operations.

`pinRows`, `pinState`, `snapshotDefinition`, `readRow`, `scanRows` and `releaseRows` expose those
operations through the same native policy owner. A pin belongs to its original
principal; its handle does not grant access. Each read requires current CONNECT,
USAGE and SELECT and retains its original schema after Table alteration or
retirement. Row pages return owned values under separate row/byte limits and
recheck authorization after buffering. Explicit release uses reserved control
capacity. Pin status observes the original acquisition without creating another
snapshot. The direct HTTP dispatcher calls these methods.

`check_set` validates up to sixteen access/snapshot requests under one final
current authorization check. The local dispatcher excludes definition/data
mutations while checking that set. It exposes no rows and establishes no common
data frontier. Relational reads use it before disclosing results, including
empty inputs. `namespaces` traverses the paged schema directory, filtering current
USAGE rights and rechecking every returned schema together before disclosure.

## Bounds and remaining integration

Typed direct callers can persist a staged Table intent with
`DirectClientToken.bind`, then recover it with `lookup`. The catalog accepts one
immutable binding in its WAL and retains a paged token index. The original
request fingerprint must match on retry; only the returned original reference
may be admitted and executed. Current original-operation rights apply on every
disclosure. The [exact contract](../../../../contracts/DIRECT_TABLE_V1.md#durable-client-token-bindings)
defines connection scope, racing proposals and lost-reply handling.

External owners can replace recovery payloads with `DirectProgressRecord.advance`.
One mandatory nullable candidate slot is reserved before physical creation, then
readiness publishes its replacement. The current and candidate records share
the token's original byte reservation. Generic staging and initial binding
cannot adopt this collectible format. The
[progress contract](../../../../contracts/DIRECT_TABLE_V1.md#durable-client-token-bindings)
defines interrupted candidates, exact retries, scope and collection; format
owners still interpret their own domain outcomes.

`DirectCatalog.Options.client_token_quota` defaults to 1,000,000 bindings,
independently of resident pages. Capacity refusal never expires identities or
prevents authorized original-token lookup and retry. SQL's database runtime uses
this same original-token owner for reservations and recovery. Tokens retain
Table DDL/DML, namespace, conditional name, external-owner and transaction begin
references. Transaction admission atomically reserves a coordination partition
with its token receipt; it establishes no acquired snapshot or commit decision.
Its explicit Table/KV and Stream/Queue partition selection is paged and its ceilings come from
`Options.transaction_limits`. Caller-built token bindings accept explicit selections only.
The signed `transaction.begin` operation also supports `authorized_catalog_objects`: it
walks the catalog and freezes every currently accessible direct Table, row Document,
direct KV store, and partitioned Stream/Queue (requiring READ, APPEND, or SETTLE in
serializable mode, or READ in read-only mode; source-captured Streams require APPEND)
under one publication and policy fence. Append-only and settle-only principals can
stage, execute, inspect and commit transactional log actions without Stream/Queue READ.
Generic progress updates reject these entries; only their transaction owner can
replace recovery records or request settlement.

The component operation `DirectCatalog.acquireTransaction` acquires and records
the selected objects' common cut. Its embedding host must exclude all catalog and
selected data-owner publication, including common transaction decisions, for the whole call.
It walks bounded directory pages and opens one owner at a time. Every pin belongs
to the original begin identity. After an interrupted acquisition, it reuses the
original pins and requires their interpretations and logical versions to match
the current owners; physical pin/flush bookkeeping may advance. A mismatch
returns `TransactionConflict` without replacing a pin or publishing a partial cut.

All participant checks and the catalog publication guard must observe one writer
and policy epoch. This avoids retaining an authorization requirement array
proportional to participant count or recursively acquiring authority locks. A
changed epoch refuses publication. Once acquired, repeated observations retain
the original cut despite later data or schema changes and recheck current access
to every selected object. A lost final reply recovers the original catalog record.

The acquired record retains its paged source directory through the catalog graph;
the Table and log pin owners retain the data itself. Each source guard records logical
conflict frontiers; it does not promise contiguous historical WAL coverage.
Temporary directories, one data
owner and decoding work share the admitted resident-byte limit. Transaction
operations neither borrow nor retain the ordinary Table-owner cache: their
participant allocations are released before the temporary budget ends. `Options.logs`
supplies the same Stream/Queue owner profiles as standalone data operations. Catalog caches,
provider buffers and fixed stack buffers have separate owners. Deployment-wide
capacity uses the node request budgets and per-account reservations. The signed
`transaction.acquire` operation takes the host database lock for the complete
acquisition; it does not decide a commit. SQL session controls are separate.
See the token contract for exact fields, permissions and execution boundaries.

`admitTransactionStatement` freezes one original bulk DML request before private
execution. Sequences start at one and are contiguous across Tables; at most one
statement is pending per transaction. The request binds its neutral statement,
Table operation and immutable `TableDmlIntent` content. A permanent operation
claim prevents reuse as an autocommit operation, even after a lost admission
reply. Another request cannot replace the pending statement.

`executeTransactionStatement` resumes that request and publishes its private
Table root and provisional outcome together through the original catalog token.
Exact retries recover the original matched/affected counts or rejection. No
Table data WAL append occurs. A storage/memory failure can leave the original
statement pending; it does not establish rejection or transaction abort.
`transactionTableState` returns the accepted private evaluator state, including
its original live source pin, under current SELECT permission. This is not a
Table recovery checkpoint. Each operation requires the host's exclusive database
publication fence; statement disclosure rechecks current SELECT and original
DML permissions under one writer/policy epoch.

Private Table roots and completed statements use separate paged directories.
Catalog recovery records retain both directories, pending intents, private data,
operation evidence and source dependencies through `DirectStorageGraph`.
Transient owners share the admitted resident budget. `workspace_bytes` bounds a
conservative cumulative charge for accepted private staging, including repeated
immutable puts and a 32 KiB metadata allowance per publication. Provider buffers,
fixed stack buffers, permanent identity claims and catalog publication indexes
have separate owners. Failed unreachable staging consumes physical storage until
collection; this charge is not a provider disk quota or a deployment-wide limit.
Generic caller records cannot stage or read any workspace record format.

`Options.transaction_account_limits` bounds the sum of admitted transaction
ceilings for each principal/account across login roles: 128 pending transactions,
64 MiB resident allowances, 4 GiB workspace allowances, 400,000 participant and
statement slots each, and 4,096 savepoint slots by default. The catalog reserves
these amounts atomically with begin admission, without allocating the memory.
Reopen and lost replies retain the reservation. Exact accepted-token recovery
still succeeds after admission ceilings are lowered; new over-capacity begins
refuse before allocating a coordination partition. Pending work retains its full
reservation regardless of its current physical use. Generic progress operations
cannot release transaction reservations. The transaction coordinator releases
these reservations only after its recorded decision and participant cleanup. Deployment-wide capacity,
provider disk quotas and transaction host scheduling remain separate controls.

`settleTransaction` durably freezes one original commit operation, acquired cut,
workspace commitment and paged participant list before participant preparation.
Statements cannot change a frozen workspace. Each selected Table is a conservative
read dependency; Tables with private states are write participants. Serializable
commit validates original logical/definition guards, every current SELECT and
original DML permission, and actual prepared object availability. Read-only
completion keeps its original acquired cut without requiring unchanged data.
All checks and the decision append share one writer/policy epoch under the host's
exclusive publication fence. No guard array grows with participant cardinality.

The `steps` allowance limits participant preparation and cleanup units per call.
Commit verification walks the selected directories and immutable data with bounded
resident buffers. One coordination-log append decides commit or abort. A lost
reply does not change that decision; `inspectTransaction` observes the original
attempt and journal under current database access. It distinguishes the decision
from completed cleanup. Explicit abort also handles a pending private statement
or interrupted cut acquisition; session loss does not request abort. Once abort
is durably requested, subsequent retries preserve that request until settlement.

Cleanup resolves owned Table/KV barriers and releases original state and log
begin pins. It can
resume after any lost reply. An unrelated transaction's barrier defers pin cleanup;
it is never cleared on this transaction's behalf. Original outcomes and claims
remain retained after reservations are released. The storage graph retains active
private data and decision dependencies, while completed abort cleanup makes
superseded private data eligible for physical collection.

These are embedding component operations. Signed caller requests, SQL sessions,
durable savepoint controls and automatic scheduling require host integration.

`DirectTablePreparedDdl.prepare` owns the parsed CREATE/ALTER/DROP definition and
its exact current metadata under the caller's rights. `bind` takes a separate
operation ID and, for CREATE, an explicit new object ID. It returns complete
`DirectTableIntent` bytes or a `NameAssertion.Binding` for conditional name-only
work. The latter preserves the exact SQL text/dialect commitment, including
proposed clauses that an unchanged CREATE does not install. Preparation and
binding admit nothing. Save the returned work before admission; recover from
those bytes rather than rebinding a later name. SQL statement preparation uses
this same catalog owner. Namespace declarations use `DirectAuthorizationSql`.

`DirectTablePreparedDml.prepare` and `bind` use current public metadata and
action rights. Binding returns a `DirectTableIntent` that independently owns
the typed payload, original connection and exact operation expectations.
`DirectTableIntent.fromDml` also lowers an already typed Fuze plan without I/O.
Save its complete bytes before admission; `restore` validates those bytes
without resolving a name or executing work. `admit` and `operation` keep
admission, execution, inspection and cancellation explicit. Template destruction
does not invalidate bound work, and restoring work does not renew its basis.

`DirectTableIntent.stage` stores that work directly and returns a small immutable
reference for an orchestrator's control ledger. Staging leaves operation and
Table state unchanged. `Reference.admit` verifies current rights and the retained
bytes before calling the ordinary acceptance owner. `DirectTableIntentStore` is
the internal content verifier; it supplies no authorization by itself. References
cannot fetch payloads or replace unavailable bytes with freshly compiled work.

Directories and operation indexes use immutable B-tree pages. The default cache
holds 16 pages; tests also use one. The default private index-work allowance is
64 MiB per operation. Canonical request objects are bounded to 4 MiB and control
records to 16 KiB. These limits bound one operation and resident work, not the
number of durable Tables or operations. All accepted history and objects remain
retained; this owner supplies no collector.

`recover` validates the complete retained catalog history before a new owner
serves requests. Within that same live owner, `recoveryState` returns an owned,
fixed-size root and chain commitment. A fresh request-local catalog can use
`recoverSince` with that state to recheck its accepted boundary and current index
roots, then validate every newer record. Only reuse state obtained from the same
exclusive owner and immutable log; do not persist it, accept it from a caller,
or use it to skip recovery after replacement. An uncertain append prevents
exporting newer state until recovery resolves the original history.

A live Catalog can retain its verified index pages. `store.refresh` compares the
current log frontier and validates any successor from its checked prefix. An
unchanged frontier requires no boundary reread or cache reconstruction. This
relies on the same exclusive physical-owner and immutable-history assumptions;
replacement still performs full recovery, and uncertainty prevents warm reuse.

The local host uses a bounded pool of serialized Catalog workspaces. Optional
`Options.table_owner` (and `Options.table_owners` for additional resident slots)
borrows movable `CachedTable` slots whose stable provider contexts and allocator
outlive every view. The exact initial seed and partition must match before reuse.
`TablePartition.refreshSince` checks the current frontier and validates a changed
suffix (or fast-forwards from a fresher validated recovery hint); it retains
decoded pages/declaration on an unchanged frontier. Closing a view returns only
its owned Table state to that slot, with no request arena, policy or result
pointers. A nested or different-Table view can use an empty slot or replace a
cached entry without releasing a durable pin or forgetting accepted work. The
embedding host destroys all slots before closing their providers.

Cold workspaces and physical maintenance can also use `Options.table_recovery`
(or `Options.table_recoveries` under exclusive directory access), a borrowed
root/chain hint serialized until every view closes. The local host retains at
most 64 hints. A cold open validates a matching hint's boundary, declaration and
current roots; a collision performs ordinary recovery. These volatile capacities
do not limit durable Table count. Failed requests discard their workspace and
hint. Current native rights, lifetimes and final disclosure are checked
independently of every cache. This mechanism does not continuously scrub
already-validated historical bytes or authorize trimming. The
[node guide](../../../../apps/transit-node/README.md) states aggregate and
per-workspace memory limits and the separate request/response accounting.

Stream and Queue maintenance each retain at most one active recovery workspace
and 64 same-process root/commitment hints within the shared allocation budget. Each
replay turn examines at most 16 records. Hints validate their accepted boundary
before reuse and yield to newer checkpoints; physical-owner replacement discards
them. They retain no caller proof, clock, read pin or permission.

`admitRows`, `performRows`, `rowStatus` and `cancelRows` use the Table's durable
operation records under current native rights. `applyRows` composes admission
and execution for callers that want both. The request includes the original
stored declaration and concrete rows; execution never re-resolves its name.
Row admission blocks while DDL is pending; DDL admission rejects while the Table
has pending row work. Neither row admission nor its outcome changes the catalog
directory root. Terminal row controls use the configured control quota handles.

Automatic execution of admitted application work is not exposed. Named resource and relational
publication use explicit dependency registration and separate native publication;
see [named resources](../../transit-station-app/docs/named-resources.md) and
[named relational definitions](../../transit-station-app/docs/named-relational.md).
The [catalog SDKs](../../../../docs/handbook/reference/sdks.md#catalog-callers)
expose direct declaration and mutation operations through the shared boundary.
The single-source query SDKs use their own captured-query interface and
original-caller read grants.
The [Table storage owner](../../transit-storage/docs/table-partitions.md) defines
row/DDL acceptance, rewrite and pin behavior. The
[data lifecycle contract](../../../../contracts/DATA_LIFECYCLE_V1.md#direct-catalog-publication-contract)
defines the publication boundary; the [proof ledger](../../../../docs/history/qualification/README.md)
records executed tests and their limits.

## Retained logical history

`DirectCatalog.retainHistory` acquires an exact-frontier history lease. Its
`history` pages enumerate accepted logical operations under a fixed upper bound,
including no-op statements. Each entry retains the original receipt, definition,
logical-change frontier and complete WAL-record commitment. Budgets limit physical
frames visited, so empty pages can advance over pin, flush and admission records.
`historyDefinition` and `scanHistory` reopen the selected cut under current rights.

The signed service exposes `retain_history`, `history_start`, `history`,
`history_source` and `history_scan`. A delegated caller must explicitly sign
`history` retention; an ordinary snapshot grant cannot follow successors. The
initial lease still binds the exact original definition/frontier and pin owner.
The service verifies both that initial scope and each requested historical point.
It follows object identity through definition changes; clients inspect the
returned schema and retirement flag before continuing their computations.

`DirectTableReader.openHistoryStart` opens the original cut, and `openHistory`
opens a saved `Historical` point. Both use the ordinary bounded `next`, `readAfter`
and `check` methods. Historical cursors bind the lease, frontier and acceptance
record digest; a cursor from another revision rejects. Historical key lookup is
unsupported. Local destruction releases only local memory. Explicit `release`
closes the whole history lease; `closeOriginalHistory` reconciles uncertain
acquisition/closure without choosing another cut. A delegated cleanup proof
permits only original acquisition, status and release, never history disclosure.

`pin_status` reports the current immutable interpretation together with the pin
directory state under the Table owner fence. An absent current-frontier capture
can close after its definition revision has advanced: the saved grant can no
longer acquire a new pin. An existing pin still requires recovery and release
under that grant. Data progress alone does not establish closure for current
selection. Missing interpretation evidence, current denial and transport errors
leave the original cleanup decision unresolved.
These methods supply retention and source traversal; maintained-query scheduling
and publication remain separate owners.


## Signed transaction controls

`DirectTransactionClient` uses the shared signed `/table/v1` connection. `begin`
freezes either sorted explicit Table/KV targets or the complete authorized catalog Table
selection. Persist its account/token and request fingerprint before sending it;
a retry returns the original accepted begin even when the proposed operation or
current catalog has changed. `acquire` records the original common cut.

`stage` takes the exact `inspect.revision`, validates and stores bulk
INSERT/UPDATE/DELETE work for the next sequence;
its returned `DirectTransactionWorkspace.Request` must be retained before
`admit` or `execute`. Staging is not statement acceptance. `execute` recovers an
admitted request or its original provisional outcome. Repeating a completed
request does not consume another sequence or modify public data. `stageKV` accepts
the typed KV mutation and shares that same lifecycle, savepoints and commit
decision. It preserves the KV authority domain; Table staging rejects KV targets.

`inspect` reports the current catalog revision, begin, acquired-cut state,
statement frontier, pending statement, original commit attempt, decision knowledge
and cleanup completion. `settle` preserves the original commit operation and
advances at most its `steps` preparation/cleanup participants (1–256). `advance`
executes only the accepted pending statement or existing commit attempt; it leaves
an idle active transaction unchanged. A committed
decision is distinct from completed publication and pin cleanup. An absent reply
or interrupted wait cannot establish rejection or rollback.

The node excludes database publication for each transaction-control call. Paged
checks retain a common writer/policy epoch instead of growing a native Guard
array; the response is withheld if that epoch changes after buffering. These
calls use current original-caller authorization. They grant neither delegated
read authority nor permission to execute external effects.


Set `DirectTableClient.transaction` to the original token key and current inspected
revision to read private writes. The client uses the existing lookup and retained
read operations. Metadata carries `workspace`; build the private snapshot handle
from its begin owner and `private` commitment, then use `DirectTableReader` normally
with that same client context. The reader's basis includes both the original
committed cut and private revision. Closing it does not release the begin's pins.
Names and schemas stay on the original catalog cut while every disclosure checks
current rights. A later statement or settlement invalidates the old revision;
refresh the context explicitly before preparing another statement. The stage and
admission checks prevent stale private plans from reaching a different workspace.
See the [private read contract](../../../../contracts/DIRECT_TABLE_V1.md#transaction-scoped-private-reads)
for supported actions and source attribution.


`DirectTransactionClient.savepoint` creates, releases or rolls back named private
root checkpoints. Persist the exact request with its original operation, control
sequence and inspected workspace revision before submission. A result with no
`completed` position remains accepted and pending. Resume that request or use
`advance`; do not choose another operation after a timeout. Rollback restores at
most `steps` Table roots per call and publishes the restored directory only when
all roots are ready. Current rights gate restoration; full abort remains available
when a rollback cannot progress. New private reads and commit refuse pending
rollback. Every completed control changes the private revision, invalidating
prior cursors and plans for new statements.

The newest matching savepoint name wins. Release removes it and newer checkpoints;
rollback removes newer checkpoints and keeps its target. Prior statement numbers,
operation claims and outcomes remain consumed, and original conflict dependencies
remain in the common cut. Controls have their own consecutive sequence, bounded
by the admitted statement limit; active stack depth is bounded by the savepoint
limit. Stack lookup and rollback use bounded resident state over durable records.
Saved and partially restored roots participate in storage reachability. See the
[savepoint contract](../../../../contracts/DIRECT_TABLE_V1.md#durable-savepoint-controls)
for retry, quota and storage semantics.


### Caller commands and original outcomes

`DirectTransactionCall` binds an outer client token to one exact native begin,
statement, savepoint or settlement request before the child owner can accept it.
The caller command uses its own operation claim and a 37,376-byte reserved record;
that receipt is separate from the original transaction statement and decision.
`DirectTransactionClient.advanceCall` drives bounded work and `callOutcome`
observes it. Generic operation/progress routes reject these entries.

Frozen statement references remain reachable before child admission. Original
statement and savepoint outcomes remain inspectable after rollback and after
transaction cleanup under current rights. Durable typed precondition refusals
prevent endless recovery of impossible commands; unavailable storage or authority
keeps the command unresolved. A partial decision stays in the pending directory
until cleanup completes. Cancellation is sticky caller state, not an implicit
abort request. The [wire contract](../../../../contracts/DIRECT_TABLE_V1.md#durable-transaction-caller-commands)
defines the exact boundary.

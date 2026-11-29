# Data lifecycle and snapshot contract v1

## Scope and implementation boundary

[`DataLifecycle`](../packages/zig/transit-protocol/src/DataLifecycle.zig) owns
neutral identities, frozen operation bindings, commit evidence and snapshot
coverage descriptors. The public protocol package implements their validation;
the catalog reuses its `Scope`. The
[JSON Schema](data-lifecycle-v1.schema.json) is generated from those types.
It groups schema roots; it is not a request envelope or a service endpoint.

These types perform no storage I/O, permission checks, signing, provisioning,
execution or pin acquisition. Validating an alleged commit does not prove that
an authority accepted it. The installed direct Table owner and its
[catalog caller](../packages/zig/transit-catalog/README.md) use these identities
and acceptance records. The types themselves expose no SQL syntax, branch
operation or transaction session.

The [branch publication contract](BRANCH_V1.md) adds the neutral `branch` schema
group for exact manifest ancestry, frozen candidates and forward decisions.
Its validation does not enable multi-branch execution or acquire retention pins.

The separate [direct Table request contract](DIRECT_TABLE_V1.md) supplies signed
envelopes and binary schema/row payloads for the internal node dispatcher. It
reuses these identities and the current native authorization proof.

[`Transaction`](../packages/zig/transit-protocol/src/Transaction.zig) defines
neutral transaction bindings in the `transaction` schema group. Its types and
validation are available independently of runtime transaction operations. They
do not enable interactive SQL or change existing Table acceptance records.

## Transaction bindings and evidence

The neutral local profile names one catalog and branch one. `Identity.begin`
is the original caller operation, independent of a SQL session, worker, name or
storage epoch. `Begin` freezes the mode (`serializable` or `read_only`), selected
object/partition directory (`objects`), catalog name/definition observation and
admitted limits. `explicit_objects` and `authorized_catalog_objects` distinguish the scope: a
filtered authorized directory makes no claim about inaccessible objects. The
directory is immutable and paged, with an explicit count and content commitment;
that count is not a resident array capacity. A later statement cannot extend it.

### Native execution condition

`Begin.execution` is a required nullable native authority condition. A non-null
value freezes realm, PID, principal, ownership generation, code and nullable
managed workload digest, plus a required nullable `input` claim. It grants no rights. The original principal and realm
must match `Begin.identity`; removing or changing the condition changes that
identity's commitment. Ordinary data transactions use null and remain independent
of any actor runtime.

The native owner checks current scoped execute rights, exact owner/generation,
code/workload and its existing process lifecycle, failure, lifetime and dependency
rules. The local Catalog holds database exclusion before acquiring native shared
authority exclusion. The final verification callback runs under that same native
fence immediately before `TXDEC1` append; native replacement, suspension and
retirement require the exclusive side. Policy epoch equality alone is insufficient
because ownership changes need not change policy. An unavailable verifier refuses
guarded admission/commit. Queue lease and deadline conditions remain independent.

A non-null `input` freezes one original Queue claim (`maximum = 1`) before
acquisition dispatch. Its target scope and principal match the transaction; its
operation differs from BEGIN. A committed decision must include exactly one ACK
for that original claim in the selected Queue participant. Under the decision
fence, the Queue owner compares the frozen claim with its accepted receipt,
including target, selection predicate, maximum rows and requested lease duration.
Ordinary Queue lease verification also checks the actual lease and trusted time. Recovery may close
a missing acquisition after original settlement; this does not NACK an accepted
lease or turn receipt lookup into current execution authority.

Decision replay does not re-run execution eligibility. Current native recovery
authority can inspect, abort undecided original work or finish its durable
decision through the [signed recovery operation](DIRECT_TABLE_V1.md#signed-transaction-action).
Neither a Queue lease nor an application row establishes native execution or
actor-origin evidence. This primitive does not activate a Station replacement.

### Commit deadline

`Begin.deadline` is a required nullable field. Null means no additional transaction
commit deadline; a value freezes an authoritative UTC `floor_ms` and exclusive
`expires_ms`, with `expires_ms > floor_ms`. The same caller token cannot replace
or remove that constraint. Missing stored fields reject rather than defaulting
to an unconstrained transaction. Immediately before a fresh common commit,
under its publication guard and after preparation verification, the catalog
requires trusted time whose upper bound has not regressed below the accepted
floor and is strictly below expiry. Missing, regressing or expiry-overlapping
time refuses the decision, including for Table-only and read-only transactions.
This check composes with each Queue lease and log retention deadline.

Elapsed time alone does not publish an abort or roll back accepted work. Current
authority is still required to inspect and settle the original. Abort and cleanup
do not need a renewed deadline, and observing an already decided original never
rechecks its former commit deadline or substitutes another outcome. The deadline
is a commit constraint, not an automatic wall-clock cancellation of client work.

`Limits` separates resident bytes, private workspace bytes, participant count,
statement count and savepoint count from result/disclosure budgets. Each is
nonzero. `Cut` binds the complete acquired source directory to `Begin` and its
own acceptance position. Equal directory counts are a shape check, not proof of
membership or acquisition. The acquisition owner must verify every exact
entry, durably retain WAL-inclusive cuts under ordered participant guards and
publish the complete descriptor before releasing them. Interrupted acquisition
cannot be returned as a complete cut.

`Target` binds the stable scoped object, data kind and logical partition ordinal.
Tables and KV require a null ordinal; Documents, Streams and Queues require an
explicit `u32` ordinal, including zero. An ordinal is not a physical WAL partition ID.
Directories order by object then ordinal, with state's null ordinal first. A
single object cannot occur with different kinds. Exact retries preserve the
whole target; a name change cannot retarget it. Server-owned
`authorized_catalog_objects` selection admits accessible Table, row-Document,
direct KV and individual Document, Stream and Queue partitions under their mode-specific rights.

`StateGuard` binds the exact interpretation, accepted partition frontier and
last logical-change frontier. Its `source` is a logical comparison basis, not a
`SourceCut` or a promise to retain contiguous WAL/history. The acquired source
directory separately binds the exact snapshot pin that retains the Table state
and its data dependencies, including referenced unflushed WAL records.
`requireUnchanged` requires the same interpretation,
partition and logical frontier, with no physical frontier regression. Physical
flush, compaction and pin bookkeeping may advance without a conflict. Any
logical Table change conflicts, including changes outside returned predicate
rows and changes affecting absent keys. This is the conservative validation
primitive for serializable transactions; its standalone validation does not
provide isolation. Name/definition directory validation remains a separate
coordinator obligation. Read-only transactions retain their original cut and
do not require that it remain the latest data version.

`DocumentGuard.source` is a `DocumentRead.Collection.Cut`: exact declaration and
logical partition ordinal, observed physical WAL position, logical-head frontier
and nullable head-directory digest. It covers the whole partition, including an
accepted empty directory and absent document IDs. A changed interpretation,
ordinal, physical partition, head digest or logical frontier conflicts; so does a
regressed observed WAL position. Read acquisition/release, causal receipt aliases
and archival/recovery bookkeeping may advance the observed position alone.
`DocumentPartition.transactionGuard` observes this basis under current authority
and readiness checks; it does not acquire a pin or a common transaction cut.

A Document participant binds its guard and an optional immutable action
directory. A null directory retains a read dependency. A nonempty directory
binds the private logical mutations and conditional deletions in statement
order for one partition. Several document IDs in that partition share one
preparation. The partition checks the frozen participant membership, reserves
a physical acceptance position for each edit and retains the predecessor behind
a write barrier. The common decision verifies the retained source, action
directory, successor pages and payload commitments. Its original prepared
membership authorizes publication. Abort clears the barrier and preserves the
predecessor. A causal receipt alias preserves the logical change frontier when
the document heads are unchanged.

`LogGuard` binds the kind, exact partition definition, retained offset range,
physical acceptance and logical-change frontier. Append, group progress, claims
and settlements are logical changes. A changed range, interpretation, ordinal,
logical frontier or regressed physical frontier conflicts. An acquired `Pin`
retains its owner's exact basis; the common `{owner, content}` descriptor does
not establish a live pin without owner verification. Native log participants
retain and release these pins through their owning partition.

`Participant` groups state guards, Document changes and log work by physical owner. A
log participant's optional `actions` is an immutable paged directory: null means
a read dependency; a present directory is nonempty. One Queue partition's ACK
and enqueue share this directory, one successor and one preparation. The write
count counts owners, not actions. `requireLocalTable` restricts Table-only callers to
Table entries. `requireLocalState` accepts Table and direct KV state entries;
both reject writes in read-only mode. The native catalog composes
Table/KV state and partitioned Document edits with Stream/Queue append and
settlement participants. External delivery requires the outbox consumer’s
recorded outcome.
No variant supplies authorization or a new storage owner.

`LogAction` binds a statement and positive ordinal to an append, Stream offset
commit, Queue ACK or Queue terminal transfer. Action directories order by
`(statement.sequence, ordinal)`; the owner checks ordered ordinals, unique
operation identities and the frozen statement commitment. Append batches retain
their original payload and producer binding. Offset commits retain exact issued
coverage, its complete `StreamRead.Progress` proof (including both interval
boundaries when present), and group generation; ACK retains the exact live lease receipt and
cannot substitute NACK or renewal. Current authority, coverage issuance and
lease liveness are publication checks, never conclusions of shape validation.

`TerminalTransfer` distinguishes worker NACK with a live receipt from maintenance
of an exhausted item with its recorded offset, epoch, attempt and visibility or
expiry deadline. Maintenance verifies exhaustion against the recorded Queue
policy and trusted time under the decision guard; it cannot manufacture a live
ACK from an expired receipt. The source terminal action names the exact Queue
destination append, definition and payload commitment. The transaction owner
must find that append in the same decision and verify the source payload and
destination schema. Self-transfer, mismatched principals, shared source/destination
operation IDs and non-single-item destination batches reject. A denied or full
destination leaves the source nonterminal. The native catalog exposes the paired
transfer through [transactional log work](DIRECT_TABLE_V1.md#transactional-stream-and-queue-work).
The destination mirror contains the same transfer and statement, with source
ordinal one and destination ordinal two. An ordinary append cannot substitute
for that mirror. The source's `TerminalReceipt` is original committed evidence;
private evaluation summaries are separate provisional results.

Action staging reserves no logical offsets. Log preparation freezes a private
successor behind the owner's barrier; public traversal cannot cross an unresolved
preparation. The owning partition resolves only the actual common decision,
preserving its predecessor on abort and publishing its successor on commit.
These pure types describe that evidence; their validators do not execute it.

`Statement` has a transaction identity, nonzero sequence and frozen intent
digest. Savepoint rollback may restore workspace state but cannot reuse a
statement identity, forget observed conflict dependencies or retract disclosed
rows. Statement results remain provisional until the transaction decision is
observed. DDL, policy/configuration changes, captured jobs and external calls are
outside this profile; their exclusion must never cause an implicit commit.

`Attempt` freezes the original commit operation, retained cut, workspace,
complete participant directory, write count and final statement sequence. It
has the same scope/principal as begin and a different operation ID. `requireSame`
compares every field; lost replies cannot authorize a replacement operation or
freshly compiled work. `Prepared` binds one exact `target`, kind-specific `Guard`
predecessor, successor content and participant WAL position to that attempt.
Target kind/object/ordinal must agree with the predecessor. Its position belongs to
the predecessor partition and advances its accepted frontier.

`Decision` records committed or aborted, the exact attempt, prepared-directory
commitment, coordination-log position, coordinator epoch and policy epoch. A
committed decision requires the complete write count; an abort may cover a
prepared prefix. The runtime owner must additionally verify directory membership,
every durable preparation and immutable successor, current policy and fencing
under the commit guards before conditional decision publication. Commit is the
common visibility point; participant finalization cannot be the publication
protocol. A missing decision, deadline or transport EOF proves neither abort nor
commit. `Observation` therefore separates unavailable, denied, not-observed and
preparing from the recorded decision. A former caller may lack current permission
to inspect a decision that already exists.

Catalog acceptance, participant preparation and common decision positions name
different logs and are never interchangeable scalar clocks. These descriptors
require the exact current definition when decoded. They add no fallback format,
conversion, transaction service endpoint, automatic retry or retention expiry.
The [neutral fixture](../packages/zig/transit-protocol/src/fixtures/transaction-v1.json)
uses three distinct log partitions and full-width original identity values.

The [index lifecycle contract](INDEX_LIFECYCLE_V1.md) reuses the same object,
definition, operation, source-cut and snapshot types for offline index metadata.
It separates declaration, maintenance progress and exact published coverage;
its validation does not acquire pins or establish a usable index.

## Identity and interpretation

The neutral [Stream](STREAM_V1.md) and [Queue](QUEUE_V1.md) bindings reuse these
identities for original append receipts, finite offset coverage, fenced consumer
checkpoints and Queue settlement evidence. They are included in the reflected
schema without enabling native operations by schema validation alone.

| Type | Meaning |
| --- | --- |
| `Scope` | Existing realm/resource/catalog identity; the resource identifies the logical catalog authority, independently of its persistence backend |
| `Object` | Scope, branch and stable object identity; a human name is not an identity |
| `Definition` | Exact object, immutable definition revision and interpretation digest |
| `Operation` | Scope, original principal and operation ID, frozen before submission |
| `Position` | Partition and exclusive accepted-log frontier `next_lsn` |
| `Content` | Immutable byte length and SHA-256 commitment; possession grants no permission |

Database authorization uses the native permission owner. Direct schema namespace
lifecycle publishes through the catalog control WAL, with separate recoverable
native registration and bounded RESTRICT scans. Its
[request binding](DIRECT_TABLE_V1.md#namespace-lifecycle) preserves namespace
identity and the complete expected schema record. A namespace/name binding
points to an object and its definition; rename
does not change object identity. Name replacement allocates a different object.
Catalog scope does not become a new permission store. Resource IDs remain logical
identities across a storage replacement; they are not filesystem or provider IDs.

Realm, resource and principal values retain native bounds. Principal zero is a
valid identity, not an authorization bypass. Catalog, branch, object, definition
revision and operation IDs are nonzero unsigned 64-bit values. JSON consumers
must preserve their exact integer values; a JavaScript `Number` cannot represent
the full range. Host APIs may project these through their owned decimal-string
types without changing the neutral contract's meaning.

Branch identity is explicit in object/definition bindings. Its presence does not
implement branch creation, fork isolation or historical access. A future fork
must allocate its branch identity and retain the complete source basis before
publishing a writable branch head.

## Frozen intent and acceptance

`Binding` carries the mandatory current contract `definition`, operation identity,
target object, action, expected interpretation, optional expected data position
and complete canonical intent digest. Its optional `prerequisite` retains an
additional native authorization guard. CREATE has no expected definition; every
other action binds an existing exact definition. A data expectation also binds
its partition. It identifies the source basis, not a requirement that control
records stop advancing. Admission requires the expected frontier to fall between
the owner's last logical change and its current accepted frontier, inclusive.
Pins, no-op outcomes and physical flushes can advance without invalidating that
basis; any later row or definition change rejects it. The owner records the
actual admission frontier separately and checks logical freshness again before
execution. Names are resolved before this binding is frozen.

`requireSame` compares every field. A retry with the same operation ID but altered
content, definition, target, branch, expected data position or prerequisite conflicts. Loading
saved work must not resolve a current name or replace an expectation implicitly.
Preview validates proposed work without reserving a name, retaining permission
or admitting an operation. The owner revalidates at acceptance.

The prerequisite is an additional current-authority condition for admission and
mutation acceptance. It grants no Table rights to the submitting worker. For
example, a worker can retain the authenticated subject of an accepted native
input and require that subject's original credential and selected privileges to
remain valid. The native owner resolves accepted-input subjects from retained
history; caller-supplied principal fields alone establish no authenticated input.
Signed subjects must belong to the binding's realm. Every condition uses the
existing bounded native guard and current policy evaluator.

The direct owner checks both the worker's Table rights and the prerequisite
under the same native authority fence, including after private staging and
during CREATE registration. The prerequisite is immutable across retries and
worker replacement. Revoking it blocks new acceptance without undoing earlier
accepted data. Inspection and cancellation still require the worker's current
Table rights, but do not require the prerequisite to permit another mutation.
They preserve the exact binding, including its original condition. A committed
receipt remains inspectable through that current authority after the condition
ceases to hold. This contract does not make an application's control-ledger
commit and the Table's acceptance one atomic transition.

The catalog's internal `OperationBinding` storage primitive reserves this exact
binding across object partitions. Its immutable key hashes the operation's realm,
resource, catalog, principal and operation ID; its verified bytes retain every
binding field, including target branch and object. Different content at that key
conflicts. This per-operation identity claim needs no catalog-wide root CAS.
The caller must authorize the request before claiming or disclosing it. A claim
is neither durable operation admission nor a committed/rejected/cancelled result;
only the owning operation log establishes those states. The primitive is not an
installed service endpoint.

Claim bytes are `TOPBIND1` at `0..8`, the mandatory shared definition at `8..40`,
then canonical JSON of a tagged `data` (`Binding`) or `name_assertion`
(`NameAssertion.Binding`) value, within a total 4 KiB budget. Both kinds share
one key space and reject cross-kind identity reuse. The assertion contract is
defined by [direct conditional DDL](DIRECT_TABLE_V1.md#declaration-and-row-operations).
The key is
`data-operations/<digest>.data`, where the digest is SHA-256 over the domain
`transit.catalog.operation.binding.v1` followed by a zero byte and five
little-endian `u64` values: realm, resource, catalog, principal and operation.
Lookup verifies the full object digest, current definition and exact operation
identity. Immutable conflicts compare the full stored binding; they never adopt
the caller's new target. Claim lifetime is independent of a human name or the
target's later retirement, and no cleanup operation is exposed.

### Direct catalog publication contract

The direct catalog component implements DDL admission and name publication;
the configured local service and shared SQL runtime expose that owner. Its control partition
owns immutable paged directories of objects, candidate names, operation records
and pending work. This directory is separate from each Table's data partition;
independent row writes do not change its root. The initial local profile uses
one configured catalog, branch one and disjoint control/data partition IDs.

A catalog operation freezes its binding and canonical intent before admission.
The catalog persists the intent and any required name reservation before calling
the Table owner. A candidate name resolves only when the referenced Table's
accepted, non-retired declaration contains that exact namespace/name. Staging a
declaration or accepting a reservation cannot publish a Table. RENAME makes the
new name visible and the old name unavailable at the same Table acceptance;
DROP makes its current name unavailable at that acceptance. Reusing an available
name allocates a different object and partition. Earlier operation bindings,
definitions and retained read roots never follow the replacement.

CREATE's canonical intent binds its selected owner role rather than a native
object ID. Admission reserves the logical object and partition before native
registration. Its mandatory nullable seed reference remains null until a
verified native binding supplies the initial declaration. Attachment advances
the original operation from `admitted` to `ready`, preserving its complete intent
and reserved partition. Both phases are pending; only Table acceptance records
success. Cancellation before registration remains terminal after restart.

The registration plan carries the original caller's checked authorization
revision. A service registrar binds native BEGIN to that exact revision, and
native publication retains its existing policy-basis check. A changed revision
requires a fresh caller authorization check; the registrar cannot substitute a
later observed revision. The native binding/change ledger recovers uncertain
registration steps. Registration and Table publication remain distinct accepted
steps; interrupted or cancelled creation can leave a retained native object.

The Table log remains the authority for the successful result. Catalog cleanup
or a delayed reply must recover the original accepted declaration and outcome,
not infer success from a reserved name or use the latest Table definition.
Pending reservations block competing changes until an exact accepted result or
a recorded rejection/cancellation settles them. An uncertain Table append must
be recovered and checked before recording rejection or cancellation. A late
cancellation returns the committed result; it cannot undo it. Private staging
failure preserves admitted intent and its recovery identity.

The service serializes catalog DDL and checks current native authorization at
admission, publication and disclosure. Native database/schema/Table domains
remain the policy authority; native registration and catalog publication are
distinct durable steps. Names, object directories and operation claims grant no
rights. Read-only inspection starts no provisioning or execution. Listing across
Table heads is an independent observation vector, not a catalog-consistent data
snapshot. Retained single-Table reads bind that Table's accepted declaration and
data together; cross-owner transactions require their own coordination contract.

The initial execution domain is one Table owner and one statement/batch. The
owner serializes accepted changes and checks definition/data expectations and
the selected statement's conflicts at its commit point. Validation/rewrite work
may stage bounded private objects before publication. Readers observe the whole
committed successor, not a successful prefix of the statement.

Catalog-scoped transaction sessions require an explicit read/write set,
schema/predicate conflict validation and an atomic publication decision for the
selected owner domain. Independently accepted partition writes are not such a
transaction. No distributed cross-owner atomicity follows from this contract.
Native turns keep their existing input/one-resource/output commit boundary.

Both ingestion forms end in `Commit`:

- Point writes record the accepted mutation and exact result in the owning log
  before acknowledgement; accepted rows can remain in retained WAL records.
- Bulk writes first stage immutable objects. The acceptance record binds their
  verified references, operation and result. Uploading an object alone publishes
  no rows. The owner rechecks schema, policy and conflicts after staging.

The durable acceptance record is the linearization point for the admitted
single-partition profile. It binds data changes or segment references and the
recoverable operation result atomically. A manifest checkpoint records coverage
of that history; it cannot introduce an independently writable authority.
Multi-writer publication must preserve this same ordering and define conflict
disposition before admitting that profile.

`Commit.validate` checks attribution, a nonempty advancing commit frontier and
definition succession. DML retains its exact definition; ALTER/RENAME/DROP publish
a later definition, and CREATE begins at revision one. The owner still verifies
the content commitments, current authorization, writer fencing, constraints,
logical history and durable result storage. A rejection/cancellation that wins
before commit must itself be recorded under the original operation identity.

`Observation` distinguishes unavailable or denied observation, no observed record,
admitted work, committed data, rejection and cancellation. Neither a timeout nor
a missing observation establishes rejection. Cancellation cannot undo a committed
operation. Staging failure must preserve admitted work and its recovery identity.

## Native resource initialization

`ResourceInitialization` binds an initial named-resource interpretation to its
actual native resource and kind (`document = 2`). The removed KV kind is rejected. It requires the current
shared definition, branch one, interpretation revision one and a valid native
resource ID. Its native key is the three bytes `00 4e 4c`. The fixed 125-byte value
is `NSI1`, the 32 definition bytes, six big-endian unsigned 64-bit fields (realm,
catalog resource, catalog, branch, object, definition revision), the 32-byte
interpretation digest, one kind byte and the big-endian native resource ID.
Truncation, trailing bytes, unknown kind and foreign definitions are rejected.

The Station owner uses a separate exact reservation under `00 4e 50` with the
same encoding. Only Document uses this native initialization marker. Document
creation has separate reservation, actual service initialization and completion
turns. The marker asserts initialization by the authorized writer; parsing it
does not establish current access, lifetime or honest computation. The catalog
checks it against the original accepted allocation under its native publication
fence. A later rename keeps that initial marker and creates a new named
interpretation. Logical retirement does not erase either record.

## Snapshot coverage and retention

`SourceCut` binds an exact definition, optional immutable manifest, checkpoint
frontier and accepted frontier. Both frontiers use exclusive offsets:

- Checkpoint objects reconstruct accepted log entries `[0, checkpoint_lsn)`.
- WAL/history coverage retains `[checkpoint_lsn, accepted.next_lsn)`.
- A checkpoint cannot exceed the accepted frontier.
- Without a manifest, checkpoint coverage is zero; a WAL-only accepted basis is
  valid and still needs retention.

Flushing is a physical rewrite of the same accepted basis. It may reduce the
tail required for recovery only when the replacement objects and their root are
durable and reachable. A maximum observed LSN is not proof of contiguous coverage.
State checkpoints alone do not preserve every logical change: `A -> B -> A`
still requires both transitions for an every-change consumer.

`Snapshot` binds a catalog root, an immutable paged source directory, source
count, branch and pin-owner operation. Source count is independent of resident
array size. Its consistency is explicit:

- `single_partition`: every source has exactly the same partition and accepted
  frontier. The owner must capture definitions and data at that same cut.
- `independent`: each source is exact, with no promise of a global or causal cut.
- `common_transaction`: the original transaction Operation, acquired catalog
  position and complete source-directory content/count identify an authenticated
  acquired cut. The selected historical Tables may be a subset of its mixed
  participants. The publishing owner verifies membership and transfers independent
  pin ownership; the descriptor alone proves neither membership nor retention.

Do not relabel an independent vector as catalog-consistent. Cross-partition
consistent acquisition needs its own coordination and evidence; ordinary
independent writes must not acquire a global catalog-root CAS merely to advance.

A descriptor is not a durable pin. Before publishing a snapshot root, its owner
must durably retain every referenced definition/object and required WAL/history
range. Partial acquisition retains recoverable progress under the same owner;
it does not publish a complete snapshot. Restart reconstructs pin ownership.
Release/abandonment and cleanup require recorded state and current permission.
Compaction/GC cannot remove a source reachable by a retained pin. Physical trim
must also preserve accepted receipts, native recovery/effect evidence and
complete-change consumers. Logical expiry remains opt-in.

## Compatibility, bounds and evidence

`Binding` and `Snapshot` require an explicit contract definition; decoding never
defaults a missing field to the current build. `Commit` carries the binding's
definition. A source-directory entry is interpreted only under its enclosing
validated snapshot root. Incompatible stored interpretation requires the shared
[v1 hard cutover](../docs/handbook/reference/versioning.md), preserved originals
and coordinated consumers. No decoder fallback or automatic reset is provided.

All descriptors own their scalar/fixed-array fields. Durable collections use
paged storage; staging, acquisition, queries and maintenance need separately
enforced per-operation and resident budgets. Operation identity, retained pins
and backlog cannot be stored in fixed total-cardinality arrays.

The [independent fixture](../packages/zig/transit-protocol/src/fixtures/data-lifecycle-v1.json)
and [contract tests](../packages/zig/transit-protocol/src/data_lifecycle_test.zig)
exercise identity conflicts, definition succession, full-width IDs, mandatory
compatibility fields, unflushed coverage and inconsistent-cut rejection. They
qualify descriptor validation only. Durable acceptance, interrupted pin
acquisition, policy races, process crashes and installed caller behavior require
the owning runtime's separate evidence in the [proof ledger](../docs/history/qualification/README.md).

## Selected historical catalogs

The [historical catalog contract](HISTORICAL_CATALOG_V1.md) owns selection,
original-operation acquisition, publication, current disclosure and bounded
release. It reuses `DataLifecycle.Snapshot` and the direct Table authority.
SQL `AS OF SNAPSHOT` binds that catalog before names and schemas; historical
SELECT observations carry its immutable identity and exact source evidence.
Metadata observations retain catalog attribution without claiming row execution.
An independent source vector is not an atomic cross-Table cut.

Selected catalog interpretations also retain exact accepted view, property-graph
and foreign-layout definitions. Their metadata directory and verification progress
are separate from the Table-source directory. A metadata-only foreign catalog
has zero Table sources and independent consistency. It binds the decoder and
captured-input content without inventing a Table pin. See
[versioned interpretations](CATALOG_DEFINITIONS_V1.md) for publication and dependency
closure; the existing current-policy and release boundaries apply to every read.

# transit-catalog

`SourceBinding` validates an explicitly supplied HTTP capture-envelope schema
and Stream policy, returning stable column IDs independently of column order.
It performs no catalog lookup or ingestion. The [source contract](../../../contracts/SOURCE_V1.md)
keeps durable declaration, capture and activation gates separate.

The same `DirectSource` owner publishes typed HTTP sinks with a distinct native
authority domain and exact connection dependency. It recovers the original
publication, rechecks connection use, protects the connection from DROP and
removes the edge only through the sink's retired DROP. Its native controls bind
an explicit dispatch role at authorization and preserve it through activation,
suspension, resumption and retirement, with conditional epochs and original
operation recovery. SQL resolves role names through `DirectAuthorizationSql`;
native control publication rechecks role selection. Desired activation does not
dispatch HTTP or prove worker/dependency readiness.

`DirectCatalogRead.apply` composes read-only inspection, resource and dependency
callers for data exploration. It returns bounded pages and exact Table metadata;
lookup checks the supplied interpretation rather than accepting a changed name
binding. Its preview SQL is identifier-quoted by this owner and includes an exact
expected definition for the SQL result reader's pre-disclosure check. It neither
executes that SQL nor creates a snapshot pin. Its `storage` action reuses the
signed direct Table read, binds the exact configured connection, name and
interpretation, and rechecks the current binding before returning independently
observed storage facts. The relational workspace uses this same composition.

The catalog depends directly on the public protocol/client, Fuze and storage.
It has no Station dependency: Table declaration, authorization, acceptance and
retained reads use database owners. Named Document publication limits use the
shared data contract; application initialization retains its separate owner.

Named Tables, Streams, Queues, schemas and native KV/Document declarations, exported as
`transit_catalog`. Catalog owns names, stable identities, exact operation
bindings and dependencies. Fuze owns logical schemas and SQL/typed lowering;
`transit-storage` owns Table acceptance and retained data. Native authorization
owns roles, grants, current credentials and resource lifetime.

Ordered application programs use explicit `application` dependency edges over
the existing graph. They permit shared transactional state writers while finite
managed Tables retain their writer-exclusion rule. A `check_set` dependency entry
rechecks the registered edge, exact live definitions and all current action
privileges without creating work. Ordinary graph inspection remains a metadata
operation and does not establish readiness to execute.

A `check_set` current-state entry verifies an exact public Table/KV definition
and logical read basis under publication exclusion and current read privileges,
including reads that found no row. Acceptance-only bookkeeping can advance;
logical changes reject. The bounded set creates no pins or durable work and
cannot check private workspace data. It is a current observation, not retained
authority to dispatch an effect.
Current-connector entries similarly bind exact definitions and control epochs;
sink use additionally requires active control and its authorized effective role.
Current connector state resides in the existing paged object directory, accepted
by the same catalog WAL transition. Publication and recovery verify its exact
declaration, control and dropped state. Current checks therefore avoid historical
WAL scans without caching grants or retaining the entire connector inventory in
memory. Original operation receipts continue to resolve through the WAL.

`DirectRecord` high-bit formats carry immutable read envelopes with one to 14
Table/KV/Document/Stream/Queue object requirements, bounded by the existing native
authorization budget. The list has no null slots. Staging validates caller-provided bytes and grants
no read authority. The catalog rechecks all current read grants on disclosure,
including raw record reads. Format and envelope bytes
participate in the immutable key; changing either cannot unwrap an existing
record. Plain caller-owned operation records retain their existing scope checks.

`DirectOwnedRecord` reserves original external work in the paged token directory
before creating its `SOR1` payload. Signed `stage_original`, `retain_original`,
`attach_original` and `close_original` operations keep readiness, permanent
retention, exact KV attachment and irreversible closure distinct. Attachment
executes under exclusive Catalog ownership; its immutable operation reservation
rejects ordinary KV replay after closure. Closed bytes are collectible while
retry commitments, closure and terminal progress remain inspectable. Published
retained roots cannot close. See the [exact lifetime contract](../../../contracts/DIRECT_TABLE_V1.md#durable-client-token-bindings).

`DirectProgressRecord` supplies replaceable external-owner recovery records.
The signed `client_progress.advance` reserves one candidate in the original
token before creating bytes, then publishes readiness and the replacement.
Its `CPR1` envelope binds the expected revision and payload; stale proposals
conflict, and exact ready retries verify bytes without recreating lost content.
Current and staged records share the token's byte reservation. The direct
collector preserves both at its cut and can reclaim superseded records while
retaining catalog replay and the original admission record. Generic staging and
binding cannot give a collectible progress record a permanent lifetime. Initial
external bindings also reject transaction-owned `TXR1` candidates.
Both `SOR1` and `CPR1` support guarded inner formats. Their immutable dependency
lists are validated before staging and enforced on generic reads of the outer
envelope, including after restart. Non-payload token status remains inspectable
when a dependency's read grant is revoked; it does not reveal guarded values.

## Lifecycle owner

`DirectQueue.apply` composes durable enqueue, exact original claims, fenced
settlements, bounded claim waits and pages with current catalog declarations and native
grants. Its host supplies bounded resident slots, disposable stripe `RecoveryState`
hints (re-verified against WAL frame hashes and materialized Queue barriers before
skipping cold replay) and trusted time;
neither the time capability nor request authorization is retained. Queue work
uses the common operation namespace, so an identity cannot be reused for another
partition, intent or data kind. Claim receipt inspection and pages require
current read and acquire privileges; settlements require settle privileges.

`DirectTransactionSession` and `DirectCatalog` also support bounded
multi-statement staging (`stage_batch`) and execution (`batch`) of 1 to 16 mixed
Table, KV and Stream/Queue writes under one shared workspace publication and
publication-fence epoch. Sequential evaluation stops at the first provisional
statement rejection, records deterministic per-statement completions, and
replays idempotently after a lost reply.
Pages retain the original schema and payload while reporting current lease state
separately. `DirectQueueResponse` validates that attribution, observation basis,
row identities, byte budgets and exact cursor advance. The signed `queue` action
and `DirectQueueClient` expose standalone operations through the native service.
The read-only `current_time` action returns a validated public cut, trusted UTC
interval and accepted time floor under current inspect rights. Sampling does
not publish a new floor or acquire a lease; ordinary cut inspection does not
require a clock.
Saved work preserves the exact original mutation and payload commitment. The
local node performs bounded automatic lease expiry through catalog maintenance.
Stream and Queue `cancel` requests carry that same saved work and use control
capacity. A committed mutation returns its original receipt; an unaccepted one
receives a durable closure that prevents later admission under that identity.
Mutation and lookup can return `closed` with cancellation or a qualified producer/
lease refusal. Retryable failures and absent receipts remain unresolved. Closing
an accepted claim's delivery resources remains the separate `release` mutation.
SQL admits appends and positional/grouped consumption through the shared workload owner.
The local node can schedule protected
DLQ transfers with an explicitly configured database signer.

`DirectLogIntent` freezes complete Stream/Queue declaration work in an immutable,
account-scoped record before caller-token acceptance. The Catalog verifies the
body, current declaration rights and original operation reservation. Exact token
recovery resumes the existing declaration owner without resolving a new name or
recompiling a proposal. Accepted work remains pending through incomplete partition
initialization; only the owner's actual terminal observation permits settlement.

`DirectWorkloadIntent` prepares a canonical Stream/Queue workload body containing
the exact source definition/schema, original native request and payload. It
validates encoded rows and routing against that frozen definition and uses the
existing account-scoped `DirectRecord` store. The complete JSON body, including
base64 schema/payload, must fit its 4 MiB bound. Its typed reference can inspect,
execute or cancel that saved native operation; staging creates neither an
operation reservation nor acceptance. `DirectClientToken` can select the complete
reference under current original-operation rights and reserves its native global
identity. Use `Reference.reservationBytes()` for the minimum retained-work byte
reservation. Clearing pending requires a matching terminal receipt from the host's
normal Stream/Queue owner. Bounded recovery, missing receipts and the sticky
cancel flag supply no completion. SQL result recovery uses this original owner.
Catalog storage traversal verifies the body and retains its source declaration.

`DirectLogPreparedAppend` binds the standalone `LogAppendSql` compiler to an
exact named Catalog definition. Preparation owns the schema and template after
metadata buffers are released. Binding creates a complete workload body with
native row identities, producer metadata, Queue visibility and the frozen
RETURNING projection; it performs no upload or admission. Manual multi-partition
definitions require an explicit partition. Hash routing uses canonical collation
keys and requires every row to reach the same partition; cross-partition work
requires the transaction owner and is refused before publication here. Declared
row/byte budgets and the existing encoded record bound apply. Native token
acceptance and dispatch retain current write authorization, and result opening
retains current read authorization. SQL sessions reuse this adapter for append admission.

`DirectLogPreparedConsume` binds the typed consumption compiler to an exact
Catalog Stream definition for positional or explicitly assigned preparation. It freezes one native read
and its owned projection without uploading, accepting or retaining a read.
Metadata constraints must select one declared partition (a one-partition Stream
can omit them); Boolean alternatives use a conservative enclosure. The lower
offset is a positional source boundary. It neither traverses earlier offsets nor
advances a group checkpoint. The upper cut is chosen once by the native owner at
acceptance; upper-offset comparisons remain row predicates within that cut.
The complete predicate retains Fuze's eager evaluation for traversed rows.
LIMIT stays in the logical plan and never becomes an offset span. Contradictory
metadata selections are refused by this preparation profile. WAIT freezes a
1–1000 ms policy in `DirectWorkloadIntent`; execution dispatches the same native
consume with an open upper frontier. Filters and LIMIT do not change readiness. A binary
`StreamHandle.Group` binds an existing native assignment, selects its partition
and starts at its checkpoint; predicates never skip earlier group input.
`DirectLogPreparedOffset` freezes `COMMIT OFFSET` from the original read receipt
and authenticated progress. Native admission verifies the live pin, cursor MACs,
generation/checkpoint and current rights. SQL `CONSUME` admission
uses this adapter and the same durable workload runtime as append operations.

`DirectLogPreparedClaim` binds a typed acquisition predicate to one Queue partition.
Conservative Boolean routing must establish one partition; a single-partition
Queue needs no routing condition. It freezes the declared claim maximum (or a
smaller LIMIT), checked lease duration, owned predicate and complete original-row
projection. Native selection evaluates the target/schema-bound predicate before
acquiring eligible candidates. The result plan has neither a predicate nor an
output limit. WAIT freezes a 1–1000 ms
policy for the original native claim; timeout creates no claim receipt. The native owner
still checks eligibility, FIFO, capacity, current rights and trusted time.
SQL sessions reuse the same workload token and original-result runtime.

`DirectLogPreparedSettlement` binds ACK, NACK and EXTEND LEASE to the named Queue's stable object,
partition and claimant, preserving the original lease. Control intents can pair
an older exact receipt with current preparation metadata for that same object.
This permits compatible ALTER without rebinding the lease. Data operations still
require the exact interpretation. Native current policy, time, live-lease and
original-outcome checks remain authoritative. No result projection is attached
to ACK and NACK. Renewal freezes a one-column `_receipt_handle` projection and
returns the exact accepted extension descriptor, without payload reads or
substituting a newer lease. NACK freezes the
optional absolute visibility request and leaves retry backoff to the native owner.

`createProjected` additionally freezes a Fuze projection and ordered input layout
in that body. Validation binds the encoded plan to the exact operation and schema;
restoration owns its aliases and literals without a new catalog lookup or SQL
parse. Every body explicitly carries a projection or `null`; older missing fields
reject. Malformed projection layouts, encodings and foreign plan definitions
refuse as invalid requests; source mismatches remain conflicts and allocation
failure remains a resource failure. Native result delivery continues to expose
the original encoded rows.

`DirectWorkloadResult` owns original-result reads for service composition.
`DirectWorkloadResultProtocol` exposes `open` and `page` through the signed
`workload_result` action. Its reference binds the frozen workload, actual append/consume/claim/renewal
receipt and delivery limits. Append/enqueue rows come from the verified saved
payload; consume and claim pages use the native retained selection. Opening,
paging and empty completion recheck current original-operation and READ rights.
The caller supplies separate scratch and output allocation; cursor advancement
occurs only after disclosure checks, and returned rows survive scratch resets.
`Page.deinit` releases owned output; failed reads free partial output. Saved
delivery positions can reopen the same selection; append positions
use bounded ordinal seeking, while native Stream pages authenticate their cursors.
Delivery pages are bounded to 128 rows and 1 MiB of encoded rows, within the source's read
limits. Closing frees local buffers without releasing the shared durable read
dependency or changing leases/group progress. `offsetWork` prepares a separate
settlement from the exhausted authenticated cursor and the original group;
`offsetIntervalWork` uses two issued boundaries from the same read. Save
it as a workload intent before dispatch. It cannot derive coverage from a caller's
numeric offset or result row count. The native owner still authenticates the cursor
and rechecks current rights/assignment. The SQL service restores frozen projections
and opens original results through this owner. SQL append and positional
consumption admission are implemented; SQL group settlement remains unavailable.

`DirectLogPreparedDdl` binds the shared `LogDdl` compiler to current Catalog
metadata and resolves named DLQ references to exact definitions. Native preview
checks current declaration and destination rights before staging.
`DirectLogClient.requireCurrent` revalidates a cached named definition for SQL
metadata and prepared declaration disclosure.

Typed transactions can select Stream/Queue partitions as read dependencies
alongside Table/KV state. The common cut retains original log pins, checks
current READ rights and validates logical frontiers for serializable completion.
Read-only completion preserves its old cut after later writes. Typed log
statements share state statements' sequence, pending slot and savepoints. Their
paged action directories compose append, authenticated offset commit and fenced
ACK and paired dead-letter transfer with Table/KV changes in the common decision.
Transfers reserve both operation identities, open one temporary Queue owner at a
time, verify the original source row against the destination encoding, and check
current source and destination rights. Temporary log owners release replay
scratch before evaluation or preparation allocates its own decode arena, keeping
both phases within the transaction's resident memory limit. `DirectTransactionClient`
exposes staging, admission, evaluation and original outcome inspection. Prepared
data verification traverses the owning graph with a metered depth-first stack;
the final lease/retention check uses trusted host time immediately before the
decision. An optional frozen `Begin.deadline` adds a final trusted-time check
under the same publication guard, including transactions with no log writes.
Missing or regressing time and an upper time bound at or beyond expiry refuse a
fresh commit. Abort cleanup and inspection of an already committed original do
not renew or recheck that deadline; they still require current authority. Ordinary
mutation cannot reuse a private operation reservation, while read-only operation
lookup can disclose its actual receipt after commit.

`DirectDocument.Revision` guards reads of the current SQL versioned row Document
profile through that profile's existing shared row partition. It binds the exact
immutable policy, definition and data frontier observed with the read. Its
`target` method explicitly lowers to the physical `table` participant, and
`requireWorkspace` compares the observation with a serializable retained cut.
The coordinator still checks the read participant immediately before the common
decision. No separate Table copy or Document policy store is created. Policy
publication shares the immutable definition acceptance; admission, cancellation
and lost replies cannot publish a different policy. The adapter does not enable
partitioned tree Document participants or installed application execution.

`DirectStreamResponse` validates exact operation attribution, pinned schemas,
ordered row identities, byte budgets and finite coverage. Pages carry the
original source declaration, including after a later ALTER or DROP.

`DirectQueueTransferPlan` freezes an exhausted item's exact paired transfer,
one caller token, limits and four original operation identities. The internal
`DirectCatalog.admitQueueTransfer` verifies the source, recorded destination,
payload and current grants before admitting a standard transaction with a
protected purpose. One catalog acceptance binds its source key and pending
recovery entry. The source key excludes mutable policy and caller fields; its
permanent binding prevents a replacement signer or account from reissuing work.
`advanceQueueTransfer` uses the existing statement workspace and decision log;
`abortQueueTransfer` settles the original identity and cannot undo a commit.
Generic transaction mutations cannot modify these entries. The retained graph
protects the plan's payload and definitions before acquisition. These library
operations require the host's exclusive database publication/collection gate.
The node's optional `table.queue_transfers` worker composes this owner; generic
wire callers can inspect its original transaction but cannot mutate its purpose.

`DirectStream.apply` composes Stream append, original-operation inspection,
finite reads, consumer assignment and offset settlement with the current catalog
declaration and native grants. The embedding host supplies a serialized owner
slot, private cursor authority and trusted time source. Bounded recovery returns
explicit incomplete progress before any new mutation executes. Request proofs,
scratch allocations and time callbacks never remain in the cached owner;
returned pages own their encoded rows and expose deterministic cleanup.
Group reads recheck acquire rights on every cursor/page disclosure, and original
read closure survives later policy revisions and DROP. The signed `stream`
action and `DirectStreamClient` expose these operations through the local node.
Bounded `wait` selects one finite consume cut or returns a timeout without
accepting a read. The host owns register/recheck notifications and an absolute
deadline; accepted identity remains the original consume request. SQL execution
is unavailable.

`DirectCatalog` composes paged metadata directories with independent Table logs.
DDL admission reserves its original name and intent. A Table acceptance record
makes a definition visible; catalog settlement records completion without
inventing another data commit. Row operations use the Table's own operation
index. A rejected or interrupted statement never exposes a successful prefix.

`DirectBranch` creates named immutable branches of one explicitly selected
Table through signed or typed direct calls. `DirectCatalog` reserves the name
and original client token, acquires the exact Table pin and publishes the head
and terminal result together. Reads retain unflushed rows and the original
schema while the source advances; current source authorization still applies.
Cancellation durably releases unpublished preparation. Bounded `list` calls
discover the caller's published branches under current source rights. Explicit
`retire` first makes a branch unavailable, then resumably releases its original
pin; it preserves the successful creation receipt and never reuses the branch ID.
Creation with an exact `parent` head forks its retained cut through an independent
pin copy and records real ancestry. Parent retirement cannot release an accepted
child copy. Schema-only parents cannot produce full-data children; all forks
remain immutable and use current source authorization.
See the [installed branch contract](../../../contracts/BRANCH_V1.md#installed-immutable-table-branches)
for recovery, retention, caller ownership and profile limits.

`BranchLifecycle` and `BranchMergeRestore` are bounded in-memory models outside
the direct catalog execution path. Their stored cuts borrow caller data;
`validateAndPublishThreeWayMerge` additionally requires caller-owned `MergeRows`
that remains alive and unchanged while any cut refers to it. Exact request
digests reject changed-content token reuse, and receipt capacity is checked
before head movement. Schema-only promotion with a changed schema refuses until
an explicit conversion exists. These helpers provide no disk recovery, atomic
catalog/data publication, retention pins, remote transfer or measured latency.

The local node exposes this owner at signed `/table/v1` when configured with a
catalog and registrar. The local server, SQL runtime, query consumers and catalog
SDKs use these operations. See the [direct catalog guide](docs/direct-catalog.md)
for initialization, ownership, authorization, storage bounds and recovery.

`DirectCatalogRoots` enumerates every control record through one accepted cut,
checking its complete hash chain and final root with the recovery decoder.
Each step owns one bounded record and preserves its cursor on failure. Catalog
recovery still reads historical directories, so a latest-root-only inventory
cannot authorize their reclamation. This traversal supplies retained roots and
actions; the storage maintenance owner must follow their object dependencies.
`DirectCatalogWalk` verifies one directory through a fixed depth cursor and
emits its pages and original Table seed declarations. Object entries retain
their catalog identity and allocation frontier; their seed remains a dependency
even after a later Table definition becomes current.

`DirectStorageGraph` supplies typed retained dependencies to the local backend's
resumable collector. It joins these catalog roots with Table history/recovery,
live snapshots, original receipts and intents. Durable work/marks and physical
deletion stay in the backend; this graph grants no read or deletion authority
on its own. Queue declarations and blocked items retain exact historical DLQ
definitions, including their own destination dependencies. A separate bounded
work item resolves each immutable definition; current names or later revisions
cannot substitute for the recorded identity. Missing or invalid destinations
refuse closure. See [direct-data collection](../transit-backend-local/docs/maintenance.md#direct-table-and-catalog-collection)
for invocation, bounded work and permanently retained namespaces.

`DirectKVClient` declares and accesses [named direct KV](docs/direct-kv.md) over
`KVPartition`, without a writer PID. `DirectResourceClient` uses the same directory
for named native Document objects. Its saved bindings separate admission, caller-authorized allocation,
writer initialization and completed publication. The
[named resource guide](../transit-station-app/docs/named-resources.md) explains
permissions, interpretation, partial outcomes and explicit cleanup.

`DirectLogClient` provides typed Stream/Queue preview, admission, bounded
execution, inspection, ALTER, RENAME and DROP. CREATE reserves its stable object,
name and partition range privately; one execution step verifies one partition's
genesis. The catalog publishes the definition only after all partitions and native
permission registration are complete. Exact retries retain that allocation.
ALTER changes retention, operation limits and compatible Queue policy; schema,
partition count, routing, key and ordering changes reject before admission.
DROP hides the live name and preserves original operations and definitions.
DLQ references bind an exact compatible Queue definition and add dependency edges
in the publication record. Edges remain retained until the Queue closure owner
can establish safe removal. The storage graph follows original intents,
declarations and every initialized partition, including cancelled work.
SQL declarations lower to these lifecycle operations. Append and claim use their
separate payload owners. See the [wire contract](../../../contracts/DIRECT_TABLE_V1.md#stream-and-queue-lifecycle).

`DirectDependency` records exact-definition dependencies with bounded inspection
and DROP RESTRICT. Registering an edge neither activates its dependent nor pins
Table data. `NameAssertion` records conditional unchanged/rejected/cancelled DDL
outcomes without inventing a Table mutation. Both preserve their original
operation identity through retries and name reuse.

## Callers and policy

`LogAuthority` defines the Stream/Queue action masks over separate native
domains: inspect, read, append, acquire and settle. It shares database CONNECT,
schema USAGE/CREATE and ownership checks with `TableAuthority`; it stores no
grants. The current configuration requires all six domain identities, including
Stream, Queue and KV. Lifecycle publication uses these domains and the existing
native registrar, with the caller's rights checked at every publication boundary.
`KVAuthority` separates metadata inspection, value reads and writes, with
CONNECT, USAGE/CREATE and native ownership checks. Its registered domain is
required even before direct KV lifecycle operations are enabled.
`DocumentAuthority` similarly defines direct Document action masks (`inspect`,
`read`, `mutate`, `checkpoint`, `administer`) and domain-separated authorization
bindings, while `DirectStorageGraph` enumerates retained `DocumentPartition`
declarations, states, payloads, operation evidence, live read bases, and
recovery checkpoints.

`DirectTableClient` signs typed requests with the caller's current credential and
selected role. The node checks database CONNECT, schema USAGE, the required
Table action or ownership, and its resource lifetime. It checks accumulated
requirements again before disclosure. Metadata is filtered by current visibility;
a saved binding, pin or cached result never grants access.

Each call returns `DirectTableClient.OwnedResponse`. Its `value` and nested
slices remain valid until `deinit`; moving the owner transfers its single
cleanup obligation. Cleanup takes a reference to avoid copying the full result
union across deferred error paths. The owner adopts the parser's existing arena
without another allocation. This changes local ownership plumbing only; request,
response, authorization and original-operation semantics are unchanged.

Callers that have already observed their signing credential epoch can supply
`DirectTableClient.credential_epoch` to avoid another identity lookup for each
signature. The node still authenticates every claim against the current epoch
and privileges. A stale epoch rejects; the client never refreshes or replays an
operation implicitly. Leave it null to acquire the epoch before signing.

`DirectClientToken.bind` records an account/token's original staged Table intent
in the catalog WAL; `lookup` recovers it after a lost reply. Matching fingerprint
retries return the first accepted intent under current rights. Binding does not
admit or execute data. For single-partition autocommit DML,
`DirectClientToken.commitTable` accepts the original token and terminal Table
result in one partition decision. Both paths share an account operation
sequence and quota. See the
[token contract](../../../contracts/DIRECT_TABLE_V1.md#durable-client-token-bindings)
for identity, quota and uncertainty rules. SQL account recovery uses both
receipt owners independently of Station.

A combined Table write wakes the local SQL host to recheck managed
computations, including when no later progress update follows the decision.
The host checks current authority and source positions before scheduling
work. A wakeup alone establishes neither a committed change nor a completed
revision. Token lookup and binding alone leave this discovery path idle.

### Protected Document sources

`DirectDocumentSource` composes the original token and SOR1 owner with a paged
source inventory. `DirectCatalog.documentSourceReserve` binds the exact target,
base, intended profile, part and content commitment before writing the descriptor.
`documentSourceUpload` reserves each sequential 64 KiB chunk before immutable
creation and publishes readiness separately. Retries recover that original;
ready retries verify existing data without repair. `documentSourceVerify` checks
whole-source coverage/hash in steps of at most 4 MiB, with a process-local digest
continuation. Reopening restarts hashing and spends the accepted work allowance
again. It establishes no profile validation or Document acceptance.

`documentSourceInspect` resolves the original token or scoped operation ID;
`documentSourceList` scans at most 32 existing token entries and returns at most
eight redacted entries. Its continuation binds the exact selection and advances
by the last scanned ID, including an empty nonterminal page. Enumeration observes
live state. `documentSourceRead` copies one acknowledged chunk to caller-owned
memory and clears that output on failure. Every operation uses current scope and
target authority; independent Document readers do not inherit private recovery
rights. Read accounting is owner bookkeeping and does not mutate a Document.

`documentSourceClose` compares the current revision and permanently fences the
unaccepted source. The original remains discoverable after physical cleanup.
Generic progress, record, original retention and KV attachment APIs reject this
owner's format. Inspection and closure remain usable when active work is full.
The embedding host must serialize Catalog calls with collector cut acquisition,
provide an explicit native authority guard and share `Admission` across roles
and accounts. It reserves 8 MiB per active source against a default 64 MiB host
ceiling. Each metadata publication charges 64 KiB, covering at most 48 KiB of
index writes plus the 16 KiB WAL record bound; cumulative charges include prior
publications, pending writes and repeated reads/verification. Initial admission
charges 256 KiB for the descriptor and reservation/readiness/close publications;
the reserved close step remains available after work exhaustion. Provider quotas
separately bound failed unpublished allocations. Permanent account
reservations are not refunded by collection. These component operations enable
no installed Document domain, route or attachment. See the
[source contract](../../../contracts/DIRECT_TABLE_V1.md#protected-document-sources).

### Owned SOURCE capture staging

`DirectSourceCapture` owns private, destination-bound HTTP capture candidates.
The embedding host supplies original finite-exchange verification and current
source-disclosure requirements; Catalog independently checks destination Stream
APPEND, CONNECT and USAGE. `captureReserve` validates the exact published SOURCE
binding and reserves the original poll before creating bytes. `captureUpload`
reserves sequential 64 KiB chunks before writing and publishes readiness after
the immutable put. A ready retry verifies retained bytes rather than repairing
missing accepted content. `captureVerify` incrementally hashes complete ordered
coverage, including an explicit empty body, then reserves and seals its manifest.

`captureInspect`, private `captureRead` and `captureClose` use the original token.
Reads copy one chunk into caller-owned output and clear it on failure. Closure
fences late writes and releases private payload reachability while retaining the
original receipt. Generic record, token and progress operations reject this
owner. Capture chunks and manifests have disjoint collectible namespaces;
the Catalog storage graph retains pending reservations and ready inventories.

Each active operation reserves 8 MiB against a shared default 64 MiB admission
ceiling. Permanent account reservations and cumulative work charges remain
separate: 64 KiB metadata allowances cover bounded index updates and the unchanged
16 KiB WAL ceiling, with 384 KiB initially reserved for descriptor/manifest and
control publications. Inspection and closure do not require active-data admission.
Hosts serialize these component calls with Catalog publication and collection.
They install no capture mutation route or SOURCE activation by themselves.
See the [capture contract](../../../contracts/SOURCE_V1.md#owned-capture-representation).

### Transaction and query callers

`DirectTransactionReader` composes typed KV reads and owned Table readers over
`DirectTransactionSession`. It fixes one private revision at open, encodes typed
primary keys through the retained schema and returns independently owned rows.
Subsequent reads reuse that exact revision and recheck current authorization,
including metadata and terminal reads. Local disposal releases no transaction
pins; the original transaction decision and cleanup remain authoritative.

Opening a private read preserves the validated public Table recovery prefix.
Private workspace roots never enter that hint or the ordinary owner cache;
subsequent public work verifies the original public prefix and its successors.

`DirectTransactionSession` owns reusable caller sequencing, exact-request
checkpointing, savepoint preparation and bounded settlement above the signed
`DirectTransactionClient`. Its journal callback must retain original work before
dispatch. A verified completion survives a later checkpoint failure, and unresolved
requests block new statements. The database continues to own acquisition,
acceptance, decisions and cleanup. SQL commands and managed program continuations
reuse its neutral helpers with their existing service-owned persistence. The
[shared data client](../transit-data-client/README.md#shared-transactions) exposes
owned contexts and optional local journals; Station is a consumer above this API.

Prepared log verification shares completed segment byte and visibility checks
across overlapping retained views within one verification call. Each view still
checks its object, partition and accepted bounds. A 512-entry cache, charged to
the existing transaction memory budget, keys the exact descriptor, evidence and
visibility bitmap and also reuses completed declaration checks. A separate
512-entry cache avoids hashing the same immutable object key, size and digest
again after successful byte validation. An append-evidence cache retains owned,
fully validated records by exact content size and digest, avoiding repeated
decoding across retained cuts. It holds at most 512 entries within one-eighth
of the declared transaction memory budget; smaller budgets can disable it. Every cut still validates its target,
accepted frontier and entry binding. All caches evict to repeat verification;
none bounds durable cardinality. Temporary verification keys hash all owned
fields, including optional presence and union tags, without repeated JSON
serialization. Verified leaves need no additional traversal frames; misses
still complete the owning graph checks before entering the cache. Persisted
collection keys and work records retain their existing representation.
The same verification cache reuses fully checked retained-read subgraphs across
current and frozen transaction roots. Each enclosing cut is validated first;
the key includes the read owner, complete basis and effective child context,
including inherited archive and release-directory references. Only completed
subgraphs enter the cache, and a missing basis still rejects before a cache hit.
No entry survives the call
or replaces current authorization, and missing or corrupt bytes fail validation.
Graph index reads use the catalog's configured resident page budget within the
transaction allocator; zero/one-page eviction remains valid and repeats reads.

`DirectTransaction.Reference` binds a begin descriptor and mandatory purpose
through that token owner. Ordinary callers use `interactive`; protected purposes
can be admitted and changed only by their catalog composition owner.
Acceptance reserves one coordination partition and preserves it across lost
replies and retries. The paged selection remains a descriptor: this operation
does not acquire a common cut or execute a transaction. Its limits and current
execution boundary are specified in the token contract.

`Begin.execution` optionally freezes a native PID's current executable ownership.
Admission and the common decision verify it through the native publication fence;
ordinary database work uses null. `DirectTransactionClient.recover` lets a current
native recovery owner inspect or settle the original token with a replacement
credential. It can abort undecided work or finish an existing decision, and cannot
request a new commit. Read the [signed transaction contract](../../../contracts/DIRECT_TABLE_V1.md#signed-transaction-action)
for current rights, missing-token observations and the mandatory stored fields.

`DirectTableClient.Execution.init` creates an owned request prerequisite from the
native identity fields. It rejects conditions carrying an input claim; that claim
belongs to the original transaction condition. Invalid prerequisites use the
binding diagnostic `catalog.invalid_execution_condition`. A recorded mutation
attempt still takes precedence and preserves an unknown outcome.

`DirectTableBridge.Session` owns one immutable local intent. SQL `compile` and
typed `prepare` return saved work; `load` and `forget` are local operations.
Persist saved work before staging, and the complete returned reference before
admission. Inspect, execute and cancel that original reference after any uncertain
response. Destroying a handle does not cancel work or release durable pins.
The [catalog caller guide](../transit-station-bindings/docs/catalog.md) specifies
neutral values, the ABI/port and independent ownership of results.

`DirectTablePreparedDml` and `DirectTablePreparedDdl` bind typed templates against
current rights and exact interpretations. `DirectTableTyped` shares pure
`TableLowering` with Station's private application Table bindings.
`DirectAuthorizationSql` uses `AuthorizationLowering` to prepare reviewable native
policy changes; compilation publishes no policy. Namespace controls use the same
catalog owner and reject stale definitions.

`DirectCatalogInspection` returns bounded pages with at most eight entries.
Cursors bind connection, selection and directory position. Table data positions
are independently observed; the directory cursor is not a transaction snapshot.
`DirectCatalogRetention` explicitly acquires, inspects and releases exact retained
cuts, including accepted unflushed data and the original schema after DROP.

`DirectTableDiagnostic` keeps failed attempts distinct from observed outcomes.
A failure after dispatch preserves unknown outcome and the saved operation
identity even if final disclosure was denied. It never supplies permission to
replace work. [Metadata and recovery](docs/table-metadata.md) connects these
operations to their contracts.

## Checks

From the pinned development shell:

```sh
(cd packages/zig/transit-catalog && zig build test)
just test::direct-table-service
just test::catalog-growth
```

Component schedules exercise real catalog transitions with bounded caches.
The [proof ledger](../../../docs/history/qualification/README.md) separately records disk recovery,
public caller, installed language and deployment qualification.

`DirectTableReader.readRange` traverses an explicitly retained Table in full-key
collation order with bounded owned pages. Optional inclusive/exclusive bounds and
continuations retain the exact source and interval. Range reads leave sequential
scan coverage unchanged; callers explicitly release their pins. See the
[retained read contract](../../../contracts/DIRECT_TABLE_V1.md#retained-reads-and-binary-payloads)
for bounds, current authorization and historical-lease limits.

`DirectCatalogProjection` exposes bounded retained definition and locator
coverage through the shared catalog `projection` action. Definition pages use
current metadata visibility; per-row placement pages require SELECT. Both bind
the original private snapshot, return owned full-width host values and perform
no row decoding, segment scan or retention mutation. Directory coverage and payload
verification remain distinct. See [projection coverage](../../../contracts/DIRECT_TABLE_V1.md#retained-projection-coverage).

`HistoricalCatalog` supplies pure, borrowed historical-cut validation and query
fixtures. Its digest includes the complete supplied cut: schemas, interpretation
profiles, constraint and dependency descriptors, column origins, segments and
rows. `HistoricalTimeline.publishHeadConditional` accepts a caller-owned complete
successor sequence, verifies the retained prefix, and updates both the sequence
and its head. The caller must keep that sequence immutable and alive. This helper
performs no WAL publication, synchronization or durable retention; those remain
with `DirectCatalog` and the storage owner. Segment projection inspection reuses
one segment's scratch workspace independently of segment count.

Historical helper fetches keep a row cursor within each borrowed segment and
write at most the caller's row capacity. A failed fetch leaves the cursor
unchanged. Every fetch, including terminal observation, requires current grants;
filter evaluation reports `QueryTypeError` and `QueryConflict` rather than
silently excluding those cells. These borrowed fixtures do not establish disk
paging, a SQL historical selector or runtime policy integration.

`DirectHistory` is the durable selected-Table owner. Its signed
`historical_catalog` operations stage exact source selections, bind acquisition
to an original client token, acquire and verify pins, publish the complete cut,
and resume bounded abandonment or release. `DirectHistoryDirectory` stores
content-addressed paged name, namespace and definition directories. The storage
graph follows accepted acquisition roots and retained Table pins; a staged
selection alone does not retain rows. `DirectHistory.Selector` encodes the full
snapshot identity for SQL and callers without narrowing its identifiers.

Historical lookup, metadata pages and scans apply current permissions to the
original objects. Metadata calls read no segments and acquire no pins. Readers
borrow a published catalog's retention; closing a reader never releases that
catalog. An explicitly released snapshot refuses even while cleanup is pending.
Single-Table cuts, independent vectors and transferred common transaction cuts
retain their distinct consistency evidence. Common transfers preserve the acquired
namespaces and definitions, reserve original transaction pins during acquisition,
and publish independently owned copies. Transaction completion can precede copy
completion; its cleanup waits for publication or completed abandonment. See the [historical catalog contract](../../../contracts/HISTORICAL_CATALOG_V1.md)
for operation ownership, pagination, interruption and disclosure limits.

`DirectCatalogHistory` exposes these bounded actions through
`DirectTableBridge.Action.history` and the shared Catalog host. It copies results
into the caller's output arena, preserves full-width identities as decimal text,
and binds list continuations to the exact selector and namespace. Persist the
original acquisition key and intent before dispatch. Closing the host does not
abandon or release the catalog.

Browser declaration administration is a typed public interface in
`BrowserAdministration`: inspect a key, list an eight-entry page, conditionally
change a declaration, or prepare a publication against a live Table schema.
`BrowserDeclarations` owns provider, secret-reference, explicit native-reader
binding and generic `PublishedResource` declarations. The preparing operation
compiles the declared SELECT and records its actual source definition and output
schema; it neither publishes nor executes it. These operations do not invent
SQL declaration forms.

`BrowserRecordStore` uses public `DirectRecord` immutable bodies and
`DirectClientToken` conditional revisions. Retained identity/session cardinality
is independent of resident directories. A write carries an explicit mutation
identity and expected revision; lost replies require inspecting the original
record/history. Pending admission bookkeeping can be reconciled in bounded pages,
without dispatching an exchange. Expiry and disablement never delete accepted
history. Native owner quotas still apply. Private secret bytes stay outside these
records. Signing in confers no native privilege; bindings refer to an existing
reader's actual credential and reject the bootstrap owner/root role.

`DirectSchemaProjection` exposes metadata-only target preparation and bounded
forward reads over existing private pins or published historical catalogs.
`DirectTableReader.projectTo` owns the target schema and preserves the original
source evidence. CURRENT resolves once; accepted targets and ADD origins survive
later defaults and DROP. Cursors bind both interpretations and current SELECT
still governs every read. SQL and its prepared plans use these same operations.
The [projection contract](../../../contracts/HISTORICAL_CATALOG_V1.md#explicit-schema-projection)
defines supported mappings and refusal behavior.

## Versioned interpretations

`CatalogDefinition` and `DirectDefinition` publish immutable view, property-graph
and foreign-decoder interpretations through the same catalog and dependency
owner. `DirectCatalogDefinitions` projects bounded, owned metadata reads into
`Catalog.call(.definitions)` and Board's read API. Historical selection retains
metadata separately from Table pins; zero-source metadata catalogs are explicit.
The [interpretation contract](../../../contracts/CATALOG_DEFINITIONS_V1.md) owns
publication, identity, execution limits, current access and artifact verification.

## Transaction-owned immutable records

`DirectTransactionRecord.stage` registers guarded immutable result bytes against
an acquired read-write transaction before creating them. Exact retries preserve
the original reservation; commit refuses unfinished registration, and frozen
transactions cannot add or recreate bytes. The paged catalog inventory shares
the transaction workspace quota. `DirectStorageGraph` retains uncertain and
committed records and releases aborted payloads only after complete cleanup.
Ordinary saved records remain protected. See the [record ownership
contract](../../../contracts/DIRECT_TABLE_V1.md#durable-client-token-bindings).

`ManagedTableRecords` owns the existing finite-computation metadata codecs,
without importing the query executor. `ManagedInspection` and the signed
`managed_inspection` action resolve one published computation under a reader's
current grants and verify retained completion metadata through the original
transaction decision owner. Generic caller-token, record and transaction
ownership remain unchanged. See [DATAFLOW_V1](../../../contracts/DATAFLOW_V1.md#independent-reader-metadata-inspection)
for disclosure and work bounds.

## Connector declarations

`DirectSource` and `SourceDeclaration` publish dedicated CONNECTION/SOURCE
objects through the existing Catalog, name, operation and dependency owners.
`SourceAuthority` separates inspection, CONNECTION use and ownership. Source
creation freezes an explicitly supplied executor and an existing Stream's exact
seven-column capture binding. It reserves a stable destination writer but does
not affect ordinary append permissions or run HTTP.

`DirectSourceClient.Saved` preserves the complete original typed request.
`DirectSourceClient.apply` returns response data owned by the output arena.
Pure proposals, bounded live metadata pages, original recovery, retirement and
restricted DROP share the [direct contract](../../../contracts/DIRECT_TABLE_V1.md#connection-and-source-declarations).
The [SOURCE contract](../../../contracts/SOURCE_V1.md) owns bounds, current
capabilities and the future activation boundary.


## Canonical native state bindings

`NativeBindingSchema` validates canonical Table/KV layouts and prepares the
binding Table's intrinsic credential CHECK. `DirectTablePreparedDdl`,
`DirectTableTyped` and `DirectKVPreparedDdl` use the ordinary declaration owner;
`DirectCatalog.resolveNativeBinding` and the signed `native_binding` action
inspect its exact definition under current namespace/resource rights. The
catalog's paged index retains only the original resource/creation identity.
See the [binding contract](../../../contracts/BROWSER_V1.md#canonical-state-binding-declarations)
for schema, uniqueness, retirement and integration limits.

Creating a native binding requires namespace ownership as well as ordinary
database access and ownership of any registered target. A namespace CREATE grant
alone cannot reserve a canonical state identity.

`DirectSecret` adds the `transit.secret_references` KV binding. Its non-null ROW
has `name VARCHAR(255)`, `file VARCHAR(255)`, `content_sha256 BINARY`, and
`enabled BOOLEAN`, in that order. Names and file basenames use ASCII letters,
digits, dots, underscores and hyphens and begin with a letter or digit. The key
is the domain-separated SHA-256 name digest; the value also retains the full
name. The content commitment has exactly 32 bytes. These are references to
mounted bytes; the KV contains no credentials.

Reads require native KV READ and `use_secret` rights. Common transactions retain
the same KV read guard and recheck both rights before publishing their decision.
`DirectSecret.current` compares the exact immutable resource definition and KV
row revision, including disabled and absent observations. Its revision descriptor
does not grant access. The private loader must verify the declared SHA-256 over
the exact nonempty file bytes, bounded to 64 KiB; no trimming or substitution is
implicit. This metadata component still needs the administrative secret cutover,
executable helper dependencies and live HTTP loader integration described in the
[application contract](../../../contracts/APPLICATION_PROGRAM_V1.md).

`DirectQueueClient` also exposes installed `admit_effect` and derives exact
`EffectAdmission.Source` commitments with `Page.effectSource(index)`. Persist the
signed native admission and source before submission. Lost replies require the
original native `effect_admission` lookup, not inspection of the scheduling claim.
The service verifies the committed row independently; the client commitment grants
no rights. See [native effect admission](../../../contracts/TRANSIT_V1.md#committed-queue-effect-admission).

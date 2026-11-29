# Stream operation bindings v1

## Implemented boundary

[`transit-protocol.StreamQueue`](../packages/zig/transit-protocol/src/StreamQueue.zig)
defines neutral partition, append, receipt, read-coverage and consumer-offset
bindings. Its validators check shape, exact attribution and supplied guards.
They perform no I/O and establish no permission, catalog publication, payload
availability or durable acceptance. SQL declarations and named inspection use
the [shared Catalog lifecycle](../docs/handbook/reference/sql/streaming.md#stream-and-queue-declarations).
SQL also supports [PRODUCE and finite CONSUME](../docs/handbook/reference/sql/streaming.md#append-events-and-work),
explicitly assigned group consumption, bounded WAIT, authenticated
`COMMIT OFFSET` and [finite relational `STREAM_SLICE(...)` queries](../docs/handbook/reference/sql/streaming.md#query-a-finite-stream-slice)
using the same native owners.
SQL WAIT retains one original consume request and an open upper frontier;
payload and upper-offset predicates filter output after acceptance. See the
[SQL wait contract](SQL_SESSION_V1.md#stream-wait-attempts).

The signed [original-result action](DIRECT_TABLE_V1.md#original-workload-result-delivery)
reopens accepted append and finite consume results from frozen workload intents.
Saved page positions retain the original payload or authenticated read coverage.
Opening, paging and local cleanup neither produce another event nor advance a
group; explicit read release and offset settlement remain separate operations.

The reflected [data lifecycle schema](data-lifecycle-v1.schema.json) owns field
shapes; the [shared fixture](../packages/zig/transit-protocol/src/fixtures/stream-queue-v1.json)
uses full-width identities and deliberately different logical offsets and WAL
positions. The [typed catalog lifecycle](DIRECT_TABLE_V1.md#stream-and-queue-lifecycle)
now publishes Stream/Queue declarations with native authority and verified
partition initialization. Native
[transactional log work](DIRECT_TABLE_V1.md#transactional-stream-and-queue-work)
composes append and authenticated offset settlement with Table/KV state. Storage
provides immutable `LogDeclaration` records, fenced `LogInitialization`, a
bounded pinned `LogTail` cache and shared paged bitmap/sidecar codecs. Their stored
formats use the current shared definition under the coordinated cutover policy.

`StreamPartition` accepts schema-bound batches,
publishes paged producer and original-result indexes atomically with each
payload, and persists explicit group assignment generations. It also publishes
finite read pins, authenticates cumulative traversal coverage and atomically
settles group offsets with original receipts. These storage paths are exercised
across disk reopen, including lost accepted replies. It seals batches into the
shared `.tseg` format, retains pinned placements through collection and supports
bounded timestamp-filtered traversal. The signed
[`stream` service action](DIRECT_TABLE_V1.md#stream-payload-and-consumer-progress)
and shared `Catalog.callStream` compose append, finite reads, original-operation
inspection, assignment, offset settlement and release under current native
grants. Bounded waits select a finite read only after the requested offset
frontier is available; timeout accepts no read. Existing accepted reads always
retain their original cut. The local native maintenance executor composes bounded
sealing, archive/checkpoint, WAL trim, key compaction and opted-in expiry under
current authority. Accepted work targets survive restart; expiry separately
requires trusted time and consumer protection. Sparse physical payload rewriting
remains unfinished. See the
[stored acceptance contract](TRANSIT_STORAGE_V1.md#stream-partition-acceptance).

## Identity and append

`StreamQueueDeclaration.Declaration` binds the current definition, immutable
object interpretation, exact schema content, configuration and operation limits.
The schema owner resolves stable column IDs and validates their logical types,
physical codecs and collations. A content digest alone does not perform that
binding. Declarations use branch one.

Partition count is nonzero and remains fixed across definition successors.
Automatic routing requires a declared stable key column. It hashes the schema
owner's canonical collation-aware key bytes with SHA-256, interprets the first
eight digest bytes as a big-endian unsigned integer and takes modulo partition
count. Callers without a partition key select an ordinal explicitly. Neither
hash equality nor partition equality establishes complete key equality.

Retention has a nullable positive `max_age_ms`; null retains unlimited history.
Key compaction separately names a stable key column. An optional `timestamp_column`
names a non-null UTC timestamp column; its values are exact microseconds and may
be out of offset order. This is event time, not an authority clock for leases or
retention. Definition successors retain
object identity, advance exactly one revision and preserve kind, routing and key
selection, including the timestamp column. Schema evolution requires its owner's additional compatibility checks.
Changing those fixed properties requires a separately defined migration; the
validator refuses it rather than reinterpreting accepted operations.

Required nonzero limits bound append rows/bytes, claim rows, read rows/bytes,
active leases, waiters and timer work. Claim size cannot exceed active lease
capacity. These budgets do not cap durable collection cardinality. Deployment
admission separately meters aggregate memory and physical capacity and reserves
control capacity for settlement, revocation and recovery.

`Partition` binds the mandatory current definition, immutable data interpretation
and a zero-based logical partition ordinal. Its object has one catalog scope and
branch one. The owning declaration must additionally verify the ordinal against
its partition count and establish the interpretation's schema, codecs, collations,
hash algorithm, retention and policy references. A definition descriptor is not
proof of catalog membership. Renaming never changes an accepted binding.

`Append` freezes that target, original operation, `stream` or `queue` kind,
optional producer identity, nonzero row count and immutable payload commitment.
The operation and target share a catalog scope. The count describes durable
cardinality; it is not a resident array size. Runtime admission must enforce
independent byte/row/work quotas and verify the actual payload and schema.
One append targets one logical partition. Atomic cross-partition append requires
an executable common transaction owner.

Producer ID is a nonzero 16-byte value. Epoch and sequence are nonzero unsigned
64-bit values; sequence identifies a batch. The eventual owner must serialize
producer fencing, accept each sequence only once, reject conflicting payloads,
and preserve old-sequence rejection after receipt cleanup. Shape validation alone
cannot prove monotonic progression or deduplication.

`ProducerState` specifies the concrete progression rule. The first accepted
batch for an ID starts at sequence one. A producer ID is scoped to the stable
object/partition and its original principal; another principal cannot take it
over. In the same epoch, the next fresh batch is exactly the last accepted
sequence plus one. An older accepted sequence requires its exact retained
receipt, including original operation and payload. A higher epoch starts at
sequence one and fences lower epochs. Current authorization is required to
advance an epoch. Definition revisions preserve this stable producer scope;
the current schema/definition check remains an independent admission guard.

The persisted `discarded_through` floor only advances and never exceeds the
last accepted sequence. A sequence at or below it returns
`LogProducerReceiptExpired`; cleanup cannot readmit it as fresh work. Maximum
unsigned sequence is representable; further work in that epoch cannot advance
without an explicit greater epoch. The owner checks original-operation receipts
before current producer fencing so a previously accepted retry remains an
observation of its original result. State and receipt changes must share the
append decision. These pure progression checks do not publish that decision.

`AppendReceipt` attributes an accepted half-open logical range `[first, next)`
to the complete original append. The range length equals its row count without
wrapping, and the separately recorded WAL acceptance position is nonempty.
Neither a WAL LSN nor its partition ID is the logical offset or ordinal.
`requireAppend` compares every frozen field; retry cannot substitute a new
producer, payload, interpretation, operation or partition.

`DirectStreamMutation` binds append, assignment, finite-read acquisition,
release and offset settlement in the catalog's shared operation namespace.
Its immutable reservation contains the original operation, exact partition,
mutation kind and a domain-separated digest of every frozen request field.
Append includes its payload commitment; offset settlement includes the exact
authenticated cursor. A reserved identity conflicts with Table/catalog work
under that same principal and operation. Reservation alone is not acceptance
and does not create a read pin or append payloads. The service must check current
rights before reserving and retain the original storage outcome independently.

### Original-operation cancellation

`DirectStream.Request.cancel` carries the exact original mutation request, not
a fresh operation identity. Current rights for that mutation still apply. The
catalog reserves its canonical binding in the shared operation namespace, then
the partition serializes cancellation with admission. A reservation alone and
an absent receipt remain nonterminal observations.

If the original mutation already committed, cancellation returns its original
success receipt without releasing a read, changing progress or undoing an append.
Otherwise the partition commits `LogWorkload.Closure` in its existing receipt
directory. The closure binds the canonical request, a `cancelled` reason and the
closure's WAL position (`recorded`); that position is not mutation acceptance.
The closure advances neither logical offsets nor the data-change frontier.
Repeated cancellation, mutation, wait and original-operation lookup return that
same closure. Changing any bound request field conflicts. Direct storage
mutation methods also reject the closed identity rather than admitting it.

Closure uses control capacity and remains possible against a compatible altered
or retired declaration. A prepared transaction still blocks unrelated publication;
standalone cancellation cannot cancel a transaction participant or overwrite its
global reservation. Lost cancellation replies require lookup/recovery of the
same operation. Authorization is checked again before disclosing buffered
evidence. Failure to publish or observe closure is not proof of cancellation.
Stopping a local wait does not invoke this operation implicitly.

After a serialized mutation returns `LogProducerFenced` or
`LogProducerReceiptExpired`, its adapter records a terminal `refused` closure
before returning that outcome. Queue settlement adds the exact lease-fenced and
lease-expired refusals. Closure validation restricts each reason to its owning
operation kind. Producer sequence gaps, capacity, authorization, missing time,
storage failure and uncertain append results are not terminalized by this rule.
If recording refusal itself fails, the caller must recover the original
operation; the earlier local error cannot establish a durable terminal outcome.

The receipt's mandatory nullable `observed_ms` is the upper bound of the trusted
owner's UTC interval before private staging, rechecked under the publication guard. It is
separate from event timestamps and the physical WAL header. A configured clock
must be available with valid bounds and a nonregressing upper observation.
Age eligibility uses the later sample's lower bound, so uncertainty cannot
shorten retention. The upper clock floor and lower eligibility proof remain
distinct; ongoing appends cannot force expiry to compare a lower bound against
the most recent append's upper bound. An opted-in age policy requires a timed
append and refuses publication if staging has already consumed that policy's
age window. The accepted observation advances a persisted `LogClock` floor.
Once a partition has accepted trusted time, a fresh append cannot revert it to
an untimed profile. An unlimited partition without a clock may explicitly record
null; later policy changes cannot invent an observation time for that history.
Original outcomes and recovery remain available under current rights even if
the clock is subsequently unavailable or regresses.

## SQL assignment and progress descriptors

`CONSUME ... FROM name GROUP binary-or-parameter` accepts a `StreamHandle.Group`:
the 152-byte `SGH1` binary encoding of required `definition` and
`group: GroupProgress`. It preserves an existing native assignment's full target,
ID, generation, principal and exclusive checkpoint. The bound descriptor selects
one partition and starts at that checkpoint; `_offset` predicates filter output
without skipping earlier untraversed offsets. Catalog binding checks the current
interpretation, principal and partition. Native admission checks the actual
assignment and checkpoint. SQL does not create groups or infer membership from
names, connections or possession of a descriptor.

A grouped SQL completion carries `progress: StreamRead.Progress` in addition to
its original cursor. It authenticates the interval from the initial cursor to
completion, including LIMIT 0, filtered empty results and partial LIMITs.
`StreamHandle.Progress` carries required `definition`, original `receipt` and
that `progress`. `COMMIT OFFSET ON STREAM name RECEIPT binary-or-parameter`
freezes a new original settlement operation; the complete interval determines
`expected_next` and exclusive `next`. No bare offset is accepted. These descriptor
encodings are bounded to 357 bytes; missing/foreign definitions, invalid tags,
truncated or trailing bytes and mismatched read endpoints refuse. Encoding/decoding establishes
shape only. The native owner authenticates both cursor boundaries, verifies the
live read pin and current group/checkpoint, and records its original decision.

The byte layout is little-endian, with no padding or host-layout dependence.
Both encodings begin with four magic bytes (`SGH1` or `SPH1`) and the required
32-byte definition. The common target is six u64 fields (realm, resource, catalog,
branch, object, revision), a 32-byte interpretation digest and a u32 partition.
Three u64 fields follow: group ID, generation and principal. `SGH1` ends with the
u64 checkpoint.

`SPH1` continues with the u64 original read operation and starting offset, a
0/1 tag followed by an optional u64 requested upper bound, and a 0/1 tag followed
by optional two i64 timestamp bounds. Next are five u64 fields (cut's accepted
partition and next LSN, retained lower bound, next offset and source byte count)
and the 32-byte source hash. A 0/1 progress tag selects one exhausted cursor or
two interval cursors. Each cursor stores u64 traversed offset, u64 traversed row
count, a 0/1 completeness tag and its unchanged 32-byte MAC. Receipt validation
establishes the omitted repeated target, scope, principal, cut and read identity;
the accepted read position is the cut's next LSN plus one. Decoding reconstructs
those equal fields and validates the complete native receipt and progress.

Settlements may retain an earlier compatible interpretation, like native offset
work. Accepted retries recover their original receipt after later advancement or
reassignment. Recorded `group_fenced`, `offset_conflict`, `read_released` and
`cursor_unauthenticated` closures reject the exact original work without changing
progress. Unavailability, authorization loss and missing observations remain
distinct; they do not establish rejection. Closing a SQL result neither releases
the native pin nor commits progress. Assignment and explicit read release remain
native operations. Attached interactive transactions and automatic rebalancing
are outside this SQL profile.

## Finite read coverage

`Cut` records the partition interpretation, physical accepted frontier and
logical `[retained_from, next)` range. Its owner must separately establish a live
retention pin and complete reconstructible history. An offset below the retained
boundary produces `LogHistoryUnavailable`; an offset above the upper boundary
produces `LogOffsetBeyondCut`. Neither condition silently rebases a read.

`Coverage` describes a requested finite `[from, until)` interval within the cut,
its verified exclusive `through` frontier and returned row count. Completion
holds exactly when `through == until`. Returned rows cannot exceed traversed
logical offsets, but filters and compaction may make the row count smaller or
zero. An empty complete range is valid. Partial coverage is not completion,
and finite completion never claims that a live Stream has ended.

These types do not certify the truth of caller-supplied coverage. The reader
must verify storage continuity and compaction evidence, retain source identity
across batches and recheck current authorization before every disclosure,
including empty results, repeated batches and terminal metadata. The owning
[SQL result lifecycle](SQL_RESULTS_V1.md) remains responsible for result delivery.

`StreamRead.Request` freezes the original operation, exact target, optional
group assignment, explicit start, nullable end and nullable timestamp range.
`TimestampRange` uses a half-open `[from_us, until_us)` interval of signed UTC
microseconds. Equal endpoints select no rows; reversed endpoints reject. A
timestamp selection requires the declared timestamp column before admission.
A null end selects the
observed upper frontier once during acceptance. Group reads bind their assigned
principal; the runtime must also compare the current generation and checkpoint.
Reassignment fences cursor creation and page traversal, including reopening an
original read. Advancing the checkpoint within the same generation does not
invalidate that retained read. Original operation and accepted settlement lookup
remain available under current rights; they do not grant further row delivery.
`StreamRead.Receipt` retains that original request, exact cut, resolved end,
immutable source commitment and the next physical publication frontier. Retrying
after later appends cannot extend its cut. Its initial coverage starts at the
requested offset with zero rows, including a complete empty interval.

Filtering advances scanned coverage for each verified excluded offset, while
incrementing returned rows only for matches. A separate finite scan budget can
produce an empty, incomplete window with a continuation. It cannot silently scan
an unbounded history to fill a row limit. Sealed groups may be excluded using
their verified timestamp zone maps; overlapping groups still apply the exact
row predicate. No timestamp monotonicity or seek-to-next-event assumption is made.

A `StreamRead.Handle` contains the original read operation and exact source
commitment. The runtime must find its live durable pin before traversing it.
`StreamRead.Cursor` binds that handle, cumulative coverage and a 32-byte
authentication value issued by the read owner. Shape validation checks exact
source/range attribution; it does not authenticate the cursor. The runtime must
authenticate continuation and completed coverage independently of current
authorization, and must not sign caller-invented progress. Filters or delivery
limits cannot manufacture a complete cursor.

`StreamRead.Progress` carries either an `exhausted` cursor for the entire read,
or an `interval` with two issued cursors, `first` and `last`. Interval boundaries
must have the same read handle, cut and original range, with nondecreasing
scanned frontier and cumulative row count. Its complete coverage is
`[first.through, last.through)` and its row count is their cumulative difference.
Neither cursor changes its original completeness. An interval spanning the whole
exhausted read has the canonical `exhausted` representation. Empty intervals are
valid. The owner authenticates both supplied interval boundaries and checks the
original live pin, current group generation and expected checkpoint. Shape
validation and subtraction alone cannot establish traversal.

Offset requests and stored transaction actions retain this exact progress proof.
A partial endpoint by itself cannot settle a prefix. Original accepted settlement
lookup compares the complete saved proof before fresh pin/authentication checks,
so release or authority-key rotation cannot erase an accepted outcome. Current
rights still govern lookup and disclosure.

`StreamRead.Release` is a separate original operation by the read's principal,
with its exact handle and original read target. Release changes retention ownership,
not group progress, and does not cancel accepted mutations. Its original receipt
survives pin closure. The storage `StreamPartition` implements these transitions
with `LogRead` bases and authenticated coverage; these neutral types alone do
not enable installed read/settlement APIs.

Relational `SELECT ... FROM STREAM_SLICE(...)` queries acquire a query-owned
positional `StreamRead` pin (`group = null`) and record its durable client-token
recovery slot before dispatching `.consume`. Each source appends four read-only
system columns (`_partition`, `_offset`, `_timestamp`, `_tombstone`) after the
declared user columns; `SELECT *` expands only user columns, and tombstone
records are excluded unless `_tombstone` is referenced in the query. Closing or
exhausting the SQL result cursor releases the pin; if a crashed or interrupted
open left the pin receipt uncertain, recovery cancels the original consume
identity before releasing any accepted pin. `STREAM_SLICE` never mutates
consumer-group progress and is rejected on `QUEUE` objects and inside attached
interactive transactions.

Release and offset settlement preserve their accepted read's interpretation
through later declaration revisions or DROP. Their publication records the
current catalog declaration and checks current native rights; the request's
historical target must match the retained pin. A retired declaration admits
closure and settlement only. It cannot acquire another read, append new data,
or be replaced with a live declaration in that partition. Original receipt
inspection remains available under the operation's current privilege.

## Consumer settlement

The initial local assignment protocol is explicit administrative work. An object
owner assigns one principal to one group/partition; no connection establishes
membership and no background rebalance infers it. `GroupAssignment` freezes its
original operation, verified observed cut, nullable expected `GroupProgress`,
new group identity/generation/principal and exclusive next offset. Initial
assignment uses generation one and an explicitly chosen checkpoint within that
cut, including either boundary. Reassignment requires the exact earlier progress,
increments generation by one and preserves the checkpoint. Generation overflow,
concurrent progress and checkpoints outside retained history refuse publication.
Reassignment cannot silently skip expired data. Retiring or resetting a group
requires a separate closure contract and is not an implied assignment action.

`GroupProgress` retains target, group and committed next offset. Definition
changes preserve the stable object/partition/group identity; a subsequent operation
explicitly binds the new definition while retaining its expected progress.
`GroupAssignmentReceipt` retains the complete original assignment and its later
acceptance frontier in the same partition. Original receipt lookup precedes
fresh validation. The assigned principal separately needs current read/acquire
rights to consume and settlement rights to commit; assignment grants none.

`Group` binds a nonzero object-scoped group identity, assignment generation and
claimant principal. `OffsetCommit` freezes an original operation, that group,
complete consumed coverage, the expected checkpoint and its successor. The
checkpoint is always the exclusive next offset. Coverage starts at the expected
checkpoint and ends at the proposed successor; no skipped interval is implied
by a filtered result. Equal checkpoints permit an empty completed observation.

`requireCurrent` checks the exact supplied group assignment and expected next
offset. A changed generation/principal yields `LogGroupFenced`; an independently
advanced checkpoint yields `LogOffsetConflict`. An owner must obtain both from
the selected target under the same current-policy/publication guard and verify
its own issued coverage. Reading never implicitly commits this checkpoint.
Lost-response recovery first looks up the original accepted operation; it must
not run fresh-publication validation against a later checkpoint and relabel
the accepted result as rejected.

`GroupProgress.advance` verifies stable target identity, group fencing and the
expected checkpoint. `OffsetReceipt` binds the full original commit and a later
acceptance frontier in that physical partition. Receipt recovery compares the
original request independently of later group progress or reassignment, under
current disclosure rights. These pure types still require the runtime owner to
verify issued coverage and durably publish progress and its receipt together.

## Storage and transaction obligations

Executable owners must durably retain accepted payloads and original outcomes,
publish dependencies before referencing them, and preserve retained read and
consumer bases across flush, archive, compaction and restart. Retention is
unlimited by default. Capacity pressure can refuse admission, never expire
accepted records or forget producer floors. Required missing history blocks
recovery.

The storage owner's explicit age-based expiry processes at most one sealed
prefix batch per call. Trusted append observations establish age; event-time
columns do not. The slowest consumer checkpoint protects unread offsets through
a paged minimum index. Existing finite read pins retain their original cut after
logical expiry, while new reads below the retained boundary report a gap.
Original outcomes and producer fences outlive payload eligibility. Physical
collection requires separate closure of every retained dependency. These
component operations are not yet composed into the public payload service.

Declared key compaction uses the full collation-normalized key to find the
latest offset at a frozen cut. A resumable two-pass operation builds a private
key directory and visibility bitmap, processing at most 64 rows per step.
Publication hides superseded values only below both the sealed frontier and
protected consumer checkpoints; tombstones remain until explicit age expiry.
A newly assigned lagging consumer blocks publication. Existing read pins retain
their original visibility, while new reads authenticate the published bitmap
and count hidden offsets as verified scanned coverage. Original append outcomes
remain unchanged. This logical compaction does not rewrite sparse payload
segments; physical cleanup still requires the retained dependency graph.

Native Stream append and offset settlement use retained preparation,
conflict/policy guards, one original decision, common-decision visibility and
bounded cleanup under [the transaction contract](DATA_LIFECYCLE_V1.md#transaction-bindings-and-evidence).
Offset work retains and authenticates the original owner-issued cursor. A
caller-supplied coverage descriptor alone cannot settle a consumer group.

The [current-v1 policy](../docs/handbook/reference/versioning.md) applies to every
future persistent or executable binding. Decoding a missing or foreign definition
never substitutes the current value. Definition changes require a coordinated
consumer/fixture cutover before incompatible work executes.

## Publishing a retained row

A signed direct Stream caller can issue `publish_read` for its own live,
positional, single-row pin and a nonzero 32-byte purpose. The service returns
the initial cursor, purpose and a domain-separated authenticator. A group read,
timestamp filter or wider selection cannot be published this way.

Another principal with current Stream read permission can present this complete
reference to `published_page` and set a response byte budget. The service
authenticates the reference, checks the original pin and returns at most one row
from its original cut. It rechecks permission before disclosure. Releasing the
original pin closes every outstanding reference. Publishing and reading these
references allocate no additional durable pin. The owner retains exclusive
control of progress and release.

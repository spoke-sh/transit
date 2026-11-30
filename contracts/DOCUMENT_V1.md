# Direct Document Contract v1

This contract defines the shared wire, storage, and catalog vocabulary for
direct `DOCUMENT` resources in [`transit-protocol`](../packages/zig/transit-protocol/README.md)
(`DocumentDeclaration`, `DocumentOperation`, and `DocumentRead`) and
[`transit-storage`](../packages/zig/transit-storage/README.md). Every structure
requires the current `Growth.current_definition` value and rejects missing or
foreign definition markers before execution.

The reflected [data lifecycle schema](data-lifecycle-v1.schema.json) owns exact
field shapes; the [shared fixture](../packages/zig/transit-protocol/src/fixtures/document-v1.json)
exercises full-width 64-bit and 128-bit identities, causal CRDT and versioned
lineage, finite merge-window checkpoints, and pinned read cursors. The installed service admits edits through the signed direct Catalog. A common
transaction can compose Document changes with Table mutations, Stream appends
and Queue settlement. [Signed Document operations](DIRECT_TABLE_V1.md#document-partition-data)

## Declarations, profiles, and routing

`DocumentDeclaration.Declaration` binds the current definition, an immutable
`DataLifecycle.Definition` (`interpretation`) on branch one, an exact `schema`
content attribution (`DataLifecycle.Content`), `Configuration`, and `Limits`.

`Configuration` binds `Partitioning` (`count`, optional `key_column`,
`hash == .sha256_64`), a merge `Profile` (`causal_crdt` or `versioned`),
`Shredding`, and `Retention`:

- `causal_crdt`: conflict-free causal document trees and collaborative text
  using observed-remove multivalue registers, RGA sequences, and `SpanText`
  spans anchored by replica lineage.
- `versioned`: deterministic three-way structural tree merges (`VersionedMerge`)
  that preserve conflicting leaf or node-kind assignments as explicit `conflict`
  cells until resolved by a successor revision.

`Shredding` configures automatic subcolumn shredding in `.tseg` storage segments:

- `frequent_path_threshold` (`1..=4096`): minimum occurrences within a segment
  before an undeclared path is promoted to a typed subcolumn.
- `max_shredded_columns` (`1..=256`): maximum shredded path subcolumns per
  `.tseg` segment before remaining paths stay in the succinct balanced-parentheses
  (`SuccinctTree`) residual stream.
- `default_collation` (`utf8_binary`, `ascii_ci`, `ebcdic_cp037`): default text
  collation ($\kappa$) governing shredded string zone maps and key comparisons.

`Retention` has nullable positive `max_age_ms` and `merge_window_revisions`
bounds; `null` retains unlimited history. Zero values reject with
`InvalidDocumentRetention`. `Limits` requires non-zero budgets for
`change_bytes`, `operations_per_change`, `path_depth`, `read_steps`,
`read_bytes`, and `unresolved_conflicts`.

SQL can publish a named tree collection with an explicit keyless schema and
`WITH (profile = 'causal_crdt', merge_window_revisions = 4)`. The optional
window counts revisions. A positive count opts in and `NULL` removes the
window. The signed declaration binds the collection, namespace, schema and
policy to the original SQL token. `SHOW DOCUMENTS` pages those declarations.
`DESCRIBE DOCUMENT` reports the selected definition and checks current
inspection rights again before disclosing buffered rows. A captured transaction
resolves the collection name at its catalog cut and checks the current grant.


`Declaration.requireSuccessor` verifies that a definition successor retains the
same `Object`, advances `revision` by one, and preserves `partitioning`,
`configuration.profile`, and `configuration.shredding.default_collation`.
`Partitioning.select` hashes canonical collation-aware key bytes with SHA-256,
interprets the first eight digest bytes as a big-endian `u64`, and takes modulo
`count`.

## Target identity, lineage, and mutation receipts

`DocumentOperation.Partition` binds the current definition, an `interpretation`
on branch one, and a zero-based `partition` ordinal. `Target` combines
`Partition` with a non-zero 16-byte logical `document` identity.

`Lineage` records the causal or versioned ancestry of a document mutation:

- `profile` (`causal_crdt` or `versioned`) and non-zero `merge_epoch`.
- `base_revision` (`0` only for initial document creation; positive for updates)
  and optional `parent_revision` (permitted only for `versioned` three-way
  merges when `base_revision > 0`, `parent_revision > 0`, and
  `parent_revision != base_revision`).
- `replica` (`Replica`): required for `causal_crdt` and optional for
  `versioned`; binds non-zero 16-byte `id`, `epoch == merge_epoch`, `sequence`,
  and `preceding_sequence` (`preceding_sequence + 1 == sequence`).
- `raw_span` (`RawSpan`): optional `(part_id, byte_start, byte_end)` provenance
  anchor into an immutable raw envelope attachment.

`Mutation` binds `target`, `operation` (`DataLifecycle.Operation`), `lineage`, a
non-zero `operations` count, and a `payload` (`DataLifecycle.Content`).
`MutationReceipt` binds the accepted `mutation`, a strictly advancing
`accepted_revision`, resulting `state` (`DataLifecycle.Content`),
`unresolved_conflicts` count, and the durable `accepted` (`DataLifecycle.Position`).
`requireMutation` rejects conflicting retries with `DocumentMutationConflict`.

`ReplicaState` tracks per-replica deduplication and epoch fencing for a specific
`(target, principal, replica.id)`:

- `check` returns `.retry` when a candidate's sequence is within
  `(discarded_through, replica.sequence]`; `.apply` when
  `sequence == replica.sequence + 1` in the same epoch; and `.advance_epoch`
  when `epoch > replica.epoch` starting at `sequence == 1`.
- Older sequences at or below `discarded_through` reject with
  `DocumentReplicaReceiptExpired`; sequence gaps reject with
  `DocumentReplicaSequenceGap`; lower epochs reject with
  `DocumentReplicaFenced`; and mismatched principals or replica IDs reject with
  `DocumentReplicaConflict`.

## Cuts, finite merge-window checkpoints, and retained reads

`Cut` fixes `target`, `merge_epoch`, `retained_from`, `accepted_revision`
(`1 <= retained_from <= accepted_revision`), `state` (`DataLifecycle.Content`),
and `accepted` (`DataLifecycle.Position`). `Cut.requireRevision` rejects
revisions below `retained_from` with `DocumentHistoryUnavailable` and revisions
above `accepted_revision` with `DocumentRevisionBeyondCut`.

`Checkpoint` advances a document's merge epoch (`next_epoch == previous_epoch + 1`)
and establishes a validated `retained_from <= checkpoint_revision` with
a `checkpoint` content digest. `CheckpointReceipt` binds `checkpoint` and the
resulting `cut`.

For ordered logical trees, a signed `checkpoint_preview` binds the exact live
cut and current target. The owner returns canonical checkpoint bytes that retain
the immutable ordered index. Publication rederives those bytes under the
current checkpoint privilege before advancing the epoch. Revision pins that
straddle this change retain the state digest and epoch each observed, including
when both pins select the same revision. A later ordered edit uses the new
epoch.

A causal checkpoint walks the immutable record directory twice. It assigns a
positive rank to every stored assignment in its original dot order, then rewrites
object, field, active-assignment and value references into the new epoch. A
checkpoint dot carries the all-zero replica, its rank as sequence and ordinal
zero. Actual change headers require a nonzero replica. Applications can observe
and resolve these checkpoint dots. The same replica may restart at sequence one
in the new epoch. The owner preserves conflicts, nested values and their order.
The original operation directory still resolves accepted changes under their
original identities. The scan must fit the declared read-step allowance and
the index-work and object-tier budgets. Preparation can stage immutable
candidate objects. The fenced checkpoint record publishes the selected state.

`DocumentRead.Request` opens a bounded revision-range pin (`from_revision`,
optional `through_revision`, optional exact head position `expected`, `max_steps`,
`max_bytes`) under a
`DataLifecycle.Operation`. `Receipt` binds the original `request`, the pinned
`cut`, resolved `through_revision`, `source` (`DataLifecycle.Content`), and
`accepted` (`DataLifecycle.Position`). `Cursor` binds `read` (`Handle`),
cumulative `Coverage` (`cut`, `from_revision`, `through_revision`,
`next_revision`, `steps`, `bytes`, `complete`), and a non-zero 32-byte
`authentication` tag (`HMAC-SHA256` in storage). `Release` and `ReleaseReceipt`
record explicit pin release by the owning principal using a distinct operation.
A read with an expected position can acquire only that head. An accepted retry
returns its original receipt after a later edit or checkpoint. A new acquisition
against the superseded head rejects, including an attempt to supply a different
frontier through executor delegation.

The direct storage owner enforces `max_steps` and `max_bytes` cumulatively across
the pinned range. It refuses the next revision with `DocumentReadLimitExceeded`
before allocating its state if either budget would be exceeded; a delivered
prefix is not complete coverage. State bytes returned by a successful fetch
belong to the caller and survive subsequent fetches. The current implementation
loads one whole revision within these budgets; it does not page within a revision.

Cursor creation requires the exact recorded read receipt. Release must name the
same logical target as the retained source, as well as its owning principal.
Every fetch checks current authorization before reading and before disclosure,
including repeated cursors and empty terminal observations.

## Retained partition membership

A revision read can select a retained collection handle. The authenticated
principal supplies the collection's partition, document ID and exact enumerated
revision as both endpoints of the read. The owner resolves the ID in the pinned
head directory. It binds the child read to the recorded state digest and merge
epoch, including across later replacement or checkpoint of the same revision.
A missing member, tombstone, changed revision or released collection refuses a
new acquisition. Once accepted, the child has its own release and recovery
identity and remains readable after the parent is released under current grants.

`DocumentRead.Collection` defines a storage-component read of one exact logical
head directory. Its `Cut` binds the declaration/partition target, observed WAL
position, `changed_next_lsn`, and nullable head-directory digest. The data frontier
is the next LSN after the last head change, initially 1; read pins, receipt aliases
and archival/recovery maintenance do not advance it. A null directory denotes an
accepted empty partition. Missing directory storage is an error. Independent
partition cuts form a vector; they do not establish an atomic collection snapshot
or serializable isolation. The separate
[`Transaction.DocumentGuard`](DATA_LIFECYCLE_V1.md#transaction-bindings-and-evidence)
uses this whole-partition basis for conservative conflict comparison; observing
that guard does not retain the directory or enlist a transaction participant.

`Request` binds the owning operation, cumulative `max_steps`/`max_bytes`, and
per-fetch `page_heads` (1–16) and `page_bytes` (positive, no larger than
`max_bytes`). Cumulative limits must fit the declaration's read limits. `Receipt`
binds the original request, cut, immutable source and pin acceptance position,
exactly one WAL record after the observation. Exact retries recover this receipt;
changed request budgets or targets conflict. Retrying acquisition after release
does not reactivate the pin. These pins have no implicit expiry.

`Cursor` authenticates the retained handle and cumulative coverage: exclusive
`after` document ID, returned `heads`, consumed `steps`/`bytes`, and `complete`.
Each `Page` owns an inline array of at most 16 nullable heads, a count and a
successor cursor. Entries before `count` are present and strictly ordered by the
16-byte document ID; all remaining entries are null. Each head is either `live`
(exact revision cut and unresolved-conflict count) or `deleted` (a
`Tombstone`, excluding private operation identity). Deleted IDs count toward
coverage and byte/work budgets. A page does not materialize logical values. Prior pages survive scratch resets and later fetches.

A scan charges one step plus every visited directory page, including cache hits
and bounded lookahead. Bytes count canonical encoded head values, excluding
fixed cursor/source overhead. These are logical work budgets, not physical I/O
measurements. A page stops at its row/byte budget; cumulative exhaustion or a
single head exceeding the page byte budget yields `DocumentReadLimitExceeded`.
A failed fetch discloses no partial page and establishes no completion. Repeating
the input cursor repeats the same traversal. Only directory exhaustion establishes
`complete`; repeating a terminal cursor returns an empty, complete page.

The host supplies a trusted current principal separately from the cursor. It must
match the pin owner. Every fetch validates authentication and the live collection
pin and checks current scoped read authority before reading and after buffering,
including empty and repeated terminal pages. `Release` uses a distinct operation
of that principal and the exact original target. Lost acquisition/release replies
require recovery of the original operation, never another logical read. A changed
signing key invalidates old cursors; a currently authorized owner can obtain a new
cursor from the original receipt without changing its retained basis.

Collection pins retain their immutable directory and its referenced revision
states, logical indexes and segments through the shared storage graph. Release
removes this dependency, but other accepted history, checkpoints or pins can
still retain the same objects. Missing/corrupt sources or pages fail closed.
Absence means no allocated ID at this cut; deletion is an explicit tombstone. Catalog
DROP, staged-candidate ownership, operation discovery and Document transaction
preparation are separate contracts not enabled by enumeration.

## Logical deletion and retained lifetimes

`Delete` binds the original scoped operation and an exact live `expected` cut.
`DeleteReceipt` binds that request, the immediately succeeding `deleted_revision`,
and a strictly later acceptance position in the same physical WAL partition.
Revision exhaustion refuses before acceptance. A deletion receipt is distinct
from a value revision: there is no synthetic empty tree, null value, or revision
payload for the tombstone. Query-visible `Tombstone` metadata contains only
`previous`, `deleted_revision` and `accepted`; it does not expose the deleting
principal or operation. The full retry receipt remains in the operation owner.
Validating either shape does not prove acceptance.

The storage component's `DocumentPartition.delete` compares the complete current
live cut, stages bounded immutable evidence and directory pages, and publishes
one fenced `row_delta` WAL record. It advances the logical-head frontier and
replaces the head with a permanent tombstone. A stale head conflicts; an unknown
ID returns `DocumentNotFound`. A different operation against a deleted ID returns
`DocumentDeleted`. The original operation recovers its exact receipt, including
after a lost acknowledgement, replay, archival and checkpoint-based reopen.
Changed requests cannot reuse that operation. Permission denial or a failed
publication does not establish deletion; uncertain append outcomes require
recovery before another operation. The host serializes calls and supplies current
scoped mutation authority through `PublicationGuard`.

`observeHead(target, guard)` returns an owned current `live` or `deleted` head,
or null for an absent ID, checking current authority before and after lookup.
It does not acquire retention or a common snapshot. Newly submitted mutations,
checkpoints and revision-read acquisitions cannot reuse a deleted ID. Exact
retries of already accepted operations still recover their original outcomes;
their receipts never recreate a live head. Creating another logical document
requires a different ID.

Deletion does not expire revisions, release pins, retire the catalog declaration
or authorize physical cleanup. Already retained revision and collection reads
continue under their original bases and current permissions. A collection pinned
before deletion retains its live head; one pinned afterward enumerates the
tombstone. The retained graph follows both variants to the predecessor's state,
including logical indexes and `.tseg` dependencies. Retention remains unlimited
unless its owning policy explicitly permits expiry. Tombstone removal and ID
reuse are not supported.

Revision and collection pins have distinct persisted kinds. A receipt of one
kind cannot release or read the other. Release, current permission and cursor
authentication are independent checks. The host owns the private persistent
signing key and must supply it before activation after bounded recovery. Rotation
invalidates old cursors, but the authorized owner can issue a new cursor from
the same live receipt without acquiring a replacement pin. Neither elapsed time,
process exit nor key loss releases pins. The installed service persists the partition cursor key. Original-operation
inspection and explicit pin release use the signed data route.

## Protected source staging

The catalog ABI and native port both accept `documents.prepare_source`. The
caller supplies the account and token, target and original operation number,
expected cut for a replacement, exact source length and digest, parser format
and limits, and storage and work budgets. The shared client derives the grammar
descriptor and attachment fingerprint locally. Save the returned descriptor and
attachment before reservation. Use the descriptor for `source.reserve` and the
attachment for `source.attach` or `source.attached` after replacement.

The signed [protected source owner](DIRECT_TABLE_V1.md#protected-document-sources)
retains one exact input part under an original Catalog operation. Staging and
whole-source digest verification do not execute a Document mutation, validate
the intended profile, acquire a retained revision pin or check that the expected
base is still current. The later acceptance owner must perform those checks.

The source descriptor binds the expected cut and target without changing them
on recovery. A future attachment must reserve the exact native operation before
execution and resolve lost replies through that identity. Accepted roots must
own all live parts before staging ownership ends. Unknown or denied native
observations cannot authorize abandonment. Attachment is not admitted by this
source profile; existing complete-record KV attachment does not supply it.

## Integrated causal map-tree storage slice

The signed Document service calls `DocumentPartition.applyCausal` to evaluate
the canonical change below, seals `DocumentIndex` records in `.tseg`, and submits the derived
root and conflict count through the partition's single fenced WAL append. The
opaque `applyMutation` receipt-owner seam cannot introduce or replace a logical
root. A logical checkpoint verifies the prior head, merge epoch and retained state.

### Canonical input

`LogicalChange` owns the allocation-free encoder and borrowed decoder. A frame
contains the following fields in order; integers are unsigned little endian
unless stated otherwise. Native struct padding is never serialized.

| Field | Width / representation |
| --- | --- |
| Magic | Eight bytes `DCHANGE1` |
| Definition | Mandatory current shared definition, 32 bytes |
| Logical document | 16-byte identity, not all zero; distinct from the catalog object |
| Merge epoch | `u64`, positive |
| Replica | 16-byte identity, not all zero |
| Sequence / predecessor | Two `u64`; sequence positive, predecessor exactly sequence minus one |
| Operation count | Positive `u16`, exactly the number of encoded operations |
| Each operation | Object dot, field or sequence selection, `u16` observed count and dots, value tag and optional value body |

A dot is **26 bytes**: replica bytes, big-endian `u64` sequence, big-endian `u16`
zero-based operation ordinal. The all-zero dot selects the root map or initial
sequence anchor. An ordinary dot has nonzero replica and sequence. Checkpoint
dots use a zero replica, positive rank and zero ordinal. Observed dots must be strictly ordered
by these complete bytes, without duplicates. Operations may reference existing
assignments or earlier operations in the same change; missing dependencies refuse
the whole candidate. Dependency evidence survives removal and map replacement.

Tags are `null_value=0`, `boolean=1`, `signed=2`, `unsigned=3`, `float=4`,
`string=5`, `binary=6`, `map=7`, `list=8`, `text=9`, and remove `255`. Remove has no body; every other
tag has a `u32` byte length followed by that many bytes. Null and container bodies are
empty; boolean is one byte, zero or one; signed/unsigned numbers are eight-byte
little-endian integers; float is a finite IEEE-754 binary64 bit pattern in little
endian. Strings must be UTF-8. Unknown tags, invalid lengths, noncanonical observed
sets, foreign definitions, truncated input and trailing bytes refuse. No decoder
substitutes the current definition for a missing field.

A nonzero little-endian `u32` length selects a field by its following UTF-8
bytes. A zero length selects a sequence operation on the object dot. The next
byte chooses one of the following forms.

| Tag | Selection and value |
| --- | --- |
| 0, insert | Anchor dot and little-endian `u32` byte offset. The root anchor uses offset zero. List insertions create an element with its own register. Text insertions require a nonempty UTF-8 string. Both require an empty observed set. |
| 1, set | Stable list element dot. The assigned value replaces its observed alternatives. Other alternatives survive. |
| 2, erase | Original insertion dot and little-endian `u32` half-open start and end. Lists use the interval [0, 1). Text endpoints must be UTF-8 scalar boundaries within that insertion. The observed set is empty and the value tag is 255. |

A relative causal field or sequence cursor accepts a signed list position and
the exact map assignment visible there. The position must belong to the same
live single-revision receipt. The owner verifies that assignment before signing
the relative cursor. Each continuation authenticates the map identity and its
field path and charges the inherited byte and traversal counters. A relative
path cannot reopen an unlinked map by naming its dot.

Inserts at the same anchor are visited in descending order of birth epoch,
replica sequence, replica ID and operation ordinal. Checkpoint translation
preserves that ordering. Erasing original content preserves concurrent children
and their original anchors. The owner rejects references to a different list
or text object before publishing any part of the change.

The frame's document, epoch, replica, sequence, predecessor and operation count
must exactly match the outer `Mutation`. The outer current interpretation,
`causal_crdt` profile and payload length/digest are also checked. This slice rejects
raw provenance and merge-parent requests; profile parsers, raw-part bindings,
versioned merges require their own integration.

### Evaluation and identity

Fields use exact UTF-8 names; string payloads retain their declared logical kind
and bytes. This path does not perform collation-dependent comparison or pruning.
Field hashes are addresses: existing complete field-name chunks must compare
equal before the evaluator uses the register. Replacing a map assigns a new dot,
so its old descendants stay detached. Remove clears only observed assignments;
unobserved concurrent assignments survive, ordered by complete dot bytes. An
explicit null differs from a missing register. Path traversal through a scalar
reports `type_error`; an unresolved register reports `conflict`. The stored
conflict count is the number of extra active alternatives across retained
registers, including detached objects; it is not a visible-tree field count.

Client-operation recovery and causal-change identity are separate. The paged
history maps `(replica, sequence)` within one logical document/epoch to the first
operation and canonical payload digest. Reusing that identity with different
payload or lineage refuses. An exact duplicate under another operation appends
only the new operation's receipt: its revision and state remain the first accepted
ones, while its `accepted` position records this new receipt's WAL decision. It
does not advance the document head, replica frontier or revision directory.
Replaying either operation returns its own original receipt.

### Persistent representation and budgets

`DLOG0001` state objects contain the mandatory shared definition, exact target,
epoch, derived conflict count, mandatory `layout` (`causal_map` or `ordered`),
`nodes`, `parts` and a validated `DocumentIndex.Root`. Causal roots require zero
node/part counts; ordered roots require a nonzero node count. Missing fields or
an earlier shared definition refuse; readers do not infer a layout. The binary
prefix includes the shared definition before the canonical JSON descriptor.
State descriptors are at most 4,096 bytes. Format dispatch verifies those bounded
bytes against their accepted digest before deciding whether they own child roots;
a corrupt marker cannot turn a logical root into an opaque collector leaf.
`readNextRevision` returns this descriptor for a logical revision, not a materialized
tree; use pinned path pages to consume values. The root binds immutable ordered-key
and record-location directories. Record locations identify shared `.tseg`
key/value rows, validated against the declared object/definition and epoch.

Assignment records retain parent object dot, field hash, logical kind, value
length and depth. Field metadata stores active count and complete-name length.
Record keys are at most 64 bytes; the ordered index has no key-continuation
directories in this layout. Names and values occupy **240-byte chunks**; active dots occupy separate indexed
records. Active vectors compact on update, so removing a field repeatedly does
not make evaluation scan its entire tombstone history. Logical collection size
and retained revision history do not determine resident array sizes. This is an
explicit causal record tree, **not** the final BP topology, adaptive subcolumn or
span-edit representation.

The default partition workspace reserves 512 pending records, a 256 KiB segment
buffer, 2 MiB segment scratch and eight logical-index cache pages. The existing
`DocumentIndex.Store.Options` supplies explicit deployment overrides and validates
its bounds; exceeding a candidate/segment/scratch/index-work budget refuses before
WAL acceptance. One owner serializes one active candidate. Declaration limits bound
change bytes, operations, depth and extra conflict alternatives. `read_steps` also
bounds logical-index operations during this initial evaluator slice. Values may
span many records, but a single change still fits the admitted request and private
candidate budgets. This does not claim arbitrary-size streaming ingestion or zero
heap allocations for the complete storage path.

`DirectStorageGraph` follows logical state descriptors into both directories and
all referenced `.tseg` segments. Sealed candidates have no acceptance authority;
unreferenced segments remain collectible. A causal checkpoint retains the new
logical root and every older state still reachable from a pin or retained history. Retention does not
expire data to accommodate capacity pressure.

### Pinned path pages

`causalCursor` requires an exact recorded read receipt with one selected revision.
The cursor binds its retained handle, revision, full path digest, alternative,
byte offset, cumulative steps/bytes and completion through a separate HMAC domain
and the owner's nonzero persistent signing key. A path contains nonempty UTF-8
components within declared depth and cumulative change-byte limits.

`readCausalPage` returns an inline-owned page of at most 240 value bytes, the
five-state path status, selected assignment/kind, complete value length and byte
offset. Conflict alternatives are traversed in full-dot order. A byte page may
split a UTF-8 scalar; it does not assert a complete string. Map/null/empty values
still return an explicit terminal page. Only the authenticated completion flag
establishes exhaustion; budget refusal never means completion. Logical-index
steps and disclosed value bytes accumulate across calls. Descriptor and directory
lookup add bounded per-page overhead. Every call checks the live pin and current
authority before reading and again before disclosure, including missing and
terminal results. Successful pages retain no pointer into scratch or caches.

These storage-component cursors do not replace the shared installed caller ABI.
Collection scans, list/text editing, BP navigation and versioned merge each
carry their original cut and per-page budgets.
The signed transaction read and write operations are described below.


## Integrated ordered versioned storage slice

`DocumentPartition.applyOrdered` accepts the
[canonical ordered input](TRANSIT_STORAGE_V1.md#canonical-ordered-document-changes)
for a declaration using the existing `versioned` profile. It checks the complete
payload, current definition/interpretation, full Document ID and merge epoch.
The outer mutation has one operation, no replica, parent revision or outer raw
span, and a base revision equal to the header's expected revision. Create requires
revision zero and epoch one. An existing tree requires its exact accepted head;
a stale or future expectation returns `DocumentRevisionConflict`. Exact original
operation retries return their recorded receipt even after a newer revision.
A new operation using an old expected head is a conflict, not a causal alias.

An empty ordinal path supplies a complete replacement tree and raw-part envelope.
A nonempty path replaces that subtree, including its root name; callers include
the intended edge name in the replacement. Ordinals count immediate ordered
children, preserving duplicate names. Patch paths cannot create missing parents
or traverse a scalar. A patch retains the original raw parts and may add parts;
reusing an ID with different bytes/digest returns `DocumentPartIdentityConflict`.
Every referenced span must fit its verified part. Patching a tree does not rewrite
the captured source frame or imply that the modified tree still parses from it.
Constructed nodes can omit provenance. Profile interpretation is separate.

The offline profile adapter can supply verified JSON/XML/MIME single-part inputs.
Its [ordered candidate mapping](../packages/zig/transit-document-profiles/README.md#ordered-storage-candidates)
uses the same generic node kinds and verified raw parts. MIME fields remain
ordered binary nodes under a header list, with one separate binary body node;
parser fetch windows do not alter the tree. The signed protected-source attachment records the descriptor and verified part
in its original mutation payload. The accepted ordered tree owns the retained
raw bytes independently of the upload. The [direct service contract](DIRECT_TABLE_V1.md#protected-document-sources)
specifies the original-operation lookup and authorization.

The owner derives the whole candidate before one fenced WAL acceptance. The
preorder residual tree stores node metadata (`N`), name (`K`) and value (`V`)
chunks, raw part metadata (`P`) and bytes (`R`), and a `2N`-bit BP stream (`B`) in
shared `.tseg` key/value rows. Keys are a tag followed by big-endian `u64` node or
part ID and chunk ordinal. Chunk payloads are at most 240 bytes. The
private ordered-tree builder accepts raw-part windows of arbitrary length.
It retains one partial 240-byte chunk and a running SHA-256. The part becomes
available to node spans after its declared size and digest agree. An unfinished
part prevents sealing the tree. Reusing a part ID requires the original size
and digest and verifies the bytes again. A private profile
candidate writes each raw window and consumes its parser events before accepting
the next window. JSON preserves duplicate keys and number lexemes. XML preserves
the ordered envelope and closes each container span when its end event arrives.
MIME preserves the ordered header list and one binary body value across any
number of input windows. The tree seals only after the parser verifies the
complete part and all events have been consumed. BP uses an open
bit of one, close bit of zero, least-significant bit first, and zero tail padding.
Topology is persisted; rank/select directories and constant-time navigation are
not implemented on this path. Ordinal path resolution scans bounded residual
metadata. A patch rebuilds its resulting tree and envelope; it is not an
incremental-update or write-amplification performance claim.

A depth stack has `path_depth + 1` entries (root depth zero). Canonical input
remains bounded by `change_bytes`; names, values and parts have `u32` input
lengths. Total retained nodes and revision history do not size the pending slab.
The builder seals private segments when that slab fills and resumes from the
sealed root. `read_steps` bounds indexed reads/writes during construction,
`index_work_bytes` bounds cumulative encoded logical-index staging across those
seals, and configured segment/scratch/cache budgets remain independent. A budget,
span, structure, part or policy refusal publishes no prefix. Intermediate segments
may remain unreferenced; they acquire no revision or retention authority.

`orderedCursor` requires a retained read receipt for exactly one revision.
Select the tree, one raw part ID, or topology bytes. `readOrderedPage` emits owned
node metadata followed by any name/value byte sections, or chunks of the selected
raw part/topology. The HMAC domain is `transit.document.ordered.page.v1\x00`;
it binds the current definition and every cursor field, including source handle,
revision, selection, ordinal, section, offset, cumulative budgets and completion.
Metadata encoding lengths and returned chunk bytes count against `max_bytes`;
indexed operations count against `max_steps`. Directory/descriptor lookup adds
bounded per-page overhead. Bytes may split UTF-8 scalars. Every call checks the
live pin and current authorization, including repeated/terminal calls, and
reauthorizes after buffering. Scratch/cache reuse cannot invalidate returned pages.

`inspectOrderedNode(receipt, ordinal, guard)` returns structural metadata for a
zero-based preorder node in that same single-revision retained read: parent,
first child, next sibling, depth and exclusive subtree-end ordinal. Missing
relations are explicit nulls; an out-of-range ordinal returns
`DocumentPathMissing`. The result owns its fields and reports its revision and
consumed work. It neither accepts work nor acquires another pin.

The reader scans persisted BP chunks with a caller-bounded depth stack, retaining
one 240-byte topology chunk at a time. Each examined bit and each indexed chunk
or node lookup consumes one `max_steps` unit. Structural output consumes 23
bytes plus eight for each non-null parent/child/sibling against `max_bytes`;
revision and work attribution are control metadata. Each call starts its own
bounded inspection from the original retained receipt; it is not a continuation
of a previous page. Exhaustion returns `DocumentReadLimitExceeded`, with no
partial navigation result. Receipt identity, live retention and current rights
are checked before work, with authorization repeated after buffering, including
repeated inspections. The traversed topology prefix is validated and its target
depth is checked against residual node metadata. This is linear bounded scanning,
not a rank/select index, constant-time navigation or an exhaustive storage scrub.
It adds no persisted layout, cursor format or installed endpoint.

The existing retained graph follows both layouts into their directories and all
reachable segments, including raw parts and topology. Opaque mutations and caller
checkpoints cannot replace either logical layout. Direct tree edits, three-way merges and SQL row mutations use the signed
Document operations described below.

A partition adopts the catalog's published definition with a fenced declaration
record. Adoption preserves all head, revision, replica, outcome and pin roots.
Recovery checks that a declaration record changed only the declaration and WAL
position, verifies the staged immutable declaration, and rejects regression,
repartitioning and revival after retirement. An ALTER may append columns to the
declared projection when every added column is nullable or has a valid default.
The Catalog checks the proposed schema against its captured predecessor before
admission. Column identities advance monotonically. The partition verifies the
original column definitions, defaults, constraints and ordering again when it
adopts the change, including when it skips unused Catalog revisions. Historical
pins and original mutation receipts retain the interpretation that accepted them. Retried operations retain their
original definition, payload commitment and receipt.

A new point pin requires the current live definition. Its cut identifies the
definition that accepted the selected Document head, which can precede a rename
or policy update. The pin freezes its read limits and each historical revision
keeps its own state commitment. A retained reader can traverse this cut after
retirement while it holds current read authority.


## Transactional Document reads and writes

A signed transaction can select a Document object and partition by their stable
identities. Acquisition holds its logical directories in the same transaction
cut as other participants. A signed `document_data.head` with the current
workspace revision reads that cut, including a missing head. A read-only
transaction can finish after another caller changes the live Document.
Serializable commit checks every selected Document partition's declaration,
last logical change and head-directory digest under the common decision fence.
Current READ permission applies at acquisition, private read and disclosure.
Commit or abort releases the original pin during bounded cleanup.


A read/write transaction stages a versioned or causal change, or a conditional
logical deletion, under its original statement identity and current workspace
revision. Staging checks the input commitment. Admission permanently reserves
the original operation. Execution returns a provisional result and advances the
private workspace. Other readers continue to see the committed head. A batch
can combine a Document change with Table or log work. Its summary reports
`document_changes` for provisional Document statements.

A savepoint captures the private partition action directories. Rollback
restores their earlier heads. The original statement outcome remains observable
and its operation stays reserved. Preparation checks the frozen source,
including absent heads, and assigns a distinct physical position to every
accepted edit. A conditional deletion of a privately created revision preserves
the original requested cut and records the physical predecessor in the receipt
when their positions differ. The partition resolves its barrier against the
common transaction journal before it exposes a committed successor.


At one signed workspace revision, `document_data.transaction_view` can return
a head, a keyset page of up to eight members in document-ID order, or a causal
path observation. Membership includes live and deleted heads. Supply the last
returned document ID as the exclusive lower bound for the next page and keep
the same transaction revision. A changed workspace refuses that revision.
Causal path observations distinguish a missing or deleted Document from a live
Document with a missing path, a type error, a null, a conflict or a value. They
include the head and the number of alternatives. The partition rechecks read
authority before returning each observation.

### Versioned three-way merge

A versioned caller can prepare a merge from an exact expected head and three
live, single-revision read receipts for the same document and epoch. The base
revision precedes both parent revisions. The caller orders parents by accepted
revision before encoding. All inputs belong to the same principal and lie
within the expected head's retained interval. The expected head can be newer
than either parent. Read and mutation privileges are both required.

The payload starts with `DMERGE01`, the 32 definition bytes and the canonical
JSON encoding of `DocumentOperation.Merge.Inputs`. Its expected head and the
three receipts preserve exact source provenance. The outer versioned mutation
binds the expected head revision as `base_revision` and the earlier parent as
`parent_revision`. Its content commitment includes the full merge lineage.
Publication verifies the live pins, checks the head, and stores the derived
ordered root in one mutation decision. An accepted original resolves after
input pin release. A fresh operation with the old head reports a conflict.

Equal subtrees and unilateral changes retain the selected subtree. When both
parents changed a map, the walker aligns unique members by exact name. Sorted
members allow ordered insertions and deletions. Unsorted members require an
identical sequence of unique names across all three maps. A changed list,
mixed content, duplicate names or ambiguous ordering produces a conflict
container with both complete alternatives. An absent alternative is an explicit
missing node. The result preserves scalar lexemes and original raw bytes.
Derived containers have no raw span. Each parent's raw parts occupy a disjoint,
ascending interval in the merged envelope, with spans translated by original
part order. The merge frame records the source roots for this attribution.

### Replica resynchronization and accepted changes

On a causal partition, `document_data.resynchronize` takes the current target
and a nonzero 16-byte replica identity. Under current read authority it returns
the observed partition position, the live or deleted head (absent for a missing
document), and the replica's accepted predecessor in the live epoch when one
exists. A checkpoint starts a new epoch. A replica with no predecessor in that
epoch starts its new lineage at sequence one against the observed head.

A live, single-revision pin authorizes `document_data.accepted_change`. A
mutation result carries the original accepting operation, its receipt and the
exact canonical change bytes. Replica retries retain the first accepting
operation here. The pin's byte budget and the direct request limit bound the
payload. A checkpoint result carries the cut that replaced that revision.
Multiple checkpoints at one revision remain distinguishable by the pin's
epoch, including when a later edit moves the head. Revision reads use the same
selection. Releasing the pin or revoking its current read grant fences both.

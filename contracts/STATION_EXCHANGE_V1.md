# Station exchange capture v1

Exchange defines the capture layout shared by the finite HTTP and RPC connectors.
This is a framework layout over growing KV and [publication v1](STATION_PUBLICATION_V1.md),
not a new kernel effect or a permission carried by a reference.

## Ownership and identity

An exchange is `(resource:u64, id:u64)`, with a nonzero application-assigned ID.
It owns that namespace exclusively in the exchange publication domain (6).
A fenced exchange writer owns
the resource; the caller PID/input and optional parent exchange are immutable
lineage. The executor has its own current dispatch/observation grants. A caller
must have an explicit resource grant to read the capture. Associations and
references do not grant access. Resource admission must cover the promised
caller/replay lifetime; the first profile uses independent, unlimited capture
resources, with explicit release after dependents no longer need them.

One exchange records one kernel effect/attempt. Redirects, explicit retries and
reconciliation requests create new exchanges with parent lineage and new effects.
The executor binds a real dispatch receipt before capture of remote observations.
Recovery cannot use that binding as permission to send again. Dispatch and
observation remain the existing kernel operations. Only the authenticated effect
origin can resolve a waiting caller; capture alone does not resolve an effect.

## Bounded capture and completion

The immutable descriptor records caller/input, protocol format, lineage, finite
capture budgets, a finite reconciliation deadline, attempt/executor, segment
count, byte count and a coverage commitment. States are preparing, ready, capturing,
complete, unknown and retired. Completion and unknown are terminal for capture;
retirement closes reads before member reclamation. No transition resets budgets
or reuses an ID. Captured prefixes do not imply a complete response.

The ready transition freezes exact request coverage and commits its kernel effect
intent in the same turn, retaining a copy of that intent and a caller replay
hold (three mutations). It forbids more request segments and repeated effect
creation. Binding checks the authorized effect's payload against that exact
coverage before moving to capturing. No state grants permission to resend.
In growing v1, the immutable intent entry's revision and the same-turn effect ID
are the publishing journal position. A public point read followed by an effect
page starting immediately before that position gives a bounded exact lookup;
the worker verifies the returned ID and payload. No history scan or second
effect index is needed, including after receipt loss or worker replacement.

Each segment has a nonzero adapter-defined kind, canonical Publication content,
and a monotonically increasing ordinal. At most one segment is staged at a time.
Its publication ID is ordinal + 1. The adapter bounds the buffer used to determine
length/digest before beginning a segment; loss before that commit remains a gap.
A begin reserves publication capacity and records the pending kind together.
A seal publishes the immutable bytes, writes one member and advances coverage in
one turn: two Publication mutations plus member and exchange descriptor, exactly
four mutations. No operation loads all members or bodies into memory.

Coverage is SHA-256 over a domain-separated chain of ordinal, kind, length and
Publication digest. The final descriptor fixes the segment count, bytes and
coverage chain, plus adapter terminal code. The adapter is responsible for proving
its protocol reached a terminal state and that the kinds/order cover the request
and response. The common library proves only the declared immutable coverage.
Empty bodies are explicit adapter records; no missing data is inferred empty.

Finishing capture and submitting the kernel observation are separate decisions.
If observation loses to closure, the sealed capture remains orphaned evidence;
it cannot be delivered as a successful outcome. Exact signed observation retry
recovers the original decision. A reference accepted by the kernel points to
already sealed capture. Cleanup first retires current exchange availability and
requires the owning application to discharge replay dependencies.

## Capture failure evidence

`closeUnknown(turn, failure)` atomically writes the descriptor and the first
failure record (two mutations). A later closure preserves that original record;
retirement and member cleanup retain it. Current-authorized `failure` reads
verify resource, exchange, writer, sealed prefix and any already-bound attempt
against the same descriptor cut. A terminal unknown capture without this record
is invalid history, not an implicit generic failure. The current contract-set
definition replaces the earlier stored semantics; old snapshots and peers are
rejected before execution.

Key tag `f`, ordinal zero, contains exactly 197 bytes: `EXF1`, resource:u64,
exchange:u64, owner:u64, principal:u64, input:u64, reason:u8, operation:u8,
origin_input:u64, kind:u32, member:u32, chunk:u32, requested_bytes:u32,
cause_length:u8, cause_truncated:u8, cause:[96]u8, phase:u8, effect:u64,
attempt:u64, segments:u32, bytes:u64. Integers are little endian; unused cause
bytes are zero. The cause is an owned UTF-8 error name with explicit truncation,
never request/response content, routing, credentials or secret references.
Reasons are caller_closed=1, controller_release=2, recovered_incomplete=3,
transport_failure=4, capture_failure=5 and preparation_failure=6. Capture operations are none=0,
callback=1, begin=2, append=3 and seal=4. Transport, capture and preparation failures carry an error name. Only capture
failures carry capture-operation context; preparation failures use origin_input
for the original accepted request input. Member and chunk
indices are zero based. Zero origin_input means no confirmed receipt identified
the failing capture operation. Input positions identify admission, not later turn
commit order, and may precede the attempt that was eventually closed.

The common worker admits the same bounded record as an authenticated private
Station cast, with the exact target resource/exchange and zero owner, principal,
input and retained-prefix fields. Its replay handler fills those fields from the
original closing turn. Worker replacement can therefore retain an admitted
failure even if its send receipt was lost; it does not need the previous process's
memory and does not dispatch external I/O. If the original cause never reached
admission, recovery explicitly records recovered_incomplete. Pending uncertain
native work must still reconcile before another input can be sent.

This witness closes capture only. Its diagnostic has outcome `not_applicable`;
it does not settle the native effect, prove remote failure, or permit a new send.
Native effect outcome and its original closure evidence remain independently
inspectable. The finite workers emit both nullable `capture_diagnostic` and
`effect_diagnostic` alongside their primary phase/outcome JSON. Diagnostic
construction failure cannot replace that primary result.

The shared client and Station HTTP/gRPC read boundaries accept a diagnostic
identity `{resource, exchange}` and kind `capture_failure` or `native_effect`.
Exchange IDs use canonical full-width decimal strings at the host boundary.
The result is `{diagnostic: Diagnostic | null}`. Protocol identity is checked
against the descriptor. Missing evidence is nullable only when the recorded
state permits absence; missing failure for an unknown capture and missing effect
for an existing intent are errors. The native effect is bound to the immutable
intent entry's committing revision, owner and exact payload. Effect paging uses
the authority position captured with the resource read; concurrent changes can
expire that cut. Capture permission is rechecked after independent effect reads.
Current resource inspection/read grants and, for native effects, connector-PID
inspection are required. Retired exchanges retain this evidence. Reads do not
create a replay cursor or perform mutations, credential resolution or external I/O.

## Accepted preparation failures

`closePreparation` closes an accepted exchange only while its descriptor is
preparing and its control has no intent. It atomically writes the descriptor,
EXF1 failure and original validation context in three mutations. A later close
preserves the first cause. Missing or inconsistent context is invalid history;
retirement retains both records. A closure after intent publication is refused.

Key tag `p`, ordinal zero, contains the 216-byte `EXP1` record. Its fields are
resource:u64, exchange:u64, original input:u64, reason:u8, check:u8,
field_length:u8, field_truncated:u8, field:[32]u8, cause_length:u8,
cause_truncated:u8, cause:[64]u8, then expected and actual scalars, each comprising
kind:u8, number:u64, length:u8, truncated:u8, text:[32]u8. Integers are little
endian. Reasons, checks, scalar tags, canonical padding and truncation follow the
[admission witness](CONNECTOR_ADMISSION_V1.md), with the busy reason and unrecorded check excluded,
and a required original cause. The input must match the descriptor's original
accepted input (the root request for a follow-up exchange). The immutable private worker input has this same layout and
binds resource, exchange and original input before admission.

After that failure input is admitted, replacement consumes its original evidence
even if configuration has changed. Publishing the saved route returns a
`not_dispatched` outcome; it does not return an input rejection. The independent
capture diagnostic is `exchange.preparation_failed`, stage `prepare`, with
outcome `not_applicable`, original cause, field, rule and permitted comparison
values. The native-effect diagnostic read returns null because no intent exists.
Known validation failures can close preparation. Allocation, storage, trust-file
I/O and unresolved authority failures propagate without creating terminal evidence.

## Explicit followups

Root exchanges default to one attempt. `configureAttempts` can set an immutable
finite total budget while the root is still preparing. Every retry, redirect,
status query or remote cancellation consumes one slot; closure and restart never
refund it. `followup` requires a terminal captured or unknown parent with a
settled kernel effect and records
the original root/caller/input/deadline, parent, ordinal, reason and opaque
versioned adapter-policy decision. Policy references convey no authority.

Creating a child consumes four mutations: publication namespace, descriptor,
lineage and root budget. The child then stages its exact request and commits its
own effect intent. Matching duplicate creation consumes no slot; conflicting
identity, exhausted budget or partial private mutation fails atomically. The
common library cannot decide remote retry safety. HTTP/gRPC must validate the
actual endpoint contract, destinations, credentials and explicit decision before
calling this API. No automatic external retry is added.

Budget keys use tag `b`, ordinal zero; `EXB2` values contain
limit/used/unsettled:u32. The unsettled count excludes the root and cannot exceed
used minus one. Allocation increments used and unsettled in the same mutation.
Terminal child settlement decrements unsettled exactly once; explicit abandonment
before intent decrements it on retirement. Neither operation refunds used slots.
While any child remains unsettled, retirement of all settled members in that
lineage is refused. This deliberately conservative hold protects ancestors'
request/policy evidence during child preparation and recovery, without scanning
or storing all descendants in memory. An abandoned child has no effect and cannot
admit descendants, so it can retire independently of other outstanding children.
The older EXB1 layout lacks these holds and is rejected. Existing EXB1 exchange
state requires a fresh installation; automatic migration is unsupported.
Child lineage keys use tag `l`, ordinal zero; `EXL1` values contain root:u64,
parent:u64, ordinal:u32, reason:u8 (retry=1, redirect=2, reconcile=3, cancel=4),
policy:u64 and policy_revision:u64. These additive records preserve existing
descriptor, member and frozen intent encodings.

`followupWithContext` adds immutable adapter-owned routing/context bytes to that
same allocation, without another mutation. Nonempty context uses `EXL2`: the
same 37 bytes of lineage fields after its magic, followed by context_length:u8
and exactly that many bytes (1–214). Empty context retains EXL1. Decoding rejects
trailing bytes, empty EXL2 and malformed lineage. Context contains no credentials
and confers no authority. A duplicate must match the original bytes exactly;
it cannot attach or replace context after allocation. Descendants preserve the
original root/caller/input/deadline across either encoding. `lineage` exposes
this bounded evidence through the caller-supplied authorized read surface.
The [independent lineage fixtures](../packages/zig/transit-exchange/src/lineage-fixtures.json)
fix full-width root/parent identities and binary context using Python `struct`.

## Reads and cleanup

Reads resolve current availability before reading a captured source. A retained
old root must not turn a retired exchange into an available one. The caller
provides a fresh current-authority reader for every bounded read; the native
cursor is trusted local state, not a bearer token. Each member verifies its
Publication digest; only the last verified member and final coverage commitment
establish complete replay. Unknown capture is inspectable as partial evidence,
but complete replay rejects it. Replay APIs have no transport or secret resolver.

`settle` records a terminal authenticated kernel effect read, checking the frozen
intent and bound effect/attempt/executor identity. Merely finishing capture cannot
discharge an effect obligation. If dispatch succeeded but the worker disappeared
before binding capture, unknown settlement recovers that effect/attempt/executor
from the authenticated terminal read, preserving the original deadline. It cannot
invent a response or authorize another send. Missing identities or a changed
deadline reject atomically. Caller replay remains held after settlement until
an authenticated acknowledgement or an explicit authorized disposal invokes
`releaseCaller`. Termination, quota pressure and elapsed time do not release it.

Additional consumers use permanent dependency tokens with an immutable holder
PID. Admission and release update one token and one count in the fenced writer's
turn; no operation loads all dependencies. Matching duplicates are inert, a
released token cannot be reacquired, and another holder cannot release it. The
adapter must authorize holders and compatible resource lifetimes before admission.
Tokens neither grant reads nor expire automatically. A service admitting a
reference must register its dependency before exposing it; opaque bytes do not
discover dependencies. Children protect ancestor evidence through the root budget
until settlement or abandonment; their own caller replay holds remain independent.
Other cross-service consumers still require explicit dependency tokens.

Retirement rejects outstanding effect obligations, unsettled descendants or
caller/consumer holds, then
preserves the final descriptor. Cleanup visits one publication at a
time and deletes at most two chunks per turn, preserving descriptors and terminal
IDs. A staging record is abandoned before cleanup. Historical protected roots
remain subject to resource rights and their own release; this is logical cleanup,
not physical erasure. Unlimited retention is the default; neither capacity nor
worker restart authorizes retirement.

Additive control values use key tag `c`, ordinal zero: `EXC1` contains dependents:u64,
disposition:u8 (no_intent=1, pending=2, observed=3, cancelled=4, closed_unknown=5),
caller:u8 (none=1, held=2, released=3), effect:u64. The frozen `EXI1` is retained at
tag `i`, ordinal zero. Dependency keys are `00 45` + exchange:u64 big endian +
`h` + token:u64 big endian; `EXH1` values contain holder:u64 and phase:u8
(held=1, released=2). Absent control means no published intent and no holds;
bound captures lacking control cannot retire. Snapshots without these records
cannot be migrated automatically.

## Encoding and proof boundary

The public `Client` uses ordinary current resource reads, not owner-only retained
execution versions. Each step obtains a fresh cut, checks complete current group
availability and the unchanged member commitment, then resumes verified chunk
progress. This permits unrelated resource growth without changing the result.
Mixed or missing immutable content fails its digest/coverage check; the cursor
cannot turn an expired grant or retired group into an accessible one.

All integers in values are little endian; keys use big endian identity/ordinal.
Values have magic/version prefixes, reject unknown tags, trailing bytes and
inconsistent counters. Public Zig types own the exact codecs and shared fixtures;
host APIs must reuse those codecs. Resource values remain at most 256 bytes and
turns at most four mutations. Configured per-exchange limits bound live work,
while resource quotas bound durable history independently of resident memory.

The [proof ledger](../docs/history/qualification/README.md) records HTTP disk recovery and the RPC
corpus for binary and directional records. This contract alone is not evidence
of network isolation, complete HTTP/gRPC capture,
SDK compatibility or remote exactly-once execution.

## Transactional admission foundation

The installed [committed Queue effect admission](TRANSIT_V1.md#committed-queue-effect-admission)
operation is the native authority foundation for the internal transactional
Exchange migration. Its effect ID comes from the permanent committed-row mapping,
not a native intent entry's revision. Its binding digest covers the complete
encoded Queue row and authenticated transaction provenance. It does not yet
replace this contract's Publication-backed capture layout, finite HTTP/RPC
workers, caller holds or native-turn `commitIntent` API. Those existing consumers
continue to use the same-turn contract above until their capture and completion
owners migrate together. Admission alone does not qualify connector migration.

## Offline transactional capture records

The private `transit-exchange/src/transactional` pure root defines an **offline**
capture/recovery model. Its separate storage root composes signed database
operations as described below. Neither root installs a writer service, transport,
authorization endpoint or public SDK surface. They do not change the deployed layout above,
the current native definition, or the HTTP-only `SourceCapture.Evidence` type.
Activation and incompatible stored-format replacement require a coordinated
current-v1 cutover. Model acceptance establishes attribution and transition
consistency, never receipt authenticity, durable acceptance or permission to send.

### Records, encoding and coverage

Records are canonical UTF-8 JSON, in their Zig declaration order, without
whitespace; fixed byte arrays are JSON integer arrays, enums are strings and
tagged unions are single-key objects. Integers retain their full declared width.
The envelope has required `definition` and `body` fields. Missing/foreign
definitions, unknown/duplicate fields, alternate encodings and trailing bytes
reject. The independent Python fixture generator fixes bytes and SHA-256 values.
Hashes concatenate the literal domain string (without a terminating NUL) and
canonical JSON, following the existing protocol hash convention.

| Body | Immutable meaning |
| --- | --- |
| `original` | Scoped capture operation, caller PID and original Queue input record (exact partition/definition, append operation and ordinal), protocol, exact metadata/Stream/outbox/destination/policy definitions, deadline, parent and finite chunk/byte/followup limits. Credentials remain references outside this record. |
| `chunk` | Original capture, request/response direction, ordinal, kind, byte offset/length/digest, original Stream record, logical offset and exact retained cut. Empty chunks require the SHA-256 of empty bytes. |
| `seal` | Original capture/direction, total chunks/bytes, ordered coverage hash and nonempty adapter terminal-witness content reference. Empty bodies still require an explicit chunk. |
| `pending` | Original capture and sealed request, committed Queue source and its E1 commitment, and content reference to the exact saved admission bytes. Source verification remains with the installed Queue owner. |
| `hold` | Capture, permanent token, holder/purpose, retained Stream cut, original acquisition, optional original release, phase and authoritative receipt reference. |
| `progress` | Original declaration, request/response accumulators, seals, pending/admitted/attempt/outcome evidence, scheduling/completion state, dependency counts, consumed followup budget and revision. |
| `step` | Expected progress revision and one transition; the previous accepted step hash detects an immediate exact duplicate. Older revisions require original-result lookup, not reapplication. |
| `preparation` | Pre-commit chunk reservation binding capture, append operation, direction, ordinal, kind, byte offset/length/digest and optional response attempt, with no predicted Stream offset or cut. |
| `head` | Storage manifest holding the current definition, original declaration, revision, finalized request/response coverage, seals, optional active preparation and supplied response attempt attribution. |
| `lineage` | Followup child linkage binding root, parent and child capture operations, the permanent `descendant` hold token on `root`, 1-based followup ordinal, reason (`retry`, `redirect`, `reconcile`, `cancel`), policy definition and optional bounded adapter context content reference. |

The original commitment uses `transit.exchange.transactional.original.v1`.
Each direction begins with `transit.exchange.transactional.start.v1` over
`{original: original_commitment, direction}`. Each chunk advances
`transit.exchange.transactional.chunk.v1` over `{previous, chunk}` after verifying
the supplied raw bytes, contiguous ordinal/byte offset, fixed Stream definition
and retained offset. Coverage retains the last logical offset and accepted WAL
position: offsets strictly advance and accepted positions cannot regress or
change physical partition within one direction. Thus coverage binds storage
attribution as well as bytes.
The pending commitment uses `transit.exchange.transactional.pending.v1`; step
deduplication uses `transit.exchange.transactional.step.v1`. Complete references
require an exact accumulator/seal match and the adapter's terminal witness.
That witness alone does not prove the protocol actually completed.

Raw chunks and encoded control records are each at most 64 KiB. Decoding uses at
most 1 MiB caller-provided scratch, returns pointer-free owned values and never
retains that scratch or the input. Encoding uses caller-owned bounded output;
the per-step output allowance is 1 MiB. Processing visits one chunk or transition
at a time. Counters use checked arithmetic, and total byte/chunk/followup budgets
are frozen in the original. Resident state contains no transcript or token array.
Runtime active-owner and pending-page limits remain activation prerequisites.

### Publication, recovery and authority obligations

| Boundary | Required order and lost-reply recovery | Authority owner |
| --- | --- | --- |
| Request publication | Save preparation and retain dependencies; atomically publish state, inbox ACK, journal, sealed request commitment and outbox intent. Never publish a prefix as complete. | Shared transaction owner and current data/actor rights |
| Admission | Save exact original admission work and pending discovery before submission. Bind the E1 source to the sealed request; inspect the original mapping after uncertainty. | Installed Queue source verification, native PID/generation and effect admission |
| Scheduling ACK | Persist the admitted effect and recovery route first. ACK neither dispatches nor releases the original payload read. | Queue settlement and separate retained-read owner |
| Attempt | Record native authorization evidence before recording response chunks. Redelivery, an old authorization receipt and model state never authorize another send. | Native effect authority and current connector policy |
| Chunk/seal | Commit each Stream append with prepared metadata through one transaction. Recover its original receipt and retained read, then atomically publish the receipt-derived descriptor and coverage. Seal only finalized coverage. | Direct transaction, Stream and current metadata rights |
| Completion | Record authenticated native observation/cancellation/closure separately. Observed results require the exact response seal; a late seal cannot change `closed_unknown`. | Native observation/closure, then application completion transaction |
| Holds | Register a pending dependency before exposure; acquire and release by original operations. Only an authoritative release receipt discharges the count. Retain permanent token identity. | Current holder/resource rights and storage graph owner |
| Retirement | Require terminal capture and native work, completed caller disposition and no dependencies. Retirement changes availability, not retention policy or physical reachability. | Current control rights; separate policy/collector gates |

The pure reducer accepts trusted observations from adapters. It cannot verify
an installed receipt signature or prove that supplied per-token prior state was
read from the authoritative directory. Those reads and progress/token updates
must share a fenced transaction in the storage implementation. A stale revision
or changed duplicate rejects without changing state. Revision, byte/chunk and
followup counters never wrap or refund. No transition returns a dispatch action.

Holds move `pending -> held -> releasing -> released`. Matching duplicates are
inert; release identity freezes on entry to `releasing`, and `released` is
permanent. Separate `acquired` and `released` receipt references retain the
original acquisition through uncertain release and final settlement; neither
receipt can change after it is recorded. Pending acquisition already blocks
retirement. Request publication
requires a held caller dependency. This offline profile conservatively retains
the caller hold through application completion. Additional consumer/descendant
dependencies remain individually represented outside the bounded progress record.

Capture closure and native closure are independent. Response capture requires an
observed authorized attempt. A partial capture may close unknown; a sealed capture
may remain after native closure wins. Native outcomes are immutable. Observation
requires a complete response and the same effect/attempt; cancellation requires
no authorized attempt. Closed-unknown evidence may restore the original attempt
after a lost binding reply, but cannot create a response or fresh authority.
Capture failure retains its first evidence reference. Failure before pending
admission may complete as not-dispatched without inventing a native effect;
it cannot subsequently publish pending admission or create a followup.
An explicit followup consumes a frozen slot after settlement; its external
policy and child publication remain adapter obligations, with no automatic retry.

### Storage integration handoff and proof limits

The private storage root implements original staging, common append/preparation,
descriptor/coverage publication, committed-Queue E1 admission coordination,
durable `caller`/`consumer`/`descendant` holds, capture retirement and finite
owned reads. It uses existing generic roots: retained control `SOR1` originals,
attached-then-closed chunk-staging `SOR1` originals, current/staged `CPR1`
records, transaction-owned inputs, Stream data (unlimited by default or opted-in
`max_age_ms` without key compaction), and native Stream/KV pins. Opaque
references inside a KV value do not create graph edges. Reader cleanup releases
only that reader's pins; hold and capture pins remain live until explicit hold
release and post-retirement pin draining complete.

Independent byte fixtures and reducer traces qualify only the offline model.
The separate signed storage schedule exercises local disk, process replacement,
worker key/generation rotation across E1 admission, current authorization,
caller/consumer/descendant holds, retirement, opted-in Stream expiry, physical
collection, stale writers and bounded capture growth. It injects unavailable/quota
responses separately from physical collection. It does not install external
HTTP/RPC socket workers, cut over public SDKs or qualify remote object storage.

### Transactional capture publication, recovery and retirement

`Publication.Preparation` binds the original capture and append operations,
direction, ordinal, kind, byte offset/length/digest and optional response attempt.
It contains no predicted Stream offset, receipt or read cut. A prepared head
reserves the next member and its byte/member budget without advancing readable
coverage. `Publication.Head` and `StoredState` (`Model` plus bounded post-retirement
pin-drain counters `cleaned_request` and `cleaned_response`) live together in the
declared binary KV under domain `transit.exchange.storage.key.v1` (`.head` and
`.state`) and advance atomically on creation, finalized chunk publication, seals,
attempt attribution and retirement.

The append and prepared head share a common Stream/KV transaction that verifies
the complete expected head and non-retired state at its accepted cut and fences
the KV row revision. A caller-supplied revision cannot authenticate fabricated
coverage or seals. After resolving that original decision, the owner
acquires a saved retained read and constructs the final `Chunk`. One guarded
atomic KV mutation publishes the descriptor, finalized `Head` and updated `Model`
coverage together. This order avoids including post-commit offsets in a
pre-commit request. No reader may treat preparation, a stale recovery checkpoint
or an absent reply as final coverage. Request sealing requires an active `caller`
hold (`caller_holds > 0`), contiguous finalized members and the original terminal
witness; response chunk preparation and sealing require a recorded native
`Attempt`. Duplicate exact work resolves its original operation.

The private storage profile uses a declared binary KV for manifest keys and a
declared Stream with binary `member` and `payload` columns. Object definitions
and capture identities determine keys, not names or worker identities. Both
objects must occupy the same namespace. Key compaction is rejected
(`compact_key_column == null`); Stream retention defaults to unlimited
(`max_age_ms == null`) and supports explicit age policies (`max_age_ms != null`).
Active `StreamRead` pins (`Descriptor.read`, `StoredHold.receipt` and `Reader`
pins) protect Stream segments across age expiry until every hold, reader and
retired capture pin releases them. Current metadata/Stream rights still apply
to saved-original payloads, metadata, repeat reads and terminal results.

Each saved work request owns a caller-reserved range of 32 consecutive operation
identities. Control requests (`create`, `seal`, `Lifecycle`, `Holds`,
`Retirement`, `Reader`) retain small metadata-only `SOR1` originals permanently
(`retain_original`). Raw chunk `.append_staged` staging attaches its `SOR1` record to a
per-request `.staging` marker in a separate binary KV (`attach_original`) and closes that `SOR1`
payload (`close_original`) once its compact terminal `CPR1` (`pending = false`)
commits, allowing physical collection to reclaim 64 KiB staging bodies while
retaining permanent operation commitments and terminal `CPR1` receipts.

Slots 0..5 of `Store` bind original staging/attachment, the append/preparation
transaction and retained capture read. Slot 6 binds the atomic descriptor/head/state
mutation. Save its exact binding and changes before dispatch; fence the prepared
head's and state's row revisions, then observe that original receipt after
uncertainty. An unrelated KV mutation does not invalidate the capture's prepared
rows or select another identity. A rejected shared batch never commits its
successful prefix. After a lost completion checkpoint, the saved batch is
observed again before choosing commit or abort.

`Lifecycle` coordinates committed Queue effect admission, scheduling settlement, native attempts,
outcomes and preparation failures:
- Before calling Queue `admit_effect`, stage guarded `SOR1` work (`pending = true`
  in the paged account directory) and atomically publish `.pending` (`StoredPending`,
  carrying the exact `Admission.Saved` bytes, Queue `ClaimReceipt` and `Lease`)
  with `Model.pending`.
- On retry, lost reply or worker principal/key and `generation` replacement,
  inspect native `effect_admission {pid, key}` before submitting `admit_effect`.
  An existing mapping records `Model.admitted` directly; `EffectCollected` fails
  closed without re-admitting.
- Settle the scheduling Queue `ACK` (`Model.acknowledged`) only after
  `Model.admitted` commits in KV, and release the scheduling claim's payload-read
  pin (`QueueRead.Release`) as a separate recoverable operation.
- Pre-intent validation failures atomically store redacted failure bytes at
  `.failure` (never resolved secret values) and advance `Model.close_capture` and
  `Model.complete` with no native effect (`not_dispatched`).
- Native `Attempt` and `Outcome` (`observed`, `closed_unknown`, `cancelled`)
  preserve recovered attempts from `closed_unknown` after lost dispatch replies
  and never allow a late response seal to override `closed_unknown`. Adapters
  that deliver correlated transactional replies may set `outcome.complete = false`
  so `Model.completed` commits atomically with the caller's reply transaction
  after native outcome persistence.
- Request creation (`create` / `create_lifecycle`) checks capture-operation
  principal ownership, while subsequent response chunk staging/sealing and
  post-retirement pin drainage check current metadata KV and capture Stream
  rights so rotated worker principals can finish response capture and drain the
  `StreamRead` pins they opened. Each principal drains its own `Descriptor.read`
  pins during `Retirement` without cross-principal `StreamRead.Release`
  impersonation; superseded pre-rotation `Lifecycle` tokens whose capture was
  already acknowledged or settled by a replacement worker release their
  scheduling `QueueRead` claim and close cleanly.

`Holds` persists per-token `StoredHold` rows under `transit.exchange.storage.hold.v1`
over `{capture, token}` atomically with `Model` hold counters:
- `null -> pending` increments `Model.holds` before acquiring `StreamRead`
  (`operation = hold.acquire`), fencing concurrent `retire`.
- `pending -> held` binds the verified `StreamRead.Receipt` (`caller_holds += 1`
  for `.caller`).
- `held -> releasing` freezes `hold.release` (requiring `Model.completed` for
  `.caller`); only a verified `StreamRead.ReleaseReceipt` transitions
  `releasing -> released` and decrements `Model.holds`. Uncertain releases keep
  `Model.holds > 0`.
- Followup allocation (`Lineage` at `.lineage`) requires a `completed` capture
  with `Model.outcome != null` and `followups < limits.followups`, atomically
  consuming one followup slot and registering the child's `descendant` hold on
  `root` until child settlement or pre-intent closure releases it.

`Retirement` requires `Model.completed` and `Model.holds == 0`. It first commits
`Model.retired = true` (causing new `Reader.prepare`/`open`, `Holds` acquire and
`followup` calls to fail with `ExchangeRetired` while already-opened pinned
readers finish or close independently), then drains `cleaned_request` and
`cleaned_response` in bounded batches of at most eight `StreamRead.Release`
operations per step without deleting retired manifest, lineage or diagnostic rows.

Reader work reserves its own operation range for staging, Stream acquisition,
metadata pin and Stream release. A closing progress revision fences stale
acquisition. Unknown acquisition is observed/cancelled through its original
identity; cleanup records each verified release independently. A failed traversal
cannot resume a previously returned prefix. New traversal starts at the beginning
of the saved finite cut, with current rights checked after buffering even on
empty or repeated terminal pages.

Saved cleanup payloads remain guarded by both source read grants. Revocation
leaves cleanup pending until those grants are restored; neither the saved
original nor a retained pin bypasses current disclosure authority.

Raw chunks and pure control records remain bounded to 64 KiB. Saved adapter
bodies have a separate 512 KiB bound before guarded/base64 wrappers. Pending
directory pages contain at most eight entries; retirement drains at most eight
capture chunk pins per step; reads return at most one owned chunk and scan at
most 32 rows with a 256 KiB encoded-page budget. Callers supply bounded
allocators and free returned bytes. Shared KV codecs and signed transport buffers
are accounted separately from the pure model's 1 MiB scratch budget.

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

### Private transactional admission directory

A transactional consumer first records the signed admission, its original Queue
selection and the exact lease ACK in a declared binary KV object restricted to
its recovery workers. The directory is bound to the immutable KV and Queue
definitions. Current grants on the recovery object govern its reads and writes.
Admission and inspection of the native effect still require their respective
Queue and native permissions.

The first registration atomically appends the committed-row key to a directory
page and creates its original record. Each page contains at most eight keys.
Concurrent appends compare the prior page revision. Discovery resumes by page
number, including after worker replacement. An existing row key with a different
source commitment conflicts. Re-enrollment of a matching source preserves the
first signed command and settlement identity. A page records registration order
and can include already admitted effects.

A worker resolves the original mapping through native inspection or submits
the saved admission under its current authority. It persists the matching
effect ID before submitting the saved lease ACK. Lease loss or ACK reply loss
leaves the directory entry available. A recovered mapping can establish the
original effect even after the scheduling lease ends. The claim's payload-read
dependency remains with the capture owner until explicit release. Directory
reads, registration and admission perform no external dispatch.

After redelivery the worker verifies the same committed row against the new
Queue selection and stores the new exact ACK under the directory revision.
Only a later lease epoch can replace this scheduling record. Recovery submits
the saved ACK for that selection. The original admission, first settlement
and native effect ID remain inspectable. The Queue owner fences stale leases
and distinguishes a terminal refusal from a missing settlement receipt.

The installed private HTTP outbox service uses one control KV cursor per actor
PID. It binds the current definition and actor declaration digest to a round
number. The round determines the original single-row Queue wait, scheduling
ACK and claim-read release. An idle timeout leaves the round open. The service
verifies the row's actor, committed execution origin and frozen capture, then
saves the exact claim, ACK and source key before releasing its payload.
Recovery reopens the directory and the same scheduling operations. The worker
checks the HTTP registration before settlement, delegates attempt authorization
and observation to the native effect, and advances the cursor after the
terminal caller notification is recoverable. An expired or fenced scheduling
lease leaves the verified effect and its caller obligation intact.
[Installed HTTP profile](../apps/transit-station-http-worker/README.md#actor-outbox-activation)

### Transactional capture members and replay holds

The private capture binds a nonzero exchange ID, writer principal, actor PID
and input, protocol, endpoint/policy commitments, reconciliation deadline,
exact binary KV definition and chunk Stream partition. Configure the KV for
recovery workers. Give each reader only the Stream and descriptor rights it
needs. A member contains one finite adapter segment, including explicit
zero-length records. Per-capture byte/member limits and a 16 KiB member limit
bound preparation. The descriptor retains at most one staged member.

Before any Stream append the writer persists the ordinal, kind and exact bytes
under a revision check on the descriptor. It resumes that same append after
loss. An original positional Stream read holds its accepted range before a KV
batch publishes the member and advances the coverage chain. The original
Stream operation, read handle and member commitment remain discoverable.
Member publication checks the previous descriptor revision. The same ordinal
with different bytes conflicts. A partially staged member confers no terminal
coverage. Stream pins are released explicitly after retirement.

The actor's transaction freezes the staged request coverage and caller hold,
then emits the frozen intent together with its state, journal and input ACK.
Only a verified native attempt bound to that exact intent can start response
capture. A transport adapter supplies terminal evidence after complete framing.
Observation of the native effect and publication of a caller outcome have
separate original identities. Once the native authority closes an unknown
attempt, later captured bytes cannot turn it into a successful reply.

The directory stores a permanent reference to the verified descriptor before
the capture consumer releases the Queue selection. The reference carries the
state definition, scoped exchange ID and declaration digest. Recovery checks
the reverse binding against the admitted effect and committed source.

Each authorization reservation contains the exact signed native dispatch and a
fresh activation nonce. Only the first writer that observes both its KV decision
and native receipt can acquire the attempt for external I/O. A worker resolving
an existing reservation can settle the native command and close uncertainty.
The final native observation binds the capture, source, attempt, terminal and
complete member chain. A stable Queue notification lets the original actor
consume that disposition and discharge its caller hold in one transaction.

The first private member profile requires the exact two-column actor log schema
on a noncompacting Stream with unlimited logical retention. This protects the
interval between append acceptance and acquisition of the positional read.
The writer checks the named Stream, declaration, partition and schema before
creating the descriptor. A reader checks KV and Stream rights at the same
native policy revision after buffering, including on end-of-coverage. An
incomplete capture records the first available cause and its sealed prefix.

Each transactional capture member records a published single-row Stream read
bound to its capture declaration digest. A replay caller uses its own signed
identity for both the capture KV and the Stream. Member ordinal, append
operation, payload digest and chain are checked against the retained row.
The reader rechecks both grants under the same policy revision before returning
a buffered member or the terminal coverage. Retiring the capture closes replay
before its pins are collected.

A signed writer can call `attempts` on a preparing root to fix its total
attempt limit, counting the root as the first attempt. The adapter validates
the proposed request, captured parent and policy before `followup` allocates
a child. A single conditional KV operation records the child descriptor and
lineage, increments the root budget and checks the parent revision. The receipt
identifies all three declarations, the original input, the child's ordinal,
the reason, the policy revision and the request commitment. Recovery with the
same declarations and request returns the original ordinal. A conflicting use
of the child ID fails.

Each child freezes its own input and needs its own admitted native effect to
dispatch. Closing or abandoning a child discharges one open descendant while
keeping its slot consumed. Retirement checks the outstanding descendants and
caller hold. The original parent's native disposition remains authoritative
through all child operations.

### Transactional request validation and local settlement

After accepting a capture declaration, the writer proposes the canonical request
metadata and complete body or message batch. A valid proposal records its digest
and required member count before staging. Each member must match that proposal.
The actor can freeze it after all required members have been published.

For an established HTTP or gRPC root, deterministic validation of the first
member may record a preparation failure. The record binds the original Queue
input, declaration digest and proposal digest to the first validator's field,
rule, cause and permitted comparison values. Repeating the same proposal
recovers that evidence. A conflicting proposal cannot replace it. A child
passes validation during allocation, before charging the root's attempt budget.
A failed submission to a child leaves the accepted child intact.

The signed capture operation `preparation_failure` reads the original evidence
under the current KV and Stream grants. A replacement handler applies
`complete_preparation` while processing the original Queue input. Its ordinary
turn commits the `not_dispatched` disposition, application writes and input ACK
together. The outbox and native authority receive no effect. This operation
retains the failure evidence through retirement. Credential, transport, storage
and allocation failures propagate to the caller for recovery.

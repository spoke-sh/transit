# transit-exchange

Shared Zig capture over Station's growing immutable publication. HTTP and RPC
consume this package; it has no external transport, credential resolver, protocol
parser or remote retry loop. Its optional Worker and Caller helpers use only the public
Transit client for authority I/O.
[HTTP effects](../../../docs/handbook/reference/connectors.md) is in progress. The initial unit checks do not
qualify the complete connector, deployment, SDK or disk-recovery obligations.

Each `Exchange` owns one publication namespace in a writer-owned resource.
`create` fixes caller/input/parent lineage, protocol, finite capture budgets and
the original reconciliation deadline. Stage chunks with `beginSegment`/`append`,
then `sealSegment`: exactly four mutation slots atomically publish bytes, member
identity and the new coverage commitment. Empty segments are explicit.

`commitIntent` freezes request coverage with a kernel effect in one turn. The
resulting ready state prevents duplicate effect creation. `bind` checks the
authorized effect's identity, exact request coverage and deadline before response
capture. Neither method performs or authorizes socket I/O itself. `finish` seals
protocol completion; `closeUnknown(turn, failure)` retains the original reason,
owned cause and bounded capture context atomically with partial evidence.
`failure` and `Client.failure` expose that record under current read authority;
missing or inconsistent retained evidence fails visibly.
`Client.diagnostic` separately projects the retained capture failure or the exact
native effect under current resource and process inspection permissions. It
checks the protocol and immutable intent identity, including after retirement.
`closePreparation` atomically retains original validation evidence for accepted
work before an effect intent exists. It uses three mutations and refuses closure
after intent publication. Replacement consumes the immutable failure input; it
does not rerun validation to invent a cause. See the
[preparation contract](../../../contracts/STATION_EXCHANGE_V1.md#accepted-preparation-failures).
Kernel observation/closure is a separate authority decision. `settle` records
that terminal decision against the preserved frozen intent; incomplete or
possibly-in-flight effects cannot be retired by claiming capture is terminal.

Roots default to one attempt. `configureAttempts` fixes a finite total budget
before intent publication; `followup` atomically allocates a linked child under
the original caller/input/deadline and records a versioned adapter-policy
decision. Retries, redirects, reconciliation and cancellation all consume this
budget. The adapter must prove remote safety and scope first; the common API
does not choose or dispatch a retry.

`followupWithContext` additionally freezes at most 214 adapter-owned bytes in
the lineage record, preserving the four-mutation allocation. `lineage` reads
that context with the original root/parent/policy. Context has no authority and
cannot be changed on duplicate allocation. Empty context retains EXL1; nonempty
context uses the additive EXL2 layout. HTTP's public followups use it for reply
routing. The root's EXB2 budget also counts unsettled children: parent evidence
cannot retire while any child may still need it. Settlement releases that hold
exactly once, and explicit abandonment releases a child with no effect; neither
refunds an attempt. Followups require a settled parent. EXB1 budgets from the
earlier experimental profile are rejected because they lack this dependency count.

`open`/`read` stream complete coverage with digest checks. Supply fresh current
authority separately from the retained source on every bounded read. Cursors
are trusted native continuation state. They cannot be exposed as bearer tokens.
`inspect`/`member` expose partial metadata without claiming replay completeness.

`Client` supplies the public read adapter. It obtains a fresh authorized resource
cut for every call and verifies the immutable complete group/member commitments
before resuming a chunk cursor across otherwise unrelated resource changes.
This does not expose owner-only retained execution versions or grant execution
rights to a reader. Partial bytes remain provisional until coverage verifies.

`commitIntent` automatically holds caller replay. Release it explicitly with
`releaseCaller` after terminal settlement and acknowledgement or authorized
disposal. `retain`/`release` track additional consumers using permanent token/holder
identities, two mutations per operation and a durable count. Authenticate holders
and validate resource lifetimes in the admitting handler. These records confer no
read rights and never expire implicitly. Released tokens cannot be reacquired.

Retirement enforces settlement and the absence of caller/consumer/lineage holds.
It closes current availability before `collect` visits member publications with
at most two chunk deletions per call. Permanent descriptors prevent ID reuse.
Historical roots remain protected until explicitly released. Resource quotas,
current grants and immutable namespace allocation remain mandatory; there is no
automatic expiry, dependency discovery or whole-history resident array.

`Service(Adapter)` shares authenticated process-origin admission, fixed reply
routing, linked-call allocation, terminal publication and explicit caller disposal.
The adapter supplies its wire records, status conversion, scope validator and
followup policy. No adapter can bypass Exchange's settlement/dependency checks.
HTTP keeps its existing HT* records; RPC supplies GR* records and status + 1
conversion. Duplicate routing, current policy and private-decision rollback use
the same implementation in both connectors.

`Worker(Host, Adapter, options)` shares signed command retry, bounded host pumping,
self-tick commits, segment staging/resume, exact intent-position effect lookup and
current public reads. Failure closure uses an immutable admitted input, so a
replacement retains an admitted cause after receipt loss. A cause lost before
admission remains explicitly unrecorded. The host supplies its server/client/configuration, protocol
policy and external transport. Options declare the tick and capture limits; there
is no generic implicit quota. An uncertain authority command must stop the
activation rather than reconstruct lost network state. Fresh ownership, external
I/O and observation/closure decisions remain explicit host responsibilities.

`Caller(Adapter, options)` shares finite publication ticks, exact signed retry,
durable peer/correlation storage and authenticated reply handling. The adapter
supplies request publication and outcome decoding; options reserve application
state keys and the exact self-tick value. Configuration and source bytes remain
caller-owned inputs. The helper has no external transport or credential resolver;
publication and the saved correlation remain the recovery evidence. Applications
choose bounded orchestration and disposition, and cannot infer commitment from
returning from a handler.

See the [versioned contract](../../../contracts/STATION_EXCHANGE_V1.md). Run
`nix develop --command bash -c 'cd packages/zig/transit-exchange && zig build test'`
for publication composition, coverage, duplicate/conflict, quota/rollback,
retirement and cleanup checks.

## Offline transactional records

The private [transactional root](src/transactional/root.zig) implements bounded
capture records and a pure recovery model against `transit-protocol` alone.
It does not import Station or the deployed publication owner and is not exported
as another public capture API. Current HTTP/RPC workers continue using the layout above.

Original declarations freeze identities, definitions and limits. Incremental
coverage verifies bytes and retained Stream attribution; seals require exact
coverage and an adapter terminal witness. Pending records bind sealed requests
to the existing Queue admission identity. The model separates native outcomes
from capture completion, preserves original attempts across replacement, and
keeps unresolved holds and releases visible. No transition authorizes dispatch.

Each encoded control record and raw chunk is bounded to 64 KiB. Decode uses at
most 1 MiB supplied scratch and returns values independent of that scratch/input;
encoding uses supplied output. Coverage and progress contain no transcript or
token array. The [offline contract](../../../contracts/STATION_EXCHANGE_V1.md#offline-transactional-capture-records)
defines the atomicity, authorization and storage handoffs still required before
activation. Model tests establish neither persisted recovery nor installed rights.

The package's `test-transactional` target executes independent Python-generated
canonical/hash vectors and replacement traces; `test` includes it alongside
deployed Exchange tests, and `check` compiles both roots. The fixture generator
in `src/transactional/fixtures.py` checks reproducibility by default and regenerates
with `--write`. Repository orchestration belongs to the [test tasks](../../../tasks/README.md).

## Private transactional storage

The separate `transit_exchange_storage` module composes the signed database
owners through `transit-data-client`. It has no Station dependency, scheduler or
effect dispatch. Existing HTTP/RPC workers still use the deployed API above.

`Store.stage` saves exact original work before mutation. Replacements call
`Store.step` with the same key; an absent reply never selects a new append.
The declared Stream stores one raw chunk per row. A common transaction publishes
that append and a prepared KV head. Original append/read receipts then supply the
offset and retained cut for one atomic KV mutation publishing descriptor and
coverage. Save that exact mutation before dispatch and resolve its original
receipt after uncertainty. A rejected shared batch aborts; its successfully
evaluated prefix cannot be committed accidentally. Before preparing writes, the transaction verifies the
complete expected head as well as its row revision, so a fabricated unsealed
snapshot cannot reopen a sealed capture. Seals atomically publish the original
witness and head.

The caller reserves 32 consecutive operation IDs per work request. Publication
uses one original operation and fences the prepared head's row revision. Changes
to other captures in the same KV do not require another publication identity.
`Store.pending` traverses the existing account directory in eight-entry pages;
callers must distinguish its guarded work formats from other account work.

A cold Stream can return bounded recovery progress before accepting an operation.
Writer steps and reader acquisition/cleanup remain pending under their original
identities. During an active traversal, incomplete recovery fails the read and
preserves cleanup; it cannot establish a page or terminal coverage.

`Reader.prepare` describes a finite sealed view. Persist `Saved`, call `stage`
before acquisition, and repeat `open` until ready. `next` returns at most one
64 KiB chunk with bytes owned by the supplied output allocator. Free those bytes
after use. Empty traversal pages have no member; an explicitly captured empty
chunk has a member and zero bytes. Completion requires exact ordered coverage,
the stored terminal witness and finite Stream exhaustion. Each page rechecks
both objects' current read rights after buffering. A failed reader cannot resume
its earlier prefix. Reopening starts a new traversal of the same saved view.

`close` separately saves and resolves Stream and KV pin cleanup, including
uncertain acquisitions. `deinit` only frees local memory. Preserve `Saved` and
pending work while cleanup is unresolved. A metadata pin needs the exact saved
position; concurrent metadata changes can require a newly prepared read after
closing the old acquisition. Pins and snapshots never grant read permission.
Saved cleanup records require both source read grants. Revocation leaves cleanup
pending until those grants are restored; a retained pin cannot authorize its
recovery payload's disclosure.

This profile requires a binary KV and the exact two-column Stream schema in the
same namespace, with key compaction disabled (`compact_key_column == null`).
Stream retention defaults to unlimited (`max_age_ms == null`); lifecycle captures
also accept explicit age policies (`max_age_ms != null`). Ordinary live Stream
roots protect append preparation; registered Stream/KV pins protect published
descriptors, caller/consumer/descendant holds and finite reads across age expiry.
Control requests retain small metadata-only `SOR1` originals permanently, while
staged chunk appends (`append_staged`) attach their 64 KiB `SOR1` payload to a
disjoint staging KV (`attach_original`) and close it (`close_original`) once the
terminal compact `CPR1` receipt commits.

`Admission`, `Lifecycle`, `Holds` and `Retirement` compose Station-free capture
lifecycle recovery over the same `SOR1`/`CPR1` and atomic KV primitives:
- `Admission` prepares signed `admit_effect` envelopes from claimed Queue rows,
  inspects `effect_admission` before submission or retry, and re-signs saved
  work across worker principal/key and `generation` rotation.
- `Lifecycle` persists `Pending` and `Admission.Saved` before calling
  `admit_effect`, settles scheduling Queue `ACK` only after `Model.admitted`
  commits, releases the scheduling claim's payload-read pin (`QueueRead.Release`)
  independently, retains secret-redacted pre-intent `not_dispatched` failures,
  and binds native `Attempt` and `Outcome` (`observed`, `closed_unknown` with
  late-seal protection, and `cancelled`).
- `Holds` pairs fenced `Model` + `StoredHold` KV updates with real `StreamRead`
  acquisition/release for `caller`, `consumer` (`SOURCE`) and `descendant`
  (`followup` `Lineage`) dependencies. Unresolved releases keep `holds > 0`.
- `Retirement` refuses until `completed` and `holds == 0`, marks `Model.retired`
  to reject new reads/holds/followups while preserving already-opened pinned
  readers, and drains retired `Descriptor.read` pins in bounded batches of at
  most eight releases per step so opted-in Stream age expiry and physical
  collection can reclaim retired segments.

Saved bodies are bounded to 512 KiB before the generic guarded wrappers. Adapter
scratch is reused; shared encoded rows, KV codecs and transport buffers have
their own bounds. The pure model's 1 MiB limit is not a whole-client memory claim.
The storage schedule applies a 32 MiB allocator budget to the adapter and signed
client and checks a 16 MiB request plus explicit-empty/multi-chunk response.
See the [storage schedule](../../../tests/storage/exchange_capture.py) for exact
fault, collection, lifecycle/hold/retirement, authorization and ownership
assertions. It uses separate fresh installations for the nine retained
boundaries, opted-in Stream age expiry and physical reclamation, the
lifecycle/rotation/hold/retirement fault schedule, and the
fault/growth/read schedule. Its qualification is local disk only. The service
establishes the collection cut and real-time fence and performs physical sweep;
the fixture drains ordinary bounded mark steps with the exclusive disk owner
between service replacements. This is a reachability proof, not a
service-availability or maintenance-throughput qualification. It does not
install a connector or qualify a remote object tier.


Capture diagnostics identify the retained exchange when no effect intent exists,
and the exact native effect once it exists. Their evidence is the saved owner
status. Capture closure has no implication for the independent remote outcome;
inspection targets the original identity and never dispatches another attempt.

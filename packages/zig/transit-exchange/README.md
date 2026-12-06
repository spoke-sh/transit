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
It does not import Station or Publication and is not exported as another public
capture API. Current HTTP/RPC workers continue using the layout above.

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


Capture diagnostics identify the retained exchange when no effect intent exists,
and the exact native effect once it exists. Their evidence is the saved owner
status. Capture closure has no implication for the independent remote outcome;
inspection targets the original identity and never dispatches another attempt.

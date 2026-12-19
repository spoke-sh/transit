# 1. Data identities, declarations and commit contracts

[Roadmap](README.md) · [Current data model](../handbook/reference/data-model.md) · [Tracker #108](https://github.com/spoke-sh/transit/issues/108) · **Status:** Completed

[Design](#design) · [Delivery](#delivery-checklist) · [Acceptance](#acceptance-checklist) · [Evidence](#delivered-scope-and-evidence)

## Outcome and scope

Define stable data and definition identities, lifecycle operations, commit boundaries and snapshot contracts.

The accepted scope is closed. The delivered evidence below retains its original
revision, profile and limits; later owners keep their separate obligations.

## Design

### Catalog, transaction and snapshot scope

[#125](https://github.com/spoke-sh/transit/issues/125) defines the
database/catalog/branch, schema, object and definition hierarchy, its relationship
to partition heads, and supported atomic domains/isolation. A catalog-wide root
must not recreate a global realm CAS for every independent data/process write.
Deliver the complete single-owner Table statement/batch slice first. Specify
the catalog-scoped transaction extension now; its interactive sessions belong
to [transactions and atomic composition](05-transactions-and-atomic-composition.md).
Arbitrary distributed cross-owner transactions are not implied, and native turns
retain their current one-KV-resource atomicity limit.

Snapshots must distinguish a consistent catalog cut from independently captured
source versions and bind exact interpretation, manifests and committed WAL
frontiers. Include accepted unflushed rows and durable pin/recovery ownership
from [#127](https://github.com/spoke-sh/transit/issues/127). Define permitted
isolation anomalies, read/predicate conflicts, rollback and uncertain outcomes
before changing persistent formats or admitting transaction syntax.

Named KV/Document provisioning consumes the actual native persistence cutover in
[#126](https://github.com/spoke-sh/transit/issues/126); a resource metadata record
does not establish storage migration or usability. Computation evidence consumes
the snapshot and logical-change contracts. The [managed computation milestone](14-sql-and-dataflows.md)
owns automatic activation.

#### Selected transaction-session extension

The following is the foundation decision for #125 and milestone 5, **not an
implemented transaction API or wire format**. The current executable domain
remains one Table statement/batch. A shared v1 definition replacement and neutral
operation/record fixtures precede admitting the extension. Milestone 5 owns its
implementation and executable isolation/failure histories.

**First domain and isolation algorithm.** Start with Tables in one catalog and
branch served by one fenced local authority. Use retained consistent source
cuts, private workspaces and optimistic whole-object validation under ordered
participant commit guards. Validate every Table read, including predicates,
absent keys, constraints and schema interpretation, as well as every written
Table. Any logical change to a read Table conflicts, even when the other write
touches a disjoint key. This deliberately conservative rule covers phantom and
write-skew dependencies without claiming that key-level OCC is serializable.
Physical flush/relocation and retention bookkeeping do not constitute logical
changes. Finer conflict tracking requires a new qualification of the same
serializable contract; snapshot isolation is not a silent fallback. Real-time
ordering needs its own histories before it is advertised.

Native KV/Document resources, native input progress, other catalogs/branches and
remote providers are excluded from this first participant profile. Reject such
combinations before admission. Milestone 5 retains its multi-model composition
target: each additional owner needs a participant contract and qualification
before joining a transaction. Native turns continue to mutate at most one KV
resource. The presence of a native resource in the same realm is insufficient.

**Consistent basis without a global write root.** Acquire a cut over an explicit
participant set, or enumerate the catalog's live Tables for a catalog-wide cut.
Keep that directory/definition basis stable, acquire participant guards in
canonical identity order, and durably pin each exact interpretation and accepted
WAL/manifest frontier. The point when all selected guards are held supplies the
common cut; earlier pins remain unchanged until that point. Publish the complete
snapshot descriptor before releasing those guards. An interrupted acquisition
is pending work with an exact acquisition identity and a paged cleanup/recovery
ledger, never a partially consistent snapshot. A scoped cut cannot add an object
later under the same basis. A catalog-wide cut fixes name and definition lookup
for later statements, including absence. Current authorization is checked again
on every read and disclosure.

This can temporarily block writes to the selected participants while acquiring
the cut. It does not add a durable realm-wide root CAS to every independent
Table/process mutation. A catalog-wide cut is more expensive than an independent
source vector; expose that cost and preserve both meanings. Guard acquisition,
pin creation and cleanup must page their work and retain restart progress.

**Private work and statement outcomes.** A transaction has stable scoped identity,
an immutable begin basis, ordered statement identities and an exact commit-attempt
binding. Connection loss does not replace any of them. Statements read their own
private changes over the retained basis. Their rows and matched/changed counts
are provisional and carry transaction attribution; statement completion is not a
commit receipt. Savepoints restore workspace changes, staged intents and statement
position, but do not forget read/conflict dependencies already observed. Returned
rows cannot be retracted: readers receive explicit rollback/abort attribution,
and cursors invalidated by rollback cannot continue as if their basis survived.
Nested transactions reject; savepoints are the supported nested scope.

The first profile admits DML and existing supported constraints. DDL inside a
transaction rejects without an implicit commit. Concurrent autocommit DDL/name
replacement invalidates the affected transaction's exact interpretation or name
basis; it never retargets accepted statements. Transactional DDL and additional
constraint profiles require explicit participant preparation and visibility
rules before admission.

**Preparation, decision and visibility.** Freeze the commit attempt before any
participant prepares. Acquire all read/write participant guards in canonical
order, validate the retained logical/schema/name expectations, and recheck the
original caller's current privileges under the native authority fence. Each
written participant durably prepares verified immutable successor data, its
original outcome, expected predecessor and common transaction/attempt identity.
Prepared data is unavailable to ordinary readers; it also prevents a later
writer from bypassing that unresolved predecessor. Read-only participants remain
guarded through the decision. Preparation records and their object references
must be recoverable before the coordinator can decide commit.

One durable, fenced decision chooses commit or abort for that exact attempt and
complete participant set. Commit is the publication linearization point. Every
participant reader resolves a prepared successor through that same decision;
writing participant heads one by one is not the visibility protocol. A committed
participant must be reconstructible from its prepared objects and common receipt
even if its local finalization has not run. Finalization and release of barriers
are recoverable maintenance, not new acceptance decisions. Independent writes
remain on their existing partition authority, subject to unresolved participant
barriers; neither bulk staging nor the coordinator creates a second write owner.

Former coordinators and participants cannot decide or publish after replacement.
Recovery uses the original attempt, prepared references and authority generation.
It may complete missing preparation or record abort only while no commit decision
exists. Cancellation, deadline expiry and a lost response request settlement;
they do not establish abort. Commit/abort races return the one recorded decision.
An acknowledged abort prevents publication but can leave private objects for
explicit cleanup. An acknowledged commit remains committed after caller/session
loss, including loss of the commit reply.

**Outbox and consumer composition.** The first Table domain can atomically publish
typed outbox records alongside its Table changes. A dispatcher may claim an
intent only after verifying the common committed decision. Native message/effect
admission, delivery and external outcomes remain separate recorded operations;
reuse their original identities and current authorization when recovering a lost
dispatch reply. Replay dispatches nothing. Storing a consumer checkpoint in the
same Table domain can join that commit; native input acknowledgement cannot join
until its own participant contract is implemented. Unknown external outcomes
remain connector policy and never become a safe retry merely because an outbox
record exists.

**Bounds and qualification.** Bound resident pages, active transactions,
per-operation work, workspace/spill bytes, retained pins and conflict/guard
metadata through explicit quotas. Durable participant directories and pending
cleanup page independently of resident cache size. Quota refusal or storage
failure cannot discard an admitted attempt, its prepared state or original
decision. Retention defaults to unlimited; physical cleanup requires closure of
all relevant work and retained bases, not merely a disconnected session.
Milestone 5 must exercise write skew/phantoms, absent-key and collation-sensitive
predicates, keyless rows, savepoint dependencies, concurrent DDL, interrupted cut
acquisition, each preparation/decision/finalization crash boundary, revocation,
commit/abort races and outbox recovery. These are required future histories, not
executed evidence for this foundation decision.

### Boundaries and follow-on work

This milestone does not itself deliver the installed lifecycle, transaction
sessions, automatic scheduling, historical SQL, branches or a universal health
boolean. [Local storage and `.tseg` segments](02-storage-and-query-performance.md)
replace the underlying B-tree page store;
[provider/writer qualification](25-storage-providers-and-concurrency.md) delivers
partitioned concurrency;
[managed computations](14-sql-and-dataflows.md) add WAL-driven activation and
service-owned maintenance; [historical catalogs](10-standards-and-catalogs.md)
extend the same identities and interpretation model. The kernel stays generic.
Definitions and reads never grant rights or dispatch external effects.

### Accepted implementation and extension boundaries

### Required capability coverage

- **Inventory lifecycle contracts.** For Tables, KV, Documents and named
   computations, define stable object/definition identities, names, logical
   types, physical codecs and collations, dependencies, policy references,
   admission, publication, inspection, alteration and retirement. Distinguish
   supported operations, offline compilation and missing execution.
- **Define neutral operations and commit evidence.** Specify expected
   definition/head, idempotent operation identity, frozen content, accepted
   outcomes and bounded progress. Define direct point/batch/DDL admission apart
   from actor-frame limits. Separate temporary session state from accepted work;
   a timeout cannot establish rejection. Generate schemas and independent
   positive/negative fixtures from owning types, following #112's v1 cutover.
- **Resolve atomic domains and consistent snapshot roots.** Close #125/#111's
   identity hierarchy, publication linearization, isolation, rollback/uncertainty,
   DDL visibility and read/predicate-conflict decisions before dependent formats.
   Bind exact interpretation, manifests and committed WAL frontiers, including
   unflushed state. Separate independent source vectors from atomic cuts and
   descriptors from durable pins. Specify the multi-object extension delivered
   by milestone 5 without widening native turns implicitly.
- **Define dependencies, provisioning and computation observations.** Preserve
   current scoped authorization, explicit dependency registration/RESTRICT and
   unlimited-retention defaults. Specify named KV/Document initialization,
   partial provisioning and recovery; bind computation results to exact source
   data and definition revisions. Define unavailable, incomplete, denied and
   stale observations; reading definitions or inspection starts no work.
- **Land the foundation with explicit implementation owners.** Implement shared
   types, metadata transitions and generated fixtures through their owning
   packages. Assign storage/native persistence to milestone 2 and complete
   installed lifecycle paths to milestone 3. Board projections use public owners
   and their existing UI/capability review boundaries. Publish only actually
   implemented semantics in current references; proposals stay in this plan.

## Delivery checklist

- [x] Define stable object/definition identities, neutral lifecycle operations and generated fixtures.
- [x] Settle the selected atomic domain, serializability and WAL-inclusive snapshot contracts.
- [x] Implement metadata/dependency transitions and explicit provisioning and observation boundaries.
- [x] Assign installed caller and recovery obligations to M3 and transaction sessions to M5, preserving their separate gates.

## Acceptance checklist

- [x] Record acceptance for the selected profile with attributable evidence.
- [x] Publish the supported scope and retain the limits and transferred obligations.

## Delivered scope and evidence

### Final lifecycle acceptance review — 2026-10-26

The contract foundation and delivered original lifecycle scope are accepted on
the evidence below. This closes the milestone's implementation review and #108's
delivered caller obligations; it does not close the remaining storage/cutover
milestones or shared tracking issues wholesale.

The acceptance boundary is data-first: Table ingestion, row acceptance and
scans use the direct WAL-backed owner. Station coordinates application work;
its mailbox and turn bounds do not define the storage engine. The shared local
backend correction releases the journal mutex during private immutable-object
I/O while preserving quota reservation, per-key publication and final authority
checks. Its component tests include a paused-sync progress schedule and a
negative control restoring the earlier lock extent.

| Acceptance area | Delivered scope and executed evidence | Remaining owner |
| --- | --- | --- |
| Stable identities and direct acceptance | [Public CRUD/DDL](../history/qualification/catalog.md#direct-table-crudddl-recovery--2026-10-23), [shared preparation](../history/qualification/catalog.md#shared-direct-table-ddl-preparation--2026-10-24), [preview](../history/qualification/catalog.md#shared-direct-preview--2026-10-24) and [139-Table growth](../history/qualification/catalog.md#direct-catalog-growth-and-retained-rows--2026-10-24) establish the direct owning path, exact lost-reply recovery, current policy, stale-content/definition rejection and name replacement. | Broader client/statement APIs remain milestones 4 and 6. |
| Durable snapshot interpretation | [Retained SQL cuts](../history/qualification/sql.md#direct-sql-ledger-recovery-and-pin-authority--2026-10-24) include accepted unflushed rows; original pin acquisition/release and metadata survive replacement. [Competing checkpoints](../history/qualification/storage.md#snapshot-pins-against-competing-checkpoints--2026-10-24) preserve pinned history. Multi-source reads expose independent vectors explicitly. | Multi-Table consistent cuts and transaction histories remain milestone 5; destructive collection and branch/provider qualification retain their storage owners. |
| Named usable KV/Document resources | [Allocation and initialization](../history/qualification/catalog.md#named-native-resource-allocation-and-initialization--2026-10-24), [lifetime/dependency recovery](../history/qualification/catalog.md#named-resource-dependency-authority-and-retirement--2026-10-24) and [shared caller recovery](../history/qualification/sdk.md#direct-host-named-resource-recovery--2026-10-24) use real native resources. [139-resource](../history/qualification/catalog.md#public-named-resource-growth-and-restart--2026-10-25) and [139-edge](../history/qualification/catalog.md#public-dependency-graph-growth-and-restart--2026-10-24) schedules exceed resident caches and recover after restart. | Service-managed reconciliation remains a later lifecycle extension; associations still confer neither authority nor ownership. |
| Computation results and freshness | [Result/source attribution](../history/qualification/query.md#result-source-freshness-and-named-attribution--2026-10-23) and [named query publication](../history/qualification/query.md#named-query-dependency-publication-and-retirement--2026-10-24) bind actual captured/maintained results and exact data/definition revisions. Activation, source-change detection, denial and recovery are exercised. Inspection starts no work. | Automatic WAL-driven scheduling remains with [M14](14-sql-and-dataflows.md). |
| Admitted representations and comparison limits | [Independent physical-column checks](../history/qualification/sql.md#lossless-physical-column-admission-and-public-sql--2026-10-23) establish lossless values across WAL/segment reads, definition rejection and the then-explicit non-binary SQL refusal at their recorded sources. [Neutral schema checks](../history/qualification/sdk.md#neutral-physical-schemas-across-language-callers--2026-10-23) preserve codec/collation descriptors. The recorded repository and hosted core runs exercise the fixtures at those sources. | Broader codec/storage qualification remains #118 in milestone 2. Later SQL collation support in PR #172 has separate evidence; ICU remains unsupported. |
| Neutral index foundation | [Neutral index checks](../history/qualification/catalog.md#neutral-index-contracts--2026-10-25) cover immutable source/key/constraint identities, build generations and exact snapshot coverage through owning types, generated contracts and independent positive/negative fixtures. | Installed index operations, secondary access paths and online maintenance remain milestone 8. |
| Cutover and caller agreement | [The actor Table owner is retired](../history/qualification/catalog.md#direct-catalog-hard-cutover-and-retired-owner--2026-10-24). [SDK selected-role checks](../history/qualification/sdk.md#direct-catalog-sdk-selected-roles--2026-10-24), shared native/port and installed SDK lanes pass with exact outcomes, current-definition rejection and current authorization. | Additional language/platform profiles retain their SDK owner; a v1 label never implies compatibility between builds. |
| Documentation and evidence | Current capabilities and limits are in the public data-model, architecture, Table/state/caller, storage and verification references. The proof ledger retains exact sources, failures, raw artifacts and the scope of each pass. | #123/#124 retain broader storage/provider/performance obligations. |

The 2026-10-26 close-out decision replaces the earlier requirement to finish
every combined suite before this milestone closes with the scoped lifecycle
acceptance above. The user explicitly requested separate launcher tracking and
documentation close-out. Full combined qualification remains open under #124;
the failures below retain their assertions, evidence and owners. This decision
does not relabel the failed suite or waive the delivered lifecycle's caller,
authorization, growth and recovery requirements.

The [final qualification record](../history/qualification/verification.md#final-lifecycle-qualification-and-remaining-checks--2026-10-26)
binds full `just check` (2,070.32 seconds) and seven passing focused installed
tasks, followed by a failed Station launcher bootstrap (1,335.31 seconds total),
to `a048b154f`, whose tree equals merged
PR #170 (`443404722`). The original clean experience lane remains **failed**:
four tasks pass, then the no-argument node logging assertion observes a dropped
terminal event before storage opens. Its later eight tasks do not run in that
lane. Seven pass separately from the same isolated checkout, with unchanged
fixtures and deadlines; the final Station bootstrap task fails. [#171](https://github.com/spoke-sh/transit/issues/171)
owns the logging failure. [#173](https://github.com/spoke-sh/transit/issues/173)
owns the Station launcher's missing bootstrap-owner replacement after a required
WAL reopen. A diagnostic recovers its original sequence-10 receipt after reopening
the same directory, with accepted position unchanged. No new work or subsequent
provisioning is submitted. This confirms the original native acceptance/recovery
boundary while leaving the launcher task failed. These distinctions are part of
the acceptance review; there is no claim of a complete combined-suite pass.

Earlier source-attributed core, SDK, launcher and growth qualification remains
valid for those recorded runs. The merged PR #169 tree separately passes all
13 hosted experience tasks, including SQL lifetimes, direct Table faults and
installed SQL recovery. Later passes do not identify historical SQL failure
causes or replace their original incomplete outcomes.

The physical reactive and hosted Board browser failures remain open in #124;
the startup logging failure remains open in #171.
The first is an end-to-end application serving workflow: a diagnostic observes
the same original operation completing after 17.917 seconds, beyond the test's
ten-second assertion. The second fails a five-second visibility assertion during
resuming an existing captured query, with the UI still checking current evidence.
Neither result is reported as a passed browser suite or used as an isolated
Table latency measurement. Further application-runtime performance work is not
added to the lifecycle foundation; installed cutover and broader performance
retain milestones 3 and 10 and their existing proof requirements.

No actor performance change, deadline increase or fallback data authority is
part of this close-out. No failed or incomplete proof is labelled as passed.
The accepted scope combines independent contract, direct caller, recovery and
current-policy evidence; contract checks alone are not its installed proof.

Linked component issues #111/#112/#119/#120 are already closed. This review
reconciles #108's delivered lifecycle scope while preserving unfinished
work in #118/#122/#123/#124/#125/#126. Remaining storage/maintenance integration,
transactions, online indexes, WAL-driven managed computation and provider
expansion keep their explicit later owners.

Only the main worktree is registered. The merged feature branch is removed;
the current documentation branch, user notes, original unpublished branch and
the separate storage checkout are preserved.
Compiler caches are removable only as rebuildable outputs; original uncertain
fixtures and source-attributed evidence remain preserved.

PR #172 subsequently merges as `ceb109a03`, including the shared backend mutex
correction, native allocation/collection guards and synchronized disk-facade
confirmation counters. It extends bounded Table execution and retained storage
maintenance and changes the current-v1 definition. The acceptance records above
retain their earlier source/definition attribution; they do not qualify that new
definition or establish compatibility with it. The storage work retains its own
integration and qualification obligations. Current supported collation behavior
is in the [Table reference](../handbook/reference/tables.md#schemas-and-identities),
including SQL `UTF8_BINARY`, `ASCII_CI` and `EBCDIC_CP037` comparisons added by
that later change.

The dated sections below preserve earlier checkpoints and their then-open work.
Use the final acceptance review above for the current disposition.

[Planning provenance and earlier records](../history/roadmap.md#m01)
retain the original source, decisions and qualification limits. The checklists
above own current delivery; earlier plans do not add another execution sequence.

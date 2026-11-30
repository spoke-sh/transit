# Query execution and result recovery

Fuze is Transit's Zig-native finite query engine. SQL and native callers lower
to the same typed plans. Source adapters acquire authorized data; query execution
does not acquire kernel authority or raw storage credentials. Neither DataFusion
nor Acero is a runtime dependency.

Durable Table queries bind the original caller, credential epoch and selected
role to the immutable query and intended requester. Admission policies constrain
that identity and work budgets; they do not authenticate a user. Every source
requires current CONNECT, schema USAGE and Table SELECT, including join sources
that contribute no rows. Continuations retain the original proof after restart;
credential rotation does not silently resign an accepted query. Completed results
from captured queries use a fresh proof for the requested result and page under the reader's
current rights. An explicitly authorized recovery operator can read the original
result without changing its request or execution attribution. Result completion
is also an authorization boundary.

Explicit physical exchange placement requires the original caller to authorize
each logical worker assignment for the frozen query and complete source basis.
The retained proof fixes the worker PID, layout and budgets. Worker replacement
keeps that proof; fresh worker credentials cannot renew the caller's authority.
The [exchange contract](../../../contracts/RELATIONAL_EXCHANGE_V1.md) defines the
assignment and current-check boundaries.

Invalid editor cursor offsets identify the byte-offset/UTF-8 boundary requirement
separately from invalid saved-result cursors. Invalid typed predicate programs
identify instruction, literal-storage or stack bounds as a plan-construction
failure. These local failures do not replace an already uncertain submission or
authorize retrying a new command.

Caller errors distinguish pending results, closed snapshots, missing uploads,
draft conflicts, invalid cursors, corrupt manifests/segments/coverage and
unavailable authority. Inspection failures retain the selected query namespace,
realm and requester resource in the diagnostic and its action targets. They do
not establish whether earlier work completed. A refused status read preserves
the caller's saved command and query selection; result disclosure still requires
current access.

Read failures identify whether retrying that read is appropriate. An unconfirmed
submission instead retains its exact sequence and reconciliation action. If a
truncated read reaches the caller without transport/decoder origin evidence,
the diagnostic explicitly marks that origin unrecorded. It does not infer
corruption or authorize submitting the SQL again.

Fuze also exposes [local spatial kernels](../../../packages/zig/transit-spatial/README.md)
for explicit coordinate references, exact 2D/3D determinant signs and bounded
planar rings/polygons. Their [contract](../../../contracts/SPATIAL_V1.md) defines
coordinate ranges, validity, precision and borrowed lifetimes. Spatial Table
types, SQL functions, persistent indexes and maintained spatial queries are not
admitted by these library APIs.

## Physical execution

File and general Table queries use bounded typed columns. Int64, uint64, finite
float64 and Boolean comparisons have specialized kernels; other admitted logical
values retain generic comparisons and deep-owned projections. Eager predicates
preserve the first error by original row and instruction. COUNT observes all
five states, and SUM checks each selected int64 or DECIMAL contribution in source order.
DECIMAL SUM returns DECIMAL(38,s), retaining the input scale and refusing overflow.
Bounded [scalar projections](sql/expressions.md) run after the row filter, retain
exact numeric/metric/timezone rules in saved plans, and preserve missing versus NULL.

Compute batches default to 256 rows and 256 KiB, with a maximum of 1024 rows and
1 MiB; width and payload size can reduce the actual row count. Source decoding,
Arrow output and durable publication keep their existing independent bounds.
A valid large decoded row executes under its source owner when it cannot fit the
compute buffer. File LIMIT still verifies the complete captured input.

Finite direct Table execution retains one decoded source page while compute
columns borrow its variable and recursive payloads. It consumes that page before
replacing it; returned results own their values and survive query close. Source
page memory is separate from the compute budget. Transport decoding, current
authorization and result materialization keep their existing boundaries.

Linux x86_64 can select AVX2 comparisons after CPU and operating-system checks.
The Zig host APIs allow portable selection and an optional bounded compute pool.
Source acquisition, authorization, failure arbitration and publication stay with
the ordered caller. The default is local computation with portable kernels. See the
[physical execution guide](../../../packages/zig/transit-fuze/docs/batches.md) for
configuration, ownership and memory accounting.

Resumable logical/Unified pages and relational predicates share the kernels.
Their progress encodings and original source-validation/work boundaries remain
unchanged. Relational joins and group updates retain their one-pair work quantum.

Fuze's [segment reader](../../../packages/zig/transit-fuze/README.md) also exposes
typed column predicates over encoded pages. Verified zone maps can skip groups;
candidate groups evaluate runs or dictionary codes before materializing selected
projected rows. This component preserves declared collations, unknown values and
eager error/conflict outcomes. Identity-ordered finite direct Table scans send the
bound predicate to the retained owner and select output, predicate and primary-key
columns before materializing matching segment rows. Empty source pages retain
continuations; original source positions preserve error attribution across misses.
The reader verifies complete coverage or the selected LIMIT prefix and current
rights before disclosure. WAL rows use bounded full-row decoding. Captured and
relational scans retain their existing predicate paths; compatible borrowed
segment batches have a separate ownership contract.

## Source declarations

A query selects one explicit KV decoder, Table schema or accepted Document
projection with finite execution budgets. General Table declarations bind an
immutable catalog definition and admit up to 128 columns. Finite Table filters,
prepared comparisons and range counts honor binary, `ASCII_CI` and
`EBCDIC_CP037` column collations. Saved source and plan bytes bind the complete
comparison vector independently of logical types and physical codecs; reopening
checks it against the retained declaration. Relational text joins/group/order
and expression collation overrides are unsupported. KV has two explicit
decoders; Document projections retain their independent eight-column bound.
Durable callers upload the finite plan bundle through bounded commands.
Flight exposes a Table subset with primitive int64 output; the adapter verifies
captured query cells before conversion.

KV bytes need an explicitly selected decoder. Document projections read accepted
state, not tentative edits. A declaration fixes names, types and identity; SQL
cannot discover or grant access to an undeclared source. The query cell model keeps
value, null, missing, type error and conflict distinct through Arrow and language
bindings. Do not coerce missing/conflict into null or a successful empty result.

Native query transports do not admit CSV/JSONL sources. Fuze's local Zig
[file-source API](../../../packages/zig/transit-fuze/docs/file-sources.md) supports
bounded discovery/decoding over host-authorized immutable bytes; it does not
acquire files or create a durable query job. Hosts own capture, result presentation
and completion evidence. The
[type and discovery reference](sql/types.md#schema-discovery-and-binding) describes
frozen file bindings, exact logical types and each interface's admission limits.

Each captured source basis names the resource/revision and contract/schema it
actually read. This is not a cross-resource transaction, global snapshot or
promise of an arbitrary historical `AS OF` query. Preserve source evidence with
the result and disclose it in interfaces.

A source snapshot, a storage checkpoint and query progress serve different
purposes. Immutable state roots let a reader keep one data version. Storage
checkpoints preserve recovery evidence; Document checkpoints also preserve the
accepted materialization and its causal/history rules. A captured query records
its own progress and result publications so execution and exact result recovery
can survive worker loss. Having a source snapshot does not remove that query
protocol work.

Native typed plans and the shared native/port codec accept Boolean predicate
programs with up to 64 instructions. They retain null/missing as unknown,
evaluate atoms eagerly in instruction order, and select only true. A determining
Boolean operand does not suppress an evaluated type error or conflict. Programs
share the finite plan's byte budget and continuation identity. Native SQL lowers
NOT, AND, OR and grouping to these programs. All ten SDKs expose typed program
constructors and inspected programs. Local file-query plans share the bounded
Boolean evaluator and retain their own logical schema and source fingerprints;
the [query contract](../../../contracts/UNIFIED_QUERY_V1.md#typed-expressions-and-results)
defines the native program representation and ownership.

## Admission and execution

Compile and validate the plan before submission, with explicit operation and
resource budgets. Query admission is separate from execution and complete result
publication. Current source permission is checked independently from requester
ownership or a gateway's own credential.

Terminal query status retains the original semantic failure code and whether it
occurred during admission or execution. Page, segment and result-byte failures
also retain their admitted limit and required work. Runtime cell and aggregate
failures retain the first failing scanned row, column, expression instruction,
source key and frozen binding identity where that operator has them. Column
names and long KV keys have explicit truncation markers; decoder failures name
the encoding reason and byte counts without copying stored values.

The neutral status and all ten SDKs carry the shared diagnostic envelope beside
the original failure. Its typed facts and recovery actions do not depend on
English text. These values survive exact
retry, cleanup, request retirement and restart; they are not reconstructed by
rerunning the query. Current access to the request resource is still required.
Policy failures distinguish a missing policy, disabled queries, changed policy
revision, a different request/source resource or declaration, and a requested
budget above the policy allowance. Available expected and observed revisions,
resource IDs, fingerprints and budget measurements are retained at the failing
check. Table schema mismatches keep both fingerprints. A later policy/schema
repair or query retirement preserves that evidence.

A terminal failure has no complete result. Correcting the query or its authorized
budget requires a new submission. Infrastructure or transport failure without a
recorded terminal outcome retains the original recovery obligation.

A database can register a Queue executor for a finite SELECT over a current
Table, a join of two current Tables, or a single-partition SQL-row Document.
A native SQL client requests capture with its account token. Before enqueue,
Transit saves the prepared statement, its typed parameters and each original
source frontier. After gateway or worker replacement the client can look up
the same token, inspect progress and read the Arrow result under its current
grants. A join records both independently acquired source cuts in query order.
See the [SQL session contract](../../../contracts/SQL_SESSION_V1.md).

Durable queries over an explicitly selected Query source use the query v1 captured-query path. The requester
uploads and seals the plan bundle, then makes a durable source call. The source
retains a native KV/Document version or an exact direct Table pin, stages Arrow segments through bounded Publication turns,
publishes a complete manifest and returns its reference through the original
reply route. Even an empty result carries its schema and completion evidence.
Source rows remain unchanged by a SELECT, but query bookkeeping and result
publication write durable state. The console defaults to the separate interactive
session profile below; explicit durable callers retain this recovery contract.

A direct Table capture uses an explicit executor principal, pin-operation
identity and expected Table partition/log frontier. Its progress resource can
differ from the Table's catalog resource. Compilation produces an unsigned
description; capture authorization freezes the original caller, selected role,
interpretation, frontier and query route before upload. The worker records
acquisition eligibility before contacting storage. Recovery repeats that
original operation, including after RENAME or schema changes; it never captures
newer data silently. The [typed caller guide](../../../packages/zig/transit-query/docs/unified-client.md)
describes configuration and the prepare/submit/observe sequence.

Captured Table reads use the retained schema and row-identity pages. A complete
primary-key equality can seek the retained index, including composite keys;
the original predicate still determines selection. An absent key completes that
selection without claiming that all Table rows were scanned. Both matching and
empty reads require current source rights.

Result completeness and pin cleanup are separate observations. A completed
result retains its source commitment and checks current source rights even after
the pin is released. A storage outage or current denial leaves cleanup pending.
After credential rotation, `prepareCleanup` authorizes closure of the original
pin separately; it cannot renew the accepted query's read authority. Repeated
cleanup uses saved prepared bytes and preserves the original result and failure
evidence.

A current-frontier capture that has not acquired a pin can close when an
authorized status observation proves its Table definition has advanced. The old
definition cannot become current again. A pin acquired before ALTER still retains
the old cut and requires release; advancing data alone does not close an absent
current-frontier capture. Denial and unavailable observations leave cleanup pending.

Each durable requester runs one active query. Retained queries and results can
grow on disk without loading their complete history into memory. Work is bounded
by pages, operators, batches, upload and active execution; omitting SQL `LIMIT`
does not authorize unbounded resident memory or silently truncate the answer.

Growing delivery uses durable immutable segments and receiver-issued credit.
Digests, ordered segment coverage and the complete manifest establish a result.
A decoded page, transport success or initial status alone cannot establish the
whole answer. See [stream flow control](streams.md#flow-control).

Native query hosts bound source decoding to 1 MiB and logical Arrow encoding to
4 MiB per active step. Exhaustion records a specific query memory-budget failure,
discards the candidate and releases its source pin. It does not stop the source
owner or remove stored rows. Storage and general allocator failures remain
infrastructure errors, including allocation failures in the direct Table HTTP
client. Those failures leave the attempt retryable without advancing the query.
These working-set limits are independent of Table value
and encoded-result limits.

### Private retained Table execution

An explicitly configured query host can run a finite SELECT over one retained Table, KV prefix or Document source
from a sealed request in a named KV. Its worker owns a separate control KV
for the original input pin, ordered logical Arrow pages, terminal counts and
closure. The requester's delegation binds the job, source ordinal, upload
location, statement and limits. For KV, it also binds the exact binary prefix
and source frontier. Rows expose the original typed key and value in binary key
order. For Documents, select a declared SQL row collection or project typed fields from an exact revision. Each output field selects a
causal path or an ordered node. A revision query can expand one causal list into
rows in its retained order. A field can read from the Document root, the current
element or a path inside its map. It can also return the insertion's replica,
sequence and ordinal to identify that element across edits. An empty list yields
zero rows. If the selected path is missing, null, conflicted or has another
type, the worker records a rejection and releases the pin. All fields use the same revision pin and share
the request, byte and traversal budgets. The sealed request
identifies the selection and the signed acquisition fixes the read range and
budgets. A row collection retains the original SQL schema. An explicitly bound
single-source SELECT seals its Fuze plan and typed operands in the upload.
A replacement verifies those bytes against the original source declaration,
frontier, pin operation and schema before reading rows.

A retained relational job can also join a Table to an exact KV prefix. The
request seals the SQL text, ordered source names and execution limits. The
requester signs a separate pin for each source and a read check covering both.
A replacement worker reopens each recorded cut and can reconstruct the joined
result after a Table rename or replacement. Each output page commits against
both input revisions and the current read privileges on both objects. The two
independently acquired cuts form an ordered source vector. A complete result
records that vector with its Arrow schema and row count before releasing the pins.

An installed requester can check whether its job is running, complete,
cancelled or rejected. A worker records rejection when the original Table,
KV prefix or Document can no longer supply its signed frontier, or when
execution exhausts the saved result or work budget. An unresolved acquisition
remains pending. From admission onward, each status request checks current
read rights on every original source, including after cancellation. Opening the result separately verifies its
schema, pages and terminal count.

A native SQL account can submit a parameterized SELECT over one current Table or
single-partition SQL-row Document to its database's registered worker. The SQL
token identifies the accepted plan across gateway replacement. A completed Table
result names its pinned cut. A Document result carries the original collection
receipt, including the declaration, partition and observed position.
[SQL session contract](../../../contracts/SQL_SESSION_V1.md)

An installed requester opens the registered result endpoint with its own
credential and Catalog connection. It signs a read using the original job slot,
source authority and last verified cursor. The service checks current access to
the original database, schema and data object before disclosing the next Arrow
batch. These checks apply after source pin release, name reuse and worker
replacement. A terminal cursor carries the cumulative row count, schema and
source basis. Reading that cursor again verifies the total and returns empty
bytes. A signed cancellation settles against the same job. Save its original
bytes before submission so a replacement can resolve a lost reply.

A worker registration may select its own login role explicitly. The worker
checks the signed login identity and binds the delegated source read to that
credential epoch. Selecting a different role rejects the read.
[Query host](../../../apps/transit-query-host/README.md#retained-table-worker)
· [Direct query component](../../../packages/zig/transit-query-direct/README.md)
· [SDK requesters](sdks.md#retained-result-requesters)

## Finite draft evaluation

A Table workspace can explicitly open a draft generation with one to eight
evaluation intents. The generation freezes its source contract and page, segment
and result-byte limits. While enabled, complete valid edits can admit finite
queries; the browser coalesces edits and retains one accepted query at a time.
Partial SQL and speculative alternatives are not executed. KV and Document draft
evaluation are unsupported.

Admission atomically records an intent with the query's existing call identity.
Retries, edits, reloads and reconnects do not reset the budget; cancellation or
later failure does not refund it. Pause and close stop new scheduling while
accepted work keeps its independent exact recovery and cancellation semantics.
Current authority and source compatibility still apply. The
[draft contract](../../../contracts/QUERY_DRAFT_V1.md) owns the wire and generation
rules; [Board's controls](../../../apps/transit-board/docs/reactive.md#evaluate-edited-drafts)
explain browser enable, pause and saved recovery.

## Recovery and display

Save the exact query submission/recovery identity when the interface supports
it. A lost response may follow admission; a fresh namespace or operation creates
new work. Poll status, resume the same query and read only according to its
completion contract. Preserve denial, incomplete, unknown and terminal outcomes
as separate states.

Paged displays keep one result identity. Verify completeness with bounded memory
and reread the visible page under current permission. Old result references do
not retain grants, extend released pins or reopen expired history. Closing a UI
does not erase accepted queries. Refresh is a new finite query under the
[reactive](reactive.md) budget and coverage rules.

Use the [SQL reference](sql.md), [query compatibility matrix](../../../packages/zig/transit-query/docs/compatibility.md)
and [Fuze package](../../../packages/zig/transit-fuze/README.md) for exact types,
operators and errors. The [retained query contract](../../../contracts/RETAINED_QUERY_V1.md) and
[query v1 contract](../../../contracts/UNIFIED_QUERY_V1.md) own wire details.
General sorting, arbitrary writes and continuous SQL remain unsupported.

## Relational boundary

COUNT(*) counts selected rows. COUNT(column) counts top-level values of any
admitted column type, skips missing/null and rejects type errors/conflicts.
Both return uint64; null/missing still consume the input LIMIT. Checked int64 or
DECIMAL SUM adds the selected values of one declared source.
Those single-source interfaces retain their original cut and operator profile.
The separate [finite relational contract](../../../contracts/RELATIONAL_V1.md)
supports one or two explicitly routed Tables, one inner/left equijoin,
grouping by the [admitted scalar types](sql/relational.md), `HAVING`, `ORDER BY` (`ASC`/`DESC`,
`NULLS FIRST`/`NULLS LAST`), `LIMIT`, projection, COUNT and ordered checked BIGINT or DECIMAL SUM.
SQL declares int64 as BIGINT and UTF-8 as TEXT. Signed integer join keys through
64 bits may have different widths; comparison and routing widen losslessly,
while output columns keep their declared types. Other join columns require
matching types and collations. Text comparison, grouping and routing honor UTF8_BINARY,
ASCII_CI, EBCDIC_CP037, EBCDIC_037_PAD and EBCDIC_1047_NOPAD semantics. Join nulls do not match; grouping
places null keys together and before values. Equivalent text groups retain the
first contributor’s original spelling. Duplicate rows retain their multiplicity.

The SQL service uses `DirectRelationalQuery` over independently retained Table
partition cuts. Tables in one catalog need not share a frontier; repeated aliases
of the same Table share one pin. Each cut records its atomic domain explicitly.
`RelationalQuery` retains the separate native-resource snapshot-vector profile.
Neither vector promises an atomic or causal cross-domain snapshot. Every source's
current rights apply, including empty inputs. The
[console configuration](../../../apps/transit-cli/docs/console.md#finite-relational-queries)
describes interactive execution. Private disk grouping and bounded operator
state have separate resident, spill, work and result limits. Rows remain
incomplete until terminal source/output checks succeed.

The Zig `RelationalCapture` owner provides a separate durable lifetime. An
authenticated call admits a frozen plan and schema vector, retains its data cuts,
and records immutable operator checkpoints and output coverage. The coordinator
owns an independent native progress resource and retains each direct Table
through the original caller's scoped grant. `RelationalResult`
checks the complete manifest, ordered rows, byte counts and digest chain, with
current rights to every source before disclosure. Completion, cancellation,
failure and retirement schedule pin cleanup. Current denial leaves cleanup
pending; separately authorized cleanup can close the original pins after
credential rotation. Explicitly scheduled collection removes publication
chunks in bounded turns while preserving control evidence. The
[captured owner guide](../../../packages/zig/transit-query/docs/relational-capture.md)
defines the host's exact-retry and authorization responsibilities.

Before exhausting a captured result or maintained revision, its typed reader's
`freshness` operation compares the original retained source vector with current
authorized Table observations. Logical row changes make the result stale even
when the schema is unchanged; no-op writes and physical storage work alone do
not. A changed interpretation is reported separately, while denied or unavailable
reads return an error. Different Tables are observed independently. Inspection
starts no computation and does not establish complete output coverage: that
still requires the result reader's checked terminal outcome.

The Station query ABI and port expose explicit catalog configuration, explanation,
repeatable one-row pages and close through the shared
[interactive caller](../../../packages/zig/transit-query/docs/relational-callers.md).
A complete page rechecks all source rights; host loss expires interactive handles.
The [TypeScript](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/sdks/ts/transit-station-sdk/docs/relational.md) and
[Python](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/sdks/python/transit-station/docs/relational.md) SDKs expose
that interactive owner with immutable references and full-width integer and UTF-8 rows.
Board's [relational worksheet](../../../apps/transit-board/docs/relational.md) exposes
the same owner through explicit routes and page controls. Active-session
inspection can recover a browser's lost reference without rerunning the query.
The console does not activate maintained queries. Flight rejects relational
execution. Typed Zig maintained ownership and
complete Table history have their own interfaces below; coalesced invalidation
notifications remain distinct from complete transaction capture.

| Caller | Relational lifetime and operations |
| --- | --- |
| Typed Zig query hosts | Interactive pages; captured admission, recovery and result reads; maintained activation, complete revisions and exact deltas; explicit exchanges |
| Typed Zig application host | Immutable named definitions, separate query authorization and explicit captured/maintained activation |
| Station ABI/port, TypeScript and Python | Interactive explain, open, repeatable pages and close |
| SQL console and Board worksheet | Explicit interactive submission and result pages |
| Flight and other language SDK adapters | Relational execution is unsupported |

Named definitions use the [application-owned interface](applications.md#contracts-and-commands).
Its typed `NamedRelationalPublication` plan saves the complete immutable bundle,
predicted logical reference and one dependency registration per distinct Table.
Explicit registration requires the caller's current source SELECT and computation
metadata WRITE rights. Publication checks current graph membership before
returning the native command; it starts no query. A lost reply keeps the original
plan and operation identities. Registration and native publication have separate
acceptances and require explicit recovery.

Retiring an exact definition prevents new authorization and activation. Retiring
the current name permits reuse with a fresh object identity. Existing accepted
work, result access policy and original attribution remain with their query owner.
Retirement leaves dependency edges intact until separately authorized removal;
an old registration receipt does not restore a removed edge. Resolve uncertain
publication before cleanup. The [naming contract](../../../contracts/NAMED_RELATIONAL_V1.md)
defines these controls and their bounds.

Saved typed requests and cursors require the exact current contract definition;
none of these callers substitutes a fresh query for missing accepted work.

SUM checks overflow in source order, including across pages. Reordering inputs
or combining partition totals can change whether it fails; no parallel reduction
or optimizer rewrite is implied. Worker replacement preserves accepted query
identity and its retained basis within the captured profile, without providing
automatic operator repartitioning. The
[query reasoning](../internals/query-engine.md#relational-correctness-and-data-movement)
explains why source consistency, multiplicity, arithmetic and complete coverage
must be specified together when extending this boundary.

## Interactive sessions

Native key/value Table queries use their ordered primary-key index: equality
reads one key, lower bounds seek, and upper bounds stop the scan. General catalog
Table SELECTs use a collision-safe point lookup for a conjunction containing
exactly one equality per declared primary-key column. Finite `COUNT(*)` also uses
the retained range index for a conjunction of `=`, `<`, `<=`, `>` or `>=`
comparisons on a single-column primary key, without an input limit. Repeated
bounds intersect; an empty interval yields zero only after a complete authorized
read. The original Fuze predicate still determines matching rows. Each range page
and the final count retain the exact source and require current rights; request
exhaustion, cancellation or a missing terminal page cannot yield a partial count.
Row-returning queries, `SUM`, `COUNT(column)`, composite-key inequalities and
additional predicates retain identity-ordered bounded scans. Bounds that cannot
fit the stored key profile also retain the scan. Captured queries keep their
separate equality optimization. Persistent Arrow storage blocks are
separate from the native Arrow batches used for execution and presentation.

The [interactive query contract](../../../contracts/INTERACTIVE_QUERY_V1.md) defines
the leased snapshot, cancellation and bounded output boundary.

The SQL service opens a fresh result and source snapshot for each console
SELECT. Completion releases the underlying read; the logical session retains
its final bounded batch for exact fetch retries. Normal console exit closes the
session. Abnormal disconnection falls back to its lease. A new logical session
does not resume a previous interactive SELECT. This changes
interactive query recovery, not the durability of accepted application state.
Existing callers explicitly requesting durable captured jobs keep their recovery
contract. A session does not require a new durable PID or principal.

Table admission resolves catalog metadata and the complete schema at an exact
resource revision. Repeated metadata lookups share a bounded 64-entry scratch
cache for that observation; eviction fetches the record again. This cache does
not retain permissions across operations. Current authorization is interpreted
using the exact keys requested for that observation, and a fresh check precedes
schema or result disclosure. Table capture and page reads carry the caller's
signed identity and selected role through both the retained data reader and the
current metadata reader. Native SELECT remains required for empty results and
`LIMIT 0`; raw-resource read permission does not replace that Table check.

A named Document revision source exposes a typed projection in SQL. Its
declaration identifies a Document and either a fixed revision or the head at
admission. A query against that name can filter, aggregate or expand declared
list elements. The result includes its revision receipt. Fetching the last
batch again checks the source requester's current access. Capturing the same
statement in the registered Queue preserves its bound values and revision
across a SQL gateway restart. Status and result reads use the source requester
recorded with the original account token.

Interactive execution failures identify the first failing scan row, source column
and operation. Predicate failures include the zero-based postfix instruction;
eager evaluation reports a later failing atom even when an earlier atom would
already determine the Boolean result. SUM reports the intermediate overflow site.
The scan ordinal describes the adapter's actual traversal, including any Table
seek; it is not a stable row identity. When present, Table keys are exact signed
integers, KV keys are bounded hexadecimal bytes, and expanded Document element
identities are `counter:replica`. Truncation is explicit. The frozen plan/source
fingerprint and source revision identify the computation that failed. Stored
value payloads are excluded; KV failures retain decoding reasons and byte counts.

Page, segment and result-byte budget failures identify the dimension, configured
limit and required amount. The console reports already emitted rows/segments and
marks the result incomplete. Current permissions gate enrichment, including
failures computed from cached source rows. Diagnostic construction or disclosure
failure preserves the primary computation error and does not create durable work.
These local witnesses are not saved outcomes for a durable captured query.

Fuze executes outside kernel authority over authorized source reads. Direct
Table reads retain a durable partition pin including accepted unflushed rows.
The SQL service journals acquisition before dispatch and release before cleanup;
its bounded recovery worker closes interrupted requests and earlier-generation
pins under current rights. Denied cleanup retains its record. These pins do not
expire with the native-resource lease described below. An ordinary SQL result
still cannot resume after losing its session.

The native-resource read profile uses signed snapshot requests.
For console connections, execution lives in the shared SQL service. Low-level
Query SDK callers execute in their own process. The authority
does not execute SQL. There are no durable upload, execution-progress or result
publication turns in this profile. Table, KV and Document adapters share finite compiler and Arrow interfaces.
The native-resource snapshot contract provides:

- One explicit source basis per session, bounded plan/buffers/cursor/pins and
  current authorization before disclosure. It is not a global snapshot.
- Idempotent release and a defined completion/cancellation race. Release needs
  no new snapshot slot or durable journal admission; failed acknowledgements
  fall back to the lease.
- A server-enforced lease or deadline for cleanup after a killed client or broken
  connection; cleanup cannot depend on a final packet from the console.
- Complete, failed and canceled result framing. A visible prefix cannot become
  a successful complete answer when the session fails.
- Release on completion/cancellation/expiry, with bounded snapshot accounting.
  Shared verified immutable bytes may be cached, but cached bytes never retain
  permission or resume a previous query.

The authority admits 64 active snapshot slots, at most eight per principal.
Each has a renewable 60-second lease and a five-minute hard lifetime. Expired
slots are reclaimed on bounded snapshot operations, and restart invalidates
tokens. These limits apply to snapshot bookkeeping, not underlying data retention.
Computation stops with the process hosting the query. A failed release falls back to lease
expiry. Current grants, principal epoch and source liveness still gate reads.

With native `snapshot_read`, acquisition combines source/requester metadata,
the fresh cut and initial data. Final current validation can release the snapshot
in the same request. Captured reads and current metadata have explicit separate
bases; a write during data acquisition does not require recapturing the source.
The client requires this capability and rejects incompatible authorities.

Table reads check native database, schema and Table privileges separately from
the source policy. Within one bounded metadata or page acquisition, repeated
checks of the same accumulated privileges may share a verified result. The
acquisition finishes with a fresh native check of all observed requirements;
final disclosure also checks current authority after computation, including
empty results. No authorization decision carries into a later page or statement.
Authority decoration preserves batched immutable-chunk reads and bounded caches.

Source execution keeps bounded Arrow batches, a 64-entry point cache and at most
64 prefetched range entries with a 32 KiB decoded-entry budget.
Document index adapters fetch known immutable Publication chunk keys in groups
of at most eight. Descriptor, chunk length, digest and index commitment checks
still run; missing or invalid data fails instead of becoming an empty result.
Cached bytes are checked against the live lease and current source policy before
disclosure. A failed, interrupted or denied prefix has no successful completion
footer. The native session API retains one bounded batch for fetch retries. Opening a
new session starts new statements. The native session API separately supports
service-owned captured queries against an explicit source binding.
[Workload priorities](workloads.md) and [measured costs](performance.md) explain
the rationale and the shared storage work needed alongside this lifecycle.


## Managed Queue programs

A Queue program declares ordered computation over one input record at a time.
Native cohosted SQL accepts lowered `CREATE DATAFLOW ... FROM QUEUE` statements
against existing resources in the selected database and namespace:

```sql
CREATE QUEUE requests (id BIGINT NOT NULL);
CREATE TABLE outcomes (id BIGINT PRIMARY KEY);
CREATE DATAFLOW process_requests FROM QUEUE requests AS request AS BEGIN
  BEGIN ATOMIC
    REQUIRE request.id > 0 ELSE 'InvalidId';
    INSERT INTO outcomes VALUES (request.id) ON CONFLICT (id) DO ASSERT SAME ROW;
  END;
END;
AUTHORIZE DATAFLOW process_requests AS ROLE CURRENT_ROLE;
ACTIVATE DATAFLOW process_requests;
ENQUEUE INTO requests VALUES (1);
SHOW DATAFLOW process_requests;
```

Console input retains the complete body through its matching `END;`. Inner
instruction and atomic-block semicolons do not submit separate statements.

CREATE parses and type-checks the complete body, freezes native resource
definitions and budgets, and publishes an inactive declaration. It does not
acquire input. AUTHORIZE requires an explicit named role, `CURRENT_ROLE` or
`SESSION_USER`; the selected role must have current dependency rights, including
Queue acquisition/settlement and reads of write participants. ACTIVATE records
the desired active state. Completion of either SQL command does not mean that
an invocation has completed. The database service discovers active programs and
resumes their original work after replacement, using the installed public-data
expression host.

The supported body includes typed LET expressions, one-record SELECT and KV GET,
REQUIRE, IF, atomic KV puts and Table row assertions, Stream/Queue appends and
public-data failure handlers. Each successful atomic block commits through the
native transaction owner. The first committed boundary includes the exact Queue
ACK and a guarded checkpoint; later blocks do not ACK again. A failed block
enters its failure handler only after its original abort is known. A SELECT
returning more than one matching row refuses instead of silently choosing one.
LET bindings take precedence over bare column names in SELECT predicates. Use
distinct local names, such as `requested_id`, when `id` must refer to the row.

`EXPLAIN CREATE DATAFLOW ... FROM QUEUE ...` returns bound resource definitions,
uses and budgets without publishing or executing. `SHOW DATAFLOW name` currently
requires the original publication connection and current metadata access to its
resources plus control KV read access. Its `dataflow` column contains the frozen
declaration and observed control head: selected executor, pending invocation,
checkpoint reference, completed/refused counts and retirement cleanup state.
The counters describe recorded invocations. An active program may retain a
pending acquisition on an empty Queue; cancelling it through SUSPEND or RETIRE
adds a refusal without consuming input. Exact counts do not establish Queue
emptiness or worker idleness.
These are program observations, not finite Table revisions; `SHOW ... REVISION`
and REFRESH are unsupported. Independent-reader and Board inspection of Queue
programs are not supplied by this path.

SUSPEND and RETIRE cancel the saved pending invocation before conditionally
changing control. A lost control race can leave that original invocation
cancelled; it cannot redirect cancellation to newer work. RESUME preserves the
definition and selected executor. Retirement prevents new work and removes
dependency edges after original cleanup. It does not undo committed outputs or
delete the retained definition. Native name acceptance prevents a Queue program
and a finite Table computation from owning the same name.

The installed profile requires a single-partition input Queue and at most 13
resource dependencies. Per invocation it permits 10,000 native requests, 10,000
scanned rows, 1 MiB result and continuation encodings, and 16 MiB retained work,
alongside the native transaction limits. Program syntax retains the shared
64 KiB source, 4,096-node and depth-32 limits; enclosing SQL and saved-record
limits also apply. Effects, protected responses/handoffs, response pages and
whole-program deadlines reject before SQL admission. Source compilation,
migration binding, definition replacement, PostgreSQL/MySQL and standalone
remote gateway execution remain unsupported for this profile. The exact
instruction and recovery semantics are in the
[ordered-program contract](../../../contracts/APPLICATION_PROGRAM_V1.md).

## Managed Table computations

A managed Table computation declares a finite SELECT, an existing output Table,
and a durable control object. The cohosted native SQL service reconciles active
computations after database publication and at startup. It parks after settling
work; a client session need not remain open.

```sql
CREATE TABLE input_values (id BIGINT PRIMARY KEY);
CREATE TABLE projected_values (id BIGINT PRIMARY KEY);
CREATE DATAFLOW projection INTO projected_values AS SELECT id FROM input_values;
AUTHORIZE DATAFLOW projection;
ACTIVATE DATAFLOW projection;
SHOW DATAFLOW projection;
SUSPEND DATAFLOW projection;
RESUME DATAFLOW projection;
REFRESH DATAFLOW projection;
RETIRE DATAFLOW projection;
```

Publication, authorization and activation are separate commands. Activation
completion confirms the control transition; `SHOW DATAFLOW` reports whether the
first result has completed. Its `dataflow` column contains the immutable
declaration, control state/epoch, pending work identity, blocked reason, last
completed revision, row count, source position and common transaction decision.
`EXPLAIN CREATE DATAFLOW ...` validates metadata and budgets without publishing,
pinning a snapshot or running the SELECT.

Recovery keeps the original declaration and admission identity. Staging reserves
ownership before creating declaration or work bytes. The Catalog records the
exact head attachment and fences it against explicit closure. Completed work
closes its original private payload after transaction cleanup; its final progress
and all retained results remain available. Published declarations retain
indefinitely. Replacement
work records use one durable candidate reservation per operation; collection
can reclaim superseded records after its normal fences while preserving the
current record and any pending candidate. This does not expire completed results
or make retirement a deletion request. See the
[managed computation contract](../../../contracts/DATAFLOW_V1.md) for the record
lifecycle and bounds.

Once a revision has completed, `SHOW DATAFLOW projection REVISION 1` inspects
that fixed revision. Its `dataflow_revision` column contains the exact computation,
source and output definitions, schema commitment, source position, row count,
common cut, immutable manifest reference and verified committed decision. A missing
revision fails instead of starting work or substituting the current output.

Both SHOW forms use the public managed-inspection read owner. A separately
provisioned reader can inspect another principal's computation with database
connect, schema usage, control KV inspect/read and source/output SELECT grants.
The original publisher remains attribution; no execution, write or administrative
grant is needed. `transit_query_direct.ManagedInspection.apply` exposes the same
metadata with lossless decimal quantities for human interfaces. Name lookup may
be fenced to an exact computation definition; same-name replacement does not
silently rebind a selected revision. Active control, pending work and the last
completed result remain separate facts. Absence of pending work does not prove
that the output reflects current source data.

The shared Zig `ManagedRevision` reader also streams that revision's retained
rows with caller-owned output buffers and bounded reusable scratch. Its default
consumption limits are 10,000 rows and 16 MiB of encoded manifest/page bytes.
Later output Table writes, refreshes and retirement do not change these rows or
their schema. Current read access to the exact source, output and control KV is
required before disclosure, including buffered rows, empty results and repeated
terminal reads. Definition replacement or DROP can refuse reads even when bytes
remain retained. Closing a reader releases local memory; budget stops, missing
pages and failures never establish complete coverage. SQL revision inspection
returns metadata only; it does not fetch historical rows.

The catalog also enforces these read grants on the retained manifests and pages
themselves. Calling the lower-level immutable-record API cannot bypass them.

This profile accepts one ordinary Table source in the same connection and
namespace as the output. It uses the existing finite relational projection,
filter, grouped COUNT/SUM, `HAVING`, `ORDER BY` and `LIMIT` compiler. Output column names, logical types and
nullability must match the SELECT. Source/output/control objects are distinct;
managed output chaining and multiple managed writers are refused. PostgreSQL,
MySQL and standalone remote gateways do not execute these declarations.

Each successor acquires one serializable common cut of source, output and control
KV. Rows remain private until a single transaction commits the complete output,
checkpoint and revision record. A pending prepared decision can temporarily
refuse inspection with `Conflict`; the service resumes its original work from
a separate durable directory and settles the decision before reading the head. Readers see the previous or new complete Table,
including an empty successor. Source/control conflicts cannot publish a stale
candidate. Interrupted execution resumes its original transaction and retained
cut. It never joins a prefix from one snapshot to rows from another. Suspension
and retirement preserve the last output; retirement also closes dependency edges
once pending work settles. Source definitions are exact: schema replacement
blocks the computation and requires a new declaration.

The output remains an ordinary Table governed by its current grants. Give its
write privileges only to the computation's service identity when applications
must not edit it independently. Inspection and SELECT recheck current rights;
worker ownership and the Authorized state do not grant access. Scope or budget
refusals retain accepted work and the last completed result. Explicit refresh
clears a blocked attempt after its cause is resolved. Deterministic output
constraint failures report `execution_failed` and preserve the complete output
instead of repeatedly executing the same rejected result. Transport uncertainty stays
pending for original recovery.

SQL computations use 16 MiB each for query resident memory, spill and encoded
result pages, at most 10,000 result rows, 1,000,000 execution steps and 10,000
source requests. Immutable declaration/work/result records and revision keys
use paged durable storage and the existing catalog/account quotas. Saved records
keep declaration/work recovery evidence and completed revisions indefinitely.
Candidate result pages and manifests belong to their original transaction.
The direct collector can reclaim them only after an authoritative abort and
complete transaction cleanup; uncertain work remains protected. Each staged
record charges its encoded envelope plus 32 KiB of metadata allowance against
the transaction workspace quota. Retirement is not data deletion.

The consumer is `finite_recomputation`: it can consolidate intervening source
changes into a new complete relation. It does not expose every-change delivery,
net-change streams, incremental arrangements, event time, joins, Stream/KV/Document
inputs, UDFs or external sinks. The existing retained Table history reader is a
separate interface. See the [managed computation contract](../../../contracts/DATAFLOW_V1.md)
and [direct query package](../../../packages/zig/transit-query-direct/README.md).

## Maintained Table revisions

The typed Zig `RelationalMaintenance` owner publishes a complete result for each
recorded Table-history basis, including no-op transaction coverage. It captures
an initial direct Table basis, backfills while later history remains durable,
then advances one eligible logical Table acceptance at a time. Same-Table aliases
share a cut; distinct Tables remain independent, including within one catalog.
Bounded storage-only traversal has a durable cursor and publishes no result
revision. Source vectors record the processing order without a global snapshot
claim. Native query progress is independent of the Table catalog resource.

The owner recomputes each basis with the same finite relational executor and
stages an ordered paired delta against the previous complete result. One commit
publishes the source vector, checkpoint, result and delta coverage together.
Until then, readers retain the previous revision. A semantic failure records the
failed successor and stops advancement; later input cannot skip that failure.
Missing history or a changed schema requires explicit rebuild under a new query
identity. Current source rights remain necessary even for noncontributing inputs.

Activation and wakeups are explicit authenticated host operations. The owner does
not supply a background daemon, automatic SQL activation, or an event-time finality
claim. Its direct retention grants, workspace/state budgets and cumulative
retention costs are described in the
[maintained caller guide](../../../packages/zig/transit-query/docs/relational-maintenance.md).

`RelationalRevision` reads full revisions or deltas against an exact previous
manifest. A partial delivery cannot replace the consumer's relation. After
terminal coverage validation, save its position atomically with applying the
complete transaction. Resume requests the next recorded revision; pending keeps
the old position, and a mismatch requires explicit reset. Cancellation or failure
preserves previous complete results and schedules closure of the original history
leases; retirement makes results unavailable. Cleanup progress remains separate
from result completion. Every read rechecks current policy and source rights,
including after source leases close.

## Explicit query exchanges

Typed Zig hosts can route frozen source rows into logical partitions and stage
them in bounded segments. Receiver and producers have explicit PIDs and separate
resources under the same authority, independently of the Table catalog owners.
Workers use their own credentials and original-caller grants for exact retained
cuts. These borrowed reads confer no acquisition, history advancement or cleanup
permission; the coordinator owns the source leases.
Each accepted segment has a receiver-owned copy and an exact deduplication
identity. Consumption separately indexes its rows and returns credits. Every
partition, including an empty one, must publish and consume terminal coverage
before execution can read the exchanged source.

A maintained successor requires a new exchange bound to its exact source vector.
Attaching incomplete coverage or an exchange from the preceding revision leaves
the query unchanged. Retiring the live request publication does not revoke an
already accepted computation's retained request. Explicit query retirement
releases that dependency and makes its results unavailable.

The native paged row index restores original source order, so different delivery
or batch schedules preserve the existing join and checked-SUM semantics. Current
source rights apply during staging, consumption and execution. Hosts supply
placement, scheduling and combined operator/exchange budgets; these primitives
do not provision an automatic runtime controller or grant execution authority.
The [typed host guide](../../../packages/zig/transit-query/docs/relational-exchanges.md)
defines the operations and links their concrete qualification limits.


## Queries in a Table transaction

An explicit [Table transaction](sql/transactions.md) fixes one common cut and
private workspace revision for its finite Table reads. Reads see that transaction's
provisional changes; their observation names the handle, acquired cut, source guards
and exact private revision. A complete query result does not establish transaction
commit. Savepoint controls, later private statements and closure invalidate earlier
private cursors, including buffered repeats. Current permissions govern each
subsequent disclosure.

Ordinary multi-source queries outside a transaction retain their declared
independent-source observation. Captured queries and native KV/Document sources
cannot join this local Table transaction profile.

# Board OpenAPI reference

Board exposes private system inspection and separately enabled finite query
workspaces. Its [OpenAPI specification](../../../contracts/transit-board-v1.openapi.json)
is generated from the Board public types; the operation and schema reference
below is rendered from those exact bytes.

## Deployment discovery

`GET /api/v1/deployment` returns the current definition, native profile, realm
and independent configured-feature flags for catalog, SQL, relational, query,
reactive and application access. It requires the same private deployment and
Host/Origin boundary as other Board routes. It reads local configuration without
contacting upstream or disclosing credentials, account names or endpoints.
Configuration is not authorization or health: each feature still checks its own
current upstream permissions. `/api/v1/capabilities` remains an authorized native
inspection read. Failure of that read does not disable an independent SQL or
catalog connection.

## Computation inspection

`POST /api/v1/computations` adapts the shared managed-computation inspection owner.
It uses the configured catalog identity and accepts a definition identifier,
namespace ID, computation name, nullable expected computation definition and
nullable positive revision decimal string. Its request ceiling is 4 KiB and its
response ceiling is 256 KiB. Counts, epochs, positions and content sizes use
lossless decimal strings.

A current read returns exact source/computation/output definitions, declared SQL,
current control observation and nullable last verified completion. A revision
read returns that exact retained completion with a null current observation.
Completion includes row count, original source position, schema/manifest content
commitments and verified common transaction decision. The current output Table
is a separate dataset; it is never substituted for a missing retained revision.
Missing selections return 404, changed definitions return 409 and denied reads
return 403. Unsupported/unconfigured catalog access remains `QueryDisabled`.

The signed upstream owner requires current source/output SELECT and control KV
inspect/read rights in addition to database/schema access. It verifies the
original publisher's declaration and actual transaction decision independently
of the reader's principal. Inspection opens no SQL result, fetches no result rows,
acquires no retention pin and starts no publication, control or recovery work.
The [managed computation contract](../../../contracts/DATAFLOW_V1.md#independent-reader-metadata-inspection)
owns authorization, provenance and native work bounds.

## Station actor inspection

`POST /api/v1/station/actor` reads the actor at a PID and a declared control
KV. Supply the current contract definition, a decimal PID and either the exact
KV interpretation or its namespace and name. An optional actor digest binds the
request to one declaration. The configured workbench principal needs process
inspection, database connection, schema usage, control KV inspection and read,
and inspection of each selected Queue and Stream.

The response identifies the declaration, its data objects, the native activation
generation and position, the control row revision, pending turn phase and input,
and the retained and next offsets for inbox, journal and outbox. Each log has its
own observation position. The Queue roots report scheduled items, active leases,
blocked items and terminal items at that position. Supply an optional decimal
`inbox_offset` or `outbox_offset` to inspect a retained item's disposition,
attempt count, lease epoch, recorded deadline and dead-letter destination.
A recorded lease can expire before inspection. Supply `journal_group` to observe
that group's generation and committed next offset with the journal cut. Its lag
is the distance to the observed tail. An unassigned group has no progress.
Board clears a prior result when the selection changes or a fresh authorized
observation fails.

### Exchange outcomes

`POST /api/v1/station/capture` reads an Exchange by its process PID, capture
ID and declared state KV. The KV selector accepts the exact interpretation or
its namespace and name. An optional expected digest selects a specific capture
declaration. Use decimal strings for the PID and capture ID.

The response includes the captured request and transcript coverage, first
failure reason and prefix, caller hold, terminal status and disposition. When
the owner has attached the original Queue source, the response also gives its
native effect and attempt identity, phase, reconciliation deadline and
observation position. The capture head revision and native position identify
independent observations. An observed disposition requires the original native
result commitment to match the capture. The configured reader needs read
access to the declared state KV and member Stream, and inspection of the
process. Board rechecks the reader's policy revision before disclosure.

Open the process's Station tab and enter the capture state KV and capture ID
under **Exchange capture**.

## Catalog and logical statement results

`POST /api/v1/catalog` exposes read-only public catalog operations: description,
bounded namespace/Table/resource discovery, an exact Table definition and
registered dependency pages. Its `storage` action takes an exact prepared Table
binding and reads current storage facts using the configured catalog identity,
without a relational workspace or SQL query. It checks the current connection,
name and interpretation before disclosure; revoked reads and changed bindings
fail. Its `history` action inspects a supplied retained
catalog: namespace/name lookup, bounded Table listings, exact source schemas and
physical-definition or row-placement coverage. Row placement requires SELECT;
definition coverage requires metadata rights. It cannot acquire, release or
advance retention. Table metadata visibility follows current ownership or any
Table privilege; there is no independent metadata-only grant. Configure Board
with a read-only SELECT subject. A separate non-SELECT writer's metadata
visibility does not authorize Board row placement or justify giving Board writes.
`POST /api/v1/sql-read` adapts the shared SQL client's
generated `ReadWorkspace` contract: describe, run, observe, next-window and close.
Both require same-origin JSON requests and explicit service-side configuration.
The browser receives no SQL account secrets or native signing key.

The catalog’s `document_collections` action returns published partitioned
Document collections visible to the configured catalog identity. Each entry
identifies the collection by name, object, exact definition, profile and
partition count. The `document_operations` action shows pending declarations
owned by that identity, with the original operation and initialized partition
count. Both actions take a namespace and an optional decimal `after` cursor.
Each page reports its observed catalog partition and next LSN. Follow `next`
even on an empty page. Board rechecks current grants on every page.
The `document_head` action selects a published interpretation, partition
ordinal and nonzero 16-byte Document ID in lowercase hex. The signed head
observation includes the policy revision and the accepted cut or deletion
tombstone. An absent head and bounded partition recovery are distinct.
The action reads current metadata without acquiring a retention pin.

The catalog's `definitions` action reads accepted view, property-graph and
foreign-layout interpretations through the same owner. It supports current and
historical lookup, exact revision inspection, and pages of at most four definitions.
The retained-definition inspector shows logical schemas, source identities and
typed mappings or decoder layouts. Reading a definition neither executes its
computation nor fetches a provenance URI. See the
[interpretation contract](../../../contracts/CATALOG_DEFINITIONS_V1.md).

Run uses typed prepared-statement admission and refuses mutations, commands and
unbound parameters even if its configured account can write. Results preserve one
logical schema, exact cells, observation and terminal count across physical
batches. Up to four readers and 100 rows per display window are retained; metadata
windows may be smaller to preserve their disclosure scope. Requests are limited
to 2 MiB, value allocations to 2 MiB per window and SQL-read replies to 4 MiB.
Current authority is rechecked before every disclosure, including repeated and
empty terminal windows. Limits, failures or closed readers cannot establish
complete coverage. Reader IDs do not create per-viewer sessions.
`UnsupportedQuery` replies preserve the native SQL rejection cause and structured
diagnostic; when no structured diagnostic exists, Board includes the SQLSTATE.
This evidence does not authorize retrying or restarting the statement.

`POST /api/v1/workbook` adapts the shared SQL client's `WorkbookWorkspace` and
its generated `WorkbookRequest`/`WorkbookResponse`. Actions describe limits,
validate a draft without executing, open a finite session, evaluate selected or
affected cells, inspect the original sequence, observe an exact result window,
and close. Two sessions each admit four single-input SELECT cells, 32 cell
evaluations, five minutes, 10,000 rows per relation and 16 MiB of retained relation
allocations. Eight source readers per session bound current/earlier input
lifetimes separately from explicit SQL readers and their native client reserves.
Requests remain 2 MiB and responses 4 MiB. Work uses complete typed relations,
never displayed rows. Cycles and missing inputs block admission. The reserved
quoted relation identifier `"workbook.name"` cannot fall back to the catalog.

The shared owner supplies exact input bindings and original source observations;
independent cell evaluations are not an atomic snapshot. It revalidates current
rights before cached reuse or disclosure, including terminal and empty outputs.
Denial clears retained outputs. Increasing sequence numbers fence original
attempts; a lost reply permits status observation, not implicit resubmission.
There are no durable catalog mutations, source-follow or assistant requests.
See the [shared workbook owner](../../../packages/zig/transit-sql-client/README.md#temporary-workbook-relations)
for syntax, allocation ownership, retry and cleanup contracts.

See [data workbench configuration and lifecycle](../../../apps/transit-board/docs/workbench.md)
for source-definition checks, expiry and cleanup. Existing query, Live and
relational contracts below remain separately configured operations.

## Access boundary

Every reachable viewer shares the configured upstream inspection identity.
Board has no viewer access keys or sessions. Place it behind the private deployment
boundary; a reachable listener is not per-user authorization. Upstream Transit
still enforces the inspection principal's current read-only grant on each read.

An optional query workspace uses a different explicitly configured identity and
publishes query requests through its own public contract. The opt-in application
editor also has a separate operator identity. Neither grants mutations to the
inspection identity. See [Board configuration](../../../apps/transit-board/docs/configuration.md).

The query workspace's `inspect` request accepts `DESCRIBE`, `SHOW TABLES` and
`EXPLAIN SELECT` through the shared [SQL inspection owner](../../../contracts/SQL_INSPECTION_V1.md).
It returns current metadata within the configured source scope, separate from
compiled query bundles or submitted results. It creates no query or snapshot.
The worksheet's Run action retains its explicit SELECT submission interface.
An Atlas query entry identifies the worker's progress resource; a declared
worksheet binds its data source. Direct Table data and query progress can have
different resource IDs. SQL inspection, suggestions and result source evidence
refer to the data declaration, while query recovery retains its execution route.

Resource-entry inspection interprets a typed Table head only when its current
format, object key and resource identity agree. It reports the recorded head
revision, row count, pending operation, retirement state and immutable schema
publication reference. It does not infer column names or decode application rows
from that head. Use authorized catalog inspection for column definitions. Query
record inspection reports the current request and execution records, including
their result references and attributed failures. Every lens retains its source
PID, resource, key and observed revisions; current read revocation removes access
to that evidence as well as to ordinary entries.

The query API's `compile` request also accepts an explicit neutral `parameters`
array and delegates to the shared [parameter compiler](../../../contracts/SQL_PARAMETERS_V1.md).
It returns an ordinary owned bundle after current source and budget checks;
compilation does not submit it. Invalid parameter indices, counts and types
return a bad-request response. The separate `sql_capabilities` request reports
local parameter support and grammar bounds. The worksheet has no parameter-entry
form; existing SQL drafts continue to use ordinary compilation.

The query route accepts at most 2 MiB of JSON per request, including a complete
hexadecimal query bundle. Replies are bounded to 1 MiB. A result page contains
at most eight rows and 128 columns with complete logical descriptors, nullability
and optionality. The browser checks recursive shape and value limits before
presentation, displays exact numeric values and typed nested cells, and preserves
the immutable source cut separately from its contract and schema. JSON values
remain text with exact numeric lexemes; they do not become JavaScript numbers.

## Relational queries

The separately configured `POST /api/v1/relational` route exposes the shared
interactive Table query owner. Its typed request wraps capabilities, metadata-only
explanation, open, one-row page and close. A `describe` request reads configured
catalog routes, the same host's active query reference/current ordinal and
pending recovery under current source rights. Open saves complete source
bindings and accepted positions; a private service journal preserves original
pin requests before dispatch. `recover` explicitly closes the matching original
query's pins after interruption. Inspection advances no execution and reruns
no lost work.

The dedicated recovery screen's [relational worksheet](../../../apps/transit-board/docs/relational.md)
distinguishes draft, proposed plan, captured source vector and incomplete/complete
output. Run is explicit; editing creates no query. The route admits 16 KiB JSON
requests and returns at most one 128-column row, with a 256 KiB browser response
limit. It uses a separate configured principal and one active session shared by
this instance's viewers. A browser reload can inspect that session; a Board
restart loses its executor and exposes the original retention for explicit
cleanup. New work waits for that cleanup. Current rights apply to repeated pages
and terminal coverage.

## Query diagnostics

Error responses carry the finite `err` identifier and a nullable
[`diagnostic`](../../../contracts/DIAGNOSTICS_V1.md) envelope. Query compilation and
inspection preserve the original compiler subject, source span, parameter sites
and expected/actual types. Read, preparation and submission failures describe
that attempt separately from the saved query's outcome. Unknown submissions
retain the exact native sequence and recovery guidance; diagnostics never cause
automatic submission or replace frozen work.

HTTP presentation follows the shared semantic category after specific native
inspection dispositions. Invalid syntax/bindings and unsupported query profiles
return 400; conflicts and incompatible lifecycle operations return 409. Current
denial returns 403 and unavailability returns 503. Invalid remote result evidence
returns 502; an invalid locally supplied frame remains 400. Internal failures
return 500. An unknown submission always remains 503 with its exact recovery
identity. The diagnostic's stable code supplies the specific reason.

A native `TableDefinitionChanged` response reports
`inspection.observation_changed` and permits a fresh observation. It does not
establish an empty Table, complete a previous read or restart a saved query.
Results from the earlier and newer definitions remain separate.

The worksheet displays the semantic message, byte location, exact counters,
provided or unavailable facts and permitted recovery guidance. Saved query
failures and Live draft failures use the same display. Current denial clears
protected source/results and prior diagnostic detail while preserving exact
recovery intent. Detail is returned to the authorized caller; telemetry records
only the finite error identifier.

The browser query client retains owned detail on `QueryError.diagnostic` and
flags invalid optional detail with `diagnosticInvalid`. It checks the generated
shape, current definition, byte/encoding/number bounds, evidence consistency and
recovery targets. Invalid detail cannot replace the primary HTTP status/code or
change the retry policy. Error messages used by ordinary logging contain only
the finite identifier; caller-facing views explicitly render the detail. Other
inspection reads preserve their own semantic code for current denial, changed
cuts, reclaimed history, unavailable resources, replay gaps, coverage mismatch,
invalid capture, protocol mismatch and inspector capacity. A failed inspection
reports no complete observation and never changes the outcome of earlier work.
Read retries and fresh observations remain separate from signed-command recovery.
Errors before selecting an inspection route may have no diagnostic envelope.

## Read evidence, not assumptions

Reads are paged and carry their observation basis. A source association is not
a foreign-resource grant. A recorded result manifest is not proof that all
segments remain readable. Retained gaps, current revocation and unavailable
sources stay visible; Board does not decode arbitrary application values.

The specification covers its declared inspection/query routes. Optional private
reactive and application adapters have their own
[reactive client](../../../contracts/REACTIVE_CLIENT_V1.md) and
[application](../../../apps/transit-board/docs/application.md) contracts. They are
not silently added to this OpenAPI surface. Read [Board concepts](../guides/inspect-board.md)
for the distinction between implemented interfaces and reviewed UI proposals.


Current query execution and request lenses retain the source-owned `failure`
code, stage and any budget dimension/measurements. The optional query workspace
status exposes the same neutral object. Observing these fields still requires
current access through the relevant inspection or query identity; the lens does
not fetch source payloads to enrich a failure.

HTTP/RPC metadata and the allowlisted Exchange failure record expose the original
capture cause, operation/input, original phase and sealed prefix. These fields
come from the atomic first closure, survive worker replacement and remain distinct
from native effect settlement. A replacement with no admitted cause says that it
was not recorded. Board checks the resource/writer/exchange basis, displays the
original cause and directs inspection of effect settlement and connector policy.
It does not read captured bodies, destinations or credentials to enrich errors.

Inspection failures distinguish unavailable transport, incompatible definitions,
invalid resource responses and inconsistent retained exchange evidence. Known
query failures retain their shared semantic codes. Current native denial and
lifecycle evidence take priority. Every failed inspection remains an incomplete
read: it cannot authorize resubmission, cancellation or repeating external effects.

## Storage inspection

`GET /api/v1/storage` projects the signed native `storage` read. It requires the
configured identity's current realm-wide, read-only inspection grant. PID-scoped
grants cannot disclose paths or installation-wide counters. The response owns
its absolute data-root text and reports physical allocation admission, direct
request allocation budgets and volatile maintenance activity. Null means the
owner cannot supply a fact; it is distinct from zero. Paths that cannot be
represented as at most 4096 UTF-8 bytes are unavailable.

These live counters have independent observation times. Accounted storage is a
conservative admission counter, not filesystem free space. Request allocation
excludes stacks, sockets and filesystem caches. Maintenance counters reset when
the owner restarts; durable Table frontiers remain the direct Table storage
operation's responsibility. The Operations view polls this read and clears its
observation on failure or lost visibility. It starts no maintenance or data work.


The catalog storage action and configured relational workspace share the same
Table read composition. The relational workspace also accepts the read-only `storage`
request with a configured catalog route and exact prepared Table binding. It
uses the signed direct Table storage operation, checks the current name and
definition, and applies the workspace identity's current object permissions.
This identity is separate from Board's node inspection identity. The response
contains exact decimal strings for positions, row/byte counts, history floors
and maintenance targets. The backlog is bounded to 1024 inspected current rows;
`pending_complete` distinguishes a full count from a prefix. These are current
independent facts, not the proposed query's snapshot. The read neither opens a
query nor writes its pin journal. The proposed-plan view exposes this read per
source and clears the displayed facts on read failure or lost visibility.

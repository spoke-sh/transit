# 32. Board reimplementation and data-first workbench

[Roadmap](README.md) · **Status:** In Progress

[Design](#design) · [Delivery](#delivery-checklist) · [Acceptance](#acceptance-checklist) · [Evidence](#delivered-scope-and-evidence)

## Outcome and scope

Deliver the installed Board workbench over shared public data, query and policy operations.

**Next delivery:** Finish R3 computation inspection and the installed R4 sequence; retain workbook persistence, shared serving and R5 dependencies.

**Planning review target:** 2026-12-11. Set or revise the completion forecast
after reviewing the next delivery unit, its blockers and the remaining acceptance
work. No implementation completion date is asserted by this documentation review.

## Design

### Shared serving handoff

[M13 declarative serving](13-declarative-serving-and-reactive-dataflows.md) owns
the shared API/subscription capability and migration of Board's handwritten
serving surface, assets and standalone executable/package to `transit server`.
Board consumes those public operations with its read-only inspection grant and
separately scoped workspaces. Its frontend owns presentation and interaction;
screens, themes and renderer declarations are not platform requirements.

This milestone retains the workbench design and broader catalog, workbook,
lineage and collaboration journeys. Preserve its implemented frontend and
qualification evidence while migrating the backend; package retirement does not
complete the workbench, and workbench delivery must not create another API owner.

### Planned source and build inspection

Consume [M12's source-to-SQL model](12-application-modules-compilation-and-testing.md)
when its compiler and public inspection contracts are available. Present recursive
`.transit` module/target dependencies, resolved package provenance, emitted SQL
and source-mapped diagnostics through shared owners. Keep source modules distinct
from catalog schemas and deployed instances. Board must not invent another build
language, resolve dependencies differently or treat a successful build as applied
SQL. Existing explicit administrative submission and scoped Live read execution
retain their separate authorization and observation boundaries. Qualification
must show that source edits/build previews do not implicitly apply migrations.

### Accordion and reactive workbook design

**Status: bounded implementation delivered; full milestone qualification remains open.** Design
source basis: `796599b58`; implementation starts at merged `bf78566a8`. The reviewer retains Catalog's overall direction and Operations'
data, requests a folding root layout, removes the long temporary-session paragraph,
and wants SQL cells to recalculate their dependents as the draft changes. They
selected an interactive design study before production changes and separate
Inspector/Assistant tabs in the right pane. [D5](../design/board-data/D5.md) owns
the interaction model, figures, alternatives and open decisions.

The implemented root has an expandable left activity/object rail, one persistent
central surface and an independently expandable right context pane. Catalog,
Workbook and Operations remain first-class destinations. The same observation
owners supply their grids, diagrams and Inspector. Folding, selecting a tab and
resizing are presentation transitions, not execution events. Operations' original
inspection and recovery paths remain reachable.

The implemented workbook is a temporary graph with stable cell identities, compiler-
resolved relation dependencies and distinct draft, execution and output state.
An edit invalidates the changed cell and its descendants immediately. In a visible,
enabled finite Live session, debounce/blur coalesce into one evaluation of the
latest valid candidate. Downstream work binds exact upstream complete relations;
unrelated cells do not rerun. Previous completed output remains visibly earlier.
No display window is substituted for a complete relation or independent source
vector relabeled as an atomic snapshot.

The long notice is replaced with compact Unsaved/lifetime detail and explicit
discard handling. The shell retains temporary drafts across activity navigation,
pauses Live while inactive and revalidates original results on return. Closing the
workbook discards its drafts and releases its session; reload remains unsaved.
Saving drafts through Documents remains the separate L2–L5 scope below.

The delivered relation profile uses the shared SQL client and Fuze parser: named
single-input SELECT cells, chains and branching, projection/scalars/predicates,
LIMIT, COUNT and SUM. Each downstream input is a verified complete typed relation,
with 10,000 rows per relation, 16 MiB retained value storage per session, four cells,
32 cell evaluations and a five-minute lifetime. Multi-input joins/diamonds, grouping,
source-follow and durable computation promotion remain outside this profile.
Quoted `"workbook.name"` references are resolved by the shared owner; no hidden
Tables, browser SQL rewriting or JavaScript query execution is introduced.
Current behavior and exact limits are owned by the
[workbench guide](../../apps/transit-board/docs/workbench.md),
[Board API](../handbook/reference/board-api.md) and
[shared SQL client](../../packages/zig/transit-sql-client/README.md#temporary-workbook-relations).
Executed coverage, source revisions and retained failures are recorded in the
[qualification account](../history/qualification/interfaces.md#accordion-plane-and-finite-workbook-relations--2026-11-03).

### Local connections and Document persistence plan

**Status: L1 merged in [PR #335](https://github.com/spoke-sh/transit/pull/335);
Document prerequisites and persistence remain follow-up work.** Original planning
source basis: `ffbf2e9b12dceca856000faf15eebbc252ae580c`. The baseline table below
describes that planning revision; current automatic local access is documented
in the [workbench guide](../../apps/transit-board/docs/workbench.md). The remaining
proposal establishes no new runtime behavior or executed proof.

Make the Board started by `transit server` useful with the installation's local
data account immediately. Store saved workbooks, preferences and explicit
connection profiles in Transit Documents. Users should not assemble a second
connection file to inspect the database they just started, and Board should
exercise the same public data operations as other Transit applications.

This proposal changes the earlier explicit-only local connection policy. It
also separates saving ordinary workbook drafts from publishing retained results
and consistent investigations. The latter keeps its M29 dependency. The dated
delivery records below remain evidence of their original profiles. The plan adds
L0–L5 below to the implementation sequence; R2's remaining acceptance checks,
R3–R4 and the other full-milestone obligations remain open.

#### Planning baseline and the missing integration

| Boundary | Current implementation | Required change |
| --- | --- | --- |
| Local Board startup | [`server/Board.zig`](../../apps/transit-cli/server/Board.zig) generates the inspection bootstrap and passes nullable `board.workbench_file` | Derive local data connections from the managed installation; retain the narrow operational inspector internally |
| Local SQL | [`SqlSettings.zig`](../../apps/transit-cli/server/SqlSettings.zig) defines the managed `local` peer account; [`Discovery`](../../packages/zig/transit-sql-client/src/Discovery.zig) identifies its private socket and instance | Connect Board through the existing Unix socket and shared SQL client, without requiring another listener or password account |
| Catalog reads | [`Workbench.zig`](../../apps/transit-board/Workbench.zig) composes `DirectCatalogRead` with an explicitly supplied native data connection | Have the supervisor supply the managed account's exact catalog/branch/role binding through bootstrap, with the same public read checks |
| Browser SQL | [`ReadWorkspace`](../../packages/zig/transit-sql-client/src/ReadWorkspace.zig) and [`Executor.read`](../../packages/zig/transit-sql-client/src/Executor.zig) enforce typed read-only admission and bounded results | Preserve those owners; saving a workbook is a separate typed data mutation, never permission to execute its SQL |
| Workbook state | The [workbench guide](../../apps/transit-board/docs/workbench.md#workbook-and-results) describes four temporary cells discarded on navigation | Add durable identity, accepted revisions, explicit Save/Open and exact save recovery through Documents |
| Document storage | [Direct partition components](../../packages/zig/transit-storage/docs/document-partitions.md) implement bounded recovery and a causal map-tree slice; the [installed Document API](../handbook/reference/documents.md) still uses Station | Qualify the necessary public direct Document lifecycle with M7 before adding durable Board consumers; component availability alone is insufficient |

`workbench_file` currently contains connection settings, not saved workbook
contents. Both the manual connection setup and the absence of durable workbook
data need work, with independent delivery gates.

#### Proposed local connection and authority model

1. The local supervisor selects the existing managed `local` account and its
   current role, database, catalog and branch. It supplies a typed bootstrap to
   Board after the account binding is available. SQL uses peer authentication
   on the private Unix socket; catalog reads use the corresponding public native
   data binding. No root/installer key or arbitrary account search is involved.
2. Catalog and SQL use one logical data authority. Their transports can remain
   separate internally. The existing operational principal remains restricted
   to its inspection contract. Board neither borrows a native command sequence
   from another process nor implements an independent credential registry.
3. The managed local account can have broader rights than the Workbook read
   adapter exposes. SQL still passes through typed read-only admission. Writes
   to Board-owned Documents use explicit application operations and the current
   data account; they do not grant generic DDL/DML to the Workbook endpoint.
4. Local deployment deliberately shares that account's authorized data with
   viewers admitted to Board. A browser is not authenticated as an individual
   OS user: peer authentication identifies the Board process. Document owners
   and preferences are scoped to the data account/deployment until a separately
   qualified viewer identity exists. Preserve Host/Origin and private exposure
   checks. Remote deployment authority remains explicit.
5. Current grants remain authoritative for every read and save. Starting Board
   must not add SELECT grants to every Table or restore revoked credentials,
   roles or resource access. Newly created Tables become visible according to
   the existing account policy, without a Board grant-reconciliation loop.

Keep a minimal bootstrap boundary for locating/authenticating to Transit and
configuring the listener. Existing installation identity, secret references and
generated child-launch inputs remain owned by the server. They must contain no
workbook content, authoritative preference state or duplicate profile database.
Board cannot discover the database holding its configuration without this
initial endpoint/identity. Derive the local connection; use a conventional
catalog namespace to discover application data after connecting.

Define a typed local/explicit/disabled data-access selection in the existing
server settings owner, defaulting to local when the managed local SQL service
is enabled. Freeze its exact spelling in L0. Explicit selection names a stored
profile; standalone Board receives a minimal connection to the Transit instance
holding those profiles. Disabling local SQL does not silently re-enable it or
select a stronger account. Missing/disabled, starting, denied and unavailable
remain distinct states. An unready data connection must leave Operations usable.

#### Transit-owned application data

Use a conventional Board namespace, proposed `_board`, in the selected catalog.
Names locate declared objects; stable object and Document identities bind all
subsequent work. Validate application ownership and schema before adopting any
existing name. A collision or incompatible definition is an observable failure.

| Declared data | Identity and content | Publication and access |
| --- | --- | --- |
| `workbooks` DOCUMENT collection | One logical Document per workbook; stable cell IDs, ordered cells, SQL/narrative text, title and logical connection selection | Explicit create/save/rename/delete through public Document operations; accepted revision and current owner policy govern disclosure |
| `preferences` DOCUMENT collection | One Document per data account and preference scope; layout/theme and last selected workbook identity | Bounded updates through the same caller; no per-browser identity inferred from a shared account |
| `connections` DOCUMENT collection | Explicit profile identity/revision, endpoint and scope descriptors, account selection and credential references | Profile management requires its own current authorization; reading a profile never grants data access or permission to use a referenced secret |

The derived local connection requires no stored connection profile. Resolution
of an explicit profile rechecks deployment eligibility and credential use before
opening a transport. Ordinary workbook writers cannot turn a profile edit into
an arbitrary outbound request or a stronger service identity. Do not persist
secret bytes, SQL session handles or live reader cursors in these Documents.

Use Document's paged logical directory for listing workbooks and bounded reads
within a workbook. Do not require a separately authoritative Table index or an
atomic cross-resource transaction merely to save one Document. Any later search
index is derived, independently attributed and rebuildable.

Declare these resources through the owning public catalog/application lifecycle.
The supervisor performs one recoverable installation operation, recording its
original identities and receipts through existing lifecycle owners. A restart
resumes that operation or observes its accepted result. Missing or dropped data
after completed installation must not be recreated automatically. Headless
operation and temporarily disabling Board preserve application data. Default
history remains unlimited; deletion, retention and physical reclamation remain
separate public operations. Basic catalog/SQL access does not depend on these
resources being installed or writable.

#### Save, concurrency and result semantics

Define an application workbook schema and typed create/list/read/save/delete
operations before browser integration. Put the reusable schema and operation
composition in a real shared Zig library, proposed `transit-workbench`, with
its own manifest, direct dependencies and non-browser checks. It uses public
catalog/Document/SQL clients and owns application validation only. Storage,
authorization, mutation acceptance and recovery stay with those existing owners.
Generate browser declarations and runtime validators from shared public types.
Extend the owning [Document contract](../../contracts/DOCUMENT_V1.md),
[SQL session/result contracts](../../contracts/SQL_SESSION_V1.md) and
[installation contract](../../contracts/APPLICATION_INSTALLATION_V1.md) only where
their public semantics change. Keep the workbook's application schema outside
kernel types; reuse [SQL result evidence](../../contracts/SQL_RESULTS_V1.md).

The initial persistence profile saves drafts explicitly. A new workbook starts
unsaved; Save publishes a revision, Open reads an accepted revision, and editing
marks the local draft dirty. Run remains an explicit finite SQL action and can
operate on an unsaved draft. Saving, reopening, changing preferences or resolving
a connection never runs SQL or repeats a previous statement.

Select Document's `versioned` profile with an expected base revision for the
first saved-workbook implementation. A conflicting save preserves both the
accepted revision and the unsaved draft and requires explicit resolution. No
last-writer-wins overwrite or automatic collaborative merge is proposed. Require
this conditional-update behavior in the shared Document owner; a browser-side
revision check cannot establish it. Later collaborative text can consume the
qualified causal profile without duplicating merge semantics in Board. Its
immutable profile needs a separate declaration or an explicit supported migration;
existing versioned Documents cannot be silently retagged.

Each save binds a stable workbook ID, application schema definition, expected
revision, client operation token and canonical change bytes. Admission retains
the candidate and original operation durably before acknowledging acceptance.
Repeated identical tokens recover that operation; changed bytes conflict. After
a lost response, observe/retry the original save. After browser or Board loss,
an authorized bounded lookup by workbook/account must discover accepted pending
work and its original receipt. Add any missing lookup/recovery operation to the
shared Document/client owner before promising this behavior. Unsent browser edits
remain unsaved; no local-file or browser-storage recovery database is introduced.
Expose dirty, saving, accepted/pending, saved, conflicted, denied and unknown
outcomes distinctly; only an observed committed revision establishes Saved.

The first saved schema contains drafts and presentation preferences. Live rows,
interactive cursors and current execution handles remain transient. Durable
execution/result attachments require M29's public reference, disclosure and
retention lifecycle. A saved draft alone cannot preserve an interactive result,
pin its source or establish a common snapshot across cells. Reopening a workbook
shows its saved content without silently recomputing missing results.

Freeze numeric limits in L0 against the shared owners. Proposed starting budgets
are 64 KiB per Document read page, 256 KiB per save request and four active cell
editors, while preserving the existing 60,000-byte SQL input bound. These are
request/display budgets, not a total workbook or workbook-count limit. Page
inactive cells and large text, and refuse over-budget mutations before acceptance.
Keep the existing four SQL readers, 100-row windows and 2-MiB result-window value
budget. Meter aggregate data/control concurrency and reuse scratch at page/batch
boundaries; durable history and listing cardinality must not scale resident memory.

### Starting point and scope

At `f699e6ad`, D2 supplies a browser-rendered design prototype, synthetic fixtures
and high-resolution screenshots. It establishes review material, not an
implemented Board replacement. The reviewer endorsed the improved direction
and requested an explicit delivery milestone.

Current [Board](../../apps/transit-board/README.md) already provides bounded
read-only process/resource inspection, separately configured query and
application workspaces, explicit query submission, finite Live Table sessions
and embedded frontend assets. Preserve their supported behavior and recovery
evidence through the replacement. The [Board guide](../handbook/guides/inspect-board.md)
and [API reference](../handbook/reference/board-api.md) remain the current owners.

This milestone owns the complete Board product cutover: public API projections,
frontend implementation, capability-driven navigation, installed distribution
integration, accessibility and real browser acceptance. Backend algorithms,
transaction truth, retention, authorization and reviewed-publication semantics
remain with their existing owners. The D2 theme is the visual baseline; open
interaction questions remain in the [design sequence](../design/board-data/README.md).
D3 records the selected topology direction. Its synthetic storage, execution
and comparison studies remain proposals. The implementation slice below adopts
the topology for existing metadata and result capabilities; it does not complete
the milestone or extend backend evidence.

### Prerequisites and delivery position

Place this milestone after
[versioned proposals and reviewed publication](31-reviewed-data-collaboration.md)
and before [MCP service and interactive Apps](33-mcp-service-and-apps.md).
The full workbench needs the same investigation, proposal and publication
contracts that agent hosts will consume. Delivering the human interface first
provides a concrete caller for those workflows and their failure states.
MCP still consumes shared services directly and must not depend on Board's
frontend or API as an intermediary.

| Required capability | Owning milestone | Board consumption and boundary |
| --- | --- | --- |
| Stable objects, definitions and installed data lifecycles | [Identities](01-declarative-data-lifecycle.md), [live cutover](03-live-storage-and-sql-cutover.md) | Authorized catalog discovery and bounded metadata with distinct definitions, data revisions and observed progress |
| Typed results, transactions and caller recovery | [Statement results](04-statement-results-and-consumption.md), [transactions](05-transactions-and-atomic-composition.md), [client foundation](09-client-foundation-and-language-apis.md), [interface coverage](23-service-and-sdk-coverage.md) | Shared readers, explicit transaction attribution and original-operation settlement; no browser-only result or recovery protocol |
| Historical interpretation, derived computation and multi-model data | [Historical catalogs](10-standards-and-catalogs.md), [managed dataflows](14-sql-and-dataflows.md), [geospatial computing](19-geospatial-and-spatio-temporal-computing.md), [foreign relations](20-multi-model-and-foreign-relations.md) | Exact result bases, accepted projections/decoders, read-only 2D map (`MVT`/`GeoArrow`), progressive-LOD 3D mesh/scene/point-cloud (`glTF`/`3D Tiles`/`.mesh_edgebreaker`) and `PDF` spatial bbox layer inspection, five-state values and registered lineage; no raw storage inspection or arbitrary application-value decoding |
| Branches, policy and comparable investigations | [Branches](22-branches-merges-and-restore.md), [Control & Policy Plane](29-control-and-policy-plane.md), [published resources](30-published-resources-and-investigations.md) | Exact comparison inputs, authorized disclosure and retained investigation lifetimes; a screen label grants no access or retention |
| Review and conditional publication | [Reviewed publication](31-reviewed-data-collaboration.md) | Candidate-bound evidence, configured approval policy, conditional publication and uncertain-outcome recovery |
| Indexes, plans and measured costs | [Indexing](11-indexing-and-access-paths.md), [performance](15-data-structures-and-performance.md) | Shared definitions, build/coverage state, access paths and attributable metrics; statistics and estimates never establish result truth or administrative authority |

The linear position is the full-product completion gate, not a reason to defer
useful Board work. Catalog navigation, the visual shell and finite previews can
land incrementally as their owners qualify. Earlier milestones must continue
to migrate existing Board consumers during contract cutovers and provide their
required inspection and public-caller evidence. They cannot defer those duties
to this milestone. Likewise, this milestone cannot close with mocked or missing
backend operations by transferring its required workflows to a later milestone.

Preserve the private shared-scope inspection profile. Enterprise identity and
review capabilities are separately enabled profiles, not prerequisites for
opening a local catalog or querying a supported dataset. Later
[reactive context](34-reactive-context-and-agent-activation.md), outbound MCP and
complete mixed-language composition are not prerequisites for this cutover.
Existing qualified finite Live behavior remains supported; broader subscriptions
or agent activation require their own contracts.

### Reactive UI state and effect ownership

Define a deterministic `state + event -> next state + effects` reducer with
exhaustive discriminated unions. React renders selectors and dispatches events;
an effect runner performs client calls, timers, aborts and cleanup and returns
typed completion events. Keep domain readers in their existing shared packages;
route/selection composition belongs in `transit-board-web`. Do not introduce a
new runtime package or state-machine dependency without a demonstrated need.

Use composed machines, rather than a global `loading/error/connected` flag:

| Owner | State and retained identity |
| --- | --- |
| Shell | Bootstrapping, usable or failed discovery; build/definition and current configured scope. Failure to inspect a resource does not erase unrelated feature state. |
| Feature | Implementation/configuration disposition (`unsupported`, `unconfigured`, `configured`) and independent observed access/connectivity. Configured does not mean authorized or reachable. |
| Observation | Idle, loading, ready, refreshing, unavailable, denied, incompatible or expired; exact resource/definition, observation basis, continuation and request generation. Hidden/disposed visibility is separate. |
| Statement presentation | Draft revision, submitted revision and original reader identity; submitting/observing/advancing/closing request state, shared result outcome and cleanup status. Verified completion, consumer exhaustion, display limit and remote release remain separate. |
| Workbench selection | Route and scoped stable subject; selected row/column, Inspector dimension, expanded layout and focus return. Selection contains identities, not a second protected data cache. |
| Optional Live/review | Project the existing Live owner or later proposal owner. Their session/candidate/generation, budgets and terminal outcomes never become ordinary observation retry state. |

Every asynchronous event carries its scope generation, view identity and request
generation; results also carry the original reader identity. Match all applicable
fields before applying it. An old completion may require cleanup through its
owner but cannot repopulate a hidden, denied, replaced or differently scoped view.
Do not invent a server policy epoch where the owner supplies none: local request
generations fence UI work, while current authority remains checked upstream.

| Event and guard | Transition and effect |
| --- | --- |
| Descriptors received for current shell | Resolve feature availability and built-in landing; schedule only eligible metadata reads. |
| Feature unconfigured/unsupported | Enter explanatory state, cancel feature reads and disable query effects. Recheck only on explicit availability refresh or a real configuration-generation event. |
| Route/subject selected | Increment generation; abort replaced reads and release obsolete selection. Acquire bounded metadata only. No preview, Run, pin acquisition or maintenance follows selection. |
| Authorized observation received | Install one validated page and its basis atomically. Grid, visualization and Inspector select from that owner. Empty requires successful page evidence. |
| Refresh timer or explicit retry, visible/configured/eligible | Schedule at most one read for that owner. Transient failures use capped backoff; rate limiting honors available retry evidence. A permanent refusal requires its stated remedy. |
| Document hidden or scope replaced | Stop timers, abort current reads and remove protected observation/Inspector content. Preserve only recovery intent allowed by its owner. Visibility restoration revalidates the same owner before disclosure. |
| Current denial | Clear affected rows, metadata, charts, profiles and sensitive diagnostics/drafts according to the existing owner contract. Preserve unresolved operation evidence privately through its existing recovery owner; no automatic replacement work. |
| Definition/cut changes or history expires | Clear the invalid observation and continuation; require a fresh selection/read. Do not combine pages or silently bind a name to a replacement object. |
| Explicit Run, configured/authorized read profile and no conflicting request | Freeze draft revision, release the prior reader and call `StatementReader` once. Later edits mark earlier output; they do not change its basis or execute SQL. |
| Lost Run/advance reply | Observe the original reader through the shared client when supported. If its owner is gone, show lost/incomplete outcome; never rerun and splice a new result. |
| Verified terminal / display cap / Stop waiting / Close | Project the distinct shared outcomes. Closure requests cleanup; missing close acknowledgement is not proof of remote release. Native leases continue to bound abandoned ownership. |
| Graph/grid/Inspector selection | Update shared stable selection and focus only. Drilldown is an explicit bounded metadata read; expanding a view does not execute a query. |

Migrate the existing finite Live/Follow adapter without flattening its retained
last-result and exact-control recovery rules into the stricter metadata clearing
rules. Its qualified temporary-unavailability behavior remains owner-specific;
known denial still clears protected disclosure. Inventory its permitted saved
control intents separately from prohibited persistence of rows or credentials.

Use the current five-second visible observation interval and existing client
rate-limit limits as the baseline. A shared scheduler staggers eligible reads,
allows one in-flight read per owner and proposes at most two data reads per tab,
with bounded control/cleanup priority. These are client limits, not a relaxation
of Board's shared service limits. Polling never reruns a SELECT. No hidden tab
work or tight retry loop is allowed to sustain itself. Keep finite metadata/read
retries distinct from explicit recovery actions and irreversible effects.

### Operations: visual evidence paired with exact grids

Make Operations a read-only investigation of storage and execution. Keep the
installation scope and read state visible above its primary visualization/grid;
use the shared Inspector for a selected fact or object. A visualization and its
grid consume the **same observation**, share selection, filters and coverage,
and never fetch independently. Preserve keyboard access, exact values, units,
null/unavailable distinctions and source links in the grid. A drawing is another
projection of evidence, not a second measurement or a health authority.

| Inspection question | First visualization and grid | Evidence and limits |
| --- | --- | --- |
| What is consuming admission capacity? | Separate capacity bars for accounted storage, data-request allocations and control-request allocations; exact used/limit/peak rows where supplied. | Existing `/api/v1/storage`. Control reserve is not ordinary free space; allocation counters are not filesystem free space or process RSS. Never add unlike counters into a fabricated total. |
| What maintenance is observed? | Labeled disabled/waiting/running/failed state and configured work-budget diagram, with exact counts and failure category alongside. | Existing node storage response. Volatile step counters reset on owner restart and do not establish per-Table completion, rates or an ETA. |
| Where is this Table's accepted data relative to maintenance? | Position lanes for accepted/logical-change, pending backlog, archive, recovery and history boundaries; separate fixed-target/activity indicators for archive and compaction. | Existing signed direct Table `storage` operation. Show partition and exclusive/inclusive conventions from the contract. A bounded pending prefix is a lower bound; it cannot produce a percentage-complete or time estimate. |
| Which retained definition and physical placement explain this row? | Selected physical-definition/placement map linked to the exact bounded directory grid and definition Inspector. | M10 historical catalog reads. Explicit retained selector, metadata-versus-SELECT permission and separate page continuations; no new retention pin, payload scan or claim of complete segment inventory. |
| Why has a computation not produced a newer result? | Directed, bounded source → computation → output neighborhood with separate last-completed revision and pending/blocked progress rows. | M12 public metadata and registered dependencies, integrated after the storage slice. Independent observations do not become one atomic graph snapshot or a freshness guarantee. |

For Table storage, add the missing exact-bound read composition to the public
catalog caller before its Board adapter; `DirectCatalogRead` currently has no
storage action. Reuse the signed direct storage operation and its current rights,
not raw storage access or a browser-built SQL parser. Keep
`SHOW STORAGE FOR name` as an independent SQL oracle. Configurations that only
provide a relational catalog retain a scoped storage adapter over that same
caller until explicitly migrated; do not borrow inspection or SQL credentials
or create another authority. No query, pin journal write, flush or compaction is
needed to inspect storage.

The first slice uses current observations, not an invented history service.
Position axes compare only the same partition and preserve full-width integer
labels; scaled visual coordinates cannot replace exact arithmetic. Do not sum
independent Table observations into installation totals. Charts and grids clear
together on failed revalidation or lost visibility. Add time series only after
the public owner supplies restart/reset identity and sample timing semantics;
then specify a bounded window and explicit gaps before enabling rate charts.

Retain public API bounds: one page per selected source, the existing 1,024-row
pending-backlog examination bound, and explicit Next/Refresh for catalogs and
retained placement. Propose at most 32 visible graph nodes and 64 edges, with
visible truncation and explicit neighborhood expansion; these are display caps,
not new authority page limits or evidence of complete lineage. No background
whole-catalog scan, graph layout on undisclosed data or per-row heap of readers.

Richer segment sizes, tombstones, retention blockers, shared/exclusive bytes,
reclaimability, index build coverage, replication and WLM belong in subsequent
owner-backed projections. Every added metric must specify units, population,
observation/reset identity, pagination, current authorization and unavailable
semantics. Until that contract exists, omit the visualization or mark the
dimension unavailable. Never reconstruct provider internals from paths or
promote a synthetic D3 fixture into an installed fact.

### API and ownership boundary

The intended dependency direction is:

```text
TanStack routes / React views
  → shared TypeScript catalog and statement/result APIs
  → generated, runtime-validated same-origin transport
  → Zig Board presentation adapter
  → public catalog/inspection callers or transit-sql-client.Executor
  → owning Transit service
```

Keep catalog/operational projections in `transit-board-api` and its existing
`@transit/board-client` binding. Add the reusable statement/result facade to
`@transit/query-client`, independent of React, Router and Board navigation.
Its browser carriage derives from shared Zig result/SQL owner types; the Board
API binds that carriage to routes. New type and method names are implementation
proposals, not already available exports. Generated transport declarations remain
separate from the language-native public API.

Views receive catalog objects or one logical result owner with schema,
observation, bounded row/column access, completion/failure and deterministic
close. They do not receive raw native responses, signed query bundles, Arrow
segments, cursor ordinals or status-polling obligations. The shared Zig client
owns submission, retries, settlement, decoding and cleanup; the TypeScript
facade owns validated browser values, bounded display ownership and view
lifetime. Domain transitions stay in their existing Zig owners.

The first implementation change must settle these adapter gaps before building
dependent screens:

1. **Read-only admission.** Restrict the new workspace through the owning SQL
   parser/typed dispatch and current upstream rights. A SQL prefix regex, hidden
   button or an assumed weak credential is insufficient. Prove direct API writes
   are refused even with a stronger configured credential. Keep inspection,
   query and existing application-operator identities separate.
2. **Browser reader lifetime.** Define bounded opaque reader references,
   concurrent-viewer admission, backpressure, idle closure, disconnect and
   service-restart behavior. A reference is not a grant. A lost interactive
   execution remains incomplete; reconnect never reruns the SQL or replaces its
   snapshot. Pin recovery stays with the shared service, not a new Board journal.
3. **Uncertain browser delivery.** Correlate an explicit Run with its original
   attempt across a lost adapter response while the owner survives. Reobserve
   that owner rather than execute again. If its lifetime ended, report that
   loss explicitly. Preserve any accepted operation identity and use the shared
   recovery owner; do not add a browser settlement state machine.
4. **Held-result authorization.** Specify how the owner validates current access
   before redisclosing buffered rows, metadata and terminal counts and how the
   browser rechecks held views. Extend the public owner if needed; rerunning a
   query is not an access probe. Clear protected views on denial or failed access
   validation, abort hidden-view reads and revalidate before showing them again.
5. **Resource budgets.** Publish separate request/response, decoded-value,
   active-reader, workspace-memory, metadata-page and polling limits. Keep
   independent control/cleanup capacity. Oversized values fail explicitly;
   adapters must never silently trim a row or claim complete results at a limit.

Any necessary shared-contract extension lands with its owner, fixtures and
non-browser caller coverage first. Incompatible changes use the current-v1
definition cutover and migrate all affected consumers; there is no parallel
legacy result protocol. Runtime applications keep using `apps/` and `packages/`,
without importing `sdks/` or a storage/backend implementation.

### Later workload inspection

The dedicated [Video](38-video-and-multimodal-timelines.md),
[ML/AI](39-ml-ai-and-experiment-provenance.md),
[Robotics](40-robotics-and-sensor-replay.md),
[software evidence](41-software-build-and-deployment-evidence.md),
[planning](42-constrained-planning-and-optimization.md),
[deductive rules and Datalog](43-deductive-rules-datalog-and-equivalence-graphs.md) and
[hardware design and EDA verification](44-hardware-design-rtl-and-eda-verification.md) milestones qualify their
own application journeys after the shared operations exist. Reuse Board's
bounded result, source-basis and lineage views for supported inspection. Keep
captured observations, inferred annotations, candidate plans, incomplete evidence
and accepted publications visibly distinct. Custom application value decoding,
annotation edits, device control and build/deploy policy remain with application
surfaces and separately authorized operations. These extensions neither add
hidden mutations to operator inspection nor expand this milestone's closeout.

### Ownership boundaries

- Earlier lifecycle, result, transaction and SDK/service milestones retain their
  existing Board migration and public-caller promises. This milestone owns the
  cohesive replacement and the missing Board presentation integrations.
- Investigation and reviewed-publication owners remain independently usable
  through non-browser callers. Board does not decide their semantics or become
  their workflow engine.
- MCP/Apps consume the same operations and evidence through their own protocol
  adapters. They may reuse qualified presentation components without depending
  on a running Board deployment or inheriting its configured credential.
- Visual rationale and open interaction choices remain in
  [board-data](../design/board-data/README.md), with earlier console, grammar and
  operational studies linked there. Acceptance of a visual direction is not
  implementation evidence or automatic approval of every depicted operation.

## Delivery checklist

### Delivery slices and remaining gates

| Slice | Outcome | Required owner and gate |
| --- | --- | --- |
| A0 — review the state and plane | Review D5 closed/open/narrow layouts, tab semantics, draft/result transitions and copy | Local fixture/browser study only; acceptance does not certify installed behavior |
| A1 — implement the plane | Shared root rail/context tabs; keep Catalog/Operations evidence and explicit Run | Existing shell, selection and observation owners; prove focus, navigation, zoom, denial clearing and no execution from geometry. Assistant unavailable unless its separate capability exists |
| A2 — qualify session graph semantics | Shared binding/validation, exact dependent relations, finite evaluation budget, progress, pause/close and bounded relation storage | SQL/query/client owners first; generated browser types and non-browser callers. Define namespace collisions, cycles, source cuts, input lifetimes, cancellation races and budget accounting before a Board adapter |
| A3 — implement reactive cells | Visible Live scope; immediate invalidation; debounce/blur; only the affected dependency closure runs | Consume A2 via shared clients, retain current typed read-only admission. Bound queued candidates, active work, output windows and service memory/spill. The existing request scheduler still reserves cleanup/control capacity |
| A4 — qualify installed journeys | Same semantics across installed Board and independent public caller | Record actual browser/service evidence and numeric budgets; publish delivered behavior to the Board guide/API and shared owners |

Do not route the graph through hidden Tables, concatenate unvalidated SQL in the
browser, or evaluate full relations in JavaScript. Current
[managed DATAFLOW](../handbook/reference/queries.md#managed-table-computations)
requires an existing output Table, separate publication/authorization/activation,
one source and no managed output chaining. A temporary composable workbook is a
new lifetime/binding profile; this design does not invent executable
`CREATE TEMP DATAFLOW`. Extend the existing current-v1 contracts together where
semantics change. Promotion to durable computation is a separately reviewed,
authorized operation, not an effect of typing, Save or changing tabs.

Assistant context attachment, model/tool requests and retention require their
application/connector owners. Selection does not send data. A suggested edit only
changes the draft; its subsequent evaluation follows the visible workbook mode.
Inspection gains no administrative power through the context pane.

### Owner prerequisites and implementation sequence

Automatic local access can ship before Document persistence. Durable drafts need
[M7's public lifecycle](07-document-storage-and-station-decoupling.md#remaining-work-packages-and-gates),
conditional versioned updates of maps/ordered cells/text, bounded directory and
value reads, and original-operation recovery through the
[shared client owner](09-client-foundation-and-language-apis.md). They do not require SQL
`CREATE DOCUMENT`/`INSERT` syntax or all of M7's analytical/transaction features.
Use typed callers until SQL operations are actually executable. Coordinate the
public Document transition with M7's current-v1 consumer cutover; do not expose
a second selectable engine or add Board access directly to `DocumentPartition`.

| Step | Reviewable change and owners | Dependency and exit gate |
| --- | --- | --- |
| **L0 — Contract and removal inventory** | Define local data bootstrap, application schemas, save/lookup/concurrency semantics, profile authority and budgets with `transit-protocol`, `transit-data-client`, SQL client and application lifecycle owners. Inventory `workbench_file`, inline `workbench`, settings schemas, launchers, tests and public docs | Non-browser fixtures define allowed/refused behavior, compatibility and exact recovery before adapters. The plan's proposed names are resolved here |
| **L1 — Automatic local catalog and SQL** | Extend `apps/transit-cli/server/Board.zig`, `Sql.zig`, `SqlEnrollment.zig`, `Config.zig` and `SettingsSchema.zig`; compose the existing callers in `apps/transit-board/Workbench.zig` and `main.zig`. Use lifecycle events to update data readiness, with no periodic configuration-file scanner | L0. A fresh default local installation opens Catalog, previews a Table and executes an explicit read without a workbench file, external SQL listener or manual grants. Current denial remains denial; explicitly disabled SQL remains disabled |
| **L2 — Public Document prerequisite** | Coordinate M7 C0–C4's evaluator/storage/catalog/node/client work for the selected profile, including expected-revision updates, bounded logical-document listing and accepted-operation discovery. Keep all changes in their public owners | L0 and M7's coordinated public cutover gates. A non-browser caller creates, edits, lists, reopens and recovers Documents on real disk with long text, concurrent writes, process loss and revocation. No claim of completion from storage unit tests alone |
| **L3 — Workbench data installation and caller** | Add the shared application schema/caller, conventional declarations and recoverable install wiring. Implement public Document composition for workbooks/preferences/profiles and generated Board API bindings; remove file-based profile authority in the coordinated cutover | L2. A non-browser caller saves and reopens the same workbook after replacement; name collisions, changed definitions, denied saves and lost replies preserve original identities. A saved connection cannot escalate authority |
| **L4 — Save/Open and preferences in Board** | Extend `data-workbench.tsx`, `routes/workbook.tsx`, existing statement/observation owners and typed browser clients. Add bounded workbook navigation, save status, conflict handling and preference updates | L3. Real browser reload/service restart preserves accepted drafts; two-tab conflicts are visible; saving/reopening performs no SQL. Operations and local data reads remain independent of workbook-write availability |
| **L5 — Installed cutover and qualification** | Migrate embedded/standalone/Compose/reference configuration consumers, generated schemas, fixtures, examples and public documentation. Measure resource bounds and run the affected clean lanes at one committed revision | L1–L4 and the matrix below. No supported runtime reads legacy workbench files; incompatible histories reject without reset. Publish executed evidence, limitations and public semantics |

L1 is the first implementation PR after L0 review. Its server setting is
`board.local_data` (default `true`); explicit `board.workbench_file` remains a
complete override until L3/L5 replace profile storage. This stage composes existing
public callers and bootstrap types without changing wire or persisted data
semantics. It does not deliver Document persistence or the final file-removal
cutover. L2 belongs to the shared Document work and may already be advancing
independently; recheck its exact
merged capabilities before implementation. L3/L4 must wait for its qualified
public operations. No file-backed, localStorage or private storage fallback is
an interim persistence deliverable.

Basic saved drafts are a narrower application-data feature than
[M30's published resources and investigations](30-published-resources-and-investigations.md).
Full retained result attachments, sharing to a different
audience, consistent investigation bases and governed publication retain the
existing M29/M28/M30 gates. Saving local drafts does not complete those milestones
or M31. Cross-user login, automatic SQL execution, arbitrary administrative SQL
and broad new collaboration UI are outside L0–L5.

### Compatibility and removal

The final profile removes `board.workbench_file` and standalone inline
`workbench` as configuration authorities, including their parser paths, generated
setting descriptions and setup-only fixtures. Deployments select the derived
local profile or an explicit Transit-stored profile through the minimal bootstrap.
Preserve independent feature states and restricted remote scopes in replacement
tests. Do not remove operational recovery journals or unrelated configuration
files under the label of workbench cleanup.

Apply the [current-v1 cutover policy](../handbook/reference/versioning.md): replace
the shared definition for incompatible bootstrap, persisted application or wire
changes; regenerate schemas, signing fixtures and affected bindings together.
Never default a missing persisted definition to the current one. Runtime support
does not include an old-file decoder, silent import or parallel legacy profile.

Existing installations require a specific compatibility inventory before rollout.
Old connection files contain settings, not workbook data. Operators must recreate
explicit profiles using the new public operations while retaining secret
references privately. Resolve pending work with its matching build; incompatible
history remains untouched. An offline converter, if required to preserve an
existing installation, needs a separate reviewed contract and proof. Rebuilding
the executable or restarting alone is not an upgrade procedure. No implementation
step may delete or reset the user's existing `.transit` installation.

### R3 — Explain completed and pending computation

**Review status: Implemented for review; focused R3 qualification passes.**
The public independent-reader owner and Board integration are separate review
units. The [executed account](../history/qualification/interfaces.md#board-computation-inspection--2026-11-02)
records the signed reader, real Board API/browser checks and their limits. R4
and full-milestone completion remain separate. Original planning source basis:
`origin/main` at `5f23092f258b774e545351d83cf76765a0af4451`, the merge of
[PR #338](https://github.com/spoke-sh/transit/pull/338). This plan is based on a
source audit, not a new runtime qualification. It selects R3 as the next feature
and keeps R4 owner fixes independently reviewable.

Make a managed Table's production understandable: show its declared source and
output, the last result that actually committed, and evidence about any successor.
A failed successor must not make the previous complete result appear failed;
an Active control state must not imply that a result exists or is current.
Keep the existing horizontal activities, paired diagram/grid and single
contextual Inspector from [D3](../design/board-data/D3.md).

#### Baseline and prerequisite findings

The scope is the installed single-source/single-output finite Table profile in
[Queries](../handbook/reference/queries.md#managed-table-computations),
[DATAFLOW_V1](../../contracts/DATAFLOW_V1.md) and
[M14's retained revisions](14-sql-and-dataflows.md#retained-completed-table-revisions--2026-11-01).
It does not depend on future incremental or multi-source execution.

| Owner at the planning revision | Available evidence | Required work |
| --- | --- | --- |
| [`ManagedTable`](../../packages/zig/transit-query-direct/src/ManagedTable.zig) | Exact declaration, control KV head/position, pending reference, blocked reason and verified last completion decision | A reusable bounded inspection composition with explicit disclosure rules |
| [`ManagedRevision`](../../packages/zig/transit-query-direct/src/ManagedRevision.zig) | Fixed revision manifest, original definitions/schema/source cut and verified common transaction decision; current source/output/control checks | Factor reusable metadata verification without registering a row reader or traversing result pages |
| [`SessionInspection`](../../packages/zig/transit-sql-service/src/SessionInspection.zig) | `SHOW DATAFLOW` and `SHOW DATAFLOW name REVISION number`; disclosure revalidation | Reuse the typed inspection owner so SQL and Board agree; preserve the statement result lifecycle |
| [`DirectCatalogRead`](../../packages/zig/transit-catalog/src/DirectCatalogRead.zig) and [`Workbench`](../../apps/transit-board/Workbench.zig) | Configured read-only catalog transport, bounded metadata and exact Table reads | No managed-computation request or dedicated discovery API is exposed here |
| [`features.tsx`](../../apps/transit-board-web/src/features.tsx), observation and workbench owners | Deferred modules, scoped read effects, paired views and shared Inspector | A computation feature that composes these owners and stays out of the bootstrap |

**Independent-reader access is a prerequisite, not an assumed adapter detail.**
`ManagedTable.find` looks up a publisher-scoped `DirectClientToken`;
`ManagedTable.load` and `DirectTableBinding.require` compare full connections,
which include principal and role. The current code is therefore not sufficient
evidence that a separately provisioned Board reader can inspect another identity's
computation. Keep the publisher's immutable attribution unchanged. Add the narrow
owner operation needed to resolve and disclose a managed computation to a current
authorized reader; do not substitute the publisher connection, give Board its
credentials, or relax generic token/record/transaction ownership checks.

Freeze that operation's lookup, authorization, provenance and work budgets in
the owning contract before implementing the Board adapter. If discovery requires
a durable declaration reference not currently reachable by the read owner,
deliver its publication/recovery contract and current-v1 migration in the owner
PR. A Board-only registry, guessed token or scan of every KV is not an alternative.
Catalog must not import the query executor to implement this composition.

#### Selected first experience

- [ ] Add **Inspect a computation** in Operations, using the configured catalog
   scope and an explicit schema/name lookup. Typing edits the selector; **Inspect**
   starts the bounded read. Resolve once to stable object and immutable definition
   identities, then fence subsequent reads to them. A same-name replacement
   requires a new explicit selection. Inspection-only and SQL-only deployments
   retain their existing usable views and explain the missing catalog capability.
- [ ] Show a three-node **source Table → computation → output Table** diagram and
   an equivalent grid over the same response. Edges mean declared input/output,
   not measured traffic. Selection in either view opens the same Inspector.
   Source/output links open ordinary current dataset metadata with their own
   observation basis; they do not present the current output as a retained result.
- [ ] Keep **Last completed result** and **Current computation** visibly separate.
   The first shows revision, row count and completion basis. The second shows
   control state/epoch, pending work and the owner's blocked/failure reason.
   Before the first completion, say **No completed result**; a verified zero-row
   revision is **Completed · 0 rows**. No percentage or ETA is inferred.
- [ ] Offer explicit inspection of one positive revision number, initially the
   latest observed completion. Selecting a revision pins only the UI selection,
   not storage retention. A newer completion may update the current summary but
   cannot replace an explicitly selected older revision. Use **Latest completed**
   to choose again. Missing revisions remain missing; never fall back to current
   rows. Do not fetch a revision directory or infer contiguous retained history.
- [ ] Use the existing exact-number presentation and B/KiB/MiB/GiB formatter for any
   byte budgets exposed by the owner. Counts, epochs and partition positions keep
   their own units; the Inspector preserves exact copyable values and provenance.

Start with this explicit lookup rather than a new global computation directory.
Dataset entry links are included only where a public owner supplies a verified
computation binding; arbitrary dependency edges cannot be interpreted as executable
lineage. No new standalone activity or restoration of the removed Relational
worksheet/Declared dependencies panels is proposed. Broader discovery and graph
expansion need a later bounded public directory; the existing future ceiling of
32 nodes/64 edges does not enlarge this three-node delivery.

#### Typed read contract and ownership

Propose a shared `ManagedInspection` module in `transit-query-direct`, with neutral
types and public catalog read primitives where required. Its exact exported names
are implementation choices; these operations and guarantees are the review scope:

| Read | Input and result | Binding and disclosure |
| --- | --- | --- |
| Resolve | One configured scope, schema and computation name → exact computation binding | Owner-proved publication; distinguish unsupported, missing, unpublished/incomplete and denied without exposing hidden objects |
| Observe | Exact binding → current control observation and nullable last-completion identity | Preserve immutable declaration versus mutable head, control storage definition, observed position, epoch, original pending identity and typed blocked reason |
| Inspect revision | Exact binding and positive revision → verified retained metadata | Exact source/output/computation definitions, schema commitment, source position, row count, manifest and original committed decision/cut |

The first complete projection requires current read permission on source, output
and control, consistent with the installed SQL inspection profile. Metadata-only
access is not sufficient for retained result counts or completion evidence.
The independent reader must need no write, activation or administrative grant.
Recheck current authority after buffering and immediately before disclosure,
including repeated observations, empty completions and cached intermediate
metadata. Keep missing and denied behavior consistent with the catalog's existing
non-disclosure policy. Do not expose private recovery envelopes or signing data.

Extract the common metadata verifier from `ManagedRevision.open`; both the row
reader and SQL inspection use it, with their existing lifetime and terminal checks
preserved. Board never calls `next`, allocates a SQL result handle, acquires a pin
or scans output rows. Inspection cannot invoke publication, initialization,
authorization, activation, refresh, suspension, retirement or recovery execution.
Service-owned reconciliation may proceed independently; the fixture must distinguish
that work from work caused by the read.

Verify a completed revision's manifest, revision key and common committed decision,
not merely a descriptor or participant LSN. Keep independently read current heads
and selected revisions separately attributed. If the head changes between reads,
return clearly separated observations or a typed changed-observation refusal;
never stitch them into an atomic snapshot. A prepared transaction can cause the
current head to return `Conflict`; this is unavailable observation, not a failed
computation. A separately authorized fixed revision may still be inspectable,
but that independent read must not claim to recover the unavailable current head.

Pending means only what the durable owner records. Absence of pending work does
not establish freshness. Defer lag, catch-up rate and progress bars unless the
owner supplies a qualified same-partition comparison. When exact source definitions
change, preserve the refusal instead of rebinding the old revision or weakening
authorization to keep a graph visible. Retirement alone does not erase retained
completion evidence; current grants still decide whether it can be disclosed.

Adapt this owner through a proposed same-origin **`POST /api/v1/computations`**
read route, using the existing configured catalog identity and Host/Origin checks.
A separate route keeps the query composition above Catalog and avoids expanding
`DirectCatalogRead` into a query-engine dependency. Reuse public clients in Board's
Zig host. Export the request/response through `transit-board-api`, generated OpenAPI
and a narrow browser client/standalone-validator entry. Keep full-width identities,
positions and counts in neutral decimal encodings and validate responses at runtime.
No browser-supplied connection, principal, URL or arbitrary immutable-record handle
can select a different authority or upstream destination.

Proposed request/reply ceilings are **4 KiB / 256 KiB** for this metadata route,
within the existing host's upstream-response limit. Freeze aggregate upstream
read/work and allocation ceilings in the owner contract before adapter work;
count declaration, schema and manifest verification as well as the final response.
Retain one selected computation and revision with bounded scratch/output memory,
no growing revision cache, no full directory scan and no result-page reads.
Oversize or budget exhaustion is a typed incomplete observation, never truncation
reported as success. Incompatible wire or stored changes require the current-v1
cutover, generated fixtures and affected caller migration together.

#### Reactive behavior and feature loading

Reuse `observation.ts`, `use-observation.ts` and the shared request scheduler.
The observation key includes deployment/configuration generation, catalog scope,
exact computation definition, read kind and selected revision. Inspector selection
also carries the owning response generation. A click in the diagram/grid changes
selection without another network read; switching the target/revision replaces the
relevant observation and invalidates late responses.

| Event | Required presentation and effect |
| --- | --- |
| First lookup or visible refresh | Bounded loading/refreshing state; preserve selection only while its identity remains present |
| New completed revision | Update current evidence; retain an explicitly selected older revision under its own current authorization |
| Pending, blocked or failed successor | Keep successfully authorized last-completion metadata separate; a blocked reason is data, not a transport error |
| Denial, changed binding, malformed response or lost connection | Clear the affected observation and its Inspector; propagate known source/output/control denial to every dependent current/revision view and invalidate their late responses; show the typed cause without reporting zero rows or computation failure |
| Hide, collapse the computation view, navigate away or replace scope | Cancel queued/in-flight reads, invalidate generations and clear disclosed evidence; no background refresh for a closed computation view |
| Close the contextual Inspector | Clear its selection and return focus; the still-visible primary computation view retains its normal observation lifecycle |
| Return, explicit retry or availability check | Use R1's existing eligibility/backoff rules; never resubmit a computation command or loop on disabled/denied access |
| Feature download failure | Keep shell navigation and the explicit reload action; no reads start before the feature loads |

Load the computation renderer/client/validators as one logical deferred feature
when selected. Keep it out of the bootstrap and unrelated Workbook/storage imports;
add its entry to the eager-feature guard. Use the existing diagram primitives or
small native SVG/HTML for three nodes. Preserve all current
[build guards](../../apps/transit-board-web/vite.config.ts): scripts below
900,000 bytes, bootstrap below 800,000 bytes across at most four scripts, at most
four additional scripts per dynamic import, one stylesheet, and the 128-file/
8-MiB embedded-asset ceiling. Record bootstrap and cold-feature totals separately;
do not raise a budget to accommodate this feature.

#### Implementation and review sequence

Keep two feature PRs so the independent-reader prerequisite is reviewable before
the UI depends on it. Known R4 reliability fixes remain separate focused PRs.

| Unit / suggested logical commits | Concrete deliverable | Gate before dependent work |
| --- | --- | --- |
| **R3a — Public inspection owner:** contract and neutral types; native read/discovery authority; shared metadata verifier and SQL adoption; caller proofs/docs | Exact lookup/current/revision inspection usable by a principal other than the publisher, with bounded work and unchanged generic ownership protections | Real independent reader agrees with existing SQL/typed evidence; source/output/control revocation and post-buffering checks pass; current-v1 migration complete if needed |
| **R3b — Board integration:** typed API and generated client; deferred renderer and reactive selection; installed API/browser proofs; public docs/evidence | Explicit lookup, three-node diagram/grid, one Inspector and separate current/completed states | R3a qualified; new route is read-only, existing feature/asset budgets pass and the acceptance matrix below is exercised |
| **R4 reliability follow-up:** reproduce one failure; fix its owner/fixture; focused regression and evidence | Resolve attributable `ControlCapacity`, `StaleAuthorizationRevision` or replacement/read failures | Capture the original operation and owning cause; no blanket retries, raised quotas/timeouts or skipped assertions |
| **R4 combined qualification:** baseline measurements; lifecycle/accessibility exercises; final clean lanes | Common-revision integration and measured budgets for R1–R3 | Completed implementation source; report any unexecuted or failed journey explicitly |

Begin with a short baseline reproduction of failures that could prevent the managed
fixture or Board read route from running. Fix an R3-blocking failure before accepting
that journey; unrelated historical failures do not justify widening the feature PR.
Later successful runs remain separately attributable and do not establish the cause
of an earlier failure. Updating this plan is not itself evidence that a defect is fixed.

#### R3 computation acceptance matrix

| Journey | Required executable evidence |
| --- | --- |
| Publication → first completion | A real caller creates/authorizes/activates the installed finite profile; Board distinguishes each observed state, then agrees on exact revision/source/output/cut/decision with typed and SQL callers |
| Completed → pending → blocked/failed successor | Owner-controlled stepping or a deterministic test barrier exposes the accepted pending state; the old completion remains independently attributable; deterministic constraint/budget failure cannot relabel or replace it |
| Empty and older revisions | Zero-row completion has verified decision/count; selecting an earlier revision survives later output writes and refresh; missing revision never substitutes another result |
| Independent read authority | Publisher and Board reader are different principals; metadata-only, source-only, output-only, control-only and fully permitted subjects prove the conjunction; all inspection succeeds without writer rights |
| Revocation after buffering | Independently revoke source, output and control before disclosure, including zero-row/repeated reads; neither API nor Inspector leaks the buffered evidence |
| Definition/control changes | Source definition replacement, same-name replacement, suspended service restart, retirement and missing completion records produce exact evidence/refusals; no implicit rebinding or new computation |
| Observation and module races | Delayed old scope/revision responses, hide/show, concurrent selections, timeout/capacity, malformed replies and failed imports cannot restore cleared evidence or strand navigation |
| Read-only bounds | Instrument public calls to reject writes, pin acquisition, SQL execution and result-page reads; repeated inspect/select/close cycles do not accumulate handles, caches or background requests |
| Real deployment profiles | Catalog-only and automatic-local configurations work with the new public read owner; SQL-only/unconfigured profiles remain usable; restart/revocation and same-origin forwarding use real provisioned subjects |
| Accessible equivalent views | Keyboard-only diagram/grid selection, stable focus/return, screen-reader names and state announcements, reduced motion, narrow layout and native 200% zoom preserve all evidence; state is not color-only |

Use the existing [managed owner fixture](../../tests/catalog/tables/managed_table.zig)
and [installed SQL fixture](../../tests/interfaces/installation/server_managed_tables.py)
for lifecycle/replacement evidence, extending the
[Board workbench fixture](../../tests/interfaces/installation/board_workbench.py)
for the new endpoint and browser journey. Record transient states through the
actual owner; do not rely on sleeping long enough to catch a pending successor.
Synthetic frontend cases supplement, rather than replace, independent caller tests.

Run owning Zig unit/component and authority checks, `just test::managed-tables`,
`just transit-board::generate`, `just transit-board::check`, the Board API unit
target, and the extended `just transit-board::workbench-test` /
`just transit-board::workbench-browser` fixtures. Add assertions to the existing
finite observation/replay and negative-control checks where R3 adds transitions
or identity rules; do not create a competing lifecycle reducer. Run affected
`interfaces`/`core` lanes for native authority/contract changes. Final R4 acceptance
requires clean committed-revision `installation-ui`, `browser` and applicable
`formal` checks; focused passes cannot stand in for a failed full lane.

Measure R4's proposed cold/warm first-observation, selection and retained-heap
targets against this real feature, including one/two/four visible tabs and a
hidden tab, and report tunnel latency separately. Freeze the fixture/thresholds
before runs. Manual screen-reader/native-zoom outcomes remain separate from axe
and synthetic CSS zoom checks. Save real installed review figures in the next
applicable [Board design review](../design/board-data/README.md), labeling any
synthetic studies; keep delivery and acceptance decisions here.

Publish supported semantics and limits in Queries/DATAFLOW_V1, the query package,
Board guide/API/workbench and frontend owner inventory. Put reactive-state reasoning
in service-interface Internals and executed results in qualification history with
source revision, commands, configuration and limits. Run the documentation checker
and version-pin check when manifests change. **R3 is complete only when the public
read owner, independent caller and real Board journey agree at the implementation
revision; broader R4 and full-M31 completion remain separate.**

#### Deferred work and dependency handoff

R3 adds no administrative computation controls, result-row retrieval, global graph,
output chaining, incremental scheduling or synthetic freshness metrics. M12 owns
those computation extensions. Basic workbook Save/Open continues through L2–L4
after [M7's public Document lifecycle](07-document-storage-and-station-decoupling.md#delivery-checklist),
conditional revisions and original-save recovery qualify without a browser; local
browser/file persistence is not a substitute. Retained/shared results still depend
on M29, and branch comparison/governed publication on M21/M28/M30. R3 neither
implements those services nor closes their remaining milestone obligations.

### R4 — Qualify the installed sequence and its resource budgets

Begin investigation of the recorded post-TLS-replacement SQL failure during R1.
Reproduce it on the merged baseline and capture the owning SQL/transport cause,
original accepted identity and replacement trust state. Fix the responsible
owner or fixture with a focused regression; a passing retry, skipped assertion
or larger timeout does not settle the cause. The later installation tasks must
actually run before the lane is reported complete.

Collect baseline measurements before changing scheduling, then apply these
**proposed acceptance targets**, not claims about current performance. Use the
pinned Chromium, ordinary ReleaseSafe binaries, a named local host, disk-backed
fixtures and recorded viewport/build; report remote-tunnel latency separately.

| Measure | Proposed target and measurement boundary |
| --- | --- |
| First useful observation | p95 at most 2 seconds warm and 5 seconds with a fresh browser context, from navigation start against an already-ready local service to the first authorized primary view; report service startup separately |
| Selection and rendering | p95 at most 100 ms for chart/grid/Inspector selection and for painting a bounded page after response validation; record both intervals separately |
| Scheduling | At most two observation/result reads plus the single bounded explicit-control/cleanup slot per tab; no hidden observation retries and no read-per-render behavior |
| Residency | At most the existing four cells, 100-row/2-MiB window per reader and four readers shared by the deployment; metadata/graph residency stays within selected-page/display caps |
| Retained memory | After 100 settled navigation/open/close cycles and test-only GC, retained JS heap increases by at most 5 MiB over the equivalently settled baseline; report peak heap separately |

Use at least 30 samples for latency percentiles, record raw timings, and freeze
the named fixture and thresholds before acceptance runs. A missed proposed target
requires a measured explanation and an explicit plan revision, not silent budget
inflation. Exercise one, two and four visible tabs plus a hidden tab under the
same deployment capacity, including reader-capacity refusal and lost cleanup
acknowledgements. No cross-tab leader election is proposed; shared service limits
remain authoritative. Increasing retained catalog size must not increase the
selected display's resident pages or trigger a full scan.

Check keyboard-only use, focus return, screen-reader descriptions, reduced motion,
200% zoom, narrow layouts and the original desktop layouts. Retain the 128-file/
8-MiB embedded-asset bounds and R2's current guards: less than 900,000 bytes per
script, less than 800,000 bytes across at most four bootstrap scripts, no eager
feature implementations and at most four additional scripts per dynamic import.
Record manual screen-reader evidence separately from automated accessibility scans.

For each PR, run its owning component/API/browser checks. For final acceptance,
run committed-HEAD clean `installation-ui` and `browser` lanes, plus `formal`
for R1 and `interfaces`/`core` when shared contract or authority changes require
them. Establish the model, caller and browser evidence at the same final revision;
report preparation failures and incomplete tasks explicitly. Publish supported
behavior in the Board guide/API/component docs, the state model in service-interface
Internals and executed results in qualification history. Settle the applicable
initial-pass checkboxes with those results; keep full M31 completion open.

### R5 prerequisites and full milestone closure

The local inspection profile remains usable while later owners develop:

| Later Board delivery | Required service evidence before implementation |
| --- | --- |
| Basic saved workbook drafts, proposed in the [local persistence plan](#local-connections-and-document-persistence-plan) | M7 public Document lifecycle, conditional revisions, bounded reads and exact recovery, plus the shared application schema/caller; qualify without a browser before Save/Open integration |
| Retained/shared workbook results and investigations | M29 public identity, revisions, concurrent editing, disclosure and retained investigation/result lifetimes, exercised by a non-browser caller across replacement and revocation |
| Transaction presentation | Existing M4/M5/M9 statement/session owners and a separately authorized Board profile for provisional results, commit/rollback and original uncertain-operation settlement; read-only inspection/Workbook admission remains enforced |
| Branch comparison and Changes | M21 exact comparison bases and conflicts, M28 current policy and M30 candidate-bound review/conditional publication, including moved targets and lost replies |
| Richer workload inspection | M11/M14/M18/M19 and distributed owners supply the particular index, measured resource, spatial/layout or recovery projections; synthetic studies supply no metrics or access |

Plan and qualify each adapter after its non-browser lifecycle is established.
Workbooks must not acquire a browser-local persistence/permission authority, and
an independently run cell must not be relabeled as a shared snapshot. M30 remains
Planned at this source basis. R1–R4 can complete independently, but durable
workbooks, transaction/review journeys, the remaining full-milestone inspection
requirements and common-revision cutover evidence still gate M31 completion.

### Full milestone delivery sequence

- [ ] **Inventory the replacement and define missing public projections.** Map
   existing Board routes, screens and guarantees to their replacement owners.
   Enumerate authorized metadata/search, bounded previews/profiles, dependencies,
   workbook/investigation resources and review operations. Reuse public typed
   semantics, generate browser declarations from their owners and validate data
   at runtime. Resolve absent contracts before presenting operations as usable.
   Keep grammar-only and unsupported profiles explicit. A backend owner retains
   its operation even when Board needs a new bounded presentation adapter.
- [ ] **Build the focused shell and catalog.** Implement crisp monochrome styling
   with restrained, redundant impact cues, persistent realm/branch context,
   search and object navigation. Separate definition, data and observation
   identities. Use bounded pagination/search and virtualized display windows
   where needed; catalog size must not determine resident memory or graph size.
   Reveal only capabilities available to the current configured scope. Keep
   query and administrative capabilities separate from read-only inspection.
   Apply [D5's folding plane](../design/board-data/D5.md) after review: left
   activity/object navigation, one primary working surface and a shared right
   pane with Inspector/Assistant tabs. Retain D3's selection-driven Inspector.
   Definition, Profile, Storage, Lineage, History,
   Execution and Policy dimensions appear only for relevant subjects and
   qualified public evidence. Keep result coverage/completion and exact
   comparison inputs outside collapsible detail. Context changes cannot
   relabel or implicitly rerun existing results. Retain original Operations
   and recovery paths; validate the proposed laptop/narrow behavior before
   accepting exact dimensions.
- [ ] **Implement dataset previews, profiles and relationship exploration.** Open
   metadata without starting a scan; use an explicit bounded preview through
   the qualified query owner. Preserve lossless numbers, nested types and each
   supported `value`, `null`, `missing`, `type_error` and `conflict` state.
   Profiles identify their population, source basis and excluded states; a
   preview cap is not whole-dataset coverage. Keep logical type, physical codec and collation
   separate, with deeper detail on demand. Focus graphs on a selected
   neighborhood. Distinguish declared `FOREIGN KEY` and `CHECK` constraints,
   partitioning/clustering keys (`PARTITION BY`, `CLUSTER BY`), active Row-Level
   Security (RLS) and dynamic column-masking attribution, unverified join
   candidates and computation dependencies; name/type similarity proves neither a
   foreign key nor cardinality. Inserting generated SQL edits a draft and does not
   run it.
- [ ] **Deliver durable workbooks over shared statement and investigation owners.**
   Combine narrative, SQL cells and their attributable outputs. Define workbook
   identity, save/concurrency behavior, sharing/disclosure and retained result
   references through public resource operations, not browser-local authority.
   Qualify shared assistance and non-destructive history against their own
   contracts. Bind each output to its submitted draft/query, source basis and
   terminal evidence. Keep earlier results distinct from changed drafts, commands
   distinct from row results, and display windows distinct from completion.
   Independent cell runs do not silently form one atomic investigation. A retained
   shared basis uses the qualified snapshot/pin owner with explicit lifetime.
- [ ] **Make execution and transaction state understandable.** Preserve explicit
   Run until the session graph owner qualifies, then add D5's reactive dependent
   cells within visible finite Live budgets. Keep drafts, exact input revisions,
   in-flight work and last complete results separate; blur/debounce coalesce,
   unrelated cells do not rerun and source-follow remains a separate capability.
   Editing never implicitly applies DDL, publishes a proposal or dispatches an
   effect. For supported transaction sessions, show autocommit versus explicit
   scope, provisional results, commit/rollback state and the original operation
   needed to resolve an uncertain commit. Stopping a wait is not rollback, and
   reconnecting never resubmits a write as new work. Freeze accepted bindings;
   verify completion and clean up bounded readers on exhaustion, close or failure.
- [ ] **Expose directed lineage and operational evidence.** Show authorized
   dependencies, last complete results, pending source revisions and attributable
   blocked/failed progress. Keep recorded intents, connector attempts and remote
   outcomes separate. Mark unknown or incomplete coverage rather than inventing
   dependencies or freshness. Preserve existing process/resource, ownership,
   history and connector inspection as reachable operational views. Add
   replication/recovery, segment compaction/tombstone ratios, CDC ingress
   watermarks, Workload Management (WLM) resource-group queues and erasure audit
   evidence only through qualified public inspection operations; no
   provider/storage access or new administrative power is implied by an
   Operations screen.
- [ ] **Implement separate change and review workflows.** Present DDL admissibility
   with exact statement/catalog evidence and registered blockers. Present branch
   proposals with base/source/target identities, typed diffs/conflicts, impact
   basis and configured review policy. Separate preview, approval, publication,
   activation and observed consequence. A changed candidate, target or authority
   invalidates the corresponding action eligibility. Compare modeled impact
   separately from actual outcomes. Keep branching-only installations useful,
   and use separately authorized operations for all administrative work. The
   inspection identity remains read-only; hiding a button is not enforcement.
- [ ] **Complete the installed cutover and publish the supported experience.**
   Implement in the existing Zig Board service and strict TypeScript/Vite+
   frontend/browser libraries. Runtime applications do not import consumer SDKs.
   Embed bounded local assets, support installed `transit server` startup and
   the qualified standalone/launcher deployments without a development server,
   network fonts or CDN dependencies. Preserve private admission, origin checks,
   bounded requests, diagnostics and upstream grant enforcement. Replace
   superseded UI/routes and migrate consumers/generated contracts together under
   the current-v1 cutover policy; do not maintain competing legacy authorities.
   Reject incompatible saved operations/definitions without silently discarding
   accepted work. Promote delivered behavior to the Board guide, API and component
   documentation with exact supported profiles and recovery instructions.

## Acceptance checklist

- [ ] Execute the milestone-specific caller or experiment criteria below; retain
  failures, incomplete outcomes and the limits of each profile.
- [ ] Verify the required dependency, authorization, recovery and resource boundaries
  through their owning checks before declaring the profile complete.
- [ ] Link executed results, update the public owners, and review every delivery
  and acceptance item before changing the milestone and index to Completed.

### Acceptance and remaining extension gates

- [ ] Edit bursts, IME composition and blur admit the same latest revision once;
  obsolete completions cannot replace a newer draft's output. A→B→C
  and branching use exact complete input revisions; unrelated cells remain untouched.
  Multi-input diamond execution remains an extension gate.
- [ ] Reject cycles, missing/deleted inputs, duplicate names, shadowing and type changes
  with attributable diagnostics. Prove rename/reorder preserves stable bindings.
- [ ] Exercise complete empty inputs, multi-batch relations larger than the display
  window, byte/memory limits, budget exhaustion, failures and interrupted prefixes.
  Never label a partial relation current/complete or feed it to dependent SQL.
- [ ] Pause, route change, hidden tab, close, reload and cancellation races preserve
  original work identity and bounded cleanup. Returning does not reset budgets,
  rerun SQL implicitly or splice source snapshots. Current denial clears buffered
  rows, Inspector evidence and attached assistant context.
- [ ] Prove both rails, both tabs, browser Back, narrow/zoomed focus return and activity
  navigation retain the intended draft/selection and never dispatch SQL. Explicit
  workbook closure/discard is separate from folding the plane.

Earlier dated explicit-Run delivery/checklists describe their original profiles
and remain evidence. D5 revises the workbook target; it does not invalidate
their proved safety gates or complete R4/R5, persistence, or this milestone.

### Acceptance matrix and verification

All cases below are planned checks. Each gate needs its actual caller path and
attributed results; a skipped browser, missing prerequisite or incomplete fault
schedule is not a pass.

| Case | Required observation |
| --- | --- |
| Fresh default local server | No Board-specific data configuration; Catalog and explicit Workbook reads work through the managed local scope; PG/MySQL/HTTP listeners can remain disabled |
| Disabled/unready/denied data | Operations remains available; each feature explains the actual state. No stronger-account fallback, repeated disabled requests or automatic grant repair |
| Native and data identity separation | Operational inspector retains exactly its existing rights. Data reads use the intended local account; SQL writes/commands are refused by the shared read gate even when that account can write |
| First install interrupted | Failure before/after declaration acceptance and before Board launch resumes the original installation/Document operation; no duplicate collections or adoption of unrelated names |
| Saved drafts after replacement | Create/save through a public non-browser caller, then inspect in Board; save in Board, restart and read through the same public caller. IDs, text, order and revisions agree |
| Concurrency and uncertainty | Two tabs save against one base; one conflict remains explicit. Lose an accepted save reply, kill Board, then discover and settle the same operation; no duplicate revision or overwritten draft |
| Independent failures | SQL reads work while workbook writes are denied; saved drafts can be read while SQL is unavailable; a failed profile or preference read cannot trigger SQL |
| Revocation and profile changes | Revoke before save admission, after acceptance, after read buffering and before terminal disclosure. Saved profile edits cannot activate stronger authority; an active query retains its original account/source/definition |
| Retention and removal | Close/reopen/disable/headless operation preserves Documents; DROP/delete is not undone by startup; missing history is visible. Saving a result reference cannot retain data or bypass current source rights |
| Large retained state | Many workbooks/revisions and large multi-page text keep page/cache and active-editor residency bounded; quota refusal has no accepted prefix; four-reader/result-window bounds still hold |
| No hidden execution or local persistence | Save/Open/rename/preferences issue only their typed application operations. No SQL resubmission, filesystem workbench state, localStorage/IndexedDB authority, credentials in responses or payloads in telemetry |
| Cutover | Matching current definitions work across installed consumers; missing/foreign definitions and old configuration reject before effects. Existing data and uncertain operations are preserved |

Use the owning Document/client component and real-disk fault checks first.
Extend the existing installed fixtures
[`board_workbench.py`](../../tests/interfaces/installation/board_workbench.py),
[`board_profiles.py`](../../tests/interfaces/installation/board_profiles.py) and
[`server_board_package.py`](../../tests/interfaces/installation/server_board_package.py),
plus the real browser workbench/profile suites. Preserve their independent
catalog/SQL denial and Host/Origin coverage with the new profile mechanism.

For Board implementation, use the existing tasks in
[`tasks/transit-board.just`](../../tasks/transit-board.just):
`just transit-board::install`, `just transit-board::check`,
`just transit-board::workbench-test`, `just transit-board::workbench-browser`
and `just transit-board::test` as affected. Add persistence/fault coverage to
the owning tasks; do not invent commands that merely report success. Select the
affected `just ci clean --lane NAME` lanes from the repository's actual lane
inventory once the implementation/removal map is frozen. Run against committed
HEAD and report component, installed, browser and resource evidence separately.

Update the public [Board guide](../handbook/guides/inspect-board.md),
[workbench guide](../../apps/transit-board/docs/workbench.md),
[Board API](../handbook/reference/board-api.md),
[local server guide](../../apps/transit-cli/docs/server.md), configuration/example
owners, and the Document/application references as behavior lands. Record
executed evidence in qualification history. This plan-only change requires the
repository documentation link/fence and whitespace checks; it does not run or
claim the implementation acceptance matrix.

### State, browser and installed acceptance

Specify a finite Board interaction model alongside the existing
[console/result models](../../tests/verification/models/README.md). Use bounded
scopes, readers and request generations to explore event reorderings, hidden
views, denial and reconnect. Export traces and replay them against the actual
TypeScript reducer/effect boundary. Include negative controls that remove
generation matching, denial clearing or explicit-Run guarding; an independent
model without implementation replay is insufficient. This proves only the
stated finite safety properties, not arbitrary browser scheduling or latency.

| Scenario | Required oracle and forbidden outcome |
| --- | --- |
| Reported startup and SSH forwarding | Real embedded inspection-only Board at `/?status=all&sort=pid` and `/workbook`, plus catalog-only, SQL-only and fully configured fixtures. Same-origin forwarded requests succeed; wrong Host/Origin rejects. No generic connection error for known missing configuration, credential copying or indefinite `QueryDisabled` loop. |
| Failure classification | Inject disabled configuration, 403, 429, unavailable upstream, malformed/incompatible response and service restart separately. Assert typed state, offered remedy, bounded request count and continued use of unrelated authorized views. |
| Visual/grid agreement | Independent signed storage and `SHOW STORAGE FOR` observations with known fixture changes; assert identical basis within each visual/grid pair. Exercise null, zero, wide counters, partial backlog and changed definition. Never compare independently acquired cuts as if identical. |
| Storage lifecycle | Write accepted WAL data, observe bounded maintenance and reopen the durable fixture; distinguish logical change from physical progress and volatile counters from durable frontiers. No browser mutation or invented deletion/reclaimability conclusion. |
| Race and disclosure | Delay an old success across selection, denial, hide/show and scope replacement. Both chart and grid stay cleared; Inspector cannot resurrect old data. Revoke only one feature and verify unrelated authorized features remain usable. |
| Statement lifecycle | Explicit Run once, change draft, lose response, advance windows, receive verified empty/completion, close early and lose close acknowledgement. Shared-client oracle preserves identity, partial coverage and cleanup uncertainty; no fresh SELECT on retry or visibility. |
| Removal and recovery | Assert both named sections absent from Operations, Table storage reachable without Explain, bindings reachable in Definition, and exact active-session/pin recovery through the replacement route after browser and service replacement. |
| Historical/computation evidence | Traverse retained definitions and row locations with separate grants; inspect a completed managed revision while a successor blocks/fails. No auto-pin, fabricated full coverage or replacement of last-complete evidence by pending progress. |
| Accessibility and bounds | Real keyboard grid/visual selection, focus return, screen-reader descriptions, reduced motion, zoom and narrow layouts. Bounded catalog/graph/reader/request counts under concurrent tabs and large retained data; no protected values in browser persistence or transition logs. |

Use the existing [Board tasks](../../tasks/transit-board.just): `check`, `test`,
`workbench-test`, `workbench-browser`, `relational-test` and
`relational-browser`, plus query/Live/application and affected connector checks
when their adapters change. Extend the real fixtures in
[`tests/interfaces/board`](../../tests/interfaces/board/),
[`board_workbench.py`](../../tests/interfaces/installation/board_workbench.py)
and the existing Playwright suites. Owner contract changes require their
catalog/SQL/protocol tests and regenerated neutral fixtures before browser work.

Before pushing implementation, select affected committed-HEAD clean lanes from
the current CI inventory: `installation-ui` and `browser`, plus `interfaces`,
`core` and `formal` where shared contracts or models change. Record skipped,
failed and incomplete tasks explicitly. Preserve existing 128-file/8-MiB
embedded assets and five-JavaScript-asset/900-kB checks. Measure request counts,
first useful observation, render/selection delay, resident memory and reader
release under named fixtures; fix numeric acceptance budgets before P7 rather
than claiming performance from wireframes. Keep bounded DOM and data residency
independent of retained cardinality.

Current behavior and setup remedies land in the Board guide/API and component
workbench/configuration guides with each implementation. Publish the UI state
model and its assumptions in the owning service-interface Internals account;
visual rationale stays in the registered `board-data` review sequence. Record
executed source-attributed results in qualification history. This planning
change runs documentation checks only and establishes no new runtime evidence.

### Completion evidence

Include index discovery, build/rebuild progress, generation/source coverage and
plan inspection in real browser journeys. Preserve the distinction between
estimates and measured execution. Create/rebuild/drop actions require the owning
separately authorized administrative capability; inspection stays read-only and
editing SQL does not start maintenance. Exercise interrupted builds, unavailable
indexes and stale views without presenting them as ready or complete.

Run the real embedded Board against supported installed services and durable
fixtures, with independent public SQL/SDK results as oracles. Prototype screenshots
and browser mocks alone do not establish completion. Define browser coverage,
resident-work and response/render budgets before implementation qualification;
publish measured conditions and limits rather than inheriting timings from a
design image.

| End-to-end journey | Required observations and failure cases |
| --- | --- |
| Discover and inspect | Find an authorized object in a catalog larger than one page, inspect its definition, explicitly preview data and profile a column. Exercise rename/drop, partial search, denied metadata, revocation after buffering, missing history and large/wide results. Compare exact five-state/numeric values and profile denominators with the shared owner. |
| Compose and explain | Inspect a candidate join, insert SQL without execution, run it and change the draft. Keep the earlier result's identity and completeness intact. Exercise empty and multi-batch results, partial prefixes, command counts, reader close, expired investigation pins and independent versus atomic source bases. |
| Save, share and resume | Save a multi-cell workbook through its public owner, reopen it after browser/service replacement and inspect its recorded basis. Handle concurrent edits, missing or withdrawn resources and current disclosure policy. A locally remembered or shared result must not bypass authorization or promise unowned retention. |
| Execute and recover | Exercise supported autocommit and explicit transaction sessions, provisional results, uncertain commit, cancellation races and original-operation recovery. Show Live scope/budget exhaustion and pause without silently resetting the budget or starting administrative work. |
| Explain changing computation | Advance an upstream source while viewing lineage. Distinguish last complete result from pending update, unrelated panel cuts from atomic evidence, and recorded effect from remote outcome. Retain truthful process/resource and connector inspection during unavailable upstream reads. |
| Compare, review and publish | Compare branches, inspect DDL blockers and request review under the configured policy. Exercise disabled merges, disjoint changes violating a domain constraint, moved targets, changed candidates, revoked approvers, incomplete impact results and lost publication replies. Never infer permission from a preview or silently dispatch external effects. |
| Operate the installed interface | Start the packaged Board, follow real dataset/computation links and use keyboard navigation, focus management, zoom, screen readers and non-color state cues. Check spacious 2560 × 1600 and 1440 × 1000 layouts, narrow/zoomed layouts and large-table internal scrolling. Secondary inspectors must not make the primary task unusable. |

Verify authority boundaries at the service as well as in the browser, including
direct API attempts, stale/cross-scope caches and stronger configured identities.
No private value may become public through search, profiles, diagrams, export or
shared workbook links. Bound polling, graph expansion, active readers and resident
rows independently of retained objects/results. Preserve control capacity when
data requests stall.

Record executed component/service/browser evidence in [the proof ledger](../history/qualification/README.md),
with independently reproducible fixtures and actual source revisions. Updated
screenshots must come from the installed implementation and match its qualified
states. Focused Board proofs close here; later
[combined qualification](46-qualification-and-benchmarks.md) repeats the cross-caller
journeys at one release revision and does not postpone these acceptance gates.

## Delivered scope and evidence

### Contextual Inspector implementation

Implementation was authorized after the D3 review PR merged on 2026-10-30.
The delivered slice keeps the theme and replaces the workbench topology:
horizontal Data/Workbooks/Operations activities, optional dataset/cell navigation,
one shared Inspector, expansion into the workspace and a narrow-screen replacement
layout. Dataset definitions, schema columns, bounded result profiles and result
observation/completion evidence use their existing public clients. Selection
retains identities only; authorized data stays with its current reader.

The dataset's observed branch/object/definition remains above the workspace.
Workbook connection scope is not relabeled as a common branch or snapshot.
Inspection/expansion does not submit SQL, replace a result or discard drafts.
Published application navigation, definition recovery and the existing Operations
routes retain their owners and authority. The current interaction is described
in the [workbench guide](../../apps/transit-board/docs/workbench.md).

Dedicated Changes navigation, exact branch-comparison projections, object storage
sharing/reclaimability and measured operator metrics remain open delivery work.
No synthetic study values or unsupported actions enter the installed interface.
The milestone remains **In Progress**. Executed controls, clean-checkout outcomes
and remaining qualification limits are recorded in the
[Inspector proof account](../history/qualification/interfaces.md#board-contextual-inspector--2026-10-30).

### Operations and observation delivery — 2026-11-01

The implementation from `origin/main` at `0c64c4b03` delivers the first P0–P4
journeys below. Safe deployment discovery distinguishes configured Catalog,
SQL, relational, query, reactive and application connections from current read
access. An inspection-only built-in deployment lands on Operations; direct
Catalog/Workbook links explain their missing configuration without disabled-read
polling. Published interfaces retain their declared entry and recovery paths.

Operations pairs real node capacity/allocation and selected Table frontier
visualizations with exact grids and one Inspector. Catalog Table storage now
uses the same exact-binding public read composition as the relational caller,
without Explain, SQL execution or new maintenance authority. Relational query
controls and original-session cleanup move to `/recovery/relational`; interface
bindings move to Definition. Both requested panels are absent from Operations.

One deterministic observation reducer now owns Catalog, dataset metadata,
Workbook connection metadata and Operations reads, with typed failures,
generation fencing, visibility cleanup and bounded retry delay. Unavailable
Workbook metadata clears rows and Inspector content while retaining the shared
reader's original identity. Reconnection observes that result without rerunning
SQL. Current behavior and the transition model live in the
[workbench guide](../../apps/transit-board/docs/workbench.md#operations-and-observation-states)
and [interface Internals](../handbook/internals/service-interfaces.md#board-observation-state).

This is a focused delivery, not completion of P0–P4 or the milestone. Existing
process, query, reactive and published-interface lifecycles still have separate
owners; a global scheduling budget, independent temporal model with trace replay
and negative controls, broader failure/layout coverage and measured performance
budgets remain open. The reducer's bounded transition exploration is implemented,
but does not establish those stronger gates. M10 retained-definition/placement
inspection remains available; richer placement diagrams, M12 computation
neighborhoods, durable/governed workbooks and P5–P7 closure remain future work.
The milestone remains **In Progress**.

Executed browser/API evidence, the clean browser preparation workaround and the
incomplete installation lane are recorded in the
[Operations proof account](../history/qualification/interfaces.md#board-operational-inspection-and-connection-states--2026-11-01).

### Reactive ownership delivery (R1) — 2026-11-02

R1 centralizes ordinary observation effects and adapts statement presentation
around the shared `StatementReader`. Configuration, visibility, scope replacement,
deadlines and typed refusals now invalidate disclosure through explicit owners.
Reconnection observes the original result without resubmitting SQL. Lost cleanup
replies remain visibly unconfirmed. Process/resource inspection retains its
existing explicitly stale evidence policy during transient loss; denial and
scope replacement clear that evidence.

All public browser transports use one per-tab scheduler: two active read slots,
one separate control/cleanup slot, bounded queues and staggered read starts.
Query/Live, reviewed publication and relational recovery retain their shared
domain owners and original saved intents. The
[frontend owner inventory](../../apps/transit-board-web/README.md) records their
distinct lifecycles; the workbench guide and Internals own current semantics.

Independent finite observation, statement and admission graphs replay against
production TypeScript with model and implementation negative controls. Concrete
tests separately cover asynchronous dispatch, queue cancellation and response-body
ownership. Real installation fixtures provision all four Catalog/SQL combinations
with distinct read subjects and exercise same-origin local forwarding. These
checks do not establish arbitrary network progress, SSH security or the proposed
R4 resource/performance targets. Executed source-specific results, corrected
regressions and remaining limits are recorded in the
[R1 qualification account](../history/qualification/interfaces.md#board-reactive-ownership-and-independent-connection-profiles--2026-11-02).

R2's retained-storage placement and maintenance inspection merged in
[PR #338](https://github.com/spoke-sh/transit/pull/338), followed by the proposed
R3 managed-computation projection and neighborhood.
R4 retains the unresolved historical TLS-replacement cause, the newly observed
managed-table authorization refusal after replacement/resume, installed capacity
refusals and the SQL-only Run timeout, measured resource budgets and broader
accessibility checks. R5 and the original milestone gates
remain required; this delivery does not complete M31.

### Readable storage delivery (R2) — 2026-11-02

Merged [PR #338](https://github.com/spoke-sh/transit/pull/338) implements binary
byte quantities with exact detail/copy, shared retained
catalog inspection in Data and Operations, linked physical-definition and
row-placement diagrams/grids, and maintenance settings/state. It uses the
existing public read operations and one selected page; inspection acquires no
retention and starts no query or maintenance. A mismatched historical cursor
now retains its binding diagnosis instead of becoming an internal failure.

The user's bundle refinement is implemented as dynamic feature boundaries and
narrow public client/validator entries. The measured bootstrap is about 689 KiB
across four scripts; the largest script is about 468 KiB. Build guards and
installed delayed/failed-download checks preserve the embedded host's limits
and shell navigation. The [source-attributed account](../history/qualification/interfaces.md#board-readable-storage-and-deferred-features--2026-11-02)
records the exact byte comparison, checks, failures and remaining gaps.

The focused installed storage/API/browser schedule passes at `c88f2dcab`,
with matching rebuilt executables, automatic local access and revoked-restart
checks from main.
[Real D4 figures](../design/board-data/D4.md#installed-figures) are ready for
layout review. The default attempt at that source stops during profile
provisioning with `StaleAuthorizationRevision`. Earlier full attempts encounter
retained-setup capacity refusals; their independent connection-profile passes
remain separately attributed. The focused pass does not qualify the full schedule
or erase those failures. The branch includes `origin/main` at `edeb8618c`, including
automatic local access, saved-declaration recovery and the later Queue/release
changes. The qualification account distinguishes each tested revision.
This does not close R2's full acceptance matrix: metadata-only/SELECT-only
subjects for the new placement fixture need a separate authority schedule,
and manual screen-reader/native-browser-zoom review remains open. Broader
clean-lane outcomes belong in the qualification account. R3 and R4 retain their
separate computation and reliability/performance scopes; M31 remains In Progress.

### Delivered baseline and remaining obligations

PR #326 delivered independent configuration discovery, usable inspection-only
landing, typed observation failures, node/Table storage visualizations and the
Operations separation. Catalog, dataset metadata, SQL connection metadata and
storage use the deterministic observation reducer. Result readers, process and
resource inspection, finite Live and published interfaces retain other lifecycle
owners. The next work composes those owners and their effects; it does not give
the observation reducer authority over SQL settlement or Live controls.

The [qualification record](../history/qualification/interfaces.md#board-operational-inspection-and-connection-states--2026-11-01)
establishes focused final-source browser/API checks and an earlier clean browser
lane. It leaves three concrete gaps relevant to this sequence: separately
provisioned catalog-only/SQL-only installations, independent model-to-implementation
trace replay, and a complete installation lane. The installation lane stopped at
a SQL read after TLS replacement; its cause remains unresolved. No earlier pass
qualifies a later source automatically.

### PR boundaries and dependency order

| Review unit | Concrete result | Dependency and existing plan coverage |
| --- | --- | --- |
| **R1 — Reactive ownership and executable state evidence** | Shared read scheduling, composed lifecycle adapters, independent finite model/replay and real independent-configuration fixtures | First implementation PR; completes the remaining P0/P1/P4 obligations within the supported profiles and preserves P2 |
| **R2 — Readable quantities, storage placement and maintenance inspection** | Consistent binary-unit quantities, selected retained-definition/row-placement diagrams and maintenance budget/state views, linked to their grids and exact Inspector evidence | R1 plus existing M10 historical callers; completes remaining P3 visual work and the storage part of P5 |
| **R3 — Computation evidence** | Read-only public projection and bounded source → computation → output inspection with last-complete and pending evidence | R1 plus M12 managed lifecycle/revision owners; follows R2 for delivery, without depending on its storage renderer |
| **R4 — Installed and measured acceptance** | Common-revision installation/browser/model results, performance budgets and accessibility evidence for R1–R3 | Measure and investigate from R1 onward; final run follows R3. Closes this delivery sequence, not all of P7 or M31 |
| **R5 — Durable workbooks and governed changes** | Shared persistent investigations, transaction presentation, comparisons and Changes workflows | Later delivery units in this milestone after the owning M21/M28/M29/M30 services meet the prerequisites below; retains P6 and full P7 closure |

Keep logical commits within each PR: transition/contract owner, consumers,
adversarial or installed proof, then current documentation and executed evidence.
If a prerequisite needs an owner fix, land and qualify that fix separately before
the dependent Board adapter. This sequence does not defer the original
[full completion journeys](#completion-evidence).

[Planning provenance and earlier records](../history/roadmap.md#m32)
retain the original source, decisions and qualification limits. The checklists
above own current delivery; earlier plans do not add another execution sequence.

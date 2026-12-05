# 13. Declarative serving and reactive dataflows

[Roadmap](README.md) · **Status:** In Progress

[Design](#design) · [Delivery](#delivery-checklist) · [Acceptance](#acceptance-checklist) · [Evidence](#delivered-scope-and-evidence)

## Outcome and scope

Publish Station-independent typed APIs and reactive observations through the shared server for browser and REPL clients.

**Next delivery:** Finish the shared publication and command contracts, then prove the first browser/REPL application before the coordinated consumer cutover.

**Planning review target:** 2026-12-11. Set or revise the completion forecast
after reviewing the next delivery unit, its blockers and the remaining acceptance
work. No implementation completion date is asserted by this documentation review.

## Design

### Prerequisites and current evidence

Build on the [data lifecycle](01-declarative-data-lifecycle.md),
[storage and retained changes](02-storage-and-query-performance.md),
[installed owners](03-live-storage-and-sql-cutover.md),
[statement results](04-statement-results-and-consumption.md),
[transactions](05-transactions-and-atomic-composition.md),
[Streams and Queues](06-streams-queues-and-durable-runtime.md),
[gateway hosting](08-gateway-architecture-and-protocol-ingress.md) and
[shared clients](09-client-foundation-and-language-apis.md). Use each qualified
data kind; Document integration consumes [its own cutover](07-document-storage-and-station-decoupling.md).
Compose source declarations through [M12](12-application-modules-compilation-and-testing.md)
as its compiler supports them, while preserving independently executable SQL
and typed public operations. Full source-toolchain completion is not a prerequisite
for defining or exercising the serving contract.

The source audit at `a43ceee1d` identifies reusable owners and a real mismatch:

| Existing boundary | Evidence and limit |
| --- | --- |
| Serving and reactive sessions | [SERVING_V1](../../contracts/SERVING_V1.md) makes a Station ingress own a service; [REACTIVE_V1](../../contracts/REACTIVE_V1.md) stores sessions/subscriptions under that owner. Rehosting these adapters does not remove their Station dependency. |
| Declarative browser publications | [BROWSER_V1](../../contracts/BROWSER_V1.md) and [the runnable example](../../examples/declarative-browser/README.md) provide catalog administration, real Table snapshots and WebSocket watches. The executable projection excludes parameters, joins and aggregates; it polls watermarks and reconnects with a new snapshot, without a replay cursor. Typed administration is not executable publication SQL. |
| Shared results and publication models | [SQL_RESULTS_V1](../../contracts/SQL_RESULTS_V1.md) and [PUBLISHED_RESOURCE_V1](../../contracts/PUBLISHED_RESOURCE_V1.md) provide result/disclosure and resource definitions to reuse. Pure projection helpers and model tests do not establish a complete installed API. |
| Application interfaces and Board | [APPLICATION_V1](../../contracts/APPLICATION_V1.md), [the interface model](../../packages/zig/transit-station-app/src/Model.zig) and [Board's definition](../../apps/transit-board/board.sql) include screens, themes and renderer bindings. [Board](../../apps/transit-board/main.zig) separately dispatches handwritten API routes. These remain current implementations until their consumers migrate. |

Preserve recorded guarantees and evidence during the cutover. A new milestone
does not reset unfinished work or certify the combination of existing slices.

### Ownership and dependency direction

Definitions, publication revisions, policy and any durable subscription progress
belong to the Control & Policy Plane and database storage owners. Fuze evaluates
queries and dataflows over public authorized data operations. Gateway adapters
bind transports to those operations; they own sockets and bounded buffers, never
an independent catalog, permission store or execution ledger. Station may use
these capabilities through an optional adapter above them. The shared serving,
subscription and client implementation must have no transitive Station dependency.

| Owner | Boundary with this milestone |
| --- | --- |
| M4 / M5 / M6 | Own statement completion, atomic decisions and retained Stream/Queue history. Serving preserves original operation identity and commit boundaries; it does not invent a second transaction or retry protocol. |
| M8 / M9 | Own gateway infrastructure and shared client foundations. This milestone supplies the publication/subscription semantics and installed web/REPL proofs those adapters consume. |
| M12 | Owns source modules, compilation and testing. Emit declarations through this milestone's ordinary SQL owners; no separate UI language or hidden deployment authority. |
| [M14 managed computations](14-sql-and-dataflows.md) | Owns general managed scheduling, incremental operators and complete analytical/dataflow execution. This milestone owns how clients bind inputs, observe results and subscribe. Initial finite queries, snapshot refresh and retained Stream delivery do not wait for a general incremental engine; broader maintained queries use M14's qualified outputs. |
| [M23 service/SDK coverage](23-service-and-sdk-coverage.md) | Expands type, language and transport coverage after the shared serving contract; representative browser and REPL clients are required here. |
| [M29 control and policy](29-control-and-policy-plane.md) / [M30 published resources](30-published-resources-and-investigations.md) | Extend existing authorization with enterprise policy and enriched resources, disclosure and retained investigations. Reuse their delivered models where applicable. Basic publication and subscriptions cannot require those later milestones to finish. |
| [M32 Board](32-board-reimplementation.md) | Consumes public inspection, query and reactive operations. Workbench layout and broader workflows remain there; this milestone owns removal of the bespoke serving dependency and executable/package after migration. |
| [M34 reactive context](34-reactive-context-and-agent-activation.md) | Adds business conditions, governed context assembly and agent activation over the generic subscriptions delivered here. Basic reactivity has no MCP or agent prerequisite. |

### First complete application and scope

Use one tickets application throughout implementation and qualification:

| Declaration | Intended operation |
| --- | --- |
| Tickets Table | Typed ticket ID, project ID, status, title and revision, with native authorization and a stable definition identity |
| Open tickets query | A parameterized, bounded single-Table projection/filter; complete results carry schema and source evidence |
| Update ticket command | Typed ID, expected revision and changed fields; native conditional mutation with an original recoverable operation identity |
| Ticket events Stream | Explicitly declared ordered events with durable consumer progress; update plus event append uses the qualified common transaction |
| API publication | Named read, command and subscription capabilities, audience, transport bindings and budgets; publication itself grants no rights |

The browser and REPL first read the same query, submit the same command and watch
complete successor snapshots. Next, each consumes the retained Stream, disconnects
and resumes its original subscription. The Stream is application data, not an
automatic event log synthesized by the gateway. If a Table/Stream common decision
is unavailable in the selected installed profile, close that M5/M6 integration
gate before claiming update/event atomicity.

The first finite projection supports the current scalar browser types, NULL and
typed parameters. Explicitly reject unsupported operators, values and codecs;
never round wide integers/decimals or collapse missing/conflict/type-error into
NULL. Broader existing query consumers must retain their qualified value and
result semantics at migration, even when they exceed this first example.
General joins, incremental operator maintenance, arbitrary multi-source live SQL,
enterprise identity and agent activation retain their M14/M29/M34 owners.

Define net-relation-change semantics in the shared contract, but enable that
profile only when its computation owner can prove it. Initial implementation
must deliver finite reads, latest-complete-snapshot observation and retained
ordered Stream delivery. General incremental SQL is not a prerequisite.

### Decisions and contract owners

The retained D1–D6 decisions map to the following current contract requirements:

| Decision | Required boundary |
| --- | --- |
| D1 | One publication authority; shared serving has no Station dependency. |
| D2 | Typed declared operations bind exact resources and results, not arbitrary server callbacks. |
| D3 | Commands preserve native acceptance, original identity and uncertain-outcome recovery. |
| D4 | Finite results, latest complete refreshes and retained ordered events remain distinct profiles. |
| D5 | Attachment, resumption, cancellation, retention and current disclosure rights have explicit owners. |
| D6 | Migrate definitions, retained artifacts and all consumers through one coordinated current-v1 cutover. |

#### Publication, operations and authorization

Use one catalog publication, with immutable revisions and conditional replacement.
Its stable identity consists of catalog scope, branch and resource identity; route,
canonical name, source path, host instance and Station PID are not that identity.
Keep the PublishedResource definition and schema/dependency commitments. Extend its
operation binding through BrowserAdministration's ordinary typed owner, with SQL
lowering to that same owner. No independent gateway definition registry is allowed.

A publication names operations with four explicit kinds:

| Kind | Bound owner | Initial admission rule |
| --- | --- | --- |
| Finite query | Direct query execution and shared SQL result readers | Compiled single-Table projection/filter, declared typed parameters, exact source definition and result schema |
| Command | Native database mutation/transaction and saved-work recovery | Typed Table conditional update; explicit expected row revision and original client token |
| Inspection | Existing public catalog, managed-computation or native inspection operation | Fixed typed operation and scoped arguments; never arbitrary callback registration or raw storage access |
| Subscription | Catalog subscription control plus direct source/history owner | Explicit latest-complete-snapshot or ordered-Stream profile; parameter changes establish a new generation |

Publication validation, acceptance, physical activation and withdrawal are separate.
An unhosted declaration remains inspectable. Route collisions and unsupported
source/type/profile combinations reject activation with attributable reasons.
Replacement does not relabel accepted commands, result readers or retained cursors.

The publication declares its audience, transports and resource budgets; it creates
no privileges. Protected operations require the current authenticated subject's
native source rights. Publisher-backed public reads explicitly use the published
read authority and expose only the fixed query's permitted output. They cannot
inherit write, administrative or arbitrary SQL capabilities. Commands in the first
profile require an authenticated caller. Native/local entry points use the same
owner without HTTP loopback or a private Board signer.

Browser provider/identity/session bindings remain their existing authority. The
shared API consumes the authenticated identity; it does not add an identity store.
Host/Origin, trusted TLS termination, CSRF policy and native authorization stay
separate checks. Recheck current publication and source authority after buffering,
including schema, counts, progress and empty results. Cleanup may release already
owned resources after read revocation without disclosing data or renewing a lease.

#### Original command acceptance and recovery

Use [DirectClientToken](../../packages/zig/transit-catalog/src/DirectClientToken.zig)
for the original client-token binding to saved native work. The account scope
includes stable publication and operation identity. Revision, parameters and the
selected target belong in the committed intent, not in a new deduplication account:
changing them under the same token must conflict. Credential/role rotation cannot
create a new identity for a previously accepted command.

The owner freezes the exact public operation, publication/source definitions,
parameter values, expected mutation basis and native saved-work reference before
dispatch. A committed binding is admission of original work, not completion of
its data mutation. Recovery reads that reference and settles the same work; neither
HTTP retries nor a gateway crash may compile/reissue a new mutation under a fresh
token. Conflicting reuse returns original-versus-supplied evidence under current
authorization. A missing response remains uncertain, never an inferred rejection.

Publication fencing and native admission must be coordinated by the catalog/data
owners. Existing token `Fence`/`Lease` records provide a useful mechanism but
currently require the same principal/connection. A caller cannot borrow a
publisher's fence as if it granted caller rights. P2/P3 must add the explicit
authorized publication check at the native boundary and qualify its race with
withdrawal. A gateway-side read followed by an unfenced write does not satisfy
this decision. Reuse the native saved-work state machine and its catalog ordering;
do not add a second gateway journal or require an actor/Queue for a Table update.

The first tickets update and event append share the qualified Table/Stream
transaction. A common transaction decision establishes their atomicity; sequential
HTTP calls cannot. External effects retain recorded intent, policy and uncertain
outcome owners above this base. Cancellation of observation never rolls back a
command. Preserve the existing command outcome even if result delivery fails.

#### Result and subscription profiles

Finite results reuse [SQL_RESULTS_V1](../../contracts/SQL_RESULTS_V1.md): one schema,
typed rows, observation basis, authoritative terminal outcome and bounded cleanup.
Physical batches and EOF cannot manufacture a complete result. Do not collect a
whole unbounded result to make it appear atomic to a client.

| Profile | Progress and reconnect | Snapshot acquisition rule |
| --- | --- | --- |
| Latest complete snapshot | A generation and complete result revision; coalescing allowed. Reconnect may report a clearly identified new basis. | Acquire an exact finite result and check source progress after attaching observation. A racing write schedules a successor; no stale result is labeled current. |
| Ordered Stream | Original durable subscription, exact source definition, attachment generation and processed frontier. Replay may repeat identifiable events after a lost ACK. | Start at an explicit retained position. An optional snapshot must come with a source-owned handoff cut; a current Table scan cannot invent a Stream starting position. |
| Net relation changes | Contract distinguishes net changes from source events. Activation refuses until the computation owner supplies qualified revisions/deltas. | Requires that owner's complete revision and handoff evidence; it is not synthesized by snapshot comparison while claiming every event. |

Maintain independent partition positions unless a source owner proves common order.
ACK advances a verified contiguous processed frontier under the current attachment
generation; it does not assert exactly-once client effects. An ordered cursor binds
subscription, generation, publication/source definitions and partition progress.
Its integrity does not grant read rights. SSE Last-Event-ID and WebSocket frames
carry the same progress, without their own checkpoint store.

Separate ephemeral interests from explicitly durable subscriptions. Durable control
records belong to the catalog; retained coverage belongs to the Stream/history
owner. Attachment leases fence competing connections and bound live work. They do
not authorize history expiry. Slow-consumer limits, pin ownership and eventual
cleanup must be explicit. Missing retained coverage produces a typed gap/refusal;
resume never silently resets ordered delivery to a fresh snapshot.

#### SQL and schema cutover

SQL publication lifecycle operations must lower to the typed owner for validate,
create, conditional replace, inspect and withdraw. Typed and SQL callers must
produce the same immutable binding and original-operation recovery reference.
Administrative declarations require explicit submission. Source compilation is
offline and adds no publication authority. Reference grammar/parser acceptance is
not sufficient evidence to advertise a command.

P2 must add the executable grammar and emitted fixtures together with that owner;
the first review intentionally publishes no guessed SQL spelling or wire tag.
The exact owning type definitions will generate the replacement OpenAPI, AsyncAPI
and client validators. The following independent cases are required before P0's
contract work is considered complete:

- Same client token with changed publication revision/parameters conflicts;
  original intent and outcome remain addressable after credential replacement.
- Unsupported operators, parameter domains and codecs reject before execution;
  wide integers/decimals, NULL and other cell states cannot be conflated.
- Empty, multi-batch and interrupted results have distinct terminal evidence.
- A parameter generation change cannot relabel a late result or submit a command.
- A source changing `A → B → A` may coalesce snapshots but must preserve both
  ordered events when that profile is selected.
- Lost ACK and competing attachment preserve one processed frontier; withdrawal,
  changed definitions, revoked rights and unavailable history refuse disclosure.
- Source-language output and direct SQL yield the same typed declaration; display
  declarations, arbitrary callbacks and an implicit Station ingress reject.

These cases are a contract-fixture checklist, not executable proof. P0 remains
open for the generated definitions and independent fixtures; this review fixes
their ownership and required behavior without publishing a competing current v1.

## Delivery checklist

- [ ] Finish the shared publication and command contracts, then prove the first browser/REPL application before the coordinated consumer cutover.

### Work packages and review boundaries

Each package can contain multiple logical commits. Existing public behavior stays
intact until the coordinated cutover; component results do not establish an
installed serving profile. Scope and evidence move together in each review unit.

- [ ] **P0 — Contract and migration inventory** — Settle D1–D6 in owning contracts; classify every current endpoint, consumer and retained record; define identities, result/event schemas, admission and snapshot handoff; create independent positive/negative fixtures and grammar cases
  Exit: Reviewed capability matrix, migration disposition per existing profile, no unresolved acceptance/authorization owner
  Prerequisites: Existing M4/M5/M6/M8/M9 contracts; qualified data kinds only
- [ ] **P1 — Neutral dependency extraction** — Refactor serving roots/manifests; extract shared HTTP mechanics; move Station/captured-query/connector adapters above neutral modules; separate browser authentication from publication hosting without duplicating state
  Exit: Recursive manifest/build-module checks plus a minimal compiled host with no Station imports; existing transport and provider negative controls pass
  Prerequisites: P0
- [ ] **P2 — Catalog publication and installation** — Extend BrowserAdministration/PublishedResource with typed operations and transport bindings; add ordinary SQL execution and migration receipts; implement dependency validation, conditional replacement, withdrawal and bounded discovery
  Exit: Typed callers and SQL reach the same catalog revisions; crash/lost-reply installation resumes original work; publication neither grants rights nor executes requests
  Prerequisites: P0–P1; M12 lowering where supported
- [ ] **P3 — Finite API and original command outcomes** — Connect native/local and HTTP dispatch to shared result readers and database operation recovery; validate parameters/codec; expose status and cleanup; co-host via NativeServer and server configuration
  Exit: Installed candidate tickets read/update through browser and REPL, including empty/multi-batch reads, lost write reply, denial, restart and no Station actors
  Prerequisites: P2
- [ ] **P4 — Latest complete snapshots** — Bind source observations and parameter generations; establish snapshot-to-watch handoff; implement refresh scheduling, cancellation, withdrawal and bounded coalescing; expose SSE and WebSocket through one owner
  Exit: Concurrent writes during acquisition cannot disappear behind a falsely current snapshot; slow/disconnected clients see explicit status and complete successors; every-change claims are refused
  Prerequisites: P3; M8 notification/wait hooks or explicit bounded fallback
- [ ] **P5 — Retained ordered subscriptions** — Add durable control/progress records over direct owners, map Stream groups/cursors/checkpoints, fence attachments and retain required history; implement resume, acknowledgement, gaps and cleanup
  Exit: Restart and lost acknowledgements preserve the same subscription and ordered coverage, including intermediate A → B → A events and explicit history loss
  Prerequisites: P2, P4; M6 retained-history/consumer contract
- [ ] **P6 — Shared clients and existing consumer migration** — Evolve TS reactive consumption/validators and Zig shared callers; integrate the REPL with shared typed outcomes; migrate finite/captured/Station examples through optional adapters; regenerate OpenAPI/AsyncAPI/client types
  Exit: Independent browser and terminal peers verify the same values, outcomes, progress and errors; browser requires no Board signing proxy; original recovery identities survive supported recovery
  Prerequisites: P3–P5
- [ ] **P7 — Board, UI-definition and public-v1 cutover** — Replace bespoke routing with declared shared operations, serve immutable frontend assets, move presentation configuration to frontend code; migrate interface consumers, deployment/configuration and retained state; remove superseded wire/ABI surfaces and Board artifact
  Exit: All affected callers cut over together; installed Board and a second app use the same serving host; incompatible definitions reject before execution
  Prerequisites: P1–P6 and migration preflight
- [ ] **P8 — Qualification and public documentation** — Run focused and committed-source integration gates at one revision; publish current operations/limits; verify package contents and installed remote/local modes
  Exit: Milestone completion matrix passes with attributable evidence; no legacy executable, hidden Station requester, skipped proof or unfinished migration
  Prerequisites: P7

The first review should contain P0 and a small P1 extraction with its dependency
proof. The first vertical implementation target is P2–P4's tickets application;
demonstrate it before expanding publication kinds or migrating Board. P5 and P6
can develop against settled fixtures, but public release still waits for P7.
P3 includes a minimal shared client facet used by both clients; P6 extends it and
migrates existing consumers rather than replacing throwaway per-client protocols.

#### Board route migration map

Resolve missing public operations in their domain before declaring routes. Do not
move `main.zig`'s switch into a new generic-looking Board service.

| Current surface | Destination and preservation requirement |
| --- | --- |
| `/api/v1/catalog`, `/api/v1/computations` | Public DirectCatalogRead/ManagedInspection operations, available to native clients and published with bounded read-only policy |
| `/api/v1/sql-read`, `/api/v1/workbook` | Shared ReadWorkspace/WorkbookWorkspace semantics and result lifecycle; session-local draft graphs remain distinct from durable managed computations |
| `/api/v1/query`, `/api/v1/relational` | Existing typed finite/captured query owners through explicit capability adapters; preserve uncertain submissions, exact result basis and separately configured scope |
| Atlas, process/resource/record and HTTP/gRPC/Document inspection | Public bounded inspection and pure, source-attributed projections. Keep framework codecs optional above generic serving; retain opaque unknown values and independent data-read grants |
| `/api/v1/application`, `/api/v1/interface` | Classify publication/command recovery separately from screen/theme/navigation data. Move presentation to frontend code and retire obsolete UI operations; preserve real application operation owners |
| Deployment discovery, `/health`, API descriptions, static assets | Shared host capability/health/schema publication and immutable asset mounts; health does not establish authorized API readiness |

Inventory uses of `transit-station-app` before removing any module: named
resources, named relational definitions, migration and ordinary application source
compilation are not equivalent to the retired screen/theme compiler. Update the
application grammar and fixtures only for the replaced interface definition path.

Preserve local and independently deployed remote inspection with explicit endpoint,
principal, origin, bind address and workspace scope through shared server
configuration. A denied/unavailable remote endpoint must not fall back to local
data. Migrate `server/Board.zig`, readiness/restart/shutdown probes, RuntimeRole,
build/Nix/release inventories, local/Compose/Kubernetes launchers and examples.
Remove the binary, basename dispatch, executable overrides and OCI/package output
only after these consumers use the shared server. Frontend and reusable browser
libraries may retain `transit-board*` names; this is not removal of the UI product.

### Endpoint and consumer migration inventory

The table covers the route families in the current serving, browser and Board
dispatchers. Operation-level schemas and consumers migrate with their family;
an unchanged URL does not establish definition compatibility.

| Current routes/surface | Current consumers | Destination and disposition |
| --- | --- | --- |
| `/serving/v1/command`, `/serving/v1/read` | Serving callers, finite examples and native/HTTP proofs | Shared typed command/status/result/disposition owners. Optional Station invocation adapters preserve their original call and outcome; ordinary database commands acquire no ingress PID. |
| `/reactive/v1/{discovery,control,challenge,events,read,websocket,openapi.json,asyncapi.json}` | Reactive example, TS client, signed native callers and transport/security proofs | One shared publication/subscription owner and generated transport descriptions. Replace service/PID identities and stored control formats in the coordinated cutover. |
| `/reactive/v1/client`, `/reactive/v1/client/control` | Private reactive client host and browser example | Migrate consumers to shared authenticated publication consumption. Remove the required private signing proxy and its superseded schema/routes with them. |
| `/auth/{providers,session,logout}`, `/auth/{provider}/{login,callback}` | Declarative browser example and provider integration proofs | Retain provider/session authorization and original challenge claims. Hosting consumes the shared neutral HTTP transport; any stored interpretation changes need explicit migration. |
| `/published/{name}/{snapshot,watch}` | Declarative browser clients and snapshot/watch proofs | Bind through the unified publication owner. Preserve public versus bound-identity audience and migrate current snapshot consumers before changing their profile. |
| Board `/api/v1/{catalog,sql-read,workbook,computations}` | Board workbench and computation browser proofs | Public DirectCatalogRead/ReadWorkspace/WorkbookWorkspace/ManagedInspection operations with existing scopes and typed results. |
| Board `/api/v1/{query,relational,application}` | Captured/relational/application workspaces and recovery views | Qualified query/application owners through optional adapters; preserve exact submitted identity, result basis and recovery. Classify real application operations separately from UI definitions. |
| Board `/api/v1/{capabilities,storage,atlas,processes}`, `/processes/{pid}/{mailbox,outbox,effects,payloads,history,journey,associations}` under the API prefix | Inspection/atlas views and native read proofs | Public bounded inspection operations. Keep current inspection/data grants distinct and source evidence intact. Framework interpretation stays above generic serving. |
| Board `/api/v1/resources`, `/resources/{resource}/{entries,participation,records,http/{exchange},grpc/{exchange},documents/{document}}` under the API prefix, and object detail routes | Resource and connector metadata views | Public authorized reads and pure projections. No provider/raw storage path; unknown application values remain opaque. |
| Board `/api/v1/interface` and compiled screen/theme/navigation definitions | Board frontend and interface compiler examples | Move presentation to ordinary frontend code; retire UI-only declarations and compiler branches. Retain named resource/relational definitions and real migration/compiler owners. |
| `/health`, Board `/api/v1/deployment`, `/openapi/v1.json`, immutable assets and frontend routes | Server readiness, launchers, browsers and package proofs | Shared listener/assets/capability reporting. Health is not authorized inspection readiness. Preserve remote scope and prohibit fallback to local data after denial. |

Audit source owners:
[signed dispatch](../../packages/zig/transit-serving-http/src/root.zig),
[reactive routes](../../packages/zig/transit-serving-http/src/ReactiveTransport.zig),
[private host](../../packages/zig/transit-serving-http/src/PrivateClient.zig),
[browser routes](../../packages/zig/transit-serving-http/src/BrowserRequest.zig),
[Board routing and parsers](../../apps/transit-board/main.zig).
The [Board route migration map](#board-route-migration-map)
owns the corresponding executable, configuration, build and launcher migration.

### Retained-record preflight and disposition

An upgrade must inventory the actual installation through current public read
owners before selecting a cutover. Directory presence, package names and exports
are not proof that accepted work is settled. These are required preflight
dispositions, not an implemented upgrade utility:

| Retained family | Required disposition |
| --- | --- |
| `SV1` config/binding revisions and per-principal policies (`c/b/v/p` keys) | Explicitly recreate publication through its new owner using an audited mapping of stable source identities and rights; service numbers/PIDs cannot become new rights implicitly. Preserve original definitions for recovery evidence. |
| `SV1` operations, active slots and rejected inputs (`o/a/e`) | Settle each admitted original native/Station identity or migrate through a verified preservation path. Pending, uncertain, timed-out and failed-delivery records cannot be counted as successful commands or resubmitted as new work. Retained terminal evidence must remain inspectable under the supported migration. |
| Reactive source revisions, sessions/subscriptions, active slots and observer time (`W/V/S/L/T`) | Reconcile original controls, close/fence attachments and explicitly dispose or migrate each interest. Preserve recorded source position; old int64 invalidation cursors cannot become durable every-event cursors. Never reset uncertainty by recreating the service. |
| Browser records: provider, secret, binding, publication, identity, challenge and session | Retain unchanged provider/identity semantics and exact DirectClientToken history. Publication conversion is conditional on its original revision. A claimed provider challenge cannot be replayed as a fresh external exchange; unresolved claims block destructive replacement. |
| PublishedResource descriptors and named query/resource definitions | Preserve object/definition/schema/dependency identity and grants. Refuse unsupported conversions; presentation metadata does not grant runtime authority. |
| Station application/interface definitions, migrations and saved publication plans | Separate screen/theme-only data from named resources, relational definitions and migration receipts. Remove UI consumers first; preserve accepted migration/publication outcomes. Do not delete the entire station-app package by name. |
| Captured query, Exchange/HTTP/gRPC results and saved client requests | Keep original captures, retained source/result references and definition identity. Use optional domain adapters or verified migration; exporting bytes alone does not resolve accepted work or authorize replay. |
| Local worksheet/workbook state and active finite result readers | Explicitly close/release live readers during drain. Session-local editing state is not a durable computation. Do not splice a newly executed query into an earlier result prefix. |

Record original definition, scope, identity, current outcome, dependent retained
references and chosen migration in the preflight evidence. Any unclassified record,
unreadable required history, unknown accepted outcome or absent preservation proof
blocks the destructive cutover. There is no fallback decoder, implicit empty store
or compatibility alias. Keep the old installation available for original-outcome
resolution until the explicit migration/drain prerequisite is satisfied.

### First extraction and remaining dependency work

`transit-http` now owns request construction, framing, single-attempt TLS transport
and borrowed response callbacks. Its only direct package dependency is
`transit-tls`. Station's HTTP adapter owns durable record encoding and admission
diagnostic projection. Browser/provider and application-effect callers use the
neutral package directly. The existing HTTP terminal wire bytes and capture order
are preserved, so this extraction changes no stored definition identifier.

The source dependency guard covers `transit-http` and `transit-http-server`.
Standalone compilation and independent real HTTP/TLS peers exercise the neutral
composition separately from the Station adapter. This is the small P1 extraction
specified for the first review, not the final minimal serving host proof.

Remaining P1 work must remove Station and legacy query dependencies from serving
semantics, separate optional adapters, and compile the complete neutral
serving/subscription/client graph. Extend the guard to those owners when their
cutover is real. P2–P8 still own executable publication SQL, installed browser/REPL
APIs, durable subscriptions, consumer migration, Board retirement and full
qualification. Milestone 13 is In Progress, not complete.

## Acceptance checklist

- [ ] Execute the milestone-specific caller or experiment criteria below; retain
  failures, incomplete outcomes and the limits of each profile.
- [ ] Verify the required dependency, authorization, recovery and resource boundaries
  through their owning checks before declaring the profile complete.
- [ ] Link executed results, update the public owners, and review every delivery
  and acceptance item before changing the milestone and index to Completed.

### Completion evidence

Declare an application with a parameterized open-tickets query, an authorized
ticket-update command and a retained event Stream. Install it through public
declarations in `transit server`, without Station, screens or themes. A real
HTML/TypeScript client and a REPL consume the same API and independently verify
values, schemas, publication revisions, source basis and command outcomes. Observe
changing results while commands execute, reconnect each client, replace the
server and inspect the original outcomes and subscription progress.

| Proof | Required observation |
| --- | --- |
| Dependency boundary | Shared serving/subscription/client packages compile without transitive Station imports; installed API use starts no Station actors or hidden requester processes. |
| Finite results and parameters | Empty and multi-batch results, wide integers/decimals, unsupported cell/type refusal, parameter validation and changed input generations agree across both clients. EOF, display limits and interrupted prefixes never imply completion. |
| Snapshot and change handoff | Writes racing initial acquisition, multi-object commits, pending recomputation and `A -> B -> A` preserve the selected profile. Compare completed views with an independent finite oracle; no partially committed result is published. |
| Recovery and accepted work | Lost command replies, duplicate submissions, restart, cancellation races and stale-definition requests preserve the original identity and outcome. Reconnection does not enqueue a new command or manufacture success. |
| Subscription lifecycle | Session close and durable resume differ; duplicate events/checkpoints, cursor tampering, changed schema, publication withdrawal and unavailable retained history produce the contracted outcome. |
| Authorization and bounds | Cross-audience reads, revocation after buffering, slow readers, exhausted budgets and growing retained history preserve denial, bounded resident memory and control progress. Cleanup remains available without renewed data access. |
| Installed consumers | Browser HTTP/SSE/WebSocket and REPL/native paths exercise the shared contract. Board inspection and a second application run through the shared server with no `transit-board` binary or hidden Board-only API authority. |

Component tests, generated OpenAPI/AsyncAPI, parser acceptance and a running socket
are separate evidence from these installed journeys. Record exact commands,
revisions, profiles and failures in the qualification ledger; this planning change
executes none of the proposed runtime proofs.

### Verification and acceptance matrix

Use independent expected values and deliberately failing controls. Extend existing
test owners rather than copying their infrastructure; register any new tasks in
the runner inventory and owning Just files before citing them as executable gates.

| Boundary | Required proof and existing home |
| --- | --- |
| Dependency direction | Add recursive package/module negative controls that fail on transitive Station/legacy-query imports; compile the minimal serving/client composition and inspect installed process/operation evidence. Existing package/binding boundary checks are a starting point, not this proof. |
| Publication and migration | Extend [published resource tests](../../tests/catalog/tables/published_resources.py), [declarative browser](../../tests/interfaces/http/declarative_browser.py) and installation/migration proofs: exact revision conflict, missing dependency, unauthorized publication, failed activation, interrupted replacement and original-work recovery. |
| Parameters and finite outcomes | Extend SQL result/session and HTTP serving tests with empty/multi-batch results, lossless values, invalid parameters, buffered revocation, cancelled readers, allocation pressure, partial transport output and changed generations. Count authoritative mutations independently after lost replies. |
| Snapshot handoff | Race writes and complete multi-object commits around source acquisition, watcher registration and final disclosure. Validate eventual complete successors under the declared refresh profile and that intermediate events are never falsely claimed as captured. |
| Ordered delivery | Extend direct Stream and [reactive tests](../../tests/interfaces/reactive/reactive.py): slow reader, lost ACK, duplicate frames, server restart, competing attachments, cursor tampering, revoked source, schema change and unavailable history. Test both ephemeral closure and durable reattachment. |
| Transport/security | Extend HTTP/TLS, [authorization-serving](../../tests/interfaces/http/authorization_serving.py), reactive limits and description fixtures: Host/Origin/proxy policy, identity binding, request/body/frame budgets, idle authority checks, deadlines and joined receive/write cleanup. Preserve existing provider/exchange guarantees. |
| Browser and REPL | Real installed browser and terminal peers use one published application over HTTP/SSE/WebSocket and native/local bindings. Compare typed results and progress independently; test pause/close/reload/restart and ensure denied buffered data is not disclosed. |
| Board and artifacts | Extend [server-board-package](../../tests/interfaces/installation/server_board_package.py), Board browser/workbench/query proofs, launchers and release checks: only `transit` needed for Board, exact configured remote scope, revoked inspection grant, no private storage access, no Board-only backend for the second app. |
| Growth and resource isolation | Increase retained publications/closed subscriptions/history with fixed resident budgets; exhaust data slots while close/recovery controls progress. Measure actual heap/OS allocations and result/refresh cost; bounded arrays cannot become total-history limits. |

Every implementation PR runs the baseline fast and handbook gates. Shared contract
changes additionally run `just check contracts` and affected package/caller checks;
browser changes run `just transit-board::check` and affected real browser proofs.
Server, console, SQL or gateway changes run `just test server-sql-types` and
`nix develop .#ci-experience --command just test console-latency-gate`. Use an
isolated measurement window/CI host for the latency gate; functional passes or
measurements competing with another campaign cannot replace it.

Before pushing implementation or test-infrastructure changes, run affected
`just ci clean --lane NAME` gates against committed HEAD. Select from the current
[suite inventory](../../tests/runner/suite.json):

- [ ] P1–P2: `core` and `storage-query`, plus `interfaces-connectors` when extracting
  HTTP transport and `interfaces-sql` when adding executable SQL declarations.
- [ ] P3–P5: `storage-query`, `interfaces-sql` and `installation-ui`; add the owning
  connector/relational lanes when their adapters change.
- [ ] P6–P7: `installation-ui`, `browser`, `launchers`, affected `interfaces-*` lanes
  and SDK lanes for actual ABI/generated binding changes.
- [ ] P8: combine affected lanes and the installed acceptance matrix at one revision;
  full clean qualification remains the integration/release gate.

Several serving/reactive proofs are registered as external tasks rather than
members of those clean lanes. Run the affected `just test serving`,
`serving-tls`, `serving-capacity`, `serving-lifetimes`, `serving-growth`, `reactive`,
`reactive-limits`, `reactive-client`, `reactive-refresh` and
`reactive-descriptions` tasks explicitly, plus affected placement/Compose/reference
proofs. A lane pass cannot stand in for an omitted external test. Preserve
recorded failures, uncertain writes and current bounds when adapting fixtures.

Record source, command, profile, original-operation evidence and limits in the
qualification ledger. Promote implemented semantics into Serving, Reactive,
Applications, caller, OpenAPI/AsyncAPI and Board references with each public
cutover. A documentation check or generated schema establishes no runtime support.

## Delivered scope and evidence

### Source audit and reuse map

| Source at the audited revision | Reuse and required change |
| --- | --- |
| [Serving manifest](../../packages/zig/transit-serving/build.zig.zon), [root](../../packages/zig/transit-serving/src/root.zig), [service contract](../../contracts/SERVING_V1.md) | Direct dependencies include Station and `transit-query`, which also reaches Station. Service identity/admission uses an ingress PID and turns. Replace the ownership model; a renamed executable or changed top-level import is insufficient. |
| [HTTP host manifest](../../packages/zig/transit-serving-http/build.zig.zon), [BrowserProviders](../../packages/zig/transit-serving-http/src/BrowserProviders.zig), [ApplicationEffectRuntime](../../packages/zig/transit-serving-http/src/ApplicationEffectRuntime.zig) | Browser/provider and effect helpers share this host with signed Station dispatch. They import request/transport types from `transit-station-http`. Extract neutral HTTP mechanics and separate optional effect/Station composition. |
| [HTTP listener](../../packages/zig/transit-http-server/README.md) | Already independent of Transit/Station; retain framing, deadlines, wait/control admission and joined cancellation. This milestone consumes M8's hosting rather than implementing another listener. |
| [BrowserAdministration](../../packages/zig/transit-catalog/src/BrowserAdministration.zig), [BrowserDeclarations](../../packages/zig/transit-catalog/src/BrowserDeclarations.zig), [BrowserRecordStore](../../packages/zig/transit-catalog/src/BrowserRecordStore.zig) | Typed preparation, conditional publication and paged immutable control records already exist. Records reuse DirectClientToken; do not add a gateway journal. Publication validation currently rejects parameters and multiple dependencies. Publication SQL remains missing. |
| [PublishedResource](../../packages/zig/transit-catalog/src/PublishedResource.zig), [published-resource contract](../../contracts/PUBLISHED_RESOURCE_V1.md) | Reuse stable identities, parameter domains, dependency/schema bindings and disclosure metadata. Consolidate browser/API publication around this authority; do not create a parallel resource catalog. Optional presentation descriptors are not a UI runtime. |
| [BrowserRuntime](../../packages/zig/transit-serving-http/src/BrowserRuntime.zig), [BrowserSnapshot](../../packages/zig/transit-serving-http/src/BrowserSnapshot.zig), [BrowserWatch](../../packages/zig/transit-serving-http/src/BrowserWatch.zig) | Actual catalog-backed Table reads and changed snapshots exist. Current watches poll metadata every 500 ms, are bounded in lifetime and reconnect with a fresh snapshot; they supply no durable replay cursor. Do not describe this path as complete resumable subscriptions. |
| [NativeServer](../../apps/transit-node/NativeServer.zig), [server configuration](../../apps/transit-cli/server/Config.zig) | The internal node module co-hosts BrowserRuntime with native/SQL services through a local endpoint. Extend this composition. The source directory name does not imply a published `transit-node` executable. |
| [SQL client](../../packages/zig/transit-sql-client/README.md), [SQL_RESULTS_V1](../../contracts/SQL_RESULTS_V1.md), [direct query package](../../packages/zig/transit-query-direct/build.zig.zon) | Client/direct-query manifests have no transitive Station dependency. Reuse typed results, original operations, bounded readers and temporary workbook computation instead of a serving-only result protocol. |
| [DirectStreamClient](../../packages/zig/transit-catalog/src/DirectStreamClient.zig), [DirectStream](../../packages/zig/transit-catalog/src/DirectStream.zig) | Existing observe/page/cursor/group/wait and saved-mutation operations provide the data boundary. Define authorized subscription ownership and checkpoint mapping over them; a returned cursor alone is not a retained-history guarantee. |
| [Reactive TypeScript client](../../packages/ts/transit-reactive-client/README.md), [private client contract](../../contracts/REACTIVE_CLIENT_V1.md) | Preserve runtime validation, frozen-control recovery, bounded state, joined shutdown and denial handling. Replace the required private signing host with a shared publication client profile; browser clients must not need Board as a proxy. |
| [Board routing](../../apps/transit-board/main.zig), [Workbench](../../apps/transit-board/Workbench.zig), [Board API](../../packages/zig/transit-board-api/README.md) | ReadWorkspace, WorkbookWorkspace and public catalog/managed inspection are reusable. Board's API manifest also reaches Station, legacy query and connector codecs. Extract reusable operation contracts and isolate optional framework projections above the generic serving boundary. |
| [Interface definition](../../apps/transit-board/board.sql), [station-app package](../../packages/zig/transit-station-app/README.md) | UI definitions coexist with named relational/resource publication and migration. Retire only the UI path after classifying and relocating remaining real owners; deleting the whole package would discard unrelated capabilities. |
| [Build composition](../../build/runtime.zig), [Nix distribution](../../nix/transit.nix), [release inventory](../../tasks/package_release.py), [runtime roles](../../apps/transit-cli/RuntimeRole.zig) | Board is built separately and distributed as a copy of the Transit executable selected by its invoked name. Removing that artifact requires consumer, configuration, launcher and release-test migration. |

### Effort, dependencies and review focus

Budget approximately **14–22 review units and 16–25 engineer-weeks of direct
work**, with roughly 25% integration contingency (**20–32 engineer-weeks** total).
These are planning estimates for the complete migration and qualification,
not elapsed-time or agent-throughput promises. Contract/dependency work is about
3–5 weeks; publication/finite APIs 4–6; refresh/retained subscriptions 4–6;
client/Board migration and final qualification 5–8. Re-estimate after P0's consumer
inventory and the first installed vertical proof.

The largest uncertainties are preserving existing accepted work across the v1
cutover, extracting HTTP/query metadata without a new dependency cycle, complete
Stream retention/checkpoint integration, and the breadth of Board/SDK consumers.
Do not hide these behind an early executable rename. M6/M8/M9/M12 work can supply
shared pieces, but this milestone remains accountable for the installed serving
journey. M14/M29/M30/M34 extensions cannot silently expand its first required profile.

Review D1–D6, the three initial delivery profiles, the P7 cutover boundary and the
Board route map before implementation. Exact SQL spelling, persisted field
layouts, cursor encoding, quotas and native admission mapping are P0 contract
deliverables; the recommended architecture and acceptance scope above do not
depend on inventing those details in advance.

[Planning provenance and earlier records](../history/roadmap.md#m13)
retain the original source, decisions and qualification limits. The checklists
above own current delivery; earlier plans do not add another execution sequence.

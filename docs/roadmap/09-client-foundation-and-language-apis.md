# 9. Shared client foundation and language-native APIs

[Roadmap](README.md) · **Status:** In Progress

[Design](#design) · [Delivery](#delivery-checklist) · [Acceptance](#acceptance-checklist) · [Evidence](#delivered-scope-and-evidence)

## Outcome and scope

Give installed language clients shared operation ownership, bounded results and exact uncertain-outcome recovery.

**Next delivery:** Finish context coordination, ordinary settlement and managed handles before expanding installed bindings; M7 gates direct Document integration.

**Planning review target:** 2026-12-11. Set or revise the completion forecast
after reviewing the next delivery unit, its blockers and the remaining acceptance
work. No implementation completion date is asserted by this documentation review.

## Design

### Prerequisites and split ownership

Consume the [installed data lifecycle](03-live-storage-and-sql-cutover.md),
[statement results](04-statement-results-and-consumption.md),
[transactions](05-transactions-and-atomic-composition.md),
[declarative streams, queues and durable runtime](06-streams-queues-and-durable-runtime.md),
[logical document storage and Station decoupling](07-document-storage-and-station-decoupling.md)
and [gateway architecture, sans-I/O wire protocols and direct-plane ingress](08-gateway-architecture-and-protocol-ingress.md). Contract and language
sketches begin with those owners; core data paths must not wait until this
milestone to acquire sound ownership. The
[caller reference](../handbook/reference/callers.md),
[SDK reference](../handbook/reference/sdks.md) and
[client/framework account](../handbook/internals/client-framework.md) describe
the current boundaries.

This milestone extracts the foundation from
[language-native programming and mixed composition](36-programming-model.md).
That later milestone retains the recorded source assessment, all three mixed
capabilities (recorded effects, durable consumers and typed Station calls),
Station behavior ergonomics and the complete installed cross-language journeys
after outbound MCP. [Service/SDK coverage](23-service-and-sdk-coverage.md)
retains its delivered raw-client/console slices and operation/platform breadth;
it expands over this package and API foundation rather than establishing a
competing interface first. None of the split marks existing work complete.

[M13 declarative serving](13-declarative-serving-and-reactive-dataflows.md) owns
the publication/subscription contract and representative browser/REPL journeys
over this foundation. Reuse its typed consumption, recovery and cleanup semantics;
do not introduce UI-specific result protocols or require Station for API access.

### Dependency order and completion checkpoints

Keep P0–P8 stable so earlier implementation and evidence remain traceable.
P0/P1/P2/P4/P5 are **In Progress**; P3/P6/P7/P8 are **Planned**. Ready incoming
operations do not mean their context or installed-language adapters have landed.

| Change order | Existing work packages | Reviewable outcome | Dependency and exit gate |
| --- | --- | --- | --- |
| 1 | Finish P0; audit remaining P1 | Updated neutral context/recovery contracts, capability matrix, language journeys and installed resource baseline | Current owner contracts and build/load graph; negative fixtures distinguish refusal, possible acceptance, known outcome and cleanup failure. |
| 2 | Complete P2 | Principal coordination, bounded fair admission and aggregate ownership over the existing context | Change 1; deterministic saturation, multiple scopes, cancelled waits, stale handles and close races preserve control progress and ownership. |
| 3 | Complete P4 | Ordinary Catalog/KV/log operations and durable original-attempt recovery using the existing store | Changes 1–2; persist-before-send and store/send/receipt failures pass against real services with caller replacement. |
| 4 | Complete P5; begin available P7 integration | Managed SQL results, explicit Table transactions and native mixed transaction handles | Changes 1–3; shared result/decision semantics and owner-specific participant checks pass through the composed Zig API. |
| 5 | P3 and remaining P1 | Independent data ABI/port with generated resources and bounded multiplexing | Changes 2–4 define semantics first; independent ABI/port consumers prove lifetime, malformed-input, cancellation and slow-output behavior. |
| 6 | P6; available P7 clients | Installed public Zig, Python sync/async and Node APIs; coherent migration of affected existing consumers | Change 5; real isolated applications run with Station artifacts absent and preserve existing raw/framework capabilities. |
| 7 | Complete P7 | KV/Stream/Queue lifecycle and mixed composition, then direct Documents after M7 handoff | Each owner's executable caller and relevant participant gate; every promised kind has recovery, revocation and bounded-read evidence. |
| 8 | P8 | Common-revision qualification, resource comparison and public documentation | All preceding exits and affected M3/M8 installed profiles; update milestone/index status only after every completion requirement passes. |

The first Table/SQL installation checkpoint is changes 1–6. It need not wait for
all of M6–M8, historical catalogs or Station's replacement. Add already available
KV/log facets as their adapters pass; do not postpone their shared contract design
until after ABI publication. Document-specific completion remains conditional on
M7. A Table-only release cannot close M9.

### SDK performance baseline and optimization gates

**Remaining work:** extend measurement to installed SDKs now, using existing
qualified APIs; do not wait for the ordinary SQL/context APIs or all-language
coverage to land. The current console/resource and shared Zig allocation probes
do not measure a foreign-language host, its bridge, language objects or GC.
The catalog/value extractions above establish ownership, not SDK speedups.

Start with public Zig, Python and TypeScript/Node consumers, then extend the
same operation matrix to the other supported languages. Measure the currently
shipped Catalog/Query and raw-client APIs under their actual package placement;
add ordinary SQL, transactions and the shared context only when their adapters
exist. Keep unsupported combinations explicit in the report.

| Boundary | Baseline workload and observations |
| --- | --- |
| Cold application and context | Import/module initialization, native library/port startup, context open, connection/authentication and first verified operation; elapsed/CPU time, processes, threads and RSS/PSS |
| Language/bridge cost | Same typed values through shared Zig, native ABI/port and public language API; encode/decode time, copies, bytes, language allocations/GC and backing allocations measured separately |
| Established data calls | Empty/one-row reads, point/range/full reads, single-row and batch writes, fresh reads after mutation, metadata and supported prepared operations; first row, verified completion, rows/bytes per second and exact counts |
| Result consumption | Narrow/wide/nested values, multi-batch results, slow readers, early close and cancellation; bounded live memory, batch lifetime, per-row conversion and cleanup cost |
| Runtime and concurrency | Native send admission separately from completed Station calls/turns, supported concurrent facets, overload refusal, cancel/close and settled idle CPU/traffic; preserve existing one-call admission where applicable |
| Recovery | Lost replies and original-operation recovery, host restart, current revocation and interrupted result consumption; unresolved work is a failed/incomplete sample, never omitted or submitted under a new identity |

Implement the operation driver beside `tests/performance/`, reusing installed
SDK packaging and owned service fixtures from `tests/sdk/` and `tests/harness/`.
Use one independent value/count oracle and identical backend, schema, data,
batching, durability, authentication and completion boundaries for language
comparisons. Separate process-per-call from persistent-client results. A raw
admission receipt cannot be compared with console statement completion.
Record source, compiler/native binary and installed package hashes, language
runtime versions, filesystem, quotas and warmup/cache conditions. Keep instrumented
diagnostics separate from elapsed-time comparisons; do not subtract overlapping
server/bridge timings to manufacture client overhead.

First publish raw baselines and attribution, then freeze per-operation latency,
throughput, memory and allocation budgets before choosing optimizations. Use
at least three alternating matched pairs with 50 steady-state samples per arm
for the initial regression gate; retain cold-start cases separately and do not
infer p99 from that sample size. Extend offered-load and tail sampling explicitly.
Optimize measured costs in the shared client first, then bridge serialization,
batch conversion, repeated validation, host scheduling and language allocation
where attribution supports them. Re-run correctness/recovery and all affected
language consumers with each shared change. Report SDK improvements against their
own baseline; #211's historical SQL target is not a blanket SDK speedup claim.

#### SDK performance implementation sequence

The [November 2 performance implementation plan](08-gateway-architecture-and-protocol-ingress.md#next-performance-implementation-after-milestones)
refreshes the implementation order at `095544060`, after the owned-result
definition cutover and encoded-string/Document construction merges. Rebuild
matching installed artifacts before new measurements. Its R1/C4a work preserves
the exact acquisition API and proposes an explicit shared fresh retained-read
lifecycle: native current capture is currently delegated-only, so an ordinary
SDK adapter cannot obtain those semantics merely by changing a flag. Contract,
authority and saved-operation changes precede language adapters. Keep exact and
fresh read measurements separate and retain original release uncertainty.

**Status: In Progress within P0/P8.** Coordinate with the
[M8 post-merge review plan](08-gateway-architecture-and-protocol-ingress.md#delivery-checklist)
at merged source `86df3afb5`. Its F0/R1/V2/C4/Q8 packets define baseline,
reliability, build-time validators, shared-client optimization and final budgets.
Source-attributed measurements and clean conformance checks have distinct scope;
neither completes the broader SDK performance gate.
Start measurement on current installed APIs while P2–P6 continue; the following
work neither requires the new data ABI first nor marks those packages complete.

The installed Catalog/Query driver covers public Zig, Python synchronous and
asynchronous clients, and Node with one bounded independent oracle, native/package
identity checks and explicit completion/close evidence. Its
[first exploratory campaign](../history/qualification/performance.md#executable-hashing-and-installed-sdk-measurement--2026-11-01)
retains its earlier source and isolated maintenance profile.

The [integrated measurement packet](../history/qualification/performance.md#integrated-performance-measurement-packet--2026-11-01)
at `a7d659b85` extends the same four consumers to 14 cases, including exact short
and long UTF-8 values. All 224 operations pass in the isolated profile. The
default-maintenance campaign stops at an uncertain Python snapshot release;
complete integrated default-profile qualification remains open.

The earlier shared eager validator collection reduced cold module import by
2.28× at its recorded source. The subsequent
[validator/recovery packet](../history/qualification/performance.md#sdk-validator-initialization-and-captured-read-recovery--2026-11-02)
generates standalone functions during packaging, retaining validation and complete
Ajv diagnostics. Three alternating installed-package pairs with 50 fresh processes
per arm measure 2.884 → 0.313 seconds for imports, with 64.57% lower peak RSS.
A separate 50-per-arm comparison measures cold process launch through verified
metadata at 2.932 → 0.397 seconds. It includes native client open; each sample
subsequently closes and joins those clients. Larger archives are the measured
tradeoff. These are import/first-metadata results, not full-query or all-language
performance qualification. The original Python pin was inspected and released;
the cause of its earlier release failure and current exact-acquisition conflicts
remain open. Allocation/copy attribution, broader values/languages, future
context/SQL adapters and numeric operation regression budgets remain open.

The application journey is to open an installed client, inspect a declared Table,
write/read typed values, consume a complete bounded result and close or recover
the original operation. Use the capability matrix to select public operations
that actually execute in each language. Raw send admission, a completed Station
call, a direct Table mutation and a terminal SQL statement are different cases.

| PR or split series | Implementation owner and dependency | Deliverable and exit |
| --- | --- | --- |
| Installed benchmark driver and oracle | `tests/performance/`, installed packaging from `tests/sdk/`, fixtures/reporting from `tests/harness/`; no new API prerequisite | One workload manifest, neutral report schema and independent value/count oracle; public Zig, Python sync/async and Node consumers execute supported cases from isolated installations |
| Baseline and attribution | Existing shared Zig/native ABI/port plus each language host; depends on the driver | Frozen uninstrumented measurements and separate diagnostics for cold startup, persistent operations, conversions, allocations, resources and recovery; per-case budgets declared before optimization |
| Shared-client optimization | `transit-data-client`, `transit-client`, `transit-sql-client`, query/value owners as attribution selects | One measured bottleneck per PR, preserving bounded scratch/output ownership, current authorization, exact outcomes and joined close; all affected consumers pass |
| Bridge and language optimization | Existing bindings and `sdks/<language>/`; depends on the corresponding baseline and shared contracts | Measured reductions in serialization/copies, per-row conversion, repeated setup or language allocation, with lifetime/cancellation/GC checks and installed package comparisons |
| Coverage and regression gates | P8 with P3/P5/P6 as adapters land; remaining languages via M21 | Same workload/oracle across supported languages, new context/SQL/transaction cases only when executable, reproducible matched scorecards and enforceable budgets |

**Driver contract.** Implement a small operation-owned runner under
`tests/performance/` through `tests/runner/launch.py` and a corresponding `just`
entry. Reuse installed consumer builds and private service fixtures; do not
import SDK source from the checkout or include compilation/package installation
in client startup timing. Package preparation has its own recorded duration.
Specify deterministic input values, workload seed, row/byte counts, batch sizes,
completion boundary and expected outputs once, with thin language adapters.
Keep setup writes outside read timings and verify them before each measurement.
Streaming verification must itself use bounded memory.

Each sample identifies operation/API/transport, package and native binary hashes,
server/driver revisions and definition, language runtime, host/resource/cache
profile, warmup and repetition. Store attempted, complete, failed, incomplete and
unsupported outcomes explicitly. Unsupported combinations are absent capability,
not zero-time passes. Record first-row and verified terminal time separately,
rows/bytes processed, elapsed/CPU time, RSS/PSS, threads/processes, native backing
allocation counts/bytes, copies and language allocation/GC where supported.
Unavailable measurements are explicitly unavailable, not zero. Never retain
credentials or application payloads in benchmark reports.

Add reporting/oracle controls that reject a fast wrong result, a missing terminal
batch, omitted failed attempts, definition/package mismatch, incompatible workload
settings and silently substituted unsupported APIs. These controls qualify the
driver; they do not replace executing real installed consumers. Requalify both
arms with the same driver when its timing or completion semantics change.

**First baseline campaign.** Freeze the public Zig, Python and Node capability
matrix and Linux x86_64 environment. Measure process/module/native-host startup
separately from persistent-client calls. Include empty/one-row and point/range/full
reads, supported single/batch writes, metadata, fresh readback after mutation,
narrow/wide/nested values and results spanning multiple batches. Add slow readers,
early close, cancellation, lost replies, restart and current revocation using
existing fault owners. Use ordinary SQL, transaction and shared-context cases
only in languages whose installed adapters support them; record the expansion
dependency rather than benchmarking a private substitute.

Run diagnostics separately at the shared Zig, ABI/port and language boundary with
the same typed values and completion semantics. Measure settled idle activity,
control delay and saturation at the current supported admission/concurrency
limits; keep rejection distinct from queued work. Host scheduling or new fair
queues depend on the P2 contract and cannot be added solely by the benchmark.
Populate per-case latency/throughput, memory/allocation and cancel/close budgets
from reproducible controls before selecting changes. Preserve the source-attributed
baseline even when a later API or package placement supersedes it.

**Optimization and completion.** Rank costs from these measurements. Reuse
connections/buffers and bounded scratch, reduce duplicate conversions or copies,
and batch host transitions only where the corresponding measurements support
them. Borrowed data must retain its documented owner/lifetime; zero-copy or fewer
allocations cannot hide an unbounded retained result. Shared changes run affected
language conformance and recovery checks, not only the representative three.
Incompatible ABI or stored recovery changes first update the shared contract,
definition and generated fixtures under the current-v1 cutover policy.

For each claimed steady-state improvement use at least three alternating matched
pairs and 50 samples per arm/case, with independent cold-start observations and
the same installed inputs. Establish offered-load/tail campaigns separately.
The representative gate closes only when the supported matrix passes correctness,
failure/recovery and frozen resource/latency budgets on one committed revision.
Add report/oracle and scoped warmed-allocation checks to ordinary CI; run full
timings on the controlled performance runner and retain raw artifacts. Broader
language coverage stays explicit until executed. Update the
[SDK proof ledger](../history/qualification/sdk.md),
[performance evidence](../history/qualification/performance.md), active budget
inputs and public SDK owners together; do not claim an overall 10–100× SDK gain
from a local codec or admission benchmark.

### Package and contract decisions

Keep the low-level `transit-client` implementation independent of Catalog:
Catalog already imports it. Adding Catalog back into that package would create
a cycle. The data client now exists; the data bindings and data host below remain
proposed artifacts. The 2026-10-31 refresh selects a separate data host to preserve
the existing raw-only artifact's dependency closure. P0 confirms the complete
build and installed-load graph before the public cutover.

| Package or boundary | Intended responsibility |
| --- | --- |
| Existing `transit-protocol`, Fuze types and domain contracts | Canonical identities, values, definitions, cells, collation/encoding descriptors and operation evidence. One reflected source per neutral type. |
| Existing `transit-client` | Low-level signed native operations, signatures, exact frozen requests and application-owned native loops. Preserve raw-only use. |
| Existing Catalog, direct Query, storage and Document owners | Their current data operations and reusable mechanisms. Extract only genuinely shared code from Station into the appropriate existing owner; create another library only when the dependency audit demonstrates a separate reusable responsibility. |
| Existing `packages/zig/transit-data-client` | Extend the explicit Catalog caller into a bounded client context over public Catalog/native callers and `transit-sql-client`, with operation preparation/settlement and recovery-store hooks. No new execution authority or application workflow scheduler. |
| Proposed `packages/zig/transit-data-bindings` | Shared data context/operation/result ABI and native port schemas, consuming the data client. Extract ordinary catalog/query/logical codecs from Station bindings; behavior and turn actions stay with Station. |
| Existing `apps/transit-client-host`; proposed `apps/transit-data-host` | Preserve the lightweight raw port. Compose all data facets, with optional raw operations, in one data host per application context. `transit-station-host` retains behavior composition and consumes shared types/bindings. These are local host artifacts, not additional network services. |
| `sdks/<language>/` client and native distribution packages | Language-native values, iteration, scheduling and packaging. A client-only installation contains the necessary data bridge but no Station native library or runner. Station SDKs depend on shared client types. |

Require real manifests, module interfaces and package tests. No sibling source
imports, SDK-to-runtime reverse dependency, duplicated codec or disguised Station
dependency is acceptable. Inspect both the build graph and what the installed
process actually loads/starts. Preserve the kernel's existing dependency direction.

Public language entry points can remain `transit-client` / `@transit/client`
while internal composition lives above the low-level Zig package. Zig consumers
use the public SDK's explicit modules and retain allocator/I/O control. Pure
value/definition preparation and codecs require neither credentials nor I/O;
metadata-dependent preparation is explicitly a read, never described as pure.

P0 defines the neutral context/handle/recovery-store contract before P3 adapters.
Keep domain semantics in [data lifecycle](../../contracts/DATA_LIFECYCLE_V1.md),
[direct Table](../../contracts/DIRECT_TABLE_V1.md),
[SQL results](../../contracts/SQL_RESULTS_V1.md) and
[SQL sessions](../../contracts/SQL_SESSION_V1.md); generated ABI declarations
describe ownership and carriage, not a competing domain protocol. Extend those
owners only where the operation requires it. Apply the current-v1 cutover policy
to incompatible ABI or saved semantics, regenerate signing/schema/binding
fixtures together, and reject missing/foreign definitions before dispatch.
Do not add v2, dual decoders or old Station import shims.

### Proposed neutral client-context contract

This is the P0 decision record for P2–P6. Implementing it requires neutral Zig
types, reflected boundary resources and failure fixtures; the names below are
semantic vocabulary, not a frozen ABI or runnable language API. Domain identities
and outcomes continue to come from `DATA_LIFECYCLE_V1`, `DIRECT_TABLE_V1`,
`SQL_RESULTS_V1` and `SQL_SESSION_V1`.

#### Identity, configuration and operation classes

A context has one local generation, explicit transport/trust configuration and
credential providers. A facet binds a complete authority instance/realm and its
own account or principal/role scope. Configuring two facets does not equate their
identities or grant permissions. Context creation validates local configuration
and reserves capacity; network negotiation is explicit and reports the selected
server definition/capabilities. Pure values require neither a context nor I/O.

| Operation | Identity and authority | Observable outcome and recovery owner |
| --- | --- | --- |
| Pure codec/type/plan conversion | Current format definition and supplied logical type; no permission claim | Owned output or local refusal; no durable recovery record |
| Metadata-dependent preparation | Complete facet scope, current rights and exact observed definition | Immutable prepared work, observation and definition; preparation is an authorized read |
| Independent Catalog change | Original operation binding, content and current permission | Domain acceptance/progress/terminal evidence; frozen intent/reference survives uncertainty |
| SQL statement | Account, service instance, original client token and session | Existing command/result/unresolved outcome; no SQL-text classification or new-token retry |
| Transaction statement/control | Original transaction handle and serialized command tokens | Provisional statement counts, final decision and cleanup separately; attach is explicit |
| Captured/native turn proposal | Existing requester/turn owner and recorded destinations | Existing commit/replay semantics; not admitted as an independent database commit |
| Recorded external effect | Owning connector intent and authorization | Connector outcome/uncertainty; no effect dispatch or callback replay from generic recovery |

Native principal sequencing is keyed by realm/principal and coordinated across
all native handles in the context. Domain operation IDs and SQL client tokens
remain distinct namespaces. Cross-process sharing requires an explicit durable
allocator/lease or exclusive ownership; a local mutex establishes neither.
Uncertainty quarantines only a scope whose owner forbids sequence advancement.
Credential refresh never substitutes a different principal or accepted identity.

#### Admission, memory and lifetime

The configuration supplies finite counts/bytes for active data operations,
pending admission, transports, outstanding responses, result leases and control
work. A zero control reserve is invalid. Reuse `transit-io` and existing SQL
reserves; charge stacks, task records, transport storage, retained values and
spill separately. Do not infer process-wide bounds from one allocator counter.
A slow result holds only its charged leases. Cancellation, close, renewal and
original-operation observation retain admission capacity independent of data
work; none may wait for an unbounded data queue to drain.

Admission returns a generation-bound permit, an explicitly deadline-bounded
wait, or a typed capacity refusal before dispatch. FIFO within a lane and
round-robin eligible facets provide deterministic scheduling; control has its
own finite lane, so neither control nor data can consume the other's reserve.
Only one request borrows a mutable transport, SQL attachment or result handle.
A retained SQL result does not imply that its control connection is available
for simultaneous callers without a separate permit.

Owned values survive the next call and context closure. A batch borrow ends on
advance/close; retaining it requires a bounded copy or a charged lease. Stale
handle generations fail before dereference. Collection limits stop collection,
not the logical result, and never establish terminal coverage. Existing source
and post-buffer authorization checks run before every disclosure.

The close transition is `open -> closing -> joined`. Closing refuses new data
admission, signals cancellation to active host work and joins it before freeing
buffers, I/O or mapped libraries. Control cleanup has a bounded budget and reports
unresolved cleanup separately. Close does not silently roll back a transaction,
release an explicit durable pin, forget an uncertain operation or assert that a
remote effect was cancelled. Cancelling the host task awaiting close leaves a
retained native close owner responsible for the join.

#### Recovery-store hook and failure ordering

The store is an explicit capability, not an implicit file or process-local map.
Its operations are atomic `insert_if_absent`, compare-and-swap `update`, fenced
`claim/release`, bounded `list_page` and policy-authorized `remove`. Records bind
format/definition, immutable original scope and operation key, exact prepared
bytes, subsequent owner references and observed receipt/transaction evidence.
They never include signing keys/passwords. Payload-bearing stores require private
permissions. Keys reused with different scope/content reject before dispatch.

Persist prepared bytes before staging or the first potentially accepting send.
Persist each returned staging/reference handle before the next dependent send.
A failed pre-dispatch insert sends nothing. A failed update after possible
acceptance returns the original record and uncertainty; it cannot authorize a
replacement operation. Receipt persistence failure reports the known outcome
and store failure separately. It must not demote a verified commitment to a
rejection or tell the caller to rerun its transaction callback.

A claim prevents simultaneous recovery owners; claim expiry changes local store
ownership only. Recovery uses current credentials to observe or repeat only
owner-permitted actions against the original binding. It never rebuilds SQL,
re-resolves a renamed object, acquires a replacement snapshot or dispatches an
external effect. Missing/corrupt/incompatible records fail closed. Uncertain
records remain enumerable after cancellation or process loss; storage quota
pressure cannot delete them. Receipt retention follows the domain owner and an
explicit store policy, independently of local handle/session expiry.

Without a store the API returns owned recovery material and preserves identity
while that material survives. It promises no recovery after all such material
is lost. The reference durable implementation must prove atomic replacement,
file and directory synchronization, lock fencing, disk-full handling and bounded
paging before it can claim process-loss recovery. Browser credentials/storage
require a separate profile; they cannot reuse a Node filesystem assumption.

#### Language contract review

The same four journeys apply in each language: prepare an independent Table
write, consume a bounded read, run a two-Table transaction with an outbox row, and
resolve the original lost commit reply. Names remain proposals. No helper may
implicitly retry a transaction callback or conflate an abandoned await with
rollback.

| Language | Proposed application shape and ownership decision |
| --- | --- |
| Zig | `Context.init(allocator, io, config)`; explicit `deinit`/joined close; `Outcome` owns metadata and `nextBatch` borrows. Explicit begin/commit handles and store callbacks; errors retain original work. |
| Python | `with Client(...)` / `async with AsyncClient(...)`; context-managed result iterator; exact `int` and decimal coefficient/scale. `prepare`, `dispatch` and `recover` share native owners. Cancellation shields native join; commit uncertainty carries the original transaction handle. |
| TypeScript/Node | `await Client.open(...)`, `try/finally` close, async result iteration; validated cells and `bigint`. `AbortSignal` requests cancellation without inferring rollback. Explicit commit yields a typed decision/unresolved union and original store key. |
| Rust | Owned client/context and recovery values; exclusive mutable transport/transaction borrows, scoped batch views. Dropping a future retains a native join owner. Commit returns a decision or original unresolved handle; no automatic `Drop` commit. |
| Go | `Client` plus `context.Context` per operation; bounded native workers, `Rows.Close` and terminal `Err`. Cancelled contexts preserve original operation material; transaction decisions remain explicit. No Go data implementation is claimed by this sketch. |
| Erlang/Elixir | Supervised bounded port owner; immutable records/structs and monitored request IDs; demand-driven result pages. Caller death/timeout never supplies durable cancellation. Recovery uses the saved operation; supervision does not replay a transaction function. |
| Ruby | Block-scoped client/result ownership with explicit close; exact Integer and decimal values. Exceptions retain original operation and cleanup evidence; block exit does not invent a commit. |
| C/C++ | Opaque generation-checked handles and explicit buffer/lease release; C++ move-only owners over the same ABI. Status and owned recovery/diagnostic output are separate; destructors cannot hide unresolved transaction decisions. |
| Java | `AutoCloseable` context/result owners and bounded executors; exact `BigInteger`/decimal projections. Interrupted waits leave native ownership joined; explicit commit results preserve original handles. |
| .NET | `IDisposable`/`IAsyncDisposable`, bounded native scheduling and async iteration; lossless wide values. `CancellationToken` affects waiting/control, while disposal joins active native work and reports unresolved cleanup. |

Before P2/P3 land, deterministic tests must cover saturation with reserved
control progress, per-scope sequence quarantine, stale generations, cancelled
close, every store failure boundary, a known commit racing cancellation and an
incomplete result prefix. Then installed Zig/Python/Node journeys exercise the
same state machine. Generated JSON/ABI declarations remain separate from these
language-owned interfaces.

#### P0 — Freeze contracts and user journeys

Use one small application dataset for direct declaration/write/read, a two-Table
transaction with an outbox row, a lost commit reply and a bounded long read.
Review side-by-side API sketches for Zig, Python, TypeScript, Rust, Go and BEAM,
then every affected language before its migration. Include failure/cleanup
paths, not only successful method names. These are design sketches until P6;
future effects/subscription/Station-call sketches remain explicitly proposed.

Produce an operation matrix recording pure validation/preparation, authorized
read, independently committed change, provisional transaction statement, native
turn proposal and recorded external effect. For every operation name its stable
object/definition, current authority, accepted identity, result/progress evidence,
resident limits and recovery lifetime. Local capability discovery, server
capability negotiation and current permission are separate checks.

Select language semantics explicitly: Python context managers and sync/async
iterators; Node promises and async iteration with runtime-validated values and
lossless integers; Zig explicit ownership and borrowed batches; Rust exclusive
borrows/owned handles; Go contexts with bounded native workers; BEAM supervised
port ownership without blocking schedulers. Exact decimals and all five cell
states must survive each representation. Do not require identical class layouts
or make language task cancellation mean durable rollback.

Record the complete move/consumer inventory and a matched baseline for installed
startup, host processes/threads, reserved/live memory, statement and completion
latency, copies, backing allocations, cancellation and close. Select numeric
regression budgets before implementation using M14's measurement definitions;
do not infer them from M8's historical figures or introduce arbitrary SLOs.

#### P1 — Complete shared ownership without replacing authority

Audit every remaining Station `Table*`, Publication and ImmutableIndex use,
plus `CatalogAbi`, `QueryAbi`, `LogicalCodec`, `QueryCodec` and their callers in
[Station bindings](../../packages/zig/transit-station-bindings/src/Abi.zig).
Classify each as already direct, shared deterministic data mechanism, public
data caller, or actual behavior/native-turn adapter. Retain M3/M6's qualified
native-turn paths until their atomic replacement exists. Do not relocate their
acceptance logic under a data name and call that decoupling.

Give ordinary data callers a dependency path through the proposed data client
and bridge. Extract captured/maintained/Station-specific composition only with
its owner; direct interactive SQL uses the existing remote SQL client and does
not acquire the whole captured-query runtime. Reuse M7's Document evaluator and
M14's memory/I/O primitives. Preserve original saved operations and rejection
checks through package-only moves; semantic cutovers require coordinated
contracts and consumers, not a successful rename/build.

#### P2 — Share context resources and coordinate identities

One context composes catalog, data and SQL facets over explicitly configured
endpoints, trust and credentials. It may own multiple connections, sessions and
execution lanes. A context does not merge different principals, grant scopes,
transaction attachments or session settings. A transaction pins its original
session/handle and serial command ownership; unrelated reads can use other
admitted lanes.

Define bounded active operations, pending admission, connection/worker slots,
result leases, bytes and diagnostics, with reserved control capacity for cancel,
close, renewal and recovery observations. Charge total host/context reservations,
including native stacks and transport storage. Saturation waits within a stated
deadline or returns a typed refusal; it never queues unlimited work, evicts a
borrowed batch or discards an accepted obligation. Reuse `transit-io` rather than
building another thread pool. New facets cannot multiply pools by default.

Coordinate native principal sequences across all handles in the context, keyed
by the owning realm/principal scope. Keep SQL account/client tokens and domain
operation IDs separate. For a principal shared across processes, require an
explicit external allocator/store coordination contract or exclusive ownership;
an in-process lock is insufficient. Preserve the original sequence and frozen
content through uncertainty. Quarantine only the scope whose protocol forbids
advancement; unrelated principals and control work must continue.

Define handle generations, one active borrower per mutable handle, owned values,
borrowed batch expiry, explicit retention/copy and deterministic release.
Shutdown stops admission, joins native work, closes transient readers within
bounded cleanup budgets and preserves unresolved recovery records. It cannot
silently abort transactions or release explicit durable pins. Preserve current
native-library mapping safeguards until an actual thread-exit fence proves that
unloading is safe. A cancelled close await must not free live native memory.

#### P3 — Expose the shared boundary, then migrate adapters

Generate context, operation, result/batch and close/cancel declarations from the
shared Zig types. Keep generated fields out of application APIs where they do
not help the caller. Native/port negotiation rejects incompatible definitions
before creating usable handles; operation support cannot be inferred from the
ABI's numeric version or from a generated enum.

Replace exclusive catalog/query host modes with facet handles in one data context,
using the data host selected in the refreshed package decisions. Preserve the
independent raw-only host and its existing dependency closure.
Specify bounded request IDs, demultiplexing, frame budgets and outstanding work
if the port multiplexes requests. Control/cancel progress must remain possible
while a query is slow; changing the configuration alone does not establish
concurrency. Keep pure codec use independent of authority configuration and
preserve machine stdout, drained diagnostics and joined child shutdown.

Use the shared SQL batch interface for row/column iteration; do not serialize an
entire result into a host message. Select and document the bounded port copy
profile separately from native borrowed-buffer/Arrow views. Verify nested bytes,
five-state tags, decimal widths, embedded NULs, invalid frames and stale handles.
Retained rows/exports must either own their data or retain a charged lease across
the next advance. Managed-language finalizers are a fallback, not the cleanup
contract.

#### P4 — Make ordinary operations recoverable without application loops

Provide shared ordinary prepare/submit/settle operations over Catalog and native
owners, with bounded deadlines and typed terminal or unresolved outcomes.
Advanced callers retain explicit prepare/save/stage/admit/step/observe controls.
Both levels execute the same state machine. No language-specific poll queue,
fresh-token retry, inferred success or automatic name re-resolution may replace
accepted work. A renamed/recreated object cannot retarget a saved intent.

Define an explicit recovery-store hook and ship one reference durable local
implementation for the representative native profile. The store persists exact
prepared bytes before remote staging or the first potentially accepting dispatch,
then records every additional recovery reference before dependent work is dispatched. Its
record binds authority instance/realm, account/principal/role scope, operation
kind and key, immutable content/definition, and known receipt/transaction handle.
No signing secret is serialized. Records may contain private application data;
keep them out of telemetry and give the local store private permissions.

Specify atomic insertion/update, concurrent ownership, crash consistency, bounded
enumeration, corruption and disk-full behavior. An operation key reused with
different scope/content rejects. Store failure before dispatch sends nothing;
failure after possible acceptance preserves uncertainty and the original record.
Failure to persist an observed receipt does not turn known commitment into
rejection. Recovery observes or retries only the original owner-authorized work,
under current credentials, without rerunning application callbacks. Mark/remove
records only under explicit receipt-retention policy, never because a local wait
or session expired. Deduplication lifetime follows the durable owner, not an SDK
cache TTL.

Without a store, return owned recovery material and state the actual guarantee:
the shared client preserves identity while its owner/material survives, but does
not promise recovery after all caller state is lost. A durable record is not a
credential or an admission receipt. Browser storage/credentials use a separate
profile; Node filesystem recovery is not a browser implementation.

#### P5 — Bind results and transactions to their existing owners

Adapt `Executor`, `ResultSet`, batch leases and bounded windows once in the
shared bridge. Expose command kind/counts, data or metadata observation, delivered
rows, verified completion and early closure distinctly. Stream at bounded memory
independent of result size. EOF, budget refusal, display limits, expired sessions
and cancellation leave incomplete prefixes; no adapter restarts SELECT to splice
in another snapshot. Repeated fetches use the original sequencing and budget.

Expose explicit begin/commit/rollback/savepoint/reattach through the M5 owner.
Private statement counts remain provisional; only the original decision supplies
commit/abort evidence, separately from cleanup. Session loss does not roll back,
inspection does not attach, and local close cannot silently discard an open
transaction's recovery handle. Preserve stale workspace-cursor rejection after
another statement or rollback and current authorization after buffering.

Build ergonomic transaction scopes only after those explicit controls. The scope
must expose unresolved exit/rollback/commit and preserve both a callback failure
and cleanup failure. Never retry a callback automatically: application code can
have external effects. Outbox/checkpoint examples use qualified Table mutations;
publishing an intent does not dispatch or establish remote exactly-once effects.
Reject unsupported isolation, participant kinds, DDL and nested transaction
semantics instead of implementing hidden commits or a second coordinator.

#### P6 — Deliver representative clients and the complete affected cutover

Implement the reviewed Table/catalog, finite SQL and local Table transaction
journeys in Zig, Python sync/async and Node. Import and pure value construction
start no work. Ordinary data calls require no Station PID, runner activation,
native Station library or manual upload/continuation loop. Keep advanced APIs
available with the same identities and outcomes.

Migrate existing catalog/query/value consumers in every affected SDK, generated
resource, example and runtime consumer in the same current-v1 cutover. Preserve
each existing qualified capability, even if that language does not yet gain the
new SQL/transaction convenience layer. Do not add new Go/other-language breadth
as a prerequisite for the representative slice; M22 owns that expansion. Remove
superseded public data exports rather than leaving Station forwarding shims.
Station behavior APIs can consume the shared values internally without another
public data authority.

Install the actual distributable packages into isolated environments outside the
checkout and execute real application binaries/programs. Check dependency/load
closure with Station artifacts absent, and test mixed dependency installation
for duplicate native images or incompatible type identities. Keep versions and
exact internal pins aligned with root `VERSION`; run `tasks/version.py` after
manifest changes. Packaging changes do not imply support for untested platforms.

#### P7 — Integrate owner-qualified data facets

For each M6/M7 handoff, add its typed operations to the same context and recovery
boundary, not a mode-specific host. Minimum representative journeys are:

| Facet | Required journey and preserved distinction |
| --- | --- |
| KV | Declare/resolve, mutate/read and recover through the qualified direct owner; native resource associations do not grant access or imply ownership. |
| Document | Declare, apply a causal change, recover the original outcome and read the accepted revision; conflicts and missing values remain explicit. Private candidate staging is not acceptance. |
| Stream | Produce, consume a bounded range and explicitly commit the original offset under the owner's group/fencing rules; reading does not acknowledge consumption. |
| Queue | Enqueue, claim with a fenced lease, then acknowledge/release/extend through the owner's operations; timeout is not ACK and stale leases cannot settle work. |

Add transaction participation only when the M6/M7 participant is qualified in
the shared commit envelope. Preserve state/input/output atomicity during any
Station consumer migration. Existing native KV/Document behavior remains its
documented profile until that cutover; do not publish parallel direct and legacy
engines as a shortcut. Keep P7 open if these owners have not landed. Continuous
change subscriptions, managed computations, protocol Document Profiles and
standalone effects/Station calls retain their later owners.

#### P8 — Qualify one integrated revision and publish supported behavior

Extend the existing [installed SDK schedules](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/tests/sdk/README.md) and
owning SQL/catalog/transaction suites instead of replacing them with mock-only
wrappers. Register new scenarios/consumers in the test inventory and pin the
native build/installed package inputs. Run focused component checks first,
then the affected installed language matrix and actual gateway paths at one
committed revision. Preserve prior failures and report unavailable/skipped
profiles separately.

### Later consumers and scope boundaries

- [M10](10-standards-and-catalogs.md) and
  [M11](11-indexing-and-access-paths.md) extend exact definitions, historical
  interpretation, constraints and index progress through these types and
  operation handles. No SDK-owned index scheduler or alternative snapshot truth.
- [M14](14-sql-and-dataflows.md),
  [M18](18-document-profiles-and-gateway-exchange-lifecycle.md),
  [M19](19-geospatial-and-spatio-temporal-computing.md) and
  [M22–M22](22-branches-merges-and-restore.md) extend computation, Document profiles,
  geospatial/spatio-temporal computing, foreign data and branches through their own contracts. Reserve composition
  points, not executable placeholder APIs or hardcoded branch-one assumptions
  in otherwise neutral references.
- [M23](23-service-and-sdk-coverage.md) expands language/service/platform parity,
  including Flight/ADBC and browser/reactive profiles. M9's Node host/store and
  native Arrow ownership do not establish those interfaces.
- [M28–M28](28-clustered-execution.md) own provider/distributed placement and
  failover. A client must preserve instance/audience/definition and original
  identity; automatic failover cannot silently resubmit against another authority.
- [M29–M29](29-control-and-policy-plane.md) consume shared current authorization,
  publication and bounded observations. M9 neither adds enterprise identity nor
  broadens Board's inspection grant or invents a UI/MCP configuration authority.
- [M34](34-reactive-context-and-agent-activation.md),
  [M35](35-recorded-mcp-integrations.md) and
  [M36](36-programming-model.md) add durable subscriptions, standalone recorded
  effects, typed Station calls and full mixed/behavior journeys. Context
  composition and shared values land here; those later capabilities do not.
- [M46](46-qualification-and-benchmarks.md) and
  [M47](47-releases.md) combine evidence and distribution at a release revision.
  M9 still requires its own installed acceptance before that later qualification.

## Delivery checklist

- [ ] [1. Finish the contract and resource baseline](#1-finish-the-contract-and-resource-baseline).
- [ ] [2. Complete context coordination and ownership](#2-complete-context-coordination-and-ownership).
- [ ] [3. Finish ordinary operations and durable recovery](#3-finish-ordinary-operations-and-durable-recovery).
- [ ] [4. Own results and transactions through the shared context](#4-own-results-and-transactions-through-the-shared-context).
- [ ] [5. Extract the data binding and migrate installed clients](#5-extract-the-data-binding-and-migrate-installed-clients).
- [ ] [6. Complete data-kind integration and later handoffs](#6-complete-data-kind-integration-and-later-handoffs).

### 1. Finish the contract and resource baseline

Update the [neutral context decisions](#proposed-neutral-client-context-contract)
against the implemented context and recovery guides before extending public
handles. Domain truth stays in
[data lifecycle](../../contracts/DATA_LIFECYCLE_V1.md),
[direct operations](../../contracts/DIRECT_TABLE_V1.md),
[SQL results](../../contracts/SQL_RESULTS_V1.md) and
[SQL sessions](../../contracts/SQL_SESSION_V1.md).
Specify which operations prepare pure values, read metadata, commit independently,
propose transaction work or merely observe accepted work. Map each operation to
its current capability, authority, cancellation and recovery owner.

Freeze fixtures for exact scope/content identity, five-state cells, wide integers,
decimal coefficient/scale, definitions and collation descriptors. Review the
[language sketches](#language-contract-review) against direct writes, bounded
reads, lost commit replies and cleanup failure in every affected language.
Generated declarations carry these semantics; SDKs still own idiomatic types,
iteration and scheduling. Unsupported server/type/participant combinations must
refuse explicitly rather than falling back to Station or a different operation.

Run the [SDK baseline workloads](#sdk-performance-baseline-and-optimization-gates)
through currently shipped Zig/Python/Node packages before optimizing. Charge
the existing 40 MiB SQL facet reserves, recovery buffers, host workers, queues,
retained batches and language objects separately. Freeze workload-specific
latency/throughput/memory/control-delay budgets from those measurements. Existing
console and startup improvements are comparison context, not SDK results.

### 2. Complete context coordination and ownership

Extend `transit-data-client.Context` and its admission owner; retain explicit Zig
allocator/I/O injection and the existing generation/close checks. Add finite
queued-admission counts/bytes and deadlines, FIFO within a lane and fair selection
among eligible facets. Preserve immediate typed refusal as an explicit policy.
Parked Queue/Stream waits and slow results must leave independent bounded capacity
for cancellation, lease controls, receipt observation and unrelated facets.
Use shared `transit-io`/memory owners; do not create a pool per facet.

Coordinate native sequences by realm/principal within the original authority
instance across participating handles, separately from domain operation IDs and
SQL client tokens. Use explicit exclusive
principal ownership for the first profile; external/cross-process allocation
requires its own owner-qualified contract. A recovery-directory lock or observed
server counter cannot reserve sequences. Uncertainty blocks only the sequence
scope whose owner requires it, and credential refresh preserves the original
identity. Reject conflicting ownership rather than silently assigning new work.

Define managed operation/result/transaction handles with explicit charged bytes
and generation checks. Closing refuses new data, allows bounded control work,
joins active native ownership and reports unresolved remote work separately.
Cancelling the close await leaves a retained owner responsible for joining.
Keep live memory and native code mappings until their actual lifetime fence;
do not replace the existing Rust/.NET loader guarantees with a timer.

### 3. Finish ordinary operations and durable recovery

Build bounded domain adapters over `Catalog` and the existing saved-operation
codecs. Ordinary calls and advanced prepare/save/dispatch/step APIs must share
one implementation of preparation, staging, admission and observation. Accepted
execution remains with the service owner; use its bounded public progress calls
where necessary, without asking applications to operate a continuation queue or
adding a client-owned durable scheduler. Stop recovery activity when settled.

Use `LocalRecoveryStore` as the first explicit Linux store, with its process-held
exclusive lock; per-record expiring claims are not a prerequisite. Custom store
hooks must meet the same exact-original, atomic-update and bounded-enumeration
contract. Preserve the current SQL adapter and extend recovery to Catalog, direct
KV, Stream/Queue mutations and transaction controls. Persist original bytes
before any accepting send and returned staging/statement references before a
dependent send. Size admission against the whole encoded record; the default
store budget is not enough for every legal domain payload. Refuse oversized work
before dispatch or admit it under an explicitly configured bounded budget.

Preserve two independent observations: what the remote owner established and
whether local evidence was saved. Store failure after a known commit cannot
become rejection or authorize a new token. Records saved before a send may remain
unresolved when the owner has no status; absence is not proof of rejection.
Reopen with current credentials and the exact instance/account/scope. SQL recovery
observes the original token without replay; other domains use only their specified
exact-retry operations. Never restore an interactive SELECT by executing it again.
Without a store, return owned recovery material and promise no caller-loss
recovery once that material is lost. No implicit expiry or quota-driven forgetting.

### 4. Own results and transactions through the shared context

Compose `Executor`, `ResultSet`, `Window` and `Pending` through managed handles
above the existing SQL leases. The handle must outlive executor calls and borrowed
batches; schema/observation, copied windows and transport storage keep distinct
owners. Reserve a separate control path while a result is held. Verify empty,
multi-batch and nested values, early close, retained copies, malformed completion,
session loss and current authorization after buffering. A display limit, transport
EOF or missing terminal never supplies complete coverage.

Expose explicit begin/statement/savepoint/commit/rollback/inspect/attach controls
before transaction context managers. SQL Table transactions retain their current
selection and service-managed tokens. The native facet uses M6's
`DirectTransactionClient`, explicit object/partition directory and original
statement requests; it must not widen SQL BEGIN or add another coordinator.
Preserve provisional counts, common cuts, permanent consumed identities, stale
workspace-read rejection and final decision versus cleanup progress. Persist
BEGIN, staged statements, savepoints and decision controls with their distinct
owner identities. Reattachment is explicit; inspection alone does not attach.

Language scope exit must preserve both an application exception and unresolved
commit/rollback/cleanup evidence. Never rerun a callback automatically. A mixed
transaction can atomically settle an input, mutate state and append an intent;
that does not dispatch an external effect. Keep Document participants refused
until M7 supplies the same decision obligations.

### 5. Extract the data binding and migrate installed clients

Implement the proposed `packages/zig/transit-data-bindings` and
`apps/transit-data-host` only after the shared ownership semantics above exist.
Keep `apps/transit-client-host` usable as the lightweight raw port. One data host
composes Catalog, SQL and qualified facets with bounded request IDs, work queues,
frames and output. A slow port consumer must not starve control or cause unlimited
buffering. Native batch borrows and port-owned copies have separate lifetimes
and bounds. Pure codecs remain usable without credentials or a running host.

Extract ordinary Catalog/query/value bindings from Station; retain behavior and
turn actions there. Real libraries own manifests, direct dependencies, generated
schemas and checks. Runtime code imports shared packages, never `sdks/` facades.
Client-only installations must actually load/run without Station native images;
renaming exports is insufficient. Preserve shared type identity when client and
Station packages are installed together.

Ship the reviewed public Zig, Python sync/async and Node journeys first. Python
cancellation and Node `AbortSignal` preserve native join ownership and original
outcomes; iteration uses bounded demand. Migrate every incompatible existing
language, runtime/browser consumer, generated resource and example in the same
current-v1 cutover. Internal components can land incrementally; superseded public
data exports cannot remain as compatibility shims. Replace the shared definition
identifier for incompatible ABI or stored semantics and regenerate schemas,
binding resources and signing fixtures together. Keep root `VERSION` and exact
pins aligned and reject old definitions in native libraries, hosts and saved
records without deleting recovery material. New language/platform breadth stays
with M22; preserving an existing affected binding is an M9 obligation.

### 6. Complete data-kind integration and later handoffs

| Facet or later owner | Required M9 integration or preserved extension point | Gate retained by the owner |
| --- | --- | --- |
| Direct KV | Add `Context` access, ordinary declare/resolve/mutate/get/pin/release and exact recovery; qualify values above native-turn limits and missing versus NULL. | Reuse the implemented M6 direct caller and native transaction profile. Native resource associations/grants are not direct KV authorization. |
| Stream | Compose append, finite retained reads/waits, assignment, offset settlement and explicit read release with the same context/store. | Reading or iterator close never commits an offset. Continuous subscriptions and snapshot-to-tail delivery remain M12/M33/M35 work. |
| Queue | Compose enqueue, original claim/wait recovery, pages, ACK/NACK/extension and payload-read release. Carry original leases through language values. | Wait timeout is not an accepted empty claim; payload-read release is not NACK. Stale leases cannot settle. Automatic DLQ scheduling stays in M6. |
| Native mixed work | Expose the existing state/append/settlement participant vocabulary and exact decision recovery; add paired transfer after its installed gate. | M6 owns remaining mixed fault qualification and Station/effect consumer migration. A typed variant alone does not qualify an installed transfer. |
| Document | Integrate M7's shared direct caller, accepted revisions, five-state cells, exact recovery and qualified participant when delivered. | M7 owns public dispatch, the acceptance/consumer cutover and atomic Document participation. Private candidate bytes are not accepted revisions. |
| [M10](10-standards-and-catalogs.md#delivered-implementation-evidence--2026-10-30) / [M11](11-indexing-and-access-paths.md) | Preserve exact definitions, comparison/type descriptors, operation progress and metadata observation through generated/native APIs. | Standards/helper tests do not establish executable historical catalogs, constraints or indexes. Their durable runtime/SQL integrations stay with those owners. |
| [M14](14-sql-and-dataflows.md#delivered-implementation-evidence--2026-10-30)–[M17](17-data-centric-compilation-and-specialization.md) | Bounded batch/lease APIs and measured bridge costs must accept later operators without changing logical completion. Preserve finite, captured and maintained lifetimes. | Component dataflow/string helpers do not establish durable activation, a metered service, integrated search or AOT execution. No SDK-side query scheduler. |
| [M18](18-document-profiles-and-gateway-exchange-lifecycle.md)–[M22](22-branches-merges-and-restore.md) | Keep typed codec and kind/definition/branch attribution extensible; retain the implemented immutable Table branch profile. | Document profiles, spatial/foreign adapters, asset pipelines, writable branches, merge and restore require their own current-v1 integration and proof. |
| [M23](23-service-and-sdk-coverage.md) / [M36](36-programming-model.md) | Supply independent packages, composable facets and shared recovery semantics. | M22 expands operations/platforms/Flight/browser coverage. M35 owns complete mixed programs, standalone recorded effects, durable subscriptions and typed Station calls. A Node filesystem store proves no browser recovery profile. |
| [M24](24-formal-semantics-and-correspondence.md), [M25](25-storage-providers-and-concurrency.md)–[M28](28-clustered-execution.md), [M29](29-control-and-policy-plane.md)–[M35](35-recorded-mcp-integrations.md) | Preserve replayable transitions, exact authority identity, current authorization and source-bound public observations. | Formal/distributed, governance, Board, publication and agent integrations do not extend M9's local delivery claim. Board inspection stays read-only. |

## Acceptance checklist

- [ ] Execute the milestone-specific caller or experiment criteria below; retain
  failures, incomplete outcomes and the limits of each profile.
- [ ] Verify the required dependency, authorization, recovery and resource boundaries
  through their owning checks before declaring the profile complete.
- [ ] Link executed results, update the public owners, and review every delivery
  and acceptance item before changing the milestone and index to Completed.

### Verification and first implementation changes

Retain the [acceptance matrix](#acceptance-matrix) and
[performance experiment](#sdk-performance-baseline-and-optimization-gates).
The following checks are planned work, not results of this planning change.

| Boundary | Required checks |
| --- | --- |
| Context and recovery | Owning `zig build test`/`check`; deterministic multi-scope admission/sequence/close traces; allocation failure; disk-full/torn-record/lock/sync failures; SIGKILL the caller before send, after acceptance and before receipt save against a real Transit service. Reopen and reconcile only the original work. |
| SQL and native participants | Existing SQL result/gateway and `just test::sql-transactions` schedules; `just test::direct-kv`, `just test::direct-state-transaction`, `just test::direct-mixed-transaction`; extend them through the composed client. Include buffered revocation, final lease expiry, lost decisions, retained cuts and cleanup failure. |
| Logs and declarations | Existing `just test::direct-table-service tables`, `queues`, `stream-maintenance` and `just test::sql-log-declarations`; extend installed clients for original claim recovery, explicit offset/lease settlement and empty/multi-batch metadata. |
| ABI and installed packages | `just check contracts`, `just bindings::check`, public Zig consumer and independent ABI/port consumers; installed Python/Node catalog feedback plus new context/SQL/recovery journeys; every affected language's complete suite. Test malformed values, incompatible definitions and actual loaded dependency closure. |
| Resources and progress | Fixed resident budget while retained records exceed caches; counting-allocator checks after warmup for admitted shared hot paths; slow queries/parked waits alongside control and multiple principals. Measure OS/I/O allocations separately from bridge/language allocation and GC. |
| Integrated revision | Affected committed-source `core`, `storage-query`, `interfaces-sql`, `interfaces-relational`, `sdks-conformance`, `sdks-scripting`, `sdks-systems`, `sdks-managed` and installation/browser lanes selected from the final diff. Preserve failed, skipped and incomplete runs; do not describe selected lanes as complete qualification. |

Use the pinned shells, [SDK inventory](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/tests/sdk/README.md),
[interface schedules](../../tests/interfaces/README.md) and existing
[task owners](../../tasks/README.md). Register new executable scenarios with their
actual callers; do not add placeholder success tasks. Record source and artifact
hashes, toolchains, workload/bounds and raw results in
[SDK qualification](../history/qualification/sdk.md), linking domain proof owners.
Promote supported behavior into caller/SDK/component documentation with each
implementation slice. Run link/whitespace and affected handbook checks, and
`python3 -B tasks/version.py` after manifest changes.

The next three implementation changes are concrete:

- [ ] Complete P0's source/capability and installed resource baseline; specify the
   principal/admission and managed-handle transitions over the existing context.
- [ ] Implement those P2 transitions, add the missing context KV dispatch and its
   data/control classification, and prove bounded concurrency/close without
   changing the owning KV semantics.
- [ ] Add P4's ordinary Catalog/KV recovery adapters and real-service killed-caller
   proof using the existing store. Build P5's result/native transaction ownership
   on those transitions before publishing the independent data ABI.

Keep M9 open until the complete installed representative matrix, all promised
facets and common-revision resource/recovery gates pass. M45/M46 can combine and
distribute that evidence later; they cannot substitute for M9's own exit gates.

### Acceptance matrix

| Boundary | Required evidence and forbidden outcome |
| --- | --- |
| Package independence | A clean client-only installation declares/writes/queries/transacts without Station artifacts or caller actors; runtime imports no `sdks/` source. |
| Semantic parity | Representative callers agree on scoped object/definition identity, exact integers/decimals, collation descriptors, five-state cells, counts and observation evidence. Malformed/foreign artifacts reject before dispatch. |
| Original-operation recovery | Kill the caller before send, after acceptance and before receipt persistence; lose stage/admission/commit replies; reopen the store with current credentials. Exactly the original operation is reconciled, with same-key/different-content refusal and no duplicate accepted change. |
| Store boundaries | Inject failed sync, torn/invalid records, disk full, duplicate writers and failed receipt updates. Pre-dispatch failure sends nothing; post-dispatch failure cannot manufacture rejection, success or a new identity. |
| Result ownership and completeness | Empty/multi-batch/nested values, retained rows, early close, missing terminal, duplicate fetch and malformed counts. No use after batch reuse, complete-result inference from EOF, or snapshot splice. |
| Transactions | Read-your-writes/common cut, provisional counts, savepoints, conflict abort, lost commit reply, replacement-session reattachment, cancellation racing commit and failed cleanup. No implicit rollback, callback retry or unsupported participant acceptance. |
| Current authorization | Revoke after preparation/acceptance/buffering, including repeat/metadata/empty/terminal reads and recovery observations. Cached capability/type/receipt data grants no new disclosure. |
| Concurrency and cleanup | Slow query alongside catalog work, transaction controls and multiple principals; cancel one operation and continue others; saturate lanes and close during I/O. Enforce configured queue/memory bounds, control progress and joined native ownership. |
| Resource/performance boundary | Compare matched native and installed calls: startup/processes/threads, reserved/live bytes, copy/backing-allocation counts, throughput, p50/p95 completion, cancel and close. Prove no retained-cardinality memory term and zero new steady-state backing allocations in the admitted shared hot paths; measure language object/GC costs separately. |
| M8 composition | No SDK-added idle recovery traffic after settlement and no restored client-side SQL storage choreography. Bounded fetch/control/uncertainty observations remain visible and use the qualified gateway paths. |
| All affected consumers | Existing raw, catalog, query, Station, browser/runtime and incompatible-definition schedules still execute where changed; representative new coverage cannot excuse a broken existing binding. |
| Gated facets | P7 executes through the accepted direct owners with original-operation, revocation and participant-fencing schedules; generated declarations or private storage tests alone do not pass. |

Use deterministic transitions and negative schedules for shared context/knowledge
state, allocation fault injection for ownership, and real local WAL/installed
callers for persistence and process-loss evidence. Preserve disk-backed Ursula
checks for the existing raw/native profile. Process death is not power-loss
qualification; passing an abstract model does not certify native host scheduling.
Carry corresponding traces to M23 without duplicating the result models.

Record source, toolchains, profiles, commands, outcomes and raw reports in
[SDK qualification](../history/qualification/sdk.md), with links to owning
transaction/SQL/performance evidence. Promote implemented behavior and limits
to caller/SDK references, client/framework internals, component guides and
per-language documentation in each implementation slice. M9 closes only when
P0–P8 and the selected acceptance matrix are complete; partial Table delivery
does not silently waive P7. Update this milestone and the roadmap index together.

### Completion evidence

Measure the representative installed clients' allocation/copy counts, bounded
streaming, cancellation/settlement cost and durable completion latency against
the same native operations. Carry these baselines into the later
[performance scorecard](15-data-structures-and-performance.md). Shared declaration
and progress conventions must accommodate the
[indexing lifecycle](11-indexing-and-access-paths.md) without another client
scheduler or recovery protocol; index-specific adapters arrive with that owner.

Run real installed direct-client applications with no Station runner artifact.
Compare object/type identity, five-state values, exact integers/decimals and
result evidence across the representative languages. Exercise original-operation
recovery, lost commit replies, revocation, incomplete reads, recovery-store
failure, cancellation, borrowed-buffer lifetimes and joined close.

Verify actual dependency closure, not just renamed exports. Exercise concurrent
catalog/query/transaction work, multiple principals and one cancelled operation
while other work continues. Measure startup cost, threads/processes, memory,
queue bounds and control fairness. Preserve existing native and SDK recovery
proofs across the package cutover. Language sketches alone do not establish API,
platform or worker-deployment support; record executed profiles in the
[proof ledger](../history/qualification/README.md).

## Delivered scope and evidence

### Implemented context and KV recovery increment — 2026-11-01

The source assessment above remains tied to its recorded base. This increment
adds `Context.callKV` with the existing direct owner's data/control classification,
plus opt-in finite admission waits for Catalog, KV/log/Stream/Queue and SQL leases.
Queue metadata is preallocated, lanes remain separate, eligible waiters keep FIFO
order and cancelled/expired/closing data waiters release their facet ownership.
Control waits survive closing until joined. Queue counts bound metadata, not the
host's stacks, borrowed buffers or whole-process memory.

`KVRecovery` reuses `LocalRecoveryStore` and the existing saved-mutation codec.
It persists before dispatch, observes the original binding under current rights,
validates accepted evidence with the storage owner and keeps receipt-storage
failure separate from the known service outcome. The installed KV schedule now
kills the caller after acceptance and before reply delivery, removes the old
standalone fixture save, and replaces both caller and node before recovery from
the store. The [executed qualification](../history/qualification/sdk.md#bounded-admission-and-direct-kv-recovery--2026-11-01)
records the passing scoped checks and failed/incomplete broad lanes separately.

P0/P2/P4/P5 remain **In Progress**. Direct data requests use domain operation
identities and signed proofs, so they do not consume or allocate native principal
sequences. Native sequence coordination remains required when native commands
join the context. The resource baseline, aggregate byte accounting, ordinary
Catalog/log settlement, managed results/native transactions, independent data
ABI/port, installed Python/Node matrix and Document handoff remain open. This
increment does not close M9 or substitute local queue tests for host scheduling
or installed-language evidence.

[Planning provenance and earlier records](../history/roadmap.md#m09)
retain the original source, decisions and qualification limits. The checklists
above own current delivery; earlier plans do not add another execution sequence.

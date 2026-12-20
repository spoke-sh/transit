# Application runtime and effects: qualification history

[Archive index](README.md) · [Tests](../../../tests/README.md)

Station delivery, effects, connectors, application execution and live consumers.

These records preserve their original dates, sources, failures and limits. They
do not define current interfaces or qualify later changes. Commands and then-open
work describe their recorded source; use the [task reference](../../../tasks/README.md)
and [test index](../../../tests/README.md) for current navigation.

## Transactional gRPC provisioning repeat — 2026-12-20

The [connector job for #510](https://github.com/spoke-sh/transit/actions/runs/50674985984/job/156373772892)
failed on the PR test merge `a4c78cead`. After restarting the server
with the Table configuration for `shapes-status`, the
[driver](../../../tests/runtime/effects/grpc_transactional.py) observed
readiness and a successful health check. Its `provision-objects` helper
then returned `AuthorityUnavailable`. Readiness alone did not establish
that provisioning would complete.

On clean [`cc8817bcc`](https://github.com/spoke-sh/transit/commit/cc8817bccb5831254f79da4b1a797e35dbb060d0)
the same driver passed with exclusive local disk admission and unchanged
deadlines using `nix develop --command just test grpc-transactional`.
Only the roadmap and qualification history differed from the PR test tree.
With the courier disabled, the test completed all four RPC shapes and
seven journeys, including rollback, non-OK status, closure with an unknown
outcome, explicit retry and cancellation. It recovered one dropped reply
at each of effect admission, observation and completion settlement.

The repeat did not reproduce the failure or establish its cause. It covers
one installed test. The hosted connector lane remains a failed attempt,
separate from the Table recovery checks.

## Server-hosted transactional worker activation, QueueWait and saturation — 2026-12-16

At unchanged shared definition
`dd6352c075f480dabbc2d1349cc79c9a5c85687ecafd33055d6a2d56f28251d0`,
[`StationServices.zig`](../../../apps/transit-cli/server/StationServices.zig) and
[`StationRole.zig`](../../../apps/transit-cli/server/StationRole.zig) host
migrated transactional `http_worker`, `grpc_worker` (gRPC unary/streaming plus
outbound Arrow Flight) and `query_worker` services alongside transactional
`observe` and `lifecycle` controllers under `transit server` (`external.courier: false`),
with bounded `QueueWait` wakeups (`1..1000 ms`, `idle_max_interval_ms`),
bounded active slots (`max_active_slots` `1..16`), paged 28-byte `"HTAC"` /
`"GRAC"` and 12-byte `"QACT"` `KV.scan` (`limit: 8`) recovery discovery, and
LRU partition-slot retention in [`DiskWal.zig`](../../../packages/zig/transit-storage/src/DiskWal.zig)
(`cache_slots = 8`).

The installed two-session proof at `b0ba6f6fa` in
[`server_activation.zig`](../../../tests/runtime/station/server_activation.zig)
and [`server_activation.py`](../../../tests/runtime/station/server_activation.py)
(`just test::server-activation`) passes end to end on local disk:

- **Five-service courier-free composition and quiescent idle scorecard:** Session A
  starts `transit server` with `external.courier: false` (`courier.seed`,
  `courier.json` and `courier` process absent) and five `station.file` services
  (`observer`, `lifecycle`, `http-worker`, `grpc-worker`, `query-worker` with
  `max_active_slots = 2`, `interval_ms = 25`, `idle_max_interval_ms = 1000`).
  Over a 3.0-second quiescent window observed through server request logs
  and `/proc/<pid>/stat` (`utime + stime`) across `transit`, the
  embedded node and all five service PIDs, the composition records `0`
  `/v1/command` mutations, `0` legacy `outputs`/`delivery` queries,
  `idle_frontier_unchanged = true` across the sampled native, KV and Queue positions,
  `idle_cpu_ms = 420.0`, `idle_pass_deltas = 3` per service (`observer`,
  `lifecycle`, `http-worker`, `grpc-worker`, `query-worker`), and `29`
  read/wait supervisor requests total (`/table/v1`: `13` — `queue`: `5`, `kv`:
  `8`; `/v1/query`: `16` — `authorization`: `6`, `process`: `5`,
  `capabilities`: `3`, `identity`: `2`).
- **Immediate `QueueWait` wakeups, delayed visibility and multi-page slot recovery:**
  While all workers are parked in `1,000 ms` `QueueWait`s, first-work wakeup
  latencies (`first_work_ms`) measure `55 ms` for HTTPS (`first_work_complete_ms = 19,120 ms`),
  `50 ms` for TLS gRPC unary (`39,418 ms`), `262 ms` for outbound TLS PyArrow
  Flight `DoGet` (`81,076 ms`, one Arrow batch with six rows replayed from the
  capture), and `15 ms` for a retained Table+KV Query job (`5,678 ms`).
  Dedicated `QueueWait` probes measure `106 ms` concurrent `check -> register -> recheck`
  enqueue wakeup and `334 ms` delayed-visibility (`visible_ms = earliest_ms + 350`)
  wakeup without extra enqueues or early claims. With four HTTPS intents and
  two active slots, the fixture kills `http-worker` during the first dispatch.
  The replacement group has a fresh `boot` nonce. Three calls settle as
  `observed` and the interrupted call as `closed_unknown`. A second replacement
  recovers nine prelinked `HTAC` entries across two pages of at most eight.
  All nine settle as `observed`. The peer sees each of the thirteen requests
  exactly once. Waiter-slot exhaustion (`limits.waiters = 2`), abrupt TCP
  disconnect mid-`QueueWait` (zero phantom claim), idle worker credential-rotation
  withdrawal and joined `SIGTERM` shutdown with retained restart all pass.
- **Reserved control/recovery progress under data-admission saturation:** Session B
  starts `transit server` (`external.courier: false`) with constrained
  `storage.requests.data_bytes = 1 MiB` and `storage.admission.data_bytes = 1 MiB`
  alongside reserved `control_bytes`, records `data_refusals = 6`
  (`StorageQuota`) under ordinary data saturation, and completes reserved
  `x-transit-control: table` `Queue` `ACK` + `QueueRead.Release`,
  `StreamRead.Release`, `Table` and `KV` `pin_status` + `release`, and
  `DirectTransactionClient.recover` `.settle` operations with
  `control_refusals = 0` (`control_peak_bytes = 20,630,711`,
  `saturation_recovery_ok = true`).

The separate clean `interfaces-connectors` run at `b0ba6f6fa` recorded
330 ms of idle CPU and first-work wakeups of 43, 50, 298 and 18 ms for
HTTP, gRPC, Flight and Query respectively. It also recorded six data refusals
and zero control refusals. Its local runner log
(`interfaces-connectors-vrm3yzby/014.log`, SHA-256
`3dbd176a2b0fb02e0eebbaaeb5f4c885ffe5a5ea07e4ec590bf267f46676bb07`)
is distinct from the original timing sample above. The fixture source at that
revision establishes the batch sizes, separate recovery cases and memory limits.

These local single-host disk and process-loss schedules do not qualify
public SDK/ABI replacement, native Document migration, physical power-loss or
distributed multi-node authority.

## Bounded atomic Table results and iteration — 2026-11-23

At source `d65f7c656c8e311806132ca894059b43b52051ee`, native applications can
select a complete bounded Table result and iterate its rows inside the caller's
atomic transaction. The [public profile](../../handbook/reference/applications.md)
and [ordered-program contract](../../../contracts/APPLICATION_PROGRAM_V1.md#bounded-many-row-reads-and-iteration)
define the admitted key order, bounds, observations and failure precedence. The
current definition is
`dd6352c075f480dabbc2d1349cc79c9a5c85687ecafd33055d6a2d56f28251d0`.
The shared frontend archive and generated contracts, fixtures and SDK resources
use this definition together; the compiled-case protocol is unchanged.

The [managed application fixture](../../../tests/catalog/tables/managed_table.zig)
executes shuffled input rows in ascending key order and rolls back earlier writes
and appends on a late body refusal. Cumulative requests, scanned rows and result
bytes survive recovered invocations; selective scans charge nonmatching rows,
and changed read bases refuse at commit. The enclosing installed schedule passes
its 17 lost replies, three native process kills/restarts and cancellation-after-commit
race. All physical
workspaces finish with zero retained bytes. Board computation checks repeat the
managed schedule with their independent reader, metadata and identity assertions.

The independently authored installed SQL journey in
[`server_managed_tables.py`](../../../tests/interfaces/installation/server_managed_tables.py)
passes empty, one, several, exact-bound and excess-bound selections, NULL fields,
ordered duplicate payloads, late rollback and process restart. Its enclosing
installation schedule also checks retirement. This journey exercises SQL without
transitc. The separate compiler qualification compares emitted SQL with its own
handwritten oracle and must not be inferred from this native pass.

Component tests cover partial-allocation failures, immutable collection values,
lexical iterator bindings, empty loops, first ordered refusal, forged iterator
lengths and stale completions. Saved cumulative counters and iterator positions
are mandatory; missing fields refuse instead of acquiring zero defaults.
Database-observation calls in MANY predicates, including unselected branches,
and hidden reads in loop bodies are refused before execution. Existing singleton
reads retain their original semantics.

Clean qualification keeps the tested sources distinct:

| Clean lane | Committed source | Outcome |
| --- | --- | --- |
| `core` | `ff7386ac665fb23891d36b096ff25dc10bdaac9f` | 28/28 tasks passed, including 20 contract checks, 783 grammar cases, 49 standalone package builds, SQL wire contracts, runtime packaging, Station, authorization and caller checks |
| `installation-ui` | `d65f7c656c8e311806132ca894059b43b52051ee` | 24/24 tasks passed, including the new managed/SQL journeys, application test host, server SQL types, Board checks, strict handbook and installed browser proofs |
| `storage-query` | `d65f7c656c8e311806132ca894059b43b52051ee` | 32/32 tasks passed, including state/mixed transactions, Station recovery, Table/KV, query publication and the 139-resource catalog restart proof |
| All four SDK lanes (`sdks`) | `d65f7c656c8e311806132ca894059b43b52051ee` | 16/16 tasks passed, including interoperability, faults and every language suite |

The retained local clean reports and source/toolchain metadata are under
`.cache/ci/clean/ff7386ac665f-transit-ci-pp0e5cww` (`core`),
`.cache/ci/clean/d65f7c656c8e-transit-ci-axrjlwom` (`installation-ui`),
`.cache/ci/clean/d65f7c656c8e-transit-ci-hhdmn9sz` (`storage-query`) and
`.cache/ci/clean/d65f7c656c8e-transit-ci-7xdsz6ql` (`sdks`). Their `*.meta.json`
records identify clean source, locked toolchains, exact expected tasks and
completion; sibling task reports retain each outcome and diagnostic digest.
These are selected affected lanes, not a full clean release campaign.

The complete console gate also passes at `d65f7c656` in the pinned
`ci-experience` shell. Its five fresh statement installations record Document,
KV and Stream write metrics of 88/93/90 ms, peak PSS of 1,243,001,856 bytes and
memory growth of 1.0955; every latency and memory budget passes. This local result
uses the ordinary OS cache and records the shared host's 48 logical CPUs. It does
not establish a performance improvement over a matched earlier build.

The raw startup and five statement transcripts are retained with their report in
`.cache/bounded-many/console-latency-final`. All six identify clean source and
binary revision `d65f7c656c8e311806132ca894059b43b52051ee`, with executable SHA-256
`23c079e4cf847821180ba295d317c6f6e129cf9c39ecb0d39cbf745edd21c865`.
The report hashes to
`bb8f37ffdfefdb8287436f8bb9a915d1c35873e653e419aebd5f1f35f6224930`;
the unchanged budget file hashes to
`d3fcbdc583e6e445d9c840aa7e51b91712597242aa28bc13e0b51d7fe8f3db67`.
The [gate owner](../../../tests/performance/console/gate.py) checks raw coverage,
source identities, values, cleanup and the frozen budgets. The 71 fast checks
and generated-binding check also pass at this source.

The first clean core attempt at `735e0f4a1` stopped on a grammar descriptor
containing the previous definition. `7ce191a43` refreshes it and adds an explicit
prior-definition refusal case; all 783 grammar cases then pass. The later clean
installation attempt at `ff7386ac6` passed Board and handbook checks, then failed
on stale TypeScript validator digests. `d65f7c656` regenerates those two files.
The owning Node check and the complete corrected installation lane pass. The
runtime/frontend code is unchanged between the successful core revision and
`d65f7c656`. Earlier interrupted clean attempts remain incomplete evidence, and
the original failing records remain retained under their tested identities.

These checks qualify the bounded local native profile and selected existing
caller/recovery surfaces. They do not establish arbitrary relational iteration,
nested loops, five-state cells, effects across loop suspension, distributed
provider execution or physical power-loss recovery. No timeout, durability,
authority or resource limit was relaxed.

## Batched actor turns, claim-read closure and collection pressure — 2026-11-18

At committed source `8dc5df3e1d88f527add7e02755658dacb909665b` (shared definition
`06091bff7096eeaceb3fc0d62bc0aa0d1bc184b20c3b275df74e8c93bf8b13e5`), the private
transactional Station runner and local-node storage owner add:

- Batched turn publication (`Runner.publish` over `Transaction.write_batch`),
  `KV.singlePutRevision` progress writes without readback round-trips, cached
  same-revision `TableReader` reuse, and recoverable inbox claim payload-read
  closure (`Runner.releaseClaimRead` and `transit_data_client.QueueClaimRelease`),
  verified across all 18 installed fault/restart schedules in
  [`transactional.zig`](../../../tests/runtime/station/transactional.zig)
  (including `SIGKILL` node restart after `releaseClaimRead` with `.QueryExpired`
  refusal on released claim pages while preserving original receipts).
- A combined actor-population, competing `LocalQueueTransfers` DLQ worker and
  `DirectStorageGraph` mark-grace-sweep collection schedule in
  [`local_catalog_policy_test.zig`](../../../apps/transit-node/local_catalog_policy_test.zig)
  exercising >4 Tables, >4 Streams and >4 Queues across two-slot resident log
  owner pools, partial `Queue.open` `StorageQuota` recovery, saturated `data`
  pool isolation with unstarved `control` inspection and `collection` sweeps,
  reclamation of closed `SOR1`, aborted `TXR1` and closed `#419` `Capture`
  chunks, and survival of retained `SOR1`, uncommitted `TXR1` batched writes,
  published `#419` `Capture` streams, active Queue claims and DLQ transfers.

## Private transactional Station behavior — 2026-11-12

At source `5d7e0fd19264009c91f92ceca7676da4895b3fd2`, the private
[Station composition](../../../packages/zig/transit-station/README.md#private-transactional-behavior-composition)
uses the common database transaction for Table state, direct KV state, one
original Queue ACK, a journal append and an output intent. The native PID's
current principal, generation and executable remain the execution authority.
The current-v1 definition is
`cca0376c55733fd553a43a187fee9e8c379ab1b14007009a06bfcab3a517fec2`.
This is an internal compiled-handler profile; public Station consumers still
use the native turn implementation.

The [installed driver](../../../tests/runtime/station/transactional.py) exercises
18 schedules against signed callers and disk storage. Its independent oracle
checks exact Table/KV values, journal and output payloads, original source and
transaction attribution, and the accepted input ACK. Eleven schedules kill the
worker at retained-progress boundaries. Every schedule kills/restarts the node
twice, rotates to a new principal/key and repeats the oracle with zero handler
calls. The saved original binding remains byte-for-byte unchanged. Separate
cases cover 128-byte state, a 1 KiB value and six changed KV keys, poisoned reads,
handler exception, capacity refusal, stop and native ownership replacement.

The owning component checks complement those installed boundaries:

- Native authority and signed Catalog dispatch reject stale ownership without
  relying on a policy-epoch change, forged code/workload, revoked recovery and
  unauthorized protected disclosure. Recovery after retirement requires its
  current scoped authority; it cannot create a fresh commit.
- Catalog decision checks order ownership replacement against publication and
  preserve accepted decisions through lost acknowledgements. Replacement may
  only settle the original identity. The Queue decision test compares the full
  frozen claim with the accepted receipt, rejecting altered lease duration,
  predicate or row maximum without a decision. Accepted ACK replay needs no
  fresh clock observation.
- The turn builder owns scratch-derived values and poisons the draft after
  caught read, byte/count or allocation failures. The installed runner keeps
  its 64 MiB allocation ceiling. Existing mixed-participant and retained-root
  suites exercise their database owners; these are distinct from a combined
  installed actor-population/collection pressure campaign.
- The transaction decision model explores 15,683 finite states with eight
  negative controls and concrete decision/replacement/retirement schedules.
  The Queue model retains nine negative controls and five concrete schedules.
  These are bounded models and selected owner replays, not exhaustive runtime
  refinement, physical power-loss or distributed-provider qualification.

| Boundary | Executed test owner | Limit |
| --- | --- | --- |
| Native owner, grants and replacement recovery | [Core authority](../../../packages/zig/transit-core/src/growing_test.zig), [signed local dispatch](../../../apps/transit-node/local_catalog_policy_test.zig) | Local authority and signed caller schedules |
| Decision ordering and original settlement | [Catalog transactions](../../../packages/zig/transit-catalog/src/direct_catalog_test.zig), [decision model](../../../tests/verification/models/README.md#finite-transaction-decision-model) | Bounded model and selected real-owner replays |
| Exact claim, expiry, uncertain time and clock-free accepted replay | [Queue transaction decisions](../../../packages/zig/transit-storage/src/queue_partition_test.zig) | Disk-backed participant tests; no physical power-loss claim |
| Scratch ownership and refused handler work | [Turn builder](../../../packages/zig/transit-station/src/transactional/Turn.zig), [installed runner](../../../tests/runtime/station/transactional.py) | Four configured ceilings, allocation failure and selected installed failures |
| Paged backlog and retained roots | [Queue index](../../../packages/zig/transit-storage/src/queue_index_test.zig), [local collection](../../../tests/storage/local/direct_collection.zig) | Database-owner qualification, not an installed actor-population/collection campaign |

Clean-source validation preserves the source of each result:

| Clean lane | Committed source | Outcome |
| --- | --- | --- |
| `core` | `5d7e0fd19264` | 28/28 tasks passed, including 20 contract checks and 48 independent package builds |
| `installation-ui` | `5d7e0fd19264` | 26/26 tasks passed, including Board/docs checks, installed SQL types, managed execution, Board computation recovery and declarative browser proofs |
| `interfaces-sql` | `5d7e0fd19264` | 8/8 tasks passed, including TLS, allocation controls, gateway/session behavior, integrity/history, Stream/Queue declarations and mixed transactions |
| `browser` (`--browser-system-deps preinstalled`) | `5d7e0fd19264` | 9/9 tasks passed, including Board, HTTP/gRPC, reactive views/lifecycles, workbench and computation proofs |
| `browser` after atomic fixture publication (`--browser-system-deps preinstalled`) | `7b978a36babc` | 9/9 tasks passed with the corrected marker and acknowledgement handshake |
| `formal` | `53de18f167b1` | 16/16 tasks passed |
| `storage-query` | `5d7e0fd19264` | 37/37 tasks passed, including all 18 private Station schedules, mixed decisions, Queue transfers, collection and 139-resource restart readback |
| All four SDK lanes (`sdks`) | `46abd436d646` | 16/16 tasks passed |

At the same `5d7e0fd19264` source, the
[hosted console and SQL interface job](https://github.com/spoke-sh/transit/actions/runs/43199741795/job/131119968039)
passes the complete five-installation console gate and all 28 installed scalar
interface cases. The four-CPU GitHub runner records Document/KV/Stream writes
at 62/70/58 ms, peak PSS of 1,474,556,928 bytes and a memory-growth ratio of
1.1399. Every latency and memory budget passes. All six raw measurement files
identify the clean implementation revision and executable SHA-256
`187cb0d4300239128bdd2d24e93a7183b1847332525c9b308f4dfe707f3ca9fa`.
The unchanged budget file hashes to
`d3fcbdc583e6e445d9c840aa7e51b91712597242aa28bc13e0b51d7fe8f3db67`.
The local failures below remain separate observations; the hosted pass does not
establish their cause or qualify the shared local environment.

The `e73c635edd64` fixture-only change supplies the required nullable
execution field in six independent Python request signers. The stricter frozen
Queue-claim check at `53de18f167b1` affects the private guarded transaction path;
public Station SDK consumers retain their existing native profile. The table
keeps these tested source identities distinct instead of relabeling older runs
as executions of a later commit. The subsequent merge `feae88768aebb` incorporates
upstream console-latency sampling changes only. At `4c19523dd`, the installed
Station oracle checks exact Table row sets without assuming physical scan order;
the private runtime is unchanged at that oracle correction. The later
`b24c048d2` change stores only native ownership fields in the reusable Catalog
client context and reconstructs the unchanged full wire condition at signing.
It rejects conversion of a transaction condition containing an input claim.
Before that commit, all 13 focused Catalog client tests and four private
Station tests pass. The signed/persisted transaction condition, exact claim
verification and recovery semantics are unchanged. The later `2f4ea51a0`
diagnostic change maps invalid prerequisites to a binding failure while preserving uncertainty after dispatch.
At `5d7e0fd19`, the independent outcome expectations include that cause. The
focused client/diagnostic suite passes 14 tests, and the outcome owner executes
3,791 projections across 24 declared surfaces with its negative controls.

Earlier runs remain failures or incomplete evidence. Derived signing/query
commitments and TypeScript validator digests initially drifted after the shared
cutover; their owning generators corrected them. A widened JSON result union
exposed a default Debug worker-stack overflow; selected-payload decoding fixed
it without increasing the stack or request limits. Initial installed schedules
also exposed fixture assumptions about bounded cleanup and replacement
credential registration, which were corrected before the complete run. The
compact client constructor also required its reviewed diagnostic registry/inventory and independent
read/dispatch outcome expectations. Earlier clean runs stopped at those missing declarations; the complete subsequent
projections preserve local binding failures and unknown dispatched outcomes.
Six independent Python interface fixtures also required the explicit nullable
execution field in their signed request shape; the browser rejection identified that remaining migration, and the real
HTTP authorization proof passes after the correction.

One installation run at `46abd436d6461405760697169f26c32c4f6b37e2` timed out
waiting for a 65-row MySQL INSERT. The retained installation was restarted with
its matching executable and operation 120 inspected through public control.
Its original terminal result was `applied`, with 65 matched and 65 changed rows;
the INSERT was not resubmitted. This confirms the original outcome without
establishing why its foreground wait expired. Fresh SQL types gates pass
at `e73c635edd64b6083c624c5a6a501381b4ee45a1` and
`5d7e0fd19264009c91f92ceca7676da4895b3fd2` with unchanged limits. Separate
SQL terminal-completion and live-view snapshot-coverage waits also failed during
the overlapping clean runs. Two later managed-application runs refused input 7 with
`ClockUnavailable` / `AuthorityUnavailable`. Their original installations remain
retained. Read-only inspection of the accepted Queue receipts found lease
expiries at `2026-11-11T23:14:08.367Z` and `2026-11-12T02:19:02.898Z`; the
respective refusals at `23:14:07.838Z` and `02:18:55.208Z` fall inside the
configured ±10-second uncertainty envelope around those expiries. The original
30-second claims no longer establish liveness at those decisions. This is a
safe refusal, not evidence of an unsynchronized host clock. It does not identify
which source or environmental cost caused the elapsed work. Their later
results are recorded with the validation above; test, lease and clock bounds
remain unchanged. Superseded clean runs stopped before completion are not passes.

The [hosted lifecycle browser proof](https://github.com/spoke-sh/transit/actions/runs/43199741795/job/131119969556)
at `5d7e0fd19264` fails after observing a valid `rotate-viewer` marker followed
by `rotate-viewerr`. Its fixture overwrites the marker while Python can still
hold an open reader. A [deterministic negative control](../../../apps/transit-board-web/browser/stage-marker.test.mjs)
reads the old 13-byte stage, overwrites that inode with `replace-viewer`, and reads the final byte
from the new stage, reproducing the exact malformed value. At
`7b978a36babc0bd611aeeef57923809e9d2fd417`, stage requests and acknowledgements
publish complete adjacent files by atomic rename. The existing reader then
retains one complete stage, while a new reader sees its successor. Both unit
controls and the full Board check pass. The committed-source clean browser lane passes all nine tasks, including
live views, the complete lifecycle sequence, workbench and computations.
No browser assertions, deadlines, authority rules or runtime behavior change.
The original hosted failure remains failed evidence.
The other selected jobs in that [hosted run](https://github.com/spoke-sh/transit/actions/runs/43199741795) pass, including core, storage/query,
installation/UI, interfaces, formal checks, native builds, all four SDK lanes
and launchers. The original aggregate remains failed because of its browser
result; the corrected clean proof qualifies the later fixture source separately.

The complete five-installation console gate at `4c19523dd` exceeds the
Document/KV/Stream write budgets and the absolute proportional-set-size limit.
The sequential control at upstream `62c93c46b0e75a30c15c89057cbc0baf7195b4be`
passes every latency limit, with Document/KV/Stream write metrics of
125/127/122 ms and 1,419,142,144 peak PSS bytes. That control still fails its
memory-growth-ratio limit (1.1586 against 1.15). Both original local complete reports
remain failures. The same upstream source passes its
[CI console job](https://github.com/spoke-sh/transit/actions/runs/43141530822/job/130929596266)
on a GitHub-hosted four-CPU runner: the write metrics are 68/73/64 ms,
peak PSS is 1,391,343,616 bytes and growth is 1.1403. This separate environment
observation does not qualify the feature branch or isolate the source of the
local cost. The compact client context at `b24c048d2` then passes every latency and
memory limit except the KV write class (131 ms against 127.2 ms). Its
Document/Stream write classes are 123/122 ms, peak PSS is 1,480,572,928 bytes
and memory growth is 1.1447. This complete local run remains failed. The
subsequent hosted branch pass is recorded above with its own environment and
source. No budget, lease, clock or durability limit changed during these
investigations.

The [implementation handoff](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/station-transaction-implementation.md#implemented-ownership-and-later-consumer-cutover)
keeps public calls/replies, timers, supervision, effect dispatch, automatic
accepted-claim payload closure and SDK/runtime replacement separate. The larger
actor/backlog population and integrated actor collection-pressure matrix is not
qualified by these 18 schedules. The installed driver interrupts retained turn
progress boundaries; it does not inject every before/after bootstrap, dependency
publication and transport-exchange failure from the planning matrix. The shared
Catalog lost-reply tests remain component evidence. Milestone 6 remains In Progress.

## Direct exchange producers and backpressure — 2026-10-24

`nix develop --command just test::direct-captured-query --exchange-workers-only`
passes with three independent producer resources and seven partitions over two
independent Table cuts. All fourteen channels complete under one-segment receiver
credit, deliberate duplicate eligible notices, reversed producer stepping and
repeated host reconstruction. Retry rounds drain admitted receiver work first;
earlier fixture attempts either omitted required retries or injected them faster
than this deliberately serial driver could consume them.

The result retains COUNT=2 after a live source deletion. Every producer is denied
parent-pin release; closure invalidates the borrowed cuts while the completed
result remains readable. These are independent logical producers within one OS
executor. Physical executor replacement is covered by the separate single-
producer handoff schedule; this pass does not qualify concurrent provider hosts.

`just test::relational-exchanges` runs both direct schedules sequentially in
separate private fixtures. `just test::relational-maintenance` and
`just test::named-relational` likewise select the current direct maintained and
named schedules. Their build graph is validated; these task rewiring changes do
not constitute another execution of the previously recorded runtime proofs.

## Direct exchange worker handoff — 2026-10-24

`nix develop --command zig build test-direct-captured-query -Doptimize=ReleaseSafe
-- --exchanges-only` passes with recorded worker replacement. The schedule saves
each handoff phase and exact signed native command before submission, recovers
the same receipt after acceptance, checkpoints the complete producer resource,
and reopens every original direct history cut through its borrowed read proof
while execution ownership is fenced. Activation rotates the worker credential;
the old credential is denied. Reconstructed producer and receiver hosts finish
the one- and seven-partition successors and close the original history leases.

The expanded schedule saves the original request bundle, history vector,
assignment and borrowed proofs to an atomic private checkpoint, then kills the
executor with SIGKILL. That process contains both receiver and producer hosts.
After a disk-backed node restart, a new executor restores the same selection,
performs the recorded credential handoff and finishes both results and cleanup.
The checkpoint bytes remain unchanged throughout recovery. This expanded run
passes; earlier attempts failed to compile the fixture's mode and local name.

This qualifies physical replacement of that executor, with one producer and
independent native resources. It does not qualify provider replacement,
multi-producer placement or filesystem capacity failures. The corresponding
older schedules still require migration before the old Table owner is removed.

## Courier discovery through the pending index — 2026-10-24

`nix develop .#serving --command just test::public-query` passes with the courier
using the public native pending-output index. The fixture first runs filtered
delivery, then replaces that courier with realm-wide delivery after retained
query history exists. Original signed admission recovery, source fencing,
41 exact int64/null rows, busy admission, malformed schema rejection, incomplete
result refusal, cancellation and current read denial all pass.

Realm-wide delivery uses the indexed output directly. A filtered courier starts
its bounded destination scan at the first pending output and retains its cursor;
no pending work means an output-change wait. Expired page observations back off
without changing any prepared delivery. This qualifies the exercised scheduling
and recovery paths; it does not establish a latency target or complete the
remaining browser/placement schedules.

## Direct serving counter acceptance — 2026-10-24

`nix develop --command zig build test-serving-counter -Doptimize=ReleaseSafe`
passes **8 component tests** composing the real direct catalog dispatcher and
Table storage with an independent native private-turn reference store. The
example executable also builds in ReleaseSafe. These in-memory tests establish
uncommitted preparation refusal, exact receipt recovery after a lost data reply,
frozen-write rejection after a competing mutation, unchanged configuration
binding, queued growth, overflow, no-op updates and native output-budget rollback.
They do not establish physical durability.

`nix develop --command zig build test-serving -Doptimize=ReleaseSafe` passes the
independent Python/OpenSSL HTTP fixture in **9.70 seconds**, with eight resident
native authority pages. The installer explicitly initializes the direct catalog
and creates the Table through the public host port before application activation.
An injected lost Table commit reply is recovered by inspecting its original
receipt; the counter result and separate native progress both equal one.
Lost ingress, application and outbox-delivery receipts preserve original native
commands. Two gateways, conflicting retries, physical worker/gateway/node
replacement over retained local files, publication retirement, current service
policy denial and replay of pre-revocation signed reads all pass.

`nix develop --command just test::reactive-refresh` passes the independent TLS
refresh schedule in **93.33 seconds**. Two views sharing one caller retain
distinct explicitly prepared captures, recover the exact lost Follow receipt,
admit one query at a time and select a fair successor. Worker replacement keeps
the original active namespace. Raw resource-read permission and current Table
SELECT are checked independently; revocation blocks disclosure and refresh,
while explicit control preserves the original stop and query diagnostics.
Temporary unavailable observations retry only the same read when its diagnostic
permits that retry. The source executor authenticates without a selected owner
role; the live requester uses a separate read-only inspection identity.

`nix develop .#serving --command zig build test-serving -Doptimize=ReleaseSafe
-Dserving-tls=true -Dserving-capacity=true -Dserving-lifetimes=true
-Dserving-growth=true` passes in **821.04 seconds**. Eight delayed authorized
gateway reads occupy their configured work slots; excess work refuses and health
responds in **0.003 seconds**. The fixture serializes upstream exchanges during
that capacity schedule to keep native-node admission separate. Ordered
cancellation, authenticated timeout, duplicate observations, late replies after
physical recovery, finite process/wait/resource bounds and hard expiry pass.
Another **128 retained operations** preserve old result reads with eight native
resident pages. Authority, two workers and one gateway use **126,509,056 bytes**
RSS under the fixture's 512 MiB ceiling. The local directory contains **172,875
files / 93,832,328 bytes**. This is bounded-residency and recovery evidence; its
elapsed time and file count do not establish efficient storage or a throughput
target. Automatic flushing and compaction remain separate work.

`nix develop .#serving --command just test::reactive-views` passes the actual
Chromium/Board/counter schedule in **332.21 seconds**. The browser verifies 20
rows across bounded result pages after losing a submission reply and navigating
away, prepares all eight independent Follow captures, and selects a new finite
result with a later direct Table acceptance position. Revocation between full
candidate verification and its visible reread clears the protected workspace.
Only the bounded Follow recovery record remains in tab storage; it saves control
and intent state without result snapshots. Observed Board heap use is
**10,854,716 bytes**, and mutation-to-verified-result time is **59.55 seconds**;
these establish the tested behavior, not an interactive latency target. The
preceding attempt passed those query/disclosure steps but failed an obsolete
assertion that all session storage must be empty. Reload and credential-rotation
Follow schedules and physical placements remain separate qualification.

The Table mutation receipt precedes the separate native progress/reply commit.
This does not establish a transaction across those owners. The native fixture
uses local logs and objects; it does not qualify Ursula or cold storage.
Physical placement and broader reactive lifecycle reruns are still open for the
changed example. Failed attempts exposed fixture
provisioning/SQL/decoding errors, invalid post-revocation signing, mismatched
executor/inspection identities and temporary upstream admission pressure; those
attempts are not passed evidence. Final repository gates remain separate.

## Work items result position display — 2026-10-24

The repository `just check` completed its unit, CLI and console-history checks,
then rejected Work items' stale `cut.revision` access during strict TypeScript
checking. The renderer now uses the shared `sourcePositionText` formatter for
direct Table partition and accepted-position evidence. Its focused `vp check`
and `vp exec tsc --noEmit` pass. The earlier full run is not a pass and began
before the SQL namespace changes; it does not qualify that cutover.

## Work items direct-admission reply loss — 2026-10-24

Direct data calls fail outside the native turn reader. The Work items worker
uses the stop-on-error handler policy so those failures discard private work
instead of committing a failed input. Its outer loop retries temporary
unavailability with the same durable dispatch; domain rejections retain their
explicit application dispositions.

In the pinned Nix shell, `just test::work-items` passes in **86.72 s**. The proxy
replaces one successful direct INSERT admission reply with HTTP 503 and checks
that no submitted native turn marks an input failed. The existing 19-row
migration, two fresh-key worker replacements, disk restart, exact native retries,
complete verification and old-epoch rejection also pass. The run observes 242
turns, at most four metadata mutations and 244-byte metadata values, 81 pages,
25 transport disconnects and exactly one lost direct-admission reply. This is a
native application proof; installed application and placement schedules remain
separate checks.

## Work items over the direct data owner — 2026-10-24

Work items now retains an explicit direct catalog binding and immutable dispatch
records in its native progress resource. Table admission follows committed
dispatch eligibility and retains the original input authorization prerequisite.
Migration records independent source/target bases, copies one transformed row
per bounded step, verifies every target row and separately activates the data
contract. Native progress and direct Table acceptance are separate decisions.

In the pinned Nix shell, `zig build test-work-items-unit
-Doptimize=ReleaseSafe` passes **13/13** tests. They exercise a 33-row migration,
empty and abandoned targets, current denial, conflicting contents, lost Table
acceptance replies, committed dispatch eligibility and unchanged exact recovery.
Inspection checks the recorded verification bases and rejects later row changes.
`zig build test-work-items test-work-items-browser -Doptimize=ReleaseSafe` passes
both real disk-backed schedules: native recovery in **84.97 s** and the embedded
browser in **184.88 s**, including **26.83 s** of browser provisioning.
The native schedule covers 19 rows, two fresh-key fenced worker replacements,
node restart, exact caller/worker retries, complete verification and old-epoch
rejection. It observes 243 turns, at most four metadata mutations per turn,
244-byte metadata values, 81 pages and 22 injected transport disconnects.

The browser covers all 19 rows over three result pages, application schema and
publication changes, gateway replacement, original uncertain-upload recovery and
cancellation, a fresh query and current-access denial. Responsive layout,
keyboard access and axe checks pass. Peak RSS is 125,267,968 bytes for the node,
33,419,264 for either gateway, 28,545,024 for the data worker, 14,942,208 for
publication, 19,255,296 for the requester and 13,463,552 for delivery. These are
observed fixture measurements, not deployment limits or latency guarantees.

The stored application binding/dispatch change replaces the shared current-v1
definition with `f444c2a15245cf6a5852c727ebf3922f214a7fb8d3e078ea2d92b6b1eb668463`.
The prior definition and missing/foreign application binding bytes reject.
Protocol units pass **51/51**; regenerated contracts, SDK bindings, independent
Work items command fixtures and diagnostic checks pass. The direct HTTP proof
also passes **651** calls against this definition, including its existing
CRUD/DDL, SQL, retained-read, revocation and restart schedules.

Installed-application and physical placement qualification are recorded
separately below when complete. This slice does not establish an atomic
cross-plane migration freeze, historical query access from current-read bases,
automatic point flushing, full `just check` or committed-HEAD `just ci-clean`.

## Cancel interactions without clearing drafts — 2026-10-24

`nix develop --command just check` passes for the accepted
[cancellation interaction](https://github.com/spoke-sh/transit/blob/c5b1ab67def9ece225dbff25936cf1bd9155363a/docs/design/transit-cli/D5.md), including native
tests, CLI diagnostics, the complete PTY suite, frontend checks and documentation
build. The focused cancellation regression fails against the preceding
implementation because Esc removes `CREATE TABLE` instead of restoring it.

Real PTYs prove that Esc restores the draft and cursor saved before history
search, even after replacing the seeded filter or finding no match. A filter
typed from an empty draft is discarded. Accepted history remains ordinary draft
text on Esc and is undoable to the original. Esc dismisses completion and cancels
hidden unique-candidate validation without changing the draft or inserting a
late response. Ctrl-C clears draft/search state, and undo restores the original
draft rather than an unaccepted preview. Existing input framing, signals,
history persistence, completion refinement and query-outcome checks pass.
Public shortcut help reflects the selected key meanings. These are editor
checks over synthetic history and controlled metadata; clean-checkout and
native-session qualification are reported separately.

## History search starts from the draft — 2026-10-24

`nix develop --command just check` passes, including the complete PTY suite,
native/CLI diagnostics, frontend checks and documentation build. A focused PTY
regression fails on the preceding implementation because Ctrl-R opens an empty
filter after `CREATE TABLE`.

The passing schedules use the full draft even with the cursor at its start,
immediately preview the newest match, and retain the filter when finding older
matches and skipping duplicates. SQL, dot-command and multiline filters preserve
the original draft and cursor for Ctrl-G and acceptance undo. Ctrl-U and query
undo operate on the filter. No-match handling and entry from a completion menu
leave persisted history unchanged and issue no SQL or assistance requests.

## Hosted core execution cap — 2026-10-26

Hosted run `40278906228` reaches the former 60-minute core job cap at revision
`e4b4955cb`. Its first 23 of 28 owning tasks pass, including the full repository
core check (1,466.82 seconds), Station (312.77 seconds), storage, service and
native authorization. Their task sum is 3,275.81 seconds (54.60 minutes), before
job setup and the interrupted Table authorization build. The retained
[task and completion records](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/lifecycle-qualification-2026-10-26/report.json)
identify `test::authorization-tables` as active when GitHub cancels the job.
No failure assertion precedes that cancellation; the containing lane is incomplete.

The core job cap is now 90 minutes so the remaining inventory can run. This
changes the outer workflow budget only; task-local deadlines, workloads,
assertions and feedback-budget measurements are unchanged. The interrupted
run provides a lower bound, not a completed duration or a pass under the new cap.

## Installed direct execution recovery — 2026-10-23

`just test::server-direct-faults` passes using a private forwarding process that
returns HTTP 503 only for direct Table execution. Native ledger traffic, direct
metadata, inspection and cancellation remain available. A new console inspects
the original pending operation and reads the unchanged Table. After killing the
waiting console and manager, startup recovers with execution still refused;
the next observed binding matches the original. Removing the fault permits that
same write to finish with matched/changed counts of one. A second blocked write
is cancelled, remains cancelled across restart and contributes no rows.

The fixture joins its supervised processes and adopted node descendants. The
SQL package unit tests also pass in ReleaseSafe. This proof covers selective
execution unavailability, not a complete loss of the shared native authority or
Table metadata service, physical exhaustion, captured queries or SDK migration.

## Direct staged intent references — 2026-10-23

The catalog package passes **116/116** tests in the pinned Linux Nix shell
(one minute, MaxRSS 69 MiB). Immutable staging is idempotent; loading rejects
altered bindings, lengths, commitments, missing objects and corrupt bytes.
`just test::local-catalog` passes staging and admission with an UPDATE-only
caller. Staging leaves the Table frontier unchanged, and revoking schema access
prevents admission through a previously staged reference.

`just test::direct-table-service` passes **250 typed HTTP calls**. DDL and
parameterized INSERT/UPDATE/DELETE stage directly before admission; repeated
staging preserves the exact reference and creates no operation record. A missing
staged object reports unavailability. A staged DELETE remains unadmitted across
restart and is first admitted using only its retained reference afterward.
The existing two-restart CRUD/DDL, retained-source, revocation and finite-query
checks also pass. An initial local test compilation had a duplicate variable
name; only the subsequent complete runs are counted here.

`just contract::check`, diagnostic error/outcome checks and documentation links
pass. The shared definition derives from
`transit.native.v1.direct-intent-reference.2026-10-23`; the previous definition
remains an explicit rejection case. This establishes the transport/storage
boundary for small SQL control references. The installed SQL ledger still needs
to adopt it, and staged-object cleanup is not implemented.

The subsequent SQL baseline check found a fixture generator that still embedded
the older project-identity definition. It now reads only that identifier from
the generated native contract while retaining independently authored record and
command layouts. After regeneration, the SQL package passes **28/28** tests
(856 ms, MaxRSS 45 MiB). This is baseline actor-ledger evidence, not a direct
SQL cutover result.

## Direct INSERT identity — 2026-10-23

The storage package passes **56/56 tests** and the catalog package passes
**109/109 tests** with INSERT identities bound to the original principal,
operation and batch ordinal. Cases reject duplicate identities behind different
keys and forged caller origins before any operation claim or immutable write;
root and maximum native principal values produce valid origins. The public HTTP
proof passes its **119 typed calls** with the new identities through UPDATE,
retained reads and two service restarts. The shared definition, generated
contracts, binding resources and independent signing fixtures were replaced
together; the full contract check passes. The low-level concrete mutation
primitive remains internal to the storage owner.

## Independently owned native execution

The subsequent `test-node-concurrency` run also passes with bounded reobservation
of the same signed read: the held read succeeds at a cut after the independent
commit, while revocation still rejects held old evidence. At most eight attempts
are allowed; expired selectors and denial do not retry. Host contention handling
retains pending command bodies and identities. This fixes the ordinary read
conflict exposed by the supplied catalog host during the Table deployment proof.
The next run requires both simultaneously submitted identical commands to succeed
with one equal receipt after bounded exact CAS repreparation. The native-block
fault schedule still passes: lost staging and commit replies return uncertainty
and reconcile the original signature; those failures are not hidden by the
ordinary-contention retry loop.

On October 18, 2026, the core package suite and `just test::node-concurrency`
pass with independently owned native engines and a shared bounded snapshot
registry. The [disk schedule](../../../tests/storage/providers/node_concurrency.py) holds one provider response
while an independent signed read and commit finish before its release. It also
holds old provider evidence across revocation and requires denial, then races
two identical commands and checks one original receipt after reconciliation.
The fixture uses one decoded page per lane and the pinned disk Ursula provider.

Core schedules cover pending-open quotas across all 64 global slots and eight
per principal, failure without renewal/close, stale reservation release, clock
rollback and reuse of one pin across independent engines. Authentication failure
cannot reserve a slot. These are finite ownership/authority schedules, not
throughput or memory-capacity measurements. The first external attempt timed
out with delayed-ACK buffering in its Python proxy; enabling TCP_NODELAY in that
peer passed with the original deadlines. No failed attempt is counted as passed.

`zig build test-node-recovery test-growing-service -Doptimize=ReleaseSafe` also
passes: retained startup remains read-only through transient and incompatible
provider faults; original receipts survive node/provider replacement and
revocation; Station retains calls and Tables beyond 32 keys; the 41-row captured
query recovers staging/sealing/publication/partial consumption; admission quota
and control reserve preserve pending work across disk restart. This focused run
does not stand in for the complete clean-checkout suite.

## Declarative authorization evaluator

The [admission-bound recovery report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/authorization-admission-recovery-2026-10-15.json)
records a signer-substitution defect in saved changesets and its correction.
Against `3af13da3`, a new regression receives a signed continuation where it
expects rejection: a substituted seal and begin key borrow a real completed
operation to change an unsent intent. The native ledger now retains the original
admission key and exact request digest. Recovery compares both before signing.
Core/client tests pass for forged current and completed checkpoints, a different
request sequence, authentic continuation with a rotated key, and retained
admission identity after rotation and reopening the authority.

The complete CLI/ABI/host preflight passes with definition `4af64397…98b50`.
An independently re-signed forged artifact returns a binding diagnostic without
changing authority; the original saved changeset then completes across disk
restart. The report records dirty source and exact file/log hashes. These are
focused preflight results; final committed-source root checks, all 86 ordinary
tasks and focused adapter proofs remain separate gates. Earlier results below
retain their actual source and definition and do not certify this cutover.

The [repository check report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/authorization-check-2026-10-15.json)
records `just check` passing with definition `67f02f8b…2a15e`: native unit and
contract checks, 3,380 diagnostic projections across 29 surfaces, 590 CLI cases,
5,705 local documentation links and frontend checks/builds. Some native tasks
reuse current-source local outputs; clean committed-source qualification is
separate. An earlier invocation was stopped after a compute-pool test stole the
admission lock it was waiting to observe. Its synchronization now observes the
lock without acquiring it, with bounded waiting and joined failure cleanup.

The [SQL wire attempt report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/authorization-sql-wire-attempt-2026-10-15.json)
retains a **failed** complete-suite attempt under the same definition. Pinned
libpq and libmysqlclient workloads pass in **187.654 s** and **181.892 s**;
selected-role revocation, prepared write denial, retained read availability,
native/verifier credential rotation, detached writes and TLS certificate rotation
also pass. The subsequent 40 KiB write remains active and unblocked when its
1,800-second operator-observation budget expires. This run does not qualify the
remaining completion/readback/schema/drain checks. The harness now allows
3,600 seconds to observe that same operation, retaining the 270-second SQL wait
and one SQL attempt. The complete replacement is part of `just ci-clean`'s
ordinary growth lane; its result must be reported before submission.

The hosted execution budget record (archived)
sets finite core/growth/bindings job caps of 60/300/360 minutes. The complete
26-task core lane at `31319985` takes **1,674.66 s** before hosted setup. The
separate SQL preflight completes the original 40 KiB write in **3,396.781 s**
with one SQL attempt and verified applied counts, then passes both protocols'
large-cell readback and schema invalidation. Its remaining complete-suite gates
are still pending at this checkpoint. These measured phases and the older clean
task totals justify execution headroom; they are not a full current-suite or
hosted pass. Task-local assertions, deadlines and resident bounds are unchanged.

The bindings inventory split (archived)
keeps all **86 ordinary tasks**; the split itself changes no task deadline.
The clean Python task at
`f0227c7c` passes in **2,275.22 s**, compared with **1,300.78 s** in the earlier
qualification record. That older complete bindings inventory totals 265.07
minutes. These observations justify two independent jobs with finite 360-minute
caps, the [hosted job maximum](https://docs.github.com/en/actions/reference/limits);
they do not measure the current complete lane or predict hosted duration.

`bindings-1` owns Python, Node, Rust, Ruby and the shared/cross-language proofs;
`bindings-2` owns C/C++, Java, .NET and Erlang/Elixir. Both build independently
and are required by the existing aggregate gate. `just ci::bindings` still runs
the entire bindings inventory. Executed runner tests verify exact full/partial
selection, complete metadata, failure propagation, interrupted checkpoints,
missing-lane rejection and one cache writer. The verification catalog passes
with all task owners accounted for. Complete clean qualification requires all
six ordinary lanes at the same final revision.

The SDK queue observer report (archived)
retains clean Ruby and Erlang queue failures at committed `d7298d22`, under the
then-current definition. Their tasks stop after **734.40 s** and **730.35 s** when
the shared per-drain **600-second** observer expires. Separate instrumented
schedules then verify all **46 exact terminal outcomes**, FIFO intervals and
removed work records in **415 turns** each. Ruby's drains take **529.599 s** and
**61.202 s**; Erlang's take **723.611 s** and **83.623 s**, with continued progress
recorded across the old deadline. Both diagnostics use a 900-second observer and
stop before later Station/SDK checks; neither qualifies a complete SDK task.

The shared fixture now uses a finite **1,200-second** queue observer, with
headroom above the measured Erlang drain, and emits bounded progress/timing
records. This is a test observation budget, not a runtime latency contract.
Every turn still checks queue metadata; the **4,096-turn** ceiling, four writes
per callback, native/query deadlines and all outcome/FIFO/recovery assertions
remain unchanged. Product code and the shared contract definition are unchanged.
Full clean qualification at the new committed source remains required; the
original failed attempts and diagnostic limits remain explicit.

The [complete SQL wire preflight](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/authorization-sql-wire-complete-2026-10-15.json)
passes at committed `3d07caaf` with the same definition. The main suite takes
**6,063.8 s** and the separate fresh-fixture `psql`/MySQL CLI workflow takes
**297.559 s**. The original 40 KiB write completes after **3,396.781 s** with one
SQL attempt, exactly one applied row and all ten cells verified in both protocols;
the SQL wait has already ended. Selected-role revocation, prepared-write denial,
credential/TLS rotation, schema/name-reuse invalidation, capacity and joined drain
also pass. The report retains the exact source, observations and complete log
hash. It replaces the failed preflight, while the final committed-source growth
lane must independently run the entire task.

The ingress pipeline proof (archived)
passes the gateway unit suite and complete native gateway schedule in **99.730 s**
on modified `41e2db79`. The preceding clean wire attempt reaches its SQL deadline
with the large operation still `uploading`, no Table input and no terminal
outcome. It is intentionally stopped after preserving observations through
**1,754.099 s**. This is incomplete qualification. An uploading phase alone does
not establish whether accepted parts or a seal can still finish; the earlier
preflight's active write is a different observed state.

Immutable ingress parts now advance after a valid native receipt. The ledger
consumes the ordered durable mailbox, and the seal still waits for processing
and complete publication validation. Unit checks retain exact identity after
transport loss or an invalid receipt and preserve seal rejection. The disk-backed
proof withholds the first part's processing until the second part is admitted:
inputs **653/654**. It loses the first part's receipt and requires an identical
retry, then verifies all 33 operations, three fenced replacements and exact write
counts. Only one uncertain ingress request remains resident. Existing deadlines,
part sizes, turn bounds and stored/wire definitions are unchanged. This focused
proof does not by itself qualify the complete wire task.

The subsequent [complete pipeline wire report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/authorization-sql-wire-pipeline-2026-10-15.json)
passes the entire clean-source SQL wire task at committed `d7298d22` in
**6,353.31 s**, with definition `67f02f8b…2a15e`. The main schedule takes
**5,954.455 s** and the separate fresh `psql`/MySQL CLI fixture takes
**264.773 s**. The original 40 KiB operation becomes active after full upload
and sealing at **271.838 s**, completes at **3,296.390 s**, and verifies exactly
one applied row and all ten cells through both protocols, with one SQL attempt.
Real client libraries, role/session/login revocation, prepared-write denial,
credential/TLS rotation, schema/name-reuse invalidation, capacity and joined
shutdown also pass. The report retains complete task identity and a transcript
hash; repeated observing checkpoints are reduced to their first and last values.
These local concurrent timings are not latency guarantees. The containing growth
lane and other ordinary lanes remain separately qualified; this is one complete
task, not a complete-lane claim.

The [C/C++ native lifetime report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/authorization-c-native-lifetime-2026-10-15.json)
records a clean installed C client **SIGSEGV** during asynchronous close at
`d9ead5cd`, followed by ordinary-close reproductions. A captured C++ crash has
an unmapped instruction pointer after `libtransit_client.so` was unloaded while
the controller is joining its SDK worker. The pinned I/O pool drains work before
its detached threads finish returning through native code; the C/C++ loader now
retains up to sixteen code images, matching the existing Rust/.NET policy.
Native handles and I/O resources retain their normal close lifecycle.

The new lifetime fixture fails deterministically against the old installed SDK
when `RTLD_NOLOAD` observes no image after close. Against the corrected SDK,
**ten repetitions** of both complete real-authority raw-client schedules pass
in **75.928 s**, along with ten lifetime cases covering 64 closes, exact image
reuse, bounded incompatible overrides and changed-file rejection. The C/C++
artifact build also passes. These focused checks use modified source; the full
Station SDK task and all final ordinary clean lanes remain required. Wire,
stored and ABI definitions and task deadlines are unchanged.

The native gateway recovery report (archived)
passes the complete ledger/coordinator proof in **101.228 s** after migrating
its manually driven Table host to the existing signed object-registration
handshake. The clean attempt had stopped at `CatalogRegistrationRequired`;
production hosts already handle that handshake. A subsequent stale assertion
expected retransmission where the coordinator now recovers the exact receipt.

The corrected proof verifies all 33 operations, three fenced replacements,
exact write counts, history, cancellation and both SQL dialects. Lost control
and detached-wait receipts require identical signed resubmissions. The lost
Table receipt is recovered after node/store replacement by the original caller
without redispatch; an authorized destination reader also verifies the same
original request and receipt. Two observer-development attempts incorrectly
excluded that permitted inspector; their failures remain recorded. No runtime
behavior, task deadline or mutation/value bound changes. Complete clean lanes
at the final committed revision remain required.

The first clean core attempt found two simulation observers still reading the
removed resource-grant record. They now project effective permissions from the
current role graph; the independent model retains disabled-role denial.
The corrected drivers pass **40 traces / 1,687 transitions** and the saved
resource-fault smoke schedule (**6 traces / 112 events**).

The clean Board API attempt also exposed a zero-revision assumption in its
effect fixture. The test now captures the native authorization revision before
dispatch and requires the original dispatch, observation and closure revisions
to survive later policy changes. The focused real Board proof passes with the
clean final-definition binaries, including private access, revocation, outages
and bounded load; its maximum observed control latency is **0.103 s**.

The disk storage proof passes all nine binaries through write, SIGKILL/recovery,
checkpoint and trimmed recovery after migrating its remaining assumptions:
resource collection first retires authorization, still blocks PID collection,
and only then removes metadata; effect dispatch/closure retain the actual grant
revision across disk replacement. No production collection gate or storage
budget changes. The focused Board query proof also passes exact saved preparation
and submission recovery, typed results and current grant/cut enforcement.

The [Station recovery report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/authorization-station-recovery-2026-10-15.json)
records a focused pass using final-definition ReleaseSafe binaries from the
clean growth checkout. On one CPU, the one-page-cache recovery takes **85.483 s**,
exceeding the previous 60-second whole-phase observation budget. Recovery and
resume now allow 240 seconds; the native 10-second request deadline, one-page
cache, original work identities and all assertions remain unchanged. Exact lost
reply recovery, fencing, retained continuation and two disk restarts pass.
This focused result does not complete the clean growth lane.

The [cold catalog report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/authorization-catalog-cold-2026-10-15.json)
records the full catalog proof passing in **661.754 s**, including the 28-type
lifecycle, native authorization, retained queries, lost receipts and node/store
restart. The earlier clean invocation exhausted its unconfigured hot-only
store's 64 MiB capacity during that lifecycle. `catalog` and `typed-tables` now
select the existing disk cold-store fixture by default: eight native cache pages,
an 8 MiB hot limit and an 8 MiB cold cache. No resident limit increases, retention
changes or history discard are used. This focused result does not qualify the
remaining clean growth tasks.

The Table restart-drain report (archived)
records a complete focused lifecycle pass in **647.760 s** after a clean run
exposed a fixture restart race. A stopped worker can leave a native notification
wait in flight through the HTTP proxy. The fixture now pauses new forwarding
and waits at most 20 seconds for existing requests before killing the authority;
upstream failures still fail the proof. Final cleanup uses the same barrier
before asserting the failure collector is empty. The run observes five barriers
and drains one active request, preserving all 28 logical-type restart checks,
exact lost receipts, and the four-write/256-byte limits. Its original invocation
exit status was not retained; the complete proof output and error-free process
exit were observed separately. This focused result does not replace the required
committed-source catalog, Table and installed SDK tasks.

The [interactive Table authorization report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/authorization-interactive-tables-2026-10-15.json)
passes the combined Table/query/console proof in **168.618 s** with eight resident
pages. Authorized retained readers preserve old rows across an interleaved write;
page reads carry the newly validated current metadata observation. Revoking native
SELECT after computation but before final validation withholds all output while
raw-resource access remains. Ordinary and `LIMIT 0` reads deny revoked SELECT and
work again after restoration. Console lost replies, identity rejection, SIGINT,
policy-raced input rejection and original cancellation also pass. The report
retains four failed development attempts and their causes; it does not replace
the complete committed-source growth lane.

The [interactive authorization cost report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/authorization-interactive-cost-2026-10-15.json)
passes the full Table, KV and Document console proof after preserving batch
prefetch through authority decoration and coalescing duplicate checks within
one bounded read. Every acquisition finishes with a fresh native check; final
post-computation disclosure remains separate. The repeated 41-row Table scan
uses **188 native requests**, including **81 authorization checks**, compared
with 419 before these corrections and the earlier pre-authorization ceiling of 75. The new fixture-specific ceilings are explicit; they do not claim the old
cost profile is preserved. KV and Document retain their prior request bounds.

The report records time to first output, total time, sampled client/node RSS,
exact binary hashes and all three failed request-budget attempts. Timings were
observed during concurrent qualification, not an isolated benchmark. The repeated
combined Table proof passes in **162.405 s**, including SELECT revocation after
computation, denied empty results, restored access, concurrent writes and exact
recovery. No result or permission cache bypasses those checks. These focused
passes do not replace the complete committed-source clean lanes.

The [installed relational caller report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/authorization-relational-sdks-2026-10-15.json)
passes the native host and installed Python sync/async and Node callers after
native SELECT revocation. SDKs preserve `AccessDenied` as the native code and
`CatalogDenied` as the diagnostic cause, with owned native-cause evidence.
Both same-resource and cross-resource layouts, duplicate pages, lost handles and
ordered overflow retain their existing assertions. The first clean bindings
attempt failed on the superseded SDK error-code expectation; this focused pass
does not complete that lane.

On 2026-10-14, `nix develop --command bash -euc 'cd
packages/zig/transit-core; zig build test --summary all'` passes **80/80 tests**
on the authorization implementation branch. The new
[evaluator fixtures](../../../packages/zig/transit-core/src/authorization_test.zig)
compare all 64 directed grant graphs over three roles with an independent least
fixed-point oracle, and all eight ordered three-role membership graphs with an
independent transitive closure. Separate cases cover owner self-revocation,
independent grant paths, unsupported delegation cycles, PUBLIC, disabled roles,
retired objects, pagination, malformed records and explicit work/vertex/depth
budget failures. Disabled intermediate roles cannot conceal membership cycles.

This evidence covers the pure injected-store evaluator. It does not establish
durable administration, adapter enforcement or restricted Table isolation. Those
integration gates remain open in [Authorization](../../handbook/reference/security.md).

The subsequent paged-store and administrative-candidate run passes **92/92 core
tests** using the same command. It adds reopen and page-boundary checks, private
staging failure, role rename/retirement, RESTRICT/CASCADE with independent paths,
ADMIN/INHERIT/SET revocation, owner transfer, paged default templates and
credential-epoch checks. Each staged step reopens its immutable root in the
fixtures. These use the in-memory injected page store; they are not disk restart,
native signed administration or service-isolation evidence.

The native integration run passes **99/99 core tests** and **39/39 protocol
tests**. It covers signed revision-checked policy publication, unique identities
reserved across competing candidates, exact retries after lost acknowledgement,
current scoped process rights, credential disablement through control reserve,
revision/scope-bound cursors and a revoke racing the final read check. Retained
revoked records do not consume the active decision budget.

`just test::authorization` runs the actual node and signing CLI against
disk-backed Ursula with 16 resident pages. On 2026-10-14 it passes in **6.809 s**
on the dirty implementation branch based on `be68ba06`, with four node/store
SIGKILL/restart cycles. It verifies a lost begin reply, unpublished candidates,
revocation publication, continued denial after restart, paginated inspection,
stale/wrong-scope cursor refusal, competing identity reservations, abandonment
and incompatible-definition rejection. The local report is
`.cache/verification/authorization-native.json`; node SHA-256 is
`2d7220e08a7c52935936120d7def1ecb741f5ad51b07f0004b25c48ce9c347b9`.
This proves generic native policy recovery and denial of raw resource reads;
it does **not** prove Table mediation, SQL adapters or the two-Tables isolation
gate. The suite runs this proof in the core lane.

The authenticated-domain run passes **102/102 core tests**, **40/40 protocol
tests** and **20/20 client tests**; the repository Zig unit task also passes.
It adds original-subject proofs, selected-role loss, credential epochs, native
publication guards, immutable domain bindings and interrupted registration.
The extended disk proof passes in **8.274 s** on dirty `fe806633`, including
rejection of forged subjects and a revocation between admission and guarded
publication. The rejected turn does not consume its input; granting access again
permits that original operation. The node SHA-256 is
`583dd1abd327e29759622765894f7068a1978891373856217f5fa178b8a4e878`.
These are generic opaque-object checks, not Table-service isolation evidence.

The administration run passes the repository unit task and **21/21 client
tests** under definition
`ac0e81dfaadf725c78718db69d4f29fddf460007918b8e8ea12d518179c0b67d`.
Its native unit cases add read-only scratch previews, stable grant reconciliation,
partial default revocation, independent grantors, SET-based ownership eligibility
and receipt recovery after key rotation. The focused core run before adding the
receipt case passes **108/108 tests**; the subsequent repository task includes
that additional case. The SQL parser's **324-test** Fuze run covers admitted
forms, explicit unsupported syntax and allocator failures; it does not establish
SQL execution or gateway support.

The [administration disk report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/authorization-administration-2026-10-14.json)
records a passing **9.340 s** run on dirty `b57a5a69`, with five node/store restart
cycles and 16 resident Ursula pages. In addition to the earlier native checks,
it verifies preview without publication, repeated grants retaining their edge ID,
exact action inspection, and a deliberately unread self-rotation publication
reply. The old key cannot resubmit; the new key recovers that exact receipt before
and after disk restart. A changed body reports `ConflictingRetry`. The initial
run failed an assertion expecting HTTP 409 for that existing HTTP 422 diagnostic;
the corrected rerun passes. This evidence does not close schema administration,
remaining query transports, SQL adapters or installed workflow qualification.

## Experimental int64 batch qualification

The first [Vectorized queries](../../handbook/reference/queries.md), before the integrated
qualification above, used an internal Table/file selector. Production callers at
that revision retained their existing executor.
Runtime **`244c83f6`** passes full `just check`, the **22-task clean core lane**,
190 real file CLI cases and the extended signed native Table proof. The
[qualification record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/vector-intake-2026-10-12.json) identifies
exact revisions and task coverage; earlier type/source/SQL/Arrow proofs retain
their own revision. The later benchmark artifact-name change passes the complete
scalar/batch measurement driver as a reproducibility smoke check.

The [measurement record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/fuze_benchmarks/results/2026-10-12-vector/README.md)
retains independent expected answers, 80 operator/pipeline samples, 324 file
samples, all 115 precommitted experimental checks and eight unchanged six-scalar
control ceilings. It includes failed attempts. The 4096-row owned-row CPU
pipeline measures a 0.253 candidate/scalar median ratio; file COUNT remains
approximately unchanged. Tiny-query setup is slower but within the precommitted
additive allowance. These measurements are not universal or tail-latency claims.

Unit fixtures cover five states, conflict ownership, immutable plan copies,
comparison extremes/constants, payload exhaustion, allocation failure,
rebatching, competing first failures and file LIMIT/EOF rules. Buffered file
rows recheck access and cancellation. The [native proof](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/fuze_benchmarks/results/2026-10-12-vector/native-tables.json)
compares projection/count/empty/LIMIT output independently and revokes access
after two disclosed rows leave a private batch remainder. Existing lost-receipt,
node/store restart, catalog/CLI/bridge and captured relational schedules pass in
that same native task. The selected relational test suite remains a regression
check; relational execution does not yet use these batches.

The file CLI proof initially loses pipe bytes in its Python harness: buffered
`readline()` reads ahead while `communicate()` consumes the underlying file
descriptor. An unbuffered prefix read preserves the original 10001-record
assertion; all 190 cases then pass, including immutable capture, cancellation,
quotas and 192 MiB input under a 96 MiB address-space limit. No production file
capture rule or test deadline changes. Diagnostic inventory drift is reviewed
and regenerated; semantic mappings remain checked independently.

This evidence does not qualify SIMD, parallel workers, wider batch types,
compound Boolean/SUM kernels, Unified/resumable/relational integration, new
installed-language/browser profiles or the full 79-task ordinary clean suite.
Those requirements were not covered by the first delivery. The integrated
qualification above records their completion and the measured default selection.

## Ongoing maintenance and failed successors

The [expanded native cold-store schedule](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/relational-maintenance-faults-2026-10-12.json) passes **26 complete
revisions**: the initial result, 8 changing successors
and 17 no-op successors. Every published basis agrees
with the independent finite interpreter; applying each complete predecessor delta
reconstructs the same relation, and exact retries preserve identities and bytes.
It takes **1188.854 seconds** and **1739 turn responses**;
the last complete query state retains **183,707 logical
bytes**. The enclosing Table/captured/logical-type regression also passes in
**1536.136 seconds**. These measurements retain native four-write and
256-byte-value limits.

Three updates arrive while maintenance advances in ten-turn quanta. They leave
at most **9 source-head revisions** pending;
all are consumed, including no-op progress, with **zero final backlog**. Observed
publication lags are **124.517, 242.755, 414.773
seconds**. Catch-up after the final accepted update takes
**415.235 seconds**. Retained logical state
grows from **104,216** to
**169,451 bytes**. Input mutation timings, revision
identities and turn counts are in the integrated record. The run overlaps other
qualification; it is a bounded arrival/drain experiment, not steady-state capacity
or an isolated mutation benchmark. Full recomputation per basis explains the
work model; these timings do not isolate every source of elapsed cost.

ALTER publishes 2 valid no-op heads, then
`TableSchemaChanged` closes the successor while retaining the immediately prior
complete result. Explicit retirement and readmission against the new schema
succeed. DROP closes the new query with `TableRetired`; recreating the same SQL
name under a new object cannot resume or rebind the failed query. Native overflow
and fresh-owner/lost-receipt recovery are covered separately by the named-query
schedule. The reference-store history-gap test restores missing bytes and proves
that the failed identity still cannot silently resume; explicit new admission is
required. That corruption test is not presented as a native storage experiment.

Earlier attempts remain in the record: an obsolete assertion ignored DDL's
no-op predecessors; a redundant attempt was interrupted; a corrected maintained
schedule passed its new assertions but the enclosing older snapshot test then
refused with `DeadlineUncertain` after history growth. The final fixture executes
the original leased-snapshot checks before growing maintenance history, preserving
their existing deadline and assertions. No failed enclosing run counts as passed.

## Schema-on-demand final qualification

The campaign started 2026-10-04 and qualified committed source
`9b8b0e9359c408a5a330e61fbd68788895c9f1ef`. All **75 ordinary CI tasks** pass
in five complete, uninterrupted `just ci-clean --lane <lane> --work-root /var/tmp`
runs: core 22, growth 26, experience 7, launchers 2 and bindings 18. Each lane
uses an isolated clean checkout, locked frontend dependencies and pinned Nix
tools. The source stays unchanged throughout the campaign. The
retained evidence (archived)
embeds every task result and lane completion record, exact commands, revision,
toolchain identity and local log hashes. Its audit matches the ordered results
against the ordinary inventory with no gaps, duplicates or failed tasks.

A separate clean checkout at the same revision runs pinned
`just test::unified-query` in ReleaseSafe, with an owned `TMPDIR` on ext4.
All three sources preserve signed seed bytes and the original committed receipt,
retry frozen upload, restart source/requester/node/disk store after segment
staging, return exact complete results, reject currently revoked prefixes and
release source pins. Resident authority stays within eight pages for KV/Table
and 64 for Document; the hot store remains 8 MiB. The focused run uses native
and port callers; installed SDK coverage belongs to the independently completed
bindings lane.

| Source   | Rows | Segments | IPC bytes | Proof seconds |
| -------- | ---: | -------: | --------: | ------------: |
| KV       |   41 |        6 |     13584 |         39.28 |
| Table    |   41 |        6 |     13584 |         40.66 |
| Document |   12 |        2 |      9880 |        393.55 |

Growth includes the 190-case real file-query proof, logical types/sources/Arrow
and neutral codecs, Table read/write recovery, full HTTP/gRPC worker fault
schedules and both real connector examples. Bindings includes installed
Python/TypeScript logical owners, all ten language caller/Station suites,
cross-language interoperability, model/SQL proofs and connector preparation
recovery. The earlier saved-marker, staged-mutation and seed-retry corrections
remain covered without changing their runtime or resident bounds.

Station launcher recovery passes before cleanup, with replacement in 30.363 s
and resumed query completion in 9.666 s under separate 60-second allowances.
Growing query delivery takes 46.479 s under its existing 600-second allowance;
other phases retain 180 seconds. These observations do not restore former
allowances or establish new latency guarantees. No source correction, timeout
increase, storage-threshold change or assertion relaxation was needed in this
campaign. The original intermittent gRPC failure remains unclassified; this
complete passing lane does not establish its historical cause. Earlier failed,
interrupted and disk-pressure runs below retain their actual outcomes.

This closes [issue #53](https://github.com/spoke-sh/transit/issues/53)'s ordinary and
physical-disk qualification gates for the delivered profile. The historical
[file comparison and native controls](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/fuze_benchmarks/results/2026-09-30/README.md)
retain their measured revisions, raw samples, withdrawn experiments and frozen
budgets; this campaign adds no file benchmark or DuckDB-parity claim. Local file
captures remain ephemeral, and native Table/Flight and other language logical
admission retain the [published surface limits](../../handbook/reference/sql/types.md#surface-capability-matrix).
Browser and external-placement tiers, hosted execution/cost and broader mutation
latency work in [issue #55](https://github.com/spoke-sh/transit/issues/55) are outside
this closeout. Later closeout commits change only evidence and roadmap prose;
this runtime qualification remains tied to the revision above.

Full pinned `just check` also passes for the closeout changes, including 77 Board
tests and the documentation build. Its first attempt fails when the default
`/tmp` tmpfs runs out of space while the CLI diagnostic fixture copies its binary.
The unchanged rerun uses the campaign's ext4 `TMPDIR` and passes. Both logs and
exit statuses are retained in the evidence record; no source fix or assertion
change is needed. This post-campaign environment failure does not replace any
of the five complete clean lanes.

## Semantic diagnostic closeout

Recorded 2026-10-03. The reviewed diagnostic implementation is qualified by full
pinned `just check`, the focused proofs recorded below and **all 82 tasks** in
the six-lane CI inventory across isolated clean checkouts. The implementation
basis is `c79b9cf1b2b913136eea094b838f3059592530d6`; the later production change is
reactive reconnect presentation at `192430f43008dee2f5fa9d0e7266185b79069f4c`.
Fixture corrections at `67a30e89`, `1786ce1d` and `16f30893` do not alter runtime
authority, stored/wire semantics or the current definition
`9d3f4b28d873a0f082bca76aca29ae36f7d4afe9b337484a161323819cd67db9`.

| Executed selection                                                              | Source revision |         Passed tasks |
| ------------------------------------------------------------------------------- | --------------- | -------------------: |
| Complete core, growth, experience and launcher lanes                            | `c79b9cf1`      | 57 (22 + 26 + 7 + 2) |
| Bindings check/native through .NET SDK                                          | `c79b9cf1`      |                   10 |
| BEAM SDK, ten-language interoperability, model, delivery and SQL rewrite proofs | `67a30e89`      |                    5 |
| SQL differential proof, SDK gRPC faults and connector preparation recovery      | `1786ce1d`      |                    3 |
| Board, query, HTTP and gRPC browser tasks                                       | `1786ce1d`      |                    4 |
| Reactive browser, views and lifecycle tasks                                     | `16f30893`      |                    3 |

The four complete lanes used `just ci-clean --lane <lane>`. Bindings and browser
qualification retained passed prefixes after failures, then executed the remaining
or affected tasks from the checked task inventory in new local clones of committed
HEAD, with no inherited workspace build outputs. Each clone installed locked
frontend dependencies and used the pinned bindings shell with its own persistent
`TMPDIR`. The final reactive selection includes every consumer suite affected by
the reconnect change. This is a consolidated task qualification, **not a passed
single `just ci-clean --complete` invocation or six uninterrupted lane passes**.

The evidence audit checks every recorded revision, exact task selection, result
count and exit status, then matches the union against all 82 inventory entries
without gaps or duplicates. Its index is
`.cache/ci/clean/16f3089364c7-diagnostics-qualification.json`; the referenced
metadata/results remain under `.cache/ci/clean/`. Incomplete runs keep
`completed: false`, including the failed formatter, SQL driver and lifecycle tasks.
Logs: `/var/tmp/transit-diagnostics-clean-{runtime,bindings,browser,reactive}.log`.

Full `just check` passes after the reconnect correction, including **568 real CLI
diagnostic cases**, **77 Board tests**, generated/native/frontend checks and the
documentation site. The semantic gates execute **2,868 independent projections
across 30 declared surfaces**, **197 public compiler cases covering 243 grammar
obligations**, and sixteen compiler-inferred boundaries plus eleven unknown-cause
projections. File qualification passes **190 real CLI cases**, including bounded
large-input execution. The SQL proof independently checks 174 SELECT ASTs, 142
plans/Arrow results and 37 parameter ASTs with 26 parameterized plans and twenty
exact rejections, alongside mutation, declaration and unified-source cases.

All ten installed SDKs pass their individual recovery/caller tasks and the ten
cross-language counter/query pairs. The separate twenty HTTP/gRPC SDK schedules
at `8ff184f1` include rejected-followup acceptance without a child exchange or send;
the clean SDK tasks also exercise those schedules. Clean connector preparation
checks preserve accepted-call failure evidence through lost receipts and restart.
The clean Board browser observes **0.098 seconds** maximum control latency against
the unchanged three-second bound. Final reactive tasks pass in **129.96, 294.78
and 65.56 seconds**; the lifecycle's native/browser portion takes **54.61 seconds**
excluding compilation. Current denial clears protected state; unavailable sources
retain their original diagnostic and exact previously disclosed basis.

Qualification exposed and corrected the following additional fixture issues.
Elixir's formatter rejected two diagnostic assertions; canonical parsed code was
unchanged after formatting. The SQL proof adapter still expected scalar parameter
indices after source-aware records were introduced; it now projects their indices
for predicates and both LIMIT positions. The first standalone reactive retry at
`192430f4` completed protocol/browser checks but failed to write its trace because
`.cache/verification` was absent; the fixture now creates its own output directory.
Those failed runs are not passes. A Nix cached-derivation launch failure was retried
with evaluation caching disabled, without toolchain or lockfile changes. A dirty
documentation edit also prevented one lane from launching and was set aside before
retry. Neither launch-only attempt executed qualification tasks.

The [coverage contract](../../../contracts/diagnostics/README.md) defines the limits:
eleven selected mapping boundaries are distinct from retained outcomes, grammar
branches and compiler-inferred error sets. Conservative inferred sets do not prove
reachability. Open OS/library/application callbacks are not exhaustively enumerable;
unknown causes preserve their original evidence and uncertainty. Parser branch
coverage does not establish every lexical byte, input combination or authority
schedule, and reference-only grammar does not become executable.

## Schema discovery diagnostic evidence — 2026-10-03

Discovery retains the first input-field/list-index witness, invalid name and
measured depth/node/name-byte excess. A failed observation records incomplete
discovery even when the parser read the whole row. Resolved schemas combined
with overrides use descriptor-member paths without invented row coordinates.
The count-overflow unit injects the maximum counter and verifies rejection before
mutation; it does not claim a physical scan of that many rows.

`just test::unit` and the **554-case CLI diagnostic matrix** pass, including
cross-file cumulative node exhaustion, exact name/depth excess, escaped nested
names, UTF-8 truncation, empty input and complete versus incomplete column-free
samples. `just test::file-query` passes **190 real CLI cases**, including a
192 MiB input under a 96 MiB address-space limit, independent result/codecs,
gzip, quotas, cancellation, cleanup and immutable capture. Full `just check`
passes native/generated checks, 554 CLI cases, 75 Board unit cases, 6 shared
diagnostic boundary cases, frontend checks and the handbook. Logs:
`/var/tmp/transit-inference-diagnostic-{focused,file,full}.log`.
This is not committed-HEAD clean qualification.

## Descriptor JSON member evidence — 2026-10-03

The descriptor reader records failures during recursive decoding, with member
paths, expected JSON shapes/integer ranges/enumeration values, original supplied
bytes and byte offsets for present members. Missing members have neither a
fabricated supplied value nor a byte offset. Scalar parsing uses the pinned
standard implementation. Differential native fixtures check its acceptance,
defaults and first-error precedence for recursive descriptors, numeric forms,
duplicate/escaped names, invalid tags and malformed shapes. Allocation-failure
checks release the entire parse and do not turn OOM into an input rejection.

`just test::unit` and full `just check` pass. The **545-case real CLI matrix**
checks paths, expected values, duplicate decoded members, schema disposal and
exact UTF-8 byte offsets. Full checks also pass generated/native validation,
75 Board unit cases, 6 shared diagnostic boundary tests, frontend checks and
the handbook. Logs: `/var/tmp/transit-descriptor-json-{focused,full}.log`.
Lexical preflight attribution and committed-HEAD clean qualification remain
outside this evidence.

## Recursive descriptor diagnostic evidence — 2026-10-03

`Types.validateDiagnostic` and `LogicalJson.decodeTypeContext` retain the first
recursive validation witness without borrowing schema memory. Unit cases cover
nested container edges, first-failure preservation, owned duplicate names,
invalid UTF-8/NUL/empty/oversized names, separate depth/node/name budgets and a
cyclic descriptor with explicit path truncation. `just test::fuze-types` passes
16 native tests and 46 independent scalar fixtures. The real CLI matrix passes
**536 cases**, including descriptor member paths, decimal parameters, duplicate
positions, union/array/map constraints, root type and measured budget excess.
Schema failures emit no result output. Logs:
`/var/tmp/transit-schema-witness-{check,focused}.log`.

Full `just check` passes, including native/generated checks, 536 CLI cases,
75 Board unit cases, 6 shared diagnostic boundary tests, frontend checks and
the handbook; log `/var/tmp/transit-schema-witness-full.log`. The initial CLI
assertion used an unbounded action-list shape and was corrected to inspect the
contract's bounded optional action slots. JSON member-decoding attribution and
committed-HEAD clean qualification remain outside this evidence.

## Connector reply diagnostic evidence — 2026-10-03

The `connector-outcome-diagnostic` definition adds scoped exchange identities,
owner-confirmed not-dispatched evidence and owned HTTP/gRPC outcome/rejection
detail in all ten SDKs. Protocol status is separate from completed capture;
gRPC UNKNOWN is not a missing remote outcome. Reply-absent capture causes and
rejection fields remain explicitly unrecorded. Binary service reply sizes stay
unchanged; the neutral result, shared diagnostic and public C layouts cut over
together with generated schemas, symbol names and signing fixtures.

`just test::unit` and `just bindings::native` pass. **427 independent native/port
cases** construct all HTTP 200–599 and gRPC 0–16 replies, both non-observed
settlements and all three input rejection variants. Assertions cover code,
status, full-width identity, completion evidence, absent facts and inspection
actions without a service endpoint or signing credential. Native integration
also passes exact host/disk recovery, scoped reads, HTTP/gRPC calls, query
recovery/current revocation and materialization.

All ten SDK package builds and strict Python typing pass. Full `just check`
passes, including **517 CLI cases**, **75 Board unit cases**, **6 shared diagnostic
boundary tests**, generated/native/frontend checks and the handbook. Logs:
`/var/tmp/transit-connector-outcome-{native,build2,mypy,check}.log`.
The first format invocation incorrectly followed an installed Rust helper path;
formatting the standalone test with `skip_children` corrected it. Installed
HTTP/gRPC worker schedules pass against artifacts built from `f1d65b4e`:
**20 installed schedules**, HTTP and gRPC in Python, TypeScript, Rust, Ruby, C,
C++, Java, .NET, Erlang and Elixir. Each schedule checks host recovery, full-width
identities, binary TLS, owned correlated outcomes/replay, revocation, joined
local disposal, authenticated durable disposal and rejected follow-up policy
without creating a child exchange or dispatching a request. Log:
`/var/tmp/transit-connector-outcome-sdk.log`. The focused reproducible entry is
`just bindings::connector-outcomes` in the bindings shell. This is not a
committed-HEAD clean qualification.

## HTTP chunk diagnostic evidence — 2026-10-03

The owned bounded chunk parser replaces the pinned standard-library parser for
chunked response bodies. Component tests cover hexadecimal boundaries, quoted
extensions, all framing truncation positions, invalid delimiters, body capacity,
line/trailer storage and bytes after the completed message. Independent
`just test::http-transport` passes **46 single-send requests** across plaintext
and TLS, including non-hexadecimal size, bare LF, invalid extension, size overflow,
line/trailer capacity, truncated body/trailers and forbidden trailer fields.
The real capture callback asserts absence of a completion record on each new
failure. Valid quoted extensions preserve the exact body digest and omissions.
TLS closure retains the original TLS cause where available. Log:
`/var/tmp/transit-http-chunk-peer.log`. Full `just check` passes, including native
and generated checks, 517 CLI cases, 75 Board unit cases, frontend validation
and the handbook; log `/var/tmp/transit-http-chunk-check.log`. This is not a
committed-HEAD clean qualification.

## Connector transport cause evidence — 2026-10-03

HTTP and gRPC unwrap only populated socket/TLS cause slots at the failing I/O
boundary. Certificate verification retains the failing path check; multiple
failed candidate paths still report `NoTrustedPath`. Capture callback failures
remain independent, and no new retry is introduced.

`just test::unit`, `just test::http-transport`, `just test::grpc-transport` and
`just test::tls-alpn` pass. HTTP covers **26 single-send requests**, missing and
truncated responses, invalid chunk delimiters and independent TLS 1.2/1.3 peers
with exact hostname, trust, CA, signing usage, EKU, name-constraint and path-length
errors. Rejected handshakes send no application bytes. The gRPC proof covers all
four shapes, **8 grpcio calls**, malformed/flow-control cases and an abrupt TLS
close whose original cause survives the HTTP/2 `ConnectionClosed` wrapper.
Full `just check` passes, including native/generated/frontend checks, **517 CLI
cases**, **75 Board unit cases** and the handbook build.

Logs: `/var/tmp/transit-transport-cause-{check,http-verified,grpc-final,alpn}.log`.
Initial fixtures exposed the HTTP/2 wrapper and stale generic certificate
assertions; corrected assertions and projections pass. A malformed hexadecimal
chunk fixture also exposed overly permissive chunk-size parsing in the pinned
standard library; strict chunk grammar remains separate work. These results do
not establish installed connector SDK adoption, complete semantic inventory or
committed-HEAD clean qualification.

## Native effect closure diagnostic evidence — 2026-10-03

The `effect-closure-witness` current-v1 cutover retains original authorization,
last-observation and closure provenance in native effect records. Pinned
`just test::unit` passes all phase/closure projections, strict evidence validation,
maximum 256-byte intent/result payloads within the unchanged 2048-byte catalog
record, lost acknowledgement, grant revocation/re-grant and restart. A recorded
unknown effect permits owner evidence without granting fresh retry or cancellation.

`just build::debug proofs` followed by
`python3 -B tests/storage.py zig-out/bin/transit-effects-proof` passes all four
disk-backed Ursula phases, with SIGKILL between phases: write **0.52 s**, recover
**0.26 s**, checkpoint **0.21 s**, trimmed recovery **0.11 s**. Original abandoned
versus observed closure survives checkpoint/trim/restart, exact retry and losing
commit races; late observations remain rejected after closure. This invocation
executes the effect proof, not all nine disk proof binaries.

`just transit-board::browser` passes the real embedded API and **5 Chromium tests**
(**21.6 s** browser run). The API checks original effect detail before/after
node/store restart, current inspection revocation, opaque payload handling and
no fresh effect action. The UI shows the original abandonment explanation;
maximum measured control latency is **0.092 s**. Strict TypeScript, **5 shared
boundary tests**, and **10 focused Board tests** also pass, including malformed,
cross-identity, wrong-policy and wrong-clock optional detail while retaining the
primary observation. Full `just check` passes with **517 CLI cases**, **75 Board
unit cases**, generated contracts/native/frontends and the handbook build.

Logs: `/var/tmp/transit-effect-witness-native.log`,
`/var/tmp/transit-effect-witness-board.log`,
`/var/tmp/transit-effect-browser-unit.log` and
`/var/tmp/transit-effect-witness-check.log`. Earlier iterations rejected a
nonexistent stage tag, an unquoted numeric definition hash, and the old blanket
ban on recorded uncertainty; the final owner-specific evidence rule and
non-root grant-change schedule pass. These checks do not establish connector
transport/capture failure witnesses, connector outcome adoption, complete
semantic inventory coverage or committed-HEAD clean qualification.

## Station lifetime diagnostics under forced color — 2026-10-02

The Station lifetime worker exits with `ProcessExpired` as expected, but Zig's
forced color inserts ANSI escapes inside its human `error:` prefix. The fixture's
plain-text assertion therefore fails when the build runner enables child colors.
The lifetime fixture sets `NO_COLOR=1` for its worker and includes the exit status
and captured output when an assertion fails. It still requires a failing exit
and the exact expected error, with unchanged expiry and recovery checks.

`nix develop --command env -u NO_COLOR CLICOLOR_FORCE=1 just test::station`
reproduces the original failure before the fix and passes afterward, including
permanent expiry and reclaimed state after authority restart. The ordinary
color-disabled Station run passes before the fix; full `just check` passes
afterward in `nix develop`.
Logs: `/tmp/transit-station-ci-color-before.log`,
`/tmp/transit-station-ci-color-after.log`,
`/tmp/transit-station-ci-reproduction.log` and `/tmp/transit-station-ci-check.log`.
The complete `just ci` inventory and committed-HEAD clean suite are not rerun.

## Inspection read throttling — 2026-10-01

After the complete clean browser lane passes at `88fc1d0d`, a ReleaseSafe
HTTP/browser comparison fails its original five-second records-heading assertion.
The [trace and controls](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/m37-inspection-throttle-2026-10-01.json)
show two records reads starting 97 ms and 90 ms after successful atlas reads,
inside Board's unchanged 100 ms read interval. Both receive HTTP 429. Retrying
only on the next five-second poll allows the same collision to recur.

Records and selected metadata now recover only explicit `429 RateLimited`
responses, with at most three retries 250 ms apart. They preserve resource and
continuation identity, clear displayed data before waiting, stop on hiding or
disposal, and do not retry denial, stale history or unclassified failures. Six
focused controls, strict types and frontend checks pass.

The real browser proof injects two rate-limit responses for each of records and
HTTP metadata without changing its assertion deadlines. The original UI fails
the intended heading assertion; the corrected UI passes. The complete corrected
HTTP/browser fixture then passes in **988.537 seconds** including compilation
(**879.10 seconds** inside the proof), retaining sixteen sends, eight applications,
two cancellation requests and persisted cold capture. The first failed comparison
and later injected workload do not qualify a speedup or a default build-profile
change. Combined-source clean and hosted completion remain separate gates.

## Exact caller rejection recovery — 2026-10-01

Clean core at `5c76d03e` passes 19 tasks, then the caller probe expects
`AccessDenied` but receives `AuthorityUnavailable` after a node page-stage read
failure. A transient transport outcome does not establish the required denial.
The [rejection record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/m37-caller-rejections-2026-10-01.json)
preserves that failure and a controlled reproduction: the proxy replaces one
actual denial with a classified 503, and the original probe fails.

The corrected probe makes at most three attempts with the identical signed
operation, retrying only `AuthorityUnavailable` and `AuthorityTimeout`. The
existing 20-second outer limit still applies. The real caller schedule passes
four injected rejection recoveries across two principals and two generations;
the proxy compares signed bytes on each retry. Exact denial/rejection, unchanged
state/revision, stale activation and lost/malformed accepted receipts remain
required. Acceptance, other errors and exhausted retries still fail. This does
not diagnose the underlying provider delay or qualify the unfinished core lane.

## Exchange example upload markers — 2026-10-01

Both runnable HTTP and RPC examples reproduce `ChangedCallConfiguration` on
their first publication: they compare a stored `SPU1` upload marker with the raw
request reference. The shared `PublicationUpload.marker` encoder now supplies
the expected domain, namespace and frozen-request digest. Its independent byte
vector checks the existing 48-byte layout; no stored format or definition changes.

The [example record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/m37-exchange-marker-2026-10-01.json)
retains both original failures and four passing local schedules: HTTP/RPC with
ordinary credentials and with fresh bootstrap keys. Each rejects a changed
reconciliation deadline under a fresh activation, resumes the original peer and
correlation, restarts disk Ursula/node and replays after credential removal.
Each observes exactly one external send. Station package tests pass, including
the independent marker bytes and existing interrupted-publication checks.
These runs do not qualify Compose/reference placement or the whole clean suite.

## Hosted discovery completion — 2026-10-01

Hosted [run 36801433218](https://github.com/spoke-sh/transit/actions/runs/36801433218)
passes all thirteen discovery stages at clean `1f76bf3b`, using pinned Zig
`0.17.0-dev.2267+48abf1a34`. The experiment record (archived)
preserves the downloaded reports, source/binary/oracle identities, commands,
trace hashes, job metadata and an SHA-256 manifest of the 492 artifact files.

| Executed profile               | Result                                                                               |
| ------------------------------ | ------------------------------------------------------------------------------------ |
| Finite model                   | 91,981 states; four removed guards detected and counterexamples replayed against Zig |
| Single-process properties      | 264 traces / 33,255 steps                                                            |
| Authority/delivery simulation  | 70 traces / 10,535 events, identical replay                                          |
| Resource simulation            | 402 traces / 7,804 events, identical replay; four seeds with sampled fault points    |
| Session/courier simulation     | 20 traces / 3,274 events, identical replay                                           |
| Component simulation           | 80 schedules across five implementation owners, identical replay                     |
| External supervisor            | Seed 19, sixteen completed rounds against disk Ursula; cleanup passed                |
| Codec fuzzing                  | Registered `--fuzz=10K` command completed successfully                               |
| Compiling production mutations | All nineteen mutants detected across five campaigns                                  |

The resource campaign records `exhaustive: false`; it does not repeat the earlier
exhaustive sweep. Authority/resource/scheduler reports retain trace digests and
generator configurations, but the successful concrete JSON inputs are not in this
artifact. Reproducing those inputs requires the recorded generator/source;
concrete failure traces remain supported. Component event records and external
histories are retained in the downloadable artifact.

Campaign execution takes 1,044.621 seconds, job wall time 1,483 seconds and
workflow creation-to-completion 1,490 seconds. The compressed artifact is 354,942
bytes and has the workflow's fourteen-day retention. These are one discovery
sample's measurements, not ordinary feedback or cache-budget qualification.
The later PR #45 head `164b808f` and merge `9fdf1d02` are different revisions;
their ordinary checks remain separately tracked by
[issue #26](https://github.com/spoke-sh/transit/issues/26).

The qualification handoff record (archived)
retains the first three completed clean lanes at `164b808f`: launchers (two tasks,
333.992 seconds), experience (seven tasks, 494.358 seconds) and core (22 tasks,
782.916 seconds), including setup. Growth is running and bindings is unrun at
this checkpoint; these 31 passes do not complete the 68-task ordinary gate.

Hosted [ordinary run 36803044000](https://github.com/spoke-sh/transit/actions/runs/36803044000)
uses synthetic merge `03ab0209`, whose source tree matches merged main `9fdf1d02`.
Launchers passes both tasks in 1,038.43 seconds and experience passes all seven
ordinary tasks in 1,011.62 seconds, excluding setup. The experience job then
fails its first separate browser task in 81.74 seconds: five Board tests do not
observe expected headings or committed-state text within their original
five-second assertion limits. Six later browser tasks are unrun. Other hosted
lanes are still running at this recording. The downloaded logs and timing
metadata establish the failure; the upload omits Playwright's error-context
files, and its cause remains unresolved. This is not a complete hosted pass.

## Publication clock-bound correction

The committed clean run at `5b267061` passed 27 ordinary tasks, then stopped at
`test::publication`: a fixed 3.1-second sleep observed `DeadlineUncertain` instead
of definite expiry. That run is incomplete; its remaining 37 tasks did not run.
The fixture now passes its configured maximum clock error to the public caller.
The caller opens a view beyond that bound and waits until the deadline plus the
same bound before requiring the exact `StateViewExpired` rejection. Unavailable
or uncertain authority is still a failure, not accepted expiry evidence.

## External fault supervisor and installed hosts

The [external harness](../../../tests/harness/fault-profiles.md) runs real
node/counter/courier binaries and disk Ursula, retaining requested/observed faults,
public request/reply histories, independent quiescent state checks and joined
cleanup. At dirty source based on `a59e0d9c`, four rounds passed in 7.219 seconds.
The expanded seed-19 run passed twelve rounds in 18.711 seconds, including output
pagination beyond the native eight-entry page. Both runs recorded cleanup success.
An earlier expanded run exposed a fixture omission of the fixed pagination position;
its incomplete report remains retained and is not passing evidence.

At dirty source based on `157469a4`, the installed SDK profile passed Python and
Node independent consumers. Build stages took 20.952 and 2.018 seconds; the Python
and Node fault schedules took 3.120 and 4.023 seconds. They checked byte-identical
uncertainty, seedless host recovery, cancellation/join/disposal and current denial,
with exactly two accepted inputs. Per-host histories and exact wheel/tarball/native
hashes are retained. This covers those installed Linux hosts, not all SDKs.

The local application fault scenario initially stopped on a transient
`AuthorityUnavailable` during an ordinary public operation. Its driver now uses
the same bounded, byte-preserving recovery-file retry as the owning application
proof; intentionally faulted calls still return immediately for explicit checks.
The rerun passed dropped spawn, worker rotation, migration send/turn and activation
send replies in 21.551 seconds, including current revocation and management bounds.
The separate provider-upgrade stage also passed; the consolidated record below
binds both stages to their executed source revision.

`just check` and the selected application, query and browser/reactive profiles
passed during development. Complete committed-HEAD clean qualification and hosted
cost remain separate gates in the consolidated record. SIGKILL is not host power loss; local durations
do not establish hosted feedback budgets or a runtime performance target.

## Native v1 cutover checkpoint — 2026-09-30

This checkpoint replaces the bounded native authority with the paged v1
implementation and moves native clients, Station, controllers, Board, Flight,
installation and language boundaries onto it. It is an implementation checkpoint;
full cutover qualification remains in progress under
[Hard cutovers](../../handbook/reference/versioning.md). Earlier milestone records below
are historical executions and do not qualify the replacement automatically.

Executed against the cutover workspace with the pinned Linux x86_64 Nix/Zig
toolchain:

| Check                                                                            | Observed result                                                                                                                                                                                       |
| -------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `just check`                                                                     | Passed pinned tooling checks, generated contracts, native units/fixtures, CLI diagnostics, documentation links, frontend lint/types/unit tests and the production documentation build                 |
| Native unit/independent fixture suite                                            | Passed, including current-definition rejection and owner-lifetime read/required-dependency gates                                                                                                      |
| `zig build test-storage`                                                         | Passed all four disk/restart phases of the nine storage, kernel, effects, lifetime, outbox, runtime, deletion, state and readiness executables                                                        |
| `zig build test-service`                                                         | Passed actual signed HTTP counter/state recovery, bootstrap/fencing, background expiry/checkpointing, blocked storage deadlines, real effect uncertainty and payload deletion                         |
| `zig build test-station`                                                         | Passed two-resource application recovery, registry routing, timed waits, supervision, paged child discovery and lifetime cleanup                                                                      |
| Native state HTTP proof                                                          | Passed resource grants, captured views, paging/cuts, exact retry, counter worker and disk recovery                                                                                                    |
| `zig build test-flight -Dflight-faults=true` in the Flight shell                 | Passed independent Arrow clients, bounded concurrent/control behavior, ticket/current-rights checks and worker/gateway/node/store recovery                                                            |
| `just bindings::native` and `just bindings::node-sdk-test` in the bindings shell | Passed native/port ownership and installed Node client/Station/query/HTTP/gRPC scenarios                                                                                                              |
| `zig build test-public-query`                                                    | Passed actual shell/hosts, 41 exact int64/null rows, frozen retry, fencing/recovery, busy admission, schema rejection, cancellation and terminal resource refusal                                     |
| `just bindings::python-test` in the bindings shell                               | Passed clean installed client/Station packages, durable continuation, query pages, HTTP and gRPC scenarios                                                                                            |
| `zig build test-transit-board`                                                   | Passed embedded assets, current inspection/resource grants, framework views, history gaps, outage handling and bounded-load control progress                                                          |
| `zig build test-board-query`                                                     | Passed separate query identity, current typed result schema, exact retry, malformed admission, incomplete-result refusal, cancellation and current grants/cuts                                        |
| `zig build test-observability`                                                   | Passed correlated spans, exact receipt retries, revoked reads, secret exclusion and progress with a blocked diagnostic pipe                                                                           |
| `zig build test-inspection`                                                      | Passed bounded scoped discovery, signed query rejection, old-route refusal, changed cuts, revocation and disk recovery                                                                                |
| `zig build test-server -Dserver-faults=true`                                     | Passed local lifecycle, exact bootstrap recovery, definition mismatch without record mutation, private gateway/Host checks, process/storage recovery, executable drift and authority rollback refusal |
| `just examples::run counter`                                                     | Passed the actual counter binary over independently granted resource state                                                                                                                            |

Limits at this checkpoint: the remaining installed-language matrix stopped at
Rust formatting;
formatting is corrected, but that matrix has not been rerun. Recent owner-lifetime
changes need the relevant final integration reruns. Public query recovery exposed
an unclassified terminal resource rejection; the reader now maps it to
`ResourceUnavailable`, and the full public-query scenario passed after the fix.
The broader unified shell recovery schedule exposed a stale current observation
while restoring a saved bundle; preparation now restarts only conflicted reads,
and this schedule needs rerunning. Local-server fixtures now include the required
matched Board artifact even for headless execution, expect the current application
profile and keep test configuration out of the server environment namespace;
the full lifecycle and extended failure schedules passed. Browser/placement, remaining
source/lifecycle/installation proofs, all-language interoperation, final
documentation/legacy inventory and committed-HEAD `just ci-clean` are not yet
claimed passed. No deployment or history conversion is authorized by this
checkpoint.

## M19 qualification

The initial HTTP serving profile is qualified on Linux x86_64 with the pinned
Zig/Nix toolchain. Application service callers use explicit native signing keys;
Board keeps private shared viewer admission and its separate query identity.
The [compatibility matrix](../../../packages/zig/transit-serving/docs/compatibility.md)
separates consumers, placements and unsupported protocols.

| Proof                                                                        | Executed evidence and measured cost                                                                                                                                                                                                                                                                                                   |
| ---------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `just test::serving-http` and standalone HTTP tests                          | Real socket framing/chunking, duplicate/ambiguous headers, slow uploads, two blocked 8 MiB response writes, 413/503, reserved health, header/request deadlines and joined parent shutdown. Injected scheduling failure joins the already-started timer                                                                                |
| Board unit/service proof                                                     | Existing inspection flooding, revocation, trimming, storage outage and diagnostics pass; four stalled uploads exhaust data capacity while reserved health remains responsive (0.007s maximum control latency in that run)                                                                                                             |
| `just test::unified-ingress table`                                           | Two actual Board instances, shell, generated client and Chromium; competing principal sequences, exact retries, durable active-upload quota, current prefix denial, nested Arrow/JSON pages and worker/node/store recovery. Final run: 290.33s; 331 cold objects / 31,238,036 bytes                                                   |
| `just test::serving-capacity`                                                | Real nginx 1.30.5 TLS, two gateways, per-caller fairness, eight stalled authorized reads, excess caller 429/data 503 and health 0.003s. Lost native admission, worker commits, destination delivery and reply-delivery receipts recover exact bytes. Accepted mutation exceeds the gateway deadline, then recovers. Final run: 15.74s |
| `just test::serving-lifetimes`                                               | Explicit cancel, authenticated timeout, duplicate observation, late replies after restart, finite process/wait bounds and hard resource expiry without observer delivery. Final run: 30.05s including real-clock waits                                                                                                                |
| `just test::serving-growth`                                                  | 128 additional retained operations, old point reads and exact original results with only 8 resident authority pages. Final run with explicit native ceiling/reserve: 501.27s                                                                                                                                                          |
| `just examples::serving-compose`                                             | Two TLS gateways, immutable results, current denial, physical worker/gateway/node/disk recovery and fresh ownership. Final cached-image run: 16.73s; 17 cold objects / 880,092 bytes                                                                                                                                                  |
| `just examples::serving-reference`                                           | Operator-attributed fresh Substrate worker keys and exact generations; private gateway Secrets, real egress-denial probes, two TLS gateways and physical recovery. Final cached-image run: 89.49s; 14 cold objects / 890,245 bytes                                                                                                    |
| `just launchers::compose::test` / `just launchers::reference::test-launcher` | Board and persistent launcher regressions pass in separately owned installations: isolated updates, same-PID replacement, queued outbox/reply evidence, authority/store restart, stop/start and missing-store refusal                                                                                                                 |
| `just test::growing-quota`                                                   | Explicit quota exhaustion retains pending Station work/backlog, uses the control reserve and recovers from disk                                                                                                                                                                                                                       |

Native timings exclude compilation. Placement timings include image preparation,
deployment and the scenario, excluding final cleanup; first-use downloads/builds
can cost more (the first Compose image run took 111.40s). These are finite schedules,
not throughput/latency promises. New integration tasks remain focused or external;
expanded hosted CI costs are deferred under M10. No CI lane expansion is inferred
from these local runs. `just check` and standalone Station/serving checks pass.

The TLS peers verify trust/hostname and reject foreign Host/Origin. The actual
private nginx template bounds framing/body/write/upstream work, disables proxy
retry, buffering/spooling and access logging. Termination is on the operator host;
physical backends use an isolated bridge or authenticated Kubernetes port-forward.
The reference gateway denies storage/cold-store/public-network/Kubernetes/Substrate
egress before startup and carries no service-account token. Owned namespace UID
checks protect cleanup; the default installation is not adopted or modified.

The independent Python/OpenSSL callers pin binary layouts and scoped signatures.
The native schedule rejects forged/cross-principal reads and forwarding headers,
deduplicates operation IDs across new native sequences, and preserves the original
target after publication retirement. Malformed native frames, spoofed replies and
premature timers become ordered dispositions without poisoning the service queue.
Gateway, worker, node and store loss leave the same operation/result recoverable.
Current service-policy and native-grant revocation deny disclosure.

Capacity observations are scoped. The two delayed-read gateways use 47,792,128 bytes
RSS against a declared 256 MiB ceiling and private 2 MiB request allocators. During
two concurrent Board result reads, sampled aggregate RSS reaches 29,532,160 bytes
against the same two-instance ceiling. The 128-operation growth run measures
38,035,456 bytes across node, two workers and gateway against a 512 MiB profile
ceiling. These measurements exclude proxy/kernel memory and are not peak guarantees
for every configurable workload. The physical fixtures use an 8 MiB hot store.

All service fixtures now configure a 50,000-position native admission ceiling and
2,000-position recovery/control reserve. Service active slots and caller quotas
are separate from retained cardinality. Standalone tests exercise 128 retained
records, bounded point reads, conditional publication, target immutability,
quota refusal, poisoned reads and cancellation/reply/timeout races. No retention
opt-in or total-cardinality array is used to permit growth.

Growing native receipts and terminal service records remain retained across newer
sequences. This profile does not advertise finite receipt reclamation. Finite
process/resource expiry is separate: clock uncertainty yields temporary
unavailability until expiry is definite, and socket deadlines do not renew waits.
The observer is explicitly provisioned; no automatic timer daemon or growing
runtime reconciliation controller is qualified. M20 separately qualifies reactive transports and Table watch coverage below;
reactive SDK wrappers and inbound gRPC/Flight retain separate qualification gates.

## M18 qualification

The declared Linux x86_64 growing profile is qualified: signed KV/Table/Document
queries, all ten installed SDKs, the explicit SQL shell and separately authorized
Board workspace. Native lifecycle proofs cover all three sources; physical
Compose and Substrate recovery is qualified for Table. KV/Document physical
placement remains unmeasured. No optimizer rewrite or Flight/ADBC endpoint is
introduced. The detailed evidence below preserves each workload, configuration,
failed attempt and scope; earlier component results do not imply later service
coverage. Expanded hosted CI cost remains deferred under the agreed CI policy.

| Final recovery schedule                             | Seconds | Cold objects / bytes | Resident authority pages |
| --------------------------------------------------- | ------: | -------------------: | -----------------------: |
| KV shell, Board API/Chromium, lifecycle and example |  595.25 |     781 / 83,591,053 |                        8 |
| Table example with injected host read timeout       |  193.33 |     210 / 19,269,554 |                        8 |
| Document shell, Board API/Chromium and lifecycle    |  875.94 |  1,612 / 174,056,281 |                       64 |
| Document example and permanent source retirement    |  670.95 |  1,327 / 122,898,144 |                       64 |
| Table Compose recovery/isolation                    |  100.76 |     136 / 11,572,217 |                        8 |
| Table Substrate recovery/isolation                  |  253.55 |     120 / 11,626,265 |                        8 |

All use 8 MiB hot Ursula storage with cold offload and ReleaseSafe executables.
Native times include provisioning and exclude compilation. Placement times include
image preparation inside the runner and exclude its preceding host build; they
are recorded before successful owned-resource cleanup. Cold bytes are retained
storage, not process RSS. These finite schedules do not establish throughput or
hosted CI budgets. Document's final example spends 473.86 seconds provisioning
accepted state; the browser/lifecycle run spends 477.83 seconds there.

`just examples::query SOURCE` runs the real finite Zig SQL caller. Its 0600
recovery file preserves the original bundle and pending signed command before
dispatch. The proof loses an accepted acknowledgement, rejects changed SQL without
altering recovery material, restarts the caller, verifies identical retry and
reads bounded owned pages to complete coverage. The Table timeout extension also
holds a requester read beyond its deadline: the host logs the timeout and stays
alive. Every prepared mutation remains frozen; no timeout grants authority.

`just examples::query-compose table` and `just examples::query-reference table`
kill actual source/requester hosts during an intermediate capture and restart
node/disk storage before fresh ownership. Reference kills the source's physical
Substrate worker, validates replacement public registrations and scopes fresh
keys before granting exact generations. The source and requester run in gVisor;
the finite caller and separate courier run at the operator. Egress probes deny
storage, external and reference control-plane targets. Final coverage, original
call/source identity, released pins and permanent retirement pass. Cleanup checks
namespace identity and leaves the default installation untouched.

The first reference attempt stopped on an idle read timeout and is excluded.
The host now retries read timeouts without discarding frozen mutations or hiding
authorization/fencing failures. A Compose attempt and the first combined KV
attempt rejected a valid `ResourceUnavailable` retirement error in their test
assertions; those incomplete runs are excluded. The standalone Table example's
first fault run accidentally bypassed the proxy and is also excluded. Passing
runs above include the corrected fault paths and cleanup. The original v1 public
Table shell/host proof and real Board service regression still pass. Board's v2
transport additionally qualifies escaped pages beyond 256 KiB under a separate
1 MiB decoded-response bound; other routes retain 256 KiB. All twelve frontend
unit tests, generated boundaries and repository checks pass.

### Component and incremental evidence

`just test::sql` now also checks the v2 compiler against an independent 70-row
Python evaluator and PyArrow: **13 queries × three source-kind bases × eight
page widths**, including an empty initial page, plus **six rejected or failing
cases**. Star projection spans eight columns/six scalar types/five cell states;
Unicode, binary, negative zero, full-width unsigned values, explicit null versus
missing, ordered projection/filter/limit/count/sum and output ownership retain
their meaning. These source bases exercise the pure engine, not the durable
adapters. Three package tests additionally check owned literals, error/conflict
propagation and ordered overflow under all source kinds. The original **103 AST
cases / 91 v1 plans** still pass unchanged. No optimizer rewrite is enabled.

Fuze's first four unified-model tests and the independent Python fixture check
pass. They bind the same plan to KV/Table/Document source-kind evidence, preserve
missing/null/type-error/value/conflict distinctions and ordered assignment IDs,
reject type/schema/projection mismatches, and round-trip full-width integers,
negative zero, binary, Unicode and a 537-byte plan. Every strict prefix of the
canonical plans rejects, as do trailing bytes. This is pure model/codec evidence,
not source-adapter, durable execution or SDK qualification.

`just test::arrow` also passes the new nested IPC profile through independent
PyArrow: six primitive types, all five cell states, full-width conflict IDs,
Unicode, binary and negative zero. A six-column/five-row stream is **7072 bytes**;
the same empty schema is **6088 bytes**. Independent evaluation checks filter,
limit, count and sum over 70 input rows with every page width from one to eight,
including the exact 167-byte restart checkpoint. Component tests reject changed
source evidence, cancellation, invalid progress and cross-page checked overflow.
Arrow encoding uses a **4 MiB fixed workspace / 64 KiB output limit**; allocation
or output exhaustion fails without a result. This remains pure engine evidence;
it does not establish durable capture or current source authorization.

`Unified.Inspect` additionally passes independent PyArrow-produced streams,
including empty results, all six types and the five states. Thirteen adversarial
streams reject unknown states, wrong kinds, hidden values/alternatives, invalid
conflict cardinality/order/IDs, missing alternatives, NaN, oversized text, nested
nullability violations and a renamed schema. Owned decoded values survive
overwriting the Arrow workspace. The original Table v1 Arrow fixtures still pass.

The `transit-query` adapter component tests also pass canonical `UQS1` source
fixtures and explicit KV decoder checks. A 38-record prefix crosses multiple
pages with a typed malformed-value error; a 19-row Table retains its old cut
across a replacement. Document pages preserve missing/null/type-error/conflict,
read nested full-width values and Unicode text, expand twelve ordered list
items with stable identities, and reject text-budget exhaustion. Retained bytes
cannot bypass current read denial, a newer merge-window floor or retirement.
This in-memory evidence does not qualify durable query capture/result access.

V2 bundle fixtures independently bind all three sources, explicit work budgets
and larger plans to Publication references. Current reference reads reject
before/during/after-copy denial and retirement, including empty completion.
The source capture component schedule passes for KV (37 rows), Table (12 rows)
and accepted Document list expansion (12 rows) through actual `GrowingTurn`
retained-reader APIs backed by a test map. It checks discarded-proposal
recomputation, live-source updates after retention, original replies, complete
manifest/segment coverage, pin release, older continuations, policy denial,
explicit cancellation, budget failure and bounded cleanup after request denial.
Every private turn retains the existing four-mutation limit. `just check` passes
with these tests. This is in-memory state-machine evidence, not a signed service,
disk, worker/node recovery, public SDK or returned-prefix authorization proof.

The subsequent `UnifiedResult` component tests read actual captured manifests and
nested Arrow for all three sources, reject current source/request access denial
after a returned prefix, and verify complete ordered coverage. A KV schedule also
injects denial at the first, middle and final current-read boundary, changes the
policy after completion, and rejects a forged row cursor or original correlation.
Admission rejects a different Publication publisher before retaining a source.
`just check` passes; these use the same in-memory reader fixtures and do not
replace the signed service/deployment schedules recorded separately.

The v2 upload component fixture submits a 4 KiB predicate using at most 145-byte
command payloads, retries each part, rejects conflicting bytes/identities and
premature seal, and preserves one original call on duplicate submission. Partial
abandonment holds admission until bounded cleanup releases quota. Independent
Python fixtures cover every command and full-width namespace/status encoding.
Behavior cases qualify configured-principal ingress, malformed-command disposition,
restart-configuration refusal and original-route source closure after request
access denial. These are component checks; daemon/SDK qualification is recorded separately.

The shared native `QueryCodec` additionally passes **28 independent library/port
cases** in `tests/unified_codec.py`: the three canonical source/bundle fixtures,
schema/version/limit rejection, and PyArrow-produced empty/full nested streams
with all six primitive types and five states. Owned output preserves full-width
integers and conflict IDs, negative-zero bits, Unicode and binary. The standalone
binding unit tests and generated-schema checks pass. This is local codec evidence;
the language SDK and signed lifecycle schedules remain separate obligations.

The signed **KV and Table** daemon schedules now pass over disk Ursula with eight
resident authority pages: each returns **41 rows / six segments / 13,584 Arrow
bytes**, taking **371.42 seconds (KV)** and **416.99 seconds (Table)**, excluding
compilation. The finite KV request is 587 bytes. The actual requester,
source and courier recover a lost upload receipt using identical signed bytes;
the source is killed after committing an unpublished segment candidate. The node
and disk store then restart, stale activation reuse rejects, and freshly fenced
workers publish the complete original result. Independent PyArrow verifies every
row. Revocation after the first returned page denies continuation without moving
the cursor; restoration permits verification of complete coverage. The source pin
is released. `just check` also passes. This is local disk evidence with a
default 64 MiB hot-store fixture without cold offload, not a bounded growing-storage, SDK, Compose, Substrate or
hosted CI qualification. Document evidence follows below.

The extended KV schedule also passes through the standalone query ABI and native
port in **430.97 seconds**, with the same 41 rows/six segments/13,584 bytes. A
native caller persists the prepared command before a lost upload response; a
restarted Zig caller resumes those exact bytes. Native and port readers survive
the service restart, reject access after the actual returned prefix, and alternate
pages over one verified cursor. Standalone ABI tests additionally reject invalid
local envelopes before dispatch and preserve uncertainty on a transport failure.
This qualifies the shared boundary, not the individual language SDK conveniences.

Installed Python and Ruby unified-query APIs now pass the same signed KV schedule
with **eight resident authority pages / 8 MiB hot storage and cold offload**.
Python's sync and async consumers complete in **559.64 seconds** (88 cold objects,
8,792,739 cold bytes); Ruby completes in **488.21 seconds** (82 objects, 8,783,565
bytes), excluding build time. Each returns 41 rows/six segments/13,584 Arrow bytes,
persists exact upload retry material, survives worker/node/store restart, rejects
revocation after a returned prefix and verifies complete page coverage. Python
also checks the optional pinned PyArrow adapter. Their installed codec fixtures
cover all three source declarations, six types, five states, full-width values,
Unicode, negative zero and malformed streams. This early run covered those SDK/source combinations only; the complete installed
matrix follows below.

Installed TypeScript and Rust pass the Table schedule with the same eight-page /
8 MiB hot-store bounds and 41 rows/six segments/13,584 bytes. TypeScript completes
in **547.72 seconds** (91 cold objects / 9,160,106 bytes), Rust in **570.84 seconds**
(86 objects / 9,169,222 bytes). Both check optional pinned Arrow adapters and all
three source codec fixtures. Rust additionally rejects overlapping mutable client
borrows at compile time. All owned consumers close and join before these runs
are counted; an earlier TypeScript run with a shutdown failure is excluded.

The signed accepted-Document schedule also passes in **ReleaseSafe**, including
installed Python sync/async callers, in **581.90 seconds** (478.34 seconds for
source provisioning). Twelve accepted list entries project value, stable element
counter/replica and a missing optional field into **two segments / 9,880 Arrow
bytes**. Source/requester/node/store recovery, exact upload retry, current denial
after a returned prefix, complete independent PyArrow verification and released
source pins pass with **64 resident authority pages / 8 MiB hot storage** and
1,252 cold objects / 141,311,912 bytes. This is a measured larger working-set
profile than KV/Table. The Debug fixture exceeded its 30-minute setup deadline;
that incomplete run is excluded. An earlier three-column optimized fixture
completed capture but missed its intended 8 KiB result-size assertion and is
also excluded. No deadline or deployment quota was increased to count a pass.

Installed C11 and C++17 callers pass the same six-segment schedule: C over KV in
**498.67 seconds** (86 cold objects / 8,786,941 bytes) and C++ over Table in
**545.27 seconds** (82 objects / 9,137,941 bytes), using Debug service binaries.
Both retain their exact prepared bytes on uncertainty, reject current denial,
and decode owned pages after destroying the client. C additionally overwrites
its input IPC before reading owned decoded cells; C++ rejects client copying at
compile time. Java 21's installed immutable models and bounded futures pass
Table recovery in **117.71 seconds** with ReleaseSafe service binaries (113 cold
objects / 9,672,977 bytes). All three use eight resident authority pages / 8 MiB
hot storage, and each passes the three-source/six-type/five-state codec fixtures.
All consumers close successfully before the run is counted. No optional Java
or C++ Arrow dependency is selected; independent PyArrow checks original IPC.

The unified SDK recipes now select ReleaseSafe service binaries, retaining safety
checks while avoiding the measured Debug provisioning cost. `just test::unified-query`
defaults to ReleaseSafe when called without arguments; explicit build arguments
can select a profile. Measured Debug and ReleaseSafe results above are separate.

Installed .NET 8, Erlang and Elixir callers also pass with ReleaseSafe service
binaries: .NET KV in **101.25 seconds** (123 cold objects / 9,547,213 bytes),
Erlang Table in **112.06 seconds** (112 objects / 9,660,453 bytes), and Elixir KV
in **105.90 seconds** (127 objects / 9,606,013 bytes). Each returns 41 rows / six
segments / 13,584 Arrow bytes within eight resident authority pages / 8 MiB hot
storage. Exact signed retry, worker/node/store recovery, current denial after a
returned prefix, complete independent Arrow verification and released source
pins pass. Owned page decoding succeeds after client disposal. .NET also rejects
a cancelled wait before admission; this run does not qualify in-flight Task
cancellation. Installed BEAM and NuGet codec fixtures pass all three source
declarations, six types, five states, full-width values, Unicode, negative zero
and malformed streams. Root `just check` passes. All ten SDKs now have typed v2
APIs; these individual runs precede the complete SDK/source matrix below.

The full installed SDK/source recovery matrix subsequently passes: **all ten
SDKs on KV in 285.65 seconds, Table in 302.53 seconds and accepted Document in
661.95 seconds**, including isolated installed-consumer setup in each measurement.
KV/Table return 41 rows / six segments / 13,584 Arrow bytes with eight authority
pages; Document returns 12 rows / two segments / 9,880 bytes with 64 authority
pages (533.36 seconds of its run provisions accepted state). All use 8 MiB hot
storage. Cold evidence is 124 objects / 9,575,310 bytes (KV), 109 / 9,061,732
(Table), and 1,252 / 112,961,269 (Document). Every SDK independently reads and
verifies every segment, rejects revoked access after an actual returned prefix,
and checks all three codec declarations. One uploader performs the lost-receipt
schedule per source; it is not ten independent upload fault schedules. All
consumers join successfully before the matrix is counted. `just bindings::unified-all`
builds the installed packages and reruns this matrix in the bindings shell.
These local measurements do not qualify hosted CI cost or deployment recovery.

The actual v2 SQL shell passes on KV (**166.16 seconds**, 239 cold objects /
20,230,400 bytes), Table (**169.18 seconds**, 191 / 17,805,776), and Document
(**697.02 seconds**, 1,337 / 125,730,779). These runs include the original signed
recovery schedule, a separate SQL query, current denial after a returned prefix,
complete nested rows, and permanent request retirement/collection. The Document
run spends 495.20 seconds provisioning accepted state. The subsequent Table
`just test::unified-ingress table` passes in **277.60 seconds** (320 objects /
30,600,944 bytes): it additionally exports the frozen bundle and pending token,
exits the shell after a lost upload receipt, and resumes the identical signed
request in a fresh shell. It exercises the separately authorized Board v2 API,
generated TypeScript runtime validation and real Chromium workspace. Browser
checks cover explicit submission, identical retry after an accepted-but-lost
receipt, a failing atlas refresh without losing pending work, view/draft identity,
exact provenance, and protected-state clearing after current denial. Inspection
remains readable while query access is denied. No cookies or browser storage are
created. Later KV/Document browser evidence is recorded above and below.

This proof found and fixed malformed frozen-token errors mapped to HTTP 503
instead of 400, and transient atlas read failure remounting a v2 workspace and
losing its pending request. Those failed attempts are not passing evidence.
Root `just check` passes, including eleven browser-client unit tests and generated
contract checks. `unified-ingress` is an explicit finite task, not a hosted CI
budget measurement or a deployment proof.

The focused signed KV lifecycle task (`just test::unified-lifecycle kv`) passes
in **157.04 seconds**, with 232 cold objects / 20,053,320 bytes and the unchanged
eight authority pages / 8 MiB hot-store budget. It checks caller denial before
upload, independent source-worker request-read denial before admission and after
committed segment staging, explicit requester cancellation, released-version
read rejection, and completed bounded cleanup. Cancellation can reach the source
as its cancel frame or as withdrawal of the request publication; the requester
keeps its explicit cancelled disposition in either ordering. Source, requester
and courier emit bounded JSON readiness/progress evidence without fixture
payloads or signing seeds. The same Table lifecycle schedule passes in **143.25
seconds**, with 185 cold objects / 16,387,913 bytes. The complete Document
shell/API/Chromium/lifecycle run passes in **875.94 seconds**, including 477.83
seconds of accepted Document provisioning, with 1,612 cold objects / 174,056,281
bytes and 64 resident authority pages. It returns 12 rows / 2 segments / 9,880
Arrow bytes. These durations include the fixture schedule, not just query time.

The real-clock opted-in KV request-expiry proof passes in **194.84 seconds**, with
116 cold objects / 9,727,232 bytes. A complete result and prefix are readable
before the deadline; expired status/pages reject, and node/disk-store recovery
cannot revive them. The source pin is released. It uses a three-minute lifetime
and waits through the authority's declared clock uncertainty. This uncovered
and fixed an unlimited requester wait under finite resource lifetime. Component
coverage checks earliest process/resource deadlines, authenticated timer closure
and bounded cleanup. Table expiry passes in **198.24 seconds** (125 cold objects /
9,854,161 bytes); Document expiry passes in **697.82 seconds** (1,261 cold objects /
109,186,815 bytes), including accepted-state seeding. Neither uses a test clock.

The KV ingress run also reaches passing shell, generated-client, Board API and
Chromium checks, including uncertain retry and current denial, before the newly
added lifecycle test fails an incorrect staged/completed-segment assertion. The
Document ingress run reaches passing shell/API checks but its browser fault
injector incorrectly rejects a legitimate pre-admission HTTP 429. The injector
now forwards rate limits and drops only an accepted receipt. Neither incomplete
combined run is counted as a complete passing schedule. The KV lifecycle rerun
above fixes its inspection helper's bounded stale-read handling as well.

## M17 qualification

The standalone Station suite passes **42 tests in 538 ms** with **18 MiB test
process peak RSS**. Immutable-index cases cover 1024-key permutations, retained
roots, ordered continuation, corruption, failed path copying and current read
denial, including on a cache hit. Its fixed eight-node cache stores verified
bytes and reopens publication descriptors under current policy before use.
The Document package passes **18 tests in 1 second** with **17 MiB peak RSS**,
including concurrent merge permutations, Unicode text, private-turn recovery,
finite/unlimited checkpoints and reconstruction from a checkpoint plus accepted
tail. These RSS figures include the tests' in-memory reference stores.

`just test::document` passes over disk Ursula with an **8 MiB hot-store limit**.
The four phases take **609.631 seconds** excluding compilation. It kills the
actual worker three times during candidate/checkpoint publication, restarts the
node and store, rejects stale owners and recovers exact signed retries at change
acceptance, checkpoint publication, cleanup and node checkpoint boundaries.
Final acceptance still fits four mutations including framework state and emits
exactly one acceptance output. The final recovery uses **one resident authority
page**. Current-policy reads through a separate read-only principal preserve
exact old snapshots, enforce revocation after a returned prefix and reject
closed history, stale epochs and permanent retirement. Bounded cleanup retains
permanent ledgers. The run records 361 turns, 8,984 resource reads and 396 cold
objects / 35,169,506 bytes. This is a local measurement, not a hosted CI budget.

`just check` validates the independent Python-generated SDC1/SDR1 change and
reference fixtures, including full-width integers, negative zero, binary and
Unicode. The same fixtures pass through `station_document_codec` in the real native
library and port host, including invalid/truncated/canonical-identity checks.
`just bindings::generate` and `just bindings::build` pass, and `just check` checks
all generated declarations against the public Zig types. Public SDK and application-surface evidence appears below; the disk proof
alone does not establish those surfaces.

`just bindings::document-native` passes in **181.23 seconds** over disk Ursula.
It uses 140 bounded scoped turns through the real native library and port host,
replaces the host mid-upload with fresh ownership, refuses changed job content
without consuming private mutation budget, preserves old accepted values across
new resource cuts, and exposes conflicts/text through a separate read-only
principal. It rejects reads after prefix revocation and Document retirement.
The bridge's eight component tests pass in **15 ms / 8 MiB peak RSS**; `just check`
also passes after generated schema/native additions. Public SDK evidence follows
separately; no remote Document service protocol is claimed by this bridge proof.

`just bindings::document-python` passes the installed public Python API in
**224.26 seconds**, including clean wheel installation. Independent change/Unicode/
full-width/reference fixtures round-trip through public types. Its 139 scoped
turns cover an empty checkpoint, host replacement during upload, exact duplicates,
a disconnected peer edit, old accepted reads through a separate non-executing
principal, prefix revocation, conflict/text visibility, resynchronization and
permanent retirement. Asynchronous cancellation followed by runner close joins
native reads; escaped owner objects reject. Strict mypy passes all 20 public SDK
and example modules. The installed Node schedule also passes in **222.85 seconds**, including clean
tarball installation and the same 139-turn/read-only-consumer schedule. Additional
Node tests reject dropped Document operations after native completion; typed
construction copies inputs before awaiting and prepared byte getters return
copies. Vite+ formatting/lint and strict TypeScript pass.

`just bindings::document-ruby` and the installed Ruby consumer pass the same
schedule in **226.06 seconds** with clean gem installation. Frozen owned values
round-trip full-width integers, negative zero, binary and Unicode; invalid UTF-8
and escaped turn owners reject. Reads use the runner's serialized worker, and
close joins an outstanding read before destruction. `just check` passes after
the Ruby additions.

`just bindings::document-rust` and the installed Rust consumer pass in **253.21
seconds**, including clean crate compilation and the same 139-turn schedule.
Compiler rejection cases prevent a Document owner from escaping its turn and
prevent a reader from overlapping runner mutation. Full-width values, Unicode,
retained references and post-retirement reads use the shared fixtures. Threaded
reads are joined before disposal; arbitrary thread cancellation is not claimed.
Rust formatting and source checks pass.

The installed C11 and C++17 Document consumers pass in **225.84 seconds** and
**235.01 seconds**, respectively. C callbacks compile separately with the C11
compiler; C++ uses variant values and scoped RAII owners/readers. Both execute
139 committed turns, exact change/reference fixtures, host replacement, independent
reads, preserved conflicts/text, prefix revocation and permanent retirement.
Escaped owners reject, readers fail closed after runner destruction, and copied
results remain owned. Threaded reads are joined before disposal. The root
`just check` also passes after rebasing onto `origin/main` at `145c380`.

The installed Java 21 Document consumer passes in **244.38 seconds**, including
clean JAR installation and compilation with `-Xlint:all -Werror`. The 139-turn
schedule preserves full-width values, negative zero, immutable bytes, Unicode
scalar positions, exact older references and current read authority across host
loss. Invalid surrogates and expired owners reject. A cancelled read future is
followed by joined runner close, and later reader use fails closed. The generated
host schema validates native response shapes before typed materialization.

The installed .NET 8 Document consumer passes in **223.35 seconds**, including
clean NuGet restore and compilation with zero warnings. It executes the shared
139-turn authority/recovery schedule, verifies immutable operation/value buffers,
full-width numbers, Unicode scalar text, original references and conflict states.
Cancelling an admitted read followed by asynchronous disposal joins native work;
readers fail closed afterward. Invalid surrogate strings and escaped owners reject.

The installed Erlang and Elixir Document consumers pass in **220.99 seconds**
and **224.03 seconds**, respectively, completing this installed API schedule for
all ten M11 language targets. Both execute the same 139-turn recovery/authority
schedule, independent canonical fixtures, full-width values, Unicode text,
conflicts, retained references, prefix revocation and retirement. Immutable
records/structs use the shared Zig semantics; expired callback owners reject.
Reads use the existing serialized BEAM worker and close rejects later calls.
The test joins a separately spawned read before closing; it does not inject
native cancellation or claim BEAM process death cancels remote work.

The Document package now passes **25 tests in 1 second / 17 MiB peak RSS** after
adding authenticated remote calls. Independent Python fixtures cover SDQ1,
SDT1, SDO1 and SDW1, including full-width IDs and exact frame sizes. Seven new
component cases reject caller/replica impersonation, digest substitution, changed
policy, access loss after a verified chunk, retired publications and replacement
PIDs. They reconstruct every private step, preserve the original reply route,
atomically reject missing dependencies and roll back final acceptance when the
reply budget is exhausted. Caller tests preserve peer/correlation and reject
spoofed or conflicting outcomes. These in-memory component tests alone do not
qualify remote disk recovery or deployment. The root `just check` passed
after completion of all ten installed SDK APIs.

`just examples::document` (also `just test::document-remote`) passes the real
Zig writer and two independent editor binaries in **571.4 seconds** over disk
Ursula with an **8 MiB hot-store limit**. It verifies disconnected/reordered
structured and Unicode text edits, explicit conflicts/resolution, duplicates,
one writer SIGKILL during candidate publication, node/store restart, denied
request access followed by fresh-owner recovery, exact signed acceptance retry,
finite-window resynchronization and permanent retirement. The run records 421
writer turn attempts, a four-mutation maximum, 642 cold objects and 64,766,910
cold bytes. It also refuses reuse of a completed activation marker. Caller and
writer PID-scoped inspection requires optional cross-resource associations plus
separate read grants; the proof does not broaden them to realm execution rights.
The Document tasks are registered as focused verification; their hosted CI
cost has not been measured.

The Document component suite now passes **27 tests in 1 second / 17 MiB peak
RSS**. Bounded metadata pages count accepted registers, assignment IDs and
conflicts without returning application values. Tests cover an eight-record
boundary, exact older snapshots, invalid cursors, revocation between pages and
permanent retirement. A separate regression ensures explicit policy rejection
of an admitted job closes it without disclosing an accepted-state basis. These
metadata readers are the library handoff for Board. `just check` passes with the worker and these library additions.

`just examples::document-compose` passes in **208.78 seconds**, including cached
static builds, with two separately credentialed editors and a fenced writer.
It repeats the original caller after fresh ownership, resumes an unpublished
candidate after node/store loss, merges reversed structured/Unicode changes,
resolves conflicts, recognizes duplicates, resynchronizes after a finite checkpoint
window and refuses changes after retirement. The client network cannot connect
to Ursula, MinIO or external TCP. The run records **542 cold objects /
63,005,309 bytes**, using **8 MiB hot storage and 8 MiB cold cache**. The first
no-cold-tier attempt exhausted the 512 MiB Ursula container; raising that limit
was not the recovery. The chart now supports a separately created configuration
Secret without copying credentials into Helm values or ConfigMaps; its deployment
render/lint tests pass. The root `just check` also passes. These are local
measurements; they do not establish hosted CI cost.

`just transit-board::document-browser` passes the complete local two-editor
schedule in **596.76 seconds**, including its real Chromium test (**12.0 seconds**).
The generated API/model and UI show exact accepted identity/revisions, five
retained registers, one conflict and six assignments without application values.
The proof verifies a stale cut, an actual metadata continuation, denial of that
continuation after revocation, browser clearing, restored access, the finite
history floor and retirement metadata. It records **621 cold objects /
63,935,059 bytes** under the same 8 MiB hot limit, plus writer SIGKILL,
node/store restart and exact acceptance retry. Counts include retained text
character registers, not just application field names. Component API tests,
strict frontend checks and all nine frontend unit tests pass.

`just examples::document-reference` passes in **497.08 seconds**, including cached
builds. Two editors execute as independent Substrate/gVisor activations with
fresh public registrations and exact operator-recorded ownership. The trusted
writer runs in a separate confined Kubernetes pod. The schedule kills an editor
worker, recovers the original call, interrupts an unpublished candidate with
node/store loss, and completes conflict resolution, duplicate handling, finite
window resynchronization and retirement. It records **610 cold objects /
61,575,930 bytes**, with **8 MiB hot storage and 8 MiB cache**. Isolation probes
deny direct storage, provider/control APIs and external TCP while permitting
Transit. The proof owns and removes its namespace and atespace.

Two failed reference attempts exposed a replacement-order race and intermittent
five-second writer read timeouts at different operations. The successful schedule
holds replacements until Ursula is ready and addresses the trusted writer's
already-allowed fixed Service IP. This removes per-request writer DNS resolution;
it does not qualify arbitrary DNS failures or change client timeout budgets.
The manual restart used during diagnosis is excluded from the passing evidence.
This is cold restart against retained disk/object data, not disk-loss recovery,
automatic growing provider reconciliation or hosted CI qualification.

## M16 finite connector qualification

`just test::unit` runs the new RPC request codec against a Python-generated
GRQ1/GRB1 fixture with independent Publication digest computation. It covers
original protobuf bytes, Unicode, duplicate/binary metadata, empty messages,
full-width references and canonical parsing; it is not a durable RPC proof.

The shared `PublicationUpload` helper now stages HTTP's two immutable request
records with the same frozen identity and one bounded operation per turn.
Units cover partial upload, changed content/identity, occupied namespace refusal
and private-decision rollback. The unchanged HTTP worker corpus passed after
this extraction in **483.14 seconds**, with sixteen sends, eight applications,
two cancellation requests and 1,066 cold objects / 116,710,006 bytes under the
8 MiB hot limit. These local timings do not establish hosted CI cost.

HTTP and RPC now share authenticated admission/routing/disposal and the public
Transit worker driver. The unchanged HTTP recovery corpus passed after both
extractions in **491.58 seconds**, with sixteen sends, eight applications, two
cancellation requests and 1,025 cold objects / 114,036,242 bytes under 8 MiB hot
storage. This is the shared-component regression.

The installed C11 and C++17 RPC consumers additionally pass this shared SDK
schedule in **69.24** and **74.66 seconds** respectively, including isolated
installation/compilation. `just bindings::c-sdk-test` runs both protocol schedules.
C explicitly preserves status presence; C++ uses an optional status and move-only
readers. Both authenticate control replies and join a delayed replay read.

Java and .NET installed RPC schedules pass in **75.53** and **71.06 seconds**,
including clean JAR/NuGet consumer compilation. Both additionally execute the
independent status-zero/unknown/rejection/release fixtures and truncated-outcome
checks. Their public cancellation views invalidate the reader while runner close
joins underlying native work. These are local measurements, not hosted budgets.

Erlang and Elixir RPC schedules pass in **68.08** and **70.56 seconds**, including
clean OTP consumer setup. Both use the shared runner's bounded per-protocol token
state: stale copies cannot skip undisclosed parts, failed readers cannot resume,
and runner close joins work after killing its waiting process. Shared fixtures
preserve observed zero versus unknown and reject truncated replies. Every M11
language now qualifies the finite RPC caller/replay/disposal surface. The unchanged
Erlang and Elixir HTTP schedules pass with the shared reader in **68.26** and
**68.48 seconds**. `just check` also passes after all ten SDK extensions.

The Zig HTTP caller now uses the shared `Exchange.Caller` for bounded ticks,
request publication, durable correlation and authenticated reply storage. Its
unchanged local application/restart/replay proof passes in **27.05 seconds** with
exactly one network send. Protocol request/replay validators stay in the adapters.

The Zig RPC caller now passes local (**35.05 seconds**), fresh-key bootstrap
(**36.80 seconds**), Compose (**138.86 seconds**) and reference placement
(**364.86 seconds**) schedules, each with exactly one RPC and 54 response bytes.
The reference task completed owned-resource cleanup after caller worker loss,
fresh registration/ownership, node/store restart and replay with the peer stopped
and credential deleted. Caller/effect network and file isolation use the shared
[operator placement](../../../examples/exchange/README.md); the default installation is
untouched. HTTP regressions through the shared placement pass locally in **26.97**
and in Compose in **105.58 seconds**. Container timings include changed-image
preparation and concurrent proof load. These are local measurements, not hosted
CI budgets or automatic growing runtime binding/supervision evidence.

`just transit-board::grpc-browser` passes the real RPC capture/API/browser
schedule in **375.54 seconds** excluding compilation (the browser portion takes
**11.7 seconds**). It checks all four shapes, source-bound descriptor/member
metadata, status zero, half-close and directional counts, immutable inspection,
current read revocation and browser clearing. Generated and handwritten runtime
validators reject private fields, narrowed identities and inconsistent evidence.
The unchanged worker recovery tail retains nine sends/eight applications and
691 cold objects / 67,103,930 bytes under the 8 MiB hot limit. Board reports
protocol evidence only; it loads no protobuf bodies or credential/routing values.
`just check` passes with eight frontend boundary tests and generated contracts.

`just test::grpc-faults` passes in **184.48 seconds** excluding compilation.
It kills the actual worker during request preparation, immediately after dispatch
commits but before network I/O, after capture completion, and after observation
commits. Every recovery restarts node and disk store. Preparation resumes; an
authorized attempt with no recorded response closes unknown without sending;
complete/observed capture settles without another send. Current effect permission
is revoked while dispatch waits at ingress. A blocked peer does not prevent work
cutoff, explicit closure, forged-executor rejection, pending-effect cancellation
or permanent retirement. Five RPCs/five applications retain 349 cold objects /
34,224,103 bytes under the same 8 MiB hot bound. The test does not promise remote
cancellation after already authorized work.

`just bindings::grpc-faults` adds actual public caller schedules. The installed
Python consumer passes committed-reply worker loss and node/store restart before
delivery in **71.60 seconds**, then the ordinary read/disposal checks. Caller
retirement after dispatch passes in **58.22 seconds**: one authorized RPC finishes,
its result keeps the original retired destination across restart, a replacement
PID receives nothing, and explicit controller disposal reclaims the capture.
Neither case implicitly repeats the RPC. Other languages run the common SDK
ownership schedule; these two additional failure schedules use the Python caller
and the same shared Zig authority and framework implementation.

`just test::grpc-worker` separately passes in **344.45 seconds** excluding
compilation over disk Ursula and the actual Zig worker. All four shapes complete
and replay, then lose workers during partial durable response capture and recover
as closed unknown without another send after node/store restart. Exact signed
seal/dispatch/observation retries recover dropped receipts. Current endpoint/grant
changes, generation re-entry, replay prefix revocation and retired capture reject.
An explicit idempotent retry succeeds under the original budget; another attempt
is refused. Bounded cleanup preserves lineage until descendants release it. The
peer records nine sends and eight applications; the 8 MiB hot profile retains
697 cold objects / 63,978,080 bytes. This controller-driven proof does not qualify
public caller SDKs, deployment placement or every final-publication crash boundary.

`just bindings::native` also passes the RPC native/port fixture and growing
scoped upload/call/retry/disposal schedules, including host replacement mid-upload,
changed-reference refusal and unchanged mutation budgets after failure. Both
protocol readers use shared local ownership/copy-out logic, with allocation-failure
rollback units. The independent fixtures preserve empty/binary/Unicode messages,
duplicate metadata, full-width identities and observed `OK` versus unknown. This
qualifies the native bridge. Installed Python, Node, Ruby and Rust RPC callers
now pass the shared disk-backed schedule in **64.74**, **70.02**, **65.56** and
**96.56 seconds** respectively (including clean consumer setup). Each binds the
local descriptor, resumes upload after host replacement, sends binary/Unicode/
full-width protobuf plus an empty message, authenticates its reply, rejects replay
after prefix revocation, joins active reader work and disposes its durable hold
before/after cleanup. Typed retry refusal allocates no child or send. Each peer
records exactly one RPC. The unchanged Python and Node HTTP schedules pass through
the shared harness in **65.95** and **68.32 seconds**. The remaining language and placement proofs are recorded above; these local
timings do not establish hosted CI cost.

The final unchanged HTTP/Board browser regression passes in **505.30 seconds**,
with sixteen sends, eight applications, two cancellation requests and 1,028 cold
objects / 116,002,637 bytes under the original 8 MiB hot bound. `just check`
passes after RPC code generation and the expanded failure tasks. No expanded
hosted timing run is claimed; that budget work remains deferred.

`just test::grpc-codegen` regenerates the pinned descriptor's Zig helpers and
compiles/uses all four request shapes, exact descriptor identity and typed secret
references. Independent descriptor mutations reject missing types, truncation,
empty and oversized data without producing partial helper source. It is offline
construction evidence, separate from transport and dispatch qualification.

`just test::grpc-libraries` runs the selected pinned HTTP/2, HPACK, protobuf and
gRPC client suites. Compatibility changes and the intentionally excluded server
surface are recorded with source hashes in the [snapshot](../../../third_party/zig-libs/README.md).
`just test::grpc-transport` runs all four call shapes against grpcio 1.80.0 over
TLS, resolving all four methods from local protoc-generated descriptors and
preserving original protobuf bytes with binary/Unicode/full-width values,
duplicate/binary metadata and distinct trailers. Eight calls exercise complete,
non-OK, oversized, exhausted-budget and stalled results without retries.
Six independent h2 peer schedules add 64-byte request credit, 16-KiB response
credit, a response larger than its window before request credit is returned,
missing status, truncated/compressed frames and malformed/duplicate terminal
status. The same-frame END_STREAM regression rejects a false terminal head even
when later DATA and END_STREAM arrive in one read. This is transport evidence;
the same live callbacks now pass through the pure RPC capture/replay adapter,
including frozen policy, 4 KiB message parts and 256-byte replay reads. Units
reject changed digests, missing parts, false terminal counts, invalid metadata,
undeclared credentials and unsafe retry changes. Python-generated GRH1/GRM1/GRS1/
GRT1/GRO1/GRC1 fixtures fix the binary layouts independently. These sinks are
in-memory protocol probes; durable recovery, SDKs and deployment are qualified separately above.

`just test::tls-alpn` executes a real Zig client against six independent TLS
connections: TLS 1.2 and 1.3 each accept `h2` and reject absent or incompatible
selection before application bytes. Units reject unsolicited/duplicate selection,
unknown protocols and malformed vectors. The unchanged HTTP transport and
certificate-path corpus passes after this addition. HTTP/2 and gRPC streaming
are not established by this negotiation proof.

## M15 connector work in progress

The terminal-publication fault extension to `just test::http-worker` passes in
**499.61 seconds** excluding compilation. The executor is killed after kernel
observation commits but before the receipt/framework publication; fresh ownership
after node/store restart settles without another send. A second node/store
restart happens after the correlated output commits and before delivery. The
schedule still records sixteen sends, eight applications and two cancellation
requests, retaining 1,009 cold objects / 113,779,019 bytes. Endpoint hostname,
scheme, port and metadata-address changes reject before dispatch. The independent
transport proof now has **22 sends**, explicit SNI/Host assertions, a nonexistent
DNS name with a numeric pin, nonnumeric-address refusal and wrong-CA rejection.
Both uppercase and lowercase proxy variables are ignored. The non-CA intermediate
audit exposed a standard-library TLS weakness, now fixed by the pinned
[TLS adapter](../../../packages/zig/transit-tls/README.md). The transport task additionally
uses twelve independent TLS 1.2/1.3 handshakes: valid chains succeed, while non-CA
issuers, missing signing usage, excess path length, client-only purpose and
excluded DNS names fail before HTTP bytes. Standalone validator and TLS suites
pass, including malformed DER and the original forged-chain regression. These
are fixture-based qualification, not a general cryptographic audit.
With this transport, Compose passes in **98.79 seconds** and reference placement
in **301.22 seconds** before successful cleanup, under concurrent proof load and
with changed-image preparation. Each makes one remote send, replaces its caller,
restarts node/store and replays without the peer or credential.
The hardened disk schedule passes in **489.90 seconds** excluding compilation,
with sixteen sends, eight applications, two cancellations and 1,067 cold objects /
117,643,105 bytes. No retention or storage-limit increase was needed.

`just examples::http-reference` passes in **192.85 seconds** before successful
owned-resource cleanup. The actual gVisor caller admits a request, loses its
worker pod, registers a fresh in-memory key, receives explicit Transit ownership
and recovers the same saved call. The trusted connector pod makes one TLS request
under explicit egress rules; both roles' network probes reject raw storage and
provider/admin targets. Node/store pod restart, peer shutdown and credential
removal precede replay in another fresh caller. The task checks Actor/template/
worker attribution and keeps the existing default installation untouched.
This is finite operator placement, not automatic growing runtime binding or
supervision. See the [placement guide](../../../examples/station-http/docs/placement.md).
The accompanying local bootstrap and Compose regressions pass in **29.45** and
**86.48 seconds**, with changed-image preparation and concurrent proof load in
the latter. The reference task is in the external verification inventory.

The expanded `just test::http-worker` schedule passes in **493.33 seconds** excluding
compilation, with **sixteen sends, eight applications and two cancellation
requests**, retaining 1,074 cold objects / 116,719,300 object-store bytes under the
same 8 MiB hot bound. It kills the executor after a response chunk is durably
committed while its acknowledgement is withheld. The capture remains partial;
replay refuses. Fresh ownership after node/store restart closes unknown without
resending, then explicit retirement/cleanup reclaims the unsealed member too.
This extends the earlier schedules below; it does not add a hosted measurement.

`just examples::http` builds and executes the actual Zig caller and connector
against a disposable disk Ursula, growing authority and independent TLS peer.
The **26.81-second** local schedule checks caller replacement after publication
preserves the call, separately authorized outbox delivery, one remote send,
correlated receipt and binary/Unicode replay after node/store restart with the
peer stopped and credential removed. Its operator uses the real growing CLI;
workers receive scoped keys. This local task does not qualify OS egress isolation.
`just examples::http-compose` passes the same schedule in **19.40 seconds** with
cached static images, separate internal networks, read-only role mounts, resource
limits and no published ports. Its caller-network probe reaches Transit while
TCP access to the peer, Ursula and an external address fails. Node/store recovery
and replay run in the real containers. This is local Linux/Docker evidence, not
Substrate qualification.

`just examples::http-bootstrap` passes locally in **28.04 seconds**, replacing
the caller's key in memory for every invocation. The operator validates the public
registration, rotates only that PID's grants and records the exact expected
generation. Reissued resource grants preserve the saved call and replay after
restart. Pure client tests reject successor-generation adoption, wrong ownership,
blocked or retired processes. This prepares finite reference placement; it does
not prove provider attribution by itself.

The worker's bounded diagnostic integration passes the complete disk/S3 schedule
in **445.26 seconds** excluding compilation, with the same fifteen sends, seven
applications and two cancellation requests. Structured stderr excludes credentials,
raw targets, credential paths and authority URLs; stdout stays parseable JSON.
An observed recovery finishes while its debug stderr pipe is intentionally left
full and emits no fresh transport event. `just test::telemetry` also passes all
four off/drained/stalled/closed sink modes with 10,000 completions under one-CPU
affinity; metrics accumulate despite diagnostic loss. These are service-local
observations, not counters of unique durable transitions or remote applications.

`just test::unit` includes exchange segment/coverage, frozen effect intents,
identity conflicts, quota/rollback, terminal cleanup and old-source availability
checks. Ninety-six durable dependency tokens exercise admission, wrong-holder
release, duplicate disposal and permanent token retirement across turns. Capture
cannot retire before kernel settlement and explicit caller/consumer disposal.
The additive EXL2 lineage context is independently byte-fixtured and bounded at
214 bytes. Package and root unit checks prove its four-mutation allocation,
rollback with occupied capacity, immutable duplicate identity and preservation
of the original caller/input/deadline and attempt budget across EXL1/EXL2
descendants. HTTP service units also check authentication before request reads,
atomic child/reply-route allocation, read/mutation/output rollback, conflicting
correlations, unpublished/retired parents and exhausted total budgets.
`just test::http-transport` runs the real Zig transport against independent
Python HTTP/TLS peers: 22 single-send requests cover 16,387-byte binary chunked
bodies, trailers, header omissions, redirects, ambiguous framing, truncation,
capacity refusal, capture failure, lost responses and timeouts. TLS authenticates
the configured hostname while dialing its explicitly pinned IPv4 address.
Ambient proxy settings are ignored. Close-delimited TLS bodies are rejected
because the pinned transport relies on HTTP framing to detect truncation.

`just test::http-worker` runs the actual finite worker over disk Ursula and the
existing owned MinIO fixture; Docker is required. It loses
accepted segment-seal, dispatch and observation replies and checks exact retries;
SIGKILLs a preparing worker after a committed request chunk, restarts node/store,
and resumes under fresh ownership with matching bytes and the original deadline;
restarts node/store; replays a 1,027-byte response without another send; and kills
the worker after remote application. Fresh ownership closes that attempt unknown
without resending. Reusing an entered activation fails. Public body reads recheck
resource permission after an actual prefix. A separately requested idempotent
retry uses a new linked effect with the original key and request bytes. Changed
bodies and exhausted attempt budgets reject. The independent peer records three
remote requests but only two applications across those retry scenarios. Additional
explicit status, cancellation and captured same-authority redirect followups each
have separate effects, giving seven sends, three applications and one cancellation
request across those controller scenarios. Status/cancellation evidence leaves the original effect
closed unknown. Pure policy cases reject metadata/admin address changes,
cross-authority/changed redirects, undeclared action targets and policy changes.
The worker proof uses TLS and a versioned credential file. Changed numeric
destinations, wrong credential versions and header scopes reject before dispatch;
resolved credentials are absent from all durable mutations. Replay works after
removing the credential file.
Changed byte budgets, capture allowlists and CA bundle bytes also reject before
dispatch. Replay now uses the HTTP validator: required record order, complete
heads, original body counts, status and terminal timing/omission evidence must
agree with the verified exchange coverage. Shared binary fixtures independently
fix full-width identities, empty/binary member commitments and Unicode escaping;
strict replay reports a gap when requested data was redacted.
Explicit release retires availability before cleanup. The proof rejects replay
while uncollected bytes remain, restarts node/store during reclamation, and resumes
bounded cleanup to its durable end without another network attempt.
The public-admission extension publishes metadata/body in a separate caller's
resource and sends an authenticated Station call to the worker. The proof revokes
and restores request access, rejects changed method/target scope before dispatch,
and delivers one correlated observed reply. Capture is independently owned;
optional associations preserve PID-scoped read access without required caller
lifetime dependencies. After remote application, caller termination plus worker,
node and store replacement produces closed unknown with the original attempt.
The reply's outbox destination is retired; a replacement PID receives no input.
Public retry now uses a new call from that original application PID. Changed
scope/policy rejects before allocating a child. A revoked request-read grant stops
the activation without blocking the process or advancing the input; restoring
access and fresh ownership resumes the same call. Losing the committed EXL2
allocation receipt proves exact retry of child, route and root-budget consumption.
Fresh preparation resumes the child without another allocation or send, then
execution produces a new effect/attempt and correlated outcome. The independent
peer sees two sends and one application, while the parent remains closed unknown.
Public status/cancellation now publish separate empty-body requests from the
original caller. Public redirect publishes a new target only after observing a
complete 307; no implicit follow occurs. All preserve new correlations/effects
and leave the original effect unchanged. EXB2's unsettled-child count blocks parent
cleanup before and after node/store restart, then permits cleanup after all
children settle. Package tests additionally cover abandoned siblings, nested
descendants, duplicate settlement and mutation rollback without refunding slots.
The expanded proof passes in **458.34 seconds** excluding compilation, with
**fifteen sends, seven applications and two cancellation requests**. A prior run
hit the default hot-only 64 MiB store limit; the proof now uses M10's existing
8 MiB hot/S3 profile. This run persisted 967 cold objects and 103,195,312
object-store bytes without enabling retention or raising memory limits.
The combined 477.68-second worker/Board schedule also uses an independently owned
growing Registry service to bind the caller name, retire that caller and rebind
to its replacement. After node/store restart the new binding persists, but the
original HTTP outcome still has the retired destination and the replacement has
no input. Growing units retain 96 names while each operation uses three point
reads, exercise a principal above 255, tombstones, stale revisions and rollback.
`just test::station` and `just bindings::native` pass their legacy regressions.
Broader deployment qualification remains open.

`just transit-board::http-test` adds the real Board API to that disk/S3 worker
schedule; `just transit-board::http-browser` additionally exercises its embedded
UI. The latter passes bounded record paging, exact source alignment, no raw value
disclosure, unchanged durable authority position across inspection, stale-revision
refusal, and current read revocation including a previously valid continuation.
The actual generated JavaScript validator accepts service pages and rejects
numeric full-width exchange IDs. The real browser clears capture cards on live
revocation, resumes after access is restored, sends only GET requests, and leaves
no cookies or local/session storage. The complete worker/API/browser schedule
took 460.46 seconds excluding compilation, including 11.7 seconds of Chromium
execution, and retained 971 cold objects / 104,734,346 object-store bytes. This is
local evidence, not hosted CI qualification.
Deterministic projection/client units cover malformed versions, wrong writers,
private context omission, exact uint64 limits and source mismatches. HTTP timing,
omission and root endpoint policy inspection are now qualified by the selected
HTTP metadata route. The complete worker/API/browser schedule passes in
**477.68 seconds**, including **11.7 seconds** of Chromium execution, retaining
966 cold objects / 106,209,530 object-store bytes. The read adapter checks selected
record commitments without reading bodies; partial captures expose no invented
terminal data. Generated client fixtures reject unsafe numeric timing/policy IDs,
inconsistent member sources and private fields. Revocation clears the selected
metadata view. Telemetry assertions allow bounded event loss and loss reports.
`just transit-board::query-test` also passes against the changed growing router.

Public HTD1 disposal now releases only the authenticated original caller's hold.
The real worker's `poll` mode passes disposal without its credential file,
accepted-receipt loss with exact retry,
node/store restart, repeated disposal before and after cleanup, and an actual
replay prefix refusing continuation after retirement. Its HTK1 acknowledgement
retains the call's source/correlation. Release alone leaves replay available;
retirement and cleanup are separate controller operations. Package tests also
prove output-budget rollback and preservation of another consumer's dependency.

The same real capture exercises `station_growing_http_read`: one active reader,
owned bounded chunks, actual prefix revocation, sticky failure, explicit close,
stale reader IDs and reopening. Returned body bytes survive native destruction;
replay completes after deleting the request credential, without another send.
Native allocation enumeration proves an undisclosed part cannot advance a cursor
when response allocation fails. Shared HTTP codecs run independently constructed
admission/outcome fixtures through the native library and local-codec port.
Growing native actions reject unpublished or mismatched request references,
preserve duplicate chunks and publish the ordinary durable call through the
existing preparation/dispatch gate. `just bindings::native` includes these
checks alongside the existing Table/query and C/C++/Python interoperability proofs.
The shared native/port disposal codecs also consume the independent HTD1/HTK1
fixtures, preserving full-width exchange IDs and rejecting wrong/truncated frames.
The `http_release` scoped action rejects invalid identities without consuming
turn capacity, then emits the exact durable call without requiring a capture
read grant. The service retains holder authentication and current-policy checks.
Native/port codecs also consume the independently constructed HTU1 fixture. The
scoped `http_followup` capability preserves all 64 parent bits, validates the exact
published request in the current associated resource, and emits the ordinary
durable call under a new correlation. Invalid/unpublished/changed references
consume no turn capacity. The native suite passes these additions alongside
its existing ownership, exact-retry, Table/query and interoperability schedules.
The installed Python and TypeScript HTTP schedules now include all four typed followup reasons,
full-width parent identity, cross-realm/expired-turn refusal and authenticated
HTF1 rejection with the saved correlation. It reports no child allocation or
additional send for unsupported policy, and still passes durable disposal and
replay. Expanded local HTTP schedules took 63.21 and 70.91 seconds respectively;
TypeScript additionally refuses an invalid reason at runtime. Positive public retry
dispatch belongs to the independent Zig worker proof above.
Rust's typed followup method passes the same installed schedule in 95.12 seconds
including clean compilation; borrowed turn/request ownership remains enforced by
its existing compiler rejection checks.
Ruby passes all four followup symbols, runtime invalid-symbol/cross-realm/expired
turn refusal, authenticated rejection and its previous lifecycle checks in
65.47 seconds for the HTTP schedule.
Java's clean JAR consumer passes typed followups, saved correlations, cross-realm
and expired-turn rejection in 76.33 seconds, alongside all prior raw/Station
and asynchronous capture-reader checks.
.NET's clean NuGet consumer passes in 68.23 seconds for HTTP, including all four
followup reasons, invalid enum values, cross-realm/expired-turn refusal and
authenticated correlated rejection, with prior cancellation/join checks retained.
Erlang and Elixir pass in 65.19 and 68.23 seconds respectively, including all four
followup atoms, tagged invalid-reason/cross-realm/expired-turn errors, saved reply
correlations and the previous immutable-reader/owner-death/join schedules.
C and C++ pass in 62.92 and 70.08 seconds, including compiled C11 callbacks,
typed C++ handlers, full-width parent identity, saved correlation and defined
invalid-reason/cross-realm/expired-turn rejection. The initial C run exposed a
C++ invalid-enum load abort; the C input now uses a checked fixed-width integer.
All ten SDKs qualify followup submission and authenticated policy refusal.
The shared `http_stage` helper freezes namespace ownership and advances one
publication step per turn. Its disk/native proof replaces the host and owner
after a committed metadata prefix, rejects a changed endpoint revision without
consuming mutation budget, resumes to a validated call and rejects retired reuse.

`just bindings::python-test` additionally runs the installed Python HTTP API
through [the shared HTTP caller schedule](https://github.com/spoke-sh/transit/blob/f769f960618e53ce10ab3f1c016dc9f489b237e3/tests/sdk/sdk_http_runner.py): a binary request
with duplicate headers, escaped Unicode target and credential references, fresh
ownership after a staging prefix, one correlated reply, prefix revocation and
reopening, owned replay after deleting credentials, and joined asynchronous
cancellation. Only one request reaches the independent TLS peer. The local
2026-09-26 expanded HTTP schedule took **52.98 seconds**, including clean wheel installation
and excluding compilation. The ordinary raw client, runner recovery and Arrow
consumer regressions also passed. Sticky replay errors report the current local
failure instead of inheriting a previous authority rejection.
The expanded schedule calls `release_http` from a scoped handler, authenticates
the correlated `HttpReleased` acknowledgement and repeats disposal after capture
cleanup. It runs without a transcript read grant or credential file and still
records only one remote request. Cross-realm and expired-turn calls reject;
independent acknowledgement fixtures preserve full-width exchange identities.
`just bindings::node-sdk-test` runs the same HTTP schedule through clean Node
tarballs, including runtime schema validation, owned request/getter bytes, native
HTTP reply dispatch and joining a delayed replay read during local stop/disposal.
The expanded 2026-09-26 local HTTP schedule took **55.73 seconds**, including
authenticated durable disposal before/after cleanup without transcript access
or credentials, with the existing client,
runner and Arrow regressions also passing. TypeScript handlers opt into the async
shared decoder through `handleHttpReply`; application codecs stay synchronous.
`just bindings::rust-sdk-test` qualifies the same binary caller/replay schedule
through installed source crates and embedded native libraries. The HTTP schedule
took **86.92 seconds** locally, including clean Rust/Arrow compilation and durable
disposal before/after cleanup without transcript permission or credentials. A compiler
rejection case proves a live HTTP reader's mutable borrow prevents another runner
operation; a delayed read finishes before the owned blocking task is joined.
The ordinary client/runner/Arrow regressions also passed.
`just bindings::ruby-sdk-test` also passes the shared HTTP schedule through clean
gems, with frozen owned strings, schema-validated port results and an interrupted
controller wait whose native read is joined during runner disposal. Its local
expanded HTTP schedule took **53.75 seconds** including gem installation and
authenticated durable disposal before/after cleanup with transcript reads revoked.
The existing
Ruby client and Station recovery/query schedule remained passing.
`just bindings::c-sdk-test` builds HTTP callbacks as C11 and a typed C++17
consumer against installed archives. The C and C++ HTTP schedules passed locally
in **57.72** and **60.78 seconds**, including clean consumer compilation, golden
request/outcome fixtures, staged upload recovery, prefix revocation, sticky
failure, copied parts and reader use after runner destruction. Both join a
delayed read during stop/disposal. Both also authenticate durable disposal with
transcript access revoked and repeat it after cleanup. C uses a separate HTK1
decoder and inline acknowledgement type, preserving its existing outcome layout;
C++ adds an explicit acknowledgement variant. The ordinary raw client and Station
schedules passed in the same task invocation. Host
allocation poisoning is implemented; fault-injected host allocation coverage
remains distinct from the native allocation proofs.
`just bindings::java-sdk-test` adds clean installed JAR HTTP callers to this
expanded schedule. It passed locally in **62.14 seconds**, including authenticated
durable disposal before/after cleanup without transcript access, immutable bytes, the
explicit application/outcome codec, prefix revocation and future cancellation
followed by joined cleanup. The independent raw client and Station recovery/query
regressions passed through their task commands as well. A cancelled read view
invalidates its local reader; native execution remains owned until disposal.
`just bindings::dotnet-sdk-test` passed the same installed NuGet HTTP schedule
in **60.17 seconds**, including authenticated durable disposal before/after cleanup
without transcript access, immutable copies, explicit typed outcomes,
revocation/reopening and cancelled task waits joined by runner disposal. Existing
raw client and Station recovery/query checks passed in the same invocation.
`just bindings::beam-sdk-test` installs both BEAM archives and exercises Erlang
records and Elixir structs. Both raw client and Station schedules passed; after
fixing a missing import in the new fixture loader, both Station and expanded
HTTP schedules passed through the task's harness in **54.45** and **55.47
seconds** for HTTP. Both authenticate durable disposal under revoked transcript
access and repeat it after cleanup. Immutable reader tokens reject stale cursor reuse; a killed waiting
process cannot silently skip a part, and disposal joins the admitted port job.
All ten SDKs now pass the HTTP fixtures, caller schedule and durable disposal
before/after cleanup without transcript access or credentials. The existing public
counter/query interoperability ring was rerun against these installed artifacts:
all ten edges passed in **255.78 seconds**, including clean consumer installation.

The 2026-09-26 Linux x86_64 worker run took **285.29 seconds**, excluding compilation.
This is local proof time, not a hosted CI or aggregate runner-minute measurement.
Machine output distinguishes sealed capture phase from the kernel outcome.

These checks passed locally on Linux x86_64 with the pinned compiler. They do not
yet qualify general public multi-call/followup APIs, managed secret providers,
every cross-service lifetime combination, all launchers
or hosted CI cost. Those remain explicit
[HTTP effects](../../handbook/reference/connectors.md) exit obligations. The shared capture
[contract](../../../contracts/STATION_EXCHANGE_V1.md) distinguishes library coverage
from protocol completeness and effect-result acceptance.

## Incremental development and workload upgrades

The local/Compose launcher proofs also build candidates without touching running
services, verify no-op updates and selected-version restart, interrupt an apply
and resume its saved target, replace Board alone, and update the counter without
replaying committed inputs. Foreground logs remain attached across replacement.
Native candidates use a different optimization build; image candidates add a
unique image label around the real executable. This proves deployment identity
and recovery mechanics, not compatibility of arbitrary edited application code.

Core tests exercise the public `runtime_upgrade` transition: scoped grants,
stale revisions/workloads, incompatible declared code/state revisions, retirement
and the work cutoff. Pending input/turn permits/effects survive the transition;
old owners and reused worker identities cannot activate or commit. Disk tests
checkpoint and trim with an unresolved upgrade, recover it, and reconcile
provider suspension after retirement without reviving execution. The optional
binding marker is omitted when absent to preserve existing checkpoint bytes.

`just test::runtime-upgrade` uses the real node/controller with a fake provider
CLI boundary. It rejects stale controllers and replacement Actor UIDs, then
simulates a completed template switch whose response is lost. A fresh controller
observes the target without switching it again. `--check` leaves protocol and
provider state unchanged. The Nix-packaged CLI extension separately tests
UID/template/suspension validation and version conflicts.

`just launchers::reference::test-launcher` uses a newly owned namespace on the
existing reference cluster. It provisions the complete stack, changes Board
without replacing the node/Ursula/maintenance/controller pods, removes an old
Board viewer-key Secret field while preserving its Transit seed, verifies direct
inspection without a viewer credential, admits input while
the Actor is suspended, and deploys a different counter image through the real
guarded Substrate API. PID and Actor UID remain stable; worker UID and activation
generation change. The queued input commits once. Authority restart and full
application stop/start preserve state, followed by owned-resource cleanup.

Qualification found that private build contexts could give the controller's Nix
store directory mode `0700`. Image assembly now sets directory/file permissions
explicitly, and controller readiness exercises the packaged provider CLI instead
of assuming a running container is functional. Reference cleanup verifies saved
template identities before deletion; Substrate refuses to delete a nonempty
atespace. Application `down` also waits for the prior worker to disappear before
another start may request a fresh activation.

The real reference upgrade and cleanup proof passed on 2026-09-24, alongside the
local suite, Compose launcher proof and focused protocol/provider/chart proofs
on Linux x86_64. These checks do not rerun or replace the separate
M1 capacity and adversarial isolation qualification. The persistent reference
launcher uses the default Kind CNI and does not claim the additional Board
firewall confinement supplied by that isolated proof.

## Service and reference evidence

`just test::service` exercises actual signed HTTP ingress, PID-scoped reads,
key rotation/revocation, slow-body deadlines, and paused/replacement workers
against disk-backed Ursula. Authority and storage restart preserve state and
revocations. This loopback proof does not establish deployment network isolation;
see the [service profile](../../../contracts/SERVICE_V1.md).

`just launchers::reference::test` runs the fixed counter via the pinned Substrate gVisor
runtime on an owned Kind cluster. A controller crash after Actor creation is
reconciled without a duplicate resource; killing the real worker preserves the
PID/Actor and rotates worker identity and ownership. Ursula and authority pod
restarts preserve state, and separate maintenance expires an opted-in process.
The sandbox probe first reaches Transit, then verifies denied raw Ursula
read/write/admin access, direct IP access, CONNECT tunnelling, and Substrate and
Kubernetes APIs. Host spoofing reaches only Transit's fixed NotFound handler.
Known credential/control mounts are absent or inaccessible. These claims cover
the configured fixed images, private trusted cluster network and pinned runtime;
they do not establish arbitrary native-handler determinism or protection against
privileged administrators. Public ingress TLS and broader runtime support remain
outside this reference slice.

## Failed application turns

Caller-reported counter overflow records a blocked head input and fences its
owner. Unit tests reject failure reports that change state or emit outputs;
signed-service tests preserve pending input across restart and permit explicit
termination. The counter worker also reports malformed application bytes as a
blocked failure. Transit does not verify the caller's arithmetic or failure claim.
Runtime reconciliation uses that durable failure to stop replacement; its cluster test also checks a
stable generation after shutdown. This bounds retries of the fixed reviewed
handler; arbitrary plugin execution and general Station restart policies remain
outside this profile.

## Capacity and deletion evidence

The [bounded capacity profile](../../../packages/zig/transit-core/docs/authority.md#finite-admission-and-control-capacity) has a
real ext4/ENOSPC proof in `just test::capacity`. Closed admissions survive restart;
accepted input is preserved, and releasing only a preallocated reserve enables
revocation, opted-in expiry, unknown closure, backlog completion and checkpoint/
trim. The recorded bounds and measured amplification apply to the specified
single-node fixture, not arbitrary disk writers, topologies or unlimited faults.

Immutable standalone payload tests add whole-stream deletion through the pinned
client. Owner/PID and current grants fence retirement; publication, explicit
deletion opt-in and permanent owner retirement are prerequisites. Disk restart
after DELETE but before outcome recording recovers from a tombstone in the
separate control checkpoint. Background service maintenance completes deletion
while preserving default-retention bytes. Late publication cannot reopen a
retired payload. This profile rejects finite owners and live dependencies;
unresolved creation cannot be mistaken for safe deletion or retried blindly.

## Authority, effects, and outbox evidence

Implemented evidence: `just test::unit` exercises request signatures, realm/PID grants,
key replacement, retry identity, ownership, stale state revisions, ordered input, and
retirement. `just test::storage` repeats competing transitions, revocation, lost
receipts, and replay across a real Ursula SIGKILL/restart, with a 100-message
backlog and a 16-record read window. Application logic is absent from the
authority and its replay path.
Further SIGKILL boundaries exercise checkpoint publication before trim, retried
trim, and recovery after prefix removal with new pending input in the tail.
Effect tests additionally prove intent validation, revocation racing dispatch,
authenticated observations, and one mailbox admission per result. Disk restart
and prefix removal preserve unknown attempts; late evidence after caller
termination cannot revive application execution. No external I/O is invoked.
The separate service proof now adds actual I/O through a trusted Zig synthetic
executor: successful result admission, pause after authorization, late response,
and executor death after remote acceptance. A fixture records exactly four
requests across these schedules; fresh executors and checkpoint/trim/restart
cause no additional sends. Closed attempts reject late outcomes, including when
the authorized executor starts its request after closure. This demonstrates the
external limit, not remote cancellation or a general HTTP connector.
Closure tests exercise both winners of the result/closure race, lost
acknowledgements, and unauthorized closure. Real disk restart and trim preserve
closed unknown outcomes and reject late observations even while the caller lives.
Outbox tests cover ordered routes, partial fan-out, denied/expired destinations,
revocation racing delivery, and cancellation of undelivered outputs. Disk restart
and prefix removal preserve pending payloads; a lost delivery receipt cannot
admit the same output twice. Replay verifies explicit admission metadata so
denied deliveries cannot masquerade as mailbox messages.
These are local single-node results, not the Kubernetes/Substrate isolation proof.

## Time and maintenance evidence

The time interface and finite-policy transitions now have executable proofs:
missing/uncertain time, rollback, delayed maintenance, permit recovery, deadline
closure, and observation-budget exhaustion. A disk-backed fixture settles a
preauthorized turn after its work cutoff, then expires its PID and trims history;
restart preserves both retirement and the time high-water mark. Time is controlled
in this fixture. `just test::service` additionally exercises Linux's synchronized
clock and a separate maintenance process: opted-in expiry, explicit cancellation
of unfinished input, checkpoint/trim while ingress remains live, and permanent
retirement after authority/storage restart. It requires the host clock to report
an error bound within two seconds; the fixture explicitly permits that bound
because a synchronized host can exceed one second between NTP polls. Controlled
clock tests retain exact rejection boundaries. Other platforms exercise explicit
retirement and cleanup without claiming a supported finite-time source.
The [deadline investigation](../../../packages/zig/transit-core/docs/authority.md#deadline-enforcement)
defines the tested acceptance-time and closure contract. A physical
storage-write cutoff at the earlier work deadline is no longer the target.

## Independent caller evidence

`just test::callers` launches the actual `example-counter` and `example-byte-log`
binaries, each importing only `transit-client`. Application-independent Zig
probes perform rejected proposals and state assertions; Python injects faults.
The counter is shared with the service and reference proofs. No test driver
executes a separate copy of application logic.
The same node binary accepts both, records opaque state and atomic outputs,
rejects stale revisions/skipped inputs/unauthorized effects, and recovers through
authority and disk Ursula restart. A proxy drops successful commit responses and
injects malformed unavailable responses on reads and commit retries;
retrying the identical pending request returns the original receipt. Replaced
activations fail locally and at signed ingress. Recovery verification does not
execute either application. `just contract::check` checks that the committed
binding schema exactly matches the public types; shared fixtures check signing.

## Physical capacity profile

The capacity proof requires Linux Docker with privileged-container support and
at least 2 GiB of free disk for its temporary regular image file. It uses pinned
Nix filesystem tools and the official Ursula image; it formats no host block
device. Its mount/loop device belongs to the owned container, which is removed
after the proof. It runs in the opt-in reference CI workflow, not hosted `just ci`.

`just test::capacity` proves the `N=256` profile against the pinned official
Ursula image on an owned 2 GiB ext4 filesystem, with a physically allocated
1 GiB reserve file. It fills only that filesystem, observes real `ENOSPC` and
Ursula's disk-pressure write rejection, and releases only the reserve. The filler
stays in place while Transit revokes a grant, expires an opted-in PID, closes an
unknown attempt, drains the unlimited PID's accepted backlog, and checkpoints
and trims. SIGKILL/restart preserves retirement, closure, and closed admissions.

The fixture uses 251 post-ceiling records. The v2 run grew WAL allocation by
176,128 bytes during control recovery; current measurements are emitted by the
recipe. The conservative bound
was 3,905 records (31,989,760 bytes plus a checkpoint) in M1;
the [M8 proof](#m8-runtime-readiness) records the current expanded bound. The 1 GiB physical reserve is
a tested envelope for this configuration/schedule, not a universal filesystem
or Ursula write-amplification guarantee. The fixture asserts control growth
stays below 128 MiB and free space remains above the 32 MiB resume threshold.
Keep one maintenance writer and bounded authority concurrency; unbounded crash
loops, unrelated disk writers, disk loss, other topologies and larger allocations
need separate qualification. An absent/exhausted reserve fails closed and needs
operator capacity recovery; it does not create expiry permission.

Completed maintenance now verifies the existing checkpoint/floor before writing.
After restart the adapter uses only GET/HEAD for that already completed intent;
it does not repeatedly publish or trim. Ursula can still change its internal WAL
during reads/recovery, so raw WAL equality is not a valid no-mutation assertion.
The fixture records adapter HTTP methods and stores measurements in the ignored
`.cache/capacity-evidence.json`.

The [core capacity contract](../../../packages/zig/transit-core/docs/authority.md#finite-admission-and-control-capacity)
defines the admission ceiling, permitted drain work, and accepted-record bound.

## M7 state resources

The bounded [state v1 profile](../../../contracts/STATE_V1.md) is qualified through
`just ci`, `just transit-board::browser`, `just launchers::compose::test` and
`just launchers::reference::test-launcher` on x86_64 Linux (2026-09-24).
`just test::capacity` also passes with the expanded 3,917-record control reserve: real
ENOSPC, control progress, checkpoint/trim and disk restart. Focused
state, unit and disk proofs were rerun after final authorization/recovery fixes.

Coverage includes:

- Core adversarial tests: atomic mutations/input/outputs/effects; uncertain
  receipts and competing revisions; stale ownership; association CAS; writer
  exclusivity and shared snapshot reads; hidden metadata/value permissions;
  revocation before commits, reads and receipt disclosure; required/optional
  expiry; full read-view capacity and reserved retirement/reclamation progress.
- [state.zig](../../../tests/runtime/core/state.zig), included in `just test::storage`: real disk Ursula,
  competing conditional appends, abandoned private preparations, lost receipts,
  SIGKILL/restart, durable view recovery, checkpoint publication/trim, and 32 live
  keys beyond the eight-entry page and 16-record replay buffer. It preserves
  unchanged values, deletes/recreates a key, permanently retires required
  dependents and reclaims opted-in data. Receipt permissions survive checkpoint
  recovery even after their view-opening records are trimmed.
- [state_api.py](../../../tests/interfaces/native/state_api.py), `just test::state`: the real HTTP/CLI boundary and
  counter executable; metadata/value grants, exact view revisions, pagination,
  changed cuts, state retention across two activations and unchanged legacy
  inline bytes. A clockless realm proves zero-age opted-in background cleanup
  and maintainer restart without rediscovering or resurrecting removed data.
- Board service/browser proofs: no application lens/configuration/API field;
  generic resource and association pages, explicit hex entry reads, independent
  disclosure permissions and filtered relationships. Existing effect, journey,
  stale-observation, safe-rendering and accessibility checks continue to pass.
- Local, Compose and reference launcher proofs: new installations provision a
  required KV resource; worker replacement, compatible same-PID upgrades, queued
  inputs, authority/storage recovery and stop/start preserve its data. Existing
  manifests retain inline-state behavior; this is not an automatic migration.

On the pinned x86_64 Linux Debug profile, fixed structure sizes are 158,560 bytes
for the complete catalog (four resources, four captured views and receipt rights),
364,848 bytes for core state, 17,224 bytes for one captured view, 7,800 bytes for
one public state page and 67,688 bytes for the Ursula replay store. These are
layout measurements, not total RSS or throughput claims. Parsing, candidate
copies and serialized I/O need additional bounded memory. Maximum record and
checkpoint tests retain the 8 KiB / 1 MiB limits.

The first larger catalog exhausted Debug stack frames in checkpoint verification.
The selected profile remains four resource identities / 32 live keys each;
large checkpoint fields now parse into allocated storage and the backend returns
an owned parsed checkpoint. The service and storage recovery proofs exercise
that path with default stack sizes. No stack-limit override hides the failure.
Simultaneous launcher builds also exposed shared frontend-output deletion;
embedded Board builds now use separate temporary output directories.

M7 does not prove an unbounded KV index, per-key TTL, writer transfer, multiple
resources in one transaction, online migration, arbitrary native determinism,
or global distributed transactions. History trimming still requires quiescent
or explicitly cancelled mailboxes and every resource's opt-in/minimum age.
Resource identity/tombstone evidence is retained permanently within the bounded
realm profile. Expiry can make data unavailable while unlimited history keeps
its bytes; it never promises erasure of external copies.

## M8 runtime readiness

M8 supplies the generic runtime prerequisites for Station. Qualification passed
on x86_64 Linux on 2026-09-24 with the pinned toolchain, including the full CI,
browser, physical-capacity, three-launcher and Substrate isolation suites. Focused
controller/caller checks and foundation checks were rerun after the recovery fixes.
Its contracts are
[authenticated inputs](../../../contracts/TRANSIT_V1.md),
[scoped delivery](../../../contracts/SERVICE_V1.md),
[catalog collection](../../../contracts/CATALOG_V1.md) and
[lifecycle controls](../../../contracts/LIFECYCLE_V1.md).

| Proof                                                                           | Evidence and command                                                                                                                                                                                                                                                                                                                                                                                                     |
| ------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Authenticated origin                                                            | Core checks authority-derived external/process/effect envelopes, replay mutation rejection and retained origin after collection. Shared `inputs-v1.json` and canonical signed command fixtures are validated by `just check`.                                                                                                                                                                                            |
| Actual caller exchange                                                          | `just test::callers` runs the counter and byte-log executables with `transit-delivery`, drops/malforms acknowledgements, checks exact retries and restarts the courier. Scoped delivery reads expose counts/sequence, not application payload. Core tests cover destination scope, revocation and terminal denial. Delayed counter activation stays within the bootstrap log bound even at debug verbosity.              |
| Sustained working catalogs                                                      | Unit and disk proofs allocate 257 outputs/effects and 65 process/resource identities while collecting eligible entries, exceeding the previous lifetime ceilings. Pending outputs, uncertain attempts, live dependencies and default unlimited retention remain protected; old IDs/results/owners cannot revive.                                                                                                         |
| Lifecycle recovery                                                              | Core tests cover lost creation/resource acknowledgements, missing required associations, scoped administration, exact failed-input retry, stale generations, suspension bounds and provider-stop/activation fencing. `tests/readiness.zig` restarts during initialization, completes it after recovery, checkpoints a blocked input, retries that head and expires a suspended process after trim/recovery.              |
| Disk/capacity                                                                   | `just test::storage` runs readiness with disk Ursula, SIGKILL, checkpoint and prefix trim. `just test::capacity` fills an owned ext4 image: at admission ceiling 256, the reserve bound is **4385 records**, with control progress and restart verified. This replaces the pre-M8 reserve estimate for the current binary.                                                                                               |
| Deployment                                                                      | `tests/readiness_client.zig` imports the public client only. Local, Compose and reference launcher tests run it against real services: queue an output while delivery is stopped, restart courier and node, reject an identical externally submitted forged reply, accept the process-origin reply and inspect generic Board evidence. The harness never delivers that output. Reference qualification also queues input |
| during a bounded logical suspension, confirms provider stop, replaces worker    |
| capacity and resumes the same PID/Actor with a fresh activation. Automatic pool |
| recycling is outside the controller's current rights and this proof.            |
| Inspection                                                                      | Core history queries preserve retained events for collected PIDs without inventing mailbox disposition. Board exposes lifecycle actions, initialization/suspension bounds and a collection warning. Generated OpenAPI/validators, API tests and the real browser suite check the shared surface.                                                                                                                         |

Run `just ci`, `just transit-board::browser`, `just test::capacity`,
`just launchers::compose::test` and `just launchers::reference::test-launcher`.
The existing `just launchers::reference::images` / `just launchers::reference::test`
proof additionally checks controller/worker loss, persistent authority/storage
restart, expiry, poison-input shutdown and actual sandbox/Board bypass rejection.
Its diagnostic check covers every remaining signing seed after removal of Board
viewer keys. Pod readiness is distinct from host-forward availability; the Zig
readiness caller retries unavailable reads without treating them as progress.
Launcher qualification uses separately owned installations and retains failure
evidence; it must not upgrade a developer's existing live realm implicitly.

The measured disk-proof structures on x86_64 Linux are: state catalog 158560 bytes,
core state 433472 bytes, captured view 17224 bytes, state page 7800 bytes and backend
store 68968 bytes. These are type sizes, not total process RSS. Catalog capacities
remain 64 concurrent processes, 128 effects, 256 outputs, four resources, four
views and 16 principals. Collection is opt-in; unlimited default history can grow
on disk. Automatic collection conservatively waits for delivered inputs to be
consumed; explicit collection can prove a retained self-contained origin earlier.
Whole-realm checkpoints require quiescence. No production throughput, recovery-time,
HA, distributed retention or principal reclamation claim follows from these proofs.
Station owns durable wait/correlation layouts, child policies, timers,
lifecycle watches, restart budgets and versioned framework descriptors.

## M20 qualification

All rows use the declared Linux x86_64 int64 Table profile, pinned Zig/Nix,
actual Station workers and disk-backed Ursula. These are focused integration
proofs, not additions to M10's hosted PR lanes or evidence of a new hosted cost
budget. The [compatibility matrix](../../../packages/zig/transit-serving/docs/compatibility.md)
separates source, transport, client and placement; unavailable rows stay unavailable.

| Proof                                     | Executed evidence                                                                                                                                                                                                                                                                                                                                                | Observed local cost                                                                                                                  |
| ----------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| `just test::reactive`                     | Independent Python/OpenSSL HTTP/SSE/RFC 6455 peers through real nginx TLS and two gateways; empty snapshot, Table progress/outcome, lost WebSocket reply with exact HTTP retry, signed resume, fences, challenge reuse, fragmented bootstrap/ping, declined compression, idle native/service revocation and full worker/gateway/node/store recovery              | Expanded native trace 18.60 s                                                                                                        |
| `just test::reactive-browser`             | Actual Chromium WebCrypto, same-origin WSS bootstrap without custom auth headers, exact HTTP fallback, incremental fetch SSE/event IDs, authenticated description digests and lossless minimum-i64 keys/maximum-i64 values                                                                                                                                       | Browser plus native trace 28.47 s                                                                                                    |
| `just test::reactive-limits`              | Four durable sessions and four held SSE responses, fifth data request refused, reserved health/renewal, idle grant revocation, validly signed future/foreign/incompatible cursors, malformed frames and close, escaped JSON member names, twelve reconnects, lease expiry without observer, and hard source expiry while the logical session lease remains valid | 106.75 s including native recovery; limits portion 87.54 s; health 0.003 s; two-gateway RSS 34,902,016 bytes against 256 MiB ceiling |
| `just test::reactive-placement compose`   | Two TLS gateways, WS command with lost acknowledgement and exact HTTP recovery, SSE replacement fence/cursor resume, physical workers/gateways/node/store recovery and publication retirement                                                                                                                                                                    | 95.81 s; 21 cold objects / 1,438,542 bytes                                                                                           |
| `just test::reactive-placement reference` | Same owned private placement with fresh worker keys/exact ownership, source/session history recovery and explicit new session after the lease elapsed during downtime                                                                                                                                                                                            | 168.88 s; 22 cold objects / 1,994,383 bytes                                                                                          |
| `just test::reactive-descriptions`        | Generated OpenAPI 3.2.1/schema-base and AsyncAPI 3.0, pinned official offline validators, shared schema parity, independent full-width fixtures and drift                                                                                                                                                                                                        | No network schema resolution                                                                                                         |

The placement rows use eight resident authority pages and an 8 MiB hot store;
their times include their local image/preparation path. They create and remove
owned temporary resources and leave the existing reference installation intact.
The reference proof is explicit operator placement, not a growing runtime controller.
Chromium trusts only the fixture certificate SPKI and grants local-network access
only to its owned loopback origin; it is a protocol harness, not a Board view or SDK.

The peer runner writes fixture-only public wire messages to
`.cache/verification/m20-reactive-trace.json`. Validate them with
`python3 -B tests/reactive_descriptions.py zig-out/bin/transit-serving-api --trace PATH`.
The independent validator checks WebSocket messages, reactive reads and the SSE
media-level `event`/`data`/`id` fields. It explicitly parses and validates the JSON
inside `data`: JSON Schema's `contentSchema` is an annotation, not an automatic
assertion. Negative controls reject unknown fields, unsupported versions and
invalid encoded content. Host JSON tests also reject quoted integers and string
substitutes for byte arrays; escaped UTF-8 and full-width identities round-trip.

Serving component tests compose actual `UnifiedCapture` transitions with Table
watch acquisition. A mutation during retained capture is not covered by the older
query basis and remains visible to a watch; later query/manifest writes leave the
marker unchanged and capture releases its source pin. Separate schedules inject a
commit at each acquisition step, empty pages, schema change and denied reads.
Lifecycle tests cover conditional attachment/subscription generations, competing
renew/expiry observations, authenticated clocks, quota, reconstruction and 128
retained session histories. These are deterministic transaction models, separate
from the native disk and physical recovery rows above.

RFC framing tests bound masks, canonical lengths, UTF-8 fragments, control
interleaving, 32-fragment/8 KiB limits and close codes. The deployed peers exercise
these mechanics through nginx. A rejected oversized frame need not have its body
read: the proof sends only its declared length and observes the close. Four held
streams and non-reading reconnect peers cannot grow an event-history queue;
M19's independent slow-write proof additionally exercises the shared finite-deadline
cancellation mechanism with an actual blocked writer.

`just check`, pinned-tool `just doctor`, component checks and description validation
passed. The M19 lifetime regression also passed in 30.74 s after the host changes:
ordered cancellation, duplicate/late timeout, finite process/wait/resource bounds
and hard expiry remain distinct. No push or `ci-clean` run is claimed here.

## M21 qualification

M21 qualifies the selected int64 Table consumers: Board's metadata-only progress
view, its explicitly submitted finite v2 query and the counter application's
bounded snapshot. These consumers share the private Zig caller, generated
runtime-validated TypeScript transport and `LiveView`; Board's inspection,
watch-control and query identities remain separate. KV/Document watches and
continuous SQL are not qualified.

| Executed proof                                  | Evidence                                                                                                                                                                                                                                                  |
| ----------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `just test::reactive-client`                    | Actual TLS/disk hosts, frozen lost-reply recovery, scoped descriptions/clock, private Origin, reserved close, metadata-only reads, denial and 40 schema-validated envelopes; 7.52 s for the clock-policy extension                                        |
| `just test::reactive-refresh`                   | Two sessions sharing one requester, round-robin progress, lost follow reply, stopped source and replacement activations, exact accepted identity, full-width namespace and entry-read-only revocation; 224.56 s initial run, 153.08 s repeated regression |
| Requester/component and frontend checks         | Four-mutation copy turns, writes during capture, dirty successors, quiescence without self-triggering, start budgets, late-candidate fencing, queued pause, startup uncertainty, independent renewal and terminal control rejection                       |
| `just test::reactive-views`                     | Real Chromium counter/Board over TLS, lost accepted upload, failing atlas plus route remount, exact recovery, complete 20-row verification with one eight-row resident page, distinct finite refresh and read-only revocation; 327.65 s                   |
| `just test::reactive-views-lifecycle`           | Shared-principal tabs, actual broken SSE/resume with unchanged sessions, pagehide/expiry, watch reset, explicit resnapshot and source retirement after displayed state; final run 89.03 s                                                                 |
| `just test::reactive-views-placement compose`   | Full consumer schedule plus worker/gateway/node/disk restart, same-result recovery and denial between complete verification and visible-page reread; 389.04 s browser / 402.90 s including packaging                                                      |
| `just test::reactive-views-placement reference` | Same extended schedule with fresh Substrate worker activations and confined gateways; 518.32 s browser / 663.06 s including packaging                                                                                                                     |

The final placement runs measured the following single observations, including
client scheduling, source observation and full verification. They are not peak
memory, latency percentiles or sustainable-rate guarantees. The visibility
measurement starts at the mutation trigger, so it includes admission before the
source commit; it is an upper bound on commit-to-visible delay in that run.

| Measurement                                     |                     Compose |                    Reference |
| ----------------------------------------------- | --------------------------: | ---------------------------: |
| Counter trigger to visible snapshot             |                    7,563 ms |                     6,223 ms |
| Finite 20-row verified refresh                  |                  126,895 ms |                   155,111 ms |
| Physical restart to authorized same-result read |                    6,289 ms |                    18,338 ms |
| Observed Board / counter JS heap                | 9,433,188 / 4,794,296 bytes | 10,397,376 / 4,637,604 bytes |
| Retained cold objects / bytes                   |            493 / 49,035,893 |             504 / 57,849,285 |

The fixture checks a 128 MiB per-page heap ceiling. The implementation retains one
visible page, one bounded candidate/verification page and one newest dirty
revision; it does not collect the complete result. Server admission remains four
sessions/service, two/caller, one active finite requester query and at most eight
selected refresh intents per explicit Follow generation. Accepted query and
clock/control history remain retained unless separately opted into retention.

Qualification exposed three lifecycle bugs: attachment recovery could consume
renewal headroom, lost HTTP replies escaped the recoverable error vocabulary, and
a known rejected renewal could loop as a disconnect. The fixes preserve exact
pending bytes, prioritize renewal using the committed clock and observe current
scope after a committed rejection. HTTP attachment observation allows ten seconds
inside the thirty-second joined host budget; logical leases remain thirty seconds.
Frontend tests cover denial/expiry/reset after rejection; the final actual
multi-tab run above passes. Failed earlier schedules are not passed evidence.

The shared `resource_read_batch` capability acquires at most eight named keys at
one current cut; serving policy/session reads and immutable publication chunks
reuse it. Root checks cover scope, signatures, stale revisions, deadline,
retirement and final-tail races. Publication still verifies ordered digests and
fresh final authorization. The unchanged `just test::publication` passed in
91.861 s with four worker kills, 64 KiB, 42 retained records, four mutations and
256-byte values. This is shared-boundary regression evidence, separate from
consumer placement qualification. M20's independent SSE/WebSocket proofs remain
protocol evidence; M21 selects SSE without copying its protocol into the UI.

## M22 qualification

`just test::grpc-server` passes independent grpcio/h2 unary and streaming calls,
pooled sequential requests, reserved control progress under full data admission,
joined deadline/cancellation, blocked credit cleanup and malformed framing.
`just test::flight-metadata` passes pinned protobuf drift and PyArrow 23.0.0
catalog/schema/Table/type/SqlInfo metadata, optional filter presence, empty
batches, all six union children and the published int64 Table schema. Package
units cover IPC boundaries and signed ticket tampering/scope/expiry. Fuze's
zero-body primitive IPC regression and compatible compute tests pass (119 tests).

`just test::flight` also passes the real native gateway and disk-backed finite
query hosts through verified nginx TLS. PyArrow checks schema/catalogs, all 41
exact int64/null rows, duplicate retrieval and exact admission retry (71 seconds
for this portion on the measured development host). Apache ADBC release 24's
Flight SQL 1.12.0 Python consumer checks native schema, rows, empty results,
count, checked sum and unprepared fallback. The independent C vtable consumer
checks the same schema/rows through Arrow C Stream and releases every handle.
The unchanged public-query recovery/authorization regression also passes.

`just test::flight-outbound` passes an independent PyArrow TLS Flight service
through the actual recorded RPC worker: request preparation sends nothing,
authorized dispatch records schema/six batches/outcome, then the peer is stopped
and its credential removed. After node/disk-store restart, the Zig Flight replay
adapter checks all 41 exact int64/null rows and complete capture without dispatch.
The adapter keeps M16's finite message/byte budgets and explicit outcome policy.

`just test::flight-faults` passes the real gateway through TLS with two separately
scoped caller mappings. It drops an accepted native reply, replaces the gateway
and verifies byte-identical signed retry and the same receipt. Pooled RPCs check
credentials independently. Malformed/unsupported requests, sequence conflicts,
foreign/tampered/expired tickets, read-only revocation after an actual batch,
interrupted duplicate fetch and released capture pins all pass. Request and
source retirement fail closed after real prefixes; gateway/worker/node/disk
replacement retrieves the same retained result. Board reads capture/manifest
provenance with query execution disabled and returns 410 after source retirement.
Projection units cover canonical keys, mismatched ownership and maximum u64
correlations/counters; Board emits decimal strings for these framework fields
and regenerates its runtime validators from the public types.

The load extension holds two native fetch reads for six seconds with an explicit
15-second native budget, rejects a third caller data RPC, and keeps current-schema
control responsive within five seconds. Gateway RSS sampled 57,794,560 bytes
under the declared 192 MiB fixture ceiling; this is not a measured peak or general
capacity guarantee. A private HTTP/2 peer grants only one byte of response credit:
the adapter sends a real prefix, admits control and closes the stalled write
within twelve seconds (five-second write budget). Subsequent fetch returns the
same complete result. Actual compressed, oversized and truncated request frames
fail before dispatch; outbound replay units reject malformed protobuf/Arrow.
TLS edge buffering is separate from this private adapter credit measurement.

The same workload passes `just test::flight-placement compose` and
`just test::flight-placement reference`, including original-ticket retrieval and
exact admission retry after workers, gateway, authority and disk store stop.
Compose measured 271.18 seconds including packaging, 413 retained cold objects /
42,821,771 bytes. Reference measured 367.00 seconds, 365 cold objects /
37,968,589 bytes, with fresh Substrate source/requester activations and restored
public grants. Both use the explicit operator-host TLS edge; reference's courier
is also operator-hosted. The reference proof checks gateway egress denial to
storage, external endpoints and provider/control APIs. Placement owns only its
isolated namespace/project and leaves the default installation unchanged.

Recovery found transient DNS loss could incorrectly stop an idle query host;
it now uses the shared unavailable classifier while preserving pending signed
bytes. A ready gateway pod also precedes port-forward/TLS reachability. Bounded
schema discovery waits for that read path without admitting another query.
Pinned PyArrow GetSchema exposes UNAVAILABLE through OSError with status detail,
which the readiness loop classifies separately from denial. Failed precursor
runs are not counted as qualification.

The unchanged public query, M16 RPC worker and fault, M19 serving and M20
reactive suites pass after this composition. The final common regression measured
378.36 / 184.30 / 12.09 / 15.45 seconds respectively for RPC worker, RPC faults,
HTTP serving and reactive recovery (excluding build time). `just check` and
`just doctor` pass. The manual Flight CI workflow registers metadata, native
clients, fault/load, outbound and Compose checks with timing artifacts; it has
not been run on a hosted runner in this work. Local costs do not replace the
M10 feedback/runner-minute budgets. Reference remains an explicit external proof.

Qualification stays finite: Table v1, declared int64 columns, read-only SQL,
pinned Linux x86_64 C/Python consumers and the documented RPC limits. Metadata
union/list/map validity does not qualify wider application types. No Flight
writes, prepared parameters, continuous streams, automatic new-query retry,
dedicated ADBC driver or production-scale throughput is claimed.

## M23 application declaration boundary

`just test::application-grammar` builds the actual `transit-app` CLI and uses the
pinned ANTLR toolchain to compare independent parse-tree models, SQL/model/visual
edit round-trips and complete-program rejection. Full-width revisions remain
canonical decimal strings. Package tests (also in `just test::unit`) exercise
allocator failures, source-buffer ownership, incompatible references and budgets.
These prove the offline boundary only; the separate native publication and
editor proofs below cover ingress and restart. The generated work-item proofs
below separately qualify the selected migration and physical placements.

Application publication owner tests add two competing operators, exact accepted
proposal recovery after owner reconstruction, atomic four-mutation activation,
revocation between chunks, process-origin rejection, invalid body/read failures,
explicit cleanup, non-owned-record abandonment rejection and seventeen retained
revisions beyond the two-body staging budget. `tests/application_contract.py`
checks independently encoded AP1 layouts in the ordinary root unit task.
These deterministic tests do not substitute for physical restart/ingress proofs.

`just test::application` now exercises the real signed native boundary with a
separately granted operator and Station worker over owned disk Ursula. It kills
three workers at chunk/activation boundaries, restarts node and disk store,
rejects saved stale-generation proposals, retries lost append/activation replies
byte-for-byte, and verifies persistent operator denial plus current resource-read
denial. Recovery uses one resident authority page. The 1002-byte interface took
20 turns, 197 point reads, at most four mutations and 256-byte values; measured
phase times were 0.907/1.660/0.405/0.917 seconds (stage/seal/publish/finish, excluding
compilation). This proves native publication recovery; the separate browser proof below
covers native HTTP operator ingress. Data migration and Compose/reference
application placements remain open.
The proof and independent grammar are explicit focused tasks, without expanding
ordinary PR lanes or claiming a new hosted budget.

The application browser package has strict type/format/lint checks and executable
Vite+ tests in `just transit-board::check`. Its generated CSP-compatible validators
reject unknown fields, coercion, unsupported component versions and full-width
identity overflow. Pure theme/diagram edits preserve operation definitions;
generation keys distinguish scope, revision, record and exact body commitment.
`just transit-board::contract` checks the Zig schema and both generated browser
artifacts for drift. Structural browser checks never replace native graph/source
validation or current authorization.

The native application proof now sends `Request.Command` uploads to the actual
`Behavior`, including a pending first half across a kill. It checks retained
denial dispositions and explicit administrator restoration. Additional owner tests
reject mixing full-body and half-chunk upload paths and prove that unsupported
program bytes cannot become an active interface. Allocation/read failures do not
become terminal caller rejections. Independent fixtures cover every command tag.

`just test::application-browser` starts owned disk Ursula, an actual application
worker and the embedded Board binary. It checks the disabled operator endpoint,
exact Origin, invalid signatures, disallowed principals and complete-program
rejection. Chromium edits SQL/Form/Canvas, reviews an exact base/digest, loses a
real admitted reply, edits the separate draft, remounts the route and retries
the identical signature. It also restores the reviewed plan after a full reload
and fresh key import without changing its original base or body. The
extended native browser sequence passed in **31.9 seconds** (excluding compilation
and fixture setup). The harness then kills worker/node, restarts disk storage,
checks the same complete published definition and denies disclosure after reader
revocation. Built-in and published definitions are distinct response variants.
This is native editor/publication evidence, not interface-generation fencing,
application data migration or Compose/reference qualification. The task remains
focused, outside the measured hosted PR budget.

The shared native signing helper also agrees with independent Python Station/v3
fixtures. Browser tests preserve one outstanding signature through export/import
and refuse altered scopes before signing. Host compiler replies use the existing
Station publication commitment; they do not invent a second digest format.

M23's declared shell now passes the real native application browser proof with
published custom routes and deep-link reload, old-client navigation replacement,
SQL/Form/Canvas recovery, fixed independent recovery route, keyboard flat/Browse
navigation, Activity/Operations, two monochrome densities, WCAG A/AA axe checks,
320 px layout and 200% content zoom. The executed browser case took 41.5 seconds
(42.2 seconds including the Playwright runner), excluding compilation and fixture
startup. Worker/node/disk restart and current read denial remain part of the same
focused harness. The Table browser case additionally drops a successful native
admission reply, unmounts the route and proves an identical retry after remount;
it passed in 22.5 seconds (23.2 including runner), then checked current revocation
and permanent source retirement without another SQL admission.

Startup failures found during this work are part of the evidence: route-split
module requests exhausted the existing handler pool, custom document navigation
was exposed to the native-read throttle, and synchronized five-second definition
and Atlas timers could starve Atlas. The consolidated static artifact, independent
static navigation and bounded Atlas read retries fixed these observed failures.
Browser proofs use the same Playwright output directory and run sequentially;
concurrent invocations corrupt trace artifacts. Source-contract guard tests reject
foreign/mixed contracts and a different Table with identical columns. The generated
application's migration and physical placements have separate proofs below.

M23 migration ledger package tests now cover independent full-width AP1/key/hash
fixtures, twenty retained step receipts, exact reapply without invoking domain
code again, concurrent proposals, changed step digests, future ordinals, revoked
operators, source conflicts, explicit abandonment and activation limits. Injected
read failure and domain failure preserve the original turn decision, and a third
domain write rejects without partial effects when the two ledger writes would
exceed the four-write budget. `tests/application_migration_contract.py` runs in
the root unit task. Migration network admission, the selected data transform and
physical deployment have separate work-item proofs below; deterministic owner
tests alone do not establish those results.

The shell/source-fencing changes also passed `just test::unified-ingress table`:
actual shell and browser, scoped descriptions, frozen retries, source/requester/
node/disk restart, prefix revocation and released source pins. The complete
focused run took 236.81 seconds excluding compilation. This is a regression proof
of the existing Table v2 path, not a new cross-schema migration qualification.

The M23 Atlas/participation extension passes the native Board query/browser
harness with three PIDs, two visible resources and one hidden resource. A newly
provisioned unowned PID has ten shared aliases plus a hidden association; two
bounded pages recover the ten visible aliases without exposing the hidden name.
Resource revocation rejects the metadata API and removes browser contributions;
restoration requires current reads. Invalid/mixed continuations reject. The
browser covers local filtering before visible summaries, per-PID continuation,
both density variants with WCAG A/AA axe checks, and the existing exact query
retry/remount/retirement schedule. The browser case took 30.8 seconds (31.5 with
runner), excluding compilation and fixture setup. This finite population proves
neither complete realm aggregation nor billion-scale rendering or throughput.

The first fixture attempt correctly failed because it tried to add associations
to an active owner. The corrected fixture declares them on a fresh unowned PID.
A missing observation position on association continuation also failed; cursors
now preserve the native position and changed cuts require rescan. No kernel
permission or fencing rule was weakened to make either proof pass.

The application browser proof also covers staging interruption, explicit
abandonment, a lost collect reply recovered with identical signed bytes, released
staging capacity and refusal to abandon an applied revision. The expanded run
passed in 52.3 seconds (53.0 seconds including the browser runner), excluding
compilation and native setup. Package owner tests cover multiple collection turns,
interrupted half chunks, exact proposal mismatch and the four-mutation bound.

The Table v1 browser additionally exports a terminal query reference, clears its
selection and resumes the original correlation under current reads without any
additional submission. It then revokes access and retires the source as before.
The expanded run passed in 33.0 seconds (33.7 seconds with the runner), excluding
compilation/setup. Shared recovery controls also type-check for v2; this test does
not establish a schema migration, different requester or different origin proof.

The M23 finite draft owner passes independent little-endian command/record and
big-endian key fixtures, full uint64 identities, malformed/trailing data,
conflicting opens, exact replay, exhaustion, closed-generation replay, twenty
retained generations, source/budget mismatch, read poison and preservation of
prior decisions. New query admission uses exactly four mutations; publication
reads correctly reject a turn that already mutated state. Foreign external and
process origins reject; corrupted stored records propagate without recording a
caller rejection.

`just test::unified-ingress table` additionally qualifies the draft host against
the actual requester/source and disk Ursula: a one-row finite query, cross-instance
identical signed retries, no reset on repeated open, exhausted-budget refusal,
closed-generation replay and revoked source access. This slice took 27.21 seconds;
the expanded full Table run took 266.30 seconds excluding compilation. It includes
the existing worker/node/store recovery and browser regression; the subsequent
Table Live browser proof below separately qualifies scheduling and saved recovery.

The neutral query-browser extraction passed generated schema equality with Board,
strict types, semantic validators, bounded response/UTF-8 handling, exact throttle
retries, no retry of uncertain/503 submissions and complete-result coverage tests.
Board's actual Table native/API/browser regression now uses the shared transport,
value validator and result reader. It passed in 265.51 seconds excluding compilation;
the draft-budget host slice took 26.58 seconds and two Board readers peaked at
34,537,472 bytes RSS. Automatic draft scheduling has its separate browser proof below.

M23 Table Live draft browser qualification is part of `just test::unified-ingress
table`: a lost accepted upload reply is saved, the browser reloads, and the exact
signed command and frozen namespace/bundle recover without replacement. Rapid
edits coalesce; two consumed native intents exhaust the explicitly opened
generation, and editing cannot reopen it. Current denial clears protected data.
The combined worker/store recovery, API and browser run measured 327.26 seconds
locally; this does not enlarge hosted PR lanes or establish interactive latency.
The scheduler's separate seven tests cover known rejection, pause and explicit
cancellation; KV/Document Live draft and distributed caller fairness are unqualified.

The M23 Table workspace suite also qualifies native authorized SQL suggestions:
case-insensitive filtering, bounded/invalid search, real compilation, current
source denial and no admission when selecting a draft. The actual browser opens
a same-result visible-page profile/chart. Its combined run measured 329.00 seconds
and two concurrent Board instances measured 35,663,872 bytes RSS. Native catalog
tests cover all eight column positions, type-aware sums and allocation failure.
These measurements cover the Table placement, not a distributed latency target.

`just test::work-items` qualifies the actual `transit-work-items` application
worker against native growing authority and disk Ursula. Nineteen rows cross ten
two-row copy turns and a complete verification pass before activation. Two worker
kills, fresh-key registration/regrants and exact generations span copying and
verification; the node and disk store restart after the first copy. Lost operator
and worker receipts retry identical bytes, and an old-key accepted proposal is
refused after replacement. Current migration revocation preserves progress;
activation keeps writes paused until explicit administrator release. The run
measured 15.75 seconds, 53 observed turns, 20 page reads, at most four mutations
and 142 bytes/value. This does not qualify generated UI, Compose/reference
placement, a distributed controller or authority transfer. Four unit tests and
independent Python command/cursor fixtures cover empty and 33-row migrations,
full-width keys/ordinals, exact reconstruction, target corruption and abandoned
Table identities. Retention remains unlimited.

The v2 Document workspace also passes the M23 SQL candidate/profile browser
checks with current denial and the original worker/store and exact-retry suite.
The full run measured 831.88 seconds (473.65 seconds provisioning), twelve rows
in two result segments, 37,576,704 bytes RSS across two Board instances and
148,158,801 retained cold bytes. Searching `count` can match Document column
names as well as COUNT; the catalog filters before its eight-result bound.
This does not enable Document Live draft or change the hosted M10 budget.

`just test::work-items-browser` now qualifies the standalone generated work-item
frontend with the actual native worker, separate publication/requester workers,
query courier, private gateway and disk-backed Ursula. The current run measured
164.79 seconds, including 15.83 seconds provisioning. Nineteen rows span three
verified result pages. The browser preserves the selected page during current
rereads, reads the canonical declaration, saves a lost accepted upload, crosses
bounded copy/verification/activation and conditional interface publication, then
reloads through gateway replacement. It retries the identical native proposal,
refuses continuation against the new contract, cancels the original upload and
explicitly admits a query over the new schema. Normal writes remain paused until
publication and explicit administrator release; old epoch commands are rejected.

The same browser checks work-item decoding, two densities, 320 px layout,
keyboard focus, axe accessibility, current read denial and empty browser storage.
HTTP origin checks and startup refusal of overlapping operator/query identities
also pass. Arbitrary external query-control frames receive a retained denial
without stopping the data owner. Per-process peak RSS was 23,080,960 bytes for the first gateway,
24,604,672 for its replacement, 10,801,152 for the node, 14,450,688 for data,
8,278,016 for publication, 13,434,880 for the requester and 8,515,584 for delivery.
These are one local run's observed peaks, not configured ceilings or distributed
throughput. `just check` passed with the new workspace. Generated-application
M23 clean committed-HEAD qualification is recorded below; this focused task does not
change the hosted PR matrix or M10 budget.

`just test::work-items-placement compose` and `reference` qualify that same
generated browser through actual isolated physical services. Compose passed in
**164.23 seconds**, including 4.54 seconds of image work, retaining 19,557,165 cold
bytes. Reference passed in **383.26 seconds**, including 77.00 seconds of image
work, retaining 18,045,191 cold bytes. These are single local measurements with
nineteen rows and three independently owned PIDs, not sustained throughput or
hosted CI budgets. Reference used the existing kind v1.37.0 cluster and pinned
Substrate revision `d277088bc1d081ef716d81dd7986d05d0a36ad3a`, in a fresh namespace.

Both fixtures stop and replace all owners, gateway, node and disk Ursula before
migrating and publishing the new interface. Compose replaces worker keys and
records fresh ownership; reference places each owner in a separate gVisor actor,
validates its ephemeral registration and grants its exact generation. Regranting
the data owner's requester-resource read rights is separate from association.
Gateway and workers have their own credentials. The private TLS edge passes
independent trust/hostname checks; storage, cold-store and Internet egress probes
reject. The reference gateway also rejects Kubernetes/Substrate control egress.
The default launcher installation is neither adopted nor updated.

The first reference attempt exposed an expired read during upload preparation.
The neutral transport now retries up to three explicitly identified read conflicts
with the same preparation request. Unit tests prove the finite limit and refusal
to apply that policy to signed submissions, changed contracts or denial. The
second complete reference run passed. No accepted identity, authority lifetime
or generation was changed to recover this read contention.

The fixture's TLS edge retains its existing 8 KiB body cap; application publication
uses the native operator, so it does not qualify 512 KiB browser operator uploads
through that edge. Provisioning and migration are trusted operator processes;
automatic growing supervision, every partial root-bootstrap failure, distributed
authority transfer and provider snapshot recovery remain outside this proof.
`just check` passed with the placement wiring; the post-contention regression and
clean committed-HEAD gate are recorded separately when complete.

The post-M23 `just test::reactive-views` regression passes against the declared
Board shell and shared query transport. It covers actual counter/Board consumers,
abandoned-session cleanup, exact uncertain query retry, complete result refresh,
pause and current read denial. The native proof took **461.24 seconds** excluding
compilation; mutation-to-visible measurements were 5.031 seconds for the counter
and 134.615 seconds for the fully verified query. Observed browser heaps were
11,474,368 bytes (Board) and 4,616,116 bytes (counter). These single-run costs do
not claim an interactive freshness target. `just check` also passed after the
read-conflict correction and parser instrumentation.

## M24 shared cursor assistance

`just test::unified-ingress table` passes the native assistance endpoint and real
Board editor against a disk-backed authorized Table, alongside the existing
finite upload, worker/node/store recovery, full coverage, Live budget and exact
retry proofs. The final combined run took **331.57 seconds** excluding compilation.
It checks source scoping, unsupported column/cursor rejection, Ctrl-Space,
whole-token replacement at an interior cursor, Tab acceptance, completion undo,
dismissal and current denial clearing. Neither editing nor acceptance submits.
The native fixture covers quoted/qualified names, typed predicates, SUM limits,
UTF-8 boundaries, comments, literals, eight-result bounds and allocation failure.
The shared browser owner tests delayed generations, one outstanding request,
contract changes, revocation and safe replacement (15 query-client tests).

The final browser fixture measured completion at **823.74 ms cold / 811.18 ms
warm**, including debounce and current authorization, with two gateway processes
using 33,234,944 bytes RSS. The [console fixtures](interfaces.md#m24-console-qualification)
exercise the same parser, authorization and cursor-assistance contract through
an actual terminal for Table, KV and Document. These single-run measurements
establish evidence for the selected fixtures, not a completion latency target.

The first M23 clean-checkout run at `ac287122ea1d` passed core, growth,
experience, launchers and the earlier binding tasks, then stopped in the Node
SDK source tests. A query bridge parameter property was unsupported by Node's
strip-only TypeScript loader. The SDK now uses explicit fields and enforces
`erasableSyntaxOnly`; all ten source scope/runner tests and TypeScript checking
pass. This correction does not turn the incomplete clean run into a pass;
final clean qualification is recorded below.

The retry at `a3f1733c6423` and a simultaneous console proof encountered a full
61 GiB `/tmp` tmpfs. Compilation and the console's private recovery write failed
with `NoSpaceLeft`; Ursula cold storage also refused writes. No run is counted
as passed. Clean checkouts now default to `/var/tmp` (configurable with
`--work-root`) to separate build outputs from short-lived storage fixtures.
The two owned failed checkouts were removed after preserving their CI evidence.

The subsequent disk-backed clean run at `0d671aa` passed core, growth, experience,
launcher and foreign-binding lanes before failing the Python public-runner
expiry setup. Its two-second work window could expire during the seven native
provisioning operations. The fixture now declares a thirty-second window before
spawn and still waits beyond that exact accepted cutoff plus the admitted clock
uncertainty before asserting retirement. No accepted lifetime is extended.
`just bindings::python-test` passes with this correction. The incomplete clean
run and its evidence remain at `/var/tmp/transit-ci-ftq9vsk2`; it does not satisfy
the final clean gate.

The next clean run at `8fefb1c` passed all four non-binding lanes and the
cross-language, Python, Node, Rust and Ruby SDK tasks before the C/C++ runner
harness raised `UnboundLocalError`. Its Document command branch shadowed the
ordinary codec-fixture path. The paths now have distinct names; this changes
only fixture command construction. The failed run is retained at
`/var/tmp/transit-ci-92t7owi1` and remains incomplete. Final qualification must
execute every ordinary lane at one corrected committed revision.

## M24 local server qualification

`just test::server` passes the Linux `local_table_v1` core lifecycle proof in
**29.12 seconds** in the final fault run, excluding compilation. The actual supervisor launches native
MinIO and disk Ursula, authority, maintenance, source, requester, courier and a
separate gateway with an empty `PATH`. A separately launched console discovers
the empty declared Table and reads a verified `COUNT(*) = 0` result through that
gateway. No example data, shell, Python launcher or source checkout participates
in the running service neighborhood; Python and Docker extract/setup the owned
test fixture only.

The proof rejects an ordinary start without installation state, concurrent
managers, repeated initialization, missing WAL/cold directories and a conflicting
listener. It preserves the same accepted provisioning identities through normal
shutdown, manager SIGKILL and automatic source/node/store replacement. A fourth
role failure exhausts the invocation's three-restart budget. A Linux test
subreaper verifies joined children after manager loss; the implementation itself
uses kernel parent-death handling, fresh worker keys and exact native ownership.
Assertions check increasing generations, different public keys, retained activation
markers and the original verified query after recovery. A SIGSTOP child exercises
the timed SIGKILL path; pipe readers join before their handles close. A real pipe
unit proof drains 2 MiB while retaining only the configured 64 KiB log prefix.

Early attempts exposed a directory `fsync` descriptor issue and HTTP target use
after request-body parsing invalidated its memory. Both were fixed before the
passing run. The fixture now selects an explicit query namespace, waits for
verified completion and sets socket reuse when testing an occupied listener.
`just test::server-faults` additionally passes interrupted persisted provisioning,
exact receipt recovery, wrong caller-key denial, unchanged native status/body,
forbidden identity headers, oversized bodies, four stalled data requests with
reserved control, executable hash mismatch and provider rollback refusal. The
additional schedule took **12.96 seconds**; health took **3.00 ms** under data
pressure and gateway sampled RSS was **9,035,776 bytes** (64 MiB fixture ceiling).
Rollback is a negative test against the persisted observation floor, not evidence
of a supported snapshot restore or a global latest-history oracle.

`just test::server-capacity` passes in **16.61 seconds** after fixture setup.
It uses one owned 2 GiB ext4 image mounted inside an isolated privileged test
container, with native service processes running as the unprivileged host user.
After accepting a query, a filler leaves 4 MiB metadata headroom and a separate
32 MiB allocation proves actual ENOSPC. A preallocated 512 MiB reserve is released
with the filler before restart. Control attempts and shutdown remain bounded;
ordinary recovery preserves provisioned identities and completes the original
query using its independently persisted console record. This is the selected
capacity fault schedule, not a storage throughput or zero-free-byte guarantee.

`just check` passes with the final server and console implementation. The final
M23/M24 committed-HEAD clean gate also passes, as recorded below. These focused
tasks do not change M10's hosted CI budgets.

### Local gateway host alias checks

[Issue #11](https://github.com/spoke-sh/transit/issues/11) adds the local host policy
described in the [server guide](../../../apps/transit-cli/docs/server.md#local-names-and-ssh-tunnels).
`zig build test-cli-lifecycle` includes case-insensitive exact authority matching,
port separation, DNS-label/IPv6 syntax and the eight-entry/200-byte bounds.
These tests reject wildcard, URL, userinfo, control-byte, suffix and malformed-port
inputs without resolving configured names through DNS.

`just test::server` reads the actual ready record's gateway URL/effective hosts
and performs a `localhost` HTTP request. Independent socket requests cover the
numeric/default name, uppercase hostname, wrong name/port, missing or duplicate
Host, malformed Host and unchanged Origin/forwarded-identity rejection.
`just test::server-faults` adds explicit developer names and a different forwarded
port, refusal of invalid policy before installation, recovery of the same
installation with the same policy and configuration-identity refusal after policy
drift. Its existing native denial, pressure, joined shutdown, interrupted
bootstrap and provider rollback checks remain required.
`just test::server-applications` checks the same default gateway authorities and
ready fields while retaining the version 2 application management profile and
its installation/replacement/recovery checks.

The forwarded-port proof sends the exact Host an SSH tunnel preserves; it does
not provision an SSH daemon or change the server's loopback-only listener.
The application-serving Origin policy and console endpoint policy are separate
and unchanged. Existing binary/configuration identity guards remain in force;
these tests do not qualify a runtime upgrade of older installations.

## Direct watch selected-role recovery — 2026-10-24

`nix develop --command just test::authorization-serving` passed against native
local storage and a direct Table. The restricted caller reads a private snapshot
without raw process/resource inspection. The fixture verifies signed-proof
integrity, exact control recovery, credential rotation with gateway replacement,
SET membership revocation, Table SELECT revocation, SSE/WebSocket terminal denial
and denial after a further gateway restart. The gateway's own scoped Table read
grant does not substitute for its original viewer's current permission.

The completed run's first snapshot took 0.195 seconds and gateway VmRSS was
20,422,656 bytes; these are finite-run observations, not latency or resident-memory
guarantees. Earlier migration attempts failed on stale fixture administration
sequences, an owner inspection assumption, a missing gateway Table read grant,
and the fixture's numeric encoding of the current decimal-string cursor. They
provide no passing evidence. Report: `.cache/verification/authorization-serving.json`.
The schedule does not qualify browser reload or every deployment placement.

## Native worker contention and exact recovery — 2026-10-25

Serving, Work Items and Station ledger workers now use the shared client's
ordinary-contention classification. A contended native command retains its
original signed identity; a contended read can discard only an unsubmitted
private proposal. Stale credentials, conflicting retry identities and fences
retain their distinct handling. The authority's bounded CAS reprepare contract
and shared definition are unchanged.

The serving proxy injects HTTP 409 `Conflict` before dispatching the ingress
worker's first `open_view`, then verifies byte-identical recovery. The unchanged
worker exits on that injection and the schedule fails. With the fix,
`just test::reactive-views` passes its full native browser schedule in 387.36
seconds, including exact query retry, bounded full-result verification, finite
refresh and current denial before disclosure. Its observed mutation-to-visible
time is 9,827 ms and query-refresh-to-verified-visible time is 57,518 ms; these
single observations establish no latency distribution or performance target.
An intermediate fixture attempt batched row setup despite the one-active-command
policy and failed; restoring sequential setup yields the complete pass.

`just test::work-items` also injects and verifies exact recovery of the first
contended worker command. It passes in 88.52 seconds with 19 rows, 242 turns,
at most four mutations and 244 value bytes per turn, 81 inspected pages, nine
transport disconnects and one lost direct admission reply. Its original worker
replacement, node restart, receipt and fencing assertions remain in the run.
The complete `just test::station` recovery/services/lifetime task passes with
the ledger change, but does not inject this contention schedule.

The subsequent `nix develop --command just check` completes contracts, diagnostic
checks, units, CLI/console checks, frontend checks and the handbook build. These
working-tree results do not establish the separately running reference-placement,
139-resource growth or committed-HEAD clean-checkout gates.

## Direct browser setup and clock contention recovery — 2026-10-25

The clock observer now also retains its exact pending native command after an
ordinary `Conflict`, using the shared client's classification. The browser proxy
injects separate pre-dispatch conflicts for the ingress worker's first
`open_view` and the running clock observer's first `send`; both must repeat their
original bytes. Administration before observer startup cannot satisfy that check.

`just test::reactive-views` passes the complete native schedule in 258.27 seconds
with both exact-retry assertions. The 19 additional rows for the browser's
20-row query are now prepared by the installer through one public direct bulk
operation. Its saved intent/reference, original operation ID and authoritative
matched/affected/live counts are checked. Application-command mutations before
and after this setup, lost query submission, complete result verification,
refresh, pause and current revocation remain exercised. Single-run observations
are 5,558 ms for counter mutation visibility and 45,410 ms for verified refresh;
no matched performance comparison or latency distribution is established.

Reference attempt 10 used the prior sequential application-command setup. Its
workers stayed alive, but operation 117 exceeded the 30-second outcome wait
amid authority contention. It is a failed schedule, not qualified throughput.
The new direct batch setup removes those 19 incidental application invocations
from the browser schedule and restores the original 120-second stage handshake.
It does not qualify the failed repeated-command workload under concurrent browser
polling. The first native batch-setup attempt failed on a compilation capacity
refusal; bounded retry of the same action now handles only that known capacity
response, without re-preparing dispatched work. The complete native pass above
includes the corrected fixture. Reference placement and clean CI remain open.

## Blocked direct caller observation budget — 2026-10-25

The clean experience lane at `2daa4615b54758c0c6e6d85efcaa627cefd5a293`
passes its first six tasks, including the previously failing installed Table
and namespace lifecycle schedule. The subsequent direct-fault task fails after
247.42 seconds with `No direct execution attempt`. Its caller output was
discarded, so that assertion alone does not identify the underlying failure.
Adding failure-output capture and repeating the same schedule with the same
committed binaries records `SqlOutcomeUnknown` from the second INSERT caller.
The original request remains uncertain; the test does not resubmit its SQL.

The fault fixture waits up to 60 seconds to observe a direct execution binding,
then deliberately kills the waiting caller. It now selects a 120-second client
request budget so the CLI's default 30-second admission-discovery budget cannot
end the caller before that observation window. The 60-second observation bound,
90-second terminal wait, server deadlines, operation identity, recovery and
cancellation assertions are unchanged. Failed caller output is retained.

The focused Python fault schedule passes with the committed runtime binaries
and this fixture change: blocked Table and namespace execution preserve control
and reads; killed callers and abrupt restart retain the original binding;
resumption applies exactly once and cancellation remains terminal after restart.
This focused result does not replace the complete clean experience rerun or
establish that default request budgets meet an interactive latency target.

## Stalled-log HTTP admission schedule — 2026-10-26

Hosted experience run [40246276730](https://github.com/spoke-sh/transit/actions/runs/40246276730)
fails `test::observability` when the malformed-request producer receives
`503 HttpCapacity` instead of its expected 400. The unchanged rebased fixture
passes locally, so this is not evidence of a persistent stalled logger. The HTTP
listener can flush a response before its worker releases its bounded request
slot; a one-CPU client immediately submitting more requests can observe that
transient admission limit.

The fixture now requires sixty completed malformed requests within five seconds,
retrying only explicit `HttpCapacity` responses. Other responses still fail. The
actual full unread pipe, incomplete-header deadline, signed control command and
exact repeated receipt assertions remain. Persistent admission exhaustion still
fails the finite fill budget. `nix develop --command just test::observability`
passes after this fixture correction; the hosted lane must still be rerun. No
listener limit, telemetry behavior or accepted-work retry policy changes.

## Debug decimal argument alignment — 2026-10-26

At `17b57e1ee`, the existing file-query rejection of JSON `1.234` under a nested
`DECIMAL(4,2)` schema crashes instead of returning the inexact-value diagnostic.
This reproduces the [hosted growth failure](https://github.com/spoke-sh/transit/actions/runs/40262338677/job/121377263590).
GDB identifies a `vmovdqa` load of the `i256` coefficient from `rbp + 16`, an
address aligned to 16 bytes but not the instruction's required 32 bytes. The
pinned compiler is `0.17.0-dev.2267+48abf1a34`, running Debug on Linux x86_64.
Smaller arithmetic and rescaling callers pass unchanged; their different call
layouts do not reproduce this failure or establish a broader compiler diagnosis.

An isolated archive of that baseline, changing only `rescale` to `inline fn`,
passes all 190 file-query cases. Commit `27a39d544` applies that change on the
merged selected-segment source. Inlining removes the affected wide-argument call
boundary while preserving checked arithmetic, precision and rounding behavior.
It changes no logical, wire or stored definition. On that committed source,
`nix develop --command just test::fuze-types test::file-query` passes the
independent type fixtures, all 20 type tests and all 190 file-query cases. The
file proof retains its inexact rejection, cancellation/cleanup assertions and
192 MiB input under a 96 MiB address-space limit.

The [source-specific record and compressed logs](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/decimal-rescale-2026-10-26/report.json)
retain the failing run, debugger observation, isolated control and committed
checks with hashes. These focused passes do not complete the repository/clean
lanes or attribute the earlier anonymous hosted unit SIGSEGV to this stack.

## Browser prerequisites and native reactive cutover — 2026-10-26

The runtime candidate at PR head `e550f4ed5`, tested as merge `d423d50fe` in
[hosted run 40304759291](https://github.com/spoke-sh/transit/actions/runs/40304759291),
completes core (28 tasks, 3,454.32 seconds), launchers (2, 696.03), experience
(13, 1,791.31), bindings-1 (17, 7,077.89), and bindings-2 (5, 4,544.12).
The SDK lanes include Python, Node, Rust, Ruby, Go, C/C++, Java, .NET, Erlang/Elixir,
shared native/port, interoperability, authorization and recovery checks. The first two browser tasks also pass. The combined
experience/browser job fails when the HTTP task cannot find MinIO, before its
workload executes. Growth subsequently completes all 39 tasks in 11,119.35
seconds; its downloaded artifact and raw job log are retained in the same bundle.

Commit `0496e0411` supplies the already pinned MinIO derivation and the Python
gRPC/protobuf peer dependencies to the shared CI experience shell. There is no
lockfile or upstream-version change. Doctor, experience/bindings shell selection
and the complete HTTP and gRPC browser/worker tasks pass; the latter tasks take
1,050.41 and 634.38 seconds, including compilation. These are separate local
observations, not a combined hosted job duration. The experience/browser outer
cap is 120 minutes in `6ee9e0583`; individual proof budgets remain unchanged.

The independent reactive fixture still called an external store's stop/start
methods after switching to native local persistence. Commit `db7d50165` reopens
the same node-owned WAL/object directory. Reprovisioning native process rights
retires the original private role, so the fixture first proves source denial,
then explicitly restores database CONNECT, schema USAGE and Table SELECT to
the new role. Chromium independently signs the current subject-proof envelope
with its observed credential epoch and explicit command role. The complete
protocol/browser task passes in 33.56 seconds and live views in 300.91 seconds.
Intermediate fixture failures remain in the bundle, including an incorrectly
scoped diagnostic read and the superseded browser envelope.

The first shared-tab lifecycle attempt fails during offline recovery with
capacity refusals and expiry while the full repository check also runs. An
isolated control passes recovery, reload/closure, rotation and reset, then fails
the retirement diagnostic assertion: protected rows clear, but current denial
after native admission preserves the original pending receipt. That result is
not a rejected control. Commit `ed5491ada` checks both admission orderings and
requires pending-receipt recovery to remain available with replacement Follow
disabled. The complete focused lifecycle schedule passes in 226.97 seconds,
including compilation. Neither pass establishes the earlier capacity failure's
cause. Runtime authority, session limits and deadlines are unchanged.

Full `just check` passes at `6ee9e0583`; Board formatting/lint checks pass after
the test-only correction. Committed-HEAD clean launchers at `61a3a5e79` passes
in 567.84 seconds. Clean browser at `ed5491ada` passes embedded Board in
392.66 seconds, then fails query-browser in 190.01 seconds after its protocol and
injected-recovery checks. The UI correctly clears an association continuation
on `QueryExpired`; the test assumed the observation cut stayed current while
workers advanced it. The corrective browser schedule verifies that exact conflict,
uses the existing explicit **Refresh participation** action, and still requires
a successful single-PID page before continuing. Other errors remain failures.
The corrected full task passes in 291.33 seconds and executes the stale-cut
recovery branch before the original query, exact-submission, revocation and
source-retirement assertions. Runtime inspection and the overall proof deadlines
are unchanged. A new complete clean browser lane remains required. Earlier
queued browser controllers did not execute after focused failures. One isolated
attempt stopped before testing on a missing cached Nix derivation. Subsequent
local commands inherit `eval-cache = false` through nested shells without
changing source or pins.

The [source-attributed records, failed controls and hashed raw logs](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/lifecycle-browser-closeout-2026-10-26/report.json)
retain task exit codes, source patches and downloaded hosted artifacts. Earlier
[installed SQL failures](catalog.md#installed-table-qualification-and-original-outcomes--2026-10-26)
remain separate failures; subsequent diagnostics and hosted passes do not
identify their historical causes. Final combined qualification and acceptance
reconciliation remain open.


## Encoded visible-candidate prefixes — 2026-10-26

The focused TSEG suite passes **39/39** tests with `filteredCandidates`. An
owner-supplied page admits at most 1,024 unique physical ordinals and retains its
logical traversal order. Tests reverse physical order to change the first
semantic failure, omit a failing row, stop after one matching row before a later
error, preserve conflict/type-error details in ordinary projection, and reject
duplicate/out-of-range candidates before I/O. A zero-match limit reads no payload;
a zone-map-pruned page reports its complete candidate count without claiming
complete-source coverage.

Selected-prefix reads still reject corrupt encoded pages. Allocation-failure
sweeps cover both full-group and candidate-prefix outputs; copied payloads and
sorted physical result indices retain their owned lifetimes. Diagnostic
inventory/mapping, verification-catalog, formatting and documentation checks
pass. These component checks do not establish live Table visibility selection,
filtered wire continuations, SQL lowering or final authorization for an encoded
predicate path; those remain with the integration owner.

## Filtered source ordinals in batch execution — 2026-10-26

The focused physical batch/oversized/LIMIT suite passes **51/51** tests. A sparse
source supplies rows at original positions 4 and 19, with terminal coverage 23.
Ordered SUM overflow reports row 19 across compute capacities 1, 2, 8 and 256,
ahead of a deferred predicate failure at row 25. Without that earlier overflow,
the original predicate failure wins after the acquired prefix. Empty filtered
results retain complete source coverage; LIMIT one retains only position 4.
Regressing/zero ordinals, insufficient terminal coverage and a foreign failure
plan reject. A held 8 KiB row executes under the unchanged 4 KiB compute budget
and preserves the next row's original failure attribution.

Diagnostic mapping/error/outcome, verification-catalog, formatting and
documentation checks pass. Source hooks do not establish wire continuation or
SQL filtering support; their source owner must validate exact coverage and
current authority. The instrumented broad service retry still times out during
history replay after one complete eight-transaction pass; remaining replay and
later service phases are unproved by that run.

## Verified policy-page reuse and native setup diagnostics — 2026-10-26

The native engine adds a bounded eight-entry cache of owned membership/grant
scan pages. Complete immutable root, namespace/identity range and exact cursor
select an entry; changing the root invalidates the cache. Ordinary data scans
cannot populate or evict it. Every hit still passes typed decoding and the
authorization evaluator, including its record/vertex/depth limits and current
publication/disclosure fences. No stored format or permission decision changes.

The complete core suite passes **125/125**, including 19-record continuation,
exact minor/major/namespace isolation, empty-page replacement/removal, retained
root switching, 80 distinct range lookups within fixed residency, failed/corrupt
reads and rejection of unflushed candidate scans. Warmed evaluation returns the
same decision and charged record count; a one-record-short budget still rejects,
and replacing the active grant at another root immediately removes permission.
The fixed scan-cache value is asserted smaller than 140 KiB on the test target.

The complete local backend suite passes **25/25**, including signed block reads
followed by revocation after disk restart. `just test::authorization` passes its
five-restart signed native schedule: private revocation visibility, SIGKILL and
lost replies, original admission constraints, scoped/stale inspection cursors,
credential rotation and exact receipt recovery. Diagnostic inventory, mappings,
inferred boundaries, verification catalog, documentation links and formatting
checks pass before subsequent Table-root work begins.

A diagnostic `strace -c` of the earlier frozen 16-turn/16 KiB native setup counts
476,762 system calls, including 151,352 `openat`, 81,577 `preadv` and 5,686 `fsync`
calls; owner counters report 20,004 index misses. A separate four-case setup
comparison under the unchanged 128 MiB process ceiling completes independent
value/count/digest checks. It compares the earlier `b85a0a076` frozen binary with
the candidate at `b818156c0` plus the policy cache; it is not an isolated matched
revision or percentile study. Its raw report is
`/var/tmp/transit-m2-policy-pages-comparison.json`.

| Native turns | Earlier index misses | Candidate index misses | Earlier / candidate wall seconds |
| --- | ---: | ---: | ---: |
| 16 | 20,004 | 2,278 | 67.8 / 63.2 |
| 64 | 81,227 | 11,853 | 273.1 / 293.5 |

Read work falls in these fixtures; elapsed time does not improve consistently.
The shared host runs other tests and benchmarks, and native setup still stages
many small immutable objects with separate durability barriers. These single
observations do not close the earlier full-growth timeout, establish latency
percentiles, or qualify final committed-HEAD clean CI.


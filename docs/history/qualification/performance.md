# Performance experiments: qualification history

[Archive index](README.md) · [Tests](../../../tests/README.md)

Measured storage, query and runtime workloads with their source-specific limits.

These records preserve their original dates, sources, failures and limits. They
do not define current interfaces or qualify later changes. Commands and then-open
work describe their recorded source; use the [task reference](../../../tasks/README.md)
and [test index](../../../tests/README.md) for current navigation.

## Storage work per verified Table read — 2026-12-23

All nine SELECTs immediately after an INSERT, UPDATE or DELETE replaced
an idle snapshot and caused 48–57 syncs each. The 23 SELECTs that borrowed
a current snapshot caused none. These figures count requests at the local
filesystem boundary. They cannot establish media cost or a latency improvement.

### Installed attribution

The [fixture and driver](https://github.com/spoke-sh/transit/tree/7f79b54a242750101e15472113eef7497c02f6b8)
ran the [three-cycle schedule](../../../tests/performance/README.md#attributing-storage-work-to-a-table-read)
on physical NVMe ext4 under Linux x86-64. The machine had 48 logical CPUs
and 121 GiB of memory. Each fresh installation used four CPUs, default pages,
synchronous durability, a 10 ms query worker interval, one persistent local
console, one mutation per case and two warm reads. OS caches remained intact.
The pinned shells supplied Zig `0.17.0-dev.2267+48abf1a34` and Python 3.13.15.
The ReleaseSafe diagnostic build took 654 seconds. Disk admission took
2,305 seconds for counting and 167 seconds for confirmation, outside
statement timing. The host was shared throughout.

Each installation verified all 159 statements. For `items`, the driver
checked empty completion, the row (1, 10) after INSERT, (1, 100) after
UPDATE, unchanged and absent updates, empty completion after DELETE and
the absent delete. JSON readback and the original matched/changed counts
agreed. All 33 Table reads finished in execute and closed their results
without another fetch. The second installation additionally checked
all 33 cuts against the original owner's signed pin status and snapshot.
Those extra calls are excluded from the following measurements.

| SELECT case | Foreground syncs in cycle order | Bytes written in cycle order |
| --- | --- | --- |
| First empty read | 48 | 30,719 |
| After INSERT | 48, 51, 51 | 34,135, 36,578, 37,315 |
| After UPDATE | 48, 51, 57 | 34,115, 36,777, 41,345 |
| After DELETE | 48, 51, 57 | 30,616, 33,126, 37,326 |
| All 23 unchanged borrows | 0 each | 0 each |

The first read inspected the cache slot, staged its record, bound a token
and acquired a pin. Each replacement made one release, stage, progress
update and acquisition. Repeated reads retained the same handle and
`changed_lsn`, including across no-op mutations. Authorization observations
and scans still ran. The [test fixture](../../../tests/interfaces/installation/ReadWork.zig)
assigned work by request scope across both the response task and file
barriers. The independent placement counts bounded the dispatch totals.
There were no unassigned writes, failed local dispatches or missing children.
Background work across the 159 statements included 210 file syncs and
95 directory syncs. None of those syncs fell inside the nine replacement
statements.

| Owner during replacement | File syncs per read | Directory syncs per read | All nine reads |
| --- | --- | --- | --- |
| Allocation journal and markers | 13–16 | 8 | 199 |
| Immutable objects and descriptors | 10–16 | 8 | 182 |
| Table WAL | 4 | 2 | 54 |
| Catalog WAL | 2 | 1 | 27 |

The same 462 syncs grouped by request comprised 9 per stage, 12–15 per
progress update, 12–15 per release and 15–21 per acquisition. The median
owner intervals were 45.8, 70.7, 62.3 and 68.2 ms respectively. Each
median admission and response delivery interval was below 7 microseconds.
The intervals include instrumentation and waiting. They do not partition
device latency. Each replacement submitted 23,133–30,286 logical bytes
and wrote 30,616–41,345 bytes through 29–38 write requests. Heap allocation
counts and device traffic were unavailable.

The first attempt at [the response boundary](https://github.com/spoke-sh/transit/tree/3393bf365a510cc20457918dd7e4677a8889841d)
correctly rejected the first empty SELECT. It observed cache acquisition
but all 48 syncs were unassigned. Propagating the scope into the
[client response task](../../../packages/zig/transit-client/src/root.zig)
closed that gap. The final verifier also requires explicit slot inspections,
joined work and storage observations for every acquisition.

### Decision for the next experiment

Allocation tracking and object publication accounted for 381 of 462 syncs.
Test whether the recovery record and progress update can share a bounded
publication batch. No individual barrier has been shown redundant.
[Staging](../../../packages/zig/transit-sql/src/ReadCache.zig) currently
persists the original owner before pin acquisition. A candidate must preserve
that ordering, the revision check, current authorization, creator fencing,
retention and recovery after a lost release, update or pin reply. Kill the
owner at each boundary and verify the original handle or its recorded
closure before comparing costs. Keep the current sync order until those
proofs and the [matched controls](../../roadmap/03-live-storage-and-sql-cutover.md#repeat-the-installed-control)
are available.

### Ordinary controls and provenance

The [unchanged merge](https://github.com/spoke-sh/transit/tree/5a8683af868c131c3e0cb71cc58fe8ba8cf1365d)
passed `server-direct-tables`, `server-direct-faults` and
`direct-table-maintenance` before the paired controls. Both mutation runs
completed 21 mutations
and 15 reads with no unknown outcomes. Median unchanged UPDATE times
were 212.7 and 200.6 ms. Each ordinary console run used five fresh
installations and 15 cycles per installation. Both missed the 99.6 ms
read-after-change budget. Independent reassessment of each original set
of transcripts reproduced its report exactly. Disk admission for mutation
and console took 65 and 1,175 seconds in the first pair, then 194 and 70
seconds in the second. These waits are excluded from the measures below.
The host was not reserved. P0 and P4.2a remain open.

| Ordinary measure | First run | Second run |
| --- | --- | --- |
| Fresh readiness (ms) | 11,908.931 | 11,910.364 |
| Fresh first verified result (ms) | 12,314.002 | 12,239.405 |
| Median retained readiness (ms) | 1,504.938 | 1,504.78 |
| Median retained first result (ms) | 1,807.301 | 1,812.958 |
| Refresh read (ms) | 293.0 | 291.0 |
| Warm read (ms) | 18.0 | 18.0 |
| Peak PSS (bytes) | 1,298,777,088 | 1,295,955,968 |
| PSS growth ratio | 1.1536 | 1.1443 |
| Missed budgets | 47 | 46 |

Private records in `.cache/milestone3/read-APX1jPsK/` include `inputs`,
the original control transcripts, independent reassessments, failed
attempts and `build3/` reports. The ordinary and diagnostic executables
and drivers have distinct identities.

| Input or output | SHA-256 |
| --- | --- |
| Ordinary mutation executable | `2a37127b242368573397dc62dd3528ab22634333dbfcf698c09baf80687ef4fd` |
| Ordinary console executable | `dde3d5a604802c74464ccc8d0b863c8954696e81817f3cc39ed8dbba23998832` |
| Diagnostic executable | `83f0e98df21034e3efd654fe26608210eda55b10ba2fad999f459cef0d2dc2e1` |
| Diagnostic console driver | `f3419554ca85843a9fbbc73050ae3db2915818b5f68039749a8cd78f45c17e7e` |
| Attribution verifier | `2801dc4ebc6acc430c9ee638ad0a52d23f90884a1187428052426191b4efd70e` |
| Statement driver | `659fa86ded3a67d5bc775b91e2e6b0c0b0b6b52910e9fff2afd84e82a31d06d1` |
| Work counts | `12669e029d4a96d41b080ab95b1d9109d4d2eba6e30863649b37a9ebc0f009ff` |
| Signed confirmation | `7c9a0c354737f665581bf6ad0bf163169129e78b11d8e777c0c8c9ad3ad3634d` |

| Ordinary mutation driver | `143ebd2db7bf3a5d34a3eb8b3979ae51989c3b49017c040626146c5033a892be` |
| Ordinary console driver | `fb1223c2eca51603cb001bc388828a8c187935b952f925f9b29d23f0cc9890ac` |
| Console budgets | `d3fcbdc583e6e445d9c840aa7e51b91712597242aa28bc13e0b51d7fe8f3db67` |

## Batched transactional Station comparison and 12-profile Stream/Queue baseline — 2026-11-18

At clean committed source `8dc5df3e1d88f527add7e02755658dacb909665b`
(`dirty: false`, shared definition
`06091bff7096eeaceb3fc0d62bc0aa0d1bc184b20c3b275df74e8c93bf8b13e5`), the
batched private transactional Station runner and the complete 12-profile
[Stream/Queue baseline](../../../tests/performance/storage/log_runtime.md) pass
sequential isolated ReleaseSafe runs with three warmups, twenty measured
iterations and independent restart readback on the 48-logical-CPU Linux host.

### Batched transactional Station comparison

The private runner stages and executes its buffered KV mutations, replay Stream
entry, output Queue intent and input Queue ACK in one `write_batch` transaction
publication, derives `actor.control` KV revisions without post-write readback,
reuses workspace `TableReader` schemas across same-basis reads, and pairs with
stripe `StreamPartition`/`QueuePartition` `RecoveryState` hints and two-slot
resident Stream/Queue owner pools. All 23 turns and both `SIGKILL` restarts pass
with principal replacement (`1018`) and zero recovery handler calls:

| Run | Source | Median | p95 | Range | Client allocations | Client remaps | Peak live client bytes |
| --- | --- | ---: | ---: | --- | ---: | ---: | ---: |
| Private runner, compact client (Nov 12) | `b24c048d2` | 12,015.7 ms | 19,272.0 ms | 4.53–20.22 s | 27,836 | 10,289 | 18,389,712 |
| Native control (Nov 18) | `8dc5df3e1` | 70.1 ms | 93.6 ms | 58.3–99.3 ms | 745 | 918 | — |
| Private runner, batched turn publication (Nov 18) | `8dc5df3e1` | 6,018.2 ms | 8,355.6 ms | 2.99–8.67 s | 11,543 | 1,620 | 13,829,735 |

Across twenty measured turns, median turn latency drops by **49.9%** (~2.0×
faster), p95 drops by **56.6%** (~2.3× faster), client allocation count drops by
**58.5%**, remaps drop by **84.3%**, acquired backing bytes drop from
`257,360,870` to `177,157,180` (**-31.2%**), and peak live client bytes drop by
**24.8%** against the unchanged 64 MiB ceiling (node lifetime peak RSS
`209,006,592` bytes). First-five and last-five measured medians improve from
`5.84 s → 18.48 s` at `b24c048d2` to `3.43 s → 8.12 s` at `8dc5df3e1`; a
residual upward slope remains under the fixture's 1-resident-page native cache
and uncheckpointed coordination/catalog WAL growth, so zero steady-state
allocation and public-cutover latency parity remain open follow-ups.

Local report digests at `8dc5df3e1`:

- `.cache/performance/station-transaction-batched/report.json`: SHA-256 `70c2e64df445b22908c4813b176014e463bb0076f9b33278d2234d805a0c0e44` (`measure.jsonl` SHA-256 `79d2e08ec6a1dfb0acc6d4d0216868cfbec336fb1c26a8dadc6d57de2fe2c72c`)
- `.cache/performance/station-turn-control/report.json`: SHA-256 `90053798d9479e8eaa6780f0b211502d631473a9a739fad6c481a92681b8a252`

### Complete 12-profile Stream and Queue baseline

At the same clean `8dc5df3e1` revision, `just test::log-runtime-baseline`
completes all six core hot profiles (`1`–`6`) and all six extended profiles
(`7`–`12`: sealed `.tseg` segment reads, consumer-group offset commits, delayed
visibility, concurrent wait wakeups, expired-lease reclaim and two-worker
concurrent `key_fifo` load) with 20 measured iterations, verified `owner_budgets`
and full post-`SIGTERM` restart readback (`.cache/performance/log-baseline-complete/report.json`
SHA-256 `96c39df0aaa1931d07f654a9967064c474d374946a474ddf76829ff30d7a26a5`):

| Profile | Mode & shape | Primary action p50 / p95 (ms) | Read / settle p50 / p95 (ms) | HTTP calls | Node peak RSS (MiB) |
| --- | --- | --- | --- | ---: | ---: |
| 1 | `hot` Stream, batch 1 | `append` 33.32 / 37.23; `consume` 41.49 / 47.11 | `page` 5.86 / 6.46 | 92 | 77.2 |
| 2 | `hot` Stream, batch 128 | `append` 53.17 / 57.84; `consume` 56.22 / 62.18 | `page` 13.76 / 16.28 | 92 | 86.9 |
| 3 | `hot` Queue, batch 1 | `enqueue` 18.18 / 21.47; `claim` 16.51 / 25.69 | `page` 4.88 / 5.99; `settle` 25.35 / 42.12 | 92 | 110.9 |
| 4 | `hot` Queue, batch 128, unordered | `enqueue` 280.49 / 417.74; `claim` 264.02 / 629.86 | `page` 13.92 / 19.89; `settle` 19.70 / 63.66 | 3,335 | 134.4 |
| 5 | `hot` Queue, batch 128, `key_fifo` 64 keys | `enqueue` 317.24 / 494.94; `claim` 259.42 / 438.22 | `page` 13.35 / 20.79; `settle` 20.95 / 63.07 | 3,335 | 136.8 |
| 6 | `hot` Queue, batch 128, `key_fifo` 1 key | `enqueue` 181.77 / 211.08; `claim` 99.45 / 129.29 | `page` 5.51 / 6.16; `settle` 99.88 / 131.45 | 8,855 | 138.9 |
| 7 | `sealed_segment` Stream, batch 128 (`.tseg`) | `consume` 41.46 / 46.21 | `cursor` 3.98 / 4.94; `page` 14.71 / 18.72 | 69 | 60.7 |
| 8 | `consumer_group` Stream, batch 1 | `append` 35.61 / 41.13; `offset` 36.65 / 39.84 | `consume` 42.66 / 48.37; `page` 6.33 / 7.09 | 117 | 91.1 |
| 9 | `delayed_visibility` Queue, batch 1 (+60 ms) | `enqueue` 15.87 / 17.24; `wait` 59.50 / 63.94 | `page` 4.90 / 5.83; `settle` 24.22 / 31.95 | 115 | 111.9 |
| 10 | `wait_wakeup` Queue, batch 1 | `wait` 37.31 / 43.78 | `page` 4.72 / 5.50; `settle` 24.01 / 33.50 | 69 | 128.7 |
| 11 | `lease_expiry` Queue, batch 1 (reclaim) | `claim` 17.67 / 25.06 | `page` 6.75 / 9.02; `settle` 17.94 / 26.31 | 69 | 68.8 |
| 12 | `concurrent_load` Queue, batch 2, 2 workers | `enqueue` 26.87 / 39.64; `claim` 25.51 / 37.95 | `page` 11.27 / 20.78; `settle` 43.52 / 62.75 | 161 | 130.6 |

Profile 12 bounds concurrency to two simultaneous consumer workers within the
bare `native-authority-fixture`'s four-lane HTTP data admission ceiling so
post-response telemetry epilogues cannot trigger `503 HttpCapacity` without
client retries. Neither campaign evicts OS page caches, spans multiple physical
hosts or measures server-side heap allocations or physical disk sync counts.

## Private transactional Station comparison — 2026-11-12

The [retained comparison](../../../tests/evidence/station-transactions-2026-11-12/README.md)
compares the public native handler at `68b65d06c32b6e47e14e7fa66692e0ce61f48478`
with the private common-transaction runner. Both use three warmups, twenty
measured turns, the same independently checked 128-byte state sequence and one
output intent per input. The private case additionally inserts a Table row,
performs two private Table reads and appends a journal entry; its input is a
typed Queue payload rather than a native integer message.

At `b24c048d2`, the complete private run passes all 23 original outcomes and
both SIGKILL restart oracles with a different authorized worker and zero
handler calls. Its saved binding is unchanged. This repeats the comparison
after compacting the reusable client context; the earlier complete run at
`4c19523dd` remains source-attributed evidence. The measured private cost is
substantially higher than the native control; this profile qualifies the private
composition's correctness and records its current cost. Public replacement
still needs performance qualification; this client does not meet the goal of
zero steady-state allocations.

| Run | Median | p95 | Measured turns |
| --- | --- | --- | --- |
| Native initial, November 11 | 68.7 ms | 82.7 ms | 20 |
| Native repeat before first private attempt | 69.0 ms | 84.7 ms | 20 |
| Native control before corrected comparison | 69.0 ms | 86.9 ms | 20 |
| Private transactional runner, complete corrected comparison | 12,218.0 ms | 19,818.8 ms | 20 |
| Native control before compact client comparison | 67.0 ms | 80.5 ms | 20 |
| Private transactional runner, compact client context | 12,015.7 ms | 19,272.0 ms | 20 |

The private runner's high-water mark is 18,389,712 bytes against its 64 MiB
ceiling. Across twenty measured turns its client probe records 27,836 allocation
successes, 10,289 successful remaps and 257,360,870 acquired backing bytes. Those
are accumulated traffic, not simultaneously resident bytes. The paired native
control records 735 allocations and 928 successful remaps in its narrower probe.
Private samples range from 4.53 to 20.22 seconds. The first five measured turns
have a 5.84-second median; the last five have an 18.48-second median. The
experiment does not isolate that trend's cause or establish large-population
behavior. Batching, retained-progress cost and allocation work remain performance follow-ups before a public cutover.

The native timer spans accepted-input preparation through commit confirmation,
including private recorder writes. The private timer spans pending discovery,
claim, handler, publication across five participants, decision and cleanup. Neither
includes input admission, independent verification or external dispatch. Their
allocation probes differ: the native probe excludes its private recorder, while
the private probe includes the runner and signed Catalog caller. The node's
resource window also differs: native verification happens during the measured
caller process. The private window includes immediate KV readback, while its
complete Table/journal/input/output restart oracle runs afterward. Raw
CPU ticks, RSS and I/O counters are retained without a normalized cross-profile
ratio. Server allocations, physical syncs and CPU cycles remain unmeasured.

Each profile uses ReleaseSafe binaries, synchronous local disk durability, one
resident storage page and unlimited retention. The private runner keeps its
64 MiB ceiling, original five-minute Queue claims and 30-second client exchange
bound. Runs are sequential on the shared 48-logical-CPU host with retained OS
caches. No owned heavy build or other proof overlaps measurement; external load
is uncontrolled. These observations establish no new latency budget or physical
power-loss qualification.

The first private run at `feae88768aebb086b51841e77959380107ddf20a`
confirmed all 23 turns but failed the restart oracle: that test incorrectly
expected a physical Table scan in numeric primary-key order. Its original
report remains `completed: false`, with every attempt and sample retained. The
correction at `4c19523dd` checks the exact independent value set and rejects
foreign and duplicate rows. The corrected caller verifies all 23 original
outcomes twice across a further SIGKILL restart, without rerunning a handler or
changing the saved binding. The fresh corrected run then passes the full driver,
including both restart checks; its independent output and journal oracles cover
every turn.

## Installed scenario qualification — 2026-11-04

The registered `just test::server-scenarios` task passes from a clean checkout of
`3b337911129a16b20b9d0ed81743d1c5f9896adb`: **102 verified samples**, complete
`all`, `repeat=1` campaign, and every frozen
[scenario budget](../../../tests/performance/load/scenario_budgets.json).
The installed ReleaseSafe CLI identifies that same clean revision. The manifest
records executable and driver hashes, pinned Zig `0.17.0-dev.2267+48abf1a34`, and
definition `efb0898e71235f3014fde2d4c964d133d7c86a26ea36975853e61671e46dcba8`.
The [scenario method](../../../tests/performance/load/scenarios.md) owns the
workload, verification and finite application-adapter limits.

The fresh installation uses synchronous local durability, automatic maintenance,
embedded Board and retained OS caches. No owned build or other proof overlaps
measurement. The shared 48-logical-CPU Threadripper host starts at a one-minute
load average of 4.66; external load remains uncontrolled. Most cases have one
sample, so these are observed durations, not median or tail-latency estimates.

| Verified operation | Observation |
| --- | --- |
| Warm empty / one-row console read | 56.6 / 41.2 ms |
| INSERT / UPDATE / DELETE | 109.4 / 121.0 / 115.7 ms |
| Fresh read after INSERT / UPDATE / DELETE | 124.2 / 120.2 / 112.0 ms |
| Dataflow successor after INSERT / UPDATE / DELETE | 5.182 / 5.967 / 7.033 s |
| Foreground console during Dataflow / blocked HTTP | Maxima 580.8 / 302.8 ms, 37 / two samples |
| Recorded observed / closed-unknown HTTP outcome | 4.953 / 0.840 s; one send each |
| Webhook admission to verified observed outcome | 21.186 s, including finite provisioning and preparation |
| Retained restart including original-outcome replay | 11.361 s |

The campaign verifies exact values and completion, authentication rejection,
duplicate identity and conflicting payload rejection, ingestion and foreground
reads while the destination blocks, explicit refresh, and original outcome and
capture replay after restart with both HTTP listeners stopped. During the unknown
effect, one expired courier output view is discarded and observed again within
the original deadline. The completed observation does not combine pages from
different cuts. The authoritative outcome remains `closed_unknown`; replay does
not authorize another send.

The earlier three-cycle candidate at `81fdbacc9859ed1d0b1c85b9b8c76e613c07410c`
fails on an expired courier observation. Its raw campaign
`campaign-60mrhoe3` remains incomplete and the reporter rejects it. The current
driver adds bounded whole-view restart and independent negative checks. Because
that driver and the repetition count differ from the November 3 control, these
completed observations are **not a paired speedup comparison**. They neither
establish a 10–100× improvement nor resolve the user's regression on an
unidentified installed release binary. Allocation, copy and physical-sync counts
remain unavailable.

At the same committed source, `just check fast` passes all 67 checks and
`just ci clean --lane storage-query` passes all 33 tasks, including publication,
mixed transactions, retained pins, revocation, resource growth and node recovery.
The clean `installation-ui` lane passes Board, documentation, Node bindings and
observability checks, then fails in the existing `test::server-logging` fixture
before reaching the scenarios. Replaying its exact node launch diagnostically
reports `NoSpaceLeft`; the shared `/tmp` socket directory has no free inodes.
That lane remains incomplete. The successful scenario task runs separately in
its retained clean checkout, using the scenario's private runtime directory.
`just test::managed-tables` also passes there: direct-owner recovery and installed
SQL activation, complete/empty successors, suspend/restart/resume, idle parking,
retirement, immutable revision attribution, 63/64/65-row and byte boundaries,
and constraint/checked-overflow failures without partial publication.

Raw local scenario evidence is
`.cache/performance/scenarios/runs/campaign-toy9t8cx/observations.jsonl`, SHA-256
`30cc70ef396f46264940708268ef3c9a32345a1f9c29876de57c7db5e04ec769`.
The registered-task log and exit record are
`.cache/scenarios/clean-server-scenarios.{log,json}`. Clean storage evidence is
`.cache/ci/clean/3b337911129a-transit-ci-q2zh9cc9/`; the installation failure and
node diagnostic remain in `.cache/scenarios/clean-installation-ui.log` and
`.cache/scenarios/logging-node-diagnostic.stderr`. The managed task's log and
exit record are `.cache/scenarios/clean-managed-tables.{log,json}`. These selected
checks do not establish a complete integration-suite pass.

## Installed scenario control and smoke ceilings — 2026-11-03

The [installed scenario driver](../../../tests/performance/load/scenarios.md) at
`51d2896a133eccc2a325b29f38f52c9436ebabcc` completes all **189 verified samples** in its
`all`, `repeat=3` control campaign. The copied ReleaseSafe CLI and embedded
services identify clean main `50da9444cf6b0d25417a1e0e4709dde12c750167`;
the unchanged finite HTTP caller/worker binaries were built at
`51d87e020a9c69379f02cc9074eeb85f4ddab8e7`. Exact executable and driver hashes
are in the manifest. All use definition
`efb0898e71235f3014fde2d4c964d133d7c86a26ea36975853e61671e46dcba8`
and pinned Zig `0.17.0-dev.2267+48abf1a34`.

The fixture uses synchronous local durability, default maintenance and embedded
Board, a fresh installation and retained OS caches. The shared 48-logical-CPU
Threadripper host has uncontrolled external load; no build overlaps the control
campaign. This is finite correctness and latency evidence, not a throughput,
allocation, physical-sync-count or causal speedup result.

| Verified operation | Control observation |
| --- | --- |
| Warm empty / one-row console reads | Medians 43.7 / 33.4 ms, three samples each |
| INSERT / UPDATE / DELETE | Medians 645.8 / 654.5 / 621.0 ms, three samples each |
| Dataflow successor after INSERT / UPDATE / DELETE | Maxima 39.50 / 32.60 / 30.50 s, three successors each |
| Foreground console during Dataflow / blocked HTTP | Maxima 3.457 / 1.737 s, 86 / two samples |
| Recorded observed / closed-unknown HTTP outcome | 19.386 / 4.233 s, one each; exactly one destination send each |
| Webhook admission to verified observed outcome | 78.537 s, including finite application provisioning and preparation |

The campaign verifies exact derived rows, unchanged and zero-match DML counts,
invalid webhook authentication, same-token duplicates, conflicting payloads,
durable acceptance while the destination blocks, explicit refresh, retained
restart and original outcome/capture replay with both HTTP listeners stopped.
A fresh metadata observation during explicit refresh receives one transient
refusal; the completed span includes it and finishes within the original
180-second budget. No mutation or partially read result is restarted.

The initial proposed smoke ceilings fail this unchanged control: both concurrent
read cases exceed one second, all three Dataflow cases exceed 30 seconds, and
the observed effect exceeds 15 seconds. Those failures remain failures. Before
the candidate comparison, the new journey ceilings are calibrated to 5 / 3
seconds for concurrent reads, 50 seconds for each Dataflow successor, and 25
seconds for the observed effect. These rounded bounds have at least 25% headroom
over the control maxima. Other proposed ceilings, existing console gates,
durability and operational deadlines are unchanged. This calibration establishes
regression guards for the current finite implementation, not acceptable product
latency or attainment of the requested 10–100× improvement.

Raw local evidence is
`.cache/performance/scenarios/runs/campaign-j5fkahba/observations.jsonl`, SHA-256
`81907d2ecc26d1e6d4368cee3db71ff70821eba26ceb87014dd4e739ad42d2eb`.
The original budget rejection is retained in
`.cache/scenarios/control-initial-budgets.stderr`. Earlier development failures
include fixture protocol/session/delivery errors, shared `/tmp` inode exhaustion,
and service-pressure refusals; their failed campaign records and private
installations are retained separately and supply no passing qualification.

## Managed staging and SDK diagnostic baselines — 2026-11-02

This is the first F0 implementation packet from the approved
[next performance plan](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/08-gateway-architecture-and-protocol-ingress.md#next-performance-implementation-after-milestones--2026-11-02).
It asks which costs and failures remain after the owned-result, predicate,
document and Board milestones, before changing snapshot or batching semantics.
The timing source includes main `bfc0251b5` (PR #332). Runtime and measurement source is
clean `ab6baf98fc091c619ba335846c438bf9ed97eaee`, with unchanged shared definition
`c3cbdfe99cdb08a8a21cc2429783fd746b1311b096d9ca8371058e1abb037b64`.
Installed native SDK libraries/packages are frozen at clean `1787c0b8f` under that
same definition. Native artifact records, package and executable hashes
are retained separately; these are not claimed to have identical Git stamps.
No old `afac2bd8…` installation was opened with these binaries. Later integration
includes main `444cd1e85` (through PRs #342–#346), whose Queue, storage-fencing, Board,
Document-profile and branch-lifecycle changes
arrived after timing. These observations are not a performance score for that
integrated tree. The first integrated installed/native checks freeze
`4d62eb5a91e836ff76797e7e00f758f52f64b122` in an isolated checkout. The original
measurement and qualification commits remain reachable through the
[frozen diagnostic source](https://github.com/spoke-sh/transit/tree/perf/owned-staging-diagnostic-source)
branch; rebases do not change their recorded identities.

The new instrumentation is opt-in through the existing node `request_metrics`
option. Managed recovery phases and transaction-owned record publication counters
use fixed arrays of atomics, with no allocation or log sink. A separate private
`performance` inspection request preserves the ordinary lifecycle status shape.
Counters include failed attempts and distinguish reservation/readiness attempts
from observed returns. Lost replies can undercount durable publications; these
observations supply no completion or cleanup authority. Current semantics are in
[observability](../../handbook/reference/observability.md), and the
[installed measurement guide](../../../tests/performance/load/installed.md)
owns the method and unavailable measurements.

### Conditions and acceptance

All experiments use ReleaseSafe, native-local synchronous durability, ordinary
timeouts, automatic maintenance, retained OS caches and independent value/count/
terminal-coverage checks. Instrumented and uninstrumented profiles remain separate.
Runs are serial, with no owned heavy build or fault proof overlapping measurement.
Other jobs on the shared host remain uncontrolled. Installed-run starting load
averages span 17.32–29.08 over one minute on a 48-logical-CPU Threadripper 3960X;
affinity covers CPUs 0–47, observed cgroup CPU/memory limits are unlimited, and
`stat` reports filesystem family `ext2/ext3`. These observations neither isolate
host contention nor attribute failures to it.

The installed matrix uses one repetition per case, separate 3/16-row fixtures and
eight additional wire peers. Each SDK has its own fresh 70-row integer/text fixture,
one warmup and one measured operation for each of 14 cases. The console uses three
verified zero/one-row cycles; startup uses one fresh launch and two retained
restarts for each of headless and ordinary embedded-role/Board profiles. These
are diagnostic controls, not 50-sample latency budgets, a tail SLO or a speedup
comparison. Instrumentation overhead remains unqualified. In particular, different
definitions still cannot be compared by the ordinary reporters.

### Managed work: observed amplification and failed successors

All four managed campaigns verify their initial activation, then fail on the
foreground point read during the successor interval. The strict reporter rejects
all four complete-campaign reports. Idle and retained-restart cases therefore do
not run; none supplies an accepted successor latency baseline.

| Profile | Initial activation, verified prefix | Successor read failure | Private retained installation |
| --- | ---: | --- | --- |
| 3 rows, counters off | 8.886 s | `AuthorityTimeout`, `XX000` | `/var/tmp/transit-server-proof-tvhnz7p7` |
| 3 rows, attributed | 7.311 s | `Conflict`, `55000` | `/var/tmp/transit-server-proof-ihgv0dys` |
| 16 rows, counters off | 62.400 s | `Conflict`, `XX000` | `/var/tmp/transit-server-proof-sijba52h` |
| 16 rows, attributed | 74.073 s | `Conflict`, `55000` | `/var/tmp/transit-server-proof-ez2ta5wa` |

The attributed 16-row activation observes 16 one-row result pages plus one
manifest: 17 reservation returns and 17 readiness returns. It stages 52,612 encoded
result-page bytes and 60,068 owned-record bytes including the manifest. Observed
logical reservation charges total 617,124 bytes, including 17 × 32 KiB metadata
allowances. This is not physical storage occupancy or a sync count.

That window contains 17 output-statement preparations and executions (delete plus
16 inserts), followed by a separate checkpoint statement and six common-decision/
cleanup steps. Inclusive phase observations are 9.737 s for evaluation, 9.242 s
for output preparation, 30.040 s for output execution and 5.956 s for common
decision/cleanup. The 3-row activation correspondingly observes four owned records
and four output statements. These are different workloads, not optimization arms;
phase times include nested owner I/O and cannot be added to foreground timings or
subtracted to manufacture an exclusive breakdown.

Available counters survive the failed successor observations. Missing, wrapped,
reset or changed-instance snapshots reject, including replacement between sample
windows. Heap allocations, live allocation bytes, peak workspace, physical object/
log writes and syncs, retained bytes, reclaimable debt and copies remain explicitly
unavailable. Failed work is preserved; no publication, grant, retention, timeout
or exact-read assertion was relaxed to obtain a passing campaign.

### Console, installed SDKs and startup

The ordinary console completes all 51 statements, exact mutation counts/value
checks and cleanup. With only three samples per mutation, INSERT median is 703 ms,
UPDATE 796 ms and DELETE 898 ms. Unchanged empty/one-row reads have medians 35.0/
32.5 ms (six samples each). Fresh reads after INSERT/UPDATE/DELETE have medians
643/983/3,345 ms (three each); the first cold read is 3.633 s. Sparse, unpaired
observations do not qualify the write or fresh-read budgets or establish a
regression from an earlier definition.

A separate debug run completes 15 verified statements but records 55 dropped and
12,852 suppressed telemetry records. Its retained spans are partial observations,
not a complete attribution or proof that absent spans did no work. The bounded
sink was preserved rather than enlarged. This run does not use the new counter
profile, whose accumulation is independent of log delivery.

Python sync, Python async and Node each complete all 28 warmup/measured calls,
resource inspection and joined closure. Their single measured consumer costs are:

| Operation | Python sync | Python async | Node |
| --- | ---: | ---: | ---: |
| Point read, including retained lifecycle | 716 ms | 681 ms | 720 ms |
| Full 70-row read | 2,027 ms | 1,566 ms | 1,623 ms |
| One-row write | 679 ms | 595 ms | 593 ms |
| Fresh read after that write | 389 ms | 400 ms | 367 ms |
| Eight-row write | 772 ms | 815 ms | 786 ms |
| Fresh read after that write | 552 ms | 540 ms | 483 ms |

These are single observations per language/case, not language rankings. Caller
request/reference persistence, query completion, exact values and original-pin
release remain included. Node's fresh import/first verified metadata observations
are 309/404 ms; the earlier 50-sample validator comparison retains its own source
and definition and is not renewed by this one observation.

Zig's full-read warmup passes, then its measured full read exits on exact snapshot
acquisition `Conflict`. Diagnostic status reports `retained=false`,
`released=false`, `retired=false`; absence of a retained capture is not permanent
closure of the saved request. Consumer exit also fails joined-close qualification.
The SDK reporter rejects the campaign, with original files retained at
`/var/tmp/transit-server-proof-yobmtr5q`. The other languages' passes do not resolve
this request or the older SDK/captured-read failures.

Both startup profiles verify values, installation identity and complete phase
logs after each graceful restart:

| Profile | Fresh readiness / first verified result | Retained readiness (two observations) | Retained first verified result |
| --- | --- | --- | --- |
| Headless | 17.457 / 18.417 s | 2.079–2.292 s | 2.939–3.033 s |
| Embedded roles + Board | 17.854 / 20.430 s | 2.092–2.238 s | 2.788–3.557 s |

Fresh provisioning takes 10.57/10.42 s in those two runs; retained SQL setup takes
0.97–1.00 s. These are tiny histories with one retained row. They do not qualify
unclean recovery, large histories, managed-result restart or the startup budgets.
Both profiles predate PR #335's automatic local Board data binding and PR #338's
deferred feature loading. They do not measure the current default's first verified
Board catalog/query result, one-time binding activation or browser feature latency.

### Connection pressure and resource observations

Both ordinary and attributed profiles pass independent PostgreSQL/MySQL TLS,
value, native-control and joined-close checks. Each protocol admits seven of eight
additional peers and refuses the eighth while the measured connection occupies
one slot. The refusal code/diagnostic is preserved; it does not independently prove
capacity as its cause. The two profiles are not compared for speed.

In the ordinary profile, warm SELECT observations are 18.1/12.9 ms for PostgreSQL/
MySQL; loaded observations are 17.6/17.6 ms. The stable process-tree snapshots count
738–740 threads. PSS rises from 839 MiB before peers to 1,144 MiB with PostgreSQL
peers, 1,736 MiB with MySQL peers and 1,769 MiB after closure. One snapshot cannot
establish a leak or steady-state plateau. It distinguishes an observed resident
high-water effect from unavailable allocator/workspace counters.

### Executed checks and evidence

All 64 then-current fast checks pass at frozen runtime source `ab6baf98f` and
again at integrated source `6de0861f0`. After the later rebase, the fast gate at
`4d62eb5a9` detects main's unrecorded `InvalidHistoricalCursor` inventory entry;
recording it exposes the corresponding missing semantic mapping at `6bd18e71e`.
The reviewed mapping now includes the existing native HTTP-response regression.
All **65 current fast checks pass at `3bec56aed`**. These inventory/mapping changes
alter no runtime behavior. The standalone observability suite executes all
three tests, including disabled/overflow counter controls; all nine installed
reporter tests pass, including in-window and between-window replacement/reset,
missing-field, mixed-profile and original-error preservation controls. The
focused disk-backed transaction-record reservation/reply-loss test passes with
its observed-return and original durable inventory assertions. Final review at
`663b74812` preserves the initial owner snapshot even if final inspection fails;
all ten reporter tests pass, including that original-error/partial-evidence case.
This later failure-recording change does not relabel the frozen diagnostic runs.

The first clean `installation-ui` run at `ab6baf98f` passes eight tasks, including
the complete direct and installed managed schedules. All five installed revisions,
including suspend/restart/resume and empty successors, verify. This successful
schedule does not explain the older #332 authorization failure or the separate
failed foreground campaigns above. Task nine, `test::server-direct-faults`, fails
to compile because the test-only SQL host wrapper does not expose the newly
called `enablePerformance`. The remaining eight tasks do not run. The original
checkout/logs remain at `/var/tmp/transit-ci-omuznsew`; `975c1d395` fixes the
wrapper by forwarding the production initializer, without a stub or weaker proof.

The clean `storage-query` lane at `ab6baf98f` passes all 33 tasks in 9,653 seconds,
including disk-backed catalog/transaction, owned-record, Queue, Document, query,
publication and collection checks. The growth/restart schedule verifies 139
initialized KV/Document objects through bounded eight-entry directory pages and
preserves original typed values and the first receipt after SIGKILL/restart.
Copied clean evidence is under
`.cache/ci/clean/ab6baf98fc09-transit-ci-v2vg5cvk/`. This qualifies that frozen
source and selected lane, not all later main changes or the full repository suite.

At `4d62eb5a9`, the first integrated clean `installation-ui` lane **passes 16 of 17 tasks
and fails the last task** after 4,219 seconds. Passed tasks include logging,
single-executable defaults, direct Tables, all five managed revisions, the corrected
real direct-fault host, SQL lifetimes/recovery, Board inspection/query/workbench
and the Station launcher. The fault-host correction is therefore executed,
including blocked work, caller death, abrupt restart, exact recovery and durable
cancellation. The clean checkout and original task metadata remain at
`/var/tmp/transit-ci-dub8gn4t/`.

The final `test::declarative-browser` task fails while declaring a Google-profile
provider against local test peers, before its browser assertions. This is local
provisioning, not a call to Google. The saved `admin-3.json` remains at
`/var/tmp/transit-browser-karqedae/`, with SHA-256
`76bbfc63b7843331475d81dd6540922ab3b5d7360b5e2816eef0df35efe35b7b`.
The client reports `HttpConnectionClosing` for `client_token` with an uncertain
outcome. Contemporaneous node logs record a 2.029-second `RequestTimeout`,
`response_written=false`, an uncertain protocol outcome and a canceled storage
batch. The last recorded telemetry-loss totals are 23 dropped / 329 suppressed,
so these are partial spans, not exclusive attribution. This does not establish
whether the original mutation was accepted. No status inspection, replay or
replacement mutation was performed; the original request, private fixture and
failure logs remain intact. Its cause and durable outcome remain unresolved.
This lane is not a pass, and the skipped browser assertions establish no guarantee.

The focused transaction-record reservation/reply-loss test also passes on
`4d62eb5a9` in 18.54 seconds. The focused signed-transaction
policy test passes in 307.46 seconds, including storage fencing after buffering
and between guards while preserving policy revision and original transaction
status. The standalone Board API suite passes in 15.20 seconds, executing the
historical-cursor HTTP-response regression linked by the reviewed diagnostic
mapping. Both use the same frozen `4d62eb5a9` source.
Full repository CI, release/platform profiles, instrumentation overhead and
50-sample performance qualification were not completed by this packet.

Ignored evidence is grouped under `.cache/performance/owned-staging/`:
`diagnostic-commands.json` records commands, revisions, exit status, elapsed time
and raw-output hashes; `runtime-final/`, `native.json`, `sdk-preparation.json`,
`wheels/` and `node/` preserve selected artifacts/provenance separately from timing.
`managed-*.jsonl`, `connections-*.jsonl`, `console.jsonl`, `console-trace.jsonl`,
`startup*.jsonl` and `sdk-*.jsonl` retain observations. Strict `*-report.json` and
`*-report.stderr` outputs preserve accepted and rejected reports respectively.
`integrated-qualification.json`, `fast-final-mappings.json`,
`board-native-final.json` and `browser-failure.json` preserve the later selections,
source identities and failure attribution. Automatic canonical copies also remain
under the installed/SDK runners' own
ignored `runs/` directories. Credentials and raw private fixture logs are not published.

The evidence supports R1/C4a next: qualify a shared fresh-read lifecycle and
investigate foreground conflicts/timeouts under managed work before accepting
latency budgets. M3a/M3b then reduce counted owned-record and statement work inside
the original transaction. D5 needs worker/connection resident-memory measurements;
S6 should target provisioning and SQL setup before large-history startup controls.
Physical I/O/allocation attribution and the separate M14/M16 component baselines
remain open. PR #333 adds verified Queue page/eligibility reuse; subsequent log
profiles must distinguish readiness from first original-operation lookup and
retained-page recovery, across all supported profiles and cache bounds. Its
[profile-4 evidence](#queue-profile-4-recovery-gate-closure--2026-11-01) remains
scoped to its own older definition and cannot be combined with these timings.
The provider-provisioning failure adds original control-operation admission,
publication and status-recovery costs to E7; it supplies no accepted browser
latency sample. The newer Board observation scheduler adds hidden/visible/reconnect
and admission-pressure controls to later UI measurements; this packet measures
the earlier Board startup profile, not interactive Board performance. PR #334
separates storage fencing from authorization failures and retains native SQL
rejection diagnostics. Its focused guards do not by themselves explain or resolve
the failed campaigns above; requalify those schedules before attributing current
failures to the old classification. PR #336 adds receipt-bound SQL NACK: include
settlement and original-outcome recovery, without replaying as fresh work. PR #338's
bootstrap-byte reduction needs separate transfer, parse, first-result and heap
measurements; byte counts establish no time-to-interactive gain. No 10× or 100×
end-to-end gain is claimed here.

The subsequent #339/#340 integration retains the shared `ManagedTableRecords`
owner alongside the counters, without duplicating its persisted codecs. SQL SHOW
now uses signed independent-reader computation inspection, also exposed through
Board. Earlier managed timings do not measure this metadata owner. Future profiles
must separate current/retained metadata observation, retained rows and execution,
including reader revocation and polling interference.

At `d94cf940a`, all 65 clean fast checks pass. The clean installation/UI attempt
passes its first seven tasks, then ends without a recoverable exit status during
the managed-table task. No supervisor or checkout process remains after the turn
interruption. The original metadata still marks that task incomplete. A separate
continuation from the same clean checkout uses the pinned default shell and
`TMPDIR=/var/tmp` after the shared `/tmp` exhausts its inode limit. Its native
managed proof passes original recovery, atomic output, retained nonempty/empty
revisions, bounded reads, early close, incomplete prefixes and current denial.
The continuation is deliberately stopped during installed managed compilation
after the requested rebase introduces another definition. The installed managed
outcome and the remaining lane tasks are unqualified by this attempt. These are
partial results, not a completed clean lane. Original metadata/logs remain in
`/var/tmp/transit-ci-vjss78zm/`; `latest-qualification.json` and
`latest-continuation.json` record the interruption and selected continuation.
The source remains on
[the preserved qualification branch](https://github.com/spoke-sh/transit/tree/perf/owned-staging-qualification-source).

PR #341 replaces the shared definition with
`fa88766ac95f2c156474b0c97eb9eaafcccc8c13a70009e574d09397d7ba3c72` for original
Queue renewal results. The measurements above remain `c3cbdfe9…` evidence and
cannot qualify this new definition. Old failed installations remain paired with
their original binaries; rebased qualification uses fresh fixtures. Include
renewal settlement, exact original-handle recovery and terminal delivery in
subsequent Queue measurements, distinguishing a returned descriptor from current
lease liveness. No source identity or saved request is rewritten by the rebase.

At rebased `bf1ad51faf496f39b3946d0f6ddcc0f9df514b3c`, all **65 clean fast
checks pass**. The clean `installation-ui` lane **passes its first 15 tasks and
fails task 16**, `transit-board::workbench-test`, after 3,154 seconds. Passed
tasks include all five installed managed revisions, direct-fault recovery,
SQL lifetimes, installed/local SQL, Board inspection/query and the Station
launcher. The computation and declarative-browser tasks do not run in this lane.
Its original metadata and logs remain in `/var/tmp/transit-ci-62s2f4dh/`.

The workbench failure is in the combined catalog-and-SQL connection profile,
after inspection-only, catalog-only and SQL-only profiles pass. The first
`SELECT id FROM metrics LIMIT 1` returns HTTP 503, `IncompleteResult`, with
native cause `SqlRequestTimeout` under the fixture's existing 2,000 ms request
budget. Its final retained restart records 15.983 seconds of SQL readiness and
19.405 seconds of total startup. These contextual timings do not attribute the
timeout to an owner or establish its cause. Owner counters are disabled by the
default configuration. The later workbench and automatic-binding assertions are
unrun, as are the optional rendered-browser schedules. The private fixture remains
at `/var/tmp/transit-server-proof-6ll61dik/`; `workbench-failure.json` preserves
source, configuration facts and log hashes. Request facts come from the executed
source and failure stack, not a saved raw wire request. Only files/source were
inspected afterward: no restart, replay, replacement request or timeout increase.
The cause remains unresolved, and this lane is not a pass.

The focused disk-backed owned-record reservation/reply-loss test passes on the
same `bf1ad51fa` source in 25.74 seconds, as does the standalone observability
suite in 5.97 seconds. `rebased-qualification.json` records each command, source,
outcome and duration. These checks qualify their selected boundaries under the
new definition; they establish no new performance baseline or full-suite result.

The two tasks left unattempted by that lane run separately from its same clean
checkout and pinned `ci-experience` shell. `transit-board::computations-test`
passes in 728.15 seconds: independent-reader current/retained nonempty and empty
metadata, exact identity, missing revisions, read-only requests and managed
recovery/denial controls execute. Its optional rendered-browser profile is not
selected. `test::declarative-browser` fails in 621.70 seconds. Local provider
profiles, callback/claim recovery, secret rotation, key retirement and native
grant/watch revocation pass before a later published-watch update fails. After
the console UPDATE exits successfully, the existing socket returns close code
1011 with reason `Canceled`, instead of the required changed row and advancing
watermark. This establishes neither verified delivery nor its root cause.
Subsequent logout, restart, withdrawal and remaining assertions are unrun.

The new browser fixture remains at `/var/tmp/transit-browser-39ya52e0/`. Its logs
also contain `WalRecoveryRequired`, timeout and recovery-blocked observations
near termination, with final telemetry-loss totals of 31 dropped / 19,122
suppressed. These partial logs do not establish causal ordering between storage
recovery, watch cancellation and fixture shutdown. Only retained files/source
were inspected; no restart, replay or replacement UPDATE was performed. The
successful console subprocess output was not retained by this fixture, so its
exit status alone supplies no independently inspected original mutation result.
This failure differs from the earlier provider-provisioning failure; neither
resolves the other. `rebased-remaining.json` and `rebased-browser-failure.json`
record commands, source, observations and hashes. The separate tasks do not turn
the failed clean lane into a pass.

A further requested rebase integrates main `444cd1e85` after these checks.
PRs #343/#346 add bounded offline Document candidates/MIME framing; #344 adds
immutable branch discovery and retirement, with shared definition
`28dd54cfe806369cb6a6d8ed5bb87fed380afb08c79af9812b5bebe2f123b573`.
PRs #342/#345 repair qualification shutdown, signing isolation and original-flush
recovery. They do not explain the failures recorded above. The tested
`bf1ad51fa` source remains on
[its frozen qualification branch](https://github.com/spoke-sh/transit/tree/perf/owned-staging-pre-watch-qualification).
Earlier `fa88766a…` checks cannot qualify this new definition; matching fresh
fixtures are required, and failed installations retain their original binaries.

At publication, clean `b2ba03b6a31cb5aee0fa6b23e0dacb64efd199b5` passes all
**66 fast checks** in 74.82 seconds. Its fresh clean installation/UI attempt
has passed Board checks, documentation/site checks, Node binding checks and
installed observability. The broader lane remains in progress; its remaining
tasks and the subsequent focused native checks are not claimed as passed.
The clean checkout is `/var/tmp/transit-ci-fr8s4w9k/`, with command/source/status
records in `branch-cutover-qualification.json` under the ignored evidence
directory. Publishing this measurement packet does not close that qualification
or resolve the earlier failures. The final history-only commit adds no runtime
changes to this tested source.

## SDK validator initialization and captured-read recovery — 2026-11-02

This packet starts the approved [post-merge delivery plan](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/08-gateway-architecture-and-protocol-ingress.md#post-merge-performance-delivery-plan--2026-11-01).
The import comparison freezes the runtime/compiler control at `6e61f637e`
(main `86df3afb5` plus the plan) and candidate at `4789964e6`. Both use
shared definition `afac2bd84560136ca90c0683afdffb8f71d5f96568b05dd3de773ce3c5339b2a`
and identical native client artifacts. Neither later recovery changes nor Board
PR #326 are part of this import comparison. Later clean qualification is recorded
separately below.

Node builds now generate standalone validators from the canonical schemas with
the pinned Ajv compiler/options. Runtime validation, complete Ajv diagnostics and
public value decoding remain enabled; imports do not compile schemas. The
checked-in generated digest and declaration check binds the ignored JavaScript
build output. Differential checks compare 3,008 valid/malformed cases against
the former runtime compiler, including nested values and full-width integers.

### Installed import result

AB/BA/AB pairs use 17/17/16 fresh processes per arm: all 100 imports complete.
The installer, driver/program and native archives match. Every process imports
both real installed packages outside the checkout. OS pages remain warm;
package installation, client open and network/service work are excluded.
Owned builds and physical checks are stopped during timing. Other jobs on this
48-logical-CPU shared host are uncontrolled; these observations are not a tail SLO.

| Metric | Runtime compiler (n=50) | Standalone functions (n=50) |
| --- | ---: | ---: |
| Module import median | 2,884.30 ms | 313.10 ms |
| Launch through verified import median | 2,964.50 ms | 360.15 ms |
| Import process CPU median | 3,920.85 ms | 339.10 ms |
| Process peak RSS median | 344.33 MiB | 121.99 MiB |

This is **9.21× faster import**, **11.56× less import CPU** and **64.57% lower
peak RSS**. The predeclared exploratory median limits (500 ms import and
343 MiB peak RSS) pass. They are not a whole-SDK/service or zero-allocation claim.
Combined public SDK archives grow from 467,009 to 1,737,209 compressed bytes;
unpacked payload grows from 7,657,735 to 22,889,429 bytes. Native archives are
unchanged. Packaging durations are retained but were not paired timing experiments.

### Cold open through verified metadata

A second AB/BA/AB campaign uses the same package archives, 17/17/16 fresh
processes per arm and one fixed headless native-local service with automatic
maintenance. All 100 processes open both native clients, verify the declared
Table's 70 rows and two columns through public metadata, then close and join.
A deliberately wrong 71-row oracle fails, as required. The identical extended
driver/program is committed at `0fc13c175` and copied onto the control checkout;
the retained control patch changes only those measurement files. Service binaries
are frozen at `7759e6f9f`, before Board PR #326, with exact hashes in
`first-result-service.json`.

| Metric | Runtime compiler (n=50) | Standalone functions (n=50) |
| --- | ---: | ---: |
| Launch through verified first metadata median | 2,931.69 ms | 396.81 ms |
| Native client open median | 27.69 ms | 35.38 ms |
| Joined close median | 83.78 ms | 36.19 ms |
| Entire client lifecycle median | 3,016.46 ms | 435.56 ms |

The first verified metadata result is **7.39× faster**, meeting the predeclared
no-regression gate. This verifies that import savings survive opening clients
and making a service call. It does not qualify SELECT consumption, snapshot
cleanup, service startup or a combined all-language SDK campaign. Metadata-profile
import CPU is explicitly unavailable; native hosts are separate processes.

### Current default profiles and retained failures

The current-definition default-maintenance console baseline passes all 47
statements and process cleanup. Warm SELECT median is 36.8 ms (n=6), INSERT
590.5 ms, UPDATE 861.5 ms, DELETE 805.0 ms and SELECT after DELETE 740.2 ms
(n=5 each); one first SELECT takes 2.606 s. This does not explain or close the
older `Canceled (HY000)` failure. These sparse unpaired samples do not qualify
the durable-write or startup targets.

The all-language SDK baseline fails in Zig's first full-result acquisition,
before Python or Node runs. Its saved pending owner is 1000021; the last saved
snapshot belongs to 1000020. The original fixture
`/var/tmp/transit-server-proof-sfy8r0gr` was backed up and reopened with its exact
matching frozen binaries/definition. Public status for owner 1000021 shows no
snapshot and partition 3 at next LSN 37, beyond the proposed 36. That original
exact acquisition was not accepted and cannot match the advanced frontier; there
is no pin to release. Saved pending/snapshot files remain unchanged.

New consumer diagnostics inspect only the original pin owner after acquire or
release failure and preserve its status privately. Separate default-maintenance
fixtures exercise all four consumers (70 rows, one warmup plus three measured
iterations per case):

| Consumer | Completed operations | Outcome |
| --- | ---: | --- |
| Node | 9 | Empty-read acquisition conflict; original owner has no snapshot, partition frontier 10 → 11 |
| Python synchronous | 39 | Full-text acquisition conflict; no snapshot, frontier 39 → 40 |
| Python asynchronous | 56 | All cases and joined cleanup pass |
| Zig | 39 | Full-text acquisition conflict; no snapshot, frontier 40 → 41 |

The failed fixtures and original identities remain retained. These are separate
diagnostics, not a passing combined campaign or accepted speed comparison.
Frontier movement establishes an exact-cut conflict, not its causal attribution
to a particular maintenance operation. A shared current-read lifecycle must
establish the original outcome before any new acquisition; silently substituting
a later cut inside an exact acquire would change the contract.

The older Python release fixture `/var/tmp/transit-server-proof-fc6c8_0s` was
backed up and reopened with its original `a7d659b85` binaries, installed SDK and
`7c81d0916913d774febe2bec8f739f95a194f3ca88056c9f1214c0f77f22fa89` definition.
Status proves owner 2000023 still retains its original pin at partition 3 next
LSN 69, with `released=false`. One explicit release of that original handle
succeeds; subsequent status reports the same handle with `released=true`.
Saved identity files are unchanged and all restarted processes join. This settles
and cleans up the original pin; the initial release failure's cause remains open
and its failed measurement remains failed. Older acquisition fixture
`/var/tmp/transit-server-proof-v4g4vupo` was not requalified by these inspections.

The console/default SDK baseline runtime was built from unchanged runtime
sources at `6e61f637e` with an explicitly recorded dirty marker from concurrent
SDK/test edits. It is not a clean-source runtime qualification. Later SDK
diagnostics use the frozen `7759e6f9f` candidate binaries. These source scopes
must not be combined into an integrated current-main performance score.

### Recovery qualification

A captured read can retain an unaccepted `open_view` proposal after its read
window expires. The authority definitively rejects it with `DeadlineExpired`;
the former QueryHost exits with `Rejected`, leaving the accepted SQL operation
ready but unfinished. The host now renews only an explicitly rejected expired
open, preserving its durable input and reobserving current sequence, resource
revision and authorization. Lost replies retain the original signed command;
pending commits and other refusals are not discarded. Native duplicate receipt
lookup precedes deadline validation, so an already accepted open retains its
original receipt rather than being classified by the new deadline branch.

The committed SQL-session fault driver at `aa9d78d2e` holds only a previously
unforwarded proposal past its real 30-second read window. It verifies exact bytes
for uncertain retries, then forwards it and requires the actual authority's
422 `DeadlineExpired` response. Renewal must preserve the input, resource,
revision and sequence while advancing only the proposed deadline. Existing
five-second transport and 270-second statement completion budgets remain intact.

- **Old-host negative control:** exits 1 as expected. The proxy records 52 exact
  attempts, one explicit deadline refusal and no successful renewed open. The
  original captured operation 56 remains ready/unblocked when its existing
  completion budget expires. The failed installation is retained.
- **Fixed-host control:** exits 0. The proxy records 65 exact attempts, one
  explicit refusal and a successful renewal. Original operation 55 completes;
  all 41 independent UTF-8 values verify across 32- and 9-row batches, followed
  by the remaining selected captured-recovery schedule and joined cleanup.
- Station owner unit tests pass for uncertain transport, future deadlines,
  stale generations, pending commits and preservation of the durable input.

The initial private orchestration postprocessor returned failure because it also
required a rate-limited application log message. The dedicated proxy counter
records only an actual authority deadline refusal and proves the negative control
independently of that lossy log. `recovery-analysis.json` records this correction;
the original process exit codes, output and raw record are unchanged.

### Original captured work and clean qualification

The earlier failed SQL installation `/var/tmp/transit-direct-sql-wire-fw0zomw9`
was backed up before starting only its original frozen node. Every retained
binary hash matches its failure manifest at `a7d659b85`, with definition
`7c81d0916913d774febe2bec8f739f95a194f3ca88056c9f1214c0f77f22fa89`.
The original gateway's public `control status 63` reports captured work 63 still
`ready`, with summary `none`. No SQL or worker activation is replayed, original
configuration files remain unchanged and the inspection node is joined.
`original-captured-inspection.json` and `original-captured-status.json` retain
the exact command and observation. This reports the original pending outcome;
a new fixture does not settle that older accepted work.

At committed SQL qualification source `528302f9a`, the complete clean SQL lane passes
all eight tasks. Its session schedule verifies 41/12/41 exact KV/Document/Table
values. The expired Table open records 58 exact attempts, one authoritative
deadline refusal and complete results for the same operation across 32- and
9-row batches. That fresh installation's operation 63 is distinct from the
older retained failure whose local numeric ID is also 63.

Earlier clean failures remain recorded:

- The initial fast check at `8fa284fed` stops on diagnostic inventory drift from
  integrated Board observation changes and the new recovery branch. After review,
  `4dd9375e1` refreshes the canonical inventory without changing a protocol
  definition or error mapping. `/var/tmp/transit-ci-u6fmmb9i` is retained.
- The SQL lane at `4dd9375e1` passes TLS, allocations, gateway, sessions, integrity
  and history, then exposes a Queue fixture error. A second ACK under a new SQL
  token is correctly rejected as `lease_fenced`, but the helper asserts success
  before returning that expected refusal. Commit `7a5dc15c1` lets this one call
  select its expected terminal outcome; other callers keep their success
  assertions and wait budgets. The failed fixture
  `/var/tmp/transit-direct-sql-wire-4m9vduin` is retained.
- The full `7a5dc15c1` SQL rerun again passes those six tasks and the fenced-ACK
  assertion, then stops at MySQL ACK's no-row assertion. Pinned Connector/Python
  9.4.0 retains a prepared cursor's prior column description after an OK packet.
  A local diagnostic reproduces `rowcount=0, with_rows=true`; an unused cursor
  gives `rowcount=0, with_rows=false` for the same response. Commit `528302f9a`
  separates CLAIM and ACK cursors while preserving both ACK assertions. The
  failed checkout `/var/tmp/transit-ci-0rvpsf1x` and fixture
  `/var/tmp/transit-direct-sql-wire-omma5lxy` are retained. Transactions were
  unreached in both failed lanes.

Neither fixture correction changes Queue execution, lease duration, returned
counts or retry semantics. A focused physical `sessions-log` run at driver
`528302f9a` passes against the exact frozen `7a5dc15c1` binaries: native,
PostgreSQL, MySQL and console CLAIM/ACK checks, original receipts after ALTER,
DROP and replacement, MySQL zero affected rows/no row result, and joined cleanup.
`mysql-ack-physical.json` records the executable hashes;
`mysql-prepared-cursor-diagnostic.log` records the connector diagnostic.

A separate clean clone at `4dd9375e1` installs only root and client compiler
dependencies. Validator generation/check passes without Station dependencies or
tracked drift. The SDK report validator accepts the complete Python async
campaign and rejects all three failed campaigns. These checks do not turn the
failed default-maintenance measurements into accepted scores.

The installation/UI lane at `528302f9a` passes its first 16 tasks, then the
declarative-browser fixture stops on `503 ControlCapacity` while observing an
already accepted native authorization change. Original change 86, begin sequence
74 and later advance sequences 75/76 remain in the retained installation
`/var/tmp/transit-browser-p3l3gge8`; its terminal status was not observed. The
failed clean checkout `/var/tmp/transit-ci-za8iwj84` and frozen executables remain
available. This refusal is not a rejection of the accepted policy change.

Commit `2fcede086` opts those observations into the existing bounded retry helper
and admits `ControlCapacity` retries only for native identity/authorization
queries. It retains the same signed query and original change, reports refusal
counts, and leaves mutation retries, runtime capacity and the existing 15-second
retry budget unchanged. Synthetic helper controls cover successful read retries
and refusals to retry commands, Table actions, snapshot closure, malformed input,
opted-out reads and unknown mutation outcomes. These helper controls are not
runtime durability evidence; the physical and clean results are recorded separately.

The focused browser schedule passes at driver `2fcede086` against frozen
`528302f9a` executables, including watch revocation, 81 durable identities,
restriction/expiry, authorization after buffering, multi-page ownership,
source-definition replacement, origin/proxy checks and the documented example.
`browser-capacity-physical.json` binds those binaries and the separately retained
original policy identity; `read-capacity-controls.json` records the helper controls.

| Committed source | Clean selection | Executed result | Evidence directory under `.cache/ci/clean/` |
| --- | --- | --- | --- |
| `2fcede086` | `fast` | 64 checks pass | `2fcede086b0b-transit-ci-06m44rsm` |
| `4dd9375e1` | `contracts` | 20 checks pass | `4dd9375e1231-transit-ci-n7qe67t7` |
| `4dd9375e1` | `sdks-scripting` | 3 tasks pass | `4dd9375e1231-transit-ci-pik0o9v3` |
| `528302f9a` | `interfaces-sql` | 8 tasks pass | `528302f9a435-transit-ci-7q79ne9b` |
| `2fcede086` | `installation-ui` | 17 tasks pass | `2fcede086b0b-transit-ci-asg4jsdl` |

Each row is verified against the clean runner's original completion metadata:
preparation succeeds, the source is clean, and every expected check/task completes
with exit zero. Runtime, SDK and contract changes are unchanged after
`4dd9375e1`; later commits repair the SQL/browser fixtures and clarify timing
wording. SQL qualification at `528302f9a` includes both ACK fixture corrections;
fast and installation/UI qualification at `2fcede086` includes the final browser
observation fix. Final documentation changes do not relabel these executed sources.

These are selected local checks, not full hosted CI, release or cross-platform
qualification. The repository selector requests all 13 lanes for this shared
change; unexecuted lanes remain the integration/release gate. Component controls,
physical schedules and these clean lanes do not turn failed performance campaigns
into accepted scores.

### Evidence and remaining gates

Raw invocations, manifests, package/driver/binary identities, samples and
predeclared policies are retained under `.cache/performance/recovery-validators/`;
failed installations remain at the private paths recorded above. `summary.json`,
`first-result-summary.json`, `recovery-checks.json`, `recovery-analysis.json`,
`original-inspection.json`, `original-release-settlement.json`,
`original-captured-inspection.json` and `sdk-diagnostic-invocations.json`
attribute the separate experiments. The validator differential corpus passes all
3,008 cases; the Node SDK test task also imports source modules with string code
generation disabled.

`clean-checks-initial.json`, `clean-checks.json`, `clean-final-checks.json`,
`clean-qualified-checks.json` and `clean-complete-checks.json` retain all clean
attempts, including failures and unreached tasks. `verified-clean-index.json`
indexes the passing original runner metadata and its hashes; it is a derived
index, not a replacement proof record. The MySQL/browser physical controls and
read-capacity helper controls retain their separate manifests and logs. Main
`db0bb4a8f` is included in these clean qualification sources; the earlier timing
experiments retain their explicitly frozen builds.

R1a and V2 have implemented controls and measured evidence. R1b's original release
outcome is settled but its failure cause is not; exact snapshot acquisition and
R1c's earlier console cancellation remain reliability obligations. Managed
batching, shared SQL/SDK settlement, deadline scheduling, history-bearing startup
and new workload measurements remain the subsequent M3/C4/D5/S6/E7 packets.
Issue #211 and the 10–100× program remain open.

## Integrated performance measurement packet — 2026-11-01

This packet implements the [current-main performance plan](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/08-gateway-architecture-and-protocol-ingress.md#current-main-performance-implementation--2026-11-01).
The initial base `f4abc3b18` was superseded during qualification by `origin/main
242499474` (PRs #320–#323). Integrated measurement and implementation source is
`a7d659b8587f98b934dc0c27079a00fefe5ea1c4`; matching artifacts use definition
`7c81d0916913d774febe2bec8f739f95a194f3ca88056c9f1214c0f77f22fa89`.
Earlier observations below retain their old source/definition. They do not qualify
the replacement or settle original uncertain work.

During these checks, main advanced again to `0c64c4b03` (PR #324), introducing
retained completed-revision manifests/readers and definition
`afac2bd84560136ca90c0683afdffb8f71d5f96568b05dd3de773ce3c5339b2a`.
That later source was reviewed for the next measurement plan. It is outside this
packet's executed timing and clean-check source; these results do not qualify
its new publication, guarded-read or recovery costs.

The reusable [installed profiles](../../../tests/performance/load/installed.md)
measure finite managed activation/successors, foreground interference, idle and
retained restart, plus verified PostgreSQL/MySQL connections under idle and
partial-startup pressure. The [SDK workload](https://github.com/spoke-sh/transit/blob/f769f960618e53ce10ab3f1c016dc9f489b237e3/tests/performance/sdk/README.md)
adds independently verified UTF-8 values and fresh-process installed Node imports.
Ordinary durability, authority, validation and server deadlines remain enabled;
maintenance-disabled diagnostics are explicitly separate. Final managed output
verification is inside the completion deadline, including a known late outcome
in failed evidence without counting it as a pass.

Station now compiles its schema validators once per module graph, eagerly,
instead of independently in three modules. Generated local certificates now
include subject/authority key identifiers required by strict clients; existing
certificates are not silently replaced. Neither change alters the shared protocol.

### Installed Node import comparison

Three alternating pairs (AB, BA, AB), five fresh processes per arm/pair, pass all
**30 imports**. Control `7e7b8ed4f` restores only the repeated Station compilation
on the integrated source (`git revert c2dc01b0c` on `a7d659b85`); the public
SDK modules match `242499474`. Client/native
archives, installer, program and measurement-driver hashes match across arms.
Only the Station archive differs. No native client is opened and no service is
contacted; package installation is outside the measured interval.

| Metric | Control median (n=15) | Candidate median (n=15) |
| --- | ---: | ---: |
| Module import | 6.398 s | 2.807 s |
| Launch through verified import | 6.489 s | 2.890 s |
| Import process CPU | 7.999 s | 3.843 s |
| Process peak RSS | 410.531 MiB | 342.988 MiB |

Import median improves **2.28×**, with 16.5% lower median peak RSS.
This is module initialization evidence, not a whole-SDK/service speed ratio,
allocation count or tail SLO. Fifteen samples per arm do not freeze numeric budgets.

### Installed managed work and connection pressure

Both managed profiles pass activation, three successor revisions, exact full
output, settled idle observation and graceful retained restart. Their output
sizes and history differ; this is a growth diagnostic, not an optimization ratio.

| Initial rows | Activation | Successors to complete verified output | Foreground baseline median (n=3) | Foreground during successors median / empirical p95 |
| ---: | ---: | --- | ---: | ---: |
| 3 | 4.687 s | 6.327, 8.625, 10.795 s (4–6 rows) | 31.7 ms | 95.3 / 325.4 ms (n=44) |
| 16 | 11.570 s | 19.033, 22.815, 27.484 s (17–19 rows) | 34.4 ms | 143.3 / 340.2 ms (n=109) |

Table attempt totals are 1,000 at small activation and 990–1,279 per successor;
the larger profile records 2,285 and 2,468–2,686 respectively. They include SHOW,
foreground reads and concurrent background work, not unique commits or exclusive
managed execution. Fixed 50 ms observation pauses and verification are included.
Both one-second settled intervals record zero Table/native attempts; installation
CPU is 40 and 30 ms. This short observation does not prove perpetual idle silence.

The small fixture restarts ready in 2.737 s and verifies all six rows in 3.732 s.
The larger fixture takes 9.621 s to readiness and 11.141 s to verified 19-row output.
These are distinct from a small otherwise empty retained installation. Computation,
retained history and recovery work must remain separate startup dimensions.

The eight-peer connection profile passes three cold logins, warm/loaded SELECT 1
operations and native control checks per protocol, plus partial-startup pressure
and joined cleanup. PostgreSQL and MySQL each admit seven additional peers and
return one observed refusal while the original session remains responsive. TLS
CA/hostname verification stays enabled. Refusal diagnostics do not establish
whether capacity or authorization caused the refusal.

The installation has 739 threads before the profile and 741 afterward. Sampled
RSS rises from 866.7 MiB to 1,982.6 MiB after both protocols; these snapshots do not
prove a leak or peak bound. The unchanged SQL host reserves 528 I/O workers for
wire capacity alone. Replacing blocking deadline races and proving progress must
precede reducing those pools.

### Startup, console and installed SDKs

Both profiles pass one fresh startup and three retained restarts, including the
first verified SQL result and retained identities. Default also passes Board gates.

| Profile | Fresh ready / first verified result (n=1) | Retained median ready / first verified result (n=3) |
| --- | ---: | ---: |
| Default embedded UI | 3.388 / 3.639 s | 0.897 / 1.106 s |
| Headless | 5.352 / 5.780 s | 0.910 / 1.256 s |

These small, differently timed campaigns do not compare UI overhead or qualify
startup budgets. They are not matched controls for the older source/host conditions.

The ordinary persistent-console campaign completes 36 verified statements, then
fails its first SELECT after DELETE with `Canceled (HY000): SqlServiceError`.
The original fixture `/var/tmp/transit-server-proof-gzl8mxcm` is retained. The
remaining statements are unreached; no complete console score or improvement is
claimed. The captured default log does not establish the cancellation's cause.

A separate fresh fixture with typed attempt counters and bounded debug tracing
passes all 47 statements. Warm SELECT median is 39 ms (n=6), INSERT 104 ms,
SELECT after INSERT 132 ms, changed UPDATE 151 ms, unchanged UPDATE 131 ms and
DELETE 174 ms (n=5 each). Tracing retains 231 events but reports 48 dropped and
32,561 suppressed events; it is not complete causal coverage. This instrumented
pass neither explains nor replaces the earlier uninstrumented failure and is not
a matched speedup over historical INSERT results. Server deadlines and automatic
maintenance are unchanged.

The default-maintenance SDK run completes all Zig cases, then Python sync's second
recorded full integer read exits during `release_snapshot` with
`catalog.Uncertain` / `UncertainOperation`. Even though row consumption preceded
the release call, the operation and joined close are not complete. The original
snapshot files remain at `/var/tmp/transit-server-proof-fc6c8_0s`. Other Python
cases and the later languages are unreached in that campaign. This is distinct
from the pre-integration acquisition `Conflict`; neither uncertain operation is
settled by a new fixture or an isolated pass.

The separately labelled maintenance-disabled campaign passes all **224 operations**:
14 cases × four languages × (one warmup + three recorded samples), plus cold starts
and joined closes. The 70-row text fixture checks empty, quoted, case/trailing-space,
non-ASCII and 480-byte values using independent signed-ID/raw-UTF-8 digests.

| SDK | Integer point / full median | UTF-8 point / full median |
| --- | ---: | ---: |
| Zig | 418.1 / 1,364.3 ms | 485.0 / 1,311.2 ms |
| Python sync | 520.8 / 1,287.6 ms | 518.6 / 1,390.9 ms |
| Python async | 554.1 / 1,417.6 ms | 572.9 / 1,461.0 ms |
| Node | 566.3 / 1,528.1 ms | 606.5 / 1,476.4 ms |

Each cell has three recorded samples. These operations include Catalog lookup,
exact snapshot retention, durable caller files, Query consumption, independent
verification and release. They are a different lifecycle from warm SQL console
queries. They establish neither a language-overhead ratio against the console nor
encoded FSST/dictionary throughput. Allocator/copy counters remain unavailable.
The isolated campaign does not qualify concurrent maintenance or settle the
original default-profile release.

### Qualification and limits

Matching ReleaseSafe runtime/native/consumer builds pass. At committed
implementation source `a7d659b8587f98b934dc0c27079a00fefe5ea1c4`, the following
checks run in independent clean-source checkouts:

| Selection | Result | Retained record under `.cache/ci/clean/` |
| --- | --- | --- |
| `just ci clean --check fast` | 64 passed | `a7d659b8587f-transit-ci-wrcdj7fp/` |
| `just ci clean --lane sdks-scripting` | Passed: installed Python, Node and Ruby schedules; Node package tests 51/51 | `a7d659b8587f-transit-ci-wbc9k56v/` |
| `just ci clean --lane installation-ui` | Passed: installation, startup logging, managed recovery, SQL lifetime/trust, Board and browser schedules | `a7d659b8587f-transit-ci-9o0y97av/` |
| `just ci clean --lane interfaces-sql` | Failed at captured Table recovery in `sql-sessions`; TLS, allocation and gateway tasks passed | Failed checkout `/var/tmp/transit-ci-a_pc2x6w/` |

The TLS schedule verifies 100 connections per protocol alternating TLS 1.2/1.3.
Warmed result allocation checks include the negative instrumentation control.
The SDK reporter also rejects the actual incomplete default-maintenance campaign.

In `sql-sessions`, the original captured Table SELECT (operation 63) remains
`ready`, unblocked and without an outcome when its 270-second terminal wait ends.
Logs record `AuthorityTimeout`, a rejected `open_view` with `DeadlineExpired`,
and the Table requester exiting with `Rejected`. The earlier SQL log also records
`sql.read.cleanup_blocked` / `Conflict`. These observations do not establish the
root cause or settle the original operation. The private fixture is
`/var/tmp/transit-direct-sql-wire-fw0zomw9`. SQL source/fixture files are unchanged
from integration base `242499474`; this does not substitute for a controlled
causal diagnosis. The failure is retained without replay or deadline changes.
The later integrity, history, log-declaration and transaction tasks are unreached;
the lane is not a pass. Its result/metadata copies and complete log are in this
packet's artifact directory. This recovery failure is an open qualification gate.

These are selected affected checks, not full repository qualification. Passing
conformance schedules do not resolve the retained performance-campaign failures.
The final documentation-only commit receives link/fence and whitespace checks;
it changes no measured implementation source.

M6's existing [Stream/Queue](../../../tests/performance/storage/log_runtime.md)
and [Station-turn](../../../tests/performance/load/station_turn.md) owners remain
the measurement entry points for those lifecycles. Their cold Queue recovery
failure is not resolved by this packet. M10 catalog retention, schema projection,
column/integrity costs and history/cardinality growth are planned measurements,
not results of these Table/SDK experiments. The 10–100× target and numeric budget
qualification remain open in [#211](https://github.com/spoke-sh/transit/issues/211).

Raw results, commands, artifacts and SHA-256 indexes are retained under ignored
`.cache/performance/integrated-main/` and `.cache/performance/current-main/`.
Each automatic run also prints its evidence location. Failed private fixtures
retain original request identities and are never reopened with a foreign definition.
Runs use pinned ReleaseSafe artifacts and execute separately from owned heavy
builds/proofs; external shared-host activity is uncontrolled. Sparse samples do
not establish tail SLOs or infer allocation counts from RSS.

Selected raw/summary artifacts under `.cache/performance/integrated-main/`:

| Artifact | SHA-256 |
| --- | --- |
| `release/bin/transit` | `196dd4ad72de388462e73ee5d880797e1302dcb3127a09960a1f16e98629012d` |
| `native-record.json` | `0bc984ab3b32359cb822b29e217f314b94e3fe3264d5cedc31e1d874466826de` |
| `node-control-packages/transit-station-0.0.1.tgz` | `7157e6469e2308bf9ebc5c03f78b4fdb2455f86086746ef48078b233d9fcded6` |
| `node-candidate-packages/transit-station-0.0.1.tgz` | `800cecda635ac4c127a5088b88d3b65182f39dfc7086063a7dccb3e01a291ae2` |
| `import-report.json` | `1cc3e682c392159c951753f73260da38be9ab42c35044735a00b529bb6433a58` |
| `managed-3-report.json` | `2b26bada25e2539ba0dbc0aebb03355ff5426e8d32bc71550abe4fd7777a8540` |
| `managed-16-report.json` | `4675dae181012a0bf38ade4b08d2f13ff0aa1a8c83885085d31db4ea2ec466d6` |
| `connections-8-report.json` | `99e7de4eaad14775131da931949a3d17cb508529f4f0826d091a79cbe2b58618` |
| `startup-default.jsonl` | `d09e44f246754c68bc45831c20d38f2fccf6b0ffe1f587c62364f7fb74659a52` |
| `startup-headless.jsonl` | `e44f8ba84ff58d903800b947df46e578b78a6ca68fb919ab4c7742e8c82d1c5a` |
| `statements.jsonl` | `364f49eaa8bcd6705e4e7514fed6e1db23eb606deacd200d9b0e2153dedd3275` |
| `statements-traced.jsonl` | `9745b8bfd08652a259361fcb489030f7e3898e673053d2a36e2360b1c5dbd165` |
| `sdk-default.jsonl` | `61360bc2fd658fd968b7b62ec48b3fdd3df8d201024bcf53ba0f5921feae591c` |
| `sdk-isolated-report.json` | `b1266eeeb46453d09c1069e85782030b967684529d9de5fbcfc70868885d499c` |
| `clean-interfaces-sql.log` | `8709b912dbba8fc248f1966e87f9700de0984fb7a5eaf2a6bc882d8f5bf97209` |
| `clean-interfaces-sql-result.json` | `a1b55a974b0389c220ad3cf6f2529a17ab49893d54a964f4731d23cf0d5e1769` |

## Pre-integration workloads and SDK initialization — 2026-11-01

These measurements precede the M6/M10 integration above and use a different shared
definition. They remain historical observations, not qualification of the
integrated source. The measurement packet follows the [current-main implementation plan](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/08-gateway-architecture-and-protocol-ingress.md#current-main-performance-implementation--2026-11-01)
on base `f4abc3b18d9a621eb9fcb2f2c10ee72a48aa2ae1`, including #313–#319.
It adds installed UTF-8 SDK reads, managed-computation/foreground observations,
and PostgreSQL/MySQL connection pressure. The reusable methods live with the
[SDK measurements](https://github.com/spoke-sh/transit/blob/f769f960618e53ce10ab3f1c016dc9f489b237e3/tests/performance/sdk/README.md) and
[installed workload measurements](../../../tests/performance/load/installed.md).

Clean measurement-driver revision is
`ff96e17d85a4af7a3c2aae4274a12fb9dce120f0`. Frozen ReleaseSafe runtime and native
client artifacts were built at `2867e1d98ad51ce540f4b4459ffaed8c0384c1b3`;
the CLI SHA-256 is `60fe7700d4aef43d724e0f2bbdb091aef65f2180ae8fc0f5949f22c247ddd6b0`.
The shared definition is
`082c5ef4fcfe2d1daa385774f5843ecf933af68d68a91df4b7d1281faf55dca1`.
Reports retain every executable, package and driver hash, including separate
native-build provenance. The original pre-certificate-fix probe uses runtime
`43606334a48643d1b00a8b6ab79d043cbd860577`; its measurements are not reassigned.

Runs use pinned Zig `0.17.0-dev.2267+48abf1a34`, Linux 6.17.0-41 x86_64,
48 logical CPUs and local ext4/NVMe. OS pages remain cached. Our builds, disk
proofs and timing campaigns run sequentially; other host activity is uncontrolled
and load is recorded. These observations do not establish tail SLOs or an overall
10–100× improvement. Synchronous durability and ordinary server deadlines remain
unchanged. Automatic maintenance is enabled except in the explicitly isolated
SDK diagnostic below.

### Installed Node import comparison

Station previously compiled its complete schema collection independently in
bridge, Catalog and Table modules. The implementation shares one eagerly compiled
collection within the module graph. Validation remains enabled at import time;
no work is deferred into the first caller operation.

Three alternating pairs use order AB, BA, AB and five fresh Node processes per
arm/pair. All **30 imports** pass constructor and installed-package resolution
checks. The control SDK source is `43606334a48643d1b00a8b6ab79d043cbd860577`;
its isolated worktree `043d0d23b` adds the identical measurement driver only.
The candidate contains optimization `c2dc01b0c`. Native and client package bytes
are identical across arms; only the Station archive differs. Each import loads
both public SDKs, opens no native client and contacts no service. Package
installation is outside the measured interval.

| Fresh-process metric | Control median (n=15) | Candidate median (n=15) |
| --- | ---: | ---: |
| Module import | 5.144 s | 2.357 s |
| Process launch through verified import | 5.235 s | 2.444 s |
| Process CPU during import | 6.501 s | 3.229 s |
| Process peak RSS | 365.9 MiB | 308.0 MiB |

Import is **2.18× faster**; the three pair ratios are 2.168, 2.192 and 2.186.
Median peak RSS decreases 15.8%. This is a module-initialization result, separate
from native-host startup and first verified service results. Fifteen samples per
arm do not meet the planned budget-freezing sample count. Allocation/copy counts
remain unavailable, rather than inferred from RSS.

### Installed outcomes and diagnostic costs

The actual persistent console passes all **47 statements** with exact values,
authoritative mutation counts and complete readback. Its warm SELECT median is
32 ms (six samples); INSERT is 615 ms, SELECT after INSERT 533 ms, changed UPDATE
787 ms, unchanged UPDATE 603 ms and DELETE 652 ms (five each). These are current
observations, not matched improvements over the historical INSERT denominator.

Both startup profiles pass fresh startup and three retained restarts, including
verified SQL and retained installation identities. Default includes Board gates.

| Startup profile | Fresh ready / first verified result (n=1) | Retained median ready / first verified result (n=3) |
| --- | ---: | ---: |
| Headless | 14.543 / 15.387 s | 1.877 / 2.450 s |
| Default embedded UI | 16.922 / 17.700 s | 2.275 / 3.378 s |

Fresh provisioning accounts for 8.422 and 9.650 seconds respectively. An additional
headless run of the earlier `43606334a` runtime under the current host conditions
also takes 17.213 seconds fresh (10.510 seconds provisioning) and 2.134 seconds
median retained readiness. These sparse, differently timed runs do not isolate a
certificate-change regression or qualify startup budgets; the earlier faster
records retain their original conditions.

The managed workload activates a 16-row projection and verifies all output rows,
then inserts one source row per successor through completed revisions for 17, 18
and 19 rows. Activation takes 53.125 seconds; successors take 57.181, 64.196 and
73.214 seconds. The corresponding typed Table attempt totals are 3,595, 2,889,
2,935 and 3,108. They include foreground reads, SHOW observations and background
activity: they are neither unique commits nor exclusive managed execution costs.

Foreground baseline median is 30.9 ms (three reads); during successors the median
is 175.2 ms, empirical p95 1,478.3 ms and maximum 3,929.2 ms (141 reads). Observations
include fixed 50 ms pauses and use the ordinary request deadlines. One settled
second records zero Table/native attempts and 20 ms installation CPU. Retained
restart verifies all 19 rows, with 10.601 seconds readiness and 12.183 seconds
launch-to-verified-output. This makes computation/history-bearing startup a
separate workload from an otherwise small retained installation.

Both connection campaigns complete with required TLS and independent hostname/CA
verification. Four additional peers are admitted for each protocol. Eight
additional attempts produce seven admitted peers and one observed refusal per
protocol, while the original session and native control remain responsive.
Three cold logins, warm/loaded SELECT 1 operations and control reads per protocol
complete; partial-startup peers are closed and all installation processes joined.
Authentication SQLSTATE or the exact PostgreSQL fatal admission diagnostic is
retained without claiming it proves the refusal's cause.

The full installation already contains 736–737 threads before the connection
workload, versus 738–739 afterward. Sampled RSS rises from 861–864 MiB before the
workload to 1,712–1,884 MiB after both protocols. These samples do not establish a
leak or a peak bound. Source inspection shows that enabling wire listeners adds
`8 * (64 + 2) = 528` reserved I/O workers at ordinary capacity, and the I/O owner
starts every worker during initialization. Progress proofs must precede reducing
that pool while blocking deadline futures remain.

### SDK text coverage and retained failures

The isolated SDK campaign passes **224 operation samples**: 14 cases × four
languages × (one warmup + three recorded samples), plus all four cold starts and
joined closes. The four text cases verify empty, point, range and complete reads
over 70 rows containing empty values, case/trailing spaces, quotes, non-ASCII
text, the inline boundary and 480-byte UTF-8 values. An independent digest checks
signed IDs, byte lengths and exact raw bytes; result order is not assumed.

| SDK | Integer point / full median | UTF-8 point / full median |
| --- | ---: | ---: |
| Zig | 469.8 / 1,201.7 ms | 445.6 / 1,162.3 ms |
| Python sync | 478.1 / 1,278.1 ms | 504.0 / 1,252.3 ms |
| Python async | 487.6 / 1,207.9 ms | 652.9 / 1,522.3 ms |
| Node | 737.8 / 1,543.7 ms | 749.1 / 1,532.3 ms |

Each case has three recorded samples. This profile disables maintenance explicitly.
It includes original Catalog/Query retention setup, durable caller files,
consumption, independent verification and release; it is not the SQL console's
warm-session lifecycle. It establishes neither a language-overhead comparison
against console nor encoded FSST/dictionary performance. Ordinary SQL/context
SDK adapters, allocator/copy counters and matched numeric budgets remain open.

The complete attempt record also retains these failures:

- The default-maintenance SDK campaign reaches Zig's full integer read and fails
  with `Conflict`, before text or other languages run. Its pending acquisition
  owner differs from the last saved snapshot owner, consistent with failure
  during the new acquisition. The original files remain at
  `/var/tmp/transit-server-proof-v4g4vupo`; the isolated pass does not resolve them.
- An additional current-source three-row managed growth campaign passes activation
  and two successors, then loses its observation transport (`BrokenPipeError`)
  during the third successor. Cleanup also reports the broken connection state.
  `/var/tmp/transit-server-proof-hkzzcek1` is retained. Later output, idle and
  restart checks are unreached; no accepted three-versus-sixteen-row comparison
  is published. The earlier three-row/one-successor probe passed at its own source.
- The first connection boundary attempt fails because libpq omits the startup
  SQLSTATE. The next reaches MySQL but strict Python certificate verification
  rejects the generated leaf's missing Authority Key Identifier. The harness now
  records the exact PostgreSQL diagnostic without inventing SQLSTATE, and local
  certificate issuance adds subject/authority key identifiers. Strict-chain unit
  verification and the subsequent real MySQL logins pass; retained certificates
  are not silently replaced.
- One initial invocation rejects a mistyped binary revision before fixture setup.
  A control-package preparation fails on missing checkout-local dependencies;
  installing locked dependencies and rebuilding completes preparation. Neither
  attempt is a runtime performance sample. The first post-TLS fast check flags
  the new helper boundaries; the reviewed diagnostic inventory is then regenerated.

### Validation and evidence

All 60 fast checks pass in the workspace and in a clean checkout at
`ff96e17d85a4af7a3c2aae4274a12fb9dce120f0`. The clean record is
`.cache/ci/clean/ff96e17d85a4-transit-ci-iyursos0/`. ReleaseSafe runtime/native and
Zig consumer builds, the focused strict TLS chain test, Node package checks
(40 tests plus type/format checks), SDK reporter controls and installed reporter
controls pass at their recorded pre-integration revisions.

The clean `sdks-scripting` lane was explicitly interrupted when the replacement
main definition landed; its partial log and checkout
`/var/tmp/transit-ci-9knrf2rs` remain retained. Individual completed schedules do
not establish a lane pass. The old-source installation/interface lanes were
not started. The integrated qualification above has a separate source and
attempt record; neither this partial run nor selected checks claim full CI.

Raw JSONL, invocation manifests, recomputed summaries, package archives and build
records are retained under ignored `.cache/performance/current-main/`.
`evidence-index.json` records their SHA-256 values and byte sizes. Automatic
runner locations remain in each invocation log, including private failed
installations. The native record copy has SHA-256
`b6d0fb335b9a0febf3ee8fe512156ed63ae67b08be5efade6144d8b82b0fa7e1`.
Reproduce from the public measurement guides with matching ReleaseSafe artifacts;
keep default maintenance and isolated diagnostics distinct and run timings
separately from heavy builds/proofs.

The [tracking issue #211](https://github.com/spoke-sh/transit/issues/211) remains
open. Its next priorities are acquisition under maintenance, managed publication
and foreground progress, proof-backed deadline/worker reduction, and startup
with retained computation/history. SDK build-time validator generation and shared
statement/result lifecycles remain separate optimization candidates. Component
string, Document/parser and spatial baselines retain their own owners and do not
inherit these installed measurements.

## Final-response deadline control and installed driver check — 2026-11-01

Clean revision `a43c275fe7ae72806764c958d431563416e63355`, current definition
`befd3999375f040599091d9e91793e16b274e32388cf8dc47d74813a2a706ddd`, fixes
a measurement gap: the final successful response now has to arrive before the
same 30-second logical deadline as incomplete replay responses. A late mutation
receipt is retained before reporting `CallBudget`. The independent report oracle
rejects late samples, and failure accounting distinguishes a failed measurement
with a known outcome from unresolved work. Deadlines and owner budgets are unchanged.

The reporting control suite passes **11/11**, including exact deadline boundaries,
final completion after replay progress, and known/unknown mutation accounting.
The clean ReleaseSafe node/proof-caller build passes **10/10 steps**. Running
`tests/performance/storage/log_runtime.py` through `tests/runner/launch.py` with
`--profiles 1 3 --warmup 1 --repeat 1` passes both Stream and Queue correctness
profiles: each verifies two rows, eight foreground calls and ten restart calls.
Each original receipt and retained selection is checked; no accepted request is
replaced to complete the run.

This is driver correctness evidence only. Unrelated build activity was present
on the host, and one measured iteration cannot establish a tail percentile or
regression budget. No artificial delay was injected into an installed response;
the deadline boundaries are independent report controls. The larger Queue cold
recovery failure below remains open.

| Artifact | SHA-256 |
| --- | --- |
| Node | `4ae3d25db73fc32337cd5ba137976ed488fbeddf1aa1d30da998a8d81e7988d1` |
| Proof caller | `74956f5948101b385c1eab0752cd38fa259efa3d05ac62689331d0eb1d25d09c` |
| `/var/tmp/transit-m6-log-deadline-controls1.log` | `4c3b3b2f85f7f81206f2731efca1a5c61f58b2f6c54d820b4003b988757b84ec` |
| `/var/tmp/transit-m6-log-deadline-build1.log` | `fb1674a866970702b98a549477a58ac429de1a6b4fa7a0f5897feb5a0d517c43` |
| `/var/tmp/transit-m6-log-deadline-smoke1.log` | `2f6db6fb4c0a0dbc9f198a556dc3005d21af46d889092e96630223760a2ef15a` |
| `.cache/performance/m6-log-deadline-smoke-1/report.json` in the clean checkout | `bd263fda2cf47a005e084e00b1611fff953a78849968cc68e74ce5e90561e7fe` |

The private installation is `/var/tmp/transit-table-log-baseline-xa1gwke1`;
the clean checkout is `/var/tmp/transit-m6-log-deadline`.

## Combined read-path cold recovery follow-up — 2026-11-01

A read-only restart of the original private installation with clean matching
source `f1e66d5cbfc9169d7d2e8aa6bc4c8336d85e0fac` still **fails** the unchanged
30-second logical deadline. This runtime ports verified-page retention, exact
Queue timer membership and bounded whole-object reads onto the original
`8e441078693f1373d69323bfeadd5cfe8c7024ec2015819bacfb2b04eaea3865`
definition. It does not open that installation with a newer definition.

The original operation `1200001` advances through ten 256-frame recovery
responses to partition 5 position 2,561, then returns `OwnerRecoveryBudget`.
One logical read was attempted, zero completed and no mutation was submitted.
No agent-owned heavy build or fault suite overlapped; host load changed from
3.293/5.374/6.317 to 3.629/5.235/6.235. This diagnostic supplies neither a
successful recovery nor a matched speedup measurement. The original requests,
receipts and installation remain retained.

The matching node SHA-256 is
`0553d1dd147abe15428a6d9f6303cd815ca21d75cb1b1ae706750748099f5ef9`;
the progress-only caller is
`4c76e93d8e8592bd79dc98ec159a8410be955b90f07df38cc0611c3de6520db6`.
The external driver is `/var/tmp/transit-m6-inspect-original-fused.py`.
Under `/var/tmp/transit-table-log-baseline-ak_56n_u/`, the report
`m6-fused-replay-investigation.json` hashes to
`20235137e549c909c3194da24697b69f75ee7bdf3ae64e4320b61a140404b5cd`;
its stdout/stderr hashes are
`90fad9e2ec9f804c2dbff54beccd97f4ab95c0bc8b94bba060639feb4070ee33`
and `96d82bd3bb184530b450b22c51a32390c3c6e739a5395cadb333fabcbc4ac77b`.
The wrapper's zero exit means that it retained its report; the recorded caller
exit is one and the recovery gate remains failed.

## Queue profile 4 recovery gate closure — 2026-11-01

The registered ReleaseSafe baseline **passes profile 4** on clean committed
source `41b371ff69e97a692e27750df0791333a1d82909`. It uses three warmups, twenty
measured iterations, 128-row unordered enqueues, sixteen-row claims, unlimited
retention, sixty-second leases, 64 active leases, one native cache page and the
unchanged catalog/log owner budgets. Automatic maintenance remains disabled.

All **3,335 workload calls** succeed, covering **3,151 durable mutations** and
**2,944 rows**, in 358.46 seconds. After SIGTERM/restart, all **3,519 recovery and
readback calls** succeed and verify the same 2,944 rows. The recovery phase takes
77.50 seconds across its individual calls, including 24 bounded recovery-progress
responses. The first original-operation lookup completes in **22.29 seconds**
under the unchanged per-call 30-second budget; the first retained-page call also
requires thirteen HTTP calls and completes in 22.13 seconds. There are no refused,
failed or unknown calls, and shutdown does not require forced kill. Original receipts,
retained selections and explicit read releases pass the independent oracle.

Observed enqueue/claim/settle p50 values are 379.16/312.30/56.85 ms; p95 values
are 1,135.59/781.60/292.07 ms. These are sequential end-to-end observations on this
host, not isolated storage latency or a matched speedup against the earlier
failed run. No owned compilation or other proof overlaps measurement or recovery;
other host activity and the OS cache remain uncontrolled. Server allocation
counts, CPU cycles and physical storage IOPS remain unmeasured.

```sh
nix develop --option eval-cache false --command zig build \
  test-log-runtime-baseline -Doptimize=ReleaseSafe -j2 -- \
  --profiles 4 --output /var/tmp/transit-m6-log-prefix-41b371ff6-profile4
```

The output directory retains the source/definition/binary/configuration report
and exact phase stdout/stderr. The report SHA-256 is
`bfb4ee2476539cd2d3296d22704a5ffb5287811205eb5b7dfce555c1d91cd469`;
node and caller hashes match the following compatible-recovery probe. The
build/driver transcript is `/var/tmp/transit-m6-log-prefix-profile4.log`. Normal successful cleanup removes
the fresh private installation; the earlier failed installation and its original
requests remain retained separately.

This closes the selected large unordered Queue recovery regression at this
revision. It does not qualify profiles 1–3 or 5–6 here, the broader baseline
extensions, provider recovery, transactional Station or the full M6 gate. Earlier
failed runs and their diagnostic follow-ups remain separate evidence below.

## Queue eligibility prefix recovery probe — 2026-11-01

Clean runtime source `41b371ff6` adds
[verified prefix reuse](storage.md#verified-queue-eligibility-prefixes-across-transitions--2026-11-01)
on top of the earlier bounded page/bitmap cache changes. Its ReleaseSafe node
build passes 7/7 steps. A read-only probe restarts the retained failed
`9dda42ffd` installation with this compatible node, the original configuration
and the exact original caller. Definition remains
`afac2bd84560136ca90c0683afdffb8f71d5f96568b05dd3de773ce3c5339b2a`;
no stored interpretation changes.

The **first lookup passes in 23.10 seconds** under the original 30-second logical
budget and verifies the exact original receipt for operation `1200001`. The
canonical request SHA-256 remains
`cf1f1fbf50429770b806b7f9ce9dcaff108a637944cd99ca6e2f4f35aecd9232`.
No mutation or new identity is submitted. Startup takes 1.57 seconds; shutdown
joins SIGTERM without forced kill. Node read counters increase by 303,585 read
syscalls and 393,665,978 logical bytes; kernel device-read bytes remain zero.
These counters describe this probe, not physical IOPS or a matched comparison.

The node SHA-256 is
`5f8d818a82b70bae7e9405641f91b03a5bb110fb1d4895c82e42f3c716409ece`;
the caller retains hash
`a0614d9243348e81a5111c18282b6d81133cece58a5107a02b5b679c4bcc6d0e`.
The private installation at `/var/tmp/transit-table-log-baseline-t7nf7bt2`
retains `executables/node-41b371ff6`,
`m6-prefix-inspection-41b371ff6.json` and paired stdout/stderr. The build
transcript is `/var/tmp/transit-m6-visibility-node-build.log`.

This establishes compatible original-outcome recovery in one diagnostic probe.
It does not retroactively pass the earlier failed workload, establish a fresh
registered workload/restart result, qualify all six profiles or supply a latency
regression threshold. No owned build or other proof overlaps this probe; other
host activity and the OS cache remain uncontrolled.

## Queue cache follow-up retains the recovery failure — 2026-11-01

Clean source `9dda42ffd5158bce0b90998dae8f4515e16d01cc` runs the registered
ReleaseSafe log baseline with `--profiles 4`, three warmups and twenty measured
iterations. This source includes the
[bounded Queue cache reuse](storage.md#bounded-queue-cache-reuse--2026-11-01)
and keeps definition
`afac2bd84560136ca90c0683afdffb8f71d5f96568b05dd3de773ce3c5339b2a`.

The workload phase verifies all **3,335 calls**, **3,151 durable mutations** and
**2,944 rows**, with no refused, failed or unknown call. It takes 1,032.74 seconds.
The node then exits through SIGTERM and restarts. The first original-operation
lookup **fails** with `OwnerRecoveryBudget`: ten responses each validate 256
records, reaching partition 2's exclusive position 2,561 without completion.
The recovery phase takes 32.48 seconds before returning the failure. The logical
30-second budget, 256-record step bound, original identity `1200001`, native
one-page cache and catalog/log 16-page caches are unchanged. No mutation is
attempted during this failed read. The component read-count improvement does
not establish a completed recovery or an installed speedup.

The report and raw phase transcripts are retained under
`/var/tmp/transit-m6-log-cache-9dda42ffd-profile4`; the build/fixture transcript is
`/var/tmp/transit-m6-log-cache-profile4.log`. Original canonical requests,
receipts and installation remain private at
`/var/tmp/transit-table-log-baseline-t7nf7bt2`. Its `executables` directory
preserves matching binaries checked against the report: node SHA-256
`ba17fba21c3fda870d24dd4a8437267dc6f8cfd4fcb2295a680b551c4468668a` and caller
`a0614d9243348e81a5111c18282b6d81133cece58a5107a02b5b679c4bcc6d0e`.

A read-only follow-up restarts those same binaries with the original configuration.
Its first inspection again fails after 32.9 seconds; a second inspection completes
in 14.0 seconds and verifies byte-equivalent original receipt data. The canonical
request hash is unchanged. No mutation or new identity is submitted. The retained
installation's `m6-original-inspection.json` and paired transcripts record both
attempts. Eventual original-outcome recovery does not pass the first-lookup gate.

This is a failed selected-profile run, not a completed six-profile baseline.
An owned documentation build overlaps the beginning of workload measurement;
no owned build or fault run overlaps the restart lookup. Other host activity is
uncontrolled. Latency distributions in the report therefore remain diagnostic
observations, not a matched performance comparison. Profiles 1–3 and 5–6 are
not executed in this run, and the earlier full-profile failure remains intact.

## Installed Stream/Queue baseline and cold recovery deadline — 2026-11-01

The six-profile installed workload **failed** on clean source
`1c4106d5470cc028fe6e9c444d1be94f7f5e0573`, definition
`8e441078693f1373d69323bfeadd5cfe8c7024ec2015819bacfb2b04eaea3865`.
Profiles 1–3 completed three warmup and twenty measured iterations and verified
their original receipts, retained selections and exact payloads after restart.
The 128-row unordered Queue profile completed all 3,335 foreground calls,
including 3,151 durable mutations, but its first original-operation lookup
after restart exceeded the existing 30-second logical recovery deadline. Nine
incomplete recovery responses preceded `OwnerRecoveryBudget`; no mutation was
attempted during that failed recovery. Profiles 5–6 did not execute.

| Completed profile operation | Samples | p50 / p95 (ms) |
| --- | ---: | ---: |
| Stream single-row append | 20 | 584.193 / 751.257 |
| Stream 128-row append | 20 | 586.633 / 754.616 |
| Single-row Stream page | 20 | 6.660 / 7.881 |
| 128-row Stream page | 20 | 14.877 / 17.811 |
| Queue single-row enqueue | 20 | 403.609 / 446.782 |
| Queue single-row claim | 20 | 450.063 / 480.221 |
| Queue single-row ACK | 20 | 365.503 / 380.958 |

The fourth profile's foreground observations remain in the failed report:
twenty enqueues have p50/p95 9,076.220/13,774.941 ms, 160 claims have
3,619.896/5,746.025 ms, and 2,560 ACKs have 419.298/759.441 ms. These
observations do not qualify that profile's recovery or the whole baseline.
The failed recovery denominator is one attempted logical read, zero successes,
one failure and zero mutations; none of the foreground outcomes are discarded.

```sh
python3 -B tests/runner/launch.py tests/performance/storage/log_runtime.py \
  zig-out/bin/transit-node zig-out/bin/transit-direct-table-proof \
  --output .cache/performance/log-clock-fixed-baseline-1 \
  --profiles 1 2 3 4 5 6 --warmup 3 --repeat 20
```

The local disk, ReleaseSafe workload retains 128-byte payloads, one sequential
caller, unlimited retention, 60-second leases, 30-second caller deadlines and
10,000-ms configured clock uncertainty. The 48-CPU Linux 6.17.0-41 host's initial
load averages were 16.736/23.646/28.407. No agent-owned heavy builds or fault
suites overlapped measurement; other host work was uncontrolled. This is not a
matched speedup comparison with earlier runs. Per-phase owner budgets, client
allocation counts, node I/O/RSS and raw samples remain beside the report.
Server allocations, storage IOPS and CPU cycles remain unmeasured. Sealed/cold
payload reads, groups, waits, delays, expiry and offered load remain outside
these completed profiles; their absence does not close M6's baseline gate.

The report SHA-256 is
`1b8ea81df96d0cd5d72a6da9648da78787c21a8c884c889db9ac470e33309787`.
Matching node/caller hashes are
`b4b5351ebbd3e2e235a4402ceb2f44864939fda2f003849ad686cad62bbefba3`
and `dfd70a25f0efb12c6121d5d243b0b6fb196773e7253608d4df1121e2e61210c5`.
The private installation `/var/tmp/transit-table-log-baseline-ak_56n_u`
preserves the original requests, receipts, configuration and matching binaries.
Later read-only investigation must preserve those identities and cannot turn
this failed run into a passing measurement.

A read-only follow-up restarts the same installation with that node and an
`1c4106d54` caller modified only to emit the owner's recovery position. The
original operation remains `1200001`, the 30-second logical deadline is unchanged,
and no mutation is submitted. Nine responses advance by 256 frames each, from
partition 5 position 257 to 2,305, then the read fails with `OwnerRecoveryBudget`.
The owner is advancing; this is not repeated replay of the same prefix. The
follow-up is diagnostic evidence, not another qualified performance run or a
completed inspection. Its caller SHA-256 is
`4c76e93d8e8592bd79dc98ec159a8410be955b90f07df38cc0611c3de6520db6`.
The retained installation's `m6-replay-investigation.stdout` has SHA-256
`13775cc3d56403301438f1bac4c610928a8a0404fe18eff77017d90731cce42f`,
and `m6-replay-investigation.json` records matching runtime/caller attribution.

A second read-only follow-up applies only the
[verified-page cache change](storage.md#queue-replay-cache-provenance--2026-11-01)
to the original matching runtime: source
`8925ddf1f04287e404583034f54e83151424e161` on `1c4106d54`, retaining the
same `8e441…` definition and caller above. Its node hash is
`de1ff98f308965d52c67951e1a54a53521068b39bb0c4b5d77ad060d33cb4f0a`.
This follow-up also **fails** the unchanged 30-second logical budget. Ten
256-frame responses reach partition 5 position 2,561 before
`OwnerRecoveryBudget`; the original operation is still `1200001`, with no
mutation attempted. No owned builds or fault checks overlap; starting host load
is 5.746/6.904/8.463. Different host conditions and an incomplete read do not
establish a matched speedup. The cache change alone does not close recovery.

The retained installation's `m6-cache-replay-investigation.stdout` has SHA-256
`90fad9e2ec9f804c2dbff54beccd97f4ab95c0bc8b94bba060639feb4070ee33`;
`m6-cache-replay-investigation.json` has SHA-256
`f652ebf8b8693eb73a3cd2b4cc9d565b8b4c450454f89b1412c400dce7bca0f4`.
The failed read and cleanly joined node are diagnostic evidence, not a passing
baseline or permission to resubmit the original mutation.

A subsequent `strace` diagnostic separates startup from the same original
operation's request interval. It classifies object descriptors by fixed storage
family in memory, retaining aggregate counts rather than filenames or payloads.
Startup opens 242,530 object descriptors and 80,941 object payloads. During
1,024 replayed frames, the request interval opens 66,934 bitmap descriptors and
33,467 bitmap payloads, plus 37,530 index descriptors and 18,765 index payloads.
Native-page opens are 138 descriptors and 69 payloads. This attributes most
observed request-time file opens to direct bitmap/index storage, not native
authorization. It does not establish CPU attribution or isolated latency.

The traced original read still fails `OwnerRecoveryBudget` at position 1,025;
no mutation is attempted. Runtime/caller and definition match the preceding
follow-up, and no owned heavy work overlaps. Starting host load is
7.421/7.925/8.814. The retained installation's
`m6-cache-replay-families.json` has SHA-256
`124630d017e37b3118c374c56d3dcfb4ccea0d83268a0eb6dfc0d919c4f8c918`;
its `.stdout` has
`c4d5b40f1d48131a8762ddf0db20888611a0e1145e139d26027a53042997021a`.
The external diagnostic driver `/var/tmp/transit-m6-profile-original-families.py`
has SHA-256
`c34eef180085b7dfc85a05025ec396397ce20d58c88360f608699994f87ea635`.
Tracing and classifier I/O make this diagnostic unsuitable for a performance gate.

## Installed Stream/Queue partial baseline and clock refusal — 2026-11-01

The six-profile [installed log workload](../../../tests/performance/storage/log_runtime.md)
**failed** on clean source `91d217cbd37bde345639f5be033eca554c7019c1`,
definition `88f775c8616770581cd647680929e7352ca239d43ecb51c9552da5d660c3ec65`.
The first three profiles completed three warmup and twenty measured iterations,
then verified every original receipt, retained selection and payload after a
SIGTERM restart. Their independent oracles cover 23 single-row Stream payloads,
2,944 payloads in 128-row Stream appends and 23 single-row Queue payloads.
These completed profiles supply initial observations; they do not make the
six-profile run a pass.

| Completed profile operation | Samples | p50 / p95 (ms) |
| --- | ---: | ---: |
| Stream single-row append | 20 | 667.687 / 1,363.635 |
| Stream 128-row append | 20 | 796.223 / 1,665.209 |
| Single-row Stream page | 20 | 5.983 / 7.798 |
| 128-row Stream page | 20 | 15.313 / 21.005 |
| Queue single-row enqueue | 20 | 569.677 / 2,117.166 |
| Queue single-row claim | 20 | 630.019 / 1,421.354 |
| Queue single-row ACK | 20 | 457.285 / 1,051.735 |

The fourth profile stopped during warmup with native cause `ClockRollback` on
ACK operation `1200177`. Its 188 attempted calls include 187 successes and one
unknown outcome, with no terminal rejection. The two FIFO profiles did not run.
Reopening the retained installation with the matching node and inspecting the
saved original request returned a null receipt; that observation does not prove
rejection. No mutation was resubmitted. The private installation
`/var/tmp/transit-table-log-baseline-bj2j4lpz` retains the original request, node
log, inspection output and inspection report. Clock samples were not captured
at the failed call, so its precise cause cannot be reconstructed from this run.

The run uses ReleaseSafe binaries, local disk, 128-byte payloads, one sequential
caller, unlimited retention, 60-second leases, a 30-second client timeout and
10,000-ms configured clock-error allowance. The native cache has one page;
catalog and partition caches each have sixteen. Per-phase `owner_budgets`
records the separate index, tail, candidate and scheduling limits. Automatic
maintenance is absent. The Linux 6.17.0-41 x86_64 host exposes 48 logical CPUs;
starting load averages were 32.041 / 33.395 / 39.315. No agent-owned heavy build
or fault suite overlapped measurement; other host work was uncontrolled.

```sh
just test::log-runtime-baseline \
  --output .cache/performance/log-baseline-batched-1 --warmup 3 --repeat 20
```

The ignored report has SHA-256
`d99736bc271f8140ba4b9397bcb413556664e865f936d656e290f069396cb8de`.
Matching node/caller SHA-256 values are
`da782babf971422c6a4b53764102d9091050797fcd9e7197f0f183d9f1370085` and
`036cb5fae86ca59da1153298bba523fbe8c9861357cad84e93e0cc201533c8d3`.
Raw JSONL, per-phase allocation counts, node usage and restart results remain
beside the report. p99, server allocations, CPU cycles and storage IOPS remain
unmeasured. Sealed/cold reads, groups, waits, delays, expiry and concurrent load
remain outside these completed profiles.

An earlier 128-row Queue correctness smoke at clean `f41050b9a` passed one
warmup and one measured iteration, all 256 payload checks and restart recovery;
its one measured enqueue took 15,320.271 ms. That is not enqueue percentile
evidence. `.cache/performance/log-batched-smoke-1/report.json` has SHA-256
`c6b9e852e57cb866129920191d7b1d4e58ea07a5bcb96060b38cd8c4d9c65537`.
Before private candidate/index batching, the corresponding run timed out on
enqueue `1200001`; inspection of its original private installation also found
no receipt. Different populations and host conditions prevent a matched speedup
claim. Both failed runs remain failures, independent of later improvements.

### Clock-envelope regression follow-up

The [local clock owner](../../../apps/transit-node/LocalLogClock.zig) now uses
the configured uncertainty envelope rather than the varying reported kernel
error. This prevents a narrower error estimate from moving the accepted upper
bound backwards while UTC advances. Actual UTC rollback, missing authority and
samples outside the configured allowance still refuse. The failed measurement
above did not capture the clock samples needed to establish this as its cause.

On clean pre-rebase source `c8cf13a0a766b9d7ff178426cc5189a1da1e4e11`, with
definition `88f775c8616770581cd647680929e7352ca239d43ecb51c9552da5d660c3ec65`,
the following component/native composition check passed all four tests:

```sh
zig build test-local-catalog \
  -Dlocal-catalog-filter='local log clock' \
  -Dlocal-catalog-filter='log privileges' \
  -Doptimize=ReleaseSafe --summary all
```

The controlled-time Queue fixture checks timeout at UTC 154 with a five-ms
allowance (lower bound 149), then visibility at UTC 155 (lower bound 150) and
accepted upper bound 160. Its one-second wait budget is unchanged. The run also
executes the existing native log authorization and physical-maintenance checks.
Compilation took four minutes with 3 GB reported peak RSS; execution took
fourteen minutes with 89 MB reported peak RSS. These are check-run resource
observations, not workload latency measurements.

Raw output is retained at `/var/tmp/transit-m6-log-clock-tests3.log`, SHA-256
`09f161c5b2de879e0810fe3d9e462dd04da33bc88f6f99f140eebdd86936da6f`.
An earlier run with the old controlled-time expectation was deliberately stopped
and is not a pass. The later rebase retains the clock patch but adopts main's
different current definition; this earlier pass does not qualify those new
binaries or complete the failed six-profile benchmark.

## Installed Station handler baseline — 2026-11-01

The [handler workload](../../../tests/performance/load/station_turn.md) passed
on clean source `6c4e101162238981107b518262ea616f24746c56`, shared definition
`88f775c8616770581cd647680929e7352ca239d43ecb51c9552da5d660c3ec65`.
One real GenServer handles one input, checks and replaces one 128-byte state
value, and publishes one outbound cast intent. Three warmup turns precede
20 measured turns. All 23 inputs, state observations and original outbox entries
pass the independent oracle; the final state and all 23 outputs pass again after
a SIGTERM node stop and fresh node/caller start. Both stops exit through SIGTERM
without fallback SIGKILL. No recipient or courier runs.

| Observation | Result |
| --- | ---: |
| Confirmed measured turns / refused / failed / unknown | 20 / 0 / 0 / 0 |
| Turn latency p50 / p95 | 440.153 / 607.804 ms |
| Turn latency minimum / maximum | 351.472 / 834.707 ms |
| Measured client allocation attempts / successes | 757 / 757 |
| Measured client remap attempts / successes | 940 / 910 |
| Measured client requested / acquired backing bytes | 286,565 / 274,280 |
| Node lifetime peak resident bytes during measurement | 57,102,336 |
| Node read / write byte deltas over the whole measure phase | 4,096 / 9,777,152 |

The timer includes preparing each accepted input, public permit/view/commit work,
the handler, and writing private pending/receipt files. Input admission and
verification are outside individual turn timing. Allocator counters cover the
public native client/HTTP transport and exclude the private recorder. Whole-phase
node counters also include provisioning, warmup and verification. p99, server
allocator counts, CPU cycles, storage IOPS and client RSS remain unmeasured.
These samples establish a comparison workload, not an absolute Station target
or a zero-allocation result.

The run used the pinned Zig `0.17.0-dev.2267+48abf1a34` ReleaseSafe toolchain,
native local disk storage, one resident page and one sequential worker, with
unchanged 10-second request and 30-second read-view budgets. The shared Linux
6.17.0-41 x86_64 host exposes 48 logical CPUs; starting load averages were
33.427 / 29.693 / 22.687. No agent-owned heavy build or other proof overlapped
this run; unrelated host work and the OS page cache were uncontrolled.

```sh
just test::station-turn-baseline \
  --output .cache/performance/station-baseline-1 --warmup 3 --repeat 20
```

The ignored report at `.cache/performance/station-baseline-1/report.json` has
SHA-256 `a1b1f0d909675876a959a380987afa7d485122a601403206f461fba21556291a`.
It retains source/toolchain, machine, raw samples and executable/driver identities.
Node/caller SHA-256 values are respectively
`5e2ca111fe780859e9062490f184ecef72dc6ce5de723caa5835cc5eb47fabdf` and
`dabe217b25fe72e45754b63117ddc29f486b36f20ac0e6a8f5ecc5c40d90335a`.
The first correctness run at `6720aaa43` completed two handler turns but failed
serializing its report's caller path; `.cache/performance/station-smoke-1/` and
its private installation remain retained. The corrected two-turn run at
`6c4e10116` completed both measurement and restart verification before this
20-sample run. Neither failed nor small-sample runs contribute to these timings.

## Executable hashing and installed SDK measurement — 2026-11-01

The [startup owner](../../../apps/transit-cli/docs/server.md#logging-and-readiness)
now distinguishes native authorization operations, journal checkpoints and nested
SQL preparation work. Its reporter validates the span tree and reports exclusive
work separately from inclusive parent time. Executable identity still verifies
SHA-256 over every byte; the streaming implementation uses the pinned OpenSSL
library's CPU dispatch. There is no size/mtime shortcut or retained hash cache.

The matched experiment freezes the instrumented control before that hash change
and the candidate after it, on base `a000b8d18449fdee7901955d0c94417ceeab32eb`.
The exact embedded CLI identities are `23bdce7bab295b5182ab227a03787419a8cb756a-dirty`
and `97c7b3c509f7044e8a9cda70cd3f2d39e3e9c1dd-dirty`; those build identities are
preserved. Control/candidate CLI SHA-256 values are
`7419dd032f353efcf3cb32fbe4a30706943c11cde95c66f183e2e75510178b12` /
`c303d21f6c3cf1cdb116e241ef99e73c548c2e37fd8f1910d07bd9ca9c69a2c0`.
The standalone node, query host, SQL gateway and Board binaries are identical
between arms. Clean driver revision `42214e3a131861be3cce86f1386b5d0371f34430`
records their individual hashes. Later integration with main does not reattribute
these timings to the integrated source.

Three pairs per profile alternate control/candidate order AB, BA, AB. Each arm
creates one fresh installation, verifies SQL, writes the known row, and verifies
that row and retained installation/provisioning identities through three restarts.
All **48 info-level launches** complete. Headless uses standalone roles; default
uses the embedded roles with Board/application management. Readiness includes the
existing SQL and authorized Board gates, with every observer retry inside the
original elapsed time and deadline.

| Profile / launch | Samples per arm | Ready median, control → candidate | First verified result median, control → candidate |
| --- | ---: | ---: | ---: |
| Headless / fresh | 3 | 4.129 → 3.208 s | 4.498 → 3.599 s |
| Headless / restart | 9 | 1.867 → 0.797 s | 2.198 → 1.145 s |
| Embedded UI / fresh | 3 | 3.899 → 3.349 s | 4.133 → 3.574 s |
| Embedded UI / restart | 9 | 1.234 → 0.868 s | 1.443 → 1.069 s |

The separate debug campaign completes 32 launches: three headless pairs and one
default pair, with the same fresh/three-restart schedule. Headless retained
artifact-validation median falls **1.236 → 0.216 s**; readiness falls
**2.519 → 1.475 s**. Default fresh readiness in its single pair instead increases
**12.316 → 13.494 s**. An extension planned two more default pairs but aborts on
its first candidate launch: readiness and SQL verification succeed, while 34
suppressed telemetry events make the work trace incomplete. This is **32 passed
and one failed diagnostic attempt**, with the remaining extension invocations
unreached. The failure is retained; no rate limit is raised. Complete fast debug
attribution needs bounded aggregate reporting or another qualified approach.

Both campaigns use ReleaseSafe, pinned Zig `0.17.0-dev.2267+48abf1a34`, Linux
6.17.0-41 x86_64 with 48 logical CPUs and ext4 on local NVMe. OS/server caches are
retained; fresh installation does not mean cold device. No owned heavy build or
proof overlaps timing, but other host activity is uncontrolled. Large differences
between the info/debug campaigns cannot establish instrumentation overhead.
Synchronous durability, authority checks and readiness deadlines are unchanged.
These exploratory samples do not qualify final p95 budgets, aged recovery or the
planned minimum of 50 fresh and 50 restart samples per arm/profile. They do not
establish an overall 10–100× improvement.

Raw invocation plans, samples and recomputed summaries remain under ignored
`.cache/performance/startup-sdk-followup/`. `startup-evidence-index.json` records
their SHA-256 values and has SHA-256
`59ace3f029ab865a84d5da1c6e23a0c886a3926dc65c713d8293c1c4e24d8114`.
`startup-info-*.jsonl` is the normal campaign; `startup-headless-*.jsonl` and
`startup-default-*.jsonl` retain diagnostic successes and the failed extension.
`startup-debug.jsonl` is the earlier one-fresh/one-restart attribution probe.
These local artifacts are not distributed with the repository.

The new [SDK workload](https://github.com/spoke-sh/transit/blob/f769f960618e53ce10ab3f1c016dc9f489b237e3/tests/performance/sdk/README.md) executes public
Zig, installed Python synchronous/asynchronous wheels and Node packages outside
the checkout. One complete campaign on driver revision `42214e3a1` verifies
**240 workload calls: 200 steady samples and 40 warmups**, ten cases per language, exact
values/counts/digests and terminal coverage. All four consumer trees close and
join. Package installation, cold opening, first verified response, operation
latency and process-tree resource snapshots are separate measurements.

| Consumer | Metadata p50 | Point query p50 | Full 70-row query p50 | One-row write p50 | Eight-row write p50 | Observed process-tree RSS |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Zig | 3.82 ms | 479.85 ms | 1286.54 ms | 124.54 ms | 174.57 ms | 14.5 MiB |
| Python sync | 4.40 ms | 498.39 ms | 1291.72 ms | 126.28 ms | 167.83 ms | 54.7 MiB |
| Python async | 5.21 ms | 527.45 ms | 1439.85 ms | 123.85 ms | 172.33 ms | 54.9 MiB |
| Node | 5.13 ms | 580.86 ms | 1391.80 ms | 136.73 ms | 186.49 ms | 444.8 MiB |

Single launch-to-first-verified metadata observations are 13.7 ms (Zig),
267.4 ms (Python sync), 275.3 ms (Python async) and 5437.3 ms (Node). Node
records 5342.6 ms inside SDK module import and 33.2 ms opening its clients;
this identifies module initialization for profiling, not a repeated cold-start
distribution or an explained allocation cause.

Consumer timings include original-request persistence, complete snapshot/query
lifecycle and bounded canonical value verification. RSS is a post-workload
process-tree observation, not an allocation counter or a common cross-language
peak. Allocation and copy counts are explicitly unavailable. Five steady samples
per case establish harness operation and candidate bottlenecks, not comparative
SDK gains or numeric regression budgets. The native provenance record identifies
`8861e0cef61358f2b64fa332ff2c3e0c3ac605f4` with dirty source SHA-256
`47281f88308b1b8e51196752ab44080977856f9d25e13ba164fdf29ce53cea78`;
installed native artifact hashes match that frozen ReleaseSafe build. The driver
and native build retain separate provenance.

This complete SDK campaign explicitly disables automatic Table flush/archive/
compaction in its private fixed-data fixture; foreground durability is unchanged.
The default-maintenance attempt failed an exact snapshot frontier conflict and
remains failed. No fresh snapshot or original operation is silently substituted.
Other development attempts failed unsupported ORDER BY, the original order-sensitive
oracle and a package-shim identity check; their raw attempts are retained and do
not contribute passing samples. The corrected independent oracle canonicalizes
bounded rows without asserting SQL order, and native identity checking examines
the installed executable rather than the package-manager launcher script.

`sdk-complete.jsonl` has SHA-256
`2983124297afc11fe272e83a712240d87b296312bf1d0d53741061b30a093ce0`;
its automatic copy is `.cache/performance/sdk/runs/campaign-dolz6970/observations.jsonl`.
The reporter independently accepts its complete phase/repetition inventory.
Existing installed Python and Node Catalog/Query recovery schedules separately
pass 383 and 193 public requests after installer-helper extraction, covering
lost replies, process replacement, retained reads and current revocation. These
are correctness schedules, not additional performance samples.

The unchanged-base direct maintenance proof fails during archive/compaction
convergence: `HttpConnectionClosing`, `MaintenanceTimeout`, and WAL recovery
required after a possible timed-out mutation. `maintenance-control.log` and the
private fixture `/var/tmp/transit-table-maintenance-e3szc3c5` retain the evidence.
The exact latency cause remains unestablished; the operation deadlines and WAL
poison/recovery gates remain intact. This and the default SDK frontier conflict
keep maintenance qualification open.

Before integration, known-digest/arbitrary-chunk hashing tests, CLI lifecycle,
server logging/privacy, startup reporter controls and SDK oracle/report controls
pass. The candidate bootstrap/gateway/rollback suite passes in 47.74 s, including
changed-executable rejection, older-history rejection, original provisioning
receipt recovery and revoked-worker refusal. These do not replace the subsequent
clean-source lane results.

Integrated validation uses `8aed48703782dde9d3cae29907f7fbd100e62838`, rebased
onto main `c8d060cb2`. The first clean installation attempt at `79f4beda9` finds
missing EVP symbols in the operation fixture. Its shared CLI-support module now
links libcrypto directly; the remaining compiler jobs in that failed run were
stopped after the linker failure. The corrected clean run builds that fixture
and passes its first thirteen installation/UI tasks, including logging,
single-executable startup, direct SQL/fault/lifetime checks, configured SQL/TLS,
local authentication, Board and Board query recovery.

The corrected run then fails `launchers::local::test-station` on unexpected
courier-proxy connection refusals. The retained node log records three owner
reopen events for `WalRecoveryRequired` and approximately two-second
`/v1/command` timeouts with uncertain outcomes; it does not identify the underlying
I/O or wait cost. The query completes before cleanup, but
that does not satisfy the proxy's independent no-unexpected-error check. Preserve
`.cache/performance/startup-sdk-followup/clean-installation-ui-fixed.log` and
`/var/tmp/transit-ci-p7qgzmrj/src/.cache/launchers/local/station-f57bd2` for that
failure. The exact cause of the WAL recovery remains unresolved. The original
lane leaves workbench and declarative-browser tasks unreached. The normal local
launcher shutdown subsequently stops the failed proof's remaining owned services
while retaining its data and keys.

The clean scripting lane passes all three installed Python, Node and Ruby tasks.
Its evidence is `.cache/ci/clean/8aed48703782-transit-ci-xod350j6/`.
The clean core attempt passes 59 fast checks, diagnostic error/outcome/grammar
checks, the host flake check and 19 contract checks. Its native run is deliberately
interrupted after more than 30 minutes with storage suites still active, rather
than declared passed. The runner ultimately records 2,053 of 2,054 native tests
passed and `branch ancestry resolves deep disk history beyond cache and
branch-local clocks` terminated by the injected INT signal. This is an operator
interruption, not an observed assertion failure or established deadlock.
`check::core` exits after 2,099.79 seconds; its later diagnostics/history steps and
the remaining 27 lane tasks are unreached. The checkout at
`/var/tmp/transit-ci-msffpfjg`, `clean-core.log` and `core-interruption.json` retain
the source, partial result and interruption record. This is not a complete core
or whole-suite qualification.

Independent continuation in the unchanged clean installation checkout passes
`transit-board::workbench-test`: exact 145-row traversal, empty/metadata results,
definition guards, read-only admission, capacity and terminal revocation. The
separate `test::declarative-browser` attempt fails during migration planning,
before browser coverage: the CLI cannot discover a local SQL service. Its private
fixture is `/var/tmp/transit-browser-y5rhff4o`; `ui-declarative-continuation.log`
retains the failed command and diagnostic. These continuations do not turn the
failed installation/UI lane into a pass.

The independent `bindings::runtime-boundary` check passes: 24 source-invalidation
controls, evaluation-cache controls, actual filtered Nix Transit/gateway builds
and executable help checks, and rejection of disabled/missing test inputs. The
runtime source excludes SDK and test trees. `runtime-boundary-continuation.log`
records that result separately from the interrupted core lane.

The first integrated SDK smoke attempt completes its 30 Zig/Python workload
calls but fails before Node installation because the reused clean checkout lacks
compiled TypeScript outputs for the installer's package-identity check. It is a
failed campaign, retained as `sdk-integrated-smoke.jsonl` with private fixture
`/var/tmp/transit-server-proof-_qeo8ced`. Preparing those outputs with the pinned
TypeScript compiler preserves the original packaged artifacts and their identity
checks; the [workload guide](https://github.com/spoke-sh/transit/blob/f769f960618e53ce10ab3f1c016dc9f489b237e3/tests/performance/sdk/README.md) now documents
that preparation when reusing packages from another checkout.

The focused ReleaseSafe `test-cli-lifecycle` check passes in that same committed
clean checkout, including executable-hash identity tests. A subsequent intended
complete SDK attempt (`sdk-integrated-complete.jsonl`) instead fails during Zig's
eight-row write after eight verified workload calls: `HttpConnectionClosing`
terminates the consumer and joined close fails. Its private installation and
saved original operation remain at `/var/tmp/transit-server-proof-d84tke2c`.
The retained manager log does not explain the connection closure; no write is
replayed as new work and this attempt remains failed.

A separate Node-only campaign then passes ten cases and joined close, and its
reporter accepts the complete inventory (`sdk-integrated-node.jsonl`, automatic
copy `campaign-ermv7kvz/observations.jsonl`). Both failed integrated attempts and
this Node campaign use clean driver/native source `8aed48703782`, the same
declared artifacts and the explicit maintenance-disabled profile. The verified
prefixes and separate Node pass do **not** establish one complete integrated
four-language campaign or a new performance scorecard. That gate remains open.
`integration-evidence-index.json` records the integrated run/log hashes and has
SHA-256 `6b80f27201e6cbcc31e94d54ad22e8e6cda8e1f24cba622586f8deb01cc1f466`.


## Installed startup publication reduction — 2026-10-31

The [startup workload](../../../tests/performance/README.md#installed-startup)
compares frozen ReleaseSafe binaries from control
`a52ea10cf74ace63634581927cd35e122ec18cb4` and candidate
`76ab6352f356c4946c676daf19c19b8c928400a3`, using clean driver source
`6addec46c7b085d09f5451b09eb9afbb11e442ff`. The candidate batches private native
pages, overlaps independent file barriers, rotates enrolled workers conditionally
and avoids rewriting unchanged derived files. These observations precede the
integration of main's branch-foundation changes; they do not qualify later source.

Each of five alternating pairs per profile creates a fresh installation, checks
an empty SQL result, inserts exactly `(1, 73)`, then checks that row through two
graceful restarts. Every restart must retain installation identity and provisioning
receipts. Headless uses standalone role binaries; the default profile uses the
embedded roles with Board and application management enabled. External readiness
includes the existing SQL/gateway gates and, for Board, a verified authorized atlas
read. Its bounded retries count toward the same launch deadline and elapsed time.

All **60 attempted launches** complete with exact result verification and no
telemetry loss. All 30 candidate launches complete in one supervisor attempt;
20 of 30 control launches do. The control records 13 extra attempts: six failed
provisioning phases and seven failed worker phases. Failed attempts and backoff
remain in the successful launch's elapsed time; the records do not establish the
specific transport/storage cause of each failed phase.

| Profile / launch | Samples per arm | Ready median, control → candidate | First verified result median, control → candidate |
| --- | ---: | ---: | ---: |
| Headless / fresh | 5 | 61.119 → 21.707 s | 62.166 → 23.062 s |
| Headless / restart | 10 | 10.411 → 3.208 s | 11.186 → 3.975 s |
| Embedded UI / fresh | 5 | 76.259 → 22.836 s | 77.316 → 23.767 s |
| Embedded UI / restart | 10 | 7.856 → 2.666 s | 9.518 → 4.074 s |

| Profile / launch | Observed readiness range, control | Observed readiness range, candidate |
| --- | ---: | ---: |
| Headless / fresh | 60.264–138.864 s | 18.270–45.317 s |
| Headless / restart | 8.099–24.154 s | 3.044–5.920 s |
| Embedded UI / fresh | 63.548–94.587 s | 20.486–35.725 s |
| Embedded UI / restart | 7.047–21.045 s | 2.460–7.397 s |

Retained worker activation has median phase time 6.225 → 0.510 seconds headless
and 5.342 → 0.536 seconds with embedded roles. Fresh provisioning has median
37.120 → 12.996 seconds headless and 42.161 → 12.944 seconds with embedded roles.
Phase totals include every supervisor attempt in that launch.

These are iteration probes on a shared Linux x86_64 host with 48 logical CPUs,
Linux 6.17.0-41, ext4 on `/dev/nvme0n1p2`, pinned Zig
`0.17.0-dev.2267+48abf1a34` and default JSON info logging. Recorded one-minute load
ranges from 14.09 to 38.58. No agent-owned build or heavy proof runs during this
campaign; other host work is uncontrolled. OS caches are not evicted. A fresh
installation is not a cold-device measurement. Both arms use unchanged configured
durability, residency and deadlines; the candidate additionally reserves eight
private page slots. Fresh worker enrollment moves into provisioning, so the
fresh worker-phase reduction alone would overstate the activation optimization.

The roughly threefold readiness improvement also reduces launch-to-first-verified
result. It does not establish the roadmap's 5-second/1-second targets, p95/p99,
aged-history recovery, allocation/CPU/I/O budgets or an SDK throughput improvement.
The [larger acceptance campaign](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/08-gateway-architecture-and-protocol-ingress.md#installed-startup-reduction-plan--2026-10-31)
remains open; no startup regression budget is frozen from these samples.

Executed through the shared launcher in pinned `nix develop`, for each frozen
artifact prefix and profile:

```sh
python3 -B tests/runner/launch.py tests/performance/console/console_latency.py \
  "$prefix/bin/transit" "$prefix/bin/transit-node" "$prefix/bin/transit-query-host" \
  --startup-restarts 2 --binary-revision "$revision"
# Add --startup-default for the embedded UI/application profile.
```

Ignored records under `.cache/performance/startup-implementation/` retain all
twenty `paired-*.jsonl` files, the exact invocation order in `campaign.json`, and
their hashes, complete executable/helper identities and recomputed statistics in
`campaign-summary.json` (SHA-256
`2257418579335bdada495a74a8317d28d3c7bc9c45f5b3876cf2483634e7b01e`).
The driver SHA-256 is
`b5d3bd2b3676c84d5e11bf1cdf024c2d567490ed263ae48a6b706a6ec91fd76e`;
control/candidate CLI hashes are
`51e73ca3bb214d20132ec1e95203a0ce32842b211d8e721bdf76e38a98b0ffe2` /
`5b4bb6eea868a7f0f232eeeac920f00f3c9cbd726784c70449e660488ddb507d`.
These local artifacts are not distributed with the repository.

Two preliminary failures remain separate from this final-observer campaign.
The traced control receives HTTP 503 before its old observer waits for SQL
readiness; it records 5,642 completed fsyncs with 9.623 ms median duration.
Their summed 71.416 seconds span processes and are not a critical-path estimate.
`control-fsync.trace` has SHA-256
`7ebd87898a6132dfa05d4e1eec63b48056899ac7757947d8bdccabc773fc6881`.
The first default candidate probe receives Board HTTP 429 because the observer
reads inside Board's 100 ms read interval; `candidate-default-probe.jsonl` has
SHA-256 `77b7b925611fcc8bce9f43b778ec45abb7b6df54afbb19e69d3e841e7286eadc`.
The final observer counts these retryable responses within the original deadline,
requires actual readiness and still rejects denial. Neither preliminary failure
is erased or relabeled as a passing sample.

Post-integration correctness checks use source
`c4b2390f91fb691c8896c28966eff4185f88b931` and later test/fixture corrections;
they do not replace the frozen-binary timing campaign above. The local storage
schedule passes 193 SIGKILL cases and 13 injected I/O failures, and native
collection passes 29 SIGKILL cases. The object-publication model passes its
one-/two-key configurations (397/3,907 distinct states) and five removed-barrier
negative controls per configuration. These are process-death, injected-error and
finite-model results, respectively, not physical power-loss qualification.
SQL lifetime and installation-fault schedules pass, including recovery of the
original worker-rotation receipt after manager loss and refusal after principal
revocation. Debug startup observations complete with 375 fresh and 24 retained
work records without telemetry loss.

The full server lifecycle passes with the co-hosted fault-node build from
`40beb9521` and diagnostic driver from `b9502896e` in 170.60 seconds. An earlier
attempt at the same runtime source returns `SqlOutcomeUnknown` during
`ALTER TABLE` after transient authority connection closure. Its installation
and logs remain retained; the later pass does not establish that failure's cause
or resolution. Configuration inventory and reply-loss injection were corrected
to cover the existing request-memory budgets and co-hosted execution boundary.
The logging proof now validates the documented flat loss records explicitly;
it requires unchanged loss counts across its SQL replacement assertions.
The performance observer continues to refuse any telemetry loss.

Ignored records in the same evidence directory include `storage-faults.log`,
`object-publication-model.log`, `server-faults.log`, `integrated-lifetimes.log`,
`integrated-debug.jsonl`, `server-core-owner.log` (failed),
`server-core-owner-diagnostic.log` (passed) and
`server-logging-loss-records.log`. Their scope does not establish a full-suite
pass, retained-history performance or the final startup targets.

The clean installation/UI lane at `9ce0bc22e` passes thirteen tasks before
failing the Station launcher readiness proof: native request deadlines cause
owner reopening, and the proxy records connection refusal/closure despite
completing the timed replacement/query assertions. A second run of that clean
source passes nine tasks before the configured SQL test fails its final read
after explicit TLS replacement. Neither cause is resolved by these observations;
the lane is not qualified. The workbench/declarative-browser tasks are not reached.
Both runs and their private installations remain retained, with top-level logs
`clean-installation-ui-9ce0bc22eb82.log` and
`clean-installation-ui-9ce0bc22eb82-retry.log` in the same evidence directory.
An earlier logging-parser failure is corrected by explicit loss-record validation;
that correction does not turn the two later failures into passes.

Clean core, storage/query, SQL interface and SDK checks subsequently use source
`190066c07a7de83e6f551543afd2af4e565118e6`. The earlier core attempt found an
application-signing digest fixture that still used the preceding definition;
the regenerated fixture passes both the independent Python generator and focused
Zig signing check. That core run was interrupted after the known failure. The
corrected core attempt passes 58 fast checks before interruption to serialize
disk validation; neither attempt completes the core lane.

The clean storage/query lane passes thirteen of its twenty-four tasks, including
the complete local-catalog proof and direct Table/Queue service profiles. Its
fourteenth task, direct Table maintenance, fails during concurrent foreground
writes and retained reads: a two-second maintenance timeout leaves the native
owner requiring recovery, and the writer, reader and inspection receive
`AuthorityUnavailable`. The operation plan and failed installation remain
retained. The cause is unresolved, and the ten later tasks are not executed.
Neither the operation deadlines nor correctness assertions are relaxed.

The clean SQL interface lane passes all five tasks: TLS, result allocations,
wire gateway, sessions and transactions. The complete run takes 2,032.87 seconds,
including preparation within the tasks. The clean SDK conformance lane passes
all seven tasks in 1,690.74 seconds: declarations, native bindings, logical values,
interoperability, SQL packages, gRPC faults and connector preparation. Its
interoperability proof passes all ten installed-language counter/query pairings,
including restart and lost-receipt recovery. These results qualify the selected
checks at the recorded source, not a full-suite or release pass.

The local `qualification-artifacts.json` index records hashes for 28 focused logs,
clean-lane logs and copied reports under `clean-reports/` in the same evidence
directory. Its SHA-256 is
`cddd34e7e135e1bca147e62248b9387c7594ac9db13347897e696e1353c011c8`.
It retains the failed and interrupted attempts alongside the completed checks.

## Installed startup phase attribution — 2026-10-31

The [startup workload](../../../tests/performance/console/startup.py) measures
fresh provisioning separately from graceful retained restart, using the
[supervisor timing events](../../../apps/transit-cli/docs/server.md#logging-and-readiness).
The executed working tree is based on `0e2fba44727ca858bd1e8e4a775b62fbcf1a665d`;
the report records its pre-measurement tracked diff and every binary/helper hash.
The new `Startup.zig` SHA-256 is
`7974dd29cc65699798dee84d76cdb225c5f817ff568eb95c3c06d1a07fc123f0`;
`Server.zig` is
`e1575335c66e0bb3e365809868d0dfe610d787c92d66a4fd2896f951e78c2376`.

Executed inside pinned `nix develop`:

```sh
just test::console-latency --startup-restarts 2
```

The ReleaseSafe Linux x86_64 run uses the default headless local installation,
48 logical CPUs, `/var/tmp` on ext4 `/dev/nvme0n1p2`, and no residency/deadline
overrides or cache eviction. Initial load averages are 12.14/11.87/8.22 on this
shared host. Each start passes existing core/SQL readiness and complete typed
console readback. The fresh result is empty; a subsequently inserted `(1, 73)`
row survives both restarts along with installation identity and provisioning
receipts. No measured attempt retries or reports telemetry loss.

| Elapsed observation (seconds) | Fresh | Restart 1 | Restart 2 |
| --- | ---: | ---: | ---: |
| External time to readiness | 59.081 | 8.550 | 7.898 |
| Installation validation/preparation | 1.389 | 1.184 | 1.185 |
| Provisioning | 35.036 | <0.001 | <0.001 |
| Worker activation/initialization | 7.738 | 5.185 | 5.090 |
| Table readiness | 6.730 | 0.009 | 0.010 |
| SQL setup | 6.519 | 1.182 | 1.029 |
| Separate console verification | 1.527 | 0.736 | 0.736 |

The selected phase rows are not the whole startup; the raw report retains every
phase, total and unattributed remainder. This points to fresh provisioning and
repeated worker activation as profiling priorities. Phases include waits and
child/provider work and do not establish CPU, fsync or allocation attribution.
There is one fresh sample and two same-installation restarts, no matched control,
no cold-device condition, no latency percentile and no demonstrated speedup.
The run excludes Board, aged retained history and unclean recovery.

Local raw JSON records are retained at
`.cache/performance/startup-2026-10-31.jsonl`, SHA-256
`d9e15bf325b6219b6294b15c39c22ef43008a62b44ee3e31f1bc228771d3655a`;
the sibling `.log` preserves the original combined build/runner stdout.
These ignored local artifacts are not distributed with the repository.

Selected validation passes: `zig build test-cli-lifecycle -Doptimize=ReleaseSafe`,
`just test::server-logging`, all 13 console reporting controls, documentation
links and `just transit-docs::check`. The separate logging fixture's fresh startup
recovers after a provisioning `HttpConnectionClosing` failure; that attempt is
not part of the successful three-sample measurement above. Logging checks cover
phase timing, parent attribution, terminal/JSON/off output, retained restart and
early admission failure. No committed-source clean lane, full repository suite
or cross-language SDK performance campaign was executed.

## Pipelined batch writes, cached client-token progress, deduplicated `OperationBinding` claims, and same-turn SQL coordination — 2026-10-30

Building on `1db733365`, commits `37685ecb7`, `2b61da3cd`, and `5c4081e95`
pipeline multi-file batch writes before `fsync`, cache recent client-token
progress records in [`DirectCatalogStore`](../../../packages/zig/transit-catalog/src/DirectCatalogStore.zig),
skip duplicate [`OperationBinding`](../../../packages/zig/transit-catalog/src/OperationBinding.zig)
object writes when `.stage` has already persisted the binding, and reuse
same-turn prepared metadata and session fencing across [`transit-catalog`](../../../packages/zig/transit-catalog/README.md),
[`transit-query-direct`](../../../packages/zig/transit-query-direct/README.md),
[`transit-sql`](../../../packages/zig/transit-sql/README.md), and
[`transit-sql-service`](../../../packages/zig/transit-sql-service/README.md):

- **Pipelined batch writes before `fsync` (`37685ecb7`):**
  [`LocalFiles`](../../../packages/zig/transit-backend-local/src/LocalFiles.zig)
  exposes `stage` and `publishStaged` so [`DataAllocations`](../../../packages/zig/transit-backend-local/src/DataAllocations.zig)
  and [`NativeAllocations`](../../../packages/zig/transit-backend-local/src/NativeAllocations.zig)
  pipeline `createFileAtomic` + `writeStreamingAll` across all allocation records
  in a batch before issuing per-file `sync` + `link` and the shared directory
  barrier. [`DiskObjects`](../../../packages/zig/transit-storage/src/DiskObjects.zig)
  pipelines `prepareContent` / `publishStagedContent` and `prepareRecordName` /
  `publishRecordName` across `putImmutableBatch` while preserving single-chunk
  `.checks` elision (`needsChecksFile`) and multi-chunk `.checks` staging
  verified by
  [`local_storage_faults.py`](../../../tests/storage/local/local_storage_faults.py).
- **Bounded recent client-token cache and duplicate `OperationBinding` elision (`2b61da3cd`):**
  [`DirectCatalogStore`](../../../packages/zig/transit-catalog/src/DirectCatalogStore.zig)
  maintains a 16-entry ring buffer (`recent_tokens`) of `ClientToken.Progress`
  records populated on `publish` (`.client_token`) and `tokenRecord` and cleared
  on `recoverSinceOptions`, avoiding repeated catalog WAL reads and JSON parses
  during `client_progress.inspect` and `client_progress.update`.
  [`OperationBinding.claimStored`](../../../packages/zig/transit-catalog/src/OperationBinding.zig)
  and `claimStoredInTree` check `objects.head(object_key)` and verify the
  existing stored binding via `lookupStored` + `requireSame` before calling
  `putImmutable` / `stageObject`, eliminating two redundant `"TOPBIND1"`
  object writes on `.client_token = .bind` and `.commit_saved` after
  [`DirectTableIntentStore.stageWithBinding`](../../../packages/zig/transit-catalog/src/DirectTableIntentStore.zig)
  has already persisted the binding during `.stage`.
- **Same-turn prepared metadata and session fencing reuse (`5c4081e95`):**
  [`DirectTablePreparedDml`](../../../packages/zig/transit-catalog/src/DirectTablePreparedDml.zig),
  [`DirectTablePreparedDdl`](../../../packages/zig/transit-catalog/src/DirectTablePreparedDdl.zig),
  and [`DirectTablePrepared`](../../../packages/zig/transit-query-direct/src/DirectTablePrepared.zig)
  retain the table `Definition` metadata and `create_owner` validated during
  `prepare` and expose `bindPrepared(..., fresh_prepared: bool)`.
  [`ReadCache`](../../../packages/zig/transit-sql/src/ReadCache.zig) adds
  `acquireCurrentWithMetadata` so `Session.acquireRead` reuses the `metadata`
  from `DirectTablePrepared.prepare` without a second `.lookup` RPC.
  [`Statement`](../../../packages/zig/transit-sql/src/Statement.zig),
  [`DatabaseRuntime`](../../../packages/zig/transit-sql/src/DatabaseRuntime.zig),
  [`Session`](../../../packages/zig/transit-sql-service/src/Session.zig), and
  [`Registry`](../../../packages/zig/transit-sql-service/src/Registry.zig) add
  `bindWritePrepared`, `submitPrepared`, and `executePrepared` so ad-hoc SQL
  execution reuses the `fence`, `checkValues`, `.lookup`, and `.check`
  performed during `host.begin()` and `host.prepare()` in the same command turn.
  Per-statement instrumented RPC counts (`attempts`) drop from
  `{"local:table": 17, "local:native": 1}` to
  **`{"local:table": 9, "local:native": 1}`** across `INSERT`, `UPDATE`, and
  `DELETE` (a 47% reduction in `local:table` RPCs), and from
  `{"local:table": 16, "local:native": 3}` to
  **`{"local:table": 15, "local:native": 3}`** on warm `SELECT`.

At `5c4081e95`:

- `just test::storage-io-faults` passes **11/11**.
- `zig build test-local-storage-faults` passes **193/193** SIGKILL crash-recovery
  schedules.
- `zig build test-sql-gateway -Doptimize=ReleaseSafe` passes completely with
  **999** Table requests (`exact_token_recovery: true`, `station_sends: 0`,
  `station_turns: 0`).
- `just test::console-latency --statements --repeat 1 --cycles 1 --warm-reads 50`
  and `--statements --repeat 5 --resources` pass all statements on the shared
  Linux x86_64 host (`ReleaseSafe`, pinned Zig `0.17.0-dev.2267+48abf1a34`;
  sampled under concurrent host NVMe `fsync` load `load_average` 6.23–12.09,
  with per-statement `node_cpu_seconds` of `0.03–0.04 s` on warm `SELECT` and
  `0.06–0.07 s` on `INSERT`/`UPDATE`/`DELETE`):

| Statement | Samples | Min (ms) | Median p50 (ms) | p95 (ms) | Max (ms) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Warm empty `SELECT` (`--warm-reads 50`) | 50 | 24.0 | 29.0 | 38.0 | 51.0 |
| Warm one-row `SELECT` (`--warm-reads 50`) | 50 | 22.0 | 29.0 | 32.0 | 51.0 |
| Warm `SELECT` (`--repeat 5 --resources`) | 6 | 31.0 | 34.0 | — | 45.0 |
| `SELECT` JSON after `INSERT` / `UPDATE` / `DELETE` | 3 | 26.0 | 29.0 | — | 29.0 |
| `INSERT` (host NVMe `fsync` load avg 6.2–12.1; `node_cpu` 60–70 ms) | 5 | 903.0 | 925.0 | — | 989.0 |
| `SELECT` after `INSERT` (`node_cpu` 80–110 ms) | 5 | 570.0 | 599.0 | — | 1646.0 |
| Changed `UPDATE` (`node_cpu` 70–80 ms) | 5 | 843.0 | 1420.0 | — | 1578.0 |
| Unchanged `UPDATE` (`node_cpu` 60–70 ms) | 5 | 783.0 | 989.0 | — | 1197.0 |
| `SELECT` after `UPDATE` (`node_cpu` 80–90 ms) | 5 | 557.0 | 726.0 | — | 1418.0 |
| `DELETE` (`node_cpu` 60–70 ms) | 5 | 911.0 | 1134.0 | — | 1997.0 |
| `SELECT` after `DELETE` (`node_cpu` 80–90 ms) | 5 | 594.0 | 732.0 | — | 1381.0 |

## Single-chunk `.checks` elision, coalesced DML intent staging, and warm `ReadCache` eviction — 2026-10-30

Building on `4adae5c04`, commits `b07e9b559`, `08699352b`, `0453946b7`, and
`8a8c1293e` eliminate single-chunk `.checks` sidecar files, directory reopens in
[`LocalFiles`](../../../packages/zig/transit-backend-local/src/LocalFiles.zig),
separate DML intent and operation-binding staging calls, and redundant
`pin_status`/`lookup` RPCs during warm [`ReadCache`](../../../packages/zig/transit-sql/src/ReadCache.zig)
eviction:

- **Single-chunk `.checks` elision and persistent `LocalFiles` directory handles (`b07e9b559`):**
  [`DiskObjects`](../../../packages/zig/transit-storage/src/DiskObjects.zig)
  already stores the complete object SHA-256 in the 60-byte `.meta` file (`TOBJ1`)
  and verifies it on `readDiskPayload`. For objects fitting in a single chunk
  (`<= chunk_bytes = 64 KiB`, which covers all B-tree pages, receipts, operation
  records, pins, intents, and bindings), the 32-byte `.checks` file is an
  identical copy of `.meta`'s SHA-256 digest. `putImmutable` and
  `putImmutableBatch` now omit `.tmp.checks` / `.checks` creation, `fsync`, and
  `rename` when `bytes.len <= self.options.chunk_bytes`, and `verifyRange`,
  `readVerifiedRange`, and `recoverPartialWrites` derive the single-chunk digest
  directly from `meta.sha256` when `.checks` is absent (while retaining `.checks`
  for multi-chunk objects `> 64 KiB` and backward compatibility with existing
  on-disk `.checks` files). This reduces single-object `putImmutable` from 5
  `fsync`s to 4 (`2n + 2` instead of `3n + 2` for batches of `n` single-chunk
  objects) and halves staging `open`/`write`/`rename` syscalls.
  [`LocalFiles`](../../../packages/zig/transit-backend-local/src/LocalFiles.zig)
  syncs `dir.handle` directly in `syncDir` instead of reopening `"."` on every
  atomic file save.
- **Coalesced DML intent and operation-binding staging (`08699352b`):**
  [`OperationBinding`](../../../packages/zig/transit-catalog/src/OperationBinding.zig)
  exposes `encodeData`, and [`DirectTableIntentStore`](../../../packages/zig/transit-catalog/src/DirectTableIntentStore.zig)
  adds `stageWithBinding` so [`DirectTableDispatch.stage`](../../../packages/zig/transit-catalog/src/DirectTableDispatch.zig)
  coalesces the `"TDI1"` (`direct-intents/<sha>.data`) and `"TOPBIND1"`
  (`data-operations/<sha>.data`) objects into a single `putImmutableBatch` call
  on first staging instead of two sequential `Backend.put` calls.
- **Warm `ReadCache` eviction `pin_status` and `lookup` elision (`0453946b7`):**
  When [`ReadCache.acquireCurrent`](../../../packages/zig/transit-sql/src/ReadCache.zig)
  replaces a live in-memory cached snapshot pin (`cached != null`), `to_release`
  already carries its verified `handle` from `.pin`. Instead of calling
  `closeOriginalPin` (`.pin_status` + `.release`) followed by a second `.lookup`
  RPC, `acquireCurrent` releases the verified handle directly via `.release` and,
  when `to_release` belongs to the same table object, advances
  `selected.position.next_lsn` by 1 (falling back to `.pin_status` + `.lookup`
  in the existing `error.Conflict` retry loop if a concurrent writer raced with
  `.release`), reducing post-mutation `SELECT` from 7 local Table RPCs and 5
  native queries to 5 local Table RPCs and 3 native queries.

At `8a8c1293e`:

- `just test::storage-io-faults` passes **11/11**.
- `zig build test-sql-gateway -Doptimize=ReleaseSafe` passes completely in
  **26.07 seconds** (down from **28.17 seconds** at `2d6ceaf0d`, **104.20 seconds**
  at `4d0a98b6b`, and `>300 s` before `9cfe38b9c`) with **968** Table requests
  (`exact_token_recovery: true`).
- `just test::console-latency --statements --repeat 5 --resources` and
  `--statements --repeat 1 --warm-reads 50 --instrument` pass all statements on
  the shared Linux x86_64 host (`ReleaseSafe`, pinned Zig
  `0.17.0-dev.2267+48abf1a34`):

| Statement | Samples | Min (ms) | Median p50 (ms) | Max (ms) |
| --- | ---: | ---: | ---: | ---: |
| Warm empty `SELECT` (`--warm-reads 50`) | 50 | 24.0 | 36.0 | 47.0 |
| Warm one-row `SELECT` (`--warm-reads 50`) | 50 | 29.0 | 36.0 | 57.0 |
| Warm `SELECT` (`--repeat 5 --resources`) | 6 | 44.0 | 45.0 | 53.0 |
| `INSERT` | 5 | 122.0 | 130.0 | 158.0 |
| `SELECT` after `INSERT` | 5 | 107.0 | 123.0 | 151.0 |
| Changed `UPDATE` | 5 | 166.0 | 192.0 | 229.0 |
| Unchanged `UPDATE` | 5 | 138.0 | 157.0 | 182.0 |
| `SELECT` after `UPDATE` | 5 | 144.0 | 175.0 | 178.0 |
| `DELETE` | 5 | 148.0 | 166.0 | 179.0 |
| `SELECT` after `DELETE` | 5 | 153.0 | 158.0 | 208.0 |

## Batched auxiliary staging, deduplicated allocation reads, and client-token index deduplication — 2026-10-30

Building on `54e176fd0` (`f9a46d2a3`), commits `461a76332`, `ff8f404cc`, and
`2d6ceaf0d` eliminate redundant object staging, duplicate allocation inventory
reads, and unchanged client-token B-tree index rewrites across the storage,
local backend, and catalog layers:

- **Direct-commit `Dml.stage` elision and batched auxiliary object staging (`461a76332`):**
  [`TableDmlIntent`](../../../packages/zig/transit-storage/src/TableDmlIntent.zig)
  exposes `expectedContentWithSchema` so [`TablePartition.commit`](../../../packages/zig/transit-storage/src/TablePartition.zig)
  computes the deterministic `"TDMLREQ1"` digest against the resident
  `self.declaration.schema.schema` without staging an unreferenced
  `table-intents/<sha>.data` object on committed direct DML (while preserving
  `Dml.stage` on rejection paths before `writeOperation`).
  [`TreeStore`](../../../packages/zig/transit-storage/src/TreeStore.zig)
  generalizes `TreeStore.Batch` via `stageObject` to coalesce auxiliary
  immutable objects (`TableEvidence` receipts and operations, `TableSnapshot`
  pins, and `.tseg` segments `<= 24,616` bytes) into the same
  `putImmutableBatch` group as candidate B-tree pages.
- **Deduplicated allocation inventory reads and directory syncs (`ff8f404cc`):**
  [`DiskWal`](../../../packages/zig/transit-storage/src/DiskWal.zig) syncs
  `self.dir.handle` directly instead of reopening `"."` on every directory
  barrier and tracks `has_metadata` per partition state so `appendFrames` does
  not reopen, stat, read, and hash `part-N.meta` on every append after metadata
  creation.
  [`DataAllocations`](../../../packages/zig/transit-backend-local/src/DataAllocations.zig),
  [`NativeAllocations`](../../../packages/zig/transit-backend-local/src/NativeAllocations.zig),
  and [`Backend`](../../../packages/zig/transit-backend-local/src/Backend.zig)
  pass already-loaded `previous`/`existing` allocation records into
  `recordTrackedWithPrevious` / `recordBatchTrackedWithPrevious` and
  `recordTrackedWithExisting` / `recordBatchTrackedWithExisting`, eliminating
  the second per-key disk read and SHA-256 verification under the inventory lock.
- **Client-token B-tree deduplication and batched operation bindings (`2d6ceaf0d`):**
  [`DirectCatalogStore`](../../../packages/zig/transit-catalog/src/DirectCatalogStore.zig)
  stores the immutable 32-byte `key.digest()` in `client_operations` and
  `client_pending` (resolved through `client_tokens` on `clientOperation` and
  `clientPage`), so `clientIndices` never rewrites `client_operations` on
  progress updates (`prior != null`) and only updates `client_pending` when
  `prior.?.pending != state.pending`.
  [`OperationBinding`](../../../packages/zig/transit-catalog/src/OperationBinding.zig)
  and [`CatalogIntentCodec`](../../../packages/zig/transit-catalog/src/CatalogIntentCodec.zig)
  add `claim*InTree` and `stageInTree` so [`DirectCatalog`](../../../packages/zig/transit-catalog/src/DirectCatalog.zig)
  flushes control-plane operation bindings and DDL intents in the same
  `TreeStore` batch as catalog B-tree pages.

At `2d6ceaf0d`:

- `just test::storage-io-faults` passes **11/11**.
- `zig build test-sql-gateway -Doptimize=ReleaseSafe` passes completely in
  **28.17 seconds** (down from **104.20 seconds** at `4d0a98b6b` and `>300 s`
  before `9cfe38b9c`, a **3.7×** additional speedup and **>10.6×** cumulative
  speedup) with **967** Table requests (`exact_token_recovery: true`).
- `python3 -B tests/runner/launch.py tests/performance/console/console_latency.py .cache/transit-latency/release/bin/transit .cache/transit-latency/release/bin/transit-node .cache/transit-latency/release/bin/transit-query-host --statements --repeat 5 --resources`
  and `--statements --repeat 1 --warm-reads 50` pass all statements on the
  shared Linux x86_64 host (`ReleaseSafe`, pinned Zig
  `0.17.0-dev.2267+48abf1a34`):

| Statement | Samples | Min (ms) | Median p50 (ms) | Max (ms) |
| --- | ---: | ---: | ---: | ---: |
| Warm empty `SELECT` (`--warm-reads 50`) | 50 | 33.0 | 38.0 | 49.0 |
| Warm one-row `SELECT` (`--warm-reads 50`) | 50 | 30.0 | 38.0 | 63.0 |
| Warm `SELECT` (`--repeat 5 --resources`) | 6 | 40.0 | 41.0 | 56.0 |
| `INSERT` | 5 | 143.0 | 148.0 | 164.0 |
| `SELECT` after `INSERT` | 5 | 128.0 | 145.0 | 150.0 |
| Changed `UPDATE` | 5 | 162.0 | 206.0 | 212.0 |
| Unchanged `UPDATE` | 5 | 152.0 | 153.0 | 174.0 |
| `SELECT` after `UPDATE` | 5 | 150.0 | 176.0 | 192.0 |
| `DELETE` | 5 | 162.0 | 177.0 | 183.0 |
| `SELECT` after `DELETE` | 5 | 177.0 | 212.0 | 214.0 |

## Batched allocation inventory, cross-tree index staging, and SQL validation trimming — 2026-10-30

Commits `9cfe38b9c`, `00fca46d4`, and `4d0a98b6b` (on `main` `54e176fd0`) reduce
per-batch allocation inventory sync calls, coalesce candidate index-page staging
across B-trees, and remove duplicate current-command authorization and client-token
lookups:

- **Batched allocation inventory persistence (`9cfe38b9c`):**
  [`DiskWal.appendFrames`](../../../packages/zig/transit-storage/src/DiskWal.zig)
  and [`LocalWal.appendFrames`](../../../packages/zig/transit-storage/src/LocalWal.zig)
  append a batch of frames to one partition in a single segment write/sync and
  metadata update (three `fsync`s instead of `3m`).
  [`DataAllocations`](../../../packages/zig/transit-backend-local/src/DataAllocations.zig)
  and [`NativeAllocations`](../../../packages/zig/transit-backend-local/src/NativeAllocations.zig)
  cache their queue head after first load, write individual marker files via
  [`LocalFiles.saveWithoutDirSync`](../../../packages/zig/transit-backend-local/src/LocalFiles.zig),
  and persist `head.json` plus a single directory sync across the batch in
  `Backend.putBatch` and `Backend.putNativePages`.
- **Cross-tree candidate index-page coalescing (`00fca46d4`):**
  [`TreeStore.Batch`](../../../packages/zig/transit-storage/src/TreeStore.zig)
  buffers and deduplicates staged B-tree pages across index trees during a
  candidate mutation in
  [`TablePartition`](../../../packages/zig/transit-storage/src/TablePartition.zig),
  [`DirectCatalog`](../../../packages/zig/transit-catalog/src/DirectCatalog.zig),
  and [`DirectCatalogStore`](../../../packages/zig/transit-catalog/src/DirectCatalogStore.zig),
  serves buffered pages on cache misses during multi-row mutations, and flushes
  them in full `putImmutableBatch` groups of up to eight pages before `publish`.
- **SQL statement validation and token-lookup trimming (`4d0a98b6b`):**
  Removes duplicate `binding.require` checks within single prepare/bind calls
  in `DirectTablePrepared`, `DirectTablePreparedDml`, and
  `DirectTablePreparedDdl`, avoids repeating `Self.lookupState` in
  `DatabaseRuntime.submit` after `Registry.execute`'s pre-prepare token check
  (while reconciling contended concurrent submissions on `bindWrite` or `bind`),
  and reuses fresh single-command preparation evidence across `Session`,
  `transit-postgres`, and `transit-mysql` while preserving revalidation before
  disclosure and across subsequent batches.

At `4d0a98b6b`:

- `just test::storage-io-faults` passes **11/11**.
- `zig build test-sql-gateway -Doptimize=ReleaseSafe` passes completely in
  **104.20 seconds** with **1,041** Table requests (`exact_token_recovery: true`),
  including the unchanged 67-row atomic `INSERT` within the existing 10-second
  node request and 300-second helper budgets.
- `python3 -B tests/runner/launch.py tests/performance/console/console_latency.py .cache/transit-latency/release/bin/transit .cache/transit-latency/release/bin/transit-node .cache/transit-latency/release/bin/transit-query-host --statements --repeat 5 --resources`
  and `just test::console-latency --statements --repeat 1 --warm-reads 50` pass
  all statements on the shared Linux x86_64 host (`ReleaseSafe`, pinned Zig
  `0.17.0-dev.2267+48abf1a34`):

| Statement | Samples | Min (ms) | Median p50 (ms) | Max (ms) |
| --- | ---: | ---: | ---: | ---: |
| Warm empty `SELECT` (`--warm-reads 50`) | 50 | 30.0 | 36.0 | 47.0 |
| Warm one-row `SELECT` (`--warm-reads 50`) | 50 | 30.0 | 37.0 | 41.0 |
| Warm `SELECT` (`--repeat 5 --resources`) | 6 | 37.0 | 40.0 | 49.0 |
| `INSERT` | 5 | 158.0 | 175.0 | 181.0 |
| `SELECT` after `INSERT` | 5 | 147.0 | 155.0 | 266.0 |
| Changed `UPDATE` | 5 | 202.0 | 221.0 | 244.0 |
| Unchanged `UPDATE` | 5 | 169.0 | 174.0 | 185.0 |
| `SELECT` after `UPDATE` | 5 | 155.0 | 201.0 | 208.0 |
| `DELETE` | 5 | 171.0 | 194.0 | 202.0 |
| `SELECT` after `DELETE` | 5 | 210.0 | 223.0 | 237.0 |

These measurements run on a shared host without CPU affinity or frequency
isolation; the account-wide token/commit envelope (`#211` W6) and
reconstructible allocation bookkeeping (`#211` W5b) remain open for the tighter
`<20 ms` interactive write target.

## Bounded publication console attempts — 2026-10-30

The [storage change](storage.md#bounded-immutable-publication-groups--2026-10-30)
reduces object-publication sync calls, but these installed-console attempts do
**not** establish a latency improvement. Both use the persistent statement driver
with `--statements --repeat 1 --cycles 5`, default service deadlines and independent
row/count checks. No owned build or disk test runs alongside the timed commands;
unrelated work continues on the shared host, without affinity or frequency control.

The control is frozen ReleaseSafe source
`61cf1ffd85833f71bb35d3f869a6863a30f51d5e`; its runtime matches merged base
`c09b0d8796b11cefe9e3885ba10c7b0badda48f0` (the intervening changes are handbook
images). It completes 12 statements, then stops on `Canceled (57014)` at the
first SELECT after DELETE. Its private installation remains at
`/var/tmp/transit-server-proof-sbhs5fbv`. The paired driver stops on that failure.

A separately invoked candidate at
`da01bb340fb909220de0d3fa315dea898e37da9a` completes 52 statements, including
three complete cycles. In cycle four it acknowledges an UPDATE in 8,428 ms, then
stops on `SqlSessionExpired` at the following SELECT. Its private installation
remains at `/var/tmp/transit-server-proof-tmu_bdq7`. Neither failed statement is
resubmitted as new work. The longer matched matrix is not run after these failures.

Raw stdout, failure stderr, source/executable/driver hashes and the control's
host-pressure observations remain under `.cache/write-publication/`.
`matched-5cycles-1-control.jsonl` has SHA-256
`eb67c2e02bff06d4d15601a98151f94ecd87e70b25f0ee5be8b161bb278e3042`;
`candidate-iteration.jsonl` has
`d4401d6acd085fc0a5aadd29ffccef010ee6903989733aff4668ed4e54496fb3`.
These are incomplete, sequential samples with different failure points, not a
completed matched comparison. Host contention is observed, not established as
the cause of either failure. No percentile, speedup, regression attribution or
milestone completion is inferred. These binaries predate the subsequent rebase
on Document storage source `a4e695de6`; they do not qualify that integrated runtime.


## Shared client resource baseline — 2026-10-29

The query/value ownership extraction preserves the installed SQL workload but
does not reduce its process or console-thread count. The
[retained comparison](../../../tests/evidence/client-foundation-2026-10-29/README.md)
records matching driver/helper hashes, exact executable/source identities and
all observations for future shared-context work. Both arms pass 47 statements,
including completion counts and independent typed readback.

Control is `4c536bc3fd3e80a5e5f473bbec70635b69aac5b9`; candidate is
`96786c46df12903a54a936828f43e492052e0fc8`. Both use pinned Zig
`0.17.0-dev.2267+48abf1a34`, ReleaseSafe and the same current definition. The
command is `just test::console-latency --statements --repeat 5 --resources`.
These revisions use the historical remote SQL gateway placement and remain
reachable through the evidence branch linked in the retained comparison. The
implementation rebase includes later node co-hosting; these measurements do not
qualify that placement or the rebased runtime.
Each owned build completes before measurement. The shared Linux/NVMe host has
48 logical CPUs, unrelated active builds/services and no affinity/frequency
control. Load averages at the start are 3.84/4.78/4.55 and 8.98/10.92/8.18.

| Observation | Control | Candidate |
| --- | ---: | ---: |
| Owned processes, including supervisor and console | 8 | 8 |
| Total sampled threads | 217 | 218 |
| Console threads | 9 | 9 |
| Console sampled RSS range, MiB | 14.88–20.16 | 14.88–19.98 |
| Total sampled PSS range, MiB | 716.72–780.43 | 723.05–790.98 |
| First console call including connection setup, ms | 285.50 | 304.27 |
| Warm SELECT median, ms (6 samples) | 97 | 104 |
| INSERT median, ms (5 samples) | 295 | 306 |
| Changed UPDATE median, ms (5 samples) | 375 | 378 |
| DELETE median, ms (5 samples) | 350 | 359 |

Statement medians use the console timer; the first-call observation uses external
elapsed time and excludes `Popen`. One installation child has an additional
thread in the candidate snapshots. This extraction adds no shared context or
new I/O pool, and the measurements do not identify a cause for that observation.
Timings are generally higher in the candidate arm under higher background load;
these small, sequential samples establish neither an isolated regression nor a
speedup. No p95/p99 estimate or new performance budget is derived from them.

The eight sampler/reporting controls pass, including independent byte/codec
expectations, malformed/missing procfs fields, PID reuse, changing trees and
process-count overflow. Resource reads happen outside timed calls but add
inter-statement work. They are non-atomic snapshots, not heap allocation counts,
allocator reserve accounting or whole-statement peaks. The console/service
profile does not qualify foreign-language native/port startup, cancellation,
joined disposal or future context fairness. Those measurements require their
own implemented owners and workloads.

## Persistent console statement latency — 2026-10-28

### Event-driven SQL recovery — 2026-10-29

The recovery change removes observed idle SQL polling, but it does **not** meet
[issue #211's](https://github.com/spoke-sh/transit/issues/211) 10–100× interactive
target. Foreground pending-accounting settlement adds latency to small INSERT,
unchanged UPDATE and DELETE in both measured rounds. Subsequent fresh reads and
changed UPDATE improve; warm SELECT is approximately unchanged. The
[retained comparison](../../../tests/evidence/sql-recovery-2026-10-29/README.md)
preserves both rounds, executable/driver hashes, raw samples and separate
instrumented evidence. [SQL qualification](sql.md#event-driven-sql-recovery--2026-10-29)
owns the correctness and recovery results.

Frozen control is `3f14da60e4ec3dd3657a430f79bfc665a3bf7f6c`; candidate is
`bfe91aa56aaa4acb1960e84eace4958f29a90703`. Each pair runs control then candidate
through the default installed persistent console, with no residency, interval or
deadline overrides. Both pairs pass all 47 statements per arm, including exact
completion/counts and independent typed readback. All five binaries in each arm
belong to its declared revision and use pinned Zig `0.17.0-dev.2267+48abf1a34`,
ReleaseSafe and the same current definition. The shared Linux x86_64 host exposes
48 CPUs on a Threadripper 3960X, with the fixture on NVMe-backed ext4. No competing
owned build or runtime proof runs during measurement; unrelated host services
remain active. CPU affinity/frequency are uncontrolled and CPU quota is not
established by the recorded root-cgroup observation.

External console elapsed-time medians, milliseconds; each mutation/fresh-read
case has five samples per arm and warm SELECT has six:

| Statement | Round 1 control | Round 1 candidate | Round 2 control | Round 2 candidate |
| --- | ---: | ---: | ---: | ---: |
| Warm SELECT | 100.0 | 102.4 | 95.9 | 95.4 |
| INSERT | 261.9 | 297.2 | 257.2 | 292.7 |
| SELECT after INSERT | 353.1 | 296.5 | 355.8 | 291.4 |
| Changed UPDATE | 416.9 | 387.8 | 421.0 | 372.9 |
| Unchanged UPDATE | 261.3 | 306.5 | 267.7 | 304.5 |
| SELECT after UPDATE | 504.2 | 402.9 | 502.5 | 392.1 |
| DELETE | 295.5 | 342.8 | 316.9 | 351.0 |
| SELECT after DELETE | 568.5 | 426.1 | 539.5 | 419.3 |

Round 1 uses measurement source `c394c4f18`; round 2 uses `113e601a2`, which
adds only a separate three-second idle observation after verified statements and
console closure. The statement workload/timing remains unchanged. Cold SELECT
is a single observation per arm: 669.9 → 802.5 ms in round 1 and 274.7 → 274.4 ms
in round 2. Zero-match observations are also single samples and remain in the
raw records. Neither round supplies tail percentiles or an isolated-host ratio.

The initial three-second idle window follows readiness and includes startup
discovery: node CPU rises 0.44 → 0.78 seconds in round 1 and 0.42 → 0.80 seconds
in round 2. The new post-statement window instead observes **0.41 → 0.05 CPU
seconds**. Separate instrumented one-repeat runs pass all 15 statements per arm;
their post-statement windows count **208 → 0 SQL upstream requests**. Startup
windows count 206 → 418 requests, consistent with the candidate completing its
bounded pin-slot discovery promptly. Readiness alone does not certify a drained
recovery backlog, and whole-node CPU includes work outside SQL.

The instrumented candidate INSERT uses 18 upstream requests, including one
pending-accounting update taking 41.9 ms and one `commit_saved` taking 101.3 ms.
These are diagnostic request observations, not an additive timing model or
uninstrumented latency. The additional foreground update explains a concrete
cost to investigate alongside the paired regressions. No durability barrier was
removed and no earlier acknowledgement was substituted for verified completion.
Co-hosted execution, the combined token/commit envelope and fresh-cut work remain
open; the 190/19 ms INSERT and 10–20 ms warm-read objectives remain unmet here.

### Shared content-directory barrier — 2026-10-29

The question is whether removing one redundant object-publication directory
sync improves the human console without changing durable completion. Runtime
control is `2dbed4e432e866aab0dccf35b7d0dc8e0cd8d565`; candidate is
`b7d2980048305c66449b340861b114bb2a0e1024`. Driver/CI source
`5595d15cce200e90949439b8436a8eac85f58e58` adds only diagnostic inventory and
test-registration updates to the candidate. The
[storage account](storage.md#shared-object-content-directory-barrier--2026-10-29)
owns barrier counts and fault evidence.

Both arms run the same persistent `.timer on` workload with five mutation
samples, six warm reads, exact values/counts and independent typed JSON readback.
Each of the four runs below passes all 47 statements. Binaries use pinned Zig
`0.17.0-dev.2267+48abf1a34`, ReleaseSafe, Linux x86_64 and local disk on a shared
host. There are no tail-percentile or isolated-host claims.

The default installed-server comparison runs **candidate then control**, with
no resident-page or worker-interval overrides, no instrumentation, the same
driver and the same three helper binaries. Both bootstrap successfully. The
earlier bootstrap failures are not reproduced here; because the control also
passes, this does not establish a bootstrap fix or explain those failures.
Empirical console p50, milliseconds:

| Statement | Control | Candidate |
| --- | ---: | ---: |
| Warm SELECT | 104 | 99 |
| INSERT | 279 | 260 |
| SELECT after INSERT | 383 | 382 |
| Changed UPDATE | 432 | 450 |
| Unchanged UPDATE | 291 | 286 |
| SELECT after UPDATE | 529 | 523 |
| DELETE | 332 | 341 |
| SELECT after DELETE | 591 | 611 |

INSERT's observed median is about 7% lower; the other cases are mixed and the
fresh-read cost remains. This is a modest local observation, not a 10×/100×
result. Load averages at startup are 8.59 for the candidate and 5.29 for control.
Both use the same Board executable (built at `5595d15cc`, UI disabled), query
host and SQL gateway. Only the node and combined CLI differ. Node hashes are
`c8f20bd79915b3e27ea7b26225b84b11da7259a147ab2d9f538b5f4221009f04`
and `7ecc0375798ca27e605130cda3b5721ad6a266faf5a9f613b14773d4ad980cad`;
CLI hashes are
`f31bbf87eaf553cf829001397e6c331bb590b039333195489cc5d4de8e599c5e`
and `dce09a62352744af028e87f463bc0797ed800ad33c9a2f421b495d8349e3e663`
(control then candidate).

Raw default-driver stdout/stderr is retained under `.cache/io-publication/`:
`default-control.log` has SHA-256
`d0f3248f6c2b36361fe9fb2451bc837bd852fb89bcc94e40993903310a42e8f8`;
`default-console.log` has SHA-256
`84e367c19e4d4e03a070d645c98d50ec8bfe4661b62f0833276cc6f94d3cb48a`.
They contain executable/driver hashes, declared binary revision, actual driver
source and diff hash, configuration, raw timers and complete result checks.
The [installed driver](../../../tests/performance/console/console_latency.py)
runs with frozen CLI/node/query-host paths, `--statements --repeat 5` and the
appropriate `--binary-revision`; `TEST_TRANSIT_BOARD_BINARY` and
`TEST_TRANSIT_SQL_GATEWAY_BINARY` select the same frozen helper paths in both
arms. This is equivalent to the default `test::console-latency` workload,
without rebuilding or replacing the frozen executables.

A separate TLS component comparison runs **control then candidate** with the
fixture's eight resident pages and 30-second request budget. `nix develop -c
just test::console-latency-tls 5` reports INSERT p50 **1,668 → 1,519 ms**, warm
SELECT **78 → 77 ms**, changed UPDATE **3,062 → 2,656 ms**, unchanged UPDATE
**1,439 → 1,316 ms** and DELETE **1,939 → 1,798 ms**. Those levels differ
substantially from the installed fixture and must not be mixed into its speedup
ratio. Only node/CLI hashes differ here too; the other five executable hashes
and statement driver hash match. The control's runtime was unmodified while
model/documentation/test edits made its workspace dirty; candidate provenance
records clean `5595d15cc` with the frozen candidate runtime binaries above.
Candidate raw output is `candidate-console.log`, SHA-256
`aab94e2185c372cafb244acd2ed83f77ada97efdff56af06dd2f5eb7f32b39f3`.
`baseline.json` is an explicitly extracted control stdout summary and binary
identity record, not the complete raw control log; it has SHA-256
`0c17d114ad12c57c0ec1db56dd758ee3d9ee7560487edbb7f842f34251990dd3`.

The measurements establish neither gateway co-hosting nor zero idle traffic.
The unchanged [native recovery schedule](../../../tests/interfaces/sql/sql_gateway_native.py)
also passes with the candidate node and matching frozen helpers: the original
67-row atomic INSERT completes within the existing 10-second node request and
300-second helper budgets. The complete schedule takes **29.64 seconds** and
records **1,329** Table requests, two lost-commit-reply crashes, two fenced
replacements, one saved-receipt recovery, exact counts/history, 17 framing
refusals, 15 exact repeats, two advanced recoveries, three revoked disclosures,
one exact capacity retry and cancelled/joined cleanup. Station sends and turns
are zero. Raw `.cache/io-publication/native-recovery.log` has SHA-256
`8a48c164ebae6197549c8265824d2c77fc781bf2681c14a473140f1096eea979`.
This is a fresh passing execution, not proof that the barrier change explains
the earlier timeout or meets the proposed two-second recovery target. No fixture
size, residency or deadline was changed.

The [gateway implementation plan](../../roadmap/08-gateway-architecture-and-protocol-ingress.md)
and [#211](https://github.com/spoke-sh/transit/issues/211) retain event-driven
recovery, coarse statement execution, physical/WAL composition and matching
installed-caller qualification as separate tasks.

### Merged runtime recovery checks — 2026-10-29

The follow-up to [PR #222](https://github.com/spoke-sh/transit/pull/222)
corrects the lost-reply schedule and records unresolved publication latency.
Source `22316f4738bc` runs on main `3cb07950e`, including PR #225's valid
maximum-path metadata fixture. Linux x86_64, pinned Zig
`0.17.0-dev.2267+48abf1a34`, ReleaseSafe binaries and local disk remain the
execution profile. The host is shared; no isolated-load or speedup claim follows.

The [SQL service recovery method](../../../packages/zig/transit-sql-service/README.md)
now withholds a confirmed committed reply until the client's existing deadline
expires. A gate prevents subsequent recovery requests from reaching authority
until the helper and node are killed and all old proxy connections are joined.
Restart must recover the same saved binding/result, rows and counts. This avoids
treating a helper's exit status as evidence that a particular reply fault fired.
Normal foreground/background traffic remains concurrent. Failed installations
are retained privately outside the temporary Nix shell.

The first revised native schedule reached both DDL and INSERT crash/recovery
checks but serialized ordinary traffic as well, then timed out in the later
capacity-retry case. Restricting the gate to the crash schedules removed that
fixture interference. The next run at `7767d856a` passed those earlier assertions
and capacity retry, then failed on the 67-row INSERT: repeated `commit_saved`
attempts reached the unchanged ten-second node deadline during
`data.object_put`. The complete schedule did not pass, and those timeouts do not
establish rejection or a terminal outcome for the original operation. Its private installation
is `/var/tmp/transit-sql-database-xuk7djsw`; the raw log
`.cache/sql-qualification/gateway-final.log` has SHA-256
`d571deadda1beed278e88fb47327c27cceab559c8ca84820487570527210177d`.

The default installed console attempt used frozen binaries from `7767d856a`,
the unchanged statement driver at `92c91cec1`, `--statements --repeat 5`, no
proxy and no cache/deadline overrides. Installation failed before any timed SQL:
native `associate` requests repeatedly exceeded two seconds and the manager
exhausted its node restart budget. There is no latency distribution from this
attempt. The original installation remains private at
`/var/tmp/transit-server-proof-xq2x465q`. Source/tool/binary identity is in
`.cache/sql-qualification/console-unproxied.jsonl` (SHA-256
`8dfe09e58306df5bd57dd86d4768b41482cf1c6fe86dd40f767c8c0deaf03ccf`);
the failure log is `console-unproxied.stderr` (SHA-256
`339c2d568a7f37fcab49b551b36ba2ef812ea5c3c7148c4885e573d32cf58bfb`).

At `22316f4738bc`, `zig build test-local-owner-recovery -Doptimize=ReleaseSafe`
passes unchanged, including the original receipts, bounded owner reopen,
atomic input/KV/block/output/effect publication, retained blocks and process
restart. This does not establish the cause of the earlier association timeout
or qualify installed bootstrap. The log
`.cache/sql-qualification/local-owner.log` has SHA-256
`889706ba0ae61943f5121e898ad6c2a9f42800c1d7391733f9d3305b7d9ca241`.
All 47 clean fast checks also pass at that source; they do not establish native
runtime or latency qualification.

The separate unproxied TLS console control completes all 47 statements with
verified values, counts and final typed readback. Runtime binaries were built
at `22316f4738bc`; the driver records `065ba33ba`, whose additional change is
the preceding evidence account. The existing component fixture uses eight
native resident pages and a 30-second native request budget. It is not the
default installed-server profile. Six warm reads and five samples of each
mutation/refreshed-read case yield these empirical p50s; the small samples do
not establish p95/p99 or a speedup against another build.

| Actual console timer | Unproxied TLS p50 |
| --- | ---: |
| Warm SELECT | 81 ms |
| INSERT | 1,676 ms |
| SELECT after INSERT | 1,882 ms |
| Changed UPDATE | 3,165 ms |
| Unchanged UPDATE | 1,494 ms |
| SELECT after UPDATE | 2,899 ms |
| DELETE | 2,026 ms |
| SELECT after DELETE | 2,885 ms |

The five INSERTs report zero milliseconds for wait and rendering, with their
entire measured duration in submit. Submit includes server preparation and
execution; it is not an exclusive storage timer. The unproxied log
`.cache/sql-qualification/console-tls.log` has SHA-256
`3e3f22ad473f5e9a7925497740cfef4e0030590aca1e77d19361d7580bba3eba`.

Driver `b83d4bc6f` adds `just test::console-latency-tls 5 --instrument` through
the existing bounded native probe. The executed diagnostic run supplies the
same seven frozen executable hashes as the unproxied run to the shared SQL-wire
driver through `tests/runner/launch.py`, with `console-statements 5 --instrument`.
All 47 statements and their traces complete, with no omitted trace events,
Station sends/turns or new pins during warm-read windows. The first INSERT takes
1,573 ms and observes 58 upstream POSTs. Its intent staging takes 105 ms, token
binding 551 ms and direct commit 833 ms. The corresponding provider elapsed
counters are 99, 543 and 814 ms. Background pending-list/inspection requests
overlap these operations; neither their durations nor nested provider/owner
counters are additive exclusive phases.

That commit's measured owner counters report 69 allocation attempts, 39 growing
resizes and a 5,030,723-byte peak. These scoped counters do not support a zero
allocation claim or measure process-wide memory. The diagnostic log
`.cache/sql-qualification/console-tls-instrumented.log` has SHA-256
`b8381980bac2f38c5731252fb3cde689b5bca61ecb0df5509ff839ca2778029b`.
Durable publication, token/accounting coordination and refreshed read cuts
remain optimization work; the 10–100× targets are not achieved by these runs.

Clean-source qualification at `75e8ec6056fc` passes all 47 fast checks, the
documentation type checks, nine documentation tests and the complete site
build. The clean interfaces lane passes TLS in 21.40 seconds and shared-client
allocation checks in 183.85 seconds, including the deliberate allocation-failure
control. Native SQL recovery then fails after 626.06 seconds including its build:
the 67-row INSERT repeatedly reaches the ten-second node deadline and the
helper exceeds its unchanged 300-second budget. Later interface tasks do not
run. The private fixture is `/var/tmp/transit-sql-database-o9dto4yj`; the clean
source and runner records remain at `/var/tmp/transit-ci-hohkp2sd`. The log
`.cache/sql-qualification/clean-interfaces.log` has SHA-256
`a2b7658fec1f82dd7ae6d5be63f9e50e2a26c37e2f5b4dcafd5633932eb65464`.

A final standalone default-installation attempt after these checks uses the
same frozen binaries and unchanged settings. It also fails during native
association bootstrap, exhausts the restart budget and produces no timed SQL
samples. Its driver source is `75e8ec6056fc`, initial one-minute load is 5.92,
and private installation is `/var/tmp/transit-server-proof-a9qerxx1`. These
observations do not establish the cause of the storage delays. Raw identity is
in `.cache/sql-qualification/console-unproxied-repeat.jsonl` (SHA-256
`db60cd022090a5479b165dee796c92b42f2e1fa609d0dd15ff0a8fa5c719f247`),
with failure evidence in `console-unproxied-repeat.stderr` (SHA-256
`989567b3d3c790f3cad212f199d48077e3a4cd1dd57e842a555aba959a85d014`).

### Resident owners, foreground completion and snapshot acquisition

This follow-up to [#211](https://github.com/spoke-sh/transit/issues/211) measures
bounded resident catalog/Table owners, exact proof/principal reuse and
acknowledged immutable-object reuse, then foreground completion of the original
accepted INSERT/UPDATE/DELETE. It preserves separate Catalog acceptance and
Table completion. The [storage account](../../handbook/internals/storage-runtime.md)
and [SQL runtime](../../../packages/zig/transit-sql/docs/runtime.md) own the
mechanisms and their authority, lifetime and recovery assumptions.

Four successful unproxied installed workloads use the real persistent console
with `.timer on`, ReleaseSafe, Zig `0.17.0-dev.2267+48abf1a34`, file-backed local
storage, eight resident native pages and the unchanged two-second native attempt
budget. The shared Linux x86_64 host reports 48 logical CPUs; starting load
averages range from 3.0 to 9.7. Each run starts with an empty Table and verifies
exact rows, schema, authoritative matched/changed counts, completion and typed
readback after the mutation families. TRUNCATE is unsupported and unmeasured.

The frozen control runtime is `67c44d32a0b7949362cfc369d504da9e74fc42ee`, with
console `2650bccce`; its product sources equal the merged PR #214 baseline.
The candidate gateway is `06246f539d3308a89d696e00f03f6c6515168464`; its node was
built at `d20f32bdd` with identical affected node sources. Other executables,
including the console, remain byte-identical. The later main integration
`6d62b8e73` changes release/model work, not these runtime owners; clean CI rebuilds
the integrated tree separately. Frozen identities are retained in
`.cache/sql-performance/pin-repair/identity.json` (SHA-256
`f75028340ac4bb0bee82b226213311135d6aa83ad3e5c700887fd7e2828db17d`).
The measurement driver has SHA-256
`b010c73b099d7bae706ac292aa7dbda4909f0027f60fc686e2f498c37ad5b3be`,
and its statement helper has SHA-256
`d274f444775c8d926ac037ce88a63469a7ea1eaa6a99bb88aaad200b80c624c1`.

Reproduction uses the [console method](../../../tests/performance/README.md):
`just test::console-latency --statements --repeat 5`, with each frozen executable
set selected through the driver's explicit paths and `--binary-revision`.
Diagnostics use a separate `--instrument` run. Control A precedes the failed
experiments and repair below; repaired A, control B and repaired B then run
sequentially. These are small samples on a shared host, not an isolated causal
experiment or tail-latency qualification. The table uses ordinary medians of
the raw timers (averaging the middle pair for six warm SELECTs).

| Console timer median | Control A | Repaired A | Control B | Repaired B |
| --- | ---: | ---: | ---: | ---: |
| Warm SELECT, six samples | 250.5 ms | 90.5 ms | 216.5 ms | 92.5 ms |
| INSERT, five samples | 501 ms | 362 ms | 2,055 ms | 338 ms |
| SELECT after INSERT, five samples | 631 ms | 478 ms | 2,217 ms | 478 ms |
| Changed UPDATE, five samples | 802 ms | 648 ms | 3,555 ms | 568 ms |
| Unchanged UPDATE, five samples | 606 ms | 357 ms | 1,949 ms | 334 ms |
| DELETE, five samples | 1,178 ms | 438 ms | 2,460 ms | 1,325 ms |
| SELECT after DELETE, five samples | 710 ms | 754 ms | 3,587 ms | 2,983 ms |

Warm SELECT improves by an observed 2.3–2.8×. Candidate DML polling wait is
0–1 ms, but durable work remains in submission. The identical controls' INSERT
medians differ fourfold. Repaired B DELETE samples are 381, 375, 2,186, 2,126
and 1,325 ms; its following SELECTs reach 5,144 ms. Repaired A post-DELETE reads
regress against control A. These data do not establish a reliable write speedup
factor, nor achieve the 190 ms/19 ms INSERT targets or 10–20 ms warm SELECT target.

All raw reports below are retained under ignored `.cache/sql-performance/` with
source/binary hashes, host load, outputs and individual samples. `comparison.json`
derives the table without discarding slower or failed experiments.

| Artifact | SHA-256 |
| --- | --- |
| `unproxied-control-a.jsonl` | `d541e412872f38bc9d0025e7423f3533f1f3ca9b9c989dfb9e6cebecd7381979` |
| `unproxied-repaired-a.jsonl` | `99f6be04c3cee3554b53bdf1773b58e417d9dde56303248b136dafefd0073282` |
| `unproxied-control-b.jsonl` | `c0c44116ecf89a725c82639f486f99cee14d7ef562b4283917d31c7d2ebff715` |
| `unproxied-repaired-b.jsonl` | `77bddc664e7efa797d06b5e691c0131178f707c45b5b26944b31edaa23236d00` |
| `unproxied-candidate-a.jsonl` — before pin repair | `e268eed148ea29125bc49b096881c74f01663519db48f43ea70bcb13ed34a8a9` |
| `diagnostic-candidate-a.jsonl` — before pin repair | `cdbf003b7fee872e9d255d01adb70e201f25cd95e683476657a2bf9b104e122c` |
| `diagnostic-final.jsonl` — bootstrap failure | `519cc344f6fb7cf38967d30c913a4c6c8135a7fe829a7911c84b3604b43fa6a5` |
| `diagnostic-final.stderr` | `6cc70c9001c2aeaf6888ac9b48e010605ea0da8b5356af695c8e17fff2c9ea03` |

The pre-repair unproxied candidate fails a read after its fifth INSERT. A separate
diagnostic run identifies `table:pin` returning `Conflict` with underlying
`TableDataChanged` after the third UPDATE. The new bounded failure trace preserves
completed native work even when the console statement fails. One preceding
INSERT window includes 36 native attempts: token binding takes 51.88 ms,
`commit_saved` 109.10 ms and staging 23 ms, with provider work of 45.17, 90.39
and 16.45 ms respectively. Background and overlapping work are included; these
are not additive exclusive wall-time stages. The evidence points toward remaining
Catalog and durable publication cost, without proving a hardware sync floor.

The snapshot repair permits at most four pre-result acquisitions. A conflict
alone is insufficient: current inspection must prove the original pin absent at
a strictly later frontier in the same partition, ruling out both earlier success
and delayed acceptance. Closure is recorded before another identity is prepared;
the exact object/definition is revalidated. Accepted or uncertain pins retain
their identity, and an opened SELECT never restarts or changes its cut.

The deterministic session schedule injects an actual concurrent INSERT between
lookup and pinning, verifies absence before reacquisition, and independently
checks the returned rows. Its second schedule replaces a successful pin reply
with Conflict and requires all later attempts to preserve the original owner and
frontier. The old gateway fails the first schedule (`pin-negative-control.log`,
SHA-256 `576e07609d605a094d678c746e2efae918910c41a12a072c99c4f929e3216761`).
The repaired gateway passes the full `sessions-basic` profile, including lost
commit reply, immediate terminal counts, no-op/empty outcomes, retry of an old
DELETE after reinsertion, revocation and restart (`pin-repair-sessions.log`,
SHA-256 `30ea39a8fa9dc4096fa22506c65582873a9713d9292789933a27eec6d2eb07f0`).
That component fixture uses a 30-second native budget, distinct from the installed
measurements. Driver provenance reports `00938220c` plus the patch later committed
as `06246f539`; the frozen product identities above identify the actual binaries.

The later instrumented installed attempt fails during bootstrap: native
authorization exceeds the unchanged two-second deadline and startup exhausts its
restart budget. It produces no SQL samples; its installation remains at
`/var/tmp/transit-server-proof-0xbmo9oy`. Successful unproxied runs do not erase
this failure or establish its cause. Earlier exploratory resident/combined-owner
bootstrap failures are retained at `/var/tmp/transit-server-proof-6cxqgw8m` and
`/var/tmp/transit-server-proof-nodlxutr`; the identical combined binary later
passes an instrumented three-repetition run. Installed startup and broader
latency qualification remain open in #211.

Focused owner checks pass: all 129 core package tests; the two-test local catalog
policy schedule (including cold/warm reuse, external pin/release suffixes,
retained reads, revocation, control capacity and zero budget after teardown);
and three selected backend/proof-cache tests covering first-publication faults,
same-epoch reuse, reopen/new epochs and exact proof keys. Their logs are
`principal-tests.log` (SHA-256
`d6770e80319c31a43897098b6fb57465a19646b099ba1566f9b32dda6f9ca147`),
`candidate-build-policy.log` (SHA-256
`971fa108680ed1f4fd73b9e6490efa76fb969c3c0dcc7f832ae498fa15ea8146`),
and `candidate-storage-tests.log` (SHA-256
`691c2e08b2815179e4dfd51d02b53374e1ddc635b27f17e18d5ae26052cc8342`).
These are focused checks of the respective implementation commits, not a full
installed or repository qualification.

The final focused `sessions-basic` rerun passes at clean driver source
`9ac5ad55d`, with the frozen candidate binaries above. It includes `f01dafdcf`'s
oracle clarification: cleanup may repeat the original pin request, but every
attempt must retain the exact owner and expected frontier. The log is
`final-sessions-basic.log` (SHA-256
`e767ec975bd1abd16a2cd46dd6c1d93b4e4b75fda3d86ab891784b42ac614055`).

Clean `interfaces` at `6d62b8e73` passes SQL TLS (21.68 s), result allocation
checks (180.55 s), gateway recovery (268.59 s) and PostgreSQL/MySQL gateway
checks (887.27 s). The result-allocation negative control detects allocation;
Unix/HTTP/HTTPS warm paths have zero measured backing-memory events. The wire
checks include lost/detached writes, cancellation, revocation, credential and
certificate rotation, capacity, retained data and a 40 KiB row. The following
session task times out after 1,800 s while its helper builds the Document source
fixture, before session assertions. Its node continues accepting setup work,
but no completion is inferred. The lane fails after 3,243.70 s; later interface
tasks are not reached. The clean checkout is `/var/tmp/transit-ci-zyqvd4b4`;
`clean-interfaces.log` has SHA-256
`4792b4d8e195a2287e57d7e25577892d9926db0e3fd2bbea4a60848dc6c0f538`.
The focused session pass does not replace this failed lane.

Clean `growth` actually checks out `9ac5ad55d`, as recorded in
`/var/tmp/transit-ci-w3dfas67/preparation.json` (the outer wrapper captured
`f01dafdcf` just before the documentation commit and checkout). Thirteen tasks
pass, including file-query bounds, native/Station recovery, local-owner recovery,
payload service, the full local catalog check (1,248.09 s) and direct Table
service (328.63 s). The catalog check observes eight cold versus zero warm WAL
frames, maintenance of four Tables, retained graph collection and automatic
collection/revocation after restart. The direct service covers 2,125 typed calls,
CRUD/DDL, predicate UPDATE/DELETE, original receipts, pin-journal cleanup,
retained pins across rewrite/drop/recreation, three restarts, current denial and
reserved-control rejection.

The following maintenance task fails during its 256-row fixture preparation with
`AuthorityTimeout` under the caller's unchanged 30-second deadline. Its proxy
then encounters a daemon-thread stderr lock error during interpreter shutdown;
the process abort is not a successful proof. The task fails after 56.06 s and the
lane after 2,479.44 s. The fixture remains at
`/var/tmp/transit-table-maintenance-oz7de1uc`; `clean-growth.log` has SHA-256
`58e7cbf4ee4b4ff08ec960ffaf388811e83c97509146fe7149cb66ea6584eb98`.
Later growth tasks are not reached. This failure is neither attributed solely
to shared-host load nor replaced by the earlier component maintenance pass.

Clean `core` at `342c75151` passes the full foundation check (including native
components and console lifecycle), properties/simulation, package builds (39/39),
Zig SDK, packaged runtime boundary, SQL wire contracts and C ABI. It then fails
the Station invalid-input check: after a briefly quiet mailbox, the next worker
turn succeeds where the test expected failure. The assertion does not establish
which accepted input that turn consumed. The lane fails after 3,743.14 s;
later tasks are not reached. The checkout is `/var/tmp/transit-ci-gpydibfg`;
`clean-core.log` has SHA-256
`a62521dc1ad05d6d05417435923fb95da1096e45e6e2db561772df47bee210c6`.

A focused rerun with an exact-input oracle stops earlier, during captured-query
progress, with `ConnectionRefusedError`. Node logs show `page.stage` cancellation,
`WalRecoveryRequired` and owner reopen immediately beforehand. This run does not
validate the oracle repair or establish the connection failure's root cause.
`station-exact-input.log` has SHA-256
`b82d4798a7549d391ff6615bdb8de3c790f87f4be4f7ccbefdfc3d5cac3b60cc`. The deadlines are unchanged.

Integration of main `78ac1df3c` includes storage observations/settings, smaller
Table staging buffers and transaction workspaces, including a current-definition
cutover. The frozen console measurements and preceding passes above describe
their recorded revisions; they do not qualify this newer integrated runtime.

Clean fast checks at `9ac5ad55d` pass all 45 checks, including 7,569 local links
across 664 files; the isolated checkout is `/var/tmp/transit-ci-0qm1r7fa`.
The pinned documentation site check also passes types, tests and the production
build. Their logs are `final-fast-check.log` (SHA-256
`019cbf8e92b5afbc285aeeff9e4abd7247ae66edf24b0174b36285151708fb1a`)
and `final-docs-check.log` (SHA-256
`154591794c1137024f158dbe680447805e34915b06b64a6ac514f9eeccb1d6a9`).

### Write-lifecycle completion experiment

The follow-up to [issue #211](https://github.com/spoke-sh/transit/issues/211)
extends the persistent console workload to changed, unchanged and zero-match
UPDATE, DELETE, and typed readback after each mutation family. Exact rows,
schema, matched/changed counts and verified completion remain acceptance
conditions. TRUNCATE is modeled as a proposal and is not executed by this test.
`just test::console-latency-tls 5` runs the same workload in the existing
unproxied TLS component fixture, separate from the default installation.

A foreground-completion experiment (`881e4d97c`) drives the accepted DML before
returning submission, rereads pending/cancellation state and skips redundant
pre-commit inspection. The comparison uses frozen ReleaseSafe binaries from
`7cd91723efc3f7182ba757c202a8818633642b13` (whose tree equals merged PR #210),
and the experiment binaries identified in the raw report. The measurement
driver at `d0b552443616e6b7667b73406d266f86648b6784` has SHA-256
`a770734b0f28375c768bec6e9259374c1a67f3b548b2667dc9d20874aa34d078`.
Both complete workloads pass their independent oracles on the same shared
Linux host, with file-backed local storage and a 30-second native request
budget. These sequential five-write samples do not establish isolated causal
effects, tail latency or a service guarantee.

| Console timer median | Merged-build control | Foreground experiment |
| --- | ---: | ---: |
| Warm SELECT, six samples | 196 ms | 197 ms |
| INSERT, five samples | 1,949 ms | 3,150 ms |
| SELECT after INSERT, five samples | 2,131 ms | 1,905 ms |
| Changed UPDATE, five samples | 3,606 ms | 4,489 ms |
| Unchanged UPDATE, five samples | 1,852 ms | 3,172 ms |
| DELETE, five samples | 2,406 ms | 3,710 ms |

Foreground submission removes the reported wait phase but does not remove
durable publication work. It regresses INSERT in this comparison; commit
`9277de972` removes foreground execution and retains only the direct
`commit_saved` recovery transition, which resolves the original receipt before
execution without another inspection request. No 10× or 100× improvement is
claimed from this experiment. Consolidating Catalog acceptance, data commit and
pending settlement, and deferring immutable publication remain separate work.

Raw reports under `.cache/write-lifecycle/` are
`control-final-statements.jsonl` (SHA-256
`33aa173662e2ad5b062a4dc7b4763bfdb675c664863bc4a447172fe36070b76f`)
and `candidate-statements.jsonl` (SHA-256
`e748570434d18cc53f535181d8c36b8895b2ccadd156f663fa2536308579e7a4`).
Each includes executable hashes, source/driver attribution, host load, individual
timers and exact outputs. The earlier `control-statements.jsonl` uses a prior
driver without typed readback between mutation families and is not the matched
control above.

The default installed-server attempt still fails before SQL readiness: native
`associate` requests exceed the unchanged two-second attempt budget, then
startup exhausts its restart budget. `installed-statements.jsonl` (SHA-256
`8cc93afb03a7b5322cc86eac1da897860ec158330112fecbcebeae253cb731ab`)
contains provenance but no completed statement timings; the private failed
installation is `/var/tmp/transit-server-proof-xecspoo2`. The TLS component
comparison does not qualify that installation path.

The first basic-session attempt passes the injected lost `commit_saved` reply
and original terminal-count assertion, then fails during real console completion:
an idle `touch` receives `SqlSessionBusy` after cancelled assistance and exits
the terminal. Its retained log is `sessions-basic.log` (SHA-256
`bff43e484a58ad6af71d5ec2fd88e73d39463f17c2a0d02d0d4b304d0719b0df`).
A deterministic editor peer reproduces the exit with the old binary; the repair
retries only `touch` on the next idle turn, preserving the session and leaving
expiry/access-denial handling intact. The negative-control log is
`keepalive-control.log` (SHA-256
`4894e4cb5f008956960895473f2d1db2612133eb00e8a717303cc47205026b56`).

The complete console-history/editor/outcome suite then passes with the repaired
pre-rebase binary, including two busy renewals, a successful renewal and a
subsequent access denial without session reopening or SQL submission. Its log
is `keepalive-final.log` (SHA-256
`2b7a6d3087d87b011dbd47bdc027dd964c653064e2a534397f07c0f41fbbb122`).
An earlier attempt exits 130 in the multiline Ctrl-C schedule before reaching
that case; `keepalive-final-signal-failure.log` retains the failure. No runtime
change occurs between these two attempts.

Clean interface qualification at `e983417a1` passes TLS and SQL allocation
checks, then stops at the SQL gateway recovery oracle's prohibition on any
repeated `commit_saved` RPC. The revised oracle distinguishes an explicit
`execute` from resolution through `commit_saved`: the latter must carry the
identical complete frozen reference and return the identical original durable
receipt, with exact rows and mutation counts checked independently. The failed
checkout and logs remain at `/var/tmp/transit-ci-d9x508hi`; this attempt is not
reported as a lane pass.

After rebasing onto `ee5c31c80`, clean interfaces at `093b33794` passes TLS and
allocation checks and the SQL gateway's lost-reply, fencing, exact-value/count,
retained-history and original-token capacity schedules. Its subsequent 67-row
INSERT exceeds the unchanged ten-second authority budget with `AuthorityTimeout`;
the enclosing gateway task and interface lane fail. The source, command and
failure records remain in `/var/tmp/transit-ci-22fw2j1a`, and the local log is
`rebased-interfaces.log` (SHA-256
`7f6c9b0b7f0a09baef4cc4ae696d6449d25ffca9e9f01465d58b7230232bdd44`).

The multiline Ctrl-C failure also recurs with the rebased console. Prompt
rendering can finish writing visible bytes while its joined output task is
still interruptible. `2650bccce` handles that interruption through the same
clear-draft transition as input; termination signals still exit. The complete
terminal suite passes with that binary, including 32 repeated clear-draft
checks and the busy-keepalive case. `redraw-final.log` retains the result and
`final-binaries.json` identifies the compiled console and matching runtime set.
The repeated schedule is not a deterministic injection of every rendering race.

### Rebased recovery-path comparison and installed-server limit

The final focused `sessions-basic` profile passes with runtime source
`67c44d32a0b7949362cfc369d504da9e74fc42ee` and console source `2650bccce`.
It covers the lost native commit reply and original identity/counts, typed
native/PostgreSQL/MySQL reads, outage and revocation schedules, real TLS console
completion and restart token resolution. The driver reports a dirty checkout
because qualification prose was being edited; the compiled product binaries
were unchanged. `rebased-sessions-basic.log` has SHA-256
`d1e207ac35dc156fafbca0186aa1b393919a7e12d5b9f6624f04e28d96de5cc1`.
This focused pass does not replace the failed clean interface lane above.

Three sequential unproxied TLS workloads compare the final recovery-only change
with the gateway built from `ee5c31c80`. All other executables are byte-identical;
`final-binaries.json` and `control-current/identity.json` retain their identities.
The candidate gateway has SHA-256
`f503b3f119a576e9bb4566f1d2f47f5b8c65c27d39cd68b44ca37a66384bf1d5`;
the control gateway has SHA-256
`18d1d56acaa7f74fb7795eb0b6f5154355059c03164bd2d1ba38b8ce05e56f76`.
The console and statement driver are identical across all three runs. Candidate
A uses driver source `e303e8f6`; candidate B uses `68fc4d681`, whose intervening
change only strengthens the model's atomic-visibility invariant. The fixture
uses file-backed storage, eight resident pages and a 30-second native budget.

| Console timer median | Candidate A | Current-main gateway control | Identical candidate B |
| --- | ---: | ---: | ---: |
| Warm SELECT, six samples | 222 ms | 212 ms | 229 ms |
| INSERT, five samples | 2,313 ms | 1,123 ms | 470 ms |
| SELECT after INSERT, five samples | 2,503 ms | 1,349 ms | 606 ms |
| Changed UPDATE, five samples | 3,651 ms | 2,138 ms | 750 ms |
| Unchanged UPDATE, five samples | 2,196 ms | 1,154 ms | 520 ms |
| DELETE, five samples | 2,544 ms | 1,599 ms | 718 ms |

All three workloads pass exact row/count/schema and typed-readback checks.
However, the identical candidate's INSERT medians differ by almost fivefold;
its second INSERT range is 444–2,204 ms. Other work is active on this shared
host. These runs establish neither causal benefit nor regression from removing
one inspection RPC, and the fastest run is not an achieved latency target.
Warm-read stability does not identify the source of durable-path variation.

The raw reports under `.cache/write-lifecycle/` retain per-statement phases,
outputs, binary hashes and host load:

| Report | SHA-256 |
| --- | --- |
| `final-statements.jsonl` | `3a051191611e4e89e3c113aca1cb644ce715873b6f294a5cb3cce8aef09db535` |
| `control-current-statements.jsonl` | `71f90285960ba296875a1521dfd6fab5a991937236095480389782ad6191356f` |
| `final-repeat-statements.jsonl` | `76fa5117d1bd3e701f26607ebbde9a80862b5ffbeff386592cd1cb6bb2bbacbe` |

The final default installed-server run at clean driver source `68fc4d681`
reaches readiness and completes three INSERTs (406, 452 and 475 ms), two
read-after-write checks and three warm SELECTs. The SELECT immediately after
the third INSERT fails with `Conflict (55000): SqlServiceError`; the workload
stops before UPDATE/DELETE and before typed readback. Its default two-second
native attempt budget and resident-page configuration are unchanged. This is a
**failed** workload, not a qualified 452 ms INSERT result. The logs do not identify
the underlying conflict, and no baseline equivalence or harmless retry is
assumed. The private installation remains at
`/var/tmp/transit-server-proof-lfepi0hk`. `final-installed-statements.jsonl` has
SHA-256 `221da1629f8296426baecd43e5c62a0c1321c4d9ce0bbf18e728230d435a9ec2`;
its `.stderr` has SHA-256
`141ce930e7ddb7aa908efaea60cb2ec32e860aa0a7ff33d824d3a26db39d77c9`.
The installed conflict, broader authority timeout and controlled latency
qualification remain open in [#211](https://github.com/spoke-sh/transit/issues/211).

### Original decoupling comparison

The [console workload](../../../tests/performance/console/statements.py) exercises
the actual persistent `transit console` with `.timer on`, the human table
renderer, five single-row INSERTs, exact contents after each write, warm reads
and a final typed JSON readback. It asserts verified completion and mutation
counts. Instrumented runs also reject Station sends/turns and new pins during
warm reads. The [method](../../../tests/performance/README.md) extends the database
decoupling latency investigation; it does not establish a latency guarantee.

The control is committed `27bb9cd7ba5deed5797703ee35624f641d81d6f5`. The initial
candidate is that source plus the frozen working patch
`fb796bc2efb95e1598071443f18b295f3ff6759e42ba78f6d3d9c6cf6b704d79`, retained as
`.cache/console-perf/candidate.patch`. The final candidate includes the denial
ordering repair below, with patch
`af6d399d87b71aaca5d5d5b98e141721211d1cb66dac7bb7faea5c7a7e04f7c4`
retained as `.cache/console-perf/verified.patch`. All use ReleaseSafe with Zig
`0.17.0-dev.2267+48abf1a34` on Linux x86_64. Executable hashes are in the reports;
the new workload helper is identified separately by SHA-256
`9a95dc1a8119d34b9eba86c24418a17401a9e10c4adfcf287a68022e1fdebc7b`.

Sequential unproxied TLS runs reuse the existing SQL wire fixture, its eight-page
native cache, file-backed local storage, request budgets and setup binaries.
Only the node, SQL gateway and console under comparison differ. The retained
experiment adapter `.cache/console-perf/wire_statements.py` calls the same workload
through that fixture; its SHA-256 is
`8c8e94d8c0519ce97080fbce1ec75e8293b2bb4db7f530f2b6766b09cd2314b1`.
This is a component-launched TLS comparison, separate from default
`transit server` installation. Other users' validation was active on the host;
these small samples cannot attribute every timing difference to the patch.

| Console timer observation | Control | Final candidate |
| --- | ---: | ---: |
| First empty SELECT, one sample | 2,581 ms | 1,717 ms |
| Warm SELECT, p50 of six | 386 ms | 188 ms |
| Single-row INSERT, p50 of five | 2,537 ms | 1,912 ms |
| SELECT immediately after INSERT, p50 of five | 2,661 ms | 2,126 ms |

All three complete workloads pass their independent values/counts/completion
oracles. The initial candidate has warm-read p50 203 ms and INSERT p50 1,965 ms,
with one post-write SELECT at 3,552 ms. Variation between candidate runs remains
unisolated. Final rendering takes 0–1 ms, INSERT submission 845–871 ms and
completion observation 1,027–1,076 ms. Server preparation and execution belong
to the client-observed submit phase, not the zero-valued client compile phase.
The final post-write SELECT range is 2,091–2,156 ms; warm-read gains do not eliminate
cold acquisition or replacement costs.

A separate initial-candidate proxy run passes the same assertions, observes zero
Station sends/turns, zero warm-read pin requests and one `commit_saved` per
INSERT. The first INSERT window contains 79 owner-work responses and 1,779 ms
of accumulated provider time. Its direct commit request takes 1,072 ms and
Catalog token binding 587 ms. Background recovery and overlapping requests are
included; these durations are not additive exclusive SQL stages. The evidence
locates substantial remaining cost in durable publication and Catalog control
work, rather than console rendering or SQL actor turns.

Raw reports under `.cache/console-perf/` are `wire-baseline.jsonl`
(`b5eed5de6db0e807bb3eed87831f4129d6747d4792b96326e87a5ea9f7a59b80`),
`wire-final.jsonl`
(`bb1a042c25758bdb7fb61660da23788dbd77b32e93a01c82acc2364d91a1727b`),
`wire-final-instrumented.jsonl`
(`707fa5bbdaed62d25226c7851e706237c69d95b2a0ca0835f3470c23aea045e9`),
and the final-build repeat `wire-verified.jsonl`
(`476a3e15e22fd7183f7e43d64bc7e53e9193693a76c9bbb009b826bdd78a3817`).

The registered default-installation reproduction is
`just test::console-latency --statements --repeat 5`; run `--instrument`
separately. Three initial-candidate attempts exhaust the existing native
bootstrap retry budget before SQL becomes ready. A diagnostic fixture captures
storage page staging consuming the two-second native attempt budget. The clean
control reaches a 707 ms cold SELECT and a 2,336 ms first INSERT, then fails a
later SELECT with `Conflict`; its prefix is not a completed benchmark. These
failures remain in `baseline.jsonl`, `final*.stderr` and their retained private
installations. No deadline is increased or failed SQL replayed to manufacture
a passing latency sample.

The basic session schedule exposes a denial-ordering race: role revocation
withdraws background recovery readiness, which can mask `AccessDenied` behind
`GatewayOwnerUnavailable`. The final repair checks credentials and namespace
authority first, retaining readiness and activation fencing before execution.
The test now waits for the public recovery endpoint to become unavailable before
fetching the protected batch. The complete `sessions-basic` schedule then passes:
data, empty terminal results, DESCRIBE, catalog, storage and EXPLAIN disclose no
rows after revocation; the original token survives service restart; three-second
authority outage recovery, independent SCRAM, concurrent sessions, wide values
and the real TLS console checks pass. The log is
`.cache/console-perf/sessions-basic-verified.log`, SHA-256
`ce8609fe2afc400f77d8a909e9e7bf996d4fcbad9875e1b0dd446423b1fd41bb`.

Package checks pass for memory, SQL, SQL client, SQL service and SQL gateway;
focused Catalog signing/client-token/quota and storage-object tests also pass.
Python console/probe oracles, test layout, Zig formatting, whitespace and
documentation links pass. Broader attempts remain incomplete: the full session
schedule times out while seeding Document source change 3/13; direct Table
recovery passes lost-pin, warm reuse, replacement cleanup and conditional-name
assertions, then its larger recovery function hits a stack probe (14.8 MiB frame,
8 MiB shell stack); the final native SQL schedule times out on `commit_saved`
under its unchanged ten-second node budget. Logs are `sessions.log`,
`direct-table.log` and `native-verified.log` under `.cache/console-perf/`.
These prefixes do not establish full-suite passes or power-loss qualification.

PR preparation rebases the candidate onto
`6c4c6843fc3a6d6e629a28366f549aacd7192bae`, which already contains the denial-ordering
repair and its deterministic session checks. The memory reconciliation preserves
that base's lazy slab initialization: the first erasure covers unknown initial
contents, and later erasures cover the tracked high-water range. Memory, SQL,
SQL-client, SQL-service and SQL-gateway package tests, focused Catalog signing and
storage-object tests, Python console/probe controls, layout and documentation
checks pass on the rebased implementation. The timing table remains evidence for
the original frozen patches; it is not a new measurement of the rebased source.

## Result reserves and codec costs — 2026-10-28

The [retained automatic comparison](../../../tests/evidence/result-reserves-2026-10-28/README.md)
asks whether fixed result workspaces eliminate backing growth while preserving
the encoded workload and staying within a frozen timing budget. Control
`a87d7ac1c` precedes the reserve implementation; candidate
`00dce3a06225bddc7529be046a3d27adb1221446` includes it. Both use the pinned Zig
compiler in ReleaseSafe. The method alternates five paired processes on CPU 47,
with one finite warmup and five measured repetitions inside each process. Each
sample handles 10,000 independently checked rows with seven scalar/NULL columns.
Medians are computed within each process, then across the five processes.

The frozen budget permits at most a 5% median-time regression in each case,
zero native backing allocation/growing-resize/remap attempts, and at most 16 MiB
reserved by each native encoder/decoder owner. Malformed or incomplete reports,
changed framed workloads, allocation attempts and invalid timings fail the gate;
the runner's negative controls exercise those refusals. Results are:

| Case | Control median ms | Candidate median ms | Candidate/control |
| --- | --- | --- | --- |
| PostgreSQL text | 34.188 | 33.550 | 0.981 |
| PostgreSQL binary | 21.993 | 21.598 | 0.982 |
| MySQL text | 12.382 | 12.923 | 1.044 |
| MySQL binary | 10.575 | 10.635 | 1.006 |
| Native one-row encode | 784.251 | 601.380 | 0.767 |
| Native one-row decode | 423.782 | 405.350 | 0.957 |
| Native 32-row encode | 597.037 | 571.741 | 0.958 |
| Native 32-row decode | 388.916 | 381.278 | 0.980 |

All eight timing cases pass. Native backing attempts are zero in every measured
repetition. Each encoder/decoder retains 8 MiB, charged even when empty. Internal
reservations and reuse remain visible separately from backing growth; the decoder
borrows its input frame, whose maximum size is separately recorded. Frame sizes,
batch counts and logical values agree across arms. No wire limits are increased.

The host is a 24-core/48-thread AMD Threadripper 3960X. Background user work
remained active, with one-minute loads of 15.68 to 19.05 at the recorded endpoints.
This supports the scoped local gate, not a universal speedup. Unmatched preliminary
samples had included a slower full-batch encoder; they lack the paired conditions
needed to establish a regression. The earlier larger-batch first-output cost in
the following account remains relevant and is not resolved by this codec result.
Source reads, authority, service scheduling, sockets, TLS, rendering, OS allocation
and end-to-end latency are outside this comparison. Reproduction, binary hashes,
all raw repetitions and the fixed budget/driver identities are retained with the
report; the owning method is the [codec guide](../../../tests/performance/results/README.md).

## Statement result batching and consumption — 2026-10-27

The [retained reports](../../../tests/evidence/sql-results-2026-10-27/README.md)
compare frozen control `7d30e2c502c29243424617155b51296d6d778861` with candidate
`8a866f513a015f7487f67e07bbcaa82fa48b6275`. Both contain the same early live-storage
cutover: storage/core/log/object-store sources are unchanged between the arms.
Both use Zig `0.17.0-dev.2267+48abf1a34`, ReleaseSafe, native disk storage and the
same measurement driver. Subsequent rebasing adds documentation/guidance only.
The 24-core/48-thread AMD Threadripper 3960X host has 130,380,296,192 bytes of RAM;
background user processes remain active. Owned builds and disk proofs finish
before the sequential measurements. Recorded one-minute loads range from 6.9
to 9.0. This is one matched pair with repeated queries, not isolated or randomized
host qualification.

`console_latency.py --rows 70 --repeat 3 --representations` seeds deterministic
integer/text rows, verifies exact console output, then independently decodes native
results. Historical mode is explicit and confined to the frozen control driver.
There is no production fallback decoder. All 46 native cross-run comparisons,
including the separate instrumented and slow-consumer cases, match schema hashes,
row multisets, counts and canonical cell bytes. Row order is not assumed for
unordered SQL. The three native timing samples per query give these medians:

| Query | Batches control → candidate | First batch ms | Terminal ms | Response body bytes control → candidate |
| --- | --- | --- | --- | --- |
| 70 integer rows | 9 → 3 | 429 → 698 | 2,120 → 1,572 | about 12,900 → 2,688 |
| 70 integer/text rows | 9 → 3 | 439 → 736 | 2,088 → 1,610 | about 23,200 → 8,384 |
| 70 grouped count rows | 71 → 3 | 3,398 → 7,174 | 22,347 → 12,104 | about 63,900 → 3,392 |
| DESCRIBE, two rows | 3 → 1 | 197 → 339 | 508 → 340 | about 2,240 → 2,560 |
| SHOW TABLES, two rows | 3 → 1 | 160 → 352 | 359 → 352 | about 1,450 → 832 |

Candidate data batches are 32 + 32 + 6, matching `ceil(70/32)` without an empty
terminal fetch. The grouped control emits 70 one-row batches and an empty
terminal: it detects the amplification that the new batching removes. The
canonical payloads remain 630, 5,635 and 1,260 bytes. Binary framing removes most
result-body expansion on data queries, but DESCRIBE grows because its small
payload does not amortize the typed columns, alignment and observation evidence.
Larger batches delay first disclosure in every sampled query. These costs are
part of the result, not hidden by the improved completion times.

Separate console measurements include process startup, rendering and pipe output.
Median total/first-output milliseconds are 2,201/488 → 1,688/762 for narrow text,
2,254/506 → 1,681/783 for wide JSON and 19,775/3,037 → 9,687/5,762 for grouped JSON.
Sampled console peak RSS falls from roughly 16–17 MiB to 14–15 MiB. Sampling every
20 ms can miss short peaks and does not measure aggregate deployment memory.
Grouped node CPU falls from 22.05–24.47 to 11.23–12.67 seconds in those windows;
the counters include background work. A 50-ms delay between pulls completes wide
native output in 2,571 → 1,673 ms, with the same values and three bounded candidate
batches. Width sampling never collects the full relation.

The separate `--repeat 1 --instrument` pair includes a loopback proxy and node
metrics. Physical Table scans stay at nine per 70-row query in both arms; SQL
batching does not enlarge storage pages. Narrow/wide native attempts fall from
511/526 to 363/359. For grouping, attempts fall 4,315 → 1,810, authorization reads
1,107 → 405, Table checks 289 → 23 and check-set calls 429 → 299. Owner provider
operations fall 88,577 → 56,075 for grouping. These are whole-window counts with
background recovery included, not exclusively query-attributed disk I/O. Reduced
batch disclosure count does not remove the current-authorization boundary;
[fault/security qualification](sql.md#transport-independent-statement-results--2026-10-27)
separately verifies revocation after buffering and on repeated/terminal reads.

### Codec allocation and compression controls

`just test::sql-wire-encoding` measures actual TSR1/TCP1 production encoding and
decoding of 10,000 rows with seven scalar/NULL columns, one warmup and five samples.
Independent values, borrowed variable bytes and terminal counts are checked; every
batch releases all accounted allocations. The one-row control versus 32-row batches
produces 10,000 → 313 frames and 19,200,256 → 3,680,704 bytes. Median encode/decode
times are 792.8/438.5 → 615.4/405.6 ms. Encoder allocations fall 30,001 → 1,565,
decoder allocations 10,002 → 314. Encoder accounted peak grows 18,328 → 63,475 bytes;
decoder peak remains 10,162 bytes, excluding its borrowed frame. Maximum frame size
grows 2,176 → 12,032 bytes. This excludes sockets, SQL, source authority and storage,
and does not establish zero allocations after warmup. PostgreSQL/MySQL scalar
controls remain in the same raw report with their narrower representation scope.

The separate PyArrow experiment round-trips all 6,195 bytes of length-framed wide
canonical cells. With candidate batch boundaries, row/column layouts compress to
1,535/1,375 bytes with LZ4 and 672/765 with Zstd. These are one-shot payload results;
codec times are retained, but framing, negotiation, Arrow IPC and network costs are
excluded. They do not justify enabling compression universally. The current
native profile still admits identity encoding only.

### Controls that do not qualify the comparison

An earlier `f5a43c353` baseline predates the live-storage integration and cannot
attribute a speedup to result batching. Initial setup used an oversized INSERT
and failed before the driver split seeds into 20-row statements. A manually
interrupted self-join supplies no complete sample. The codec's first assertion
incorrectly required allocator counts to be identical despite possible in-place
arena growth; the corrected report retains per-sample allocation arrays. Earlier
codec timings overlapped a build and are excluded from the timing comparison.

The matched control's diagnostic startup also encountered unavailable authority
replies; later private write observations measure admission/completion but are
not the fresh matched workload. The [SQL account](sql.md#failed-controls-and-recovery-limits)
preserves startup, write-timeout and original-outcome limits. All four retained
installed measurement runs and the isolated codec run finish successfully; no
failed or incomplete run is substituted for one of these samples.

## Complete-history mutation cost

The [complete-history campaign](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/mutation_latency/results/2026-10-12/README.md)
completes 140 ordinary console mutations and seven instrumented cases with no
errors or unknown outcomes. It retains comparisons with both the earlier
fixed-profile and accepted general Table baselines. One-row INSERT and changing
UPDATE now use two native turns instead of one; the extra history write respects
the existing four-write bound. Three-row INSERT remains four turns. The record
reports the increased provider work and elapsed times explicitly. Runtime
measurements overlap maintained-query qualification, so the timing difference
does not isolate history overhead or establish a latency SLO.

## Declarative benchmark components

The [component harness](../../../tests/performance/declarative/README.md) measures synthetic SQL compilation,
paged Fuze/Arrow execution, declarations and private Station mutation proposals.
It enumerates all 151 full-workload units across TPC-C/E/H/DS as blocked.
Component correctness never changes full-suite coverage or implies a TPC score.
Executed in the pinned development shell, using locked frontend dependencies:

- Eight report/inventory tests pass, including missing/duplicate results,
  incompatible definitions, wrong build mode, absent timings and failure reports.
- The 28 components pass independent SQLite/PyArrow results, declaration schema
  checks and mutation-byte oracles. Smoke runs cover zero rows/page width one,
  one null row, 17 rows with the maximum uint32 seed, and 257 rows/page width
  three. Nine exact rejection probes pass; `--require-full` exits 2.
- `just test::sql` passes its 49 public examples, 104 SELECT AST cases,
  86 plan/Arrow cases, 24 unified results, 31 mutation cases and 182 declaration
  cases. These remain component/grammar proofs, not complete TPC execution.

Full `just check` passes, including the unit/protocol checks, 346 CLI diagnostic
cases, generated contracts, frontend tests/types and production handbook build.
The final report tests and a 17-row/three-row-page smoke pass after report
validation was tightened to reject missing timings and retain decoded outputs.
Logs: `/tmp/transit-benchmark-check.log`, `/tmp/transit-benchmark-sql.log`,
`/tmp/transit-benchmark-smoke.log` and `/tmp/transit-benchmark-final-smoke.log`.

At clean committed source `8446688afda8d0662bea1503ec8151fd3a6ac942`,
`just test::declarative-benchmark` passes all 28 components and nine blocker probes
with five samples, 8192 synthetic rows, eight-row pages, seed 42, ten query
executions and 2000 compilations/proposals. The
[retained report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-09-30.json) has `dirty: false`, all 52
timed phases, independently verified query outputs and mutation proposals,
fixture/build/source hashes and host metadata. Binary SHA-256 is
`4b8457964e12931d1058c2149d6483676e54618890863bb45959d600e2023e19`.
The [public summary](../../handbook/reference/benchmarks.md#recorded-component-measurements)
reports the exact scope and shared-host limits. Measurement log:
`/tmp/transit-benchmark-measurement.log`. These are unpaired component timings;
all 151 complete-workload units remain blocked. Native authority, disk durability
and public transport latency are outside this harness's measured boundary.
A separate fresh clone of `95d0107797551fbf6e4c7d0a47c72aa0e26830c1` builds
`transit-declarative-benchmark` without inherited workspace outputs and passes
all component oracles with 257 rows, three-row pages, one sample/execution and
50 compilations/proposals. The copied report is
`.cache/verification/benchmarks/clean-smoke.json` with `dirty: false`.
Broader committed-HEAD clean-lane outcomes are recorded in PR #38 after
those runs; they do not expand the benchmark's execution boundary.

After rebasing onto `main` at `4c22b426058c7299af62a8cba03ab5925336ba44`,
the default measurement repeats at clean source
`bc9476ba7c9613df625a28e9277bf10e568e0f6c`. The
[second raw report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-09-30-main.json) retains five samples,
all 52 timed phases and the same 28 passing components/nine rejection probes.
The executable, fixture, manifest, harness, driver and lock hashes match the
earlier report, as do independently decoded query outputs. The new SDK catalog
metadata readers do not change the measured Fuze/Station implementation or
remove any full-workload blocker. Both reports preserve their original source
identity; the public summary uses this repeat without claiming a speedup.
Log: `/tmp/transit-benchmark-rebased-measurement.log`.

The rebased executable also passes zero-row/one-row-page, one-null-row,
maximum-uint32-seed and 257-row/three-row-page cases; `--require-full` writes a
component-success/full-workloads-blocked report and exits 2. These focused
runs use one sample/execution and 50 compilations/proposals; documentation/report
updates are present in the working tree and their reports record `dirty: true`.
Log: `/tmp/transit-benchmark-rebased-edges.log`.

With these report/documentation updates, `just transit-board::install`, full
`just check` and `just test::sql` pass in the pinned shell. This includes all
eight report tests, 399 CLI diagnostics, generated contracts, frontend checks,
the production handbook and the same SQL case counts listed above. Log:
`/tmp/transit-benchmark-rebased-check.log`. Committed-HEAD clean-lane outcomes
remain separately recorded in PR #38; earlier clean runs do not qualify
the rebased source by inheritance.

## Query performance reproduction

From the repository's pinned development environment:

```sh
nix develop
just test::console-latency --single
just test::console-latency --single --resident-pages 64
just test::console-latency --single --worker-interval-ms 200
just test::console-latency --single --repeat 3 --age-queries 5
just test::console-latency --single --instrument
just test::console-latency --single --execution durable
just test::interactive-query
just test::interactive-query --source table --rows 257 --age 128
just test::interactive-query --source table --resident-pages 0
just test::pages --keys 256 --cache 2 --mutation-batch 1
just test::pages --keys 256 --cache 2 --mutation-batch 8
just test::pages-cold --keys 1024 --cache 2
```

Interpret the measurements using the [performance reference](../../handbook/reference/performance.md#reproduce-and-compare).
These are reproduction commands, not a record of a new execution.

## SQL performance iteration

### Output-name component coverage

The declarative benchmark includes four additional output-name components:
named count, named sum over a renamed derived input, renamed row projection,
and repeated inputs with distinct names. Its independent manifest declares
result types by position; the oracle no longer infers signedness from names.
SQLite supplies expected names/values and PyArrow checks complete output.

All **33 components and nine rejection probes** pass for both 257 rows in
three-row pages and zero rows, including quoted mixed-case output names.
Reports are `/tmp/transit-sql-output-aliases-benchmark-oracle-fixed.json` and
`/tmp/transit-sql-output-aliases-benchmark-empty.json`. These correctness runs
use one sample, one execution and ten compilations; they are not performance
comparisons. The eight benchmark-runner negative checks and local documentation
links also pass. Full TPC workloads remain blocked.
Reports identify dirty source based on `4e9a8bca`, with exact binary,
manifest, harness and fixture hashes; runtime code is unchanged from that commit.

The first run fails on a fixture's unquoted mixed-case alias: Transit correctly
folds it to lowercase while SQLite preserves case. The fixture now uses quoted
identifiers when expecting mixed case. That failed report remains at
`/tmp/transit-sql-output-aliases-benchmark-oracle.json`; the corrected passes do
not overwrite it. Logs are
`/tmp/transit-sql-output-aliases-benchmark-build.log` and
`/tmp/transit-sql-output-aliases-benchmark-oracles-fixed.log`.

### Direct-query compilation measurement

Direct queries now use the already validated source schema instead of building
and validating an identity input projection. Derived inputs still build and
validate their projected scope; all plans retain final validation. Fuze's
standalone tests and `just test::sql` pass, including 105 independently encoded
plans and 44 paged result cases. Logs are
`/tmp/transit-sql-output-aliases-compile-optimization-unit.log` and
`/tmp/transit-sql-output-aliases-compile-optimization-check.log`.

The [paired raw report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-output-aliases.json)
records control/candidate order **A B B A A B**, five samples per run, one warm-up,
8192 rows in eight-row pages, ten executions and 2000 compilations per sample.
Both frozen binaries pass all 33 components and nine rejection probes in each
run, with identical verified output cells and Arrow segment hashes. The report
retains raw durations, fixture/harness/compiler/binary identities, source plus
the exact candidate patch, host load and result evidence. The control is runtime
source `7e6e2905` (unchanged from `4e9a8bca`); the candidate adds only the recorded
compiler change.

Medians across the three per-build run medians, in microseconds:

| Compilation component           | Control | Candidate |
| ------------------------------- | ------: | --------: |
| Selected count                  |   1.073 |     0.725 |
| Selected count with output name |   1.172 |     0.828 |
| Row projection                  |   1.527 |     1.188 |
| Renamed row projection          |   1.747 |     1.412 |
| Named sum over derived input    |   1.841 |     1.723 |

The direct named cases show about 19–29% less compilation time in these samples.
Execution timings overlap; no execution speedup is established. The derived
path retains its validation work, so its small observed difference is not
attributed to a removed operation. This shared host also runs installed recovery;
the measurements do not establish isolated-host, native, transport or storage
latency. The installed recovery run uses frozen pre-optimization binaries and
does not independently qualify the later compiler change. The subsequent full
check passes as recorded above; committed-HEAD clean lanes remain outstanding.

### Finite SQL probe

`just test::sql-benchmark` builds a ReleaseSafe public-package consumer and records
five independent process samples after one warm-up. Four compile cases each run
10,000 times; count and sum each consume 8,192 rows in eight-row pages, 100 times.
The aggregate probe validates completion and row coverage, and sum's exact value.
Independent Arrow correctness remains in `just test::sql`.

The JSON report at `.cache/verification/sql/benchmark.json` records raw durations,
per-case median/range, source revision, dirty state, compiler, host and executable
SHA-256. `--samples N` and `--output PATH` select repetitions and report location.
The compiler uses a reset 16 KiB arena; execution uses the existing 4 MiB Arrow
workspace and 64 KiB output buffer. These are supplied budgets, not measured RSS.
There is no timing assertion. Run controls without competing builds; compare the
same cases and optimization mode. These measurements exclude source adapters,
authorization, network, storage, result publication and rendering.

The wider projection iteration passes `just test::sql`: 104 Zig/ANTLR/PostgreSQL
AST comparisons, 91 Table plans, 16 unified results across three source bases
and eight page widths, plus nine unified rejection/failure cases. The added
cases cover eight-column reversed output, a wider derived input, duplicates,
unknown names and a ninth column. Canonical plans and result layouts are unchanged.
`just check` also passes for this iteration, including generated contract parity,
shared native/port codecs, CLI diagnostics, frontend checks and the documentation
build. Five local performance samples put compilation at 0.393–0.897 µs per
statement across the four cases and 8,192-row count/sum at 0.772/0.788 ms.
A documentation build overlapped this sample, so it is not a controlled speedup
claim; the raw report is `.cache/verification/sql/projection.json`.

The typed-filter iteration passes `just test::sql` (24 unified results across
three source bases and eight page widths) and `just test::unit`. New unit cases
check exact state tags, canonical plan agreement, full uint64 range, signed zero
through the plan codec, malformed/non-finite literals and type mismatches. Cursor
fixtures cover numeric operators, typed literals and all five state suggestions.
`just check` and `just test::interactive-query --source table` pass. The real
console selects 41 values and zero missing/type-error/conflict keys with eight
native read attempts per full scan and no durable updates; the same fixture
checks cancellation, fresh cuts, complete framing and current denial. Individual
new-predicate samples took 32–39 ms with sampled console RSS of 16.2–16.4 MiB;
these are local observations, not latency percentiles. An initial optimized build
failed on duplicate Arrow C objects; reusing the root Fuze dependency in the
benchmark build fixed it before the successful fixture run.

The aggregate-copy iteration skips row projection materialization for count/sum;
row validation, source-order matching, overflow, cancellation and checkpoint
validation remain on the same path. `just test::sql` and `just test::unit` pass.
Nine alternating ReleaseSafe control/candidate samples over 8,192 rows measured
count at 0.776/0.753 ms and sum at 0.788/0.765 ms (about 2.9% lower medians).
A second nine-pair run measured 1.037/0.903 ms and 0.970/0.894 ms with overlapping
ranges and substantial variation in unchanged compiler cases. These local runs
establish reduced copying and intact results, not a reliable deployment speedup.
Both controls use source `c8583767`; frozen binary hashes, candidate diff and raw
samples are in `.cache/verification/sql/aggregate-comparison.json` and
`.cache/verification/sql/aggregate-paired.json`.

For an alternating comparison, preserve the baseline executable, then run:

```sh
just test::sql-benchmark --samples 9 --control /path/to/frozen-probe \
  --control-revision BASE_COMMIT --output .cache/verification/sql/comparison.json
```

The runner rejects mismatched case/workload shapes, alternates process order and
retains both sets of samples and executable hashes. Use the actual baseline
revision and a frozen probe built with the same optimization and toolchain.
`--cpu N` pins warm-up and sampled processes to an available CPU; the default
leaves affinity unchanged. Reports include the selected CPU, host load, driver,
probe, lockfile and Fuze source hashes, plus the runtime diff. Pinning does not
reserve a CPU or remove shared-host interference.

### Scoped SQL inspection iteration

The inspection change adds shared Fuze parsing, validated output schemas and the
query owner's `DESCRIBE`, `SHOW TABLES` and `EXPLAIN SELECT` operations. Before
rebasing onto the protocol-consolidation revision, `just check` (including the
full docs build), `just test::unit` and `just test::sql` pass: 104 SELECT ASTs, 16 syntax exclusions, 14 extensions,
44 documentation examples, 91 executable Table fixtures and 24 unified results
across three source bases and eight page widths. Neutral inspection fixtures
cover operator order, output types, literal redaction, exact names, full-width
limits/policy revisions, empty KV listings, initial/final denial and reduced
final budgets. Browser fixtures consume the same JSON and reject impossible
operator order, duplicate projections, overflow and foreign Table names.

`just test::interactive-query` completes Table and KV cases against disk Ursula
with 41 rows. Each of the three inspection statements uses five native reads,
zero snapshots and zero durable writes. Table wall times are 15.1–21.0 ms and
KV times 16.6–17.7 ms, including process startup; sampled console peak RSS is
8.4–9.4 MiB. Revocation returns no metadata. Existing finite-query fresh-cut,
cancellation and current-denial checks pass for both kinds. The Document run is
stopped during provisioning to apply the user's requested protocol rebase; it
is incomplete and establishes no Document execution evidence for inspection.

Five pure benchmark samples record compile medians 0.45–0.97 microseconds and
8192-row count/sum medians 0.789/0.808 ms. The raw report records dirty source
state and the executable digest; these are local observations, not a paired
performance improvement claim. All of this evidence predates the protocol
rebase and must be rechecked on the consolidated implementation.

### SQL integration after protocol consolidation

The SQL branch is rebased onto `3ea81aaa`, retaining the consolidated native
contract definition and the removal of the older Fuze compiler/executor.
`Unified.Sql`, `Unified.Plan`, `Unified.Codec` and `Unified.Stream` remain the
single lowering/execution path; generated ABI/browser resources are regenerated
from the merged Zig types. The duplicate-projection fixture now expects the
current compiler's `DuplicateProjection`, instead of the removed Table
compiler's width error.

`just check`, the independent SQL proof and a further `just test::unit` pass.
The SQL proof covers 104 AST cases, 86 executable current plans, 16 syntax
exclusions, 14 extensions, 44 documentation examples and 24 independent unified
results across three source bases and eight page widths. Rebuilt Table/KV
runtime inspection again uses five reads, no snapshots and no durable writes;
revocation and the existing interactive controls pass. Individual inspection
wall times are 16.9–19.5 ms in this run. The Document fixture also completes:
12 rows, 14 native reads per inspection, no snapshots or durable writes and
current denial without output. DESCRIBE, SHOW and EXPLAIN take 50.25, 34.98 and
35.12 ms respectively, including console startup; sampled peak RSS is 10.3 MiB.
The Document fixture including provisioning and existing interactive checks
takes 299.69 s. These are single-run observations, not comparative speedup claims.

`just bindings::node-check` initially fails in this fresh worktree because
Station imports the client package's `dist` exports, which the task only
checked with `--noEmit`. The task now builds that direct dependency first.
The standalone check then passes strict types, formatting/lint and all ten
Node handler/ownership tests. This is a task-dependency correction, not a
substitute for installed-SDK runtime qualification.

### Installed SQL inspection callers

Python sync/async `inspect_sql` and TypeScript `inspectSql` expose owned typed
description, Table-list and explanation results through the shared native owner.
Python type checking and `just bindings::node-check` pass. After rebuilding the
installed wheels/tarballs, `zig build test-unified-query -Doptimize=ReleaseSafe
-Dunified-sdk=python,node -Dunified-source=table` passes the disk-backed recovery
schedule in 62.05 s: 41 rows, six segments, eight resident authority pages and
an 8 MiB hot store. All five native/port/installed callers agree on inspection
details, full-width limits, output types and redacted literals without query
admission; current revocation and permanent source retirement reject disclosure.
The existing frozen retry, worker/node/store restart and released-pin checks pass.

The first run reaches retirement but fails an incomplete assertion: typed SDKs
preserve the authority's `StateResourceExpired` code, while native results also
carry the mapped `ResourceUnavailable` error. The assertion now accepts that
specific retirement rejection; no production error translation is changed.
Other language SDKs and installed KV/Document inspection are not covered by
this run.

### Current Document metadata batching

`UnifiedClient` shares the current metadata key selection between inspection and
interactive snapshots. Document description batches policy, lifecycle head and
accepted revision records at one current resource revision, then uses the same
`UnifiedSource.checkCurrent` checks as before. The reader caches protocol support,
never permissions or source state.

`just test::unit` passes, including current batch checks for exact Document
identity, missing requested keys, access denial, reclaimed history and permanent
retirement. `just test::interactive-query` passes all three source kinds. Each
inspection now requires exactly five native requests, enforced by the fixture:
one capability read plus source/requester reads before and after resolution.
The earlier Document baseline used 14 requests. No snapshots or writes occur;
current denial, bounded results, fresh cuts and cancellation remain verified.

Document DESCRIBE/SHOW/EXPLAIN wall times are 27.75/16.03/17.35 ms, with sampled
peak RSS 9.5–10.2 MiB; the full Document fixture takes 304.08 s. The corresponding
earlier statement times were 50.25/34.98/35.12 ms. These separate local runs
establish the nine-request reduction, not a paired latency or memory claim.

### Ruby and Rust SQL inspection

The Ruby and Rust packages add typed inspection over the same native operation.
Ruby syntax checks and Rust formatting/type checks pass. Rebuilt installed
gems/crates participate with Python sync/async, TypeScript, native and port
callers in `zig build test-unified-query -Doptimize=ReleaseSafe
-Dunified-sdk=python,node,ruby,rust`. KV and Table complete the full disk-backed
schedule in 113.60 and 226.46 s respectively. Seven callers agree on description,
listing, count schema, comparison redaction, all/state predicate variants and
zero/full-width limits. Revocation and permanent retirement reject inspection
and results; frozen upload retry and worker/node/store recovery pass.

Two pre-existing negative codec fixtures incorrectly select decoder version 1;
they now select unsupported version 2. An earlier clean Rust build exhausts
shared `/tmp`, so the successful KV/Table run uses a dedicated disk temporary
directory outside the workspace. Document setup then receives HTTP 503 from the
cold-store bucket creation before provisioning. Document is not passed by this
run and requires its own continuation. These fixture timings include concurrent
host load and are not performance comparisons.

### Java and .NET SQL inspection

Rebuilt JAR and NuGet packages expose immutable inspection details through their
existing bounded future/task workers. Installed consumers compile with warnings
as errors. `zig build test-unified-query -Doptimize=ReleaseSafe
-Dunified-sdk=java,dotnet` completes KV and Table in 76.10 and 81.29 s: four
native/port/SDK callers agree on the same metadata and predicate cases, reject
revoked and retired disclosure, and preserve the full signed recovery schedule.
The Java test adapter now treats an omitted cursor as no cursor, allowing the
existing final retirement probe to reach the public SDK. The Document continuation
also passes: 12 rows, two segments, 64 resident authority pages, an 8 MiB hot
store and the same four-caller inspection/denial/recovery checks. Provisioning
takes 1409.61 s and the complete Document fixture takes 1562.99 s under concurrent
host load. These are fixture costs, not query latency or improvement claims.

### C and C++ SQL inspection

`just bindings::c-build` compiles the independent archives, C11/C++17 examples
and C++ ownership checks. The public C result contains bounded inline metadata
with no borrowed pointers; C++ returns owned strings, vectors and variants.
`zig build test-unified-query -Doptimize=ReleaseSafe -Dunified-sdk=c,cpp
-Dunified-source=table` passes in 159.85 s, including four-caller metadata
agreement, predicate variants, redaction, zero/full-width limits, zeroed C error
output, current denial, permanent retirement and the existing disk recovery
schedule. The test adapters normalize public typed results through a shared
fixture printer; they do not invoke the raw inspection action. KV and Document
installed coverage remain outstanding for this increment.

### Erlang and Elixir SQL inspection

`just bindings::beam-build` compiles the OTP applications and Elixir structs.
`zig build test-unified-query -Doptimize=ReleaseSafe -Dunified-sdk=erlang,elixir
-Dunified-source=table` passes in 157.89 s. The installed adapters use public
records/structs and normalize their results for comparison with native and port
callers. The same description/list/plan, redaction, state/limit, current denial,
retirement and signed disk recovery checks pass. Atom conversion uses fixed
allowlists. The controller now handles omitted page cursors for the final
retirement probe. KV/Document installed coverage remains outstanding.

### Bounded application-owned Table mutations

The shared lexer/parser and typed Fuze compiler accept literal INSERT and
primary-key UPDATE/DELETE. Station applies the validated plan within an explicitly
supplied private writer turn. This increment does not add public admission or a
query-client mutation route. Typed validation and SQL use the same three-row,
exact-type and duplicate-key rules; no native/storage definition changes.

`just test::unit` passes, including atomic proposal rollback after a later duplicate
or exhausted budget, missing/same-value affected counts, full-width keys, all four
Table value types, cross-resource/schema rejection and sticky read failure after
an earlier row change. `just test::sql` passes its existing 104 SELECT ASTs,
86 current plans and 24 unified results across three bases/eight page widths.
The new corpus adds 24 ANTLR/Postgres mutation AST comparisons and 31 independent
storage-byte/outcome or rejection cases. All 49 public SQL examples parse. These
private-turn fixtures do not establish native mutation admission, disk recovery,
current revocation or language-SDK mutation coverage; those remain required.

The ReleaseSafe performance probe now includes 10,000 compilations each of a
three-row insert, key update and key delete, with five independent process samples.
Their median costs are 1.081, 0.627 and 0.447 microseconds respectively. The
independent outcome probe observes at most nine private point reads for three-row
insertion and five for an existing-row update. This is a baseline for compiler
and helper work, excluding authority, network and disk. Raw samples, executable
hash, dirty-source flag and compiler identity remain in the generated report;
no end-to-end performance improvement is inferred.

`just check` passes, including the production documentation build; a further
`just test::unit` passes after the 220-byte literal boundary cases are added.
The first broad check exposes a catalog omission in the rebased CI consolidation:
`bindings::test` remains an invariant owner but was removed from lane membership.
It is now listed as an external aggregate, preserving the once-per-lane SDK run.

### Avoid repeated mutation selection

After the initial mutation baseline, the Station helper uses `Table.upsert` only
after finding the existing row in the same private view. It retains descriptor,
type and write validation without repeating the existence lookup. The independent
oracle now asserts exactly three private point reads for each existing-row update,
down from five, with identical proposed bytes and affected counts. This is a
40% reduction in those callback reads, not a network or commit-latency claim.
`just test::unit test::sql` passes again, including rollback, sticky read failure,
all 31 mutation cases and the unchanged query corpus. Inserts remain at most
nine private point reads for three rows.

### Cold-store setup readiness

Repeated SQL ingress attempts observe an owned MinIO health response followed by
HTTP 503 from bucket creation, before any authority/source setup. The fixture now
includes the signed empty PutBucket in its existing 30-second readiness deadline.
It retries that 503 and accepts only an explicit `BucketAlreadyOwnedByYou`
conflict when recovering a completed creation. Other conflicts and authorization
failures still reject. Three fresh pinned MinIO fixtures pass readiness, a second
creation of the same owned bucket and cleanup. This qualifies setup only; the
interrupted query/browser runs are not passing evidence.

### Worksheet SQL inspection

The worksheet adds explicit Inspect SQL submission and a separate metadata/plan
region, bound to the inspected draft and observed source/policy revisions. The
real Board API rejects unsupported catalogs and malformed explicit numeric
literals with 400 `UnsupportedQuery`; these errors formerly fell through to 503.
The fixture now preserves and retries the exact frozen submission body after a
503, still requiring the original receipt and its current disclosure checks.

`just transit-board::check` and the broader `just check` pass. The real Table
API/Chromium run (`zig build test-unified-query -Doptimize=ReleaseSafe
-Dunified-source=table -Dunified-board=true -Dunified-browser=true`) passes in
524.40 s. It verifies DESCRIBE, SHOW TABLES and EXPLAIN without query admission,
operator/output-column presentation, stale-draft labeling, failed-inspection
clearing and current revocation clearing. Existing uncertain submission, cross-
instance retry, finite Live draft recovery and worker/node/store recovery pass.
Two Board result readers peak at 41,209,856 combined RSS bytes in the API probe;
that measurement excludes Chromium. The run uses 41 rows, six segments, eight
resident authority pages and an 8 MiB hot store. These are whole-fixture costs,
not comparative inspection latency. KV/Document browser coverage remains open.

### Canonical Table mutation requests

`TableMutationRequest` binds the current native definition, realm, writer,
resource, Table descriptor and typed operation in at most 799 owned bytes.
It reuses Station's Table value codecs and immutable publication commitments;
it does not admit work or add a query-client write route.

`just test::unit` passes with five independently encoded fixtures across four
Table value types, full-width signed keys and nullable/Unicode/binary values.
The Zig checks compare canonical bytes, overwrite the input buffer before using
the decoded value, reject every truncated fixture and reject missing/foreign
definitions, query-bundle magic, trailing input, invalid identities/operation
counts and foreign publication records. The maximum-size fixture occupies
exactly 799 bytes and a one-byte-short output rejects. The ownership/bound
catalog and `just transit-docs::check` also pass. Public mutation admission,
revocation and durable outcome recovery remain subsequent proof boundaries.

### Remaining KV callers and browser

`zig build test-unified-query -Doptimize=ReleaseSafe -Dunified-source=kv
-Dunified-sdk=c,cpp,erlang,elixir -Dunified-board=true -Dunified-browser=true`
passes in 191.17 s. Six native/port/installed callers agree on SQL inspection;
revocation, permanent retirement, frozen retry and worker/node/store recovery
pass. The real browser additionally verifies the empty SHOW TABLES listing,
read-only plan/description display, stale draft, error clearing and current
revocation clearing alongside the existing finite-query recovery flow. The two
Board reader processes peak at 41,189,376 combined RSS bytes; Chromium is excluded.
This completes the installed KV inspection set across all ten SDKs when combined
with the earlier language runs. The remaining eight SDK Document callers and
Document browser are still being verified.

### Application-composed Table mutation admission

`TableMutationAdmission` passes `just test::unit` and the independent package
`zig build test`. It uses the existing publication/half-chunk components and
an explicit per-principal/Table policy. Begin uses four private mutations;
application of three rows uses three row mutations plus one result. A terminal
active pointer is replaced on the next begin without discarding the old result.

Reference-store schedules cover interrupted/repeated halves and owner
reconstruction, identical recomputed pre-commit proposals, repeated terminal
apply/cancel with the original input identity, conflicting/foreign namespaces,
forged process origin, another principal, busy uploads, conditional policy
updates, zero-mask revocation, same-mask revision fencing and per-operation
permissions. INSERT conflict leaves every row unchanged; same-value UPDATE
counts one and missing UPDATE/DELETE count zero. Declaration drift rejects.
A read failure on the second insert restores the first proposed row and leaves
sticky read poison; no terminal record is fabricated. Foreign definition bytes
with a valid publication commitment produce an invalid-request result, while
post-publication chunk corruption propagates as an integrity error.

The independent Python contract oracle additionally encodes the source
fingerprint, publication commitment, one policy, five status phases and six
commands. Zig matches their bytes and rejects truncated fixed records/commands,
inconsistent terminal fields, permission bits, part flags and exceeded part
bounds. These are private-turn/model checks, not native durability, transport
uncertainty or public mutation-client proofs. The supplied query hosts still
reject mutation messages; the native integration is the next proof boundary.
`just check`, including generated-contract, frontend and documentation checks,
passes for this increment. The verification catalog also passes.

### SQL worktree main rebase

The SQL worktree is rebased from `3ea81aaa` onto `2c1a9d2d`. One retired-source
fixture conflict was resolved by keeping the explicit null cursor and concrete
authority errors together with SQL inspection denial checks. Main's bounded
startup/browser retries, installed SDK ready/reconcile schedules and current
Arrow fixtures are retained. Its ten-language source evidence above qualifies
the base query path; it is not substituted for the new inspection assertions.

The remaining-eight-SDK Document/browser run was interrupted during provisioning
to avoid mixing source revisions during the rebase. It had completed installed
codec checks, but no source/browser success was reported. It is not a pass and
will be rerun from the rebased worktree. The unfinished native mutation proof was
saved and restored intact. Post-rebase `just check` and `just test::sql` pass.
The transport package's formatting/lint, TypeScript check and eight focused
transport tests pass. The added inspection schedule checks upstream's exact
500/1000/2000 ms availability backoff, identical request bodies and immediate
termination at current denial. Its first draft used an invalid request field
and failed before dispatch; the corrected request passes without unhandled
promises. Public-query and Document integration reruns remain in progress.

### Native Table mutation visibility and recovery

`just test::table-mutation` passes in **7.890 s** against owned disk-backed Ursula
and the real native node, with eight resident authority pages. The test
application calls the public mutation admission owner through ordinary Station
casts. It does not add a supplied host, CLI or SDK write route.

The schedule stages a multi-chunk UTF-8/null request and confirms no rows exist
before the final native commit. All three rows and the terminal result then have
the same resource revision, the original terminal input identity is retained,
and native input progress is consumed. The proxy removes the accepted commit's
receipt; after process exit and node/store SIGKILL/restart, the unchanged frozen
signed proposal returns the original receipt and unchanged rows/result. A changed
signed retry rejects. A new apply of the same namespace returns the original
result without row writes.

A two-row INSERT conflict after the first absent key leaves that key absent and
the existing rows unchanged. An earlier resource revision cannot open a captured
view after intervening staging commits. A prepared update from an older writer
generation rejects without changing rows/result, then the fresh fenced writer
resumes the original admitted input. Revoking native write rights rejects an
already frozen delete; restoring rights permits that exact saved request.
Separate application-policy revocation records a denied result with no row
change, and revoked read rights prevent inspection of an earlier result.

The proxy observed **555 read requests** and **26 successful turn responses**,
including exact receipt retries; these are transport counts, not 26 unique
accepted mutations. The largest proposal has four mutations and the largest
stored value has 256 bytes. Runtime includes the fixture's provisioning,
inspection, fault injection and recovery, but excludes compilation. This is one
local schedule, not a statement-latency target or a paired performance comparison.
The fixture freezes and hashes both executables before running. Unit/catalog
checks and the independent SQL oracle retain their own evidence above.

The initial schedule also passed before adding the stale-resource-view case;
the final schedule above is the qualifying result. The ordinary growth lane now
owns `test::table-mutation`, and invariant `SQL-MUTATION-01` maps its contracts,
implementation, SQL oracle and native proof. Native integration does not complete
the remaining supplied-host and public caller work.

### Installed mutation operation profiles

`just test::table-mutation` runs seven profiles for the native ABI, port and
real CLI. Each selected `--sdk` adds the same profiles through independently
installed public language APIs; Python adds both synchronous and asynchronous
callers. Build the selected packages with their `bindings::*-build` tasks first;
`bindings::c-build` covers C/C++ and `bindings::beam-build` covers Erlang/Elixir.
The complete selection is:

```sh
just test::table-mutation --cold --sdk python --sdk node --sdk rust --sdk ruby \
  --sdk c --sdk cpp --sdk java --sdk dotnet --sdk erlang --sdk elixir
```

The profiles cover UPDATE, DELETE of an existing row, DELETE and UPDATE of an
absent row, INSERT with reversed column order, conflicting two-row INSERT and
cancellation after a committed upload part. Each caller compares current rows
with independent expectations, including NULL versus absence and rollback
of an earlier private insert when a later key conflicts. The conflicting batch
must leave that earlier key absent. Missing-row operations and rejected or
cancelled operations preserve all row revisions. A successful insert shares its
revision with the durable result.

The proxy loses the begin receipt for UPDATE and the final apply/cancel receipt
for each added profile. The caller closes and is recreated, then resubmits the
exact saved command before selecting a successor. Repeated explicit apply and
cancel controls preserve the original terminal outcome, input and result
revision. All retained outcomes are checked again across physical node/store
restart and denied after current read revocation. Per-profile intervals include
recovery and assertions; they are functional schedule timings, not statement
latencies or language performance rankings. The success record is emitted only
after fixture cleanup and retains the source, dirty state, runner and binary hashes.

`--cold` selects the existing owned S3 fixture with an 8 MiB hot-store limit and
8 MiB cold cache, requires actual persisted cold chunks and records their count
and filesystem bytes. Eight resident authority pages, four mutations and all
operation deadlines stay unchanged. The installed profiles use one UTF-8 Table;
wider literals and three-row bounds retain their private-turn/native proofs.
Upload cancellation does not implement SQL transactions or undo applied rows.

The initial native/port/CLI expansion passes **21 profiles** in **197.977 s**,
with **6120 reads**, **150 turn responses** and **23 lost receipts**. That run
cancels immediately after begin, before the subsequent partial-upload extension;
it does not qualify that extension or the optional cold/installed-SDK schedule.
Its log is `/tmp/transit-sql-installed-mutation-profiles-native.log`.

The complete cold-storage selection above passes at clean source `207003bf`:
**98 profiles across fourteen caller variants in 988.246 s**, including
**42.403 s** of installed-consumer setup. It records **25,692 reads**, **582 turn
responses**, **677 mutation-send responses** and **100 lost receipts** (99 caller
receipts and one writer receipt). All retained outcomes survive physical
node/store restart and current read revocation denies every selected status.
Row/revision assertions run before that restart; the native application cases
separately check atomic row/result recovery. Cleanup completes before the final
success marker. The store records **604 cold objects / 71,935,123 filesystem
bytes**, including provider metadata. Four mutations, 256-byte values and eight
resident authority pages remain the observed maxima. The log and full report are
`/tmp/transit-sql-installed-mutation-profiles-all.log` and
`/tmp/transit-sql-installed-mutation-profiles-all.json`. The runner SHA-256 is
`a18888ead65bd90e49300be94231afd82cb83e531e30954369f2cc27da719a02`;
the report records every frozen binary digest. All ten SDK package builds and
full `just check` also pass at this source.

The separate committed-head clean growth run at `207003bf` remains **failed**:
Arrow, pages and growing authority pass, then `test::growing-service` exceeds the
query delivery subprocess's **180-second** deadline. That task takes **598.71 s**;
the lane takes **792.65 s**, with its remaining **17 tasks unrun**, including the
changed mutation schedule. The isolated checkout and lane records remain at
`/var/tmp/transit-ci-i4cuegoj/src`; the log is
`/tmp/transit-sql-installed-mutation-profiles-ci-clean-growth.log`.

That run uses Debug binaries. The unchanged focused schedule
`zig build test-query -Doptimize=ReleaseSafe` passes at the same source: write
**9.986 s**, seal **7.731 s**, recover **13.546 s**, publish **1.768 s** and deliver
**79.959 s**. It verifies **41 rows / 21,296 bytes**, exact retries, bounded Arrow
validation, cancellation and retained acknowledgement. Its log is
`/tmp/transit-sql-growth-query-release-safe.log`. These are separate build-profile
observations, not a diagnosis of the Debug timeout or an engine speedup claim.
The growing service and focused query recipes now explicitly select ReleaseSafe,
as other installed integration proofs do. Safety checks, workload, fault
injections, timeouts and resident limits remain unchanged; Debug remains
available through the direct Zig commands. A new committed-head clean run is
required to qualify the recipe change.

The clean growth retry at `7f2ef35f` passes its first **seven tasks**, including
the ReleaseSafe growing service (**300.67 s**) and the expanded mutation task
(**333.20 s**, including compilation). The mutation schedule itself completes
**21 profiles in 210.849 s**, with **6231 reads**, **153 turn responses**,
**23 lost receipts** and successful cleanup. It covers native ABI, port and CLI;
the separate 98-profile installed proof above covers all ten SDKs.
The lane then fails in `test::table-query-writer` after **115.47 s** when the
console reports `AuthorityTimeout`. The **1340.14 s** lane is failed, with its
last **13 tasks unrun**. Evidence remains at `/var/tmp/transit-ci-w350glyv/src`
and `/tmp/transit-sql-mutation-coverage-clean-growth-release-safe.log`;
the completed mutation record is copied to
`/tmp/transit-sql-mutation-coverage-clean-native.json`.

### Full-reference mutation command cutover

Mutation parts, seal, apply and cancel now carry the complete 68-byte immutable
publication reference. Unit schedules reject a different resource with the same
writer/principal/Table/namespace/policy revision, changed request length/digest,
and changed references to terminal results. Namespace-only payloads reject.
The largest part is 205 bytes; native frame, request, row and turn bounds remain.

The shared native/ABI definition is replaced with `b17eab6aefacb9013afbbcfebf9eededea9f57dcd8be304bab4a18e5d41cd016`.
Generated native/install schemas, ABI/binding resources, browser schemas and
independent request/query/serving/signing fixtures are regenerated together.
Existing missing/foreign-definition and canonical saved-request checks remain.
`just check`, the package-local query tests, the independent mutation fixture
check and application signing check pass. The first root check caught two
hard-coded native signing digests; independently recomputing their current
canonical bytes corrected the fixtures. An initial package invocation using
`--build-file` failed configuration; running from the package directory passes.

`just test::table-mutation` passes on this definition in **7.682 s**, with the
same 555 read requests, 26 successful turn responses (including exact retries),
four-mutation maximum, 256-byte maximum stored value and eight resident authority
pages. The fixture persists the original reference alongside its required
definition before staging, then loads that reference for later apply/cancel.
It never resolves a replacement reference from the current namespace.
The frozen node digest is `a511cb9f1f8996f93a94cdb795fece1d8cbdbb46bf2663e2fa2b034947362835`;
the proof digest is `6d1b6ce699f80e0f09d28ec5c6e54f66b3a8f99c10106e121698a3259fa404ee`.
These independent runs are not a paired performance comparison.

The earlier rebased Document schedule completed on the preceding definition:
Python, Node, Ruby, Rust, C, C++, Erlang and Elixir plus native/port/CLI inspection
agree, and real Board API/browser checks pass. Combined with the previously
recorded Java/.NET schedule, all ten SDK source sets are covered on that
revision. The final Document run takes **1805.83 s**, including **1436.92 s**
provisioning; it produces 12 rows in two segments (9880 bytes), uses 64 resident
authority pages, and retains 1255 cold objects (139076558 bytes). Two concurrent
Board readers sample 45101056 bytes RSS, excluding Chromium. Worker/node/store
restart, prefix revocation, released source pins, current denial and exact
uncertain retries pass. This completed earlier-build evidence is not substituted
for post-cutover caller qualification.

The first committed-HEAD `just ci-clean` run, at `d3fab512`, passed the core lane
and growth Arrow/page proofs, then failed in `test::growing` with
`LegacyAcceptedGrowthHistory`. The old assertion expected the now-consolidated
current adapter to reject its own history. Later clean-CI lanes did not run.
The isolated checkout and failure evidence remain at
`/var/tmp/transit-ci-rb8z_6yk`. A replacement current-owner definition-rejection
proof and new committed-HEAD validation are tracked separately; the failed run
is not a clean pass.

### Consolidated storage definition rejection

`just test::growing` passes after replacing the obsolete legacy-adapter assertion.
A fresh current adapter reads valid genesis history. Separate disk-backed fixture
journals with a missing or foreign head definition reject through both `Store.read`
and `Engine.open`, before and after provider restart. Their tails and stored bytes
remain unchanged. The first replacement compared append-input ordering to Ursula's
canonical JSON and failed; the corrected proof captures the stored bytes before
rejection and compares them after, preserving the intended no-rewrite assertion.

The final write/recover/checkpoint/trim-recover phases take **115.883 / 3.918 /
6.575 / 3.734 s** with one resident page, 64 rows and 1011 catalog records before
the checkpoint. All existing root, mailbox, captured-view, grant, exact-receipt,
trim and missing-page checks remain. This focused pass does not turn the earlier
incomplete clean-CI run into a pass.

On the replacement definition, `just test::client-abi` and `just bindings::native`
also pass canonical signing, missing/foreign-definition refusal, seedless exact
recovery after host/store restart, current revocation, poisoned-read controls,
shared local codecs and six independently decoded query segments. Installed
language/browser cutover schedules and complete committed-HEAD CI remain separate.

### Shared signed Table mutation client

`TableMutationClient` now owns current metadata/SQL compilation, one-command
preparation, canonical save/restore, explicit submit, processed-input observation,
reference-bound status and bounded upload resumption. Package tests prove owned
saved bytes, required outer/nested definitions, canonical framing, and target or
signature rejection before touching the transport. The first test compile caught
a slice binding that should be `const`; correcting the binding preserves the
intentional mutation of its allocated bytes in the ownership test.

The expanded `just test::table-mutation` passes in **9.711 s**. It exercises the
shared client through real native commands, recreates each writer between stage
commands, and checks pending/processed input progress. The proxy removes the
accepted caller-send receipt, then the process exits and node/store restart.
The restored signed command returns the same admission position; only after that
receipt is reconciled and its original input processed does upload continue.
The separate accepted writer-commit receipt loss/restart proof remains intact.
Conflicting namespace preparation cannot overwrite the fixture's saved reference,
a busy active upload cannot admit a second begin, and policy denial prevents new
compilation. Cancelling a terminal denied request retains its original result.

The proxy counts **674 reads**, **25 successful mutation-send responses** and
**27 successful turn responses**, including exact retries. Bounds remain four
mutations, 256-byte values and eight resident authority pages. The frozen node
digest is `a511cb9f1f8996f93a94cdb795fece1d8cbdbb46bf2663e2fa2b034947362835`;
the proof digest is `5e45e18b7f74d9fc117093f41c78476d8cad741c4b386882f620c3066dd02c2e`.
This expanded schedule adds a second node/store restart, explicit stage progress
reads, failed preparations and duplicate cancellation, so its totals are not an
equivalent-workload comparison with the earlier admission-only proof.

Metadata acquisition requests at most six keys in one native batch. Replacing
a terminal active pointer needs one additional prior-status batch; immutable
feature support is cached, while current credentials, grants, source metadata
and policy are not. Saved retry submission performs no metadata read or new
signing. Supplied host/CLI/language SDK write integration remains outstanding.

### Consolidated service capability follow-up

The second committed-HEAD `just ci-clean`, at `775b4bc9`, passed core and the
corrected growing-storage proof, then failed in `test::growing-service`: its old
assertion expected Station and runtime bindings to be unavailable. The current
service advertises both. The focused `just test::growing-service` passes after
requiring those capabilities together with batched reads, retained versions and
worker rotation. It preserves signed reads/turns, current denial, exact retry,
maintenance faults, disk restart and quota/backlog checks. Station write/recover
takes **55.584 / 16.132 s**; the retained query publishes 41 rows / 21296 bytes
through write/seal/recover/publish/deliver phases. This is a focused pass; later
clean-CI lanes did not run. The failed checkout remains at
`/var/tmp/transit-ci-zzrnm6qv`.

### Supplied Table mutation writer

The explicit `table_writer` host role composes the same mutation admission owner
and requires an authorized initializer, an immutable stored configuration and
separate per-principal policy. Independent bytes cover configuration, initializer
commitment, policy changes and all twelve input rejection reasons. Package tests
cover the four-slot initialization boundary, changed configuration/resource,
unauthorized/stale policy changes, namespace conflicts, rollback, poisoned reads
and corrupt status. Rejected inputs have a retained disposition and do not
replace a request's terminal result.

`just test::table-mutation` passes in **12.481 s** using the actual supplied host,
including termination during upload, fresh fenced ownership, premature-apply
rejection, continued upload/application and activation-marker reuse refusal.
The caller reads a processed input's reference-bound rejection separately from
its mutation result. The first run exposed a missing fixture activation directory;
creating that owned directory fixes startup without changing host recovery gates.
All earlier caller-send and writer-commit receipt-loss/restart, atomicity,
conflicting retry, current grant/policy and duplicate-result schedules remain.

The expanded schedule records **1010 reads**, **30 successful mutation-send
responses** and **33 successful turn responses**, including retries. Bounds stay
at four mutations, 256-byte values and eight resident authority pages. The node
SHA256 is `a511cb9f1f8996f93a94cdb795fece1d8cbdbb46bf2663e2fa2b034947362835`,
the proof SHA256 is `af0313622dc0bd760d7684b42899e3fca22ae27ac109216358edfcc29e1294b7`,
and the host SHA256 is `2e620499a4df9b472cc8f52b90e8a9e0855cff8b062430e14515a1f1a0a9b0fe`.
These totals add host polling and rejection/recovery work; they are not a paired
performance comparison. CLI/language SDK mutation entry points and a combined
query-source/writer host remain outstanding.

### Main relational and verification integration

The SQL branch is rebased onto `5e0efd19`, retaining the new delivery simulation,
SDK administrative exact retries, disk-backed language-ring storage and actual
CPU-affinity reporting. Storage conflicts retain main's no-page-request/no-page-
creation gates and add direct current Store-read rejection. The service proof
requires Station/runtime support plus batching, retained versions and rotation.
The pre-rebase supplied-writer tree passes full `just check`, independent mutation
bytes, documentation and the verification catalog. Rebased committed-HEAD clean
qualification is a separate run; no unexecuted lane is reported as passed.

### Neutral Table mutation caller

The post-rebase supplied-host schedule passes at `8314f17b` in **12.407 s** with
1008 reads, the same node/proof/host digests as the preceding host run and unchanged
native bounds. Full clean CI at that committed revision is tracked separately.

`TableMutationBridge` adds owned neutral actions and results above the shared Zig
caller. Package tests match all six independently encoded commands, five request
variants and five stored phases. They preserve full-width namespaces, safe-counter
policy revision bounds, owned cells/strings and rejection before transport of
changed references, malformed saved commands and truncated references. An initial
test incorrectly gave policy revision the full u64 namespace range; the corrected
case uses its existing native safe-counter bound rather than widening the contract.

The real native proof now drives the supplied host through serialized neutral
compile/prepare/next/submit/observe/rejection/status actions. Compiled bytes and
opaque prepared text survive caller recreation and host replacement; premature
apply preserves upload status, terminal cancellation preserves the original result,
and current read revocation stops neutral status lookup. All earlier atomicity,
caller-send/writer-commit receipt loss, disk restart and fencing schedules remain.
The pass takes **12.347 s**, with **1063 reads**, **31 mutation-send responses**,
**34 turn responses**, two lost receipts, four mutations maximum and eight resident
authority pages. Its proof SHA256 is
`5c4d0ce1f6edea1c8faba49a8688012f75afea3e6eac10504e162cfcf7ef6e58`;
node and host digests remain those in the supplied-writer record. Extra metadata,
status and terminal-cancellation observations make this a different workload,
not a paired performance improvement. Package tests, independent wire fixtures
and documentation checks pass. Native ABI/port and installed SDK/CLI exposure
remain separate integration work.

### Mutation ABI and port callers

The explicit `station_table_mutation_create/call/destroy` API and
`mutation_client` port profile delegate to the neutral Zig bridge. Schemas and
all generated language resources are regenerated from public types. A structural
comparison confirms that existing exported signatures and all existing standalone
schemas remain unchanged; only HostConfig/HostRequest gain the new optional
profile/action, with three new mutation schemas. No existing wire or stored
meaning changes in this additive export.

Binding package tests pass current-target/signature validation before dispatch,
malformed recovery rejection, bounded handle overlap, unconfirmed transport
classification and buffers that outlive their client. The native schedule also
checks conflicting local/query/mutation profiles and read-query refusal of
mutation actions. The header generator initially needed the new opaque handle
name registered; generated declarations now include it in C and foreign resources.

`just test::table-mutation` passes in **16.044 s**. In addition to the earlier
native/host schedule, real C ABI and port callers each compile, stage and apply
an UPDATE, lose its accepted admission receipt, replace their handle/child, and
recover the identical saved command. Both read their original durable result,
and both stop after current native read revocation. Three caller receipts and one
writer-commit receipt are lost independently. The schedule records **1406 reads**,
**41 mutation-send responses** and **42 turn responses**, retaining four mutations,
256-byte values and eight resident authority pages. These additional callers and
faults expand the workload; the elapsed time is not a paired speedup comparison.

The port SHA256 is `85ca4859050fc68e0859c4a446464c488ee747b11e29c787b7e0fb15a6e2c436`
and library SHA256 is `b1bf78601f65df27a1038ee993fc8596ce0c770bb010a50905054a66e5dd603b`.
The node, proof and writer digests match the preceding neutral-caller record.
Actual idiomatic SDK callers, CLI integration and combined read/write source
composition remain separate boundaries; generated declarations alone do not
qualify them.

The final mutation tree also passes full `just check`, `just bindings::check`,
`just bindings::native`, documentation and the verification catalog. The broader
binding regression preserves local-codec/native-port parity, scoped controls,
poisoned reads, exact disk/host recovery, six independently decoded query segments,
current denial and materialization update/delete/reinsert behavior.

The separate committed-HEAD clean run at `8314f17b` passed core, growing authority,
service/maintenance and Station recovery, then exceeded the existing **180 s**
query-delivery deadline inside `test::growing-service`. The last recorded native
history position was 560 and commands were still succeeding; no assertion proved
incorrect results. This is an incomplete proof, not a pass or evidence that the
deadline is sufficient under shared-host contention. The failure checkout remains
`/var/tmp/transit-ci-n_3e42w_`. A focused `just test::query` rerun on that frozen
revision, after the binding regression finished, passed with the same binaries
and original deadline: write **7.550 s**, seal **11.852 s**, recovery **31.933 s**,
publication **3.586 s**, delivery **146.497 s**. It independently decoded 41 rows,
21,296 bytes and six IPC segments through exact retry and disk restarts during
staging, sealing, publication and partial consumption. The initial rerun stopped
before testing because Nix could not recreate a cached shell derivation; disabling
Nix's evaluation cache allowed the pinned bindings shell to start. This focused
pass does not convert the preceding incomplete clean run into a pass.

### Installed Python Table mutation callers

`just test::table-mutation --sdk python` passes with independently installed
0.2.0 wheels in a clean environment outside the checkout. Both public synchronous
and asynchronous callers compile an UPDATE, preserve opaque prepared bytes, lose
the admitted send receipt, close and recreate their caller, recover that exact
receipt, finish staging, and read the durable one-row result. Both stop status
disclosure after current native read revocation. Their exception adapters check
that uncertainty retains the exact original recovery bytes. The earlier native,
ABI, port and supplied-writer schedules remain in the same run.

The expanded schedule takes **22.645 s**, including **1.628 s** for installation.
The synchronous and asynchronous caller intervals take **2.455 s** and **2.444 s**;
they include caller creation, replacement, upload and result checks. The proxy
records **1791 reads**, **51 mutation-send responses**, **50 turn responses** and
six lost receipts (five caller sends plus one writer commit). The bounds remain
four mutations, 256-byte stored values and eight resident authority pages. Native
binary digests match the preceding ABI/port record. These are unpaired workload
measurements, not comparative SDK throughput claims.

An initial wrapper omitted Just's positional-arguments attribute, so its green
run exercised only native/port callers; it is excluded from Python evidence.
The corrected schedule prints its selected SDKs and per-caller completion.
Its first actual Python run exposed a test-adapter result-key mismatch; the
adapter now preserves the bridge's `observation` field. Both modes pass after
that correction. Shared native cases cover INSERT/UPDATE/DELETE; this installed
Python extension exercises UPDATE recovery, not an independent full SQL corpus.
The public Python API passes strict type checking across 21 source files, and
the complete repository `just check` passes. `bindings::python-test` owns
the installed mutation schedule, and `bindings::mutation-python` provides its
focused entry point. Other language mutation clients and the CLI remain separate
integration work.

The final `just bindings::mutation-python` rebuild/install/type-check rerun also
passes: **23.170 s**, **1777 reads**, unchanged send/turn/lost-receipt counts and
native digests, with **1.731 s** installation and **2.322/2.421 s** Python caller
intervals. Poll-dependent read counts and shared-host timings vary between runs.

### Installed TypeScript Table mutation caller

`just bindings::mutation-node` builds and installs the public/native packages
outside the checkout, passes strict TypeScript and formatting/lint checks, then
runs the same disk-backed mutation schedule through typed promise methods.
Its UPDATE uses namespace **18446744073709551615**, preserving the full uint64
through `bigint`, owned request/reference buffers, caller replacement and exact
admission retry. Current read revocation denies the original result afterward.
The caller's uncertainty object retains the original prepared text.

Seven boundary tests pass mutable-input/getter ownership, malformed saved text,
cross-realm targets, three unconfirmed receipt responses, a foreign status phase,
and missing/foreign contract definitions with otherwise matching v1 labels. The
shared Node Station port now checks its generated definition before caller work,
using the existing native capability owner. A version label alone never qualifies
a different native build. Generated schemas validate response variants at runtime;
semantic receipt validation also rejects position zero while retaining uncertainty.

The final focused schedule takes **22.768 s**, including **2.753 s** installation
and **3.796 s** for the installed Node caller interval. It records **1686 reads**,
**46 mutation-send responses**, **46 turn responses**, four lost caller receipts
and one lost writer-commit receipt. The four-mutation, 256-byte-value and
eight-resident-page bounds and native binary digests match the preceding ABI
record. The earlier installed trial took 23.433 s with 1680 reads; these unpaired
runs do not establish a performance improvement. The first focused task stopped
on Markdown formatting before its proof; the formatted guide and complete rerun
pass. The verification catalog and local documentation links pass.

`bindings::node-sdk-test` owns the installed mutation schedule, and the ordinary
Node checks include its runtime boundary tests. The installed mutation extension
exercises UPDATE; the shared native fixture remains the independent
INSERT/UPDATE/DELETE and rollback oracle. Remaining language adapters, CLI
integration and read-query/writer composition remain separate work.

The broader `just bindings::node-sdk-test` also passes with the shared definition
check: raw-client owned I/O and revoked exact retry; runner scope/gates, poisoned
reads, fencing/expiry, exact disk/host recovery, retained Tables and six owned IPC
segments; ordinary installed HTTP (**76.74 s**) and RPC (**77.52 s**) with staged
recovery, binary TLS, current denial and authenticated disposal/followup. Its
final mutation rerun takes **22.589 s** with 1685 reads and unchanged send/turn/
fault counts and native digests. No skipped case is counted as passed.

The next committed-HEAD `just ci-clean`, at
`d5f909864d11025849c76da28b1c9c48d2745b16`, also exceeded the unchanged **180 s**
query-delivery deadline in `test::growing-service`. Core, growing authority,
signed service/maintenance and Station recovery completed first. The failed
service task took 452.48 s; later lanes did not run. The retained clean checkout
is `/var/tmp/transit-ci-ljgt0r26`. This is incomplete clean evidence for the
Python/TypeScript checkpoint, not qualification of subsequent Ruby/Rust commits.
No timeout or authority bound was relaxed.

### Installed Ruby Table mutation caller

`just bindings::mutation-ruby` rebuilds and installs the public/native gems in
an external consumer, checks Ruby syntax, and passes the shared native schedule.
Typed value constructors copy and freeze request/reference bytes; the consumer
mutates the original strings and verifies that the saved request is unchanged.
The UPDATE uses namespace **9223372036854775825**, survives a lost admission
receipt and caller replacement, recovers the exact original send, observes the
durable one-row result, and stops disclosure after current read revocation.
The native ABI, port and Ruby callers also reject a changed complete request
commitment before preparing a valid stage. No adapter reconstructs that identity.

The final focused run takes **19.970 s**, including **1.810 s** installation and
**2.325 s** for the Ruby caller interval. It records **1592 reads**, **46 send
responses**, **46 turn responses**, four lost caller receipts and one lost writer
receipt. Four mutations, 256-byte stored values, eight resident authority pages
and all five native artifact digests match the ABI/port record. The initial
installed trial before the altered-commitment case took 20.861 s with 1617 reads.
These are unpaired shared-host measurements with poll-dependent counts; no
comparative throughput improvement is claimed. The installed extension exercises
UPDATE recovery; shared native cases cover INSERT/UPDATE/DELETE and rollback.

Block-based acquisition reuses the existing all-interrupt mask so its ensure
clause owns worker/child cleanup before caller interruption can arrive. The port
uses the existing generated definition and action/result validation. The ordinary
Ruby SDK task now includes the mutation schedule; this focused evidence does not
claim that the entire Ruby runner/connector regression was rerun for this additive
adapter. CLI and seven other typed language mutation clients remain outstanding.

### Installed Rust Table mutation caller

`just bindings::mutation-rust` builds the public/native crates and an external
consumer without source-checkout artifact overrides. The installed blocking
client uses namespace **9223372036854775826**, rejects an altered full request
commitment, preserves the borrowed prepared command across receipt loss, replaces
its native caller and recovers the identical admitted send. It observes the
one-row UPDATE result, then stops disclosure after current native read revocation.
A separate compiler check rejects overlapping mutable borrows of the client.
The executable runs after its consumer source, vendor directory and build outputs
are removed, so its embedded native dependency owns execution.

The focused schedule passes in **30.939 s**, including **12.434 s** for external
compilation/installation and **2.311 s** for the Rust caller interval. It records
**1587 reads**, **46 send responses**, **46 turn responses**, four lost caller
receipts and one lost writer receipt. Four mutations, 256-byte stored values,
eight resident authority pages and all five native artifact digests match the
ABI/port record. These unpaired measurements include compilation and polling;
they do not establish comparative SDK throughput. This installed extension
exercises UPDATE recovery; shared native cases cover INSERT/UPDATE/DELETE and
rollback.

The first installed attempt stopped at a test-only lockfile equality assertion
before mutation execution: Cargo pruned the unused optional Arrow dependency
graph. No registry package version or checksum changed or was added. The consumer
now requires every retained registry identity to match the packaged lock, rejects
an unexpected Arrow dependency and builds with `--locked --offline` after that
check. A source development check initially lacked embedded native artifacts;
selecting the documented local native-directory override allowed it to pass.
Neither initial failure is counted as mutation evidence.

The ordinary Rust SDK task now includes this schedule. This focused result does
not claim a rerun of the entire Rust runner/connector regression. CLI and six
other typed language mutation clients remain outstanding.

### Installed C and C++ Table mutation callers

`just bindings::mutation-c` rebuilds the public/native archives and compiles C11
and C++17 consumers outside the checkout using installed pkg-config discovery.
Their UPDATE namespaces are **9223372036854775827** and **9223372036854775828**.
Each rejects a changed complete request commitment, replaces its caller after an
accepted-but-lost receipt, retries the original saved bytes, observes application
and stops disclosure after current read revocation. Imports copy caller buffers;
the consumers overwrite those buffers and verify unchanged compiled/prepared
values. Saved prepared commands remain readable after native client close. C
failure outputs clear, and C++ client copying rejects during compilation.

The focused schedule passes in **24.933 s**, including **4.196 s** for installed
consumer compilation and **2.214/2.245 s** for the C/C++ caller intervals. It
records **1768 reads**, **51 send responses**, **50 turn responses**, five lost
caller receipts and one lost writer receipt. Four mutations, 256-byte stored
values, eight resident authority pages and all five native artifact digests match
the ABI/port record. The command ran with CPU affinity 2–47, separate from the
concurrent clean run's first allowed CPU. Timings and polling counts are unpaired
observations, not comparative throughput claims. The installed extension exercises
UPDATE; shared native cases remain the INSERT/UPDATE/DELETE and rollback oracle.

The ordinary C/C++ SDK task includes the mutation schedule. Java, .NET, Erlang,
Elixir and CLI mutation clients remain separate implementation boundaries.

The C/C++ tree passes full `just check`, including native contract drift, unit
checks, the verification catalog, frontend checks and documentation build. The
broader installed runner/connector regression is recorded separately when complete.

The broader `just bindings::c-sdk-test` also passes after loading the added native
mutation entry points through the shared C bridge. Both installed raw clients
preserve owned I/O, exact seedless recovery and current denial. Both Station
runners preserve scope/gates, callback errors, poisoned reads, fencing/expiry,
exact disk/host recovery, retained Tables and six owned IPC segments. Installed
C/C++ HTTP schedules pass in **75.51/78.73 s**, and gRPC in **79.47/86.94 s**,
including staged recovery, binary TLS, current denial and authenticated disposal
and followup. The final mutation rerun passes in **24.968 s** with 1776 reads,
unchanged send/turn/fault counts and native artifact digests. No skipped case is
counted as passed. This working-tree regression is separate from committed-HEAD
clean qualification.

### Installed Java Table mutation caller

`just bindings::mutation-java` builds the public/native JARs with the pinned Java
21 compiler, then compiles an external consumer using `-Xlint:all -Werror`.
Immutable values retain full-width namespace **9223372036854775829**. The caller
rejects a changed full request commitment, preserves owned input/getter copies,
replaces its port/worker after receipt loss, recovers the exact admitted send,
observes the one-row result and stops status disclosure after current native
read revocation. Saved prepared bytes remain unchanged on success or uncertainty.
Generated request/result schemas and the existing bounded worker remain shared.

The focused schedule passes in **19.824 s**, including **0.936 s** for installed
consumer compilation and **2.964 s** for the Java caller interval. It records
**1628 reads**, **46 send responses**, **46 turn responses**, four lost caller
receipts and one lost writer receipt. Four mutations, 256-byte stored values,
eight resident authority pages and all five native artifact digests match the
ABI/port record. The command ran on allowed CPUs 3–47. These unpaired shared-host
measurements do not establish comparative throughput; this installed extension
exercises UPDATE, while native cases cover INSERT/UPDATE/DELETE and rollback.

The first consumer compilation stopped on missing optional Error Prone annotations
referenced by Gson's `JsonParser` class. Using the same `Gson.fromJson` test-frame
reader as the existing installed consumers resolves that warning without adding
dependencies or relaxing lint. This compile-only failure is not mutation evidence.
The ordinary Java SDK task now includes the schedule; no full Java runner/connector
regression rerun is claimed for this additive adapter. .NET, Erlang, Elixir and
CLI mutation callers remain outstanding.

The Java increment passes full `just check`, including generated-contract drift,
native unit/CLI checks, the verification catalog, frontend checks and the
documentation build. Its installed consumer passes strict Java 21 compilation.

### Installed .NET Table mutation caller

`just bindings::mutation-dotnet` builds the public/native NuGet packages and
restores an external .NET 8 consumer from only those exact local artifacts.
Compilation treats warnings as errors. The executable runs after its source and
restore cache are removed, without a checkout native-library override. Immutable
values retain namespace **9223372036854775830**, copy input/output arrays and
expose read-only column names. The caller rejects a changed request commitment,
replaces its worker after receipt loss, recovers the exact admitted send, observes
the one-row result and rejects current status disclosure after read revocation.
Prepared bytes survive both successful and uncertain submission unchanged.

The focused schedule passes in **21.404 s**, including **2.577 s** for installed
consumer restore/compilation and **2.560 s** for the .NET caller interval. It
records **1598 reads**, **46 send responses**, **46 turn responses**, four lost
caller receipts and one lost writer receipt. Four mutations, 256-byte stored
values, eight resident authority pages and all five native digests match the
ABI/port record. The command ran on allowed CPUs 2–47. These unpaired shared-host
measurements do not establish comparative throughput. The installed extension
exercises UPDATE; native cases cover INSERT/UPDATE/DELETE and rollback.

The adapter uses the existing bounded worker's cancellation and joined disposal
semantics. This schedule observes asynchronous disposal and caller replacement;
it does not independently inject cancellation into every mutation method. The
ordinary .NET SDK task now includes the schedule. No full .NET runner/connector
regression rerun is claimed for this additive adapter. Erlang, Elixir and CLI
mutation callers remain outstanding.

The .NET increment passes full `just check`, including generated-contract drift,
native unit/CLI checks, the verification catalog, frontend checks and the
documentation build.

### Installed Erlang and Elixir Table mutation callers

`just bindings::mutation-beam` builds separate public/native OTP applications,
checks Elixir formatting and compiles external consumers with warnings as errors.
The callers run after their source is removed, without a checkout native-host
override. Erlang records and Elixir structs preserve immutable binaries and
full-width namespaces **9223372036854775831** and **9223372036854775832**.
Both reject changed request commitments, retain the original prepared value in
uncertain results, replace their caller after receipt loss, recover the exact
admitted send and observe the one-row result. Saved values remain readable after
close; current read revocation denies status disclosure. Generated validation
and the existing bounded worker/port own every crossing.

The focused schedule passes in **23.190 s**, including **2.151 s** for installed
consumer compilation and **2.462 / 2.610 s** for the Erlang/Elixir caller intervals.
It records **1790 reads**, **51 send responses**, **50 turn responses**, five lost
caller receipts and one lost writer receipt. Four mutations, 256-byte stored
values, eight resident authority pages and all five native digests match the
ABI/port record. The command ran on allowed CPUs 2–47. These unpaired shared-host
measurements do not establish comparative throughput. Installed extensions
exercise UPDATE; native cases cover INSERT/UPDATE/DELETE and rollback.

The ordinary BEAM SDK task includes both schedules. No full BEAM runner/connector
regression rerun or new process-death injection is claimed for these adapters;
they reuse the existing worker's ownership and joined cleanup. Ten language SDKs
now expose the bounded mutation profile. CLI composition, broader SQL operations
and post-cutover inspection qualification remain outstanding.

The BEAM increment passes full `just check`, including generated-contract drift,
native unit/CLI checks, the verification catalog, frontend checks and the
documentation build. The installed consumers pass Erlang and Elixir compilation
with warnings as errors.

### Standards-main rebase and clean CI boundary

The SQL branch rebases through main `f481f2b9`, including `c50ee96a`'s standards,
multi-model and historical-schema analysis. Runtime, fixtures, generated contracts
and SDK source remain byte-for-byte unchanged by this rebase. The conflicts were
the roadmap index and the independently added M38: main's standards/branching M38
is preserved, and the SQL continuation becomes M39 at that checkpoint (now
[SQL and dataflows](../../roadmap/14-sql-and-dataflows.md) after inserting the type-system prerequisite). Original author and committer
dates are preserved by `git rebase --committer-date-is-author-date`.

The committed clean run at pre-rebase Rust checkpoint `0b680b71` did not finish.
It passed core and the growing-service schedule in **428.16 s**, including query
delivery in **148.517 s** under its unchanged 180-second bound. Public query,
publication, native mutation, HTTP/gRPC libraries/transport/server and Flight
metadata also passed. The ordinary gRPC worker proof passed in **736.96 s**
(**726.53 s** excluding compilation), with nine sends and eight applications.

`test::grpc-faults` then failed after **402.84 s**, after its preparation,
dispatch, completion and observation recovery cases. During preparation of the
second finite-lifetime exchange, an accepted send was followed by a native read
returning HTTP 503 `DeadlineUncertain`, surfaced as `AuthorityUnavailable`.
This is in the scenario that provisions a 60-second work cutoff before staging
two exchanges; it did not reach the blocked-peer/control assertions. The log
does not establish a generic transport outage. Deadlines and authority gates
remain unchanged. The retained checkout is `/var/tmp/transit-ci-zlmded5l`, with
the command log at `/tmp/transit-sql-rust-ci-clean.log`. Later suite tasks did
not run. This failure is not a pass and the frozen checkpoint does not qualify
the later C/C++, Java, .NET or BEAM mutation adapters.

A separate `just test::grpc-faults` rerun in that same frozen checkout passes in
**191.38 s** excluding compilation, on allowed CPUs 2–47. It covers all four
recovery boundaries, current dispatch revocation, the work cutoff, forged
observation, blocked-peer closure and retirement. It records five sends and five
applications, an 8 MiB hot budget, and 402 cold objects totaling 40,130,309 bytes.
The log is `/tmp/transit-sql-rust-frozen-grpc-faults.log`. This focused pass does
not complete the failed full clean run or qualify later code.

### Explicit CLI Table mutation caller

`just test::table-mutation` now includes the real `transit mutate` executable in
the native/port fault schedule. Every command runs in a fresh process. The CLI
compiles UPDATE with namespace **9223372036854775833**, saves new private 0600
artifacts and refuses an existing output path without replacing its bytes.
Altered commitments reject. After an accepted-but-lost receipt, another process
locates the original prepared file and recovers the same receipt. Observation,
separate input rejection and durable status remain distinct. Explicit apply
before sealing rejects; cancellation after application preserves the terminal
result. Current read revocation denies status disclosure. Input artifact bytes
remain unchanged on success and uncertainty.

The schedule passes in **19.383 s**, with **1657 reads**, **48 send responses**,
**48 turn responses**, four lost caller receipts and one lost writer receipt.
Native, port and CLI intervals are **1.625 / 1.848 / 2.999 s**. Four mutations,
256-byte stored values, eight resident authority pages and the five native
artifact digests match the ABI/port record. The CLI ReleaseSafe digest is
`9c82e91ef5180c1ce6fde4e578262b03ed65a1150f91fb3a09f536a55629a0bb`.
Commands ran on allowed CPUs 2–47. These unpaired shared-host measurements are
not comparative throughput evidence. The CLI extension exercises UPDATE;
native cases cover INSERT/DELETE/rollback. This does not establish combined
read/write sessions or a power-loss proof for local artifact persistence.

`just test::cli-diagnostics` passes **237 real-command cases**, including offline
mutation help/capabilities, strict options and numeric bounds, version and URL
validation, and malformed local artifacts rejecting before credential loading.
The log is `/tmp/transit-sql-cli-mutation-diagnostics.log`; the mutation schedule
is `/tmp/transit-sql-cli-mutation-proof.log`.

After tightening the test adapter to require a CLI-created prepared artifact
instead of permitting a reconstructed fallback file, the schedule passes again
in **18.423 s**, with **1653 reads**, the same 48 send/turn responses, lost-receipt
counts, bounds and artifact digests. Caller intervals are **1.575 / 1.800 /
2.742 s**. The log is `/tmp/transit-sql-cli-mutation-final.log`.

The CLI increment passes full `just check`, including generated-contract drift,
native unit/CLI checks, the verification catalog, frontend checks and the
documentation build. The log is `/tmp/transit-sql-cli-mutation-check.log`.

### CLI checkpoint clean validation

Committed `42325495` ran `just ci-clean --lane core`. Foundation checks,
properties, simulation, independent package builds, ABI, Station and disk
storage recovery passed. The service proof failed at its first worker Table
turn after an accepted view: HTTP 503 `AuthorityUnavailable` replaced the
expected success (`tests/service.py:146`). Later core tasks did not run. No
deadline or authority bound was relaxed. The checkout remains at
`/var/tmp/transit-ci-66hrmfd0/src`; the log is
`/tmp/transit-sql-cli-ci-clean.log`. A separate `just test::service` in that
unchanged frozen checkout passes, including scoped revocation, worker fencing,
disk recovery, retirement/trim and uncertain dispatch closure/replay. Its log is
`/tmp/transit-sql-cli-frozen-service.log`. This focused pass does not complete
the failed clean lane.

### Publication domains and coordinated caller cutover

The current native definition is
`2577b1247a78a2f8a3eae59b3b36a286fedf9836759d19325edd9b3318b5bad5`.
Publication keys include a required domain; SPF1 references are 72 bytes.
This separates query results from mutation requests with the same full-width
namespace and record ID. Native SDK publication actions and caller-staged
HTTP/RPC/Document bodies use the application domain. Generated definitions,
neutral resources, signing fixtures and all ten SDK reference validators change
together. Earlier proof entries retain their original definition and evidence.

Full `just check` passes, including contract drift, independent wire fixtures,
237 CLI diagnostics, frontend checks and the documentation build. After adding
the index-cache isolation regression, `just test::unit` passes again. Unit
schedules cover independent budgets/content/cleanup/cursors at equal full-width
IDs, missing/old-length references, upload-marker retargeting, typed domain
rejection before resource reads and a cached node that cannot conceal a missing
chunk in another domain. Logs are
`/tmp/transit-sql-publication-domains-check.log` and
`/tmp/transit-sql-publication-domains-unit-final.log`.

`just test::publication` passes with a 64 KiB record and 41 additional retained
records, four killed workers, exact append/publication/cleanup retries and
one-page recovery. Stage/seal/publish/cleanup/finish intervals are
**33.816 / 2.926 / 20.478 / 14.006 / 87.795 s**. It records **2447 reads** and
**309 turns**, at most four mutations and 256-byte values. The record's logical
key/value size is **72579 bytes**, with **59 bytes** per domain/namespace
budget. The first attempt exposed an outdated fault-injector key offset, now
corrected. The next attempt failed on an expired-view read with HTTP 503
`DeadlineUncertain` surfaced as `AuthorityUnavailable`, instead of the expected
`StateViewExpired` rejection. An unchanged rerun passed all phases; this is
not a deadline reliability guarantee. Logs are
`/tmp/transit-sql-publication-domains-native.log` and
`/tmp/transit-sql-publication-domains-native-rerun.log`.

All SDK package builds pass. `just test::table-mutation --sdk python --sdk node
--sdk rust --sdk ruby --sdk c --sdk cpp --sdk java --sdk dotnet --sdk erlang
--sdk elixir` passes native/port/CLI and every installed language caller,
including both Python schedules. The native case still covers INSERT/UPDATE/
DELETE and rollback; installed extensions cover UPDATE recovery. It completes
in **78.473 s**, with **3859 reads**, **103 send responses**, **92 turn responses**,
15 lost caller receipts and one lost writer receipt. Four mutations, 256-byte
values and eight resident pages remain the bounds. SDK installation takes
**29.975 s**. Caller intervals range from **1.654 s** (native) to **3.841 s**
(Node); these expanded, unpaired intervals do not establish comparative
throughput. The log is `/tmp/transit-sql-publication-domains-mutations.log`.
The proof freezes and hashes its ReleaseSafe artifacts before the schedule:

| Artifact       | SHA-256                                                            |
| -------------- | ------------------------------------------------------------------ |
| Node           | `5329fb4df7e1435d79bb3145e43330011f1cbdd6e44165d380a46ca51bd36f26` |
| Mutation proof | `0c78c1dbf03eec1f793f6dfb89ed9bd53b719e1cca3efcc4a93ce505c1a4f264` |
| Supplied host  | `dcc9d8410d9e42d896c54561b589353079a177c7fdf37f2976a4827481e9ebef` |
| Native port    | `e27d4229e22812c09e74bfcec9224231cee323d7d596f04ea1d44e7752551196` |
| Shared library | `946c36f43c9736e6905309bf21ed1374bdb858f740360c866f87b1e012753992` |
| CLI            | `34f72173cd1b2338e2756f7c1040852a055999c6e272f0540c72e044da9c5e28` |

The domain prerequisite does not enable a combined query/writer host. Separate
read/write policies, bounded initialization and interleaved snapshot/mutation
proofs remain M36 work. Query and other owner recovery qualifications are
recorded separately from the mutation schedule; it does not prove them.

`just test::build` compiles all application and integration entry points with the
required domains, including HTTP request readers and the application proof.
`just test::application` passes signed publication, exact append/final receipt
recovery, three worker kills, disk restart with one resident page and current
policy/resource denial. Its stage/seal/publish/finish intervals are **0.956 /
1.058 / 0.507 / 0.817 s**, with **195 reads** and **20 turns**, at most four
mutations and 256-byte values. The independent fault selector now checks the
application-definition domain and the new record offset. Logs are
`/tmp/transit-sql-publication-domains-build.log` and
`/tmp/transit-sql-publication-domains-owners-final.log`.

`just test::reactive-refresh` passes in **70.95 s**, including two shared-principal
views, one active admission, exact lost follow receipt, worker replacement,
full-width identities and entry-read denial while metadata remains readable.
An initial run timed out because the independent UQU1 decoder still selected
the old phase offset; the corrected decoder selects the phase after the 72-byte
reference. The successful log is
`/tmp/transit-sql-publication-domains-refresh-document.log`.

The separate clean bindings run at pre-cutover `f6698e0c` has passed Python,
Node, Rust, Ruby and C/C++ complete SDK regression tasks in **594.61 / 714.73 /
795.18 / 467.73 / 1018.21 s**, respectively. It continues with Java and later
tasks in `/var/tmp/transit-ci-aupu5a9d/src`. These completed tasks qualify that
frozen definition only; neither the unfinished lane nor these earlier runtime
artifacts qualify the publication-domain cutover. The log is
`/tmp/transit-sql-ten-sdk-ci-clean.log`.

`just test::unified-query -Doptimize=ReleaseSafe
-Dunified-sdk=python,node,ruby,rust,c,cpp,java,dotnet,erlang,elixir` passes all
three source schedules on the new definition. Each agrees on SQL inspection
across thirteen enabled native/port/SDK caller variants, retries the frozen
upload, restarts both workers, node and disk store after segment staging, reads
verified results, enforces prefix revocation and checks released source pins.
Each installed SDK also runs independent Arrow/schema/cell-state codec cases.

| Source   | Rows / segments / IPC bytes | Resident pages | Schedule seconds |
| -------- | --------------------------- | -------------- | ---------------- |
| KV       | 41 / 6 / 13584              | 8              | 139.07           |
| Table    | 41 / 6 / 13584              | 8              | 147.78           |
| Document | 12 / 2 / 9880               | 64             | 431.70           |

The source intervals include isolated SDK installation and provisioning; they
are not query-latency or cross-source performance comparisons. Every schedule
uses an 8 MiB hot-store budget with persisted cold objects. The log is
`/tmp/transit-sql-publication-domains-query.log`. Shell/Board/browser options
were not selected by this run.

`just test::http-worker` passes disk recovery, exact native retry, credential-free
replay, cleanup, explicit/public followups and disposal, caller termination,
name rebinding and partial-capture loss: **16 sends**, **8 remote applications**,
**2 cancellation requests**, **526.93 s** excluding compilation. Its 8 MiB hot
store leaves **1087 cold objects / 129751880 object-store bytes**. The log is
`/tmp/transit-sql-publication-domains-http.log`. Final `just check-core` also
passes after the owner and test-adapter corrections; its log is
`/tmp/transit-sql-publication-domains-core-final.log`.

`just test::document` passes staged index, acceptance, checkpoint and terminal
cleanup recovery, with exact lost receipts at all four boundaries. Its independent
fault selector uses the Document publication domain and new key offsets.
Stage/accept/checkpoint/finish take **6.394 / 56.199 / 89.802 / 209.724 s**;
the final phase recovers with one resident authority page. It records **8984
reads**, **361 turns**, three killed workers, at most four mutations and 256-byte
values. The 8 MiB hot store leaves **460 cold objects / 43721160 bytes**. The
log is `/tmp/transit-sql-publication-domains-refresh-document.log`.

The committed-HEAD clean core run at `fd929ddc` passed foundation checks,
properties, simulation, codecs, deployment/telemetry, independent package builds
and compute. It then failed in the raw client ABI's signing vectors: the SDK
operation fixture's canonical definition had changed but its expected digest
and signature were stale. This is a fixture defect, not a passing ABI proof.
Later core tasks did not run. The source/log evidence is retained at
`/var/tmp/transit-ci-uwms4hww/src` and
`/tmp/transit-sql-publication-domains-ci-clean.log`.

The two SDK operation digests and Ed25519 signatures are regenerated from the
fixture's public test seed using independent SHA-256 and OpenSSL signing.
The foundation verification check now checks their definition, canonical JSON
and digest before native builds. `just test::client-abi` then passes standalone
port checks, canonical signatures, full-width growing identities, disk/host
restart, exact uncertain recovery, current revocation and malformed replies.
The log is `/tmp/transit-sql-publication-domains-client-abi.log`. This focused
pass does not complete the earlier failed clean lane.

After the fixture correction, **`just ci-clean --lane core` passes at committed
`79b648b2`** without inherited workspace build outputs. All core tasks complete,
including foundation/CLI checks (**74.24 s**), properties/simulation, independent
package builds (**136.52 s**), raw client ABI (**6.32 s**), Station (**149.86 s**),
disk storage (**390.85 s**), signed service (**64.94 s**), runtime upgrade,
runnable callers (**22.81 s**), inspection (**7.50 s**) and state (**17.61 s**).
The readiness write takes **241.79 s** within the existing fixture bound. The
log is `/tmp/transit-sql-publication-domains-ci-clean-fixed.log`; completion
evidence is `.cache/ci/clean/79b648b2c3ed-transit-ci-vz30niqm`. This is a complete
core-lane pass, not a full-suite pass.

`just test::unified-ingress table` and `just test::unified-ingress kv` pass the
actual SQL shell, generated Board client, concurrent Board instances and browser
worksheet on this definition. They preserve frozen signed retries, separate
inspection/query grants, current prefix denial, complete results, retirement and
draft/view separation. Table also proves finite Live draft budgets and exact
saved recovery. The full source schedules take **212.76 / 177.37 s**, each with
41 rows, six IPC segments and eight resident authority pages. Two Board instances
use **42582016 / 40566784 bytes RSS** in the respective samples. The Table draft
budget schedule takes **17.25 s**. The log is
`/tmp/transit-sql-publication-domains-ingress-rerun.log`. Document ingress also
passes: **12 rows / 2 segments / 9880 bytes**, 64 resident pages, **501.78 s**
including provisioning, and **45400064 bytes** for the two-Board RSS sample.
Its independent browser checks cover SQL inspection, exact uncertain retry,
current denial and provenance. The first invocation failed before execution
on a missing cached Nix shell derivation. Disabling the Nix evaluation cache
recreates the pinned shell; no toolchain or lockfile changes are involved.

The older clean bindings lane at `f6698e0c` finishes the individual Java,
.NET and BEAM suites in **506.37 / 480.87 / 1173.37 s**. All selected language
suites pass at that earlier definition. Cross-language `bindings::sdk-interop`
then fails after **298.97 s**: MinIO returns HTTP 507 `XMinioStorageFull`, Ursula
cannot stage pages and the exact delivery retry reaches its existing deadline
with `AuthorityUnavailable`. This is a failed lane; later tasks did not run.
The checkout and evidence remain at `/var/tmp/transit-ci-aupu5a9d` and
`/tmp/transit-sql-ten-sdk-ci-clean.log`. Only ignored compiler caches in other
inactive proof clones are removed to recover disk capacity; retained source and
failure logs remain. These older language passes do not qualify the current
publication-domain definition.

After restoring disk capacity, the unchanged frozen-checkout
`just bindings::sdk-interop` rerun passes all **ten different-language pairs**
in **462.5 s**, including isolated consumer installation, lost receipts, worker
restart, typed Table/query results and owned IPC. Its log is
`/tmp/transit-sql-ten-sdk-interop-rerun.log`. This focused pass does not complete
the failed bindings lane or qualify the current definition.

### Combined Table owner component checks

`TableQueryWriter`'s independent configuration/state/control vectors and five
component schedules pass with the pinned compiler. They model four-mutation
initialization phases, replacement of the in-memory owner, duplicate and forged
continuations, early ingress, independent policy revisions, whole-proposal
rollback and poisoned reads. These in-memory tests are not native durability
evidence. `just check-core` passes with the supplied `table_query_writer` role.

The existing `just test::table-mutation` native/port/CLI schedule also passes
after extracting the shared two-write declaration helper: **19.287 s**, **1661
reads**, **48 turns**, four lost caller receipts plus one lost writer receipt,
eight resident authority pages, four mutations and 256-byte values. This proves
the existing standalone host still recovers; it does not yet prove the new
combined host's two-turn or interleaved query/mutation schedule. Logs are
`/tmp/transit-sql-combined-table-unit.log` and
`/tmp/transit-sql-combined-table-check.log`.

`just test::table-query-writer` now passes against the actual supplied host,
disk-backed Ursula and public ABI/CLI callers. It loses each initialization
commit's receipt, kills the worker, restarts node/storage, recovers the original
signed commit, and requires fresh ownership while refusing activation reuse.
The staged phase has neither initial policy; the ready phase has both. Repeated
initialization leaves their revisions unchanged.

The schedule admits a durable query, pauses its self continuation, opens an
interactive console snapshot, then commits a CLI UPDATE using the durable
query's **same numeric publication namespace**. Both earlier snapshots contain
the old row; subsequent durable and interactive queries contain the new row.
Query-policy revocation prevents old-result disclosure while separately
authorized mutations still succeed. Mutation-policy revocation rejects new
mutations while new queries succeed. Native read revocation finally prevents
disclosure. Independent PyArrow decoding verifies the complete typed cell
envelopes and values.

The clean attempt at `7f2ef35f` exposed a synchronization problem in that fixture:
it held an interactive snapshot read while performing the entire CLI mutation
upload, seal and apply. The console keeps its ordinary five-second request
timeout; the extra setup exceeded it. The fixture now stages and seals before
opening the console snapshot, freezes the final apply command, and holds the
snapshot read only until that apply input is processed. It checks the applied
outcome, affected row and original input separately, then compares both retained
cuts and both later queries. `snapshot_pause_seconds` records the harness's final
apply interval. Workload rows, numeric namespace collision, request deadlines,
resident bounds and recovery/policy assertions remain unchanged. The focused
rerun reaches all retained/latest query assertions, then fails in later policy
progress polling on `StaleStateResource`: that poll opened a Table-policy view
while the turn being observed could change its resource revision. The progress
probe now reads only the current process input. Separate phase, policy and row
assertions still check their owning state; no rejection is swallowed or retried.
The first focused log is `/tmp/transit-sql-combined-snapshot-final-apply.log`.

With both fixture corrections, `just test::table-query-writer` passes in
**106.683 s**, with **5001 reads**, **70 turn responses**, both recovered
initialization receipts and a **1.085 s** final-apply pause. Four mutations,
256-byte values, eight authority pages, and the five-second console deadline
remain unchanged. The log is `/tmp/transit-sql-combined-snapshot-progress.log`.
This run covers native/CLI callers; it does not expand installed SDK coverage.
A new committed-head clean growth run is still required; neither earlier failed
run is reclassified as a pass.

The schedule takes **54.355 s**, including provisioning/recovery, with **5303
reads**, **70 accepted turn responses**, two recovered initialization receipts,
at most four mutations, 256-byte values and eight resident authority pages.
It uses an 8 MiB hot store with disk-backed cold storage. Read counts include
10 ms worker polling and the fixture's explicit one-output delivery scans;
this is not a query latency or operator throughput benchmark. The log is
`/tmp/transit-sql-combined-table-cli-leases.log`. ReleaseSafe binary SHA-256 values:

| Binary                 | SHA-256                                                            |
| ---------------------- | ------------------------------------------------------------------ |
| Node                   | `5329fb4df7e1435d79bb3145e43330011f1cbdd6e44165d380a46ca51bd36f26` |
| Query host             | `12abd330c24290badb25df477fe5133613a726c46394e702b6525ce7d872c1a6` |
| Proof                  | `f59d9965cc31aa9aeddeaf14ce3052a600a5b1fa99c3ab8bcf286075c5524380` |
| Shared Station library | `946c36f43c9736e6905309bf21ed1374bdb858f740360c866f87b1e012753992` |
| CLI                    | `34f72173cd1b2338e2756f7c1040852a055999c6e272f0540c72e044da9c5e28` |

Earlier attempts exposed fixture defects: its delivery scan failed to reacquire
an expired read, its first result assertion expected flat values instead of the
shared Arrow cell envelopes, and its command runner expected JSON from a void
revocation command. These attempts remain failures in
`/tmp/transit-sql-combined-table-native{,-rerun,-final}.log`; correcting them did
not change the combined owner's implementation or relax its bounds. Full
`just check` also passes, including frontend validation/tests and the documentation
site build (`/tmp/transit-sql-combined-table-full-check.log`). The new native
schedule is registered in the growth lane; it is separate from a committed-HEAD
clean run and from the installed SDK matrix.

The optional combined-host mutation SDK matrix also passes:
`just test::table-query-writer --sdk python --sdk node --sdk rust --sdk ruby
--sdk c --sdk cpp --sdk java --sdk dotnet --sdk erlang --sdk elixir`.
All ten installed SDKs (eleven caller variants with Python sync/async) resume
the exact saved command after losing an admitted send receipt and replacing the
caller, then observe one applied full-width-namespace UPDATE. Current native
read revocation prevents each caller from disclosing its earlier status. The
same run includes the initialization and durable/interactive CLI snapshot cases
above. Query result reads here use the public native ABI and console; installed
query SDK source coverage is recorded in the preceding query matrix.

This larger schedule takes **132.498 s**, including **29.646 s** isolated SDK
installation, **8736 reads**, **114 accepted turn responses** and eleven lost
SDK admission receipts in addition to the two initialization receipts. Caller
intervals span **2.894–4.279 s** and include upload, deliberate failure, caller
replacement and status checks; they are not statement execution timings. The
four-mutation, 256-byte and eight-page bounds hold. Frozen native binary hashes
match the table above. The log is `/tmp/transit-sql-combined-table-sdks.log`.

**`just ci-clean --lane core` passes at committed `a3c40a0d`** in a fresh
checkout without inherited build outputs. It completes foundation checks
(**68.31 s**), properties/simulation, independent package builds (**137.49 s**),
client ABI (**6.20 s**), Station (**147.94 s**), disk storage (**212.77 s**),
signed service (**44.19 s**), runtime upgrade (**4.94 s**), callers (**16.99 s**),
inspection (**4.23 s**) and state (**11.08 s**). Readiness write takes **129.48 s**;
these unpaired runs do not establish a performance improvement. The log is
`/tmp/transit-sql-combined-table-ci-clean.log`; copied timing/completion evidence
is `.cache/ci/clean/a3c40a0d6006-transit-ci-ux_5ezz5`. Later commits add the optional
SDK test schedule and documentation, with the production source unchanged.
This is a complete core-lane pass plus the separately executed combined-host
proofs, not a complete clean-suite pass.

### Console SQL routes, diagnostics and exact write recovery

The console dispatches bounded mutations and compatible Table declarations to the
shared signed clients through explicit `writes.table` / `writes.catalog` routes.
Located parser failures and the shared diagnostic presenter distinguish syntax,
unsupported constructs, reference-only families, unavailable interfaces and
binding errors. This does not extend the accepted mutation grammar, install
writers/catalogs, grant rights or enable Flight writes.

Local focused runs for issue #46 completed with the pinned development shell:

```sh
just check
just test::sql
just test::table-query-writer
just test::catalog
just test::flight
```

`just check` includes **419 real CLI cases**, including both reported INSERT
forms, missing catalog routes, incompatible Table definitions, statement/batch
bounds, locations, escaped/redacted context, and a listening trap proving invalid
SQL makes no authority call. The SQL corpus retains **113 SELECT ASTs, 92 plans,
28 unified results, 31 mutation cases and 182 declaration cases**. These compiler
checks alone make no admission or durability claim.

The real console in `tests/table_query_writer.py` runs against the combined host
and disk Ursula. It inserts, updates and deletes, observes zero-row results and
atomic duplicate-key rejection, and reads the resulting rows. It loses a native
receipt, verifies the original saved signature, reopens without submission, rejects
changed key/connection or missing-definition recovery, and explicitly resumes
exactly once. SIGINT preserves admitted work and prevents the following batch
statement from running; `.cancel` reconciles the input and observes cancellation.
A proxy holds a prepared part while a distinct administrator revokes policy.
The rejected input leaves its upload recoverable, blocks replacement work and
can still be cancelled. The policy-race focused run completed in **51.73 seconds**,
with at most four mutations per turn, 256-byte values and eight authority pages.

The real catalog proof runs CREATE TABLE through the console, loses its receipt,
verifies no replay on open, resumes the original signed command, checks the
explicit creation-cancellation limitation, and resolves the created definition
through DESCRIBE and paged SHOW TABLES. Duplicate names report the recorded
conflict; revoked inspection prevents `.status` disclosure. The final catalog
report has `completed: true` and no cleanup failures. The first attempt's new
Python variable shadowed its report function during finalization; that attempt
failed and is not counted as a complete proof.

Flight schema and execution tests cover error categories, coordinates, guidance,
redaction, authentication/current authorization before diagnostics, and no
admission for rejected SQL. Full finite-result recovery and independent PyArrow,
ADBC Python and ADBC C checks pass. Remote public messages retain their 128-byte
ASCII bound; a longer draft message failed its unit check and was shortened.

Console batch and controlling-PTY regressions keep result stdout separate from
errors and preserve recovery files on rejected SQL. Valid INSERT without a writer
has configuration guidance, while malformed SELECT has a caret. The idle-interrupt
fixture acknowledges a queued `.show` after the final result, so an earlier input
redraw cannot be mistaken for completed recovery persistence. Deadlines and
recovery assertions are unchanged. These fixtures do not establish arbitrary
SQL, automatic query registration after CREATE TABLE, multi-resource transactions,
or cancellation of an already applied write. Clean-checkout lane execution is
reported separately with the PR's committed revision.

The console recovery reader also requires exact canonical JSON, preventing native
type defaults from filling in omitted nested request definitions or schema
versions. The writer proof removes each field from otherwise canonical saved
bytes and checks rejection before resubmission. The initial clean growth run at
`7d97b4fd` was interrupted after Arrow, page and growing-authority checks passed
to include this additional check; it is not a complete clean-lane result.

The subsequent full `just test::console table` run completed: console batch, PTY,
interruption and TLS checks took **237.72 seconds** inside the **275.64-second**
disk-backed unified proof. The earlier terminal attempt expected a parse caret
for valid INSERT without a writer and failed; the corrected assertion requires
the caret only for malformed SELECT and keeps the no-send/stdout checks.

### Default local Table writes — 2026-09-30

The automatic local console now uses the server's combined Table query/writer
owner for `items`, with an explicitly initialized INSERT/UPDATE/DELETE policy,
allocated route identities and private write recovery. Gateway readiness checks
the exact durable ready configuration plus authorized query metadata. The
superseded local `TableSource` initializer and host role are removed.

This is a hard cutover to shared definition
`ccd596113a3719c6d38afdffe907f04e90f4703472c91aaaffa7875364b5b31e`.
Schemas, ABI/binding resources and independent signing, mutation and catalog
fixtures are regenerated. Missing, foreign and previous query-only installation
definitions reject in both server and automatic console before use, preserving
the original installation record. Existing histories are not converted or reset.

Executed on Linux x86_64 in `nix develop` with pinned Zig
`0.17.0-dev.2267+48abf1a34`, native MinIO and disk-backed Ursula:

- `just transit-board::install` installed the locked dependencies; `just check`
  passed formatting, generated contracts, units, CLI diagnostics, frontend and
  documentation checks, including the site build. The first check stopped on
  Zig formatting; the corrected rerun passed.
- `just test::server` passed the expanded local lifecycle in **41.19 s**.
  The bare console inserts two rows, updates and deletes by key, and verifies
  fresh reads. An explicit connection without a writer rejects mutations.
  The fixture stops the Table owner, admits a console write, kills the console,
  restarts the server and resumes the same saved operation. Rows survive worker,
  node, store and manager replacement. Mutation revocation persists across
  restart while query reads continue. Recovery files retain mode 0600.
  After removing the old initializer, `just test::unit` and `just test::server`
  passed again; the final local lifecycle took **37.94 s** and additionally
  compares the entire saved operation before resuming its original identity.
- `just test::server-faults` passed that lifecycle again in **37.68 s** and its
  bootstrap/gateway/rollback schedules in **20.64 s**, retaining exact initial
  provisioning receipts and refusing changed artifacts or rolled-back storage.
- `just test::table-query-writer` passed in **51.424 s**, with **7,009 reads**,
  **105 turn responses** and both initialization receipts recovered. It checks
  independent query/mutation policies, lost write receipts, cancellation,
  retained query snapshots across writes and current native disclosure gates.
  The run retains four mutations per turn, 256-byte values and eight resident
  authority pages; no installed SDK matrix was selected.

- `just test::server-board` passed default/headless behavior, embedded assets,
  application replacement, inspection revocation, owned process failures and
  both lost-reply/manager-death provisioning schedules. The final lifecycle took
  **34.12 s**. The initial fixture incorrectly requested configuration version 3;
  it now requests the implemented version 1. A later run correctly rejected
  shared build outputs replaced during recovery, so the proof now freezes all
  its binaries. One frozen-artifact run stopped on `AuthorityUnavailable` during
  application status polling; the unchanged rerun passed all scenarios. No
  runtime identity, authorization or availability assertion was relaxed.
  Final evidence: `/tmp/transit-local-writes-board-verified.log`.

Logs: `/tmp/transit-local-writes-check.log`,
`/tmp/transit-local-writes-server.log`, `/tmp/transit-local-writes-faults.log`
and `/tmp/transit-local-writes-combined.log`; final unit/lifecycle evidence is in
`/tmp/transit-local-writes-final.log`. These are working-tree executions, not
clean committed-HEAD or hosted CI evidence. `just ci-clean`, physical ENOSPC and
installed SDK matrices were not run for this cutover.

## Durable Table mutation latency

The [2026-10-04 campaign](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/mutation_latency/results/2026-10-04/README.md) preserves
all intermediate and corrected-provider reports, fixed diagnostic categories,
executable hashes, temporary probe patches and failed recovery fixtures. The
matched-provider comparison completes 140 cases per implementation: one-row
INSERT/UPDATE/DELETE p50 changes 346/334/329 to 135/152/143 ms, and p95 changes
404/402/546 to 154/179/148 ms. Each case verifies affected rows and an independent
read. Both use the corrected Ursula, fresh ext4 installations, default caches
and workers. Shared-host work remains a confounder; these are not SLOs or p99s.

Corrected-provider default and fixed-20-ms controls each complete 700 cases.
Independent direct-client, 120-row, 120-update-history, cache-64, reader and
idle-gap controls complete 140 cases each. The combined direct-client repeat
completes 700 cases and 5,729 concurrent reads with no uncertainty or restart.
The earlier combined control remains failed because its reader stopped during
an authority-timeout restart, despite verification of all 700 writes. Longer
loaded default/row controls also record supervisor restarts; the longest default
statement is 13.6 seconds. Setup retries, failed controls and bounded telemetry
omissions remain visible in the reports.

The temporary provider probe identifies `ProviderColdBackpressure` after 273
cases. Pinned Ursula's planner left a large second stream unflushed whenever a
small first stream consumed part of the batch budget. The local Nix correction
sizes subsequent chunks against remaining budget. Both final upstream checks
pass: 83 stream units and six integration tests. `just doctor`, full `just check`
and the corrected-provider 1,024-key S3 proof with two cache pages pass. Official
container images are not qualified by the local patched-provider results.

The clean run at `d4c1eb3f` was interrupted after 63 passed tasks when the provider
correction superseded it; the `4ef3f598` run was interrupted after discovering a
public-document ownership error. Neither is complete. At `fe4b5181`, clean CI
passes 43 tasks, including the unchanged-deadline physical query-delivery proof,
then fails the gRPC worker's cold-object count. Diagnostic inspection finds
actual Ursula `_packs` cold data; the fixture counted only `chunks`. The
`1fda5643` counter correction recognizes both pinned paths and tests that startup,
snapshot and empty-directory metadata do not count. Spill requirements, provider
limits and proof deadlines remain unchanged.

On 2026-10-05 UTC, committed-source `just ci-clean` at `3a52d102` completes all
**75 ordinary tasks** in 6,789.17 seconds. The [task results](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/mutation_latency/results/2026-10-04/clean-3a-complete.json)
and [completion metadata](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/mutation_latency/results/2026-10-04/clean-3a-complete.meta.json)
retain exact task order, source and exit codes. The physical query-delivery phase
passes in 18.065 seconds under its existing 600-second deadline. Native/port/CLI
Table mutation recovery checks 23 lost receipts; the
[structured records](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/mutation_latency/results/2026-10-04/clean-3a-runtime-evidence.json)
preserve the phase and binary evidence. The gRPC worker observes 135 cold objects;
the HTTP worker observes 193, with unchanged 8 MiB hot limits. All installed SDK
tasks pass, and the [ten-language ring](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/mutation_latency/results/2026-10-04/clean-3a-public-interop.json)
checks restarted replies, lost receipts, typed Tables/queries and original IPC.
The [local Station readiness proof](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/mutation_latency/results/2026-10-04/clean-3a-station-readiness.json)
retains its injected outage, replacement and cleanup results.

A separate clean experience lane at `cd9fde43` completes all seven tasks after
public documentation updates. Changes following the fully qualified runtime
contain documentation/evidence only. Ordinary clean CI does not include the
browser tier or external Compose/Substrate profiles; these results do not qualify
the unpatched official Ursula container. Failed earlier controls remain failed,
and the recorded loaded-run timeout/restart tails remain a performance limit.

Compact-page qualification on 2026-10-04 (the current-definition cutover candidate
following `213acb3b`) passed root units, `just check`, hot packed/closed disk page
proofs, the 1,024-key S3 page proof with two cache slots, resource-simulation smoke,
and real server/service lifecycle proofs. The deepest supported tree test also
passes a complete-candidate mutation at height 32. Malformed/truncated/old page
bytes reject; packed-provider newline framing and the canonical base64 envelope
are checked separately. The S3 write phase stages 758 pages and attempts 3,985,924
page payload bytes, including the envelope; retained-root recovery stages none.
This is format/recovery evidence, not completed transport-pressure qualification.
The shared definition and independently signed/generated consumers cut over
together; old installations reject rather than being reset or decoded as new.

The isolated `just test::page-layout --output /var/tmp/page-layout.json` study
uses the production immutable-tree algorithm in temporary modules. Four codec/
geometry variants and monolithic/separate roots retain the old snapshots and
round-trip every staged page. Its store counts reads, stages and encoded bytes
for 50 synthetic private turn candidates at 64/1024 rows and equal receipt history.
It does not execute native authorization, provider I/O, durability or latency.
The study alone does not qualify an installation format; the current codec and
its native qualification have separate evidence.

The 2026-10-04 run at `fdb449a4` completed all sixteen cases. At 1024 rows,
compact 8-entry leaves/32-child branches used 782 page reads, 468 stages and
613,884 encoded bytes versus 1,790/1,391/1,403,546 for 4/5 JSON pages. Resident
page objects grew from 8,480 to 16,952 bytes. Separate roots in that compact
geometry used 938 reads, 550 stages and 696,327 bytes: partitioning is not selected
as a latency optimization from this workload. Native qualification remains
necessary before accepting any format change.

Tracked by [issue #55](https://github.com/spoke-sh/transit/issues/55). The historical
measurements below retain their original scope and failures. Completed clean
qualification is recorded above; no measurement establishes a latency SLO or
turns an unexecuted gate into a pass.

The initial supplied transcript placed 5.78–6.28 seconds inside `submit` for
single-row mutations. Read-only source and owned ReleaseSafe experiments at
`ac9ad43d` found four writer commands and twelve native durable operations per
small statement, about 300 provider POSTs, and thirteen console checkpoints.
Larger decoded caches removed most provider GETs but not the POST count; fixed
20 ms polling did not reliably improve completion. Compiler/proposal component
benchmarks excluded this work.

An instrumented candidate fixture completed seven cases after catalog batching,
direct admission and captured-read batching: INSERT 1.061 s, UPDATE 0.813 s,
DELETE 0.845 s. Each used one send/view/turn and about 58–59 provider POSTs.
These are single shared-host samples, including proxy overhead, from intermediate
dirty source. The artifact records exact binary hashes. They do not establish
percentile tails or a controlled speedup. Raw local artifact:
`/var/tmp/transit-mutation-triage/candidate-batched.json`.

The same harness with earlier binaries completed four instrumented statements
(5.163, 4.317, 7.104 and 10.172 s) before `AuthorityUnavailable`; its status is
failed with an unknown outcome. Evidence and the original pending request remain
at `/var/tmp/transit-server-proof-jmnsc_bm` and
`/var/tmp/transit-mutation-triage/baseline-matched.json`. This is incomplete
baseline evidence, not a completed comparison. An earlier triage run also saw
`HttpConnectionClosing`; that observation alone does not establish which peer or
idle/deadline boundary closed the connection.

Reproduce in `nix develop`:

```sh
just test::mutation-latency --repeat 20 --output /var/tmp/mutations-console.json
just test::mutation-latency --repeat 20 --instrument --output /var/tmp/mutations-counts.json
just test::mutation-latency --repeat 20 --rows 100 --age 100 --resident-pages 64 --output /var/tmp/mutations-aged.json
just test::mutation-latency --repeat 20 --idle-ms 1500 --worker-interval-ms 20 --output /var/tmp/mutations-poll20.json
just test::mutation-latency --repeat 20 --readers 1 --client .cache/transit-latency/release/bin/transit-mutation-latency-client --output /var/tmp/mutations-client.json
just test::mutation-latency --repeat 3 --schema-profile wide --output /var/tmp/mutations-wide.json
just test::mutation-latency --repeat 3 --schema-profile nested --output /var/tmp/mutations-nested.json
```

The ordinary task freezes ReleaseSafe binaries, creates an owned disk fixture,
validates every affected count and selected row plus final cardinality, and joins
its children. Row/history preparation is excluded from measured cases. A direct
caller failure preserves `client-pending.json` with exact prepared bytes; a
console failure preserves its ordinary recovery file. The runner does not resume
or reset failed work. These are finite closed-loop experiments, not saturation,
open-loop throughput or cold operating-system cache tests.

### Transport and observation follow-up

[Archived diagnostic reports](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/mutation_latency/results/2026-10-01/README.md)
retain the original JSON, binary hashes, failed samples and controls. The early
adaptive-worker control completes 21 cases; the direct-caller control completes
14 cases with 12 rows, six additional retained updates and one reader. Neither
has enough samples per case to establish p95. Both older fixed-20-ms polling
controls fail with connection closure; faster polling is not a qualified fix.

At `3d0d7819`, after the closing-response fix in
[PR #59](https://github.com/spoke-sh/transit/pull/59), the ordinary fixed-20-ms control
completes 77 cases before an unavailable observation stops the next INSERT
233 ms after starting it. Admission succeeded. The preserved request must be
recovered explicitly; the run is failed and still has fewer than 20 samples per
case. The report does not identify which unavailable condition occurred.

The console now retries unavailable preparation/observation reads inside its
original wait deadline. The fault schedule in
[server_write_observation.py](../../../tests/interfaces/installation/server_write_observation.py), included in
`just test::server`, injects one preflight and three post-admission `HttpCapacity`
responses. The statement succeeds with exactly one submitted command and an
independently verified row. A separate accepted command loses its reply: the
console stops without resending, keeps the unresolved request, and explicit
`.resume` uses identical signed bytes and produces the expected row. The focused
real-console schedule passes with candidate CLI `43f14b71` and frozen node/host
binaries from `3d0d7819`; the pre-change CLI fails the same schedule on its first
unavailable read. This is fault recovery evidence, not a latency comparison.
`zig build test-cli-lifecycle` also passes and now actually includes the console
retry/deadline and gateway diagnostic unit tests.

Earlier full `just check`, native Table mutation recovery and local-server proofs
passed. Clean qualification at `313fe1c3` stopped in the growing-service
query-delivery phase after its existing 180-second deadline; it is not passed.
A focused `just test::query` rerun at `3d0d7819` passes with delivery in 35.52 s.
That rerun does not establish the cause of the earlier timeout. Full clean
qualification of this follow-up remains pending.

### Completed console controls after observation retries

Frozen ReleaseSafe binaries at `3d6ba315` complete two 20-repetition console
controls on owned ext4 fixtures. Each has 140 measured cases, independent row
checks and verified final cardinality. Times exclude preparation of retained
history and the requested idle gaps. The default control has eight resident pages
and adaptive workers; the idle control has 64 pages and a 1.5-second gap before
each measured statement. They vary two controls and are not a cache-only comparison.

| Case              | Default p50 / p95 (ms) | Idle, 64 pages p50 / p95 (ms) |
| ----------------- | ---------------------: | ----------------------------: |
| INSERT one row    |            933 / 1,232 |                 1,679 / 2,533 |
| UPDATE one row    |            926 / 1,398 |                 1,558 / 2,220 |
| UPDATE same value |            919 / 1,837 |                 1,604 / 2,002 |
| UPDATE absent key |            897 / 2,249 |                 1,568 / 4,154 |
| DELETE one row    |            980 / 1,677 |                 1,681 / 2,967 |
| DELETE absent key |            898 / 1,116 |                 1,652 / 2,760 |
| INSERT three rows |            955 / 2,419 |                 1,698 / 2,276 |

These are empirical nearest-rank percentiles from 20 samples per case on a shared
host. They are neither an SLO nor a paired speedup against the earlier failed
baseline. The [raw reports](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/mutation_latency/results/2026-10-01/README.md) retain
all samples, controls and executable hashes. No p99 is established.

The same build's fixed-20-ms/idle/cache-64 control fails after 34 cases. Its next
three-row INSERT spends 2,003 ms in submission and returns unavailable without a
receipt; the exact pending identity remains at the reported fixture path. No
automatic resend is attempted. The direct caller with 12 rows, six retained
updates and one reader completes 14 measured cases, then stops during cleanup
on an unavailable observation with input 119 already recorded. Its read policy
is single-attempt, and the run remains failed.

The default instrumented control completes 21 cases. Ten `HttpCapacity` refusals
occur across native traffic during those measurements; the counters include
background workers and do not attribute every refusal to the console. Initial
cases retain about 57–60 provider POSTs per statement. Provider work dominates
the reported authority work; their durations overlap and must not be summed as
separate elapsed phases. One idle second records seven native requests, versus
145 in the earlier fixed-20-ms instrumented control. This evidence does not
justify changing adaptive worker defaults to faster fixed polling.

At `3d6ba315`, full `just check` passes, including 422 CLI diagnostic cases, and
`just test::server` passes in 59.56 s with the new fault schedule. Its clean run
was interrupted to retire the merged worktree; it is incomplete, not passed.
The earlier clean run at `3d0d7819` repeats the 180-second query-delivery timeout.

### Physical-storage query follow-up

The combined and focused query schedules each create fresh state and constrain
execution to one CPU. Inspection found a placement difference: the successful
focused `3d0d7819` control used `/tmp` on tmpfs, while clean CI uses ext4 under
`/var/tmp`. An isolated ext4 rerun at the same revision also times out in delivery
after 180 seconds; a subsequent tmpfs control passes delivery in 33.41 s.
Shared-host interference remains uncontrolled, but accumulated fixture history
is not the explanation: the schedules use independent stores.

Station now batches up to eight captured/received fragment reads per native
request. At `38e5a328`, package units verify identical bytes/manifests with fewer
reader calls, missing/corrupt fragment rejection and sticky unavailable/denied
batch failures. The focused ext4 proof passes without changing its deadline:
write 6.93 s, seal 2.77 s, recovery 10.05 s, publication 1.12 s, delivery 56.32 s.
Delivery records 1,849 native queries (146 batched reads) and 467 command
attempts. It verifies 41 rows/21,296 bytes, lost replies, disk-provider restart,
cancellation, complete segment/chain validation and retained acknowledgement.
An ext4 control at merged `3d6ba315`, including the other intervening changes but
without fragment batching, completes delivery in 112.82 s. These are single
shared-host observations, not a percentile comparison or a guaranteed speedup.
The entire difference from the earlier `3d0d7819` timeout cannot be attributed to
fragment batching. [Raw query logs](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/mutation_latency/results/2026-10-01/README.md#focused-query-storage-controls)
retain the phases and failures. Focused results alone do not establish complete
clean qualification.

Match clean CI's physical placement explicitly, after checking the host's mount:

```sh
mkdir -p /var/tmp/transit-query-proof
nix develop --command env TMPDIR=/var/tmp/transit-query-proof just test::query
```

The query runner reports each completed or failed phase's elapsed time and fixed
native attempt counts, including on timeout. Attempts are transport observations,
not counts of distinct durable effects.

## Direct mutation measurement driver — 2026-10-24

The persistent mutation measurement client now retains its exact direct Table
intent and reference before staging/admission. It drives the direct owner and
reports that owner's committed row counts. Independent SQL-session reads check
the resulting values outside the timed interval.

`just test::mutation-latency --output REPORT --repeat 1 --client CLIENT` passed
all seven mutation cases against native local storage with the ReleaseSafe
client (`transit-direct-mutation-client-smoke-2.json`). The first migrated attempt
failed because its verifier supplied the removed console `execution` setting;
it supplies no complete-run evidence. The corrected smoke run observed no unknown
outcomes. One sample per case verifies the driver and oracle only: it does not
establish percentiles, a comparative speedup, sustained load or instrumented
native completion timelines. The four measurement-helper tests also passed.

## Paired local storage measurement harness — 2026-10-26

The ReleaseSafe native/Table [owner measurement harness](../../../tests/performance/storage/storage_benchmark.md)
passes a **24-sample** smoke matrix: 32 Table rows, two native turns, one warmup
and one recorded repetition per arm under both warm and cold fixture-page
conditions. Independent Python expectations verify every visited value/payload,
the four selected Table rows and exact checkpoint/replay coordinates. The paired
arms preserve current native KV/block/process state and the same retained Table
snapshot. No sample publishes work. The report validator's three tests reject
false completion, wrong values, incomplete phases, writes during reads, incorrect
replay counts and missing repetitions.

The harness records physical startup, logical recovery and read/verification
phases separately, with owner I/O counters, backing allocation peaks, executable
RSS, child resource usage and retained file inventories. Cold runs require
verified file-page eviction. This smoke run establishes the harness and selected
value controls; it has too few samples for latency percentiles, and its fixtures
do not exceed host RAM. The 31-repetition matrix remains a separate executed
measurement, not a conclusion inferred from this smoke run.

The subsequent full matrix completes **768/768** samples with **24** arms,
one discarded warmup and **31** recorded repetitions per arm. The
[archived report and account](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/storage_benchmarks/2026-10-26-owners/README.md)
record the frozen production revision, then-uncommitted harness hashes and
matching committed harness, shared-host contention, cache conditioning and
complete phase/I/O/allocation/RSS evidence. All returned and visited values,
payload digests, non-publication checks, checkpoint coordinates and repetition
sets pass. Independent validation and summary recomputation pass again when
archiving the report. Native trim advances its read floor but retains the
straddling segment; this run does not demonstrate physical reclamation or a
native read improvement. Ingestion/commit percentiles, growth beyond host RAM,
installed latency and clean qualification of later changes remain unproved.

## Disk ingestion measurement harness — 2026-10-26

`just test::storage-ingest-benchmark` completes a **12-sample smoke matrix** with
32 existing Table rows and two existing native turns. Both Table ingestion paths
append the same sixteen new rows. Native samples prepare and commit one further
KV/block/input/output turn. Warm/cold conditions each include one discarded
warmup and one recorded repetition. Every sample reopens and verifies all data;
Table checks also preserve the original retained cut, accepted receipt and
physical point/bulk distinction. This is executable harness validation, not
percentile evidence. The full 31-repetition matrix remains to run.

The extended probe also passes the existing **24-sample read/checkpoint smoke
matrix**. Six report-validator tests reject missing/changed values, incomplete
phase or repetition sets, missing sync/append attribution, invented native append
timers, invalid allocation peaks and verification writes. The
[measurement guide](../../../tests/performance/storage/storage_benchmark.md#ingestion-and-commit-measurement)
defines the distinct Table ingestion/append and native preparation/commit scopes.

The buffered-reader signed projection rerun passes, including encoded filtering,
owned output, prepared comparisons, ordered failures and post-compute/terminal
revocation. The broader repository check and clean core lane at `d80f5c1ed` are
still running; no completed clean-lane result is claimed here.

## Bounded growth harness smoke — 2026-10-26

`storage_growth.py` passes its two-fixture smoke with 32 Table rows and two
native turns, each carrying 16 KiB payloads. Creation and cold fresh-process
readback run under a **128 MiB RLIMIT_AS limit**, verify all values and accepted
positions, and leave file content/allocation unchanged. Table creation records
**76,204 KiB** peak virtual memory, **33,592 KiB** RSS and **67,015,687 bytes** of
tracked live allocation; its readback records **10,992 KiB**, **7,288 KiB** and
**323,252 bytes**, respectively. Native creation/readback peak virtual memory is
**10,496/9,480 KiB**. These smoke fixtures do not exceed the process limit.
The earlier 64 MiB Table creation failed with OutOfMemory; it is not a pass.

Seven report-validator tests pass, including rejection of a wrong payload
configuration, incomplete values/positions, missing memory evidence, peaks over
the ceiling and writes during readback. The normal increasing-size proof still
requires both owners' larger retained fixtures to exceed that ceiling. The
[method](../../../tests/performance/storage/storage_benchmark.md#growth-under-a-process-memory-ceiling) distinguishes
this process limit from host RAM and the Python inventory/oracle's memory.

The workspace `just check` was interrupted while duplicating the clean core
lane's disk-heavy unit suite. Its completed phases include contract fixtures,
92 storage and 15 native collection process-death schedules, relational growth
and retained-metadata checks; the run as a whole remains incomplete. The clean
core run at `d80f5c1ed` continues independently. No lane or milestone completion
is inferred from these partial runs.

## Archived ingestion and growth observations — 2026-10-26

The [ingestion account](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/storage_benchmarks/2026-10-26-ingestion/README.md) preserves
the exact successful 384-sample report and all twelve recomputed summaries.
Every sample's independent value/count/digest, accepted position, retained
snapshot and original receipt checks are revalidated before archiving. Recorded
source hashes match clean revision `e7334f03e6c645f26de8186fc00e4aa8b7994f14`;
later rebases do not change that attribution. The earlier conditioning failure
remains a separate failed run. The [growth account](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/storage_benchmarks/2026-10-26-growth/README.md)
similarly preserves the exact failed attempt from `b85a0a076`: its completed
Table fixtures pass the independent validators and cold-entry checks, while
native setup exceeds the unchanged 1,800-second deadline. There is no complete
growth or beyond-host-RAM result to infer from these artifacts.

## Process-limited growth attempt and native setup timeout — 2026-10-26

The frozen full growth run started at `b85a0a076` finishes **failed** when the
first native fixture (512 rows) exceeds its unchanged 1,800-second setup limit.
`/var/tmp/transit-m2-aligned-growth-full.json` and its sibling `.log` retain the
failure and completed Table samples; the temporary fixtures are removed by the
driver. The probe SHA-256 is
`4d1bddccb9ecf0366dd20d583d1314499e1069abeb44edccbb42cbb1385581a0`.

Both Table cases complete independent value/digest checks, strictly cold reopened
readback and unchanged file manifests under a **134,217,728-byte** address-space
limit. The 2,048-row fixture retains 44,586,146 bytes; the 8,192-row fixture retains
191,717,253 bytes and allocates 501,526,528 filesystem bytes. The latter setup
takes 1,794.4 seconds and readback 17.5 seconds; its probe-image virtual peaks are
76,216 KiB and 10,996 KiB respectively. These are process-image observations,
distinct from `wait4` RSS including inherited pre-exec driver memory. Retained
bytes exceed the process ceiling, not host RAM. Native growth and the complete
growth matrix remain unproved; this run also predates compact evidence staging.

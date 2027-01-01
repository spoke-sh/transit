# Performance workloads and budgets

[Test index](../README.md) · [Contribution rules](AGENTS.md)

| Owner | Workloads and executable inputs |
| --- | --- |
| Declarative operations | [Guide](declarative/README.md), [manifest](declarative/manifest.json), [runner](declarative/run.py), [pure SQL probe](declarative/sql.py) |
| Query operators, files and pipelines | [Guide](query/README.md), [runners](query/), [active budgets](query/budgets/) |
| Local file sync | [Method and limitations](storage/storage_benchmark.md#file-synchronization), [driver](storage/sync_control.py) |
| Storage and ingestion | [Owner measurement guide](storage/storage_benchmark.md), [paired runner](storage/storage_benchmark.py), [ingestion runner](storage/storage_ingest_benchmark.py) |
| Installed Stream and Queue budgets | [Workload and limits](storage/log_runtime.md), [signed caller](storage/log_runtime.zig), [restart oracle and reports](storage/log_runtime.py) |
| Installed Station handler turns | [Workload and limits](load/station_turn.md), [handler driver](load/station_turn.zig), [state/outbox oracle](load/station_turn.py) |
| Structural page experiments | [Geometry/codec runner](storage/page_layout.py), [native probe](storage/page_layout.zig); private variants, without provider I/O or native latency claims |
| Offered load and scale | [Load driver](load/growing_load.py), [scale matrix](scale/scale.json), [matrix runner](scale/scale.py) |
| Published nightly containers | [Single/three-node workloads, provenance and limits](load/containers.md), [runner](load/container_suite.py); separate daily schedule |
| Installed SQL client latency | [Workloads, timing and restart checks](console/installed_sql.md) |
| Console, startup and mutation latency | [Console runner](console/console_latency.py), [startup workload](console/startup.py), [latency gate](console/gate.py), [active budgets](console/budgets.json), [mutation runner](mutations/mutation_latency.py), [transport probe](../harness/http_probe.py) |
| Installed SDK costs | [Catalog/Query workload, packaging and report guide](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/tests/performance/sdk/README.md) |
| Managed computations and connection pressure | [Installed experiment guide](load/installed.md), [runner](load/installed.py), [reporter](load/report.py) |
| Console, Dataflow and webhook effect journeys | [Scenarios and latency gates](load/scenarios.md), [runner](load/scenarios.py), [active ceilings](load/scenario_budgets.json) |
| Result codec allocations and paired costs | [Method and budgets](results/README.md), [comparison runner](results/codecs.py) |

Use the existing `just test` benchmark commands. Python entry points use
[the test launcher](../runner/README.md); pass the matching built binary and the
owning runner's workload/output arguments. Fast checks run benchmark reporting
controls and independent expected-value checks. Actual workloads have separate
execution owners and prerequisites.

The mutation runner measures a persistent console separately from the console
runner's process startup. `--repeat 0 --rows 8 --read-repeat 3` selects verified
point, range, full, empty and LIMIT-zero reads after setup, without the measured
mutation sequence. Setup still performs durable writes. `--instrument` reports
direct Table and native attempt counts; its timings include proxy overhead.
The legacy single-turn completion timeline does not attribute the multi-step SQL
recovery ledger. Failed writes retain their installation and original identity;
a fresh measurement is not recovery of that write.

Reports belong in ignored run output and CI artifacts. The
[historical experiments](../../docs/history/qualification/performance.md) retain
their source, machine, workload and measurement limits. Active budgets remain
executable inputs and invalidate their owning checks/builds. An older budget's
recorded driver, toolchain or machine identity does not automatically qualify a
new run after a path migration; qualify and freeze a matching comparison basis.

## Installed startup

`just test::console-latency --startup-restarts 3` measures one fresh headless
installation and three sequential graceful restarts of that same retained
installation. It uses the matching ReleaseSafe artifacts, JSON info logging and
existing readiness deadlines. Every start must serve a complete independently
checked console result; a row inserted after the first start must survive every
restart with the same installation identity and provisioning receipts. It never
opens the user's installation. A failed run retains its private fixture.
Add `--startup-ui` to include Board and verify its public atlas before measuring
the SQL result. Keep these samples separate from the headless profile.
Use `--startup-default` for embedded roles in the single executable with Board
and the application manager enabled. It removes executable overrides and records
only the CLI digest; keep this profile separate from standalone role binaries.

Each raw `startup` sample reports external `ready_ns`, separate console
`verification_ns`, launch-inclusive `first_verified_result_ns`, phase durations
and all terminal attempt outcomes. Failed launches emit a failed sample before
the runner exits; they remain in the attempted-launch denominator. The external
observer records gateway and Board attempt counts, including transient 503s and
Board read-rate 429s, and requires a verified successful response within the
original deadline. The external
timer includes process launch and the readiness observer's polling (up to 100 ms
for core output and 50 ms for SQL status). Internal monotonic spans attribute
the supervisor's phases; they are elapsed work including waits, not CPU or fsync
measurements. The attempt total contains its phases. Automatic retries remain
visible. Missing completion, telemetry loss, orphaned phases and overlapping
durations fail the diagnostic sample. Child logs and credentials stay private.
`--startup-debug` adds bounded child spans for executable validation, installation
journal checkpoints, native queries/submissions, and worker spawn/registration.
Authorization actions and SQL enrollment/discovery/activation/host work have
separate labels. `work_totals` reports each label's attempt/failure count,
inclusive `duration_ns` and `exclusive_ns` after subtracting immediate children.
Nested work belongs to its immediate parent, whose inclusive time already
contains it. The reporter rejects duplicate spans, orphaned/cyclic parents and
child-duration overflow. Debug runs include instrumentation overhead and are diagnostic controls,
separate from the info-level latency comparison.

Artifact preparation, the retained-row setup write, verification and shutdown
are outside startup timing. No OS page-cache eviction is performed: `fresh` means
new installation state and `restart` means reopened state, not cold disk. Run on
the filesystem being investigated and record its mount/storage and competing
host load. These few diagnostic observations establish no percentile, regression
budget or speedup. Unclean recovery, larger retained histories, Board-enabled
startup and full SDK host costs need separate controlled workloads.

### Compare fresh provisioning with retained starts

The [offline reader](console/startup_review.py) separates each attempt and
phase in three pairs of default launches. It uses the measured commit's
driver and helper digests, so the checkout running the review needs that
Git object and may be newer. The reader has no latency budgets.

Set `source` to the clean measured checkout, `tools` to the checkout
containing the [collector](console/startup_capture.py) and reader,
`binary` to the frozen ReleaseSafe CLI, `pin` to its full source commit,
`sha` to its independently recorded SHA-256 and `capture` to a new private
directory path outside both checkouts. Use absolute paths. Record the
toolchain, CPU set, filesystem and competing host load. Keep builds and
other benchmarks outside the measurement window.

Run the collector in the measured checkout's experience shell. The parent
reserves the disk across all six invocations of the original driver.
Each starts a new installation with two retained restarts. The order
alternates between info first and debug first. Each private directory
contains the transcript, stderr, exit code and transcript digest. Preserve
failures and use a fresh destination for any later comparison.

```sh
cd "$source"
nix develop .#ci-experience --command taskset --cpu-list 0-3 \
  python3 -B "$tools/tests/runner/launch.py" tests/performance/console/startup_capture.py \
  "$capture" --source "$source" --binary "$binary" --revision "$pin" --cli-sha256 "$sha"
```

Review a complete set offline. Keep the six digests independently for replay.

```sh
cd "$tools"
nix develop --command python3 -B tests/runner/launch.py \
  tests/performance/console/startup_review.py "$capture" --revision "$pin" --cli-sha256 "$sha"
```

The output keeps attempts and repeated phase names in order. For each
debug phase, sum the operations' `exclusive_ns` and the phase's
`remainder_ns` to recover its elapsed time. Divide an operation's
exclusive time by its count to compare per-call cost. Info phases have
`null` detail. An empty debug work map means no child spans were recorded,
as can happen when a retained installation skips completed provisioning.
Keep raw captures private. Compare external readiness and first verified
result separately from the internal spans.

#### Time native provisioning commands

Build the ordinary CLI and the installed fault fixture from the same clean
commit in the measured checkout. Set `prefix` to a new private directory
outside it and record both SHA-256 digests before measuring.

```sh
nix develop .#ci-experience --command zig build transit test-server-fault-fixture \
  -Doptimize=ReleaseSafe --prefix "$prefix"
sha256sum "$prefix/bin/transit" "$prefix/tests/transit-server-fault-fixture"
```

Run the six-launch comparison above once per executable with its own
`binary`, `sha` and `capture`. For the fault fixture, append `--commands`
to both the collector and the offline review. Only debug launches collect
command stages. Compare like logging levels across builds. Run the ordinary
console latency gate separately.

The [collector](console/command_timing.py) preallocates a private file per
launch with a 16-byte header and 256 slots of 4,096 bytes. The
[test node](../interfaces/installation/CommandTiming.zig) reserves one
slot per traced command, including unrelated traffic. Read it after
shutdown. Loss, a torn slot, missing links or ambiguous attempts invalidate
the comparison. Trace context links observations within a launch and
confers no authority. Keep identifiers and raw files private.

Each debug provisioning phase reports `commands` by submission label.
An empty map is valid on a retained start. Reconcile each label separately.

- On the supervisor, `client_ns` plus `submission_other_ns` covers the
  submission spans. A timeout can overlap later node work.
- On the node, `duration_ns` covers lane admission, validation, each
  engine attempt, reply handling and `handler_other_ns`. Engine attempts
  include the submission lock, refresh, authentication, duplicate lookup,
  preparation (including page flush), append and `engine_other_ns`.
  The last stage includes releasing the submission lock. A duplicate
  stops at lookup. Divide stage totals by their own call counts.

Keep these two clocks separate. A measured append can fail, and elapsed
time cannot establish the number of physical syncs. Use the independent
lost-reply proof in `just test server-faults` for acceptance and recovery.

## SQL result consumption

The [allocation coverage inventory](allocations.json) records owner boundaries,
warmup limits, allocator owners, executable checks and remaining gaps. An
`executable` entry identifies an available scoped gate; `component` means the
local reserve checks do not cover every composed owner. Neither records a pass:
the corresponding run artifacts establish execution. `transit-memory`'s allocation probe counts attempts as well
as successes and can forbid backing allocation/growth after warmup. Counters
inside one owner do not establish process-wide or OS-level allocation behavior.

`just test::console-latency --rows 70 --repeat 3` creates an owned local Table
with fixed integers and deterministic variable-width text. It checks narrow,
wide, relational and metadata results, records first-output/terminal time and
sampled console RSS, then measures native batch counts, canonical/HTTP bytes and
an ordered cell digest independently. A 50-ms consumer delay exercises bounded
pull pacing. `--instrument` records bounded typed native/Table attempt counters for the
co-hosted installed SQL path. `--remote-sql --instrument` selects the historical
standalone gateway proxy with per-operation HTTP and node-work diagnostics.
Aggregate local counters do not classify statements or prove durable outcomes. Local storage has no separate provider HTTP endpoint;
reported provider counters describe the node's instrumented owner operations.
Compare those runs separately from unproxied latency. Every selected executable
is copied before startup so concurrent workspace rebuilds cannot replace it.

`--instrument --local-trace` selects a separate co-hosted debug run. It exports
bounded client and local-owner spans with route/operation tags, durations and
owner admission wait, plus trace-loss counters. At most 8,192 selected records
are exported; additional records are counted as omitted. The node's raw stderr
stays in the private fixture and is removed only after successful verification.
Statement start/end wall timestamps correlate these spans approximately; nested
client/owner durations must not be added together. Debug logging adds work and
can lose records, so use uninstrumented runs for latency comparisons.

`--representations` adds a separate row/column payload experiment using the
pinned PyArrow LZ4/Zstd codecs. It verifies every decompressed byte, reports
encoded sizes and codec times, and counts schema/observation JSON separately.
These are length-framed canonical cells, not Arrow IPC or a proposed complete
wire format; they exclude envelope negotiation, alignment and transport costs.
Codec work is excluded from the preceding console/native timing runs. The fast
reporting control checks independent byte expectations and rejects a deliberately
corrupt decompression result.

The zero-row default preserves the empty-result workload. For an explicitly
frozen pre-result-model executable, `--historical-result-profile` checks its
recorded console and native shapes solely for baseline comparison; ordinary
callers do not accept that profile. Run baseline and candidate sequentially with
the same seeded data, optimization, driver and sampling options, preserve binary
hashes, compare value digests, and record background load. Do not compare latency
while concurrent heavy builds or proofs are running. These observations are not
service guarantees or complete deployment memory measurements.

`just test::console-latency --statements --repeat 5` exercises one persistent
`transit console --no-rc --format table` with `.timer on`. It verifies an empty
SELECT, warm SELECTs, single-row INSERT, UPDATE and DELETE completions, unchanged
UPDATEs, zero-match UPDATE/DELETE and the complete contents after each changed
write, then switches the same session to JSON for independent
typed readback. Each sample retains the human output, total and phase timings;
Linux node process CPU deltas include all node threads and concurrent recovery,
with the kernel's clock-tick resolution; they are not per-statement CPU attribution.
The observer binds the node PID to its Linux start time. Exit or replacement
invalidates the measurement. A returned statement followed by a failed CPU
sample retains its timing in an `observation_failure` record. A failed statement
retains its original diagnostic even if the trace source disappears. Both
fail the gate without repeating the statement.
The summary uses empirical distributions without estimating tails from a small
sample. The first external elapsed time includes connection startup; the console
timer measures the statement. Later samples reuse the session. This is the real
console script path and table renderer, without terminal editor/PTY timing.
The timer's submit phase includes server preparation and execution; a zero
client compile phase does not mean the server did no planning. The wait phase
includes observing durable completion, not just the client's polling sleep.
The installed runner records separate three-second `idle` and
`idle_after_statements` windows with node CPU and optional upstream counters.
The first follows readiness and can include startup discovery; the second follows
verified readback and console closure. Neither label alone proves an empty
recovery backlog. Use the observed requests and owning recovery evidence to
interpret quiescence.

Use `--statements --repeat 1 --cycles 50` for repeated zero/one-row measurements.
Every cycle inserts, updates and deletes one row, verifies all counts and typed
readbacks, and returns the same persistent session to an empty table. The
`select_empty_warm` and `select_one_warm` distributions keep cardinality fixed;
only the first cycle's first SELECT is `select_cold`. Later cycles include a
separate `select_empty` observation. Records include the zero-based cycle ordinal.
Use `--statements --repeat 1 --warm-reads 50` to qualify unchanged reads separately
from the mutation workload: it takes 50 empty and 50 one-row warm samples, with
one verified INSERT/UPDATE/DELETE cycle. That run cannot qualify write latency
distributions. Both profiles are bounded, sequential workloads, not concurrent
throughput experiments.

For a repeatability check, use an unloaded host and the pinned
`nix develop .#ci-experience` shell. Record the toolchain, CPU affinity and
quota, filesystem, cache state, current definition and synchronous durability
settings alongside the captures. Use a clean checkout and keep other builds
and workloads outside the measurement window.

```sh
set -eu
out=$(mktemp -d)
rev=$(git rev-parse HEAD)
zig build transit -Doptimize=ReleaseSafe --prefix .cache/transit-latency/release
for profile in cycles-1 warm-1 warm-2 cycles-2; do
    case "$profile" in
        cycles-*) option=--cycles ;;
        warm-*) option=--warm-reads ;;
    esac
    just test::console-latency --statements --repeat 1 --binary-revision "$rev" "$option" 50 > "$out/$profile.jsonl"
done
python3 -B tests/runner/launch.py tests/performance/console/table_baseline.py \
    "$out/cycles-1.jsonl" "$out/warm-1.jsonl" "$out/warm-2.jsonl" "$out/cycles-2.jsonl" > "$out/report.json"
just test::console-latency --statements --repeat 1 --instrument --local-trace > "$out/trace.jsonl"
```

[The report](console/table_baseline.py) checks the complete statement sequence,
timer summaries, process continuity and matching build and driver identities.
Keep the four raw transcripts. Compare sample counts, observed ranges and
empirical medians within each profile. A singleton has no reported median.
The first setup CREATE includes connection startup in external elapsed time.
The first Table SELECT runs after setup. Console timer totals and external
elapsed times stay separate. The last command uses a separate diagnostic binary.
Report missing counters, omitted events and overlapping spans before attributing
time to a component. Repeated measurements of one build establish variability
only. The regression budgets remain independent.

Add `--resources` to sample the persistent console and the owned installation
process tree after each timed statement. Linux `/proc` supplies actual thread
counts, RSS, proportional shared memory (PSS), virtual address space and each
process's lifetime RSS high-water mark. The sampler bounds the tree to 128
processes and rejects missing fields, disappearing processes, changed identities
and changing process sets. It records no command lines. Snapshots are sequential,
non-atomic observations, outside the timed call; their extra inter-statement work
can still affect caches and scheduling, so compare runs with the same option.
Summed RSS double-counts shared pages; PSS apportions them. Virtual address space
is not allocator reserve, high-water RSS is not the peak of this statement, and
these samples do not prove zero allocation or cover other language hosts. A
snapshot is evidence only when the entire workload's value/count checks pass.

`just test::console-latency-gate` runs the installed default startup/restart
sequence (`--startup-restarts 2 --startup-default`) and five sequential fresh
installations of the persistent console statement and resource workload
(`--statements --repeat 1 --cycles 15 --warm-reads 2
--resources --worker-interval-ms 10`) pinned to 4 CPUs, then enforces the
active regression budgets in [`console/budgets.json`](console/budgets.json). The
gate checks startup readiness and first-verified-result medians, pooled
`warm_read`/`refresh_read`/`dml_write` class medians, per-case statement medians
(with a 20% regression budget and a 15-ms noise floor for `<50 ms` warm reads),
and owned process/thread/PSS footprints. Every installation must meet the
recurring-case, pooled-class and resource limits; the report uses the maximum
of their per-installation metrics. Fifteen fixed cycles give regular
mutation and refresh cases fifteen samples, later-cycle empty reads fourteen,
and repeated warm reads thirty. Three isolated durable-I/O stalls can no longer
form a majority of a recurring case's samples. Every cycle is included; there
are no retries, discarded slow samples or early success exits.
Cold Table and Document reads use the median of the five first reads, one per
fresh installation. This preserves first-use preparation and source-cache work;
repeating SELECT in an already used session would measure warm reads. An isolated
scheduler or durable-I/O stall cannot decide that median, while three slow first
reads still fail the same limit. All observations remain in `statements-N.jsonl`,
with their run ordinal, source/driver/binary identity, exact values and timings.
The report includes cold-read distributions and every transcript's hash. Missing,
duplicate, mismatched or incomplete runs fail. A correctness failure stops the
workload and leaves an incomplete failed report; it is never retried as a sample.

Startup still includes two retained restarts. The latency and resource limits
are unchanged. `calibration_workload` preserves the original single-installation,
five-cycle baseline's provenance separately from the longer gate workload;
this is not a new calibration or a runtime speedup claim. Five full statement
runs increase gate duration while preserving the 15-cycle resource-growth check
in each installation. Pass `--freeze` to recalibrate the checked-in baseline
after an intentional architectural change; `--check-only --from-dir DIR` requires
the complete startup and five statement transcripts.

`just test::console-latency-tls 5` runs the same value/count workload through the
existing matching TLS SQL fixture without a proxy. This separate component
control keeps that fixture's 30-second native request budget and records its
binary/driver identities. It does not replace the default installation check
or establish that a failed installed-server sample passed.
`just test::console-latency-tls 5 --instrument` selects a separate diagnostic run
with the same bounded upstream probe, per-statement traces and Station-dispatch
checks as the installed workload. It interposes only the SQL gateway's native
connection after fixture provisioning. Keep its proxy timings separate from
the unproxied TLS control; overlapping/background attempts are not additive
statement phases.

Add `--instrument` in a separate run to count the SQL gateway's upstream native
and Table operations, including Catalog token/record work and direct commits.
The probe observes only SQL upstream traffic, leaving installation bootstrap and
other services on their ordinary endpoint. Each instrumented statement retains
a bounded native operation trace, including failed statements, with owner/provider
work counters and no native payloads or credentials. Truncated trace windows report
the omitted count. The statement workload rejects
Station send/turn dispatch in its measured windows. Proxy and background recovery
work affect these measurements; summed request durations may overlap and are
not pure query-engine time. Setup and idle observations remain separate. Run
baseline and candidate sequentially with matching options and no competing builds.

`just test::sql-wire-encoding` also exercises the actual native result encoder and
decoder, independently of SQL execution. It checks 10,000 scalar rows with binary
payloads and NULL, compares one-row and full-batch controls, and reports frame
bytes, encode/decode time, allocation calls and accounted peak memory. It verifies
values against the generated occurrence index, confirms variable bytes borrow the
frame, checks terminal counts and releases every accounted allocation after each
batch. The decoder peak excludes its borrowed input frame; the report includes
the largest frame separately. Allocation counts can vary when the underlying
allocator grows an arena in place. These isolated costs exclude sockets, source
execution, authority checks and storage.

### Attributing storage work to a Table read

Use two fresh local installations. The first measures work. The second adds
signed `pin_status` and `snapshot` calls after each `items` borrow closes to
check the recorded owner, definition, logical change position and selected
cut. Both run the same 159 statements and independently check command counts,
rows and terminal results. Neither run qualifies a latency budget.

```sh
mkdir -p .cache/milestone3
out="$(mktemp -d .cache/milestone3/read-XXXXXXXX)"
rev="$(git rev-parse HEAD)"
for mode in counts confirm; do
  set --
  if [ "$mode" = confirm ]; then set -- --confirm-cuts; fi
  nix develop .#ci-experience --command just test::console-latency \
    --binary-revision "$rev" --statements --repeat 1 --cycles 3 --warm-reads 2 \
    --worker-interval-ms 10 --resources --instrument --read-work "$@" \
    > "$out/$mode.jsonl" || exit 1
done
```

Use a clean checkout. The [driver](console/read_work.py) checks the selected
binary hashes again at completion. The launcher acquires exclusive local
disk admission after compilation. Keep the ordinary [gate](console/gate.py)
and mutation controls separate.

The installed fault fixture reads a private ticket at the driver's existing
placement observations. The native SQL instance and session must match
throughout. Only requests carrying that statement ordinal and their joined
file barriers contribute foreground work. The placement delta includes
other callers and supplies only an upper bound on local attempts. Known
maintenance and SQL background workers have a separate `background` total.
Other backend work without a request scope goes to `unassigned`.

Each `read_work` row reports the cycle, ordinal, case and run-local identifiers.
The `owners` and `operations` fields are two views of the same foreground work.
Do not add them together. For the Table cases, `catalog` and `table` track WAL
appends, `inventory` includes allocation journal and marker publication, and
`objects` covers immutable content and descriptors. `logical` and
`payload_bytes` count submitted frames and objects. `writes` counts backend
write attempts and `written_bytes` counts only bytes returned by successful
writes, including short writes. File and directory syncs report attempts,
successes and failures separately. These are filesystem requests. Device
traffic, heap allocations and physical media latency are unavailable.
Admission, owner work and typed Table response delivery use separate elapsed
intervals. They include waits and cannot establish CPU cost.

Require a successful exit and `read_work_complete`. An interrupted statement,
missing record, changed activation, inconsistent counts or overflow cannot
qualify a prefix. Keep failed installations private. The verifier deliberately
omits SQL, row contents and durable handles from diagnostic summaries.
The [independent I/O fixture](../interfaces/installation/read_work_test.zig)
runs with `server-direct-faults` and checks concurrent barriers against
descriptor-level counts.

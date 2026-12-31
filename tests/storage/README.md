# Storage and durable recovery checks

This owner covers accepted data, WAL/object state, bounded residency, retention
and recovery. Read the [storage reference](../../docs/handbook/reference/storage.md),
[storage runtime](../../docs/handbook/internals/storage-runtime.md) and
[contribution instructions](AGENTS.md).

| Boundary | Drivers |
| --- | --- |
| Verified JSON/XML ordered Document candidates and workbook disk reopen | [Ordered Documents](local/ordered_documents.zig); `zig build test-ordered-documents` (also under `test-components`) |
| Local objects, WAL and accepted Table maintenance process-death recovery | [Objects](local/local_objects.py), [storage faults](local/local_storage_faults.py), [collection faults](local/local_native_collection_faults.py) |
| Local native collection and maintenance | [local/](local/), [growth](local/storage_growth.py) |
| Automatic native/direct collection scheduling, restart, revocation and idle convergence | [Node collection schedule](../../apps/transit-node/local_collection_test.zig); `just test::local-catalog` |
| Local owner replacement and atomic state/block/version/intent recovery | [Recovery schedule](local/local_owner_recovery.py), [real-node fault wrapper](local/local_owner_fault_node.zig); `just test local-owner-recovery` |
| Authenticated standalone payload lifecycle | [Local payload service](local/local_payload_service.py); `just test local-payload-service` |
| Direct Table graph collection, expiry and retained pins | [Disk collection](local/direct_collection.zig), [collection process faults](local/local_native_collection_faults.py) |
| Historical acquisition, abandonment and release through real collection and cold owner reopen | [Signed and typed local lifecycle schedules](../../apps/transit-node/local_catalog_policy_test.zig); `just test::local-catalog` |
| Direct Table service, slow body/response pressure, reserved original-outcome recovery and restart | [Direct Table schedule](tables/direct_table_service.py) |
| Private Stream/KV capture publication, retained reads and cleanup across collection and replacement | [Exchange storage schedule](exchange_capture.py), [signed caller](../catalog/exchange_storage.zig); `just test::exchange-storage` |
| Competing Table and Queue decisions, lost replies, paged history and account charges across restarts | [Schedule and WAL checks](tables/token_contention.py), [instrumented node](local/token_contention_node.zig), [signed caller](../catalog/tables/direct_token_contention.zig) · `just test::direct-table-service token-contention` |
| Single-partition Table decision counts, including retries and rejections | [Signed and SQL checks](tables/token_decisions.py), [definition refusals and lost reply](tables/token_definitions.py), [stopped WAL decoder](local/table_decisions.zig) · `just test::direct-table-service token-decisions` |
| Independent review of pinned recovery and reset captures | [Saved Table runs](#verify-saved-table-recovery-runs), [fast controls](tables/test_recovery_runs.py) |
| Current token rights, final-slot races, account reservations and bounded recovery under pressure | [Installed schedules](tables/token_capacity.py), [evidence checks](tables/test_direct_table_service.py) · `just test::direct-table-service token-capacity` |
| Interrupted Table writes, sync failures, damaged tails and token reconstruction before admission | [Disk checks](tables/append_interruption.py), [I/O barriers](local/append_interruption.zig) · `just test::direct-table-service append-interruption` |
| Receipt recovery after checkpoint replacement, WAL trim, physical collection and reuse of a retired Table's name | [Signed service](tables/token_retention.py), [collector](local/direct_collection.zig) · `just test::direct-table-service token-retention` |
| Fault-proxy request joining after a failed caller, including response-error reporting | [Cleanup controls](tables/test_direct_table_service.py); included in the fast check |
| Table/KV/Stream/Queue common decision after lost statement and commit replies and two process replacements | [Signed transaction caller](../catalog/tables/direct_state_transaction.zig), [HTTP schedule](tables/direct_table_service.py); `just test::direct-mixed-transaction` |
| Service-discovered Queue programs, coordinator replacement, original attachment, mixed output and failure/cancellation continuations across lost replies and native process death | [Typed invocation caller](../catalog/tables/managed_table.zig), [HTTP schedule](tables/direct_table_service.py); signed component of `just test::managed-tables` |
| Original Stream/Queue declaration tokens across lost replies and two process replacements | [Signed declaration caller](../catalog/tables/direct_log_token.zig); `just test::direct-log-token` |
| Original Stream/Queue workload tokens across lost replies, bounded cold replay and three process replacements | [Signed workload caller](../catalog/tables/direct_log_token.zig); `just test::direct-workload-token` |
| Original payload/consume/claim results, empty selections and saved page positions across lost replies and replacement | [Signed result caller](../catalog/tables/direct_log_token.zig); `just test::direct-workload-result` |
| Paired Queue dead-letter transfer after lost replies and two process replacements | [Signed transfer caller](../catalog/tables/direct_queue_transfer.zig); `just test::direct-queue-transfer` |
| Automatic Table/Stream maintenance, retained reads, admission pressure and restart | [Method and resource observations](tables/maintenance.md), [schedule](tables/direct_table_maintenance.py), [Table caller](tables/direct_table_maintenance.zig), [Stream caller](../interfaces/native/direct_table_client.zig); `just test direct-table-maintenance` |
| Queue FIFO claims, uncertain replies, automatic retired-lease expiry and original payloads after restart | [Signed caller](tables/direct_queue.zig), [HTTP schedule](tables/direct_table_service.py); `just test direct-table-service queues` (also included in the default direct-service gate) |
| Physical codecs and independent bytes | [Codec fixtures](codecs/column_codecs.py) |
| Native semantic recovery and signed kernel assertions | [Disk storage driver](providers/storage.py), `just test::storage`; explicit completion then SIGKILL at each phase |
| Native tier/provider conformance | [MinIO operations and tier recovery](providers/s3.py), [native blocks](providers/block_native.py), [authority growth](providers/growing.py), [cold-store fixture](providers/cold_storage.py) |
| Expiry, deletion, capacity and maintenance | [retention/](retention/), [real ENOSPC](retention/capacity.py) |

Use [test recipes](../../tasks/test.just) for explicit binary and provider inputs.
Repository Python drivers use the shared test launcher. Local WAL/Table and
MinIO tier schedules preserve separate guarantees; a filename or common helper does
not establish the backend. Performance drivers and budgets live in
[performance](../performance/README.md), and application actor execution in runtime.

Physical disk, process death, injected failure and modeled power loss are
distinct evidence. Automatic runner records identify completed commands; archived
results do not qualify current source.

`just test::server-object-tier` exercises the same installed SQL, settings,
upload/eviction and cold-restart assertions on Local and Docker Compose with
real MinIO TLS. It requires Linux, Docker Compose and the pinned shell. The task
builds with the static OpenSSL inputs from the `release-checks` shell and rejects
a runtime with a dynamic loader or shared-library dependency. The
Compose profile uses one static Transit executable, host networking and a
private installation/credential bind mount; it does not qualify container network
isolation. Application worker isolation remains a reference-deployment proof.

The historical collection schedules lose replies after local service execution,
then inspect the same saved acquisition or closure. They run the native collector
with an orphan witness and reopen the complete local owner with a one-page cache.
Unpublished history, abandonment, release and an independent private pin retain
their separate obligations. This is signed JSON/typed dispatch and physical-disk
coverage; it does not exercise HTTP disconnection or host power loss. Select these
cases during iteration with `zig build test-local-catalog
-Dlocal-catalog-filter=historical -Doptimize=ReleaseSafe` in the pinned shell.

The local-owner recovery schedule publishes each fault selection atomically and
requires its exact counter before treating a request as faulted. Fault delivery
and receipt recovery share the existing 15-second original-outcome budget;
earlier transport timeouts repeat the same saved signed request. The node keeps
its two-second request deadline. An unobserved fault or an unresolved original
outcome fails the schedule and retains the private installation.

The direct Table service schedule measures backing bytes for a retained scan
whose values the public caller verifies independently. Its response-pressure
arm repeats that same immutable read on one bounded keep-alive connection with
a small client receive window. A blocked response remains charged while partial
bodies exhaust the configured aggregate allowance. Both disconnect and request
deadline schedules require all backing bytes to return to zero; signed control
inspection must still recover the original accepted operation during pressure.
The numeric record includes request limits, retained response bytes and whole-node
CPU, RSS and I/O observations. It does not treat socket buffers or the OS page
cache as part of the request allocator, or measure these schedules as latency
benchmarks.

## Fixed-cut Table flush

`just test::local-storage-faults` runs the [disk child](local/local_storage_faults.zig)
under the [process-death driver](local/local_storage_faults.py). Partition 17
holds key 1 at WAL LSN 0, a pin at 1 and key 2 at 2. The row budget fits both.
Only the exclusive cut at 2 keeps the second row in the WAL.

The probe counts staging syncs. The parent chooses the expected state from
the stop. Staging, guard denial and an incomplete acceptance frame leave two
pending rows at tail 3. A complete synced frame moves only key 1 to segment 1,
leaving key 2 pending at tail 4. Reopen and retry the original cut twice.
Only the first retry of unaccepted work can move a row. Each observation
reads the pin from WAL 0, checks both current locations and scans the recovered
tail for exactly the original two receipts. Negative controls change the cut,
duplicate publication or substitute staged locations while preserving values.

## Snapshot release during a segment merge

The same [disk driver](local/local_storage_faults.py) starts with two single-row
segments. One pin covers the first row and a second owner copies it. A one-row
maintenance budget checks skip progress separately. With a two-row budget the
automatic pass must publish a merged segment.

The parent saves both handles, then interrupts release and relocation in both
orders between target acceptance and completion. Each run stops one publication
at a staging or WAL boundary, or denies its final guard. Before retrying, the
parent checks the published WAL metadata and the recovered prefix separately.
The copy must still read segment 1. The original becomes unreadable exactly
when its release survives. After completion a repeated release and another
maintenance call leave tail 8, two original receipts and one merged segment.
The parent releases the copy last.

## Archive and checkpoint publication after a fence

The [disk driver](local/local_storage_faults.py) starts an automatic pass
over the two-row flush fixture at tail 3. The child holds the only WAL
handle. On the third guard acquisition it checks that staging synced,
advances either the writer or policy epoch and presents the old pair to
the real append. Direct archive and checkpoint calls still use two guards.

For each epoch and publication, kill the child after the fence, after
the stale append fails and requires recovery, or after the fresh append
before its reply. These are 12 distinct stops even when several recipes
run the same driver. Before retry, the [verifier](local/archive_fencing.py)
checks all three archived frames and the directory pages or compares the
checkpoint with the accepted root and chain. The parent checks the WAL
metadata before reopening and requires the old pair to fail again.

| Recovered tail | Required coverage |
| ---: | --- |
| 4 | Target through 3 with no archive coverage |
| 5 | Archive through 3 with checkpoint target 5 |
| 6 | Recovery from checkpoint 5 |
| 7 | Source 3 complete, no target and no work on the next call |

Every reopen must preserve the original pin handle, receipts at 1 and 3,
two changes through exhaustion and both zero floors. The verifier rejects
a changed target, partial coverage, stale epochs, duplicate publication
and a different pin that reads the same value.

The [native tests](../../packages/zig/transit-backend-local/src/data_test.zig)
in `just test::table-archives` and `just test::table-checkpoints` change
actual authority at the same two publications. A storage fence requires a
fresh candidate. Revocation denies publication and protected reads until
the grant returns. An unrelated grant allows publication with the current
policy revision plus one. The disk epoch tests alone cannot prove these
authorization decisions.

## Collection recovery

`just test::local-data-collection` exercises explicit Table history expiry,
snapshot retention, original receipts and admitted work through physical
collection and disk reopen. It also runs the direct profile of the shared
collection fault harness: actual SIGKILL at each observed sync, file removal,
progress publication and reply boundary. The same checks are included by the
native components/faults aggregate. Run `just test::local-native-collection` for
the native page/block profile. These component checks do not establish automatic
installed maintenance or physical power-loss behavior.

The [allocation checks](local/collection.py) reconstruct expected marker,
descriptor, payload and optional chunk checksums from known inputs. They read
[committed WAL frames](local/wal.py) separately from the private collection
checkpoint. The parent kills a fresh collector on each side of the intent
rename. Before replacement the original sweep must select the same orphan.
After replacement the saved allocation and cursor must match before any
unlink. Each subsequent stop checks the exact remaining files. A crash after
FIFO consumption leaves the old intent alongside an advanced cursor.
Two reopens must preserve the single advance and cleanup through the fixed end.

The [node schedule](../../apps/transit-node/local_collection_test.zig) reopens
with each orphan pending. Clock failure and revoked maintenance authority must
each leave the intent, candidate and consumed prefix intact. Restoring the
prerequisites lets the scheduler finish the same pass and return to idle.

The [installed case](../interfaces/README.md#installed-collection) uses the
same file checks after the [test helper](local/installed_collection.zig)
stages a block and two segments in a stopped fixture. Component cases use
controlled time and exact I/O stops. The installed case keeps the real
reader grace, with a shorter scheduler delay during traversal and sweep.
The [reuse verifier](local/collection_reuse.py) binds the older intent to
its FIFO position and reconstructs the later marker from the accepted native
epoch. A same-epoch retry and conflicting PUT must leave the inventory head
unchanged. Revocation and a separate clock fault must each preserve the old
intent. The new allocation and the consumption record both lie beyond the
pass's fixed end, so they remain verifiable after physical prefix cleanup.
An unpublished allocation can still be eligible in a later pass.

## Verify saved Table recovery runs

Use the [offline verifier](tables/recovery_runs.py) from a separate checkout
with the Git object for the tested revision. The verifier reads the lane
inventory and flake lock from that commit. Select the build explicitly
when reviewing reset coverage. A capture cannot choose its own expected
source or contract definition.

| Tested Transit commit | Direct records | SQL records |
| --- | ---: | ---: |
| [Original single-decision build](https://github.com/spoke-sh/transit/commit/cc8817bccb5831254f79da4b1a797e35dbb060d0) (default) | 20 | 2 |
| [Merged settings build](https://github.com/spoke-sh/transit/commit/7ba7b89415272dd81f3b55e43b773d5e17735696) | 20 plus 8 empty reset interruptions | 2 plus 1 reset summary |
| [Exclusive disk admission](https://github.com/spoke-sh/transit/commit/5b30b916a6a0466658e66dd11ecc94e404c2a212) | 20 plus 8 empty reset interruptions | 2 plus 1 reset summary |

Run the full `storage-query` and `interfaces-sql` lanes sequentially on
the same clean revision. Leave `TRANSIT_STATION_TRANSACTION_CASES` and
`TRANSIT_STATION_TRANSACTION_BASELINE` unset. Use an idle physical disk.
The [launcher](../runner/README.md#concurrent-local-disk-proofs) now takes
exclusive access for transactional Query, Exchange storage and transactional
Station. On `7ba7b8941`, Query bypasses admission and the other two
drivers use shared access. Check for competing jobs when reproducing that run.

For each successful `just ci clean --lane` run, keep the entire directory under
`.cache/ci/clean/` containing `preparation.json`, `preparation/` and `runs/`.
Pass the two directories in storage and SQL order from the repository root.
For a failed task, supply the retained work directory containing
`preparation.json` and `src/.cache/ci/`. The report names the first failed
task and checks any earlier completed schedules. This diagnostic always
exits nonzero. Keep each attempt separate even when a focused repeat passes.

Use the exact revision for both captures. The two reset builds share a
contract definition but their lane results cannot be paired. This example
checks the disk admission build. For the merged settings build substitute
its full revision from the table. Omit `--revision` only for the original
single-decision build.

```sh
nix develop --command python3 -B tests/runner/launch.py \
  tests/storage/tables/recovery_runs.py \
  --revision 5b30b916a6a0466658e66dd11ecc94e404c2a212 \
  "$storage_capture" "$sql_capture"
```

The report identifies the verifier checkout separately from the tested
source, contract definition, log digests and recorded binary identities.
Exit zero requires both complete lanes, untruncated installed task logs and
the [expected Table schedules](../../docs/roadmap/06-streams-queues-and-durable-runtime.md#local-table-recovery-acceptance).
Each lane's `cases` lists its recovery schedules. For the
[reset schedules](../../docs/roadmap/06-streams-queues-and-durable-runtime.md#merged-build-acceptance),
`reset_cases` lists the extra schedules. The direct retention record is
counted once and covers both sides of the reset. Compare its three
checkpoint positions and reset position in `retention`. The SQL
`reset_binaries` identify all seven roles. The node and gateway must match
both SQL decision runs within that task.

On both reset builds, two more entries under `lanes.storage-query` show
which installed checks completed. Each requires a successful task and its
own untruncated log, identified in `sha256`. They add no Table records.

| Entry | What to inspect |
| --- | --- |
| `station` | All 22 [Station cases](../runtime/README.md#private-transactional-station) in order, with the authority, caller and server identities. The verifier checks the recorded interruptions, owner restarts, replacement principals and unchanged bindings. A successful subset still fails verification. |
| `exchange` | All 22 [Exchange phase completions](exchange_capture.py) in order, the largest reported allocator peak and the reclaimed object counts for both collections. Each phase must finish with zero live bytes and a positive peak of at most 32 MiB. The retention and lifecycle collections must complete without abort and reclaim at least one and three objects respectively. |

Exchange phase records carry no per-phase source or binary identities.
Review them within the verified task and lane. The installed driver owns
the lost-reply assertions and the physical checks for expired and held
segments.

Keep the original artifacts with the report. The verifier checks consistency
within saved evidence. It cannot authenticate the archive, remeasure binaries,
inspect a private WAL or establish the console, SDK or other milestone gates.
The [fast tests](tables/test_recovery_runs.py) use synthetic captures.

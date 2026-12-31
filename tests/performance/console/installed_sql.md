# Installed SQL client latency

From the repository development shell, choose a new output file per run.

```sh
mkdir -p .cache/sql
just test installed-sql-latency .cache/sql/warm.jsonl --profile warm --rounds 2 --repeats 100
just test installed-sql-latency .cache/sql/mixed.jsonl --rounds 2 --repeats 4
```

The [driver](installed_sql.py) freezes both ReleaseSafe executables and uses
the local installation fixture with embedded roles. Each round reverses
the order of the [client adapters](sql_adapters.py). The
[Zig caller](sql_client.zig) uses the in-tree public SQL executor over a
local peer socket. The Python caller uses libpq simple queries with a
temporary password on loopback TCP with TLS off. Both have local owner
rights. Initialization and final checks use the console outside timing.
The separate console gate and installed SDK package checks still apply.

- `warm` reads one unchanged store with both clients before restarting it.
- `mixed` gives each client its own fresh store. Each sweep checks the same
  point read, empty and nonempty read-only transactions, a provisional
  update and rollback, then autocommit UPDATE, DELETE and INSERT with
  readback including the absent key. Each store starts and ends with the
  same row. Every client checks the retained value after restart.
- The default parent is `/var/tmp`. Check the actual mount, machine load,
  build identities and storage configuration before interpreting timings.
  A memory-backed `--parent` is useful for diagnosis. Run heavy workloads
  sequentially. The driver takes the local exclusive proof lock.

An `attempt` precedes each case. A `sample` records the complete interval
in nanoseconds plus per-command intervals. A transaction includes gaps
between calls inside the client. The native timer includes consumption,
terminal coverage verification and executor teardown of each result.
The executor attempts cursor release internally. Session close is
independently acknowledged. libpq validates names, integer types, values,
affected counts and transaction state through final result disposal.
`response_ns` ends on return from the respective driver call. libpq may
already have buffered the full result. Comparing those fields alone
cannot isolate server or network time.

Only a final `complete` record contains [nearest-rank summaries](sql_cases.py).
Open, three warmups per client and restart checks are separate. Samples
with native cleanup outstanding have a separate bucket. A wire completion
waits for transaction cleanup. Report both at comparable completion
boundaries before claiming a speedup. CPU deltas cover a whole session
workload. Process high-water memory and disk counters are cumulative.
These observations do not measure allocations or establish capacity.

Keep failed and truncated runs. A failure stops the workload and leaves
the isolated installation private for diagnosis. Treat a lost response
as uncertain. Inspect the original outcome before deciding on any further
work. Never use the benchmark to resume an interrupted store. The files
record per-run evidence and impose no new release budgets.

## Inspect transaction work

Use a separate fault-fixture run for dispatch and storage counts. For
example, to compare the same accessed row with four and five visible
Tables, use separate outputs.

```sh
just test installed-sql-latency .cache/sql/four.jsonl --observe-tables 4 --rounds 1
just test installed-sql-latency .cache/sql/five.jsonl --observe-tables 5 --rounds 1
```

The [observer](sql_work.py) accepts 1 through 16 visible Tables, the mixed
profile and up to four sweeps. It verifies the visible names with the
console. In this Table-only fixture every fresh BEGIN must enumerate
those objects and acquire exactly the granted set. The fixture checks
an ordinal mask for `items` and `extra1` through `extra15`. If selection
repeats before admission, retain the total work across passes and check
the single acquired set independently. An idle window
precedes each session's commands.
Each statement gets its own bounded window, joined to a single sidecar
record by a private ticket. The driver checks the total Table dispatches
against installation placement counters and checks storage totals by
operation, owner and transaction stage. Deployment status switches the observer
before sampling placement. The two samples around the statement (`inner`)
bound dispatches from below, while `placement` also covers opening and
closing the window. Differences between these bounds can include
concurrent background work. A count outside the bounds fails the run. A final `observed` requires the whole ordered
inventory, independent readback and both restart checks. Probes intervene
between calls, so this mode produces no latency percentiles.

`calls` separates client recovery work, transaction inspection, advancing
the transaction, control calls (`settle`), outcome checks and Table reads.
These are dispatch attempts. They cannot establish the number of durable
decisions or the number of steps inside one advance. Each window
requires either a native execute or one blocking wire command, except
for the idle control. These scopes include joined children. Marked
maintenance goes in `background` and unrelated unmarked work stays in
`unassigned`. Cleanup outside the request may continue independently.

`transaction` counts catalog entries examined, participants selected
and acquired, reused pins, advances, preparation and release steps.
`decided` counts advances reaching cleanup, including resumptions.
`drained` counts advances completing cleanup. Each advance has eight
steps shared between preparation and release. Compare the pending flag
on the native reply with the wire driver's progress through cleanup.

Stage times include nested work. For example, acquisition includes
pinning and both directory updates. Sync and WAL counts belong to the
innermost stage. Within that stage `sync_ns` measures the union of
observed sync intervals, including failed attempts. This includes
observer overhead and can overlap useful work. Do not sum stage times
or infer serial dependencies from sync counts.

### Compare grants on one catalog

```sh
just test installed-sql-latency .cache/sql/grants.jsonl --observe-tables 9 --grant-tables 4 --rounds 2
```

This separate read-only control enrolls a second PostgreSQL account on
the same installation. Grant SELECT on `items` and the first three extra
Tables in this example. Both sessions read the same row, run empty and
one-read transactions and check the row again after restart. The next
round reverses session order on a fresh installation. Vary the granted
count with the catalog fixed, then hold the grants fixed while adding
inaccessible objects. Preserve matching ordinary mixed runs for write
and rollback evidence.

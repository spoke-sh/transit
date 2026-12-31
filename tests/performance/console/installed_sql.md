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

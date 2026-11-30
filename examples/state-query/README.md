# Recoverable state query

`example-state-query` submits a finite SELECT over a declared Table, a binary
KV prefix or a Document collection or revision. The caller signs a specific
source cut, uploads the SQL to its declared KV and enqueues the job. A registered
worker reads that Queue and publishes the result. Its [result
service](../../apps/transit-query-host/README.md#retained-table-worker) checks
the reader's current source permissions on each page.

## Run the example

In the pinned development environment, run one of these tasks with `table`,
`kv` or `document` as the source.

```sh
just examples::query table
just examples::query-compose kv
just examples::query-reference document
```

The tasks create isolated synthetic data under disposable fixture credentials.
The Table includes nested Unicode values, nulls and integers wider than
JavaScript's exact range. The KV scan selects 41 binary keys by prefix. The
Document query reads 12 SQL rows at a single collection cut. See [placement
and recovery](docs/placement.md) for the schedule.

## Use an existing registration

Build `example-state-query` and invoke it with one JSON configuration file. Set
`url` to the signed database endpoint, `endpoint` to the trusted result service,
`seed_file` to the requester's signing key and `recovery_file` to a private
path in an existing directory. The `intent` object contains:

- The current contract `definition`, requester `connection` and worker
  `registration`, including its Queue, result store and upload store.
- A `statement` with a source name, SQL and request, row and result-byte
  limits. A KV query includes its signed binary prefix. A Document query
  includes its collection or revision acquisition and optional projection.
- The exact source `source` definition, its observed `position` and the native
  database, schema and source policy objects in `authority`.
- Distinct requester operations for `job`, `pin` and `enqueue`. A Document
  acquisition also supplies its original `document_release` operation number.

The default `upload` mode saves the admission with private file permissions and
syncs its parent directory before the first write. Repeating the operation
resumes the saved pages and returns the original Queue receipt. Preserve both
the intent and the recovery file across replacement. A changed intent or a
missing original for accepted work fails before another submission.

Set `mode` to `read` to traverse the signed result. Each output line includes
its ordinal, source basis, Arrow schema commitment, typed columns and cells.
The terminal line carries the verified row count and `complete_coverage`.
Integers use decimal strings and binary values use hexadecimal. A reader that
exits early or loses authority may have printed only a prefix.

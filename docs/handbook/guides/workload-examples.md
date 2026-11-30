# Workload examples across languages

Take one useful behavior all the way through: inspect changing task data,
record sensor observations, recover a service request, read a retained research
result or reconcile a shared incident notebook. These recipes connect application
ideas to complete examples in Python, TypeScript, Rust and Zig, plus console SQL.

Choose the outcome first. Each recipe identifies the data it preserves, the
boundary it exercises and the complete application you can run. The
[workload model](../reference/workloads.md) explains how their latency, freshness
and recovery needs differ.

The code blocks are excerpts from the linked complete applications, not standalone
scripts. Their runners supply imports/codecs, provision identities and grants,
start workers and couriers, and clean up owned fixtures. Site checks keep the
excerpts synchronized with those sources. Scenario names suggest applications
of the examples; they do not imply that a market feed, research engine or incident
management product is implemented.

## Choose a recipe

| Recipe | Language | Workload and durable boundary |
| --- | --- | --- |
| [Inspect an operational Table](#inspect-an-operational-table-with-sql) | SQL | Finite snapshot query with typed Arrow output |
| [Record sensor observations](#record-sensor-observations-with-rust) | Rust | A typed row commits with its consumed input |
| [Recover a service request](#recover-a-service-request-with-typescript) | TypeScript | Saved correlation binds a later reply to the original call |
| [Consume a retained research result](#consume-a-retained-research-result-with-python) | Python | Saved query reference and verified terminal count |
| [Share an incident notebook](#share-an-incident-notebook-with-zig) | Zig | Accepted Document revision, explicit conflicts and Unicode text |
| [Replay captured enrichment](#replay-captured-enrichment-with-zig) | Zig | Recorded connector outcome; replay performs no external request |

Use Linux x86_64 with `transit` on `PATH` for the console examples. The SDKs
are built from the checkout, not downloaded from public package registries.
The linked example guides own their build and fixture commands, including
language toolchains and disk-store/container prerequisites. Their full fixture
runs can take minutes and use disposable synthetic installations.

The local application supervisor currently hosts Zig workers. The other language
examples use their own public SDK runners; installing a Python package or Node
tarball does not register a worker with that supervisor.

## Inspect an operational Table with SQL

Complete the dataset steps in the [local quickstart](quickstart.md). From its
`.cache/docs-start` working directory, open the console:

```sh
transit console
```

```text
.mode table
.timer on
SELECT id, title, done, priority FROM tasks;
SELECT COUNT(*) FROM tasks WHERE done = FALSE;
```

After the quickstart, the first query returns both task rows with priority **1**;
the second returns **1** unfinished task. Each SELECT reads a fresh snapshot.
Change a task in another console and query again to observe the new accepted
state. The same pattern can inspect work-item states, sensor readings or keyed
features. The [SQL reference](../reference/sql.md) describes supported Table
declarations, mutations, joins, grouping and ordering.

For one statement and exit:

```sh
transit console -c 'SELECT COUNT(*) FROM tasks WHERE done = FALSE;'
```

Read the phase timings alongside the [performance reference](../reference/performance.md).
The shared SQL service owns interactive snapshots and session cleanup.
Explicit captured queries use service-owned source bindings and retain their
operation identity after disconnection. See the
[query lifecycle](../reference/queries.md#interactive-sessions).

The [recoverable query example](../../../examples/state-query/README.md) exercises
populated Table, KV and Document sources in a disposable installation
against synthetic Unicode data. It saves the original submission and checks
complete nested result coverage with bounded pages. KV requires an explicit
decoder; Document projections preserve missing, null, conflict and type-error
states instead of flattening them into an empty value.

## Record sensor observations with Rust

The [Rust Table service](https://github.com/spoke-sh/transit-sdks/blob/a20bf1909c76d2c05468de901d4d694849909094/examples/station-sdk/rust/src/lib.rs) accepts casts that insert, update
or delete a sensor reading. Its declared Table has a BIGINT primary key `id` and
a nullable BIGINT `value`. The handler gets the Table name from its binding and
passes each reading to the SQL owner as a typed parameter.

<!-- source-excerpt: examples/station-sdk/rust/src/lib.rs -->
```rust
match QueryCodec.decode(turn.body())? {
    QueryMessage::Delete { key } => turn.table(
        &format!("DELETE FROM {table} WHERE id = $1"),
        &[Some(parameter(key))],
    ),
    QueryMessage::Insert { key, value } => turn.table(
        &format!("INSERT INTO {table} (id, value) VALUES ($1, $2)"),
        &[Some(parameter(key)), value.map(parameter)],
    ),
    QueryMessage::Update { key, value } => turn.table(
        &format!("UPDATE {table} SET value = $2 WHERE id = $1"),
        &[Some(parameter(key)), value.map(parameter)],
    ),
    _ => Err(unexpected()),
}
```

The Table write commits with the Queue input. A replacement host restores the
original binding to inspect progress. The [Rust example guide](https://github.com/spoke-sh/transit-sdks/blob/a20bf1909c76d2c05468de901d4d694849909094/examples/station-sdk/rust/README.md)
describes the host configuration.

## Recover a service request with TypeScript

A workflow may need a durable answer from another worker: for example, read a
device's accumulated count before advancing a maintenance step. The executable
counter/requester pair isolates the call/reply boundary. Its `Start` event records
the call correlation; a later authenticated reply must match the peer and that
saved correlation.

The [TypeScript requester](https://github.com/spoke-sh/transit-sdks/blob/a20bf1909c76d2c05468de901d4d694849909094/examples/station-sdk/typescript/src/counter.ts) saves its correlation
in the same turn that sends the call. The reply handler checks the recorded peer
and correlation before publishing the observed value.

<!-- source-excerpt: examples/station-sdk/typescript/src/counter.ts -->
```typescript
if (kind === "cast" && message.kind === "start") {
  if ((await turn.get(requestKey)) !== undefined) throw new HandlerError("Already started");
  const id = await turn.call(
    this.#counter.inbox,
    this.#counter.pid,
    counterCodec.encode({ kind: "read" }),
  );
  await turn.put(requestKey, u64Codec.encode(id));
} else if (
  kind === "reply" &&
  message.kind === "total" &&
  origin?.kind === "actor" &&
  origin.pid === this.#counter.pid
) {
  const saved = await turn.get(requestKey);
  if (saved === undefined || u64Codec.decode(saved) !== correlation)
    throw new HandlerError("Unexpected counter correlation");
  await turn.put(observedKey, u64Codec.encode(message.value));
} else throw new HandlerError("Unexpected requester message");
```

The [TypeScript example guide](https://github.com/spoke-sh/transit-sdks/blob/a20bf1909c76d2c05468de901d4d694849909094/examples/station-sdk/typescript/README.md) describes the two
bindings, mailbox routes and grants used by the counter and requester.

## Consume a retained research result with Python

The [Python Table service](https://github.com/spoke-sh/transit-sdks/blob/a20bf1909c76d2c05468de901d4d694849909094/examples/station-sdk/python/transit_sdk_examples/query.py) includes
a reader for a retained relational query. A research job supplies its saved
reference, first ordinal and a row callback. A callback can process each row and
release it before fetching the next page.

<!-- source-excerpt: examples/station-sdk/python/transit_sdk_examples/query.py -->
```python
def read_rows(client: relational.Client, reference: relational.Reference, first_ordinal: int,
              consume: Callable[[relational.Row], None]) -> int:
    """Consume bounded pages of the original retained query and return its terminal count."""
    ordinal = first_ordinal
    while True:
        page = client.page(reference, ordinal)
        if page.complete_coverage:
            return ordinal
        if page.row is None:
            raise RuntimeError('Missing retained query row')
        consume(page.row)
        ordinal += 1
```

The reader returns the terminal count only after verified completion. Keeping
the original reference preserves the source basis across pages. The caller owns
the query's eventual release. The [Python example guide](https://github.com/spoke-sh/transit-sdks/blob/a20bf1909c76d2c05468de901d4d694849909094/examples/station-sdk/python/README.md)
describes the declaration and the retained query interface.

## Share an incident notebook with Zig

Two operators edit the title and Unicode body of a shared note while one is
disconnected. The [Document example](../../../examples/station-document/README.md)
submits the saved changes, observes both titles and resolves the conflict. After
losing an acknowledgement and reconnecting to the restarted server, the editor
recovers its original receipt once the operator restores its grant.

The reader pages through the title alternatives using its saved revision pin.

<!-- source-excerpt: examples/station-document/main.zig -->
```zig
const receipt = try self.pin(query.pin);
var cursor = (try self.read(.{ .causal_cursor = .{ .receipt = receipt, .path = query.path } })).causal_cursor;
while (!cursor.complete) {
    const page = (try self.read(.{ .causal_page = .{ .receipt = receipt, .path = query.path, .cursor = cursor } })).causal_page orelse return error.DocumentPageMissing;
    try self.print(page);
    cursor = page.cursor;
    _ = self.output.reset(.retain_capacity);
}
```

The [editor](../../../examples/station-document/main.zig) uses the same pin to
read the merged text. After a checkpoint closes the old merge epoch, the delayed
editor reads its replica progress and the reader can still inspect the change
through its retained pin.

The [Document example guide](../../../examples/station-document/README.md) owns the
complete fixture and its run commands. The same pattern can support shared
research context or an agent's evidence notebook. Current grants still govern every read; collaborative merge semantics
do not create a multi-user identity service or authorize writes. Search and
analytical projections would need their own accepted source basis and explicit
freshness; they are [planned structures](../reference/workloads.md#architectural-priorities).

## Replay captured enrichment with Zig

An enrichment step should be able to re-read a captured response even after its
remote service disappears. The [HTTP example](../../../examples/station-http/README.md)
uses a synthetic TLS POST, a separate connector worker and a recorded outcome.
After stopping the peer and removing its credential, an independently authorized reader
checks each response member and the terminal coverage.

<!-- source-excerpt: examples/exchange/DeclaredCaller.zig -->
```zig
var transcript = try Transcript.open(scratch, client, capture, chain, .captured);
var hash = std.crypto.hash.sha2.Sha256.init(.{});
var count: u64 = 0;
while (true) {
    _ = scratch.reset(.retain_capacity);
    switch (try transcript.next(scratch, client)) {
        .member => |part| if (part.kind == .response_body) {
            hash.update(part.bytes);
            count = try std.math.add(u64, count, part.bytes.len);
        },
        .complete => |end| {
            try output.print("{{\"phase\":\"replayed\",\"status\":{d},\"members\":{d},\"body_bytes\":{d},\"sha256\":\"{x}\"}}\n", .{ end.terminal.status, end.coverage.members, count, hash.finalResult() });
            return;
        },
    }
}
```

The schedule checks exactly one external send and recovery of the captured
response using the original capture and response chain.
[Complete caller](../../../examples/exchange/DeclaredCaller.zig)
For internet research, add source timestamps, content identity and extractor/model
versions; do not treat an HTTP success code as application truth. This finite
connector has explicit payload limits, and unknown remote outcomes still require
reconciliation. It supplies neither a crawler nor a general exactly-once remote
effect guarantee. Trading actions would require their own domain policy and
numeric rules, while preserving this pre-dispatch authorization boundary.

## Extend a recipe deliberately

Use [language SDKs](../reference/sdks.md) for the other supported languages and
[caller semantics](../reference/callers.md) for shared ownership and uncertainty
rules. Keep retained data independent of resident memory, record exact source
evidence, and budget background work separately from interactive/control work.
Select workload-specific measurements from the
[performance evaluation plan](../reference/performance.md#reproduce-and-compare)
before claiming scale or latency improvements.

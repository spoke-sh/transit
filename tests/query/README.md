# Query semantics and independent oracles

These checks cover planning, logical values, result completeness, snapshots and
execution. The [query reference](../../docs/handbook/reference/queries.md),
[SQL reference](../../docs/handbook/reference/sql.md) and owning contracts define
supported behavior. [Contribution instructions](AGENTS.md) preserve independent
expectations and qualification boundaries.

| Area | Entry points |
| --- | --- |
| Application source grammar, ASTs and source round-trips | [Source correspondence](https://github.com/spoke-sh/transitc/blob/main/tests/query/application_source/README.md) |
| Independent SQL grammar, plans and rewrites | [SQL checks](sql/README.md) |
| Logical values, source descriptors and codecs | [logical/](logical/), [Arrow](arrow/) |
| Spatial reference bytes, exact determinants and planar geometry | [Spatial oracle](logical/spatial.py), [compiled adapter](logical/spatial.zig); `just test::spatial` |
| Lossless string batches and encoded predicates | [Runtime oracle](logical/string_execution.py), [Zig endpoint](logical/string_execution.zig); `test::fuze-types` owns `test-string-execution` |
| File discovery, bounded reads and independent plan bytes | [File-query schedule](files/fuze_file_query.py) |
| Unified source, result, lifetime and recovery semantics | [Unified schedule](unified/unified_query.py), [codec oracle](unified/unified_codec.py), [lifecycle](unified/unified_lifecycle.py), [expiry](unified/unified_expiry.py) |
| Direct Table capture, relational work and worker replacement | [execution/](execution/), [capture](execution/direct_captured_query.py), [transactional retained jobs](execution/query_transactional.py), [relational oracle](execution/relational.py) |
| Table predicates, projections, collation and ranges | [Native Table scenarios](tables/) |
| Operation helpers with query semantics | [File operations](files/operations/), [unified operations and recovery](unified/operations/) |

`just test::named-relational` compares a [captured result](execution/direct_captured_query.zig)
before and after the [node](execution/direct_captured_query.py) merges two
single-row segments. The caller verifies signed locations, reopens the original
job and compares both source cuts. Deleting a missing key preserves freshness.
Deleting key 1 makes the source stale even though the join counts only key 0.
The self-join shares that change across aliases. A separate right Table stays
fresh. Only the terminal read verifies complete delivery.

Use the owning [test recipes](../../tasks/test.just) for native binaries, pinned
reference parsers and explicit backend choices. Python drivers use
`python3 -B tests/runner/launch.py tests/query/AREA/DRIVER.py`. Installed language
adapters remain in [SDK](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/tests/sdk/README.md); SQL wire/session assertions remain in
[interfaces](../interfaces/README.md). Benchmark workloads and active budgets
live in [performance](../performance/README.md).

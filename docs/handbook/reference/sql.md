# SQL reference

This reference describes executable Transit SQL and explicitly labeled proposals.
The [planned `.transit` source dialect](applications.md#planned-source-language-and-build-model)
adds typed, recursively composable modules and uses the same language in
`build.transit`. Its proposed compiler emits `.sql` for ordinary statement or
migration execution. Source imports and build operations are compile-time forms;
they do not become commands accepted by SQL sessions merely by appearing in a
source file. Runtime SQL support remains defined by each statement's owning
contract and the [grammar inventory](sql/grammar-surface.md).

Transit executes finite `SELECT` queries through Fuze and bounded Table writes
through the shared SQL service, accessed by native console sessions or optional
PostgreSQL/MySQL adapters. The service maps accounts and databases to catalogs;
explicit source bindings expose KV, Document and captured Table queries. Table
DDL creates, changes and drops named typed schemas through that owner. SQL
compiles to shared typed plans and never grants access. The console uses a fresh authorized snapshot
session for each query; explicit durable queries capture a source basis and
publish bounded Arrow result segments. See [query execution](queries.md).

The [database gateway](../../../apps/transit-sql-gateway/README.md) exposes a bounded
autocommit profile with typed prepared single-Table SELECT/INSERT/UPDATE/DELETE/TRUNCATE,
literal CREATE and the supported literal relational queries. It maps each
authenticated account/database to an explicit native catalog and retains admitted
writes outside socket lifetimes. Its transaction, wire-type and settings limits
are distinct from the console's full Table lifecycle surface.

In an installed `transit server`, the SQL runtime and its listeners run inside
the server-owned node, alongside the Catalog and Table owners. Signed database and native
authority calls use typed local dispatch through the same admission, locking,
recovery and policy checks as HTTP callers. Configuration settings and reload
retain their separate installation owner. The standalone `transit-sql-gateway`
uses the same [hosting library](../../../packages/zig/transit-sql-host/README.md)
with remote clients. Placement does not change accepted operation identities,
account generation fencing or completion evidence.

Transit does not claim SQL Core, full PostgreSQL, SQL/PGQ or GQL conformance.
The [checked compatibility corpus](../../../contracts/sql/README.md#compatibility-corpus)
establishes syntax and AST agreement for its declared PostgreSQL subset; execution
keeps Transit's documented types, cell states, ordering and arithmetic limits.
The [standards and data-model analysis](../internals/query-engine.md#standards-and-multiple-data-models)
explains future language targets without expanding the supported interface.
The [grammar surface inventory](sql/grammar-surface.md) labels implemented and
planned operations, including the intended graph, foreign-relation and historical
schema syntax. Planned examples are proposals, not runnable SQL.

The dedicated [authorization interface](sql/authorization.md) compiles role,
schema, grant, revoke, default-privilege and ownership statements to reviewable
typed plans. Explicit administration applies them through the native or catalog
owner; query-only transports do not acquire administrative mutation semantics.

Diagnostics distinguish malformed executable syntax from syntax unavailable on
the selected interface. Connection, source and sink declarations require native cohosted SQL. Query-only
interfaces report that their submitted declaration syntax has not been validated. An incomplete `SHOW`
requires a catalog name; it is not evidence that a named catalog is unsupported.

Cohosted native sessions support [managed Queue programs](queries.md#managed-queue-programs)
through lowered `CREATE DATAFLOW ... FROM QUEUE ... AS BEGIN ... END` SQL,
explicit executor authorization and lifecycle controls. This installed profile
uses existing native data resources and rejects effects, protected responses and
whole-program deadlines before admission. Publication, activation and invocation
completion remain separate observations.

Cohosted native sessions also support [managed Table computations](queries.md#managed-table-computations):
`CREATE DATAFLOW ... INTO ... AS SELECT ...`, explicit lifecycle controls,
`SHOW DATAFLOW`, `SHOW DATAFLOW name REVISION number` for retained revision metadata,
and metadata-only `EXPLAIN CREATE DATAFLOW`. Publication and
activation command completion are distinct from the first completed output.

```sql
CREATE DATAFLOW projection INTO output AS SELECT id FROM input;
AUTHORIZE DATAFLOW projection;
ACTIVATE DATAFLOW projection;
SHOW DATAFLOW projection;
SUSPEND DATAFLOW projection;
RESUME DATAFLOW projection;
REFRESH DATAFLOW projection;
RETIRE DATAFLOW projection;
EXPLAIN CREATE DATAFLOW preview INTO output AS SELECT id FROM input;
```

Here `input` and `output` are existing Tables with matching projected schemas.

## Statement outcomes

A statement returns a typed command completion or a logical result set. Command
kind and matched/changed counts come from the operation owner. A timeout or lost
write observation leaves the original attempt unresolved; submitting it again
can duplicate changes. SELECT, SHOW, DESCRIBE and EXPLAIN share one result
lifecycle: schema, typed row occurrences, observation and verified terminal row
count. Physical batches do not create additional results. Empty results require
verified zero-row completion; EOF, cancellation and display limits cannot prove it.

Data observations identify source cuts or exact Table cuts; independent Table
vectors do not become an atomic snapshot. Metadata identifies catalog/settings
or plan observations and known definitions without inventing a data cut. The
[shared SQL client](../../../packages/zig/transit-sql-client/README.md) owns bounded
consumption and settlement. See the [result contract](../../../contracts/SQL_RESULTS_V1.md)
for counts, lifetimes and failure semantics.

## Find an operation

| Task                                                    | Reference                                                                                                                                                                                                                                                                                |
| ------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Measure declarative components and inspect TPC coverage | [Benchmarks](benchmarks.md)                                                                                                                                                                                                                                                              |
| Compare implemented and planned grammar                 | [Grammar surface and semantic targets](sql/grammar-surface.md)                                                                                                                                                                                                                           |
| Join Tables or group integer/text values | [Table joins and grouped aggregation](sql/relational.md) |
| Read rows, filter or aggregate                          | [SELECT](sql/select.md)                                                                                                                                                                                                                                                                  |
| Understand names and literal syntax                     | [Syntax](sql/syntax.md)                                                                                                                                                                                                                                                                  |
| Check scalar types, nulls and missing values            | [Data types and cell states](sql/types.md)                                                                                                                                                                                                                                               |
| Find a function or operator                             | [Functions and operators](sql/expressions.md)                                                                                                                                                                                                                                            |
| Insert, change or remove rows                           | [INSERT](sql/insert.md), [UPDATE](sql/update.md), [DELETE](sql/delete.md) through an explicitly enabled writer, shared Zig/native ABI/port and [typed SDK callers](sdks.md#catalog-callers), or the [console](../../../apps/transit-cli/docs/console.md#writing-tables-and-catalogs) |
| Inspect definitions and plans                           | [DESCRIBE](sql/describe.md), [SHOW](sql/show.md), [settings and reload](sql/settings.md), [EXPLAIN](sql/explain.md) within the configured source scope                                                                                                                                                                    |
| Connect streams, materialize data or dispatch effects   | [Streaming and effects](sql/streaming.md)                                                                                                                                                                                                                                                |
| Define an application interface                         | [Application declarations](sql/application.md)                                                                                                                                                                                                                                           |

The console and configured database-wire adapters also execute [settings SQL](sql/settings.md): SHOW, session SET/RESET, typed metadata and authorized standalone reload. These administrative operations do not become executable through query-only interfaces.

## Support and execution

This reference covers every statement in the
[SQL grammar](../../../contracts/sql/TransitExtensions.g4), its historical snapshot
suffix, and the [application declaration grammar](../../../contracts/application/Application.g4).
Syntax recognition, query compilation and administrative publication are separate
capabilities. Each operation has an explicit support boundary:

| Status            | Meaning                                                                               |
| ----------------- | ------------------------------------------------------------------------------------- |
| Executable        | The stated interface compiles and executes the documented subset                      |
| Grammar only      | The reference parser recognizes the form; query interfaces do not execute it          |
| Separate compiler | Application definitions compile offline and use explicit publication operations       |
| Offline compiler  | State definitions parse, validate and format for review; no SQL publication operation |
| Zig integration   | An application explicitly invokes a typed helper inside its authorized Station turn   |
| Unsupported       | The form has no accepted SQL grammar or execution contract                            |

The shared SQL runtime dispatches each supported SQL family to its owning
compiler and execution interface. Console SELECT runs in that service through
authorized snapshots; captured source SELECT uses the durable Query owner.
Table mutations and configuration reloads retain their domain identities. Flight
keeps its separate finite query adapter. The kernel native gateway still carries
signed operations; the SQL session API is a distinct service boundary.

The shared direct Table runtime handles `CREATE TABLE IF NOT EXISTS` and
`DROP TABLE IF EXISTS` with frozen name conditions. If no Table mutation is
needed, it retains an unchanged catalog outcome with zero row counts. The
existing definition or absent name is checked again at acceptance; a concurrent
change rejects the operation. Retrying its operation identity returns the
original outcome under current rights, even after name reuse. The local server's
default Tables use this direct owner. Table reads and mutations do not depend on
the query worker processing an actor input; captured-query sources retain their
separate execution path.

### Diagnosing rejected SQL

The console and Flight query adapter distinguish parse errors, unsupported
constructs, reference-grammar-only families, and syntax supported through a
different interface. Recognizing a grammar-only family does not validate the
submitted statement or establish execution support. Valid syntax can still fail
source binding, type checks, budgets or current authorization.

Console parse errors include statement-relative line and byte-column coordinates,
and structured correction guidance when the compiler supplies them. Context is
bounded and no additional stored-value read is performed for diagnostics. Flight returns a compact
message with coordinates where available and a next step, without SQL excerpts.
Syntax/binding failures use INVALID_ARGUMENT; unavailable syntax or interfaces
use UNIMPLEMENTED. The [console guide](../../../apps/transit-cli/docs/console.md#sql-errors)
shows the display and explains how compile failures differ from uncertain work.

Interactive console and file-query binding errors identify the failing name,
source scope and statement location. Type mismatches include expected and
supplied types and the relevant caller-supplied scalar; text/binary previews
escape controls and show at most 32 bytes with explicit truncation. These local
details are correction context, not telemetry. They do not fetch stored values
or inaccessible catalog candidates. Parameter failures distinguish index gaps,
incompatible repeated types, missing bindings and changed prepared sources.
A typed mutation target with an unsupported schema version reports its supplied
version and the required version without inventing a SQL source position.

File-query failures retain the source path, logical record and record-start byte
when known, and the field for decoding failures. Record numbering is local to
each file and includes the CSV header; it is not a physical line number for
multiline records. A failure after output starts marks any emitted prefix as
incomplete. `LIMIT` does not bypass required source validation.

State definitions have an offline Zig compiler. Shared Zig/C ABI/native-port
catalog callers and the [console](../../../apps/transit-cli/docs/console.md#writing-tables-and-catalogs)
also publish general typed Tables, selected ALTER actions and DROP. Native SQL,
console, PostgreSQL and MySQL sessions also publish
[Stream and Queue declarations](sql/streaming.md#stream-and-queue-declarations),
[direct KV declarations and point operations](sql/create-kv.md), and
[direct Document collection declarations, queries and mutations](sql/create-document.md).
Other SQL administrative
routes, grants and connector catalog listings remain unavailable;
their examples describe syntax and do not execute in the query console. Unsupported command entries
explain the current alternatives without defining new syntax.

The console, CLI and Board use the same query v1 source and plan contract.
Flight SQL uses its configured Table subset and adapts results to primitive
Arrow int64 columns.

| Capability | Query v1 |
| --- | --- |
| Sources | One declared KV, Table or accepted Document projection |
| `SELECT *` | All one to 128 declared columns |
| Explicit projection | One to 128 output positions in the requested order; result names must be distinct |
| Output aliases | Explicit `AS name` on columns, `COUNT(*)`, `COUNT(column)` and `SUM(column)`; distinct names permit repeated inputs |
| Predicate | Boolean composition of typed comparisons and exact cell-state tests |
| Ordering | Defined source order |
| `LIMIT n` | Full u64 count; no implicit truncation when omitted |
| `COUNT(*)` | uint64, counting every cell state; Flight checks conversion to int64 |
| `COUNT(column)` | uint64, counting top-level values; skips missing/null; error/conflict fails; Flight checks conversion to int64 |
| `SUM(column)` | Checked int64 or DECIMAL(38,s); skips missing/null; error/conflict fails |
| Comparison with `NULL` | Rejected; use `IS NULL` |
| Results | Nested typed cells: value, null, missing, type error, conflict |

## Statement forms

Each statement page gives its syntax, examples, meaning and support boundary.
Start with [syntax, names and literals](sql/syntax.md) for notation and shared rules.

| Statement                                                  | Support                                                                                 | Reference                                                                 |
| ---------------------------------------------------------- | --------------------------------------------------------------------------------------- | ------------------------------------------------------------------------- |
| `SELECT`                                                   | Executable finite read in the profiles above                                            | [Projection, filtering, limits and aggregates](sql/select.md)             |
| `INSERT`                                                   | Console with explicit writer, Zig/native ABI/port and typed SDK callers; Flight rejects | [Row insertion and current application APIs](sql/insert.md)               |
| `UPDATE`                                                   | Typed predicates through the configured catalog owner                               | [State changes and commit boundaries](sql/update.md)                      |
| `DELETE`                                                   | Typed predicates through the configured catalog owner                               | [Row removal and retained history](sql/delete.md)                         |
| `CREATE CONNECTION` | Native cohosted HTTP-origin declaration and inspection | [Connector configuration and secret references](sql/create-connection.md) |
| `CREATE SOURCE` | Native cohosted declaration, inspection, retirement and DROP; no polling | [HTTP ingestion into an explicit Stream](sql/create-source.md) |
| `CREATE SINK` | Native cohosted declaration, inspection, retirement and DROP; no dispatch | [Connector effect target](sql/create-sink.md)                             |
| `CREATE TABLE`                                             | Console with explicit catalog, offline compiler and shared callers; Flight rejects      | [Columns, types and nullability](sql/create-table.md)                     |
| `ALTER TABLE`, `DROP TABLE` | Configured catalog owner and shared typed callers | [Schema evolution](sql/alter-table.md), [removing live names](sql/drop-table.md) |
| `CREATE STREAM/QUEUE`, `ALTER STREAM/QUEUE`, `DROP STREAM/QUEUE` | Shared Catalog lifecycle through native SQL, console, PostgreSQL and MySQL | [Declarations, policies and named inspection](sql/streaming.md#stream-and-queue-declarations) |
| `CREATE DOCUMENT`, `ALTER DOCUMENT`, `DROP DOCUMENT`       | Shared Catalog lifecycle and Direct Data Plane SQL/console; offline compiler also available | [Document declaration](sql/create-document.md)                            |
| `CREATE KV`, `ALTER KV`, `DROP KV`, `PUT`, `GET`           | Shared Catalog lifecycle and Direct Data Plane point operations in SQL/console | [Typed KV declaration and workload verbs](sql/create-kv.md)               |
| `GRANT`                                                    | Grammar only                                                                            | [Privilege declaration](sql/grant.md)                                     |
| `REVOKE`                                                   | Grammar only                                                                            | [Privilege revocation](sql/revoke.md)                                     |
| `SHOW`                                                     | Settings, configured database/schema/Table names and direct Table storage progress execute; connectors are grammar only | [Settings, catalogs and storage](sql/show.md) |
| `DESCRIBE`                                                 | Executable in configured scope                                                          | [Named-object description](sql/describe.md)                               |
| `EXPLAIN`                                                  | Executable for finite SELECT; no query execution                                        | [Proposed plan and output columns](sql/explain.md)                        |
| `AS OF SNAPSHOT`                                         | Retained direct Table catalog selection for SELECT and metadata                          | [Historical catalog selection](sql/as-of.md)                                        |
| `CREATE INTERFACE`, `THEME`, `SCREEN`, `BINDING`, `ACTION` | Separate application compiler; publication is explicit                                  | [Application declarations](sql/application.md)                            |

### Other SQL operations

| Operation | Current boundary |
| --- | --- |
| `DESCRIBE SELECT` | Use `EXPLAIN SELECT` for output column inspection |
| [`TRUNCATE TABLE`](tables.md#clearing-a-table) | Clear one ordinary Table in autocommit and return the removed-row count |
| Non-Table `ALTER`/`DROP` | No execution contract; selected Table ALTER/DROP are described above |
| `BEGIN`, `COMMIT`, `ROLLBACK`, savepoints | [Serializable local Table transactions](sql/transactions.md), retained cuts and explicit original-decision recovery |
| `COPY`, `MERGE`, upsert forms | No SQL import/export or mutation contract |
| `CREATE VIEW`, `CREATE MATERIALIZED VIEW` | Declare a named single-Table projection and optional filter using `CREATE VIEW`. Retire it with `DROP VIEW ... RESTRICT`. Materialized view DDL is outside this profile. [Read or inspect a view](sql/as-of.md) |
| `SUBSCRIBE`, streaming windows, event-time watermarks | No continuous SQL contract; see [streaming and effects](sql/streaming.md) |
| `PREPARE`, `EXECUTE`, parameters | [Typed templates, SDK and CLI bindings](sql/parameters.md) use a separate grammar entry; named prepared statements remain unsupported |

These forms are absent from the checked grammar. Native operations, transport
metadata and console dot commands do not establish equivalent SQL support.

## Query examples

Configure an authorized [query source](../../../packages/zig/transit-query/docs/unified-client.md)
before submitting SQL. The examples use `items`, with int64 `id` and nullable
int64 `value` columns. Configure a declared query source or create the Table in
the authorized console catalog:

```sql
SELECT * FROM items;
SELECT id, value FROM items WHERE id >= 0 LIMIT 8;
SELECT value FROM items WHERE value IS NULL;
SELECT COUNT(*) FROM items;
SELECT SUM(value) FROM items WHERE id > 0;
```

A single restricted derived-table form aggregates a limited input:

```sql
SELECT SUM(chosen.value)
FROM (SELECT value FROM items WHERE id >= 0 LIMIT 2) AS chosen;
```

An outer `LIMIT` on a direct aggregate rejects; it does not silently become a
limit on input. The inner projection must retain the aggregate column. General
subqueries, outer predicates and nested derived tables are unsupported.

## Names, literals and comparisons

The [syntax reference](sql/syntax.md) describes lexical rules and option lists;
[data types](sql/types.md) distinguishes scalar types and cell states, and
[functions and operators](sql/expressions.md) lists available expressions.
[SELECT](sql/select.md) describes clause behavior and failures.

Unquoted ASCII names fold to lowercase. Double-quoted names preserve case but
must satisfy Fuze's identifier rules. A column qualifier must match the declared
source, its explicit `AS` alias, or the restricted derived-table alias in its own
scope. The read compiler binds an explicitly supplied source; the console catalog
route resolves the current Table (in the session's default schema or an explicit
`schema.table` namespace) before binding. Schema-qualified `schema.object` names
are supported across catalog DDL (`CREATE/ALTER/DROP SCHEMA`, `CREATE/ALTER/DROP TABLE`,
`CREATE STREAM/QUEUE`, `CREATE DATAFLOW`), DML, finite queries, relational joins
and inspection statements (`SHOW`/`DESCRIBE`/`EXPLAIN`). Keywords are case-insensitive.

Literals include signed decimal int64, `TRUE`, `FALSE`, `NULL`, UTF-8 strings
with doubled single quotes and binary hex such as `'\x00ff'::bytea`. Backslashes
are literal. There are no implicit casts, E strings or dollar quotes.

Queries accept `=`, `<>`, `!=`, `<`, `<=`, `>` and `>=` under their type
rules. Operands are exactly typed,
including byte ordering for text/binary. Uint64 and float64 comparisons use explicit string literals such as
`'18446744073709551615'::uint64` and `'1.25e2'::float64`.
`IS NULL` selects explicit null, not a missing Document field. `IS MISSING`,
`IS VALUE`, `IS TYPE_ERROR` and `IS CONFLICT` select those exact states. Native
and local file queries compose predicates with NOT, AND, OR and grouping; [Boolean rules](sql/expressions.md#predicate-operators)
define precedence, unknown values, eager errors and the 64-instruction bound.

## Bounds and unsupported operations

Input is at most 1 MiB (1,048,576 UTF-8 bytes) per statement. The scalar query profile bounds names to 16
ASCII identifier bytes; general Table and relational names admit 255 UTF-8
bytes. Nested block comments are bounded to 16 levels. One optional semicolon, whitespace,
line comments and nested block comments are accepted. Additional statements and
trailing tokens fail. Durable requests use an explicitly budgeted finite plan
upload.

The separately configured [relational Table profile](sql/relational.md) supports
one inner/left int64 or UTF-8 equijoin and grouped COUNT/SUM. Sorting, arithmetic, general
casts and continuous queries remain unsupported.
Public query transports reject writes. Applications can explicitly integrate
the [bounded Table mutation helper](sql/insert.md) in their fenced writer.
`CREATE TABLE/KV/DOCUMENT` compile offline through Fuze's
[`Declaration` API](../../../contracts/STATE_DECLARATION_V1.md). General typed
Tables can also be created, altered and dropped through the configured catalog
console and [catalog SDK callers](sdks.md#catalog-callers); native provisioning
and query/mutation policy remain separate. Other `CREATE`
forms, `GRANT`, `REVOKE` and connector forms of `SHOW` in the
[reference grammar](../../../contracts/sql/README.md) are grammar-only.
None executes in the console, Board query workspace or Flight SQL.

This is not PostgreSQL execution compatibility. The checked corpus establishes
selected parser/AST agreement. Fuze's ordered, checked int64 sum differs from
PostgreSQL's widened numeric result. No optimizer rewrite is enabled by the
separate rewrite proofs.

See [query SQL v1](../../../packages/zig/transit-fuze/docs/unified-sql.md) for compiler
APIs, exact error families and source-binding rules. The
[console guide](../../../apps/transit-cli/docs/console.md) explains explicit submission,
namespace selection, completion and recovery after a lost response.

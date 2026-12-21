# SQL grammar and rewrite proofs

Application source roots (`IMPORT`, `DEPENDENCY`, `CREATE MODULE`, `CREATE
INTERFACE`, `CREATE TARGET`, `CREATE TEST TARGET`, `TEST` and runner assertions) belong to the separate
[application source contract](../APPLICATION_SOURCE_V1.md) and `transitc-compiler`.
They are not executable SQL statements or additions to the runtime ANTLR root.
Their emitted Table SQL uses the existing typed owners described here. The
independent [source grammar](https://github.com/spoke-sh/transitc/blob/main/contracts/application-source/README.md) imports this SQL
reference with a distinct source root and typed-hole rules; it adds no runtime
statements to this root. The shared `SqlScript.Compiler` framer admits 1 MiB application source files and 2 MiB
migration files, with 1 MiB executable statements framed incrementally without heap allocation.


The public [SQL statement reference](../../docs/handbook/reference/sql.md#statement-forms)
covers every statement below with syntax, examples and execution limits, including
the [historical snapshot suffix](../../docs/handbook/reference/sql/as-of.md).
The [grammar surface inventory](../../docs/handbook/reference/sql/grammar-surface.md)
separates implemented profiles, checked grammar, proposed syntax and undecided
syntax. Column `COLLATE UTF8_BINARY`, `ASCII_CI`, `EBCDIC_CP037`,
`EBCDIC_037_PAD` and `EBCDIC_1047_NOPAD` clauses
belong to the checked Table grammar. Proposed graph, foreign-relation, physical
encoding (`ENCODING`), expression collation and branching examples remain outside
this checked grammar. `AS OF SNAPSHOT` optionally selects a retained namespace
with `IN SCHEMA name`; it is a statement-level suffix over the
exact retained catalog; its quoted selector is validated by `HistoricalSql`
before names are resolved. The former ambiguous integer system-time fragment
is removed. `FOR SYSTEM_TIME` remains reserved for temporal-table semantics.

Companion declarations `RANGE<T>`, `MULTIRANGE<T>` and `VECTOR(dim, element)`
belong to the checked Table grammar. Column `ROUNDING`, `METRIC` and
`TIMEZONE 'zone' TZDB 'version' TZIF X'hex'` clauses lower through the same
typed schema validator. Their exact supported combinations follow the
[schema contract](../TABLE_SCHEMA_V1.md); declaring them does not enable an
unimplemented expression or transport.

The `mutationStatement` rule includes [TRUNCATE TABLE](../TABLE_DML_V1.md#truncate-table)
with one qualified name. Its typed action has no predicate or row input.

The reference grammar covers finite SELECT, general typed Table DDL/DML and
administrative extension syntax. `TransitExtensions.g4` is the checked reference;
generated Python/ANTLR files stay in `.cache/verification/sql`, outside production.
The Zig compilers lower against explicit schemas and source commitments. General
Table statements share `TableDdl`, `TableDml`, `TableSelect`, typed literals and
logical descriptors; the source-bound logical query plan uses canonical `FQP1`
bytes. Runtime authorization and storage publication remain separate from parsing.

`SourceSql` parses `CREATE SOURCE ... FROM HTTP CONNECTION ... INTO STREAM ...`
with typed GET/path/duration/byte options, connection origins, lifecycle controls
and inspection/EXPLAIN forms. The reference grammar requires the explicit Stream
destination. The previous adapter declaration without INTO is removed. Neither
parser performs publication or dispatches HTTP. The native cohosted SQL service
uses the shared Catalog owner for durable CONNECTION/SOURCE/SINK declarations,
inspection, retirement and restricted DROP. The [source contract](../SOURCE_V1.md)
distinguishes that installed profile from future activation and capture gates.
Application HTTP sinks require the explicit bounded transport options in
[CREATE SINK](../../docs/handbook/reference/sql/create-sink.md). They bind an
exact connection without a Stream destination or polling executor.

`LogDdl` owns dedicated Stream/Queue CREATE, policy ALTER, RENAME and DROP
compilation, sharing the logical column grammar with `TableDdl`. `DocumentDdl`
owns Direct Data Plane Document collection CREATE, ALTER and DROP compilation
with `profile` (`versioned` or `causal_crdt`) and `retention` policy options.
`KVDdl` and `KVWorkloadSql` own Direct Data Plane KV CREATE, RENAME, DROP,
conditional/unconditional `PUT INTO`, point `GET FROM`, and keyed `DELETE FROM`
compilation. The independent
`corpus/log-declarations.json` cases cover defaults, routing, retention, FIFO,
limits and unsupported options through `just test::table-ddl-sql`. Named
`SHOW STREAM/QUEUE` and `DESCRIBE STREAM/QUEUE` use the ordinary SQL metadata
result lifecycle. The [executable profile](../../docs/handbook/reference/sql/streaming.md#stream-and-queue-declarations)
lists exact options and limits. `SHOW STREAMS` and `SHOW QUEUES` use bounded
Catalog pages with current disclosure checks. `just test::sql-log-declarations`
exercises native, PostgreSQL, MySQL and console declarations and appends,
original-token/result recovery and buffered denial.

`LogAppendSql` has a dedicated `logAppendStatement` compiler root; its command
also belongs to the ordinary SQL statement grammar. It binds `PRODUCE INTO` and
`ENQUEUE INTO` to an explicit schema, shares typed VALUES/defaults with Table
binding, and owns its dedicated metadata and RETURNING clauses:

```text
PRODUCE INTO name [(columns)] VALUES (values) [, (values)]
  [PARTITION operand]
  [PRODUCER ID operand EPOCH operand SEQUENCE operand]
  [RETURNING * | column [AS name] [, column [AS name]]]

ENQUEUE INTO name [(columns)] VALUES (values) [, (values)]
  [PARTITION operand]
  [PRODUCER ID operand EPOCH operand SEQUENCE operand]
  [WITH (visible_at = operand)]
  [RETURNING * | column [AS name] [, column [AS name]]]
```

`DEFAULT VALUES` replaces the column/VALUES portion. Row and metadata operands
share typed `$n` parameters; the MySQL dialect also binds positional `?` and
backtick names. Partition operands are unsigned integers fitting 32 bits.
Producer UUID, epoch and sequence must be nonzero. Queue visibility is a UTC
timestamp at or after the Unix epoch with whole-millisecond precision. NULL
metadata is refused. The Catalog adapter validates declared routing and limits,
then freezes the exact original native operation before token admission.
Current authority is checked by the native owner at admission and disclosure.

RETURNING expands `*` to application columns only; unqualified `_partition` and
`_offset` select native metadata. Qualify a colliding application column with
its source name. The current FQP1 layout cannot contain both that column and its
same-named metadata field; preparation refuses this combination. Output names
must be distinct. Repeated input fields with distinct aliases share one frozen
input field. Aggregates, predicates and LIMIT are outside append RETURNING.
The projection is encoded only against the final original native binding.
The [append corpus](corpus/log-appends.json), exercised by
`just test::table-dml-sql`, compares the dedicated grammar, canonical typed row
bytes, metadata and projections independently. Installed SQL checks separately
exercise routing, durable publication and original-result delivery. One append
targets one partition; cross-partition rows are refused before admission. An
explicit partition is required for a multi-partition declaration without a hash
key. These forms are excluded from attached interactive transactions until
their shared transaction lowering is implemented.

`LogConsumeSql.Prepared` is a pure compiler with a separate checked
`logConsumeStatement` root and a command in the ordinary statement grammar.
The SQL service admits positional and explicitly assigned grouped reads,
including bounded WAIT:

```text
CONSUME * | column [AS name] [, column [AS name]]
  FROM name [AS alias] [GROUP binary-or-parameter]
  [WHERE predicate] [LIMIT integer-or-parameter] [WAIT text-or-parameter]
```

Preparation owns the supplied schema, projection, Boolean/state predicate and
one typed parameter namespace. It returns an independent logical plan, input
field layout, explicit native assignment/checkpoint descriptor and wait duration. Unqualified `_partition`
and `_offset` are unsigned metadata fields; star includes application columns
only, even when a predicate needs metadata. The same physical-name collision
refusal as append projections applies. Predicates preserve declared collations.
GROUP decodes the bounded `StreamHandle.Group` binary envelope. Waits accept positive whole `ms`, `s` or `m`
durations fitting unsigned 32-bit milliseconds; the native owner must still
enforce its wait policy. NULL metadata, aggregate/derived sources, joins,
sorting and extra statements are refused. The MySQL compiler dialect supports
positional parameters and backtick names.

LIMIT is a logical output bound, not an offset interval or proof of completed
native coverage. The schema fingerprint used during pure preparation is not a
native operation/result binding. This helper performs no capture, group lookup,
assignment, admission, waiting or offset settlement. `DirectLogPreparedConsume`
binds the read to an exact catalog definition and native operation,
then freezes its plan as an original workload result. A multi-partition Stream
requires a predicate whose conservative metadata bounds select one partition,
or a matching explicit group descriptor.
Lower offset bounds select the starting position; upper comparisons remain row
predicates within the accepted native cut. Ambiguous or contradictory routing
is refused by this adapter. WAIT freezes a 1–1000 ms policy with the original
SQL operation; its open upper frontier waits for an offset after the saved
start/checkpoint. Filters and LIMIT do not change readiness. Timeout leaves
pending original work, and only explicit resume begins another bounded attempt. A group starts at its supplied checkpoint;
offset predicates cannot skip untraversed group input. The [consumption corpus](corpus/log-consumes.json)
uses independent expected layouts and five-row predicate outcomes through
`just test::table-dml-sql`; those checks establish preparation only.

`LogOffsetSql.Prepared` admits `COMMIT OFFSET ON STREAM name RECEIPT
binary-or-parameter`. The binary `StreamHandle.Progress` contains the original
read receipt and authenticated traversal boundaries; the native owner supplies
settlement authority. This command is distinct from interactive COMMIT and has
no row schema or relational matched/changed counts. See the
[Stream contract](../STREAM_V1.md#sql-assignment-and-progress-descriptors).

`LogClaimSql.Prepared` has a dedicated preparation-only `logClaimStatement` root:

```text
CLAIM * | column [AS name] [, column [AS name]]
  FROM name [AS alias] [WHERE predicate] [LIMIT integer-or-parameter]
  WITH LEASE text-or-parameter [WAIT text-or-parameter]
```

The schema, projection, predicate and one parameter namespace are owned exactly
as for consumption. Application columns and `_partition`/`_offset` can select
work. `_lease_epoch`, `_attempt` and binary `_receipt_handle` are generated acquisition outputs: they can
be projected, but predicates on them are refused. Star includes application
columns only. LIMIT is a positive unsigned 32-bit acquisition maximum; omission
leaves it for the declaration owner to resolve. It is removed from the bound
logical output limit so a later adapter cannot hide already leased rows.
WITH LEASE is required. Lease and optional WAIT accept positive whole ms/s/m
text, within unsigned 64-bit milliseconds for leases and unsigned 32-bit
milliseconds for waits. Native policy enforcement is still required. NULL operands, invalid budgets and unsafe statement shapes are refused.

The predicate runs before lease acquisition, preserving Queue ordering and
original selection. The shared SQL service requires conservative routing to one
exact partition and freezes Fuze's owned, schema/collation-bound predicate in the
native claim. Payload, `_partition` and `_offset` conditions use the same typed
Boolean semantics; lease fields remain projection-only. Catalog freezes an
unfiltered original-result projection. Native readiness, selection and replay
share the same bounded evaluator; scan exhaustion is a refusal, never an empty
or partially acquired result. Receipt handles, ACK/NACK and lease extension use the
Catalog settlement adapter and shared original-result lifecycle. The
[claim corpus](corpus/log-claims.json) independently checks
five-row predicates, projections, lease metadata and acquisition budgets through
`just test::table-dml-sql` without asserting acquisition or settlement.

`LogSettlementSql.Prepared` owns dedicated ACK, NACK and extension syntax:

```text
ACK ON QUEUE name RECEIPT binary-literal-or-parameter
NACK ON QUEUE name RECEIPT binary-literal-or-parameter
  [WITH (visible_at = timestamp-literal-or-parameter)]
EXTEND LEASE ON QUEUE name RECEIPT binary-literal-or-parameter BY text-or-parameter
```

Its two possible operand sites share one typed, gap-free parameter namespace.
Receipt parameters are binary; BY is UTF-8; visible_at is a UTC timestamp.
NULLs, foreign definitions, malformed receipts, nonpositive durations and deadline overflow refuse. Binding owns the
lease by value and computes extension from its recorded deadline without reading
a clock. NACK freezes an absolute requested visibility time in whole milliseconds
at or after the Unix epoch, defaulting to zero. It performs no clock read and
does not calculate retry backoff: the native owner takes the later of that
request and its policy deadline at acceptance. A retry keeps that same request;
changing a relative wall-clock delay during recovery is forbidden. Reasons and
relative delay syntax are outside this profile. The
[settlement corpus](corpus/log-settlements.json) independently constructs QLH1 bytes and checks these results. None of these pure checks grants
a live lease or establishes native completion. The SQL Catalog adapter binds
these statements; renewal returns the original accepted extension's binary
handle as a one-row result, while ACK and NACK complete as commands.

Table schemas and projections admit up to 128 columns. Logical types, parameter
bounds, row budgets and operator/transport capabilities are checked by their
owning compiler and runtime. Reference grammar acceptance alone does not enable
a SQL entry point or an operator on every stored type. The
[proof ledger](../../docs/history/qualification/README.md) records independent grammar, schema, plan
and result checks. No optimizer rewrite is enabled.

`parameterTemplate` is a separate checked root for the explicit Zig
`Prepared` compiler. It permits typed `$n` comparison and LIMIT operands;
the source-only compiler still rejects unresolved placeholders. The shared `statement` grammar also admits prepared Table SQL; execution requires exact typed bindings. The
[parameter contract](../SQL_PARAMETERS_V1.md) and
[shared corpus](corpus/parameters.json) define its exact scope. This does not
enable named PREPARE/EXECUTE. The CLI and SDKs submit explicit typed bindings
through the shared compiler; see the parameter contract.

`configurationSelect`, `sessionSettingStatement` and the settings alternatives
of `showStatement` belong to the shared query package's `SettingsSql` compiler.
It lowers typed metadata predicates/projections through Fuze's `TableSelect`;
administrative reload remains a separate explicit execution operation. See
[settings SQL](../../docs/handbook/reference/sql/settings.md) for its bounded profile.

`SHOW STORAGE` reads the signed native node storage observation under a current
realm-wide inspection grant. It reports the resolved root, aggregate allocation
limits/use and volatile maintenance activity. Null fields mean unavailable.

`SHOW STORAGE FOR name` belongs to the shared SQL session's direct Table
inspection adapter. It returns one typed row from the signed direct Table
`storage` operation under current metadata-inspection rights. It does not pin a
snapshot, flush data or invoke the application runtime. The console and database
wire adapters share this operation; query-source-only and Flight SELECT entry
points do not accept it. `STORAGE` remains a contextual identifier, including in
dotted setting names. See [SHOW](../../docs/handbook/reference/sql/show.md) for the
bounded backlog and accepted-frontier semantics.

`transactionStatement` lowers through `transit-sql.TransactionSql` to the shared
session controls. It accepts serializable or read-only BEGIN/START, COMMIT,
ROLLBACK and named savepoint controls. Other isolation levels, chaining, nested
transactions and implicit commits are excluded. See
[transactions](../../docs/handbook/reference/sql/transactions.md).

## Capability ledger

[standards-ledger.json](standards-ledger.json) is the neutral owner of the
capability inventory. Each entry records its public parse, lowering, execution,
recovery and transport scope separately. An implemented entry covers only its
stated profile and deviations; it does not certify an entire ISO feature or
promote a standalone helper to SQL support. Physical-codec entries describe
typed TableSchema admission; SQL `ENCODING` remains reference-only.

`tests/query/logical/standards_ledger.py --write` regenerates the ledger digest and
its Zig projection, `StandardsLedgerData.zig`, and the generated capability
summary in the [grammar inventory](../../docs/handbook/reference/sql/grammar-surface.md#capability-ledger).
Feature records require an explicit public profile, evidence sources and a
`reference_verified` flag; unverified edition/clause labels are not standards
conformance claims. The Transit-authored MIT compiler cases bind a feature to an
actual `table_ddl`, `table_ddl_catalog`, `relational_sql` or `inspection` entry point and its expected
acceptance. Fuze executes those cases against the production compiler.
The catalog DDL cases supply exact parent metadata to the production resolver;
they do not publish a constraint or assert runtime authorization. Positive cases
require an implemented parse profile; negative cases also cover exclusions within
implemented profiles. The check compares every field, rejects dependency cycles
and contradictory positive expectations, and verifies the generated public summary. This is a consistency
check. Actual compiler tests and installed SQL session tests establish behavior;
file presence and fixture regeneration do not establish execution or recovery.

The ledger's `stage_checks` maps every implemented feature and text-collation
stage to a registered CI task, named source case, boundary and admitted profile.
Compiler checks can cover only parse/lower; execution, recovery and transport
have separate owners. The validator rejects missing stage owners, stale case
markers and unregistered tasks, with negative controls for each. Physical codecs
retain their separate typed TableSchema admission profile. This map identifies
what to run; exact-source passing and failed results belong in the
[qualification history](../../docs/history/qualification/README.md).

## Reproducible reference checks

From the pinned development shell:

```sh
just test::sql             # includes grammar + Zig AST/plan + Arrow checks
just test::sql-grammar     # reference-only focused check
just test::table-ddl-sql   # general schemas and selected evolution
just test::table-dml-sql   # typed mutation plans; no publication claim
just test::sql-rewrites
just test::diagnostic-grammar # parser branches and actual compiler diagnostics
```

[sql-tools.nix](../../nix/sql-tools.nix), exported by `flake.nix`, selects ANTLR
4.13.2, Lean 4.29.1 and pglast 7.13 from the existing `flake.lock`. The latter
packages `libpg_query`'s PostgreSQL 17.7 parser. These are verification tools;
none is a Fuze runtime dependency. No lock update or compiler upgrade is needed.
The bindings shell roots this optional closure for CI caching.

The grammar recipe regenerates with `-Werror`, requires empty diagnostics,
and parses the shared corpus with exact ambiguity detection enabled. This
establishes no reported generation conflicts or ambiguities on those inputs;
it is not a proof of global grammar unambiguity.

## Compatibility corpus

[statements.json](corpus/statements.json) includes 14 unchanged statements from
PostgreSQL **REL_17_5** `int8.sql` and `select.sql`. Vendored excerpts preserve
original text; the manifest records original URLs, line ranges and SHA-256 hashes
of both complete upstream files and excerpts. The [upstream license](corpus/POSTGRES-COPYRIGHT)
applies to those excerpts. Qualification verifies excerpt hashes and each
statement's exact correspondence to the vendored lines without a network fetch.

The remaining Transit-authored cases cover operators, signed integer boundaries,
nulls, boolean/text/binary literals, projections, comments, input limits,
aggregates and compilation exclusions. ANTLR and `libpg_query` must produce the
same normalized AST for every positive case, including statements deliberately
rejected later for schema, type or limit reasons. Negative cases require complete
input rejection; prefixes and additional statements cannot pass as one query.

“Compatible” here means acceptance and AST agreement for this declared subset,
under `standard_conforming_strings=on`. It does **not** mean all PostgreSQL SQL
is accepted, full execution equivalence, or a formal superset theorem. In
particular, Fuze's checked int64 sum differs from PostgreSQL's widened numeric
sum. Finite source traversal follows each source's declared identity/index order;
this does not implement SQL `ORDER BY`.
DDL and connector extensions are additive syntax, not PostgreSQL compatibility
cases. The separate [mutation corpus](corpus/mutations.json) compares bounded
Table syntax and exact typed `FDM1` plan bytes against an independent Python
interpretation, including omitted/defaulted fields and compound literals. These
compiler checks do not claim stored-row uniqueness, public admission or native
recovery; the Table storage and native schedules qualify those separately. The Transit-specific state predicates use independent ANTLR/Arrow
fixtures; uint64/float64 type suffixes have parser agreement without claiming
PostgreSQL has those builtin types. Broader regression suites, fuzz discovery and server execution comparison
remain outside this evidence.

## Grammar coverage

The ordinary `statement` read grammar permits one source, an optional Boolean predicate over typed comparisons and exact cell-state tests,
a projection bounded by the declared schema or star, row output, `COUNT(*)`, `COUNT(column)`, and `SUM(column)`. Identifiers
fold to lowercase unless quoted. Column qualification is optional; `FROM source
AS alias` makes the alias its column qualifier. The finite scalar compiler requires
`AS`; the general Table compiler also admits implicit source aliases and
`source.*` or `alias.*` as a complete projection. The qualifier must match the
visible source name; an alias hides the original name. The restricted
aggregate input subquery has a separate outer alias. Row projections and
aggregates accept explicit `AS name` output aliases. Output names are distinct;
an inner projection's renamed columns are available to the outer aggregate,
while predicates resolve original source columns. Strings
escape quotes by doubling them; bytea literals use `'\x00ff'::bytea`. Keywords
are case-insensitive. Line/block comments and one optional terminator are admitted.
The production profile additionally bounds names, literals, statement size and
comment nesting; grammar acceptance alone does not validate those budgets.
NOT binds before AND, which binds before OR; parentheses override precedence.
The production parser admits 64 postfix instructions and a 64-entry stack for
pending operators/group delimiters. It preserves source order and owns compact
literal storage within the statement byte bound. Native and local file SQL execute these
programs with the same three-valued, eager first-error semantics. Each plan
profile validates atoms against its own admitted logical types and byte budgets.

`SELECT count(*) FROM (SELECT * FROM items WHERE id > 0 LIMIT 2) AS chosen`
spells Fuze's filter → limit → aggregate order. A direct aggregate's outer
`LIMIT` is syntactically recognized but cannot be lowered as an input limit.
No optimizer rewrite is implied. General subqueries, sorting,
expression arithmetic, general casts,
and adjacent-string concatenation
are outside the grammar. `AS OF` remains a separately checked fragment.

`relationalQuery` is a separate checked root for the explicit Table and finite
Stream slice relational profile. It accepts optional EXPLAIN, one or two Table or
`STREAM_SLICE(...)` targets with explicit or
implicit aliases, one inner/left equijoin, `*` or mixed column/COUNT/SUM selections,
Boolean WHERE, GROUP BY, HAVING, ORDER BY (`ASC`/`DESC`, `NULLS FIRST`/`NULLS LAST`)
and LIMIT. The [relational corpus](corpus/relational.json)
compares normalized sources, aliases, outputs, joins, group keys, HAVING
predicates, ORDER BY items, LIMIT and predicate
instruction order across ANTLR, PostgreSQL and production Zig. `just
test::relational-sql` executes this comparison and is included in `test::sql`.
The `statement` root includes this relational selection and retains the existing limited derived-table aggregate form. Contextual join/group/order words remain identifiers where the existing
language allows them; unquoted implicit source aliases cannot consume clause
words. Joined `*` expands both schemas in source/column order with
`source_alias.column` output labels; single-Table `*` keeps the original names.
Qualified stars select just the named source in declared column order and retain
its column names. Mixed star/explicit selections are excluded. Type admission,
distinct output names, grouping legality, source rights
and execution budgets remain semantic checks. DISTINCT, OFFSET,
additional joins and arbitrary infix expressions are excluded from the relational root. WHERE, HAVING and LIMIT admit typed parameters. Single-Table projections and ordering admit the shared bounded scalar functions. Executable relational comparisons use the admitted scalar descriptors and NULL-state tests.

`TableDdl.compile` owns general CREATE/ALTER/DROP compilation. CREATE defaults
to nullable columns and supports aliases, logical descriptors, deterministic
typed defaults and explicit single/composite primary keys. ALTER binds stable
column identities to the original schema and defines a complete successor;
existing-row validation and atomic publication remain runtime obligations. DROP
binds the original object under RESTRICT semantics and preserves retained evidence.
The [schema contract](../TABLE_SCHEMA_V1.md), [DDL contract](../TABLE_DDL_V1.md)
and [Table reference](../../docs/handbook/reference/tables.md) own exact semantics.

`TableDml.compile` binds INSERT column lists or positional rows, omitted/defaulted
fields, multiple constant assignments and Boolean/state predicates. `FDM1`
encodes the original schema fingerprint, exact typed values and ordered predicate
program. Native publication accepts the complete operation or a truthful rejected
outcome; a compiled plan alone proves neither acceptance nor application.

The [declaration corpus](corpus/declarations.json) compares independent ANTLR
schema construction, aliases/defaults/keys, canonical `FTS1` bytes and selected
ALTER/DROP results. Offline KV/Document compilation retains its separate owned
definitions and review formatting. These are not PostgreSQL DDL compatibility
or administrative execution checks. General Table execution uses the configured,
authorized direct catalog owner. CREATE performs recoverable native registration
and Table publication under current policy; offline compilation performs neither.
Ownership and applicable default grants govern the resulting object's access.
Query-only transports continue to reject writes and administration.

`authorizationStatement` is the dedicated role/schema/privilege compiler root.
It includes selected GRANT/REVOKE, membership options, creator/schema defaults,
ownership and explicit SET/RESET ROLE. Production `AuthorizationSql` validates
name/statement bounds, option duplication, privilege applicability and PUBLIC
restrictions. Catalog lowering resolves stable IDs at one policy basis; native
and catalog owners perform explicit preparation/publication. The
[authorization reference](../../docs/handbook/reference/sql/authorization.md) identifies
executable interfaces and limits. Query-only roots do not apply policy changes.

Connector forms beyond the selected HTTP declaration profiles remain
grammar-only. No offline declaration resolves credentials, provisions
resources or authorizes external effects.

## Lean scope

[FuzeRewrite.lean](FuzeRewrite.lean) has four complete Lean 4.29.1 theorems:

| Theorem                                 | Exact claim / premises                                                                                                        | Printed axioms |
| --------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------- | -------------- |
| `filter_reorder_preserves_selection`    | Reordering two total boolean predicates preserves selected rows and order                                                     | `propext`      |
| `projection_pruning_preserves_rows`     | Final projection factors through retained fields, preserving output values and field/row order                                | `propext`      |
| `predicate_pushdown_through_projection` | A fallible predicate factors through a total projection; moving it before projection preserves rows and the exact first error | None           |
| `pushdown_preserves_downstream_errors`  | The same downstream fallible consumer receives the same rows or earlier error after that pushdown                             | None           |

The recipe requires these named theorems, rejects Lean errors/warnings and
`sorryAx`, and checks the printed axiom sets. No deferred theorem is represented
by a placeholder proof. Moving limits across filters and reassociating checked
int64 sums are generally false and are not asserted. Partial/effectful projection
rewrites need additional premises; implementation refinement remains deferred.

The correspondence note maps validated `Plan.matches` predicates, null selection,
ordered projections and `Stream.step`'s unchanged limit/sum consumer to the
abstract model. It is an explicit assumption, not a proof about Zig or Arrow.
Schema validation precedes execution. Source identity, current authorization,
allocation failure, cancellation and retained-source availability require their
own implementation qualification. No optimizer rewrite is enabled by these
proofs, and the downstream theorem does not prove moving a limit or aggregate.

`ManagedSql` lowers the native cohosted managed Table forms in `managedCommand`.
CREATE DATAFLOW targets an existing output Table; controls, SHOW DATAFLOW and
EXPLAIN CREATE DATAFLOW share the typed owner's identities and checks. The
[managed profile](../../docs/handbook/reference/queries.md#managed-table-computations)
limits execution to one Table and finite recomputation. Parser acceptance does
not enable these declarations on PostgreSQL/MySQL or standalone gateways.

Lowered ordered Queue bodies use the separate production `ApplicationProgram`
parser and its [frozen consumer corpus](../../tests/fixtures/application-programs/README.md).
The ANTLR `managedCommand` root does not yet describe those bodies. The
[installed Queue profile](../../docs/handbook/reference/queries.md#managed-queue-programs)
binds native definitions and runs the public-data subset through the same SQL
service. Its explicit role controls, publisher inspection and rejected host
facilities are defined in [APPLICATION_PROGRAM_V1](../APPLICATION_PROGRAM_V1.md#installed-sql-profile).

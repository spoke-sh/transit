# Typed SQL parameter compilation v1

This contract defines caller-owned finite query templates in Zig Fuze. The
separate `Sql.parseTemplate` entry point accepts `$n` in the right operand of
the existing comparison predicate and in a `LIMIT` position. The ordinary
source parser rejects unresolved parameters; prepared Table service routes require exact typed bindings.
Named `PREPARE`, `EXECUTE`, prepared-state persistence and file-query parameters
are not implemented. The shared query boundary exposes the one-shot compilation
operation below. All ten SDKs expose it through typed one-shot compilation
methods returning an ordinary owned bundle. The console accepts explicit
`--parameters FILE` with `-c SQL`; both console and durable SQL shell accept
`.execute FILE` with a shared compilation request. The
[CLI contract](TRANSIT_CLI_V1.md#explicit-sql-bindings) defines input ownership,
bounds and unchanged saved-operation recovery.

## Syntax and typing

The [reference grammar](sql/TransitExtensions.g4) exposes `parameterTemplate`
for the source-only compiler, while `statement` also admits prepared Table SQL. All existing finite SELECT name, text, comment,
projection, qualifier and aggregate restrictions still apply. A parameter is not
an identifier, expression, cast, sign-prefixed literal or string interpolation.
Quoted strings and comments retain literal `$` bytes.

Ordinals are positive decimal u32 values, one-based and contiguous through the
greatest used index. Leading zeros identify the same ordinal (`$01` is `$1`).
Zero, missing digits and overflow reject. A sparse ordinal rejects during
preparation. The parameter-count bound derives from the comparison and two
LIMIT grammar sites; it does not bound retained application collection size.
The ordinary aggregate restriction still rejects an outer LIMIT, including a
parameterized outer LIMIT.

Comparison parameters have exactly the resolved input column's type: int64,
uint64, finite float64, boolean, UTF-8 or binary. LIMIT parameters are uint64.
Repeated uses of an ordinal must require the same type. Output aliases do not
enter predicate scope. Binding neither coerces types nor introduces null,
missing, conflict or type-error parameter values. Those source cell states keep
the existing comparison and aggregation semantics.

Bindings provide exactly one scalar per ordinal, in ordinal order. Scalars use
`Unified.Scalar` and its existing value, UTF-8 and 4096-byte limits. The shared
neutral scalar representation is `transit-query.Values.Scalar`, as specified by
the [query contract](UNIFIED_QUERY_V1.md); no second numeric or binary codec is
introduced.

## Neutral compilation operation

`Bridge.compile` accepts `{scope, sql, parameters?}`. `scope` contains the explicit
SQL `name`, neutral `source` definition and positive `limits`, using the same
representations as inspection. `parameters` is either omitted/null for ordinary
SQL or an ordered array of neutral scalars for the template grammar. An empty
array accepts only a template with no placeholders. Every ordinal must have one
value of its exact inferred type. The grammar-derived parameter-count bound,
1 MiB SQL limit and existing request/scalar/bundle limits apply before any
execution. SQL text is never constructed from parameter values.

`Workspace.compile` accepts the same optional `parameters` with its configured
scope. Both paths call `SqlCompilation`; they check current source permission
and permitted budgets before compiling and again after binding. A failure at
either check returns no result. These are read-only operations: no data snapshot,
query namespace, upload, admission, sequence allocation or dispatch is created.
The read-only local `sql_capabilities` action returns `version: 1`,
`parameters: true`, the grammar-derived `max_parameters` and `statement_bytes`.
It is additive: existing capability responses retain their exact fields. Source
admission still checks the running authority independently.

The `compiled` result contains canonical `bundle` hex plus the neutral `source`,
`plan` and `limits`, and exact source `contract` and `schema` fingerprints. Every
returned slice belongs to the supplied result allocator independently of the
request and temporary template. Native ABI and local-port result buffers own the
serialized response. A result is an ordinary finite bundle: callers use the
existing `next`/`submit` operations and retain their exact saved bundle and frozen
signed commands across uncertain outcomes. Compilation is not recovery, and a
new binding must never replace an uncertain original operation.

The [neutral compilation fixtures](../packages/zig/transit-query/src/fixtures/sql-compilation-v1.json)
define requests and expected typed plans for shared callers. The parameter
compiler corpus separately checks canonical bytes against an independent encoder.

## Ownership and admission

`Prepared.init(allocator, text, source)` resolves and validates the template,
owns its prototype plan, and records the SQL source name and schema fingerprint.
`parameterTypes()` borrows the ordered types until `deinit`. The template and
its fields are immutable after construction. Applications own template lifetime;
Fuze retains no global prepared-query registry or background task.

`bind(allocator, current_source, values)` verifies the source name and schema,
checks every value and count, and returns a separately owned ordinary plan.
Projection and literal bytes are independent of the template and input values.
The bound owner remains valid after either input is released; release it with
its own `deinit`. Allocation failures return no owner and leak no allocations.
An unresolved template AST is rejected by ordinary lowering and compilation.

The schema/name commitment is not a resource identity or permission. The query
owner must separately retain and check the exact source definition, current
grants, execution budgets and captured source basis. Preparation or binding
does not read source data, retain a snapshot, admit a query or sign a command.
An accepted query's exact saved bundle and signed commands remain its recovery
material; rebinding a template is a new query, never uncertain-operation retry.

`transit-query.SqlTemplate` supplies the resource binding above Fuze. Its pure
`init` records the entire canonical `SourceDefinition` fingerprint, including
resource, KV prefix/decoders, Table ID/schema, and Document identity, accepted
revision and projection paths. An equal schema on another definition is
insufficient. `bind` checks this fingerprint and returns an owned ordinary
`Bundle`, including independent copies of source paths and values. Explicit
positive execution budgets retain their existing definition.

`UnifiedClient.prepareSql` checks current source access before and after
compilation. `bindSql` checks current access and permitted budgets before and
after binding. Failure at either check releases candidate allocations and returns
no bundle. These methods use the shared read-only description operation; they
do not submit work. The source still independently checks current admission when
a bound bundle is uploaded. Neither a previously prepared template nor a bound
bundle preserves permission after revocation.

## Compatibility and evidence

Binding lowers placeholders to ordinary scalar/limit values. Canonical FZP1
bytes are identical to a manually constructed plan with the same values and
output names. The neutral compile action, response and capability are additive;
generated ABI/port/workspace schemas follow their shared Zig owners. Existing
requests retain their meanings. No unbound template codec, saved-template format,
signed native operation or shared native ABI function layout is added. Existing source,
plan and native definition identifiers retain their current meaning and checks.
Matching build requirements remain; an implementation without the new action
rejects it before any dispatch.

The [shared corpus](sql/corpus/parameters.json) uses an independent ANTLR tree,
PostgreSQL parser comparison for the declared subset, direct reference-AST
binding, independent canonical plan encoding and decoded Arrow results. The
[proof ledger](../docs/history/qualification/sql.md#typed-parameter-compiler-foundation) records
executed evidence and limits. These compiler checks do not establish installed
caller execution, authorization, durability or named prepared-statement support.

The parameter-template predicate has one comparison or cell-state test.
Boolean programs are rejected by this entry point before binding; ordinary
SQL retains its Boolean predicate grammar.

## General logical template compiler

`LogicalPrepared` is the Fuze compiler for schema-bound logical SELECT templates.
It shares `TableSelect` syntax and the typed predicate compiler, including AND,
OR, NOT, exact cell-state tests, source/output aliases and the finite derived
filter/limit/aggregate form. `$n` is accepted only as a complete right comparison
operand or input LIMIT value. Ordinary Table parsing and `Syntax.bind` reject
unresolved parameters. No SQL text is constructed from binding values.

`init(allocator, text, name, row_type, basis, diagnostic)` owns the complete source
name, recursive row descriptor, parsed syntax and ordered parameter types. The
caller supplies an immutable source basis; Fuze supplies no lookup or permission.
The ordinary SQL byte limit is checked before copying input or allocating the
schema. The maximum ordinal derives from the 64-instruction predicate machine
plus the LIMIT site (65); every ordinal through the greatest used index must
occur. The predicate instruction/depth limits also apply, so the ordinal bound
does not promise 65 simultaneous comparison sites. `$01` and `$1` share a slot.
Repeated slots require equal complete descriptors, including decimal precision
and scale or civil/UTC timestamp qualification.

`parameterTypes()` borrows logical descriptors. `bind(allocator, name, row_type,
basis, atoms, diagnostic)` checks the exact original source binding, descriptor
and name, then checks count and every atom against its inferred descriptor. Its
owned `LogicalPlanCodec.Owned` result survives destruction of the template,
source metadata and supplied atom bytes. Allocation failure returns no owner.
A changed immutable basis requires explicit preparation of a new template;
rebinding never changes accepted or uncertain work.

Comparison parameters cover the scalar families admitted by logical predicates:
all signed/unsigned integer widths through 128 bits, finite float32/64, decimal,
boolean, UTF-8, binary, date, time, civil/UTC timestamp and UUID. LIMIT uses uint64.
Bindings use optional `Types.Values.Atom` values directly; integer sign, exact width bounds,
float32 representability, decimal coefficient range and temporal limits remain
checked. A null optional value is SQL NULL. Comparisons with this operand
produce unknown for value/null/missing source cells; source type errors and
conflicts still fail in predicate order. NULL is not IS NULL and is not folded
to false. NULL LIMIT rejects. Missing, conflict and source-error bindings reject. Interval, JSON and recursive container comparisons remain unsupported;
those columns can still be projected or used with their admitted state/count
operations. Parameterization does not add comparison or aggregate capabilities.

Each variable-width comparison operand is limited to 4096 bytes. All repeated
values and output names also fit the existing 8192-byte plan identity budget.
Exhausting that budget reports `PlanTooLarge`; a caller-supplied codec output
buffer that is too small still reports its own `WriteFailed`. Compiler diagnostics
retain the failing ordinal and up to three source occurrence offsets. No unbound
logical-template wire format or durable registry is introduced. The bound plan
uses canonical `FQP1` and its original source binding.

This compiler does not itself extend the neutral compilation operation, SDKs,
Flight, Board or console parameter routes described above. Those owners must
admit the shared logical descriptors and values when integrating this compiler.
The separate reference `parameterTemplate` remains the documented six-scalar
entry until its consumers and corpus are migrated together.


## Catalog Table preparation

`LogicalPrepared.initDialect` and `TableDmlPrepared.init` select either Transit
`$n` placeholders or MySQL `?` placeholders. The lexer assigns each unquoted `?`
a distinct ordinal in source order. MySQL mode accepts doubled backtick escapes
for identifiers, ANSI double-quoted identifiers and strings without backslash
escapes. `$n` in that mode rejects; quoted text and comments consume no slots.
This lexer profile requires ANSI_QUOTES and NO_BACKSLASH_ESCAPES at its wire
owner. It does not implement every SQL dialect feature.

`TableDmlPrepared` accepts parameters in INSERT values, UPDATE assignments and
right comparison operands for UPDATE/DELETE. It owns the full Table schema and
syntax, infers exact descriptors, and rejects gaps and inconsistent repeated
slots. It admits at most 256 parameters in one 1 MiB statement. Binding
checks count, types, NULL constraints and column limits and returns an owned
canonical DML plan. Explicit NULL never requests a default. The existing
1024-row and 4 MiB intent limits apply; binding uses a bounded codec buffer of
at most the intent limit plus its 512-byte envelope allowance.

`transit-catalog.DirectTablePreparedDml.prepare` and
`transit-query.DirectTablePrepared.prepare` acquire current metadata and rights
before and after compilation. They retain no data snapshot and admit no operation.
`DirectTableBinding` commits to the current definition, complete connection,
selected role, branch, namespace, name and immutable Table interpretation. Ordinary data revisions do
not invalidate it. ALTER, rename, DROP/recreate and caller changes require new
preparation, including changes that leave projected column types unchanged.

The caller separately acquires an exact Table pin, preserving its original
operation and expected position on uncertainty. `DirectTableQuery.openPreparedRetained`
checks the prepared interpretation and current rights, then binds a new plan to
that retained basis. It acquires no pin and never substitutes a newer cut.
`DirectTablePrepared.instantiate` requires the stored interpretation, schema and
captured fingerprint explicitly; it never changes an existing plan.
Execution uses the normal bounded Table query path and its current disclosure
checks, including terminal and empty results. Result metadata is owned by the
template and available without scanning data.

`TableDmlPrepared.bindValues` and `DirectTablePreparedDml.bindValues` accept
`[]const ?Types.Values.Value` for typed Table mutations. An absent operand
supplies SQL NULL. Present JSON uses the logical JSON payload and its existing
byte, depth and duplicate-key checks. INTERVAL uses the signed months, days and
nanoseconds atom. A bound intent owns all supplied bytes. Structural preparation
checks each unknown assignment against its declared type and validates independent
literals, defaults and constraints before it returns a template. Value-dependent
checks run during concrete binding. Neither type admits a comparison parameter.

`DirectTablePreparedDml.bind` rechecks current operation rights and metadata and
returns a new `DirectTableIntent` with an explicit operation identity and ingestion
selection. Binding leaves that work unadmitted. `DirectTableClient` exposes
signing, admission, progress, cancellation and the owner's terminal counts.
A saved intent remains the exact recovery object after disconnect;
recompiling or rebinding is a new operation.

The logical predicate and FDM1 payload add atom tag 4, followed by column:u8 and
comparison:u8, for a bound NULL comparison. FQP1 uses the definition derived from
`transit.fuze.logical-plan.v1:bound-schema:ordered-predicates:output-names:nullable-parameters:collations`.
The shared native definition changes with this stored-semantics cutover. Generated
schemas, binding resources and independent canonical/signing fixtures use that
same definition. Missing and foreign definitions reject before execution.
The neutral six-scalar compilation action described above retains its own input
profile; these Zig Table APIs do not add NULL to that action's bindings.


## Finite relational Table preparation

`DirectRelationalCompilation.prepare` owns the resolved source bindings, parsed
syntax and inferred parameter descriptors for Table joins, GROUP BY, HAVING,
ORDER BY and LIMIT. Its `parameterTypes()` borrows those descriptors until
`deinit`; `bindValues` produces a separately owned plan for each execution.
WHERE and HAVING operands accept `$n` parameters, or sequential MySQL `?`
parameters. The 128-slot bound, contiguous ordinals and exact repeated-use types
are checked before execution. LIMIT parameters are non-null UINT64. Comparisons
admit NULL bindings as unknown, never as an equality match.

Comparison descriptors follow the [relational scalar profile](RELATIONAL_V1.md),
including exact decimal precision/scale, text collation and timestamp semantics.
COUNT comparisons use signed BIGINT operands; COUNT outputs remain UINT64.
Single-Table scalar projections and ORDER BY share the existing scalar program;
filtering runs before scalar evaluation. Parameter values do not become SQL text
or mutate a prepared template. The SQL service exposes these descriptors to its
native and prepared PostgreSQL/MySQL statement routes. Foreign-language
`relational.Client` compilation remains a literal-SQL interface; DATAFLOW
computation declarations reject unresolved parameters.

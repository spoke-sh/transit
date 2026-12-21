# transit-sql-service

Shared SQL sessions over the [database runtime](../transit-sql/README.md), public
Query source clients and configuration service. Native SQL, PostgreSQL and MySQL
adapters share authentication, preparation, bounded result buffers, current
permission checks and original-operation recovery through this package.

`MigrationRunner` composes the same statement preparation, durable admission,
status, original-result opening and resume owners through `StatementOperations`.
`Session.Prepared.migrationPolicy` is an exhaustive capability decision for each
owner. Table and finite dataflow adapters add read-only planning against ordered
working schemas; they do not supply another execution authority. Dataflow
receipts bind exact dependencies and control states, while result progress stays
with the computation owner. See the [migration contract](../../../contracts/MIGRATION_V1.md)
and [CLI workflow](../../../docs/handbook/reference/cli.md#application-sql-migrations).

Migration source framing uses Fuze's bounded `SqlScript` scanner: files can reach
2 MiB while executable statements retain their owner's limits. Compound Queue
dataflow bodies and their EXPLAIN forms remain whole statements. Standalone
cohosted SQL binds the supported public-data profile through `ApplicationSql`,
retains typed `ManagedOperations` requests and publishes/controls them through
`ManagedApplication`. Recovery preserves the original definition and executor
role. Queue bodies are classified as computations in migration plans but reject
until their typed migration dependency evidence is implemented. Framing alone
does not establish migration support. See the
[installed program contract](../../../contracts/APPLICATION_PROGRAM_V1.md#installed-sql-profile).

`Registry` owns bounded sessions and retained response batches. `Session` maps
configured database names to Catalog bindings. `ReadSources` composes cleanup
for explicitly configured source connections above the database runtime; it
introduces no database permission or storage authority.

`Session.withDeadline` binds an inherited awake-clock cap to the current
foreground borrower and its native/settings clients, then restores both scopes.
Command admission captures the earlier inherited or configured statement limit.
`DatabaseRuntime.Deadline` retains that exact timestamp and the separate SQL
cancellation flag. Registry receives the HTTP/Unix total-request cap, while wire
hosts preserve one cap through each command cycle. Control and background
recovery retain independent budgets. Read teardown uses a fresh bounded cleanup
scope to release original pins; expiry never authorizes new data work.
Final response checks run while the session is borrowed. Expiry closes a
suppressed cursor and preserves an execute's original-token recovery hint;
diagnostics remain bounded by the HTTP owner's output budget.

`PgCatalogSql` recognizes complete PostgreSQL 18 psql inspection query templates;
`PgCatalog` projects authorized public Catalog metadata through `SessionInspection`.
It shares ordinary result batching, retained definitions and current disclosure
checks, including suspended portals and empty results. It performs no durable
admission. The [public psql profile](../../../docs/handbook/reference/database-protocols.md#psql-inspection-commands)
defines supported commands, name patterns, missing metadata and work limits.

Each command verifies its account credential against the native identity. Its
direct Table clients reuse that observed credential epoch when signing requests,
avoiding a separate identity read before every Table exchange. The epoch is a
claim, not permission: the owner authenticates it and checks current policy and
runtime fencing on every request. Rotation rejects a stale claim. Buffered and
repeated result batches retain their current disclosure checks.
Credential and scope denial are checked before waiting for account recovery
readiness, so revocation is reported even when it also stops background recovery.
Readiness and activation fencing still gate execution.

Prepared Table reads retain their definitions and parameter types. Each later
execution observes the current data frontier before selecting a cached snapshot;
an already open result keeps its original snapshot through completion.

Native SQL and the database wire adapters attempt accepted INSERT, UPDATE,
DELETE and autocommit TRUNCATE TABLE in the submitting request. Successful responses carry the owner's verified
terminal outcome and matched/changed counts. A fully staged single-partition
autocommit Table statement records its token and outcome together. Recovery
discovers the original receipt even if the reply was lost. Separate Catalog
bindings retain their pending work until settlement. Status only observes the
operation. Ordinary retries never recompile accepted SQL against later data.

`SessionTransaction` attaches temporary sessions to Catalog-owned mixed-object
transactions. `TransactionSql` parses common BEGIN/COMMIT/ROLLBACK and savepoint
controls; `TransactionWork` freezes each caller command (Table DML, KV `PUT`/`DELETE`,
non-`RETURNING` `PRODUCE INTO`/`ENQUEUE INTO`, `COMMIT OFFSET` and `ACK`) before native admission.
Private Table and KV reads bypass the independent read-pin cache and retain one exact workspace
revision. The shared result model reports provisional counts and actual decisions.
Native sessions surface terminal decisions immediately with `cleanup_complete`, while PostgreSQL
and MySQL wire sessions advance the same accepted settlement operation until participant
cleanup completes before returning command completion.
See [Table transactions](../../../docs/handbook/reference/sql/transactions.md) for
scope, session loss, conflicts and resource limits.

Original Stream/Queue workload tokens share database operation inspection and
recovery. A `workload` operation reports original native receipt/closure evidence
and distinguishes a command from retained rows. `result` opens its frozen Fuze
projection through `WorkloadRead`, preserving original selection and complete
native coverage separately from filtered output count. Batch copies own their
cells; repeated and terminal disclosure rechecks current authority even after
the iterator is closed. Opening/closing a result never claims again, renews a
lease or settles consumer progress. Dedicated `PRODUCE INTO` and `ENQUEUE INTO`
prepare through the shared Catalog adapter, freeze one partition's intent and
return a command or original RETURNING rows. Wire adapters wait for the original
outcome using progress notifications; result delivery never submits another
append. Positional `CONSUME` shares admission and original-result recovery;
its finite cut, predicate and optional LIMIT are frozen independently of output
batches. Its descriptor requires mutation admission because accepting a read
retains native history. Inside an attached serializable transaction, non-`RETURNING`
`PRODUCE INTO`/`ENQUEUE INTO`, `COMMIT OFFSET` and `ACK` execute provisionally;
`RETURNING`, `CONSUME`, `STREAM_SLICE`, `CLAIM`, `NACK` and `EXTEND LEASE` refuse
with `0A000`.

`ConfigurationOperations` records the original reload identity and expected
configuration generation in Catalog before dispatch. `CapturedOperations` stages
a complete compiled bundle and publishes each complete signed Query request
before dispatch. `CapturedRecovery` serializes each source's uncertain request in
a Catalog CAS lane. It records the original receipt and processed-input evidence
before allowing a successor. Status reads never initialize a lane. Source actors
remain the owners of explicit captured Query execution, independently of SQL
account recovery and direct database DDL/DML.
`SessionRecovery` discovers these operations on startup and wakes on admission,
explicit resume/cancellation or uncertainty. It rotates accounts, advances every
page and owns persistent per-account transports. Incomplete work retains bounded
retry debt; settled workers make no upstream requests. Native-session and SCRAM
challenge expiry waits for actual lease deadlines and wakes when leases change.
Expiry releases temporary session state without deciding durable transactions.


`SHOW STORAGE FOR name` prepares an exact direct Table definition and reads its
signed `storage` observation at execution. `SessionStorage` projects those facts
into typed columns shared by native, PostgreSQL and MySQL results. Prepared
re-execution observes fresh progress; buffered retries preserve their original
values and recheck current inspection rights. The one-row observation creates no
data pin and invokes no maintenance. Backlog counts are bounded to 1,024 rows and
retain their completeness flag. See the [SHOW reference](../../../docs/handbook/reference/sql/show.md#table-storage-progress).

See [source bindings](docs/sources.md), the [SQL session contract](../../../contracts/SQL_SESSION_V1.md)
and [gateway configuration](../../../apps/transit-sql-gateway/docs/configuration.md).
Run `zig build test` or `zig build check` here. The real service proofs use the
[registered SQL checks](../../../tasks/test.just).

`just test::sql-gateway` exercises exact token admission, DDL/INSERT commit
recovery, fencing, counts and result framing through the native HTTP boundary.
Its commit-loss schedule observes the owner's committed outcome, withholds the
reply until the original client's deadline expires, and blocks later requests.
It kills the helper and authority and joins the old proxy connections before
restarting recovery. The original saved binding/result, authoritative rows and
counts are the recovery oracle; a helper's nonzero exit alone is not evidence
that a commit reply was lost. Failed private installations are retained for
original-outcome investigation. This process-death schedule does not establish
host power-loss durability.

The same suite stages five frozen workload tokens, kills the node before SQL
recovery, and checks append/consume/claim results through session batches. It
restarts again and compares original observations. The independent row oracle
covers an empty claim before enqueue, filtered Stream output versus native
coverage, batching across smaller native pages, exact repeats and revoked
terminal disclosure. This exercises native tokens. `just test::sql-log-declarations`
separately admits append, positional consumption, claim and ACK/NACK/renewal SQL
through native, console, PostgreSQL and MySQL consumers. It verifies original
results after gateway replacement, typed parameters, logical limits, stale lease
fencing, later settlement and revoked batches.

Queue `CLAIM ... WAIT` returns an original pending wait observation when no claim
completed. Workload resume borrows a data session for one explicit native attempt;
status and recovery cannot dispatch waited work. PostgreSQL exposes pending
waits as SQLSTATE 57014; MySQL uses error 1317 / SQLSTATE 70100. Both include the
original operation ID. See the
[wait contract](../../../contracts/SQL_SESSION_V1.md#queue-wait-attempts).


Native cohosted CONNECTION/SOURCE publication uses `SourceOperations` over the
shared Catalog owner. SQL saves an owned typed request before publication and
settles its original `connector` operation through shared statement results.
The selected database binding must supply `source_executor` to create a SOURCE;
there is no implicit executor or grant. Metadata, pure EXPLAIN, RETIRE and
restricted DROP are supported; activation and HTTP capture remain unavailable.
See the [session contract](../../../contracts/SQL_SESSION_V1.md#native-connector-declarations).

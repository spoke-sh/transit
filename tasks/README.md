# Repository commands

Run commands from the repository root inside `nix develop`.

The default `zig build` and `just build::release-safe` install the matching
Transit CLI, node, query host, Board and SQL gateway into `zig-out/bin/`.
The `apps` build target also installs the SQL gateway. Building an individual
target updates only that executable; rebuild the complete set before initializing
a local server. Installations retain executable hashes, so rebuilding is not an
in-place upgrade of an existing server installation.

Builds that embed Board or an example frontend first run
`vp install --frozen-lockfile` at the workspace root. This fetches missing
dependencies and checks existing installations against the committed lockfile;
it does not update dependency versions or rewrite the lockfile. All frontend
targets in one Zig build share that install step. A fresh checkout needs network
access to download uncached dependencies. Targets without embedded frontends
and Board builds using `-Dboard-assets` do not run this step. The Nix package
continues to prepare Board assets separately from its locked offline store.
Use `just transit-board::install` to prepare dependencies for standalone frontend
development and checks.

## Task interface

In the transit-sdks checkout, run `nix develop` and `just prepare`. `just bindings::go-build` packages the
module and native library, `just bindings::go-check` runs formatting, vetting,
race and cgo pointer checks, and `just bindings::go-sdk-test` runs the installed
raw-client and example recovery proof. The latter belongs to `sdks-systems`. Transit forwards these recipes to the SDK commit in `build/sdk-source.json` and selects the current committed Transit revision.

The root [justfile](../justfile) keeps common commands and modules: `check`, `ci`,
`fmt`, and `doctor`. Modules under `tasks/` own the grouped recipes:
[check](check.just), [build](build.just), [launchers](launchers.just), [test](test.just),
[examples](examples.just), [contract](contract.just), [ci](ci.just),
[bindings](bindings.just), [transit-board](transit-board.just), and
[transit-docs](transit-docs.just).
Use module paths, for example `just check fast`, `just ci clean --lane formal`
or `just launchers reference up`. Double colons also work: `just build debug`
is equivalent to `just build::debug`. Follow [task instructions](AGENTS.md) when
adding or changing this interface.

`just` lists common commands and namespaces. `just launchers` lists environment
groups; `just launchers::local` or `just --list launchers local` lists one
environment's recipes. Bare module commands list tasks, including `just check`
and `just ci`; select `just ci all` explicitly to run ordinary local qualification.
`just test` lists the test recipes; use `just check native` to run the root Zig test
graph, including its disk and process-death checks. `just --list --list-submodules` shows the full
tree.

`just check native components`, `just check native fixtures` and
`just check native faults` select the [native scopes](../tests/runner/native-checks.md).
Components can include local filesystem tests; faults include real child death.
The complete aggregate retains all scopes and records its output automatically.

Each module explicitly sets the strict Bash shell and repository-root working
directory. Recipes work from repository subdirectories after entering the dev
shell. `just ci all` uses the same timed task inventory as the hosted lanes;
reference deployment and physical-capacity tests remain explicit commands.

`just ci::dependencies` fetches the pinned Zig dependency tree without compiling
or running checks. Hosted lanes and clean-source qualification run it before
native builds (the independent formal lane is excluded). It permits four fetch
attempts, each bounded to 120 seconds, with 5, 15 and 30 second backoffs for
transient DNS/connection failures or a fetch timeout. Manifest, hash, authentication
and unclassified failures stop immediately. Dependency preparation retains each
attempt's diagnostics separately from test results; compilation and tests are
never retried by this command.

`just test::catalog` qualifies direct dependencies and named native resources;
`just test::direct-table-service` qualifies direct Table operations and the Queue
FIFO/original-recovery and automatic expiry schedule; pass `queues` to run only that schedule. Their local durable
owners retain history on disk with bounded metadata/data caches. Growth schedules
retain more objects and rows than those caches without discarding accepted work.
The full direct service check also runs `just test::direct-table-service token-contention`.
This focused mode builds a separate test node to pause a Table insert or a
Queue bind at the guarded append. Two signed callers use the same account token.
The driver checks lock contention, discards one successful reply and compares
the recovered receipt with the original inputs, WAL frames and paged history.
Each order runs on fresh local disk. The instrumented build reports successful
file sync calls and immutable puts separately from WAL decisions.

`just test::direct-table-service append-interruption` runs eight local disk
cases on the same private node. Seven kill the process at a specific step
of a signed Table insert. The eighth returns a segment sync error while
the process is still alive. The driver verifies WAL bytes before reopening,
requires recovery before retry, and checks the original token, history,
charges and rows through another restart. It also interrupts reconstruction
and checks that damaged or unsynced history prevents readiness.

`just test::direct-table-service token-retention` drops the successful reply
to a signed insert. It checks the receipt after a later Catalog binding,
checkpoint replacement, WAL trim, collection, rename, DROP and name reuse.
Two collection passes use the real reader grace interval. The driver damages
stopped copies to check readiness, then compares paged history across more
owners than the host can cache. The full direct service task runs all three
focused modes. Use `just test local-data-collection` for the separate
checkpoint and replay page checks with a controlled clock.

`just test::table-count-ranges` checks finite primary-key count intervals against
full scans of the same retained source, including prepared bounds, request
exhaustion, cancellation and current disclosure rights.
`just test::table-projection` checks selected segment columns, source/column-bound
cursors, retained coverage and signed finite/prepared SQL with current disclosure
checks after buffering.

`just test::station` uses a ReleaseSafe local node with Debug administration,
ledger worker, courier and controller binaries. Its finite query-completion
deadlines and recovery assertions are unchanged. `zig build test-station`
continues to use the selected Zig optimization profile for all artifacts.

| Command | What it does today |
| --- | --- |
| `just` | Lists available recipes |
| `just doctor` | Prints tool versions, including MinIO and Kubernetes tooling, without contacting a cluster |
| `just check` | Lists the scopes in the [check module](check.just); this command executes no validation |
| `just check fast` | Runs formatting, tooling, independent Python oracles, diagnostic inventory/mappings and documentation links without compiling the runtime or starting Transit services |
| `just check contracts` | Compiles schema exporters once and runs the 18 existing drift, signing-fixture and binding checks with immutable artifact paths |
| `just check core` | Adds compiled diagnostics/contracts, the root Zig test graph, Nix package checks and CLI/terminal proofs; the core CI lane runs this scope |
| `just check all` | Runs core, Board and documentation-site validation; install locked frontend dependencies first |
| `just ci` | Lists CI commands; this command executes no qualification |
| `just ci all` | Loads the pinned bindings shell and runs foundation, package, recovery, Board/frontend, local launcher and language checks |
| `just ci::core`, `just ci::installation-ui`, `just ci::browser` | Run individual CI lanes with task timings; select the matching shell, and install the browser before its proof |
| `just ci::sdks`, `just ci clean --lane sdks` | Run all four SDK suites sequentially, preserving the full language inventory |
| `just ci::sdks-conformance`, `just ci::sdks-scripting`, `just ci::sdks-systems`, `just ci::sdks-managed` | Run shared conformance or one language family; see the SDK lane table below |
| `just ci::storage-query`, `just ci::interfaces`, `just ci::launchers` | Run the storage/query, SQL/transport and launcher/build-smoke lanes from the same inventory |
| `nix develop .#ci-formal --command just ci::formal` | Run finite Authority, WAL, Delivery, Console and SQL result checks, concrete replay where defined, and Lean rewrite theorems with their own pinned tools |
| `just ci::cost RUN_ID` | Collect a completed hosted run's setup/check/cache cost and compare it with the declared CI budgets; requires authenticated `gh` |
| `just ci clean` | Requires committed changes; clones HEAD into a temporary directory, installs locked frontend dependencies and runs the `just ci all` inventory without existing workspace outputs |
| `just ci clean --lane NAME` | Runs one inventory lane in its own clean checkout with its declared shell/preparation; complete ordinary qualification needs all nine Transit lane reports at the same committed revision |
| `just ci clean --lane browser --browser-system-deps preinstalled` | Use already provisioned host libraries without sudo; still install Chromium and execute the complete browser lane, recording this preparation choice |
| `just ci clean --check fast`, `just ci clean --check contracts` | Run a check-module scope from committed HEAD and retain preparation and validation reports; `--check core` and `--check all` select the broader repository scopes |
| `just test::authorization`, `just test::authorization-cli` | Exercise native policy staging/recovery and shared caller/ABI/host administration against disk-backed authority |
| `just test::table-build-memory` | Verify candidate allocation ceilings, admitted work-limit outcomes and parent-allocation failure distinctions |
| `just test::storage-benchmark --output PATH` | Paired native/Table disk startup, recovery and read measurements with independent values, warm/cold input pages and raw samples |
| `just test::log-runtime-baseline --output PATH` | Signed Stream/Queue calls, client allocation counts and independent retained readback after node restart; [profiles and limits](../tests/performance/storage/log_runtime.md) |
| `just test::station-turn-baseline --output PATH` | Real GenServer handler state/output commits, allocation counts and independent state/outbox readback; [workload and limits](../tests/performance/load/station_turn.md) |
| `just test::storage-ingest-benchmark --output PATH` | Matched Table WAL/bulk ingestion and native turn preparation/commit with independent fresh-process readback and raw samples |
| `just test::storage-growth --output PATH` | Increasing Table/native data with 16 KiB values, a hard process address-space limit and cold fresh-process value verification |
| `just test::table-checkpoints` | Verify published restart baselines, bounded replay, logical history floors, compact original evidence and interrupted publication |
| `just test::table-compaction` | Verify live-row consolidation, fixed-boundary restart, private memory/work limits and retained snapshots |
| `just test::table-archives` | Verify bounded Table archival, retained reads and pending work, native authority/control reserve and real process death during publication/trim |
| `just test::local-native-collection` | Verify native retained roots, compaction and allocation/deletion recovery on disk, then kill real collectors at publication boundaries |
| `just test::authorization-tables` | Exercise restricted Table isolation, schema/default grants, exact recovery and revocation across restart |
| `just bindings::authorization` | Focused aggregate for the eight direct catalog task families (ten SDK languages): explicit roles, current revocation and denied raw resource access; ordinary CI runs each through its language suite |
| `just bindings::query-failures` | Verify installed typed query-failure callbacks, lost receipts and duplicate suppression after replacement; build language artifacts first; select an adapter family with `--family` |
| `just bindings::feedback LANGUAGE [--scope SCOPE]` | Package and execute one installed SDK boundary with phase timings; default raw scope is the local feedback loop |
| `just bindings::node-check` | Builds the raw Node client declarations/runtime exports, then checks Station types and host scope/runner units; no pre-existing SDK build is required |
| `just fmt` | Formats Nix, Zig and frontend source/Markdown; contract regeneration stays explicit |
| `just build` | Lists Zig build profiles |
| `just build::debug`, `just build::release-safe`, `just build::release-fast`, `just build::release-small` | Builds platform executables and embedded Board with the selected optimization profile; accepts Zig steps/options |
| `just examples::build` | Installs `example-counter` and `example-byte-log` |
| `just examples::run counter`, `just examples::run byte-log` | Provisions disposable the native disk owner and an authority, runs the real example, and verifies its committed state |
| `just transit-board::install`, `just transit-board::demo` | Install locked frontend dependencies and inspect a disposable counter realm |
| `just transit-board::build`, `just transit-board::run CONFIG` | Build the embedded binary and run a provisioned installation |
| `just transit-board::generate`, `just transit-board::contract`, `just transit-board::check` | Generate/check OpenAPI and browser models, then validate frontend formatting/lint/types/tests |
| `just transit-board::fmt` | Formats frontend source and Markdown using the same Vite+ configuration as the checks |
| `just transit-board::test`, `just transit-board::browser-install`, `just transit-board::browser` | Qualify the real API and install/run the pinned browser proof |
| `just launchers::local::up`, `status`, `inspect`, `logs SERVICE`, `attach` | Run a persistent native system with foreground logs and Ctrl-C shutdown; `up --detach` starts in the background, `logs manager` shows lifecycle/probe evidence |
| `just launchers::compose::up`, `status`, `inspect`, `logs SERVICE` | Run the same scenario in Docker containers with foreground logs and Ctrl-C shutdown; `up --detach` starts in the background |
| `just launchers::local::send VALUE [REQUEST_ID]`, `restart SERVICE` | Admit example input through signed ingress or replace a service; Compose has the same tasks |
| `just launchers::local::down`, `reset` | Stop while preserving data, or explicitly delete a stopped installation; Compose has the same tasks |
| `just launchers::local::test`, `just launchers::compose::test` | Qualify persistence, duplicate-safe provisioning, fresh ownership and missing-store refusal in isolated installations |
| `just transit-board::query-test`, `just transit-board::query-browser` | Qualify the optional growing query API and real Canvas/Browse workspace, exact integers and live revocation |
| `just test::public-query` | Exercise the native query callers/hosts, exact retry, fenced recovery and current authorization over the native disk owner |
| `just test::named-relational` | Check independent named-query records, separate publication/authorization/activation and captured/maintained native recovery on disk |
| `just test::direct-named-query` | Qualify named captured definitions over direct Tables, separate activation, worker replacement, original attribution and verified results |
| `just test::direct-dependencies` | Qualify exact dependency registration/removal, redacted DROP RESTRICT and original receipt recovery across abrupt node replacement; traverse 139 retained edges beyond resident caches |
| `just test::direct-kv` | Qualify direct named KV declarations, eight-key batches with 1 KiB values, original mutation/pin recovery, current rights and retained reads through replacement and DROP |
| `just test::direct-state-transaction` | Qualify private Table/KV changes and the common commit decision through original statement recovery, two lost replies and node replacement |
| `just test::direct-named-resources` | Qualify named Document allocation, actual writer initialization, typed access and original receipts across lost replies and node replacement; retain 139 initialized objects beyond resident caches |
| `just test::grpc-control` | Focus finite work expiry and bounded closure with an active blocked RPC; also included in `test::grpc-faults` |
| `just test::sql-wire-contracts` | Check bounded PostgreSQL/MySQL framing, cycle admission, scalar type admission and SCRAM against independent credential derivation; included in core CI |
| `just test::sql-wire-reference`, `just test::sql-wire-tls` | Use the pinned SQL-wire shell to qualify upstream driver exchanges and the standalone Zig TLS transport |
| `just test::sql-gateway` | Exercise signed gateway controls and direct Table outcome recovery through local durable owners; included in interfaces CI |
| `just test::sql-wire-gateway` | Exercise the real TLS gateway with pinned PostgreSQL/MySQL CLI, C and Python clients, signed controls, socket faults and fenced restart; included in interfaces CI |
| `just test::sql-wire-types` | Focus the gateway proof on scalar aliases, exact prepared values, empty metadata, C drivers and unsupported DDL; included in the full gateway task |
| `just test::sql-wire-encoding` | Measure scalar validation and framed-row construction separately from TLS/native/storage work; also runs before the gateway proof |
| `just test::sql-result-allocations` | Enforce warmed shared-client and I/O allocation bounds against independent Unix, HTTP and TLS peers, including retries and connection replacement |
| `just test::flight` | Qualify native TLS Flight SQL through pinned PyArrow and ADBC Python/C consumers |
| `just test::flight-outbound` | Record a TLS Flight effect through the RPC worker and replay typed Arrow after node/store loss with the peer stopped |
| `just test::unified-query` | Run signed v1 source/requester recovery fixtures; optionally select a source with `-Dunified-source=kv`, `table` or `document` |
| `just test::server` | Exercise the native local server and independent console, with disk providers, fresh worker activations and owned process failures |
| `just test::server-sql`, `just test::server-sql-faults` | Exercise opt-in PostgreSQL/MySQL clients, explicit authorization, retained work and interrupted enrollment |
| `just test::migrate-lifecycle` | Qualify reviewed Table/dataflow migrations, shared workload execution, no replay on repeat apply, original-token recovery after restart, drift and revocation; required in installation CI |
| `just test::server-direct-tables` | Exercise installed direct Table CRUD/DDL with the query worker stopped, bootstrap recovery and deliberate default-Table deletion. Separate installations verify signed history across compaction, checkpoint and WAL trim, and compare timed and unlimited Stream reads. |
| `just test::server-direct-collection` | [Interrupt installed collection](../tests/interfaces/README.md#installed-collection) with retained Table history. Wait through real reader grace and check exact removal of one unpublished native block and Table segment. |
| `just test::server-direct-faults` | Refuse direct execution while testing new-console status, cancellation and exact recovery across caller/manager loss |
| `just test::server-sql-local` | Exercise the default build's single executable under `.cache/transit-sql-local`, with real trust/password clients, TLS modes, revocation and interrupted owner setup |
| `just test::server-sql-lifetimes` | Verify idle psql and PostgreSQL/MySQL sockets, native session expiry, explicit timeout errors and bounded partial frames over plaintext/TLS |
| `just test::server-sql-package` | Run the public SQL workflow against the installed local Nix bundle outside the checkout |
| `just test::cli-diagnostics` | Check real CLI errors, argument/file/field/listener coordinates, next steps, privacy and stdout/stderr separation without starting services; included in `just check all` |
| `just test::diagnostic-inventory` | Detect changes to qualified outcome types, error declarations/returns, literal causes, propagation, imports and grammar; excludes dependency caches |
| `just test::diagnostic-mappings` | Require reviewed stable compiler codes and explicit boundary exceptions independently of inventory recording; owning executable cases run through `check::native` |
| `just test::diagnostic-outcomes` | Execute retained outcome mappings, fact provenance and exact recovery actions against reviewed expectations. |
| `just test::console-history` | Check real PTY reverse search, SQL/dot-command persistence, concurrent consoles, malformed records and file-failure fallback; included in `just check all` |
| `just test::installed-sql-latency OUTPUT [--profile warm\|mixed]` | [Compare complete native and PostgreSQL calls](../tests/performance/console/installed_sql.md) with restart and independent readback |
| `just test::console-latency [--single --resident-pages N --worker-interval-ms N]` | Measure idle CPU and empty-Table SQL with frozen ReleaseSafe executables and isolated disk providers; optional cache/polling controls, no latency threshold |
| `just test::console-latency-tls [REPEAT]` | Run persistent console SELECT/INSERT/UPDATE/DELETE through the matching TLS component fixture, with exact values/counts and timer phases |
| `just test::server-single-executable` | Copy only `transit`; exercise bare server/console, Table lifecycle, automatic flush, restart persistence, default Board and owned role recovery without runtime PATH tools |
| `just test::server-sql-types` | Build/copy ReleaseSafe Transit and qualify scalar CRUD through console, psql and MySQL, including restart; required immediately after console latency in CI/release |
| `just test::server-scenarios` | Default installed console SQL, Dataflow interference, authenticated webhook-to-HTTP effects, unknown outcomes and retained replay, with executable latency ceilings |
| `just test::server-board`, `just test::server-board-package` | Qualify default embedded Board, explicit headless operation, retained inspection grants, recovery and the single-executable Nix package |
| `just test::server-faults` | Add interrupted provisioning, native gateway denial/capacity and negative provider-rollback checks |
| `just test::server-capacity` | Fill a newly allocated ext4 image to real ENOSPC, preserve accepted query identity and recover the same installation |
| `just test::unified-codec` | Check independent v1 bundles and nested Arrow through the native library and local port |
| `just test::unified-counts [-Dunified-source=kv]` | Extend the signed query rig with partial COUNT progress, exact saved upload retry, worker/node/store restart, current denial, cancellation and installed manifest counters; add `-Dunified-shell=true` for actual SQL-shell COUNT recovery; the SDK repository owns installed-caller variants |
| `just bindings::connector-preparation` | Preserve accepted HTTP/gRPC preparation failures after lost failure-input receipts, corrected configuration, worker/node/store restart and retirement; installed Python evidence reads require current grants and dispatch nothing |
| `just bindings::unified-codecs` | Build all ten SDKs and verify installed codec consumers against independent default/named bundles and Arrow; no service or recovery claim |
| `just bindings::unified-compound` | Build all ten SDKs and run filtering Boolean programs through installed callers and the SQL shell across KV, Table and Document, including exact retry, disk restart, current denial and retirement |
| `just test::document` | Qualify Document change/checkpoint publication, exact retries, current-policy reads and bounded cleanup through worker/node/store loss |
| `just test::publication` | Qualify 64 KiB immutable records, bounded staging/cleanup, exact retry and worker/node/store recovery |
| `just check::native` | Runs the root Zig test graph, including local disk and process-death tests; this is broader than in-memory units |
| `just test::build` | Compiles application/probe entry points separately from unit tests; included in core CI |
| `just test::sql` | Compare Zig/ANTLR/PostgreSQL ASTs, durable plan encodings and independently decoded paged Arrow results |
| `just test::declarative-benchmark [--rows N --samples N --output PATH]` | Verify and measure synthetic declarative components; report all TPC-C/E/H/DS workload blockers; see [benchmark tooling](../tests/performance/declarative/README.md) |
| `just test::sql-benchmark [--samples N --output PATH]` | Record pure ReleaseSafe compiler and paged count/sum costs with raw samples and binary provenance |
| `just test::table-query-writer` | Exercise separate catalog initialization/delegation, lost receipts and disk recovery, retained query cuts across same-namespace Table mutations, and independent query/write policies |
| `just test::catalog [--sdk python\|node\|rust\|ruby ...]` | Prove atomic named Table creation, shared Zig/C ABI/native-port/CLI callers, supplied-host initialization/creation receipt recovery after disk restart, conditional policy/disposition outcomes, fresh ownership and current native grants |
| `just test::relational-maintenance` | Prove complete Table-history bases, independent finite/delta agreement, exact resume and disk/cold-store recovery under bounded resident storage |
| `just test::relational-exchanges` | Compare explicit producer layouts with the independent oracle through bounded native exchanges, exact receipt recovery, worker replacement and maintained publication on disk |
| `just test::relational-capacity` | Fill an owned ext4 image to real ENOSPC during captured and exchange work; release a physical reserve and recover the exact query/checkpoint before completing the oracle result |
| `just test::catalog-growth` | Create 65 additional Tables on disk with eight resident pages; check nine ordered metadata pages, changed cursors, current disclosure rights and node/store restart; larger counts use `test::catalog --grow N` |
| `just bindings::catalog-python` | Build/install Python wheels outside the checkout; prove typed sync/async catalog controls, exact creation recovery and current denial, plus value/response/cancellation checks |
| `just bindings::catalog-node` | Build/install TypeScript packages outside the checkout; validate generated boundaries, bigint values, exact saved catalog recovery and current denial |
| `just bindings::relational-node`, `just bindings::relational-python` | Build/install interactive relational callers outside the checkout; compare exact plans and rows with Zig across one/two-resource routes, repeated pages, current denial, host loss and ordered overflow |
| `just transit-board::relational-browser` | Run the real relational Board API and browser against the native disk owner; prove explicit execution, a lost open response, browser reload without rerun, exact coverage and current denial |
| `just bindings::catalog-rust` | Build/install Rust crates outside the checkout; verify exclusive caller borrows, full-width values, malformed receipt uncertainty and saved catalog recovery |
| `just bindings::catalog-ruby` | Build/install Ruby gems outside the checkout; verify frozen values, saved catalog recovery, malformed-child uncertainty and joined cancellation |
| `just bindings::catalog-c` | Build/install C11/C++17 packages; verify owned values, copied-owner rejection, exact saved catalog recovery and current denial |
| `just bindings::catalog-java` | Build/install Java JARs; verify immutable values, exact catalog recovery, uncertain replies and joined native-port cancellation |
| `just bindings::catalog-dotnet` | Build/install .NET NuGets; verify immutable values, exact catalog recovery, strict receipt decoding and joined native ABI read cancellation |
| `just bindings::catalog-beam` | Build/install Erlang/Elixir OTP applications; verify immutable values, exact catalog recovery, malformed replies and joined waiting-process loss |
| `just test::sql-grammar`, `just test::sql-rewrites` | Regenerate the SQL reference parser, compare covered PostgreSQL ASTs, and type-check named Lean proofs with pinned optional tools |
| `just test::table-ddl-sql` | Compare general Table DDL with independent aliases, defaults, keys, schema bytes and selected evolution semantics |
| `just test::table-dml-sql` | Compare general Table DML with independent PostgreSQL/ANTLR ASTs and exact typed intent bytes; no native admission claim |
| `just test::model [--tail N]` | Checks the finite TLA+ model, removed guards and concrete Zig counterexample schedules |
| `just test::wal-model [--lsns N]` | Exhausts the finite local WAL durability model and detects six independent ordering mutants |
| `just test::transaction-decision-model` | Exhausts the original-decision journal model and detects six missing freeze, preparation, authority and recovery obligations |
| `just test::table-transaction-model` | Exhausts five finite Table transaction programs, including acquisition interruption, and detects seven missing isolation/publication obligations |
| `just test::console-model` | Checks editor interaction invariants, replays every finite-model edge against Zig, detects removed model guards and checks borrower release under explicit fairness |
| `just test::statement-result-model [--rows N]` | Checks finite SQL result progress and session delivery, replays every progress edge against Zig and detects seven removed model guards |
| `just test::codecs [--fuzz=1000]` | Runs bounded signed JSON/frame corpora and allocation checks; optionally explores with LLVM fuzz coverage |
| `just test::mutations` | Uses isolated committed clones to verify detection of omitted Zig guards |
| `just test::scheduler-simulation`, `just test::scheduler-simulation-mutations` | Schedule shared Session/courier calls with request/reply loss, ownership, trusted time and mutation controls |
| `just test::domain-simulation`, `just test::domain-simulation-mutations` | Replay bounded Document, Exchange, refresh, runtime and catalog contract schedules and qualify their assertions with real-code mutations |
| `just test::vortex [--seed N --rounds N]` | Inject external network/process faults into owned node, worker, courier and the native disk owner; preserve histories and cleanup evidence |
| `just test::vortex-profile sdk\|application\|query\|reactive\|discovery` | Qualify selected external hosts/lifecycles, or run the separate expanded discovery campaign with retained stage outcomes and finite limits |
| `just test::resource-simulation-smoke`, `just test::resource-simulation [--seeds N --exhaustive]` | Replay saved page faults or enumerate numbered staging/read/publication/trim interruptions with an independent resource oracle |
| `just test::resource-simulation-mutations` | Detect omitted resource writes and input progress in isolated committed core mutants |
| `just test::properties [--seeds N --steps N]` | Runs saved and generated authority schedules; failures retain a minimized replay trace |
| `just test::simulation [--seeds N --steps N]` | Runs multi-process authority/delivery schedules, independent recovery comparisons and bounded progress with identical replay |
| `just test::simulation-mutations` | Checks committed-source delivery-order/provenance mutants in isolated clones |
| `just test::growing-quota` | Checks service/Station admission refusal, retained backlog and reserve exhaustion across disk restart |
| `just test::growing-capacity` | Uses ReleaseSafe binaries and an owned Docker/ext4 fixture to qualify growing pages, ENOSPC, physical reserve release and control/recovery progress |
| `just test::growing [--rows N --cold-s3]` | Proves v1 growing-authority atomic publication, retained reads/receipts and restart/checkpoint/trim against the native disk owner; service integration remains separate |
| `just test::growing-load` | Measures independently offered public v1 requests, queueing, revocation latency, exact retries, state drain and restart |
| `just test::scale [--repeat N]` | Runs the declared repeated growth/load matrix with the native disk owner and pinned native MinIO; retains each sample |
| `just test::growing-service` | Qualifies the explicit v1 node/client profile, bounded state access and uncertain reply recovery on one CPU using ReleaseSafe binaries |
| `just test::local-catalog` | Checks the internal direct catalog against signed native registrations, ownership changes and resource retirement on local disk in ReleaseSafe, retaining runtime safety checks and the complete disk/fault workload. For focused development use `zig build test-local-catalog -Dlocal-catalog-filter="test name"`; direct Zig invocation uses the selected optimization profile, and the task runs the full target |
| `just test::node-recovery` | Qualifies read-only retained startup through provider connection loss and unavailability, finite exhaustion, and denied/missing/genesis rejection |
| `just test::node-concurrency` | Uses provider barriers to check overlapping signed reads/commits, revocation during a read and one receipt for concurrent exact retries |
| `just test::native-blocks` | Atomic native bulk publication, retained bytes, exact retry and current authority through disk faults |
| `just test::query [--finish-pages N]` | Focuses query capture, sealing, publication and partial-consumption recovery using ReleaseSafe binaries; included in the growing service proof |
| `just test::growing-station` | Focuses growing Station calls, retained Table sources and recovery; also included in the full growing service proof |
| `just ci::select BASE [HEAD]` | Previews conservative PR qualification selection |
| `just ci::complete`, `just ci clean --complete` | Run the nine Transit lanes plus the four cross-repository SDK lanes, including Chromium |
| `just bindings::sdk-interop` | Builds public SDK/example artifacts, installs external consumers and qualifies ten different-language counter/query pairs; writes a local timing record |
| `just test::packages` | Runs each library’s standalone test suite for focused package work |
| `just test::serving-counter` | Typed counter queue, frozen deltas, lost turns, overflow and output-budget rollback |
| `just test::serving`, `just test::serving-tls`, `just test::serving-capacity` | Signed application admission/recovery, actual nginx termination and bounded concurrent gateway reads; focused M19 proofs |
| `just test::packages-build [WORKERS]` | Compiles each package's `check` target through its own manifest; defaults to two workers, supports one to four; [package and root test scopes differ](../tests/runner/package-checks.md) |
| `just test::fuze-types`, `just test::fuze-sources` | Independent logical type and CSV/JSONL fixtures, exact codecs, frozen discovery, budgets, allocation and denial/cancellation checks |
| `just test::table-schema` | Independent Table schema bytes, stable column identities, typed defaults, nullable omission and row constraints |
| `just test::relational-sql` | Compare selected JOIN/GROUP BY syntax and Boolean instruction order across production Zig, independent ANTLR and PostgreSQL ASTs; included in `test::sql` |
| `just test::relational` | Relational plan/basis validation, bounded executor against independent NULL/ordered-overflow fixtures, identity bytes and finite Python/SQLite comparison; native source and disk proofs run separately |
| `just test::file-query` | Real CSV/JSONL file/stdin/gzip queries, independent exact results, quotas, cancellation, immutable capture and bounded process memory |
| `just test::file-benchmark --output PATH` | Pinned DuckDB file/discovery/execution comparison matrix in the benchmarks shell; raw reports and explicit metric scopes |
| `just test::logical-codec`, `just bindings::logical-test` | Exact logical native/port codecs and installed Python/TypeScript owners, generated recursive schemas, hashes and Arrow |
| `just test::logical-arrow` | Independent PyArrow interpretation of rich logical types, all five states, exact metadata, bounded batches and failed prefixes |
| `just test::compute` | Runs the pinned Arrow compute dependency’s additional tests with Fuze’s configuration |
| `just test::dev-environment`, `just test::kubectl-transit` | Verify checkout kubeconfig isolation and the plugin CLI, query limits, origin checks and signal handling offline; included in `ci` |
| `just test::deployments` | Renders/lints the Transit Helm chart and checks bootstrap, credential, storage and network boundaries without a cluster; included in `ci` |
| `just test::telemetry` | Checks bounded log emission and independent metrics with disabled, drained, stalled and closed sinks on one CPU |
| `just test::observability` | Proves real Board/client/node correlation, privacy, receipt semantics and Transit progress with a blocked log pipe |
| `just test::storage` | Launches isolated the native disk owner, tests conditional writes and bounded reads, then kills/restarts it and verifies recovery |
| `just test::storage-segments` | Verifies segment range/selection budgets, all-codec cell ownership and direct Table cold/warm reads against a complete same-cut disk scan |
| `just test::service` | Proves signed HTTP ingress, scoped/revoked reads, worker replacement and authority/storage restart on loopback |
| `just test::exchange-transactional` | Checks independent capture bytes/hashes, offline recovery histories and fixed memory bounds; core lane, without installed storage/worker qualification |
| `just test::exchange-storage` | Exercises the private capture adapter through signed direct-data operations, committed-Queue admission/rotation, holds/retirement, opted-in Stream age expiry, local collection, caller replacement, denied reads and bounded 16 MiB capture; storage-query lane, without remote dispatch |
| `just test::callers` | Runs the actual counter and byte-log example binaries through the public client against the same node, including dropped commit responses, stale owners and restart recovery |
| `just contract::generate`, `just check contracts` | Regenerates or checks the language-neutral JSON Schema derived from public Zig types and the definition-bound work-item command fixture |
| `just test::capacity` | Linux/Docker proof of real disk pressure, reserved control progress, checkpoint/trim and restart on an owned ext4 image |
| `just launchers::reference::up`, `status`, `inspect`, `update`, `restart`, `down` | Runs and updates a persistent Kubernetes/Substrate Transit application; down preserves its data |
| `just launchers::reference::infra-up`, `images`, `test`, `infra-down` | Sets up, builds, tests and destroys the separately owned reference infrastructure |
| `just launchers::local::build [SERVICE...]`, `update [SERVICE...]` | Build candidates or deploy compatible changes; Compose/reference expose the same interface |
| `just test::runtime-upgrade` | Proves provider-switch fencing and recovery after a lost provider response |
| `just launchers::reference::test-plugin` | Check discovery, logs and live forwarding using isolated chart-labelled resources on an existing reference cluster |
| `nix flake check` | Evaluates outputs and runs Zig/TypeScript, MinIO, and Kubernetes CLI smoke checks without network access |

The growing service and focused query recipes select ReleaseSafe explicitly,
retaining runtime safety checks with the same fault schedules, deadlines and
resident bounds. `test::growing-service-release` selects that same profile.
Use `zig build test-growing-service -Doptimize=Debug` or
`zig build test-query -Doptimize=Debug` to reproduce those integration schedules
in Debug. Unit tests retain their default Debug build.

`just ci::cost RUN_ID` compares ordinary-suite budgets only when every ordinary
lane appears exactly once and completes successfully with available cache evidence
and a matching budget inventory, including the browser lane.
Missing or duplicate lanes leave the result inconclusive; measured job timings
and restored bytes remain available. A successful selected profile does not
qualify the ordinary-suite budget.

Hosted execution caps are 30 minutes for formal, 120 for core, 240 for storage-query,
150 for each of the three interface lanes, 120 for installation-ui, 90 for browser,
and 90 for launchers.
The [nightly formal job](https://github.com/spoke-sh/transit/actions/runs/50308710228/job/155181757570)
spent about ten minutes preparing its environment and reached the Board model
before the previous 15-minute cap expired. The same run's
[storage-query job](https://github.com/spoke-sh/transit/actions/runs/50308710228/job/155181757474)
reached exchange storage after 74 minutes and was still exercising it at the
previous 150-minute cap. Both runs were incomplete. The caps cover setup and
the entire lane. Task deadlines, model bounds and measured feedback budgets
remain unchanged.
The authorization budget record (archived)
records the measured basis: the complete core lane takes 27.91 minutes before
hosted setup, and one original 40 KiB SQL mutation takes 56.61 minutes to complete.
The earlier database qualification record (archived)
contains clean-task sums of 265.07 minutes for bindings and 104.96 minutes for
growth before the authorization cutover. These separate local observations
motivate finite headroom for the expanded inventories; they are not a measured
hosted job duration or a claim that the entire current suite has passed.
Individual proof deadlines, resident bounds and the separately recorded feedback
budgets remain unchanged.

The [hosted launcher run](https://github.com/spoke-sh/transit/actions/runs/40967081402/job/123774483021)
takes 27 minutes including setup, Debug build smoke checks and ReleaseSafe
launcher qualification. The [nightly launcher attempt](https://github.com/spoke-sh/transit/actions/runs/40967294752/job/123775175169)
reaches 28 minutes before its first cold launcher build exceeds the startup
invocation's ten-minute limit. A later [nightly launcher run at `70dc36d57`](https://github.com/spoke-sh/transit/actions/runs/44567204457/job/135727485256)
passes `test::build` in 364.38 seconds on an Azure-hosted runner, then expires
at the former 900-second native build limit while compiling `example-counter`,
`transit`, `transit-board` and `transit-client-host` in `ReleaseSafe`; the same
cold four-target build takes 572.77 wall seconds (1,015.73 CPU seconds, 7.58 GiB
max RSS) locally and `launchers::local::test` takes 621.07–741.01 seconds on
AWS-hosted runners ([135730990230](https://github.com/spoke-sh/transit/actions/runs/44568203901/job/135730990230),
[134453168092](https://github.com/spoke-sh/transit/actions/runs/44195618748/job/134453168092)).
Launcher proofs prepare artifacts under the 40-minute native build cap before
starting runtime deadlines, and terminate the entire compiler process group on
timeout or interruption; the 90-minute outer cap includes setup, `test::build`,
ReleaseSafe compilation and launcher scenarios even when a nominal cache-reuse
run misses its dependencies. It does not extend startup, readiness or recovery
deadlines.

The [hosted core inventory record](../docs/history/qualification/runtime.md#hosted-core-execution-cap--2026-10-26)
adds a current lower bound: its first 23 of 28 tasks pass in 54.60 minutes,
then the former 60-minute job cap interrupts the Table authorization build.
The later [main run at `c5d845df298b`](https://github.com/spoke-sh/transit/actions/runs/41014310164/job/123927142527)
takes 17.6 minutes for setup and passes its first 23 tasks in 69.8 minutes;
the 90-minute job cap then cancels the Table authorization build again.
A separate [PR run at `081815475b7b`](https://github.com/spoke-sh/transit/actions/runs/41010295995/job/123914501274)
completes all 28 tasks in 73.7 minutes including setup. The 120-minute core cap
allows for setup and compilation variance while retaining the full inventory.
It is not a measured completion time or a change to any proof's own deadline;
the cancelled main attempt remains incomplete evidence.

The installation-ui job also runs all eight browser tasks. An earlier hosted
experience inventory and its first two browser tasks totaled 37.55 minutes; separate local HTTP
and gRPC browser/worker proofs take 28.08 minutes. The 120-minute outer cap
allows those tasks, the remaining reactive schedules and setup to execute.
These observations span different hosts and are not a combined hosted duration
or a changed per-proof deadline.

SDK qualification is grouped by purpose, with matching hosted job and Just names:

| Lane | Qualification |
| --- | --- |
| `sdks-conformance` | Native boundary, Zig module identity, logical types, cross-language interoperability and connector fault/preparation proofs |
| `sdks-scripting` | Installed Python, Node and Ruby consumers |
| `sdks-systems` | Installed Rust, Go and C/C++ consumers |
| `sdks-managed` | Installed Java, .NET and Erlang/Elixir consumers |

The SDK repository owns all four lanes and its pinned language toolchains. Its
workflow builds native fixtures for the selected Transit commit, then runs the
installed suites. SDK checks and publication run independently of Transit CI.
`just ci::sdks` runs the forwarded recipes sequentially.

Installed SDK Table schedules select `--cold`: the native history plus SDK and
prepared-parameter cases exceed the hot-only fixture's 64 MiB total capacity.
They use owned pinned MinIO with 8 MiB hot storage, an 8 MiB cold cache and eight
resident authority pages. Both `bindings::*-test` and `bindings::catalog-*`
retain the full schedule and its existing operation deadlines.

The growing query fixture allows 600 seconds for complete result delivery over
physical disk and 180 seconds for each other phase. Delivery includes hundreds
of durable paged turns; the proof records actual phase times and verifies the
complete original result. These fixture limits do not define runtime latency
guarantees or change the separate performance regression budgets.

Board's query fixture shares the public-query proof's 300-second catalog
provisioning budget. Setup performs hundreds of signed durable transitions
before browser or query checks begin; its elapsed time is printed separately.
Other administrative waits remain 60 seconds and native requests 10 seconds.

Clean checkouts and their owned `TMPDIR` default to `/var/tmp`, outside Nix's
temporary shell directory and the often memory-backed `/tmp`. SDK consumer
builds and storage fixtures share that run's disk-backed scratch directory.
They can consume over 10 GiB before cleanup.
`just ci clean --work-root /short/path` selects a persistent parent; keep it short
for the native launchers' Unix sockets. Failed-run timing/log evidence is retained;
a failed or space-exhausted run does not satisfy the clean gate.

Keep root recipes for common entry points and put specific workflows in the
corresponding module. Add runnable work, not placeholder success.

For prerequisites, proof boundaries, and troubleshooting, use the
[test guide](../tests/README.md), [reference runbook](../deploy/reference/README.md),
[launcher guide](../launchers/README.md),
[toolchain guide](../nix/README.md), or [examples](../examples/README.md).

`just test::inspection` exercises the signed, bounded public read surface against
isolated the native disk owner.

For repeated installed Rust runner destruction, use
`just bindings::rust-lifetime 256` from the transit-sdks development shell.
The focused task accepts 1–1024 fresh malformed-input cases (default 128);
ordinary Rust SDK qualification also checks retained native code mappings.
The consumer is installed once and exercised in independent disk-backed fixtures
of at most 32 cases. Each fixture verifies its history before joined cleanup;
the test does not increase storage quotas or reset accepted work within a history.
Use an owned disk-backed `TMPDIR` for large consumer builds, as the clean suite
does. See the [proof ledger](../docs/history/qualification/sdk.md#rust-native-lifetime-investigation--2026-09-30).

## SQL interface validation

For SQL scalar or adapter changes, run these checks inside the development shell:

```sh
just test sql-wire-contracts
just test sql-wire-types
just test server-sql-types
```

The checks cover shared wire contracts, scalar aliases and prepared values in
database drivers, then a copied ReleaseSafe server using the same definitions
and values through the native console, psql and MySQL, including disk restart.
CI and release run the installed-server smoke after the console latency gate
using the same binary. The
[protocol test owner](../tests/interfaces/sql_wire/README.md) explains the
independent corpus, required clients and evidence limits.

When the change updates published documentation, also run the
[handbook checks](#public-documentation). Repository link checks alone do not
validate published command conventions or build the site.

## Public documentation

`just transit-docs::install` installs locked workspace dependencies; the existing
Board install recipe also includes the site. `just transit-docs::dev` starts the
Docusaurus development server on loopback. `build` produces static output and
`serve` previews it. `just transit-docs::check` runs strict types, Vite+ checks,
source/reference tests and a production build that rejects broken links and
anchors; it is included in `just check all` and the installation-ui lane.

`just transit-docs::browser-install` installs Chromium. Then run
`just transit-docs::browser` to exercise desktop/mobile navigation, generated
API downloads, local search, Internals, diagrams and accessibility. Use
`TRANSIT_DOCS_BASE_URL=/handbook/` to qualify an alternate prefix; the default is
`/transit/` for GitHub Pages. See the
[site guide](../docs/handbook/README.md) for source ownership and hosting.

## Build profiles

The [build module](build.just) exposes Zig's four optimization modes:

| Command | Pinned Zig option | Purpose | Runtime safety checks |
| --- | --- | --- | --- |
| `just build::debug` | `-Doptimize=debug` | Development and debugging | Enabled |
| `just build::release-safe` | `-Doptimize=safe` | Optimized execution with safety checks | Enabled |
| `just build::release-fast` | `-Doptimize=fast` | Optimize for speed | Disabled by default |
| `just build::release-small` | `-Doptimize=small` | Optimize for executable size | Disabled by default |

Bare `just build` lists these choices. With no further arguments, each profile
installs `transit`, `transit-runtime-controller`, `transit-client-host`, `kubectl-transit`, and `transit-board` with
its embedded UI into `zig-out/bin`. Install frontend dependencies first with
`just transit-board::install`. Zig caches each optimization mode separately, but the
default installation directory is shared: the most recent build replaces those
binaries. Use `--prefix` to keep separate outputs.

The Python, TypeScript, Rust, Ruby, C/C++, Java, .NET and BEAM Station SDK tasks
build the node with `ReleaseSafe` while keeping their bindings, ports, callers
and connector workers in Debug. Their disk-backed query schedules retain the
same row counts, small caches, recovery assertions and ten-minute query budget.
The [measured profile control](../docs/history/qualification/sdk.md#sdk-query-node-build-profile--2026-10-26)
records the Debug-node timeout and optimized-node result. Other tasks select
their own build modes; this does not change the repository's Debug unit checks.

Arguments after the profile pass directly to `zig build`, preserving quoting:

```sh
just build::debug apps                 # Platform commands without the Board UI
just build::release-safe examples      # The example callers
just build::release-safe apps examples transit-board --prefix zig-out/release-safe
just build::release-small apps -Dtarget=x86_64-linux-musl
```

These profiles select Zig optimization. Board's frontend still uses its Vite+
build pipeline in every mode. Launcher, example and Board workflows retain
their own build defaults; choosing a profile here does not change a subsequent
launcher's build mode or its configured binary paths.

M20 adds `just test::reactive` for independent signed TLS SSE/WebSocket native
recovery peers, `just test::reactive-browser` for actual Chromium/WebCrypto,
`just test::reactive-limits` for capacity/cursor/expiry schedules,
`just test::reactive-placement compose` and `just test::reactive-placement reference`
for owned physical recovery, and `just test::reactive-descriptions` for generated OpenAPI 3.2.1
and AsyncAPI 3.0 drift plus pinned offline validation. These are focused proofs;
they do not expand the measured M10 hosted PR lane budget.

`embed_web.py` builds a named frontend with Vite+ in an isolated temporary output
and emits a Zig module containing at most 128 files / 8 MiB. Board passes its
OpenAPI file as an optional third argument; the counter application uses the same
asset builder without importing Board. Real binaries embed the resulting closed
asset set and need no JavaScript server at runtime.

M21 adds `just test::reactive-client` for the shared private host contract,
`just test::reactive-refresh` for the durable finite requester, and
`just test::reactive-views` / `just test::reactive-views-lifecycle` for actual
Board/counter browser consumers. `just test::reactive-views-placement compose`
and `just test::reactive-views-placement reference` add owned physical recovery.
The complete browser CI lane includes the M20 browser peer and M21 consumers;
physical placements remain explicit external proofs.

`just test::grpc-server` qualifies the bounded inbound transport independently of
M16 outbound calls. `just test::flight-metadata` checks pinned protobuf drift and
standard metadata IPC with PyArrow. Both run in the ordinary interfaces CI lane;
full Flight/ADBC qualification remains separate.

M22 adds `just test::flight` for TLS PyArrow and pinned ADBC C/Python clients,
`just test::flight-faults` for current-read revocation, retained-result recovery,
concurrency and bounded slow clients, and `just test::flight-outbound` for recorded
RPC capture and network-free replay. `just test::flight-placement compose` and
`just test::flight-placement reference` exercise owned physical installations.
The manual [Flight workflow](../.github/workflows/flight.yml) runs native and
Compose qualification and retains timing logs. It is outside the measured PR
budget; no hosted timing is claimed until that workflow executes.


M23 adds `just test::application-grammar`, `just test::application` and
`just test::application-browser` for the independent declarative compiler,
signed native publication restart boundary, and actual embedded editor with
operator admission and recovery. These are focused tasks outside ordinary PR
lanes; the browser task requires the existing installed Chromium.

`just test::work-items` exercises bounded application-owned Table migration and
fresh-key disk recovery. `just test::work-items-browser` composes the standalone
generated frontend, separate publication/data/requester owners, schema switch,
saved exact query recovery and browser access revocation. Both are focused M23
qualifications; they do not expand the measured hosted PR lanes.

## SDK source boundary

The sibling `spoke-sh/transit-sdks` repository owns consumer packages, examples,
generation, installation proofs and distribution builds. Transit owns the shared
implementation under `packages/`. `just bindings::runtime-boundary` runs the
Nix runtime and SQL gateway with test and SDK sources excluded and exercises
missing-input controls. In transit-sdks, `just bindings::zig-test` checks module
identity and compiles the source-only work-items application outside the checkout.
The [handbook refresh](../docs/handbook/README.md) records the SDK guides from
[`build/sdk-source.json`](../build/sdk-source.json). Transit CI, handbook builds
and releases use only committed local inputs. Explicit SDK recipes still use
the pinned SDK checkout.

## Release artifacts

[package_release.py](package_release.py) packages an explicitly selected static
runtime prefix and the Helm chart. [release_images.py](release_images.py) builds
and exercises its scratch images without pushing. [publish_release.py](publish_release.py)
handles immutable versioned publication in the tag workflow. Follow the
[distribution build guide](../nix/README.md#distribution-builds); the public
[distribution reference](../docs/handbook/reference/distribution.md) owns
installation, registry locations and supported platforms.

`verify_release_registries.py` verifies anonymous downloads of the published
container images and Helm chart against the same release manifest. The release
workflow runs it after the installed public-release proof on a fresh runner.

## Application source checks

Source compiler, workspace, grammar, model, build and test-command schedules are
owned by [transitc](https://github.com/spoke-sh/transitc/blob/main/tests/integration/README.md).
Run its `just test`, `just test-grammar`, `just test-types`, `just test-build-command`
and `just test-command` in that repository against its exactly pinned Transit.

Here, `just test application-runner` checks the typed assertion package.
`just test application-test-host` exercises the listener-free native host with real
policy revocation, lost commit replies, corrupted/incomplete reads, allocation,
quota, deadline and cleanup failures. The INSERT schedules intercept the
combined token admission and Table decision. One fails before execution.
The other drops the reply after execution and looks up the original token
to verify one applied operation and one row without resubmitting SQL.
These hooks qualify native execution. Source evaluation and compiler suites
belong to transitc.

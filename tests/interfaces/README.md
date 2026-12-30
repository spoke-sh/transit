# Public interface checks

These suites exercise how callers declare, inspect and control Transit through
public interfaces. Domain fixtures own catalog, query, storage and application
semantics; these drivers add protocol, presentation and installation boundaries.

| Interface | Entry points |
| --- | --- |
| Native protocol, schemas and signed fixtures | [native/](native/), [fixture validator](native/native_fixtures.py) |
| Read-only inspection and telemetry | [inspection/](inspection/), [original-request retry controls](inspection/inspection_retry_test.py), [Board](board/) |
| Board relational pin recovery | [Board requests](board/board_relational.py), [direct Table proxy](../storage/tables/direct_table_service.py), [reply-loss controls](../storage/tables/test_direct_table_service.py) |
| CLI diagnostics and interactive console | [cli/](cli/), [console](cli/console.py), [diagnostic inventory](cli/diagnostic_inventory.py) |
| Isolated application tests | [Offline CLI and installed SQL oracle](https://github.com/spoke-sh/transitc/blob/main/tests/integration/application_test.py), [real local authority and failure schedules](cli/application_test_host.zig) |
| Application source builds | [Locked offline modules, source-free SQL, restart and revocation](https://github.com/spoke-sh/transitc/blob/main/tests/integration/application_build.py) |
| Native operation-driver composition | [Private driver](cli/operations/main.zig), [shared module imports](../../build/README.md) |
| SQL sessions and PostgreSQL/MySQL protocols | [Session checks](sql_sessions/README.md), [wire checks](sql_wire/README.md) |
| HTTP serving and reactive sessions | [http/](http/), [reactive/](reactive/) |
| Declarative browser providers, sessions and publications | [Real listener and provider peers](http/declarative_browser.py), [buffered-read fault host](http/browser_fault_host.zig), [generated contract check](http/browser_contract.py), [runnable example](../../examples/declarative-browser/README.md) |
| gRPC and Arrow Flight | [grpc/](grpc/), [Flight guide](flight/README.md) |
| Installed server lifecycle and configuration | [installation/](installation/), [server schedule](installation/server.py), [filesystem publication and EFS acceptance](installation/filesystems.md), [data workbench](installation/board_workbench.py), [retained-history recovery controls](installation/board_history_test.py), [shared process/setup mechanics](../harness/local_installation.py) |
| Installed direct SQL recovery | [Table lifecycle](installation/server_direct_tables.py), [retained row and segment checks](installation/server_direct_projection.py), [retained history across maintenance and restart](installation/server_direct_history.py), [Stream expiry and retained reads](installation/server_direct_expiry.py), [collection](installation/server_direct_collection.py), [lost replies and interrupted operations](installation/server_direct_faults.py) |
| Installed scalar parity | [Console/psql/mysql smoke](installation/server_sql_types.py), [shared corpus and deeper driver loop](sql_wire/README.md) |
| Installed SOURCE declarations | [Native publication, scoped inspection, original recovery, retirement and zero-dispatch proof](installation/server_sources.py) |
| Installed webhook/Dataflow/HTTP journey | [Application adapter](installation/webhook.py), [scenario runner and limits](../performance/load/scenarios.md) |
| Launchers and Kubernetes deployment | [deployment/](deployment/), [launcher tasks](../../tasks/launchers.just), [standalone Helm lifecycle](deployment/standalone.py) |

The [test task module](../../tasks/test.just) supplies required binaries and
environments. Use `python3 -B tests/runner/launch.py tests/interfaces/AREA/DRIVER.py`
for repository Python entry points. [Execution inventory](../runner/suite.json)
distinguishes ordinary, browser and external-provider requirements; a contract
validator does not qualify a live session or deployment.

Read the [contribution rules](AGENTS.md) and the owning public contract before
changing expectations. Browser checks use Board's task module; independent SQL
clients use the pinned `sql-wire` shell. Failed, canceled or unavailable profiles
remain incomplete in automatic runner output.

The standalone Helm lifecycle takes a matching static release prefix with
`just test::standalone-chart PREFIX`. It owns a fresh Kind cluster and registry,
checks authenticated SQL, retained replacement and missing-installation refusal,
and retains private failure state for diagnosis. The chart render checks run in
`just test::deployments`; they do not substitute for this live proof.

## Board relational pin recovery

`just test::relational-callers` and `just transit-board::relational-browser`
exercise lost pin and release replies on local disk. Board can report an unknown
outcome while the Table request is still in flight. Before retrying or restarting
either process, the driver waits within the original request budget for the proxy
to observe a successful reply. The operation must match both the Board diagnostic
and the saved journal. Missing or mismatched evidence fails the test.

## Installed compaction with retained readers

`just test::server-direct-tables` [pauses an accepted compaction pass](installation/server_direct_history.py)
and releases one of two signed snapshots of the separate segments. After
restart, the driver checks the release and merge positions in the stopped
Table WAL. It verifies the old segment bytes under the surviving handle,
the merged rows under a new handle and expiry of the released handle.
The history lease spans both publications, archive, cleanup and restart.

## Installed collection

Run `just test::server-direct-collection` in the pinned development shell on
local physical disk. The [driver](installation/server_direct_collection.py)
keeps a WAL snapshot, two segment snapshots and a history lease open across
owner loss. It saves original SQL tokens before dispatch. Once archive and
WAL cleanup cover the delete, it stops the installation, joins the children
and [stages](../storage/local/installed_collection.zig) a native block and
two unpublished direct segments through the existing backend. A fourth object
has an independent owner.

The installed server accepts both collection fences. On a joined restart,
the same executable's node role uses a private copy of the resolved configuration.
It raises the collection threshold to keep new passes ineligible and spaces
bounded steps by 5 ms during marking and 40 ms during sweep. The installed
manager runs during reader grace with the ordinary one-second cadence.
The trusted clock, six-minute grace, two-second operation timeout and synchronous
durability stay in effect. The [exclusive disk wait](../runner/README.md#concurrent-local-disk-proofs)
precedes fixture creation and the readiness deadline.

The driver kills the node when the direct collector records its intent to
remove `table-segments/reused.tseg`. After joining, the helper puts the same
bytes under the same key at the current epoch. The [disk checks](../storage/README.md#collection-recovery)
distinguish the two allocations even though their payloads are identical.

The root caller revokes the configured maintenance grant with automatic work
disabled. The ordinary node restarts with maintenance enabled and must report
`denied`. After explicit regrant, run the [test server's node role](installation/node_fault_role.zig)
with `TEST_TRANSIT_COLLECTION_CLOCK_CURSOR` set only for that child. The
[clock fault](installation/collection_clock.zig) requires both the selected
cursor and the staged key. The node fails the next time sample on that
thread after authorization. Check the cursor against the private log and
require `clock` from signed storage inspection.
Each refusal must leave the intent and files intact. The ordinary executable
resumes the same pass, consumes the older entry once and preserves the new
marker, descriptor, payload and checksums through cleanup. Both the native
block and the other direct segment must disappear.

Reopen the server and compare native identity, signed Table reads, physical rows, original
receipts and both history intervals. Release one segment pin and recheck the
remaining readers under current privileges. The log identifies the executable,
clock fixture, staging helper, driver and installed definition. If a pass fails, compare its
last verified cut, phase and pending allocation with the separately observed
FIFO cursor. Failed runs keep their private fixture directory under
`/var/tmp`. This case measures neither default-cadence
performance nor remote object storage.

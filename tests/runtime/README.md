# Application runtime checks

These suites cover Station execution, application lifecycle, delivery, effects
and provider reconciliation. Direct data storage and query execution have their
own owners. Read the [Station reference](../../docs/handbook/reference/station.md)
and [contribution instructions](AGENTS.md).

| Boundary | Drivers |
| --- | --- |
| Application publication, activation and real binaries | [application/](application/), [callers](application/callers.py), [work-items](application/work_items.py) |
| Station turns, supervision, quota and lifetime | [station/](station/), [services](station/station_services.py), [server activation](station/server_activation.py), [lifetime](station/station_lifetime.py) |
| Delivery readiness and physical fault schedules | [Readiness](delivery/courier_readiness.py), [Vortex](delivery/vortex.py), [receipt-loss control](delivery/vortex_proxy.py) |
| Recorded HTTP/gRPC effects and outcomes | [effects/](effects/), [HTTP worker](effects/http_worker.py), [transactional HTTP](effects/http_transactional.py), [gRPC worker](effects/grpc_worker.py), [transactional gRPC](effects/grpc_transactional.py) |
| Document publication, conflicts, tombstones and retained revisions | [Crash schedule](document/document.py), `just test::document-local` (local WAL/objects), `just test::document` (the native disk owner) |
| Provider replacement and lost responses | [Upgrade schedule](deployment/runtime_upgrade.py) |
| Core authority, effects and readiness over the native WAL | [Native core](core/), [effect proofs](effects/effects.zig), [outbox](delivery/outbox.zig) |

The [test module](../../tasks/test.just) and
[launcher modules](../../tasks/launchers.just) supply actual binaries and explicit
provider profiles. Repository Python entry points use the shared test launcher.
Installed SDK adapters live in [sdk/](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/tests/sdk/README.md); deterministic transition
models and schedules live in [verification](../verification/README.md).

External fault experiments have explicit [prerequisites and limits](../harness/fault-profiles.md).
A reproducible seed specifies workload/fault intent, not OS scheduling. Runtime
history remains execution authority; provider state and names cannot grant rights.

## Private transactional Station

`just test station-transaction` builds the private Station composition and runs
[transactional.zig](station/transactional.zig) against an installed local node.
The [driver](station/transactional.py) independently checks interruption markers,
SIGKILL exit statuses, immutable saved declarations, replacement with a fresh principal/key for each actor, and retained restart
readback. The normal suite runs all registered cases;
`TRANSIT_STATION_TRANSACTION_CASES` selects a diagnostic subset and reports
`complete = false` unless the full inventory ran. Subsets do not qualify the suite.

The 128-byte and separate 1 KiB/six-key cases use a real detached body, Table
read-your-writes, direct KV, an input Queue ACK, a replay Stream and an output
Queue. Fault points cover pending publication, BEGIN, claim, input retention,
cut acquisition, handler dispatch, draft retention, statement staging/execution,
decision and progress cleanup. Failed/caught reads, exceptions, capacity and stop
have separate cases. A takeover after handler completion proves that the old
worker cannot publish despite its still-live input lease. Each recovery uses the original pending transaction and
asserts zero handler invocations. The call, timer/pool, Registry/Supervisor and
server-service schedules each reprovision a fresh disk installation under the
same one-page resident cache so completed fault-schedule journals do not
accumulate across unrelated schedules. These are process-failure schedules, not
power-loss or distributed authority qualification.

## Installed transactional HTTP

`just test http-transactional` builds `transit`, `transit-station-http-worker`
(`profile: "transactional_http_v1"`) and [http_transactional.zig](effects/http_transactional.zig),
then runs [http_transactional.py](effects/http_transactional.py) against a real
`transit server` with `external.courier: false`, a receipt-dropping / secret-auditing
HTTP proxy and an independent HTTPS/TLS peer. During object provisioning only,
the [shared proxy](effects/transactional_proxy.py) can forward identical signed
bytes up to three times on an HTTP 503 with a typed `HttpCapacity`,
`ControlCapacity` or `AuthorityUnavailable` response. It withholds one real
acceptance and verifies that the duplicate returns the same receipt.
The worker journeys retain their own reply-loss and recovery checks.
The internal transactional caller
commits more than four state mutations (five KV keys plus one `BYTEA` Table row)
and a 1,024-byte value, inbox `ACK`, journal, correlated `Wait.Record` and
immutable HTTP outbox intent in one `DirectTransaction`. The schedule exercises
pre-commit caller `SIGKILL` rollback, lost `admit_effect`/`observe`/completion
replies, worker principal/key and `generation` rotation (`101 -> 102 -> 101`),
`transit server` `SIGKILL` replacement, mid-flight `SIGKILL` after peer receipt
(`closed_unknown` with zero resend), pre-admission policy and credential
rejections (`not_dispatched`), unattempted caller termination (`cancelled`), and
offline secretless `Replay` followed by `.caller` hold release and multi-principal
retirement.

## Installed transactional gRPC

`just test grpc-transactional` builds `transit`, `transit-station-grpc-worker`
(`profile: "transactional_grpc_v1"`) and [grpc_transactional.zig](effects/grpc_transactional.zig),
then runs [grpc_transactional.py](effects/grpc_transactional.py) against a real
`transit server` with `external.courier: false`, a receipt-dropping / secret-auditing
HTTP proxy and an independent TLS `grpcio` peer across fresh disk installations
for each schedule group. Each installation repeats the [HTTP provisioning
check](#installed-transactional-http) with its own original command receipt.
The driver reports the recovered groups and retry counts. The
[proxy controls](effects/test_transactional_proxy.py) check changed receipts,
exhausted retries, secret detection and single forwarding outside setup.
The internal transactional caller commits five KV keys,
one `BYTEA` Table row, a 1,024-byte value, inbox `ACK`, journal, correlated
`Wait.Record` and immutable gRPC outbox intent in one `DirectTransaction`. The
schedule covers pre-commit caller `SIGKILL` rollback, all four gRPC shapes
(`unary`, `server_streaming`, `client_streaming`, `bidi` with 0-byte empty
protobuf messages), non-OK gRPC status `7` (`PERMISSION_DENIED`), dropped
`admit_effect`/`observe`/completion replies, worker principal/key and
`generation` rotation, `transit server` `SIGKILL` replacement, mid-flight
`SIGKILL` (`closed_unknown` with zero resend), explicit idempotent `.retry`
followup pinning its root exchange via a `.descendant` hold (`ExchangeDependency`
until child settlement releases the hold), pre-admission policy and credential
rejections (`not_dispatched`), unattempted caller termination (`cancelled`), and
offline secretless `Replay` plus multi-principal `Retirement`. `just test flight-transactional`
additionally runs [flight_transactional.py](../interfaces/flight/flight_transactional.py)
against an independent TLS PyArrow Flight peer (`DoGet`, six batches / 41
`int64`/null rows) and verifies typed Arrow replay after peer shutdown, secret
removal and `transit server` `SIGKILL` restart.

## Server-hosted transactional worker activation

`just test server-activation` builds `transit` and
[server_activation.zig](station/server_activation.zig), then runs
[server_activation.py](station/server_activation.py) against a real `transit server`
with `external.courier: false` and a five-service `station.file` manifest
(`observer`, `lifecycle`, `http-worker`, `grpc-worker` and `query-worker` with
`max_active_slots = 2`, `interval_ms = 25`, `idle_max_interval_ms = 1000`), an
independent HTTPS peer and TLS `grpcio` and PyArrow Flight peers. The fixture
verifies that both connectors reject an incompatible directory without
advancing the metadata KV position.

Session A verifies courier absence and compares native, KV and Queue positions
around three seconds of idle operation. It counts requests by route and
operation from server logs, checks service pass counts and measures CPU time
across the server tree using `/proc/<pid>/stat`. It measures first-work wakeups
and completion for HTTPS, gRPC unary, Flight `DoGet` (one six-row Arrow batch)
and a retained Table+KV query. Separate Queue schedules check concurrent
enqueue, delayed visibility, waiter saturation and disconnect without a claim.

Four HTTPS requests fill two active slots. Killing the worker during dispatch
must leave exactly one `closed_unknown` outcome. A second replacement opens
nine prelinked `HTAC` entries across two pages and completes all nine. The
independent peer must see every request exactly once. The fixture also verifies
joined shutdown, retained restart and readiness withdrawal on credential rotation.

Session B constrains both `storage.requests.data_bytes` and
`storage.admission.data_bytes` to 1 MiB. Reserved control operations complete
Queue ACK and claim-read release, Stream read release, Table and KV pin checks
and releases, and transaction settlement with zero control refusals while
ordinary data requests receive `StorageQuota` refusals.

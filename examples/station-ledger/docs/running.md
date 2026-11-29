# Running the Station example

Use a separately named installation. The launcher persists the example choice;
it never converts a counter realm or creates extra state in an existing one.
After first startup, every command selects the saved example automatically.

```sh
export TRANSIT_LAUNCHER_NAME=station-demo
export TRANSIT_LAUNCHER_BASE_PORT=18400
just launchers::local::up --example station
```

Local and Compose `up` run in the foreground; Ctrl-C stops their own services
and preserves data. Use `--detach` for background operation. For the container
waypoint, replace `local` with `compose`; for Kubernetes/Substrate use `reference`.
Give concurrently running profiles different ports. Board's listener/origin and
logging use the shared [launcher settings](../../../launchers/README.md#local-development-configuration).
No workload receives operator, storage, provider or Board credentials.

The server owns native authority, maintenance and delivery. Local and Compose
retain its complete installation under `server-data/installation`; the reference
chart mounts a retained node PVC. Only the server receives the operator root and
registrar keys. Provisioning records native policy through the public API before
the server activates the original direct Table configuration and workers start.
Ordinary restarts open the same history and never initialize missing data.

## Workloads and identities

| Role | Principal | State and responsibility |
| --- | --- | --- |
| ledger | 1 | Typed total Table and immutable application KV audit; grants the requester finite query access |
| requester | 6 | Durable calls, correlations, query uploads and source-owned result references |
| coordinator | 7 | Registry scope 1, `ledger` binding, and one supervised child |
| station-observer | 10 | Reads waiting/child records and sends trusted timer/lifecycle observations |
| station-lifecycle | 11 | Reads supervisor intent and applies separately scoped ledger lifecycle operations |

The observer and lifecycle identities run inside `transit server` as private
services. The launcher supplies a frozen manifest and separate private seeds;
there are no independent Station controller binaries or deployments. Their
configuration and current grants gate server readiness. Use node/server logs for
service failures; Substrate runtime controllers still manage physical workers.
| runtime-ledger/requester/coordinator | 4/8/9 | Reference only: each reconciles one PID's Substrate Actor and fresh activation |

The launcher records each native provisioning command and declaration before
relying on its outcome. Each worker has a distinct login role and an execution
grant for its PID. The installer can select the declared resource owner roles.
The node's registrar (1000) binds the objects to native authorization. The
operator (1002) can append inputs, submit a retained query and inspect the
result. The query worker (1003) owns the result store and reads the operator's
sealed upload. Current SELECT rights on the original source govern result
disclosure. The observer and lifecycle actuator have separate grants. [Runtime
permissions](../../../docs/handbook/reference/security.md)

Board's inspection principal is 2. Its separate read-only Catalog viewer
(1004) can inspect process generations, read actor control entries and inspect
the declared logs. The actor view identifies the original PID, actor digest,
Table and KV definitions, Queue receipts, journal and completion count. The
server runs with actor outbox delivery and registered observer, lifecycle and
query services. [Board actor inspection](../../../docs/handbook/reference/board-api.md#station-actor-inspection)

## Send and inspect

```sh
just launchers::local::send -2 delta-1
just launchers::local::send lookup lookup-1
just launchers::local::send query query-1
just launchers::local::inspect query-1
just launchers::local::inspect
```

Integers become durable calls through the requester's Queue. A registry lookup
records the verified PID and routes a zero-delta call to that PID. A query
saves its exact source grant and operation before submitting the SELECT. Reuse
the same request ID and input to recover an admission. Inspect the query ID
to read its balance, original job identity, source basis and terminal row
count. Stopping an installation leaves accepted work available to a replacement.

## Recovery and incremental work

```sh
just launchers::local::restart ledger
just launchers::local::build ledger
just launchers::local::update ledger --no-build
just launchers::local::down
just launchers::local::up
```

Native/Compose replacement rotates the role's worker key and records fresh
ownership. The single example executable contains all three behaviors, so an
artifact update selects and replaces all roles using that executable. Committed
rows, correlations, registry bindings and captured results remain in Transit.

Reference mode runs one Actor and versioned worker pool per role. Helm installs
the services, three runtime controllers and the observer, lifecycle actuator and query worker with
separate Secrets. The shared bootstrap emits one public key and pins the
controller-granted generation; private keys are never snapshot data. Worker loss
recovers the same PID/Actor using a fresh worker pod/key. `restart ledger` confirms
provider stop, recycles only that role's pool, then requests a fresh activation.
Compatible `update ledger` records each PID's template change and preserves its
catalog declarations. Saved update plans and exact commands resume partial work.

Supervision records one retry for a failed ledger head; it never drops that head
or spawns a replacement PID implicitly. Native/Compose placement remains a trusted
launcher action. On Substrate, logical retry can cold-boot in the old pod, which
does not meet the fresh-worker requirement: inspect the unavailable placement and
use a reviewed pool replacement, such as `restart ledger`. This example does not
add pod-deletion rights to framework/runtime controllers or promise arbitrary
provider placement will eventually succeed. See the
[runtime contract](../../../contracts/RUNTIME_SUBSTRATE_V1.md).

Checked-in [Process Compose](../process-compose.yaml) and
[Docker Compose](../docker-compose.yaml) describe this example's topology.
The [Transit chart](../../../deploy/reference/chart/README.md) owns the reference topology;
launchers supply instance values, credentials and durable provisioning.
`test-station` in each launcher task group provisions an isolated installation,
exercises registry/call/Arrow exchanges, upgrades all three workers with their
PIDs retained, verifies Board provenance and stop/start recovery, and cleans up
after success. The reference proof kills a real worker
pod. Failed runs retain their named installation and logs for inspection.

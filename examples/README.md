# Runnable Transit applications

Start with the [dataset quickstart](../docs/handbook/guides/quickstart.md) to define,
query and evolve a Table through the running server. These examples then show
how to extend Transit's data lifecycle with custom transformations, collaborative
edits, coordination and recorded effects through the public client or Station.
Each directory keeps its entry point and application handler together; no example
is required to run the authority.

The public [workload gallery](../docs/handbook/guides/workload-examples.md) connects these
applications to inspection, telemetry, coordination, research, shared context
and enrichment, with source excerpts across SQL, Python, TypeScript, Rust and Zig.

| Example | Binary | Application behavior |
| --- | --- | --- |
| [Work items](work-items/README.md) | `transit-work-items` | Two-column application with bounded, verified data migration and native disk recovery; generated UI/placements pending |
| [Counter](counter/README.md) | `example-counter` | Add decimal-text integers with checked arithmetic |
| [Byte log](byte-log/README.md) | `example-byte-log` | Concatenate opaque input bytes into bounded state |
| [Station ledger](station-ledger/README.md) | `example-station-ledger` | Three behaviors with Tables, durable calls, Arrow queries, registry and supervision |
| [HTTP caller](station-http/README.md) | `example-station-http` | Immutable request, separate effect worker, correlated outcome and bounded replay |
| [RPC caller](station-grpc/README.md) | `example-station-grpc` | Pinned descriptor, finite protobuf batch, separate effect worker and captured replay |
| [Collaborative Document](station-document/README.md) | `example-station-document` | Two independent structured/text editors, fenced writer, conflicts and resynchronization |
| [State query](state-query/README.md) | `example-state-query` | Finite SQL, persisted original intent, exact signed retry and bounded nested result pages |
| [Signed HTTP service](serving/README.md) | `transit-serving-example` | Two gateways, durable admission, scoped results and fresh worker/disk recovery |
| [Finite Flight](flight/README.md) | `transit-flight-gateway` / `transit-query-host` | TLS Flight SQL with independent PyArrow/ADBC consumers, exact admission retry and physical recovery |
| [Database wire](sql-wire/README.md) | `transit-sql-gateway` / `transit-query-host` | PostgreSQL/MySQL TLS, typed prepared reads/writes and fenced physical recovery |
| [Language callers](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/examples/station-sdk/README.md) | Per-language examples | Shared Station behavior/Table API across C/C++, Rust, Python, Node, Java, .NET and BEAM |
| [Go input caller](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/examples/go-client/README.md) | `transit-go-client` | Separate signed preparation, persisted exact input and seedless admission recovery |

The [public SDK examples](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/examples/station-sdk/README.md) share counter/query payload
formats and fixtures. Their owning guides and the proof ledger describe the
implemented language profiles and installed-consumer coverage.

The [Station running guide](station-ledger/docs/running.md) starts a persistent
installation with Board in local, Compose or reference mode. The smaller examples
below expose the raw Transit caller loop without Station.

From the repository root:

```sh
nix develop
just examples::run counter
just examples::run byte-log
```

Each command builds the platform and example binaries, then [local.py](local.py)
starts fresh the native disk owner and `transit server` on loopback ports. It creates
random private keys, provisions a PID with a scoped caller grant and ownership,
sends two inputs, runs the actual Zig application, and reads back committed state.
The expected results are `12` and `hello world`. The launcher removes its own
processes, temporary keys and storage on exit; it never connects to an existing
realm or cluster. Python only provisions the demo—the Zig examples execute all
application turns.

For a system that stays up with Board and preserves state across restarts, use
`just launchers::local::up` or `just launchers::compose::up`. The
[launcher guide](../launchers/README.md) owns that workflow; these disposable
examples remain useful for short, isolated demonstrations.

To use an existing development authority, build the examples and supply the
configuration described in their READMEs:

```sh
just examples::build
zig-out/bin/example-counter counter.json
zig-out/bin/example-byte-log byte-log.json
```

`just build::debug apps` installs platform commands (`transit`, `transit-runtime-controller`,
`transit-client-host`). `just examples::build` installs the Zig example applications. The root
Zig build supplies the counter/byte-log dependency, `transit-client`; no example
imports `transit-core`, storage or a deployment provider.

Both examples poll one process, retain the same signed pending request when a
response is uncertain, and stop on stale ownership or a recorded handler failure.
`--once CONFIG.json` commits one input and prints its receipt; an empty mailbox
returns `NoPendingInput`. A finite process first obtains its turn permit. A
transport outage can keep a pending operation retrying; `--once` does not impose
a whole-program deadline or establish that an interrupted commit was rejected.

Optional `publish_to` records an output containing the new state in the same turn.
It requires `publish` permission on the source PID. Delivery is a separate
operation performed by an authorized courier/controller; the examples do not
deliver their own outboxes or execute external effects.

The small execution loops are intentionally visible in each example. Shared
public client operations live in `transit-client`; the ledger shows how Station
builds the higher-level programming interface on those operations.

## How the examples are tested

`just test::callers` launches these same binaries. Fault orchestration and protocol
assertions live under [tests](../tests/runtime/application/callers.py), with an application-independent
[Zig probe](../tests/interfaces/native/client_probe.zig). The proof drops commit responses and injects
malformed unavailable replies, checks identical retries and receipts, verifies
atomic output delivery, rejects stale
revisions/owners and unauthorized effects, and restarts the native disk owner and the node.
The probe never performs a successful application turn.

The counter additionally supplies the workload for `just test::service` and the
Kubernetes/Substrate reference proof. See the [client guide](../packages/zig/transit-client/README.md)
and [command reference](../tasks/README.md).


The counter, byte-log, exchange and Document launchers use the public server
composition, including its owned maintenance and delivery. Container placements
retain the server installation independently of the container and wait for the
supervisor's readiness record.

The serving, Flight, SQL-wire, state-query and work-item placement scripts also
serve as component qualification schedules. Their explicit
`native-authority-fixture` image preserves restricted caches, independent
bootstrap, direct Table attachment and deliberately stalled delivery. The check
graph builds that fixture under `tests/`; it is not a released executable or
container. These schedules establish component and provider behavior. Installed
server and launcher proofs establish product composition.

The reference component fixture uses the chart's authority labels on its
initializer and authority pod so the storage ingress policy admits only those
owners. Application workers and denial probes keep their separate labels. The
initializer job is removed after successful completion, before starting the
authority, so recovery selectors identify only the running authority.

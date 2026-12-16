# transit-station-grpc-worker

The finite M16 Zig worker composes the [RPC adapter](../../packages/zig/transit-station-grpc/README.md)
with the shared [Exchange worker/service helpers](../../packages/zig/transit-exchange/README.md).
`just test::grpc-worker` qualifies all four shapes, partial-capture worker loss,
node/store restart, explicit retry, current-policy reads and bounded cleanup over
the native disk owner. Installed callers pass in every M11 language. The Zig
[caller example](../../examples/station-grpc/README.md) also qualifies local,
Compose and isolated Kubernetes/Substrate recovery;
[proof details](../../docs/history/qualification/runtime.md#m16-finite-connector-qualification) separate these limits.

Build with `zig build transit-station-grpc-worker`. Supply one JSON configuration
file with authority URL, realm/principal/seed file, PID/fresh generation, activation
marker directory, state association, exchange ID, endpoint revision and finite
endpoint configuration. The endpoint pins a numeric IPv4 destination, TLS host,
explicit CA file and network/byte/message limits. Credentials bind immutable
binding/version/metadata names to local files; at most 16 files, 4 KiB each.
Resolve them only after dispatch and zero their memory on completion. No secret
values or local secret paths enter capture, stdout or diagnostic events.

`prepare` reads a canonical Request JSON file and a GRB1 batch file, validates
frozen policy, publishes the independent exchange copy and commits one intent.
`accept` obtains those inputs from an authenticated caller's sealed publications
under current read grants, exact method/schema/metadata scope and a fixed reply
route. `execute` validates the captured request against current configuration,
then dispatches only a pending effect. An already authorized predecessor is
closed unknown without resending. Complete capture can resume observation and
settlement. An explicit retry has a new exchange/effect and identical frozen
request/policy/key, consuming the original EXB2 budget and deadline.

The physical connection belongs to one invocation. Each OS invocation requires
fresh ownership; a private exclusive activation marker prevents re-entering a
used generation. This is explicit operator placement, without automatic growing
runtime bindings or supervision. Public admission uses a separately configured
caller PID/resource/scope. Associations confer no grant or implicit lifetime hold.
Capture resources must have neither an owner nor a deadline.

`poll` advances pending mailbox admission; `release` explicitly disposes the
recorded caller hold, retires availability and performs up to `cleanup_steps`
(default 64, maximum 128) bounded reclamation steps. Unsettled effects, descendant
holds and other consumers prevent retirement. No retention timer is implicit.
A fresh invocation resumes unfinished cleanup with the same exchange identity.

Per-call capture admits at most 256 segments / 384 KiB, with 8 KiB segments and
4 KiB body parts. This accounts for a 64 KiB outgoing batch, 256 KiB incoming
framed bytes, indexed message headers and policy/metadata. It does not limit the
number of retained calls. The deployment must provision ordinary capture capacity;
the kernel control reserve does not fund arbitrary framework writes.

Structured bounded stderr events are `service.*`, `grpc.worker.operation` and
`grpc.transport.completed`. Stdout is one JSON summary separating capture phase
from kernel outcome. Status is captured RPC evidence, not business success;
closure never promises cancellation or rollback at the peer. All message/body
replay uses the public current-availability reader with dialing and credentials
absent. Board exposes bounded, authorized shape/schema, half-close, directional
count and terminal metadata; its browser proof checks live read revocation.

## Recovery qualification

`just test::grpc-faults` exercises preparation/dispatch/completion/observation
crashes, current dispatch revocation, work cutoff and control progress while the
peer blocks. `just bindings::grpc-faults` adds committed public reply loss and
caller retirement after dispatch. All use disk-backed authority and real process
loss. A prepared attempt may resume before authorization; an authorized predecessor
without complete capture closes unknown, even if the process was killed before
opening its socket. Complete captured evidence can resume local observation and
publication. A retired caller's route is permanent; a new PID cannot receive it.
The exact schedules and timings are in the [test guide](../../tests/README.md).
`just test::grpc-control` runs the finite work-cutoff and blocked-peer closure
portion in its own disposable disk installation.

## Private transactional gRPC profile

Setting `"profile": "transactional_grpc_v1"` in the worker configuration runs
`transit_station_grpc_transactional.Executor` in `step`, `drain` or `service`
mode (including continuous `service` loops when `max_steps` is omitted or `0`,
bounded `max_active_slots` `1..16`, `idle_max_interval_ms` `1..1000 ms`
`QueueWait` parking and paged 28-byte `"GRAC"` `KV.scan` recovery) over signed
`DirectTableClient` and native authority clients (`transit server` with
`external.courier: false`), without native actor turns; the same runtime can also
be hosted directly inside `transit server` via a `mode: "grpc_worker"` entry in
`station.file` (hosting unary/streaming gRPC and outbound Arrow Flight).
`just test::grpc-transactional`, `just test::flight-transactional` and
`just test::server-activation` exercise all four gRPC shapes and outbound Flight, non-OK status
observation, pre-commit caller `SIGKILL` rollback, dropped `admit_effect` /
`observe` / completion-settlement replies, worker principal/generation rotation,
`transit server` `SIGKILL` replacement, mid-flight `SIGKILL` (`closed_unknown`
with zero resend), explicit idempotent `.retry` followup with `.descendant`
hold blocking premature root retirement, pre-admission policy/credential
`not_dispatched`, unattempted caller termination (`cancelled`), and offline
secretless `Replay` plus multi-principal `Retirement`. All existing finite modes
remain unchanged when `"profile"` is omitted or `"legacy"`.

# transit-station-http-worker

An initial finite M15 worker composing the public growing Station client,
[exchange capture](../../packages/zig/transit-exchange/README.md) and
[HTTP transport](../../packages/zig/transit-station-http/README.md). It is under
qualification; this executable does not complete M15's public lifecycle, credential,
or deployment scope. All ten public SDKs qualify the finite request/call/replay
profile through the [shared caller schedule](../../docs/history/qualification/runtime.md#m15-connector-work-in-progress).

`just test::http-worker` qualifies the real binary with the native disk owner and
the owned MinIO fixture (Docker required, 8 MiB hot storage bound),
lost seal/dispatch/observation responses, node/store restart, current read
revocation and worker SIGKILL after remote application. Recovery closes unknown
without resending; sealed results replay through the public read adapter.
The TLS proof includes versioned credential/header scope, private secret
resolution, capture omission and replay after the credential file is removed.
Explicit idempotent retries, redirects, status queries and cancellation requests
use new linked effects under frozen endpoint policies.
The public retry schedule also authenticates the original caller, rejects changed
scope/policy before child allocation, restores a revoked request grant, loses the
accepted child receipt and resumes under fresh ownership. The independently
idempotent peer observes two sends and one application for that logical operation.
Public redirect, status and cancellation calls publish separate requests and
receive their own authenticated correlations without changing the original effect.
An admitted child holds ancestor evidence through settlement or explicit
abandonment; the disk proof refuses parent cleanup across restart until those
obligations finish.

`zig build transit-station-http-worker` installs the binary. Supply one JSON
configuration file containing authority URL, realm/principal/seed-file, PID and
fresh ownership generation, required `state` association, an activation marker
directory, exchange ID, endpoint revision and the transport's explicit endpoint
configuration. The principal needs current inspect/execute/publish/send/effect
rights scoped to the worker PID and read/write access to its associated resource.
The mailbox admits this worker's ticks, authenticated effect results and, when
configured, scoped process-origin calls. Capture requires an independent resource
with no owner/deadline. Provisioning and ownership remain separate administrative
work. See [public admission and recovery](docs/admission.md) for `accept` mode,
request publications, fixed caller destinations and lifetime requirements.
The [capacity and recovery guide](docs/capacity.md) records finite budgets,
measured storage amplification and the limits of kernel control-reserve headroom.

In `prepare` mode, supply a typed `Request`, optional body file and finite
`reconcile_before_ms`. Preparation captures the metadata, rendered head and body,
then freezes exact coverage with one kernel effect. Request metadata is at most
8 KiB. A fresh activation can resume interrupted preparation with the same
metadata/body. Sealed segment commitments and partial chunks reject changed
bytes, and the original reconciliation deadline is retained. Repeating a ready
preparation does not create another effect. A controller may explicitly release
unfinished preparation that has not committed an intent; no remote cancellation
is implied. The body is at most
64 KiB. This initial executable owns a bounded 64 KiB
request buffer; responses are captured in 4 KiB segments. At most 16 configured
credential bindings identify a name, immutable version, allowed header and local
file. References require TLS and an exact binding/header match. Values are read
only by the authorized transport, bounded to 4 KiB each, never captured, and
zeroed on cleanup. The configured registry is trusted deployment policy; managed
secret-provider integrations and online registry mutation are not implemented.

In `execute` mode, the worker loads the committed request and checks the configured
endpoint revision/authority. Only a still-pending effect can receive a fresh
dispatch authorization. The timeout/byte bounds, header allowlist and explicit
CA bundle digest must also match the prepared policy. HTTPS requires `ca_file`,
bounded to 1 MiB and immutable during an activation. The network timeout is capped
by the remaining original reconciliation budget. Only that authorization permits
one network send. Already-authorized work from a lost
worker closes unknown without resending. A complete sealed capture can resume
its kernel observation after restart. Exact Transit retries reuse signed bytes;
they are separate from external execution. Each OS invocation requires a fresh
generation; the activation marker prevents reusing a previously entered generation.

An endpoint's trusted `retry_policy` names an immutable policy ID/revision and
one `key_header`. Set the root's finite `max_attempts` before preparation (default
one). An explicit new `prepare` with `followup: {parent, reason: "retry"}` and a fresh exchange ID can
retry an unknown parent only with identical canonical metadata and body, including
one nonempty literal idempotency key. The endpoint must implement that versioned
idempotency contract; the worker cannot infer it from an HTTP method. Followups
share the original deadline and total attempt budget. There is no automatic
retry, renewed budget, or reuse of an already-authorized kernel effect.

`redirect_policy` declares an ID/revision for explicit redirects. A `redirect`
followup requires an observed complete 301/302/303/307/308 response and one captured,
allowlisted Location. Only an exact origin-form target at the same authority is
accepted; credentials, method and body remain unchanged. POST and other methods
besides GET/HEAD require 307/308; the worker does not guess method rewrites.

`reconcile_policy` and `cancel_policy` each fix an ID/revision, method and literal
target before the root intent. Reconciliation permits GET/HEAD; cancellation
permits POST/DELETE, both with empty bodies and unchanged credential/header scope.
Their `followup.reason` values are `reconcile` and `cancel`. They require a closed
unknown parent and get independent captured outcomes. A cancellation request does
not undo prior remote work, and status evidence does not reopen or rewrite the
original kernel effect. Every followup consumes the original total budget/deadline.

The worker emits exchange identity, capture phase, kernel outcome and byte/segment
counts on stdout. `phase: "complete"` describes sealed capture; `outcome` separately
reports `pending`, `authorized`, `unknown`, `observed`, `cancelled`, `closed_unknown`
or `not_committed`. Capture completion alone is not kernel outcome acceptance.
It does not log bodies, request targets or credential material. HTTP status is
captured evidence, not a claim of business success. Resource retention remains
unlimited; group retirement and dependency-safe cleanup are explicit operations.
`release` mode is the trusted controller's explicit disposal of the
caller's replay hold. It requires a recorded terminal kernel decision,
retires group availability, then performs at most `cleanup_steps` bounded steps
(default 64, maximum 128). Invoke again with fresh ownership to resume. It never
resolves an unsettled effect or releases other consumer dependencies. The disk
proof restarts after retirement and partial reclamation, rejects replay while
bytes remain, and finishes cleanup without another remote request.
TLS authenticates the virtual host while dialing a provisioned numeric address;
no proxy environment or implicit DNS selection changes that destination.

## Diagnostics

The worker uses the shared bounded telemetry runtime on stderr; its JSON summary
on stdout remains machine-readable. `LOG_LEVEL` and `LOG_FORMAT` follow the
[telemetry package](../../packages/zig/telemetry/README.md). Lifecycle events are
`service.starting`, `service.ready`, `service.failed` and `service.stopped`.
`http.worker.operation` measures one finite prepare/accept/execute/release/poll
invocation. Identities are attached only after authenticated ownership and resource
reads. Recovery of a closed unknown outcome reports `uncertain` even if the local
operation succeeded.

`http.transport.completed` measures the single newly authorized transport call,
including its durable capture callbacks. It records the dispatch receipt position,
status when available and a finite error name. Transport completion does not
claim kernel settlement or remote business success. A failed call reports remote
uncertainty; recovery without a send emits no transport event. No URL, target,
header, body, credential path or secret value enters these events. Upstream Transit
attempts use their existing client events and the local operation's trace parent.
Application metrics use the runtime's fixed scopes/outcomes and duration buckets;
identities never create metric labels. Counts reset per OS invocation.

The disk worker proof checks structured events, secret exclusion, an observed
recovery with stderr deliberately blocked, and absence of a new-send event on
that recovery. `just test::telemetry` separately qualifies bounded queues,
closed/stalled sinks, independent metrics and shutdown under one-CPU affinity.
Lost diagnostics do not change authority or cause a retry.

## Transactional HTTP worker

`transit-station-http-worker --transactional CONFIG` runs one admitted Exchange
to settlement and caller notification. CONFIG supplies the shared definition,
authority URL, seed-file reference and a binding. The binding names the signed
catalog connection, admission directory, committed row key, endpoint revision,
HTTP endpoint and allowed request scope. A replacement uses the same binding.
The actor's KV and chunk Stream hold the request, response and original outcome.

The caller prepares a bounded request template, rendered head and body through
the signed capture interface. It freezes that request in the actor transaction. The worker verifies the endpoint commitment, scope, rendered head,
body length and frozen member chain before authorizing a send. The body
limit is 65,536 bytes. For authenticated TLS requests, declare each permitted
header, binding and version in `credentials`. Supply a matching absolute
file path in the worker's private `files` configuration. Only a fresh send
reads those files. Transcript readers see the versioned reference in the
request head and the redacted response. A request
template or rendered head must fit one declared member. TLS requires an explicit
CA file. The request binds the digest of the parsed trust anchors. The TLS
handshake uses that same in-memory bundle. Each receive callback persists its bytes
before the adapter can advance. A complete HTTP framing record is required
before observing a result. The original actor consumes the signed writer's
Queue notification and releases its caller hold with the application result.

The installed server service child also accepts this finite binding. After a
worker disappears, the replacement resolves the stored native command. A
previously authorized attempt with incomplete framing closes unknown. Once the
dispatch reservation exists, settlement works with the CA file offline. The
worker never sends a second HTTP request for that attempt.
[Server registration](../transit-cli/docs/server.md#station-services)
· [Exchange storage and holds](../../contracts/STATION_EXCHANGE_V1.md#transactional-capture-members-and-replay-holds)

### Actor outbox activation

The installed server's private `http_outbox` service accepts an actor
declaration and a single route. It waits for a committed request from that
actor and publishes a completed pass after settlement and caller notification.
An idle wait returns after at most one second. Repeating the wait after a lost
reply resolves its original selection. A persisted cursor in the actor's
control KV keeps the selected source available after scheduling ACK and
claim-read release. A replacement can finish an admitted request with the
same registration. A stale lease resolves through the Queue's original
settlement outcome. A redelivery keeps the original native effect identity.

Use this registration for an actor whose outbox carries Exchange requests for
the declared HTTP route. An incompatible intent or route leaves the original
available for inspection. The service processes one request at a time. Private
gRPC, Flight, SOURCE and retained query workers have their own activation
profiles. [Server registration](../transit-cli/docs/server.md#station-services)

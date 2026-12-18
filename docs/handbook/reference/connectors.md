# Effects, HTTP and gRPC connectors

Use a connector when application work must perform external I/O. The application
records intent; a trusted worker obtains authorization for one attempt, performs
the I/O and captures its observations. Recovery reads those records. Replay must
not dial, send, resolve secrets or repeat the effect.

Declarative [CREATE CONNECTION](sql/create-connection.md) and
[CREATE SOURCE](sql/create-source.md) currently publish and inspect HTTP ingestion
definitions in native cohosted SQL. They bind an existing Stream and explicit
executor, support retirement and restricted DROP, and report `never_run`.
They do not yet schedule HTTP requests or capture bodies. The recorded effect
profiles below have their own execution contracts.

The typed connector catalog also publishes application HTTP sinks. Each sink
binds an exact connection and its own native `inspect`/`use` authority, protects
the connection from DROP, and supports retirement before removal. Its bounded
transport profile permits GET or form POST, protected JSON responses, redacted
metadata capture, one attempt and no redirects. Native cohosted
[CREATE SINK](sql/create-sink.md) publishes these declarations and supplies
explicit role authorization and desired activation controls. Application HTTP
dispatch remains unfinished. See the
[application sink contract](../../../contracts/SOURCE_V1.md#application-http-sinks).

The [sealed HTTP import component](../../../packages/zig/transit-source-import/README.md)
can retain an already complete, authenticated Exchange or private transactional
HTTP capture and copy its raw response into destination-owned
[SOURCE capture storage](streams.md#owned-source-captures).
It verifies complete HTTP coverage, status, body length and SHA-256 before
publication, records the original destination outcome before releasing its hold,
and performs no network dispatch. This component seam does not activate SQL
SOURCE declarations or install an upload endpoint. See the
[private transactional sealed HTTP handoff contract](../../../contracts/SOURCE_V1.md#private-transactional-sealed-http-handoff).

## Intent, attempt and outcome

An intent binds destination, operation, request content, credential references,
capture policy and finite budgets. An attempt adds dispatch identity and its
authorization. A remote outcome is established only by the evidence the connector
can record; admission of intent is not completion of the external operation.

```mermaid
flowchart LR
  Intent[Recorded intent] --> Permit[Authorized attempt]
  Permit --> IO[External I/O]
  IO --> Capture[Durable capture]
  Capture --> Outcome[Accepted outcome]
  Permit --> Unknown[Unknown if evidence is incomplete]
```

After authorization, an attempt is potentially in flight even if its worker is
paused before sending. Losing a worker, timing out, revoking its grant or closing
the local attempt cannot prove remote rollback. A retry that could execute new
external work needs explicit connector policy and new authorization. Native exact
retry of an already prepared protocol operation is a different mechanism.

Native inspection retains the original authorization grant revision, last
observation input/revision and closure provenance. It distinguishes an accepted
result, exhausted observation budget, explicit abandonment, reached deadline and
cancellation of an unattempted intent. Deadline evidence includes the authority's
trusted clock lower bound. These facts survive exact retry, policy changes and
restart; current rights still govern disclosure. An accepted opaque result
completes the native observation boundary, without interpreting business success.
Board displays this evidence and its shared diagnostic beside the recorded phase.

HTTP and gRPC outcomes also expose an owned diagnostic through every SDK. It
includes the resource-local exchange identity, native effect/attempt and exact
protocol status. A complete HTTP 409/500 or non-OK gRPC response remains an
observed response; it does not establish rollback or make a retry safe. A gRPC
UNKNOWN status differs from an exchange whose remote outcome remains unknown.
Not-dispatched exchanges have no authorized attempt. Rejected calls retain their
admission reason separately from the outcome of earlier work. The rejection
records the original input position and payload commitment, failing field,
validation rule, original cause when one exists, and expected/supplied numbers,
text or digests. Policy, parent state, deadline and attempt-budget failures use
the values observed at the rejecting check. Bounded strings explicitly mark
truncation; withheld and unrecorded values remain distinct. Another caller's
parent and a missing parent produce the same unavailable result. Credential
contents are never included. See the [admission record](../../../contracts/CONNECTOR_ADMISSION_V1.md).

Follow-up policy failures distinguish missing policy, retry-key count/kind/byte
limits, redirect status/Location/scope and the first changed frozen policy field.
gRPC checks separate method, stream shape, descriptor digest, credential reference
and request provenance. Private routing, credential/header payloads and redirect targets are
withheld in policy comparisons; their field paths still identify the failed
check. Correcting a policy does not change an already delivered rejection.

Reply diagnostics mark absent capture causes as unrecorded; retained capture
and native effect inspection supply their own evidence under current rights.
Allocation, storage and trust-file read failures propagate without committing
an admission rejection. An input rejection neither settles previous work nor
authorizes a fresh send.

An accepted HTTP/gRPC call can fail validation during preparation before creating
an effect intent. Its saved route then reports `not_dispatched`. The original
capture diagnostic identifies the failed field, rule, cause and permitted
comparison values; it remains available after restart and exchange retirement.
A changed worker configuration cannot replace an already admitted failure.
Examples include the actual body-size limit, a later invalid header/target piece,
and the credential-reference index that fails policy. Credential contents and
private binding paths remain withheld. Inspection creates no new attempt.

If admission rejects a call, no route or capture exists for it. An `accept`
activation reports the missing admitted call and preserves the correlated
rejection; it does not replace that rejection with a capture lookup failure.

## Committed Queue intents

The installed typed Queue API can admit a native effect from an already committed
transactional row. It verifies the original selected row, exact bytes and
execution provenance under current Queue rights, then checks the current process
owner, generation and native execute/effect rights. Native inspection rights are
also required to return the effect. A signed native command alone cannot prove
that its source row committed.

The permanent row-to-effect mapping preserves the original effect and attempt
through lost replies and worker replacement. Inspect it with the signed
`effect_admission` query; an expired scheduling lease never authorizes another
send. Admission does not dispatch, ACK, release the claim's payload-read dependency
or complete a connector. Keep that dependency until a durable capture/outcome
owner can recover without its bytes. Terminal effect collection retains the
mapping and reports collection rather than making the identity available again.

This is an admission foundation. The finite HTTP/RPC workers below still use
their existing native-turn Exchange capture contract. See the exact
[admission contract](../../../contracts/TRANSIT_V1.md#committed-queue-effect-admission)
for the source commitments, trust boundary and crash outcomes.

A private [transactional capture storage adapter](../../../packages/zig/transit-exchange/README.md#private-transactional-storage)
stores bounded bytes in a declared Stream alongside a prepared KV head and state
in one common transaction. It recovers the original append and retained read before
publishing the descriptor and coverage in one atomic KV mutation, closes completed
chunk-staging originals so physical collection can reclaim 64 KiB staging bodies,
coordinates committed Queue effect admission across worker replacement before
scheduling `ACK` and separate `QueueRead.Release`, and backs caller, consumer
and descendant holds with `StreamRead` pins until explicit retirement drains
chunk pins for opted-in Stream age expiry. Unlimited retention remains the
default.

The private [transactional HTTP connector](../../../packages/zig/transit-station-http/README.md#private-transactional-http-module)
and [HTTP worker transactional profile](../../../apps/transit-station-http-worker/README.md#private-transactional-http-profile)
compose that storage adapter, committed Queue effect admission, bounded active
slots (`max_active_slots`, `1..16`), paged `"HTAC"` recovery discovery, `QueueWait`
idle wakeups (`1..1000 ms`), single-attempt
HTTP/TLS transport with `WriteGate` revalidation and private secret resolution,
and atomic execution-fenced correlated replies—either as standalone worker daemons
or hosted directly under [server-owned Station services](../../../apps/transit-cli/docs/server.md#station-services)
with embedded native `courier` disabled. See the
[private transactional HTTP contract](../../../contracts/STATION_HTTP_V1.md#private-transactional-http-profile)
for exact request/intent commitment, recovery across worker rotation and server
replacement, `observed` / `closed_unknown` / `not_dispatched` / `cancelled`
boundaries and offline replay.

The private [transactional gRPC connector](../../../packages/zig/transit-station-grpc/README.md#private-transactional-grpc-module),
[gRPC worker transactional profile](../../../apps/transit-station-grpc-worker/README.md#private-transactional-grpc-profile)
and [transactional outbound Flight replay module](../../../packages/zig/transit-station-flight/README.md#private-transactional-flight-module)
compose the same capture storage, committed-Queue effect admission, bounded active
slots (`max_active_slots`, `1..16`), paged `"GRAC"` recovery discovery and
`QueueWait` idle wakeups across all
four RPC shapes, post-connect HTTP/2 `WriteGate` revalidation, non-OK RPC status
observation, explicit idempotent `.retry` followups with `.descendant` holds
blocking premature root retirement, and network-free / secretless protobuf and
Arrow `DoGet` replay—either standalone or co-hosted with transactional HTTP,
retained Query and Station observer/lifecycle services in external-worker server
deployments with embedded native `courier` disabled. Reserved control and recovery
operations remain independent of saturated data admission. See the
[private transactional gRPC and Flight contract](../../../contracts/STATION_GRPC_V1.md#private-transactional-grpc-and-flight-profile).
Public language SDKs and the public finite connector interfaces remain on the
native-turn Exchange profile until coordinated public consumer cutover.

## Capture and publication

HTTP and gRPC reuse the [Exchange contract](../../../contracts/STATION_EXCHANGE_V1.md)
and bounded immutable publication. Requests, captured bodies/messages, observations
and terminal manifests retain stable identity and coverage. Final publication
names bytes already durably staged; an unverified prefix is not a complete body
or result. Control records survive payload disposition as required for recovery.

Record credentials as typed references, not resolved values. Captures preserve
original permitted bytes and mark secret omissions. Decoding and re-encoding a
message is not byte-exact capture. Current read rights govern transcripts and
referenced payloads; knowing their identifiers never grants access.

## Supported transports

| Connector | Implemented profile | Important limits |
| --- | --- | --- |
| HTTP | Finite request/response construction, TLS, strict framing and durable capture | Explicit destination/redirect/retry policy and byte/time budgets; no unbounded live capture promise |
| gRPC | Unary, server-streaming, client-streaming and bidirectional shapes over one frozen finite outgoing batch | Batch and half-close fixed before dispatch; responses cannot authorize later sends; identity compression only |
| Outbound Flight | Recorded selected Flight operations and typed captured Arrow interpretation over the RPC connector | Separate from an inbound Flight SQL gateway; selected types/methods only |

The finite gRPC batch may receive responses concurrently with sending, but it is
not an interactive conversation API. Recovery does not resend a sent prefix or
silently reconnect. Reflection, arbitrary dynamic schemas, compressed messages,
automatic remote-stream resumption and generic inbound application gRPC hosting
are outside that profile.

Transport libraries own HTTP/TLS/HTTP2 framing. Connector policy owns effect
authority, capture, retries and reconciliation. A higher-level service integration
may add domain idempotency/status semantics, but cannot weaken that boundary.
Socket credit and successful writes are not durable remote acknowledgements.

## Unknown outcomes and closure

Declare reconciliation duration, attempt/concurrency and retained-work budgets
before dispatch. Recovery can use captured terminal evidence or an explicitly
authorized remote status/idempotency protocol. A status lookup or remote
cancellation is itself external work; it cannot be hidden in replay.

When evidence remains incomplete, preserve unknown rather than calling it a
safe failure. Once reconciliation closes, late outcomes cannot reopen or overwrite
the closed result. Independent investigation needs new authority. Payload cleanup
cannot recycle an attempt identity or make an old response newly eligible.

Unlimited history retention does not authorize unlimited live calls or retries.
Capacity refusal is explicit. Bound buffers, capture work and each streaming
direction separately while preserving control progress.

## Build an integration

Start with the [HTTP example](../../../examples/station-http/README.md) or
[gRPC example](../../../examples/station-grpc/README.md). Use their owning
[HTTP package](../../../packages/zig/transit-station-http/README.md),
[RPC package](../../../packages/zig/transit-station-grpc/README.md) and
[outbound Flight package](../../../packages/zig/transit-station-flight/README.md)
for configuration and peer compatibility. Wire formats and budgets stay in
[HTTP v1](../../../contracts/STATION_HTTP_V1.md) and
[gRPC v1](../../../contracts/STATION_GRPC_V1.md).

Board can show attempt, timing, coverage and terminal metadata. It does not decode
arbitrary application messages. Logs and traces are diagnostic observations,
not substitute outcome receipts. See [security](security.md) and
[observability](observability.md).


## Table transaction outboxes

Applications can commit an ordinary Table intent alongside Table state and a
Table checkpoint in one [Table transaction](sql/transactions.md). The
[checkpoint/outbox example](../../../examples/table-outbox/README.md) shows that
boundary. A committed intent is eligible for application-controlled delivery;
it does not execute a connector. Dispatch still requires the effect owner's
current policy and a recorded attempt. Replay and aborted private work cannot
authorize dispatch. A missing remote response remains unknown under the connector's
reconciliation policy; local commit never establishes remote success or safe retry.
Native Stream/Queue settlements and Station turn migration are not participants
in this Table profile.

# transit-station-grpc

`Service.Outcome.diagnostic(realm)` and `Service.Rejection.diagnostic()` project
the shared owned diagnostic. All 17 observed gRPC statuses retain their own code
and numeric status, separate from capture completion. Observed UNKNOWN differs
from an exchange closed without a remote outcome. Inspection advice never grants
retry or remote cancellation; missing original reply detail stays unrecorded.

The M16 Zig adapter composes [Exchange](../transit-exchange/README.md), Station
Publication and the finite [RPC transport](../transit-grpc/README.md). Its
[versioned contract](../../../contracts/STATION_GRPC_V1.md) describes the finite
batch authority profile. Pure checks, independent transport peers and the actual
worker recovery proofs pass, together with all ten public SDKs, Board and the
local/Compose/reference example. The adapter does not authorize an RPC.

`Request` fixes a method, shape, descriptor-set SHA-256 and ordered metadata.
`provenance` emits canonical bounded JSON with lowercase hex for literal bytes
and immutable binding/version references for credentials. `parse` owns the decoded
representation in an explicit arena; call `deinit`. It refuses noncanonical bytes.
`render` borrows source/resolver memory until the transport joins; credential
resolution is an executor capability and is absent from provenance and parsing.

`Batch` preserves original protobuf bytes and empty messages. It validates finite
message/byte budgets before encoding or returning borrowed message slices.
`RequestRecord.prepare` fills caller-owned metadata/batch buffers and constructs
GRQ1. `stage` uses Station's shared resumable `PublicationUpload`; schedule later
turns until it returns true before admitting the call. Source buffers remain the
caller's responsibility. Namespace reuse or changed identity fails explicitly.
`read` checks current resource availability for every bounded part. After both
records are read, `validateContent` checks their commitments, shape and descriptor
identity; it returns an owned request. A digest does not validate an application's
protobuf schema or grant method access.

`Policy.Prepared` freezes numeric routing, TLS authority/trust, descriptor,
request/batch commitments, credential references, finite limits and response
metadata allowlist. Canonical parsing rejects alternate encodings. Explicit
idempotent retry preserves all fields and a nonempty literal key; it returns a
policy reference, never an execution permit. Other followup kinds are refused.

`Capture.emit` translates borrowed transport events into indexed message headers,
4 KiB body parts, filtered metadata and half-close records. Supply a sink that
seals each segment before returning. A sink error leaves its accepted prefix and
permanently disables that active capture. `finish` appends timing, omissions and
terminal counts; Exchange completion and the kernel observation remain separate
worker duties. Response metadata retains wire base64, duplicate order and explicit
omission counts. Default filtering cannot be treated as application protobuf
redaction; secret-bearing message bodies are outside this profile.

`Replay.open/read` uses Exchange's current-availability reader on every chunk.
It validates the frozen policy and directional coverage with fixed per-call
memory: a 65,544-byte batch buffer, 8 KiB metadata copy, bounded field hashes and
131,072-byte temporary parse arena. No history-sized allocation, sockets,
reflection or credential resolver is accepted. Returned prefixes are provisional;
only the final part has `complete=true`. Required omissions or a failed read are
explicit gaps; terminal status alone cannot establish complete coverage.

Limits are per call: 64 messages/direction, 16 KiB/message, 64 KiB outgoing and
256 KiB incoming framed bytes. GRB1's storage envelope needs at most 65,544 bytes,
including its own magic/count; wire accounting still charges five bytes/message.
Metadata has an 8 KiB canonical representation and at most 64 fields. Configured
endpoint limits can be smaller. No total retained-record limit is implied.

`Service` owns authenticated call/retry/disposal records and exact method, shape,
descriptor and metadata scope. Shared Exchange helpers enforce fixed reply routes,
current caller policy, duplicate identity and settlement before result publication.
Native GR* codecs preserve RPC status separately from unknown/not-dispatched
outcomes; they do not infer success from an absent status.

Run `just check::native` for the package and independent Python contract fixture.
The fixture covers original Unicode/binary protobuf, duplicate/binary metadata,
secret references, empty messages and full-width namespace/revision identities.
Transport qualification and dependency provenance live in the transport package;
no fixture is evidence of a completed durable effect or deployment.

`just test::grpc-worker` runs the actual [worker](../../../apps/transit-station-grpc-worker/README.md)
over the native disk owner. [Proof details](../../../docs/history/qualification/runtime.md#m16-finite-connector-qualification)
record executed recovery schedules and remaining qualification.

## Read-only metadata

`Inspection.read` projects selected policy and terminal metadata from a currently
authorized `Exchange.Client.Reader`. It verifies the member commitment chain and
selected record bytes under one resource revision, scanning at most 256 members.
It loads no request metadata, batch, response metadata or protobuf body. Policy
output omits routing and credential references. Directional counts distinguish
indexed partial messages from a complete captured terminal result; status zero
remains present. This is bounded inspection, not full replay or remote computation
verification. Board's `grpc-test` / `grpc-browser` tasks exercise actual captures
and current authorization through this surface.

## Offline generated helpers

Build `zig build grpc-bindings`, then generate Zig request constructors from the
local descriptor output of pinned `protoc --include_imports --descriptor_set_out`:

```sh
zig-out/bin/transit-grpc-bindings tests/fixtures/grpc/peer.pb | zig fmt --stdin > /tmp/rpc-methods.zig
```

Each generated function is named by the exact method path, fixes its shape and
descriptor digest, and accepts ordered metadata references. For example,
`methods.@"/test.Peer/Bidi"(metadata)` returns a `Request` for ordinary
`RequestRecord.prepare`. These helpers generate no sockets, secret resolvers,
reflection or protobuf message codecs. Application message codecs remain separate.
The generator validates every method before emitting source and bounds descriptor
parsing as documented by the transport package. Foreign SDKs resolve the same
generated local descriptors through their typed method helper and shared Zig
codec. `just test::grpc-codegen` regenerates, compiles and uses all four shapes,
including malformed-descriptor rejection without partial output.

Incomplete terminal capture includes the original Exchange failure witness:
reason/cause, capture operation and input, original phase and sealed prefix.
It requires current read authority and does not disclose routing, bodies or
credentials. This evidence is separate from native effect settlement. A worker
replays an admitted failure input after replacement; a cause lost before admission
is explicitly unrecorded. The worker JSON returns separate nullable capture and
effect diagnostics without claiming remote rollback or authorizing a fresh send.

Admission rejection diagnostics retain the original delivered input commitment,
failing field and check, expected/supplied values, and original validation cause.
Strings are bounded with explicit truncation; credential values and foreign-caller
state remain withheld. See the [shared admission layout](../../../contracts/CONNECTOR_ADMISSION_V1.md)
and [connector semantics](../../../docs/handbook/reference/connectors.md).

`Policy.followupDiagnostic` and `Prepared.validateRequestDiagnostic` separate
method, stream shape, descriptor commitment, credential reference and provenance
checks. Frozen policy differences identify the first changed nested field,
including batch digest and endpoint limits. Request parsing carries optional
original metadata/credential validation evidence through admission; credential
contents are withheld. The canonical comparison still decides acceptance and a
policy correction never rewrites a delivered rejection.

Preparation diagnostics also retain individual frozen-policy checks: version,
endpoint/trust requirements, limits, credential index/member, response metadata
allowlist and retry policy. `Batch.decodeDiagnostic` distinguishes the envelope,
message count, indexed length-prefix/body truncation, trailing bytes and framed
transport budgets. Request provenance identifies version, descriptor hex and
indexed literal-hex failures; malformed JSON retains its decoding cause without
claiming an unavailable member coordinate. These witnesses use the same validation
path as ordinary parsing and preparation. Allocation and infrastructure failures
do not become deterministic request rejection. An accepted request can retain the
original preparation witness through the shared Exchange closure contract.

## Private transactional gRPC module

The package also exports the private `transit_station_grpc_transactional` module
over `transit-grpc` (`executeWithGate`), `transit_exchange_storage` and
`station_transaction_internal` for the
[private transactional gRPC profile](../../../contracts/STATION_GRPC_V1.md#private-transactional-grpc-and-flight-profile):

- `Capture` stages canonical `Request.provenance`, `GRB1` batch parts (including
  0-byte empty protobuf messages) and canonical `Policy.Prepared` JSON into
  declared KV/Stream storage, acquires `.caller` and explicit `.retry` followup
  `.descendant` holds (`Holds` `.followup` `Lineage`), seals request and
  streaming response transcripts (`GRH1`, `GRM1`, body parts, `GRS1`, `GRT1`,
  `GRO1`, `GRC1`), and releases `.descendant` holds once followup children settle.
- `Intent` commits `Intent.Record` and `Wait.Record` atomically inside the
  caller's `DirectTransaction` and validates versioned secret bindings without
  storing secret values or local secret paths in transcripts or diagnostics.
- `Executor` recovers active captures via paged 28-byte `"GRAC"` `KV.scan`
  discovery (`limit: 8`) across worker principal/generation rotation
  and server `SIGKILL` replacement with native `courier` disabled, bounds
  concurrent active slots to `max_active_slots` (`1..16`, default `4`), parks in
  bounded `waitForWork` (`DirectQueueClient` `.wait`, `1..1000 ms`,
  `idle_max_interval_ms`) when quiescent (`active_slots == 0`), retries optimistic
  MVCC chunk/completion conflicts across independent exchange slots, coordinates
  committed-Queue `admit_effect` before `ACK` and separate `QueueRead.Release`,
  executes single-attempt HTTP/2 RPCs across all four shapes (and outbound Arrow
  Flight) with `WriteGate` revalidation, settles `observed` (including non-OK gRPC
  statuses), `closed_unknown` (never reconnecting or resending), `not_dispatched`
  and `cancelled`, and atomically commits `Model.completed = true` with the
  correlated `STE1` `.reply`. Original requests remove their `"GRAC"` entry in
  that transaction. Followups retain it through descendant hold release.
  A linked directory from a different worker build rejects startup. Resolve
  pending work with its matching build.
- `Replay` streams and validates sealed captures from pinned Stream/KV snapshots
  with zero network or secret access. Public `transit_station_grpc` and the
  language SDKs remain unchanged until coordinated consumer cutover.

# Station HTTP capture v1

The HTTP connector provides finite request admission, capture, replay and explicit
followups through Zig and all ten public SDKs. Followup admission validates the
frozen policy and atomically records child routing; policy refusal returns a
correlated outcome. This protocol-specific layer uses the
[exchange contract](STATION_EXCHANGE_V1.md); it adds no kernel authority.

## Requests and scope

The public Zig `Request` owns the request JSON shape. Method is one of GET, HEAD,
POST, PUT, PATCH, DELETE or OPTIONS. Target is an ordered list of pieces, beginning
with a slash literal. Pieces are `literal:string`, `variable:{name,value}` or
`secret:{binding,version}`. Secrets are forbidden in targets. Ordinary target
variables use UTF-8 byte percent-encoding; literals preserve their escaped bytes.
The fully rendered target cannot begin `//`, contain whitespace, a fragment or a
backslash. Header values preserve literal/ordinary bytes after control validation.
Bindings have nonempty ASCII alphanumeric/dot/underscore/hyphen names, at most
128 bytes; secret versions are nonzero. No interpolation invokes a network lookup.

Headers are ordered `{name,value:[pieces]}` entries; duplicate application fields
retain order. Host, Content-Length, Transfer-Encoding, Connection, Proxy-Authorization,
Proxy-Connection, Upgrade, Expect, Accept-Encoding, Trailer and TE are transport-owned.
Bodies are uninterpreted bytes with an exact declared length. Each request head is
at most 8,192 bytes, has at most 64 application headers and 128 pieces per field.
Capture renders `{{secrets.name@version}}`; only the authorized executor resolves
that binding into a private, subsequently cleared wire buffer. Literal credentials
are not a supported substitute for typed secret references.

The finite worker freezes endpoint revision, scheme, authority, pinned IPv4 address,
port, timeout/byte bounds, ordered response-header allowlist and an explicit CA
bundle digest before dispatch. HTTPS requires that bundle (at most 1 MiB); it is a
trusted immutable deployment input, as are versioned credential files. It must not
change during an activation. TLS authenticates the named authority, not the numeric
address. No ambient proxy, DNS choice, redirect or transparent retry changes scope.
The worker clamps its live timeout to the remaining original reconciliation budget.
An already-authorized send may still be in flight after policy changes or closure.

`Transport.execute` accepts a nullable trusted `WriteGate`. When supplied, its
callback runs once after connection/TLS authentication and immediately before
the first possible HTTP request write. Failure sends zero HTTP request bytes;
TLS establishment itself may already have exchanged handshake bytes. The same
transport timeout includes the callback, and all callback work is joined before
return. Executors use this boundary to repeat current authority, protected-input
and deadline checks. The callback does not create native dispatch authority or
authorize a retry; failures after it succeeds can still have unknown outcomes.

## Finite public admission and outcomes

`RequestRecord.prepare` validates the request and computes two Publication specs.
The caller publishes metadata as record 1 and the body as record 2 in its own
namespace in the application publication domain (1), both in format 1, before
sending a Station `call` carrying `HTQ1`.
Empty bodies still have a published empty record. Metadata is at most 8,192 bytes;
the finite request body is at most 65,536 bytes. The reference is a commitment,
not permission to read either resource. Each chunk read rechecks current grants,
publication availability and the exact immutable spec before advancing its digest.
PID-scoped readers additionally require a recorded association to foreign request
or capture resources. These associations are optional dependencies; they grant
no access and do not make the connector's execution lifetime depend on the caller.

`RequestRecord.stage` is the optional shared uploader. Its namespace marker is
`00 48` followed by the namespace as eight big-endian bytes; its value is the
48-byte [SPU1 marker](STATION_PUBLICATION_V1.md#definition-compatibility), binding
the application domain, namespace and SHA-256 of the exact HTQ1 reference.
The first step atomically reserves a new Publication
namespace and freezes that marker. Preexisting generic namespaces reject. Each
subsequent call validates the complete source commitments and advances at most
one begin, 256-byte append or publish step. Changed identity and retired records
reject; the marker is never recycled. A false result requires another turn with
the same recoverable source bytes. A true result means both records were already
published before this turn and may be used by a call. The helper performs no
dispatch or scheduling. Applications own source recovery until publication;
an in-memory upload object is not durable state.

The finite service selects one exchange per worker activation, with one root call
and explicit linked followups on its provisioned worker PID. Its configured
policy fixes one authenticated caller PID, caller-written request resource,
endpoint revision, latest reconciliation deadline, maximum attempts, exact HTTP
method and rendered target, and a case-insensitive header-name allowlist. Admission
checks the authenticated process origin; external inputs cannot impersonate calls.
The worker copies and validates request data before freezing its effect and
rechecks current method/target/header scope before dispatch. Endpoint and credential
scope remain separate checks. There is no wildcard path matching or implicit
metadata/admin endpoint exception.

Strict binary layouts use little-endian fields without padding:

| Magic | Fields following the magic | Total bytes |
| --- | --- | --- |
| HTQ1 | resource:u64, namespace:u64, metadata_bytes:u32, metadata_digest:32 bytes, body_bytes:u32, body_digest:32 bytes, endpoint_revision:u64, reconcile_before_ms:u64, max_attempts:u32 | 112 |
| HTA1 | caller:u64, input:u64, correlation:u64, phase:u8, request:112 bytes | 141 |
| HTR1 | phase:u8, resource:u64, exchange:u64, effect:u64, attempt:u64, status:u16, chain:32 bytes | 71 |
| HTF1 | [original admission rejection](CONNECTOR_ADMISSION_V1.md) | 232 |
| HTD1 | resource:u64, exchange:u64 | 20 |
| HTK1 | resource:u64, exchange:u64 | 20 |
| HTU1 | resource:u64, parent:u64, reason:u8, request:112 bytes | 133 |

`HTA1` is private service state at exchange key `r/0`; phases are admitted=1 and
published=2. Admission creates the exchange and route in three mutations, leaving
one for framework initialization. Exact repeated calls retain the original input
and route; conflicting calls reply busy. Rejections are denied=1,
invalid_request=2 and busy=3. They create no exchange or external effect. The
rejection retains its delivered input commitment, failed check, bounded original
cause and permitted expected/supplied values. It does not settle earlier work.

`HTR1` is a Station reply to the recorded caller/correlation. Phases are observed=1,
closed_unknown=2 and not_dispatched=3. Only observed carries HTTP status and an
EXR1-equivalent complete capture reference. Unknown has the original effect/attempt
but no complete reference; not_dispatched has no attempt. Neither invents a remote
failure or cancellation. The service atomically publishes its reply and marks
the route published only after terminal kernel settlement, or after preparation
was explicitly abandoned before intent. It does not release the caller replay hold.

`HTD1` is a separately correlated Station call explicitly disposing the original
caller's durable replay hold. The configured service and immutable route must
both name its authenticated process origin and the exact resource/exchange.
Current admission policy still applies. An unpublished outcome returns busy;
malformed requests return invalid_request and wrong identities/policy return
denied. A published no-intent abandonment has no hold to release. Otherwise
terminal settlement is required. Hold release and `HTK1` acknowledgement commit
atomically; full output/mutation budgets roll both back. Duplicate disposal
returns the same identity, including after explicit retirement and member cleanup.
The permanent route remains tied to the original PID; a replacement PID cannot
dispose its hold by reusing a name or reference. The caller authenticates the
acknowledgement's source/correlation before accepting it.

Disposal does not invoke HTTP, cancel external work, retire capture or expire
history. Current grants still govern reads until separately authorized retirement;
other consumer dependencies still prevent cleanup. Local SDK reader close has
no durable disposal effect. The finite worker's `poll` mode drains its bounded
control mailbox without preparing or dispatching an external request.

Capture uses an independent resource with no owner or deadline. Its writer and
effect owner are the connector PID, distinct from the caller. Fresh ownership of
that PID can reconcile after caller termination; replies still target the old PID
and never a replacement found through a name. This does not make a terminated
connector PID restartable. Request publication must remain readable until copied;
the frozen capture thereafter owns its own bytes. If validation or copying fails,
the admitted route remains durable. A fresh authorized activation may resume, or
the controller may explicitly abandon it in `release` mode and publish
not_dispatched. There is no automatic deletion or implicit expiry on failure.

All ten public SDKs expose durable disposal and typed acknowledgements through
the shared `http_release` capability. Their local readers remain independent
of that explicit durable operation. Public followup submission uses the
extension below; multi-exchange queue scheduling remains outside this finite
profile. Explicit controller followups retain the same policies. Lifecycle and
recovery evidence remains scoped to the exercised schedules in the proof ledger.

## Explicit followup policies

HTU1 is a Station call with capture_resource:u64, parent_exchange:u64,
reason:u8 and the complete 112-byte HTQ1 request reference after its four-byte
magic (133 bytes total). Reason values match the exchange lineage contract.
The service must authenticate the original caller and current admission policy,
require the parent's published terminal outcome, preserve its original deadline
and total attempt budget, and validate the new published bytes under the frozen
parent policy before allocating a child. A finite worker configuration selects
the child ID, parent and reason; this is not an arbitrary multi-call queue.

Allocation stores the child's HTA1 reply route in immutable EXL2
context, sharing the existing four mutations. Its input remains the original
root input and its correlation belongs to this new followup call. Settlement
publishes HTR1 and writes the mutable published route at r/0. Duplicate admission
must match caller, request, correlation, parent and reason; conflicts return busy.
The callback validating bytes is trusted connector computation, not a proof
conferred by the context or kernel. A new effect still needs its own current
dispatch authorization. Policy rejection or exhausted root budget returns HTF1
without allocating a child; failed authorized reads roll back the decision and
leave the input pending. A terminal parent must still be available. A finite
activation configured for a followup rejects root HTQ1 calls.

`Policy.Prepared` owns the frozen metadata shape. It contains the typed request,
endpoint/capture/trust scope and optional versioned retry, redirect, reconciliation
and cancellation policies. The trusted worker checks current grants and requires
the parent's terminal kernel disposition before making another effect. Policy
references record decisions; they confer no dispatch authority.

Retry requires a closed unknown parent, identical request metadata/body and one
literal nonempty idempotency key under the declared endpoint contract. Redirect
requires an observed complete redirect and one captured Location. The finite
profile supports only an exact origin-form target at the same authority, preserving
credentials/method/body; methods besides GET/HEAD require 307/308. Missing, omitted,
duplicate, cross-authority or changed destinations reject before a new effect.

Status/cancellation actions freeze the exact literal target and method at root
preparation. A status query uses GET/HEAD; cancellation uses POST/DELETE. Both have
empty bodies and preserve credential/header scope. They require a closed unknown
parent; each is an independently authorized and captured effect. They neither
rewrite the original unknown outcome nor prove remote cancellation succeeded.
Every followup shares the original lineage, total attempt budget and deadline.

## Captured records

All records are immutable exchange members in protocol format 1. Kinds are:

| Kind | Value | Meaning |
| --- | --- | --- |
| request_template | 1 | Versioned finite-worker metadata, immutable ordinary bindings and secret references |
| request_head | 2 | Rendered HTTP/1.1 head with credential references |
| request_body | 3 | Ordered raw request body segments; empty body has one empty record |
| response_head | 4 | Up to four informational heads, then one final head |
| response_body | 5 | Ordered body bytes after HTTP transfer framing; empty is explicit |
| response_trailers | 6 | Optional ordered trailer lines |
| timing | 7 | One `HTT1` timing record |
| omission | 8 | One `HTO1` omission record |
| completion | 9 | One final `HTC1` protocol coverage record |

A record may cross publication chunks; heads/trailers may span capture segments.
No chunk boundary invents an HTTP message boundary. The transport captures at most
4,096 bytes per callback and waits for durable sealing before reusing that buffer.
HTTP transfer coding is removed from body bytes; this is application-boundary
capture, not TCP/TLS packet or chunk-extension capture. Compression other than
identity, protocol switching, ambiguous framing and unframed TLS bodies reject.

Chunk framing follows [HTTP/1.1 chunk syntax](https://www.rfc-editor.org/rfc/rfc9112.html#section-7.1):
hexadecimal sizes, CRLF delimiters and syntactically valid token/quoted extensions.
Extensions are ignored. Each size/extension line is bounded to 8,192 bytes before
CRLF; trailers share an 8,192-byte buffer including delimiters. Invalid syntax,
uint64 size overflow, truncated framing, chunk-line and trailer capacity failures
have separate causes. A chunk exceeding the remaining response-body allowance
rejects before its body is read. Failed framing never emits a completion record.

Header names and approved lines retain their bytes/order. Non-allowlisted values
become `{{omitted}}`; Set-Cookie, Authorization, Proxy-Authorization,
WWW-Authenticate and Proxy-Authenticate are always omitted. Omission counts include
informational heads, the final head and trailers. Redaction cannot promise exact
secret-bearing wire bytes. The request template and ordinary application body
remain subject to the resource's transcript permissions.

Binary records use the shared strict little-endian codec without native padding:

| Magic | Fields following the four-byte magic | Total bytes |
| --- | --- | --- |
| HTT1 | started_ms:u64, elapsed_ns:u64 | 20 |
| HTO1 | response_headers:u32, request_secrets:u32 | 12 |
| HTC1 | status:u16, request_bytes:u64, response_bytes:u64, heads:u8, framing:u8 | 24 |

Timing uses wall-clock start and monotonic elapsed duration through response
capture, excluding the final three metadata seals. It carries no URL or payload.
Framing values are none=1, length=2, chunked=3, close=4. The status is 200–599;
heads is 1–5. `none` has zero response bytes. HTTP status is not business success.
The exchange terminal code must match HTC1. Unknown capture has no complete replay
claim, even if a status line, body prefix or some terminal metadata was sealed.

## Replay and fixtures

`Replay` composes current-policy exchange reads with a bounded HTTP validator.
It checks required kinds/order, complete heads, request/body counts, final status,
timing/omission/completion records and shared digest/coverage. Only its final
`complete` part establishes replay completion. `require_unredacted` rejects captures
with omitted response fields or request secret references as `HttpReplayGap`.
Missing records and older captures lacking terminal records also return
gaps. A failed reader must be reopened under current permissions. This API accepts
no network, DNS or credential resolver and cannot refetch missing data.

The [HTTP fixtures](../packages/zig/transit-station-http/src/fixtures.json) fix
Unicode escaping, duplicate header order, credential-reference rendering and
terminal encodings. The [exchange fixtures](../packages/zig/transit-exchange/src/fixtures.json)
fix full-width application identities, empty/binary publication bytes and ordered
coverage chains. Expected bytes were independently constructed with Python's
`struct` and `hashlib`; Zig tests consume those bytes, recompute commitments and
reject malformed versions/lengths. All ten public SDKs consume these shared
fixtures and Zig behavior; native adapters own language types and scheduling.
The [admission fixtures](../packages/zig/transit-station-http/src/admission-fixtures.json)
independently fix caller metadata, binary body commitments, full-width namespaces,
routes, outcomes and rejection encodings.
The independently constructed [release fixtures](../packages/zig/transit-station-http/src/release-fixtures.json)
fix full-width disposal and acknowledgement identity, independently of local
reader handles.
The independent [followup fixture](../packages/zig/transit-station-http/src/followup-fixtures.json)
fixes HTU1 with full-width parent/namespace identifiers and the exact embedded
request commitment.

Preparation validation after route acceptance retains its original field/check/
cause evidence under the [Exchange preparation contract](STATION_EXCHANGE_V1.md#accepted-preparation-failures).
The service publishes the accepted route as `not_dispatched` before any intent;
it cannot recast that work as an input rejection. The private failure input and
retained witness survive receipt loss and replacement. Current-authorized SDK
capture-failure reads expose that evidence after retirement as well.

## Private transactional HTTP profile

The private `transit_station_http_transactional` module composes `transit-http`,
[transactional Exchange capture storage](STATION_EXCHANGE_V1.md#transactional-capture-publication-recovery-and-retirement)
and the internal transactional Station runner without native `Turn` mutations,
`Publication` records or embedded native `courier` polling:

1. **Request staging, sealing and caller hold:** before committing its caller
   turn, `Capture.prepareRequest` stages the canonical `Intent.Prepared`
   template (`request_template`), rendered credential-redacted HTTP/1.1 head
   (`request_head`) and ordered body chunks (`request_body`, including an
   explicit empty chunk for zero-length bodies) into the declared binary KV and
   capture Stream, acquires a `.caller` hold (`StreamRead` pin) and seals the
   request direction with `HTW1`.
2. **Atomic caller intent commitment:** inside the caller's `DirectTransaction`,
   `Intent.emitInTurn` validates the sealed request witness, endpoint revision,
   credential-reference policy, scope and correlation, registers a correlated
   `Wait.Record` for the connector actor, and appends canonical JSON
   `Intent.Record` (`definition = "transit.station.http.intent.v1"`) to the
   connector's outbox Queue atomically with the caller's KV/Table state
   mutations, journal and inbox `ACK`. Aborting the caller transaction leaves
   zero outbox intent and zero dispatch eligibility.
3. **Recovery, committed-Queue admission and single-attempt transport:**
   `Executor` stores one `ActiveNode` per claimed capture in the metadata KV.
   The 28-byte key concatenates `HTAC`, the first eight bytes of
   `Records.hash("transit.station.http.active.prefix.v1", outbox)`
   and two big-endian `u64` values, the capture principal and operation.
   Before readiness or token recovery, a value at the former outbox head key
   rejects activation with `IncompatibleDefinition`. Preserve that installation
   and resolve its work with the matching build. There is no conversion.
   Replacement workers scan the outbox prefix in pages of at most eight entries
   before taking new work. They resume saved captures across principal and
   generation changes and respect unexpired leases. The executor has 1–16
   active slots (default 4). It parks in `QueueWait` for up to 1,000 ms only
   after recovery discovery, with no occupied slot or pending claim.
   `Lifecycle` persists `.pending` (`Admission.Saved`) before calling
   committed-Queue `admit_effect`, recovers lost replies or principal rotations
   through `effect_admission`, settles the scheduling Queue `ACK` only after
   `Model.admitted` commits, and releases the scheduling `QueueRead` pin
   independently. Pre-intent policy, scope, trust or credential validation
   failures record a redacted `Intent.FailureRecord` at `.failure` and close
   `not_dispatched` with no native effect. Unattempted intents whose reconciliation
   deadline or caller lifecycle closes before dispatch settle `cancelled`.
4. **Authorized dispatch, response capture and unknown closure:** only a newly
   authorized native `dispatch_effect` receipt permits one `transit_http`
   exchange; `Transport.WriteGate` rechecks current process ownership, effect
   phase and reconciliation deadline after TCP/TLS establishment and resolves
   versioned secret bindings into a private buffer cleared on return. Response
   callbacks append `response_head`, `response_body`, optional `response_trailers`,
   `HTT1`, `HTO1` and `HTC1`, then seal the response direction with `HTW1` and
   submit native `observe` (`ObservedWitness` `HTOB`). Transport, framing or
   worker interruption after authorization drains any unfinished chunk token,
   closes capture and settles native `close_effect` (`closed_unknown`) without
   resending.
5. **Atomic correlated completion, replay and retirement:** `Lifecycle` leaves
   `Model.completed = false` on `.outcome` (`complete = false`) until
   `Executor.commitCorrelatedCompletion` atomically commits `Model.completed = true`,
   removes the capture's `HTAC` entry and appends the execution-fenced `STE1`
   `.reply` (`Intent.Completion`, `definition = "transit.station.http.outcome.v1"`)
   to the caller's inbox Queue in one `DirectTransaction` (`PendingCompletionTx`
   recovery). `Replay.readExchange` validates sealed request and response
   transcripts from pinned Stream/KV snapshots with zero network or secret
   access (`require_unredacted` rejects omitted headers or secret references
   with `HttpReplayGap`). Explicit `.caller` hold release requires
   `Model.completed`; `Retirement` drains per-principal `Descriptor.read` pins in
   bounded batches once all holds release.

All public language SDKs and finite `prepare`/`accept`/`execute`/`release`/`poll`
worker modes remain on the native-turn profile above until coordinated public
consumer cutover.

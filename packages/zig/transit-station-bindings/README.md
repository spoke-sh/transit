# transit-station-bindings

The shared native SDK bridge composes [Station](../transit-station/README.md),
the [client ABI](../transit-client/docs/bindings.md),
[catalog callers](../transit-catalog/README.md), and
[HTTP](../transit-station-http/README.md) and [RPC](../transit-station-grpc/README.md). It owns detached handler
operations, native handle/buffer lifetime, generated C declarations and the schemas
used by every language adapter and the [native port](../../../apps/transit-station-host/README.md).

This package composes shared Zig implementations without reversing Station's
dependency direction. It exports `station_abi`, `libtransit_station`, generated
C declarations and native-port schemas. The scoped behavior interface uses the
same signed database runner as native Zig hosts. Finite HTTP and RPC codecs
produce and validate bounded values.
All [public language SDKs](../../../docs/handbook/reference/callers.md) use this boundary.

See the [binding guide](docs/bindings.md) for ownership, scoped turns, explicit
dispatch, exact pending retry and query buffers. Native foreign pointers never
grant durable authority; host runtimes still own scheduling and joined destruction.

A declared Queue-backed behavior uses `station_behavior_call` on a catalog
handle. The native port accepts the same action under `behavior` on a
catalog-configured connection. Station compiles the inbox selector from the declared Queue and actor PID.
Bind the immutable actor declaration and current
execution generation, then explicitly bootstrap its control record. Opening a
turn returns a result or one scoped input. KV, Table, message, timer and journal
actions use that scope. Finishing asks the shared transaction owner to decide
the original work. The host can fail the scope to apply its chosen failure
policy. Closing the handle with a live scope releases its local reader and
buffers. A replacement binds its current activation and advances the saved
transaction. [Station behavior contract](../../../contracts/STATION_V1.md#declared-transactional-behavior)

`station_logical_codec` exposes Fuze's local logical descriptors, exact values,
casts, structural operations and logical Arrow export with independently owned
buffers. Its [type contract](../../../contracts/FUZE_TYPES_V1.md) defines the
separate logical document identifiers and bounds. These operations do not admit
new native query types, stored Table schemas or file access.

Run `zig build test` here for standalone checks. From the root, use `just check all`
and `just bindings::native` for generated-contract drift and real C/C++/Python
ownership/recovery proofs. `just bindings::generate` regenerates declarations
from the public Zig exports; generated resources remain separate from idiomatic
host APIs.

The bridge exports `station_document_codec` and the matching local port action.
The codec prepares a causal edit, an ordered replacement or a merge of retained
Document revisions. Decoding checks the payload against the proposal’s exact
definition, document, lineage and operation count within the caller’s byte
budget. Full-width integers use decimal strings and binary values use base64.
Native and port tests compare causal and ordered edits with independently
constructed wire bytes. Declaration, mutation and retained revision reads use
the signed catalog handle.
A callback can also stage Document work inside its actor transaction.
[Document callers](../../../contracts/DOCUMENT_V1.md)

The bridge exports `station_unified_query_codec` and `unified_query_codec` for typed v1
KV/Table/Document bundles and owned nested Arrow values. See the
[unified query guide](docs/unified-query.md) for representation, bounds and
ownership. Independent bundle and PyArrow fixtures pass through both native
transports; this alone does not qualify a language SDK or signed query lifecycle.
The query caller handle and `query_client` port profile now share signed
preparation, admission observation and current-policy verified pages. The [proof ledger](../../../docs/history/qualification/README.md) records executed source and
installed-language recovery schedules.

The [catalog caller](docs/catalog.md) exposes general typed schemas, Table DDL/DML,
conditional policy controls and separate operation/input outcomes.
Its C ABI and native port use `transit-catalog`'s shared neutral values and signed
client. Catalog identities retain their full width; preparation, admission and
application remain distinct. Generated resources do not imply idiomatic SDK
administrative methods.

A signed catalog handle exposes `station_replay_call` and the matching
`replay` port action for completed HTTP and gRPC captures. Open with the exact
capture declaration, terminal chain and redaction policy. Use the returned
scope for each successive member and for close. The handle owns one validator
and cursor. Only the `complete` result supplies verified protocol completion.
A replacement handle opens the reference at its beginning. Replay uses the
reader’s credential and works after removing the network peer and its secret.

The signed `station_capture_call` and the port's `capture` request prepare an
original Exchange through the same HTTP or gRPC request publisher as installed
workers. Supply the exact declaration, route, canonical request metadata, trust digest, body or
message batch, and an ordinal. The native request codecs supply the metadata bytes. Repeat an uncertain ordinal with the same
proposal. A successful member receipt identifies the declaration, ordinal and
whether the request is complete. Trust digests refer to the installed
deployment. The worker verifies its own anchors before sending.

After preparing the last member, submit `freeze_request` inside the actor’s
behavior callback. This commits the request in the same transaction as its
input and outbox entry. When a terminal notification arrives, `complete_caller`
in the receiving callback checks the original effect and closes the caller
hold with its decision. `abandon` and `retire` use the capture declaration and
enforce its durable phase and holds.

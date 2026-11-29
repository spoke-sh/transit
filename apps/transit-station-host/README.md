# transit-station-host

The native port runs the shared client and Station ABI in a local child process.
Application handlers run in their language runtime. Start the executable with
the path to a JSON configuration and communicate over stdin and stdout.
[Configuration and request schemas](../../packages/zig/transit-station-bindings/abi-v1.json)

## Opening a port

Use `{"local_codec":true}` for pure logical, Document, HTTP, RPC or Arrow
conversions. A raw client takes a `url`. A declared actor uses a `catalog_client`
configuration with the current definition, signed catalog connection and explicit
`seed_file`. The seed file contains 64 hexadecimal characters. Provision the
principal and grants separately. [Catalog caller](../../packages/zig/transit-station-bindings/docs/catalog.md)

Send one JSON request per line. For the first request, read the full `definition`
from the installed ABI resource and send `{"hello":{"definition":"…"}}`, replacing
the ellipsis with that string. Verify that the returned `definition` matches
and `host_version`, `station_version` and `transit_version` are all 1. A missing
or foreign definition leaves work unadmitted. A successful reply has status 0
and an owned JSON value. Read nonzero statuses from the ABI resource.
Diagnostics go to stderr. Drain it independently of stdout and bound pending
work and message sizes.

## Station behavior profile

A catalog-configured port handles `behavior` actions. Bind the declaration
and activation, bootstrap, and open a turn. Apply private operations using the
returned scope and explicitly finish or fail the callback. Retain the original
identities across host replacement. [Scoped behavior operations](../../packages/zig/transit-station-bindings/docs/bindings.md#behavior-turns)

The same catalog connection accepts `capture` actions for original Exchange
preparation and `replay` actions for retained reads. The behavior callback
freezes the prepared request and consumes its terminal notification.
[Capture actions and receipts](../../packages/zig/transit-station-bindings/README.md)

## Joined shutdown

The independent `query_client` profile supplies `connection` (realm, principal,
source/resource and requester/requests identities) and `timeout_ms`. It requires
an explicit endpoint and seed but no activation. It cannot be combined with a
server or local-codec profile. `unified_query` delegates signed preparation,
admission observation and verified result pages to the shared query ABI; see
the [query guide](../../packages/zig/transit-station-bindings/docs/unified-query.md).
Prepared requests and result continuations are opaque strings. Retain the exact
prepared string before dispatch; replacing a child process cannot resolve an
uncertain submission or renew a revoked grant.

The independent `catalog_client` profile exposes `catalog` actions through the
[catalog caller ABI](../../packages/zig/transit-station-bindings/docs/catalog.md).
It uses an explicit scope, owner and principal; catalog IDs use decimal strings.
Local compilation and signed preparation remain distinct from submission and
durable publication. This profile cannot combine with query, server
or local-codec profiles. Catalog JSON shapes are validated before dispatch.

`shutdown` explicitly destroys all Station, query, catalog and raw-client handles,
then responds with `{"closed":true}` and exits without waiting for stdin EOF.
This works in authority and local-codec modes. Await the acknowledgement and
successful child exit when joining cleanup; loss of either is a cleanup failure.
Shutdown neither commits private handler work nor cancels previously accepted
mutations. Retain pending material and known receipts independently.

A `query_client` can instead configure `relational` catalog routes and explicit
interactive budgets, without a legacy query `connection`. Its `unified_query`
requests wrap the shared `relational` action. See [relational callers](../../packages/zig/transit-query/docs/relational-callers.md)
for page retries, current source checks and handle expiry on host loss.

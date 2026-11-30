# Finite HTTP caller

This Zig example sends a binary POST through a declared Station connector and
recovers its response after the peer stops. The requester and connector use
separate native identities, inbox Queues and control records. The original
input binds the proposal and route. The connector publishes that request,
and the requester accepts a reply from the recorded connector PID with the
original correlation. An independent reader checks the complete response digest.
[Exchange callers](../exchange/README.md) · [HTTP worker](../../apps/transit-station-http-worker/README.md#transactional-http-worker)

`example-station-http CONFIG` executes one signed action. An installer can run
`--install PLAN` against an existing catalog using fixed object and operation
identities, two process bindings, scoped owner roles, an HTTP route and a finite
request. It returns the data objects for grants and the two actor declarations.
Each actor initializes its own declaration. After request publication, the
connector can run `--select-outbox CONFIG` to recover the selected native effect
and its worker configuration. The worker resolves the original effect, and
`--finish-outbox CONFIG` advances its scheduling position after terminal evidence.
The installed webhook scenario exercises observed and lost responses on an
existing SQL installation.
[Operator inputs](../exchange/HttpInstallation.zig) · [Webhook scenario](../../tests/performance/load/scenarios.md)

The local example runs with `just examples::http`. The bootstrap, Compose and
Substrate profiles use `http-bootstrap`, `http-compose` and `http-reference`
in the same task group. The disposable test operator supplies its own fixture
identities. The TLS credential belongs to the connector. Deleting its file and
stopping the peer still permits a signed read of the retained transcript.
[Placement and isolation](docs/placement.md)

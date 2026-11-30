# transit-query-host

Native growing Station query worker, separate from Board and Transit authority.
Build with `zig build transit-query-host`, then run
`zig-out/bin/transit-query-host CONFIG.json`. It uses only public client APIs.
The [public query contract](../../contracts/UNIFIED_QUERY_V1.md) owns limits and
permission boundaries; [transit-query](../../packages/zig/transit-query/README.md)
owns the reusable behaviors.

Configuration requires `url`, `realm`, non-root `principal`, `seed_file` (32-byte
hex Ed25519 seed), and a `role`. Defaults: `interval_ms: 10`,
`request_timeout_ms: 5000` (both 1–60000). Worker roles also require `pid`,
`generation`, `activation_directory`, and a required `association` (default
`state`) to their writer resource.

`idle_max_interval_ms` defaults to 0 (fixed polling) and accepts 0–60000.
When greater than `interval_ms`, each idle step doubles the next delay up to
that ceiling; observed activity resets it to `interval_ms`. The courier uses
the same rule. Workers retry errors at the base interval. The courier doubles
its delay after transient read/delivery failure up to the greater of one second
and the configured base, resetting after successful work. It retains the exact
pending delivery through every retry. The local server sets a 10 ms base and one-second ceiling. This
reduces idle traffic but can add up to one polling interval before newly queued
durable work is noticed; interactive reads do not wait for these workers.

| Role | Configuration | Provisioning |
| --- | --- | --- |
| Unified source | `{"unified_source":{"peer":REQUESTER_PID,"initializer":PRINCIPAL}}` | Existing v1 source declaration/policy and data; a non-required association and independent current read/inspect grant to the request resource |
| Unified requester | `{"unified_requester":{"principal":QUERY_PRINCIPAL,"source":SOURCE_PID}}` | Dedicated requester PID/resource; separate first `UQI1` cast, authenticating the configured principal |
| Finite service requester | `{"finite_service":{"service":{"service":1,"administrator":ADMIN,"observer":OBSERVER},"query_principal":CALLER,"source":SOURCE_PID,"binding_revision":1}}` | Composition with current service policy/publication and one active finite query |
| Courier | `{"courier":{"destinations":[DESTINATION_PID]}}` | One through sixteen distinct nonzero destination PIDs; dedicated unscoped inspect/delivery/send principal, with no execution/storage credentials |
| Realm courier | `{"courier":{"all_destinations":true}}` | All pending recorded outputs in the configured realm; the explicit destination list must be empty; the same native grants remain mandatory |

Direct Table definitions and row mutations use the node's signed `/table/v1`
owner. This host runs computation and requester/courier roles over independently
provisioned native progress resources. A direct Table source requires its explicit
`tables` connection and original-caller capture delegation; process ownership
alone grants no source access. See the
[direct catalog guide](../../packages/zig/transit-catalog/docs/direct-catalog.md)
and [query source contract](../../contracts/TABLE_QUERY_V1.md).

Each OS worker owns one activation. Query execution uses a 4 MiB Arrow
workspace; the source adds a 1 MiB adapter arena. The
courier preserves exact pending delivery requests and first consults the public
pending-output index. With no pending work it waits for output changes. Realm
delivery uses that index directly; destination-filtered delivery walks
eight-output pages starting at the first pending output, skipping any earlier
resolved history. Unselected pending outputs can still require scanning later
pages; resident memory stays bounded. Expired page observations back off before
retrying and do not replace a prepared delivery. Delivery selects either an
explicit destination list or `all_destinations: true`; an empty scope or both
selectors rejects. Realm selection needs no resident process catalog and does
not grant execution, resource access or permission to invent outputs.

Restart requires an administrator/provider to record fresh ownership and supply
the resulting generation. The host refuses an existing activation marker, even
after a clean exit. Preserve that directory; deleting it does not grant safe
reuse of an old activation. Markers contain no credentials or result data.
Uncertain mutations remain exact while the worker runs; fresh fencing after a
crash prevents stale recomputation. There is no hidden ownership acquisition,
automatic retry of a failed handler, source-data seeding or grant provisioning.

The host and courier preserve their activation through transient authority
transport loss, including DNS failure and closed connections. They use the
shared client availability classification, retain exact pending mutations, and
discard only poisoned unsent proposals. Denial, invalid responses and fencing
remain terminal. An explicit `DeadlineExpired` rejection of a pending view open
is recoverable once that open's proposed read deadline has passed: the shared
Station helper preserves the durable input and permits a fresh read window only
after rejection proves the original open was not accepted. A timeout alone keeps
the exact signed open pending. This does not restart a SQL result or replace its
retained source cut. Initial ownership reads also retry transient transport failures,
with retry admission bounded by `request_timeout_ms`; an attempt already in flight
can take one further request timeout. The host creates its activation marker and
reports readiness only after current ownership succeeds.
Reference Flight qualification exposed the former timeout-only
retry path when a Substrate worker encountered a temporary DNS failure.

The real provisioning/proof uses a separate public-API caller and these actual
binaries (`just test::public-query`), with a local durable authority/direct Table
owner, two computation workers and the scoped courier. Source data uses the
direct catalog; the source worker's resource stores computation progress.

The [v1 contract](../../contracts/UNIFIED_QUERY_V1.md) and
[caller guide](../../packages/zig/transit-query/docs/unified-client.md) cover
finite uploads and result publications. Workers preserve frozen pending
commits and retry transient read timeouts and stale reads before preparation. Request-resource access
denial closes through the original call; source-resource failure stops the host.
Initialize associations before activation because association changes advance
the ownership generation. The optional request association permits closure after
request expiry; making it a required lifetime dependency would prevent that work.

`just test::unified-query` runs the signed KV/Table/Document recovery fixtures;
`-Dunified-source=kv`, `table` or `document` selects one case. The
[evidence ledger](../../docs/history/qualification/runtime.md#m18-qualification) distinguishes passed
profiles from work still in progress. These fixtures use owned temporary services
and leave existing launcher deployments alone.

Service diagnostics use the shared bounded stderr sink (`LOG_LEVEL`,
`LOG_FORMAT`); stdout remains unused except for the public bootstrap registration. `service.ready` reports a validated
activation and allocated workspaces, or a validated courier scope, not query
completion. `query.worker.step` counts observed worker steps: `receipt` may be a
recovered commit; idle/progress stay at debug, and unknown pending mutations are
`uncertain`. Client attempt spans share the step context. No SQL, source values,
credentials, frozen tokens or cursors enter logs. Fixed application/client metric
series reset per process and do not count unique queries. The sink's 2 KiB records,
128-slot queue, rate limits and 200 ms shutdown bound apply; sink failure never
changes retries, ownership or control progress. There is no query-host HTTP probe;
readiness is a startup observation and current progress requires durable status.

`--bootstrap-json CONFIG` is an operator-placed activation mode. It forbids a seed
file and courier role, generates a fresh in-memory key and emits only its public
registration. The external operator must validate provider identity, grant the
key its independent PID/resource rights and record the exact expected generation.
`bootstrap_timeout_ms` defaults to 120000 and is bounded at 300000. No ownership
is acquired automatically and a later generation is never adopted. Activation
markers still prevent reuse; private key bytes are cleared on exit. The
[query example](../../examples/state-query/docs/placement.md) exercises physical
placement; consult its proof ledger before relying on a particular profile.

Idle process loops combine bounded notification waits with their next receive.
Couriers wait before re-observing their current output page. The adaptive idle interval bounds each wait, capped at one
second. Native publication wakes local waiters; timeout refresh covers other
nodes and lost hints. Unavailable reads retain the configured polling fallback.
Pending exact commands are reconciled before entering the idle path. A wake
never runs a handler or bypasses activation, view or commit checks.

`transit server` owns the courier's credentials, configuration and supervision.
There is no separate delivery executable. A definitive `OutputAlreadyResolved`
response from a competing authorized delivery clears only that prepared delivery;
the host observes current sequence and pending work again. Transport uncertainty
retains the frozen request. Other definitive conflicts and permission loss still
fail; neither behavior retries the originating application operation.

## Retained Table worker

For a retained Table/KV join, the sealed request includes the SQL, ordered
sources and the binary KV prefix. Pass the two signed grants and their combined
read authorization on admission. After admission, a replacement needs the
original job binding and worker credential. The host uses the configuration
directory for temporary spill files and unlinks them immediately after opening.
Each committed Arrow page and the final count retain the original pair of cuts.

`transit-query-host --retained-table CONFIG.json` runs one explicitly bound
Table, KV-prefix or Document query to its recorded outcome and settles its input pin. Configure the
current `definition`, native service `url`, worker `seed_file` and `binding`.
The binding contains the worker's database connection, the original
job slot and the maximum number of rows in a stored page (1–8). The slot
identifies the worker control KV, requester upload KV, job, source ordinal
and request commitment. The worker reads the sealed upload with its own KV
grant. For a KV source, the request includes a canonical base64 binary prefix.
The delegated input requires that exact prefix, definition and frontier.
For a Document source, the sealed request supplies an exact collection read
or single-revision read. The latter includes a causal path or ordered node and
a single-field Fuze output type. A collection uses its retained SQL row schema.
Initial admission requires the requester's signed read delegation in
`admission`. Replacements can omit that field once the input is durable.

After a lost publication reply, repeat the same binding. A replacement checks
the stored pages against the same source cut before it advances the prefix.
A completed job can settle or confirm original closure without reading the
upload again. If a credential rotation prevents closure, record a fresh
closure authorization for the original grant and repeat the worker. An
incomplete run leaves its durable state available for recovery. The installed
server can also discover these jobs through a registered Queue. The worker
resumes the original result and pin closure after replacement.
[Server service configuration](../transit-cli/docs/server.md#station-services) Public
captured query submissions continue to use the unified service.
[Direct query storage and caller APIs](../../packages/zig/transit-query-direct/README.md)

The server registration accepts up to eight additional exact HTTP authorities in `query_result_hosts` when it sets `query_result_port`. A container client can use its private service name and port. Each page still requires the original job reference and a current signed read.

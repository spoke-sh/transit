# Station ledger

The ledger, requester and coordinator are three declared Station actors. The
ledger stores the signed balance at primary key 1 in a direct Table. Each
successful delta commits the Table change, its audit Stream entry, its Queue
acknowledgement and any caller reply in one database transaction. The
coordinator owns the registry and the ledger's bounded supervision policy.

Start the [local launcher](../../launchers/README.md) with the Station example.
It seeds the balance with 7 and 5. Send `-2` through the requester and inspect
the resulting balance of 10. A `lookup` resolves the registered ledger name
and sends a zero-delta call to that exact PID. A `query` submits a finite
SELECT to the registered query Queue. Reading the result with the same request
ID verifies the original Arrow rows and their terminal count. [Running the
example](docs/running.md) covers commands, identities and replacement.

## Application boundaries

`--declare-resources` installs each actor's control KV, state KV, inbox,
outbox, journal and Table. It also declares the timer Queue, query Queue,
request upload KV and result KV. The installer records exact operation and
object identities. It can reopen the original definitions after a lost reply.
`--declare` binds one actor to its resources through the signed activation.

When the local application manager allocates PIDs, use `--provision-data`
to declare the same resources with their chosen owner roles first. Supply each
worker's data definitions, the three inbox partitions, the observer name and
the operator principal in its installed role configuration. On bootstrap the
worker resolves its PID, peers and observer from the installation receipts.
The policy owner binds the allocated worker and service principals to their
data roles. [Local Station services](../../apps/transit-cli/docs/applications.md#station-services)

`--enqueue` takes a saved destination, operation and payload. It verifies
the resulting Queue receipt. A worker runs from a configuration file and
`--once` waits for one input and drives one turn. Its declaration names the
behavior, PID, peer inboxes, data objects, leases and transaction bounds. The
worker signs commands with its activation credential. Replacement reopens
pending work through the [Station API](../../packages/zig/transit-station/README.md).

`--prepare-query` signs an exact ledger Table interpretation and position.
Save its output before `--submit-query`, including on retry. Once admitted,
the [query worker](../../packages/zig/transit-query-direct/README.md) opens
the declared source using that grant and stores bounded Arrow pages. Acquisition requires that
exact position. The
original operator uses `--query-result` with its own current credential.
`--inspect` independently reads the direct balance, latest requester reply,
registry resolution and supervisor child record.

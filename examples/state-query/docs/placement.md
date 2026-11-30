# Query placement and recovery

Each profile starts the public Transit server and provisions a catalog, the
source and three query resources through signed operations. The requester's
upload KV and submission Queue are distinct from the worker-owned result KV.
The worker can read the upload and claim the Queue. Its access to the source
comes from the requester's cut-specific grant.

The runner submits before it registers the worker. A new requester process
recovers the original Queue receipt. Changing the statement or removing the
local recovery record exercises the rejection paths. The local schedule also
kills a requester after its first upload write reaches the database and before
it receives that response.

The server then starts the registered Queue worker. The caller verifies every
row against the source fixture, including signed 64-bit bounds, nested UTF-8 or
binary keys as appropriate. After the authority and worker restart on retained
storage, the runner compares every result page and the original Queue receipt.
Transferring the source policy object exercises revocation on the next traversal.

Local placement uses a separate server process and an on-disk installation.
Compose runs the caller in a separate container connected to the private client
network. Its recovery file outlives that container. In the reference profile,
the operator runs the caller over private port forwards to the server in an
owned Kubernetes namespace. The registered worker runs under the server in
both placed profiles. The node has access to the pinned MinIO tier. The client
network probe checks that the database is reachable and that the object store
and external egress are denied.

Executed proofs and their revision scopes are recorded in the [qualification
history](../../../docs/history/qualification/README.md).

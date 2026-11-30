# Retained query result v1

A registered query worker consumes one finite job from its declared Queue.
The request identifies the input by contract definition, job operation, source
ordinal, result and upload KV definitions and the commitment to the sealed
statement. Its signed read delegation names the original caller, executor,
interpretation, expected position and pin operation. An independent two-source
query records each member in order.

## Admission and recovery

A native SQL account can capture a prepared SELECT over a current Table or a
single-partition SQL-row Document. The account operation saves the bound
program, typed parameters, result schema, limits and original publication
identities. Recovery can upload, enqueue and observe that same job. Reusing an
account token with a different statement or operands fails. A typed caller can
also submit an explicit KV prefix or two-source vector through the retained
query interface. [SQL session contract](SQL_SESSION_V1.md)

A worker persists acquisition eligibility before requesting a pin. The source
owner checks the original grant and cut. The worker records its receipt before
executing the program. For a Document the receipt identifies the collection or
revision and its exact coverage. For a vector, each member retains a separate
source observation. Publication checks the current rights on all members.
[Delegated retained reads](DIRECT_TABLE_V1.md#delegated-retained-reads)

The worker stores one Arrow page and advances its result head in a conditional
KV commit. The page records its ordinal, first row, row count, preceding digest
and content commitment. The head records the source basis, schema, ordered
chain and cumulative count. Completing the result enables release of the
original inputs. A lost publication, acknowledgement or release response is
reconciled through its original identity.

## Requester operations

The worker serves signed read, status and cancellation requests at
`/query/v1/result`. A read binds the job and exact cursor to the requesting
identity. The caller verifies the returned context, schema, basis, ordinal,
ordered digest and cumulative row count before advancing its cursor. It can
repeat the same saved request after transport loss or requester replacement.
Each read, including a repeated or terminal page, checks current source access
again after buffering. The terminal total can cover zero rows.

Status reports running, complete, cancelled or rejected. If the original
Table or Document frontier becomes permanently unavailable before capture, the
worker can commit rejection with evidence from the source owner. Exceeding an
enforced execution budget can also reject the job. Cancellation needs its own
current authority and preserves an outcome that already won publication. An
interrupted request or a locally buffered prefix leaves completion unresolved.
[Retained result requesters](../docs/handbook/reference/sdks.md#retained-result-requesters)

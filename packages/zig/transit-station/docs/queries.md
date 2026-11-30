# Retained results for Station applications

A Station application submits a finite query through the database query owner.
It persists the original slot and result cursor alongside its application progress. A
replacement requester can resume signed result reads from the saved cursor.
The query worker publishes bounded Arrow batches in its declared KV. Each
read checks current source grants and verifies the result basis, schema and
row count. [Retained query contract](../../../../contracts/RETAINED_QUERY_V1.md)

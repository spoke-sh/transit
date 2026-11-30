# Named Document collections

Applications declare collections using the catalog client's `documents` actions
or SQL `CREATE DOCUMENT`. The declaration binds the schema, partitioning, merge
profile and limits to the original operation. Persist the result of `prepare`
before `admit`. Inspect that binding after a timeout or caller replacement.
[Collection lifecycle](../../../../contracts/DIRECT_TABLE_V1.md#named-document-collections)
· [SQL declaration](../../../../docs/handbook/reference/sql/create-document.md)

## Declare and inspect

Use `preview` to check the saved declaration, then `operation` to execute or
inspect its accepted progress. Each bounded execution can register authority
or verify partition genesis. Once the catalog publishes the collection, `lookup`
returns its current definition and `list` pages the namespace. The saved binding
continues to identify its original DDL receipt after a rename or DROP.

## Use and recover

Send mutations with the partition target, document identity, original operation
and payload commitment. A retained read records its revision window and
budgets. Persist its handle for later pages and explicitly release it when
finished. The partition checks the current data grant on replay.
[Document data contract](../../../../contracts/DOCUMENT_V1.md)

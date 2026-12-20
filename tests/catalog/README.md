# Catalog and declaration checks

This owner covers stable object/definition identities, schemas, dependency and
authorization contracts. Read the [catalog package](../../packages/zig/transit-catalog/README.md),
[data model](../../docs/handbook/reference/data-model.md) and
[contribution instructions](AGENTS.md).

| Boundary | Checks |
| --- | --- |
| Document profile commitment and offline grammar interpretation | [Contract fixture](tables/document_profile_contract.py), [JSON/Expat/MIME oracles](tables/document_profiles.py); `zig build test-document-profiles` (also under `test-fixtures`) |
| Independent Table schema bytes | [Schema](tables/table_schema.py) |
| Signed direct declarations and policy | [Envelope validator](tables/direct_table_contract.py), [catalog fixtures](tables/table_catalog.py) |
| Retained sealed HTTP capture through real process death | [Capture schedule](source_capture_process.py), [trusted fixture host](../../packages/zig/transit-source-import/src/process_fixture.zig), [transactional live-server fixture host](../../packages/zig/transit-source-import/src/transactional_process_fixture.zig); `just test::source-capture` |
| Private transactional capture over signed Stream/KV owners | [Capture caller](exchange_storage.zig), [disk/fault schedule](../storage/exchange_capture.py); `just test::exchange-storage` |
| Definition/dependency and index lifecycle fixtures | [Catalog](tables/catalog_fixture.py), [indexes](tables/index_lifecycle_contract.py) |
| Native/port result ownership and rejection | [Catalog ABI](tables/catalog_abi.py), [direct ABI](tables/direct_catalog_abi.py) |
| Current authorization through native operations | [Authority schedule](authorization/authorization_native.py) |
| Native declaration and dependency callers | [Lifecycle](tables/direct_table_lifecycle.zig), [dependencies](tables/direct_dependencies.zig), [named resources](tables/direct_named_resources.zig) |
| Managed computations | [Typed Table lifecycle, service-discovered Queue programs, original invocation and ordered effect recovery](tables/managed_table.zig), [installed finite Table and public-data Queue SQL](../interfaces/installation/server_managed_tables.py); `just test::managed-tables` |
| Mixed Table/KV transaction caller | [Private admission and common-decision recovery](tables/direct_state_transaction.zig); `just test::direct-state-transaction` |
| Table/KV with Stream/Queue appends, offset and lease settlement | [Mixed transaction caller](tables/direct_state_transaction.zig); `just test::direct-mixed-transaction` |
| Two staged Table and Queue requests competing for one token, with receipt and history checks after an interrupted append, collection and name reuse | [Signed caller](tables/direct_token_contention.zig) |
| Original Stream/Queue declaration tokens across lost replies and two process replacements | [Signed declaration caller](tables/direct_log_token.zig); `just test::direct-log-token` |
| Original Stream/Queue workload tokens across lost replies, bounded cold replay and three process replacements | [Signed workload caller](tables/direct_log_token.zig); `just test::direct-workload-token` |
| Original payload/consume/claim results, empty selections and saved page positions across lost replies and replacement | [Signed result caller](tables/direct_log_token.zig); `just test::direct-workload-result` |
| Paired Queue dead-letter transfer after lost replies and two process replacements | [Signed transfer caller](tables/direct_queue_transfer.zig); `just test::direct-queue-transfer` |
| Configured automatic Queue transfer and original receipt recovery after process replacements | [Signed transfer caller](tables/direct_queue_transfer.zig); `just test::direct-automatic-queue-transfer` |

The [test task module](../../tasks/test.just) owns executable commands and matching
binary inputs. ABI helpers are invoked by their real caller schedules; copied
fault-host programs run inside private installations. Installed SDK adapters live
in [sdk/](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/tests/sdk/README.md), and direct disk/restart acceptance has a storage owner.
Fixture agreement alone does not establish publication, activation or recovery.

[Logical-family round trips](tables/table_logical_types.py) is an unregistered
helper retained for its independent expected values. No current task invokes its
`qualify` function; it does not establish SQL-to-disk coverage. Validate it against
the current logical schema before attaching it to an executable caller schedule.

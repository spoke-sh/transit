# Query execution and computation: qualification history

[Archive index](README.md) · [Tests](../../../tests/README.md)

Captured and maintained results, relational execution, source attribution and bounded computation.

These records preserve their original dates, sources, failures and limits. They
do not define current interfaces or qualify later changes. Commands and then-open
work describe their recorded source; use the [task reference](../../../tasks/README.md)
and [test index](../../../tests/README.md) for current navigation.

## Named Document projection and SQL gateway replacement — 2026-11-30

The native gateway and proof caller built with the Zig changes at `d3ed51ea6` ran the
`retained-host` schedule with the fixture construction correction in
`60341ef99`. Principal 106 selected two list elements through the named
`notes` source. The terminal aggregate was 2. Repeating the fetch returned the
same rows and single-revision receipt. A second query captured the same
parameter while the registered worker was suspended. After gateway replacement,
the account resolved the original token in its default session and read the
result under the recorded source requester. Its pin differed from the
interactive pin and both receipts named the same Document cut. The Table,
joined Table and collection schedules also completed. The first attempt
stopped while importing the Python fixture.

The separate `document-pin-refresh` and `document-pin-reopen` schedules
passed on the same binaries. They exercised acquisition and release of an
independent single-revision pin alongside the collection cache on local disk.

## Registered Document revision queries on local disk — 2026-11-30

With the Queue clock fixture at `3361d1847` and the direct caller at
`cfe07bbd9`, five parameterized revision queries passed through one declared
Queue after two authority restarts. The worker completed five settlements and
the next finite wait returned idle. The requester verified causal and ordered
fields, two list elements in insertion order and an empty result with its
original schema. Expanding a null field produced the recorded
`expansion_null` failure. Two subsequent recoveries returned that cause with
the source closed. Both result reads rejected. The fixture also recovered the
two rows of an independently pinned collection after its SQL name was reused.

## Retained Document list expansion on local disk — 2026-11-30

The signed service ran four revision queries and a collection query against the
Document definition introduced in `42ffa46c9`. The revision cases covered a
causal map, ordered nodes, a list of two maps and an empty list. After two
authority restarts the expanded rows contained `first` and `second` in order.
Both rows carried the same 16-byte replica and sequence 1. Their insertion
ordinals were 2 and 4. The empty list returned the original Arrow schema, zero
rows and terminal count zero. The physical provider was local disk.

The partition test also reopened a checkpoint and refused relative navigation
with an altered map identity or an assignment belonging to another element.
[Signed query cases](../../../tests/query/execution/retained_table_input.zig)
· [Partition cases](../../../packages/zig/transit-storage/src/document_partition_test.zig)
· [Service restart schedule](../../../tests/storage/tables/direct_table_service.py)

## Retained Document jobs on local disk — 2026-11-29

The signed direct service schedule retained a two-row SQL Document collection
and dropped the successful acquisition reply. After an authority restart the
owner inserted a third row, dropped the declaration and created a different
schema under the same name. The worker recovered the original collection.
Removing its requester's Document READ privilege after buffering withheld the
Arrow publication. Restoring access allowed the first page to commit.

A second restart recovered that page, the original two-row result and its
terminal count. Separate jobs recovered a causal field and an ordered node
from their signed single-revision reads. Each returned its expected string
and a terminal count of one. This schedule used a local disk authority.
[Retained query fixture](../../../tests/query/execution/retained_table_input.zig)
· [Service schedule](../../../tests/storage/tables/direct_table_service.py)

## Multi-schema modules, reference table exports and UUID/TIMESTAMPTZ/BINARY scalars — 2026-11-18

This increment delivers Unit `D.1` (`EXPORT REFERENCE TABLE`), multi-schema `C.1`
Table migrations, multi-schema SQL/Dataflow execution and admitted `UUID`,
`TIMESTAMPTZ` and `BINARY` application scalars for
[Milestone 12](../../roadmap/application-modules-completion.md) at implementation
revision `65a776797` (branched from `main` at `c1f2680d9`, replacing the shared
current v1 definition with
`f311e893f8d2f4c21f426790172fadfebe7eb2364615eb1566c09f11d39bb0bb` across
persisted multi-schema catalog, program and migration envelopes).

`CREATE/DROP SCHEMA`, `SHOW SCHEMAS`, `SET SCHEMA`, schema-qualified Table/KV/Document/Queue/Stream/Dataflow
DDL/DML/queries, cross-schema `BEGIN ATOMIC` Dataflows, catalog-tracked
`REFERENCES ... NOT ENFORCED` foreign-key dependency guards (preventing `DROP TABLE`
and `DROP SCHEMA RESTRICT` while child tables exist), `BIND SCHEMA` module
specialization, `EXPORT REFERENCE TABLE <schema>.<table>(<cols>) [AS <alias>]`
capability separation (`ReferenceOnlyTableAccess`, `UnexportedModuleResource`),
`ROW(...)` helper parameters, comma-separated `CREATE GUARD ... AS REQUIRE ..., REQUIRE ...;`
bodies, and shorthand `EXPORT TARGET ... AS MIGRATIONS OF <instance> [FROM <basis>]`
targets execute end to end. Enforced runtime foreign-key checks remain explicitly
refused unless `NOT ENFORCED` is written (`UnsupportedConstruct` with a dedicated
compiler note), and `CREATE DOCUMENT`, `CREATE KV`, `CREATE INDEX`, `CREATE SEQUENCE`
and `CREATE VIEW` inside `.transit` remain explicitly refused until their owning
Milestone 12 slices land. Probing `spoke-sh/platform` read-only with the built
`transit` binary clears `apps/platform/build.transit` and `apps/platform/shared/types.transit`
and advances into `apps/platform/auth/state.transit:3:8` (`CREATE DOCUMENT auth.signin_policy`),
preserving the four-level `referenced by:` workspace import trace.

### Focused source, compiler, SQL and CLI evidence at `65a776797`

| Check | Result |
| --- | --- |
| Scoped Lean 4 proof & correspondence (`just test::application-source-types`) | Passed 14 Lean laws (adding `schema_binding_isolation` and `reference_export_non_escalation` with audited axioms `<= {'propext'}`), 136 finite equalities, 16 typed/SQL and 21 program/multi-schema comparisons, 4 refusals and 21 negative controls. |
| Independent ANTLR/Zig source grammar (`just test::application-source-grammar`) | Passed 192 source cases, 134 formatter round trips and 10 negative controls. |
| Compiler and runner unit suites (`just test::application-compiler`, `just test::application-runner`) | Passed all compiler unit tests (including `BIND SCHEMA` specialization, `EXPORT REFERENCE TABLE` capability refusals, `UUID`/`TIMESTAMPTZ`/`BINARY` domains, `ROW(...)` helpers and multi-schema `CatalogDiff` topological ordering) and test-runner suites. |
| Offline CLI build, 6-schema migration & cross-schema Dataflow (`just test::application-build`) | Passed 6-schema (`tenancy`, `networking`, `deployments`, `operations`, `billing`, `ingress`) v1→v2 `CatalogDiff` synthesis, `transit migrate apply`/`verify`, live `DROP TABLE`/`DROP SCHEMA RESTRICT` foreign-key protection, 8-participant cross-schema `BEGIN ATOMIC` completion/refusal and all existing SQL oracles. |
| Isolated CLI tests & host controls (`just test::application-test`, `just test::application-test-host`) | Passed 4-schema isolated test execution over `UUID`/`TIMESTAMPTZ`/`BINARY` domains, `ROW(...)` helper calls, `EXPORT REFERENCE TABLE` encapsulation refusal in test suites and host fault/revocation controls. |

## Workspace delegation, module-instance DAGs and fragment composition — 2026-11-18

This increment delivers Layer 1 of workspace composition for
[Milestone 12](../../roadmap/application-modules-completion.md) at implementation
revision `e7ce70823` (branched from `main` at `0b903c933`, current v1 definition
`06091bff7096eeaceb3fc0d62bc0aa0d1bc184b20c3b275df74e8c93bf8b13e5`): intra-package
`./` and `../` path normalization, `IMPORT [MODULE]`, `EXPORT MODULE`,
`DECLARE FROM` module fragments, `ROW(...)` and `SCHEMA_BINDING` metadata, named
`=>` arguments, first-class `LET ... = USE [MODULE]` / `MODULE OF` diamond
module-instance DAG evaluation, behavioral `EXPORT FUNCTION/GUARD/PROCEDURE`
exports, `EXPORT TEST SUITE`, delegated `EXPORT TARGET` (`= alias.target`,
`AS SQL OF`, `AS MIGRATIONS OF`, `AS TESTS OF`) and `EXPORT DEFAULT TARGET` /
unique entry test-target selection.

Multi-schema `CREATE SCHEMA` / `schema.object` runtime bindings, `CREATE VIEW`,
`EXPORT REFERENCE TABLE` and `WITH (...)` test controls remain explicitly refused
at compile time (`UnsupportedSourceExport`, `UnsupportedTestOption`) until their
catalog and runtime owners land. Probing the external `spoke-sh/platform`
monorepo read-only with the built `transit` binary traverses `build.transit` →
`apps/build.transit` → `apps/platform/build.transit` (default target
`platform_sql`), parses all eight submodule imports and diamond `LET ... = USE MODULE`
bindings, and reports the missing `MIGRATION_V1` `FOR DATABASE <db> SCHEMA <schema>`
clause at `apps/platform/build.transit:76:14` with its dedicated diagnostic note
and `referenced by:` workspace import trace.

### Focused source, compiler and CLI evidence at `e7ce70823`

| Check | Result |
| --- | --- |
| Scoped Lean 4 proof & correspondence (`just test::application-source-types`) | Passed 12 Lean laws (adding `module_instance_dag_sharing` with constructive `Nat` cancellation and no axioms beyond `propext`), 120 finite equalities, 16 typed/SQL and 20 program/diamond comparisons, 4 refusals and 21 negative controls. |
| Independent ANTLR/Zig source grammar (`just test::application-source-grammar`) | Passed 186 source cases, 132 formatter round trips and 10 negative controls. |
| Compiler and runner unit suites (`just test::application-compiler`, `just test::application-runner`) | Passed all 75 compiler unit tests (including deterministic `checkAllAllocationFailures` over diamond module-instance compilation) and test-runner suites. |
| Offline CLI build & migration (`just test::application-build`) | Passed 3-level workspace default-target selection, `declared_output` provenance, diamond single-DDL emission, child-relative v1→v2 Table migration synthesis, escaping-path/missing-database refusals and local runtime Queue execution. |
| Isolated CLI tests & host controls (`just test::application-test`, `just test::application-test-host`) | Passed unique entry test-target discovery, ambiguous multi-test refusal, `EXPORT TEST SUITE` + file suite composition over per-case `USING MODULES (platform)` instances, `UnsupportedTestOption` refusal and host fault/revocation controls. |

## Explicit-basis Table migrations and returning inline calls — 2026-11-16

This increment delivers the three initial units of the
[M12 completion plan](../../roadmap/application-modules-completion.md): C.1a's
pure Table diff, C.1b's immutable CLI artifacts and original-operation recovery,
and B.2a's typed value-returning inline calls. The rebased implementation is
`83f18ac94dfb561814ed3faaa143fbcf505560dd`, on `main` at
`bd6cf1d3bdc287bf9ce4ced78657eb7117f4dd62`. Its seven logical commits retain the
original implementation patches; the roadmap resolution preserves M13's
upstream status. This basis includes the native-storage cutover and current v1
definition `06091bff7096eeaceb3fc0d62bc0aa0d1bc184b20c3b275df74e8c93bf8b13e5`.
All five affected clean lanes and the final measured binary are qualified at
`3f9de42eeb07766c613d2500a11650840b03612a`, which adds documentation to the implementation
source above. Final qualification edits are documentation only.

Earlier implementation ended at `5e9a5e6b119f`, based on `424cc32e8`.
Upstream integrations at `9425373bc8b9` and `81e59708fb68` supplied embedded-role
fixture fixes and the shared HTTP package respectively. The proof-only change
at `7d21db5c718c`, replayed as `83f18ac94dfb`, gives each expected typed Queue
outcome its own 180-second observation allowance. Three refusals can span three
waits; concurrent batch submission, exact assertions, runtime leases and the
30-second application-test case budget are unchanged. Earlier passing, failed
and incomplete records below retain their original revisions and contract
basis. They are not evidence of the rebased runtime. Retained installations from
the earlier definition are not reopened using the new binary.

Current syntax, semantics and limits belong to the
[source contract](../../../contracts/APPLICATION_SOURCE_V1.md),
[migration contract](../../../contracts/MIGRATION_V1.md) and
[CLI reference](../../handbook/reference/cli.md).

`CatalogDiff` reconstructs an explicit prior basis from exact immutable SQL,
compares desired public Tables, and synthesizes new Tables or safe trailing
columns through shared DDL/evolution owners. Generated history is reparsed and
compared with fresh desired definitions. Unsupported transforms reject;
64-step versions, 256 versions, 1 MiB statements and 2 MiB migration files
remain bounded. Offline build never connects, applies or activates work.

The installed migration journey retains old row values, projects new defaults,
loses the native apply response, removes source and basis sidecars, restarts the
disk-backed installation and resumes the original step tokens. It verifies
retained operation IDs, compares the resulting values with a fresh desired SQL
installation and rejects a live CHECK removal as integrity drift. Existing
logical receipt fingerprints are unchanged; live reconciliation separately
checks interpretation and integrity descriptors.

Returning procedures evaluate arguments and the final top-level return once,
retain nominal typing and lower into the caller's one atomic decision. The
modular Queue fixture observes the returned ID and checks rollback after a later
refusal. The additional Lean law is scoped to total scalar evaluation and one
atomic decision; eleven laws and finite comparisons do not prove the compiler,
SQL engine or provider.

### Executed gates

Run metadata retains execution times; each row identifies its exact source revision.

| Check | Source and result |
| --- | --- |
| Earlier clean core (`just ci clean --lane core`) | Passed all 28 tasks at `9425373bc8b9`, including fast/contracts, package unit tests, 48 standalone builds, SDK/runtime boundaries, SQL wire contracts, authorization and recovery. |
| Earlier clean formal (`just ci clean --lane formal`) | Passed all 16 tasks at `5e9a5e6b119f`, including 11 Lean laws, 112 finite equalities, 16 typed-action/SQL and 16 program comparisons, 4 compiler refusals and 18 negative controls. |
| Earlier clean storage/query (`just ci clean --lane storage-query`) | Passed all 37 tasks at `5e9a5e6b119f`, including compiler tests, 171 source grammar cases, 126 formatter round trips, 10 negative controls, native transactions, physical collection, Document recovery, publication and complete 139-resource Catalog growth/readback across node restart. |
| Earlier clean installation/UI (`just ci clean --lane installation-ui --work-root /tmp`) | Passed all 26 tasks at `7d21db5c718c` before the shared HTTP integration, including generated migration recovery, returned-value execution and browser consumers. |
| Earlier integrated clean core | Passed 28 tasks at `81e59708fb68`, including the shared HTTP package and dependent native packages. |
| Earlier integrated clean connectors | Passed 13 tasks at `81e59708fb68`, including independent HTTP/TLS peers, the durable adapter and real examples. |
| Earlier integrated clean installation/UI | Passed 26 tasks at `81e59708fb68`, including generated Table migration recovery, returned-value Queue execution, installed SQL and browser consumers. |
| Rebased clean core (`just ci clean --lane core`) | Passed all 28 tasks at `3f9de42eeb07`, including the native-storage current-v1 contracts, package builds and dependent native packages. |
| Rebased clean formal (`just ci clean --lane formal`) | Passed all 16 tasks at `3f9de42eeb07`, including the 11 scoped Lean laws, finite comparisons and negative controls. |
| Rebased clean storage/query (`just ci clean --lane storage-query`) | Passed all 34 tasks at `3f9de42eeb07`, including compiler/source correspondence, native Table/Queue transactions, recovery and retained-catalog checks. |
| Rebased clean connectors (`just ci clean --lane interfaces-connectors`) | Passed all 13 tasks at `3f9de42eeb07`, including independent HTTP/TLS peers, durable adapters and real connector examples. |
| Rebased clean installation/UI (`just ci clean --lane installation-ui --work-root /tmp`) | Passed all 26 tasks at `3f9de42eeb07` in the pinned `ci-experience` shell, including generated/fresh SQL comparisons, Table migration recovery, returned-value Queue execution, installed SQL and browser consumers. |
| Console latency (`just test console-latency-gate`) | Passed the checked-in workload and budgets at `3f9de42eeb07` in the pinned `ci-experience` shell after the competing pipeline exited; complete raw samples and no violations. |
| Installed SQL types (`just test server-sql-types`) | Passed within the rebased installation/UI lane at `3f9de42eeb07`; the installed driver also passed immediately after latency using the same measured binary. |

| Local record | SHA-256 |
| --- | --- |
| `.cache/ci/clean/9425373bc8b9-transit-ci-xndica2z/core.json` | `3802a8fa3f447c08fb9123cd3ed6b7b38764466decdc88fb6f991fc41e0ae6fc` |
| `.cache/ci/clean/9425373bc8b9-transit-ci-xndica2z/core.meta.json` | `1f70942a167d26e21df35bec5096a4e15e08f46427ec54f3b18faa8e455a0f23` |
| `.cache/ci/clean/9425373bc8b9-transit-ci-xndica2z/preparation.json` | `05c50da27524e4c5d26ed4f78e43671d572347c65ec6693dfc168daccee83fee` |
| `.cache/ci/clean/5e9a5e6b119f-transit-ci-jeukp6id/formal.json` | `4f5053e897d0fb42fd2293363e4c2ae29535af9854302883d1ac228815c33f94` |
| `.cache/ci/clean/5e9a5e6b119f-transit-ci-jeukp6id/formal.meta.json` | `efb287456226a4a4a7e3a6d7cc06082a68d12abdb72f2527689dcd63e0fba098` |
| `.cache/ci/clean/5e9a5e6b119f-transit-ci-jeukp6id/preparation.json` | `3f77be7e2d10880c14e1521646c3f48d48a18210b6f3727eb0522d3b09364c55` |
| `.cache/ci/clean/5e9a5e6b119f-transit-ci-3_newo2o/storage-query.json` | `b2d60915855f84f1ce0dc73b390a391a5101ee195c73a2e480b1e59d0c84deee` |
| `.cache/ci/clean/5e9a5e6b119f-transit-ci-3_newo2o/storage-query.meta.json` | `7202d45ab5bc4565b3da6048b039ae351239a824c0f644e6d121ff35ff5805b9` |
| `.cache/ci/clean/5e9a5e6b119f-transit-ci-3_newo2o/preparation.json` | `8502ed6953c90d9461afcc7536869a3747cb099e6b076b4e8803a9f4b3eacacf` |
| `.cache/ci/clean/7d21db5c718c-transit-ci-02iu_uqi/installation-ui.json` | `02f70410a42d639c2c199e8fe9da178c4cc04dc534d167dc2468ce072eeb9154` |
| `.cache/ci/clean/7d21db5c718c-transit-ci-02iu_uqi/installation-ui.meta.json` | `d6bba0c37ef912154b4f3564a709fb78456b798f81875112a766e9df12ab8ad1` |
| `.cache/ci/clean/7d21db5c718c-transit-ci-02iu_uqi/preparation.json` | `0f0b9ab60125db71501afb6f2981af55b404c467d67ba72b9a2c56931cfad286` |
| `.cache/ci/clean/81e59708fb68-transit-ci-8e3_9y20/core.json` | `686e6554f57f8e31f41f2a4c97cc873fdefc79222353a7ae8242b8460bc6b8c6` |
| `.cache/ci/clean/81e59708fb68-transit-ci-8e3_9y20/core.meta.json` | `d37368bfff92025b251f359d6d9ce2f13da31834e5e1d75c5836ac9c48d7e6e5` |
| `.cache/ci/clean/81e59708fb68-transit-ci-8e3_9y20/preparation.json` | `b883967b8a77b8bb84d3616e4271dc84cd418221f69b8a00f17ef72ed71a24d7` |
| `.cache/ci/clean/81e59708fb68-transit-ci-fiqe1ojc/interfaces-connectors.json` | `ec1aac6f9b03619c7cffdf6f9d4d7a9cabf489d0534680a06f6b4e3ac8a3f896` |
| `.cache/ci/clean/81e59708fb68-transit-ci-fiqe1ojc/interfaces-connectors.meta.json` | `e75f3e536f86bbee2bc167f2395a72f02e7e43f64556539bbff3cc75fa46b3f6` |
| `.cache/ci/clean/81e59708fb68-transit-ci-fiqe1ojc/preparation.json` | `d91c700d7e1e7bd6d0eb387b6dcf05d16610196386e04dbd8c71d018c0254ff4` |
| `.cache/ci/clean/81e59708fb68-transit-ci-iwzolupz/installation-ui.json` | `d7b5e30149752fce6d28c4617c9c9f7fcd7bd3d7a27faa49961441e702d6853e` |
| `.cache/ci/clean/81e59708fb68-transit-ci-iwzolupz/installation-ui.meta.json` | `313fd4c04dcaa0c1a13fce136c71932a1352152de8c0f8e9a93c64004f3e5b1f` |
| `.cache/ci/clean/81e59708fb68-transit-ci-iwzolupz/preparation.json` | `68898b1806d8c87d07d874580e77f45040f5bda6b545a515062dd24df45f23d8` |
| `.cache/m12/rebase-20261117.json` | `035931b22000a0c100a38179149e43ee3a072161c17f1523b88fc134790a8fd5` |
| `.cache/m12/rebase-stopped-idle-orchestration.json` | `a5a3e47e93d97206b3b65b5337cc37f4ca16aadec6bbf14e1c9d9473f20ba3c4` |
| `.cache/m12/rebase-date-normalization.json` | `969d1be6a0f8884fe62d3d3b8ffeb96895570664da3e37b8a5505ca33e7f8b2e` |
| `.cache/m12/rebase-date-orchestration-stop.json` | `356c11900e8c1662e6a932fc7e4d4894ca41238687937d39417cfb5c219594c5` |
| `.cache/ci/clean/3f9de42eeb07-transit-ci-v358wqmm/core.json` | `a875da516d472f79332fe1e63ead8b655e00a20a41efff3e80f82c09507a89df` |
| `.cache/ci/clean/3f9de42eeb07-transit-ci-v358wqmm/core.meta.json` | `eced613884ac72d2cbd90af4f9a70abdfc9b7e3092b0c65b5eb20f05e74bac48` |
| `.cache/ci/clean/3f9de42eeb07-transit-ci-v358wqmm/preparation.json` | `86585407b2fcc5c60fe1153f97f5df4a7baa55755b90413ff4896ed6c167a6ae` |
| `.cache/ci/clean/3f9de42eeb07-transit-ci-ews70i0r/formal.json` | `2f164f29b2b17a587e1b9d1851b15085dc2fbac9bea9774febf3f55617099050` |
| `.cache/ci/clean/3f9de42eeb07-transit-ci-ews70i0r/formal.meta.json` | `c0a9ba89d9461cd470fc9fa6baa4d97676c7f08c8f3688cd1d80ae84cc64db1c` |
| `.cache/ci/clean/3f9de42eeb07-transit-ci-ews70i0r/preparation.json` | `dbe3e6db0d6b5d0862ac8e5fc693fe7ce263c40d7d1ca940c709f34f7b264a56` |
| `.cache/ci/clean/3f9de42eeb07-transit-ci-6k5gtji4/storage-query.json` | `3f3342a1748c46cc697d95ad2c0a2f18a3cb67c274a32ddcbb9f541474b32fa7` |
| `.cache/ci/clean/3f9de42eeb07-transit-ci-6k5gtji4/storage-query.meta.json` | `ec99a0ee0fdfd88817a8d839e0903d69118dcd6f59303180713eea8d030eeae0` |
| `.cache/ci/clean/3f9de42eeb07-transit-ci-6k5gtji4/preparation.json` | `429a57535d6702c6baa996a5255b1c0cd511ba9c48e4dec7966ba69cef477606` |
| `.cache/ci/clean/3f9de42eeb07-transit-ci-5ms2zv1m/interfaces-connectors.json` | `605baa48be86e85bd27377ef1d9f96483e9e1b5cab792b1117aa5625f6f6493f` |
| `.cache/ci/clean/3f9de42eeb07-transit-ci-5ms2zv1m/interfaces-connectors.meta.json` | `e27a3d53be2d0724668f6f4785f532ca3bb0c0ee46edde7da40648d9ab190ff1` |
| `.cache/ci/clean/3f9de42eeb07-transit-ci-5ms2zv1m/preparation.json` | `4d11d39edbaeb56674095973a0b0b91cd53770c868a19de21b870ee61bd12542` |
| `.cache/ci/clean/3f9de42eeb07-transit-ci-zfin69yh/installation-ui.json` | `c109c65022e3164e78f71485459e78fa902f4aa4a9577c48fdd6c393c36c4bdd` |
| `.cache/ci/clean/3f9de42eeb07-transit-ci-zfin69yh/installation-ui.meta.json` | `7e3e5228895220202c9d2dd2e4d0f91745a38ced612223cc311fd6daeb07b9e1` |
| `.cache/ci/clean/3f9de42eeb07-transit-ci-zfin69yh/preparation.json` | `d1981c63e523ab4b3fb7511d03f4381fca7555bddbdd445015051390d413ab2b` |
| `.cache/transit-latency/m12-7d21db5c718c-w7y5mot7/report.json` | `6f3f73fedb980558efac1cd903c684a40ded4e5248151874a73085995c7c2ff4` |
| `.cache/transit-latency/m12-7d21db5c718c-repeat-8xfju3o9/report.json` | `bef5b7bc08db7ee44a7d6dd7629366ce5cf3b180987264dfa8a090892551b431` |
| `.cache/transit-latency/m12-7d21db5c718c-repeat-8xfju3o9/contention.json` | `e14555c4826c54922164fc690da2e2d659e380ec704baf80298af795a75a74d6` |
| `.cache/transit-latency/m12-7d21db5c718c-repeat-8xfju3o9/sql-types.json` | `c73ca0e2645fd74751c017c7add204b19c34764484437620cbf47730f440dc14` |
| `.cache/m12/integrated-managed-failure/failure.json` | `fca8a31615c73c00bcf60d524df170e94fcb4690dddc963538067b06cd2152d7` |
| `.cache/m12/integrated-managed-failure/installation-ui.json` | `8c54c80e1006eea1ec0a8fe9133cfce4254df01e189319e29c4607c0f8983b19` |
| `.cache/m12/integrated-managed-failure/installation-ui.meta.json` | `5606108432a0276350c36069db7451b836b7123f026c43938fd2637b50f7eb32` |
| `.cache/m12/integrated-managed-failure/transit-m12-http-integration-clean-installation-ui.log` | `49819cfed6657ba3ccd475cf8a1aa7174168590cb966d018655ba16c7d1f27ea` |
| `.cache/m12/integrated-managed-failure/transit-m12-integrated-managed-attempts.json` | `b452845bc52e52da4f13e2138c2f55b7990df3e36187fa017e8bd5ec6b5766d7` |
| `.cache/m12/integrated-managed-failure/transit-m12-integrated-managed-recovery.log` | `bbecef9ab1b4345d89b10d5e6912e032ac1d80cd911ebe71cd5fbdd58a3a1315` |
| `.cache/m12/integrated-managed-failure/transit-m12-integrated-transaction-controls.json` | `2e4c41b2e51aa898783ebc02856348a5551d987800d23bbb7d96041cff273588` |
| `.cache/m12/integrated-managed-failure/transit-m12-new-competing-ci.json` | `2164bcb75e567970c2fb2d66e5abfae712044a7c3fbf24e1c319f224593341c9` |
| `.cache/transit-latency/m12-81e59708fb68-quiet-v7sktslu/report.json` | `98d0e1fb79de78126ed656e8dfe22a0f7815f00a54f343d9ad38342faf215c6f` |
| `.cache/transit-latency/m12-81e59708fb68-quiet-v7sktslu/ambient.json` | `10dbba9ddea5d15c4a065603bb0e9caca971a48020097230040a3ed5f90bfd86` |
| `.cache/m12/latency-interruption.json` | `004618d677d0c7205d4ce1853f814696aaced4824a3c803e5c911125c87e0bfb` |
| `.cache/m12/latency-work-observations.jsonl` | `5eb79eac77cde09636c60978c99b7a88b2895eb5e035958043e55d1dee1e149c` |
| `.cache/transit-latency/m12-81e59708fb68-quiet-v7sktslu/startup.jsonl` | `b9e6795f9f401e1b88ff0eb99cf76fd35aecc883856523747cb3649ee2dadde3` |
| `.cache/transit-latency/m12-81e59708fb68-quiet-v7sktslu/statements-0.jsonl` | `3fdb29969bae55cb2d4da1cf04a240f65d875c0ff582c0477d0251986b19e010` |
| `.cache/transit-latency/m12-81e59708fb68-quiet-v7sktslu/statements-1.jsonl` | `4c3aaee5bfebb7bb41bb9efe1f419b894e0caf9f7288704f97020c7b354fb124` |
| `.cache/transit-latency/m12-81e59708fb68-quiet-v7sktslu/statements-2.jsonl` | `c1d2b6723e725e2fac1f3558c1fc520e2131525d0578080571cbb2e59c6daca3` |
| `.cache/transit-latency/m12-81e59708fb68-quiet-v7sktslu/statements-3.jsonl` | `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855` |
| `.cache/transit-latency/m12-81e59708fb68-quiet-v7sktslu/statements-4.jsonl` | `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855` |
| `.cache/m12/installation-retry-overlap.json` | `1216d8dd611a40168d79a8eca94f9443ef61b58e03437523124a6116707e1281` |
| `.cache/transit-latency/m12-3f9de42eeb07-native-final-etr12cre/pipeline-wait.json` | `fabade6246c0a16fb0dafaee8544ca24ea6bf4869763da28de5d939c0af65782` |
| `.cache/transit-latency/m12-3f9de42eeb07-native-final-etr12cre/report.json` | `0b1eb16ec3132cefae800cb7d361f0a40cc65d77adb1c1d5432718f2df053a3b` |
| `.cache/transit-latency/m12-3f9de42eeb07-native-final-etr12cre/ambient.json` | `9781e19ae9b49fd4893ca03e6dd240a0dc714a14414eacee7c3cb97bb9b0a064` |
| `.cache/transit-latency/m12-3f9de42eeb07-native-final-etr12cre/gates.json` | `171de04cbc54586649ec92c2f9edb6589edbcfbbc1038a37ab5b7bcca867443c` |
| `.cache/transit-latency/m12-3f9de42eeb07-native-final-etr12cre/sql-types.json` | `85a17df3d3cbf2bac6887caf155968472f1eb1070d46968a6a0e6fa318d400f5` |
| `.cache/transit-latency/m12-3f9de42eeb07-native-final-etr12cre/startup.jsonl` | `4c01a920c30d55766444766e2c670d411ea6969a7e797673fa4db29601c806ac` |
| `.cache/transit-latency/m12-3f9de42eeb07-native-final-etr12cre/statements-0.jsonl` | `aaca8e44b786f9482421d91b9b60a1216330b9cdd148df59ace985a19cba9133` |
| `.cache/transit-latency/m12-3f9de42eeb07-native-final-etr12cre/statements-1.jsonl` | `0dd633abdbad3f88ae7c69981207b051e7940f77380a8172308b08a953a5945e` |
| `.cache/transit-latency/m12-3f9de42eeb07-native-final-etr12cre/statements-2.jsonl` | `064baa4e3038ba2f813b39e33715b85d747ec1a2a33732732194d4db93429b14` |
| `.cache/transit-latency/m12-3f9de42eeb07-native-final-etr12cre/statements-3.jsonl` | `409e9342a9501fb6c4d33765a00069f919b3075f1aee4c30ef36fdb8e9b20220` |
| `.cache/transit-latency/m12-3f9de42eeb07-native-final-etr12cre/statements-4.jsonl` | `87bdc184e07a1e1054c7e7f8475c01372d87b7479fcc7d7c06efa77a2ff4cd37` |

### Retained failures and qualification limits

- Final review found that the native filename reader treats `_` as a version/name
  separator. Synthesis now rejects `_` inside version IDs so applying emitted
  SQL cannot silently change a declared version. The compiler and CLI regression
  checks cover refusal without artifact publication. Pre-fix core/storage clean
  runs at `1d5d706887ab` were interrupted and retained as incomplete; only the
  completed committed runs recorded above establish the reported full-lane results.
- An initial migration CREATE lost its observable outcome in the local debug
  journey. The retained operation was later observed as applied and the native
  resume path recovered the same operation ID and token. The initial diagnostic
  did not preserve its underlying error, so its cause remains unestablished.
  The CLI/service now retains that error name without changing retry or identity
  semantics. The original fixture remains private at
  `/var/tmp/transit-server-proof-m_zzpwby`.
- The first CHECK-removal probe exposed a real false negative after an applied
  ADD COLUMN: receipt fingerprint equality incorrectly established verification.
  The final ALTER comparison now uses full schema reconciliation. The retained
  failing fixture is `/var/tmp/transit-server-proof-dswfljbp`; subsequent
  generated-migration and fresh-definition journeys passed.
- The preexisting ordinary Queue application-test fixture exceeded its unchanged
  30-second case deadline with scratch on the physical filesystem, before the
  new returning-call cases. The same ReleaseSafe binary completed that fixture
  and the complete application-test inventory with scratch on `/tmp` tmpfs.
  A disk-scratch syscall probe also failed while the tmpfs probe passed. These
  observations establish a profile difference, not its complete cause. No
  deadline, authority check or synchronous durability setting was relaxed.
  The ephemeral tmpfs test result does not qualify physical-disk performance;
  installed migration fixtures keep their durable data on disk.
- The first clean installation/UI run stopped in `server-scenarios`: the
  observed-response HTTP case recorded an incomplete capture and authoritative
  `closed_unknown` outcome (`HttpOutcomeUnknown`, effect 183, attempt 185).
  The request was not replayed. Its private fixture remains at
  `/var/tmp/transit-server-proof-pk5dpk_5` and the original lane evidence at
  `/tmp/transit-ci-s6ufx9ly`. Concurrent local builds/recovery checks were active;
  that fact alone does not establish the cause.
  The fresh `server-scenarios` gate at `9425373bc8b9` passed after the other
  owned heavy checks completed, including one HTTP send and a recorded observed
  response. The original `closed_unknown` outcome remains unchanged; the later
  pass does not identify the original cause.

- The next clean installation/UI run at `9425373bc8b9` passed its first twelve
  tasks, then the independent typed Queue SQL oracle in `application-build`
  exceeded its unchanged 180-second observation deadline. One item had completed,
  two were refused, and the original fourth attempt remained pending. The
  generated migration, typed Queue and modular returning-call journeys had
  already completed in that task, but the task and lane failed. Restarting the
  retained installation settled the same fourth attempt as a refusal, with
  exactly the original one Table row and one Stream row. No input was resubmitted;
  the original wait did not establish completion. The fixture is retained at
  `/var/tmp/transit-server-proof-p8evggiy`, with failed clean evidence at
  `/tmp/transit-ci-7ti1dwsx`. Recovery does not turn that failed lane into a pass.

- A second clean installation/UI run at `9425373bc8b9` also passed twelve tasks
  before the generated typed Queue fixture exhausted that same aggregate wait,
  again at one completion, two refusals and pending attempt four. Its fixture is
  `/var/tmp/transit-server-proof-jq8kzv7t`, with clean evidence at
  `/tmp/transit-ci-nmftnv90`. Retained progress candidates continued advancing
  through native abort, final ACK and checkpoint staging until immediately before
  shutdown. This evidence does not support treating the wait exhaustion as a
  deadlocked atomic write.
- Focused diagnostic runs with 100 ms and 500 ms polling both exhausted the
  original aggregate wait; slower polling was not adopted. A separate diagnostic
  using the original runtime binary and a 240-second observation window saw the
  three refusals settle after 202.479 seconds, then passed original-token recovery,
  restart, row/Stream rollback and revocation checks. It also recorded a brief
  SQL availability interruption (`ReadFailed`/`ConnectionRefused`), whose cause
  remains unestablished. These probes are diagnostic evidence, not passed clean
  gates. The retained fixtures are `/var/tmp/transit-server-proof-bkj2rcp5`,
  `/var/tmp/transit-server-proof-acg12ojk` and
  `/var/tmp/transit-server-proof-oltu6c94` respectively. Temporary native phase
  tracing was removed; no runtime implementation change was made for this issue.
- The final installed proof observes each expected terminal outcome separately
  with the existing 180-second allowance. Only completed/refused counts advance
  this finite schedule; attempts or pending work do not reset a wait. The two
  consumers, input batch, native lease durations, exact final counts, rollback,
  original-operation recovery and revocation assertions remain the same. This
  changes the aggregate observation allowance for the three refusals; it does
  not establish a 180-second batch-latency guarantee.

- The clean installation/UI run at `7d21db5c718c` passed ten tasks and the native
  managed-Table proof, then failed the installed managed Queue restart case.
  The 180-second wait for its second completion ended with one completion, four
  refusals and pending attempt six. Retained records show an earlier refusal's
  ACK settlement losing its Queue lease, and the resumed valid input committing
  its first atomic block before the second block recorded an aborted decision.
  Restarting the retained installation and reading its original state found rows
  `1`, `2` and `101`, with no `102`; no input was resubmitted. The precise abort
  cause remains unestablished. This is not qualified by extending a wait. The
  fixture remains at `/var/tmp/transit-server-proof-38ok0kux` and the failed
  clean evidence at `/tmp/transit-ci-cvgvmit3`. The unchanged Queue journey then
  passed in a fresh isolated fixture at `/var/tmp/transit-server-proof-lk529l3l`,
  using the same binary, SQL settings, deadlines and assertions. That component
  result neither completes the failed lane nor identifies its abort cause.

- The first installation/UI lane at the integrated `81e59708fb68` source
  passed ten tasks, then failed that same managed Queue restart wait after
  1,950.48 seconds in `test::managed-tables`. The original installation is
  `/var/tmp/transit-server-proof-xr0h1gjy`; failed clean evidence remains at
  `/tmp/transit-ci-0xc2wdcg`. In this run, reading the retained installation
  after restart found all four rows (`1`, `2`, `101`, `102`), while the head
  correctly remained at one completion and four refusals with original attempt
  six pending. The resumed input's two atomic blocks had advanced, but its final
  checkpoint transaction recorded an aborted decision. Retained transaction
  control records show the output Table participant validated before the abort
  at the input Queue participant; the exact invalidating change is not recorded.
  The manager also recorded an earlier automatic node restart during refusal
  processing, whose cause is unestablished. No input was resubmitted and no
  leases, deadlines, assertions or runtime code were changed for this failure.
  A new full CI pipeline had started in the separate native-storage worktree
  after the previously awaited pipeline exited. The subsequent installation
  run started after that pipeline exited and a fixed 60-second idle interval.
  Another pipeline started at 20:29:34 UTC while the installation lane was
  active; its overlap is recorded separately. The installation checks continued,
  while the M12 coordinator waited for the whole competing pipeline, including
  its later release builds, before advancing to latency. These observations do
  not establish contention as the exclusive cause or turn the failed lane into
  a pass.

- The first complete console-latency campaign at `7d21db5c718c` failed its KV-write
  class budget: 128.0 ms against 127.2 ms. The five installation medians were
  123, 126, 127, 128 and 125 ms; every other budget comparison passed. The full
  failed report and original samples remain under
  `.cache/transit-latency/m12-7d21db5c718c-w7y5mot7`. No measurement, workload,
  sampling or budget setting was changed. The cause of that overrun remains
  unestablished; a subsequent pass does not erase it or establish a stable
  performance margin.

- The complete unchanged latency repeat also failed, with 44 budget violations
  and a KV-write class result of 1,017 ms against 127.2 ms. All five complete
  statement transcripts and the startup transcript remain under
  `.cache/transit-latency/m12-7d21db5c718c-repeat-8xfju3o9`; their report hashes
  were verified. Binary, driver, helper, source and workload identities match the
  first campaign. Warm-read class results stayed at 18 ms, while writes and
  refreshing reads slowed substantially. An unrelated full CI pipeline's
  disk-backed local-catalog test started about 14 seconds before the repeat's
  first statement. The retained host snapshot records elevated I/O pressure and
  low CPU/memory pressure. Contention is a plausible explanation, not an
  established exclusive cause. The paired installed SQL-type smoke passed with
  the same binary after this campaign, including all three interfaces' restart
  checks; that does not turn the latency failure into a pass. The final campaign
  waits for the competing pipelines, including their own latency gates and
  release builds, to exit and observes a fixed 60-second idle interval before
  measuring. The
  intervening HTTP integration and later native-storage rebase change the final
  executable and contract identities. The final record identifies its own source,
  binary and native storage profile. The measured workload and budgets are
  unchanged; these different runtime bases do not establish an identical-binary
  performance comparison or the sole cause of either earlier failure.

- The first latency campaign at integrated source `81e59708fb68` started after
  the competing pipeline exited. A separate focused application test then began
  while the measured binary was building and remained active when sampling
  started; another full CI pipeline followed. The attempted build-phase hold
  did not attach because compilation had already finished, and no timed
  measurement was paused. The benchmark driver was subsequently interrupted
  with `SIGINT` through its normal cleanup path to stop the contended campaign.
  All eight observed owned processes were joined; the original installation
  remains at `/var/tmp/transit-server-proof-97r03_q_`. The failed incomplete
  record retains four startup records, two complete 1,598-record statement transcripts,
  a 416-record prefix of the third transcript and two empty later transcripts.
  No budget pass or complete coverage is claimed for that prefix. The record is
  `.cache/transit-latency/m12-81e59708fb68-quiet-v7sktslu`; overlap observations
  and cleanup identities are retained separately. A following identical-binary
  campaign was queued but never started: its two idle coordinators were stopped
  for the requested rebase. The rebased full campaign waits for competing
  pipeline parents and focused tests and detects renewed overlap while running.
  It builds the new native-storage binary with the original workload and budgets;
  earlier installations and raw records retain their original definition.

The rebased gates use fresh installations at the native-storage definition and
the declared per-outcome observation allowances. Earlier failed aggregate-wait,
managed-Queue and latency campaigns remain failed or incomplete at their recorded
source bases. No earlier installation is converted or reopened under the new
contract. Clean installation checkout/build scratch uses `/tmp`, while installed
fixtures retain data under `/var/tmp`. The five completed lanes share one rebased
source; they do not constitute the full repository suite, distributed-provider
qualification, nightly container performance or evidence for remaining M12 features.

## Pure functions, ordered guards and inline atomic procedures — 2026-11-15

This slice implements Slices A and B.1 of the
[M12 completion plan](../../roadmap/application-modules-completion.md) on top of
streaming SQL statement framing ([PR #461](https://github.com/spoke-sh/transit/pull/461),
base `b36d806c5a25beff25d1090859ce2c1d2e99ba99`): pure deterministic
`CREATE [PUBLIC] FUNCTION`, ordered `CREATE [PUBLIC] GUARD` / `CHECK GUARD`,
hygienic inline `CREATE [PUBLIC] PROCEDURE ... AS BEGIN ATOMIC ... END` /
statement-form `CALL`, four new Lean 4 theorems (ten total), local `TestHost`
read-pin drain and publication watch fixes, and `ApplicationExecution`
transaction commit-invalidation abort recovery with bounded sweep wakeups.
Current semantics belong to the
[source contract](../../../contracts/APPLICATION_SOURCE_V1.md),
[application reference](../../handbook/reference/applications.md) and
[compiler internals](../../handbook/internals/query-engine.md).

The implementation source is `8ee2ad304a57a60b9927f4ca3a663b661d771350`. Later
changes on this branch update contract, handbook, roadmap and qualification
documentation only. Milestone 12 remains In Progress: value-returning
`LET res = CALL`, runtime `VARIANT` dispatch, `PROFILE`, `EXPORT REFERENCE`
runtime grants, protected command/effect workflows, explicit-basis `CatalogDiff`
migrations, conditional `CREATE OR REPLACE` draining and `--verify-replay`
remain open.

### Executed gates

| Check | Source and result |
| --- | --- |
| Clean formal (`just ci clean --lane formal`) | Passed all 16 tasks at `8ee2ad304a57`, including 10 Lean laws, 96 finite equalities, 16 typed-action/SQL and 16 nominal/helper program comparisons, 8 compiler refusals and 18 negative controls (`test::application-source-types`), plus `queue-lease-transaction-model` and all SQL/TLA+ owners. |
| Clean core (`just ci clean --lane core`) | Passed all 28 tasks at `8ee2ad304a57`, including 70 fast checks, 20 contract checks, 209 server/console and 96 artifact/file CLI diagnostic cases, all package unit suites, SQL wire contracts, SDK/runtime boundaries, authorization and recovery. |
| Clean storage/query (`just ci clean --lane storage-query`) | Passed all 38 tasks at `8ee2ad304a57`, including `application-compiler`, `application-source-grammar` (169 source cases, 124 formatter round trips, 10 negative controls), `application-runner`, Fuze, storage, direct transactions, Queue transfers, publications and full 139-resource Catalog growth/recovery. |
| Focused CLI and managed-table gates | Passed `just test::application-build` (all 6 installed journeys across generated and independent ordinary, typed and modular Queue pipelines), `just test::application-test` (including all 5 modular helper cases), `just test::cli-diagnostics` and `just test::managed-tables` (including `.lease_fenced`, `.table_conflict` and `.ack_log_conflict` abort recovery) at `8ee2ad304a57`. |
| Installed SQL types (`just test server-sql-types`) | Passed all 28 console, PostgreSQL, MySQL, alias/wildcard and disk-restart cases in the pinned `ci-experience` shell at `8ee2ad304a57` (ReleaseSafe binary SHA-256 `34fde456db3d09ad0e010f05d081f49f2fbe2c1fcd1f85e0c920b81483ad8ca8`). |
| Local console latency (`just test console-latency-gate`) | Failed locally at `8ee2ad304a57` during statement run 3 (`document_delete`: `SqlOutcomeUnknown`); fixture `/var/tmp/transit-server-proof-754m0hu9` and `.cache/transit-latency/gate/report.json` retained while unrelated host workloads were active. Hosted isolated `console-latency-gate` and `installation-ui` runs remain required before merge. |
| Final fast, contracts and handbook | Passed `just check fast`, `just check contracts`, locked dependency installation and `just transit-docs::check` on the final documentation commit. |

| Local record | SHA-256 |
| --- | --- |
| `.cache/ci/clean/8ee2ad304a57-transit-ci-8dtzhbqc/formal.json` | `9e2637205d6a2b31d12f0045b044a00aba6fbf44683833a54d87ba7d58748e6a` |
| `.cache/ci/clean/8ee2ad304a57-transit-ci-8dtzhbqc/preparation.json` | `8eaacfd16a34cd7215dea48706521ecdd6455efe08fe2e380bd7bbad6446649f` |
| `.cache/ci/clean/8ee2ad304a57-transit-ci-uyxpssl3/core.json` | `2bbd659352bee6b329ed1cbd677c2366e3fdca732d6143730c27c269ec5ccb5e` |
| `.cache/ci/clean/8ee2ad304a57-transit-ci-uyxpssl3/preparation.json` | `62cd5ec1ae207b18b3febb78244d1dd751f48d2b8e0c1989afdd17c5131cbff3` |
| `.cache/ci/clean/8ee2ad304a57-transit-ci-mirhulhb/storage-query.json` | `ca18122127a9a480facfbc845092971fe8327bd8e21b0adcd74e90049b993c9e` |
| `.cache/ci/clean/8ee2ad304a57-transit-ci-mirhulhb/preparation.json` | `6e37bb556c07d0b5be771c8e07dfdea04fdbefbb58cdd3d4d2e2d09e629613f1` |
| Failed local latency report `.cache/transit-latency/gate/report.json` | `9fb77e3d8e190609d1d0c116cfa082e3ffdca658e23602d89beb04f215c03e5b` |

### What the checks establish and remaining limits

- `TypedTarget.lean` proves five-state pure function substitution, lexical
  guard-sequence refusal preservation, a concrete non-commutativity witness for
  guard reordering, and single-decision rollback for hygienically specialized
  inline atomic procedures under `propext` only (`Quot.sound` remains confined
  to `exhaustive_selection`). These laws model the scoped typed fragments and do
  not prove the Zig compiler, SQL parser or database runtime.
- `DirectCatalog` defers cut-conflict checks on transaction-bound log statements
  from staging/admission to `executeTransactionLog`, allowing
  `ApplicationExecution` to observe durable `.conflict` outcomes and cleanly
  abort invalidated transactions (`.lease_fenced`, `.table_conflict`,
  `.ack_log_conflict`) rather than retrying HTTP `409 Conflict` indefinitely.
  `DatabaseRuntime` re-evaluates waiting declarations when publication epochs
  advance mid-sweep or every 100 ms across active sweeps without extending idle
  passes.
- The local `console-latency-gate` failure (`SqlOutcomeUnknown` on
  `document_delete`) and full `installation-ui` clean lane remain open gates for
  isolated CI execution; no runtime budget, lease guard or durability check was
  relaxed.

## Actionable source diagnostics and nominal Queue programs — 2026-11-13

This slice implements the [reviewed M12 plan](../../roadmap/application-typed-queue-implementation.md):
actionable build/test diagnostics, source discovery in ordinary repositories and
nominal domains through public Queue programs. Current semantics belong to the
[source contract](../../../contracts/APPLICATION_SOURCE_V1.md),
[CLI reference](../../handbook/reference/cli.md) and
[verification limits](../../handbook/reference/verification.md).

The implementation source is `f88c80ec8b1d4350ce50f149b804b60a8ac42c41`.
Commit `6a3e2fc7f15cf4700b9ec34e1caae82a1fe86a36` subsequently separates typed
source-test outcomes into five cases; runtime code and emitted installation SQL
are unchanged. Final qualification/roadmap edits are documentation only.
M12 remains In Progress: general helpers, runtime variants, protected workflows,
migrations, replacement and replay qualification are subsequent work.

The base is `6552747cf58a81cab0c60ad5c39e8e1568e9a007`, the merge of
[PR #450](https://github.com/spoke-sh/transit/pull/450). Its final
[CI run](https://github.com/spoke-sh/transit/actions/runs/43301384976) passed core,
storage/query, installation/UI, formal and console-latency/SQL checks at
`c6d3da7daa6c302745b96f7af57b7811767113f5`; its handbook artifact also built.
Conditional publication and the redundant CI docs job were skipped. These
results qualify that earlier source, not this extension.

### Executed gates

Commands use pinned Nix shells. Installation/UI and latency use `ci-experience`.
Local clean lanes use `just ci clean --lane NAME`; hosted lanes execute the
same inventory through `tests/runner/ci.py` from clean checkouts. A completed
lane requires its entire expected task inventory, successful outcomes and
verified artifact hashes. Partial lanes below are not passes.

| Check | Source and result |
| --- | --- |
| Clean core; hosted core | All 28 tasks passed locally at `f88c80ec8b1d` and on hosted CI at both `f88c80ec8b1d` and `6a3e2fc7f`, including 70 fast and 20 contract checks, 207 CLI diagnostic cases, 96 artifact/file cases, all 48 packages, SDK/runtime boundaries, authorization and recovery. |
| Clean formal; hosted formal | All 16 tasks passed locally at `2c48a123ab27`, then on hosted CI at `f88c80ec8b1d` and `6a3e2fc7f`. Later implementation edits did not change the compiler, Fuze or formal models. |
| Hosted storage/query | All 37 tasks passed at `f88c80ec8b1d` and `6a3e2fc7f`: compiler/grammar, storage/catalog, Queue/transaction recovery, maintenance, query and publication checks. |
| Installation/UI | All 26 tasks passed on the unchanged `6a3e2fc7f` retry, including managed Tables, application builds/tests, retained recovery, server, Board and launcher checks. Earlier failures remain below. |
| Console latency | All 70 comparisons passed at `f88c80ec8b1d` and on the unchanged `6a3e2fc7f` retry. The first `6a3e2fc7f` failure is retained below. |
| Installed SQL types | All 28 cases passed with both successful hosted latency executables, and in local/hosted installation lanes at `6a3e2fc7f` before those lanes failed later tasks. |
| Final fast and handbook | All 70 fast checks, locked dependency installation and the full handbook check passed on the final documentation contents. These baseline checks do not replace runtime qualification. |

The final documentation baseline ran from the repository root:

```sh
nix develop --command just check fast
nix develop .#docs --command just transit-docs::install
nix develop .#docs --command just transit-docs::check
```

Logs are `/tmp/transit-m12-next-fast-closeout.log`,
`/tmp/transit-m12-next-docs-install-closeout.log` and
`/tmp/transit-m12-next-docs-closeout.log`.

The [first hosted run](https://github.com/spoke-sh/transit/actions/runs/43373225418)
uses `f88c80ec8b1d`; the
[corrected-fixture run](https://github.com/spoke-sh/transit/actions/runs/43385820238)
uses `6a3e2fc7f`. Each uses distinct GitHub-hosted Ubuntu runners. These are
source/profile-specific results, not complete release or provider qualification.

| Verified passing evidence | Record SHA-256 | Artifact ID |
| --- | --- | --- |
| Local clean core, `.cache/ci/clean/f88c80ec8b1d-transit-ci-lh2y4_q2/core.json` | `93bd2a6d0fb841ff7944b797332672bd5381e180fb26332a0fdff2af1539112a` | Local |
| Local clean formal, `.cache/ci/clean/2c48a123ab27-transit-ci-n2q4u7uv/formal.json` | `6255154de8c0508d4e38559c62311e838c0b8e3440e4a1696e8ddcadcc298054` | Local |
| Hosted core, run `43373225418`, `core.json` | `61cb984147b6608c7cb667528a717aa530472c7fceae8140162396cc733fe865` | `14018630661` |
| Hosted formal, run `43373225418`, `formal.json` | `5ea7a7c685aa0ec639b6a17a72502556522cc43516fa09a725d56a7d3e1a9b7a` | `14013218890` |
| Hosted storage/query, run `43373225418`, `storage-query.json` | `296897eb43e33fb79ef073f006dbae0fb7e8b2440a6f7b72c53bf85bb1e367ba` | `14017763902` |
| Hosted formal, run `43385820238`, `formal.json` | `801cbb4c97f1a69c9ca20d09b58c5f46caa125c07db099b4fe2d27fd4e4441e1` | `14018034954` |
| Hosted core, run `43385820238`, `core.json` | `d392273c89a1d4d229a2fd824c793b2590a06f3299518756ec41e6e6929d109e` | `14024007492` |
| Hosted storage/query, run `43385820238`, `storage-query.json` | `09d45986fb7b8be455d5149b72293e80ccfa1e899a9fe089ce805fd44367e4b2` | `14024815314` |
| Hosted installation/UI, run `43385820238`, attempt 2, `installation-ui.json` | `b75a838c7168c28a0f7e8c8155755b73dd9ce15d9cf4a89ff94c820ac7db7234` | `14027644932` |

Local preparation records have SHA-256
`4deee13883436f0b064a02767bda4f54516eae84109d4ef651ae7119a9d9c52e`
(core) and `bb3adbe0bc00fdc3f01d4a6eb010985a7d499eb7c6da60baa357367a60b28f2f`
(formal). Downloaded hosted evidence is under `.cache/ci/hosted/RUN/LANE`;
verified run directories are `core-z0lt77fn`, `formal-1k5o1ujp`,
`storage-query-ef6pcvb9` and corrected `formal-p5bsuj6h`, `core-ywoquo79`
and `storage-query-q80evsay`, plus retry `installation-ui-fm5kktar`, respectively.

The first hosted latency gate built ReleaseSafe with
`zig build transit -Doptimize=ReleaseSafe --prefix .cache/transit-latency/release`,
then ran `tests/performance/console/gate.py` through the shared launcher using
that executable as CLI, node and host. Three startup samples and five complete
statement runs passed all 70 comparisons against unchanged budget SHA-256
`d3fcbdc583e6e445d9c840aa7e51b91712597242aa28bc13e0b51d7fe8f3db67`.
Fresh readiness was 2,836.202 ms and first verified result 2,968.077 ms;
restart medians were 762.390 ms and 895.617 ms. These qualify the declared
workload and runner, not arbitrary deployments or source build latency.
Reassessment of the raw transcripts into separate output reproduced the report
exactly. All headers identify clean `f88c80ec8b1d` source and binary revision.
The report SHA-256 is
`4499f926fbcde59951b0c6632b2d5f8f44d567c49b1e71eca69cb106f5a823eb`
(artifact `14014835655`). The same executable, SHA-256
`6308c4dade2eba10d75c9b9646cb5301852eb3819a8e0411b09182987d80db75`,
passed all 28 SQL-type cases; report SHA-256 is
`59576650fbdcd71ae441f2479e1d7246c5ad4bce98e32bbb03a33d043a83dc89`.

The unchanged corrected-source retry (run `43385820238`, attempt 2, artifact
`14026755378`) passed all 70 comparisons and all 28 SQL-type cases. Every raw
header identifies clean `6a3e2fc7f` source and binary revision. Reassessment
again reproduced the report exactly: SHA-256
`bb7329c7eedac2c8b6700b9a8a4d0cfe13caeae90db0492c4023c56f4718113c`.
Fresh readiness/first result were 2,350.705/2,487.370 ms; restart medians were
760.545/899.407 ms. Cycle PSS growth was 1.145 against the unchanged 1.15 limit,
with peak PSS 1,474,534,400 bytes. The executable SHA-256 is
`b23fea1255e8194a2c2c3dd70799312212c68cd5d949e4554a92c51f7bd7703a`;
the SQL-type report SHA-256 is
`80cab06811d81e5761ec96614464fe56aedf562f3b3f4ff841a82fdbf0e9b2d5`.
This later pass does not identify the cause of the earlier memory-growth failure.

The unchanged installation/UI retry passed its full 26-task inventory. Managed
Tables passed in 627.15 seconds, application-build in 238.94 seconds and
application-test in 133.88 seconds. The latter includes all five isolated nominal
cases with exact output rows and refusal counts. Generated and independent SQL
still exercise the combined installed workload and retained recovery. This pass
does not establish the cause of earlier clock, lease or stalled-progress failures.

### What the checks establish

The source model checks six scoped Lean laws, 56 finite equalities, 16 typed
Table/SQL and eight complete program comparisons, four compiler refusals and
14 negative controls. Program comparisons include physical types/nullability,
source domains, fields, binding/expression identity, offsets, ordered events,
output associations and independent SQL. The laws assume the selected well-typed
physical fragment; they do not prove the Zig compiler, arbitrary programs,
atomic runtime execution, authorization, effects or liveness. Native predicate
compilation is unchanged; the new pure validator checks its admitted profile.

The installed typed fixture composes two independently named public pipelines.
It requires exact Table/Stream rows and completed/refused counts for successful,
missing and ambiguous lookups, plus rollback after a staged insertion. Builds
run offline after fetching, with relocated aliases and child targets; source
files are removed before installation. Emitted and independently authored SQL
execute in separate fresh installations, including original-token settlement
after a lost response, retained restart and current-right denial.

The original combined source-test case exceeded its 30-second budget on hosted
CI. The corrected target gives success, each of three refusals, and the second
named pipeline separate cases. Each retains the 30-second case limit and exact
counter/complete Table/Stream assertions; every refusal independently requires
both outputs to be empty. Its Python process watchdog allows 180 seconds for
five cases and joined cleanup, without extending any case or the five-minute
CLI suite budget. The default combined installation SQL remains byte-identical
to the independent oracle, SHA-256
`a31ae98fb84198ab14b4af470f7a890a981f6a66e640ce894d57c41c76eb3b4c`.
The full shared-installation and recovery schedule remains required.

Source annotations neither authenticate input nor prove an ID exists or grant
rights. There is no native definition, persisted source evidence or recovery
identity cutover. The optional runtime failure-handler extension is not claimed;
source units cover its annotation and lexical-scope obligations.

### Retained failures and limits

Development failures were corrected without changing runtime budgets or owner
guards: a relocation alias collided with a local binding; a fetch-only assertion
incorrectly expected emitted SQL; the final cross-installation Table comparison
needed explicit `ORDER BY id`; and clean core found a stale diagnostic inventory
entry. Stream ordering and exact values/counts remain checked. A development
application-build pass used a `4d0112468...-dirty` executable and is not substituted
for committed qualification.

Other failures remain distinct from those fixes:

| Attempt | Observed result and retained evidence |
| --- | --- |
| Combined ordinary/typed development installation | Metadata `Conflict` after restart; `/var/tmp/transit-server-proof-msx2ri4c` retained. The journeys now use separate ordinary and typed installations, retaining both typed pipelines together. Cause not established. |
| Accidental Debug diagnostic executable | Ordinary scenario exhausted restart attempts; `/var/tmp/transit-server-proof-529_35l6` retained. Not a ReleaseSafe pass or Debug Queue qualification. |
| Development and final local ordinary source tests | Existing `commits and refusals` case hit `TestDeadline` before the typed cases; logs `/tmp/transit-m12-next-typed-test.log` and `/tmp/transit-m12-next-application-test-final.log`. A later run completed all ten actions/two rows but returned `TestReadCleanupFailed`, in `/tmp/transit-m12-next-application-test-cases.log`. |
| Local clean storage/query, `f88c80ec8b1d` | Passed 26 tasks, then automatic flush hit the unchanged two-second `MaintenanceTimeout`, WAL recovery was required and inspection returned `HttpConnectionClosing`. Another storage lane was active; cause not established. Fixture `/var/tmp/transit-table-maintenance-df9a0o1_` and checkout `/var/tmp/transit-ci-7we8jav7` retained. |
| Local clean installation/UI, `f88c80ec8b1d` | Passed 12 tasks. Generated ordinary/typed and independent ordinary installations completed; the independent typed oracle reported zero completions/four refusals instead of one/three. Fixture `/var/tmp/transit-server-proof-sitoe3ya` retained. Read-only envelopes show both first invocations claimed one row and recorded `lease_expired`; why their leases expired is not established. |
| First hosted installation/UI, `f88c80ec8b1d` | Passed 13 tasks, including the full application-build journey, then the combined typed test reached `TestDeadline` at action 26. Corrected by the isolated case composition above. |
| Local clean installation/UI, `6a3e2fc7f` | Passed 12 tasks, then the generated typed build fixture stopped at zero completions, one refusal and a pending second attempt. Fixture `/var/tmp/transit-server-proof-tdx0t6mm` and checkout `/var/tmp/transit-ci-k329q47b` retained. Read-only envelopes include a Queue ACK `lease_expired` rejection, an aborted transaction and later missing-lookup refusal records; they do not establish the authoritative checkpoint or explain later stalled progress. |
| Focused five-case test, `6a3e2fc7f` | Success and all three refusals passed; the second named pipeline reached `TestDeadline`. Log `/tmp/transit-m12-next-five-cases-2.log`; not a full-lane pass. |
| First corrected hosted installation/UI, `6a3e2fc7f` | Passed ten tasks, then `managed-verify` input 9 failed in final-transaction settlement: native `ClockUnavailable`, surfaced as `AuthorityUnavailable`, HTTP 503 and uncertain outcome. The application fixtures were not reached. Shared classification covers unavailable trusted time and uncertain Queue time bounds; the log does not distinguish them. These owners/fixture are unchanged, and the same committed-source managed proof passed locally. |
| First corrected hosted latency gate, `6a3e2fc7f` | Completed all measurements; 69/70 comparisons passed. Cycle PSS growth was `1.1549`, above `1.15`. Two statement runs exceeded the limit (`1.1513`, `1.1549`) with lower cycle-one PSS than the earlier run. Peak PSS was 1,478,797,312 bytes, slightly below the earlier 1,479,687,168 bytes. Cause not established. Reassessment reproduced the failure exactly; the subsequent SQL-type step was skipped. |

The focused maintenance retry in the original clean checkout passed the full
proof, including concurrent writes, pressure, retained reads and Stream
compaction/restart. The later hosted storage/query lane passed all 37 tasks,
including maintenance in 71.41 seconds. Neither later pass establishes the cause
of the earlier failure. Local runs overlapped other heavy work; they do not
establish isolated performance. Failed installations were not restarted or
modified during forensic inspection. Stored envelopes are diagnostic evidence,
not a new public-runtime qualification.

| Retained failure/check record | SHA-256 | Artifact ID |
| --- | --- | --- |
| Local clean storage/query log | `3b4b7af1f341149b9c938c19355f22a24c02674260176a7f96758e753856e4c8` | Local |
| Focused maintenance retry log | `2ed2d68d03a10e22d8e6e1f292695f19ae2b07dc65533f1cd322c0566f2d1a78` | Local |
| Original local installation/UI log | `0d9650cf2f799b4689529888b081b81981b79225b77b30ee3f13d5cc4b464088` | Local |
| First hosted installation task log | `2b4cd95596f46d69b1405274ebae7ac57d9c4c97f677e84b0605ad392543284a` | `14016065625` |
| Corrected local application-build task log | `d60693dcf34d77a93c1c8f364c1a6f4b9feaa94c885096e08a5b662e583579cd` | Local |
| Corrected hosted managed Table task log | `b9a6881d544b157ca2cc0b6fa7465501fbf1a6a90fb1ecaf3d843619c8dd3470` | `14019389100` |
| Corrected hosted failed latency report | `703f660c06f0091bb2ae78219f9cae217920c5b1756354df4dd0a045dd4e42f8` | `14018929668` |

Both unchanged retries passed as attempt 2 after the remaining jobs completed;
their first-attempt failures are preserved. No clock/lease policy, authority
check, durability requirement, measurement workload or runtime budget was weakened.

## Typed-target rebase and shared SQL framing — 2026-11-11

This check asks whether the typed-target slice still composes with the shared SQL
framer and installed current-v1 runtime after rebasing onto main
`f0a112ce330b71a2f78ee0db76d08e6397dc397a` (mixed SQL transactions and Queue
DATAFLOW publication). The eleven feature commits rebased without conflicts;
range comparison preserved their patches around the upstream editor-framing
extension. A further regression checks every incomplete prefix of a nested
source `MATCH`, including partial `END MATCH`, through the same editor framer.
It must wait for the outer terminator and preserve the following SQL statement.
This is framing evidence, not source-language execution in the SQL console.

The qualification source is `1fbfacdd867d9107d19ce199508ab82c114bffa0`.
Compiler/ANTLR checks used clean `a6b66b65e32657ff1554d99b7bd198b37995bc4b`
immediately before the editor-test-only addition. Later changes update only
qualification and roadmap documentation. Current semantics remain in the
[source contract](../../../contracts/APPLICATION_SOURCE_V1.md) and
[compiler internals](../../handbook/internals/query-engine.md).

| Executed check | Result and scope |
| --- | --- |
| `just test application-compiler` and `just test application-source-grammar` | Passed owning compiler tests and all 126 independent source cases, 95 round trips and seven negative controls. |
| `just test fuze-types` | Passed the Fuze package tests including the editor/MATCH regression, 46 scalar fixtures and 610 string cases / 16,810 rows. |
| `just check contracts` | Passed all 20 contract checks against the rebased definition and generated resources. |
| `just ci clean --lane formal` | Passed all 16 tasks at `1fbfacdd867d`, including three source Lean laws, 48 finite equalities, 16 typed-action/SQL comparisons, four refusals and nine negative controls. The existing updated Queue transaction model and other formal owners also passed. |
| `just test server-sql-types` | Passed installed native, console, PostgreSQL and MySQL scalar/alias and restart cases. |
| `just test application-build` | Passed locked offline composition, source-free emitted SQL, exact typed-target rows/counts, restart and revocation. |
| `just test application-test` | Passed offline isolation, typed rows/counts, refusals, child/remote targets and failure coverage, including the existing 70-row case with its original deadline. |

Commands used pinned `nix develop`; installed checks used `.#ci-experience`.
A focused installed pass is not a completed installation/UI lane. The successful
application-test run does not identify the cause of the earlier deadline failures
or change their recorded outcomes.

The complete formal inventory, clean source identity and retained artifact hashes
were verified with the run-record verifier. Evidence is under
`.cache/ci/clean/1fbfacdd867d-transit-ci-u636c25p`; `formal.json` has SHA-256
`75b3e259e5f42814e953c33afb8e713875da99755e91aca4db057ea16857e675` and
`preparation.json` has SHA-256
`3a4093900b01f5085f56b33079de8c76d3c3c4427199d9e64af3ec7baa4d5f0e`.
The raw log `/tmp/transit-typed-rebase-clean-formal.log` has SHA-256
`7a4aa4640b3542bc3afcc07a86685572fb8fef0441635d4d3a6011c149272ca1`.
ANTLR evidence is `.cache/verification/application-source-grammar/run-cqwas8vh`.
Installed SQL-type evidence is `/tmp/transit-typed-rebase-sql-types.log` (SHA-256
`f5ebbdc64ef8d7931267936e50d1f54eb638a0387543b6b2aa68f344bb8ea1b6`).
Application-build evidence is `/tmp/transit-typed-rebase-cli-build.log`
(`79b64a8c786b9c6b576bf456e703ebe3da6d4b5a73621abf0a2f58a47cac4c54`);
application-test evidence is `/tmp/transit-typed-rebase-cli-test.log`
(`f08281c4f29029509efc3944da367470552df8539710c5dbe8bd6ee9a2266513`).
These are local evidence paths, not portable public artifacts.

Full core, storage/query and installation/UI lanes and the console-latency gate
have not been rerun after this rebase. Their earlier passes, failures and main
controls retain the exact pre-rebase sources in the
[original qualification record](#nominal-source-values-and-typed-table-targets--2026-11-11)
below. They do not qualify the new base. No budget, deadline, clock/lease guard
or authority assertion was relaxed; required runtime qualification remains
incomplete. The scoped Lean laws retain their original premises and limits.

## Nominal source values and typed Table targets — 2026-11-11

This slice implements the scope reviewed in [planning PR #442](https://github.com/spoke-sh/transit/pull/442).
The question is whether equal scalar IDs from different domains remain distinct
through module composition and exhaustive specialization, with invalid unselected
arms rejected before source-free SQL publication. Current semantics belong to the
[source contract](../../../contracts/APPLICATION_SOURCE_V1.md),
[compiler internals](../../handbook/internals/query-engine.md) and
[verification limits](../../handbook/reference/verification.md).

Implementation source is `2fbcb13351cff85f68031932fc4f0ebdcf56dd77`, based on merged
main `c3495046171f2716cd32d81484dc30203763b75e`. The clean formal run used
`93d4eeb0a57dc460a463df55b50f196a2169fdf6`; subsequent changes added three
contextual-NAME corpus cases and compiler documentation, without changing the
compiler or formal owners. Commands used the repository's pinned Nix shells.
Later commits update only qualification and roadmap documentation.
Focused checks are development evidence; committed clean runs and follow-ups
identify their source separately. Records below are local evidence, not portable
public artifacts.

| Executed check | Outcome and boundary |
| --- | --- |
| `just test application-compiler`, `just test fuze-types` | Passed owning compiler, allocation-failure and Fuze checks, including the persisted-provenance boundary. Fuze exercised 46 scalar fixtures and 610 string cases / 16,810 rows. |
| `just test application-source-grammar` | Passed 126 corpus cases, 95 formatter round trips and seven negative controls against the strict ANTLR oracle. |
| `just test application-source-types` | Passed three Lean laws, 48 finite equalities, 16 independent typed-action/SQL comparisons, four actual compiler refusals and nine negative controls. |
| SQL and application-interface grammar regressions | Passed independent AST/corpus and interface-model comparisons; these are syntax/model evidence, not installed execution. |
| `just test application-build` | Passed real offline build/check/cache, source removal before SQL execution, exact rows/counts, restart and revocation; repeated successfully in the retained clean checkout at `2fbcb13351cf`. |
| `just test application-test` | An earlier full focused run passed. Later candidate and main controls failed the existing 70-row deadline; the new typed cases passed before that failure. Those attempts remain failed, as recorded below. |
| `just check fast`, `just check contracts` | Passed all 70 fast checks and 20 contract checks. |
| Locked handbook install and `just transit-docs::check` | Passed formatting/lint, strict TypeScript, 11 content/navigation tests and production build. Dependency installation alone is not a pass. |
| `just ci clean --lane formal` | Passed all 16 tasks at `93d4eeb0a57d`, including the new source laws and existing SQL/TLA+/correspondence owners. |
| `just ci clean --lane core` | Passed all 28 tasks at `2fbcb13351cf`: full native checks, properties/simulations, package/SDK/runtime boundaries, SQL wire contracts, Station/storage/service, authorization, upgrade, callers, inspection and state. |
| `just ci clean --lane storage-query` | Passed all 36 tasks at `2fbcb13351cf`, including compiler/grammar/runner, Fuze, storage, direct transactions and workload results, Documents, queries, publication and Catalog growth/recovery. |

The Lean model covers one scalar payload per constructor and ordered typed Table
insert actions. Its premises include a typed environment, complete unique arm
coverage and explicit Table bindings. The axiom audit admits only the reviewed
`propext` and selection-specific `Quot.sound` dependencies. These results do not
prove the Zig parser/compiler, arbitrary SQL, native storage, authorization,
effects or liveness. No new temporal transition or TLA+ model is introduced.
Source domain annotations are erased after checking; direct SQL retains its
ordinary scalar semantics. Internal checked evidence is excluded from persisted
provenance, and this slice does not change the native definition or artifact schema.

An earlier development `application-test` run hit its existing 30-second deadline
in the existing 70-row case, after the new typed cases passed. The unchanged full
retry passed, with all 70 rows and terminal coverage. The original failure remains
in `/tmp/transit-typed-cli-test.log` (SHA-256
`a99e8766a9f1ff0182e3d76e1306f620e7bc4e44fd3eebe42c948a9f66077b11`);
the successful retry is `/tmp/transit-typed-cli-test-retry.log`
(`9108dc2f0c5b550db502b77bc641e84e0f02f924552958ed3dab5b3d9d06bf57`).
The exact compiled revision of that passing run was not separately captured;
it is development evidence, not a clean committed-HEAD result.
The cause was not established; neither deadline nor workload was relaxed.

The first clean installation/UI attempt at `2fbcb13351cf` passed ten tasks,
including installed SQL types, then failed `managed-tables`: an atomic application
transaction returned native `ClockUnavailable` / caller `AuthorityUnavailable`.
The original fixture remains `/var/tmp/transit-table-managed-iajefcyh`, with the
clean checkout and partial lane records at `/var/tmp/transit-ci-9txvdvdq`.
A fresh-fixture retry of the complete owning `just test managed-tables` command,
using that clone's original pinned shell/package directory, passed native recovery,
effects, cancellation and installed SQL revision/boundary checks. Its log is
`/tmp/transit-typed-managed-retry-ci-env.log` (SHA-256
`22f77b403fc19c1807ace05f5bc74b43d84cd15c09980d94adfcf43a8f4b67a7`).
The failed clean lane is not relabeled as passed. Clock-error/lease guards and
transaction limits were unchanged; a later synchronized-clock observation does
not establish the cause of the earlier refusal.
An intervening retry with a different package-cache environment was interrupted
during compilation, before fixture execution. Its log remains
`/tmp/transit-typed-managed-retry.log`; that interruption supplies no runtime pass.

A second fresh clean installation/UI attempt at the same source passed eight
tasks, including `server-sql-types`, then failed `server-scenarios`. Its foreground
`SELECT * FROM items` returned SQL `Canceled` (`57014`) while observing the
successor of a source update. The original attempt had passed this same scenario.
The second attempt overlapped other owned clean lanes; its timings are not
isolated performance qualification. No cancellation or deadline rule was changed.
The failed fixture remains `/var/tmp/transit-server-proof-wlw3k97d`; checkout and
lane records remain `/var/tmp/transit-ci-sr1l96gj`. The raw log
`/tmp/transit-typed-clean-installation-retry.log` has SHA-256
`79d6a29b8742cc9935def3214fd61ce554e0eaea4d4802b04b2a02e4dcfb18c1`.
Neither clean installation/UI attempt completed its full inventory.

Separate installation follow-ups in the original retained clean checkout passed
`migrate-lifecycle` and `application-build` at `2fbcb13351cf`. The next
`application-test` again reached the existing 30-second deadline in its 70-row
case, after 48 completed actions; the preceding new typed-target cases passed.
This attempt overlapped the core and storage lanes. The earlier complete
application-test pass remains evidence for its own run, not a pass for this
attempt. Records are in
`/var/tmp/transit-ci-9txvdvdq/src/.cache/ci/runs/installation-followups-k9okbcxp`;
`record.json` has SHA-256
`b4e34182cdcff530b9db03e77481ed1b76e9efe78d1b27127bf0bacfe765644e`.
These are owning-task follow-ups, not a completed clean installation/UI lane.

A further follow-up record passed ten tasks from `application-test-host` through
Workbench, including source declarations, direct-service faults, SQL lifetimes,
SQL/local authentication, Board inspection/query and local Station launch.
`transit-board::computations-test` then failed before Board inspection in the
same native managed application transaction at input 7, with `ClockUnavailable`
/ `AuthorityUnavailable`. Its fixture remains
`/var/tmp/transit-table-managed-board-d3bps060`. The record is
`/var/tmp/transit-ci-9txvdvdq/src/.cache/ci/runs/installation-followups-2rgq0axj/record.json`
(SHA-256 `3fd8e422d8e186f56907c376fd1ef9274a1d8beca752e36280879810b5b47d7b`).
This result supplies no completed Board-computation proof. The clock/lease guard
and original uncertain transaction outcome remain intact.

The unchanged `just test managed-tables` command also failed on merged main
`c3495046171f` in the pinned `ci-experience` shell, at the same atomic input 7
with native `ClockUnavailable` / caller `AuthorityUnavailable`. Provisioning,
preparation and recovery had passed. This establishes that the refusal is not
unique to the implementation branch; it does not identify the clock/lease cause
or supply a runtime pass. The original main fixture remains
`/var/tmp/transit-table-managed-ecz3_xuq`. Raw log
`/tmp/transit-typed-baseline-managed.log` has SHA-256
`644581dc933b26ad5e21e644a1e0bb16650b4f9f5ff1c472d73b7d5ad18991cc`.
The clean main revision and exact node/caller executable hashes are retained in
`/tmp/transit-typed-baseline-managed-identity.json`
(`0981a650094f0e224270579329e887644bc9c36ffe6d891fc8896b7a34eabcaf`).

The remaining `test::declarative-browser` follow-up passed at `2fbcb13351cf`,
including the production HTTP/WebSocket listener, origin/proxy-peer checks,
identity population/pagination, logout/restriction/expiry and watch revocation.
Its complete record and exact log hash were checked under
`/var/tmp/transit-ci-9txvdvdq/src/.cache/ci/runs/installation-followups-axsn37jg`;
`record.json` has SHA-256
`4a277f115c599702485b4584debff19b58bd39feb4dd0772e5c90bd99c22879a`.
This is the remaining owning-task result, not a complete installation/UI lane.

The unchanged 70-row `application-test` case also failed on merged main
`c3495046171f`, at the same 30-second limit after 49 actions. Its emitted suite
SQL digest (`8cdf653dc4906b080e83c4e0ca5e070baa18417516ca442e9ddc01bd09ca09c6`)
and case/source digests match the candidate failure; input digests correctly
retain distinct compiler provenance. The main CLI digest is
`28274aafb8057048bd17b4b33a0bd3c9bf3211bd7f977a567e61abb784cb1d33`.
Raw log `/tmp/transit-typed-baseline-application-test.log` has SHA-256
`e84a67997b403b7fc153bd4dbea0d90e1df4a95ebac34ef8f15b43145e6c50a2`.
The shared failure does not establish its cause, excuse a deadline, or convert
an incomplete result into a pass.

The pinned `ci-experience` console latency gate completed its full workload but
failed at both implementation and merged-main control sources:

| Source | Violations | DML-write median / budget | Refresh-read median / budget |
| --- | --- | --- | --- |
| `2fbcb13351cf` | 43 | 593 ms / 127.2 ms | 409 ms / 99.6 ms |
| `c3495046171f` | 49 | 792 ms / 127.2 ms | 527 ms / 99.6 ms |

Both retained all 15 cycles and terminal samples. These single runs establish
neither cause nor a performance comparison/pass. The task's other heavy work
was kept out of those measurement windows; unrelated user work remained running.
No budget, repetition, durability setting or required sample was changed.
Implementation report `.cache/transit-latency/gate/report.json` has SHA-256
`47e498ed8d5d32ee5fb2557b3f665d94661d882d95037f3c5d58d2e13a476d57`;
main-control report
`/var/tmp/transit-typed-baseline-c349/.cache/transit-latency/gate-main-control/report.json`
has SHA-256 `3239c847cf65784fa0af43736c27ead8be7c6b54455956f61c11b141aea0662f`.
Original `startup.jsonl` and `statements.jsonl` remain beside each report. The
console gate is unresolved and prevents a claim of completed required qualification.

Clean formal evidence is under
`.cache/ci/clean/93d4eeb0a57d-transit-ci-5gt48g_z` in the implementation worktree.
Its `formal.json` SHA-256 is
`c5f2f81a89cd35d94d722897d3d3546afaf16e38ced54f84505c2a4de651053c`;
`preparation.json` is
`ba99e2cfa655127a859e31124ba85daa63187c0ffbe91444f4869778e6971134`.
Source-grammar evidence is `.cache/verification/application-source-grammar/run-_oh1_bki`;
focused typed-law evidence is `.cache/verification/application-source-types/run-ktogwro5`.
These selected checks do not qualify all SDK/provider profiles or complete M12.
Dynamic typed results, reference-only exports, guarded admission and temporal
runtime work remain under [tracker #430](https://github.com/spoke-sh/transit/issues/430).

Clean core evidence is under `.cache/ci/clean/2fbcb13351cf-transit-ci-teke0leg`.
Its `core.json` SHA-256 is
`8e4065419fa5df44877c9a4fa77b55797856b7dd75c2b1ceb774fc7d258cef03`;
`preparation.json` is
`6bc9d2ef9f919c18fc92ffde4b244c873912663f864e05d583bd92f9f7fff48a`.
The complete task inventory and exact retained artifact hashes were independently
checked with the repository's run-record verifier. The raw log is
`/tmp/transit-typed-clean-core.log` (SHA-256
`bd7ec4f753dd67da12aa30e64bd16039bf8e21baccc70f6e2b3eb4afed30f613`).

Clean storage/query evidence is under
`.cache/ci/clean/2fbcb13351cf-transit-ci-19qe3n74`. Its `storage-query.json`
SHA-256 is `22497c1bdac88a1569298db51fb2203e85b80fb1a50d779e275ae5cd4ce6cfc5`;
`preparation.json` is
`8e4346427974fa75b1888e764b5136487c20341bea739ccacad4f4f1e764fa7c`.
The run-record verifier checked the complete inventory and exact retained artifacts.
The final Catalog task initialized all 139 resources, verified their typed values
and original receipt, and repeated readback after a forced node restart. Its
1,301 typed Catalog calls preserve the original growth/recovery workload.
The raw lane log is `/tmp/transit-typed-clean-storage.log` (SHA-256
`c3c47ef9f09d712360550b0c6d78b1c544f999b2517fa193652bc6e984f08c88`).
This completed lane does not resolve the installation/UI or console-latency gates.

## SQL Stream groups and authenticated offsets — 2026-11-03

This review unit implements M6 Batch 3's grouped progress handoff and 4a.1's
explicit Stream group binding and offset settlement. Current semantics belong to
the [SQL reference](../../handbook/reference/sql/streaming.md#consume-and-settle-an-assigned-group),
[Stream descriptor contract](../../../contracts/STREAM_V1.md#sql-assignment-and-progress-descriptors)
and [workload result contract](../../../contracts/SQL_RESULTS_V1.md#original-workload-evidence).
The initial current-v1 cutover used the shared definition
`78b1bcc56b9de85d82591f5a249df53e8c556ae8d0ad0c30c7946e9fc4260f33`.
The combined definition and its checks appear under
[integration with M8 and M12](#integration-with-m8-and-m12) below.
Generated schemas, bindings, signed requests and independent frame fixtures move
together; this record establishes no compatibility with earlier stores.

The question is whether SQL can advance an explicitly assigned group's checkpoint
using authenticated input coverage, independently of filtered output or LIMIT,
while preserving original operation recovery and current authority. The native
owner still authenticates cursors, checks retained read pins and assignment
generations, and commits offsets. SQL carries that evidence through the existing
Catalog token and result lifecycle.

Executed with the pinned Nix Zig 0.17 toolchain:

| Check and source | Outcome and boundary |
| --- | --- |
| `just ci clean --lane interfaces-sql` at `b25d9583ca04bc9a76509459e800f6e122c402e5` | All eight tasks passed: TLS, result allocations, wire gateway, sessions, integrity, history, installed Stream/Queue workloads and transactions |
| `just test::sql-log-declarations` at `b25d9583ca04bc9a76509459e800f6e122c402e5` | Installed native SQL, PostgreSQL, MySQL and console declarations, appends, consumption, group/offset settlement, claims and Queue settlement passed |
| `check::core` within the clean core attempt at `78004a1ec3f734112b4d65eb5fff39db96644508` | Passed 66 fast checks, 20 contract checks and the full native suite; the next fourteen tasks through `bindings::runtime-boundary` also passed. The lane then failed at `test::sql-wire-contracts`; this is not a completed core lane |
| `just test::sql-wire-contracts` at `ef630229d59b0128bf6ecbf4b899b48c29b3ad16` | Passed the independent wire/SCRAM oracles and owning result, protocol, client, SQL, service, host, PostgreSQL and MySQL package tests after correcting the stale coverage assertion |

The installed group test filters out input rows and limits output while checking
the exact consumed interval, including LIMIT zero and an empty filtered result.
It covers forged MAC refusal, checkpoint conflicts, explicitly released reads,
generation reassignment, revocation after buffering, and exact-token recovery
after restart and a discarded execution response. Reassignment fences buffered
and reopened grouped delivery; original operation and accepted settlement lookup
remain recoverable. Result close neither advances progress nor releases a pin.
Native progress descriptors are then settled through PostgreSQL, MySQL and the
installed console. Their command tags and row counts do not supply that proof.

Independent codec fixtures exercise full-width identifiers, optional bounds and
the 357-byte maximum progress descriptor, and reject truncated, trailing,
malformed and foreign-definition input. Native and Catalog checks retain the
original settlement after retries, record authenticated-cursor refusals durably,
and reject mismatched group authority. The SQL result checks distinguish a
disagreement between the completion cursor and its witness from an internally
consistent but incomplete result. The result-allocation task qualifies its
measured Unix/HTTP paths, not all storage or workload performance.

The first clean core attempt at `700a8ec29d4c7688bede650d3541d85258421d03`
failed three native assertions and the independent signing fixture check.
The Station signing fixture had not been regenerated; `7affa70b6` updates it.
A foreign-owner marker test wrote ASCII `x`, now equal to the first byte of the
new definition; `2692879d4` flips that byte instead, preserving the runtime's
rejection check. A Catalog test expected a thrown cursor-authentication error
where the new contract records a durable refusal; `78004a1ec` checks the refusal,
its retained position, exact retry and unchanged checkpoint. Their targeted
checks passed before the second clean core run passed the complete native suite.

That second attempt passed the first fifteen core tasks, then failed one of 28
SQL protocol tests: it changed the final cursor while leaving the newly required
progress witness unchanged. Commit `ef630229d` separately checks the resulting
conflict, missing evidence and shape-consistent incomplete coverage. The full
owning wire-contract task then passed. Neither failed lane is relabeled as a
pass. No authority, recovery, deadline, cardinality or resource assertion was
weakened.

Earlier installed development attempts before `b25d9583ca04` exposed fixture
errors in role selection, an expectation that grouped reads survive reassignment,
an active result left open before another statement, and noncanonical JSON in a
native release helper. The corrected test selects the declared role, preserves
generation fencing, closes the result and passes the binary descriptor directly
to the native helper. The failed fixtures remain under
`/var/tmp/transit-direct-sql-wire-5kt53n9f`,
`/var/tmp/transit-direct-sql-wire-mnx_i_66`,
`/var/tmp/transit-direct-sql-wire-p4tcpdwt` and
`/var/tmp/transit-direct-sql-wire-ycyyyx7_`.

Successful SQL lane records are retained under
`.cache/ci/clean/b25d9583ca04-transit-ci-tgvc14sd` in the implementation worktree.
Its raw log `/tmp/transit-m6-clean-sql.log` has SHA-256
`9ae7a3543508441c0adb2e50f20e7f814f1514f96a206e771d376c149f05618d`.
Failed core clones remain at `/var/tmp/transit-ci-e_g_zbi0` and
`/var/tmp/transit-ci-0wp2vj01`; the latter retains the completed native checkpoint
and task records. Raw logs are `/tmp/transit-m6-clean-core.log`,
`/tmp/transit-m6-clean-core-2.log` and
`/tmp/transit-m6-wire-contracts-fix.log`. These are local evidence paths, not
portable public artifacts.

The SQL lane predates merging `origin/main` at `8ffcfdd1b`; that merge changes
CI preparation, while subsequent corrections above change fixtures and tests.
Feature runtime source was unchanged between `b25d9583ca04` and `5ecb5d985`.
These results predate integration of `origin/main` at `e40d9cb26`, which adds M12
owned-progress reservations and local SQL lane coordination. The combined
definition is
`e2dd2417b40a702af82f94a32fd12e73a372a209310692f4725f7dfea8f46428`;
the earlier SQL/native results do not qualify that combined source. These are selected
component/caller checks, not whole-suite or M6 completion. Assignment management
and read release remain native; WAIT, acquisition predicates, `STREAM_SLICE`,
mixed SQL transactions and transactional Station remain separate work. Full
installation/browser, formal, Kubernetes/Substrate and performance qualification
are not supplied here. The
[preserved maintenance failure](storage.md#preserved-queue-fixture-read-only-recovery--2026-11-02)
and its original terminal-retention gate remain unresolved.

The clean `storage-query` attempt at
`ef630229d59b0128bf6ecbf4b899b48c29b3ad16` passed its first twenty targets,
including local catalog recovery (7,613.72 seconds), direct Table/KV and state/mixed
transactions, both Queue transfer paths and declaration-token recovery. Fresh
catalog fixtures passed Stream maintenance, Queue terminal retention and signed
and typed historical pin/release through physical collection and reopen. This
does not diagnose or replace the separately preserved maintenance failure.

The next target, `direct-workload-token`, exceeded its unchanged 180-second
`workload-token-prepare` deadline before execution/recovery assertions. Its fixture
`/var/tmp/transit-table-workload-token-y_259nay` contains 238 signed attempts and
238 replies; 231 native Stream cancellation calls consumed 177.417 seconds.
Preparation intentionally records 257 distinct cancellations per partition to
cross the 256-frame cold-recovery step. No cardinality or deadline was reduced.
An unchanged control at the earlier main source
`8ffcfdd1b32157a977ae2f7f93445b00967bf07b` also exceeded that deadline, with
468 attempts and 468 replies in
`/var/tmp/transit-table-workload-token-4ffsmrdn`. This reproduces a baseline setup
failure; it does not establish its cause or qualify the implementation.

The failed clean checkout remains `/var/tmp/transit-ci-a47g1xwy`. Its raw log
`/tmp/transit-m6-clean-storage.log` has SHA-256
`e05ebe6f1ed969e57ffbed7ca48d288fa728d8f535c18bb5a64f2bb105c392f2`.
The control log `/tmp/transit-m6-baseline-workload-token.log` has SHA-256
`15af2402a23c8fecd37acafbb535070d8a2a0b4c2560d661c75ae2be76f6fe4e`.
A separate continuation ran the remaining targets in that same clean source;
its per-target captures live at `/var/tmp/transit-m6-storage-rest-ef630229`.
Its `direct-workload-result` target likewise exceeded the unchanged 180-second
prepare deadline, before recovery assertions, preserving
`/var/tmp/transit-table-workload-result-hnybygv3` (410 attempts and 410 replies).
Eight continuation targets passed: direct maintenance, Catalog ABI, concurrency,
block storage, native blocks, physical collection, publication and Table query
writing. Document recovery passed stage, acceptance and checkpoint, then exceeded
its unchanged 900-second final-phase deadline; its fixture remains at
`/var/tmp/transit-document-local-5sqr94js`. Public-query provisioning failed with
`AuthorityTimeout`; its caller/node log excerpts remain in `009.log`, but its
temporary installation was cleaned by the existing harness. Neither cause is
established by this attempt.

The final Catalog aggregate passed named-resource recovery with 107 typed calls,
eight withheld staging replies, four withheld dependency replies and eleven
abrupt node replacements. Its 139-resource growth setup reported one initialized
and read resource before the caller was stopped with SIGTERM to focus remaining
qualification on the merged source. No growth assertion or its deadline had
failed before interruption. The partial fixture remains at
`/var/tmp/transit-table-resource-growth-19i0b1rp`; the capture directory above
retains `catalog-interruption.json` and the aggregate's exit-1 record. Across the
original attempt and continuation, 28 of 33 targets passed, four failed and one
was interrupted. This is not a complete storage lane or qualification of the
later merged source.

### Integration with M8 and M12

Commit `4193bd2a02fb3b63bf2b3c7e2b23c7040951350e` integrates main at
`e40d9cb264700f91c74855c62f6b559449807c24` and regenerates the shared definition
for both Stream progress and catalog-owned progress reservations. It preserves
M8's local SQL lane coordination and M12's mandatory candidate slot, original
admission lifetime and collection fences. The following checks use that combined
runtime, independently of the earlier `78b1bcc5…` results:

| Check and source | Outcome and boundary |
| --- | --- |
| `just check::contracts`, source committed as `4193bd2a0` | All 20 reflected contract and independent fixture checks passed |
| `just transit-docs::check` and documentation links at `4193bd2a0` | Source/type/tests and production site build passed; 11,335 local links across 731 files passed |
| `just ci clean --lane sdks-conformance` at `4193bd2a0` | All seven targets passed: declarations, native boundary, logical types, installed interoperability, SQL, gRPC faults and connector preparation |
| `just ci clean --lane core` at `c60781a15b4622496607531f1a677fd4ba21c019` | All 28 targets passed, including the full native suite, 45 package builds, wire contracts, SDK/runtime boundary, Station, disk storage, service, authorization, callers, inspection and state |
| `just ci clean --lane interfaces-sql` at `4193bd2a0` | TLS and result-allocation targets passed; gateway failed on an ordinary MySQL `BEGIN` authority timeout. Later targets did not run in this attempt |
| Five SQL follow-up targets in that retained clean checkout | Sessions, integrity, history, Stream/Queue workloads and transactions all passed with unchanged fixtures and deadlines. These are separate target outcomes, not a completed clean SQL lane |

The installed Stream test passed explicit groups, authenticated offsets,
filtered/limited coverage, stale group/checkpoint refusal, buffered and reopened
read fencing, current authorization and original-token recovery across native
SQL, PostgreSQL, MySQL and the console. The SQL transaction follow-up also passed
its commit, rollback, savepoint and original-outcome schedules. Unix and HTTP
result-allocation profiles reported zero allocation events in their measured
workloads; this does not qualify every Stream/storage hot path.

The gateway failure occurred at `tests/interfaces/sql_wire/faults.py:211`, after
the MySQL wire command sent plain `BEGIN`. The client reported `AuthorityTimeout`
at its unchanged 30-second limit, and the node reported an uncertain transaction
`RequestTimeout`. The returned original command token is
`2dc1212058ee889681a351e92c9ac3ff`. This is not a rejection or observed rollback;
the failed installation remains `/var/tmp/transit-direct-sql-wire-ebmqg18f`.
No cause or baseline reproduction of this particular failure is established.

The successful SDK evidence is
`.cache/ci/clean/4193bd2a02fb-transit-ci-51rsspel`. Its raw log
`/var/tmp/transit-m6-merged-sdks-conformance.log` has SHA-256
`d248d881f708914c58dfc7d23ac10250e5873e9f860d9c1fd06e1363dad2d910`.
The failed SQL clone remains `/var/tmp/transit-ci-kzc___0a`; follow-up captures are
at `/var/tmp/transit-m6-sql-rest-4193bd2a`. That capture's copied display label was
corrected to identify the gateway failure; original metadata is retained, and
source, commands, task logs and outcomes are unchanged. The combined follow-up
log `/var/tmp/transit-m6-sql-continuation.log` has SHA-256
`6ace2d9c8b60cfa0827d015891e35a9d703e7cc82c460518ac0d746ead08e6df`.

Two integrated core attempts exposed generation bookkeeping. At `4193bd2a0`,
the diagnostic inventory still quoted the definition enum after Zig formatting
normalized its spelling; `8ef262108` updates that single inventory entry. The
clean attempt at `8ef262108` then passed all 66 fast checks, all 20 contract checks
and the grammar's 686 cases/1,019 obligations, but native verification and the
independent checker rejected stale reactive signatures. Commit `c60781a15`
regenerates that fixture. The full fixture set and focused native reactive
verification passed on the corrected candidate. Remaining work in the already
failed native attempt was interrupted before starting fresh core qualification;
it is not a completed native suite or core lane. Its clone remains
`/var/tmp/transit-ci-26btqpm4`, with raw log
`/var/tmp/transit-m6-merged-core-2.log` and interruption record
`/var/tmp/transit-m6-core-2-interruption.json`. The earlier inventory failure is
retained at `/var/tmp/transit-ci-e4lkii5_`. Both corrective commits change test
records only; runtime source and the shared definition are unchanged after
`4193bd2a0`.

The fresh core lane at `c60781a15b4622496607531f1a677fd4ba21c019` completed all
28 targets in 4,705.33 seconds. Its complete native run includes the regenerated
reactive fixture. Evidence is retained at
`.cache/ci/clean/c60781a15b46-transit-ci-l8bcp82c`; raw log
`/var/tmp/transit-m6-merged-core-3.log` has SHA-256
`7f8dcd7051988b51854031d6032385b268f393dbb2df34545e312564336d79b2`.
This pass does not close the separate SQL gateway timeout, the earlier storage
failures or the remaining common-revision integration gates.

## Owned original staging and closure — 2026-11-03

The R1b original-staging implementation starts from `origin/main` at
`2f8be4bae`, including CPR1 progress ownership (#361) and the adjacent local SQL
lane fix (#362). SOR1 reserves original declaration/work identity and quota in
the existing paged client-token owner before creating bytes. Protected native
KV attachment and permanent closure prevent late head claims and payload
resurrection. Current semantics belong to [DATAFLOW_V1](../../../contracts/DATAFLOW_V1.md),
[DIRECT_TABLE_V1](../../../contracts/DIRECT_TABLE_V1.md) and the
[retention reference](../../handbook/reference/retention.md). The shared current-v1
definition is `efb0898e71235f3014fde2d4c964d133d7c86a26ea36975853e61671e46dcba8`.

Disk owner tests cover lost reservation/readiness/attachment/closure replies,
cold reopen around uncertain attachment, protected ordinary-KV rejection,
terminal CPR1 retry after original deletion, denial, permanent retained
publication and 18 closed token identities across pages with a one-page cache.
The local collection fixture uses signed JSON and typed dispatch, protecting
reserved creation during grace and retained declarations while reclaiming
closed originals. The managed caller adds a withheld pre-head attachment,
control change, exact saved-work recovery and permanent closure followed by a
new attempt. The installed SQL fixture adds 63/64/65-row successors and a
63-row wide projection that crosses the page byte budget before its row budget.
These describe test coverage; completed executions are recorded below.

The development baseline managed proof passed preparation, node replacement,
recovery, retained nonempty/empty results, incomplete-prefix refusal and current
source/output/control denial. That run preceded the final saved-work retry
refinement. The first contract check passed all 20 checks. Iterative fast-check
attempts found table-source fixture drift, diagnostic inventory drift and an
enum-formatting difference; the owning generators/formatter corrected those
artifacts. These attempts are not a clean common-revision qualification.

Executed with the pinned Nix Zig `0.17.0-dev.2267+48abf1a34` toolchain:

| Check and source | Outcome and boundary |
| --- | --- |
| Focused catalog `zig build test` filters `owned original` and `owned progress`, `e63cbabb4` | All 11 tests passed, including missing-ready-byte refusal, disk reopen, attachment fencing and terminal retry after original deletion |
| `zig build test-local-catalog -Dlocal-catalog-filter='owned original'`, implementation through `fbc648ac8` | Both signed/typed cases passed; each executed 101- and 817-step collections, reclaiming 2 and 186 allocations respectively |
| `just ci clean --check fast`, `e525714e0` | All 66 checks passed |
| `just ci clean --check fast`, `7a3fd2201` | All 66 checks passed after the saved-command fixture and malformed-head inventory correction |
| `just ci clean --check fast`, `2c511bb6c` | All 66 checks passed, including the owned runtime-directory fixture controls |
| `just ci clean --check fast`, `74e1fe2ec` | All 66 checks passed after integrating #364 and regenerating definition-bound fixtures |
| `just ci clean --check fast`, `6a729e348` | All 66 checks passed after extracting the reusable installed boundary assertions |
| `just ci clean --check fast`, `5a22f4bec` | All 66 checks passed with the focused byte-boundary helper and final implementation/test changes |
| `just check native fixtures`, `74e1fe2ec` | The complete fixture scope passed, including independent signing/source/record fixtures, Document/MIME oracles and 161 native/port codec cases |
| `just ci clean --check contracts`, `e525714e0` | All 20 checks passed |
| Typed managed proof in the retained clean installation checkout, `ec60e03d7` | Preparation, node replacement, recovery, retained complete/empty revisions, incomplete-prefix refusal and current authorization passed, including two withheld pre-head attachments |
| `just ci clean --lane sdks-conformance`, `ec60e03d7` | All seven targets passed: binding checks, native ABI, logical values, all ten public-language pairs, SQL, gRPC faults and connector preparation |

The successful clean records are local artifacts at
`.cache/ci/clean/e525714e057a-transit-ci-i1okjdpa` (contracts),
`.cache/ci/clean/7a3fd2201f3b-transit-ci-28gpbrgu` and
`.cache/ci/clean/2c511bb6c492-transit-ci-frhnp_27` and
`.cache/ci/clean/74e1fe2ec18d-transit-ci-rpseh1vc` and
`.cache/ci/clean/6a729e348e8a-transit-ci-__n7lar3` and
`.cache/ci/clean/5a22f4bec2e3-transit-ci-3vif4_9h` (fast checks), and
`.cache/ci/clean/ec60e03d70a2-transit-ci-qn4ah9wp` (SDK conformance).
`tests/runner/capture.py` verified each record's complete task inventory and
artifact hashes, and the native fixture capture at
`.cache/checks/runs/native-fixtures-by75rrrc`. Focused raw logs are
`/tmp/m12-owner-committed.log` and
`/tmp/m12-local-original-final.log`; the first clean installation attempt and
its follow-ups remain in `/var/tmp/transit-ci-obdja84d`. These paths are local
evidence, not portable published artifacts.

The first expanded managed fixture incorrectly expected a work token to remain
the next discovery result after suspend/resume, although both controls advance
the attempt epoch. The corrected fixture separately proves saved-token discovery
before controls and recovery of the abandoned token afterward. Its next run
passed preparation/recovery but incorrectly unwrapped a CPR1 record on an
original closed before attachment. The final fixture distinguishes two abandoned
originals from completed work and passed all four typed stages. Neither failed
test oracle is recorded as a passing run.

The first clean `installation-ui` attempt at `ec60e03d7` passed Board/docs,
generated Node validators, observability and server logging, then failed packaged
installation recovery. A two-second `rotate_worker` authority timeout consumed
an extra automatic restart and exhausted that fixture's restart budget. An
unchanged retry of `test::server-single-executable` in the same checkout passed
the full role-death, manager-replacement and retained-identity sequence. The
initial failure's cause is unestablished; no baseline attribution is claimed.

The subsequent direct-Table target passed. The managed target passed the typed
proof and installed revisions 1–5, replacement, suspension, empty refresh,
retained inspection, retirement and output edits. It then stopped at the new
batch-flow declaration with an unresolved accepted SQL operation, before the
63/64/65-row and byte-boundary assertions. Observing that same operation after
restarting the retained installation showed `ready`, then terminal `applied`;
the declaration was not resubmitted. Commit `0fc4d56a1` generalizes the existing
retirement settlement helper for individual boundary-test commands. It preserves
the original account, instance, operation and token and retains the existing
deadlines. The unknown result is neither rejection nor a completed boundary proof.

The later clean fast attempt at `7d6639a55` found one stale diagnostic-inventory
count after `ec60e03d7` added malformed pending-head rejection. Regenerating the
owning inventory updates that count from 27 to 28 `InvalidManagedTableRecord`
sites; it does not change a runtime mapping or certify additional proof coverage.

The clean installation rerun at `0fc4d56a1` passed its first seven targets and
all four typed managed stages. Installed managed startup then failed before
SQL admission: the node reported `NoSpaceLeft` while the shared `/tmp` filesystem
had zero free inodes. Its configured local SQL control socket was under
`/tmp/transit-1000`; the fixture's persistent data and compiler temporary files
were already under `/var/tmp`. Replaying the exact node launch for diagnosis
confirmed the error. The managed fixture now explicitly selects an owned
`XDG_RUNTIME_DIR`; its server and console share that directory across restart.
Other fixture profiles and all existing deadlines remain unchanged.

The first isolated-runtime follow-up (`2c511bb6c` fixture, unchanged `0fc4d56a1`
binaries) passed 63/64/65-row successors and retained revision metadata, then
failed the wide declaration. Its literal projection was outside the maintained
compiler's profile. Read-only EXPLAIN reproduced `UnsupportedStatement`, SHOW
found no declaration, and original-operation inspection ended at the preceding
Table creation. The fixture now projects one stored 200-byte text column into
twelve distinct aliases; bounded ten-row INSERTs populate the 63-row source.
The settlement helper also preserves the original command diagnostic when stdout
contains no unresolved-operation JSON. No accepted declaration was resubmitted.

The corrected full installed follow-up (`ab5a44a00` fixture, the same frozen
`0fc4d56a1` binaries) passed revisions 1–3 and suspend/restart/resume, then
stopped when `DELETE FROM managed_input` returned `SqlOutcomeUnknown` under
the existing deadlines. The response retained account, instance and token but
no operation ID; it establishes neither rejection nor completion. The command
was not replayed. Its capture is
`/var/tmp/transit-ci-zrdpgodr/src/.cache/ci/runs/m12-managed-private-e9unf4sv`,
and its original installation remains at `/var/tmp/transit-server-proof-jvwmlyi5`.
Commit `8a5d99c14` extracts the existing boundary assertions into
`page_boundaries(fixture)` without changing the full fixture's sequence. A first
selected-driver invocation was rejected by the repository launcher because the
driver was outside `tests`; no installation or assertion ran in that invocation.

The selected boundary run at `8a5d99c14`, using those same binaries, then failed
inside the 63/64/65-row loop when its local SQL socket disappeared and metadata
transport did not recover before the deadline. Two provisioning authority
timeouts had already consumed automatic restarts; a later node disconnection
and `rotate_worker` timeout exhausted the restart budget. The node disconnection's
cause is unestablished. This run did not reach the byte-boundary assertions and
does not qualify the full row sequence. Its capture is
`/var/tmp/transit-ci-zrdpgodr/src/.cache/ci/runs/m12-managed-boundary-0i0nyu_2`;
the installation is `/var/tmp/transit-server-proof-g2tfjj5g`.

The final selected follow-up invokes only `byte_boundary(fixture)` from
`36aea74f4`, with unchanged frozen `0fc4d56a1` binaries and a recorded driver
hash. After two provisioning retries it reached SQL readiness, then a source
INSERT returned `ReadFailed` before the dataflow declaration. Its connection
file remained valid JSON; the transport failure's cause is unestablished. The
statement was not replayed, and this is not byte-boundary execution evidence.
The capture is
`/var/tmp/transit-ci-zrdpgodr/src/.cache/ci/runs/m12-managed-byte-l6vp2oxq` and
the installation is `/var/tmp/transit-server-proof-cvhp710t`. The new byte-boundary
fixture remains unverified; the earlier successful 63/64/65-row follow-up does
not establish that separate case. No deadline, restart budget or execution
quota was increased in these follow-ups.

The `storage-query` clean attempt at `e63cbabb4` passed its first 12 targets,
through local-payload-service. The aggregate local-catalog target ran for over
80 minutes without reporting an assertion failure before deliberate interruption
to end this optional broad attempt and remove its concurrent disk work. Its test
process and then the waiting build wrapper received SIGTERM; the runner exited
143. The remaining 20 targets did not run. This is an incomplete storage lane,
not a pass or a reproduced runtime defect. The capture remains in
`/var/tmp/transit-ci-1gfhyloa`; the exact interruption is recorded locally in
`.cache/ci/m12-storage-interruption.json`. The separately completed focused
Catalog and collection cases above do not replace this aggregate.

Neither clean installation attempt completed the whole lane. In the second
attempt, the ten targets following managed Tables did not run: direct faults,
SQL lifetimes, HTTP/local SQL, Board/Board query, Station, workbench, computation
inspection and declarative browser. Separate SDK family, Chromium and reference
runtime lanes were not selected. Selected follow-ups retain their own source
and outcome rather than replacing the original failed lane records.

Retained declarations (including initialization already marked retained),
completed revisions, identity receipts and quota charges remain indefinite.
Neither 18 token identities nor 65 output rows proves the full R3a cardinality,
fairness or resource gates. The combined process-death/collector/revocation
matrix, performance measurements, persistent history consumers and final R10
common-revision qualification remain separate work.

## Catalog-owned managed progress — 2026-11-03

This slice asks whether managed computations can replace their recovery progress
and reclaim superseded payloads without losing the original accepted operation,
recreating closed work or collecting a candidate created after the collector's
cut. Current semantics belong to the [managed computation contract](../../../contracts/DATAFLOW_V1.md),
[Direct Table contract](../../../contracts/DIRECT_TABLE_V1.md) and
[retention reference](../../handbook/reference/retention.md). The shared current-v1
definition is `3981a6a977f356b8f1f1af39978b690fca425cd5926f5fb1dfa13507b5671079`;
this is a hard cutover, with no compatibility claim for older stores or requests.

Implementation `c46c1890c1d6ac0c48b83a719f37a287502ebe80` adds a durable CPR1
candidate slot to the original external-operation token. Reservation precedes
creation; readiness replaces the current payload. The collector marks only the
latest token's ready and present candidate payloads at its accepted cut. A missing
reserved candidate is legal; a missing ready record fails. Later creation uses
the backend's allocation epoch and grace fences. Catalog replay validates the
transition metadata without reopening superseded payloads. Managed work reserves
64 KiB for current/candidate records and bookkeeping; terminal settlement retains
the token's quota charge and original admission evidence.

The disk-backed catalog tests inject lost reservation and readiness replies,
recover the original identity, and verify exact retry without another publication.
They reject stale/oversized changes, generic adoption of CPR1, missing mandatory
reservation fields and current denial. A terminal record survives cold reopen;
deleting its bytes makes retry fail without recreating them. Hardening
`b0c408e2a3d92d1a5aff224dab5d9c9e6b1c33f2` also rejects transaction-owned TXR1
as an immutable external admission body, since its transaction may close that
payload's lifetime. Test `d7fd6290d` replaces an interrupted candidate using the
observed revision, preserves the previous readable record until readiness, and
rejects a delayed candidate write without creating its bytes.

The local-node collection test runs the same disk-backed schedule through JSON
and typed dispatch, with a one-page cache. It reserves a candidate without bytes,
marks the graph, creates the candidate during grace and verifies survival. Later
collections reclaim the superseded ready record, then its successor after terminal
replacement, while preserving the terminal and original admission records. These
are real mark/grace/sweep passes, not a mock reachability check.

Executed with the pinned Nix Zig `0.17.0-dev.2267+48abf1a34` toolchain:

| Check and source | Outcome and boundary |
| --- | --- |
| Focused catalog `zig build test` filters `owned progress` and `transaction record`, implementation through `d7fd6290d` | Passed disk recovery, reservation replacement, admission lifetime and transaction-candidate cases |
| `zig build test-local-catalog -Dlocal-catalog-filter='owned progress'`, `c46c1890c` | Passed both dispatch paths and all six collection passes |
| `just check::fast`, `c46c1890c` worktree | All 66 checks passed; this precedes the later fixture/hardening commits |
| `just ci clean --check contracts`, `a6bbe1f23a225d5a1af4dee56ead8a61b7541245` | All 20 checks passed |
| `just ci clean --check fast`, `cdd69c4f683ec57476f9de97e0af0a4c12cdc734` | All 66 checks passed after the admission guard, candidate-replacement test and integration of `origin/main` at `8ffcfdd1b` |
| `just ci clean --lane installation-ui`, `5c20c5ff77f2cee327394a461ad47d10e0eab0f3` | First 15 tasks passed, including managed Tables, direct SQL faults, authentication/lifetimes, Board query recovery and Station startup. Workbench failed; the final two tasks did not run in this attempt |
| Workbench retry, then computation-inspection and declarative-browser follow-ups in that retained clean checkout | All three tasks passed with unchanged fixtures and deadlines; these do not replace the failed lane result |
| `just ci clean --lane storage-query`, `cdd69c4f683ec57476f9de97e0af0a4c12cdc734` | First 12 targets passed through local-payload-service. The long local-catalog target was interrupted for diagnosis; this lane did not complete |
| Separate storage follow-ups in that retained clean checkout | 19 additional targets passed across the two captures, including the unchanged workload-token retry. Together with the initial attempt, 31 of 33 targets have passing results; local-catalog and the final catalog aggregate remain incomplete |

The first clean contract attempt at `c46c1890c` failed SQL workload-frame drift:
native fixture regeneration changed definition-bearing frame inputs. Commit
`a6bbe1f23` regenerated those frames after the native fixtures. The first clean
installation attempt at that source passed Board/docs checks, then failed Node
validator drift. Commit `5c20c5ff77f2cee327394a461ad47d10e0eab0f3` regenerated the
Node validators; neither failure is relabeled as a pass. The development collector
test also initially rejected an absent reserved candidate; the implemented
creation-epoch handling above fixes that case, and its repeated schedule passes.

The second installation attempt failed when the workbench's ordinary
`SELECT * FROM empty_metrics` returned HTTP 400 with `Conflict` / SQLSTATE
`55000`. The fresh workbench retry passed empty/metadata results, 145-row
traversal, retained placement, current denial and disk reopen. Its first failure's
cause remains unestablished; no baseline reproduction or runtime fix is claimed.
The separate computation-inspection task passed independent readers, retained
nonempty/empty metadata and read-only admission. The declarative listener task
passed callbacks, lost acknowledgements, process replacement, 81 durable
identities with bounded pagination, revocation/expiry during watches, buffered
source/policy changes, proxy admission and the documented configure helper.
These runs precede the later admission-body guard; its focused catalog evidence
is identified separately above. They do not establish a common-revision R10 pass
or execution of the separate Chromium lane.

The interrupted storage attempt passed Arrow, Fuze (610 oracle cases and
16,810 rows), spatial/source/file queries, logical Arrow (251 cases), codec/page
growth, growing service, local owner recovery and local payload service. The
local-catalog process was still active when interrupted; it had not reported an
assertion failure. Running its unchanged test binary directly with the shell's
8 MiB stack faulted in `PageCodec`; the original build runner supplies a 46 MiB
stack. That mismatched diagnostic is not a reproduction under the lane's limits.
A second direct invocation used the original 47,104 KiB stack and passed five
of 24 cases, including the signed local lifecycle and a 1,562-step collection
that reclaimed 64 allocations. Its typed counterpart completed 127 maintenance
units and remained in collection when the diagnostic was stopped. These partial
runs show progress but do not complete the local-catalog target.

The separate storage follow-up in the same clean checkout passed direct Table
projection/collation/lifetime checks, KV, state/mixed transactions, both Queue
transfer paths and declaration-token recovery. Workload-token preparation then
hit its unchanged 180-second deadline. A fresh unchanged retry passed in 28.04 s
with the long catalog diagnostic paused. That timing comparison is diagnostic,
not a causal or performance claim; the original timeout remains a failed attempt.
The subsequent workload-result, direct-maintenance and shared Catalog ABI targets
passed. The ABI exercised 231 public requests, uncertain receipts and pin/release
replies, caller/node replacement and cached/terminal revocation. Concurrency,
block storage, physical collection, Document recovery, public queries, publication
and Table query writing also passed. These are separate target outcomes, not a
completed storage lane.

The final `test::catalog` aggregate passed named-resource recovery with 107 typed
catalog calls, eight withheld staging replies, four withheld dependency replies
and eleven abrupt node replacements. Its broader 139-resource growth setup had
reported 17 initialized/read resources when the agent stopped its caller with
SIGTERM to end this selected validation pass. The aggregate returned exit 1.
No growth assertion or its 5,400-second deadline had failed before interruption;
setup completion and the subsequent before/after-restart readbacks were not
proved. Both interrupted catalog targets remain incomplete. No test deadline,
cardinality or resource budget was changed.

Local focused logs remain in `.cache/checks/m12-owned-progress/` in the
implementation worktree. Successful clean contract provenance and logs are at
`.cache/ci/clean/a6bbe1f23a22-transit-ci-uf2_gqcj`; failed clean attempts remain at
`/var/tmp/transit-ci-1ra4w46h` and `/var/tmp/transit-ci-ap405zjo`. These are local
evidence paths, not portable public artifacts.
The final clean fast record is
`.cache/ci/clean/cdd69c4f683e-transit-ci-zscfcduj`. The failed installation lane
is retained at `/var/tmp/transit-ci-bd0ntcsl`, with its failing workbench fixture
at `/var/tmp/transit-server-proof-unu08t60`. Its lane, retry and continuation logs
are `clean-installation-2.log`, `progress-workbench-retry.log` and
`progress-ui-continuation.log` in the focused evidence directory above.
The interrupted clean storage checkout is `/var/tmp/transit-ci-chskk65n`.
Its capture is `.cache/ci/runs/storage-query-5zh_7yl2`; the first follow-up is
`.cache/ci/runs/storage-followup-ols2no3q`, including the workload-token timeout.
The timeout fixture remains at `/var/tmp/transit-table-workload-token-009o9fin`.
The retry and remaining targets use `.cache/ci/runs/storage-remaining-sa4pd8qc`.
Each follow-up records source/toolchain provenance, command, per-target logs and
exit status through the shared capture helper. The diagnostic logs are
`progress-catalog-verbose.log` and `progress-catalog-verbose-matched.log` in the
focused evidence directory; neither is a completed lane record.
The final growth fixture remains at
`/var/tmp/transit-table-resource-growth-ddexcqo1`. The focused directory retains
`resource-growth-interruption.json`, both follow-up capture directories and
`progress-storage-remaining.log`, including the SIGTERM and aggregate exit.

This evidence does not establish complete Milestone 12 qualification. Generic
DFD1 declarations and original DFW1 admission records remain retained; abandoned
pre-admission work still needs an attachment/closure contract. The combined
batched-output fault matrix, fair yielding, larger-than-memory growth, performance
comparisons and history-consumer service remain open. No retention expiry,
whole-request zero-allocation, full SDK suite or provider-scale result is claimed.

## SQL Queue renewal original results — 2026-11-02

This review unit implements receipt-returning `EXTEND LEASE`. Current semantics
belong to the [SQL reference](../../handbook/reference/sql/streaming.md#renew-a-queue-lease),
[Queue contract](../../../contracts/QUEUE_V1.md#opaque-lease-descriptor-codec)
and [workload result contract](../../../contracts/SQL_RESULTS_V1.md#original-workload-evidence).
The current-v1 cutover replaces the shared definition with
`fa88766ac95f2c156474b0c97eb9eaafcccc8c13a70009e574d09397d7ba3c72`.
Generated schemas, bindings and independent signing/frame fixtures use that
definition together; this record establishes no compatibility with older stores.

The question is whether a caller can recover the exact renewed lease from the
original accepted settlement after losing execution or delivery responses,
without another renewal or sampling today's lease. Native result selection
returns one descriptor and a verified terminal position. Current claimant and
settlement authority gate disclosure, including buffered, repeated and empty
terminal delivery; this descriptor does not disclose payload or establish that
the lease is still live.

Executed with the pinned Nix Zig 0.17 toolchain:

| Check and source | Outcome and boundary |
| --- | --- |
| `just ci clean --lane interfaces-sql` at `04f994a8f7c277a89f084d8a0c4b59a37b88aef9` | All eight tasks passed: TLS, result allocations, wire gateway, sessions, integrity, history, installed Stream/Queue workloads and transactions |
| `just ci clean --lane sdks-conformance` at `4c88edb48e9039082c517756af73cace5dadde50` | All seven tasks passed: generated bindings, native boundary, logical types, installed language interoperability, SQL, gRPC faults and connector preparation |
| `check::core` within the clean core attempt at `4c88edb48e9039082c517756af73cace5dadde50` | Passed 65 fast checks, 20 contract checks and all 2,267 native tests; this completed task is not a completed core lane |
| `just ci clean --lane installation-ui` at `4c88edb48e9039082c517756af73cace5dadde50` | First seven tasks passed; `test::managed-tables` failed to compile the shared payload-result fixture because its switch omitted the new `renewal` variant. Later tasks did not run |

Raw successful lane records, command logs, metadata and preparation provenance
are retained under `.cache/ci/clean/04f994a8f7c2-transit-ci-rflfu3an` and
`.cache/ci/clean/4c88edb48e90-transit-ci-iemsk6pd` in the implementation worktree.
The completed core task and its native checkpoint are retained in
`/var/tmp/transit-ci-dbfqdbhw/src/.cache/checks`; the failed installation lane
is retained at `/var/tmp/transit-ci-68pz7nuh`. These are local evidence paths,
not portable public artifacts. The SDK preparation's first dependency fetch
timed out; the existing bounded preparation retry succeeded before checks ran.

The installed SQL workload test destroys prepared parameter/receipt buffers,
discards the first execution and fetch responses, replaces the service and
recovers the original token. Compatible ALTER, later renewal, ACK, DROP and
another replacement do not rewrite the original returned handle. Fresh
ACK/NACK/renewal with the superseded handle is fenced; changed parameters
conflict with the original token. Revocation denies buffered result and status
disclosure. Native SQL, PostgreSQL, MySQL and the installed console all consume
the one-row result; PostgreSQL emits the typed `EXTEND LEASE` completion tag.

Native tests cover the original descriptor across disk-WAL restart and an
unavailable clock, exact receipt binding, the 168-byte descriptor budget,
unchanged log tail during result delivery, and revocation after buffering
without cursor advancement. Catalog ownership/allocation-failure checks include
the frozen renewal projection. Shared result tests reject incomplete coverage,
wrong terminal counts and foreign or non-extension evidence. Independent signed
request and result-frame fixtures cover the new selection.

Earlier clean core attempts failed at reviewed Board diagnostic mappings
(`04f994a8f7c2`, `/var/tmp/transit-ci-2efp3bxh`), its matching outcome entry
(`95232fcf7`, `/var/tmp/transit-ci-zniz6zb1`), and the stale Station signing
fixture (`d35070623`, `/var/tmp/transit-ci-biivw0kr`). The last attempt passed
2,266 of 2,267 native tests; the independent signing oracle also rejected the
same fixture. Updating the reviewed mapping/outcome and regenerating the fixture
resolved those checks in the later completed core task. No assertion, deadline,
lease or resource budget was weakened. The payload-only fixture's omitted
variant is corrected in `218490476`; an unexpected renewal page now fails
explicitly rather than being interpreted as a payload row.

These completed checks predate the rebase onto `5e00b53bf` (Board computation
inspection and presentation) and do not qualify the combined branch. Active
follow-up validation belongs in the PR. This is selected component/caller
evidence, not whole-suite, provider, performance or milestone completion. The
[preserved maintenance failure](storage.md#preserved-queue-fixture-read-only-recovery--2026-11-02)
retains its original outcome and unresolved cause.

### Post-merge validation and fault-proxy cleanup — 2026-11-02

The [hosted SQL lane](https://github.com/spoke-sh/transit/actions/runs/41553991753/job/125648425947)
completed all eight tasks on `7b7595b92f7f119e02bcf1b19d5bf61855c9c7fe`.
Its Git tree, `7b4da0a171fb28b8ff62aff6af2f19a53c7d590a`, equals both the
submitted `f00b7f0b9c24` tree and merged `3df8a63daef0` tree. This supplies
combined-source SQL evidence, including the installed native/PostgreSQL/MySQL/
console renewal assertions, discarded execution/fetch responses, original
results after later settlement and DROP, and stale-handle refusal.

The same source's [storage lane](https://github.com/spoke-sh/transit/actions/runs/41553991753/job/125648425919)
passed all 33 tasks, including `test::direct-workload-result` in 45.99 seconds.
Preparation, opening, saved-position verification, lost replies and node
replacement all completed. The [core lane](https://github.com/spoke-sh/transit/actions/runs/41553991753/job/125648425954)
and [installation lane](https://github.com/spoke-sh/transit/actions/runs/41553991753/job/125648425903)
also passed, qualifying the corrected managed payload-result fixture on the
combined tree. The overall workflow still failed because SDK conformance ran
out of disk; its [separate repair and reruns](sdk.md#disposable-rust-consumer-cache-storage--2026-11-02)
preserve that failed attempt.

The local `just test::direct-workload-result` rerun at `f00b7f0b9c24` failed
in `workload-result-prepare` at its unchanged 180-second deadline. The node
recorded 257 Stream setup requests totaling 156.0 seconds before the Queue
setup prefix. It did not reach the result recovery assertions. The private
fixture `/var/tmp/transit-table-workload-result-03e2hovw` retains 336 original
signed attempts and 335 replies; the final saved Queue cancellation has no
captured reply. That absence does not establish rejection. Other builds and
disk I/O overlapped this run; it is not an isolated latency measurement or a
cause analysis of the earlier maintenance timeout.

An earlier attempt also aborted Python during daemon-thread error reporting.
Commit `e97eeb1ce4d7` makes the direct-service fault proxy join its request
handlers before fixture teardown. Real HTTP cleanup controls cover a blocked
response and an error handler, preserving the original caller timeout. Both
controls fail when the old daemon behavior is restored. The clean fast check
at that commit passed all 66 checks; it does not qualify native storage.

A further local `just test::direct-workload-result` run from clean source
`049df2aba931f8186d24f829d48fb865f58350fa`, including that cleanup fix, again
timed out during preparation at 180 seconds. It exited with the original
`TimeoutExpired` and code 1, without the interpreter abort. Its retained private
fixture `/var/tmp/transit-table-workload-result-6nj2ci9w` contains 400 signed
attempts and 400 captured proxy replies; result recovery assertions never ran.
The hosted pass does not convert either local timeout into a pass or identify
its cause. No deadline, lease, setup cardinality or resident budget was relaxed.

Local raw evidence in the implementation worktree is
`.cache/m6-resumed-workload-result.log` (SHA-256
`c640656bdcdcb016ac8113b0a4a27d88205789abb4a6d63a814e7954ece61a1c`),
`.cache/m6-proxy-negative-control.log` (SHA-256
`1e122020d3102b1b960ecfba48b6c38dc9855ab4e1d0859cceac8a2cd2e58936`), and
`.cache/ci/clean/e97eeb1ce4d7-transit-ci-99imf_j4` for automatic clean-check
records. The later timeout log is `.cache/m6-joined-workload-result.log`
(SHA-256 `65d068153926d1d9e0328289f562af116e1ad712c730aec13f40dbc11006f8ca`).
These local paths are not portable public artifacts. Local setup latency and
the separate preserved maintenance/terminal-retention gates remain unresolved.

## SQL Queue NACK settlement and recovery — 2026-11-02

This review unit starts from `ffbf2e9b12dceca856000faf15eebbc252ae580c`.
SQL runtime and workload fixture source is
`0bf1fff78abd4594f89a0a9b61f0d0eb85d17120`. The subsequent signing-fixture
correction `059e0d951` changes no runtime code; the later evidence-only commit
also leaves those binaries unchanged. Current semantics belong to the
[SQL reference](../../handbook/reference/sql/streaming.md#return-queue-work-for-retry)
and [Queue contract](../../../contracts/QUEUE_V1.md#opaque-lease-descriptor-codec).
The existing current-v1 definition remains
`c3cbdfe99cdb08a8a21cc2429783fd746b1311b096d9ca8371058e1abb037b64`:
NACK's native request, saved intent and result encodings predate this SQL binding.

The question is whether receipt-bound SQL NACK preserves the original lease,
absolute requested visibility and operation identity through preparation,
replacement and loss of the first response, while native lease, authorization,
retry and FIFO rules remain authoritative. The binder freezes an optional
nonnegative UTC timestamp at whole-millisecond precision. Omission records zero;
the native Queue owner still applies retry backoff. Renewal is not enabled.

Executed with the pinned Nix Zig 0.17 development toolchain:

| Check | Outcome and boundary |
| --- | --- |
| Fuze `zig build test -Doptimize=ReleaseSafe -Dtest-filter='NACK SQL'` | Passed typed/default visibility, whole-millisecond and nonnegative limits, NULL/type/gap refusals and parameter diagnostic location |
| Catalog `zig build test -Doptimize=ReleaseSafe -Dtest-filter='log settlement Catalog'` | Passed ACK/NACK ownership and allocation-failure checks, including frozen intent recovery after SQL/receipt buffers are overwritten |
| `just test::table-dml-sql` | Passed independent compiler comparisons, including all 23 settlement corpus cases |
| `just test::diagnostic-grammar` | Passed 680 compiler cases and all 1,013 grammar coverage obligations |
| PostgreSQL package tests | Passed the exact independent NACK completion frame after the regression first failed without the encoder arm |
| `just ci clean --lane interfaces-sql` at `0bf1fff78abd` | All eight tasks passed in an isolated clone: TLS, allocation checks, wire gateway, sessions, integrity, history, Stream/Queue workloads and transactions |
| `just ci clean --lane core` at `059e0d951d09` | All 28 tasks passed in an isolated clone, including native safety/recovery checks, all 45 standalone packages, packaged runtime/SDK boundaries, SQL wire contracts, Station, storage, service, authorization, callers, inspection and state |
| Diagnostic inventory, documentation links and `just transit-docs::check` | Passed generated inventory agreement, local links, frontend checks, types, content tests and production site build; final evidence links checked separately |

The installed workload fixture saves the complete SQL token and parameters before
dispatch, discards the first NACK response body after HTTP headers, replaces the
SQL service and recovers with that exact token. It checks original lease epoch,
expiry and definition revision after compatible ALTER; a delayed `key_fifo` head
blocks its following key member while another key progresses. A fresh settlement
with the old lease is fenced, changed parameters conflict with the original token,
and current authorization gates status and duplicate admission. After DROP and
another replacement, both status and the original token retain the original
applied outcome. Claim payload-read lifetime stays separate. PostgreSQL, MySQL
and the installed console cover NACK command completion; the console also covers
omitted visibility and absent relational counts.

The first exploratory installed attempt failed at PostgreSQL completion with
`UnsupportedWireCompletion`, after native NACK assertions had executed. The
build began before the PostgreSQL encoder fix while the working tree was still
changing. Its failure-time metadata names `0bf1fff78abd` with a clean tree, but
that is not the build source identity. Retained gateway executable SHA-256 is
`33d413914c64a1057ffbde02bb9f82ba3e9c63d2ad3c5b2ed99b64e52664dc43`.
The independent exact-frame PostgreSQL regression test failed without the encoder
arm and passed with it; completion emits `NACK` without a row count.

The failed installation remains at
`/var/tmp/transit-direct-sql-wire-e0mq32lr`. An initial observation helper refused
`WorkloadOperationRequired` because it only handles Table operations; the first
native-service observation launch failed against the stopped test proxy. Neither
is evidence of operation rejection. Reopening the retained node and configuration
service, replacing the SQL service with the next ordinary coordinator generation,
and issuing only native SQL status for original workload operation `385` confirmed
`terminal`, `applied`, `nack`, with requested visibility `4102444800000`.
No SQL was resubmitted and no durable store was initialized or reset. The service
could perform its ordinary recovery bookkeeping. All probe processes joined
without forced termination. This recovered observation does not turn the failed
exploratory fixture into a pass.

Earlier compiler corpus checks exposed two incorrect expected error categories;
the fixtures were corrected to the existing strict parser result. Grammar
coverage initially failed for an uncovered timestamp-literal alternative; an
explicit case closed that gap. Neither failure was addressed by admitting extra
syntax, weakening assertions or changing deadlines, leases or resource limits.

The first clean core attempt at `0bf1fff78abd` found stale application request
and query digests in `native-signing-v1.json`. The independent Python oracle and
native signing test both failed; the completed native run passed 2,264 of 2,265
tests. The first core task failed, so its remaining 27 lane tasks did not run.
The same Python check failed on untouched base
`ffbf2e9b12dc` in a separate detached worktree; neither its oracle nor the fixture
had been changed by NACK. `059e0d951` regenerates only those two expected digests
using the existing independent oracle, which already names the current definition.
The Python check and focused native signing test then passed. No production
signing, scope, grant or compatibility check changed.

Preparation for the failed core attempt reached the pinned-dependency fetch's
existing 120-second timeout; the runner terminated it and its second bounded
attempt succeeded in 21.122 seconds. Preparation for the corrected clean core run
succeeded on its first attempt. No dependency revision, timeout or test assertion
was changed.

Raw development logs, original-operation observation methods/results, the base
reproduction and failed-core reports are retained locally under
`.cache/verification/m6-nack-20261102/`, with a SHA-256 manifest. The failed
core checkout also remains at `/var/tmp/transit-ci-m8d3nacf`. Successful clean
reports and per-task logs are retained under:

- `.cache/ci/clean/0bf1fff78abd-transit-ci-tzll7q7w/` for SQL; `interfaces-sql.json`
  SHA-256 `397e9b0e56fa4d035ba2649b1516e5ecdd0803bc31d1fc4b0e7e8fccb0d699f3`.
- `.cache/ci/clean/059e0d951d09-transit-ci-5ave_vn9/` for core; `core.json`
  SHA-256 `a577e65b829a11bcf590ae8b1c48463127991d735fcdd82bda9eec12f6e9e132`.

Both successful lane reports record completed tasks, zero exits and clean source
identities. They qualify selected lanes, not the full CI suite.

The new SQL lost-response schedule is not power-loss or WAL fault injection.
These selected lanes do not establish an Ursula/provider qualification, a latency
baseline, or completion of M6's common-revision resource and mixed-transaction
matrix. This work adds no renewal, predicates, waits, consumer-group/offset SQL,
`STREAM_SLICE`, mixed SQL transaction participation or Station/effect cutover.

## Transaction-owned managed result candidates — 2026-11-02

Production source `9a30f1bfc910`, race-test refinement `6ff7b88095d5`
and guarded-fixture correction `353146ef2` start from `db0bb4a8f129`.
The shared current-v1 definition is
`c3cbdfe99cdb08a8a21cc2429783fd746b1311b096d9ca8371058e1abb037b64`.
The [record ownership contract](../../../contracts/DIRECT_TABLE_V1.md#durable-client-token-bindings)
and [managed query reference](../../handbook/reference/queries.md#managed-table-computations)
own current semantics. The question is whether private result candidates can be
reclaimed after abort without losing uncertain work or a completed revision.

Transaction-owned `TXR1` envelopes retain guarded result pages and manifests.
Registration precedes creation, readiness precedes commit, and frozen owners
cannot add or reconstruct records. The catalog inventory retains ownership and
retry evidence after abort; physical collection releases only payloads after
complete authoritative cleanup. Generic declaration/work records remain retained.

Executed with the pinned Nix Zig 0.17 development toolchain:

| Check | Outcome and boundary |
| --- | --- |
| Catalog package `zig build test -Dtest-filter="transaction record"` | Passed signed-request binding, disk recovery after lost reservation/readiness replies, quota refusal, read revocation, frozen-owner refusal, missing accepted bytes and graph traversal across more than one inventory leaf with one resident page |
| `TMPDIR=/var/tmp zig build test-local-catalog -Dlocal-catalog-filter="transaction owned" -Doptimize=ReleaseSafe` | Passed on local disk: 697 bounded collection steps and two confirmed reclaimed allocations. Active and committed payloads remained readable; a closed abort could not recreate its reclaimed payload. A reserved payload created after marking, during grace, survived the original cut's sweep and catalog recovery |
| Signed-service half of `just test::managed-tables` | Passed lost original stage reply, prepared-participant process replacement, atomic output, retained nonempty/empty revisions, bounded reads, early close, incomplete prefix and current source/output/control denial |
| Installed managed SQL fixture | Passed separately using the retained runtime binaries built at `6ff7b88095d5`: SQL publication/control, five complete revisions including empty successors, retained attribution after replacement/retirement/output edits, idle parking, constraint failure and checked overflow. The later fixture-only commit does not change those binaries |
| Full catalog package | All 281 tests passed in ReleaseSafe at `353146ef2`, after fixing the existing incomplete connection fixture |
| `just check::fast` | All 64 checks passed |
| `just ci::clean --check contracts` at `9a30f1bfc910` | All 20 checks passed in an isolated clone without inherited workspace build outputs; schemas, independent signatures and generated host/browser resources agree |
| Docs link check and `just transit-docs::check` | Passed local links, frontend checks, types, content tests and production site build |

An earlier development disk run also completed two collector passes, including
reclamation of the prior pass's private maintenance objects. The final fixture
moves creation into the first pass's grace interval to test the allocation race
directly. A model fixture initially omitted a Table recovery root and failed after
collection; the corrected fixture supplies both catalog and Table roots. The
physical collector schedule supplies the allocation-race evidence. An initial
baseline-labelled launch ran during in-flight edits and failed compilation; it
is not an untouched-source baseline or a performance comparison.

The first installed attempt stopped on an unresolved `CREATE DATAFLOW` outcome;
reopening its retained installation confirmed original operation `16` was terminal
and applied without resubmitting SQL. A second attempt verified revisions 1 and 2,
then stopped on `AccessDenied` during metadata observation after suspend/restart/
resume. Reopening that installation completed revision 3 and verified its five
retained/output rows; this recovery observation does not turn the interrupted
fixture into a pass. The same unmodified installed fixture passed on untouched
base `db0bb4a8f129` in a detached worktree. A final isolated run of the branch
binaries also passed. All runs used the same deadlines and assertions. The
comparison does not establish a cause for the earlier failures or a performance
baseline; the combined `just test::managed-tables` attempt remains a failed run.

The full catalog compile also exposed a pre-existing guarded-record fixture that
omitted mandatory connection audience/role fields. `353146ef2` supplies them;
the production connection contract is unchanged.

These checks exercise the existing local single-source finite Table profile.
They do not establish declaration/work-record reclamation, completed-result
expiry, the full crash/revocation/resource matrix, Ursula behavior, WAL history
consumers or incremental execution. The original result, source/output/control
read requirements and unlimited completed-revision retention remain distinct
from physical cleanup. Raw development and final logs are retained locally under
`.cache/verification/m12-owned-staging-20261101/`; they are not a full-CI claim.

## Retained managed Table revisions — 2026-11-01

Production source `c02b40bdc000954ad38bac81c1ccd44ff5309032` integrates the
R0/R1a retained-result profile with `origin/main` at `5cdb41ff5`, including M6's
workload definitions. The [query reference](../../handbook/reference/queries.md#managed-table-computations)
and [contract](../../../contracts/DATAFLOW_V1.md#retained-finite-revision-reads)
own current semantics. The integrated current-v1 definition is
`f3045bf0a5a901a74691d2cd7de06c220c4d8f57c9a8bca116dd913cb344729c`.
Schemas, bindings, independent signing/binary fixtures and browser resources were
regenerated from the combined owners. The configuration-probe crypto link fix
from development is already supplied by the merged M6 source.

The manifest and revision key share the original output/checkpoint decision;
historical rows come from immutable pages independently of later output writes.
The catalog enforces current source/output/control reads on the guarded manifest
and page formats, including raw DirectRecord reads. Staging caller-provided bytes
does not grant disclosure rights. Reader budgets, caller-owned row lifetimes,
fixed original cuts and incomplete-prefix refusal remain distinct from retention.

| Integrated-source check | Executed result |
| --- | --- |
| Protocol package, ReleaseSafe | 121/121 tests at `ea6f9f43d` |
| Clean fast checks | 61/61 at `6d9062939` |
| Clean contract checks | 20/20 at `c02b40bdc` |
| Clean signed native managed fixture | Preparation, recovery, replacement verification and interrupted-prefix phases passed at `c02b40bdc` |
| Clean installed managed SQL fixture | Retained attribution, lifecycle controls, empty revisions, restart and failure preservation passed at `c02b40bdc` |
| Public SQL grammar | 148 documentation examples, 174 SELECT comparisons and 51 extensions; zero ANTLR diagnostics at `ea6f9f43d` |

The native fixture uses a fresh clone without inherited workspace artifacts. It
reads retained nonempty and empty revisions after successors, output edits,
retirement and a second process replacement. It checks caller-owned rows across
scratch resets, missing revisions, row/byte limits, early close and a refused
second page after a delivered prefix. Source/output/control revocation denies
buffered rows, empty/repeated terminal reads and raw manifest/page reads.

The installed SQL fixture verifies fixed-revision metadata after successors,
replacement, retirement and output edits; invalid and missing revision errors;
empty successors; suspend/restart/resume, refresh and idle parking. Constraint
failure and checked SUM overflow preserve the prior output. Both fixtures ran
through `just test::managed-tables` in the fresh clone at
`/var/tmp/transit-m12-integrated-ygkvx_hc/src`; its source/command/exit manifest is
`.cache/m12-integrated-clean-managed.json`. The manifest records exit zero and
complete execution. The later inventory and negative-test fixes do not change
these runtime binaries.

The initial integrated fast check failed because Zig formatting removed an
unnecessary quoted identifier from the new definition, leaving the diagnostic
inventory stale. Commit `6d9062939` regenerates that one inventory value. The
initial protocol run passed 120/121 tests: an existing negative test replaced the
first definition character with `f`, which no longer changed the new hash.
Commit `ea6f9f43d` makes the replacement always differ; the full rerun above
passes without leaks. These commits change only inventory/test data, not runtime
behavior or wire definitions.

Commands were `zig build test -Doptimize=ReleaseSafe --summary all -j2` in the
protocol package, `just ci clean --check fast`, `just ci clean --check contracts`
and `just test::sql-grammar`, inside the pinned Nix shell. Clean-check manifests
are retained under `.cache/ci/clean/` in the implementation worktree.

Before integration, clean `sdks-conformance` at `689627622` and clean
`interfaces-sql` at `a155dc7b4` passed their complete lanes. The SDK lane includes
the installed ten-language ring. The SQL lane's first build exposed the missing
configuration-probe crypto linkage; its corrected rerun passed. These earlier
lane results do not qualify the later M6 integration. A broader clean
`installation-ui` run at `689627622` passed the managed fixtures but failed
`server-sql` after TLS trust replacement with the existing generic PostgreSQL
request failure, matching the previously recorded failure location. That lane
is not passed; its unexecuted suffix is not evidence. The later clean
`installation-ui` run at `0ba21fab3` passed the entire lane, including that SQL
case, guarded managed reads, Board, Station recovery and the browser boundary.
It does not erase the earlier failure or establish its cause; it also predates
the M6 integration. Its complete manifest is retained under
`.cache/ci/clean/0ba21fab3b0c-transit-ci-z8ab0ge9/`.

Local raw logs are under
`/home/alex/workspace/spoke-sh/transit-m12-completion-plan/.cache/`:

| Log | SHA-256 |
| --- | --- |
| `m12-integrated-clean-managed.log` | `f1bec071fd06d846a85eaacc02bbf4ee7dbca86a5d5e04fc78ffc3d179601fc3` |
| `m12-integrated-clean-managed.json` | `4c769d344e05104876b1f868fb45f618282004e22589ffdf9af9d7a142e39ec8` |
| `m12-integrated-protocol-fixed.log` | `da34acc2a74623b396c872cb39cdf58a5cc8d5ecfd898c854d008d5a7bcebc85` |
| `m12-integrated-clean-fast-fixed.log` | `9382ed0697fc9b60fb28b4ab8d706ee0b44f17770844e85e9a165242d9442ab3` |
| `m12-integrated-clean-contracts.log` | `83bf0f41e5e81cc01de00af6e8e03b90c6a45910124b8ddd3c99f6f0fb1c048e` |
| `m12-integrated-sql-grammar.log` | `71511a6e5df48d953e479617977b14425e3d1e99c907c16d4a1f7fb5bef4e370` |
| `m12-clean-sdk-conformance.log` | `1c5ad58d5216dff1f4a4779db662c1325a870d94634ff342e4ed7613034ec893` |
| `m12-clean-sql-fixed.log` | `9cf9caacae1606ef209bf0c1b4d7a83ecd80f56274118c6fcc64b5e2f75f1d20` |
| `m12-clean-guarded-installation.log` | `50ad5eef09c27a9a19352a4723ea29ac4c31cde78742e8f20bc4e15e71f20f7a` |
| `m12-clean-installation.log` | `9cbe3b7c4fac11ddc783911fff4c2cf490c7daaed3674cec268298b8e7e661a8` |

This scope does not establish abandoned-record collection, expiry/release,
historical SQL row fetching, ordered change consumers, multi-source execution,
the full lifecycle crash/growth matrix, or a zero-allocation/performance guarantee.
No complete core, storage or release qualification is claimed. R1b and the rest
of Milestone 12 remain open.

## M6 progress integration — 2026-11-01

Production code, contracts and generated consumers at
`923c0dfdc0e1160c49ca46884d35f4760aeed6c1` integrate the M6 feature branch with
`origin/main` at `f4abc3b18d9a621eb9fcb2f2c10ee72a48aa2ae1`.
The combined definition is
`22ddc953c1268d7f6a785c40860c62c727050223f8916e052f626b434974cb10`.
Managed computations and database workloads retain distinct SQL operation tags;
logical Document and compact-string changes from main remain present. Schemas,
ABI/binding resources, signing fixtures, independent binary fixtures and browser
resources were regenerated from the combined owners. All 160 package versions
and dependency pins agree.

The first conflict resolution omitted ten managed-computation grammar cases.
`afd4b772c06b93e9ebea4170df0a2416c9507453` restores those unchanged from main
before the grammar checks below. Compared with the production source above, this
changes only that corpus and roadmap prose. A documentation-only line-wrap change
was also present during later checks; its exact patch is retained with the local
manifest. These checks are not a clean installed-runtime qualification.

| Executed scope | Result |
| --- | --- |
| Native protocol, ReleaseSafe | 120/120 tests |
| SQL results / protocol / database / service / client, ReleaseSafe | 26/26, 28/28, 14/14, 12/12, 25/25 tests |
| PostgreSQL / MySQL adapters, ReleaseSafe | 22/22, 20/20 tests |
| Selected Fuze workload/compact-string tests and pinned Arrow compute tests, ReleaseSafe | 48/48 plus 93/93 tests |
| Selected Catalog workload tests, ReleaseSafe | 8/8 tests |
| Selected Queue candidate, partition and log-transaction tests, ReleaseSafe | 43/43 tests |
| Compiled generated contracts | 15/15 build steps |
| Gateway and CLI ReleaseSafe executable build | 13/13 build steps |
| Independent workload preparation oracles | 28 append, 24 consume, 21 claim, 11 settlement cases |
| Diagnostic grammar | 591 compiler cases; 872 rule/alternative/boundary obligations |
| Public SQL grammar | 148 documentation examples, 174 SELECT AST comparisons, 51 extensions; zero ANTLR diagnostics |
| Board and browser clients | Contract drift, lint, strict types and four unit suites (7, 65, 12 and 108 tests) passed |
| Fast repository checks | 61/61; 10,507 local links across 722 files |

Package checks use `zig build test -Doptimize=ReleaseSafe --summary all -j2`.
Fuze filters are `log `, `workload`, `compact` and `string vector`; Catalog filters
are `workload`, `log prepared` and `lease receipt`; storage filters are
`candidate objects`, `queue candidate persistence`, `queue partition` and
`log transaction`. The latter includes Queue transaction evaluation and decision
recovery, not just the lowercase Queue test names. Other commands are
`zig build check-contracts -j2 --summary all`,
`just test::table-dml-sql test::diagnostic-grammar test::sql-grammar`,
`just transit-board::check` and `just check fast`, within the pinned Nix shell.
The runtime build uses `zig build transit-sql-gateway transit
-Doptimize=ReleaseSafe --summary all -j2` at the restored-corpus source with the
same documentation-only delta; it compiles actual executable entry points.
It does not run an installed service profile.

The storage checks exercise the bounded reachable-candidate traversal, original
claim reads after ACK, earlier roots after disk replacement, long collated FIFO
key child directories, frozen timer-merge roots, lost replies and refusal of
missing accepted pages. The optimization skips superseded private index/bitmap
derivations; it does not delete accepted objects, change root formats, extend
leases, weaken time checks or raise resident quotas. This is recovery and staging
coverage, not a measured installed claim latency result.

Logs and the command/exit/time manifest are retained privately under
`/home/alex/workspace/spoke-sh/transit-m6-completion/.cache/qualification/`.
`integrated-artifacts.json` records each log hash and source attribution; its
SHA-256 is `fd9296e3ea6dcf41f37b85ae85e61f20c33589c5ac87f883a2ed0d8e68a29968`. Selected raw log hashes:

| Log | SHA-256 |
| --- | --- |
| `integrated-queue-candidates1.log` | `b65700b91893d65db16490a717a176902d56fb350240e86a950e71e0c62433cb` |
| `integrated-grammar1.log` | `e589252a545c6496de29c0c418ecbc3dd5842ee0288643524d214d3c554bff5e` |
| `integrated-board-check1.log` | `3f35cd5960475cea1f43db9b6a5767e1b5bd4b3d7e904ef5bbbb950fdc078e36` |
| `integrated-runtime-build1.log` | `9ec13646c0be46909741b6eed39ccbe44408b3d404301dfc0ef338ba9167dc9f` |
| `integrated-fast1.log` | `e526ffcf1e52a23b9dac4d61ba6fcd32c16bbbc3632163034a03e08c67623737` |

The earlier installed claim deadline failure below remains unresolved evidence
for its own source. Its saved operation was not resubmitted with a fresh identity.
No installed claim/receipt/ACK, complete Stream/Queue performance profile,
transactional Station runtime or Table performance gate is newly qualified by
these checks. M6 remains in progress.

## Installed SQL Queue claim and ACK fixture closure — 2026-11-01

The `sessions-log` run against clean `36559b839` (runtime source from
`0c64c4b0362e9fe54daa66388745430e9050eee0`) passes the 65-row one-second claim,
original result reopening, lease-expiry observation and first ACK. It then stops
because the shared fixture's terminal helper accepts only successful outcomes
before a duplicate-ACK case can assert its expected `lease_fenced` refusal.
The accepted work and exact binaries remain private at
`/var/tmp/transit-direct-sql-wire-v8ywpepp`. This run does not reproduce the
earlier claim deadline failure and does not retroactively close that earlier
installation's original operation.

Commit `a3722e153` lets refusal cases explicitly name their expected terminal
outcome while retaining the helper's success-only default and original-identity
polling. The next run reaches MySQL ACK, where Connector/Python 9.4.0's pure-Python
prepared cursor reports zero affected rows but retains the preceding claim's
column description (`with_rows == True`). Inspection of its installed
`execute`, `_handle_result` and `_handle_noresultset` implementations confirms
that the OK-packet path does not clear that description. The Transit adapter
already emits a command OK with zero affected rows. Failed installations remain
private; the diagnostic transcript is `/var/tmp/transit-m6-sql-log-fixture.log`.

Commit `9dda42ffd` closes the claim cursor and acknowledges its owned receipt
handles through a separate prepared cursor. It preserves the zero-row/no-result
assertion and checks that closing a result does not invalidate lease authority.
With these fixture changes and the exact frozen `36559b839` binaries, all four
installed profiles pass: declarations, append/RETURNING, positional consumption,
and Queue claim/ACK. Native, PostgreSQL, MySQL and console consumers pass, as do
32/32/1 delivery, original results after append/expiry/service replacement,
empty claims, current disclosure denial, typed parameters, binary receipts,
ACK after ALTER, duplicate refusal and original ACK after DROP/replacement.

The successful command uses the registered `tests/interfaces/sql_wire/gateway.py`
driver with `sessions-log` and the seven binaries in that retained installation's
`executables` directory. Its transcript is
`/var/tmp/transit-m6-sql-log-cursors.log`. The runtime and fixture revisions are
deliberately distinct: this is fixture closure against frozen baseline binaries,
not installed qualification of the later cache change or a complete clean lane.
Definition remains
`afac2bd84560136ca90c0683afdffb8f71d5f96568b05dd3de773ce3c5339b2a`.

## M6 clean SQL session attempt — 2026-11-01

At clean `f590f1bd0`, `just ci clean --lane interfaces-sql` passes TLS,
SQL-result allocation checks and the installed wire gateway task, then **fails**
in `sql-sessions`. The real console reports `Completion unavailable; Tab retries`
for `SET query.statement_t`, rather than inserting the expected setting name.
The editor retains its one-second assistance budget; the fixture's ten-second
display wait does not extend that request. Later lane tasks, including
`sql-log-declarations`, do not execute in this attempt. The source checkout is
`/var/tmp/transit-ci-dzf9snjn`, the installation and exact binaries remain at
`/var/tmp/transit-direct-sql-wire-z0b8g7da`, and the transcript is
`/var/tmp/transit-m6-clean-interfaces-sql.log` (SHA-256
`d9dce399beb8a5fb653c9153f63253b4d17b6d01281e82c93b648fb202da3e70`).

A diagnostic restart with the retained coordinator generation correctly refuses
`StaleGatewayCoordinator`. A subsequent diagnostic copy uses the next generation
and bypasses the disposed fixture fault proxy; startup records a new coordinator
activation, with no SQL statement resubmission. Against the retained data,
three settings assistance reads return the expected name in **573.599**, **592.831**
and **589.022 ms**, and the real console completes it within the unchanged
one-second budget. This is a narrower post-restart observation, not reproduction
of the failed sequence or a passing lane. It does not identify the original
unavailability's cause. The installation's `m6-settings-inspect-fenced.json` has
SHA-256 `475ad7c8d48304216bc1fd36b6bb3efc6186d1269dbaf010a016125a6621d2c4`;
the diagnostic transcript is `/var/tmp/transit-m6-settings-inspect-fenced.log`.

A second full clean-lane invocation at the same `f590f1bd0` source passes
`sql-sessions` in **1,046.41 s**, including the unchanged real-console completion
assertion. There is no runtime, fixture, assistance-budget or display-wait change
between these two lane attempts. The transcript is
`/var/tmp/transit-m6-clean-interfaces-sql-2.log`. This is a fresh installation's
passing session profile, not retroactive success for the retained failed attempt
or an explanation of that attempt's unavailability.

The same clean invocation also **passes `sql-log-declarations` in 303.71 s**
with runtime and fixtures both at `f590f1bd0`. All four installed profiles
(declarations, append/RETURNING, positional consumption and Queue claim/ACK)
pass across native SQL, PostgreSQL, MySQL and the real console. The 65-row claim
retains its one-second lease and original 32/32/1 result selection through append,
expiry and replacement. Empty claims, current disclosure denial, binary receipts,
ACK after ALTER, duplicate refusal and original ACK after DROP/replacement pass.
This qualifies the current claim/ACK regression with the Queue cache changes;
it does not settle the older `29fa45dcc` installation's original unknown attempt
or qualify the unfinished SQL workload verbs and Station migration.

The second invocation **completes the entire selected `interfaces-sql` lane**,
**8/8 tasks**, at clean `f590f1bd0`, including the final transaction schedules.
The owner report records `completed: true` and all task exit codes zero. Evidence
is copied to `.cache/ci/clean/f590f1bd0b91-transit-ci-h71v4n0u/`:
`interfaces-sql.meta.json` has SHA-256
`a6a8972774259f9f020d2d85d5b4f0ac5203d244f87f51376950bcfcc0f970a1`,
and `interfaces-sql.json` has SHA-256
`7305c526bccc5a4aedb9958e122f09aec91cafcfa7bbf0c54b81a458f967a201`.
Other functional checks overlap this run; the reported timings are not an
isolated performance comparison. No console retry, budget change or relaxed
assertion is introduced to obtain this pass. The earlier failed lane remains
failed evidence, with its cause unresolved by this finite successful rerun.

## Installed SQL Queue claim deadline failure — 2026-11-01

The `sessions-log` installed profile **failed** on clean source
`29fa45dcc6c0fa25cb5c8d684b70392848dea169`, with definition
`aefd38306510fc11ebfd3d6adb7c0850ba79ba12ccd4d145250a3e54b0ccdcc7`.
The original 65-row, one-second CLAIM remained ready without a terminal outcome
for the unchanged 90-second client wait. Its account operation is 299. Nine
native Queue attempts returned `ClockUnavailable`, each taking approximately
7.6–14.3 seconds. A failed observation establishes neither acceptance nor
rejection. The original SQL and token were saved before dispatch; no fresh
identity was submitted to replace them.

The failed installation remains private at
`/var/tmp/transit-direct-sql-wire-ac4wnap1`. Its node has SHA-256
`042f6f89350e89f860a786ac4aac11bc43abb4a08df13c9012247c247c160ced`;
the SQL gateway has
`1041fc506064a48e508b1f6dfcb0da97752dcac32a74f50ab78bbc31280b7614`.
The complete seven-binary manifest, driver output, original request and node/
gateway logs are copied under the restored worktree's ignored
`.cache/qualification/claim-clock-failure-20261101/`. Driver-output SHA-256 is
`8d392ac562c99def2676b3df21e1589d7e2ebad5a2a6107537a6a8e193259d80`;
the manifest is
`e5317c1c9ac225ebc76356214f523219d04ab2677a3c4d10668a50f55ca55de4`;
the node log is
`a918df27f625669d095922fa905779e58a9935e7b20ef5996288b830f340802e`.
This failure does not qualify original claim result recovery or the later
`f6b5c8…` receipt/ACK cutover.

The preceding installed build initially failed because the configuration probe
did not link its OpenSSL hashing dependency. Commit
`3324deed2ed609328a9def92e5d415916ed8b809` adds the same explicit crypto linkage
as the other installed CLI/probe artifacts. Its repeated build passed all 22
steps before this failed run. A concurrent workspace cleanup subsequently
removed the `/var/tmp` source worktrees and most earlier raw logs; committed
source survived in Git. Work resumed at
`/home/alex/workspace/spoke-sh/transit-m6-completion` on the original feature
branch. Removed logs are unavailable for fresh inspection; historical records
retain their original source attribution and do not become new qualifications.

## SQL Queue receipts and ACK — 2026-11-01

`9bb06504a6c67b38d6e98e2b5ccd9429f179a725` exposes binary `_receipt_handle`
from the original claim and admits `ACK ON QUEUE ... RECEIPT` through the shared
workload token, native settlement and original-outcome paths. The prepared helper
source was committed as `0a385d600853fd2eff73e6983a14b077d76186ca`; its production
and test trees match the main commit (only earlier qualification prose differs).
The [SQL reference](../../../docs/handbook/reference/sql/streaming.md#acknowledge-queue-work)
and [Queue contract](../../../contracts/QUEUE_V1.md) own current semantics.

The current-v1 cutover is
`f6b5c8f378a74fe653cc9d6f3e472229289cc299a62f856551962bd76e321880`, SHA-256 of
`transit.v1.queue-sql-receipts.2026-11-01`. It replaces the frozen projection
vocabulary and saved control-source validation together. Appends, consumption
and acquisition retain exact interpretation checks. Settlement/read-closure
intents may pair an older exact receipt with later preparation metadata for the
same stable object; current native authority, compatibility and lease/time checks
remain separate. Same-revision digest mismatch, future revision, foreign object,
wrong claimant, malformed receipt and missing/foreign definition refuse.

Prepared-source component checks exercise binary output ownership after projector
buffer reuse, value-owned receipt binding, old-lease/current-metadata WLI restore,
negative source substitutions, allocation failure, typed parameters and exact
frozen operation identity. The pure extension compiler checks positive duration
arithmetic against the recorded expiry, including overflow. Extension execution
remains disabled until it can return a usable updated receipt through the shared
result lifecycle. No NACK SQL, payload selector, WAIT or mixed SQL is enabled here.

| Check | Result | Log SHA-256 |
| --- | --- | --- |
| Fuze (`fuze3`) | 28 focused tests; compute dependency cached | `9fbdca3288c12fdc973211c7d56e5d58c752a350ea805f80df6ab58ecdb70648` |
| Catalog (`catalog3`) | 7 tests including allocation-failure schedules | `93cb9ae07b89551496b5825222218c5309f1870445c4541facacc43f9ea5a6cc` |
| SQL (`sql1`) | 13 tests | `17afe71653617da945e00455047f9467cdd8c7ab2e853a3bed1be458b1aa2589` |
| SQL service (`service2`) | 11 tests including receipt error mapping | `0ad32d2873ca9e7f52c4fdc902d557fa1a1d1318959d564f47f078983fab665a` |
| PostgreSQL (`postgres1`) | 17 tests | `34932527e0be2e2906b058ce46c98bea772f6a9102b963fd0e7aa6442eb042bd` |
| Protocol (`protocol1`) | 113 tests | `29008ef848f1d142a5615bbab45cade74883d0f04241a964e69aadfec602c914` |
| Reflected contracts (`contracts1`) | 15/15 build steps; schema/signing/ABI drift checks passed | `925daed517f5ebf23b244b1f6b3bd7ba130d726a36a95b2a88bebfb9ea0a68d2` |
| Diagnostic grammar (`grammar2`) | 581 cases; 853 obligations | `eabbf4c9cfa8793dc600654ce1489b47f9c7eb36aa538c281840d4204864af52` |
| Fast checks (`fast3`) | 61 checks; 159 package pins aligned | `d88d426a18347beba3a0b9f652c94cc9eba655dec9ac2e4f017a97f336a30bd4` |
| Reference/docs (`fast2`) | 139 SQL examples; 10288 links / 719 files | `5bc6d3268ef4f8911c6ba6a183752707183b0c172665019816136b145e47cfcc` |

Package checks used `zig build test -Doptimize=ReleaseSafe --summary all` in
the owning package inside the pinned `nix develop` shell. Fuze filters were
`log settlement SQL`, `workload projections` and `log claim SQL`; Catalog filters
were `log settlement Catalog` and `log claim Catalog`. Root checks used
`zig build check-contracts -j2 --summary all`, `just check fast`,
`just test::table-dml-sql`, `just test::diagnostic-grammar`,
`just test::sql-grammar` and `python3 -B tests/runner/docs.py`.

Logs use `/var/tmp/transit-m6-queue-receipts-<name>.log`. The first grammar run
passed the independent DML (44), append (28), consume (24), claim (21) and new
settlement (11) corpora, then failed because one reviewed native-grammar case used
MySQL's `?` placeholder. It was corrected to `$1`; the compiler's separate MySQL
parameter test remains. The first fast run failed the semantic-mapping manifest;
three explicit mappings and executable owner coverage were added. These failures
remain in `grammar1` and `fast1`, respectively. Prototype Fuze/Catalog builds
also failed on a shadowed local name before any tests; the corrected builds pass.

`grammar1`: `1a354da7f817b27de7f6d10ed2cbb434e6b65a5fd0d4730a9a493cd6248299b4`; `fast1`: `9956711ca9ed93d0e6802e5fddbcefd1756773f7089e69cc490bba6e24b6fa25`.
Cutover generation: `767e332627f342a8408413e42776e34347e294467aa15f70dc753be4793cc333`; extra independent fixtures: `74bd106301e39d91849f350c80f4ced72327fedf6b1c7527a3b55a7975a5cfcd`.

The installed receipt/ACK profile is registered in the existing `sessions-log`
schedule but has **not run** for this definition. It includes native, PostgreSQL,
MySQL and console receipts/ACK, original payload delivery after ACK, fresh ACK
after compatible ALTER, duplicate-ACK rejection, current status revocation, and
original ACK recovery after DROP and gateway replacement. Those are planned
checks here, not passing evidence. Earlier installed claims/consumption at
`aefd3830…` do not qualify this replacement. Native-node replacement, lost ACK
reply, expiry races, resource saturation and the common M6 revision remain open.

## Fenced Queue lease descriptor codec — 2026-11-01

`ec68e4da5d477d3bed8d191459cbdd4b31338541` adds `QueueLeaseHandle`, the allocation-free
168-byte `QLH1` encoding of an exact native lease. It requires the explicit current
definition, exact length and native lease validation. It establishes neither an
accepted claim nor current authority or liveness. SQL projection and settlement
remain unimplemented. See the [format contract](../../../contracts/QUEUE_V1.md#opaque-lease-descriptor-codec).

The isolated helper `d1875c2fe0f01d72d40c77dd17dda3e95f7649c0` passed all
**113/113 protocol tests in ReleaseSafe**, including independent fixed byte
positions, every truncated length, trailing bytes, foreign definition, invalid
epoch/domain, full-width unsigned fields and preserved expiry/fencing checks.
Its protocol package tree `bd98d2a3fc4325ad195f4e7174dd5c2176808b7f` is identical to the main implementation's
package tree. `just contract::generate` passed and left all generated declarations
unchanged: the new helper changes no existing wire/ABI or stored native request.
The current definition remains `aefd38306510fc11ebfd3d6adb7c0850ba79ba12ccd4d145250a3e54b0ccdcc7`.

| Check | Result | Log SHA-256 |
| --- | --- | --- |
| Protocol (`protocol1`) | 113/113 | `09b366342f47a93a58841f80afbd0b27232e752098030f8b8ce81321fb97ffb7` |
| Contract generation (`contract1`) | Passed; no generated drift | `4641dc2c0ffd53d35bcffec99c18e6642e10f786b4162a839657950f0bbd48c4` |
| Combined branch fast checks (`main-fast1`) | 61 passed; 159 package pins aligned | `f7dd32ab3a0bea9bc6df92867880250d96bbce91b383d60a35087a803b0e0b86` |
| Helper documentation (`docs1`) | 10103 links / 710 files | `67003f6848a3231731b1f85b573dcc195ca15ba6705b830b54a51e1baafb6723` |

Logs use `/var/tmp/transit-m6-queue-handles-<name>.log`. This qualifies the
codec and its shape/fence checks, not installed handle delivery or settlement.

### Integration with origin main

The feature branch was rebased onto `1b047eb62bfba71b7431bb7db8b4aa1c962c628c`.
All 103 existing commits were retained. Range comparison identifies only two
manual resolutions: preserving both SDK and M6 performance task registrations,
and preserving both sets of qualification history. No runtime source conflict
required a manual resolution. The rebased source `d96ebb452648e7db77959d842c08e715c66a6c9a`
passed 61 fast checks and 10284 documentation links across 719 files before the
codec addition. Installed claim qualification is building from that frozen source.
Earlier installed evidence retains its original attribution; this rebase does not
establish a new common-revision runtime, performance or whole-M6 pass.

- Range comparison SHA-256: `ab2972851d19fd609f91975c3f7a62c75afe980372b9889564fe29e5ebf80871`.
- Rebased fast log SHA-256: `558e37a80a1926239204d89762882cb5553bdd92161c08f51c1a3dae12fe0707`.
- Rebased documentation log SHA-256: `4ca7a5ca2a5cf4f484b9fbeefbe380594746ead3fdd00e4f4826b1132d42da84`.

## Partition-routed SQL Queue claims — 2026-11-01

`00244c553bbbdedf7d7e85dcd3f9260275b7d801` (clean qualification helper
`56b36f95fee321325f7b2b5cda3b0ecc25324d17`) binds SQL CLAIM to the existing
workload token and original-result runtime. A one-partition Queue permits no
selector; multiple partitions require one exact `_partition` equality. Catalog
freezes the checked acquisition maximum, duration and complete projection before
admission. It discharges that exact routing into the native target and stores no
result predicate or output limit. Native FIFO, capacity, time and authorization
remain authoritative. The current wire definition is unchanged. See the
[public profile](../../handbook/reference/sql/streaming.md#acquire-queue-work).

These are **component and compiler checks only**. The installed claim fixture
has been added but has not run on this source. This record does not qualify native
selection predicates, waits, receipt handles, SQL settlement, performance or M6
completion. Those gates remain open.

| Check | Executed result | Log SHA-256 |
| --- | --- | --- |
| Catalog claim binding, ReleaseSafe (`catalog2`) | 6/6 tests | `f891f4e513eb628e02afbd859090005f070e6c41b98c8730b0fe4157e8b743bf` |
| SQL runtime, ReleaseSafe (`sql1`) | 13/13 tests | `2b6bfa62ce0a3da382740f6806ba8ded77d6857655557aba59b3b652e5c3647b` |
| SQL service, ReleaseSafe (`service2`) | 11/11 tests | `6bccb51fb462fb5764012f6dda9d75c6cad47cd752f157de0d8b989d4cf458dc` |
| Dedicated diagnostic routing, ReleaseSafe (`diagnostic1`) | 23/23; dependency checks reused their passing cache | `f1dca6696689ca65be4b9fb3b501213f0f01afcc29c076ac896bb327daab12ab` |
| Diagnostic grammar (`grammar2`) | 571 cases / 839 parser obligations | `632ebc314b694d7aeecf1c3c39aedaa97f99d5c64d198bc708473db32ce4e6ac` |
| General grammar and public examples (`reference1`) | 174 SELECT comparisons / 32 exclusions / 42 extensions; 33 relational comparisons / 22 exclusions; 138 examples | `b2721b05d5e6f0564d8d39bfb265f900da9ea7d4444f364b0e93e26b984f81ef` |
| Repository fast checks (`fast1`) | 60 passed | `75b1734b9a8e66bc9ef80819764784f9294d6864b0bf21f130583130d01be8c0` |
| Documentation links (`docs2`) | 10100 links / 710 files | `82bd6f27961a134bb6ee6912caadadc400c996f7180662541207eb2efb547f1b` |

The package commands used `zig build test -Doptimize=ReleaseSafe --summary all`,
with Catalog filter `log claim Catalog` and Fuze filter `consumption diagnostics`.
Catalog tests include ordinary ownership and resize-disabled allocation-failure
enumeration, persisted intent restoration, complete original projection, declared
budget/default resolution and refusals before admission. The SQL/service checks
exercise their existing runtime and disclosure contracts; they do not themselves
establish an installed Queue acquisition.

`just test::table-dml-sql` passed 44 Table, 28 append, 24 consume and 20 claim
independent cases in `grammar1`. The following diagnostic grammar task failed
because the newly admitted session alternative lacked an explicit root-level
case. Adding that case preserves all earlier cases; `grammar2` passes the full
571-case inventory. No predicate or admission check was weakened.

Logs use `/var/tmp/transit-m6-claim-activation-<name>.log`. The first inventory
command used the wrong path and the first documentation command named a missing
recipe; neither executed a check. Corrected commands were
`python3 -B tests/runner/launch.py tests/interfaces/cli/diagnostic_inventory.py --record`
and `python3 -B tests/runner/docs.py`. Their failures remain distinct from passes:

- `grammar1`: missing session grammar alternative; SHA-256 `c5e2bbf0a79c7f349575a829050060a7fe90bb8d8d7576c08851a52ccc5ba498`.
- `inventory1`: wrong path; no checks executed; SHA-256 `579cfcb6f17e10827f13c93e556b0b4ff1a29c40e85f4ecb073d83c94327cd3c`.
- `docs1`: missing recipe; no checks executed; SHA-256 `660711afd1d6e5364ef8782ef6d39843516925322850161b1af14c566fb045fe`.

## Queue acquisition preparation — 2026-11-01

`0816018a75b9737e689271585bb426bd0cc608bb` adds pure `LogClaimSql.Prepared`
and shares text operands and row layout through `LogReadSql`. A bound claim
owns its projection and acquisition predicate, positive optional claim maximum,
lease duration and optional wait. LIMIT is removed from the logical output
limit. Lease epoch and attempt can be projected but cannot select work before
acquisition. Lease milliseconds retain the native unsigned 64-bit range; waits
retain their separate unsigned 32-bit range. See the [compiler contract](../../../contracts/sql/README.md).

This is **preparation evidence only**. No SQL claim was admitted, no Queue lease
was acquired, and no receipt-handle or settlement adapter was qualified. Native
selection before leasing, FIFO behavior under predicates, original selection
recovery and installed callers remain required.

| Check | Executed result | Log SHA-256 |
| --- | --- | --- |
| Focused consumption/claim compiler tests, ReleaseSafe (`fuze3`) | 28/28; 93 dependency tests reused their passing cache | `940ca1d48c3742870b15ed819a6fd160ce27bf1f8c4f4bce1d29498ef63be9e5` |
| Independent DML and diagnostic grammar (`grammar2`) | 44 Table, 28 append, 24 consume and 20 claim cases; 570 diagnostic cases / 837 grammar obligations | `f5a0d97791131141fd98181770974bc453c751138ea54a96f08c0a5dd0f6c7e3` |
| General grammar and public examples (`reference1`) | 174 PostgreSQL SELECT comparisons / 32 exclusions / 42 extensions; 33 relational comparisons / 22 exclusions; 137 examples | `da0b6a4da545d42475037cbffb81fe0a32e06920e8add421c2370f1eaa7a9e97` |
| Repository fast checks (`fast3`) | 60 passed | `a7125f2e1c61f81bede31065376a2e49ebe1780845983bd2bcb51add356f1722` |
| Reviewed diagnostic mappings including both new owners (`mappings1`) | Declared boundaries passed; SQL compilation has 166 codes and 223 owner/error pairs | `133f169101910a5db95a1533467c417909350228df0c2703b45ebe58bbe49c2a` |

Logs use `/var/tmp/transit-m6-claim-preparation-<name>.log`. The focused command
was `zig build test -Doptimize=ReleaseSafe --summary all` with filters
`log consume SQL` and `log claim SQL`. The registered
`just test::table-dml-sql test::diagnostic-grammar`, `just test::sql-grammar`,
`just check::fast` and standalone `diagnostic_mappings.py` supplied the other
checks. No wire definition or native claim format changed.

The first allocation-failure enumeration reported `NondeterministicMemoryUsage`
after the ordinary allocator path succeeded. The final test retains that normal
path and separately disables in-place arena resize while enumerating allocation
failures. The first corpus run incorrectly expected resolved column names in
the raw alias array and string tags for void union fields; its corrected oracle
uses explicit aliases and the existing tagged-field representation. It retains
independent predicate, projection, maximum and lease expectations. The first two
fast runs failed on inventory drift and the new diagnostic mappings respectively;
the mappings now explicitly include `LogClaimSql` and `LogReadSql`.

| Earlier failure | Log SHA-256 |
| --- | --- |
| `fuze1`: 120/121 tests; nondeterministic allocation-failure enumeration | `34179f395eee32b2d7ebe106ffaf87c02b6d002e68e2af0032fe5e96d1695539` |
| `fuze-direct1`: direct test run identified that harness failure | `9525e2cba27f00e2a1c3f3d0d6be0fdcdbcf74c6aa2b8d9c1311df70da7aedf3` |
| `grammar1`: independent oracle representation mismatch | `2e7b00de1b72aae76af736b2a8afc50527a6fc5a7dbc45d6e4156d47411410e6` |
| `fast1`: inventory drift | `04bfb497d27b748644b66cde4fa20eb7aeecf5781949692846e36dc146c0c2ea` |
| `fast2`: unregistered semantic mappings | `18868d8f6c4baeceb792636197d162edf7303e627e5a8cdb8f2a4ad689aabe3d` |

## Positional SQL consumption admission — 2026-11-01

`a5965727d36833e88898eeabbc7342b5e0b9b3f3` (isolated helper
`aaa7fb6804da4cc3444b94fe115e64038651b236`) admits positional CONSUME through
the existing workload runtime. Preparation describes a typed row schema;
acceptance freezes one native read, predicate and nullable LIMIT. Native SQL
requires a caller token, while wire execution admits one identity and opens its
original result. The current definition remains
`aefd38306510fc11ebfd3d6adb7c0850ba79ba12ccd4d145250a3e54b0ccdcc7`.
See the [public consumption profile](../../handbook/reference/sql/streaming.md#consume-a-finite-stream-cut).

The checks below establish component, compiler and documentation behavior.
They do not qualify installed consumption, named groups, WAIT, SQL offset
settlement, performance or whole-M6 completion. The new installed fixture's
source alone is not execution evidence.

| Check | Result | Log SHA-256 |
| --- | --- | --- |
| Shared SQL runtime, ReleaseSafe (`sql1`) | 13/13 tests | `266422f20cfb0ef28c450205d7668ed9864ff71f90f0420ff2b63b500753bf51` |
| Shared SQL service, ReleaseSafe (`service1`) | 11/11 tests | `3333beb04dd3d22f8b0645c28b4cb929be5587682772ac1508d8de0697acf895` |
| Dedicated consumption diagnostic and dependency checks, ReleaseSafe (`diagnostic1`) | 116/116 tests | `b9de6f24f64fd8a9c08328368a1ece01bb2d505d45801772e5f8b82a4b630b6d` |
| Independent compiler and diagnostic grammar (`grammar2`) | 44 Table, 28 append, 24 consume cases; 548 diagnostic cases / 824 grammar obligations | `f901791289a39278a73ef5b6a5fdd1b94f62b9795b84729ceb32250d5563bf81` |
| General grammar and public examples (`reference1`) | 174 PostgreSQL SELECT comparisons, 32 exclusions, 42 extensions; 33 relational comparisons / 22 exclusions; 137 examples | `da0b6a4da545d42475037cbffb81fe0a32e06920e8add421c2370f1eaa7a9e97` |
| Repository fast checks (`fast1`) | 60 passed | `2f947260f807f00b2f456fe6eb0adf0801a34d5e11f3732038fe17c6d3f45f6d` |

Logs use `/var/tmp/transit-m6-consume-activation-<name>.log`. Package commands
used `zig build test -Doptimize=ReleaseSafe --summary all`; Fuze selected
`consumption diagnostics` and includes 93 dependency checks. Repeating that
focused command on the final clean helper source reused its passing cache
(`diagnostic2`, SHA-256
`2fdbcdd2c7f735afcf6452ae0475b0acdb36426a7f3a5cd01c0debe595b46a97`).
The registered `just test::table-dml-sql test::diagnostic-grammar` tasks run the
DML compiler in ReleaseSafe and the diagnostic consumer in its default mode.
`just test::sql-grammar` and `just check::fast` own the remaining checks.
An earlier combined build named a nonexistent `test-diagnostic-grammar` target;
it executed no checks and failed (`grammar1`, SHA-256
`c01ab9f1e20c361a7c570e121c209a227125d23742339370582e80652f0f1c92`).

### Installed positional consumption

The installed `sessions-log` profile passes using clean runtime binaries from
`b23bdbd25853f2517695bc8f418a471b18fccd4b` and the corrected independent driver
`5c0922652968f44c221b572294eed6bdcbd0ca91`. The wrapper checks that their only
source difference is `tests/interfaces/sql_sessions/consumes.py`, that the worktree
is clean throughout the run, and that all seven binary hashes match the recorded
clean build. This is explicit binary/driver attribution, not a claim that the
console was rebuilt at the driver's revision. The definition is unchanged.

The registered fixture passes native SQL, PostgreSQL prepared execution, MySQL
prepared execution and the real console. It checks 65 rows in 32/32/1 batches;
a three-row filtered result with native coverage `[2,8)` inside the original
`[2,65)` cut; filtered-empty exhaustion; LIMIT 0; exhaustion below LIMIT; an
empty tail; exact partition routing; typed parameters; and current authorization
for buffered, partial-limit and empty terminal results. It saves the original
SQL/token before dispatch, appends another row, replaces the SQL gateway, then
checks status, same-token submission and result reopening against the unchanged
original cut. A changed statement cannot reuse the token. Declaration and append
regressions also pass in this run.

The final runtime build used
`zig build test-sql-wire-build -Doptimize=ReleaseSafe --summary all -j2` in the
SQL-wire development shell: **22/22 steps passed**. The installed command invoked
`tests/interfaces/sql_wire/gateway.py` with the seven recorded binaries and
`sessions-log`. Runtime/service replacement is exercised; this profile does not
kill the native node, drop a consumption reply, qualify provider replacement,
named groups, WAIT, SQL offset settlement or performance. No deadlines or budgets
were raised. Later branch work still requires its own combined-source checks.

| Binary | Bytes | SHA-256 |
| --- | --- | --- |
| `transit-node` | 108343112 | `c9fb48322076851cf1f746e24643f449827371814409751ab2b0cfd99fc7fd24` |
| `transit-sql-catalog-proof` | 29885792 | `4a81e3b0b073c4ec3a6dcffe157631f4463d5eb774b66b2f3caa81939977053a` |
| `transit-sql-gateway-proof` | 50326064 | `28f3412df8faab7c3c9990e633e94ec4af6d63c4f92891a40ed8a98a867da124` |
| `transit-query-host` | 35453560 | `5a95d4be899d64b1197899be9728ecb472220f8562f67f0ac3c2a125be88f09e` |
| `transit-sql-gateway` | 46518544 | `4d33147a6aa86c1e4a5fa53d00f9718e113d83afae9e63d533a27a3977fc217e` |
| `transit-configuration-probe` | 28566496 | `774833c5603cfcec5e8b678dc5bbf059c440c3515978d8114aafe018f9826ffc` |
| `transit` | 131892176 | `5af5e27c762c0853e7de31adf44a91a5d4983ac7b83c8515c2b28fbd734585f6` |

| Run | Result | Log SHA-256 |
| --- | --- | --- |
| `build2` | 22/22, clean `15f1ef4db` | `f54930622381ec2b134f1737eb8b977399f8fcf1c47b0005e696ce3ebcf822c1` |
| `build3` | 22/22, clean runtime source above | `d617b1f443c7e11f2bd77b09bac108778d77bb8e884bc75ab000227bda542b57` |
| `installed1` | FAILED: operation envelope incorrectly expected nullable counts | `4d754b2942da6349831ba7dc5188252c8974c12a7bd78aac0803c87c35b15f39` |
| `installed2` | FAILED: fixture addressed workload outside the observation data basis | `a973939e6e7f77a4d7c4df936f6bb1bfebdcb9b8c7d2f3e9b8d72abcb791b886` |
| `installed3` | PASS: declarations, appends and positional consumption | `8291b3ccb91e168e05afd23e70a4843755827ecf24be6442d3a997c3702aff32` |

The first two installed failures were independent fixture-shape mistakes, not
passed runs. Session operation envelopes use zero placeholders where shared
completion counts are inapplicable; workload observation lives under `data`.
The corrected assertions retain the original semantic requirements. Their
installations remain private at `/var/tmp/transit-direct-sql-wire-0tqestip` and
`/var/tmp/transit-direct-sql-wire-bm38yts7`; no uncertain write was submitted as
fresh work. The successful installation was removed by the harness only after
all assertions and cleanup completed.

## Bounded consumption results and authenticated intervals — 2026-11-01

The local implementation committed as `02acf0253867858ff460c8259a6569d5f60d9a80` replaces the current v1
definition with `aefd38306510fc11ebfd3d6adb7c0850ba79ba12ccd4d145250a3e54b0ccdcc7`
(`transit.v1.bounded-stream-progress.2026-11-01`). Native offset requests,
stored outcomes and transaction actions carry either an exhausted cursor or two
authenticated boundaries from the same retained Stream read. Independently signed
Python fixtures exercise both boundaries. A completed interval does not relabel
the original read as exhausted. See the [Stream contract](../../../contracts/STREAM_V1.md#finite-read-coverage).

Disk-backed storage checks execute prefix and suffix settlement, a lost append
reply followed by owner/WAL/object-store reopen, original receipt recovery,
forged MACs and row counts, checkpoint conflicts, generation fencing, read
release and revocation. Timestamp-filtered sealed reads settle an interval with
zero returned rows and subsequent intervals with exact count differences.
Catalog checks retain an interval proof through lost transaction admission,
prepare and authority-key rotation; original-result checks exercise saved
interval handoff and reject a response larger than a lowered page budget.

SQL result reading now lowers each native page budget to the remaining frozen
logical limit. Checks cover LIMIT 0, a partial filtered prefix, exhaustion before
the limit, repeated completion, original-position retry, owned buffered cells
and current disclosure checks. The shared codecs preserve a partial native
cursor when the logical result reaches its explicit limit; missing or unsatisfied
limits cannot establish completion. Append and Queue claim projections still
refuse output limits. See the [result contract](../../../contracts/SQL_RESULTS_V1.md#original-workload-evidence).

All Zig checks below used ReleaseSafe in the isolated implementation worktree.
These are component and disk-owner results, **not an installed SQL CONSUME,
provider-replacement, performance or whole-M6 qualification**. SQL consumption
admission, named group binding, waits and SQL offset settlement remain open.
The initial component run did not include an installed fault profile. Subsequent
installed results on this definition are recorded below.

| Check | Result | Log SHA-256 |
| --- | --- | --- |
| Storage: Stream reads, interval settlement and transaction actions (`storage1`) | 39/39 | `57ceb12fb25fba59a106b04697ba3ff9a372edcb6aac1c745113f13af969de67` |
| Native protocol and neutral fixtures (`protocol2`) | 112/112 | `b3e51f84fea6b26d7d90ea80866ee7836e3daf8138066339dc4b825b6f618c52` |
| Catalog original results and transactional interval settlement (`catalog3`) | 6/6 | `4a071053d0babaec19fcb0424ba4cb7b233d587919348704014fc701000021d7` |
| SQL runtime, bounded reader and recovery (`sql1`) | 13/13 | `fbc916d19ce098d2ab9d0b9af088877beafc852ae5110313508d07405f8c8a35` |
| SQL framing, including independent partial and zero-limit frames (`sql-protocol3`) | 25/25 | `7e28b220af4d6721d9d14c5d27b4b310dc7d7c282be5aa8db873bef014bbe6e0` |
| Shared result semantics (`results1`) | 26/26 | `42ff1c25cca785440b6463601e2502e8be4ca8db51821c45b869e03ee6eb439f` |
| Shared SQL client (`sql-client1`) | 25/25 | `67dab27625ddf385b0aece41b04bcaabe0b73874d0bd68cc688179b6a3e567fe` |
| Fuze workload projection selection and dependency tests (`fuze1`) | 116/116 | `d7e7833e1f79b00abc01925098d3423faaabe137f2905d531ebc24624c7b2d73` |
| Local Stream control reserve and revocation (`backend1`) | 2/2 | `5880450c5bb77e27367f62ec1b5c2d89c18378f243283ae0863edeaa56d40bd6` |
| Repository fast checks (`fast2`) | 60 passed | `7d5836ff600dbe633557d8dc21ba737b3a8ca3da0170609cea2665ee5377be84` |
| Documentation links (`docs1`) | 10085 links / 710 files | `258f159d53af8c010aff699250705f457efd7fdea7ed66c348e3b1b5e64c0a19` |

Logs use `/var/tmp/transit-m6-stream-progress-<name>.log`. Package commands were
`zig build test -Doptimize=ReleaseSafe --summary all`; storage selected
`stream ` and `log transaction actions`, Catalog selected `workload result` and
`transaction log statements retain exact offset`, Fuze selected
`workload projections`, and the local backend selected `direct Stream settlement`.
The Fuze total includes 93 dependency tests. The remaining rows used their full
owning package test target, `just check::fast`, and `python3 -B tests/runner/docs.py`.

Contract, ABI, browser, signing and neutral fixture regeneration completed,
including the remaining Table/codec/relational fixtures and diagnostic inventory.
Version verification reports 158 aligned packages/pins. The initial generation
attempts failed compilation on shadowed identifiers; the final generator run
succeeded. An independent frame check then found an observation field-order
mismatch in the Python fixture generator, after an earlier test-loop compilation
failure. Correcting that generator produced the passing 25-test frame run above.
The runtime fingerprint check was preserved. An initial fast-check invocation
named a nonexistent recipe and ran no checks; the correct task subsequently
passed all 60. These earlier failures remain failures:

| Preparation log | Outcome | SHA-256 |
| --- | --- | --- |
| `cutover1` | Failed: shadowed progress identifiers | `7cfabf8bc3ddc1c7ca433b67ce8e4977a41fc32a908e69db135b434249407a04` |
| `cutover2` | Failed: shadowed page row budget | `f43c5d677f569171c4e599a8d01948fb0f47ddf567519a613ab0cc5418dc52d0` |
| `cutover3` | Regeneration passed | `658554bab56821545ca73e1fda733aa015a18949d9166f5e8b396150e6a974b1` |
| `extra-fixtures1` | Remaining fixture generation passed | `1df3838fd4ecc44f9f774d8fccee5bea788ca49fcea1c06dc19488117ab4a40f` |
| `sql-protocol1` | Failed compilation: inline-loop control flow | `a322053342a21912d986a9f1e30263e12a12bbe4cc5684db6295054051805d0c` |
| `sql-protocol2` | Failed: 24/25 tests; independent observation fingerprint differed | `4883c6b5dd1c65faee100a3de22527feb251933252daa8f54825959daf0ff7c5` |
| `sql-fixtures2` | Corrected SQL fixtures regenerated | `2b28b1d1e8b555d44700aeabc435f67bc2665072b179188c553f13324e99bdfa` |
| `fast1` | Not executed: nonexistent recipe | `471e061e3d622eee604515633b2e4eb16df1f5cb9eda540bf64a54864d8ad76d` |

### Installed original results and partial settlement

Three ReleaseSafe installed profiles subsequently passed with the same current
definition and pinned toolchain (`flake.lock` SHA-256
`865faed173c5a710f77c231ce13c427bfe9eeaf3900e7edc7fa7e9d6233b1264`).
Each source was clean. No other agent-owned heavy build overlapped its running
fault schedule. These profiles qualify their recorded operations; they do not
establish SQL CONSUME text admission or latency budgets.

| Installed profile / clean source | Executed result | Log SHA-256 |
| --- | --- | --- |
| `test-sql-gateway`, `02acf0253867858ff460c8259a6569d5f60d9a80` | 9/9 steps; 1,425 requests; five saved workloads, 116 rows in eight batches, original identities and five revoked terminal disclosures; two workload process deaths and two committed-reply timeout replacements | `39127b4e805c9dccea1cce407d6d2afbc48c82866229ab358abe6ebf2bcb6229` |
| `test-direct-table-service -- workload-result`, `33fbfb96462ac99dbb0b1f7ea4a1c5dffe61a8fc` | 8/8 steps; 595 requests; lost claim/open/page replies, 257 replay records per partition, SIGKILL/restarts, saved positions, original payloads, finite reads, expired claim evidence and complete empty results | `afbf62841fa10919c84d11d3c16d604d0870fe1209d69014225c2ed7aa9f93bb` |
| `test-direct-table-service -- mixed-transaction`, `a7b432a13d5d37675d97728818f72c16324889aa` | 8/8 steps; 86 requests; two lost replies and SIGKILL/restarts; one common decision publishes Table/KV changes, Queue ACK/enqueue, Stream append and settlement of the first of two input rows; the remaining input is readable at the original cut | `984e90d2b29d373681868da3a3b0f3bc8c437f31bf9831320958c86db019b63b` |

Commands used `nix develop --option eval-cache false -c zig build <target>
-Doptimize=ReleaseSafe --summary all`, followed by the listed profile argument
where present. Logs are `/var/tmp/transit-m6-stream-progress-installed1.log`,
`native-installed2.log` and `mixed-installed1.log` under the same prefix.
The SQL profile observed zero settled-idle upstream requests and zero Station
sends/turns. Its consumption results originate from the native workload API;
they do not prove SQL logical LIMIT admission. The native original-result
profile has no group settlement. The mixed profile supplies the installed
authenticated-interval proof, including the retained unread suffix, without
changing its lease, timeout or operation identities.

All three runs used `transit-node` SHA-256
`1419e8da2e524e126f9e708efb1801bfe73a28a88a15b60d61072f2dd7b41ee5`.
The SQL gateway proof hash was
`2489159adc67a45f77d01f6b39ad11e7ccb3a4c691558e752627d7ea871445dc`;
the native original-result and mixed proof hashes were respectively
`7345209381b992f052165f6c76a7e7b4a48db7c8096dff1b18a935e7e3c31246`
and `8b3bbc080bda302242d1a5f115dcf94ddb8cf6693379d66bb102b5212bcbc7fd`.

The first native installed build on `02acf0253` failed before executing the
profile: a test caller incorrectly put the page row budget in its saved
delivery descriptor. `33fbfb964` removes that field while retaining it on page
requests. The failed build remains failed (5/8 steps), with log
`/var/tmp/transit-m6-stream-progress-native-installed1.log`, SHA-256
`ae59671ef27f8c3d9bec7dd8dc15945171af3e41aa3f3321562b94672322dbb5`.

### Positional Catalog preparation

`b3300394e73bb864c8f8e69b43caf7fc70c5a830` adds pure positional consumption
binding. Five focused Catalog tests pass, including allocation failures,
owned bound values, Boolean routing, preserved predicates and explicit refusal
of unsupported group/wait or ambiguous partition bindings. Fast checks pass
60/60. This is preparation evidence, not SQL activation or an installed profile.
Logs `/var/tmp/transit-m6-consume-binding-catalog1.log` and `fast1.log` under
the same prefix have SHA-256
`9dfdc679b03bb23d329379ab294124e4e147a6ab204207a1ad21a95e1acf3af2`
and `891986041d20bc1045633916633ccda861c8d9f06bdd9c2371f4e40aaaa915e4`.

## Typed consumption preparation — 2026-11-01

The local source committed as `9c48a5726698bcf5920a8db7cf3d23799407e6f7`
(helper `1aa3eb0ae7e8e70eb885bedcddc341de1bf367e2`) adds pure
`LogConsumeSql.Prepared` and shared row-header/schema-layout helpers. Focused
ReleaseSafe checks pass **76/76 tests**, including existing logical/append
coverage, allocation failures, template-independent bound ownership, collation,
parameter conflicts/gaps, NULL metadata, duration bounds and original compiler
diagnostics. A star projection excludes metadata used only by a predicate.

The registered DML compiler driver passes its **44** existing Table cases,
**28** append cases and **24** new consumption cases. The consumption oracle
uses independently specified layouts, aliases, limits and predicate outcomes
over five rows, including case-insensitive text and NULL. Diagnostic grammar
passes **547 compiler cases / 822 coverage obligations**. Ordinary grammar
passes 174 PostgreSQL SELECT comparisons, 32 exclusions, 42 extensions and
136 documentation examples, plus 33 relational comparisons and 22 exclusions.
Fast checks pass **60/60**. The current native definition is unchanged.

The first focused compile failed in a new test that omitted the required
predicate-failure output pointer; the test and independent driver now supply it.
The first corpus run found that COUNT in a consumption row header produced an
imprecise syntax diagnostic. The dedicated header now explicitly refuses
aggregates. A subsequent diagnostic run found that generic SELECT failure
routing replaced a consumption compiler cause with `unsupported_statement`.
The new dedicated diagnostic projection preserves the actual cause, location,
binding facts and `not_submitted` outcome without reparsing through SELECT.

| Local log | SHA-256 |
| --- | --- |
| `/var/tmp/transit-m6-consume-compiler1.log` (test compile failure) | `15e40d823ba9446b4b911ce5dc8fe3340dfe25cf460171dfaa6177c4d3f2d6a6` |
| `/var/tmp/transit-m6-consume-compiler3.log` | `64a4d1f8db09f1942abf8a558aeacdad849036a36387d9164967b4c1b72ca689` |
| `/var/tmp/transit-m6-consume-corpus1.log` (aggregate diagnostic failure) | `089eeec464cc95582e219d6bdeba7fa28600593969faab596658f5126f7cd735` |
| `/var/tmp/transit-m6-consume-corpus2.log` | `59d6fc532a20fc2b215a140c32aa0f58df68f2a086aaa0175cc9b04f3ea57c35` |
| `/var/tmp/transit-m6-consume-diagnostics2.log` (cause-routing failure) | `c957f1d41d6bda9a0807fa1b10ffe24879cd40291245b7799c592925c23006c9` |
| `/var/tmp/transit-m6-consume-diagnostics3.log` | `921c66f68f6284e16cb320e7741df54586c5e84a00fe84cf33f1ebefdb0805d0` |
| `/var/tmp/transit-m6-consume-fast2.log` | `2d9f6414bb81656705d905452e9e3ae8dc7b31a93a72c80ff2f43c5cbc693911` |
| `/var/tmp/transit-m6-consume-grammar1.log` | `5638c9822605e52b1181144e61d6769972c9a7c346294a4581d02cbb17ccd39f` |

The [compiler contract](../../../contracts/sql/README.md) separates preparation
from native execution. No SQL service admits CONSUME in this revision. Group
names remain unresolved and waits unexecuted; the plan's LIMIT does not prove
offset coverage. Source capture, current authority, group assignment, bounded
execution and authenticated settlement remain separate implementation gates.

## SQL append admission and original-result delivery — 2026-11-01

The installed `sessions-log` profile passes on clean source
`a72ecf3107b75bf22020c6454185068eecaa2866`, with current definition
`3a818ee5cac61823913574006e198d1c2216ca1040c6b00ce7eeda45ff951d76`.
The matching ReleaseSafe build passes **22/22 steps**. Source cleanliness and
HEAD are checked before and after the installed run; binary hashes are recorded
before launch. This is functional evidence, not a performance qualification.

Native SQL, PostgreSQL, MySQL and the real installed console admit dedicated
single-partition PRODUCE/ENQUEUE. Independent values and offsets cover defaults,
typed parameters, explicit manual routing and declared row-budget refusal. A
65-row original result crosses **32/32/1** batches, repeats byte-identically and
reopens with the same operation, observation and values after gateway replacement.
Revoking the Catalog role denies already-buffered disclosure and invalidates
that cursor. Subsequent Stream and Queue offsets prove that result delivery and
recovery did not append again. The existing declaration profile also passes:
CREATE/ALTER/RENAME/DROP, original-token recovery, 40-column metadata, 35-name
listing, empty listings and current disclosure checks across the four interfaces.

Two earlier installed attempts remain failures. Clean
`92b21115a8ee5845d8bfec442d70be4990a416f0` passed declarations but refused the
first valid manual append with `ClientTokenBudget`: admission reserved the fixed
Table amount instead of the complete frozen workload body plus token overhead.
`f4f79c9ec` fixes that accounting without increasing per-intent or account quotas.
That particular refusal occurs in local binding validation before dispatch; it
does not establish a general rule that a missing operation means non-acceptance.
Its private installation remains at `/var/tmp/transit-direct-sql-wire-zrxu09d2`.

Clean `a909e40ffc05df4477a3bfc804a365f812cedc0c` then passed native append,
restart and revocation checks but failed a PostgreSQL test expectation:
libpq does not extract an affected-row count from Transit's custom `PRODUCE n`
tag. The corrected test asserts `PRODUCE 1` and psycopg `rowcount == -1` for
the non-returning command, following the public wire profile. Its accepted work
and original saved identities remain in the private installation
`/var/tmp/transit-direct-sql-wire-hm18vhsx`; they were not resubmitted. The final
passing run uses a fresh isolated installation and unchanged runtime deadlines.

Focused checks on the local implementation committed as `92b21115a` passed
**13/13** database-runtime, **11/11** SQL-service and **24/24** wire-host tests.
They include original operation/result ownership and notification-before-wait
handling. Fast checks passed **60/60**; ordinary grammar passed 174 PostgreSQL
SELECT comparisons, 32 exclusions, 42 extensions and 136 documentation examples.
The later shared logical-syntax adoption in `a909e40ff` passed **68/68** focused
logical tests, including allocation failures and failed-adoption ownership.
Diagnostic coverage initially failed on the newly admitted append statement
alternative; its added cases pass **520 compiler cases / 783 obligations**.
The budget fix also changed one inventory count; recording that count restored
the fast check to **60/60**. These corrections do not erase the failed checks.

| Installed binary | SHA-256 |
| --- | --- |
| `transit-node` | `919932d089b8081797c46a6a2cbadec61a75d5918890dff38d76bc10fb70cfd0` |
| `transit-sql-catalog-proof` | `46a2d0a28f5f25b46ca66165e89480df1412066383dbf288a99564ee82d86d59` |
| `transit-sql-gateway-proof` | `09a39b3c3ba7a6adedc991fa4732bc16eff01630b5b8b64cb62da4572197e7d8` |
| `transit-query-host` | `03e0659751e6c8961ead90587ca8162c70cd8f9bc55089dbd20f0d612a7e288a` |
| `transit-sql-gateway` | `d15ad2933ad70f25ced7d3db86c0aeab65d215cf79e920e0351613a88c27cdbd` |
| `transit-configuration-probe` | `3b01490216535d6397e3b2e367fb12bf48423fb4a2dc0fd03cb5196fa12c40f4` |
| `transit` | `96c9d6ff4dfc660751f632904fb2aba787f0ff297d0a96a4ba2f52aaed054b9b` |

| Local log | SHA-256 |
| --- | --- |
| `/var/tmp/transit-m6-log-append-installed1.log` (budget failure) | `8badd2e3bd8cc6f7b8d84d0c23eb0dd0dc20cd9c85ce6c47c5056cd16ef7d863` |
| `/var/tmp/transit-m6-log-append-installed2.log` (client-count expectation failure) | `0df4e0b0c49cecb8165a509d5e6665653c8a0640262667dd872f8e8df08c6efa` |
| `/var/tmp/transit-m6-log-append-clean-build3.log` | `f029b04f7aa7e20e0898e233bbc8dab52921d4dd48b9c17d5c07f69e2874e5cb` |
| `/var/tmp/transit-m6-log-append-installed3.log` | `206cc6f977610336075f58bbff6ab0db53dc4691253026375dd14ae14b40d36c` |
| `/var/tmp/transit-m6-log-append-runtime2.log` | `b9be740a154f05ab40eb8d6ed4a3b452f154a5f959524da335b26e57ba1ad5cb` |
| `/var/tmp/transit-m6-log-append-service1.log` | `bd3ec51ae05ef7bc49aa851d107f7714ef0310078f44b1667c917aab55d8d5fd` |
| `/var/tmp/transit-m6-log-append-wire-host2.log` | `5a3985df97146b5514d39d0dbbc0579691426fa08da586b23ed7bbd3e72073d5` |
| `/var/tmp/transit-m6-logical-adopt1.log` | `d1fbc73fb24767b7d4ebe65f973c1dd6b7125209ce745a4b7b3e6645e216d7c2` |
| `/var/tmp/transit-m6-logical-adopt-diagnostics1.log` (coverage failure) | `ab414ecbed955715ec528cd1fb40b131566aa9440e16405031c401b5397863b5` |
| `/var/tmp/transit-m6-logical-adopt-diagnostics2.log` | `978cd689afec7be52a7040eeecdc720b92a7a40d17fadd110f8463ae4025c901` |
| `/var/tmp/transit-m6-log-append-reservation-inventory1.log` (inventory failure) | `ad4d1a93ff676f2371d38a39a12235e967b58e46deadd1463e43189555203e5c` |
| `/var/tmp/transit-m6-log-append-coverage-fast1.log` | `6500685dd02cd5f97d1fb42397ed81479e18419e4e9a2665e78347498b39ba20` |

These results qualify the [documented append profile](../../handbook/reference/sql/streaming.md#append-events-and-work).
They do not qualify SQL consumption/settlement, mixed interactive transactions,
the Station replacement or the full milestone performance and recovery gates.

## Catalog binding of append preparation — 2026-11-01

The local source committed as `ad94de933f17793454119ee821fe9932663d1c9e`
adds `DirectLogPreparedAppend` without activating SQL admission. Its focused
ReleaseSafe Catalog run passes **6/6 tests**. The body restores after preparation
and parameter storage are destroyed; exact producer identity, native row identity,
Queue visibility, RETURNING and original intent reference survive. Independent
SHA-256 expectations qualify ASCII_CI routing. Changed targets, missing/invalid
manual partitions, explicit key mismatches, cross-partition batches and declared
row/byte exhaustion refuse before staging.

The first ReleaseSafe allocation sweep failed with
`NondeterministicMemoryUsage`; ordinary binding passed. A diagnostic run identified
the sweep failure, and Debug passed 6/6. The final sweep follows the existing
Catalog test convention of disabling allocator resize/remap during enumeration,
so every growth allocation is faulted deterministically; a separate ordinary run
retains normal allocation behavior. No production allocation failure was ignored.
Fast checks pass **60/60**, and documentation checks pass 10,078 links.

| Local log | SHA-256 |
| --- | --- |
| `/var/tmp/transit-m6-log-append-catalog2.log` (failed allocation sweep) | `705f9752174ac709b8e330f546e54417ae1df9f810c082276b4dde5b70fc2288` |
| `/var/tmp/transit-m6-log-append-catalog4.log` (Debug) | `bda0b9f408cf700015e2af00f41aa5b7698fe6d0a33c48f662c1b74742d0662b` |
| `/var/tmp/transit-m6-log-append-catalog6.log` (final ReleaseSafe) | `f4ca52cf018d30f14a03c6d90df142163b5d6609e78117c04eeb0fa470bcea61` |
| `/var/tmp/transit-m6-log-append-catalog-fast1.log` | `d8c9a254794466ba243e5907f68fbe8e2db876ef5d4999076130d53f3a32764d` |

Current authorization at native admission and installed SQL/transport execution
remain separate gates; this pure binding result does not establish them.

## Dedicated append compiler preparation — 2026-11-01

The local source committed as `b08ef96d9c85f1097755a98764627d048b10bc59`
(helper commit `8fa3a9e31`) adds standalone `LogAppendSql` preparation. The
native definition remains
`3a818ee5cac61823913574006e198d1c2216ca1040c6b00ce7eeda45ff951d76`.
This is compiler evidence, with no SQL admission or installed execution claim.

The registered Table DML profile passes its existing 44 cases and **28** new
independent append cases comparing the dedicated ANTLR tree, canonical typed
row bytes, metadata, projections and refusals. The first run failed because
the proof executable serialized a byte-slice of projection indices as a JSON
string; the corrected fixture exports numeric indices. Production bytes matched.
Focused Fuze checks pass **24/24**, including allocation failures, independent
ownership, typed parameters, source-binding refusals and projection restoration.
The SQL code-registry check passes **23/23**; both runs have an additional cached
compute target.

Diagnostic grammar passes **518** cases and **782** coverage obligations.
The ordinary grammar passes 174 PostgreSQL SELECT comparisons, 32 exclusions,
42 extensions and 132 documentation examples, plus its separate relational
checks. Fast checks pass **60/60** after adding the new reviewed diagnostic
mappings; the earlier missing-mapping run remains a failure. Documentation
checks pass 10,078 local links across 710 files.

| Local log | SHA-256 |
| --- | --- |
| `/var/tmp/transit-m6-log-append-corpus1.log` (failed fixture) | `0f3f2b00cbff28b7fc358a51f6381a1c0a46b2b63ec6935d127bb4c96fe41387` |
| `/var/tmp/transit-m6-log-append-corpus2.log` | `428d09347215f332b62ec63217e51123572c00702fcdc9ad2579f9d9eb3dd474` |
| `/var/tmp/transit-m6-log-append-sql3.log` | `4a1a5198d600d97a5c3059f505e5a401788641309954e9f8040772602e6623c0` |
| `/var/tmp/transit-m6-log-append-codes1.log` | `7fce4fa13451ee9fe33dd5e3be58555c7712acaed49c13c80289de9b8b728c53` |
| `/var/tmp/transit-m6-log-append-diagnostics2.log` | `b2088e894e612e301e3c506e5d9e29135eac4cddf45cfffced6bf505576d8679` |
| `/var/tmp/transit-m6-log-append-grammar1.log` | `6c9977c365d3458fc44e4305b398b9b01bf2e0a2e4c12bf4d1b1a69d5bd9cb61` |
| `/var/tmp/transit-m6-log-append-fast2.log` | `1bbd36e1545488744a155dcbc4098323b90baa35b32086826f199efed5df3453` |

## SQL original workload operation and result recovery — 2026-11-01

### Installed original-result recovery

The registered `test-sql-gateway` profile passes on clean source
`c06e6954427b0c4af8d8ebbc3d9fce33c990f355` with definition
`3a818ee5cac61823913574006e198d1c2216ca1040c6b00ce7eeda45ff951d76`.
The ReleaseSafe build and installed execution pass **9/9 steps**. The run makes
1,410 direct requests and completes in 28.646 seconds; this is a functional
recovery result, not a latency qualification.

Five saved workload tokens cover a 75-row append, a filtered finite consume,
an empty claim accepted before enqueue, a three-row enqueue and its original
claim. Database recovery settles the pending native work after node replacement.
SQL returns **116 rows across eight batches**: the consume returns 35 projected
rows while retaining authenticated coverage of all 75 source rows. A second
node replacement preserves the exact selections, frozen projection identities
and saved bindings. Repeated batches are byte-identical; disabling the login
credential refuses retained terminal disclosure for all five results. The empty
claim remains empty after later enqueue. No refetch dispatches a fresh claim.
This SQL profile does not assert that leases have expired before refetch; the
separate native original-result profile owns that executed boundary.

The existing Table lost-admission, lost-commit, coordinator-fencing, framing,
capacity-retry and cleanup checks also pass. The report records two original
commit-reply crashes and two additional workload node deaths. SQL issues zero
Station sends or turns, and the settled runtime makes zero idle upstream requests.
The report now retains source and binary identities after successful installation
cleanup.

Two earlier attempts remain failures. The first fixture reused token 91 from
its lost-admission scenario: one workload binding was accepted before the next
conflicted. Commit `c5927232f` separates the fixture token namespace. The private
installation `/var/tmp/transit-sql-database-40vyw48c` and its original bindings
remain preserved. The second attempt recovered all native workloads but failed
while reading the consume. Inspection of that same original operation in
`/var/tmp/transit-sql-database-4nutj67f` identifies
`InvalidStreamReadBudget`: SQL requested 65,536 scanned rows against the native
owner's default 4,096. Commit `9c0aa5e6a` uses the shared native reader default;
no owner limit, deadline or lease was increased. The passing run includes this
correction. Neither failed run is counted as passed evidence.

Commit `c5cf25469` separately normalizes invalid frozen projection data to an
invalid-request refusal while preserving allocation failure and source conflicts.
Its focused Catalog check passes **4/4** including malformed/truncated plans,
foreign definitions, duplicate fields, unknown columns and allocation failure.
SQL owner tests pass **12/12** after the scan-budget correction. The shared
VALUES preparation in `c06e69544` passes **25/25** focused Fuze tests, including
allocation-failure and ownership checks; an additional compute target is cached.
Its first attempt failed allocation-count determinism after schema cloning moved;
restoring the existing allocation order passed without weakening the test.
Fast checks pass **60/60**, and documentation checks pass 10,074 local links.

| Artifact | SHA-256 |
| --- | --- |
| Installed node | `49950faf3b95fc4478c49a488ac4fea9e8fd3b65be851f14722e2cf6be4cdce4` |
| Installed Catalog proof | `fa004fa32113d2914a051f8a6eb9eab5525813f0d6e1547ccf5ee5946d8c4578` |
| Installed gateway proof | `4dc40f95328bf800c4f611e568433daef701435317400823e4313b8b390bcd7a` |
| `/var/tmp/transit-m6-workload-installed3.log` | `c6b75c272c3ab6b1a5185a770db5b1868eab8f6362a94c01a922be50ff82d065` |
| `/var/tmp/transit-m6-workload-installed2.log` (failed) | `7190b5eb720870cfd2d0da245f2d781fe7ec527fe2700e31843a9ad12bbc74a6` |
| `/var/tmp/transit-m6-workload-original-diagnostic3.log` | `1b5c9d7bcd04e5237430d9dc98cdb4ebb85dc1be61d5d6241504adf67bc83f92` |
| `/var/tmp/transit-m6-workload-projection-refusal1.log` | `eaca3e5fb2ccb48ae15a0bfdcae032095437694e6e848e3b574d643d382a9186` |
| `/var/tmp/transit-m6-workload-values2.log` | `91dff5b3c737f7cf1672351e451161ff109f388a23c0980645314ccf407a6820` |
| `/var/tmp/transit-m6-workload-scan-budget1.log` | `36010f879fa4dccfbcf8e379960b882f71f7cb1ff9575df5fb3bd48d28035ea8` |
| `/var/tmp/transit-m6-workload-gateway-fast3.log` | `f115f2c86723e9afebacfd5ba1fcc79736f6d09711f918f5de0eb993dca2f3c6` |

Workload SQL admission, mixed SQL transactions, the Station replacement,
provider/resource schedules and performance gates remain outside this result.

### Component preparation

Commit `41efda5332f64592aa0160ce169bde7b3c315cc1` connects existing native workload tokens to
SQL operation inspection, database recovery and retained result opening. Its
current-v1 definition is
`3a818ee5cac61823913574006e198d1c2216ca1040c6b00ce7eeda45ff951d76`.
The [result contract](../../../contracts/SQL_RESULTS_V1.md#original-workload-evidence)
and [session contract](../../../contracts/SQL_SESSION_V1.md) own its exact scope.
Workload SQL text admission remains unimplemented at this revision.

ReleaseSafe package tests pass **12/12** in `transit-sql`, **26/26** in
`transit-sql-results`, **25/25** in `transit-sql-protocol` and **25/25** in
`transit-sql-client`. The native client test uses an emulated signed peer for
pending/applied/cancelled status and frozen projected reads. Independent SQL
frames check exact original selection, missing receipt evidence and refused
command conversion for row results. Settlement checks reject altered lease
epochs, ACK/extension confusion, offset authentication and group generation.

The client HTTP test submits once, loses the execute response, observes the same
token and opens the original empty claim result. It also replaces an expired
session before opening, refuses a foreign intent and preserves terminal evidence
when a later disclosure check is denied. Closing sends only cursor cleanup.
These are emulated-peer checks, not native disk or installed recovery evidence.

The full `zig build transit-sql-gateway -Doptimize=ReleaseSafe --summary all`
build passes **6/6 steps**. Its first attempt exposed the PostgreSQL completion
encoder's exhaustive switch; workload kinds now explicitly refuse in that wire
profile until admission is implemented. An initial result-test compilation used
`content` instead of the Stream handle's `source` field; the corrected test passes.
Contract checks pass **19/19**, fast checks **60/60**, and documentation checks
10,072 links across 710 files. Generators and binding resources use the same
current definition; 158 package versions and dependency pins remain aligned.

| Raw log | SHA-256 |
| --- | --- |
| `/var/tmp/transit-m6-workload-operation-owner2.log` | `36010f879fa4dccfbcf8e379960b882f71f7cb1ff9575df5fb3bd48d28035ea8` |
| `/var/tmp/transit-m6-workload-operation-results3.log` | `bf341e51c3b40fc2d26a075913d581656da49a9ce5fdf220d25ade3c33121006` |
| `/var/tmp/transit-m6-workload-operation-protocol2.log` | `a648183c7a5aec05b3e6eb5e1706d706b92d80278223cca008742ebf18ebb1e3` |
| `/var/tmp/transit-m6-workload-operation-client3.log` | `5995aea0a13d25475ae61c34138e8ce4f796bf66b4e1e869dc2db76fee8f49e4` |
| `/var/tmp/transit-m6-workload-operation-gateway2.log` | `dbdd98259b3f5af6201bb9942a1a5cc3842935692f428c4f4af8fee0e6284c01` |
| `/var/tmp/transit-m6-workload-operation-contracts1.log` | `07b775f52f1da87af9e385c35d9b9f325e47c586328fb604af5f9cd6613a2daf` |
| `/var/tmp/transit-m6-workload-operation-fast1.log` | `83c5cf94f7471f941afc9a94eec20e2d87986b89aae56d9120556aa0cc3ff850` |

Checks ran against the candidate content committed above. They do not constitute
the committed-source installed recovery, provider, resource or performance gates.
Those remain required before milestone completion.

## Frozen workload row evaluation and reader — 2026-11-01

Commit `3f12140d9` adds Fuze's fixed-array row projector and the SQL package's
[original workload reader](../../../packages/zig/transit-sql/README.md).
ReleaseSafe package tests pass **12/12** for SQL. The focused Fuze command
`zig build test -Dtest-filter='workload projection' -Doptimize=ReleaseSafe
--summary all` executes **23/23** passing tests; another test target is cached.
Fast checks pass **60/60** and documentation checks pass 10,071 local links.

The SQL test uses a signed native client and an emulated typed local peer. Three
original Stream rows produce two collated projection rows while terminal native
coverage remains three. It loses a page response, retries the unchanged position,
checks copied text after scratch reuse, denies terminal disclosure, and verifies
that closing sends no settlement. An initial run failed `InvalidStreamResponse`:
the emulated page omitted the native row header from its encoded-byte count.
Correcting that fixture preserved the production validator and passed the rerun.

Raw log `/var/tmp/transit-m6-workload-reader2.log` has SHA-256
`0b7987bda33f6bf31836c91da76e5c05a7366929d62a86b11c1cfbd68e7b0c47`.

Raw log `/var/tmp/transit-m6-workload-projector1.log` has SHA-256
`afb438243f74dc781a9dbe5b76fe7c8afdf5b8e25b5a599e96a9319c01103f14`.

Raw log `/var/tmp/transit-m6-workload-reader-fast1.log` has SHA-256
`a8fe0feb7984f7d1a9cd7aef9735dc2e3ac8932145fa3152f51b273ac4890ee8`.

This is component evidence, not installed authority, disk recovery or latency
qualification. Session result opening and workload SQL remain unconnected at
this revision.

## Original workload completion evidence in SQL result codecs — 2026-11-01

Commit `f2b13f29bdfc9391f9c4913b2b4b7d8572197713` moves native selection/position
shapes into the public protocol and adds workload observation and terminal
coverage to the shared SQL result model. Its coordinated current-v1 definition is
`fb7be6fc9ea2df52b2d8ae5773c57a668e1cbb904d4f7b346dd0d3379c466a98`.
The [result contract](../../../contracts/SQL_RESULTS_V1.md#original-workload-evidence)
and [session framing](../../../contracts/SQL_SESSION_V1.md#logical-results-and-fetch-acknowledgement)
own current semantics. Terminal workload metadata is bounded to 16 KiB and remains
separate from output row count and initial observation metadata.

ReleaseSafe `zig build test --summary all` passes **25/25** in `transit-sql-results`,
**25/25** in `transit-sql-protocol` and **24/24** in `transit-sql-client`.
Independent Python frames cover append, filtered Stream consumption and original
Queue claims with full-width identities. Zig decodes and re-encodes the same
bytes. Missing coverage, foreign saved bodies, invalid counts and partial
positions reject; the model checks failed validation leaves progress unchanged.
Empty claims, early closure, retained completion with undisplayed rows and
unsolicited workload evidence on ordinary results are also checked.

The catalog's selected workload-result/token disk and signature tests pass
**7/7** after the shared-type move. The SQL service's `zig build check` passes
**5/5 compilation steps**; its tests were not executed by that command. Root
contract checks pass **19/19**, fast checks **60/60**, and documentation checks
10,069 links across 710 files. Initial fixture generation failed because Python
`deepcopy` preserved a shared intent object between observation and completion,
so the foreign-body mutation changed both. Separating those fixture objects
restored the intended negative control before all reported checks passed.

| Artifact | SHA-256 |
| --- | --- |
| `/var/tmp/transit-m6-sql-workload-evidence-results2.log` | `81efc62618c1ae097533aefb67a4ce62c9af4c1d1f4ca7a3742aa3224bcd2a05` |
| `/var/tmp/transit-m6-sql-workload-evidence-protocol1.log` | `33b63f4b788f7a8fc6a8e74afff112ca46afa4f1fd12cddfe0b10f7f3f2eb375` |
| `/var/tmp/transit-m6-sql-workload-evidence-client1.log` | `da79f29879f9e17858701a01e8ce24ad93f71fb84864cecdf5f41e309bfdb166` |
| `/var/tmp/transit-m6-sql-workload-evidence-catalog1.log` | `3f0de794d08ab37e2a6fa14a9d831ad6535188f02d97d02e64fff835f12168f0` |
| `/var/tmp/transit-m6-sql-workload-evidence-service1.log` | `f2cde85b020be5960a2d8e00c6688dac3ea9c4464b072c1f479cf4895db56057` |
| `/var/tmp/transit-m6-sql-workload-evidence-contracts1.log` | `07b775f52f1da87af9e385c35d9b9f325e47c586328fb604af5f9cd6613a2daf` |
| `/var/tmp/transit-m6-sql-workload-evidence-fast1.log` | `6213b2796b5cb1d3109222cb6ee92aacc836154d15a733077fd1bdc81158fdf7` |

This qualifies shared model/codec carriage and the existing catalog regression
schedule. It does not qualify SQL service workload admission, original-result
opening or projection execution, installed consumers, provider recovery or any
performance budget. Those service paths are not enabled by these types alone.

## Original workload projection preparation — 2026-11-01

Commit `cc70915c7309f0176f310cd83bef0f31c594762d` adds Fuze's pure
`WorkloadProjection` compiler and restorer. The caller supplies verified frozen
metadata. Stable column IDs, selected system fields, the exact schema and original
native binding determine its source basis; the existing FQP1 codec retains the
projection, aliases, predicate and collation vector without saved SQL text.

In the pinned shell, `zig build test -Dtest-filter='workload projection'
-Doptimize=ReleaseSafe --summary all` from `packages/zig/transit-fuze` passes
**116/116 selected and transitive tests**, and root `just check fast` passes
**60/60**. The added schedule destroys the compiled plan before restoring it,
overwrites the encoded input after restoration, and verifies retained aliases,
literals, types and collations. Changed native operation, ordered layout or
collation rejects. Projection limits, aggregation and post-acquisition claim
filtering are refused; a claim projection cannot hide an acquired lease row.

Raw logs are `/var/tmp/transit-m6-workload-projection-fuze1.log`
(SHA-256 `a2ec5f30c19498c114e3ce75bc13c5f53f3c04f6366078057a8623266270f7f3`)
and `/var/tmp/transit-m6-workload-projection-fast1.log`
(`5f9e3465e1309e8166babb155d4bfabd8f5c676bf9ef80d3fa49ee627695b44b`).
This is preparation-only evidence. The module is not yet wired into persisted
workload intents, SQL admission or result recovery, and enables no workload SQL.

## Managed finite Table lifecycle — 2026-11-01

The selected installed slice declares one ordinary Table input and an existing,
schema-matched Table output. The [public profile](../../handbook/reference/queries.md#managed-table-computations)
and [contract](../../../contracts/DATAFLOW_V1.md) distinguish publication,
authorization, activation, pending work and complete finite revisions. This is
finite recomputation after publication notifications, not ordered change capture
or incremental algebra.

With the runtime implementation through `549798c32` and the pinned `ReleaseSafe`
binaries, the [typed proof](../../../tests/catalog/tables/managed_table.zig)
passes original-transaction recovery, atomic output/checkpoint publication,
suspend/resume fencing, resume before old-worker cleanup, output-row budget
refusal without a partial revision, invalid maximum-budget rejection before
admission, managed dependency exclusions and retirement. The
[driver](../../../tests/storage/tables/direct_table_service.py) kills and replaces
the node after a prepared participant blocks ordinary head reads with `Conflict`.
Independently paged pending work then recovers the original decision. The raw
typed output is in `/tmp/transit-m12-final-overflow.log`; that combined command
later failed in the installed watcher, so it is not a whole-command pass.

The [installed SQL fixture](../../../tests/interfaces/installation/server_managed_tables.py)
at `ab588a2f4`, run against those same binaries, passes publication without
execution, explicit authorization/activation, five complete revisions including
empty successors and refresh, suspend/SIGKILL/restart/resume, idle parking without
storage polling, and retirement. Duplicate output keys settle as an execution
failure without publishing a partial revision. Checked `SUM` overflow also
settles and preserves the existing output value `7`. Its complete passing output
is `/tmp/transit-m12-final-reconnect.log`. The fixture explicitly uses the
existing direct-Table correctness profile: 120-second server commands and
30-second authority requests. Fresh metadata observations, result closure and
replacement observation sessions retain the original 180-second watch deadline.
An uncertain retirement is inspected by its original identity and token; SQL is
never resubmitted. `just test::managed-tables` is the reproduction entry point
for both fixtures. This is not a latency qualification.

Earlier installed attempts failed on canceled metadata observations, result-close
timeouts, uncertain controls, missing local SQL sockets and permission denials
after replacement. Reopening one retained installation established that original
retirement operation `207` was terminal and applied without resubmission. A
diagnostic run then exposed an actual overflow recovery defect: a fresh reader
returns `Overflow`, while `FailedRelationalQuery` only describes reuse of an
already failed reader. The former had remained pending until `549798c32` added
its failure disposition. The watcher now reconnects only independent metadata
observations after transport/session loss; permission denial still fails the
fixture. These failures remain in `/tmp/transit-m12-final-installed-retry.log`,
`/tmp/transit-m12-final-installed-isolated.log`,
`/tmp/transit-m12-debug-refusal.log`, `/tmp/transit-m12-node-debug.log` and
`/tmp/transit-m12-final-overflow.log`.

The shared current-v1 definition is
`082c5ef4fcfe2d1daa385774f5843ecf933af68d68a91df4b7d1281faf55dca1`.
All 58 fast checks pass at `d05b55374`, and all 19 contract checks pass at
`a826d6754` without inherited outputs. Schemas, signing fixtures and binding
resources use that definition. Complete clean `interfaces-relational` and `interfaces-sql`
lanes pass at `c2316c8ce385` and `35cc77b97534`, respectively; logs are retained
as `/tmp/transit-m12-qualified-clean-interfaces-{relational,sql}.log`.
These selections do not establish full qualification: SDK interop encountered
MinIO `XMinioStorageFull`/HTTP 507, and the broader core/storage runs were
interrupted to reduce shared-host I/O contention. Successful preceding checks
do not qualify unfinished suffixes.

The clean `installation-ui` attempt at `d05b55374` passes Board/documentation
and Node binding checks, observability, server logging, single-executable startup,
direct Tables, both managed fixtures together, installed direct faults and SQL
lifetimes. The later `test::server-sql` fails on its read after TLS trust
replacement with a generic request failure and no typed cause in the manager
log. An unchanged rerun using the exact binaries reproduces that failure. Two
diagnostic runs using those binaries with separately captured node stderr pass,
at debug and normal info verbosity; they do not explain or clear the failures.
The remaining installation tasks were not run. Evidence is retained in
`/tmp/transit-m12-submission-clean-installation.log`,
`/tmp/transit-m12-final-server-sql-exact.log`,
`/tmp/transit-m12-final-server-sql-diagnostic.log` and
`/tmp/transit-m12-final-server-sql-info.log`. The lane is incomplete; the source
and fixture of its passing managed task are both `d05b55374`.

This evidence does not close the full crash matrix, cardinality growth gates,
dedicated installed revocation schedule, or T5/T8 implementation correspondence.
It establishes no historical output snapshots, abandoned immutable-record
collector, multi-source execution, Stream/KV/Document inputs, sink delivery or
zero-allocation/performance guarantee. The broader milestone remains in progress.

## Collated TEXT relational execution and owned results — 2026-10-26

The current-v1 cutover adds nullable `int64` and `utf8` relational values to
filtering, projection, equijoins and grouping. `SUM` remains integer-only.
`UTF8_BINARY`, `ASCII_CI` and `EBCDIC_CP037` define comparisons, group identity,
index ordering and exchange routing; joins reject unequal declared collations.
The first contributing row supplies a group's displayed spelling. An equal
collated identity can therefore have a paired delta with different text values.
The shared definition becomes
`e374e6f34d0a317e1fedcde79a548b45e124f1751a3bc62494aadcb7e69988d5`;
stored records, generated contracts, caller fixtures and signing inputs migrate
together. Earlier definitions reject rather than being decoded as this format.

Rows, outputs, index keys, checkpoints and exchange records now have explicit
owned text lifetimes. A value vector admits at most 1 MiB of cumulative TEXT;
larger record envelopes reserve their complete bounded constituents. Captured
and maintained readers have stable heap addresses so their budget allocators
outlive returned rows. Callers release rows before the owning reader. Spill
charges actual text bytes, and a segment larger than total exchange credit
fails explicitly instead of waiting forever for impossible credit.

Executed with the pinned Zig development shell (Debug component checks and
`ReleaseSafe` service binaries):

- Fuze relational selection passes **66/66** tests, including retained join
  rows, collated group representatives, checkpoint restore after source release,
  encoded output/delta/exchange ownership and immutable group indexes. The
  additional exhaustive output/delta/exchange allocation-failure selection
  passes **23/23**, including imported dependencies.
- Query relational selection passes **43/43** tests. Its disk-spill growth case
  consumes **36,448 inputs**, retains **18,224 groups**, uses a **145,789-byte
  resident bound**, writes **2,770,048 spill bytes** and returns **473,873 result
  bytes** in **54,674 steps**. TEXT spill and 16 KiB TEXT exchange rows retain
  owned values across producer and receiver transitions.
- The independent relational oracle compares **312 SQLite cases**; the
  exchange oracle checks **81 independently calculated text routes**. The
  Python caller's **7 tests**, TypeScript caller checks and Board's **101 tests
  in 12 files** pass with typed integer/text group identities.
- `just check fast` and the contract checks pass **36** and **18** checks
  respectively. Generated schemas, ABI declarations and neutral fixtures agree
  on the new definition. These are working-tree checks, not clean-source CI.
- The complete direct captured-query service schedule passes: captured TEXT
  joins/groups, retained row ownership, existing integer captures, named
  declarations, maintained backfill and resume, node replacement, permanent
  failures, overflow/work/spill/history limits, exchange continuation and unified
  Arrow boundaries. The subsequent TEXT-maintenance fixture is qualified
  separately below; it was not in the binary for this broad run.

The focused relational service rerun passes captured and maintained collated
joins/groups, worker replacement after a persisted compute checkpoint, retained
rows across subsequent reads, current disclosure denial/restoration, and two
complete maintained revisions. Deleting the earliest `Alpha` contributor produces
exactly one paired delta to `aLPHA`, with equal collated group identity and the
new aggregate count. Both revisions return four groups and a verified terminal
position. The passing rerun reports no allocator leaks. Earlier attempts exposed
fixture assumptions about rotated credentials, unrelated pin-fault injection,
the initial absent compute checkpoint and ownership of allocated retention
grants; the corrected fixture completes all assertions without relaxing them.
Its raw output is `/var/tmp/transit-m2-relational-text-maintained6.log`.

Raw runs are retained locally as `transit-m2-relational-text-*.log` under
`/var/tmp`. The reproduction entry points are the Fuze `test` and query
`test-unit` targets with relational filters, the neutral contract drivers, and root
`zig build test-direct-captured-query -Doptimize=ReleaseSafe`. The focused
`-- --relational-only` service option runs captured and maintained relational
cases without the unrelated finite-capture uncertain-pin schedule. This record
does not establish arbitrary SQL types, maintained incremental algorithms,
distributed exchange or the final clean-source milestone gates.

## Captured direct Table request batching — 2026-10-24

`nix develop --command zig build test-direct-captured-query -Doptimize=ReleaseSafe
-- --captured-only` passes with 23 authorized publication read batches observed
from the actual source worker. The direct Table wrapper had omitted native
`readBatch`, causing published requests to use separate reads for each 256-byte
chunk on every continuation. It now forwards the existing bounded operation.
The HTTP fixture requires combined descriptor/chunk reads of at most eight keys.

The same run preserves original-cut recovery after lost pin/release replies and
node replacement, retained Table evidence after pin closure, current disclosure
denial and cleanup after credential rotation. This result does not qualify the
separate Compose browser timing schedule.

## Direct Follow browser lifecycle — 2026-10-24

`nix develop .#serving --command just test::reactive-views-lifecycle` passes the
embedded Board/Chromium multi-tab schedule against direct Table storage. It
checks independent sessions for one principal, actual stream loss with the
original snapshot basis retained, reconnect without session replacement,
pagehide and abandoned-session expiry, watch-generation reset, explicit
resnapshot, and protected-state removal after the catalog lifetime resource is
retired. The native/browser portion completes in 71.29 seconds; dependency
installation and build time are additional.

The schedule exposed a recorded renewal rejection being treated as a temporary
disconnect. LiveView now stops in `reset_required`, retaining the original
diagnostic and snapshot until explicit resnapshot; current denial or expiry
still takes precedence and clears protected state. All 18 focused LiveView unit
tests pass, including a single-renewal regression and denial precedence for both
lease conflicts and watch resets. Board and reactive-client formatting/lint and
Board strict TypeScript checks pass. This does not qualify the remaining
Compose/reference Follow placement or credential-rotation schedules.

## Direct Flight and captured-query consumers — 2026-10-24

The public-query, Board captured-query and Flight fixtures now provision Tables
through `DirectTablePreparedDdl`/`DirectTablePreparedDml` and the signed direct
service. Catalog storage, source worker progress and requester progress have
different resource identities. The local authority and Table owner share one
durable directory; the fixture's Ursula/MinIO services do not establish tiered
Table persistence.

Executed with the pinned development environments:

- `nix develop .#serving --command just test::public-query` passes actual query
  hosts and the operation-fixture shell: 41 exact int64/null rows, lost accepted
  replies, original signed retry, fresh fenced ownership, incomplete-prefix
  refusal, busy admission, cancellation and current read denial. A forged logical
  column type with an unchanged definition identity rejects before admission.
- `nix develop .#serving --command zig build test-board-query -Doptimize=ReleaseSafe`
  passes explicit capture, identical preparation/submission recovery, typed pages,
  bounded capacity retries, exhaustion and current denial. This command does not
  include the browser schedule.
- Adding `-Dquery-browser=true` also passes the embedded Board/Chromium schedule
  in 52.7 seconds of browser execution: Canvas/Browse navigation, exact lost-send
  retry, typed results, current revocation, restored access and explicit reopening
  of the retained result. The fixture separates data and progress resource IDs.
  It exposed and corrected their conflation in workspace validation and recovery
  links, empty Follow recovery storage, and replay of a prior draft denial during
  access refresh. Failed attempts are superseded by this complete rerun.
- `nix develop .#flight --command just test::flight` passes native TLS PyArrow,
  ADBC Python/C and saved diagnostic recovery on the updated schema check. Flight
  repeats an original query after a direct row change and retains the old result;
  a distinct first sequence captures the changed row. The finite-statement
  portion completes in 64.22 seconds; that is not the full command's elapsed time.
- `nix develop .#flight --command just test::flight-faults` passes on the updated
  schema-validation implementation with two scoped mappings: lost acceptance,
  gateway replacement, unchanged retry bytes/receipt, current SELECT denial after
  a returned batch, released pins, bounded concurrent fetch/control work,
  malformed/slow peers, requester retirement and original result recovery through
  worker/node/gateway replacement. Sampled gateway RSS is 81,383,424 bytes, below
  the fixture's unchanged 192 MiB ceiling; this is not a measured peak.
- `nix develop .#flight --command just test::flight-placement compose` passes
  TLS PyArrow/ADBC Python/C and physical gateway, query worker, node and store
  replacement in 507.16 seconds. The original ticket and admission retry retain
  their accepted results. Native history and direct Table files persist in the
  authority directory; the fixture reports no cold Table objects.
- The focused query-package `test-unit -Dtest-filter='general Table'` passes.
  Query-client browser-library tests pass all 57 cases and Board unit tests pass
  all 95 cases. Board formatting, lint and strict TypeScript checks pass.

The schema regression exposed that checking the stored definition identifier
alone did not authenticate its separately supplied logical descriptor. New-work
metadata now compares that descriptor with the authorized stored schema;
retained execution still uses its original pin and interpretation.

`nix develop .#flight --command just test::flight-placement reference` also
passes the complete TLS PyArrow/ADBC Python/C schedule after the courier change,
including physical gateway, query worker, node and store recovery and the exact
original ticket/admission retry. The placement portion completes in 991.94
seconds and reports zero cold Table objects. This complete rerun supersedes the
earlier ADBC C deadline failure; it does not establish a latency target.
These scoped runs do not close the remaining actor-Table consumer
removal, coordinated artifact cutover or final repository/clean-build gates.

## Retained relational caller conformance — 2026-10-24

`nix develop .#bindings -c zig build test-relational-callers
-Doptimize=ReleaseSafe -Drelational-sdk=python` passes **1,390 public requests**
through the native C ABI, native port and independently installed synchronous
and asynchronous Python clients. The corresponding `-Drelational-sdk=node` run
passes **1,087 public requests** through the native callers and installed
TypeScript API. Matching Python wheels and Node tarballs were rebuilt with
`just bindings::python-build bindings::node-build`.

The fixture provisions three Tables through the direct owner and produces
`.tseg` files. Two configured routes identify one catalog. Both route layouts
join independent Table cuts; a self-join explicitly shares one retained pin.
Nullable keys, unmatched rows, duplicate matches and COUNT/SUM groups have
independent expected results. Every open carries the original complete bindings
and explicit snapshots. Repeated open/page/close is stable; malformed bindings,
changed work and invalid/skipped/earlier cursors reject.

Two abrupt node replacements and one killed native port preserve original
retention. A pooled connection can report unavailable after node loss; the test
retries only the identical cached read permitted by its diagnostic. Destroying a
query client invalidates its old cursor. Explicit reopening from the original
bindings and snapshots starts execution from the beginning, without acquiring a
new source basis. Each installed Python and TypeScript API exercises the same reconstruction.
Current denial blocks a cached row. Output exhaustion preserves an incomplete
prefix and its original failure; overflow retains the exact output column and
ordered source-row witness. Local query closure leaves the pins owned; the
fixture explicitly releases each original pin and verifies its released state.

The former actor-catalog fixture is replaced by this direct service schedule.
The first attempt stopped on an obsolete malformed-binding error expectation;
the second stopped on a stale pooled connection after replacement. Neither was
passed evidence. This run does not establish automatic recovery of execution,
mixed-catalog joins, physical reclamation or the final repository gates.

## Explicit relational queries over retained definitions — 2026-10-24

The ReleaseSafe `just test::direct-table-service` rerun passes **1,253 typed
calls** and the original three-restart CRUD/DDL, retained-read, delegation and
change-reader schedule. The added query explicitly supplies the original saved
Table binding and pin after DROP/name reuse; COUNT reads the original two rows,
then verifies terminal completion. A changed source name or a different retained
interpretation is rejected. Source metadata and output disclosure use current
snapshot rights rather than requiring the old interpretation to remain live.
This run includes the ongoing SDK cutover's matching native binaries and fixtures;
it qualifies the shared retained relational implementation, not completed
interactive language bindings or a resumable cursor after host loss.

## Named query dependency publication and retirement — 2026-10-24

Under shared current-v1 definition
`fb5dbd8980b7260fecf93af4f0d47684cc6d386d8bd86c92009b98530a64edd0`,
the Station application naming tests pass pure saved publication preparation,
owned JSON restoration, exact source/dependent bindings, logical references
independent of retained physical locators, conditional publication, retirement,
name reuse and preserved original attribution. Independent Python fixtures verify
the `NRL1` logical digest, mandatory proposal digest, `NRT1` retirement record and
exact keys. The complete Station application package suite passes; reproduce it
with `zig build test` from `packages/zig/transit-station-app` in the pinned Nix
shell. The complete catalog package suite and its additional `dependency
membership` filter pass current graph observation, metadata denial, inert reads,
removed membership despite an old successful receipt, exact response binding and
rejection of a missing membership field or substituted operation result.

An initial saved-plan test exposed borrowed JSON strings that outlived their
temporary preparation buffer. The loader now owns its decoded bytes and the
regression passes. The first two public captured-query runs reached their
600-second supervisor deadline while progressing through the added node-restart
schedule. Neither is passing evidence. The dedicated captured schedule now allows
1200 seconds for twelve accepted-reply faults and both query/retirement shapes;
per-operation and bounded-work assertions remain in force.

The public captured schedule passes `zig build test-direct-captured-query --
--named-only`: six exact source registrations and six native naming acceptances
withhold their replies, each followed by abrupt node replacement. Publication,
authorization and retirement recover their original native receipts after worker
generation/key rotation. Four saved publication plans remain byte-identical.
Self-joins share an edge; independent Tables retain distinct cuts and edges.
Both shapes verify inert publication, explicit activation, original result
attribution, current disclosure denial/restoration, stale/error freshness,
DROP RESTRICT before cleanup, exact retirement/removal and complete retained
results after source DROP. Replaying the old registration cannot restore a
removed edge or make its publication plan ready.

The maintained schedule passes `zig build test-direct-captured-query
-Doptimize=ReleaseSafe -- --maintained-only` under the same source definition.
It recovers six registrations and six native publication/policy/retirement
acceptances across abrupt node replacement and worker credential rotation;
all four saved publication plans remain byte-identical. Both self-join and
independent-Table shapes complete backfill and original physical history progress,
verify no-op revisions and paired deltas, close their original history leases,
enforce current disclosure denial/restoration, reject DROP before cleanup and
retire both named definitions before explicit edge removal. The original retained
revision remains readable after source DROP; explicit result retirement then
requires reset. These are separate logical retirement and cleanup operations.

The first Debug run completed preparation/key recovery but
hit the 600-second deadline while the second query shape was still advancing in
backfill. The dedicated two-shape backfill phase now has a 1200-second supervisor
budget; the incomplete run is not counted as passing evidence. The second Debug
run passed preparation and backfill, then exceeded the 900-second resume deadline
after recovering the first retirement acceptance. It is also incomplete. The
passing ReleaseSafe run retains the same budgets and assertions.

Generated schema/ABI/signing fixtures and `just contract::check` pass.
Diagnostic mappings and inventory pass with 594 production owners, 4864
owner/error pairs and 5071 error-return boundaries. The complete handbook check
passes formatting, types, nine content tests and production build. The complete
`just check` also passes at source `849901e64` in the pinned Nix shell, after
installing locked frontend dependencies. This includes the native/package tests,
generated contracts, CLI, Board and handbook checks. Clean-checkout qualification
and a full check of the final integrated source remain required before delivery.
These checks do not establish atomic catalog/native publication, automatic
reconciliation, SQL view publication or service-managed query scheduling.

## Saved Follow control and preparation recovery — 2026-10-23

The direct Follow schedule under definition
`554fe1fda3e411cf8699db84285f655ae459494c04192fb6dfa66b29b00c12fa`
passes original receipt recovery before/after native acceptance, namespace
mismatch rejection and unchanged principal sequences during read-only recovery.
The private reactive owner decodes actual signed controls, rejects a valid
signature from another key before acceptance, and returns original receipt
positions afterward. The Workspace wrapper exercises the corresponding prepared
upload receipt operation. Existing prepared-capture selection, node restart,
worker replacement, fresh verified output and bounded pause still pass.

```sh
nix develop -c zig build test-direct-captured-query -Doptimize=ReleaseSafe --summary all -- --follow-only
```

In `nix develop`, the query and serving package suites pass 143 and 52 tests.
The query-client
TypeScript suite passes 57 tests; the full Board suite passes 93 tests, and a
subsequent focused run passes 29 session/Follow/live-view tests after adding exact
attachment metadata recovery. Strict types, Board formatting/lint and the Board
production build pass. The reactive package reports one existing catch-parameter
lint warning and no errors. Generated query/Board/reactive contract checks,
diagnostic inventory/mapping checks and the nine documentation tests/build pass.

```sh
cd packages/zig/transit-query && zig build test -Doptimize=ReleaseSafe --summary all
cd packages/zig/transit-serving && zig build test -Doptimize=ReleaseSafe --summary all
cd packages/ts/transit-query-client && vp check && vp exec tsc --noEmit && vp test run
cd apps/transit-board-web && vp check && vp exec tsc --noEmit && vp test run && vp build
cd apps/transit-board-web && vp test run src/session-recovery.test.ts src/follow-recovery.test.ts src/live-view.test.ts
```

Run each command from the repository root. Browser-owner tests use injected
transport observations: inert import, no saved rows, failure to persist before
dispatch, original accepted token recovery, changed saved input/scope rejection,
template/pool/budget binding, consumed-pool reuse without re-preparation,
exhaustion without replacement, and interrupted closure without reopening. The
composed Board artifact validates all three owners before making them operational.
These tests do not establish an installed browser reload against the private
HTTP host, credential rotation at lost replies, or Compose/reference deployment
qualification. Those schedules and full repository/committed-HEAD checks remain
required; the milestone and its broader tracking issues remain open.

## Named maintained revision inspection and recovery — 2026-10-23

Under definition
`554fe1fda3e411cf8699db84285f655ae459494c04192fb6dfa66b29b00c12fa`,
this native local-persistence schedule passes:

```sh
nix develop -c zig build test-direct-captured-query -Doptimize=ReleaseSafe --summary all -- --maintained-only
```

Self-join and independent-Table maintenance now publish an immutable named
definition and explicitly authorize/activate it. Repeated publication and metadata
reads leave policy, execution and history leases absent until their separate
operations. A node restart recovers the original acquisition, followed by another
restart inside bounded physical history traversal. Initial output, complete
successors/deltas, no-op revisions, lease cleanup, current revocation/restoration
and retirement pass through those named activations.

`NamedRelational.maintainedDefinition` resolves actual result and delta readers
through their original retained native snapshot. It preserves attribution after
a later named definition and after node restart, rejects a foreign computation
scope, consumes no output and cannot establish a consumer checkpoint. Exhausted
readers reject inspection. Source freshness remains bound to the inspected
revision; inspecting definitions/freshness leaves the maintenance head unchanged.
The existing result reader performs complete coverage and current-rights checks.

Diagnostic inventory/mapping checks and `just transit-docs::check` pass, including
nine documentation tests and the production documentation build. This schedule
does not inject lost native naming replies or credential rotation at those replies;
the older naming fixture still needs migration. Direct dependency registration,
full repository checks and the committed-HEAD clean gate remain outstanding.

## Query-owned computation evidence — 2026-10-23

Under definition
`554fe1fda3e411cf8699db84285f655ae459494c04192fb6dfa66b29b00c12fa`,
the catalog and application package suites pass 127 and 45 tests respectively:

```sh
cd packages/zig/transit-catalog && zig build test -Doptimize=ReleaseSafe --summary all
cd packages/zig/transit-station-app && zig build test -Doptimize=ReleaseSafe --summary all
```

Run each command from the repository root in `nix develop`. The generic catalog
computation record, caller-supplied completion operation and schema-only freshness
inspection are removed. Canonical record tests reject their retired kind/action
tags even under a current header, and the JSON caller rejects the removed
inspection action. Captured and maintained query owners retain their actual
execution/result evidence; named KV/Document metadata does not acquire stronger
provisioning semantics from this removal.

The shared current-v1 definition changes for the removed stored and caller
contracts. Reflected contracts, language bindings, independent signing fixtures
and diagnostic inventory/mapping checks pass. The prior definition remains an
explicit rejection case. These checks do not complete direct dependencies, named
resource provisioning, full repository qualification or the committed-HEAD clean
gate.

## Result source freshness and named attribution — 2026-10-23

Under definition
`312fcb8d609365bc55ffa7ddbe0242493e843256539f96889a51a2fba0f2b9c0`,
these native local-persistence schedules pass:

```sh
nix develop -c zig build test-direct-captured-query -Doptimize=ReleaseSafe --summary all -- --named-only
nix develop -c zig build test-direct-captured-query -Doptimize=ReleaseSafe --summary all -- --maintained-only
nix develop -c zig build test-direct-table-service -Doptimize=ReleaseSafe --summary all
```

Captured self-join and two-Table results compare their actual retained cuts with
current logical-change positions. Pin progress and accepted no-ops remain fresh;
DELETE without a schema change reports stale. Same-Table aliases agree, while an
unchanged independent Table stays fresh. The HTTP fault peer injects a generic
conflict and unavailable response; neither becomes definition-change evidence.
Current revocation denies inspection. RENAME reports `definition_changed` through
the specific wire rejection, and the original result still verifies COUNT=1 and
complete coverage. Exhausted readers reject further freshness inspection.

`NamedRelational.capturedDefinition` resolves original attribution through the
result reader's retained snapshot, even after a later name revision. A foreign
computation scope rejects; inspection consumes no output and uses the reader's
request budget. Maintained revisions report the original backfill stale after a
row change and the latest completed revision fresh after restart and catch-up.
Inspection leaves the maintenance head unchanged and cannot produce a consumer
checkpoint before output verification. The direct Table suite passes 549 typed
exchanges, including explicit `TableDefinitionChanged` after DROP/name reuse.

Package suites pass 143 query, 45 application, 50 protocol and 51 serving tests.
Reflected contracts, generated bindings, independent signing fixtures and
diagnostic inventory/mapping checks pass. The shared current-v1 identifier is
replaced for the distinct wire rejection; the prior definition rejects. These
checks do not complete generic catalog computation replacement, direct dependency
registration, named-maintenance inspection, full repository qualification or the
committed-HEAD clean gate.

## Named captured definitions over the direct service — 2026-10-23

Under definition
`18d5e193251f177dbf700e9601a6dede6e98e48d9c2c744049ffacc1b0601ca8`,
the following native local-persistence schedule passes:

```sh
nix develop -c zig build test-direct-captured-query -Doptimize=ReleaseSafe --summary all -- --named-only
```

The equivalent task is `just test::direct-named-query`. Both a self-join and two
independent Tables use separate computation resources. Upload and named
publication leave query policy, activation and direct pins absent. Explicit
authorization still starts no work; the publishing peer's separate activation
executes the frozen bundle. Worker replacement during acquisition preserves its
original grants and named attribution. Later named publication advances the
definition without changing the completed query's original policy or attribution.
Result readback verifies COUNT=1 and complete coverage after pin cleanup; current
source revocation denies disclosure and restoration permits it. The executor
still cannot independently look up the Table.

This schedule does not inject node restart or lost native replies into the naming
layer, and does not replace the older named-maintenance native fixture. Result
freshness and the generic catalog computation-completion path remain separate
open work. Full repository and committed-HEAD clean qualification are outstanding.

## Explicit Workspace capture and separate caller recovery — 2026-10-23

Under definition
`18d5e193251f177dbf700e9601a6dede6e98e48d9c2c744049ffacc1b0601ca8`,
the native Follow schedule passes through `Workspace.compile`, `capture` and
`refresh`. Compilation leaves the bundle unsigned; explicit capture requires a
configured executor and rejects an already authorized bundle. Preparation neither
acquires a Table pin nor advances the Table acceptance position.

```sh
nix develop -c zig build test-direct-captured-query -Doptimize=ReleaseSafe -Ddirect-query-example=true --summary all -- --follow-only
```

This run also starts the actual `example-state-query` executable as a separate
caller. It compiles and saves its capture before upload, recovers the same saved
bundle in a new OS process without changing its recovery file, and reads verified
complete coverage with SUM=20. The native worker runs under its own credential
and independent progress resource. The Follow selection/restart/replacement
schedule also passes. This additional example schedule does not inject a lost
upload reply or qualify Compose/reference placement.

The query package passes 142 tests; the TypeScript query client passes 55 tests,
`vp check` and `vp exec tsc --noEmit`. Draft caller cases cover saved-grant reuse
after a lost upload reply, independent grants for selected edits, capture denial
before dispatch and changed-metadata rejection. Board's focused workspace/live
state suites pass 23 tests; its type checks and actual binary/embedded frontend
build pass. Generated Workspace/Board contracts and diagnostic mappings/inventory
checks pass. Installed browser reload, remaining legacy callers, the full
repository check and clean committed-HEAD gate remain outstanding.

## Current-capture cleanup after definition changes — 2026-10-23

Under definition
`18d5e193251f177dbf700e9601a6dede6e98e48d9c2c744049ffacc1b0601ca8`,
`nix develop -c just test::direct-table-service` passes 549 typed HTTP exchanges.
Two current-frontier grants are saved before restart; one acquires a pin and the
other remains absent. After ALTER, authorized cleanup proves the absent grant
can never acquire under its original definition, without appending a pin record.
The previously acquired grant instead recovers and releases its original cut.
Delayed acquisitions reject in both cases, including after another restart and
DROP/name reuse. Current revocation denies cleanup of both grants. The existing
uncertain acquisition/release and retained-history schedules still pass.

The catalog suite passes 127 tests. The focused storage `-Dtest-filter=pin` suite
passes seven tests, and catalog `-Dtest-filter='pin status'` passes four. Mandatory
interpretation evidence and foreign-object response rejection are covered.
`just contract::check`, diagnostic mapping/inventory checks and `git diff --check`
pass. These checks do not rerun the broader captured/Follow or browser schedules;
the full repository check and clean committed-HEAD gate remain outstanding.

## Prepared finite refresh and direct watch transitions — 2026-10-23

In the pinned Nix shell, `zig build test -Doptimize=ReleaseSafe` in
`packages/zig/transit-serving` passes all 51 tests. Direct catalog fixtures cover
authorized read-only observations, logical change watermarks, exact retained-cut
coverage and current interpretation rejection. Scheduler tests use real native
upload/preparation records and direct observations, with execution/results and
authority injected at the reader boundary. They cover fair selection, restart of
requester state, independent manual admission, pause/closure, cancellation,
retained failures and explicit admission of an already selected prepared request.
These fixtures do not verify complete query execution or native authentication.

`vp test run` in `packages/ts/transit-query-client` passes all 52 tests; `vp check`
and `vp exec tsc --noEmit` pass. Sixteen refresh-caller cases cover bounded distinct
identities, exact-token retry after a lost submission reply, pending acceptance,
caller-scope changes, rejection and refusal to relabel an activated request as
prepared. Export/restore cases recover lost and accepted-pending inputs without
new grants, recheck saved readiness, reject a changed connection and bound malformed
recovery input before any dispatch. `vp test run src/live-view.test.ts` in `apps/transit-board-web` passes
all 16 tests. These browser state fixtures do not replace the native Follow or
installed browser proof. Full repository and clean committed-HEAD checks remain
outstanding for this change.

Under current definition
`02553baa7d791340e9ea3339002537bf15495c26bd2f2bd2e2fde5950589e53f`,
`just contract::check` passes; the query and catalog package suites pass 142 and
126 tests. `just test::diagnostic-outcomes` passes 3,410 projections after adding
prepared status and direct-source failure mappings. `just check` reaches the unit
suite but cannot pass while the named relational and work-item example fixtures
still construct the removed actor Table query source. These require migration;
the successful focused suites do not certify those callers.

The direct Follow composition passes:

```sh
nix develop -c zig build test-direct-captured-query -Doptimize=ReleaseSafe --summary all -- --follow-only
```

The equivalent task is `just test::direct-follow-query`. This real disk-backed
native node uses separate Table, query-worker and requester resources, with a
separate read-only inspection credential. It executes and verifies a completed
template, prepares two independently signed current captures without remote pins,
accepts Follow and a row update, then restarts the node after committed selection
and before activation. Worker replacement resumes the same selected namespace;
the verified sum changes from 10 to 20, the accepted Table position advances and
acknowledgment covers the observed change. Pause leaves the second request prepared.
Every control's exact signed duplicate returns its original receipt. This schedule
does not yet inject lost pin/release replies into Follow, revoke the original
caller during selection, rotate credentials, or exercise installed browser reload.

## Retained Table evidence and current disclosure rights — 2026-10-23

The combined public run passes under definition
`38fb0433e2dbce32b39167abb988460d09b813d8f2de519e78fbb8ca732b40e8`:

```sh
nix develop --command zig build test-direct-table-service test-direct-captured-query -Doptimize=ReleaseSafe --summary all -- --captured-only
```

The Table schedule passes 530 typed exchanges. `read_authority` returns the same
native source requirements as an authorized observation, denies a revoked caller,
and remains available for the original object after DROP/name reuse. It agrees
with that object's retained snapshot authority, without acquiring another pin.

The focused single-source capture schedule retains node restart, uncertain
acquisition/release and credential-changing cleanup. `UnifiedResult.open` returns
the exact recorded Table basis after its source pin is closed; its commitment
matches the verified result page. Current revocation denies both metadata open
and page disclosure. The schedule does not run relational, maintained, exchange
or installed SDK consumers unless separately selected. The default full schedule
retains those cases.

The query package passes all 143 tests, including native KV/Document results
whose `table_basis` is null. The focused catalog selection passes 33/33 tests;
retained and borrowed grants cannot use the new authority-discovery action.
Direct contract regeneration and validation pass. Reactive consumer migration
and full repository qualification remain unfinished.

## Direct maintained successors and query fixture migration — 2026-10-23

The direct runner's `--exchanges-only` and `--relational-failures-only` schedules
pass under definition
`38fb0433e2dbce32b39167abb988460d09b813d8f2de519e78fbb8ca732b40e8`:

```sh
nix develop --command zig build test-direct-captured-query -Doptimize=ReleaseSafe -- --exchanges-only
nix develop --command zig build test-direct-captured-query -Doptimize=ReleaseSafe -- --relational-failures-only
```

The exchange schedule now publishes two maintained revisions using one producer,
first with one partition and then seven. A live delete before the first scan
leaves its original two-row result intact; the next revision uses a fresh vector,
assignment and borrowed-read proofs and returns one row. Incomplete attachment
and attachment of the old exchange reject without changing the native decision.
An old borrowed proof cannot read the newer cut. Reconstructed hosts preserve
progress and drain producer acknowledgements before changing assignments.
Retiring the live request publication before either scan leaves the accepted
computation's retained request available. Cancellation closes its history lease
while both results remain readable; explicit query retirement releases the
request and rejects later result reads.

The five failure cases retain work/spill and ordered-overflow assertions. After
the service-reported history gap, a new executor and accepted query identity
acquire a current cut and publish count four, sum six. That query closes its own
lease. The failed original identity, original failure and prior result remain
unchanged after both the restored-service wake and the explicit rebuild.
These runs reconstruct hosts but do not inject lost native receipts or restart
the node. Multiple exchange workers and credential-changing cleanup remain
separate qualification work.

`nix develop --command zig build test --summary all` in
`packages/zig/transit-query` passes all 143 tests: 140 component tests and three
native-contract fixtures. The obsolete actor-store maintained tests are replaced
by the direct backfill/delta, failure and exchange schedules. Table lifecycle and
retained interpretation checks use the public direct capture/source-page
schedules; native KV/Document fixtures remain. The contract fixture uses injected
authorization to reject unsigned, changed, misrouted, stale-epoch and wrong-role
proofs, including changed retention purpose/executor, without publication. It
does not claim a new real-service authority proof. Full repository and installed
caller qualification remain pending.

The migration initially found stale record lengths and the SQL inspection
fixture's removed Table metadata fields. Current native checkpoints occupy 222
bytes and the tested manifest 366 bytes. The fixture now uses direct
interpretation descriptors; parsing remains strict. The direct scalar fixture
also checks the Table catalog resource independently of the query progress
resource. Earlier failed fixture runs are not counted as passing.

## Finite direct capture memory and retirement — 2026-10-23

`nix develop --command zig build test-direct-captured-query
-Doptimize=ReleaseSafe -- --unified-boundaries-only` passes five public cases
under definition `38fb0433e2dbce32b39167abb988460d09b813d8f2de519e78fbb8ca732b40e8`.
An empty Table is captured, renamed and dropped before traversal completes; the
verified empty result preserves its original schema. Explicit result retirement
collects its publication while keeping the completed source pin closed. A stored
600 KiB text value exceeds the normal 1 MiB decoding adapter, records a durable
budget failure and remains readable through a separately acquired current pin.
Explicit adapter and Arrow workspace exhaustion also retain the failure identity,
close the original pin and preserve the stored row. Hosts are reconstructed
during bounded progress. Separate client failures cover both the allocating
writer's `WriteFailed` and the Table HTTP response allocator's `OutOfMemory`.
Both leave the native proposal unchanged, produce no terminal query diagnostic,
and permit the same query to complete with healthy memory.

The schedule exposed a local allocating JSON writer returning `WriteFailed`
instead of `OutOfMemory` while validating a saved grant. Capture now classifies
either error as an adapter budget only when its own fixed allocator records
exhaustion. Failed resize/remap probes do not establish that evidence. Twenty-nine
selected query tests pass across capture, KV/Document sources and allocator
classification. They preserve external publication and poisoned retained-read
errors, exact budget/runtime witnesses, replay, cleanup and later healthy work.
The current native retention encoding stores the input once as the job ID;
failed native job records occupy 248 bytes. These checks replace the superseded
actor-store Table capture/memory fixtures and retain native KV/Document coverage.
The two direct native contract tests also pass, preserving exact checkpoint
encoding and prepared scalar ownership.

This focused schedule does not restart the node or inject lost native receipts.
The full query unit build still fails at the unmigrated maintained actor-store
fixture's call to `TableSource.from`; it is not reported as passing. The broader
current-definition and installed caller checks remain pending. Documentation and
diagnostic inventory/mapping checks pass separately.

## Direct relational failure boundaries — 2026-10-23

`nix develop --command zig build test-direct-captured-query
-Doptimize=ReleaseSafe -- --relational-failures-only` passes five public cases
under definition `fa0ce9cb4eb38397a9ad22078cbf6ca4fc0f8426a0428853fc136553dd13eb52`.
Captured work/spill limits and captured/maintained SUM overflow produce durable
failure records. The overflow input includes a later cancelling value; evaluation
still records the first overflowing row identity and output column. Recreating
the host during bounded steps preserves the result and witness. Captured cleanup
collects abandoned pages while retaining the failed checkpoint. Failed maintained
successors preserve the preceding complete manifest and verified result. Every
case closes its original direct lease.

The gap case replaces one successful history response at the HTTP test proxy
with `HistoryReclaimed`. The coordinator records `TableHistoryGap`, preserves the
last complete revision, and rejects implicit resumption after the proxy restores
ordinary responses. The test waits for the subsequent explicit wake to commit
before checking the unchanged failed identity. This is a service-boundary fault
injection, not evidence of end-to-end disk corruption recovery.

The storage `Table history retention` ReleaseSafe filter passes three tests.
Its new disk-backed case deliberately trims required WAL coverage through the
lower storage test interface, bypassing the Table retention owner. Historical
reads reject without changing the accepted Table root or releasing the lease.
The HTTP owner maps explicit missing/trimmed Table/WAL history to
`HistoryReclaimed`; transport/storage availability failures remain attempts.
No physical history collector is enabled by these checks.

Eighteen selected query tests pass for direct captured bundles/vectors,
historical vectors/scan cursors, finite-exchange vector encoding and source
declaration encoding. They include
truncation, allocation failure, signed grant preservation, independent Table cuts,
alias identity, schema/retirement rejection and fixed scan bounds. These replace
the corresponding actor-store relational fixtures; their runtime behavior is
covered by the public direct schedules. Explicit exchange placement/attachment,
fresh maintained cleanup after credential rotation, older native caller fixtures
and full query/repository qualification remain pending.

## Maintained direct Table queries — 2026-10-23

`nix develop --command zig build test-direct-captured-query
-Doptimize=ReleaseSafe -- --maintained-only` passes under current definition
`fa0ce9cb4eb38397a9ad22078cbf6ca4fc0f8426a0428853fc136553dd13eb52`.
The private disk-backed node runs both a self-join and a join of independent
Tables in one catalog. Each unprivileged executor stores native query progress
outside the catalog resource. The schedule loses the native handle commit after
remote history acquisition, restarts, and recovers the exact original lease.
Accepted changes during backfill do not replace the initial two-row result.
Twelve cancelled row operations form a physical history prefix longer than one
page; a second restart preserves the committed scan cursor inside that prefix.

Explicit wakeups publish the next two logical acceptances, including a no-op,
as separate complete revisions. The verified result reader and exact-successor
delta reader agree on their checkpoints; a changed count has a paired before/
after delta and the no-op has no delta. An empty interval creates no revision.
Cancellation closes every original lease, preserves disclosure of complete
results, and does not preserve source permission after revocation. Restoration
permits a fresh read; retirement requires a consumer reset. An earlier run found
that removing the scan record used the application-key deletion API; switching
to the internal framework write API preserves the reserved-key guard. The
passing schedule includes both logical selection and empty-interval removal.

The query filters `direct history records`, `maintained control`, and `exchange
authorization` pass 13 tests. They cover full-width Table positions, exact source
record/vector encoding, scan alias consistency, control cursor bounds and
exchange authorization binding. These codec inputs do not assert storage
admission. The catalog ReleaseSafe suite passes 123 tests, and the storage
history-retention filter passes two tests. All current generators and independent
contract/signing fixtures regenerate successfully after the definition change.

The prior default captured-query schedule passed its captured phases under this
definition before reaching the scan-removal defect. The successful focused run
does not execute installed SDK consumers or qualify their current artifacts.
The separate failure schedule above covers ordered overflow and an explicit
history-coverage rejection. Exchange and credential-rotation cleanup schedules,
older relational consumers, the full query package and repository checks remain
pending. The two-row cases do not establish throughput or catch-up performance.

## Direct captured Table queries and separate cleanup authority — 2026-10-23

`nix develop --command just test::direct-captured-query` passes against a private
disk-backed local node and signed public native/Table clients. A query worker
with no ordinary Table rights stores progress in a resource independent of the
catalog. The test captures 19 unflushed rows, restarts before pin acquisition,
corrupts successful acquisition and release replies, restarts the node between
attempts, and renames the Table before the native handle is published. Recovery
preserves the original interpretation/frontier and traverses three pages. The
verified COUNT result remains readable after pin release; revoking current Table
rights denies disclosure, and a fresh credential can disclose after restoration.

A second query cancels with a live pin, then rotates the original caller's
credential. The old grant leaves cleanup pending. A separate fresh closure
authorization commits before release, survives a corrupted release response and
worker replacement, and reaches both remotely released and natively closed
state. Immutable source evidence and the original bundle reference remain equal.
The extended direct schedule also passes a malformed fresh cleanup signature:
the control is rejected durably, the pin remains live, and the next valid proof
at the same credential epoch completes cleanup. A third query loses Table access
after admission but before acquisition eligibility. It becomes denied without a
pin, and fresh cleanup after restoring access preserves that absence and failure.
The [fixture](../../../tests/query/execution/direct_captured_query.zig) uses the public clients and real native
hosts; its proxy injects response uncertainty after acceptance, not a fabricated
storage outcome. `CapturedTablePin.observe` supplies read-only closure status.

The Station bindings ReleaseSafe tests pass in `nix develop .#bindings`, including
owned direct endpoint configuration and rejection of caller/role/realm mismatch.
The catalog ReleaseSafe suite passes, including exact closure-signature binding,
rejection of its use as a read grant, and maximum-width source fingerprints.
Documentation checks pass 5,500 local links across 559 files. The direct Table
schema and independent request-signing fixture have been regenerated.

`nix develop .#bindings --command just bindings::direct-captured-python` and
`just bindings::direct-captured-ruby` also pass through their public SDK APIs with
fresh native libraries/ports. They resolve the direct definition and frontier,
compile an unsigned COUNT, and produce exactly the Zig caller's saved authorized
bundle. Missing names remain missing; after recovery, the old name does not
rebind, the renamed definition retains the unchanged schema, and verified results
remain readable under the rotated credential. Python exercises both synchronous
and asynchronous clients. Both callers prepare separate fresh terminal cleanup
controls. These runs use source packages and private nodes; they do not establish
installed wheel/gem qualification or the other languages' runtime behavior.

Python strict checking passes 27 source files. TypeScript type checking and six
query boundary tests pass, covering full-width capture coordinates, independent
resources, distinct cut/retention variants and mismatched lookup-schema rejection.
Those TypeScript boundary tests use a fake port and establish neither authority
nor execution. Rust's library checks and 16 unit tests pass with the freshly built
native libraries. The shared
binding schemas have been regenerated for lookup/capture/cleanup. Documentation
checking passes 5,503 links across 559 files before this evidence addition.

The installed direct capture schedule now passes for all ten languages: Python
(sync and async), TypeScript, Ruby, Rust, C, C++, Java, .NET, Erlang and Elixir.
The command is `nix develop .#bindings --command just bindings::direct-captured-all`;
the recorded run built the packages first, then passed all eight package-directory
options to `zig build test-direct-captured-query -Doptimize=ReleaseSafe`.
Each independently installed consumer resolves the direct definition/frontier,
compiles COUNT, compares the entire authorized bundle with the Zig fixture and
reads the same verified result after rename, restart, pin closure and credential
rotation. Each also prepares a separate cleanup control. C and C++ retain their
owned definition after closing the client; Rust's consumer preserves the SDK's
locked registry dependencies. This proves those public caller operations over
the shared fault schedule; the Zig host still drives execution and injected
uncertainty.

`nix develop .#bindings --command python3 -B tests/sdk_unified.py` also passes
all ten independently installed codec consumers. It checks three source kinds,
nine Boolean bundles, six scalar types, five cell states, 128 columns, uint128,
nested values and malformed-input rejection. These codec checks do not establish
execution authority or recovery; those claims come from the direct schedule above.

The storage `Table ` filtered ReleaseSafe tests pass, including bounded logical
history across restart, accepted no-ops, CREATE/RENAME/ALTER/DROP and current
revocation before disclosure. That component inspection is not yet a public
logical-change feed or maintained-query source adapter.

The direct relational filter passes 12 tests, including exact physical
schema matching, shared alias grants, native-route binding, maximum-width Table
coordinates, every truncated bundle prefix and incompatible-definition rejection.
Two Tables in one catalog require separate pin budgets and distinct pin owners;
their partition/frontier commitments remain independent.
The catalog ReleaseSafe suite also passes after adding retained identity-suffix
reads; malformed coordinates, ordering and an empty initial page reject without
changing sequential coverage. The documentation suite passes its nine ownership
checks, strict types and production site build; local link checking passes 5,505
links across 559 files. The public two-row captured self-join schedule passes:
it uses independent native progress, shares one pin between aliases, replaces
the worker after committed acquisition eligibility, closes the pin and reads a
verified COUNT result. The expanded schedule also passes with two distinct
Tables in one catalog: replacement occurs after the first pin is committed and
before the second acquisition, the vector retains distinct partitions, and both
pins close. Revoking one source's current authority denies result disclosure;
restoring it permits the same verified result. The self-join also passes that
revocation/restoration check. Both cases use two rows per Table and a COUNT with
a post-join filter. The first 19-row combined run exceeded the 240-second deadline.
A separate run showed advancing checkpoints and was stopped before completion;
neither run passed. The lifecycle fixture now uses a two-row self-join in a
separately timed phase, while single-source capture retains its 19-row three-page
case. The one-row checkpoint model's cost on larger captured joins remains a
performance limitation; this fixture does not establish throughput.

The direct point-read extension passes the full catalog ReleaseSafe tests and
the two local native catalog tests. The dispatcher checks both present and absent
keys against a real native authorization fence and suppresses either response
when Table ownership changes after buffering. An executor with no ordinary
Table rights can read only through the original exact-pin grant. The retirement
race asserts native guard denial, separately verifies the resource is expired,
and confirms no new Table authorization registration was published. The reflected
direct envelope and independent signing fixtures are regenerated.

The query package's `general Table` filter passes 16 tests after migrating
descriptor/policy fixtures to direct declarations. These include allocation
failure cleanup, independent recursive bytes, truncation/foreign-definition
rejection, an embedded query arena, multiple Table policy targets in independent
progress storage, and caller/role mismatch rejection before I/O. They use
unpublished definitions and a reference store; they establish no admission or
storage durability. The two `direct native contracts` tests also pass, covering
the maximum native checkpoint key, rejected cut changes and 21 scalar descriptor
families through prepared/neutral query bundles with independently owned values.

The complete public direct schedule now passes with its wide-row phase. A
19-row, 13-column Table has a composite integer/UTF-8 key, nested lists and INT128
values. Its original pin survives column rename, DROP and reuse of the Table
name by another object. Matching and absent composite-key predicates finish in
one source page, while ordinary traversal reads all 19 rows in three pages and
preserves the projected values through Fuze and Arrow decoding. Current
revocation denies both point selections; explicit release makes the original
source unavailable. The same run passes the single-source fault schedule and
both captured relational cases. Catalog tests also pass allocation-failure
cleanup for retained point decoding. Documentation checks pass nine ownership
tests, strict types, the production build and 5,505 links across 559 files.

This is scoped feature-branch evidence. The shared-definition replacement,
remaining generated artifacts, broader caller schedules and older relational
Table paths are still in progress. The full query package currently fails to
compile at those unported consumers; neither `just check` nor `just ci-clean`
has qualified this combined working tree. No milestone or tracking issue is
closed by these checks. Broader multi-source schedules, maintained logical-change
history, remaining caller migration and GC/compaction race coverage remain
separate obligations.

## Station node build profile — 2026-10-26

The [retained control](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/station-node-profile-2026-10-26/report.json)
uses source `9ab5fb64a`. The clean core invocation with a Debug node fails the
unchanged 60-second captured-query completion phase after replacing both host
generations. The first 18 core tasks have passed; later tasks do not run.

With only the node rebuilt as ReleaseSafe, the same Debug administration,
ledger worker, courier and controller binaries pass the complete ledger,
services and lifetime schedules in 115.13 seconds total. The query workload,
60-second phase deadline, five-second native request timeout and all assertions
are unchanged. This sequential correctness control is not a matched latency
benchmark. The owning `just test::station` task now selects that mixed profile,
as the installed Station SDK tasks do. The raw `zig build test-station` target
still honors the selected optimization mode for every artifact.
The changed owning task also passes the full ledger, services and lifetime
schedules at `31b48b73e` plus the recorded task change. This qualifies that
Station task; the complete corrected core lane remains separate.

## Retained-source publication authority — 2026-10-23

The current shared definition is
`f1849ba2a3c5da53b60914a76a25e141790d1d4c4c74adbf3b18be70c24b0677`.
Direct snapshot replies require exact native database/schema/Table authority IDs;
captured pin records retain those IDs for later native publication guards.
Authorization domains now persist an explicit, immutable optional resource
lifetime prerequisite. The previous definition rejects; contracts, binding
resources and independent signing/record fixtures have been regenerated.

The core ReleaseSafe suite passes 122 tests. Its native authority fixture gives
a caller domain access without raw source-resource access, prepares an independent
worker's guarded turn, advances the source deadline, verifies definite guard
denial without maintenance, then materializes expiry and rejects the old prepared
commit. Reopening the engine preserves the binding and denial. This uses the
in-memory page/journal fixture; it does not claim a wall-clock resample after a
transition is prepared. The policy store also rejects lifetime-binding changes.

The query ReleaseSafe suite passes 142 tests, including retained policy IDs,
current Table revocation and rejection of a replacement execution credential
epoch. The local native catalog proof passes. The public direct HTTP proof passes
475 typed calls, checks returned authority IDs through the native guard API, and
preserves exact delegated source/closure behavior across three restarts.
`just contract::check`, diagnostic mappings, inferred-error boundaries and 3,387
outcome projections pass. Documentation checks pass 5,491 links across 559 files.

`just test::server-direct-tables` also passes with a fresh installed local
server: default publication, CRUD/DDL with the old query worker stopped, abrupt
restart, preserved bootstrap intent, deliberate deletion and name reuse. Its
manually signed gateway request now supplies the required `delegation: null`;
omitting the field is explicitly rejected. The first run exposed that stale
fixture and failed before SQL execution; the corrected full run passes.

These proofs establish source authority and retention components. Captured-query
admission, traversal, result publication and physical Table collection still
require integration and qualification.

## Durable-computation pin ownership component — 2026-10-23

`zig build test -Doptimize=ReleaseSafe --summary all` in
`packages/zig/transit-query` passes 142 tests. The new `CapturedTablePin` reference
model checks committed eligibility before direct acquisition, duplicate pin-owner
rejection, original grants across worker replacement, lost acquisition replies,
lost native handle commits, committed closure before release, cleanup denial,
lost release replies and lost native closed-state commits. Both known-handle and
unknown-handle closure paths pass. Partial records and another executor reject.
The fixture uses the native `Turn` proposal API with an in-memory reference store
and modeled remote outcomes; it is not a disk-recovery or end-to-end capture proof.

The catalog's focused ReleaseSafe suites for `direct Table` and `direct read
delegation` pass. `just contract::direct-table-check` independently checks the
309-byte retained grant with Python/OpenSSL bytes and original caller signatures.
Diagnostic mapping/error checks and 5,490 local links across 559 files pass.
The current shared definition remains
`64510390ce1d02e9e93fc04bf00554ca4625ae8b895134fc8cb04e3f5143a96c`;
these additive retention records do not replace an existing stored format.
Captured-query admission, traversal and verified-result integration remain open.

## Exact direct pin closure — 2026-10-23

`just test::direct-table-service` passes 474 typed HTTP calls under definition
`64510390ce1d02e9e93fc04bf00554ca4625ae8b895134fc8cb04e3f5143a96c`.
SQL recovery uses the common direct client's explicit closure operation. The
fixture exercises uncertain acquisition and release, restart, current denial,
and retained pins after rewrite, retirement and name reuse. Recovery without a
known handle rejects a different acquisition frontier for both the original
caller and its delegated executor; the original retained reader remains usable.
Diagnostic mapping and inferred-error checks pass. This qualifies exact remote
closure, not captured-job admission or the decision that a durable job has ended.

## Retained typed Table reader — 2026-10-23

The catalog suite passes **107/107 tests** with `DirectTableReader`. Its new
case rejects changed accepted/logical-change positions, premature completion,
and invalid final-row bytes without advancing the cursor. It checks exact source
row consumption and decodes binary values under the retained schema. Allocation
checking covers partial-page decode failure.

`just test::direct-table-service` passes with **24 typed HTTP calls** after the
reader is wired into the independent caller. The retained source is consumed
after restart, including its original unflushed 64 KiB row. Current revocation
denies both cached-result checks and a completed reader's next call. Explicit
release is repeatable, reopening a released handle returns `QueryExpired`, and
a changed connection is rejected locally. Diagnostic error/outcome checks and
documentation links pass. SQL does not use this reader yet.

## Retained Table page reads — 2026-10-22

The later storage suite passes **55/55 tests** after correcting conditional data
bases at admission. A disk-backed source survives pin acquisition, physical
flush and a canonical no-op before admission, then recovers admitted execution
after reopen. An intervening logical write, foreign partition or future frontier
still rejects. Conditional RENAME likewise survives control progress; replay
preserves the original row receipt. The native dispatcher proof passes a no-op
UPDATE selected from its pinned source, with one matched and zero changed rows.
The catalog suite passes **106/106** and `just contract::check` passes after the
coordinated definition/fixture regeneration.

This changes persisted conflict semantics and selects the shared definition
derived from `transit.native.v1.direct-table-service.2026-10-22`. The prior
definition is an explicit incompatibility case. These checks do not qualify the
in-progress listener, installed SQL migration or automatic point-row flushing.

The subsequent catalog package suite passes **105/105 tests** with the signed
direct request codec. Shared Python/OpenSSL and Zig vectors agree on the complete
request context, signature, Unicode and full-width catalog IDs. New cases reject
missing definitions, modified actions/roles, noncanonical base64, changed row
payload digests, incompatible row interpretations and mismatched mutation shapes.
Binary values, unsigned extremes and negative floating zero survive conversion.
`just contract::direct-table-check` passes its independent schema/signing checks.

`just test::local-catalog` passes with the internal `LocalTableService` dispatcher.
Real signed requests pass through JSON parsing, current native authorization and
disk storage for CREATE admission, hidden pending names, explicit execution,
repeat admission returning the original commit, bulk INSERT, durable pin,
snapshot/schema inspection, row scan and release. Inspection leaves the native
head unchanged. Transferring Table ownership after response buffering denies
the complete page; regrant permits release. This test exercises the dispatcher
in process, not a network listener, installed launcher or SQL adapter.

The following catalog run passes **106/106 tests** with `DirectTableClient`
response validation. Its negative cases reject unrelated contexts, changed
operation IDs, impossible changed counts, wrong accepted partitions, inconsistent
terminal phases and wrong result kinds. The native dispatcher test also passes
every returned envelope through this validator and rejects altered page byte
counts and pin attribution. The client's HTTP method compiles; a network call
through it has not yet been qualified here.

The pinned storage suite passes **54/54 tests** with `inspectSnapshot` and
`scanSnapshot`. New disk-backed cases traverse thirteen mixed unflushed WAL and
segment rows across flush, schema rewrite, DROP and actual owner reopen. They
retain the original two-column interpretation and exact accepted position,
enforce independent row/byte page limits, and reject foreign or fabricated
cursors and released handles. Variable-length returned values remain valid
after the Table owner and its caches are destroyed. A final injected policy
denial discards buffered values and also denies empty end-of-source metadata.
Repeated inspection leaves the Table root unchanged.

`just test::local-catalog` passes with the new catalog read operations under real
native authority. A domain owner without raw-resource access can acquire and
read its pin. Another pin principal rejects. Ownership revocation denies page
delivery and release; regrant permits release even when ordinary data capacity
is exhausted. Returned pages and schema use caller-owned allocations after the
temporary catalog view closes.

This qualifies bounded retained source pages, not public HTTP/SQL result
streaming, service scheduling, a shared catalog cut or physical collection.

## Integrated vector execution

[Issue #71](https://github.com/spoke-sh/transit/issues/71)'s integrated query runtime is
**`5b3d1ba6`**, based on merged `243df508`. File/general Table execution uses
bounded typed columns; logical, Unified and relational callers share kernels.
Portable computation and one worker remain defaults after measured AVX2 and
worker comparisons. Public progress formats, source/page validation boundaries,
current-right checks and publication limits are unchanged. Relational execution
retains its one-source-read/one-group-update quantum and canonical order.

The complete qualification record (archived)
covers **all 79 ordinary tasks**: core 22, growth 30, experience 7, launchers 2
and bindings 18. Every task runs in a pristine committed-source clone with locked
dependencies. Core, experience and launchers are complete clean lanes. Growth
combines its completed fifteen-task prefix with fifteen tasks in a new clone;
bindings combines its completed five-task prefix with thirteen tasks in separate
clones. The unchanged inventory is checked for exact coverage, without omissions
or duplicate credit. These are composed results, not five complete single runs.
The record identifies each source revision, command, result and log hash, and
archives the orchestration scripts for audit. Full reproduction uses
`nix develop --command just ci-clean`; individual lanes use its `--lane` option.

Full `just check` passes at **`83bc1e2e`**. Standalone Fuze ReleaseSafe tests cover
copied rich values, allocation failure, oversized outputs surviving executor
release, first-error frontiers and ordered source rejection. Seeded tests add
32 rebatching inputs for projection, COUNT and ordered SUM and 32 worker
partitions over all five states, portable/AVX2 and 1/2/4 workers. Shared admission,
contention, cancellation and held-output tests preserve memory and control gates.
Benchmark evidence tests reject incomplete/incorrect matrices, regressions and
stale successful reports.

The real Unified KV/Table/Document proof passes frozen upload retry,
worker/node/disk-store restart after staging, complete manifests, prefix
revocation and source-pin release. Flight passes its enabled TLS/ADBC, exact-value,
replacement and current-denial schedules. The independent 315-case relational
oracle, actual Board relational browser, installed TypeScript/Python relational
callers, all ten existing language SDKs and their cross-language ring pass within
their documented profiles. The ordinary suite includes all 190 file CLI cases.
Cold maintenance completes 26 exact revisions, drains three arriving updates to
zero backlog and preserves prior complete results through schema/DROP failures.
Both native exchange layouts preserve exact retries, checkpoint validation,
fenced handoff, source-expiry refusal and original publication bounds.

Qualification exposes two fixture corrections: an idle retained snapshot must
be renewed during long mutations, and transient catalog observations can retry
within their original call/operation deadlines. Renewals preserve the same
snapshot, resource and hard deadline; explicit expiry/revocation schedules receive
no renewal. Read retries do not reconstruct or repeat uncertain submissions.
The corrected cold proof records four renewals. Two earlier Board provisioning
timeouts remain failed attempts; the final clean experience lane is separate.
No timeout, lease, storage quota or publication ceiling is raised.

An installed .NET requester also crashed at an unmapped instruction address.
No original core stack is available. Inspection found per-owner library unloading,
the same unsafe lifetime documented in the [Rust investigation](sdk.md#rust-native-lifetime-investigation--2026-09-30).
A new real-I/O mapping assertion fails deterministically against the old loader.
Correction **`48f6adff`** retains bounded shared code images through detached worker
exit while still closing native handles/buffers. Repeated opens, extraction cleanup,
changed/missing overrides and the sixteen-image bound pass. The complete corrected
.NET task runs at **`83bc1e2e`**, including the catalog-read fixture correction;
the installed cross-language ring also passes with the corrected loader.
Reproduce with `nix develop .#bindings --command just bindings::dotnet-sdk-test`.
Failed and interrupted earlier attempts remain in the record.

The [measurement account](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/fuze_benchmarks/results/2026-10-13-pipelines/README.md)
retains 960 wider pipeline, 120 kernel/pipeline, 324 real file and 180 file-worker
samples, plus 20 paired native-control processes. All independent results,
24 wider/default checks and 115 original int64/file checks pass. Failed SUM
trials and a mismatched compiler-target comparison remain recorded. Hardware
counters are denied on this host; no unavailable metric is counted as evidence.
The measured source remains `5b3d1ba6`; later SDK/fixture and evidence changes do
not silently replace it.

The baseline-target Fuze package passes on the host and under emulated Nehalem:
312 passed, one AVX2-hardware test skipped, zero failed. Independent checkpoint
bytes and restored execution run under both. A separate forced-dispatch probe
executes AVX2 natively and checks `UnsupportedVectorCpu` under Nehalem, with no
result stdout or illegal instruction. The emulated skip is not an AVX2 pass.
Native recovery and emulated CPU checks are separate experiments. These local
Linux x86_64 results do not establish another hardware profile, a latency SLO,
a universal SIMD/parallel speedup or new join/maintenance algorithms. Hosted
execution status is reported separately in the PR.

## Integrated relational qualification

[Issue #70](https://github.com/spoke-sh/transit/issues/70)'s selected implementation is
qualified at **`85861c88`**, integrated on the Table foundation `07918d7a`.
The complete record (archived)
contains all **79 ordinary tasks**, with five complete clean lanes at that same
committed revision: core 22, growth 30, experience 7, launchers 2 and bindings 18.
Each lane runs `just ci-clean --lane <lane>` from an isolated disk-backed clone,
with locked dependencies and no inherited workspace build outputs. Full
`just check` also passes at that revision. Later evidence/documentation commits
are identified separately; they do not silently become the tested source.

| Selected package                       | Executed evidence                                                                                                                                                                                                       |
| -------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Neutral semantics and finite execution | [315-case independent oracle, captured jobs and recovery](#captured-relational-owner-and-results), [resident spill growth](#relational-resident-growth)                                                                 |
| SQL and public callers                 | [Neutral ABI/port](#neutral-relational-caller-pages), [installed TypeScript/Python](sdk.md#installed-interactive-relational-sdks), [explicit Board sessions](interfaces.md#explicit-relational-board-sessions), console and grammar checks |
| Complete changes and maintenance       | [Snapshot/tail](catalog.md#complete-table-history-and-snapshot-tail), [ongoing input and failed successors](runtime.md#ongoing-maintenance-and-failed-successors), [mutation costs](performance.md#complete-history-mutation-cost)                        |
| Bounded exchanges                      | [Native fault schedules](#relational-exchange-faults-and-checkpoint-growth), [real disk exhaustion](#relational-physical-capacity), independent routing and rebatching fixtures                                         |
| Worker reassignment                    | [Recorded single-authority handoff](#recorded-manual-worker-handoff), paged checkpoints, stale credentials, source expiry and fenced restore refusal                                                                    |
| Named activation                       | [Immutable definitions, authorization and explicit activation](#named-relational-definitions), complete revisions/deltas and native overflow recovery                                                                   |

The record retains both earlier clean attempts. One fails on the legacy growing
Table test's assumption that every non-point read is the creation-prefix page;
the corrected assertion validates the exact bounded Table-history head prefix,
returned head key, revision and STH1 value. Board's 41-row provisioning reaches
its original 60-second deadline during three concurrent attempts, including two
with four physical cores and disjoint CPU sets. The focused rerun with eight
physical cores passes without changing that deadline;
the final clean experience lane is recorded separately. Interrupted lanes are
not passed checks. No timeout, snapshot lease, resident-page or native mutation
bound increases substitute for qualification.

These are local functional checks on a shared host with ext4-backed runtime
scratch. They do not establish a latency SLO, sustainable input rate, global
snapshot, automatic placement or distributed write authority. Physical capacity
and the focused relational browser proof are separate from the 79 ordinary
checks. GitHub-hosted execution and any external billing failure are reported
separately from these executed results.

## Relational physical capacity

`nix develop --command just test::relational-capacity` passes against the direct
Table owner and native local storage on a private **2 GiB ext4 image**. A grouped
LEFT JOIN retains a partial captured checkpoint; a separate exchange retains
accepted producer/receiver state. Filling the filesystem to block exhaustion
causes real `ENOSPC`, and both attempts return `AuthorityUnavailable` without
changing the canonical digest of any retained computation entry. Health remains
observable. Only a **512 MiB recovery reserve** is released before restarting the
same authority; the filler remains allocated through complete result validation.

The captured result verifies grouped COUNT/SUM and NULL for an unmatched row.
Its replacement records fresh ownership. The exchange executor is killed after
its atomic checkpoint, then restores the same bundle, source vector and borrowed
proofs. Recorded worker handoff, one/seven-partition successors and original
lease cleanup complete without replacing that checkpoint. Storage refusals take
0.141/0.238 seconds; health reads take 0.001 seconds each. Restart through complete
result and cleanup takes 113.849/501.622 seconds for capture/exchange. These are
shared-host observations, not latency guarantees or power-loss qualification.

Two earlier attempts failed in the fixture's disk-filling setup before exercising
Transit under pressure. The corrected driver reserves extent-metadata space for
the initial allocation, consumes the tail in bounded steps and uses read/write
file descriptors. Private executable copies use the pinned interpreter inside
the owned container. This schedule does not qualify a remote storage provider.

The historical **2026-10-12** schedule used the previous Table owner, native disk
Ursula and owned MinIO on a **2 GiB ext4 image**. Real 32 MiB allocations failed with
`ENOSPC` after leaving 4 MiB available. Both an active captured checkpoint and
accepted exchange work refused advancement without changing their recorded heads.
Releasing only a **512 MiB preallocated reserve**, retaining the filler, and
restarting the same node/store permitted exact recovery and bounded advancement.
Both complete results agreed with the independent oracle afterward.

That schedule took **487.562 seconds**, including both partition layouts,
handoff faults and source lifetime expiry. Captured/exchange refusal takes
24/49 ms; health reads take 14/8 ms; reserve-release/restart/first-advance takes
0.634/1.175 seconds. Those are finite shared-host observations during other
qualification, not latency or sustained-throughput claims. The [record and
retained failed fixture attempt](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/relational-capacity-2026-10-12.json)
include binary and raw-log hashes. The physical task remains an explicit Linux/
Docker reference task, separate from ordinary clean tasks. The historical result
does not qualify the current direct owner or expand its provider support.

## Relational exchange faults and checkpoint growth

The expanded `just test::relational-exchanges` schedule passes in **305.707
seconds** on one native authority, disk Ursula and owned cold storage. One- and
seven-partition layouts retain exact oracle results through the recorded worker
handoff and accepted-command receipt losses. Both checkpoints contain **270
entries**, including 257 explicit application records scanned through bounded
pages. The schedule observes **669 turn responses**, at most four mutations and
256-byte values.

A persistent authority outage, missing/corrupt checkpoint and denied source keep
restoration fenced. Truncated reads and corrupted published exchange segments do
not acknowledge corrupted data; receiver source denial preserves its head.
Terminating the foreign source owner expires its native resource and blocks a
separate fenced restoration; own-resource query retirement still succeeds. This
is lifetime expiry, not a TTL or physical deletion claim. The [exact record,
logs and failed attempts](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/relational-exchange-faults-2026-10-12.json)
retain the narrower earlier schedules separately. Physical ENOSPC, provider-bound
workers and distributed write authority are separate qualifications.

## Relational resident growth

The query package's generated-source/disk-spill component test completes **14,060
input rows**, **7,030 groups** and **7,030 output rows** with an explicit combined
operator/spill resident bound of **94,905 bytes**. Its **759,240-byte** private
spill and **182,829 charged result bytes** both exceed that bound; even the
input's int64 value bytes exceed it. All canonical group keys and counts agree
with an independent arithmetic expectation without collecting input or output
rows in memory. Execution uses **21,092 logical steps**.

The complete query package unit task passes, including this case. Exact source,
raw log hashes and the initial wrong measurement-field compile attempt are in
the [growth record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/relational-resident-growth-2026-10-12.json).
This proves component resident accounting and disk-spill growth. Generated input
is not native Table ingestion; the bound excludes transport/process runtime, so
it is not a measured RSS or provider-amplification claim.

## Named relational definitions

[Exact implementation revision, binary/log hashes and retained attempts](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/named-relational-2026-10-12.json)
record the naming slice separately from broader query qualification.

`just test::named-relational` runs the application-owned naming layer above the
real captured/maintained owners on a native node and disk Ursula. The independent
`tests/named_relational_records.py` fixture pins every control/record layout,
full-width object/revision/namespace, exact name keys and definition digest. It
also runs in the ordinary unit task. The native task belongs to the growth lane;
the ordinary suite now has **79 tasks**.

The application package units pass missing/truncated/foreign record rejection,
canonical identifier bounds, administrator denial, allocation/quota rollback,
explicit policy admission and both activation lifetimes. A 67-revision history
retains exact earlier definitions and original query attribution using three
mutations per publication, with no total-history resident list. Retrying an
earlier revision or permission after later publication recovers its original
record without changing the current name or reinstalling an older grant.

The completed native schedule passes in **146.815 seconds**, observing **408
turn responses**, at most four mutations and 256-byte values. It checks
publication without activation, lost definition/authorization/admission receipts,
node/disk-store restart and fresh workers, captured output, current source denial,
immutable attribution after a name replacement, same-resource maintained history
and exact complete delta retries. Three initial revisions reach the changed
right-join result. After deletion and explicit no-op successors, inserting
`[MAX_I64, 1, -1]` fails revision **9**, preserving complete revision **8** and its
manifest. The retained witness identifies output 2, right operation 7, ordinal 1.
A lost failure receipt also recovers exactly after worker/node/store replacement.

Application units, independent fixtures, verification ownership and diagnostic
mappings pass. Full `just check` passes the source, contracts, frontends and
documentation build; the additional old-policy retry assertion passes its focused
unit rerun afterward. The first native compile used an enum tag instead of the
control union value; the second run's assertion expected plain integers instead
of the actual typed envelopes. Both failures and successful reruns remain in
`.cache/relational-intake/named-*`. SQL declaration and foreign naming transports
remain outside this typed/Station message profile. No external effect is
dispatched by the definition, result or delta operations.

## Neutral relational caller pages

[Exact revision, budgets, logs and retained attempts](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/relational-callers-2026-10-12.json)
record the caller boundary separately from durable owners and SDK consumers.

`just test::relational-callers` runs the real Station query port and C ABI over
signed catalog routes, a native node with eight resident pages and disk-backed
Ursula. One-resource aliases and two-resource joins produce three exact grouped
rows each. The neutral EXPLAIN/open and typed executor agree on their prepared
plan hashes. Active open, current-page and last-close retries preserve identities;
changed references, skipped/old ordinals and references from a replaced host
reject. Current right-source denial blocks re-reading a cached left-join prefix.
Output quota failure preserves the original cause and incomplete status. Ordered
`[MAX_I64, 1, -1]` SUM fails with the second contributor's identity and original
output expression, under current source disclosure checks.

The initial completed schedule passes in **7.432 seconds**, 63 port calls and a
maximum 1,603-byte response (`neutral-native-cut-fixed.log`). The expanded
plan-agreement and ordered-overflow schedule passes in **10.258 seconds**, 68
calls and the same maximum response (`neutral-native-final.log`). These are
small local fixtures, not throughput or large-output/RSS qualification. Both
use 16 MiB executor-resident and spill budgets, an 8 MiB result budget, 1,000 rows,
100,000 operator/request/spill-work limits and two source pins. The ordinary task
inventory now includes this focused caller proof.

The focused query package and Station ABI suites pass; the TypeScript binding
check passes 57 tests. `just test::query` also passes the existing disk query
staging/sealing/recovery/publication/delivery schedule with 41 rows and 22,880
bytes. Full-width neutral codec tests preserve signed minimum, unsigned maximum,
20-byte stable row identity and null. Generated schemas and resources for all
binding languages agree with the same Zig types; this is not installed idiomatic
SDK relational qualification.

Failed attempts remain in `.cache/relational-intake/`. The first native fixture
incorrectly compares complete alias cuts, including their intentionally distinct
Table schemas; it is corrected to compare resource/revision/commitment. A later
fixture expects the generic ambiguity name instead of the owner's specific
`AmbiguousRelationalColumn`; the actual located diagnostic is preserved. Earlier
compile logs retain a shadowed name, nullable location-pointer mismatch and two
Zig error/statement corrections. Initial full checks stop at the new unconfigured
interface's missing semantic mapping and then its missing independently reviewed
outcome cases. The mappings and all **3,239** executed outcome projections now
pass. Installed SDK wrappers, Board, foreign durable lifetimes and committed-HEAD
clean qualification remain separate gates.

`check-neutral-callers-outcomes.log` passes the full repository check, including
root units/examples, contracts, diagnostic projections, CLI, frontends and the
production documentation build. Final review then tightens malformed cursor
classification, validates the typed session's configured route count and preserves
the original protocol rejection when a diagnostic performs a current-rights
check. The focused Station ABI suite passes those changes
(`neutral-abi-reviewed.log`); the final native schedule passes in **10.573 seconds**,
**72** port calls and a 1,603-byte maximum response
(`neutral-native-reviewed.log`). It also asserts the overflow contributor's exact
ordinal. These are working-tree executions; final committed-HEAD clean validation
remains required before pushing.

## Maintained relational revisions

The typed owner records complete Table-history bases, recomputes each through the
finite executor, merges complete results into paired deltas, and publishes one
manifest/root atomically. Idle work requires an explicit host wake. This is not
a throughput claim or automatic SQL activation. The source/resource, operator,
workspace and cumulative-state limits are in the
[relational contract](../../../contracts/RELATIONAL_V1.md#maintained-table-owner-operations).

Executed local checks use the pinned development environment. The Fuze package's
`zig build test` passes delta identity/basis checks, duplicate projected values,
first/last outer-match identity ordering, null-first group order, paired updates,
truncated/foreign encodings and shifted output ordinals. The query package's
`zig build test` passes history-vector capture/roundtrip, consecutive transaction
selection, same-resource two-Table atomicity, frozen backfill, gaps and current
denial. Independent `python3 tests/relational_records.py` checks exact control,
work, continuation, delta-descriptor and key bytes rather than deriving them from
the Zig codecs.

The reference-store maintained-owner test rebuilds its workspace every turn and
repeats uncommitted proposals to compare complete decisions. It preserves the old
visible manifest through private staging, includes each no-op source transaction,
checks paired aggregate deltas, rejects stale continuations, and stops at ordered
SUM overflow while preserving the last complete result. This fixture is an
in-memory transition check, not a native authority or durability proof. Initial
attempts fail on a shadowed Zig name and an explicitly undersized fixture resident
budget; the fixture now budgets the exported owner base plus its workspace.
Passing logs are `.cache/relational-intake/fuze-maintained-delta.log` and
`.cache/relational-intake/query-maintained-owner-budget.log`. The full enclosing
native Table/captured regression also passes in 229.689 seconds, 720 turns and
225 sends; that earlier invocation does not execute the new maintenance schedule.

The real maintained schedule is `just test::relational-maintenance` through
`tests/relational_maintenance_native.py`. It checks every recorded basis against
the independent finite Python interpreter and applies each complete delta to a
separate consumer relation. Its delayed-backfill, lost-receipt, disk-restart,
both-side-change, outer-match, cursor and current-denial gates pass in the
disk-backed run below. Raw native attempts are retained under
`.cache/relational-intake/native-maintained-*.log`.
The first native attempt fails during fixture provisioning because it tries to
recreate the captured proof's existing source association (`StaleAssociation`).
The fixture now reads and reuses that exact association, rejecting a different
resource/required flag. Initial full-check attempts stop at the newly added
caller-outcome projections and then the reviewed delta-validation inventory;
neither is counted as a complete passing check. The reviewed outcome task passes
3203 projections across 29 declared surfaces. The hot-only native rerun reaches revision 5, then fails when Ursula's
64 MiB total hot-storage limit returns `ColdBackpressure`, surfaced as
`AuthorityUnavailable`. This is retained as a failed run, not recovered completion.
The dedicated ordinary growth-lane task now selects the existing disk-backed
cold-store fixture (`--maintained --cold`), retaining its 8 MiB hot/cache limits;
it does not raise the hot-only bound or expire history. The general Table and SDK
schedules remain separate from this longer growing-history proof.

The [cold-store record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/relational-maintained-2026-10-12.json)
passes with the implementation committed as `79a8246d`:
15 complete revisions (five changing successors, nine no-op successors and the
initial result), 929 maintenance turns, 524.093 seconds and 104,216 retained
logical query-state bytes. Every basis agrees with the independent interpreter;
retrying each delta produces identical identities, pairs and manifest evidence.
Delayed backfill, a lost accepted receipt, node/disk-store restart, fresh owner,
current denial after a visible prefix, exact old-position resume and own-resource
retirement all pass. The enclosing Table/captured/logical-type fixture takes
776.149 seconds and 1,649 turns, retaining the four-mutation/256-byte limits.

At fixture completion the cold store contains 531 objects and 139,446,494 bytes.
This includes the entire Table/captured/maintenance fixture and native storage
history; it is not solely query-state amplification. These are observed costs,
not sustainable throughput, latency guarantees or an ongoing-input catch-up
measurement. At that earlier slice, clean integration and the additional failure/
ongoing-input schedules were still open. The [integrated qualification](#integrated-relational-qualification)
and [expanded maintenance schedule](runtime.md#ongoing-maintenance-and-failed-successors)
record their subsequent results without broadening this earlier experiment.
Reference-store failure checks above are not native failure qualification.

## Relational exchange transitions

The typed exchange records explicit logical partitions and immutable source
segments, distinguishes acceptance from consumption, enforces credits and
cumulative retention, and requires empty-partition terminal coverage. The
[contract](../../../contracts/RELATIONAL_EXCHANGE_V1.md) names the one-authority/manual
placement profile and excludes automatic placement or distributed write authority.

Pinned Fuze `zig build test` passes all 315 independent finite cases after
repartitioning/rebatching through `FXS1`, for one partition/one-row batches and
seven partitions/four-row batches. Partition arrivals are reversed and every
operator step is checkpointed/restarted. Original bag identities, NULL behavior,
group order and first checked-overflow witness agree with the independent Python
interpreter. Thirty routing cases and exact wire/control bytes come from
`python3 -B tests/relational_exchange.py`; no production codec generates expected
bytes. The earlier memory and immutable-index runs remain enabled.

Pinned query `zig build test` passes the reference-store exchange schedule at
1/7/31 partitions and 1/2/4 rows per segment. It restarts private staging,
repeats uncommitted decisions, retries accepted notices before/after consumption,
retires producer bytes after acceptance, denies producer rereads and still reads
the receiver copy. Every required empty partition completes explicitly; the
native paged index restores source order and the actual finite executor agrees
with separately enumerated join pairs. Reordered notices and credit pressure
remain unaccepted; cumulative quota failure preserves accepted records and
own-resource closure. Producer quota is reserved before staging, conflicting
pending bytes reject, and exhaustion retains every offered segment. Receiver
reservations cannot be spent by later channel registration. Current source denial
prevents disclosure after a prefix.
These use a reference KV store and synthetic authority, not a native durability
or fencing proof.

The producer-cursor continuation passes reference-store schedules with one or
three logical workers, seven partitions and one- or four-row batches. Each
attempt reads at most eight source rows; interrupted proposals reconstruct the
same pending segment, and every row/empty partition appears exactly once across
the assigned workers. Eligible notices retry after publisher retirement without
redirecting their destination. Source denial blocks retry while own-resource
acknowledgement remains possible. These are worker-layout transition tests,
not native physical movement proofs. Frozen Table-history vectors admit captured
inputs separately from maintained successors; a captured vector cannot be
reinterpreted or advanced as maintained work. Native retained pins still require
the capturing PID. Passing logs are `query-exchange-producer-fixed.log` and
`query-exchange-history-basis.log` under the same intake directory. The final
`query-exchange-producer-final.log` also passes the independent 162-byte cursor
fixture and the combined producer/history continuation. An initial producer
fixture used the wrong output-field name and failed compilation; it is not
counted as an executed pass.

Maintained attachment passes the pinned query suite at one and seven partitions
(`query-exchange-maintained-attachment.log`, then the complete
`query-exchange-maintained-wire.log`). It selects exchange execution before
activation, waits without operator mutations for complete coverage, computes the
original frozen result after a live Table update, and waits for a new attachment
at the next successor. Reusing the previous exchange for that successor rejects.
Every operator checkpoint still reconstructs on each turn and repeated proposals
produce identical decisions. `tests/relational_records.py` independently supplies
the exact `RMX1`/`RMI1` bytes, including truncated/foreign-definition rejection.
This reference-store result does not establish the native exchange host gates.

Initial attempts expose fixture name/API errors, a row key exceeding the native
32-byte limit, and a quota fixture that had not actually filled its admitted
capacity. The implementation uses 32-byte row keys; the quota schedule now fills
the remaining space before requiring rejection. Passing logs include
`.cache/relational-intake/fuze-exchange-oracle.log`,
`query-exchange-execution.log` and `query-exchange-wire-fixed.log` in that same
directory. The full `just check` run in `check-exchange.log` passes before the
final producer/reservation quota additions; the later query package run in
`query-exchange-quota.log` passes those additions. Diagnostic outcomes pass
3,233 projections across 29 surfaces. An earlier new exchange-conflict fixture
incorrectly inherited native rejection evidence; the reviewed projection
preserves uncertain-send semantics.

`just test::relational-exchanges` passes the native disk/cold-store host schedule
in `exchange-native-view-lifecycle.log`.
[Exact source, binaries, measurements and failed attempts](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/relational-exchanges-2026-10-12.json)
are retained separately. One partition/one producer/one-row
batches completes in **71.453 s / 192 turn responses**, retaining **11,436**
logical receiver bytes. Seven partitions/three producers/four-row batches
completes in **111.750 s / 242 turn responses**, retaining **17,252** bytes. Both
publish the independent grouped left-join answer through the actual maintained
owner, with **10,422** logical operator/result bytes each. Four rows per source
include duplicate hot keys, NULL and unmatched keys. All 2/14 channels consume
explicit terminal coverage; receiver credit is one segment and selected producer
read fan-in is one resource. Every host invocation reconstructs its state.

Both layouts lose a receipt after producer staging and at receiver acceptance
before consumption. They restart the node and disk Ursula, replay the exact
saved proposal, replace producer/receiver native generations and reject stale
sessions. Reversed worker scheduling retries outstanding notices until accepted;
acknowledgements clear only their matching pending notice. This exercises crash
replacement with existing credentials, not the recorded credential-changing
handoff protocol. The enclosing fixture takes **188.327 s**, observes at most
four mutations/256-byte values, and retains **198 cold objects / 52,007,898
bytes** across setup and both layouts. Logical charges do not measure physical
provider amplification. Turn-response counts include accepted exact retries.

The first native attempt fails `PendingOperation`: the fixture tried to change
resource selection during a prepared delivery. The corrected host changes views
only between turns. A preceding compile command used a nonexistent task name;
the actual native probe compilation and run are separate passing evidence.
The recorded handoff schedule below extends this evidence. Native exchange
payload corruption/ENOSPC/current-denial schedules, ongoing-input measurements
and committed-HEAD clean verification remain open.

### Recorded manual worker handoff

Pinned client `zig build test` passes phase recovery, stale execution progress,
changed credentials, malformed/truncated records, missing checkpoints and
complete ordered state scans. `python3 -B tests/worker_handoff.py` independently
encodes the canonical manager record and SHA-256 digest of **10,003 entries**;
the client scans them in **1,251 eight-entry pages** with constant resident
buffers. `worker-handoff-independent.log` records that passing package run.
The native record is a trusted manager's private fsynced file; native history
remains execution authority. No distributed manager or provider binding is used.

`just test::relational-exchanges` passes the extended schedule in
`exchange-native-handoff-final.log`.
[Source, binaries, raw measurements and earlier runs](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/worker-handoff-2026-10-12.json)
record **197.044 s** overall, **74.608 s / 195 turn
responses** for one producer and **117.366 s / 250 turn responses** for three.
Each layout transfers one producer after an acknowledged segment and an eligible
unacknowledged segment. Its **12-entry** checkpoint includes publication bytes,
scan progress, eligibility, acknowledgement and original pending notice. The
replacement keeps the old segment's physical epoch and both maintained results
still agree with the independent oracle.

The manager process is reconstructed at each phase; the node and disk store are
restarted at every recorded boundary. Lost receipts after native suspension,
conditional resume and key rotation retain and replay the original root-signed
request before recording the successor phase. Missing/corrupt checkpoints and a
revoked source grant block restoration without activation. A known pending
worker request blocks handoff admission until reconciled. After activation the
old key fails authenticated identity reads, and the new key resumes the original
cursor with existing resource grants. Physical test workers are finite process
invocations whose exits are observed by the fixture.

The run retains **204 cold objects / 53,583,110 bytes** across setup and both
layouts; logical receiver/operator charges match the earlier exchange run.
It observes at most four mutations and 256-byte values. Earlier passing handoff
runs (`exchange-native-handoff-first.log` and
`exchange-native-handoff-receipts.log`) cover narrower checkpoint/receipt gates
and are not substituted for the final schedule. Source-expiry injection,
unavailable revocation authority, physical checkpoint cardinality growth and
power-loss behavior remain separate gates. The full clean suite still needs a
committed source revision.

`just check` passes in `check-worker-handoff-docs-fixed.log`, including generated
contracts, the independent fixtures, Zig units, CLI/semantic diagnostics,
frontend checks and documentation build. Its predecessor
`check-worker-handoff.log` fails the documentation ownership rule because an
Internals explanation embedded a repository task command. Reproduction commands
now live in this proof ledger; the public explanation links here. The failure is
retained and is not counted as a passed full check.

## Relational contract and oracle intake

The finite continuation implements `RelationalExecution` and `RelationalSql`.
The executor agrees with the 15 independent named cases, including first failing
contributor/output across groups. It rejects source/store failures and exhausted
resident/work/result budgets without completion. The focused task passes 54 Zig
tests including dependencies; the standalone Fuze and query Debug suites pass.
The query suite includes 901 disk groups inserted in ascending, descending and
interleaved order, replacement and ordered enumeration, plus quota, cancellation,
short-record and digest failures. A 600-row/300-group execution uses that actual
disk map. These storage tests use temporary OS files, not durable job recovery.

The first native attempt fails because its fixture declared SQL INTEGER (int32)
for an int64-only operator. Correcting the fixture to BIGINT preserves the
operator restriction. The subsequent `just test::typed-tables` passes in 129.492 s,
including six duplicate inner-join pairs, three grouped left-join rows, empty
grouped/ungrouped results, same-resource cut equality, self-join multiplicity,
frozen results across UPDATE and current policy denial. Existing exact caller and
owner lost-receipt recovery and the 28-descriptor Table matrix also pass. No SDK
language was selected in this run.

The subsequent cross-resource attempt exposes a proof setup error: granting the
same caller again advances its incarnation and invalidates the first resource's
grant. The fixture now reuses the established caller when provisioning the second
resource. The retry passes in 146.271 s: independently frozen resource cuts,
reused numeric catalog/object IDs without aliasing, retained rows across UPDATE,
and denial when only the second catalog revokes reads. It also executes opt-in
console JSON results, complete coverage, EXPLAIN and precise ambiguous-column
diagnostics. Immediate private spill unlinking is included. The full native run
records 481 turns, 201 sends, at most four mutations and 256-byte values per turn.
The reported representative relational query uses 50 source requests, 474 spill
bytes and 3153 bytes of accounted heap; these are observations, not latency or
memory-wide guarantees. An earlier console run was interrupted after fixture
edits during its build and supplies no passing evidence. Committed-head clean
qualification remains pending.

The complete `just check` for finite implementation `bc68b688` passes: root
unit tests, reviewed diagnostic mappings/outcomes, real CLI diagnostic cases,
console history, Board checks and the documentation build. Earlier attempts
failed on missing new diagnostic expectations and missing relational SQL
presentation routes; the mappings and executable projections now agree.
This check precedes the additional Station view work and does not qualify it.

### Captured resource vectors and publication guards

The native definition is replaced by
`e18e8959687c62017860bd73be9c8f062aaaa5fa68aa37c2542bcec9e86375d5` for explicit
`current_views` publication conditions. Public schemas, bindings, current
fixtures and independent signing hashes/signatures are regenerated together.
Historical records retain their original identifiers. Missing/foreign definition
rejection is preserved; this does not migrate or reset accepted histories.

Station's unit proof checks registered views, exact shared retention slots,
bounded caches, one writable resource, invalid/duplicate selections, sticky read
failure and frozen pending work. The core proof distinguishes ordinary frozen
observations from guarded revisions: missing/duplicate guards reject; an advanced
guarded resource leaves input progress and view closure unchanged; native current
rights still gate publication. Unguarded snapshot behavior is preserved.

`just test::growing-station` passes the additional two-resource schedule, lost
additional-view and retention replies, exact receipt recovery, foreign revision
guard rejection, native revocation, two retained roots and release after a new
activation and disk node/store restart. The existing 40/41-row Table schedule,
poisoned read, lost turn reply and six retained-page continuations also pass.
The run records 143.894 s for the existing write segment and 50.02 s for its
recovery segment, with 64 write-cache pages, one recovery-cache page and 94 cold
objects. These timings are observations of this proof, not service objectives.

An initial test incorrectly expected an ordinary read-only view to conflict when
its resource advanced. The state contract intentionally preserves that snapshot;
explicit guards now provide the required separate condition. The next attempt
reaches revocation but expects generic `Rejected` instead of the client's
specific `AccessDenied`; the corrected retry above passes. Earlier root checks
also identify stale signing expectations during cutover; independently recomputed
Python/OpenSSL fixtures correct those expectations. None of these failed runs is
counted as passing evidence. The subsequent complete `just check` passes,
including root units, diagnostic projections, generated contract drift, CLI,
Board and the documentation build. Committed-head clean qualification is pending.

`RelationalCodec` owns complete immutable schemas and the prepared identity in
its definition-bound artifact. Root tests cover independent identity agreement,
input-buffer ownership, allocation failures, every truncated prefix, foreign
definitions, schema substitutions and trailing bytes. Resource vectors, guards
and plan artifacts alone do not qualify durable relational result execution,
maintained revisions, exchanges or reassignment.

### Immutable group checkpoints and bounded publication staging

The standalone Fuze Debug suite and `just test::relational` pass after adding
immutable group roots and operator checkpoints. The focused executor now runs
59 tests including dependencies. All 15 named independent semantic fixtures run
both with the original small reference map and with immutable group records,
encoding/decoding/restoring the executor after every step, including complete
and failed states. Results, row identities and canonical overflow witnesses agree.
The Python oracle still independently checks its 300 generated cases; those
additional generated cases are not yet production-executor comparisons.

The index proof inserts 901 groups in ascending, descending and interleaved
order, enumerates canonical null-first keys, replaces values and reads retained
old roots. Every candidate-write failure in the selected insertion leaves its
accepted root readable. Missing/corrupt records, changed bindings, invalid root
counts/lengths and malformed aggregate state reject. Checkpoint tests reject
every truncated prefix, foreign definitions, changed cuts, invalid counters and
current denial before restoration.

The query Debug and ReleaseSafe suites pass the new Station Publication staging schedule.
Twenty updates repeatedly discard their candidate/operator memory between
bounded turns, reconstruct exact reserved records, reopen the accepted root and
publish the checkpoint reference last. Staging never advances that root. A
five-group old root remains readable after all twenty updates. Separate tests
exercise retained-byte/work limits, conflicting reuse of an allocated record and
current read denial. These tests use the explicit in-memory reference turn store;
they do not establish native durable query admission, source-pin/result cleanup,
worker/node loss or distributed reassignment. Earlier compile attempts caught a
changed Zig reflection API and a shadowing parameter; corrected runs pass.
The full `just check` also passes, including generated contracts, diagnostic
routes, CLI, Board and the documentation build. Committed-head clean qualification
remains pending.

### Captured relational owner and results

The exported semantic fixture now includes all 300 seed-70 generated cases as
well as the 15 named cases. `just test::relational` passes all 315 through the
production executor with both reference groups and immutable group roots,
including checkpoint restoration before every step and output-record validation.
The same independent Python corpus supplies expected bags/identities; SQLite
still checks the 312 non-overflow cases. This closes the earlier gap where only
the named cases were compared with the Zig executor. It does not expand the
small-input oracle into a runtime or storage proof.

The query Debug suite passes frozen `RQB1` request admission, same-resource alias
pin sharing, full schema identity rejection, retained reads after Table changes
and request retirement,
checkpoint reconstruction, complete manifests and output chains. Requests are
decoded with allocation-failure coverage and every truncated prefix rejects.
The actual Fuze executor produces COUNT/SUM results after its host state is
discarded between bounded turns. Work and retained-byte exhaustion close without
a manifest; ordered overflow keeps its original contributor/output witness.
Retirement releases the request/data pins once. Bounded collection reaches every
record, preserves failed checkpoints and is a no-op after completion. Complete
manifests reject vectors from a different owner. Fuze output records reject every
truncated prefix, a foreign definition, a changed binding and an out-of-budget
ordinal. These
schedules use the in-memory reference turn store, with the native four-mutation
and 256-byte value bounds; they are not disk or authority evidence.

`just test::typed-tables` passes captured multi-resource execution, source mutation
after checkpointing, exact lost-turn receipt retry across node and disk-store
restart, a fresh ownership generation, authorized complete result iteration,
current source policy denial, pin release and explicit collection after foreign
native-grant denial. The final run takes 213.161 seconds and observes 631 turns,
207 external sends, at most four mutations and 256-byte values. The captured
three-group result remains `[NULL,1,0,NULL], [7,2,2,16], [9,1,0,NULL]` after the
right Table changes from 8 to 90. Old-generation observation rejects before
resumption. The enclosing proof also passes the 28-descriptor Table matrix,
console, supplied-host lost receipts and general Table restart checks; this
command does not install the language SDKs or run the optional cold/growth modes.

Initial native runs found missing scoped-worker association setup and incorrect
fixture reactivation; neither is recorded as a passing schedule. `test-build`
also caught proof-helper type/exhaustiveness errors, corrected before native
execution. The standalone query suite passes after adding bounded collection;
the first invocation with an incorrect build root failed configuration and did
not execute tests. Full `just check`, focused relational/diagnostic checks and
the documentation build pass. Committed-head clean qualification remains pending.

### Relational editor agreement

Fuze and query Debug suites pass shared relational parser expectations and token
roles, alias-qualified int64 completion, unknown/ambiguous predicate suppression,
and allocation-failure checks. The native console exercises these suggestions
through its authorized catalog route. Its complete `typed-tables` run passes in
209.063 seconds, including the captured restart/denial schedule above, with 631
turns, 207 sends and unchanged four-mutation/256-byte bounds. The logs are
`relational-editor-fuze-final.log`, `relational-editor-query-final.log` and
`native-relational-editor.log` under `.cache/relational-intake/`. No installed SDK
or distributed query profile is covered by this run.

### Relational grammar and metadata-only EXPLAIN

`test::relational-sql` compares 33 positive ASTs across production Zig,
independent ANTLR and PostgreSQL, including aliases, unaliased clauses, mixed
aggregates and Boolean instruction order. All 22 excluded forms reject. The
ordinary grammar proof still passes its 174 SELECT comparisons, 32 exclusions
and 14 extensions; all 79 SQL documentation examples parse. Diagnostic grammar
qualification covers 337 compiler cases and 467 rule/alternative/boundary
obligations, including binding failures and the existing contextual identifiers.

The query Debug suite passes metadata-only preparation. The native Table schedule
passes in 207.549 seconds, with 631 turns and 207 sends: relational EXPLAIN has a
null execution basis and emits no snapshot/mutation command, while the complete
captured restart, fencing and denial schedule remains intact. These observations
do not qualify a foreign SDK or maintained query. A later Fuze regression checks
that columns, aliases and Tables named `join` or `group` do not select the wrong
query profile.

The first full check identifies missing diagnostic-grammar branch coverage;
the expanded cases pass. Two subsequent attempts encounter a missing stale-cache
test executable after cache cleanup; successful test prefixes are not whole-run
passes. Full `just check` passes twice using an explicit fresh local Zig cache,
including the final routing correction, native units, contract drift, CLI,
frontend and documentation build. Logs are `relational-three-parser-first.log`,
`grammar-relational-docs.log`, `native-metadata-explain.log`,
`fuze-relational-routing.log` and `check-relational-sql-routing.log` under
`.cache/relational-intake/`. Committed-head `ci-clean` remains pending.

### Initial contract checkpoint

The intake starts at merged `07918d7a` on the pinned Zig
`0.17.0-dev.2267+48abf1a34` compiler. `just test::relational` executes the new
pure Fuze plan/basis validation and independent fixtures. The Python oracle
checks 15 named finite cases, 300 seed-70 generated cases and physical input
permutations. Its 312 successful-result cases agree with Python's SQLite engine;
three ordered-overflow cases use explicit independent prefix arithmetic instead.
Thirty-six NULL/key-order combinations, checked aggregate boundaries and
independently encoded prepared/bound SHA-256 identities also agree with Zig.

The Zig cases reject ambiguous aliases/columns, unsupported referenced types,
invalid grouping/predicate scope, insufficient budgets, partial vectors, changed
schemas and inconsistent cuts for aliases of one resource. Output descriptors
preserve left null extension. These are local semantic/admission checks, not
proofs of SQL lowering, native source capture, bounded row execution, spill,
authorization, maintained revisions or distributed recovery. The specification
oracle deliberately materializes at most 32 input rows per side and 1024 pairs;
those are test bounds, not runtime cardinality limits.

The pre-change standalone Fuze ReleaseSafe run reports 252/253 package tests
passing. `compact DML preserves exact typed intent predicates defaults and
ownership` fails with `NondeterministicMemoryUsage`; running the same cached
pre-change binary reproduces it. The allocation schedule now uses the same
no-resize backing allocator as the logical-plan codec proof. Each arena growth
therefore gets a deterministic allocation/failure index without weakening
ownership, exact-byte or failure-cleanup assertions. The standalone Fuze
ReleaseSafe suite then passes. Earlier failed runs remain failures.

The locked frontend installation and full `just check` pass, including root
units, contract/diagnostic drift, 596 real CLI diagnostic cases, console history,
Board checks and the documentation site build. After adding the wide-plan
byte-budget adversary, the final focused `just test::relational` passes all
42 Zig tests and the independent Python/SQLite checks; the final root unit rerun
also passes. The new primitive types
change no native/ABI/stored definition and enable no SQL operator.

The recorded general Table 75-task coverage still spans several source revisions.
Same-revision native integration and committed-HEAD `just ci-clean` have not run
for this working-tree slice; no complete native or clean intake is claimed.

Fixtures live in [the relational corpus](../../../packages/zig/transit-fuze/src/fixtures/relational.json),
generated independently by [the oracle](../../../tests/query/execution/relational.py). The
[local contract](../../../contracts/RELATIONAL_V1.md) and
[plan tests](../../../packages/zig/transit-fuze/src/relational_test.zig) define the
implemented boundary.

## Mutation completion follow-up

The follow-up to merged `96943293` starts with a fresh ReleaseSafe physical-disk
140-case control: INSERT/UPDATE/DELETE p50 142/153/138 ms. Bounded caller waits
at `799a7a69` complete the same seven-case control with p50 131/149/129 ms.
Shared-host measurements do not establish an SLO or isolate host variance.
The real local-server proof passes forced pending observations with a paused
Table owner, exhausted wait admission, denied observation and exact saved
recovery. Ordinary read fallback completes with all wait requests refused;
denial issues no fallback or repeated mutation. Existing lost-receipt and
acknowledged-checkpoint recovery schedules also pass. Root unit checks pass.
An initial development proof used an unsupported INSERT spelling and failed
before wait admission; the corrected explicit-column schedule passes.

The mutation fixture's instrumented `completion_timeline` correlates one native
send receipt with view/turn commands at the same PID/input, then the caller's
processed-input observation. It retains separate request/response coordinates,
overlapping receipt delivery, caller completion and bounded work counters.
No row payload, signature or credential enters this trace. Missing or multiple
stages are incomplete, not zero. Parser/correlation tests cover lost stages,
ambiguous admission, unrelated inputs and observation before receipt delivery.
Use `just test::mutation-latency --repeat 3 --instrument --output /var/tmp/completion-counts.json`
inside the pinned environment. Proxies change timing; use uninstrumented controls
for ordinary latency.

Leaf-frontier batching passes root unit checks, including a depth-32 tree,
complete-command staging faults and a separate opaque-locator store. Eight
independent leaf replacements use one bounded batch plus one parent stage;
losing any staged acknowledgement preserves every value at the old root.
The physical packed-page proof (`--keys 256 --cache 2`) passes write, provider
SIGKILL/recovery, checkpoint and trim recovery, including accepted batch replies
that are lost, incomplete or partially failed. A development compile failure
from an extra semicolon was corrected before the passing unit run.
The bounded-batch unit case also passes 24 leaf replacements across three
eight-page buffers with every acknowledgement fault. The concurrent-reader
control completes 140 writes and 1,280 reads without uncertainty or restart.

The original finite offered-load harness assumed all 48 requests were admitted;
the first four-worker/1 ms run fails on explicit `HttpCapacity` refusals. The
corrected ReleaseSafe harness records those refusals separately and supplies the
accepted sender set to its independent Zig drain oracle. The repeated burst
admits four, refuses 44 and preserves all four receipts and resulting rows through
node/provider loss. Its control command is refused during the burst and succeeds
afterward; this is not a control-latency guarantee. Only accepted sends are
replayed. Other 503s and uncertain exchanges still fail qualification.
The paced 50 ms control admits all 48, refuses none, preserves revocation and
passes the same drain/restart checks. Its admitted p50/p95 is 16.4/26.6 ms;
the later drain takes 2.54 s. Both load controls overlap qualification and are
native admission experiments, not sustainable end-to-end SQL throughput.
The cold packed-page proof also passes 1,024 keys with two cache pages, owned
MinIO, all acknowledgement faults, provider replacement and checkpoint/trim.
Retained roots stay exact and recovery stages no pages.

The first full check stops at the expected diagnostic-inventory drift from the
new wait boundary and explicit invalid-response check. Existing semantic mappings
cover the added cause; the reviewed inventory is regenerated and independent
mapping checks pass. The second check reaches documentation validation before
the linked measurement artifact is committed and stops there; the artifact and
all documentation links subsequently pass. A third check rejects a repository
test command in the public performance reference; replacing it with the fixture
link restores the documentation boundary. Full pinned `just check` then passes,
including 77 Board tests and the documentation site build.

All **75 ordinary CI tasks** pass in one uninterrupted `just ci-clean --work-root
/var/tmp` run at `be0e03d1547bfa5aadc38c199068f49594e2906c`: core 22, growth 26,
experience 7, launchers 2 and bindings 18. The isolated checkout installs locked
frontend dependencies and inherits no workspace build outputs. The
[qualification record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/m45-completion-2026-10-05.json)
embeds every result and completion record, exact revision, toolchain identity,
commands and log hashes. Its audit matches all ordered ordinary inventory entries
without gaps or failures. An earlier clean preflight rejects the user's untracked
DuckDB files; qualification moves to an owned clone without altering those files.
The first clone run is interrupted to include the documentation correction and
remains incomplete; the complete run above replaces no failure with a skipped pass.

The final real console recovery proof also passes. The selected exhaustive
resource campaign runs four seeds, 1,170 traces, 22,652 events and 2,342 executions,
replaying every trace identically across the observed page/journal/trim fault
boundaries. Its [raw report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/mutation_latency/results/2026-10-05/resource-exhaustive.json.gz)
retains the finite selection; it does not prove arbitrary-fault correctness.
The [measurement archive](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/mutation_latency/results/2026-10-05/README.md) retains
before/after controls and failed experiments. Browser and external-placement tiers
and sustained multi-writer SQL throughput are outside this qualification. Runtime
qualification remains tied to the revision above; later closeout commits change
only documentation and evidence. This completes the scoped implementation gates
for [issue #73](https://github.com/spoke-sh/transit/issues/73), pending merge.

Evidence is scoped to each recorded revision or definition. “Current” in an
earlier entry refers to that entry's source, not automatically to HEAD. The latest
[publication-domain cutover](performance.md#publication-domains-and-coordinated-caller-cutover)
records its reruns and remaining qualification separately; earlier consolidation
results do not qualify the changed stored layout by inheritance.

## Connector capture failure evidence — 2026-10-03

The `exchange-failure-witness` current-v1 cutover retains a 197-byte first-closure
record and an immutable authenticated worker input. `just test::unit` passes
independent Python/Zig encoding, full-width exchange identities, exact replay,
first-cause preservation, wrong-target refusal, mutation-budget rollback,
missing/corrupt evidence refusal and current-read failure propagation. The real
HTTP and gRPC workers compile. Full `just check` passes, including **517 CLI
cases**, **75 Board unit cases**, generated contracts, native/frontends and the
handbook build. A final focused strict-TypeScript/8-case Board boundary run
passes after correcting the display of unrecorded callback context.

`just test::http-worker` passes in **538.03 s** excluding compilation. Its new
schedule loses the admitted failure input's receipt, kills the worker and
restarts node/disk storage. Replacement retains the exact original transport
cause and admission input, separately reports native abandonment, sends no
second remote request and preserves the same failure through retirement/cleanup.
The complete schedule observes **17 sends**, **9 remote applications** and
**2 cancellation requests**, with an 8 MiB hot limit and **965 cold objects**.
Existing lost-before-failure-admission recovery explicitly records an unrecorded
cause. The first transport failure still uses its owner's `ReadFailed` wrapper;
unwrapping available transport causes remains separate work.

Logs: `/var/tmp/transit-exchange-native.log`,
`/var/tmp/transit-exchange-check.log`,
`/var/tmp/transit-exchange-board-unit.log` and
`/var/tmp/transit-exchange-board-final.log`. At commit `27d33757`, the gRPC disk schedule also passes in **358.30 s**:
all four shapes preserve recovered-incomplete versus native abandonment,
explicitly leave the lost cause unrecorded, emit only inspection guidance and
retain the same capture diagnostic after retirement. It records **9 sends**,
**8 remote applications** and **658 cold objects**. Neither Board connector browser proofs, installed
connector SDK adoption, complete semantic inventory nor committed-HEAD clean
qualification is established by this increment.

## File diagnostic boundary evidence — 2026-10-03

Pinned `just test::unit`, `just test::cli-diagnostics` and `just test::file-query`
pass. The final real CLI matrix has **517 cases**, including empty JSONL records,
CR framing, invalid/duplicate header names and original positions, separate
header-byte and field-count bounds, JSON depth/token/object-field limits,
inference bounds, malformed/incompatible schemas, unsupported CSV types,
exact option attribution, output expansion, temporary capture directory failure,
invalid DEFLATE, second-file attribution and Arrow segment capacity. Required
amounts come from the original check; prefix measurements explicitly establish
only a minimum. The existing **190 file-query cases** also pass, including
cancellation/cleanup, immutable capture, gzip, quotas and 192 MiB input under a
96 MiB address-space limit. JSON/Arrow completion rules and successful stdout
remain unchanged.

Logs: `/var/tmp/transit-file-witness-third.log` (unit and initial CLI matrix),
`/var/tmp/transit-file-witness-fourth.log` (final focused CLI/file proof).
The first focused attempt stopped at an old assertion that required amounts were
unrecorded; the replacement assertion verifies the actual stopping count.
Full `just check` passes in `/var/tmp/transit-file-witness-check.log`, including
514 CLI cases, generated contracts, native/frontend checks and the handbook build.
A subsequent focused CLI rerun adds three human quote/UTF-8 explanation checks
and passes all 517 cases (`/var/tmp/transit-file-witness-final-cli.log`).
These checks do not establish complete recursive descriptor attribution, the
semantic inventory gate or committed-HEAD clean qualification.

## Query result selection after access recovery — 2026-10-01

Hosted run `36809340716` passes the five atlas browser tests, then exposes a
workspace defect: revocation clears rows, but refreshing restored access reads
the retained completed namespace and displays those rows again under a reset
draft. The [selection record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/m37-query-selection-2026-10-01.json)
retains the hosted failure and source hashes.

The workspace now retains accepted upload/signature recovery independently of
result selection. Access refresh checks access and status without selecting
cleared rows; explicit namespace resume verifies the original result and labels
its unavailable saved SQL separately from the current draft. The real disk-backed
API/browser proof passes in **167.816 seconds** on development base `e1253fc6`.
It checks zero result-page reads during access refresh, the unchanged namespace,
explicit resume with no new submission, exact retry after a lost acknowledgement,
and clearing on source retirement. The original browser deadlines are unchanged.
Three earlier attempts receive unavailable API responses before browser launch;
they do not detect the UI defect or qualify completion. Full combined-source
clean and hosted qualification remain open.

The [unavailable-reply controls](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/m37-query-recovery-2026-10-01.json)
subsequently reach the original UI failure locally: one result remains where zero
is required after access refresh. The corrected UI passes the same real proof.
The API fixture now recovers unavailable preparation and frozen-submission replies
using the identical request body. A proxy replaces one successful preparation
reply and one actual accepted receipt with `Unavailable`; recovery must preserve
both original requests and return the original receipt. Disabling that recovery
fails on the injected preparation reply. Eight attempts remain bounded by the
existing ten-second preparation, sixty-second settlement and 120-second upload
windows; receipt retries now consume the settlement window instead of preceding
it. These controls retain unavailable observations as uncertainty, not rejection.

## Delivery staging and bounded query progress — 2026-10-01

Committed `d6ce30ea` passes full repository checks in 218.371 seconds and clean
core's 22 tasks in 1,123.770 seconds including setup. Clean growth passes eight
tasks, then the query delivery phase exceeds its unchanged 180-second deadline
inside `test::growing-service`; seventeen later growth tasks are unrun. Clean
launchers passes both tasks in 345.792 seconds. The
progress record (archived)
retains the exact binaries, completed task outcomes and diagnostics.

The failed delivery window contains 350 completed commands through position 545,
with negligible authority-lock wait. Sequential controls on CPUs 0, 12 and 0,
using identical binaries, fixture and the clean runner's 46 MiB stack limit, all
repeat the delivery timeout. Earlier direct invocations with an 8 MiB stack fail
before the workload and do not qualify those controls. A separate instrumented
run observes 13,447 completed Ursula `fdatasync` calls during delivery, with a
6.8 ms median. Tracing perturbs execution and syscall durations overlap; these
observations neither decompose wall time nor establish a shared-host cause.

Clean bindings passes its check and native tasks, then its Python SDK task exits
successfully after client, Station, HTTP/gRPC, mutation and catalog checks. The
CI controller is paused while that active task continues under its unchanged
deadlines, then terminated only after the task exits. Its original checkpoint
and the independently observed zero child exit status are retained separately.
The lane is deliberately incomplete so the changed implementation can be tested;
the wrapper's termination is not a failed SDK proof. This source ends with
**35 ordinary passes, one failure and 38 unrun tasks of 74**, plus seven unrun
browser tasks. Hosted run `36823397287` is refused before execution by GitHub's
account billing restriction and contains no test results.

The batching control (archived)
compares `9b19d569` with the original delivery path. It groups the disposition,
three pending-index removals and optional mailbox/process pair into one existing
bounded catalog mutation. The same small-catalog unit fixture stages **eight
pages instead of sixteen**. Both paths pass all 65 core tests. Every numbered
staging refusal and lost staging acknowledgement leaves the published admission,
mailbox and pending indexes unchanged; recovery and exact retry preserve one
admission with original source/turn/output provenance. Expanded simulation passes
**70 traces / 10,535 events with identical replay** in 238.024 seconds. Both
compiling route-order and delivery-origin mutants are detected, and full
repository checks pass on the matching development source.

The sequential original/batched/original disk comparison uses the same caller,
fixture, CPU, stack limit and phase deadlines. **All three delivery phases time
out**, after 321, 410 and 382 completed commands respectively; the common prefix
has identical command coordinates. Total fixture times are 247.660, 256.580 and
246.524 seconds. The batched sample makes more progress, but does not clear the
deadline. These shared-host, incomplete workload observations do not qualify an
end-to-end speedup or resolve the historical timing change. Committed-source
clean qualification remains separate.

The subsequent clean checkpoint (archived)
passes all **22 core tasks at committed `42d45983` in 1,082.326 seconds** including
setup. Its disk storage task passes in 430.21 seconds with kill, checkpoint and
trim recovery. The driver stops between lanes; growth, experience, launchers,
bindings and browser remain unrun at this source. This core pass does not resolve
the focused query timeout. Hosted run `36832812554` is refused before any test
starts with the same GitHub account billing annotation. The source-specific
record retains both outcomes; neither is a complete ordinary or cost pass.

The receipt-batching follow-up (archived)
at `8e49e0bc` prepares delivery's records together with the caller sequence and
receipt in the existing eight-key mutation limit. Other commands still read
their resulting caller record after applying their own changes. The same unit
fixture now stages **six pages**, with twelve staging/acknowledgement fault
cases; all 65 tests pass. Expanded replay passes **70 traces / 10,535 events** in
227.346 seconds, full repository checks pass on matching development source,
and both compiling delivery mutants are detected at the committed revision.

A six-key/eight-key/six-key disk comparison again times out in all three delivery
phases, after **415/430/394 commands**, with matching coordinates over their common
394-command prefix. Total fixture times are 237.729/244.619/259.620 seconds.
The additional staging reduction does not resolve the deadline, and these
incomplete shared-host samples do not establish a complete-workload speedup.
All phase limits, provider durability and workload assertions are unchanged.

## Query boundary and fixture controls — 2026-10-01

The continuation record (archived)
retains `c61896d2`'s 55 ordinary passes, two failures and 17 unrun tasks of 74,
plus one browser pass, one failure and five unrun tasks. Core, experience and
launchers complete at that source; an independent growth suffix does not
retroactively complete its original failed lane. The original delivery attempt
exceeds the 180-second limit after 416 commands. The complete suffix separately passes the
HTTP/RPC recovery and closure proofs. Hosted run `36836820226` is refused before
test execution by the account billing restriction. These results do not qualify
the full suite or its cost budget.

The boundary controls (archived)
preserve the failed browser resume after restored access. The native client
classifies a validated `HttpCapacity` rejection as `AuthorityUnavailable`; Board
previously flattened that into generic `Unavailable`. Board now retries only
that paired classification for read/preparation operations, at most three times
with 500 ms, 1 s and 2 s delays under the original request deadline. Signed
submission is unchanged. The original binary fails the intended negative
control in 52.597 seconds; the corrected full API/browser proof passes in
140.693 seconds. Controls require exact native attempt counts for recovery,
exhaustion, denial and unrelated failure, plus identical signed recovery and
explicit resume without resubmission.

The Table proof originally assumes a small preparation must remain staged,
although the supported inline profile can already apply it. Its snapshot
interleave now explicitly admits the existing staged begin before resuming the
same compiled reference. A subsequent run passes the snapshot check, then
exposes the same invalid assumption in interrupted cancellation. The corrected
proof distinguishes an admitted inline write reporting `applied` from a staged
begin reporting `cancelled`, verifies the frozen command tags and row outcomes,
and retains the rejection-gated upload-part case. The full proof passes in
100.597 seconds with original `c61896d2` binaries and the `28f98560` fixture,
including two initialization receipt recoveries and a 0.658-second snapshot
pause. Neither original failure is discarded; these source-specific timings
are not a performance comparison.

Full checks at `28f98560` pass in 226.534 seconds. Its clean experience attempt
passes five tasks, then fails when the test proxy records a closed downstream
reply socket as an upstream error; Station is unrun. The binding check and raw
native proof pass before orchestration deliberately stops at a task boundary.
The child's observed zero exit is recorded separately from the incomplete CI
checkpoint. Neither lane is complete. The deterministic disconnect control
reproduces `ConnectionResetError` in the original proxy and passes with the
`7e263488` fixture, which counts closed downstream replies while retaining
upstream errors and all exact retry/page assertions.

Full checks at `7e263488` pass in 215.963 seconds. Its first clean experience
attempt passes four tasks, then Board inspection exhausts its ten-second retry
window after native page staging reports `ReadFailed` under the existing
800 ms request deadline. Query and Station tasks are unrun. The attempt overlaps
preparing stopped-build cleanup on the shared host; its storage errors
do not establish a cause. The failure output retains only child-log tails;
these later attempts additionally retain up to 32 numbered child logs per
fixture, with
at most 8 MiB per file and explicit offsets when truncated. The five
implementation and fixture commits are pushed. Hosted run `36850587443` is again
refused before any test starts. Eleven binding tasks pass at this source:
contracts, the native proof (332.19 seconds), complete Python SDK (1,102.76 seconds), complete Node SDK
(810.80 seconds), logical-value/Arrow ownership (32.37 seconds), and complete Rust
SDK (781.59 seconds), Ruby SDK (700.93 seconds), C/C++ SDK (1,559.10 seconds),
Java SDK (838.91 seconds), .NET SDK (706.71 seconds) and Erlang/Elixir SDK
(1,420.35 seconds). Each installed SDK task includes Station, HTTP/RPC, mutation and catalog
schedules. Interoperability passes the Python-to-Node pair, then fails in
402.25 seconds after MinIO returns HTTP 507 `XMinioStorageFull` and a later
request reaches `DeadlineUncertain`. The clean binding attempt ends with eleven
passes, one failure and five unrun tasks in 8,715.956 seconds including setup.
The five unreached tasks then pass in an independent continuation: finite
safety model (11.894 seconds), delivery model (6.681), SQL rewrite theorems
(7.045), SQL checks (19.994) and RPC faults (163.893), each including its shell
setup. The safety model explores 7,867 states and detects four removed guards
replayed against Zig; four named Lean theorems have no `sorry` axioms or
warnings. The original failed lane remains incomplete.

All seven browser tasks pass at this source: inspection (50.01 seconds), query
(177.53), HTTP (1,000.54), gRPC (691.46), reactive browser (139.79), reactive views
(294.81) and reactive-view lifecycle (61.37). The complete clean browser lane
takes 2,439.751 seconds including setup. HTTP and gRPC include disk recovery
and 755 and 527 persisted cold objects respectively. A fresh clean experience
retry passes all seven tasks in 475.415 seconds including setup. Station takes 239.73 seconds; its original Arrow reply arrives
in 38.854 seconds, before cleanup intervention and within the unchanged
60-second deadline. The courier replacement takes 30.267 seconds after 292
refused reads. The earlier failures and unresolved timing cause remain recorded.

A separate diagnostic with the exact original `c61896d2` binaries and existing
request metrics enabled passes in 67.624 seconds, including delivery in
50.456 seconds under the unchanged 180-second cap. All 4,464 completed responses
have metrics; no records are dropped. Delivery accounts for 3,013 responses,
34,465 provider requests and 17,736 attempted page stages. Its 42.546 seconds of
provider time are included in 46.283 seconds of observed request work, not added
to it; lock wait totals 0.000263 seconds. This later instrumented success does
not explain the earlier timing change, qualify an uninstrumented source or
establish an implementation speedup. The original timeouts remain recorded.

An uninstrumented repeat then uses the same original binaries, unchanged
fixture/support sources, CPU affinity and stack limit. It passes all assertions
in 69.689 seconds including shell setup, with delivery in 47.385 seconds.
The earlier timing variation remains unexplained, and complete clean growth
qualification remains open. Retained system-wide
[PSI](https://docs.kernel.org/accounting/psi.html) samples describe different
observation windows and cannot attribute a causal share to this fixture.
The interop retry remains unrun with only about 1.5 GiB above the provider
reserve; the exact original binaries and SDK packages remain available.

## Installed Node optional Arrow dependency — 2026-10-01

Hosted [bindings job 110181434108](https://github.com/spoke-sh/transit/actions/runs/36803044000/job/110181434108)
passes the raw client and durable-continuation checks, then exits when the
Station fixture installs its optional Arrow dependency. The original fixture
reports only installation exit 1, so that hosted log does not identify the
package-manager error.

With `CI=true GITHUB_ACTIONS=true` and pinned `pnpm@10.32.1`, changing an existing
consumer manifest to add `apache-arrow@21.2.0` reproduces
`ERR_PNPM_OUTDATED_LOCKFILE`. A separate control invokes the actual fixture from
`5c76d03e` with its built Transit tarballs: Arrow is absent initially and the
second install fails. The corrected fixture explicitly updates only this
disposable consumer lock. It preserves the absence check, then installs Arrow
and passes an independent IPC round trip for `9007199254740993n`.

The [installation record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/m37-node-arrow-install-2026-10-01.json)
retains source hashes and both outcomes. Full repository checks pass on the
corrected development source. These installation controls do not by themselves
qualify the real Station, query, connector or remaining language schedules.
No repository lock, native behavior or progress deadline changes.

## Native v1 consolidation follow-up — 2026-09-30

The current workspace removes the earlier Table compiler, plan, progress codec
and executor. Station capture uses the same `FZP1` plans, `FZS1` progress,
source definitions and nested Arrow cells as KV/Table/Document queries. The
shared native/ABI definition changes with the stored Station records; generated
contracts, installed SDK manifests and independent signing fixtures match it.
Superseded Fuze contracts remain accessible through revision-pinned historical
links, rather than as current specifications.

The following executions use the pinned Linux x86_64 toolchain. Rows describe
finite schedules, not a complete cutover qualification or performance guarantee.

| Check                                                 | Observed result                                                                                                                                                                                                                                                                                                                                                                                                                                  |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `just check`                                          | Passed native units and independent fixtures, generated contracts, verification inventory, 174 CLI diagnostic cases, documentation links, frontend checks and production documentation build                                                                                                                                                                                                                                                     |
| `zig build test-query -Doptimize=ReleaseSafe`         | Passed staging, sealing, publication and partial-consumption recovery over real disk Ursula: 41 rows, six current nested IPC segments, 21,296 bytes, exact retries and receiver credit                                                                                                                                                                                                                                                           |
| `zig build test-arrow`                                | Independent PyArrow validated current scalar/state encoding, 13 malformed schema/state cases, all eight page widths, exact aggregates and 167-byte checkpoints; a 70-row text result occupied 38,296 bytes over 11 segments                                                                                                                                                                                                                      |
| SQL grammar/compiler proofs                           | Three parsers agreed on 103 SELECT cases; 86 current plans matched the independent encoding/result oracle. Unified results covered three source bases and all eight page widths                                                                                                                                                                                                                                                                  |
| Unified Table shell/Board/browser/lifecycle           | Passed frozen upload/restart, same signed retries, current grants, explicit cancellation, released-version refusal, finite draft budgets, complete coverage and retirement: 41 rows, six segments, 251.59 seconds                                                                                                                                                                                                                                |
| Interactive Table/KV/Document queries                 | Passed fresh cuts, bounded frames, zero durable updates, cancellation and current denial: 3.60 / 3.07 / 314.63 seconds                                                                                                                                                                                                                                                                                                                           |
| Serving lifecycle                                     | Passed two-gateway exact retry, ordered cancel/timeout, late replies after restart, process/wait/resource limits and current revocation: 23.59 seconds                                                                                                                                                                                                                                                                                           |
| Reactive browser view lifecycle                       | Passed shared-principal tabs, transport reconnection without replacing logical sessions, pagehide/expiry, explicit watch-generation reset/resnapshot and retirement: 61.61 seconds                                                                                                                                                                                                                                                               |
| Local installation and replacement faults             | Passed exact recovery after five lost replies: spawn, worker rotation, copy admission, worker copy and activation admission; fault schedule 22.252 seconds                                                                                                                                                                                                                                                                                       |
| Native client ABI and `just bindings::native`         | Passed canonical signatures, foreign/missing-definition rejection, saved-operation recovery, disk/host restart, revoked retry, scoped Station callbacks and independent decoding of six current query segments                                                                                                                                                                                                                                   |
| `just bindings::python-test`                          | Passed clean installed client/Station/example artifacts, scope/lifetime ownership, retained query segments and HTTP/gRPC capture/replay/disposal; HTTP 65.05 seconds, gRPC 68.94 seconds                                                                                                                                                                                                                                                         |
| Installed Node and Rust SDKs                          | Passed raw clients, Station callbacks/recovery, current nested Arrow ownership and HTTP/gRPC capture, disposal and follow-up rejection. Node HTTP/gRPC: 76.28 / 76.20 seconds; Rust: 106.17 / 107.77 seconds                                                                                                                                                                                                                                     |
| Installed Ruby, C/C++, Java, .NET and BEAM SDKs       | Passed raw clients, Station scope/fencing/recovery, independent decoding and retained ownership of six current nested IPC segments, and HTTP/gRPC capture/replay/disposal. HTTP/gRPC seconds: Ruby 69.62 / 69.36; C 73.06 / 76.84; C++ 79.49 / 85.10; Java 83.89 / 83.29; .NET 72.01 / 73.90; Erlang 32.27 / 30.48; Elixir 35.72 / 32.15                                                                                                         |
| Unified KV and Document shell/Board/browser           | Passed frozen retries, disk/worker recovery, scoped denial, complete nested results and retirement. KV: 41 rows, six segments, 170.91 seconds; Document: 12 rows, two segments, 509.39 seconds                                                                                                                                                                                                                                                   |
| Transition properties, codecs and bounded models      | Passed 40 saved/generated authority traces (1,687 steps), codec corpus/allocation failures, the authority model with negative controls, and the delivery safety model                                                                                                                                                                                                                                                                            |
| Runtime upgrade and reference workload                | Passed stale controller/Actor rejection and lost-response recovery; the real Kubernetes/Substrate workload passed controller crashes, same-PID worker replacement, node/store restart, expiry, isolation and shutdown                                                                                                                                                                                                                            |
| Local and Compose counter launchers                   | Passed persistent restart, exact retry, artifact replacement, incompatible-definition refusal, courier recovery, Board evidence and foreground signal cleanup                                                                                                                                                                                                                                                                                    |
| `just test::growing-capacity`                         | Real owned ext4 ENOSPC, physical control-reserve release and disk restart passed with 40 retained rows and one 8,544-byte resident page. Recovery created zero pages and issued only GET/HEAD requests                                                                                                                                                                                                                                           |
| Unified KV and Document lifecycle/expiry              | Current-definition lifecycle schedules passed caller/source denial, cancellation, released-version refusal and bounded cleanup (76.70 / 364.63 seconds). Real-clock expiry denied prefix/complete reads, released pins and survived node/store restart (194.16 / 503.58 seconds)                                                                                                                                                                 |
| Current reactive limits/client/refresh/view lifecycle | Passed finite sessions/streams, reserved renewal and health, signed cursors, malformed frames, reconnects, observer absence, expiry and retirement. Two gateways used 51,281,920 bytes RSS under the 256 MiB ceiling; health took 0.005 seconds. Shared client, durable refresh and browser lifecycle passed in 4.44 / 71.16 / 54.47 seconds                                                                                                     |
| Current Flight faults                                 | Passed independent Arrow consumers, concurrent/control reads, one-byte HTTP/2 credit stalls, malformed framing, current ticket rights, worker/gateway/node/store restart and retirement. Sampled gateway RSS was 72,007,680 bytes                                                                                                                                                                                                                |
| Local and Compose Station launchers                   | Passed registry routing, calls, current Arrow exchange, three-worker recovery/upgrades, Board provenance and persistent stop/start                                                                                                                                                                                                                                                                                                               |
| Committed-source mutation controls                    | All four disabled guards—generation, resource revision, permission and view deadline—produced minimized engine counterexamples at `3ea81aaa`. Compilation failures were not counted as detections                                                                                                                                                                                                                                                |
| Current Station                                       | Passed calls, two-resource turns, exact recovery, captured authorized nested Arrow, fencing and blocked-handler control; registry, supervision, late timeout closure and real-clock lifetime/reclamation survived disk restart                                                                                                                                                                                                                   |
| Current public-query startup and Work Items           | Injected first-read 503 responses for both query hosts recovered before readiness; full public-query retry, recovery and denial passed. Native Work Items passed 19 rows, two fresh-key fenced replacements, disk restart and exact operator/worker retries in 15.36 seconds                                                                                                                                                                     |
| Current Work Items browser                            | Passed complete pages, publication/schema changes, gateway replacement, saved upload recovery/cancellation, fresh query generation, current denial and responsive keyboard/axe checks in 93.48 seconds. Largest sampled gateway RSS was 28,954,624 bytes                                                                                                                                                                                         |
| Reference Station and counter launchers               | Passed registry/calls/current Arrow, real pod loss with same-PID fresh activation, worker upgrades, Board provenance, authority restart and persistent stop/start. Counter also passed queued work through image replacement, logical suspension/provider stop and courier recovery                                                                                                                                                              |
| Immutable page proof                                  | Current v1 roots/checkpoints, page writes, read-only recovery and trimming passed with 64 keys, 17,088 cache bytes and zero recovery writes                                                                                                                                                                                                                                                                                                      |
| Current SDK unified matrix                            | All ten installed targets passed KV, Table and Document codecs and complete source schedules: frozen upload retry, worker/node/store recovery, current prefix denial and retired-source refusal. KV: 41 rows / six segments / 13,584 bytes / 231.00 seconds; Table: 41 / six / 13,584 / 248.59 seconds; Document: 12 / two / 9,880 / 1,742.66 seconds. These runs used disk-backed temporary storage and eight/eight/64 resident authority pages |
| Current core service/caller follow-up                 | Passed signed service recovery, background expiry/checkpointing, effect uncertainty without replay dispatch, runtime upgrade fencing, runnable counter/byte-log examples, inspection and state APIs                                                                                                                                                                                                                                              |
| Physical-disk phase measurements                      | Standalone readiness write/recover/checkpoint/trim recovery passed in 348.45 / 6.88 / 5.48 / 4.97 seconds. Kernel write/recover/checkpoint/trim recovery passed in 27.47 / 79.40 / 1.87 / 3.32 seconds. The shared-store schedule exceeded its previous 120-second phase budget; each phase now has a finite 600-second test limit and prints its actual cost                                                                                    |
| Complete current disk schedule                        | All nine executables passed write, SIGKILL/recovery, checkpoint and trim recovery against one shared disk store. Readiness write took 395.33 seconds and kernel recovery took 100.96 seconds; every phase completed within the finite 600-second fixture budget                                                                                                                                                                                  |

The earlier Table, interactive, serving, reactive and installation executions
precede the later Station-format/definition change. The rows explicitly marked
current, the KV/Document schedules and installed-language executions use the new
definition; earlier results are not substituted for those reruns.
Mixed-language interoperation and final committed-HEAD clean CI remain in
progress. Earlier clean CI attempts stopped at transient Station storage errors
and storage phase time limits. Interoperation attempts stopped at recoverable
dispatch/read failures; the driver now uses explicit ready checks, saved-request
reconciliation and bounded read retries, with injected faults for each language.
Earlier all-language builds also exhausted shared temporary storage. Clean CI
now assigns its own disk-backed temporary directory after entering Nix. These
failed or interrupted runs are not passes. No skipped schedule or earlier
historical result is counted as a pass for the replacement.

## M13 public query access

`just test::public-query` builds and runs the actual `transit` shell and
`transit-query-host` source/requester/courier binaries against an isolated growing
node and disk Ursula. A separate provisioning caller creates a 41-row Table,
including nulls and integers beyond JavaScript's exact numeric range.

The current proof passes exact decoded typed rows across all six segments;
unsupported SQL without admission; a malformed/lost admission receipt and
byte-identical signed retry; worker SIGKILL after accepted staging followed by
fresh recorded ownership; rejection of reuse of the old activation; explicit
busy admission; schema mismatch rejection; incomplete result refusal; explicit
cancellation; source retirement clearing; and read revocation during incomplete
capture, after an actually received partial segment, and after complete disclosure.
An inspection-only principal cannot use another principal's requester binding.
Re-authorized reads select the original result without rerunning SQL.

The public client restarts an entire changed read at most three times, retaining
resource-cut consistency during final acknowledgement. This never retries query
execution or regenerates an uncertain mutation. Package tests also verify owned
schema-fenced request encoding, full-width cancellation identity and rejection
of a predicate that exceeds the existing frame budget.

`just transit-board::query-test` runs the actual growing Board binary and the
same real hosts against a separate disk-backed realm. It proves default query
disablement, distinct inspection/query principals, unsupported/malformed ingress
refusal before admission, exact frozen start/cancellation retries, incomplete
page refusal, current result authorization, source retirement and stable atlas
cuts. Widening the inspection grant is refused. Restoring it requires explicit
resource reauthorization because coarse grant replacement changes incarnation.
Actual source/plan/page responses pass the generated JavaScript validator; typed
int64 cells retain values beyond JavaScript's exact numeric range.

`just transit-board::query-browser` includes that API proof and drives Chromium
against the actual embedded UI. It selects a resource, changes emphasis/detail,
enters the workspace, switches Canvas/Browse before and after a single explicit
submission, and preserves an edited draft alongside the identified old result.
An externally recorded revocation clears schema, draft and result in the open
workspace; restoring access does not rerun SQL or recover an offline copy.
Source retirement clears it again with a distinct unavailable/expired message.
The proof checks no cookies/local/session storage and captures the atlas and
workspace screenshots. Frontend unit tests reject int64 overflow, wrong cell
types, row gaps, invented continuation and invalid Unicode.

Local Linux x86_64 qualification passed: `just check`, both real query proofs,
Board's legacy API proof and all five legacy browser scenarios, plus independent
`transit-board-api` package tests. CI owns the API and browser tasks in the
experience/browser lanes. These new lanes have not been remeasured on hosted
runners; M10's earlier cost evidence is not a claim about the expanded suite.

This is one Table, one query principal, one requester and one authority. It
qualifies process SIGKILL, not host power loss; the courier's bounded restart scan
has no latency guarantee over arbitrary retained history. It adds no automatic
production provisioning, larger-population atlas proof, per-human delegation or
reference-deployment query capacity guarantee. Complete-results-only row access
is intentional; partial progress is visible without disclosing partial rows.

## M14 immutable publication

`just test::publication` runs [real Zig Station callers](../../../tests/runtime/application/publication.zig) against
an isolated `growing_v3` authority and disk-backed Ursula. The
[Python harness](../../../tests/runtime/application/publication.py) verifies an independent SHA-256 fixture,
intercepts actual signed HTTP responses and SIGKILLs four workers at named
boundaries. It also kills the authority and restarts the owned store at each
boundary. Native memory and the harness manifest are not authoritative content.
The proof belongs to CI's growth lane; the ordinary build compiles its caller.

The schedule stages a 64 KiB binary record and an unpublished 513-byte record,
reserving bytes/slots before append. It rejects quota/oversize work, resumes
four remaining chunks with one resident authority page, and stops again with a
fully staged record and an unsent publication turn. After fresh ownership the
old signed turns are rejected. Publication, application head, acceptance marker
and output commit together; a revoked write attempt publishes none of them.
Lost append/publication/cleanup acknowledgements retry the exact signed bytes
and receive the same receipt. A distinct duplicate application command creates
no second acceptance output.

Forty-one additional 32-byte records remain published without requiring cleanup
or enlarging a snapshot. After another restart with one page, an actual returned
prefix is followed by read revocation; the failed read poisons the whole proposal.
An expired view cannot continue. Explicit retirement removes the current head;
explicit abandonment retains its staging reservation until cleanup completes.
Cleanup commits two chunk deletions at a time and is interrupted after progress.

A retained source protects the original 64 KiB body while current chunks are
removed. Its verification reader records the source identity and cursor progress
in KV, reads eight chunks per handler and resumes after worker/node/store loss.
Only the final verified chain sets the completion marker. Subsequent revocation
and explicit release deny retained reads. Authority history checkpointing is explicitly opted in; publication lifetimes
remain unlimited and no history trim is requested. A checkpoint is recorded
before each of the last two recovery boundaries. Final inspection checks empty staging
reservation, preserved acceptance evidence, retained smaller records and
permanent descriptors rejecting old IDs. This is logical current-KV cleanup;
it does not prove physical provider erasure or history trimming.

The package's `publication_test.zig` separately exercises invalid encodings,
full-width identities, empty bodies, identity/content conflicts, out-of-order
chunks, missing/corrupt content, mixed-source cursors, private-write rejection,
quota accounting, read-error poisoning and rollback when the four-mutation
budget fills partway through a helper. It includes 64 KiB streaming and a
historical-snapshot oracle. `just test::unit` runs these checks; the Station
package also builds/tests them using its own dependency manifest.

Capacity is explicit: chunks are 256 bytes, namespace values 32 bytes, descriptor
values 104 bytes, keys 23 bytes and cleanup at most two chunks. A 64 KiB record
uses 71,551 logical key/value bytes plus 55 bytes for its namespace; provider
indexes, authority history and retained roots add separate overhead. Record and
staging byte/count quotas are durable configuration. The u32 encoding ceiling
is not a qualification of arbitrary multi-gigabyte records. Total retained
record count does not size an array or whole-record buffer in the implementation.

Local Linux x86_64 qualification passed: `just check`, standalone Station
package tests, `just test::publication` and the existing `just test::query`
regression. The [retained report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/m14-publication-2026-09-26.json)
records source hashes, sizes, workload and phase timings: staging 34.566s,
one-page sealing 4.781s, publication 18.878s, one-page cleanup/recovery 21.203s,
and completion 91.551s (170.979s total phase time, excluding build/provider startup).
The native descriptor/cursor/returned part occupy 104/144/416 bytes; these are
type sizes, not a process-RSS measurement. The one-page recovery phases are separated from ordinary
64-page preparation/completion. A preliminary whole-write one-page stress run
was interrupted for excessive repeated cache work; it is not passing evidence.
These proofs concern one authority on Linux x86_64 and process/store restart,
not host power loss, production throughput, CRDT convergence, language SDKs,
remote uploads, physical reclamation or deployment-launcher support. Hosted CI
feedback/cost for the additional task has not yet been measured.

The M17 Document package now runs eight component tests in `just check` and
`just test::packages`. They include all 24 permutations of four concurrent
changes with duplicate delivery, nested parent deletion/child edits, text anchor
deletion and concurrent insertion, explicit register conflicts/resolution,
missing/null/type errors, full-width values, Unicode and failed candidate writes.
An 80-change text schedule stores 640 scalar elements and more than 2,048 index
entries while traversal advances one bounded transition at a time. The standalone
suite passed in 1 s with 16 MiB process RSS (including the in-memory test store);
this is not a production resident-memory or disk-recovery measurement. Full
repository checks passed. Durable acceptance, checkpoint/compaction, SDK and
placement evidence remain pending.

M17's Document service component now passes 14 standalone tests (1 s, 16 MiB
process RSS including fixtures), and `just check` passes. The private-turn fixture
reconstructs every staged proposal, discards it before commit, and verifies that
only final acceptance changes the head. Three acceptance mutations leave room for
one framework mutation plus the success output. Other schedules cover original
revision recovery for duplicate changes, frozen request identity, rejected-node
cleanup, candidate quota exhaustion, exact older reads, logical retirement and
current read denial. The maximum synthetic head encodes to 252 bytes. Disk/node
failure, checkpoint/compaction and public SDK/placement proofs remain pending.

The Document checkpoint component extends the standalone suite to 16 tests,
passing in 1 s with 16 MiB fixture-process RSS. It reconstructs every checkpoint
staging proposal, preserves unlimited-history duplicates and deletion anchors,
and advances finite epoch/floor only in the final decision. Tests reject stale
epochs and recycled replica counters, verify accepted tail requests, preserve an
older checkpoint after new text edits, and reclaim rejected checkpoints or
accepted intervals after permanent retirement. Live accepted intervals remain
physically retained; no reachability collector is claimed. The root check passed;
disk recovery qualification is running separately.

## Fuze logical type foundation

The local `Types` profile has nine passing focused Zig tests, including 46
independently generated Python stdlib scalar cases for exact integer widths,
decimal coefficients, IEEE floats, Gregorian dates, timestamps and UUIDs.
`just test::fuze-types` checks fixture drift and executes descriptor/value
truncation, incompatible definitions, recursive budgets, escaped duplicate JSON
keys and exhaustive allocator-failure cleanup schedules. This is local
codec/conversion evidence, not CSV/JSONL execution, installed SDK/Arrow extension,
durable file recovery or comparative performance evidence. The original
six-scalar Fuze package suite passed before recursive codec additions; final-tree
package and repository checks are recorded separately when executed.

The type-foundation tree passes full `just check` on Linux x86_64 with the pinned
Zig 0.17 shell and locked frontend dependencies: generated native/application/ABI
contracts, unit/CLI checks, independent fixtures, frontend validation/tests and
Docusaurus build. The initial contract commit `cb86170a` separately passes
`just ci-clean --lane core` in a fresh checkout, including disk Ursula,
service/client/caller/inspection/state proofs. This clean result applies to that
contract-only commit, not subsequent type or reader implementation. One focused
shell entry failed due to a missing cached Nix derivation; retrying with
`--option eval-cache false` resolved the environment failure without changing pins.

## Fuze bounded file sources

`just test::fuze-sources` passes 23 focused Zig tests, including the nine type
checks. Six independent Python csv/json/Decimal cases compare exact schema and
neutral value bytes at chunk widths 1, 2, 3, 7 and 8192. Separate framing schedules
split a quoted/BOM/newline corpus at every width. The tests cover partial and raw
schemas, multi-file names, sparse/nested values, integer precision, late outliers,
unknown fields, malformed/ragged input, work limits, option ownership, changed
content, current denial, cancellation, failed-prefix completion, binding
truncation/definition rejection and exhaustive allocator-failure cleanup.

These callbacks use in-memory fixture sources. They establish neither physical
file/capture durability nor installed caller, compression, Arrow or DuckDB
performance qualification. Full checks and clean CI for the source checkpoint
are recorded when executed; the earlier contract-only clean run does not qualify
this implementation.

The source checkpoint passes full `just check`, including generated contract
checks, Zig units, CLI diagnostics, frontend tests and the documentation build.
A subsequent focused rerun of all 23 source/type tests passes after centralizing
saved-binding metadata validation. Logs are `/tmp/transit-fuze-sources-check.log`
and `/tmp/transit-fuze-source-final-test.log`; these local paths are not portable
artifacts or independent durability evidence.

Committed source checkpoint `2b729f7a` passes `just ci-clean --lane core` without
inherited outputs. Foundation/package checks, properties, client ABI, Station,
disk storage, service, runtime upgrade, callers, inspection and state all finish
successfully. Evidence is `.cache/ci/clean/2b729f7afdcc-transit-ci-9iwhecgd` and
`/tmp/transit-fuze-source-ci-clean.log`. This is the core lane, not every integration
or installed SDK profile.

The shared file/native SQL checkpoint passes all 65 Fuze package tests and
`just test::sql`: 104 independent parser ASTs, 86 Table plans/results and 24
unified results over three source bases/eight page widths, plus declaration and
mutation oracles. File tests exercise shared finite filtering/projection/LIMIT,
COUNT/ordered SUM, late failures behind LIMIT, exact typed uint128 predicates,
and exhaustive allocation failures. Logical JSON tests preserve recursive
descriptors, full-width integers and signed floating zero through owned codecs;
missing/foreign definitions and noncanonical numeric strings reject. Logs are
`/tmp/transit-fuze-logical-json-test.log` and `/tmp/transit-fuze-sql-regression.log`.
Physical acquisition, installed SDK extensions and comparative performance
remain separate qualification gates.

## Captured local file queries

`just test::file-query` passes 83 cases against the real `transit` executable on
Linux x86_64. Six independent Python source fixtures and all 46 scalar oracle
cases cross acquisition, discovery/explicit decoding, SQL and neutral JSON;
the Python checker reconstructs canonical descriptor/value bytes independently.
Other cases verify gzip optional fields/header CRC/payload CRC/size, truncation,
trailing/concatenated members, encoded/expanded quotas, exact aggregate results,
late failures behind LIMIT, explicit type-error cells, duplicate names/keys,
UTF-8 failures and invocation validation.

SIGINT during idle/partial stdin and blocked stdout exits 130; a broken output
pipe exits 1. SIGKILL during acquisition leaves no named capture. Each case
checks its private temporary directory. Rewriting the original file after the
schema is published leaves all 10000 captured values unchanged. A 192 MiB CSV
scan returns the expected count under a **96 MiB RLIMIT_AS** process ceiling;
captures use `/var/tmp` disk storage. This is larger than the process's permitted
address space, not a claim that input exceeds host RAM or that host caches were
cold. No durable job is admitted, so these are ephemeral cleanup/immutability
proofs rather than accepted-work crash recovery.

The CLI checkpoint passes full `just check` (generated contracts, Zig/CLI units,
independent fixtures, frontend checks/tests and documentation build). Logs are
`/tmp/transit-fuze-cli-proof.log` and `/tmp/transit-fuze-cli-check.log`. Arrow, installed
SDK extensions and the DuckDB performance matrix are not qualified by this run.

## Logical Arrow export

`just test::logical-arrow` passes **100 PyArrow 23.0.0 cases** on Linux x86_64.
All 46 independent scalar fixtures and six source fixtures cross the real CLI
into IPC, with Python reconstructing exact canonical values from Arrow buffers.
Temporal validation reads integer units without Python datetime truncation;
decimal uses widened Python Decimal precision. The separate neutral-JSON bridge
checks binary, interval, civil timestamp, fixed arrays, maps, tagged unions,
structs, lists and JSON across value/null/missing/type-error/conflict. Canonical
type metadata, full-width conflict IDs, inactive variants and ownership after
the producer exits remain intact.

Independent checks include physical schema/nullability, full Arrow validation,
batch splitting at widths 1/8 under 64 KiB segments and missing end markers on
late failure. The Fuze package passes 66 tests, including logical IPC round trip,
tiny workspace/output failures and the previous allocation schedules. Logs are
`/tmp/transit-fuze-arrow-proof.log` and `/tmp/transit-fuze-logical-arrow-cli.log`. These
prove local IPC export, not installed SDK, logical IPC import/C ownership,
Flight expansion or comparative performance.

The logical Arrow checkpoint also passes full `just check` and a rerun of all
83 real file-query host cases; see `/tmp/transit-fuze-arrow-check.log`. Rich Arrow
export remains inside the original output/workspace bounds.

Structural operations pass **11 focused type tests / 68 Fuze package tests**.
The 46 independent scalar fixtures now also compare Python-computed semantic
SHA-256 hashes, including float32 widening and signed-zero normalization.
Recursive tests distinguish null/missing, check exact uint128 ordering, typed map
equality and rejection of error/conflict/unsupported traits before comparison
short-circuiting. Hashing does not change the bit-preserving neutral codecs.
The log is `/tmp/transit-fuze-operations-test.log`.

## Local logical codec and installed owners

`just test::logical-codec` passes 91 independent scalar/recursive/state fixtures
through both the C ABI and local native port on Linux x86_64. It compares exact
binary values and type fingerprints, the independent scalar structural-hash
oracle, generated recursive JSON Schema validation and PyArrow interpretation.
It rejects missing/foreign definitions, truncation, trailing bytes and noncanonical
hex, and checks explicit decimal rounding. Native input bytes are overwritten
before returned buffers are read; copied results remain valid after native
buffer release. Fuze's allocation-failure test covers every allocation in a
complete uint128 binding/result operation.

`just bindings::logical-test` installs current wheels and Node tarballs outside
the checkout and passes the same 91 fixtures through public Python/TypeScript
logical owners. Byte arrays are independently owned, results survive later calls
and codec closure, and closed codecs reject work. Native artifacts come from the
local pinned build. This qualifies local document/codecs and logical IPC export;
it does not widen the stored/native query or Flight profiles, qualify other
language logical APIs, or establish comparative performance. The 100-case
`just test::logical-arrow` schedule also passes after sharing its recursive
fixtures with these boundary checks.

## File comparison baselines and metadata execution

The [2026-09-30 evidence](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/fuze_benchmarks/results/2026-09-30/README.md) freezes
numeric budgets in commit `5052c59e`, before the metadata optimizations. The
optional benchmark shell pins DuckDB 1.5.2/build `8a5851971f` and PyArrow 23.0.0
from the unchanged lockfile. `just doctor` and the optional-shell version/build
checks pass. The harness uses the real CLI capture boundary and Fuze source,
query and Arrow owners; DuckDB remains a development dependency.

The accepted baseline contains 792 samples over nine shapes, five schema modes,
two input-cache conditions and two engines, including separate projection,
batch-size, filter, COUNT and SUM experiments. Every case has three raw
repetitions and verified source hashes/results. The same eight-query six-scalar
driver runs against `d5541301` and candidate with one discarded warmup and nine
measured processes per binary. Median candidate/control ratios are 0.9960–1.0480.
A 600058901-byte input completes in four modes under a fresh 256 MiB RAM/cache
cgroup with swap disabled, actual peak 268435456 bytes and no OOM events.
Exact commands, scope differences, original failures, hashes and compressed raw
JSON reports accompany the baseline. Executable VmHWM and process-lifetime
wait4 RSS are separate counters; the latter includes the pre-exec launcher.

The harness rejects wrong counts/checksums, missing phases/completion and changed
captures. Its six Python evidence tests also reject incomplete/dirty reports,
changed workloads/drivers/CPU, missing repetitions and numeric regressions; a
failed check replaces any prior successful report. The numeric checker recomputes
metrics from raw observations and requires identical declared conditions. It does
not infer parity from a successful process exit or compare incompatible allocator
counter scopes.

The descriptor-validation optimization at `19d3ba7d` passes all 25 focused
source/type tests. The bounded CSV column-map implementation at `f509cdfb` passes
27, including reordered/absent optional headers and rejection of a replacement
valid binding during an active scan. Its map is rebuilt per file; current checks,
full-row conversion, source verification and failed-prefix behavior remain.
At `00f83fc0`, full `just check`, all 83 executable file-query cases and all 100
independent PyArrow cases pass. The benchmark binaries are rebuilt from that
source; generated local Zig caches were then removed before candidate measurement.

The first complete optimized matrix passes its result, allocation, I/O-count,
memory, scan/query and specialized-path checks but fails the numeric timing gate:
12 cold-acquisition/phase wall limits and one discovery CPU limit. The retained
report distinguishes this failure from successful correctness checks. Investigation
shows large wall/CPU separation in cold acquisition with unchanged bytes and
similar acquisition CPU; the unchanged repeat below tests reproducibility. These observations
are not a passed performance gate or final committed-HEAD clean qualification.

A complete unchanged repeat also fails seven capture/discovery timing limits in
different cases. Both optional metadata changes are withdrawn at `cffa7b56`;
none of these failures is waived and no budget is raised. The
[experiment archive](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/fuze_benchmarks/results/2026-09-30/README.md#withdrawn-metadata-experiments)
retains every raw run and both failed gate reports. A source comparison verifies
that all implementation/generated-contract/build/toolchain paths again match
accepted baseline `5052c59e`. The delivered feature uses that measured baseline;
it makes no qualified optimization or DuckDB-parity claim. Final clean checks
remain a separate requirement.

### File-query integration with current main

The schema-on-demand branch integrates `main` at `9fdf1d02`, including current
native definitions, SQL diagnostics and explicit `AS` source aliases. Alias
resolution lives in the shared `SqlLowering` path for file and native queries;
it preserves source identity, binds inner/outer qualifiers separately and rejects
bare aliases or references to the hidden original qualifier. SDK resources are
regenerated from the merged Zig owners.

The merged tree passes `just doctor`, full `just check` (including documentation
production build), and `just test::sql`: 113 independent SELECT ASTs, 92 real
plans and 28 unified results, plus mutation/declaration fixtures. The first
expanded file-query proof incorrectly expected bare aliases to succeed; the
shared parser rejects them. Correcting that expectation and the new guide text
leaves the implemented grammar unchanged. The complete rerun of
`just test::file-query` passes 89 real CLI cases, including explicit/nested aliases,
invalid qualifiers and all existing capture/gzip/cancellation/192 MiB memory cases.

The frozen benchmark artifacts retain their exact pre-integration revisions.
Integration does not reinstate either withdrawn metadata experiment and does not
turn those historical timings into measurements of a new revision. Committed-HEAD
clean qualification remains outstanding at this integration checkpoint.

The subsequent rebase uses `origin/main` at `ac9ad43d`, which adds native SQL
output aliases and replaces its current protocol definition. Native compilation
and generated SDK resources retain that implementation. File plans keep their
previous output-name profile and explicitly reject output aliases; source `AS`
aliases remain supported. Earlier merged-tree checks do not qualify this rebased
revision; final checks must run again.

### Post-merge Fuze qualification

Follow-up revision `a24f5cd3` passes locked frontend installation, full
`just check`, `just test::sql` (134 independent SELECT ASTs, 105 compiled plans
and 44 unified results), `just test::fuze-types` (11 tests / 46 scalar fixtures),
`just test::fuze-sources` (25 tests), `just test::file-query` (92 real cases),
`just test::logical-arrow` (100 PyArrow cases) and `just test::logical-codec`
(91 C ABI/native-port cases). The three added file-query cases reject output
aliases in this narrower profile; native SQL retains its output-name support.

Its specialized six-type control still fails the frozen 1.15 ratio budget in
seven predicate/aggregate cases. The
[post-merge evidence](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/fuze_benchmarks/results/2026-09-30/README.md#post-merge-specialized-path-regression)
retains the complete raw repetitions and scoped failed gate. This is a detected
regression, not final performance qualification. Final clean lanes and the
installed-owner rerun remain outstanding under issue #53.

Native plan validation at `a99a9c59` avoids rebuilding an output schema when
validated unique source names and projections already determine it. Aliased
outputs retain their combined collision check. Binding also uses the same
private canonical encoder after complete plan/basis validation, avoiding a
second shape traversal; public encoding independently validates its inputs.
Wire bytes, definitions, fingerprints, page/source checks and cancellation are
unchanged. Fuze package tests and the complete independent SQL proof pass after
both changes. The final paired six-type control passes every unchanged 1.15
budget with ratios 1.0003–1.1219. Raw measurements, exact hashes and both prior
failed trials remain in the linked evidence. Final clean lanes are still pending.

At `331abe3a`, full `just check` and the 52 native C ABI/port codec cases pass.
The clean core lane completes all 22 tasks, including signed service and disk
recovery. Clean growth completes its first eight tasks: Arrow, logical types,
sources, all 92 file-query cases, 100 logical Arrow cases, 91 logical codec cases,
immutable pages and growing authority recovery. Main then advances through
PR #57 to `8bd85869`; integrating it supersedes this source. The owned clean run
is interrupted during `test::growing-service`, with exit 130 and no surviving
owned processes. Growth is incomplete; experience, launchers and bindings did
not start. The retained checkpoint (archived)
records task timings, completion and log hashes. These results do not qualify
the new integration implicitly.

The rebase preserves both evidence-ledger additions and every original commit
author/committer date. Fuze, Arrow, the six-type driver and `flake.lock` match
the measured native implementation; its raw benchmark reports retain their
original revision identities. Main's new native definitions, generated caller
resources, Table admission and transport changes require fresh integration
checks and ordinary clean lanes.

### Qualification continuation after PR #54

PR #54 merges as `5f46096b`; issue #53 retains the final qualification gates.
The focused signed query run at `bf39a197` passes KV and Table recovery in
31.79 s and 33.42 s respectively. Each returns 41 rows, six segments and 13584
IPC bytes after frozen upload retry and worker/node/disk restart, then checks
prefix revocation and released source pins. Document provisioning fails with
`AuthorityUnavailable` before its query schedule begins. Ursula reports
`ColdBackpressure` at the existing 8388608-byte hot-store limit. This is a failed
three-source run; no provider limit or failure is waived. The
retained failure (archived)
records the command, source and log identity. Diagnosis and final ordinary clean
lanes remain outstanding.

The unchanged Document-only reproduction fails the same way. The proof's seed
driver propagates transient errors immediately, although GenServer preserves
its pending signed request and the real query host retries it. The corrected
driver retains the 20-step progress bound and adds a ten-second availability
retry budget, preserving frozen mutations and discarding only unsent private
read candidates. The proxy first refuses a seed turn, then withholds its accepted
receipt; both retries must use identical signed bytes and recover the original
receipt. The old native helper fails this injected schedule as expected.

The corrected diagnostic passes KV/Table/Document in 32.04/33.85/296.13 s,
including all existing upload, restart, result, revocation and pin checks. Its
WAL backend is file-based but its Nix scratch directory is on tmpfs; the final
committed-HEAD recovery run must use the owned ext4 scratch directory. Storage
and resident-page limits are unchanged. The linked report retains both failed
runs, the negative control, exact source/log hashes and diagnostic scope.

Clean experience at `efc7e001` passes Board and documentation checks/build, then
fails on formatting of the TypeScript logical-value guide. The formatting fix
passes `just bindings::node-check`. The prior `bf39a197` clean core passes its
first 18 tasks, including Station, disk storage and signed service, then fails
runtime upgrade with a backend `ReadFailed` and `AuthorityUnavailable`. An
unchanged focused reproduction passes; the initial cause is not established,
and final clean qualification still must pass. Neither failed lane is complete.

Hosted growth on the tracking PR's merge revision `2b53c1fc` passes twelve
tasks, then the combined Table/query proof fails at its seal-only snapshot
barrier. The fixture assumes small mutations upload before applying, but current
`prepareNext` selects direct execution for requests of at most 223 bytes. Its
later staged cancellation and part-rejection cases make the same assumption.
The corrected CLI fixtures use 200-byte values within the existing 220-byte
Table bound to select publication staging; no runtime path or limit changes.
The short lost-reply operation still verifies direct execution, exact recovery
and preservation of its applied result and row when cancellation follows.
The retained Table proof record (archived)
includes hosted completion metadata, the failed explicit-begin adapter trial,
source identities and the focused physical-disk rerun.

The corrected focused `just test::table-query-writer` run completes on ext4 in
40.117 s, recovering both initialization receipts and preserving the four-mutation,
256-byte-value and eight-resident-page bounds. The interactive snapshot is held
for 0.302 s during the final apply. These are proof timings, not a latency budget.

### Integrated launcher recovery qualification

Clean experience at `c64e5b96` passes its first six tasks, then misses the
Station Arrow reply's shared 60-second replacement/completion window. The
retained launcher record (archived)
contains completion metadata, task timings and stopped-fixture log hashes.
Main advances to `a4ba1124`, including the closing-response transport fix and
console write-observation changes. Rebase preserves all commit author dates.
The unchanged launcher proof still fails after integration; its original query
later completes without resubmission, 61.853 s after admission. This later result
does not pass that deadline. Proxy connection reuse and slower observer polling
also fail and are removed. The underlying provider-delay cause is not established.

The fixture now bounds two phases separately: automatic courier replacement must
finish within 60 s, and the resumed complete Arrow exchange has its own fixed
60-second window. This increases the total test allowance; it is not a passing
result for the former combined window or a runtime latency guarantee. Neither
phase extends its deadline after transient reads. Runtime request deadlines,
resource quotas, signed commands, current authorization and all result/recovery
assertions remain unchanged.

The focused ext4 run passes with 292 refused reads, one courier replacement in
30.257 s and subsequent complete Arrow exchange in 32.326 s, then passes worker
recovery, upgrades, Board provenance and persistent stop/start. A negative control
removes only automatic courier restart and fails at the unchanged replacement
gate. Its original topology is restored and the owned failed installation stopped.
Fresh ordinary clean lanes remain required at the final integrated source.

The earlier physical-disk query result (archived)
at `e870713e` passes KV/Table/Document recovery, but does not qualify the newly
integrated transport implicitly. Hosted run `36815884722` starts no jobs because
GitHub reports an account payment/spending restriction; it supplies no test result.

### Physical-disk captured query delivery

The clean growth run at `be27b037` passed its first eight tasks, then exceeded
`growing_query.py`'s 180-second complete-delivery limit. An unchanged focused
run on CPU 12 also exceeded that limit. The same binaries and one-CPU profile
completed on tmpfs with delivery taking 34.516 seconds; that diagnostic does not
qualify disk durability. These observations are consistent with physical WAL
cost, without isolating every source of shared-host I/O contention.

The fixture now allows 600 seconds for complete delivery, matching the existing
physical-disk proof allowance. **This increases that phase's test allowance from
180 to 600 seconds.** Other query phases retain 180 seconds. Workload, one-CPU
execution, resident pages, lost-reply schedules, exact results, cancellation and
retained acknowledgements are unchanged. Runtime limits and the frozen native
and file performance budgets are unchanged. A fixture time limit does not define
a runtime latency guarantee.

The focused ext4 run passes with the revised fixture and unchanged implementation:
write 10.691, seal 7.633, recover 41.916, publish 4.675 and deliver 242.177 seconds.
It verifies all 41 rows and 21,296 IPC bytes. The delivery report (archived)
retains both original deadline failures, the memory-backed diagnostic, source and
log hashes, and the passing dirty-tree fixture identity. It also retains the
superseded full check and complete core/experience lanes at `be27b037`; these do
not qualify later revisions implicitly. Final committed-HEAD qualification
remains outstanding.

### Finite HTTP and gRPC saved-call marker checks

At `0633d355`, the clean growth lane passes its first 24 tasks, including complete
HTTP/gRPC worker recovery and the corrected combined Table/query writer schedule.
The HTTP example then fails after its initial publication commits a call:
`ChangedCallConfiguration` comes from comparing the stored 48-byte `SPU1` upload
marker with the raw `HTQ1` request reference. An unchanged focused gRPC example
reproduces the same mismatch with `GRQ1`. The lane remains incomplete; the
example publication report (archived)
retains its task results, independent reproduction, prior core/experience passes
and log hashes.

Both examples now construct the expected marker through Station's shared
`PublicationUpload.marker` helper. The stored format and peer/correlation checks
remain unchanged. Package tests verify an independent marker byte fixture, invalid
identity rejection and equality with the stored upload marker. Each real example
also rejects a changed endpoint revision before resuming the original call.

The focused local disk runs pass for HTTP (53.59 seconds), gRPC (69.90 seconds),
HTTP with fresh-key bootstrap (56.40 seconds) and gRPC with fresh-key bootstrap
(72.30 seconds). Each reuses the original call across caller replacement, sends
exactly once and replays after node/store restart with the peer stopped and
credential removed. These timings exclude compilation. The initial development
check omitted an explicit endpoint revision and failed with a fixture `KeyError`;
the report retains that failure and the corrected fixture source hashes.
Compose and Substrate variants were not run for this correction. Final integrated
qualification is recorded separately.

## Boolean integration with native admission and Fuze validation

At `014e4f6d`, the Boolean branch is rebased onto main `e82c8430`, retaining
#54's validated canonical encoder and unnamed-output schema validation,
#57's inline Table admission and captured read selectors, and #58/#59's transport
and qualification changes. The current native definition is
`23c4c85312d089e41826bb76da6ffa2b6a009fc49bd8655bcb813524f2f401e7`.
Generated contracts and independent Python/OpenSSL signing fixtures cover the
combined definition. Both prior component-only definitions explicitly reject.
The existing Boolean FZP1 layout and its separate identifier remain unchanged.

Full `just check`, `just test::sql`, `just test::unified-codec`,
`just test::file-query` and `just bindings::node-check` pass at that committed
source, exit 0. This includes 151 ASTs, 122 plans/Arrow cases, 56 results across
three sources/eight page widths, 57 documentation examples, 88 native/port codec
cases, 95 real file-query cases and all 39 Node tests. Log:
`/tmp/transit-sql-boolean-main-e82-check.log`. The generated native-schema diff
against main changes only the definition; captured-read fields remain present.

The integration measurements (archived)
retain clean source/binary/driver/lock identities, alternating raw samples and
the exact frozen-budget comparison. Nine paired six-type samples against main
`e82c8430` return the same results with candidate medians 0.8–8.3% higher.
A separate nine-pair run uses the original control binary with its verified
`5ba8f349` SHA-256 prefix and unchanged 15% budget. Its int64, uint64, UTF-8 and
binary predicate cases exceed that budget at 17.8%, 16.5%, 20.2% and 18.6%; the
**specialized performance gate fails**. A report's successful execution status
means samples/results completed, not that its numeric budget passed.
Seven paired compiler samples against current main show four SELECT medians
76–98% higher and existing paged aggregates 4.2–5.5% higher. These replace neither
the earlier source-qualified measurements nor any frozen limit. Shared-host
load, compound throughput, installed callers and native I/O remain separate.

The pre-rebase clean core at `1bd979b5` was intentionally interrupted after new
main changes landed. It is incomplete, with `completed: false`, 269.85 seconds
and checkout `/var/tmp/transit-ci-3_i52gm9`; log:
`/tmp/transit-sql-boolean-sql-clean-core.log`. It does not qualify the integration.
The second instrumented service run at `051c766a` passes and retains its owned
fixtures under `/var/tmp/transit-sql-service-diagnostic-8jwnky5h/tmp`; it does not
reproduce or explain the original clean-service failure. Private stores and keys
remain outside Git. The earlier failed clean result remains failed.

Committed-HEAD clean core at `014e4f6d` passes all 22 tasks in 1280.49 seconds;
terminal metadata is retained at
`.cache/ci/clean/014e4f6d35d3-transit-ci-o6sevl3q`, log
`/tmp/transit-sql-boolean-main-e82-clean-core.log`. Clean experience at
`0b8f3750` fails after six passing tasks: the final Station launcher Arrow reply
misses its unchanged deadline (309.20 seconds task / 593.61 seconds lane).
Checkout `/var/tmp/transit-ci-zpxsqzvc` and log
`/tmp/transit-sql-boolean-main-e82-clean-experience.log` retain evidence. Its
owned services are stopped; data, keys and logs remain outside Git. Client
telemetry includes `HttpCapacity` refusals, but the timeout cause is unestablished.
Other lanes and installed all-source recovery remain unqualified.

### Validation reuse and current-main integration

At `c5cce70a`, the branch includes main `a4ba1124`, retaining unavailable-read
observation retries without implicit mutation resubmission and persistent
console history. The only rebase conflict joins both verification-ledger
additions. Author/committer dates are preserved; the native and FZP1 definitions
are unchanged by these main commits and the following optimizations.

Atom representation and schema correspondence are checked once per full plan
validation. The private encoder consumes that validated shape; each binding
call reuses its own schema validation before hashing. Public encoding still
rejects invalid UTF-8, oversized bytes, nonfinite floats and unknown columns;
binding still rejects type mismatches. No validation flag survives the call,
and continuation/source checks remain. SQL lowering fills owned output storage
to reduce intermediate plan copies without changing literal ownership or cleanup.

Full `just check`, `just test::unit`, `just test::sql`,
`just test::unified-codec` and `just test::console-history` pass at this executable
source, exit 0; log `/tmp/transit-sql-boolean-main-a4-check.log`. The independent
SQL and native/port counts remain 151 ASTs, 122 plans/Arrow cases, 56 results
across three sources/eight page widths, 57 documentation examples and 88 codecs.
The console proof exercises real PTY search/accept/cancel, Unicode/multiline,
restart, concurrent append, malformed records, permissions and file failure.

The retained validation measurements (archived)
contain raw alternating samples, binary/source/driver/lock identities, reproduction
commands, dirty exploratory patches and the committed-source six-type gate.
Nine measured pairs plus a discarded warmup return identical results. The eight
ratios against the original frozen control are 1.0042, 1.0322, 1.0233, 1.0627,
1.0217, 1.0115, 1.0186 and 1.0010: **the specialized subset passes** its unchanged
1.15 limit. `budgets.six_ratios` verifies complete clean evidence; the control,
driver, lock and CPU match the original budget. Other file matrices and the
large-input gate are not requalified. The earlier failing measurements remain.

Seven compiler pairs against `e82c8430` still show 64–92% overhead in the four
SELECT probes; the two paged aggregates are 1.4–1.5% faster in this sample.
Main's intervening CLI commits do not change that control's query/driver/lock
inputs. These shared-host component results do not establish native latency,
compound throughput or a complete performance pass. Compiler work remains open.

Committed-HEAD clean core at `c5cce70a` passes all 22 tasks in 883.95 seconds,
exit 0. Terminal metadata is retained at
`.cache/ci/clean/c5cce70a7722-transit-ci-yb7tf4xi`, log
`/tmp/transit-sql-boolean-main-a4-clean-core.log`. PR #52 and issue #37 track
the failed experience proof, remaining lanes, typed SDK APIs and installed
recovery. This pass qualifies that executable source, not later SDK edits.

### Typed predicate programs in Python, Node, Ruby and Rust

These four SDKs add typed postfix atoms/operators, bounded plan construction
and owned inspected program values. Their ordinary single-atom constructors
remain available. Shared Zig retains validation, canonical encoding and
execution; host code only constructs neutral values and checks response shape.
C, C++, Java, .NET, Erlang and Elixir program constructors/inspection are still
unimplemented; native/port support does not qualify those public adapters.

`boolean_bundle_fixtures()` in [unified_codec.py](../../../tests/query/unified/unified_codec.py) shares nine
independent canonical bundles with the native/port and installed SDK consumers.
Seven literal programs cover six scalar types, full-width values, negative zero,
Unicode/binary and multi-chunk literals. The additional fixtures independently
encode an all/state/NOT/AND program and the 64-instruction boundary. The two real
transports pass all 96 shared codec cases. Installed consumers verify exact
bundle bytes, invalid stacks/types/limits and input ownership. Python, Node,
Ruby and Rust pass in `/tmp/transit-sql-boolean-four-sdk-codecs-2.log`; no source
authorization or recovery claim follows from that local run. The first run
stopped because the test omitted Python's existing `ValueError` for an invalid
column; the corrected test accepts that rejection without changing SDK behavior.

The four package builds, Node strict checks and all 39 Node tests pass in
`/tmp/transit-sql-boolean-sdk-build.log`. Python's strict check passes all 23
source files in `/tmp/transit-sql-boolean-python-types.log`. The public query
guides describe exact instruction ownership and the remaining language profiles.
Reproduce installed codec checks after those package builds by invoking
`sdk_unified.install` for `('python', 'node', 'ruby', 'rust')` in a fresh private
directory; `just bindings::unified-codecs` runs the complete default language
inventory. The other six consumers still cover their documented atom profile.

The signed query schedule now checks Boolean EXPLAIN structure, redacted
literals and the 64-instruction result through each enabled program adapter,
then repeats current-denial and retired-source checks. Unsupported SDK adapters
are explicitly excluded from those program cases; the printed caller count
identifies coverage. The KV run with Python sync/async, Node, Ruby and Rust
passes, exit 0, in `/tmp/transit-sql-boolean-four-sdk-kv.log`: seven enabled
inspection callers agree, then current denial and source retirement reject.
The unchanged single-atom delivery workload recovers after source/requester/
node/disk restart, including a transient requester read timeout. It verifies
41 rows, six segments and 13,584 bytes with eight resident authority pages,
an 8 MiB hot store and 78 cold objects (8,021,154 bytes), completing in
175.65 seconds. This is an integration sample, not a latency SLO. It does not
establish compound-plan delivery/recovery or Table/Document coverage.

Full `just check` passes, exit 0, in `/tmp/transit-sql-boolean-sdk-check.log`.
Final documentation and Node formatting/lint checks pass in
`/tmp/transit-sql-boolean-sdk-docs.log`. All-language and compound durable
recovery qualification remains open. Reproduce the signed profile with
`zig build test-unified-query -Doptimize=ReleaseSafe
-Dunified-sdk=python,node,ruby,rust -Dunified-source=kv` in the pinned shell.

### Typed predicate programs in Java, .NET, Erlang and Elixir

The continuation from `30982a1e` adds owned typed program constructors and
redacted inspection values to these four SDKs. Java and .NET copy their
instruction collections; BEAM retains immutable lists, tuples and binaries.
Erlang and Elixir share the existing adapter, with explicit Elixir struct/record
conversion. Programs carry one to 64 non-nesting postfix instructions. Shared
Zig still owns source binding, complete program validation, canonical encoding
and evaluation. These host API additions do not change the native or FZP1
definitions. C/C++ constructors and compound file plans remain unfinished.

The Java/.NET/BEAM package builds pass in
`/tmp/transit-sql-boolean-managed-build-2.log`. Installed consumers for all four
languages pass in `/tmp/transit-sql-boolean-managed-codecs.log`, including the
nine independent Boolean bundle fixtures, all six scalar types, all operators,
negative zero, Unicode/binary, long literals and the 64-instruction boundary.
Malformed stacks, excess instructions, unavailable columns and scalar/source
type mismatches reject. Managed inputs are copied before their caller-owned
lists are cleared; BEAM checks reject nested programs. The Elixir consumer
requires the public program struct and exact conversion back to its record.
These are local codec checks, not durable execution evidence.

Full `just check` passes, exit 0, in
`/tmp/transit-sql-boolean-managed-check.log`, including all 96 native/port codec
cases, generated-contract drift and the documentation build. Reproduce the
installed codec checks after `just bindings::java-build bindings::dotnet-build
bindings::beam-build` by invoking `sdk_unified.install` for
`('java', 'dotnet', 'erlang', 'elixir')` in a fresh private directory inside the
pinned bindings shell. The signed query schedule now enables these four program
inspectors; its source-specific outcomes are recorded separately below.

The default Debug signed KV schedule passes, exit 0, in
`/tmp/transit-sql-boolean-managed-kv.log`. Six native/port/managed SDK inspectors
agree on Boolean EXPLAIN, literal redaction and 64 instructions, then reject
after current revocation and source retirement. The existing single-atom
workload recovers through source/requester/node/disk restart and verifies 41
rows, six segments and 13,584 bytes. It retains eight resident authority pages
and an 8 MiB hot store, with 73 cold objects / 8,020,314 bytes, completing in
239.56 seconds. This is not a throughput claim or compound-delivery proof.
Reproduce with `just test::unified-query -Dunified-sdk=java,dotnet,erlang,elixir
-Dunified-source=kv`. Explicit ReleaseSafe, Table/Document, compound delivery
and current-source clean-lane qualification remain separate gates.

The explicit ReleaseSafe KV run also passes, exit 0, in
`/tmp/transit-sql-boolean-managed-kv-safe.log`, completing in 86.72 seconds with
101 cold objects / 8,036,601 bytes. It has the same six inspection callers,
41 rows, six segments, 13,584 result bytes and unchanged resident/store bounds.
Reproduce with `just test::unified-query -Doptimize=ReleaseSafe
-Dunified-sdk=java,dotnet,erlang,elixir -Dunified-source=kv`. No comparison with
the concurrent Debug sample establishes a speedup or latency target. This run
qualifies typed Boolean inspection and the existing single-atom recovery
schedule only; Table/Document and compound-plan recovery remain open.

Committed-source clean core at `f6ed5fd2` passes all 22 tasks, exit 0, in
1076.22 seconds. The log is `/tmp/transit-sql-boolean-managed-clean-core.log`;
terminal timing/completion metadata is retained under
`.cache/ci/clean/f6ed5fd282cb-transit-ci-uun7d1gb`. This result precedes the
C/C++ ABI cutover below and does not qualify that replacement definition.

### Typed predicate programs in C and C++

The continuation from `f6ed5fd2` adds bounded C instructions, caller-owned
redacted inspection arrays and C++ program/inspection values. Preparation
borrows input instructions only for its synchronous call; the resulting bundle
owns its bytes. C++ binds literals from the original plan through a stationary
view, preserving their lifetime. Unknown instruction codes reject before
indexing; integer opcode storage permits validation without an invalid C++ enum
load. Shared Zig remains the validation, canonical encoding and execution owner.

The public C plan and inspection layouts change under the coordinated native
definition `b2a625681e95d8a208ebe65f4b7b86931b6582bdfcc9f85d66b043447b9473b9`.
The prior `23c4c853...` definition rejects. Generated schemas, all language
resources, independent canonical/signing fixtures and serving/reactive
descriptions move together. FZP1 program bytes and their separate definition
remain unchanged. Matching headers, SDK libraries and native artifacts are
required; this cutover supplies no conversion or reset of accepted work.

`just bindings::unified-codecs` passes all ten installed SDK consumers, exit 0,
in `/tmp/transit-sql-boolean-all-sdk-codecs.log`. Each checks the same nine
independent Boolean bundles, six scalar types, all operators, variable-width
input ownership and 64 instructions. The C/C++ tests also reject empty,
underflowing, extra-stack, oversized, unknown-opcode and invalid-source programs.
This is codec evidence, not source authorization or durable recovery evidence.
The separate C/C++ build/codec run also passes, exit 0, in
`/tmp/transit-sql-boolean-c-codecs-3.log`.

The first installed C run failed because its fixture installer did not write the
Boolean bundle files; the next exposed the invalid-enum load for opcode 99.
Both are corrected with the rejecting case retained. Their logs remain
`/tmp/transit-sql-boolean-c-codecs.log` and
`/tmp/transit-sql-boolean-c-codecs-2.log`. The first full check stopped on Zig
formatting; after formatting, full `just check` passes, exit 0, in
`/tmp/transit-sql-boolean-c-check-2.log`, including generated drift, all 96
native/port codec cases, Board checks and the documentation build.

Signed Boolean inspection is enabled for all ten SDKs in the existing source
schedule. Current-definition signed inspection/recovery, committed-source clean
lanes, Table/Document and compound delivery remain separate qualification gates.
PR #52 and issue #37 retain their terminal results and continuation handoff.

At `95d4abd0`, the all-ten-SDK ReleaseSafe KV schedule passes, exit 0, in
231.67 seconds. All 13 native/port/SDK callers agree on Boolean inspection,
redaction and 64 instructions. The existing single-atom delivery workload
recovers through source/requester/node/disk restart with exact upload retry,
current prefix denial and source-pin release: 41 rows, six segments, 13,584
bytes, eight resident authority pages, an 8 MiB hot store and 76 cold objects
(8,019,053 bytes). The log is `/tmp/transit-sql-boolean-all-sdk-kv.log`.

Committed-source `just ci-clean --lane core` at `95d4abd0` passes all 22 tasks,
exit 0, in 1111.20 seconds. The log is
`/tmp/transit-sql-boolean-c-clean-core.log`; terminal metadata is retained under
`.cache/ci/clean/95d4abd0d49c-transit-ci-kl2d3hfc`. This qualifies the core lane
for the native-definition cutover, not the following recovery fixture extension
or other clean lanes. Hosted run `36820952024` did not start its jobs because
GitHub reports failed account payments or a spending limit; skipped jobs are
not executed evidence.

### Compound programs in installed recovery

The continuation from `95d4abd0` adds an explicit compound profile to the real
source/requester recovery schedule. All ten installed SDKs construct the same
six-instruction program as the native fixture: a long UTF-8 comparison combined
with NOT of a comparison/state disjunction. Every typed bundle must match the
native canonical bytes, and all 13 caller variants prepare the identical signed
begin operation without dispatch. The independent result oracle excludes the
last two source rows: 39 KV/Table rows or 10 Document rows, preserving Document
element identities. Ignoring or changing the Boolean operators changes those
expected results. The original single-atom profile remains available.

The SQL shell additionally compiles a Boolean filter with a tighter threshold,
returning 31 KV/Table rows or eight Document rows before its LIMIT 33. This
prevents an ignored filter from passing merely because LIMIT selects the same
prefix. Its bundle and original signed request survive shell exit, lost reply
and exact retry; existing denial, ownership, complete-coverage and permanent
retirement checks remain. Resident pages, hot-store limits, operation budgets
and deadlines do not increase. Document retains its separate 64-page authority
profile; KV/Table use eight pages.

Build all packages and run all three sources with
`just bindings::unified-compound` in the pinned bindings shell. After building
matching packages, the equivalent explicit command is
`just test::unified-query -Doptimize=ReleaseSafe
-Dunified-sdk=python,node,ruby,rust,c,cpp,java,dotnet,erlang,elixir
-Dunified-compound=true -Dunified-shell=true`; add `-Dunified-source=kv`,
`table` or `document` for one source. Board/browser, console, example and expiry
profiles retain their separate schedules and cannot select this flag implicitly.

The updated proof executable builds and all ten installed codec consumers pass,
exit 0, in `/tmp/transit-sql-boolean-compound-build-2.log` and
`/tmp/transit-sql-boolean-compound-consumers.log`. The first build stopped on an
obsolete array-repetition spelling, corrected for pinned Zig 0.17; it did not
execute a schedule. Full `just check` also passes, exit 0, in
`/tmp/transit-sql-boolean-compound-check.log`. These checks do not establish
durable compound recovery; the signed source outcomes are recorded separately.

The combined installed run's **KV phase passes** in 327.75 seconds, including
joined caller/service cleanup before the next source begins. All 13 callers
agree on the compound bundle/prepared identity and verify complete results after
source/requester/node/disk restart. Current prefix denial and source retirement
reject. The typed program returns 39 rows / six segments / 13,288 bytes; the SQL
shell independently returns 31 rows, survives lost-reply exit and retries the
same bundle/command before retirement and collection. Bounds remain eight
authority pages and an 8 MiB hot store; the complete source phase records 138
cold objects / 16,738,044 bytes, including the separate shell query. The log is
`/tmp/transit-sql-boolean-compound-all-sources.log`. Table and Document phases
are still running or unrun at this checkpoint; this is not an all-source pass.

The same combined run subsequently **passes Table and Document**, and exits 0.
Table completes in 305.80 seconds with 39 rows / five segments / 12,048 bytes,
eight authority pages, 8 MiB hot store and 118 cold objects / 14,291,811 bytes.
Document provisioning takes 1107.88 seconds and the complete phase takes 1311.16
seconds: ten rows / two segments / 9,648 bytes, 64 authority pages, 8 MiB hot
store and 988 cold objects / 113,112,747 bytes. Every source includes all 13
caller variants, compound canonical/prepared-identity agreement, exact upload
retry, source/requester/node/disk restart, current prefix denial and retirement.
The SQL shell independently verifies 31 Table / eight Document rows, saved
bundle/exact retry across exit and permanent retirement/collection. Cleanup joins
before moving between sources and before terminal success. This qualifies the
compound schedule at frozen `0bdaaf15`, not a later runtime refactor or every
transport/bounds/error profile.

Committed-HEAD **`just ci-clean --lane core` at `0bdaaf15` passes all 22 tasks**
in 1128.22 seconds, exit 0. Completion metadata and all expected zero-exit task
records are verified under
`.cache/ci/clean/0bdaaf158d20-transit-ci-8npolt5b`; the command log is
`/tmp/transit-sql-boolean-compound-clean-core.log`. Remaining clean lanes and
hosted checks retain their separate gates.

### Shared Boolean execution for file queries

The continuation from `0bdaaf15` extracts the bounded postfix machine shared by
native and file predicates. Logical file atoms retain their own type admission;
SQL keeps the six-scalar literal profile. The compiler borrows its owned AST
only during lowering, then owns the program, literal bytes and descriptor.
File fingerprints bind instruction order/opcodes/typed literals within the
existing 8192-byte bound; existing single-atom identities and native definitions
are unchanged. Full source conversion and digest verification remain mandatory
after filtering and LIMIT.

Pinned `zig build test` in `packages/zig/transit-fuze` passes, including native
Boolean regressions and logical file truth tables, eager first-error order,
64-instruction/invalid-stack/type/column rejection, full-width uint128 comparison,
changed-program poisoning, late conversion/digest failures and exhaustive
allocation-failure cleanup. Log: `/tmp/transit-sql-boolean-file-unit-3.log`.
The first build fails on a declaration placed between Zig fields; moving the
unchanged declaration resolves it before tests execute. That log remains
`/tmp/transit-sql-boolean-file-unit-initial.log`.

`just test::file-query` passes **110 real CLI cases**, including independent
CSV/JSONL results, precedence/grouping, unknown under NOT, exact atom fingerprint,
source/derived-input aliases, aggregates, eager error branches, statement bounds,
checked gzip and disk/pipe/cancellation proofs. The retained memory proof reads
192 MiB under a 96 MiB address-space limit. Its initial new assertion compares a
lossless decimal-string counter with a Python integer; converting the asserted
counter to an integer corrects the test without changing runtime behavior.
The failed and passing logs are `/tmp/transit-sql-boolean-file-cli.log` and
`/tmp/transit-sql-boolean-file-cli-2.log`. Full `just check` and `just test::sql`
pass, exit 0, in `/tmp/transit-sql-boolean-file-check.log`. These working-tree
results do not substitute for committed-HEAD clean validation.

The [paired file report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-boolean-file-comparison.json.gz)
retains 162 successful samples: three alternating baseline/candidate pairs over
nine shapes and explicit/sampled/full discovery, 4096 rows each, one CPU, warm
input pages and unchanged budgets. The frozen baseline is `0bdaaf15`, SHA-256
`70f06335012ad4f94f044f25f305b904eb3a16c48a0281a5192cafa062f05452`;
the candidate hash is
`e499d60b442070907cdfdfb47d985fb41cd03a229027bb31f8b5e95c16055a5d`.
Reports retain source/driver/lock hashes, raw wall/CPU/allocation/RSS records,
fixture identities and independent result checks. All 27 pipeline median ratios
are within 1.15 (0.7607–1.0764, median 0.9746). Compiler ratios range
0.7649–1.4507, median 0.9993; **wide/sampled (1.4507) and gzip/sampled (1.1561)
exceed 1.15 and remain unresolved**. Allocation counts/bytes match for those
cases; one wide sample shows wall preemption, but neither cause nor a general
speedup is established. These per-source single-compilation phases and three
pairs do not resolve the earlier native SELECT compiler regressions.

The [compound-work report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-boolean-file-compound-cost.json.gz)
adds another 162 successful samples, comparing the same selected rows with a
six-instruction candidate and single-atom baseline. Across configurations,
median compile and pipeline ratios are 1.1533 and 1.0644 respectively;
pipeline ratios range 0.8524–1.2293. Extra operators are different work, so this
is a cost measurement, not an unchanged-workload regression pass. Both reports
are reproducible through `tests/fuze_benchmarks/compare.py`; the ordinary matrix
also accepts `--query compound`. Independent DuckDB compound measurements,
cold-input/remaining query matrices and installed native latency remain unrun.

### Predicate compiler cost reduction

Runtime commit `4b1dc42e` avoids initializing compound storage for absent or
single-atom predicates, keeps the compound parser outside the common stack
frame, and constructs derived-plan storage only for derived inputs. Projection
validation occurs on the completed plan; derived output schemas still validate
before name resolution. No predicate bound, public rejection, canonical bytes or
native definition changes. New rejection fixtures exercise owned string literals
when duplicate projections/output names reject after lowering.

Pinned Fuze tests, full `just check`, `just test::sql` and all **110 real file CLI
cases pass** for that runtime. SQL evidence includes 151 independent SELECT ASTs,
122 real plans/codec/Arrow cases and 56 result cases across three source bases
and eight page widths. Logs: `/tmp/transit-sql-boolean-compiler-unit-3.log` and
`/tmp/transit-sql-boolean-compiler-check.log`. The initial single-atom shortcut
fails one completion test by consuming the cursor before offering a parenthesis;
keeping cursors on the existing completion path fixes it. The failed log remains
`/tmp/transit-sql-boolean-compiler-initial-unit.log`.

The [native compiler archive](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-boolean-compiler-paths.json.gz)
retains six exploratory comparisons and four final nine-pair comparisons, including
slower AST initialization/return experiments that were reverted. Final source
hashes match `4b1dc42e`; original dirty-source metadata is unchanged. The final
probe SHA-256 is
`c687fb98866cfa4998e72abd05c97f5bd5811427a44360a5da30c05cfa85fcb2`.
On CPU 1, SELECT medians fall **20.8–30.3% against `2330d6ed`**, but remain
**28.0–49.9% above the frozen main control**. The control is `e82c8430`, with no
Fuze/probe/lockfile differences through `a4ba1124`. CPU-0 reports retain larger
variation and 9.3–129.7% overhead against main; they are not discarded or replaced.
The intervening utilization sample overlapped our file benchmark on CPU 0, so it
does not establish the cause of previous noise or exclusive CPU availability.
No native compiler or end-to-end latency gate is declared passed.

The [final file comparison](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-boolean-file-compiler-paths.json.gz)
retains **486 correct-result samples**: nine alternating pairs, nine shapes,
three discovery modes, 4096 rows, CPU 0 and warm input, with unchanged budgets.
All 27 compiler median ratios are below one (0.6652–0.9812, median 0.8630);
the earlier wide/sampled and gzip/sampled outliers are now 0.9450 and 0.9096.
Pipeline median ratios range 0.8678–1.2400 (median 1.0057), with **narrow/full
exceeding the unchanged 1.15 wall-time limit**. Its recorded phase CPU median
ratio is 0.9868, while wall medians are 51.96/64.43 ms; this discrepancy does not
turn the wall-time result into a pass or establish the contention cause.
The report's `status: passed` denotes result correctness, not every timing gate.
Compound-to-compound costs, cold inputs and remaining matrices stay open.

Committed-HEAD clean core at the preceding file checkpoint `2330d6ed` completes
all **22 tasks in 1168.10 seconds**, exit 0. Verified completion metadata and task
records are retained in the native archive and under
`.cache/ci/clean/2330d6ede62c-transit-ci-8__7bafx`; log
`/tmp/transit-sql-boolean-file-clean-core.log`. This predates the compiler change.
Current-source clean lanes and installed requalification remain separate gates.

### Compiled-plan return and equivalent compound measurements

Commit `06700b69` removes a private value-returning compiler wrapper. Each public
entry point lowers into its own result storage and retains the same allocation,
cleanup and validation path. The pinned ReleaseSafe assembly loses one 3,400-byte
plan copy; the public `plan` stack frame shrinks from 22,664 to 19,272 bytes.
One full-plan return copy remains. The [native return archive](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-boolean-compiler-return.json.gz)
retains source patches, assembly, binary/source hashes and three nine-pair CPU-1
comparisons. An earlier active-payload reconstruction experiment gives mixed
results (−1.7% to +6.7%) and is reverted. The accepted change gives 0.5–11.9%
lower SELECT medians against `4b1dc42e`, with overlapping ranges; it does not
establish a general speedup. Against the unchanged main control, SELECT medians
remain **22.5–41.6% higher**, so the native compiler gate stays open.

Pinned Fuze unit tests, full `just check` and `just test::sql` pass for the final
runtime. The independent SQL proof retains 151 SELECT ASTs, 122 canonical
plan/Arrow cases and 56 result cases across three source bases/eight page widths.
Log: `/tmp/transit-sql-compiler-direct-check.log`. The file comparison runner
adds explicit baseline-query and CPU controls: identical query programs are
labeled separately from filter/compound comparisons with equal results but
different operator work. Its seven negative/oracle tests pass; different query
pairs with different results reject before execution.

The [equivalent compound report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-boolean-file-compound-equivalent.json.gz)
passes **486 result-checked samples**: nine alternating pairs across all nine
shapes and three discovery modes, 4096 rows, CPU 1 and warm input. Both binaries
execute the same six-instruction program. The frozen baseline is `2330d6ed`;
candidate source hashes match `06700b69`. All **27 compiler ratios** satisfy
1.15 (0.7388–1.1221, median 0.9956), as do all **27 pipeline ratios**
(0.9955–1.0215, median 1.0118). This qualifies that equivalent compound matrix;
it does not replace the earlier CPU-0 single-atom pipeline outlier or qualify
cold inputs, independent DuckDB comparisons, native transport latency or clean
integration lanes. The shared host is not isolated. Log:
`/tmp/transit-sql-compiler-direct-qualification.log`.

Committed-HEAD **clean core at `dafca8c9` passes all 22 tasks in 1161.50 seconds**,
exit 0. Expected task order, zero exits and completed metadata are verified in
`.cache/ci/clean/dafca8c97bdb-transit-ci-ainxmlaz` and retained in the native
return archive. Log: `/tmp/transit-sql-boolean-compiler-clean-core.log`. This
qualifies the preceding compiler checkpoint, not the later return-wrapper
change or the other required lanes. Final documentation validation for this
continuation passes 4,908 local links across 503 files.

Further read-only inspection of the retained Station experience failure at
`0b8f3750` identifies six `/v1/query` deadline events with **1.90–1.95 seconds
spent acquiring the authority lock** and no serialized work recorded. The two
clusters accompany command work reaching the two-second request limit, provider
`ReadFailed` events and capacity refusals. The owning `Native.Server.acquire`
and observability reference define `wait_ns` as lock acquisition, distinct from
provider/engine work. These sampled logs narrow the next investigation to lock
holders and provider progress; they do not prove why the holder stalled or why
the complete Arrow reply missed its deadline. No rerun or changed limit is
claimed. Logs/stores remain at
`/var/tmp/transit-ci-zpxsqzvc/src/.cache/launchers/local/station-c5bbc0`.

### Owned parser projections and independent compound matrix

Commit `862ab427` fills selections directly in the owned AST and projections
through caller-owned arrays. It removes intermediate array returns without
changing the AST layout, accepted syntax, ownership, bounds or canonical plans.
Pinned Fuze units, full `just check`, `just test::sql` and all **110 real file CLI
cases pass**, exit 0. The SQL proof retains 151 SELECT ASTs, 122 canonical
plan/Arrow cases and 56 result cases across three sources/eight page widths.
Log: `/tmp/transit-sql-parser-owned-check.log`.

The [parser storage archive](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-boolean-parser-storage.json.gz)
retains three nine-pair CPU-1 comparisons, both source variants and assembly.
The projection-only intermediate has mixed SELECT deltas (−2.4% to +8.5%); it is
not accepted alone. Filling the AST selection in place gives 1.3–3.4% lower
SELECT medians against `06700b69`, with overlapping ranges. The main comparison
still shows **17.4–38.9% overhead**. The 19,272-byte compiler stack frame and
large AST initialization remain; no native compiler timing pass is claimed.
Final source hashes match `862ab427`, with original dirty metadata preserved.

The independent compound report (archived)
passes **324 samples**: nine shapes × explicit/sampled/full discovery × cold/warm
input × Transit/DuckDB × three repetitions, 4096 rows per fixture. Every expected
sample identity is present exactly once, result counts/checksums pass, and
`mincore` confirms zero original-input residency for cold samples and full
residency for warm samples. The pinned tools are Zig
`0.17.0-dev.2267+48abf1a34`, DuckDB `1.5.2`/`8a5851971f` and PyArrow `23.0.0`.
Both engines use one CPU, the existing 4 GiB process address-space ceiling and
300-second timeout; DuckDB retains one thread and its 64 MB memory limit.

The report retains all six phase timings, CPU/RSS/allocation evidence, exact
fixtures and source/tool/binary provenance. It compares a compound id filter
over shared fixture values, not complete SQL value/error/five-state equivalence.
Discovery, conversion, vectorization and Arrow/allocation scopes differ as
documented by the [benchmark owner](../../../tests/performance/query/README.md). This is descriptive
comparative evidence, not an unchanged-workload/frozen-budget regression pass.
Cold input means original page-cache eviction, not a cold machine or device;
private captures are new and warm. Partial/raw modes, other queries and native
transport/large-input compound profiles remain unmeasured. Reproduce with
`nix develop .#benchmarks --command just test::file-benchmark --query compound
--modes explicit sampled full --caches cold_input warm_input --repetitions 3
--output REPORT`. Log: `/tmp/transit-sql-parser-compound-matrix.log`.

Earlier committed-source lanes also complete, with metadata/task records in
the parser storage archive: **clean core at `05a386ab` passes 22/22 in 1107.60
seconds**, and **clean bindings at `30982a1e` passes 17/17 in 10450.29 seconds**.
Both exit 0; completed metadata and every expected zero-exit task are verified.
Their logs are `/tmp/transit-sql-compiler-direct-clean-core.log` and
`/tmp/transit-sql-boolean-sdk-clean-bindings.log`. Core predates the parser change;
bindings predates the later native definition/SDK cutover. Neither qualifies
those later changes or substitutes for all required lanes at one revision.

## File-query output aliases — 2026-10-01

The separate `feat/sql-file-output-aliases` worktree starts at main `a4ba1124`.
Runtime commits `620f2c16` and `e5d08951` add owned SQL output names to file
plans and isolate renamed-output descriptor validation. Native saved plans,
SDK layouts, source bindings and existing unnamed file fingerprints are unchanged.
This source does not include the separate Boolean continuation in PR #52.

Pinned Fuze units, full `just check`, `just test::sql`, `just test::file-query`
and `just test::logical-arrow` pass on final runtime `e5d08951`, exit 0.
The SQL proof checks 134 SELECT ASTs, 105 canonical plan/codec/Arrow cases and
44 independent results across three source bases/eight page widths. All **108
real file CLI cases** and **103 PyArrow 23.0.0 cases** pass. The CLI proof retains
192 MiB input under a 96 MiB address-space limit. Logs:
`/tmp/transit-sql-file-alias-final-check.log` and
`/tmp/transit-sql-file-alias-scoped.log`. Initial-runtime full/focused passes are
separately retained in `/tmp/transit-sql-file-alias-check.log` and
`/tmp/transit-sql-file-alias-integration.log`.

Fixtures cover row/aggregate aliases, repeated recursive input columns, exact
Arrow names/descriptors and missing/null/value states, quoted names, derived-input
scope and hidden original names. Native/file comparisons share expected scope
and projection semantics. Independent Python reconstructs unnamed and named
fingerprints. Ownership checks overwrite SQL text and mutate borrowed names
during execution; mutation fails before another row and cannot complete.
Malformed names, collisions, mismatched name-vector widths and repeated recursive
outputs exceeding the descriptor budget reject. Allocation-failure injection
retains cleanup across owned alias/literal/schema/result allocation. Late source
conversion failure after an aliased LIMIT still omits successful JSON/Arrow
completion. Existing cell and Arrow fixture families retain their own wider
value/state coverage; the alias cases alone do not prove every logical type.

The [file-alias measurement archive](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-file-output-aliases.json.gz)
contains four paired reports, all raw samples/configurations, production source
hashes verified against the two runtime commits, frozen binary/tool/lock hashes,
source patches, assembly and the exact measurement drivers. All **1080 measured
results pass**. Both engines in these pairs are frozen Transit binaries; this is
not a DuckDB comparison. Workloads use 4096 rows, nine alternating pairs on CPU 1,
warm input, the existing 4 GiB address-space ceiling and 300-second timeout.
Other host work is not isolated. Compilation is one cold invocation per process;
its microsecond timings retain all samples and do not establish steady-state
compiler throughput.

- Initial main comparison: 486 samples across nine shapes and explicit/sampled/full
  discovery. All 27 pipeline ratios meet 1.15 (0.9957–1.0700), but **12/27 compiler
  cases exceed 1.15** (complete range 0.9758–1.3832).
- Workspace isolation: 54 narrow-shape samples against the initial implementation.
  The generated validator frame falls from **7848 to 384 bytes**; the main control
  uses 232 bytes. All validation remains. Compiler ratios are mixed (0.8724–1.1252);
  this structural stack improvement is not claimed as a compiler speedup.
- Final main comparison: 486 samples. All 27 pipeline ratios meet 1.15
  (0.9466–1.0306), but **16/27 compiler cases exceed 1.15** (range 1.0541–1.4094).
  The compiler gate remains open; no failed sample or budget is removed.
- New named-plan cost: 54 narrow-shape samples compare default `id` with explicit
  `AS id` on the same final binary. Values/results agree while the plan work
  differs. Compiler ratios are 1.0368–1.0746; pipeline ratios 0.9719–1.0086.
  This descriptive feature-cost measurement is not an unchanged-workload gate.

The ignored comparison driver is reused from PR #52 with this worktree's file
harness, production source and frozen binaries; its exact source is in the archive.
Build controls/candidates with `zig build file-benchmark -Doptimize=ReleaseSafe`.
The initial invocation of nonexistent `transit-fuze-benchmark` exited 1 before
any measurement; the corrected build passed. Remaining cold-input/query/mode and
larger-input timing matrices, current committed-head clean lanes and installed
qualification are not implied by these focused passes. Adjacent Station/growing
fixture qualification stays with #53/#60; unmerged proof-allowance changes are not
applied here.

### File-alias lowering follow-up

Commits `818758a0` and `2cbd1a00` borrow output-name metadata from the owned
syntax tree during lowering and resolve aggregate inputs directly through the
projection. The compiled file plan still owns its names. An ownership regression
compiles and destroys another named query before inspecting the first plan.
Generated `SqlLowering.project` code removes a 432-byte projection copy and
reduces its stack frame from 792 to 184 bytes; the temporary 128-entry name
array used for aggregate resolution is also removed.

The [lowering measurement archive](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-file-alias-lowering.json.gz)
retains six reports and all **1836 correct results**, exact drivers, binary
hashes, source patches and assembly. Production hashes are checked against
`818758a0` or `2cbd1a00`; the earlier intermediate borrowing experiment retains
its exact patch against `c3e39c3a`. Reports distinguish successful result checks
from the existing 1.15 timing limit. The workload, nine alternating pairs, CPU 1,
4096 rows, 4 GiB address-space ceiling and 300-second timeout are unchanged.

- Initial borrowing experiment: 54 narrow-shape samples against the previous
  implementation; compiler ratios 0.8581–0.9141 and pipeline 1.0088–1.0130.
- Final borrowing against main: 486 samples; **6/27 compiler cases exceed 1.15**
  (range 0.9542–1.1751). All pipeline cases meet it (0.9805–1.0318).
- Direct projection resolution against the borrowing revision: 162 unchanged
  filter samples across narrow/sparse/gzip shapes. Compiler ratios are mixed,
  0.8829–1.0903; pipeline ratios 0.9843–1.0145.
- Final warm-input filter against main: 486 samples; all 27 compiler ratios
  (0.9266–1.1452) and 27 pipeline ratios (0.9495–1.0176) meet 1.15.
- Final cold-input filter against main: 486 samples; all pipeline ratios meet
  1.15 (0.9836–1.0107). **Three compiler cases exceed it**: sparse/explicit
  1.1542, decimal/sampled 1.2279 and gzip/full 1.1549. Cold-input conditioning
  is the harness's file-cache request, not proof of cold physical storage.
- Derived aliased SUM against the borrowing revision: 162 samples across
  narrow/sparse/gzip; compiler ratios 0.8680–1.0273 and pipeline 0.9895–1.0110.
  Both binaries execute the same renamed inner projection and outer aggregate.

The earlier failed timing cases remain in their original archive. The completed
warm filter matrix does not establish the remaining cold/query/size matrices or
an overall performance pass. Microsecond compilation timings remain one call per
process on a shared host, rather than steady-state throughput measurements.

At `818758a0`, full `just check`, independent SQL, 108 file CLI cases and 103
PyArrow cases pass, exit 0; log `/tmp/transit-sql-file-alias-borrowed-check.log`.
At `2cbd1a00`, Fuze units pass, but full `just check` fails in console history:
after Ctrl-C clears a history search, `console_history.py:174` receives no new
prompt within the existing deadline. The cause is not established. The original
chained SQL/file/Arrow tasks were unrun; log
`/tmp/transit-sql-file-alias-direct-check.log`. This failure is not a passed
qualification or attributed to the lowering changes.

A separate focused run at the same `2cbd1a00` source passes `just test::sql`,
all 108 real file CLI cases and all 103 PyArrow cases, exit 0. It retains the
134 AST / 105 plan / 44 independent result counts and the 192 MiB input under
96 MiB address-space check. Log:
`/var/tmp/transit-sql-file-alias-submit-focused.log`. These focused passes do
not resolve or replace the failed full check.

The prior committed-HEAD clean core at `c3e39c3a` completes **22/22 tasks in
1185.49 seconds**, exit 0. Its metadata and exact task inventory are verified
and retained in the lowering archive. Log:
`/tmp/transit-sql-file-alias-clean-core.log`. This precedes the two lowering
optimizations and does not qualify their final source. Current clean lanes,
the console failure and remaining performance limits stay open.

## COUNT(column) shared transition — 2026-10-01

The `feat/sql-count-column` continuation starts from `a3e15a9f`. Its shared
pure cell transition counts each top-level value, ignores missing/null, rejects
type errors/conflicts and checks the full u64 range. Focused Fuze package tests
pass under the pinned bindings shell (`cd packages/zig/transit-fuze && zig build
test`), exit 0; log `/var/tmp/transit-sql-count-value-units.log`. Fixtures cover
all six native scalar types, false/empty/negative-zero values, overflow and a
logical empty list as one top-level value.

At prerequisite commit `d35d04e4`, this helper was not exposed through typed
plans, SQL, resumable execution or caller APIs. The coordinated continuation
below supersedes that implementation boundary without enlarging this unit proof.

## COUNT(column) coordinated surface — 2026-10-01

The continuation on `d35d04e4` adds aggregate `count_values` (tag 3), shared
native/file SQL lowering, resumable progress and neutral manifest value counts,
all ten typed SDKs, generated contracts and independent signing fixtures.
Progress grows from 167 to 175 bytes; the largest KV checkpoint is 254 bytes
within the unchanged 256-byte value bound. Both native and FZP1 definition
identifiers change. Former definitions/layouts reject rather than defaulting,
resetting progress or invoking a fallback decoder.

The working-tree full `just check` passes under the pinned bindings shell,
followed by **162 real file CLI cases**, **106 PyArrow cases** and **64 shared
native/port codec cases**, exit 0. Log:
`/var/tmp/transit-count-column-check-manifest-fixed.log`. The file proof retains
192 MiB input under 96 MiB address space and checks late conversion failures
after LIMIT 0 and LIMIT 1. Recursive file counts count a top-level list as one
value. Full checks include generated drift, units, 422 CLI diagnostic cases,
the four terminal signal schedules, history and frontend checks/builds.

`just test::sql` and the independent Arrow proof pass, exit 0, in
`/var/tmp/transit-count-column-generated-sql-fixed.log`: **157 SELECT ASTs,
125 canonical-plan/codec/Arrow cases, 57 independently evaluated results across
three source kinds and eight page widths**, and 21 excluded/error cases.
Fuze units separately exercise six scalar types, all three basis kinds, widths
1–8, seven LIMIT choices, encode/decode after every step, full u64 counters,
null/missing LIMIT consumption, errors/conflicts and forged checkpoint rejection;
log `/var/tmp/transit-count-column-fuze-expanded.log`.

All ten installed query SDK codec consumers pass against independent count
bundles for KV, Table and Document sources, alongside existing byte/Arrow
fixtures. All SDK packages build, and Node checks pass after formatting a
pre-existing logical-types example. Log:
`/var/tmp/transit-count-column-installed-codecs-fixed.log`, exit 0. This is codec
and packaging evidence, not service authorization or recovery qualification.

Failed development attempts remain distinct: an old fixed-offset malformed
progress test failed after the layout change; generated Board contracts rejected
stale reactive signing fixtures; full checks caught the stale progress limit,
remaining signing fixtures and missing required `value_count` fields in frontend
test manifests. The first SDK command stopped at Node documentation formatting,
before running installed consumers. Their logs are respectively
`/var/tmp/transit-count-column-fuze.log`,
`/var/tmp/transit-count-column-generated-sql.log`,
`/var/tmp/transit-count-column-check.log`,
`/var/tmp/transit-count-column-check-fixed.log`,
`/var/tmp/transit-count-column-check-signing-fixed.log` and
`/var/tmp/transit-count-column-sdk-codecs.log`. Subsequent focused successes do
not turn those incomplete commands into passes.

A later review corrected Flight's independently reconstructed output schema
to use the shared plan, including value-count uint64 conversion and row/aggregate
aliases. The refreshed full `just check` and `just test::sql` pass, exit 0, in
`/var/tmp/transit-count-column-flight-layout-check.log`, including 57 parsed
documentation examples and the same independent result counts above.

`just test::flight` completes successfully, exit 0; log
`/var/tmp/transit-count-column-flight.log`. PyArrow verifies the ordinary native
Table result and exact retry (72.96 seconds for that phase). ADBC Python then
verifies named COUNT(value) = 32 across 41 nullable rows, derived LIMIT 3 count =
2, empty count zero, repeated renamed null outputs and unchanged COUNT(*)/SUM.
The independent C ADBC consumer checks all 41 int64/null rows and the native
Table schema. These added count cases establish normal gateway execution, not
COUNT-specific recovery after a fault.

The installed KV command at `029b21a0` also completes, exit 0, in **233.47 s**;
log `/var/tmp/transit-count-column-installed-kv.log`. All 13 native/port/SDK caller
variants agree on named value-count inspection and renamed limited input. The
existing row schedule preserves exact saved upload retry, worker/node/store
replacement, current denial, retirement and released pins: 41 rows, six segments,
13,584 bytes, eight resident authority pages, 8 MiB hot store, 41 cold objects and
8,005,412 cold bytes. Its runtime query is a row projection, so this pass does
not establish COUNT accumulator recovery.

`just test::unified-counts` extends that same rig with a receipt held after a
nonzero unfinished count checkpoint, exact original upload recovery, and a
comparison of accepted progress before and after all workers, node and disk
store restart. Separate partial-count cases deny source access and cancel work;
completed results test current read denial. Every installed SDK exposes its
selected/value counters to the independent Arrow/result oracle. Empty LIMIT and
Document missing-value cases keep selected rows distinct from contributing
values. The **KV schedule passes with all 13 callers in 390.55 s**, exit 0, in
`/var/tmp/transit-count-column-kv-partial-recovery.log`. Its held committed
accumulator is 2/10; the identical checkpoint survives replacement and completes
at 10. Current denial, cancellation, unchanged closed checkpoints, zero LIMIT,
and source retirement pass. The full rig retains eight resident authority pages,
8 MiB hot store, 185 cold objects and 20,536,884 cold bytes. This proof extends
`029b21a0` with the accompanying test changes; runtime code is unchanged.

The **Table schedule passes with all 13 callers in 228.12 s**, with its held
accumulator at 8/10. It checks the same recovery, denial, cancellation, empty
LIMIT and retirement cases, retaining eight resident authority pages, 8 MiB hot
store, 112 cold objects and 11,582,298 cold bytes. The sequential Document
schedule fails during provisioning, before query inspection or COUNT assertions,
and the combined command exits 1. MinIO returns HTTP 507 `XMinioStorageFull`;
Ursula then reports `ColdBackpressure` when a write would exceed the unchanged
8 MiB hot limit. The log is
`/var/tmp/transit-count-column-table-document-partial-recovery.log`;
bounded failure evidence (archived)
preserves the completed Table phase and unrun Document checks. Fixture cleanup
joins its children and removes the private state; the log retains provider tails.

Removing regenerable build caches from three inactive owned checkouts increases
available disk space from about 18 to 27 GiB while preserving source, recorded
evidence and frozen comparison binaries. The unchanged Document-only rerun at
`40ad89aa` **passes with all 13 callers in 1443.13 s**, exit 0; log
`/var/tmp/transit-count-column-document-partial-recovery-retry.log`.
Its held 8/10 accumulator survives replacement and completes at 10. The separate
missing-column query selects ten rows and counts zero. The same current-denial,
cancellation, empty LIMIT, retirement and pin-release checks pass, with the
existing 64 resident authority pages, 8 MiB hot store, 1037 cold objects and
120,666,637 cold bytes. Source-qualified evidence (archived)
retains the completed scope and prior failure. No storage threshold, deadline,
resident bound or assertion changes.

Committed-head core at `029b21a0` **fails after 19 passing tasks**, with two later
tasks unrun, in 1106.60 seconds. `test::callers` expects `AccessDenied` for an
unauthorized effect but receives `AuthorityUnavailable`; the node records a
`page.stage ReadFailed` and HTTP 503 after about two seconds of request work.
That observation does not establish the cause of the provider failure.
[Exact metadata, task results and unrun inventory](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/count-values-clean-core-2026-10-01.json)
retain the failed outcome. Checkout: `/var/tmp/transit-ci-skzrxzcq/src`; log:
`/var/tmp/transit-count-column-clean-core.log`. An unchanged focused
`just test::callers` rerun in that same checkout passes, exit 0, log
`/var/tmp/transit-count-clean-callers-focused.log`. No deadlines, assertions or
runtime code change. This focused pass does not complete the failed lane or
explain its failure. Refreshed full `just check` for the new proof/benchmark
changes also passes, exit 0, in `/var/tmp/transit-count-proof-check.log`.

Fresh core at `40ad89aa` **passes all 22 tasks in 1155.90 s**, exit 0. Completed
metadata, exact task order and all zero exits are verified at
`.cache/ci/clean/40ad89aa1b7c-transit-ci-jty9suii`; the
[file-control archive](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-count-values-file-controls.json.gz)
retains the metadata/results. Log:
`/var/tmp/transit-count-column-recovery-clean-core.log`. This later pass does
not establish the cause of the earlier failure. Production code is unchanged
at `5d897f0d`; its clean bindings lane remains in progress. Full `just check`
for the file-profile/evidence changes passes in
`/var/tmp/transit-count-file-profile-check.log`.

`just test::unified-counts -Dunified-shell=true` also selects COUNT for the
actual signed SQL shell's existing frozen-bundle/original-command recovery
schedule. It checks the renamed derived input, named uint64 result and manifest
counters, including Document missing values, through shell exit/restart and
permanent retirement/collection. The all-source native/port/shell command
**fails**, exit 1, in `/var/tmp/transit-count-column-shell-recovery.log`.
KV completes the shell assertions in **287.10 s**. Table completes ordinary
row recovery and native/port partial-count recovery, denial, cancellation and
zero LIMIT, then fails in shell completion polling with `KeyError: status`.
That expression discards the actual response body; worker tails include
`AuthorityTimeout`, but they do not establish the shell error or its cause.
Document is unrun. [Bounded failure evidence](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/count-values-shell-recovery-2026-10-01.json)
retains the completed scope and exact proof hashes. A diagnostic assertion now
preserves the status response without accepting errors, repeating failed reads
or increasing the existing 300-second deadline.

The diagnostic-only Table rerun **passes in 223.92 s**, exit 0; log
`/var/tmp/transit-count-column-shell-table-diagnostic.log`. It covers native/port
partial-count recovery and the actual shell's exact restart/retry, named uint64
result, manifest counters, current denial and retirement/collection. The existing
eight resident pages and 8 MiB hot store retain 166 cold objects / 18,368,277 bytes.
[Source-qualified Table evidence](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/count-values-shell-table-recovery-2026-10-01.json)
does not explain the earlier status failure. Document shell recovery separately
**passes at `cdb1bc49` in 1328.60 s**, exit 0, including provisioning in 1023.26 s.
The native/port/actual-shell schedule preserves partial 8/10 through replacement,
checks denial/cancellation and missing values (ten selected/count zero), and
completes original-bundle/request recovery, named output and retirement/collection.
Its existing 64 resident pages and 8 MiB hot store retain 1094 cold objects /
124,201,701 bytes. [Document shell evidence](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/count-values-shell-document-recovery-2026-10-01.json)
and `/var/tmp/transit-count-column-shell-document-recovery.log` retain this
separate pass; installed SDK consumers were not enabled in that run.

The default console's separate snapshot path also **passes** explicit COUNT
cases in the real local-server proof: empty zero, one value among two nullable
rows, unchanged row count two, null-only zero, renamed derived input and LIMIT
zero. Each result has a named uint64 column and independent completed snapshot.
The full server lifecycle completes in **50.56 s**, exit 0; log
`/var/tmp/transit-count-column-interactive-server-runtime-env.log`. The command
uses the pinned bindings shell with only `TRANSIT_SQL_TOOLS` and
`TRANSIT_GSON_JAR` removed from the runtime environment. Its first attempt failed
before these assertions because automatic server configuration rejected the
tool-only setting `TRANSIT_SQL_TOOLS`; log
`/var/tmp/transit-count-column-interactive-server.log`, retained fixture
`/var/tmp/transit-server-proof-c70z6cd8`. No product setting or deadline changes.

Clean experience at committed `2130f367` **fails after five passing tasks in
208.01 s**. `transit-board::query-test` receives HTTP 503 `Unavailable` when
retrying the exact prepared upload after its original receipt; the final Station
task is unrun. The response does not establish a rejected or duplicated mutation,
and the retained process tails do not identify its upstream cause.
[Exact metadata and task inventory](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/count-values-clean-experience-2026-10-01.json)
are verified against the committed suite. Checkout:
`/var/tmp/transit-ci-en_y0mfh/src`; log:
`/var/tmp/transit-count-column-clean-experience.log`.
An unchanged focused `just transit-board::query-test` rerun in that checkout
passes, exit 0; log `/var/tmp/transit-count-clean-board-query-focused.log`.
The focused pass does not complete the failed lane or explain its HTTP 503.
Full `just check` passes for the diagnostic and failure-evidence changes, exit 0;
log `/var/tmp/transit-count-failure-diagnostics-check.log`.

The fresh clean experience lane at `cdb1bc49` **fails after six passing tasks
in 514.46 s**, including a passing Board query task. The final Station launcher
task fails its unchanged 60-second Arrow-reply deadline after courier readiness
replacement. Its later lifecycle checks are unrun. Worker logs record HTTP 503
`HttpCapacity` and `AuthorityUnavailable`; the cause is not established.
[Completed task inventory and bounded observations](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/count-values-experience-station-2026-10-01.json)
retain this failure separately from the earlier Board failure. Checkout:
`/var/tmp/transit-ci-mc2kg8kf/src`; fixture:
`.cache/launchers/local/station-886ef1`; log:
`/var/tmp/transit-count-diagnostics-clean-experience-retry.log`.

Clean launchers at `cdb1bc49` **passes both tasks in 322.54 s**.
[Completed metadata and task results](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/count-values-clean-launchers-2026-10-01.json)
match the committed suite. The proof includes local persistence, exact retries,
same-PID replacement, fencing, missing-store refusal and foreground shutdown.
Log: `/var/tmp/transit-count-diagnostics-clean-launchers.log`; retained results:
`.cache/ci/clean/cdb1bc49777e-transit-ci-x77143dn`. The successful runner removes
its temporary checkout. This lane does not complete experience or bindings.
Full `just check` passes for the interactive-console proof and qualification
evidence changes, exit 0; log `/var/tmp/transit-count-console-qualification-check.log`.

Remaining CLI qualification, compiler timing failures and clean lanes stay in the
[SQL and dataflows](../../roadmap/14-sql-and-dataflows.md).

### Native COUNT costs

The [native count archive](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-count-values-native.json.gz)
retains nine alternating candidate/control pairs for the unchanged thirteen-case
pure benchmark. Frozen runtime `029b21a0` is compared with its parent
`a3e15a9f`; the original Zig benchmark source is identical at both revisions.
The binaries, Python driver, new-profile Zig driver, lockfile, source-diff hashes,
commands and all raw samples are recorded. Both probes use pinned Zig
0.17.0-dev.2267+48abf1a34, ReleaseSafe and CPU 1, on a shared host with external
disk proofs active. No isolated-host or end-to-end latency claim follows.

All thirteen median ratios meet the unchanged 1.15 comparison budget in this
run. SELECT compilation ratios are **1.0106 / 1.0193 / 1.0065 / 1.0086**;
COUNT(*) and SUM execution ratios are **0.9989 / 1.0039**. Mutation/declaration
controls range from **0.9706 to 1.0342**. This is a bounded regression observation,
not evidence of a general speedup or completion of the file/acquisition matrices.

The separate new-capability profile records nine samples for each of 24 compiler
and 24 execution cases: six native scalar types, all-value/mixed pages and both
COUNT forms. Compilation medians span **452.95–525.03 ns**; 8192-row execution
with encode/decode after every eight-row page spans **0.893–0.928 ms**. Every
iteration checks selected/contributing progress, and the final Arrow result is
decoded outside the timing interval. Mixed pages contain half values and half
null/missing, returning 4096 for COUNT(column) and 8192 for COUNT(*). That result
difference precludes an equivalent-result speedup claim. The baseline execution
probe does not serialize progress, so its absolute timings cannot isolate the
new counter's serialization cost. Logs: `/var/tmp/transit-count-performance.log`;
both commands exit 0. File costs, native acquisition/publication, recovery and
remaining clean lanes retain their separate gates.

### File COUNT costs and rejected compiler experiments

The [file-control archive](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-count-values-file-controls.json.gz)
retains **3888 correct results** across projection, filter, COUNT(*) and SUM;
nine file shapes; explicit/sampled/full discovery; both input-cache conditions;
and nine alternating pairs. Both frozen probes use the same benchmark source,
with runtime `029b21a0` compared against parent `a3e15a9f`. All **216 pipeline
ratios pass** the existing 1.15 limit (0.9832–1.0849). Three of 216 compiler ratios
fail: cold projection narrow/explicit **1.2579**, cold projection wide/explicit
**1.2833**, and warm SUM sparse/sampled **1.2231**. Other compiler ratios pass.
These failures keep overall performance qualification open. Exact drivers,
source/binary hashes, raw samples, input-residency checks and gates are retained.

The separate COUNT(column) capability archive (archived)
passes **1296 Transit/DuckDB results**: nine shapes, four typed discovery modes,
both input-cache conditions and nine samples per engine. Each source has 4096
rows; sparse values contribute 2184 and the other selected columns contribute
4096, including top-level lists. Native compilation medians span **5.56–24.98
microseconds**; full scan/conversion/count medians span **33.97–407.53 ms**.
DuckDB's corresponding binding and scan/Arrow phases have different boundaries;
matching scalar results do not establish equal conversion work, type inference
or a general speedup. Both matrices run on CPU 1 on a shared host, with unchanged
resource and timeout limits. Log `/var/tmp/transit-count-file-performance.log`,
combined exit 0 for correctness; the three timing failures remain failures.

An isolated parser experiment reuses #52's owned selection/projection storage,
adapted for COUNT(column). Independent SQL, Fuze units and all 162 file CLI cases
pass. The projection function shrinks from 744 to 532 machine-code bytes, but
native SELECT median ratios are only 0.9903–0.9984 and targeted cold wide/explicit
compilation regresses to **1.3533**. Same-binary file controls span 0.8703–1.0613,
with that cold wide/explicit case at 0.9724. The experiment is **rejected** and
its runtime patch restored; code size alone is not a timing improvement.
The experiment archive (archived)
retains 1098 native case measurements, 486 file process results, the exact patch,
drivers, assembly and control provenance. These diagnostics use CPU 2 while the
original matrices use CPU 1; shared-host variation and the original failures
remain explicit. No published production implementation changes.

A separate experiment moves the unchanged file compiler into a private function
that cannot be inlined. Fuze units and all **540 paired process results** pass,
but ten of thirty compiler gates fail: maxima **3.7779** against pre-COUNT and
**3.8324** against unmodified COUNT. All thirty pipeline gates pass. The smaller
caller body does not justify the compiler costs; this patch is **rejected and
restored**. The [boundary experiment archive](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-rejected-count-compile-boundary.json.gz)
retains the exact patch, source/binary identities, driver bytes, assembly and
six completed comparisons. They use CPU 1, nine alternating pairs, verified
input-cache conditioning and unchanged limits on the shared host. Changing a
call boundary changes where work is incurred; these timings do not prove why
the explicit-schema cases regress.

The subsequent `db5a29bc` implementation replaces the file compiler's schema
encode/decode copy with `Type.clone`. It retains descriptor validation and uses
the canonical writer to check the independent encoded-byte budget, then owns all
names and recursive children directly. Source identity/metadata checks remain.
Canonical bytes, fingerprints, native/FZP1 definitions and ABI layouts do not
change. Fuze tests check use after releasing the original, every allocation
failure, recursive containers, independent scalar fixtures and exact node/name
budget boundaries. An added test initially used an inferred tuple where the
pinned compiler requires an array; the corrected full unit suite passes in
`/var/tmp/transit-count-descriptor-copy-bounds-array.log`. All **162 file CLI
cases** also pass, including the 192 MiB/96 MiB memory proof, in
`/var/tmp/transit-count-descriptor-copy-file-query.log`.

The [owned-descriptor archive](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-count-values-descriptor-copy.json.gz)
retains **540 correct paired results** against pre-COUNT and unmodified COUNT,
with all **30 compiler and 30 pipeline gates passing**. Compiler ratios span
**0.7880–1.0321** for the targeted narrow/wide projections and sparse SUM cases.
The three originally failing combinations pass these targeted runs, but the
complete frozen-control matrix remains open. Nine alternating pairs use CPU 1,
verified input-cache conditions and unchanged budgets on the shared host.
The final committed prototype rebuild is byte-identical to the measured binary;
the archive distinguishes subsequent test-only boundary checks from runtime code.
Log `/var/tmp/transit-count-descriptor-copy-comparison.log`. The broader run is
`/var/tmp/transit-count-descriptor-copy-full-comparison.log`.
Full integrated `just check` passes, exit 0, in
`/var/tmp/transit-count-descriptor-copy-integrated-check.log`.

The completed [full owned-descriptor comparison](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-count-values-descriptor-copy-full.json.gz)
retains **3888 correct process results**: four unchanged queries, nine shapes,
three discovery modes, two input-cache conditions and nine alternating pairs.
All **216 pipeline gates pass**; **214 of 216 compiler gates pass**. Warm
projection with decimal/explicit discovery reaches **1.1960**, and cold SUM
with wide/explicit discovery reaches **1.2297**, above the unchanged 1.15 limit.
The final cold SUM report adds the second failure after the earlier seven-report
checkpoint. Correctness completion is not a full timing pass. Every sample
inventory and median was audited; binary hashes and all recorded Fuze source
hashes match the frozen `d14887f2` prototype, whose runtime is published in
`db5a29bc`. The untracked archived comparison driver explains the dirty flag.

Committed-HEAD `just ci-clean --lane growth --work-root /var/tmp` at `40718b3f`
**fails** after eight passing tasks. `test::growing-service` finishes the query
write, seal, recover and publish phases, then its deliver subprocess exceeds the
unchanged **180-second** deadline. The task takes **487.29 s** and the incomplete
lane takes **685.38 s**; **17 of 26 tasks are unrun**. The
[failure record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/count-values-growth-delivery-2026-10-01.json)
retains exact metadata, task order and the log digest. The node-log tail shows
successful deliver/open-view/turn receipts; a proxy disconnect during cleanup
does not establish a cause. The clean checkout remains at
`/var/tmp/transit-ci-9vlbv3xj/src`; the fixture's temporary storage was removed by
its cleanup. Log `/var/tmp/transit-count-descriptor-copy-clean-growth.log`.
No deadline, residency or operation limit changes were made.

A [discovery-copy experiment](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-rejected-discovery-descriptor-copy.json.gz)
extends `Type.clone` to explicit/raw discovery and neutral JSON descriptor
decoding. Full `just check`, allocation-failure/ownership checks, 162 real file
CLI cases and 91 independent native/port logical-codec cases pass. The initial
and final probe builds are byte-identical after adding ownership tests. All
**594 paired results** and **33 pipeline gates** pass, but cold wide/explicit
SUM compilation reaches **1.3147** against the published descriptor-copy build:
**32 of 33 compiler gates pass**. Passing that case against the older pre-COUNT
control does not erase this failure. This variant is **not adopted**; its patch
is restored from the integration worktree. The archive retains both patches,
driver bytes and all six reports with independently audited sample inventories
and medians. A separate variant retaining the JSON parser arena is evaluated
independently. Logs `/var/tmp/transit-count-discovery-copy-comparison.log`,
`/var/tmp/transit-count-discovery-copy-sum-comparison.log`,
`/var/tmp/transit-count-discovery-copy-ownership-checks.log` and
`/var/tmp/transit-count-discovery-copy-integrated-check.log`.

The [direct-parser-arena variant](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-rejected-discovery-parser-arena.json.gz)
keeps the parsed JSON descriptor arena after definition, descriptor and encoded-byte
checks, alongside direct copies in explicit/raw discovery. Fuze package units,
including ownership after overwriting the JSON input and every allocation failure,
pass. All **594 paired results** and **33 pipeline gates** pass, but three compiler
gates fail: wide/explicit warm projection **1.2101** against the current copy,
wide/explicit cold projection **1.2371** against pre-COUNT, and wide/explicit cold
SUM **1.6610** against the current copy. This variant is also **rejected and
restored**. It does not establish an improvement by removing an allocation alone.
The archive keeps the exact patch, all six reports, drivers and audited medians.
Logs `/var/tmp/transit-count-discovery-arena-check-build.log`,
`/var/tmp/transit-count-discovery-arena-units.log` and
`/var/tmp/transit-count-discovery-arena-comparison.log`.

The `53945c67` implementation reuses descriptor validation while lowering a
compiler-owned immutable schema. `Type.clone` and binding metadata checks remain;
the private plan-shape check validates projection, names, aggregates and predicates.
Public typed-plan admission still validates both schema and shape. Boundary tests
reject duplicate fields, invalid decimal descriptors and changed binding identity;
an already compiled plan retains its owned descriptor after the source binding is
changed. Fuze package tests and all **162 real file CLI cases** pass. The frozen
probe rebuilt after adding these tests is byte-identical. Full integrated
`just check` passes in `/var/tmp/transit-count-plan-validation-integrated-check.log`.

The [compiler-validation comparison](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-count-values-plan-validation.json.gz)
retains **594 correct paired results**, all **33 compiler gates** and all
**33 pipeline gates** passing against pre-COUNT and the current descriptor-copy
control. Compiler ratios span **0.5834–1.1146** and pipeline ratios
**0.9971–1.0270**. The two failing combinations in the earlier complete matrix
pass these targeted comparisons. Every sample inventory and median is audited;
all recorded Fuze source hashes match prototype `605e46ed` and implementation
`53945c67`. The exact patch and comparison driver are retained. Native/FZP1
definitions, canonical plan bytes, fingerprints and bounds do not change.

The [completed full matrix](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-count-values-plan-validation-full.json.gz)
retains **3888 correct results** and all **216 pipeline gates passing**.
**213 of 216 compiler gates pass**. Remaining failures are warm narrow/explicit
projection **1.1592**, cold nested/explicit COUNT(_) **1.3123**, and cold
pipe/explicit COUNT(_) **1.1763**. Each sample inventory and median is audited;
all recorded source hashes match committed prototype `605e46ed`. Targeted
success does not establish a complete timing pass. The shared-host run overlaps
other qualification and the retained Station fixture shutdown below; it does not
establish a causal explanation for the timing differences. Log
`/var/tmp/transit-count-plan-validation-full-comparison.log`.

Clean core at `8b9d1d5b` passes **22/22 tasks in 1123.21 s**. The
[record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/count-values-core-descriptor-copy-2026-10-01.json)
retains the completed metadata, exact task inventory, source revision and log
digest. It includes the owned descriptor copy but precedes `53945c67` and cannot
qualify the later compiler optimization by inheritance. Current-source clean
growth and installed bindings remain separate. Log
`/var/tmp/transit-count-completed-matrix-clean-core.log`.

The retained Station launcher installation was still running after its earlier
Arrow-reply failure. A signed read at **13:01:20 UTC** observes `last-query` at
authority position 169. This establishes later completion, not its arrival time
or satisfaction of the original 60-second deadline. The owning launcher's
`down` operation stops it at **13:02:15 UTC**, with its WAL and logs preserved
and no reset. The [original failure record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/count-values-experience-station-2026-10-01.json)
retains this follow-up separately; the experience lane remains failed.

Current-runtime clean growth at `3f5cfdd8` also **fails** after eight passing
tasks, including the new file compiler and logical-source checks. Query write,
seal, recover and publish finish, then deliver exceeds the unchanged 180-second
subprocess deadline. The failed task takes **501.54 s**, the lane **730.01 s**,
and **17 of 26 tasks remain unrun**. The [separate record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/count-values-growth-validation-2026-10-01.json)
retains exact metadata and task order. This repeats the earlier failure stage;
its cause remains unestablished. Checkout `/var/tmp/transit-ci-r6_tbid3/src` and
log `/var/tmp/transit-count-plan-validation-clean-growth.log` are retained.

The [frozen compiler diagnostics](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/benchmarks/results/2026-10-01-count-values-compiler-diagnostics.json.gz)
retain **108 correct process results** for the three failing full-matrix cases.
Each case first compares the current binary with itself, then with the frozen
pre-COUNT binary, using nine alternating pairs, CPU 1, explicit discovery and
the original input-cache conditions and 1.15 limit. Same-binary compiler ratios
are **0.9835/0.9875/0.9476** for warm narrow projection, cold nested COUNT(_) and
cold pipe COUNT(_), respectively. The corresponding pre-COUNT ratios are
**0.9628/1.0066/0.9666**; all six pipeline comparisons also pass. Sample identities,
medians, frozen binary hashes and prototype source hashes are independently
audited. No source or benchmark change separates these observations from the
earlier full matrix. The shared-host diagnostics do not reproduce its three
failures, establish their cause, erase them or provide a full timing pass. They
do not justify another runtime optimization without further evidence. Logs
`/var/tmp/transit-count-compiler-self-control.log` and
`/var/tmp/transit-count-compiler-diagnostic-comparison.log`.

The fixed-revision installed-bindings clean lane at `5d897f0d` completes with
**17/17 tasks passing in 9909.64 s**. The completed record (archived)
retains the exact source revision, completed metadata, ordered task inventory,
zero exit codes and log digest. It covers the installed SDK checks, the public
language interoperability ring, bounded models, SQL rewrite checks, independent
SQL fixtures and Python gRPC fault schedules. This source includes COUNT's
coordinated definition/SDK cutover but precedes the later file-compiler changes;
it is not a complete current-source suite pass. The isolated checkout is removed
by the successful clean runner after copying evidence to
`.cache/ci/clean/5d897f0dc733-transit-ci-s1517yp_`. Log
`/var/tmp/transit-count-column-clean-bindings.log`.

The `4b0c9dbc` integration reuses PR #62's existing `38e5a328` fragment-read
batching commit, preserving its author date. Native captured turns prefetch at
most eight fragment keys through the existing captured-view cache; read-only
adapters keep their point-read interface. Station package tests cover identical
bytes/manifests, fewer reader callbacks, missing/corrupt fragments and poisoned
proposals after unavailable/denied reads. The matching prototype `64024bdc`
passes those tests and `just test::query`; integrated `just check` also passes.

The frozen fragment-read comparison (archived)
uses the same instrumented proof, CPU 0, ext4 fixture storage and unchanged
180-second phase deadlines in candidate/baseline/baseline/candidate order. Each
run independently verifies all 41 rows, six segments and 21,296 Arrow bytes,
including exact retry across restart, cancellation and retained acknowledgement.
Candidate delivery takes **56.302/53.041 s** and baseline delivery takes
**57.067/53.360 s**. Both candidate samples use **1849 native read queries**
versus **2546** in both baseline samples, with **467 commands** unchanged;
146 batched reads are included in the candidate query total. This establishes
27.38% fewer native read queries for this fixture, not a latency improvement,
distribution or explanation of the earlier timeouts.

The initial candidate's **166.654 s** delivery and a separate standard-task
baseline's **56.858 s** delivery remain in the archive. A direct Python launch
of the frozen baseline fails before provisioning in `zig_probe_stack`: the
shell has an 8 MiB stack, while the standard Zig task is observed with
48,234,496 bytes. The comparison uses the standard build-runner path for both
variants without manually changing limits. An initial package invocation with
`--build-file` fails configuration before tests; the package-local invocation
passes. Earlier clean-growth and Station failures remain separate; these focused
passes do not complete either clean lane. Logs, executable hashes, runner bytes,
source identities and the comparison wrapper are retained in the archive.

## Direct Follow reload and credential recovery — 2026-10-24

`just test::reactive-views-lifecycle` passes its native-local browser schedule in
159.38 seconds. In addition to stream loss, independent shared-principal tabs,
lease closure, watch-generation reset and retirement, Chromium now reloads a
page and verifies that it starts paused with no private rows or snapshot basis.
Explicit Follow reacquires an authorized result; the other tab keeps its own
session. Rotating the viewer credential clears rows and basis, while Board's
separate viewer remains current. Replacing the gateway with the current key and
explicitly recovering/reopening controls restores the authorized result.

Attempt 8 expired a session during the earlier stream-loss step and supplies no
evidence for the new cases. Attempt 9 reached credential denial, then failed
because the replacement gateway's readiness probe omitted its required Host
header. Attempt 10 supplies that header and passes the complete schedule with
unchanged deadlines and assertions. These are real native-local TLS/browser
checks; reference-placement and final repository gates remain separate.

## Follow reads during control recovery — 2026-10-25

Reference attempt 14 again verified the original query and physical recovery,
then exceeded the 180-second refresh deadline. The new diagnostic read, issued
after that failed assertion, observed the selected finite query as complete while
the last refresh observation was admitted. This does not establish that execution
had completed before the deadline, or identify the only cause of the failed run.

Independent client regression cases do establish a read-progress defect:
`LiveView` blocked all result observation while a control was active or uncertain.
Both cases fail on the previous implementation with the earlier result still
displayed. Current status/result reads now progress with their own authority
checks. New invalidation and acknowledgment controls wait for the original frozen
control to settle. A verified immutable result is read once while acknowledgment
is deferred, and the visible status preserves control uncertainty.

Four new cases cover pending versus actively running controls, deferred exact
acknowledgment, and current denial while the original request remains frozen.
All 28 live-view/follow-recovery tests pass. The complete
`just transit-board::check` also passes contracts, types, formatting/lint and
consumer tests, including 101 Board tests. A subsequent status-wording assertion
checks both pending and uncertain messages; all 28 focused tests still pass.

`just test::reactive-views` passes the native browser schedule with the read-progress
change in 255.84 seconds. It retains ingress/clock contention injections, exact
query submission recovery, complete-result verification, finite refresh, pause
and current revocation between verification and disclosure. Single observations
are 16,956 ms for counter visibility and 41,416 ms for verified refresh; observed
Board/counter heaps are 9,747,044/3,745,728 bytes. These values establish no matched
performance comparison. The new client path still requires the separate reference
deployment run and final combined repository/clean-checkout qualification.

Reference attempt 15 includes the client fix and still exceeds the three-minute
refresh deadline. Its post-failure query read observes `admitted`, with continued
application input progress and capacity refusals. The failed run's counter and
physical-recovery observations are 20,915 ms and 58,156 ms. The client regression
fix therefore does not establish that the reference latency problem is resolved.

The next reference correctness schedule permits six minutes for each finite
query/result-denial observation and 25 minutes for the enclosing browser run.
Its fixture service publication lasts 30 minutes so it contains that schedule.
Eight-capture preparation retains its three-minute deadline; native and Compose
query waits retain theirs. Per-request deadlines, 30-second session leases,
native/direct cache sizes, current authorization, exact retry, full coverage,
result identity, physical recovery and denial assertions are unchanged.
Initial query/recovery and Follow preparation times are now observed separately.
This longer aggregate observation tests eventual completion under the same bounded
deployment, not compliance with the failed three-minute latency window. No pass
is established by changing the fixture budget.

## Direct Follow reference recovery and disclosure — 2026-10-25

`nix develop .#serving --command just test::reactive-views-placement reference`
passes with the browser/client and fixture source at `c305cf405`. The retained
log is `/var/tmp/transit-direct-follow-reference-16.log`. Browser qualification
takes 823.88 seconds; deployment, qualification and recovery report 949.60 seconds
in total. The enclosing command exits successfully after joined cleanup.

The real browser verifies the initial 20-row query after a lost submission reply,
navigation and explicit exact retry. Physical worker, gateway, node and store
replacement preserves the same query namespace, displayed values and result
identity over the retained local native and Table logs. Follow prepares all
eight finite captures, then a committed mutation produces a distinct verified
result with the same Table/schema binding and a later accepted data position.
A further mutation checks current denial between full-result verification and
the visible reread; protected rows are cleared. Pause, cookie/local-storage
absence, bounded session recovery and both browser heap bounds also pass.

Single-run observations are 25,652 ms for counter mutation visibility, 67,916 ms
for the initial query including exact submission recovery, 54,029 ms for physical
recovery, 160,025 ms for Follow preparation, and 205,614 ms for a verified refreshed
result. Observed Board/counter heaps are 11,436,668/4,259,492 bytes. These are raw
observations, not a distribution or matched performance comparison.

This run uses the documented six-minute aggregate query/result-denial wait,
25-minute browser budget and 30-minute fixture publication. The three-minute
preparation budget, per-request deadlines, 30-second session leases, native/direct
cache bounds and all recovery/authorization assertions remain unchanged. The
205,614 ms refresh exceeds the earlier three-minute window: this correctness pass
does not qualify that latency window or close broader performance obligations.
The earlier failed schedules remain recorded above. Latest combined repository
and committed-HEAD clean-checkout qualification remain open.

## Paged Table owner and standalone-profile retirement — 2026-10-26

The standalone `TableMemtable`, catalog `TableStorageEngine` and query
`TableSegmentScan` are removed with their public exports and profile-only tests.
They retained complete active row sets and manifests and had no installed
consumers. `TablePartition` remains the installed acceptance and retained-read
owner. The earlier helper results above remain historical evidence; they do not
qualify the current owner or imply installed pruning.

The shared current-v1 definition changes from `cd12a1e2…` to `797a232f…`
because the stored `TRDL` interpretation is removed. Native, ABI, browser and
fixture resources follow the owning generators. Earlier artifacts, including
those from the earlier paged owner, require their matching build; this cutover
supplies no converter or automatic reset. The generic WAL frame kinds and the
separately owned segment, deletion-vector, manifest, cache and OCC components
remain.

Executed through the pinned `nix develop` shell:

- In `packages/zig/transit-storage`, `zig build test
  -Dtest-filter="retired Table definition" --summary all` passes **2/2 tests**.
  Three disk schedules independently substitute the previous definition in the
  directory marker, partition metadata with a recomputed digest, or a copied
  frame whose payload checksums remain valid. Each refuses two reopen attempts;
  complete marker, metadata and frame bytes compare unchanged afterward.
- The focused owner command with filters `keyless Table identities`, `Table rows
  and exact receipts`, `Table acceptance has no fallible`, `Table recovery`,
  `uncertain storage append` and `durable Table pins` passes **9/9 tests**.
  The keyless case is carried from the removed helper onto real disk with a
  one-page index cache and one-frame WAL batches. Three equal-valued rows retain
  distinct identities. A pinned unflushed cut survives flush, deletion and disk
  reopen; the current view has two rows, the pin still has all three, and exact
  retry returns the original receipt without resurrecting the deletion. Releasing
  the pin prevents subsequent reads. The strengthened full-identity assertion
  separately passes **2/2 tests** with `-Dtest-filter="keyless Table identities"`.
- The broader `-Dtest-filter=Table` storage run passes **41/41 tests**, including
  acceptance/receipts, pinned reads, schema changes, segmented reads, ordered
  ranges, declaration recovery and the new keyless case. Its range/scan byte
  counts agree with the preceding controls. The subsequently added
  `-Dtest-filter="Table recovery cannot expose"` regression passes **2/2 tests**:
  a memory log with two valid acceptance records before an interior missing frame
  fails repeated recovery; reads, receipt observation, flush and mutation stay
  blocked, and the acknowledged frontier does not advance. This exercises the
  Table gate independently of disk-WAL validation.
- Documentation links, the verification catalog, diagnostic inventory and
  semantic mappings pass. The inventory records **579** production owners,
  **4,614** owner/error pairs, **693** qualified outcome surfaces and **4,795**
  error-return boundaries. This source inventory is separate from runtime proof.

`just test::local-catalog` and `just test::direct-table-service prepared` pass
with the new definition. The prepared service schedule covers metadata-only
binding, typed values, fresh snapshots, current denial and definition replacement.
Full repository checks and committed-HEAD clean qualification are pending.
These component results do not establish encoded
SQL execution, safe collection, provider support or an installed latency gain.

## Relational setup outcome recovery — 2026-10-26

`nix develop .#bindings --command just bindings::relational-node` passes the
[installed control](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/relational-setup-recovery-2026-10-26/report.json).
It builds matching packages and checks Node sources before exercising native,
port and installed Node relational callers. The direct proxy corrupts the
accepted DDL reply for setup operation 1002; the fixture must inspect that same
saved reference and establish its committed outcome. It never recompiles the SQL
or allocates a new operation after uncertainty. Current denial and other semantic
failures still escape; unavailable inspection has a bounded observation window.

All three callers pass retained joins, current denial, node/host replacement,
ordered overflow and original retention checks, across 1,088 typed requests.
The earlier clean bindings-1 failure at `dd3687e01` is retained: Python completed
its task, and Node passed its client/Station/HTTP/gRPC schedules before relational
setup stopped on an unknown outcome. The first direct invocation of the focused
Zig target was stopped because it lacked installed package prerequisites; only
the owning just task is a pass. This does not complete the full SDK matrix.

## Explicit recovery of each query upload step — 2026-10-26

The clean browser run at `adad2b189` passes both Board tasks, then fails HTTP
when MinIO refuses cold puts with `XMinioStorageFull`. Ursula reaches its unchanged
8 MiB hot-data bound, and the worker retains `AuthorityOutcomeUnknown`. Five
inactive compiler caches are archived losslessly and verified before their
unpacked copies are removed. Source, proof records and original uncertain SQL
installations remain intact; no MinIO guard or runtime recovery rule changes.

The next clean run begins with 44,964,306,944 free bytes. Embedded Board passes
in 422.06 seconds; query-browser fails in 415.61 seconds. Its trace shows the
first synthetic dropped response was pre-dispatch HTTP 429. Explicit retry then
accepts that step, but a later upload step returns HTTP 503 with
`query.send_unknown` and `AuthorityTimeout`. Board retains that exact signed
request, requires another explicit recovery action and reports incomplete upload.
The test instead waits for automatic completion and exceeds its result deadline.

The corrected schedule drops two distinct successful upload replies, checks
identical saved request bytes and receipts on recovery, and uses the visible
explicit recovery action for each classified unknown step. It preserves real
throttling responses and fails on other submission errors. Both recoveries share
the existing 120-second window; the whole browser test remains bounded to
180 seconds. The complete focused task passes in 300.31 seconds, including
compilation, stale participation refresh, query verification, navigation, current
revocation and source retirement. Production runtime code is unchanged.

The [failure trace, HTTP timeline, source patch and focused result](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/lifecycle-browser-closeout-2026-10-26/report.json)
retain exact attribution to `adad2b189` plus patch SHA-256
`1efaf42711164d55369c187dfb48b555d48ddc23b40d963d2f9a6d489b2b23c1`.
Frontend checks and all 6,354 documentation links pass. Hosted growth is now
complete, but another full committed clean browser lane and the final acceptance
review still gate lifecycle closure.

## Declared finite query collations — 2026-10-26

`just test::direct-table-service collations` passes in ReleaseSafe through the
signed local disk-backed Table service. SQL CREATE TABLE declares ASCII_CI and
CP037 columns; independently expected counts distinguish their order/equality.
The proof compares same-pin range and identity scans, bound parameters, captured
source/plan and neutral-value round trips, current UPDATE/DELETE outcomes and
old retained snapshots. A substituted plan collation rejects. It exercises the
local owner; installed lifecycle/performance qualification is separate.

Focused Fuze checks pass 37 tests covering independent text masks across scalar,
vector and page evaluation, saved plan ownership/identity, unknown values, eager
error provenance and the counters used by oversized rows. Unsupported/mismatched
profiles, unmappable CP037 literals/values, truncated/foreign plans and duplicate
DDL clauses reject. The complete Fuze suite passes 374 tests and the complete query suite passes 142.
The browser query client passes 57 tests, strict types, formatting and lint;
native/host and browser contract checks pass. The diagnostic outcome proof passes
3,407 projections, including the collation error across caller/Board/Flight boundaries.
`just test::table-ddl-sql`
passes 280 independent grammar/compiler cases with 244 exact schema comparisons,
including all three COLLATE spellings, ADD COLUMN and invalid declaration controls.
The new collation tests are in
[`query_collation_test.zig`](../../../packages/zig/transit-fuze/src/query_collation_test.zig)
and [`direct_table_collations.zig`](../../../tests/query/tables/direct_table_collations.zig).

These checks do not establish text relational join/group/order support, general
SQL encoded pushdown, benchmark percentiles or complete milestone qualification.
The clean core lane at commit `09d24daa8ad037abe1359e31f68e6e5f9d700ef4`
passed `check-core`, properties, simulations, package builds and Zig SDK checks,
then failed `test::station` with `Station domain work did not complete` during
replacement recovery. That run is failed, not a clean qualification of later
payload or collation changes.


## Borrowed finite Table compute pages — 2026-10-26

Finite direct Table execution retains one decoded reader page while compute
columns borrow its variable, recursive and conflict payloads. It consumes the
page before replacing that owner. The focused Fuze run passes **47/47** tests,
including an 8 KiB value in a 4 KiB compute buffer with no payload-arena growth,
pointer identity, all five states and nested/conflict details. Independent output
rows survive source replacement and executor destruction. Exhaustive allocation
failures release pages and detached outputs. Deferred read errors preserve prior
SUM overflow, selected-prefix LIMIT and full-source verification; current
disclosure denial prevents further source acquisition.

The complete query unit suite passes **141/141**, including its existing
16,840-row relational growth case. The signed `projection` service proof passes
encoded filtering, sparse coverage, segment/WAL reads, owned results, prepared
`ASCII_CI` comparisons, ordered failures and post-compute/terminal revocation.
Diagnostic inventory, verification catalog and documentation links pass.

The [batch guide](../../../packages/zig/transit-fuze/docs/batches.md) specifies page
invalidation and separate source/compute/output budgets. This change removes one
compute payload copy; it does not change stored formats, export Arrow buffers or
establish a whole-query latency improvement. The earlier clean core lane and
ingestion matrix remain in progress at their recorded revisions.

## Shared encoded predicate traversal — 2026-11-01

The codec and retained-reader changes in `76a595517` and `0feeb69e3` group
nonconstant predicate atoms by physical column while preserving their logical
instruction positions. The [component guide](../../../packages/zig/transit-fuze/README.md)
owns API, allocation and lifetime details; the
[query-engine account](../../handbook/internals/query-engine.md#logical-types-and-physical-codecs-and-collation-semantics)
explains the execution boundary. Stored pages, saved plans and the shared
current-v1 definition are unchanged.

The independent Python/Zig string oracle passes **610 cases / 16,810 rows**
across all five admitted collations. Each case now checks six comparisons in one
physical traversal as well as scalar Batch outcomes and lossless projection;
physical-value, streamed-string and materialized-string counts equal the
single-predicate traversal. The clean-checkout run retains its corpus, output
and provenance under `string-execution/runs/latest-e8dbb5rd` in the verification
artifacts. These are work counts, not measured latency or throughput gains.

Reader regressions check two page reads for interleaved nonconstant atoms over
two columns, exact page bytes, no page read for a constant atom, original
row/instruction failure selection and decisions surviving overwritten source
bytes. Exhaustive allocation-failure injection covers shared outcome ownership.
The dictionary test fits two atoms over 32 KiB of text into **512 bytes** of
scratch, rejecting a maximum-width cache design; warm codec tests retain zero
backing-allocator attempts after warmup. Malformed FSST suffixes and invalid
UTF-8 still reject after a comparison could already decide its result.

`just test::table-filtering` passes the reader, storage and catalog checks plus
the signed disk-backed `projection` service scenario. Its direct and prepared
queries interleave two ASCII_CI string comparisons with another column over
segment/WAL rows. The scenario verifies exact retained results, original
ordinals, LIMIT, empty aggregates, released pins and post-compute/terminal
revocation. This local owner proof does not establish an installed performance
baseline or whole-query zero allocation. Projection still reads separately,
and dictionary outcome scratch grows with the number of active atoms under the
existing decoded-memory refusal bound. M14's index lifecycle and other open
execution work remain outside this increment.

The first fast check stopped on diagnostic inventory drift: the new codec
helper/error references plus catalog, Board and relational changes already in
`db0bb4a8f`. After reviewing and regenerating the source inventory, all **64**
fast checks pass. The diagnostic semantic mappings remain unchanged; the
compiler-inferred boundary proof passes **16 error sets**, **9 unknown-cause
projections** and its mutation controls. Documentation links, formatting,
strict types, all 10 site tests and the production documentation build pass.

The first `just ci clean --lane storage-query` run at `a80fc6b67` passed through
local-owner recovery and the signed payload-service proof, then stopped compiling
`test::local-catalog`: the base branch's stream-offset fixture still supplied the
removed `cursor` field. Its failed checkout and phase logs remain at
`/var/tmp/transit-ci-a6ug6lte`. The separate fixture repair in `ba16e0af6` derives
`StreamRead.Progress` from the issued cursors, verifies exhaustion and settles
that proof's coverage. It changes no runtime contract or authorization check.
The fresh-checkout fast run at `a54b2897c` passed all 64 checks; its artifacts are
under `.cache/ci/clean/a54b2897c49d-transit-ci-ogr4wvzg` in the implementation
worktree. This fast result does not turn the failed runtime lane into a pass.

The focused `-Dlocal-catalog-filter='log privileges'` run then failed on another
base-branch fixture: `local_queue_test.zig` expected an immediate
`QueueLeaseFenced` error, while the current API returned its durable `closed`
refusal. The clean run at `ba16e0af6` was stopped at `local-catalog` after that
focused failure was known; its incomplete evidence remains at
`/var/tmp/transit-ci-k3uw_orn`. A duplicate unfiltered local preflight was also
stopped, not passed. The Queue fixture now checks `lease_fenced`, original
identity, identical retries, unchanged acquired state and later original-outcome
lookup, preserving the current refusal contract.

After the Queue fixture repair in `85ec3cf56`, the focused log-privilege target
passes **2/2 tests**, including its Stream/Queue maintenance schedules and current
disclosure checks, in 26 minutes. All **64** fast checks also pass on that source.

The final clean `storage-query` attempt at
`85ec3cf56871ef83deeeebc4d2225e3b3f73b6e7` finished on **2026-11-02**. It passed
through the complete `test::local-catalog` target, including both repaired
fixtures, then **failed** `test::direct-table-service` during recovery:
`physicalColumns` expected `constraint` and received `rewrite_required`.
The checkout and phase evidence remain at `/var/tmp/transit-ci-2t1luk8w`; the
service proof retained its state at `/var/tmp/transit-table-tables-w78k5lsv`.

Source inspection identifies an unchanged baseline mismatch:
[`direct_table_lifecycle.zig`](../../../tests/catalog/tables/direct_table_lifecycle.zig)
expects a populated Table's physical alteration to validate existing rows and a
later collation rewrite to succeed. M10 commit `9d7a15fd6` instead makes
[`TablePartition`](../../../packages/zig/transit-storage/src/TablePartition.zig)
refuse that rewrite before predicate execution, as documented in the
[Tables reference](../../handbook/reference/tables.md). Both the fixture and
that refusal path are identical to base `db0bb4a8f`; this is source attribution,
not a separately executed base-branch reproduction. Their migration is outside
this encoded-predicate increment.

The lane is failed, not qualified. Its later direct transaction/log, concurrency,
collection, Document, public-query, publication, Table-query-writer and catalog
targets did not run. The separately passed focused query, diagnostic, fast and
documentation checks above retain only their stated coverage. Subsequent
commits change documentation and one allocation-ownership comment, not the
executable source tested by this clean attempt.

## Owned predicate preparation and codec reuse — 2026-11-02

Commits `55497142b` and `d5c1de2c9` add execution-owned literal preparation and
reuse within each bounded filtered Table request. `e4fc3aa8d` adds the
[measurement driver and method](../../../tests/performance/query/README.md#owned-predicate-preparation),
its independent reporting controls and a storage budget regression. The
[Fuze guide](../../../packages/zig/transit-fuze/README.md) owns the lifetime and
accounting contract. No stored definition, SQL syntax or result protocol changes.

Working-tree checks of the files committed in `e4fc3aa8d` pass:

- `zig build test-string-execution -Doptimize=ReleaseSafe`: **610 cases /
  16,810 rows**, comparing scalar Batch, single/batched/prepared codec outcomes,
  physical visit counts and lossless projections with the independent Python
  oracle. Raw corpus/output/provenance remain in
  `.cache/verification/string-execution/runs/latest-fg1_y_0t`.
- Focused Fuze prepared/compressed-predicate tests: **28/28**. Literal overwrite,
  schema mismatch, full-value validation, allocation failures and sealed warm
  comparisons retain their checks.
- `just test::table-filtering`: **49 Fuze, 6 storage and 10 catalog tests**, then
  the signed disk-backed `projection` scenario. The new budget case fits only
  preparation's actual arena reserve and refuses both cached and fresh group
  decisions without publishing changes. The service verifies segment/WAL rows,
  empty pages, ordinals, LIMIT, owned results, prepared/interleaved ASCII_CI
  predicates, ordered failures and post-compute/terminal revocation.
- Diagnostic mapping/mutation checks, **16** compiler-inferred error sets,
  **9** unknown-cause projections and **3,769** outcome projections pass.
  `840aba1bb` refreshes the source inventory and adds the independently reviewed
  historical-cursor binding/refresh expectation already implemented by
  `e8ecf80fe`; the remaining inventory drift comes from the prepared owners and
  previously merged catalog/computation-inspection work.
- All **65** fast checks pass locally and in `just ci clean --check fast` at
  clean `e4fc3aa8df2c0fc6ddd74de71333d7c085756f2a`. Clean evidence is in
  `.cache/ci/clean/e4fc3aa8df2c-transit-ci-qp3w3qnn`. Documentation formatting,
  types, all **10** site tests and the production site build pass.

The original readiness timeout remains in
`.cache/checks/runs/fast-ll1zneiq`; the subsequent inventory and mapping failures
remain in `fast-4vk6lo6_` and `fast-dvyfne0j`. The passing local record is
`fast-ygu55juy`. A later pass does not establish the cause of the readiness
failure. Owning runtime and site logs are retained under `.cache/checks/resume-*`.

### Matched construction and page experiment

`just test::string-predicates` completes **100/100 samples** on clean
`e4fc3aa8d`, using Zig `0.17.0-dev.2267+48abf1a34`, ReleaseSafe, baseline
`x86_64`, an AMD Ryzen Threadripper 3960X and CPU 0 affinity. Each arm evaluates
30 warm pages of 4,096 rows, 256 distinct 45-byte values and six comparison
atoms. Five process repetitions alternate raw/prepared order. One warmup and
arena consolidation precede each sealed interval; 100 fresh preparations
(raw mode: validations) are measured separately. The driver independently
checks every ordered outcome's SHA-256 digest and weighted checksum, exact
physical visits, zero warm allocation/growing-resize/remap attempts and zero
live bytes after cleanup. The 2 MiB allocator allowance covers preparation and
page scratch/output; input/page generation and validation buffers are separate.

| Collation | Encoding | Prepared/raw elapsed median | Prepared/raw CPU median |
| --- | --- | ---: | ---: |
| UTF8_BINARY | dictionary | 1.230 | 0.986 |
| UTF8_BINARY | FSST | 1.056 | 1.006 |
| ASCII_CI | dictionary | 1.221 | 0.984 |
| ASCII_CI | FSST | 1.051 | 0.935 |
| CP037 | dictionary | 0.674 | 0.720 |
| CP037 | FSST | 0.756 | 0.643 |
| CP037 PAD SPACE | dictionary | 0.725 | 0.718 |
| CP037 PAD SPACE | FSST | 0.664 | 0.650 |
| CP1047 NO PAD | dictionary | 0.672 | 0.719 |
| CP1047 NO PAD | FSST | 0.669 | 0.648 |

Ratios below one mean less measured time. EBCDIC arms use roughly 28–36% less
process CPU for this workload. Binary/ASCII elapsed medians regress 5–23%, while
their CPU medians range from 6.5% lower to 0.6% higher. The host is shared
(initial load averages 24.95/23.71/24.81), and raw elapsed ranges overlap for
these binary/ASCII arms; the data do not establish a general speedup or isolate
scheduling from other timing variation. Median preparation cost ranges from
22.4 to 97.3 microseconds per construction. Prepared arenas retain 3,252–6,046
bytes; the largest observed preparation-plus-page allocator peak is 42,972 bytes.

The complete report, per-process stdout, diagnostics, source/fixture hashes,
compiler identity, host load, min/max ranges and budgets remain at
`.cache/verification/string-predicates/runs/latest-75chnhtz`. Its
`experiment.json` SHA-256 is
`2f231d9202e003c5edd499b74eee6467c61672592e2ae1b83050500ed236da2a`;
the binary SHA-256 is
`c9ed491294772e22bc8973b5ce4fab3c8d1649808caa90019929cccaeade0d4a`.
The earlier 100-sample dirty-source run in `latest-gva74ci7` remains intact,
including binary/ASCII regressions. Its timing included checksum work and its
allocator counted successes, so it is not pooled with the revised experiment.

Completion here establishes exact outcomes and the stated allocation bounds,
not a latency acceptance gate. This measures one repeated page workload without
device I/O; it does not establish installed SQL throughput, whole-request zero
allocation, latency percentiles or hardware-cycle/IOPS budgets. The experiment
does not establish full clean `storage-query` qualification or installed
performance comparisons. The earlier failed lane retains its original status
above.

### Pre-push integration checks

After merging `8f13acdc7` and removing duplicate historical-cursor expectations,
clean `11dda0d8a016a1466b811c6885e1bf4309a4f677` passes all **66** fast checks.
The fresh-checkout evidence remains at
`.cache/ci/clean/11dda0d8a016-transit-ci-2sre_c_q`. Independent diagnostic
inventory/mapping checks and **11,102** local documentation links also pass.

The clean `storage-query` attempt at that same source completes its first
**12 targets**, through `test::local-payload-service`, including the **610-case /
16,810-row** string oracle and the complete Fuze test target. It then starts
`test::local-catalog`, but no terminal result is recorded and its processes are
no longer active when inspected after reconnect. This attempt is **incomplete**;
neither the catalog target nor subsequent targets are qualified. Its source,
completed target results and unfinished phase remain in
`/var/tmp/transit-ci-jerlu3vp`. The earlier attempt at merge `1399ff432` was
deliberately interrupted to remove the duplicate diagnostic expectations; its
evidence remains in `/var/tmp/transit-ci-g597iz4_`.

After integrating `0cfa0cec0`, clean
`42fac1a237eb1ccec355cf18edaf04b5aca2098f` passes all **66** fast checks;
evidence is in `.cache/ci/clean/42fac1a237eb-transit-ci-gnbdjfbo`.
The documentation check passes **11,213** links across **730** files.
Its clean `storage-query` attempt completes **20 targets**, including the
610-case string oracle, complete Fuze and local catalog targets, and the signed
direct Table service scenarios for prepared predicates, collation, projection,
recovery and current denial. Direct KV, state/mixed transactions, Queue transfers
and declaration-token recovery also pass.

The lane then **fails** `test::direct-workload-token`: its `prepare` subprocess
exceeds the existing 180-second deadline. The retained node log records all
257 Stream cancellations and 254 of 257 Queue cancellations with HTTP 200 before
the timeout, without reaching the token recovery assertions. The fixture and
Stream/Queue storage owners are unchanged from `0cfa0cec0`; this is source
attribution, not a separately executed baseline reproduction or an established
cause of the timeout. No deadline or fixture cardinality was changed.
The clean checkout, task results and logs remain at
`/var/tmp/transit-ci-0y_87672`; the failed service fixture remains at
`/var/tmp/transit-table-workload-token-m7mmsrdu`.
The remaining **12 targets** did not run in this lane attempt, so this evidence
does not establish a complete `storage-query` pass.

A separate `just test::direct-workload-token` retry in the retained clean
checkout at the same `42fac1a23` source **passes** with the original deadline and
257-frame prefixes. It verifies **559 requests**, the three lost bind/execute/
settle replies, SIGKILL/restarts, unchanged saved bindings and terminal settlement.
The source/toolchain/binary identities and output remain in
`.cache/checks/pr-workload-token-retry-42fac1a23.log`. This focused retry does not
replace the failed lane result or qualify its unrun targets; the timeout's cause
remains unestablished.

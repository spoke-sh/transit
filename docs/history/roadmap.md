# Roadmap planning history

The roadmap was consolidated on 2026-12-04 from source
[`84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f`](https://github.com/spoke-sh/transit/tree/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f).
The records below preserve the earlier plans, decisions, approvals, scope transfers
and failed or incomplete qualification. They are historical planning sources,
not additional current worklists or new passing evidence.

Current delivery belongs to the [numbered milestones](../roadmap/README.md).
The four completed milestones retain their accepted scope and status. M25 now
incorporates its previously separate In Progress storage cutover; this status
reconciliation claims no new provider evidence. Every milestone has one design,
delivery checklist and acceptance boundary.
Implemented interfaces remain with the handbook and contracts; executed outcomes
remain with [qualification history](qualification/README.md).

## Sequence and shared reviews

The [original index](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/README.md) retains all phase, architecture and dated
review discussions. Their delivery obligations are owned by the corresponding
numbered milestones. Sequencing and closure instructions now live in
[roadmap AGENTS.md](../roadmap/AGENTS.md). Research in M48 remains outside release gates.

## Completed development workflow

The [workflow record](development-workflow.md) and [ownership audit](development-workflow-audit.md)
preserve the completed migration and its scope. The runner owns the unchanged
[baseline identities](../../tests/runner/development-workflow-baseline.json) and
[file dispositions](../../tests/runner/development-workflow-migration.json). Only
the migration map’s baseline location changes; original hashes and source revisions
remain intact. The existing layout/archive checks still verify these inputs.

## Milestone records

### M01

Current owner: [Data identities, declarations and commit contracts](../roadmap/01-declarative-data-lifecycle.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/01-declarative-data-lifecycle.md) retains its full dated planning record.

### M02

Current owner: [Local durable storage, `.tseg` segments and bounded queries](../roadmap/02-storage-and-query-performance.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/02-storage-and-query-performance.md) retains its full dated planning record.

### M03

Current owner: [Executable data lifecycles and live storage/SQL cutover](../roadmap/03-live-storage-and-sql-cutover.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/03-live-storage-and-sql-cutover.md) retains its full dated planning record.

| Earlier supporting record | Current disposition |
| --- | --- |
| [transit-node-retirement-implementation.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/transit-node-retirement-implementation.md) | Current decisions, delivery units and required acceptance consolidated into M3; superseded sequences retain their source attribution here. |
| [transit-server-delivery-implementation.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/transit-server-delivery-implementation.md) | Current decisions, delivery units and required acceptance consolidated into M3; superseded sequences retain their source attribution here. |
| [transit-server-station-implementation.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/transit-server-station-implementation.md) | Current decisions, delivery units and required acceptance consolidated into M3; superseded sequences retain their source attribution here. |

### M04

Current owner: [SQL statement results and client consumption](../roadmap/04-statement-results-and-consumption.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/04-statement-results-and-consumption.md) retains its full dated planning record.

### M05

Current owner: [Transactions, consistent snapshots and atomic composition](../roadmap/05-transactions-and-atomic-composition.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/05-transactions-and-atomic-composition.md) retains its full dated planning record.

### M06

Current owner: [Declarative streams, queues and durable runtime architecture](../roadmap/06-streams-queues-and-durable-runtime.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/06-streams-queues-and-durable-runtime.md) retains its full dated planning record.

| Earlier supporting record | Current disposition |
| --- | --- |
| [station-transaction-implementation.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/station-transaction-implementation.md) | Retained architecture and delivered-source evidence in M6; final consumer and integration gates remain in E–H. |
| [transaction-read-ownership.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/transaction-read-ownership.md) | Retained architecture and delivered-source evidence in M6; final consumer and integration gates remain in E–H. |
| [streams-queues-runtime-completion.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/streams-queues-runtime-completion.md) | Current decisions, delivery units and required acceptance consolidated into M6; superseded sequences retain their source attribution here. |
| [station-calls-services-implementation.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/station-calls-services-implementation.md) | Retained architecture and delivered-source evidence in M6; final consumer and integration gates remain in E–H. |
| [station-consumer-migration-implementation.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/station-consumer-migration-implementation.md) | Current decisions, delivery units and required acceptance consolidated into M6; superseded sequences retain their source attribution here. |

### M07

Current owner: [Logical document storage, `.tseg` trees and Station decoupling](../roadmap/07-document-storage-and-station-decoupling.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/07-document-storage-and-station-decoupling.md) retains its full dated planning record.

### M08

Current owner: [Gateway architecture, sans-I/O wire protocols and direct-plane ingress](../roadmap/08-gateway-architecture-and-protocol-ingress.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/08-gateway-architecture-and-protocol-ingress.md) retains its full dated planning record.

### M09

The [pre-transfer milestone](https://github.com/spoke-sh/transit/blob/21fa4c15537f98a7bf2a8240b980bf161dc41cb6/docs/roadmap/09-client-foundation-and-language-apis.md)
records the combined P0–P8 plan. On 2026-12-19 the
[SDK roadmap](https://github.com/spoke-sh/transit-sdks/blob/main/docs/roadmap/README.md)
took ownership of language APIs, packaging, installed consumers and their
performance work. [Shared client runtime and native bindings](../roadmap/09-client-foundation-and-language-apis.md)
retains the upstream contracts and paired acceptance gates. The transfer
does not close those gates.
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/09-client-foundation-and-language-apis.md) retains its full dated planning record.

### M10

Current owner: [Standards, collations and historical catalogs](../roadmap/10-standards-and-catalogs.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/10-standards-and-catalogs.md) retains its full dated planning record.

### M11

Current owner: [Indexing model, access paths and online maintenance](../roadmap/11-indexing-and-access-paths.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/11-indexing-and-access-paths.md) retains its full dated planning record.

### M12

Current owner: [Compiler and runtime integration](../roadmap/12-application-modules-compilation-and-testing.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/12-application-modules-compilation-and-testing.md) retains its full dated planning record.

| Earlier supporting record | Current disposition |
| --- | --- |
| [application-build-implementation.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/application-build-implementation.md) | Delivered summaries and runtime/joint gates in M12; compiler execution belongs to the linked transitc owners. |
| [application-typed-target-implementation.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/application-typed-target-implementation.md) | Delivered summaries and runtime/joint gates in M12; compiler execution belongs to the linked transitc owners. |
| [application-test-implementation.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/application-test-implementation.md) | Delivered summaries and runtime/joint gates in M12; compiler execution belongs to the linked transitc owners. |
| [application-source-grammar-implementation.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/application-source-grammar-implementation.md) | Delivered summaries and runtime/joint gates in M12; compiler execution belongs to the linked transitc owners. |
| [application-modules-completion.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/application-modules-completion.md) | Delivered summaries and runtime/joint gates in M12; compiler execution belongs to the linked transitc owners. |
| [application-typed-queue-implementation.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/application-typed-queue-implementation.md) | Delivered summaries and runtime/joint gates in M12; compiler execution belongs to the linked transitc owners. |
| [application-remaining-implementation.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/application-remaining-implementation.md) | Delivered summaries and runtime/joint gates in M12; compiler execution belongs to the linked transitc owners. |

### M13

Current owner: [Declarative serving and reactive dataflows](../roadmap/13-declarative-serving-and-reactive-dataflows.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/13-declarative-serving-and-reactive-dataflows.md) retains its full dated planning record.

| Earlier supporting record | Current disposition |
| --- | --- |
| [declarative-serving-implementation.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/declarative-serving-implementation.md) | Current decisions, delivery units and required acceptance consolidated into M13; superseded sequences retain their source attribution here. |
| [declarative-serving-cutover.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/declarative-serving-cutover.md) | Current decisions, delivery units and required acceptance consolidated into M13; superseded sequences retain their source attribution here. |

### M14

Current owner: [Managed computations and WAL-activated dataflows](../roadmap/14-sql-and-dataflows.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/14-sql-and-dataflows.md) retains its full dated planning record.

| Earlier supporting record | Current disposition |
| --- | --- |
| [dataflow-sql-implementation.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/dataflow-sql-implementation.md) | Current decisions, delivery units and required acceptance consolidated into M14; superseded sequences retain their source attribution here. |
| [downstream-application-language.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/downstream-application-language.md) | Current decisions, delivery units and required acceptance consolidated into M14; superseded sequences retain their source attribution here. |

### M15

Current owner: [Data structures, query optimization and runtime performance](../roadmap/15-data-structures-and-performance.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/15-data-structures-and-performance.md) retains its full dated planning record.

### M16

Current owner: [First-class strings, perfect hashing and vectorized search execution](../roadmap/16-vectorized-strings-and-search.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/16-vectorized-strings-and-search.md) retains its full dated planning record.

### M17

Current owner: [Data-centric pipeline fusion, AOT query compilation and adaptive specialization](../roadmap/17-data-centric-compilation-and-specialization.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/17-data-centric-compilation-and-specialization.md) retains its full dated planning record.

| Earlier supporting record | Current disposition |
| --- | --- |
| [on-demand-specialization-research.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/on-demand-specialization-research.md) | Common experiment discipline and CPU scope in M17; deductive, hardware and synthesis handoffs in M43/M44/M48. Optional experiments add no release gate. |

### M18

Current owner: [Document type library, protocol grammars and gateway exchange lifecycle](../roadmap/18-document-profiles-and-gateway-exchange-lifecycle.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/18-document-profiles-and-gateway-exchange-lifecycle.md) retains its full dated planning record.

### M19

Current owner: [Geospatial types, topological compression, spatial indexing and incremental spatio-temporal queries](../roadmap/19-geospatial-and-spatio-temporal-computing.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/19-geospatial-and-spatio-temporal-computing.md) retains its full dated planning record.

### M20

Current owner: [Multi-model and multi-format foreign relations](../roadmap/20-multi-model-and-foreign-relations.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/20-multi-model-and-foreign-relations.md) retains its full dated planning record.

### M21

Current owner: [Interactive 3D worlds, game asset pipelines and simulation streaming](../roadmap/21-game-asset-pipelines-and-simulation-streaming.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/21-game-asset-pipelines-and-simulation-streaming.md) retains its full dated planning record.

### M22

Current owner: [Branches, merges and restore](../roadmap/22-branches-merges-and-restore.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/22-branches-merges-and-restore.md) retains its full dated planning record.

### M23

Current owner: [Service and SDK coverage](../roadmap/23-service-and-sdk-coverage.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/23-service-and-sdk-coverage.md) retains its full dated planning record.

### M24

Current owner: [Formal semantics and implementation correspondence](../roadmap/24-formal-semantics-and-correspondence.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/24-formal-semantics-and-correspondence.md) retains its full dated planning record.

### M25

Current owner: [Storage providers and concurrent-writer qualification](../roadmap/25-storage-providers-and-concurrency.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/25-storage-providers-and-concurrency.md) retains its full dated planning record.

| Earlier supporting record | Current disposition |
| --- | --- |
| [transit-storage-ursula-removal.md](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/transit-storage-ursula-removal.md) | Current decisions, delivery units and required acceptance consolidated into M25; superseded sequences retain their source attribution here. |

### M26

Current owner: [Replication and durable failover](../roadmap/26-replication-and-failover.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/26-replication-and-failover.md) retains its full dated planning record.

### M27

Current owner: [Operations, backup, restore and upgrades](../roadmap/27-operations-and-recovery.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/27-operations-and-recovery.md) retains its full dated planning record.

### M28

Current owner: [Clustered execution and storage-disaggregated placement](../roadmap/28-clustered-execution.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/28-clustered-execution.md) retains its full dated planning record.

### M29

Current owner: [Enterprise identity and the Control & Policy Plane](../roadmap/29-control-and-policy-plane.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/29-control-and-policy-plane.md) retains its full dated planning record.

### M30

Current owner: [Published business resources and consistent investigations](../roadmap/30-published-resources-and-investigations.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/30-published-resources-and-investigations.md) retains its full dated planning record.

### M31

Current owner: [Versioned proposals and reviewed publication](../roadmap/31-reviewed-data-collaboration.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/31-reviewed-data-collaboration.md) retains its full dated planning record.

### M32

Current owner: [Board reimplementation and data-first workbench](../roadmap/32-board-reimplementation.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/32-board-reimplementation.md) retains its full dated planning record.

### M33

Current owner: [MCP service and interactive Apps](../roadmap/33-mcp-service-and-apps.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/33-mcp-service-and-apps.md) retains its full dated planning record.

### M34

Current owner: [Reactive context, subscriptions and agent activation](../roadmap/34-reactive-context-and-agent-activation.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/34-reactive-context-and-agent-activation.md) retains its full dated planning record.

### M35

Current owner: [Recorded outbound MCP and application guidance](../roadmap/35-recorded-mcp-integrations.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/35-recorded-mcp-integrations.md) retains its full dated planning record.

### M36

Current owner: [Language-native programming model and mixed application composition](../roadmap/36-programming-model.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/36-programming-model.md) retains its full dated planning record.

### M37

Current owner: [Scientific arrays, measurements and reproducible numerical computation](../roadmap/37-scientific-arrays-and-measurements.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/37-scientific-arrays-and-measurements.md) retains its full dated planning record.

### M38

Current owner: [Video and synchronized multimodal timelines](../roadmap/38-video-and-multimodal-timelines.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/38-video-and-multimodal-timelines.md) retains its full dated planning record.

### M39

Current owner: [ML/AI features, model artifacts and reproducible experiments](../roadmap/39-ml-ai-and-experiment-provenance.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/39-ml-ai-and-experiment-provenance.md) retains its full dated planning record.

### M40

Current owner: [Robotics, industrial sensing and calibrated replay](../roadmap/40-robotics-and-sensor-replay.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/40-robotics-and-sensor-replay.md) retains its full dated planning record.

### M41

Current owner: [Software, build and deployment evidence](../roadmap/41-software-build-and-deployment-evidence.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/41-software-build-and-deployment-evidence.md) retains its full dated planning record.

### M42

Current owner: [Constrained planning and attributable optimization](../roadmap/42-constrained-planning-and-optimization.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/42-constrained-planning-and-optimization.md) retains its full dated planning record.

### M43

Current owner: [Deductive rules, Datalog fixpoints and equivalence graphs](../roadmap/43-deductive-rules-datalog-and-equivalence-graphs.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/43-deductive-rules-datalog-and-equivalence-graphs.md) retains its full dated planning record.

### M44

Current owner: [Hardware design, RTL/netlist verification and EDA evidence](../roadmap/44-hardware-design-rtl-and-eda-verification.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/44-hardware-design-rtl-and-eda-verification.md) retains its full dated planning record.

### M45

Current owner: [SQL grammar, standards comparison and dialect ergonomics](../roadmap/45-sql-grammar-and-dialect-ergonomics.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/45-sql-grammar-and-dialect-ergonomics.md) retains its full dated planning record.

### M46

Current owner: [Qualification and complete benchmarks](../roadmap/46-qualification-and-benchmarks.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/46-qualification-and-benchmarks.md) retains its full dated planning record.

### M47

Current owner: [Release distribution](../roadmap/47-releases.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/47-releases.md) retains its full dated planning record.

### M48

Current owner: [Declarative language, structural context and corpus-native synthesis research](../roadmap/48-declarative-language-context-and-synthesis.md).
[Earlier milestone source](https://github.com/spoke-sh/transit/blob/84d7d98db9f45b9f7beaa2f75c8939d7ffe61e7f/docs/roadmap/48-declarative-language-context-and-synthesis.md) retains its full dated planning record.

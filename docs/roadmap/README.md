# Roadmap

Transit milestones track delivery scope, dependencies and acceptance. Each numbered
file owns its design, executable checklists and evidence. Current capabilities
belong to the [handbook](../README.md); executed results belong to
[qualification history](../history/qualification/README.md).

`Planned` means delivery has not started; `In Progress` includes implemented work
with outstanding acceptance; `Completed` means the stated scope passed its gates.
Sequence describes delivery priorities and explicit prerequisites, not dates.
See [roadmap maintenance](AGENTS.md) for scope, forecasting and closure rules.
The [SDK roadmap](https://github.com/spoke-sh/transit-sdks/blob/main/docs/roadmap/README.md)
tracks language APIs, packages and installed consumers.

## Delivery phases

A phase closes when its milestone exits are met. Contract work may overlap when
its explicit prerequisites permit it. M48 is post-release research and does not
block the M45–M47 release gates.

| Phase | Milestones | Exit outcome |
| --- | --- | --- |
| [I: Local data and application foundations](#phase-i-local-data-and-application-foundations) | 1–13 | Declare and query local data, compose transactions and applications, and use shared clients and serving. |
| [II: Data composition, performance and interface coverage](#phase-ii-data-composition-performance-and-interface-coverage) | 14–24 | Maintain derived data and qualify local performance, richer models, branches, interfaces and formal correspondence. |
| [III: Distributed durability and operations](#phase-iii-distributed-durability-and-operations) | 25–28 | Use qualified providers, replication, recovery procedures and distributed execution. |
| [IV: Governed collaboration and Board](#phase-iv-governed-collaboration-and-board) | 29–32 | Inspect, review and publish data through shared policy and the installed Board workbench. |
| [V: Agents and mixed application composition](#phase-v-agents-and-mixed-application-composition) | 33–36 | Compose governed MCP access, reactive activation, recorded effects and complete language experiences. |
| [VI: Scientific, media and evidence workloads](#phase-vi-scientific-media-and-evidence-workloads) | 37–44 | Apply shared data and computation contracts to scientific, media, planning and verification workloads. |
| [VII: Qualification, release and subsequent research](#phase-vii-qualification-release-and-subsequent-research) | 45–48 | Qualify and distribute one revision through M45–M47; evaluate M48 research separately after release. |

## Milestone sequence

### Phase I: Local data and application foundations

| Order | Milestone | Status | Intended outcome |
| --- | --- | --- | --- |
| 1 | [Data identities, declarations and commit contracts](01-declarative-data-lifecycle.md) | Completed | Define stable data and definition identities, lifecycle operations, commit boundaries and snapshot contracts. |
| 2 | [Local durable storage, `.tseg` segments and bounded queries](02-storage-and-query-performance.md) | Completed | Provide durable local storage, bounded segment readers and recoverable publication across the supported data owners. |
| 3 | [Executable data lifecycles and live storage/SQL cutover](03-live-storage-and-sql-cutover.md) | In Progress | Run installed data lifecycles, automatic maintenance and SQL through one recoverable server with bounded resources. |
| 4 | [SQL statement results and client consumption](04-statement-results-and-consumption.md) | Completed | Deliver typed statement outcomes and complete result sets through a shared, bounded client lifecycle. |
| 5 | [Transactions, consistent snapshots and atomic composition](05-transactions-and-atomic-composition.md) | Completed | Compose the selected local multi-Table transaction profile with common snapshots, savepoints and original decision recovery. |
| 6 | [Declarative streams, queues and durable runtime architecture](06-streams-queues-and-durable-runtime.md) | In Progress | Run declarative Streams, Queues and transactional Station behaviors over database primitives independent of actor turns. |
| 7 | [Logical document storage, `.tseg` trees and Station decoupling](07-document-storage-and-station-decoupling.md) | In Progress | Give Documents direct storage, lifecycle and transaction owners, then replace their Station persistence path. |
| 8 | [Gateway architecture, sans-I/O wire protocols and direct-plane ingress](08-gateway-architecture-and-protocol-ingress.md) | In Progress | Provide shared protocol ingress with bounded connection work, inherited deadlines and measured local and remote execution. |
| 9 | [Shared client runtime and native bindings](09-client-foundation-and-language-apis.md) | In Progress | Expose bounded data and SQL operations through shared Zig clients and a Station-independent ABI and port, preserving original outcomes across caller loss. |
| 10 | [Standards, collations and historical catalogs](10-standards-and-catalogs.md) | In Progress | Preserve type, collation, constraint and historical catalog interpretation across supported callers. |
| 11 | [Indexing model, access paths and online maintenance](11-indexing-and-access-paths.md) | Planned | Declare and maintain snapshot-correct indexes, online builds and index-backed constraints. |
| 12 | [Compiler and runtime integration](12-application-modules-compilation-and-testing.md) | In Progress | Execute, migrate and test transitc-generated programs through compatible ordinary Transit runtime contracts. |
| 13 | [Declarative serving and reactive dataflows](13-declarative-serving-and-reactive-dataflows.md) | In Progress | Publish Station-independent typed APIs and reactive observations through the shared server for browser and REPL clients. |

### Phase II: Data composition, performance and interface coverage

| Order | Milestone | Status | Intended outcome |
| --- | --- | --- | --- |
| 14 | [Managed computations and WAL-activated dataflows](14-sql-and-dataflows.md) | In Progress | Publish and activate managed computations, consume complete changes and recover attributable finite and incremental results. |
| 15 | [Data structures, query optimization and runtime performance](15-data-structures-and-performance.md) | In Progress | Meet reviewed local workload budgets through measured storage, query and runtime improvements. |
| 16 | [First-class strings, perfect hashing and vectorized search execution](16-vectorized-strings-and-search.md) | In Progress | Deliver first-class strings, safe lookup and snapshot-bound lexical, vector and hybrid search. |
| 17 | [Data-centric pipeline fusion, AOT query compilation and adaptive specialization](17-data-centric-compilation-and-specialization.md) | Planned | Qualify compiled and specialized query execution against vectorized baselines, including its compilation and activation cost. |
| 18 | [Document type library, protocol grammars and gateway exchange lifecycle](18-document-profiles-and-gateway-exchange-lifecycle.md) | In Progress | Interpret Document formats and protocol exchanges through shared profiles, bounded readers and publication ownership. |
| 19 | [Geospatial types, topological compression, spatial indexing and incremental spatio-temporal queries](19-geospatial-and-spatio-temporal-computing.md) | In Progress | Store and query spatial, volumetric and temporal data with explicit reference systems, numerical rules and sound pruning. |
| 20 | [Multi-model and multi-format foreign relations](20-multi-model-and-foreign-relations.md) | Planned | Compose native and foreign models through typed relations, bounded ingestion and attributable query results. |
| 21 | [Interactive 3D worlds, game asset pipelines and simulation streaming](21-game-asset-pipelines-and-simulation-streaming.md) | Planned | Cook and stream versioned game assets and simulation data through bounded, recoverable computation. |
| 22 | [Branches, merges and restore](22-branches-merges-and-restore.md) | In Progress | Create, inspect, merge and restore branches without changing original identities or bypassing current policy. |
| 23 | [Service and SDK coverage](23-service-and-sdk-coverage.md) | In Progress | Qualify the declared service, language and platform matrix over shared client and runtime semantics. |
| 24 | [Formal semantics and implementation correspondence](24-formal-semantics-and-correspondence.md) | In Progress | Connect selected formal models and algebraic laws to executable implementation evidence and explicit limits. |

### Phase III: Distributed durability and operations

| Order | Milestone | Status | Intended outcome |
| --- | --- | --- | --- |
| 25 | [Storage providers and concurrent-writer qualification](25-storage-providers-and-concurrency.md) | In Progress | Qualify real storage providers, durable tiering and concurrent writers under declared failure assumptions. |
| 26 | [Replication and durable failover](26-replication-and-failover.md) | Planned | Replicate complete durable history and objects, fence writers and recover through safe failover. |
| 27 | [Operations, backup, restore and upgrades](27-operations-and-recovery.md) | Planned | Operate, back up, restore and upgrade installations with verified authority and recovery evidence. |
| 28 | [Clustered execution and storage-disaggregated placement](28-clustered-execution.md) | Planned | Place and move execution safely, then qualify distributed computation over the established durability owners. |

### Phase IV: Governed collaboration and Board

| Order | Milestone | Status | Intended outcome |
| --- | --- | --- | --- |
| 29 | [Enterprise identity and the Control & Policy Plane](29-control-and-policy-plane.md) | In Progress | Enforce shared identity, policy, disclosure and resource controls through public operations. |
| 30 | [Published business resources and consistent investigations](30-published-resources-and-investigations.md) | In Progress | Publish attributable resources and investigations with governed discovery, evidence and lifecycle inspection. |
| 31 | [Versioned proposals and reviewed publication](31-reviewed-data-collaboration.md) | Planned | Review and conditionally publish proposed data changes against an exact prior basis. |
| 32 | [Board reimplementation and data-first workbench](32-board-reimplementation.md) | In Progress | Deliver the installed Board workbench over shared public data, query and policy operations. |

### Phase V: Agents and mixed application composition

| Order | Milestone | Status | Intended outcome |
| --- | --- | --- | --- |
| 33 | [MCP service and interactive Apps](33-mcp-service-and-apps.md) | Planned | Expose governed Transit capabilities through MCP services and application integrations. |
| 34 | [Reactive context, subscriptions and agent activation](34-reactive-context-and-agent-activation.md) | Planned | Activate application reasoning from qualified reactive context while preserving source attribution and current rights. |
| 35 | [Recorded outbound MCP and application guidance](35-recorded-mcp-integrations.md) | Planned | Record authorized outbound MCP intents and outcomes without redispatch during replay. |
| 36 | [Language-native programming model and mixed application composition](36-programming-model.md) | Planned | Qualify complete direct, Station and mixed application experiences in the claimed languages. |

### Phase VI: Scientific, media and evidence workloads

| Order | Milestone | Status | Intended outcome |
| --- | --- | --- | --- |
| 37 | [Scientific arrays, measurements and reproducible numerical computation](37-scientific-arrays-and-measurements.md) | Planned | Represent calibrated scientific measurements and arrays with explicit axes, units, quality and numerical error. |
| 38 | [Video and synchronized multimodal timelines](38-video-and-multimodal-timelines.md) | Planned | Inspect synchronized video and multimodal timelines with bounded disclosure and exact source attribution. |
| 39 | [ML/AI features, model artifacts and reproducible experiments](39-ml-ai-and-experiment-provenance.md) | Planned | Retain exact model, input, experiment and evaluation provenance through controlled publication. |
| 40 | [Robotics, industrial sensing and calibrated replay](40-robotics-and-sensor-replay.md) | Planned | Replay synchronized robotics and sensor evidence without repeating physical effects. |
| 41 | [Software, build and deployment evidence](41-software-build-and-deployment-evidence.md) | Planned | Trace source, build and deployment evidence through shared versioned resources and explicit Platform handoffs. |
| 42 | [Constrained planning and attributable optimization](42-constrained-planning-and-optimization.md) | Planned | Produce inspectable planning and optimization outcomes with explicit constraints, bounds and uncertainty. |
| 43 | [Deductive rules, Datalog fixpoints and equivalence graphs](43-deductive-rules-datalog-and-equivalence-graphs.md) | Planned | Evaluate stratified deductive rules and equivalence graphs with bounded progress and derivation evidence. |
| 44 | [Hardware design, RTL/netlist verification and EDA evidence](44-hardware-design-rtl-and-eda-verification.md) | Planned | Capture and verify hardware design, RTL and EDA evidence independently of external tool execution. |

### Phase VII: Qualification, release and subsequent research

| Order | Milestone | Status | Intended outcome |
| --- | --- | --- | --- |
| 45 | [SQL grammar, standards comparison and dialect ergonomics](45-sql-grammar-and-dialect-ergonomics.md) | Planned | Audit and harmonize SQL and deductive grammar, dialect ergonomics and executable capability evidence. |
| 46 | [Qualification and complete benchmarks](46-qualification-and-benchmarks.md) | Planned | Qualify the combined workload, failure and performance matrix at one committed revision. |
| 47 | [Release distribution](47-releases.md) | In Progress | Distribute immutable verified artifacts with matching documentation and runnable installed onboarding. |
| 48 | [Declarative language, structural context and corpus-native synthesis research](48-declarative-language-context-and-synthesis.md) | Planned | Evaluate declarative language, structural context and synthesis hypotheses through bounded, reproducible experiments. |

[Earlier sequence reviews and scope decisions](../history/roadmap.md) preserve
their original sources. They do not replace the current milestone checklists.

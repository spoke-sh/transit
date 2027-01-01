set shell := ["bash", "-euo", "pipefail", "-c"]

set working-directory := ".."

[default]
_default:
    @just --list test

# Exact spatial predicates, validity and reference bytes against independent rational oracles.
spatial:
    zig build test-spatial

# Verified segment metadata/page ranges and the disk-backed direct Table reader.
storage-segments:
    cd packages/zig/transit-fuze && zig build test -Dtest-filter=TSeg -Dtest-filter="column" -Dtest-filter="bound borrowing" --summary all
    cd packages/zig/transit-storage && zig build test -Dtest-filter="Table segment ranges" --summary all

# Signed object operations and transport faults against the pinned real MinIO.
s3:
    zig build test-s3 -Doptimize=ReleaseSafe

# Real process death at WAL append/fence/trim and object publication boundaries.
local-storage-faults:
    zig build test-local-storage-faults -Doptimize=ReleaseSafe

# Compare file synchronization paths on an existing local mount.
[positional-arguments]
storage-sync *args:
    python3 -B tests/runner/launch.py tests/performance/storage/sync_control.py "$@"

# Paired disk owner measurements; explicit output, raw samples and value oracles.
[positional-arguments]
[script]
storage-benchmark *args:
    #!/usr/bin/env bash
    set -euo pipefail
    zig build storage-benchmark -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/performance/storage/storage_benchmark.py zig-out/bin/transit-storage-benchmark "$@"

# Signed Stream/Queue call budgets and independent retained readback after restart.
[positional-arguments]
[script]
log-runtime-baseline *args:
    #!/usr/bin/env bash
    set -euo pipefail
    zig build test-log-runtime-baseline -Doptimize=ReleaseSafe -- "$@"

# Private detached behavior over native-guarded standard transactions.
station-transaction:
    zig build test-station-transaction -Doptimize=ReleaseSafe

# Matched 128-byte handler workload; writes safe evidence to a fresh directory.
station-transaction-baseline output:
    TRANSIT_STATION_TRANSACTION_BASELINE={{quote(output)}} zig build test-station-transaction -Doptimize=ReleaseSafe

# Actual GenServer handler state/output commits, with independent restart readback.
[positional-arguments]
[script]
station-turn-baseline *args:
    #!/usr/bin/env bash
    set -euo pipefail
    zig build test-station-turn-baseline -Doptimize=ReleaseSafe -- "$@"

# Matched WAL/bulk ingestion, native turn commit and independent reopen readback.
[positional-arguments]
[script]
storage-ingest-benchmark *args:
    #!/usr/bin/env bash
    set -euo pipefail
    zig build storage-benchmark -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/performance/storage/storage_ingest_benchmark.py zig-out/bin/transit-storage-benchmark "$@"

# Table/native growth with 16 KiB values and a hard process memory ceiling.
[positional-arguments]
[script]
storage-growth *args:
    #!/usr/bin/env bash
    set -euo pipefail
    zig build storage-benchmark -Doptimize=ReleaseSafe -Dstorage-benchmark-body-bytes=16384 --prefix .cache/storage-growth
    python3 -B tests/runner/launch.py tests/storage/local/storage_growth.py .cache/storage-growth/bin/transit-storage-benchmark "$@"

# Accepted Table archives, retained reads, current authority and interrupted trim.
table-archives:
    cd packages/zig/transit-storage && zig build test -Dtest-filter="Table archive" -Dtest-filter="Table recovery rejects archive" -Dtest-filter="Table admitted work survives" --summary all
    cd packages/zig/transit-backend-local && zig build test -Dtest-filter="direct Table archive" -Dtest-filter="direct data acceptance" --summary all
    just test::local-storage-faults

# Accepted bounded restart baselines, original evidence and publication crashes.
table-checkpoints:
    cd packages/zig/transit-storage && zig build test -Dtest-filter="Table recovery checkpoint" -Dtest-filter="Table admitted work survives" -Dtest-filter="Table history floor" -Dtest-filter="Table compact evidence" -Dtest-filter="Table storage walk" -Dtest-filter="Table retained root enumeration" --summary all
    cd packages/zig/transit-backend-local && zig build test -Dtest-filter="direct Table archive" --summary all
    just test::local-storage-faults

# Explicit private allocation ceilings across Table mutation/maintenance builders.
table-build-memory:
    cd packages/zig/transit-fuze && zig build test -Dtest-filter="memory budget" --summary all
    cd packages/zig/transit-storage && zig build test -Dtest-filter="Table build memory" -Dtest-filter="frozen SQL" -Dtest-filter="Table ALTER" -Dtest-filter="Table definition acceptance makes" -Dtest-filter="Table admitted work survives" --summary all
    just test::local-storage-faults

# Bounded live-row segment consolidation and exact retained roots after restart.
table-compaction:
    cd packages/zig/transit-storage && zig build test -Dtest-filter="Table compaction" -Dtest-filter="Table segment ranges" -Dtest-filter="Table index batches" --summary all
    cd packages/zig/transit-backend-local && zig build test -Dtest-filter="direct Table archive" --summary all
    just test::local-storage-faults

# Real process death during native object deletion and allocation FIFO progress.
local-native-collection:
    zig build test-local-native
    zig build test-local-native-collection-faults -Doptimize=ReleaseSafe

# Disk owner error propagation with real partial writes and injected syscall failures.
storage-io-faults:
    cd packages/zig/transit-storage && zig build test -Dtest-filter="disk space errors" -Dtest-filter="disk sync errors" -Dtest-filter="disk recovery syncs complete" -Dtest-filter="disk opening syncs observed metadata" -Dtest-filter="object write errors" -Dtest-filter="object publication" -Dtest-filter="immutable object batch" -Dtest-filter="overlapping immutable" --summary all

# Full-key pages, retained intervals, collation order, signing and owned decoding.
storage-key-ranges:
    cd packages/zig/transit-storage && zig build test -Dtest-filter="ordered full key" -Dtest-filter="Table index batches" -Dtest-filter="retained Table key ranges" -Dtest-filter="Table recovery" -Dtest-filter="Table segment ranges" --summary all
    cd packages/zig/transit-catalog && zig build test -Dtest-filter="retained key range" -Dtest-filter="retained reader binds" --summary all

# Finite count intervals, same-pin scan controls and post-compute disclosure.
table-count-ranges:
    cd packages/zig/transit-query-direct && zig build test -Dtest-filter="count range" --summary all
    just test::direct-table-service count-ranges

# Projected segment pages, retained wire cursors and finite signed SQL reads.
table-projection:
    cd packages/zig/transit-fuze && zig build test -Dtest-filter="Table projection" --summary all
    cd packages/zig/transit-storage && zig build test -Dtest-filter="projected Table snapshots" --summary all
    cd packages/zig/transit-catalog && zig build test -Dtest-filter="retained column scan" -Dtest-filter="retained reader binds" --summary all
    just test::direct-table-service projection

# Encoded decisions, retained visibility, empty coverage and owned output.
table-filtering:
    cd packages/zig/transit-fuze && zig build test -Dtest-filter="TSeg" --summary all
    cd packages/zig/transit-storage && zig build test -Dtest-filter="filtered Table" -Dtest-filter="projected Table snapshots" --summary all
    cd packages/zig/transit-catalog && zig build test -Dtest-filter="retained filter" -Dtest-filter="retained reader" --summary all
    just test::direct-table-service projection

# Independent provider stalls, exact publication races and current revocation.
node-concurrency:
    zig build test-node-concurrency -Doptimize=ReleaseSafe

# Real local native node and signed caller faults, with no external store.
local-native-service:
    zig build test-local-native-service

# Real local owner reopen after physical disk sync outcomes are lost.
local-owner-recovery:
    zig build test-local-owner-recovery -Doptimize=ReleaseSafe

# Authenticated standalone payload bytes, recovery and native maintenance.
local-payload-service:
    zig build test-local-payload-service -Doptimize=ReleaseSafe

# Verify direct catalog lifecycle against signed native registration and policy.
local-catalog:
    zig build test-local-catalog -Doptimize=ReleaseSafe

# Local and Compose SQL, configurable tier limits, eviction and MinIO recovery (Linux/Docker).
server-object-tier:
    nix develop .#release-checks --command zig build test-server-object-tier -Doptimize=ReleaseSafe -Dtarget=$(uname -m)-linux-musl

# Real Table/KV/Stream/Queue transaction recovery after MinIO eviction.
tier-mixed-transaction:
    python3 -B tests/runner/launch.py tests/storage/providers/tier_mixed_transaction.py

# Real MinIO retained-graph traversal, collection, cold reopen and original outcomes.
tier-data-collection:
    zig build test-tier-data-collection -Doptimize=ReleaseSafe

# Explicit Table expiry, retained snapshots and original receipts after collection.
local-data-collection:
    zig build test-local-data-collection
    zig build test-local-data-collection-faults -Doptimize=ReleaseSafe

# Real direct Table HTTP owner, typed caller, disk restart and uncertain replies.
[positional-arguments]
direct-table-service *args:
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ $# -eq 1 && ( $1 == token-decisions || $1 == token-capacity || $1 == token-retention || $1 == token-contention || $1 == append-interruption ) ]]; then
        exec zig build "test-direct-$1" -Doptimize=ReleaseSafe
    fi
    zig build test-direct-table-service -Doptimize=ReleaseSafe -- "$@"
    if [[ $# -eq 0 ]]; then
        zig build test-direct-token-contention -Doptimize=ReleaseSafe
        zig build test-direct-append-interruption -Doptimize=ReleaseSafe
        zig build test-direct-token-retention -Doptimize=ReleaseSafe
        zig build test-direct-token-capacity -Doptimize=ReleaseSafe
        zig build test-direct-token-decisions -Doptimize=ReleaseSafe
    fi

# Automatic Table flushing on physical disk, with original and new retained cuts.
direct-table-maintenance:
    zig build test-direct-table-maintenance -Doptimize=ReleaseSafe

# Focused shared host preparation, saved work and explicit direct operations.
direct-table-callers:
    zig build test-direct-table-callers -Doptimize=ReleaseSafe

direct-catalog-abi:
    zig build test-direct-catalog-abi -Doptimize=ReleaseSafe

direct-dependencies:
    zig build test-direct-dependencies -Doptimize=ReleaseSafe
    just test::direct-table-service dependency-growth

direct-named-resources:
    zig build test-direct-named-resources -Doptimize=ReleaseSafe
    just test::direct-table-service resource-growth

direct-kv:
    zig build test-direct-kv -Doptimize=ReleaseSafe

# Table/KV private writes and one decision across lost replies and replacement.
direct-state-transaction:
    zig build test-direct-state-transaction -Doptimize=ReleaseSafe

# State, append, Queue ACK and Stream offset share one recoverable decision.
direct-mixed-transaction:
    zig build test-direct-mixed-transaction -Doptimize=ReleaseSafe

# Stream/Queue declaration tokens retain exact bodies through lost replies.
direct-log-token:
    zig build test-direct-table-service -Doptimize=ReleaseSafe -- log-token

# Stream/Queue workload tokens settle only original native outcomes after replacement.
direct-workload-token:
    zig build test-direct-table-service -Doptimize=ReleaseSafe -- workload-token

# Original payload/consume/claim results resume across lost replies and replacement.
direct-workload-result:
    zig build test-direct-table-service -Doptimize=ReleaseSafe -- workload-result

# Queue source archive and destination append share one recoverable decision.
direct-queue-transfer:
    zig build test-direct-table-service -Doptimize=ReleaseSafe -- queue-transfer

# Configured native maintenance recovers one protected DLQ transaction.
direct-automatic-queue-transfer:
    zig build test-direct-table-service -Doptimize=ReleaseSafe -- automatic-queue-transfer

# Public retained direct Table capture with independent native progress and restart.
direct-captured-query *args:
    zig build test-direct-captured-query -Doptimize=ReleaseSafe -- {{args}}

# Prepared direct Table refresh, native selection, node restart and fresh output.
direct-follow-query:
    zig build test-direct-captured-query -Doptimize=ReleaseSafe -- --follow-only

# Separate named publication, caller grants and explicit direct Table activation.
direct-named-query:
    zig build test-direct-captured-query -Doptimize=ReleaseSafe -- --named-only

# Atomic native block roots, retained bytes and current authority through faults.
native-blocks:
    zig build test-native-blocks -Doptimize=ReleaseSafe

# Independent pinned database clients, TLS/authentication and prepared cycles.
sql-wire-reference:
    nix develop .#sql-wire --command python3 -B tests/runner/launch.py tests/interfaces/sql_wire/reference.py

sql-wire-tls:
    nix develop .#sql-wire --command bash -euc 'cd packages/zig/transit-tls-server; zig build test probe --prefix ../../../zig-out/sql-wire-tls'
    nix develop .#sql-wire --command python3 -B tests/runner/launch.py tests/interfaces/sql_wire/tls.py zig-out/sql-wire-tls/bin/transit-tls-server-probe

# Shared byte/credential primitives; independent Python oracle and Zig owners.
sql-wire-contracts:
    python3 -B tests/runner/launch.py tests/interfaces/sql_wire/contracts.py
    cd packages/zig/transit-sql-results && zig build test
    cd packages/zig/transit-sql-protocol && zig build test
    cd packages/zig/transit-sql-client && zig build test
    cd packages/zig/transit-sql && zig build test
    cd packages/zig/transit-sql-service && zig build test
    cd packages/zig/transit-sql-host && zig build test
    cd packages/zig/transit-postgres && zig build test
    cd packages/zig/transit-mysql && zig build test

# Catalog-owned SQL recovery, exact Table outcomes and fenced replacement.
sql-gateway:
    zig build test-sql-gateway -Doptimize=ReleaseSafe

# Independent HTTPS/SCRAM sessions, logical values and token recovery.
sql-sessions:
    nix develop .#sql-wire --command zig build test-sql-wire-gateway -Doptimize=ReleaseSafe -- sessions
    nix develop .#sql-wire --command zig build test-sql-table-decisions -Doptimize=ReleaseSafe
    nix develop .#sql-wire --command zig build test-sql-truncate -Doptimize=ReleaseSafe

# Installed CHECK enforcement, staged foreign keys and original DDL recovery.
sql-history:
    nix develop .#sql-wire --command zig build test-sql-wire-gateway -Doptimize=ReleaseSafe -- sessions-history

sql-integrity:
    nix develop .#sql-wire --command zig build test-sql-wire-gateway -Doptimize=ReleaseSafe -- sessions-integrity

# Native, PostgreSQL and MySQL declarations, metadata and original token recovery.
sql-log-declarations:
    nix develop .#sql-wire --command zig build test-sql-wire-gateway -Doptimize=ReleaseSafe -- sessions-log

# Installed common cuts, private statements, decisions and Table outbox histories.
sql-transactions:
    nix develop .#sql-wire --command zig build test-sql-wire-gateway -Doptimize=ReleaseSafe -- transactions

sql-wire-gateway:
    zig build test-sql-wire-encoding -Doptimize=ReleaseSafe
    nix develop .#sql-wire --command zig build test-sql-wire-gateway -Doptimize=ReleaseSafe

# Typed metadata and exact scalar values through independent prepared drivers.
sql-wire-types:
    nix develop .#sql-wire --command zig build test-sql-wire-gateway -Doptimize=ReleaseSafe -- types

# Framed row costs without TLS/native/storage work; also runs before the gateway proof.
sql-wire-encoding:
    zig build test-sql-wire-encoding -Doptimize=ReleaseSafe

# Shared-client allocations across independent Unix, HTTP and TLS peers.
sql-result-allocations:
    zig build test-sql-result-allocations -Doptimize=ReleaseSafe

sql-wire-placement profile:
    nix develop .#sql-wire --command zig build test-sql-wire-placement -Doptimize=ReleaseSafe -Dsql-wire-placement={{quote(profile)}}

# Independent HTTP/TLS peers; exact single sends, bounded capture and failure.
tls-alpn:
    zig build test-tls-alpn

grpc-libraries:
    cd third_party/zig-libs && zig build test-rpc

grpc-transport:
    zig build test-grpc-transport

grpc-server:
    nix develop .#flight --command zig build test-grpc-server

grpc-worker:
    zig build test-grpc-worker

http-transport:
    zig build test-http-transport

# Already sealed finite HTTP handoff, owned captures and guarded raw readers.
source-capture:
    cd packages/zig/transit-source-import && zig build test
    cd packages/zig/transit-source-import && zig build process-fixture
    python3 -B tests/runner/launch.py tests/catalog/source_capture_process.py packages/zig/transit-source-import/zig-out/bin/transit-source-capture-fixture
    zig build transit -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/catalog/source_capture_process.py packages/zig/transit-source-import/zig-out/bin/transit-source-capture-transactional-fixture --server zig-out/bin/transit --artifact .cache/verification/source-capture/transactional-process.json

# Offline records/recovery only; no installed worker or storage qualification.
exchange-transactional:
    python3 -B packages/zig/transit-exchange/src/transactional/fixtures.py
    cd packages/zig/transit-exchange && zig build test-transactional

# Private direct-data capture, current rights, local disk and recovery roots.
exchange-storage:
    cd packages/zig/transit-exchange && zig build test-storage
    zig build test-exchange-storage -Doptimize=ReleaseSafe

# Actual finite worker with disk capture, lost receipts and killed executor.
http-worker:
    zig build test-http-worker

# Compile application/probe entry points independently of fast library tests.
build:
    zig build test-build

# Replay saved regressions and deterministic generated authority schedules.
properties *args:
    zig build test-properties -- {{args}}

# Seeded multi-process delivery, live/cold correspondence and bounded progress.
simulation *args:
    zig build test-simulation -- {{args}}

# Committed HEAD only: qualify delivery oracles against compiling core mutants.
simulation-mutations:
    python3 -B tests/runner/launch.py tests/verification/mutations/mutations.py --simulation

# Small saved storage fault regression corpus.
resource-simulation-smoke:
    zig build test-resource-simulation -- --smoke

# Compiling core mutations for atomic resource/input publication.
resource-simulation-mutations:
    python3 -B tests/runner/launch.py tests/verification/mutations/mutations.py --resource

# Numbered page/journal faults, captured roots and checkpoint recovery.
resource-simulation *args:
    zig build test-resource-simulation -- {{args}}


# Run finite codec regressions; optional Zig fuzz iteration budget.
codecs *args:
    zig build test-codecs {{args}}

# Finite offered-load, control latency and state-drain measurements (owned storage).
growing-load *args:
    zig build test-growing-load -Doptimize=ReleaseSafe -- {{args}}

# Repeated single-authority growth/load matrix with an owned S3-compatible tier.
scale *args:
    zig build test-scale -- {{args}}

# Bounded formal exploration and negative controls; tools use the locked nixpkgs.
model *args:
    nix shell --inputs-from . nixpkgs#tlaplus --command zig build test-model -- {{args}}

# Local WAL durability ordering, bounded exhaustive safety and six negative controls.
wal-model *args:
    nix shell --inputs-from . nixpkgs#tlaplus --command python3 -B tests/runner/launch.py tests/verification/models/wal_model.py {{args}}

# Immutable content/checksum names, descriptor publication and five sync controls.
object-publication-model *args:
    nix shell --inputs-from . nixpkgs#tlaplus --command python3 -B tests/runner/launch.py tests/verification/models/object_publication_model.py {{args}}

# One original transaction decision, bounded safety and six negative controls.
transaction-decision-model *args:
    nix shell --inputs-from . nixpkgs#tlaplus --command zig build test-transaction-decision-model -- {{args}}

# Common cuts, whole-Table OCC, private rollback and common-decision visibility.
table-transaction-model *args:
    nix shell --inputs-from . nixpkgs#tlaplus --command python3 -B tests/runner/launch.py tests/verification/models/table_transaction_model.py {{args}}

# Catalog transaction workspace admission, common-cut epoch fence and two-phase private statements.
transaction-workspace-model *args:
    nix shell --inputs-from . nixpkgs#tlaplus --command zig build test-transaction-workspace-model -- {{args}}

# Storage archive, compaction, checkpoint, snapshot pins, workspace roots and two-phase GC.
storage-lifecycle-model *args:
    nix shell --inputs-from . nixpkgs#tlaplus --command zig build test-storage-lifecycle-model -- {{args}}

# Resident table owner, incremental recoverSince, transaction owner isolation and ReadCache pins.
resident-owner-cache-model *args:
    nix shell --inputs-from . nixpkgs#tlaplus --command zig build test-resident-owner-cache-model -- {{args}}

# QueuePartition .tack Roaring states, key_fifo, lease fencing, 3-primitive turn commit and Zig replay.
queue-lease-transaction-model *args:
    nix shell --inputs-from . nixpkgs#tlaplus --command zig build test-queue-lease-transaction-model -- {{args}}

# Durable write lifecycle/token models and selected production Table trace replay.
write-lifecycle-model *args:
    nix shell --inputs-from . nixpkgs#tlaplus --command zig build test-write-lifecycle-model -- {{args}}

# Finite editor model, every exported edge replayed against production Zig,
# removed-guard controls and borrower release under explicit fairness.
console-model *args:
    nix shell --inputs-from . nixpkgs#tlaplus --command zig build test-console-model -- {{args}}

# Finite Board ownership graphs, complete TypeScript replay and guard controls.
board-model *args:
    nix shell --inputs-from . nixpkgs#tlaplus --command python3 -B tests/runner/launch.py tests/verification/models/board_model.py {{args}}

# Finite SQL result progress/retry/disclosure models and production Progress replay.
statement-result-model *args:
    nix shell --inputs-from . nixpkgs#tlaplus --command zig build test-statement-result-model -- {{args}}

# Bounded TLC safety check of the growing result delivery/credit model. Type
# and safety invariants only; no guard mutants or Zig trace replay yet, unlike
# `model` above.
model-delivery:
    nix shell --inputs-from . nixpkgs#tlaplus --command tlc -workers 1 -seed 1 -fp 0 \
        -config tests/verification/models/Delivery.cfg tests/verification/models/Delivery.tla

# Committed HEAD only: omit selected real guards in isolated clones.
mutations:
    python3 -B tests/runner/launch.py tests/verification/mutations/mutations.py

# Qualify finite IPC schemas/values against an independent Arrow reader.
arrow:
    zig build test-arrow

# Prove the generated C ABI and exact retry after a foreign host exits.
client-abi:
    zig build test-client-abi

# Keep Debug Station callers and a ReleaseSafe disk-backed authority, matching
# the SDK query profile without changing the finite progress deadlines.
station:
    zig build test-native-client-fixture test-operation-fixture example-station-ledger
    zig build transit test-server-fault-fixture -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/runtime/station/station.py zig-out/bin/transit zig-out/tests/native-client-fixture zig-out/bin/example-station-ledger zig-out/tests/operation-fixture zig-out/tests/transit-server-fault-fixture

# Check each library using its own declared dependencies.
packages:
    cd packages/zig/transit-bitmap && zig build test
    cd packages/zig/transit-memory && zig build test
    cd packages/zig/transit-io && zig build test
    cd packages/zig/transit-config && zig build test
    cd packages/zig/transit-flight && zig build test
    cd packages/zig/transit-station-flight && zig build test
    cd packages/zig/transit-serving-http && zig build test
    cd packages/zig/transit-http && zig build test
    cd packages/zig/transit-http-server && zig build test
    cd packages/zig/transit-station-app && zig build test
    cd packages/zig/transit-serving && zig build test
    cd packages/zig/transit-document && zig build test
    cd packages/zig/transit-document-profiles && zig build test
    cd packages/zig/transit-station-document && zig build test
    cd packages/zig/transit-station-grpc && zig build test
    cd packages/zig/transit-grpc && zig build test
    cd packages/zig/transit-tls && zig build test
    cd packages/zig/transit-tls-server && zig build test
    cd packages/zig/transit-sql-results && zig build test
    cd packages/zig/transit-sql-protocol && zig build test
    cd packages/zig/transit-sql-client && zig build test
    cd packages/zig/transit-sql && zig build test
    cd packages/zig/transit-sql-service && zig build test
    cd packages/zig/transit-sql-host && zig build test
    cd packages/zig/transit-postgres && zig build test
    cd packages/zig/transit-mysql && zig build test
    cd packages/zig/transit-station-bindings && zig build test
    cd packages/zig/transit-exchange && zig build test
    cd packages/zig/transit-station-http && zig build test
    cd packages/zig/transit-source-import && zig build test
    cd packages/zig/transit-query-direct && zig build test
    cd packages/zig/transit-query && zig build test
    cd packages/zig/transit-catalog && zig build test
    cd packages/zig/transit-data-client && zig build test
    cd packages/zig/transit-station && zig build test
    cd packages/zig/transit-storage && zig build test
    cd packages/zig/transit-spatial && zig build test
    cd packages/zig/transit-sql-frontend && zig build test
    cd packages/zig/transit-test-protocol && zig build test
    cd packages/zig/transit-test && zig build test
    cd packages/zig/transit-fuze && zig build test
    cd packages/zig/transit-observability && zig build test
    cd packages/zig/telemetry && zig build test
    cd packages/zig/transit-board-api && zig build test
    cd packages/zig/transit-protocol && zig build test
    cd packages/zig/transit-core && zig build test
    cd packages/zig/transit-backend-local && zig build test
    cd packages/zig/transit-client && zig build test
    cd packages/zig/transit-runtime-substrate && zig build test

# Compile each manifest independently; optional bounded parallelism (1..4).
[positional-arguments]
packages-build jobs="2":
    python3 -B tests/runner/packages.py --jobs "$1"

# Run the upstream compute tests absent from the root library suite.
compute:
    cd packages/zig/transit-fuze && zig build test-compute

# Run isolated native disk recovery tests, including SIGKILL and restart.
storage:
    zig build test-storage

# Exercise signed HTTP ingress and worker recovery against isolated the native disk owner.
service:
    zig build test-service

# Signed policy staging, current checks and restart against the native disk owner.
authorization:
    zig build test-native-authority-fixture test-native-client-fixture
    python3 -B tests/runner/launch.py tests/catalog/authorization/authorization_native.py zig-out/tests/native-authority-fixture zig-out/tests/native-client-fixture --report .cache/verification/authorization-native.json

# Public administration CLI and neutral C/host lifecycle, with disk restart.
authorization-cli:
    zig build test-operation-fixture test-native-authority-fixture test-native-client-fixture transit client-abi transit-client-host
    python3 -B tests/runner/launch.py tests/interfaces/cli/authorization_cli.py zig-out/tests/native-authority-fixture zig-out/tests/native-client-fixture zig-out/bin/transit zig-out/lib/libtransit_client.so zig-out/bin/transit-client-host --report .cache/verification/authorization-cli.json

# Current Table roles, SQL defaults, filtered metadata and retained-cut denial.
authorization-tables:
    just test::direct-table-service authorization

# Restricted serving snapshots and exact control recovery under current roles.
authorization-serving:
    zig build test-native-authority-fixture test-native-client-fixture transit-station-host serving-example -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/interfaces/http/authorization_serving.py zig-out/tests/native-authority-fixture zig-out/tests/native-client-fixture zig-out/bin/transit-station-host zig-out/bin/transit-serving-example --report .cache/verification/authorization-serving.json

# Exercise independent Zig callers against the same generic authority.
callers:
    zig build test-callers

# Linux/Docker: fill an owned ext4 image while keeping a physical control reserve.
capacity:
    zig build capacity-proof
    nix shell --inputs-from . nixpkgs#e2fsprogs nixpkgs#util-linux nixpkgs#bash --command python3 -B tests/runner/launch.py tests/storage/retention/capacity.py zig-out/bin/transit-capacity-proof

# Linux/Docker: retain growing pages/backlog through real ENOSPC and reserve use.
growing-capacity:
    zig build growing-capacity-proof -Doptimize=ReleaseSafe
    nix shell --inputs-from . nixpkgs#e2fsprogs nixpkgs#util-linux nixpkgs#bash --command python3 -B tests/runner/launch.py tests/storage/retention/capacity.py zig-out/bin/transit-growing-capacity-proof

# Exercise bounded discovery and retained inspection through the public client.
inspection:
    zig build test-inspection

# Prove authorized state reads and atomic KV commits through the public service.
state:
    zig build test-state

# Prove v1 authority publication with retained views/receipts and disk restart.
growing *args:
    zig build test-growing -- {{args}}

# Exercise the explicit v1 node/client profile with optimized safety checks on one CPU.
growing-service:
    zig build test-growing-service -Doptimize=ReleaseSafe

# Read-only retained startup through owned provider connection/availability faults.
node-recovery:
    zig build test-node-recovery -Doptimize=ReleaseSafe

# Focus service/Station quota refusal and reserved control progress after restart.
growing-quota:
    zig build test-growing-quota

# Focus incremental Arrow capture and disk recovery with optimized safety checks.
[positional-arguments]
query *args:
    zig build test-query -Doptimize=ReleaseSafe -- "$@"

# Run the same growing service/fault corpus with optimized safety checks.
growing-service-release:
    zig build test-growing-service -Doptimize=ReleaseSafe

# Focus Station growth/recovery without rerunning unrelated service scenarios.
[positional-arguments]
growing-station *args:
    zig build test-growing-station -- "$@"

# Qualify Document jobs, checkpoint recovery and current-policy reads over the native disk owner.
document:
    zig build test-document

# Run the same worker/node crash schedule over the local WAL and immutable objects.
document-local:
    zig build test-document -Doptimize=ReleaseSafe -- --backend local

# Run the real Document writer and two Zig editors through failure and resynchronization.
document-remote:
    just examples::document

# Conditional application publication with signed operators, lost replies and disk recovery.
application:
    zig build test-application -Doptimize=ReleaseSafe

# Actual non-trading Table migration worker and disk recovery.
work-items:
    zig build test-work-items -Doptimize=ReleaseSafe

# Qualify larger immutable records, current access and bounded cleanup over the native disk owner.
publication:
    zig build test-publication

# Prove bounded diagnostics, independent metrics and cancelable log sinks.
telemetry:
    zig build test-telemetry

# Prove Board/client/node correlation and protocol-aware diagnostic outcomes.
observability:
    zig build test-observability

# Render and validate the Transit Helm chart without a cluster.
deployments:
    python3 -B tests/runner/launch.py tests/interfaces/deployment/deployments.py

# Verify checkout-local Kubernetes selection without contacting a cluster.
dev-environment:
    python3 -B tests/runner/launch.py tests/interfaces/deployment/dev_environment.py

# Prove the inspection plugin's CLI, subprocess and credential boundaries offline.
kubectl-transit:
    zig build test-kubectl-transit

# Prove fenced workload changes and recovery after a lost provider response.
runtime-upgrade:
    zig build test-runtime-upgrade

# Generate/check the reference grammar and compare its covered AST with Postgres.
sql-grammar:
    nix shell .#sql-tools --command python3 -B tests/runner/launch.py tests/query/sql/grammar.py

# Independent application grammar/model and actual compiler round-trip.
application-grammar:
    zig build transit-app
    nix shell .#sql-tools --command python3 -B tests/runner/launch.py tests/interfaces/installation/application_grammar.py

# Type-check the named rewrite theorems and reject incomplete proofs.
sql-rewrites:
    nix shell --inputs-from . nixpkgs#lean4 --command python3 -B tests/runner/launch.py tests/query/sql/rewrites.py

# Full reference/production AST, real plan and paged Arrow execution proof.
sql:
    nix shell .#sql-tools --command zig build test-sql

# Shared relational parser against independent ANTLR/PostgreSQL trees.
relational-sql:
    nix shell .#sql-tools --command zig build test-relational-sql -Doptimize=ReleaseSafe

# General Table DDL grammar, exact schema bytes and pure evolution semantics.
table-ddl-sql:
    nix shell .#sql-tools --command zig build test-table-ddl-sql -Doptimize=ReleaseSafe

# General Table DML grammar and independently encoded typed intent plans.
table-dml-sql:
    nix shell .#sql-tools --command zig build test-table-dml-sql -Doptimize=ReleaseSafe

# Private fixture retention and direct dependency/resource lifecycle recovery.
catalog:
    cd packages/zig/transit-catalog && zig build test -Dtest-filter="client token" --summary all
    python3 -B tests/runner/launch.py tests/catalog/tables/catalog_fixture.py
    just test::direct-dependencies
    just test::direct-named-resources

# Paged direct catalog/rows beyond resident pages, original pins and node restart.
catalog-growth:
    just test::direct-table-service growth

# Complete maintained revisions and independent direct Table deltas on disk.
relational-maintenance:
    just test::direct-captured-query --maintained-only

# Explicit retained relational callers and Board pages over the direct owner.
relational-callers:
    zig build test-relational-callers -Doptimize=ReleaseSafe -Drelational-board=true

# Bounded direct exchanges, process recovery and three independent producers.
relational-exchanges:
    zig build test-relational-exchanges -Doptimize=ReleaseSafe

# Real ext4 ENOSPC during captured checkpoints and accepted exchange work.
relational-capacity:
    zig build relational-capacity-proof -Doptimize=ReleaseSafe
    nix shell --inputs-from . nixpkgs#e2fsprogs nixpkgs#util-linux nixpkgs#bash nixpkgs#patchelf --command python3 -B tests/runner/launch.py tests/query/execution/relational_capacity.py zig-out/tests/native-authority-fixture zig-out/bin/transit-direct-table-proof

# Immutable named definitions, explicit activation and revision recovery on disk.
named-relational:
    python3 -B tests/runner/launch.py tests/query/execution/named_relational_records.py
    zig build test-named-relational -Doptimize=ReleaseSafe

# Direct Table capture and separately authorized native query progress.
table-query-writer:
    zig build test-table-query-writer -Doptimize=ReleaseSafe

# Record pure compiler/engine costs separately from interactive source I/O.
sql-benchmark *args:
    zig build sql-benchmark -Doptimize=safe
    python3 -B tests/runner/launch.py tests/performance/declarative/sql.py zig-out/bin/transit-sql-benchmark {{args}}

# Correctness-checked component measurements and explicit full-suite blockers.
[positional-arguments]
declarative-benchmark *args:
    zig build declarative-benchmark -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/performance/declarative/run.py zig-out/bin/transit-declarative-benchmark "$@"

# Real signed query shell, growing workers, exact retry and current read rights.
public-query:
    zig build test-public-query -Doptimize=ReleaseSafe

# Signed v1 upload, all source adapters, nested results and disk recovery.
unified-query *args="-Doptimize=ReleaseSafe":
    zig build test-unified-query {{args}}

# Persist partial value counts through replacement, current denial and cancellation.
unified-counts *args="-Doptimize=ReleaseSafe":
    zig build test-unified-query -Dunified-counts=true {{args}}

# Shared inbound HTTP framing, bounded concurrency and joined cancellation.
serving-http:
    zig build test-serving-http -Doptimize=ReleaseSafe

# Typed counter queue, frozen deltas, overflow and private-turn rollback.
serving-counter:
    zig build test-serving-counter -Doptimize=ReleaseSafe

# Signed HTTP admission and application recovery over disk authority.
serving:
    zig build test-serving -Doptimize=ReleaseSafe

# Same service admission/recovery through pinned nginx HTTPS termination.
serving-tls:
    nix develop .#serving --command zig build test-serving -Doptimize=ReleaseSafe -Dserving-tls=true

# Linux: aggregate resident memory and health progress through the real TLS proxy.
serving-capacity:
    nix develop .#serving --command zig build test-serving -Doptimize=ReleaseSafe -Dserving-tls=true -Dserving-capacity=true

# Finite waits, durable cancellation, duplicate/late timeouts and hard expiry.
serving-lifetimes:
    zig build test-serving -Doptimize=ReleaseSafe -Dserving-lifetimes=true

# Bounded point reads and retained operations beyond the resident-page budget.
serving-growth:
    zig build test-serving -Doptimize=ReleaseSafe -Dserving-growth=true

# Explicit SQL shell and separately authorized Board query API/browser.
unified-ingress source="table":
    zig build test-unified-query -Doptimize=ReleaseSafe -Dunified-source={{source}} -Dunified-shell=true -Dunified-board=true -Dunified-browser=true

# Real terminal history search, persistence and file failure behavior, offline.
console-history:
    zig build test-console-history

# Real native-session console, independent HTTPS/SCRAM and captured recovery.
# Configured source owners are scheduled within the fixture's native wait budget.
console:
    just test::sql-sessions

# Real command diagnostics, configuration locations and stderr/privacy boundaries.
cli-diagnostics:
    zig build test-cli-diagnostics

# Review changes to public failure owners, outcomes, imports and checked grammar.
diagnostic-inventory:
    python3 -B tests/runner/launch.py tests/interfaces/cli/diagnostic_inventory.py

# Check closed compiler mappings and explicit boundary exceptions independently of inventory recording.
diagnostic-mappings:
    python3 -B tests/runner/launch.py tests/interfaces/cli/diagnostic_mappings.py

# Compiler-inferred finite/open sets and unknown-callback recovery evidence.
diagnostic-errors:
    zig build test-diagnostic-errors

# Execute every declared retained-outcome variant against reviewed semantic mappings.
diagnostic-outcomes:
    zig build test-diagnostic-outcomes

# Reference parser alternatives and reviewed public compiler diagnostics.
diagnostic-grammar:
    zig build diagnostic-grammar
    nix shell .#sql-tools --command python3 -B tests/runner/launch.py tests/interfaces/cli/diagnostic_grammar.py zig-out/bin/transit-diagnostic-grammar

# Measure local empty or seeded finite results with consistently optimized executables.
[positional-arguments]
console-latency *args:
    #!/usr/bin/env bash
    set -euo pipefail
    prefix=.cache/transit-latency/release
    binary="$prefix/bin/transit"
    has_remote=false
    has_instrument=false
    fault=false
    for arg in "$@"; do
        case "$arg" in
            --resident-pages|--resident-pages=*|--local-trace|--read-work) fault=true ;;
            --remote-sql) has_remote=true ;;
            --instrument) has_instrument=true ;;
        esac
    done
    if [ "$has_remote" = true ] && [ "$has_instrument" = true ]; then
        fault=true
    fi
    if [ "$fault" = true ]; then
        zig build test-server-fault-fixture -Doptimize=ReleaseSafe --prefix "$prefix"
        binary="$prefix/tests/transit-server-fault-fixture"
    else
        zig build transit -Doptimize=ReleaseSafe --prefix "$prefix"
    fi
    python3 -B tests/runner/launch.py tests/performance/console/console_latency.py "$binary" "$binary" "$binary" "$@"

# Compare complete native and PostgreSQL commands on installed local SQL.
[positional-arguments]
installed-sql-latency output *args:
    #!/usr/bin/env bash
    set -euo pipefail
    prefix=.cache/transit-latency/release
    target=transit
    binary="$prefix/bin/transit"
    extra=()
    for arg in "$@"; do
        case "$arg" in
            --grant-tables|--grant-tables=*)
                extra+=(test-operation-fixture)
                export TEST_TRANSIT_OPERATIONS="$prefix/tests/operation-fixture" ;;
            --observe-tables|--observe-tables=*)
                target=test-server-fault-fixture
                binary="$prefix/tests/transit-server-fault-fixture" ;;
        esac
    done
    zig build "$target" "${extra[@]}" test-installed-sql-client -Doptimize=ReleaseSafe --prefix "$prefix"
    nix develop .#sql-wire --command python3 -B tests/runner/launch.py tests/performance/console/installed_sql.py "$binary" "$prefix/bin/installed-sql-client" "$@"

# Enforce startup, statement and resource regression budgets for the local console.
[positional-arguments]
console-latency-gate *args:
    zig build transit -Doptimize=ReleaseSafe --prefix .cache/transit-latency/release
    python3 -B tests/runner/launch.py tests/performance/console/gate.py --cli .cache/transit-latency/release/bin/transit --node .cache/transit-latency/release/bin/transit --host .cache/transit-latency/release/bin/transit "$@"

# Measure installed Catalog/Query SDK costs in the pinned SDK checkout.
# Packages and optimized native clients must already be prepared before timing.
[positional-arguments]
sdk-performance *args:
    python3 -B tasks/sdk_task.py test::sdk-performance "$@"

# Fresh-process module imports from actual installed SDK packages.
[positional-arguments]
sdk-import-cost packages *args:
    python3 -B tasks/sdk_task.py test::sdk-import-cost "$@"

# Finite installed managed-work and wire pressure with verified outcomes.
[positional-arguments]
installed-performance profile *args:
    #!/usr/bin/env bash
    set -euo pipefail
    prefix=.cache/transit-installed-performance/release
    binary="$prefix/bin/transit"
    for arg in "${@:2}"; do
        if [ "$arg" = "--attribution" ]; then
            nix develop .#sql-wire --command zig build test-server-fault-fixture -Doptimize=ReleaseSafe --prefix "$prefix" 1>&2
            binary="$prefix/tests/transit-server-fault-fixture"
            break
        fi
    done
    if [ "$binary" = "$prefix/bin/transit" ]; then
        nix develop .#sql-wire --command zig build transit -Doptimize=ReleaseSafe --prefix "$prefix" 1>&2
    fi
    nix develop .#sql-wire --command python3 -B tests/runner/launch.py tests/performance/load/installed.py --cli "$binary" --node "$binary" --host "$binary" --binary-revision "$(git rev-parse HEAD)" --profile {{quote(profile)}} "${@:2}"

# Frozen published nightly image; this task never builds a server from the checkout.
[positional-arguments]
nightly-performance selection output nodes *args:
    python3 -B tests/runner/launch.py tests/performance/load/container_suite.py --selection {{quote(selection)}} --output {{quote(output)}} --nodes {{quote(nodes)}} "${@:4}"

# Matching TLS component control for the persistent console statement workload.
[positional-arguments]
console-latency-tls repeat="5" *args:
    nix develop .#sql-wire --command zig build test-sql-wire-gateway -Doptimize=ReleaseSafe -- console-statements "$@"

# Owned durable writes; requires --output, supports independent history/row controls.
[positional-arguments]
mutation-latency *args:
    #!/usr/bin/env bash
    set -euo pipefail
    prefix=.cache/transit-latency/release
    binary="$prefix/bin/transit"
    fault=false
    for arg in "$@"; do
        case "$arg" in
            --resident-pages|--resident-pages=*|--instrument) fault=true ;;
        esac
    done
    if [ "$fault" = true ]; then
        zig build test-server-fault-fixture mutation-latency-client -Doptimize=ReleaseSafe --prefix "$prefix"
        binary="$prefix/tests/transit-server-fault-fixture"
    else
        zig build transit mutation-latency-client -Doptimize=ReleaseSafe --prefix "$prefix"
    fi
    python3 -B tests/runner/launch.py tests/performance/mutations/mutation_latency.py "$binary" "$binary" "$binary" "$@"

# Native-session snapshot execution, typed values and retained source basis.
interactive-query:
    just test::sql-sessions

# Actual native server with independent console and owned process failures.
server:
    zig build test-server -Doptimize=ReleaseSafe

# Installed console/Dataflow/webhook journeys, independent outcomes and latency ceilings.
[positional-arguments]
server-scenarios *args:
    zig build test-server-scenarios -Doptimize=ReleaseSafe -- "$@"

server-direct-tables:
    zig build test-server-direct-tables -Doptimize=ReleaseSafe

# Automatic local collection with installed SQL reads and real reader grace.
server-direct-collection:
    zig build test-server-direct-collection -Doptimize=ReleaseSafe

server-direct-faults:
    zig build test-server-direct-faults -Doptimize=ReleaseSafe

# Terminal text, JSON collectors, settings propagation and standalone failures.
server-logging:
    zig build test-server-logging -Doptimize=ReleaseSafe

server-sql-lifetimes:
    zig build test-server-sql-lifetimes -Doptimize=ReleaseSafe

server-faults:
    zig build test-server -Doptimize=ReleaseSafe -Dserver-faults=true

# Actual psql/mysql over opt-in local listeners and public authorization.
server-sql:
    zig build test-server-sql -Doptimize=ReleaseSafe

# Local trust/password authentication, all TLS modes and recorded owner bootstrap.
# Exercise SQL protocols through the installed single Transit executable.
server-sql-local:
    zig build test-server-sql-local -Doptimize=ReleaseSafe --prefix .cache/transit-sql-local

# Exact SQL setup recovery after native commits with lost replies.
server-sql-faults:
    zig build test-server-sql-faults -Doptimize=ReleaseSafe

# Installed single-executable SQL lifecycle outside the checkout.
server-sql-package:
    nix build .#transit-local --out-link .cache/transit-sql-package
    zig build test-operation-fixture -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/interfaces/installation/server_sql.py --bundle .cache/transit-sql-package

# Installed static distribution lifecycle; prefix must be a matching release build.
[positional-arguments]
release prefix:
    python3 -B tests/runner/test_version_build.py
    # The private driver also runs in downloaded-artifact jobs without Nix.
    # Keep it outside the release prefix and independent of the builder's loader.
    zig build test-operation-fixture -Dtarget="$(uname -m)-linux-musl" -Dcpu=baseline -Doptimize=ReleaseSafe -Dsdk-examples=false -j2
    python3 -B tests/runner/launch.py tests/interfaces/installation/release.py "$1"

# Linux/Docker: deploy the real standalone chart with a matching static prefix.
[positional-arguments]
standalone-chart prefix:
    python3 -B tests/runner/launch.py tests/interfaces/deployment/standalone.py "$1"

# Verify the real installer against downloaded release artifacts, without building.
[positional-arguments]
release-install artifacts version revision:
    python3 -B tests/runner/launch.py tests/interfaces/installation/published.py --artifacts "$1" --version "$2" --revision "$3"

# Browser onboarding against the installed release's embedded runtime and assets.
[positional-arguments]
release-board prefix:
    if [ -z "${TEST_TRANSIT_OPERATIONS:-}" ]; then zig build test-operation-fixture -Doptimize=ReleaseSafe -Dsdk-examples=false -j2; fi
    python3 -B tests/runner/launch.py tests/interfaces/installation/board_workbench.py --installed "$1" --browser

# Linux/Docker: real ENOSPC inside one newly allocated ext4 image.
server-capacity:
    zig build transit -Doptimize=ReleaseSafe
    nix shell --inputs-from . nixpkgs#e2fsprogs nixpkgs#util-linux nixpkgs#bash --command python3 -B tests/runner/launch.py tests/interfaces/installation/server_capacity.py zig-out/bin/transit zig-out/bin/transit zig-out/bin/transit

# Current grant changes/cancellation after a durable segment staging decision.
unified-lifecycle source="kv":
    zig build test-unified-query -Doptimize=ReleaseSafe -Dunified-source={{source}} -Dunified-lifecycle=true

# Real opted-in request lifetime, complete/prefix reads and disk restart.
unified-expiry source="kv":
    zig build test-unified-query -Doptimize=ReleaseSafe -Dunified-source={{source}} -Dunified-expiry=true

# Independent v1 bundle and Arrow fixtures through native and port APIs.
unified-codec:
    zig build test-unified-codec

# Qualify RPC preparation, dispatch, final publication and blocked-peer control.
grpc-faults:
    zig build test-grpc-worker -Dgrpc-faults=true

# Installed transactional caller, transit server (courier=false) and HTTP worker faults.
http-transactional:
    zig build test-http-transactional -Doptimize=ReleaseSafe

# Installed transactional caller, transit server (courier=false), all 4 RPC shapes and retry followups.
grpc-transactional:
    zig build test-grpc-transactional -Doptimize=ReleaseSafe

# Installed retained Table, KV and relational query jobs across restarts and faults with courier disabled.
query-transactional:
    zig build test-query-transactional -Doptimize=ReleaseSafe

# Server-hosted HTTP, RPC, Flight, Query and Station activation, QueueWait, slot saturation and control reserve.
server-activation:
    zig build test-server-activation -Doptimize=ReleaseSafe

# Focus the finite work cutoff and bounded closure while the RPC remains active.
grpc-control:
    zig build test-grpc-worker -Dgrpc-control=true

# Generate and compile durable request helpers without sockets or reflection.
grpc-codegen:
    zig build test-grpc-codegen

# M20: independent TLS SSE/WebSocket, lifecycle and full native recovery peers.
reactive:
    nix develop .#serving --command zig build test-serving -Doptimize=ReleaseSafe -Dserving-reactive=true -Dserving-tls=true

# Actual Chromium/WebCrypto plus independent peer recovery; loopback fixture permission only.
reactive-browser:
    nix develop .#serving --command zig build test-serving -Doptimize=ReleaseSafe -Dserving-reactive=true -Dserving-tls=true -Dserving-reactive-browser=true

# Full data pool, reserved controls, malformed frames, resume rejection and hard expiry.
reactive-limits:
    nix develop .#serving --command zig build test-serving -Doptimize=ReleaseSafe -Dserving-reactive=true -Dserving-tls=true -Dserving-reactive-limits=true

# Owned private placement, TLS peers and physical stack recovery.
reactive-placement profile="compose":
    nix develop .#serving --command python3 -B examples/serving/run.py --profile {{profile}} --reactive

# Rebuild descriptions and check the pinned offline specifications and drift.
reactive-descriptions:
    zig build serving-api -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/interfaces/reactive/reactive_descriptions.py zig-out/bin/transit-serving-api

# Qualify the shared Zig caller and private host adapter over real TLS and disk.
reactive-client:
    nix develop .#serving --command zig build test-serving -Doptimize=ReleaseSafe -Dserving-reactive=true -Dserving-tls=true -Dserving-reactive-client=true

# Real shared requester, fair finite refresh and current grant recovery.
reactive-refresh:
    python3 -B tests/runner/launch.py tests/interfaces/http/serving_submission.py
    nix develop .#serving --command zig build test-serving -Doptimize=ReleaseSafe -Dserving-reactive=true -Dserving-tls=true -Dserving-reactive-refresh=true

# Real Board/counter browser consumers against the durable refresh owner.
reactive-views:
    nix develop .#serving --command zig build test-serving -Doptimize=ReleaseSafe -Dserving-reactive=true -Dserving-tls=true -Dserving-reactive-views=true

# Actual browser consumers and durable result recovery in owned placements.
reactive-views-placement profile:
    zig build serving-example transit-query-host -Doptimize=ReleaseSafe
    nix develop .#serving --command python3 -B examples/serving/run.py --profile {{quote(profile)}} --views

reactive-views-lifecycle:
    nix develop .#serving --command zig build test-serving -Doptimize=ReleaseSafe -Dserving-reactive=true -Dserving-tls=true -Dserving-reactive-views-lifecycle=true

# Pinned standard protobuf declarations and independent Arrow metadata consumer.
flight-metadata:
    nix develop .#flight --command python3 -B packages/zig/transit-flight/generate.py --check
    nix develop .#flight --command zig build test-flight-metadata -Doptimize=ReleaseSafe

# Real finite native queries over verified TLS with pinned Python and C consumers.
flight:
    nix develop .#flight --command zig build test-flight -Doptimize=ReleaseSafe

flight-faults:
    nix develop .#flight --command zig build test-flight -Doptimize=ReleaseSafe -Dflight-faults=true

flight-placement profile:
    nix develop .#flight --command zig build test-flight -Doptimize=ReleaseSafe -Dflight-placement={{quote(profile)}}

flight-outbound:
    nix develop .#flight --command zig build test-flight-outbound -Doptimize=ReleaseSafe

flight-transactional:
    nix develop .#flight --command zig build test-flight-transactional -Doptimize=ReleaseSafe

# Embedded application editor, real operator signatures and recovery.
application-browser:
    zig build test-application-browser -Doptimize=ReleaseSafe

# Generated standalone application, migration and native query recovery.
work-items-browser:
    zig build test-work-items-browser -Doptimize=ReleaseSafe

# Generated work-item application with real physical owners and browser recovery.
work-items-placement profile="compose":
    zig build work-items-browser-proof transit-query-host -Doptimize=ReleaseSafe
    nix develop .#serving --command python3 -B examples/work-items/placed.py {{quote(profile)}}

# Separately compiled consumer, scoped installation and disk-backed replacement.
server-applications:
    zig build test-operation-fixture transit -Doptimize=ReleaseSafe
    cd examples/work-items && zig build -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/interfaces/installation/server_applications.py zig-out/bin/transit zig-out/bin/transit zig-out/bin/transit examples/work-items/zig-out/bin/transit-work-items examples/work-items/zig-out/bin/work-items

# Named temporary publication without RENAME_NOREPLACE; actual embedded runtime.
server-filesystem:
    zig build test-operation-fixture transit -Doptimize=ReleaseSafe
    cd examples/work-items && zig build -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/interfaces/installation/server_filesystem.py zig-out/bin/transit examples/work-items/zig-out/bin/transit-work-items examples/work-items/zig-out/bin/work-items

# Lost native and migration replies, current revocation and management admission.
server-application-faults:
    zig build test-operation-fixture test-server-fault-fixture -Doptimize=ReleaseSafe
    cd examples/work-items && zig build -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/interfaces/installation/server_application_faults.py zig-out/tests/transit-server-fault-fixture zig-out/tests/transit-server-fault-fixture zig-out/tests/transit-server-fault-fixture examples/work-items/zig-out/bin/transit-work-items examples/work-items/zig-out/bin/work-items

# Accepted application input across real ENOSPC in an owned ext4 image.
server-application-capacity:
    zig build test-operation-fixture transit -Doptimize=ReleaseSafe
    cd examples/work-items && zig build -Doptimize=ReleaseSafe
    nix shell --inputs-from . nixpkgs#e2fsprogs nixpkgs#util-linux nixpkgs#bash --command python3 -B tests/runner/launch.py tests/interfaces/installation/server_capacity.py zig-out/bin/transit zig-out/bin/transit zig-out/bin/transit examples/work-items/zig-out/bin/transit-work-items examples/work-items/zig-out/bin/work-items

# Default embedded Board, retained inspection grants and local UI recovery.
server-board:
    zig build transit test-operation-fixture test-server-fault-fixture -Doptimize=ReleaseSafe
    cd examples/work-items && zig build -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/interfaces/installation/server_board.py zig-out/bin/transit zig-out/bin/transit zig-out/bin/transit zig-out/bin/transit examples/work-items/zig-out/bin/transit-work-items examples/work-items/zig-out/bin/work-items --fault-server zig-out/tests/transit-server-fault-fixture

# Ordinary server/console and Board from one copied executable with unavailable PATH.
server-single-executable:
    zig build test-server-single-executable -Doptimize=ReleaseSafe

# Reviewed SQL migrations share statement owners, receipts and restart recovery.
migrate-lifecycle:
    zig build test-migrate-lifecycle -Doptimize=ReleaseSafe

# Copied server binary, real console/psql/mysql, scalar CRUD and disk restart.
server-sql-types *args:
    nix develop .#ci-experience --command zig build test-server-sql-types -Doptimize=ReleaseSafe -- {{args}}

# Downstream single-executable package, with no source-runtime dependencies.
server-board-package:
    nix build .#transit-local --out-link .cache/transit-board-package
    python3 -B tests/runner/launch.py tests/interfaces/installation/server_board_package.py .cache/transit-board-package

# Deterministic shared-client and courier schedules.
scheduler-simulation *args:
    zig build test-scheduler-simulation -- {{args}}

# Defects in the actual shared Session and courier code must be observed.
scheduler-simulation-mutations:
    python3 -B tests/runner/launch.py tests/verification/mutations/mutations.py --scheduler

# Seeded checks over real Document, Exchange, query/reactive, runtime and catalog code.
domain-simulation *args:
    zig build test-domain-simulation -- {{args}}

# Qualify each component oracle using a compiling defect in its real owner.
domain-simulation-mutations:
    python3 -B tests/runner/launch.py tests/verification/mutations/mutations.py --domain

# External OS/network faults over owned binaries and actual the native disk owner.
vortex *args:
    python3 -B tests/runner/launch.py tests/runtime/delivery/vortex_proxy.py
    zig build test-vortex -- {{args}}

# Installed Python/Node, local application, query or browser/reactive faults.
vortex-profile profile:
    python3 -B tests/runner/external_profiles.py --profile {{quote(profile)}}

# Independent logical type fixtures, allocation failures and exact codecs.
fuze-types:
    python3 -B tests/runner/launch.py tests/query/logical/fuze_types.py
    zig build test-string-execution
    cd packages/zig/transit-fuze && zig build test

# General Table schema identities, row constraints and independent byte oracle.
table-schema:
    python3 -B tests/runner/launch.py tests/storage/codecs/column_codecs.py
    python3 -B tests/runner/launch.py tests/catalog/tables/table_schema.py
    python3 -B tests/runner/launch.py tests/storage/local/table_storage.py
    python3 -B tests/runner/launch.py tests/catalog/tables/table_catalog.py
    cd packages/zig/transit-fuze && zig build test

# Relational contracts, bounded executor and independent finite semantics.
relational:
    python3 -B tests/runner/launch.py tests/query/execution/relational.py
    cd packages/zig/transit-fuze && zig build test test-relational -Doptimize=ReleaseSafe

# Independent CSV/JSONL records, schema binding, denial and allocation schedules.
fuze-sources:
    python3 -B tests/runner/launch.py tests/query/logical/fuze_sources.py
    cd packages/zig/transit-fuze && zig build test

# Real file/stdin/gzip query host, independent codecs and constrained process memory.
file-query:
    zig build test-file-query

# Independent PyArrow interpretation of all logical families and five states.
logical-arrow:
    zig build test-logical-arrow

# Exact logical values across owned C buffers and bounded local host messages.
logical-codec:
    zig build station-abi transit-station-host
    python3 -B tests/runner/launch.py tests/query/logical/fuze_logical_codec.py zig-out/lib/libtransit_station.so zig-out/bin/transit-station-host

# Run in nix develop .#benchmarks; reports require an explicit output path.
[positional-arguments]
file-benchmark *args:
    #!/usr/bin/env bash
    set -euo pipefail
    zig build file-benchmark -Doptimize=ReleaseSafe
    "${TRANSIT_FUZE_BENCH_PYTHON:?Enter nix develop .#benchmarks}" -B tests/runner/launch.py tests/performance/query/run.py zig-out/bin/transit-file-benchmark "$@"

# Isolated immutable-tree prototypes; never opens native installation state.
page-layout *args:
    python3 -B tests/runner/launch.py tests/performance/storage/page_layout.py {{args}}

# Experimental fixed-width kernel/owned-row comparison with independent answers.
vector-benchmark output:
    zig build vector-benchmark file-benchmark -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/performance/query/vector.py zig-out/bin/transit-fuze-vector-benchmark --engines scalar batch --output {{quote(output)}}

# Owned predicate construction and warm codec reuse; explicit, without a latency gate.
[positional-arguments]
string-predicates *args:
    zig build string-predicate-benchmark -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/performance/query/string_predicates.py zig-out/bin/transit-string-predicate-benchmark "$@"

# Real frozen-file pipeline sweep; preserves complete decoding and verification.
vector-files output:
    zig build file-benchmark -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/performance/query/vector_files.py zig-out/bin/transit-file-benchmark --output {{quote(output)}}

# Typed pipeline matrix; one warmup and nine measured paired repetitions.
vector-pipelines output:
    zig build vector-benchmark -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/performance/query/pipelines.py zig-out/bin/transit-fuze-vector-benchmark --engines scalar batch --output {{quote(output)}}

# Independent provider peers, durable browser claims and native read disclosure.
declarative-browser:
    zig build test-declarative-browser -Doptimize=ReleaseSafe

# Managed computation recovery through the typed owner and cohosted SQL service.
managed-tables:
    zig build test-direct-table-service -Doptimize=ReleaseSafe -- managed
    zig build test-server-managed-tables -Doptimize=ReleaseSafe

# Installed native SOURCE/SINK publication and inspection with no connector execution.
source-declarations:
    zig build test-server-sources -Doptimize=ReleaseSafe

# Shared typed assertion library and real isolated command journey.
application-runner:
    zig build test-application-runner

application-test-host:
    zig build test-application-test-host -Doptimize=ReleaseSafe

set shell := ["bash", "-euo", "pipefail", "-c"]
set working-directory := ".."

[default]
_default:
    @just --list transit-board

# Install the locked frontend build and test dependencies with Vite+.
install:
    vp install --frozen-lockfile

# Regenerate Board's OpenAPI, TypeScript types, and CSP-compatible validators.
generate:
    zig build sql-read-api > packages/zig/transit-sql-client/api/read.schema.json
    python3 -B packages/ts/transit-diagnostics/generate.py
    vp exec node packages/ts/transit-diagnostics/validators.mjs
    zig build query-api
    zig-out/bin/transit-query-api > packages/zig/transit-query/api/workspace.schema.json
    python3 -B packages/ts/transit-query-client/generate.py
    vp exec node packages/ts/transit-query-client/validators.mjs
    zig build transit-board-contract > contracts/transit-board-v1.openapi.json
    python3 -B packages/ts/transit-board-client/generate.py
    vp exec node packages/ts/transit-board-client/validators.mjs
    zig build serving-api
    zig-out/bin/transit-serving-api client > packages/zig/transit-serving/api/client.json
    python3 -B tests/runner/launch.py tests/interfaces/reactive/reactive_descriptions.py zig-out/bin/transit-serving-api --write
    python3 -B packages/ts/transit-reactive-client/generate.py
    vp exec node packages/ts/transit-reactive-client/validators.mjs
    zig build transit-app
    zig-out/bin/transit-app schema > packages/zig/transit-station-app/api/application.schema.json
    python3 -B packages/ts/transit-application/generate.py
    vp exec node packages/ts/transit-application/validators.mjs
    python3 -B examples/work-items/generate.py zig-out/bin/transit-app

# Check typed contract and generated browser-resource drift.
contract:
    artifact=$(mktemp); trap 'rm -f "$artifact"' EXIT; zig build sql-read-api > "$artifact"; cmp "$artifact" packages/zig/transit-sql-client/api/read.schema.json
    vp exec node --test tests/interfaces/board/validator_schema.mjs
    python3 -B packages/ts/transit-diagnostics/generate.py --check
    vp exec node packages/ts/transit-diagnostics/validators.mjs --check
    zig build query-api
    python3 -B tests/runner/launch.py tests/interfaces/board/query_workspace_schema.py zig-out/bin/transit-query-api
    python3 -B packages/ts/transit-query-client/generate.py --check
    vp exec node packages/ts/transit-query-client/validators.mjs --check
    zig build transit-board-contract | python3 -B tests/runner/launch.py tests/interfaces/board/board_contract.py
    python3 -B packages/ts/transit-board-client/generate.py --check
    vp exec node packages/ts/transit-board-client/validators.mjs --check
    zig build serving-api
    python3 -B tests/runner/launch.py tests/interfaces/reactive/reactive_client_contract.py zig-out/bin/transit-serving-api
    python3 -B packages/ts/transit-reactive-client/generate.py --check
    vp exec node packages/ts/transit-reactive-client/validators.mjs --check
    zig build transit-app
    python3 -B tests/runner/launch.py tests/interfaces/installation/application_schema.py zig-out/bin/transit-app
    python3 -B packages/ts/transit-application/generate.py --check
    vp exec node packages/ts/transit-application/validators.mjs --check
    python3 -B examples/work-items/generate.py zig-out/bin/transit-app --check

# Check frontend formatting, lint, strict types and unit tests.
check: contract
    cd packages/ts/transit-diagnostics && vp check
    cd packages/ts/transit-diagnostics && vp exec tsc --noEmit
    cd packages/ts/transit-diagnostics && vp test run
    cd packages/ts/transit-query-client && vp check
    cd packages/ts/transit-query-client && vp exec tsc --noEmit
    cd packages/ts/transit-query-client && vp test run
    cd packages/ts/transit-board-client && vp check
    cd packages/ts/transit-reactive-client && vp check
    cd packages/ts/transit-application && vp check
    cd packages/ts/transit-application && vp exec tsc --noEmit
    cd packages/ts/transit-application && vp test run
    cd apps/transit-board-web && vp check
    vp exec --filter @transit/board-web tsc --noEmit
    cd apps/transit-board-web && vp test run
    cd examples/serving/web && vp check
    cd examples/serving/web && vp exec tsc --noEmit
    cd examples/work-items/web && vp check
    cd examples/work-items/web && vp exec tsc --noEmit

# Format frontend source and Markdown; generated contracts have their own recipe.
fmt:
    cd packages/ts/transit-board-client && vp fmt
    cd apps/transit-board-web && vp fmt

# Build the Zig API with every static frontend asset embedded.
build:
    zig build transit-board

# Serve an explicitly provisioned installation.
run config: build
    zig-out/bin/transit-board {{quote(config)}}

# Prove private access, upstream scopes, embedded delivery, retention and failures.
test:
    zig build test-transit-board-unit test-transit-board

# Install the pinned Playwright Chromium used by browser qualification.
browser-install:
    vp exec --filter @transit/board-web playwright install chromium

# Exercise the real embedded UI against an isolated disk-backed Transit node.
browser:
    zig build test-transit-board -Dtransit-board-browser=true
    zig build test-direct-board -Doptimize=ReleaseSafe -Ddirect-board-browser=true

relational-browser:
    zig build test-direct-board -Doptimize=ReleaseSafe -Ddirect-board-browser=true

# Preserve the local profile above and separately inspect the real MinIO tier.
tier-browser:
    zig build test-transit-board -Doptimize=ReleaseSafe -Dtransit-board-browser=true -Dtransit-board-object-tier=true

# Prove the direct worksheet and durable original pin cleanup against the real node.
relational-test:
    zig build test-direct-board -Doptimize=ReleaseSafe

# Installed catalog and shared read results, including completed-result revocation.
workbench-test:
    zig build transit test-operation-fixture -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/interfaces/installation/board_workbench.py zig-out/bin/transit zig-out/bin/transit zig-out/bin/transit zig-out/bin/transit zig-out/bin/transit

# The same real installation with keyboard, accessibility and embedded asset checks.
workbench-browser:
    zig build transit test-operation-fixture -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/interfaces/installation/board_workbench.py zig-out/bin/transit zig-out/bin/transit zig-out/bin/transit zig-out/bin/transit zig-out/bin/transit --browser

# Open a disposable counter realm for interactive inspection; Ctrl-C cleans it up.
demo: build
    zig build apps examples
    python3 -B examples/local.py counter --board

# Qualify the optional growing query API against real hosts and the native disk owner.
query-test:
    zig build test-board-query

# Qualify the real growing atlas/workspace, typed results and live revocation.
query-browser:
    zig build test-board-query -Dquery-browser=true

# Inspect real HTTP captures, scoped metadata pages and revoked continuations.
http-test:
    zig build test-board-transactional-http -Doptimize=ReleaseSafe

# Exercise the embedded exchange inspector and clearing after read revocation.
http-browser:
    zig build test-board-transactional-http -Doptimize=ReleaseSafe -Dstation-capture-browser=true

# Inspect a sealed RPC transcript under the independently granted Board identity.
grpc-test:
    zig build test-transactional-rpc -Doptimize=ReleaseSafe -Dstation-capture-board=true

grpc-browser:
    zig build test-transactional-rpc -Doptimize=ReleaseSafe -Dstation-capture-browser=true

# Accepted Document metadata with source cuts, current grants and retained gaps.
document-test:
    zig build transit -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/interfaces/board/document_board.py zig-out/bin/transit

# Real embedded metadata view and clearing after current read revocation.
document-browser:
    zig build transit -Doptimize=ReleaseSafe
    python3 -B tests/runner/launch.py tests/interfaces/board/document_board.py zig-out/bin/transit --browser

# Independent-reader computation metadata over the real managed Table fixture.
computations-test:
    zig build test-board-computations -Doptimize=ReleaseSafe

computations-browser:
    zig build test-board-computations -Doptimize=ReleaseSafe -Dcomputation-browser=true

# Inspect a recovered Queue-backed actor through the deployed Board endpoint.
station-actor-browser:
    zig build test-station-behavior-abi -Doptimize=ReleaseSafe -Dstation-actor-browser=true

# Inspect a retained gRPC Exchange from an independently granted browser.
capture-browser:
    zig build test-transactional-rpc -Doptimize=ReleaseSafe -Dstation-capture-browser=true

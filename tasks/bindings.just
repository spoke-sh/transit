set shell := ["bash", "-euo", "pipefail", "-c"]
set working-directory := ".."

# Native ABI qualification belongs to the shared implementation.
native:
    zig build test-bindings

runtime-boundary:
    python3 -B tests/runner/launch.py tests/runner/runtime_boundary.py

# SDK recipes execute in the SDK checkout pinned by build/sdk-source.json.

[positional-arguments]
feedback language *args:
    python3 -B tasks/sdk_task.py bindings::feedback "$@"

[positional-arguments]
build:
    python3 -B tasks/sdk_task.py bindings::build "$@"

[positional-arguments]
release-build output:
    python3 -B tasks/sdk_task.py bindings::release-build "$@"

[positional-arguments]
release-test packages runtime *args:
    python3 -B tasks/sdk_task.py bindings::release-test "$@"

[positional-arguments]
release-zig archive runtime:
    python3 -B tasks/sdk_task.py bindings::release-zig "$@"

[positional-arguments]
generate:
    python3 -B tasks/sdk_task.py bindings::generate "$@"

[positional-arguments]
check:
    python3 -B tasks/sdk_task.py bindings::check "$@"

[positional-arguments]
test:
    python3 -B tasks/sdk_task.py bindings::test "$@"

[positional-arguments]
go-build:
    python3 -B tasks/sdk_task.py bindings::go-build "$@"

[positional-arguments]
go-check:
    python3 -B tasks/sdk_task.py bindings::go-check "$@"

[positional-arguments]
go-sdk-test:
    python3 -B tasks/sdk_task.py bindings::go-sdk-test "$@"

[positional-arguments]
query-failures *args:
    python3 -B tasks/sdk_task.py bindings::query-failures "$@"

[positional-arguments]
node-check:
    python3 -B tasks/sdk_task.py bindings::node-check "$@"

[positional-arguments]
python-build:
    python3 -B tasks/sdk_task.py bindings::python-build "$@"

[positional-arguments]
python-test:
    python3 -B tasks/sdk_task.py bindings::python-test "$@"

[positional-arguments]
node-build:
    python3 -B tasks/sdk_task.py bindings::node-build "$@"

[positional-arguments]
relational-node:
    python3 -B tasks/sdk_task.py bindings::relational-node "$@"

[positional-arguments]
relational-python:
    python3 -B tasks/sdk_task.py bindings::relational-python "$@"

[positional-arguments]
node-sdk-test:
    python3 -B tasks/sdk_task.py bindings::node-sdk-test "$@"

[positional-arguments]
logical-test:
    python3 -B tasks/sdk_task.py bindings::logical-test "$@"

[positional-arguments]
rust-build:
    python3 -B tasks/sdk_task.py bindings::rust-build "$@"

[positional-arguments]
rust-lifetime cases="128":
    python3 -B tasks/sdk_task.py bindings::rust-lifetime "$@"

[positional-arguments]
rust-sdk-test:
    python3 -B tasks/sdk_task.py bindings::rust-sdk-test "$@"

[positional-arguments]
ruby-build:
    python3 -B tasks/sdk_task.py bindings::ruby-build "$@"

[positional-arguments]
ruby-sdk-test:
    python3 -B tasks/sdk_task.py bindings::ruby-sdk-test "$@"

[positional-arguments]
c-build:
    python3 -B tasks/sdk_task.py bindings::c-build "$@"

[positional-arguments]
c-sdk-test:
    python3 -B tasks/sdk_task.py bindings::c-sdk-test "$@"

[positional-arguments]
logical-c:
    python3 -B tasks/sdk_task.py bindings::logical-c "$@"

[positional-arguments]
java-build:
    python3 -B tasks/sdk_task.py bindings::java-build "$@"

[positional-arguments]
java-sdk-test:
    python3 -B tasks/sdk_task.py bindings::java-sdk-test "$@"

[positional-arguments]
dotnet-build:
    python3 -B tasks/sdk_task.py bindings::dotnet-build "$@"

[positional-arguments]
logical-dotnet:
    python3 -B tasks/sdk_task.py bindings::logical-dotnet "$@"

[positional-arguments]
dotnet-sdk-test:
    python3 -B tasks/sdk_task.py bindings::dotnet-sdk-test "$@"

[positional-arguments]
beam-build:
    python3 -B tasks/sdk_task.py bindings::beam-build "$@"

[positional-arguments]
logical-beam:
    python3 -B tasks/sdk_task.py bindings::logical-beam "$@"

[positional-arguments]
beam-sdk-test:
    python3 -B tasks/sdk_task.py bindings::beam-sdk-test "$@"

[positional-arguments]
sdk-interop:
    python3 -B tasks/sdk_task.py bindings::sdk-interop "$@"

[positional-arguments]
authorization:
    python3 -B tasks/sdk_task.py bindings::authorization "$@"

[positional-arguments]
connector-outcomes:
    python3 -B tasks/sdk_task.py bindings::connector-outcomes "$@"

[positional-arguments]
connector-preparation:
    python3 -B tasks/sdk_task.py bindings::connector-preparation "$@"

[positional-arguments]
grpc-faults:
    python3 -B tasks/sdk_task.py bindings::grpc-faults "$@"

[positional-arguments]
document-native:
    python3 -B tasks/sdk_task.py bindings::document-native "$@"

[positional-arguments]
document-python:
    python3 -B tasks/sdk_task.py bindings::document-python "$@"

[positional-arguments]
document-node:
    python3 -B tasks/sdk_task.py bindings::document-node "$@"

[positional-arguments]
document-ruby:
    python3 -B tasks/sdk_task.py bindings::document-ruby "$@"

[positional-arguments]
document-rust:
    python3 -B tasks/sdk_task.py bindings::document-rust "$@"

[positional-arguments]
document-c:
    python3 -B tasks/sdk_task.py bindings::document-c "$@"

[positional-arguments]
document-java:
    python3 -B tasks/sdk_task.py bindings::document-java "$@"

[positional-arguments]
document-dotnet:
    python3 -B tasks/sdk_task.py bindings::document-dotnet "$@"

[positional-arguments]
document-beam:
    python3 -B tasks/sdk_task.py bindings::document-beam "$@"

[positional-arguments]
direct-captured-python:
    python3 -B tasks/sdk_task.py bindings::direct-captured-python "$@"

[positional-arguments]
direct-captured-ruby:
    python3 -B tasks/sdk_task.py bindings::direct-captured-ruby "$@"

[positional-arguments]
direct-captured-managed:
    python3 -B tasks/sdk_task.py bindings::direct-captured-managed "$@"

[positional-arguments]
direct-captured-c:
    python3 -B tasks/sdk_task.py bindings::direct-captured-c "$@"

[positional-arguments]
direct-captured-beam:
    python3 -B tasks/sdk_task.py bindings::direct-captured-beam "$@"

[positional-arguments]
direct-captured-all:
    python3 -B tasks/sdk_task.py bindings::direct-captured-all "$@"

[positional-arguments]
unified-python source="kv":
    python3 -B tasks/sdk_task.py bindings::unified-python "$@"

[positional-arguments]
unified-node source="table":
    python3 -B tasks/sdk_task.py bindings::unified-node "$@"

[positional-arguments]
unified-ruby source="kv":
    python3 -B tasks/sdk_task.py bindings::unified-ruby "$@"

[positional-arguments]
unified-rust source="table":
    python3 -B tasks/sdk_task.py bindings::unified-rust "$@"

[positional-arguments]
unified-c source="kv":
    python3 -B tasks/sdk_task.py bindings::unified-c "$@"

[positional-arguments]
unified-java source="table":
    python3 -B tasks/sdk_task.py bindings::unified-java "$@"

[positional-arguments]
unified-dotnet source="kv":
    python3 -B tasks/sdk_task.py bindings::unified-dotnet "$@"

[positional-arguments]
unified-beam source="table":
    python3 -B tasks/sdk_task.py bindings::unified-beam "$@"

[positional-arguments]
unified-all:
    python3 -B tasks/sdk_task.py bindings::unified-all "$@"

[positional-arguments]
unified-compound:
    python3 -B tasks/sdk_task.py bindings::unified-compound "$@"

[positional-arguments]
unified-codecs:
    python3 -B tasks/sdk_task.py bindings::unified-codecs "$@"

[positional-arguments]
direct-catalog-python:
    python3 -B tasks/sdk_task.py bindings::direct-catalog-python "$@"

[positional-arguments]
direct-catalog-node:
    python3 -B tasks/sdk_task.py bindings::direct-catalog-node "$@"

[positional-arguments]
catalog-python:
    python3 -B tasks/sdk_task.py bindings::catalog-python "$@"

[positional-arguments]
catalog-node:
    python3 -B tasks/sdk_task.py bindings::catalog-node "$@"

[positional-arguments]
direct-catalog-rust:
    python3 -B tasks/sdk_task.py bindings::direct-catalog-rust "$@"

[positional-arguments]
catalog-rust:
    python3 -B tasks/sdk_task.py bindings::catalog-rust "$@"

[positional-arguments]
direct-catalog-ruby:
    python3 -B tasks/sdk_task.py bindings::direct-catalog-ruby "$@"

[positional-arguments]
catalog-ruby:
    python3 -B tasks/sdk_task.py bindings::catalog-ruby "$@"

[positional-arguments]
direct-catalog-c:
    python3 -B tasks/sdk_task.py bindings::direct-catalog-c "$@"

[positional-arguments]
catalog-c:
    python3 -B tasks/sdk_task.py bindings::catalog-c "$@"

[positional-arguments]
direct-catalog-java:
    python3 -B tasks/sdk_task.py bindings::direct-catalog-java "$@"

[positional-arguments]
catalog-java:
    python3 -B tasks/sdk_task.py bindings::catalog-java "$@"

[positional-arguments]
direct-catalog-dotnet:
    python3 -B tasks/sdk_task.py bindings::direct-catalog-dotnet "$@"

[positional-arguments]
catalog-dotnet:
    python3 -B tasks/sdk_task.py bindings::catalog-dotnet "$@"

[positional-arguments]
direct-catalog-beam:
    python3 -B tasks/sdk_task.py bindings::direct-catalog-beam "$@"

[positional-arguments]
catalog-beam:
    python3 -B tasks/sdk_task.py bindings::catalog-beam "$@"

[positional-arguments]
zig-test:
    python3 -B tasks/sdk_task.py bindings::zig-test "$@"

# Finite Exchange callers

Run `just examples::exchange` to publish a request from a declared Station actor,
settle its notification in the caller's state and replay the captured response
under an independent read grant. The task runs the Zig application once with
HTTP and once with gRPC against authenticated local peers. Each run restarts the
authority, recovers the original request after caller replacement and checks a
changed route, the terminal status and the response body digest. A saved outcome
identifies the Exchange, native effect, attempt and terminal coverage.

The executable accepts `example-station-exchange http|grpc CONFIG`. The
configuration selects one of `publish`, `receive` and `replay`. Publish binds the
complete proposal to one input and endpoint revision. Receive commits its result
with the caller's turn. Replay requires the reader's credential, capture and
terminal chain. The [caller](DeclaredCaller.zig) defines the configuration and
the [operator schedule](declared.py) supplies it.

## Placement examples

The [HTTP caller](../station-http/README.md) and
[RPC caller](../station-grpc/README.md) share this operator-owned recovery schedule,
Compose topology and isolated Kubernetes/Substrate placement code. Their Zig
callers and effect workers remain separate binaries with protocol-specific
request/replay validation. The operator issues scoped grants and explicit fresh
ownership through the public growing protocol; provider placement grants no
execution rights.

`run.py` provisions disposable the native disk owner, an authority, caller and connector
resources, and an independent TLS peer. It rejects a changed endpoint revision
against the saved upload marker and verifies the same saved call after caller
replacement, then restarts node/store and replays after deleting the
credential and stopping the peer. Protocol selection is fixed by each example's
runnable entry point. HTTP uses a synthetic POST; RPC uses a protoc descriptor
and original binary/Unicode/full-width protobuf plus an empty message.
Saved-call recovery checks the shared publication marker against the complete
frozen request. The schedule rejects a changed reconciliation deadline before
resuming the original peer and correlation under fresh ownership.

`compose.py` builds static Zig images and packages only the pinned Python closure
needed by the independent fixture. RPC adds pinned grpcio; it is never a worker
runtime dependency. `reference.py` composes the existing Transit chart and
Substrate runtime in a generated namespace, authenticates physical caller
registration and checks namespace identity before cleanup. It does not update
the default launcher installation. See the
[placement and isolation guide](../station-http/docs/placement.md) for the shared
network/file boundaries and explicitly unsupported automatic growing bindings.

Run `just examples::http[-compose|-reference]` or
`just examples::grpc[-compose|-reference]`; these are separate literal task names,
not shell bracket expansion. The `*-bootstrap` tasks qualify fresh in-memory
caller keys locally. Evidence belongs in [the test guide](../../tests/README.md).

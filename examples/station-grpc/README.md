# Finite RPC caller

This Zig example sends one authenticated bidirectional RPC and reads its
recorded reply. A requester consumes an application input from its Queue and
calls the declared connector actor. The two actors record the same proposal
commitment and correlation under separate credentials. The connector publishes
the original request into a transactional Exchange, and its effect worker uses
the pinned route, TLS trust and credential binding to contact the peer.

`example-station-grpc CONFIG` executes one signed action. The requester uses
`call` to record its request and finish its reply. The connector uses `call` to
accept, `publish` to freeze the request, and `receive` to commit its reply and
release the caller hold in one turn. A reader with separate grants can use
`replay` to verify the complete response after the peer has stopped. Each role
can recover its recorded progress under its original declaration.
[Configuration and actions](../exchange/DeclaredCaller.zig) · [Shared caller guide](../exchange/README.md)

The disposable operator compiles the example's protobuf descriptor, binds its
digest and method shape, and sends a message containing binary data, Unicode
and a full-width unsigned integer followed by an empty message. It verifies
the terminal status and the response bytes after server recovery. Its
independent grpcio peer runs separately from the Zig connector.
[Schema](exchange.proto) · [Operator schedule](../exchange/placed.py)

The local, bootstrap, Compose and Kubernetes/Substrate tasks are listed in
the [example tasks](../../tasks/examples.just). In bootstrap mode the
requester emits a fresh public key and waits for the operator to rotate its
credential and assign its exact PID generation. The reference operator
verifies the Substrate actor's physical assignment before granting ownership.
The Compose caller has access to the authority on the client network. Only
the effect worker joins the peer network and receives its TLS and credential
files. The Kubernetes task creates a dedicated namespace.
[Placement and isolation](../station-http/docs/placement.md) · [Proof inventory](../../tests/README.md)

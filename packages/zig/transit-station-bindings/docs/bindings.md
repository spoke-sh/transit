# Shared Station ABI

`zig build station-abi client-abi transit-station-host` builds the native
libraries and optional port executable. The generated [header](../include/transit_station.h)
and [ABI/schema resource](../abi-v1.json) come from exported Zig signatures and
types. `just bindings::generate` updates host resources; `just bindings::check`
rejects drift. The native artifacts target Linux x86_64. Before use, check the complete generated
`STATION_ABI_DEFINITION` with `station_abi_definition_matches`. A missing export
or zero result rejects the library; the v1 number alone is insufficient.

The application supplies its handler and owns scheduling. The shared Station runner
owns progress and the database decides the turn. Native and port callers submit
the same scoped actions. [Station behaviors](../../transit-station/README.md#transactional-behavior-composition)

## Ownership, scheduling and recovery

Handles own their native I/O state. One operation may use a handle at a time;
concurrent use returns `busy`. Destruction requires joining every operation
first. All non-null pointers must be valid, lengths must match their allocations,
and native buffers are not NUL terminated. `station_buffer_data/size` borrow
bytes until exactly one `station_buffer_destroy`. No callback crosses the ABI.

The qualified Debug build requires an **8 MiB calling-thread stack**, published
as `minimum_stack_bytes`/`STATION_MINIMUM_STACK_BYTES`. The Rust default 2 MiB
worker stack failed the real service proof; its adapter supplies an explicit
worker with the generated budget. Use that worker, a suitably configured native
thread, or the port. Do not call into this build on small executor/green stacks.
Bound the number of native workers as well as their stack size. The host port
uses the ordinary Linux process stack. Smaller native stack requirements need
a separate allocation refactor and qualification; optimized builds alone are
not evidence for lowering this declared bound.

Calls are synchronous. Keep a handle alive until its native operation returns.
Dropping a host task stops local observation. Use the original operation and
the current grant to determine its durable outcome.

## Behavior turns

Open a catalog handle with the exact shared definition, connection and signing
credential. Call `station_behavior_call` with `bind` to attach the actor's
declaration and execution generation. `bootstrap` retains the declaration and
initializes its control record. `inspect` reports durable progress. `open`
returns a disposition or an input bound to a scope on this host. Every `apply`,
`finish` and `fail` must use that exact scope. An expired handle, generation or
foreign declaration cannot settle the input.

The turn can read and update its KV, read or mutate its Table, edit its declared
Document, send messages and append to its journal. `finish` asks the shared
transaction owner to decide the input ACK, state changes and outputs together.
After an uncertain reply, a replacement binds its current activation and advances
the retained original. `release_input` releases the qualified read for the
specified claim turn. [Station behavior contract](../../../../contracts/STATION_V1.md#declared-transactional-behavior)

The line-framed host requires a matching definition in `hello` before it will
dispatch work. C callers compare `STATION_ABI_DEFINITION` before constructing
handles. The signed catalog configuration and the actor declaration each carry
their own check. [Port protocol](../../../../apps/transit-station-host/README.md)

## Foreign data

The local `station_logical_codec` export and `logical_codec` port action share
Fuze's complete bounded logical type/value validation. They need no handles,
credentials or endpoint. Their generated envelopes carry separately versioned
logical JSON strings or lowercase binary hex. Inputs are borrowed only during
the call; the returned buffer owns all bytes. The ordinary 8 MiB native calling
stack and buffer destruction rules apply. See the
[logical contract](../../../../contracts/FUZE_TYPES_V1.md#neutral-logical-json)
for operations, bounds and incompatibility rejection. This local capability is
independent of narrower native query/storage/Flight admission.

The generated action/result schemas own JSON shapes. Payloads and IPC bytes use
lowercase hex. Arrow int64 values/keys and Station u64 correlations use decimal
strings across JSON boundaries; protocol identity counters retain their existing
53-bit ceiling. Each result exposes original finite IPC bytes. `station_arrow_cell`
is an optional bounded accessor using the same Arrow implementation; consumers
can instead give IPC to their own Arrow library. It does not replace the bytes
with a JSON-only result API. All ordinary Table and result budgets still apply.

The shared `station_json_extract` helper gives C/C++ callers bounded JSON access
without another parser: slash-separated object keys/array indices, JSON or raw
string output. It is deliberately not a complete JSON Pointer implementation
and has no escaping syntax. Returned raw strings may contain NUL bytes.

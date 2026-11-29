//! Signed read-only Station inspection. The returned positions belong to their
//! respective owners. No claim, transaction, cursor or effect is created here.
const std = @import("std");
const c = @import("transit_catalog");
const p = c.protocol;
const Actor = @import("Actor.zig");
const KV = @import("ControlKV.zig");
const h = c.DirectHostValues;
const q = p.StreamQueue;
const d = p.DataLifecycle;

pub const Request = struct {
    definition: p.Growth.Definition,
    control: union(enum) { exact: h.Value(d.Definition), named: struct { namespace: u64, name: []const u8 } },
    pid: []const u8,
    expected: ?h.Value([32]u8) = null,
};
const Progress = struct {
    next_turn: u64,
    completed: u64,
    initialized: bool,
    blocked: bool,
    retired: bool,
    failure: u64,
    retries: u8,
    phase: ?@FieldType(Actor.Pending, "phase"),
    claim_turn: ?u64,
    input: ?q.RecordIdentity,
    pending_release: bool,
};
pub const State = struct {
    actor: [32]u8,
    pid: u64,
    code: u32,
    activation: struct {
        generation: u64,
        lifecycle: @FieldType(p.Growth.Process, "lifecycle"),
        code: u32,
        position: u64,
    },
    behavior: [32]u8,
    control: d.Definition,
    state: d.Definition,
    table: d.Definition,
    document: ?p.DocumentOperation.Partition,
    inbox: q.Cut,
    journal: q.Cut,
    outbox: q.Cut,
    progress: Progress,
    head_revision: c.fuze.TableRow.Identity,
    policy_revision: u64,
};
pub const Response = h.Value(State);

fn processGuard(reader: c.DirectTableClient, pid: u64, digest: [32]u8) !u64 {
    const auth: c.client.AuthorizationClient = .{ .transport = reader.authority, .realm = reader.connection.scope.realm, .principal = reader.connection.principal, .role = reader.connection.role, .key = reader.key };
    var guard: p.Authorization.Guard = .{ .subject = try auth.proof(reader.connection.audience, digest), .requirements = @splat(null) };
    guard.requirements[0] = .{ .object = .{ .kind = .process, .id = pid }, .privileges = p.permission(.inspect) };
    return (try auth.read(.{ .check = guard })).body.authorization.revision;
}
fn observed(reader: c.DirectTableClient, comptime kind: enum { stream, queue }, partition: q.Partition, revision: u64) !q.Cut {
    const response = try reader.call(@unionInit(c.DirectTableProtocol.Action, @tagName(kind), .{ .observe = partition }));
    defer response.deinit();
    if (response.value.policy_revision != revision) return error.CatalogDenied;
    const result = @field(response.value.result, @tagName(kind));
    if (result == .recovering) return error.ActorProgressUnresolved;
    return result.cut;
}
pub fn inspect(arena: *std.heap.ArenaAllocator, reader: c.DirectTableClient, request: Request) !Response {
    if (request.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    const a = arena.allocator();
    const pid = try c.TableValues.unsigned(request.pid);
    if (pid == 0 or pid > p.max_counter) return error.InvalidActorDeclaration;
    const subject = try p.Json.hashBounded("transit.station.inspect.v1", request, 4096);
    const revision = try processGuard(reader, pid, subject);
    const control = switch (request.control) {
        .exact => |value| try h.native(d.Definition, a, value),
        .named => |name| found: {
            const observed_control = try c.DirectKVClient.applyObserved(arena, reader, .{ .lookup = .{ .namespace = name.namespace, .name = name.name } });
            if (observed_control.policy_revision != revision) return error.CatalogDenied;
            const definition = observed_control.result.lookup orelse return error.ActorNotInitialized;
            if (definition.retired) return error.ActorNotInitialized;
            break :found definition.interpretation.interpretation;
        },
    };
    const declared = try KV.read(control, arena, reader, &Actor.declarationKey(pid));
    const row = try KV.read(control, arena, reader, &Actor.key(pid));
    if (revision != declared.policy_revision or revision != row.policy_revision) return error.CatalogDenied;
    const bytes = declared.bytes orelse return error.ActorNotInitialized;
    if (bytes.len > 32 * 1024) return error.InvalidActorDeclaration;
    const actor = (try p.Json.parseFromSliceOwned(Actor.Declaration, a, bytes)).value;
    const digest = try actor.digest(a);
    if (!std.meta.eql(actor.control, control) or actor.pid != pid or !p.Json.eqlSlice(bytes, actor)) return error.ActorIdentityConflict;
    if (request.expected) |expected| if (!std.meta.eql(digest, try h.native([32]u8, a, expected))) return error.ActorIdentityConflict;
    const saved = row.bytes orelse return error.ActorNotInitialized;
    if (saved.len > Actor.max_bytes) return error.TurnCapacity;
    const head = (try p.Json.parseFromSliceOwned(Actor.Head, a, saved)).value;
    try head.validate(actor, a);
    const process = try reader.authority.query(.{ .realm = reader.connection.scope.realm, .principal = reader.connection.principal, .kind = .{ .process = pid } }, reader.key);
    const native = process.body.process.process;
    if (native.pid != pid) return error.ActorIdentityConflict;
    const held = head.held_input orelse head.blocked_input;
    const state: State = .{
        .actor = digest,
        .pid = pid,
        .code = actor.code,
        .activation = .{ .generation = native.generation, .lifecycle = native.lifecycle, .code = native.code, .position = process.position },
        .behavior = actor.behavior,
        .control = control,
        .state = actor.state,
        .table = actor.table,
        .document = actor.document,
        .inbox = try observed(reader, .queue, actor.inbox, revision),
        .outbox = try observed(reader, .queue, actor.outbox, revision),
        .journal = try observed(reader, .stream, actor.journal, revision),
        .head_revision = row.revision orelse return error.ActorIdentityConflict,
        .policy_revision = revision,
        .progress = .{ .next_turn = head.next_turn, .completed = head.completed, .failure = head.failure, .initialized = head.initialized, .blocked = head.blocked, .retired = head.retired, .retries = head.conflict_retries, .claim_turn = if (held) |input| input.claim_turn else if (head.pending != null and head.pending.?.claim != null) head.next_turn - 1 else null, .input = if (head.pending) |work| work.source else if (held) |input| input.source else null, .phase = if (head.pending) |work| work.phase else null, .pending_release = head.claim_release != null },
    };
    const result = try h.foreign(State, a, state);
    if (try processGuard(reader, pid, subject) != revision) return error.CatalogDenied;
    return result;
}

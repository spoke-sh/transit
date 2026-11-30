//! Install a declared actor's database resources through their public owners.
//! Each offset has a fixed object and creation operation across restarts.
const std = @import("std");
const c = @import("transit_catalog");
const p = c.protocol;
const d = p.DataLifecycle;
const Actor = @import("Actor.zig");
const Runner = @import("Runner.zig");
pub const Resource = struct { definition: d.Definition, authorization: u64 };
pub const Log = struct {
    target: p.StreamQueue.Partition,
    authorization: u64,
};
pub const Resources = struct { control: Resource, state: Resource, table: Resource, inbox: Log, journal: Log, outbox: Log };

const Self = @This();
client: c.DirectTableClient,
arena: *std.heap.ArenaAllocator,
namespace: u64,
first_object: u64,
first_operation: u64,
owner: u64,

pub fn init(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, namespace: u64, first_object: u64, first_operation: u64) !Self {
    try c.Model.nativeId(namespace);
    try c.Model.nativeId(first_object);
    try c.Model.nativeId(first_operation);
    const authority = try client.require(.{ .namespace = namespace, .target = null, .access = .create_table });
    return .{ .arena = arena, .client = client, .namespace = namespace, .first_object = first_object, .first_operation = first_operation, .owner = authority.role };
}

fn object(self: Self, offset: u64) !d.Object {
    if (offset > p.max_counter - self.first_object or offset > p.max_counter - self.first_operation) return error.InvalidActorResourceIdentity;
    return .{ .scope = self.client.connection.scope, .branch = self.client.connection.branch, .object = self.first_object + offset };
}

fn operationBinding(self: Self, offset: u64) !d.Binding {
    return .{ .definition = p.Growth.current_definition, .identity = .{ .scope = self.client.connection.scope, .principal = self.client.connection.principal, .operation = self.first_operation + offset }, .target = try self.object(offset), .action = .create, .expected_definition = null, .expected_data = null, .intent = undefined };
}

// Each call advances the original admitted creation. A terminal refusal must
// survive a repeated install with the same object and operation identity.
const max_declaration_pages = 16;
fn rejection(reason: anytype) anyerror {
    return switch (reason) {
        .name_conflict => error.ActorResourceNameConflict,
        .object_conflict => error.ActorResourceObjectConflict,
        .stale_definition => error.ActorResourceDefinitionChanged,
        else => error.ActorResourceDeclarationRejected,
    };
}

fn complete(observation: c.DirectCatalog.Observation) !bool {
    return switch (observation) {
        .committed => true,
        .admitted, .finalizing => false,
        .rejected => |op| rejection(op.reason),
        .cancelled => error.ActorResourceDeclarationCancelled,
        .not_observed => error.ActorResourceDeclarationUnresolved,
    };
}

pub fn kv(self: Self, offset: u64, name: []const u8, owner: u64) !Resource {
    const K = c.DirectKVClient;
    const request = try K.prepareDeclaration(self.arena.allocator(), .{ .binding = try self.operationBinding(offset), .namespace = self.namespace, .name = try .init(name), .action = .{ .create = .{ .owner = owner, .spec = Actor.spec } } });
    _ = try K.apply(self.arena, self.client, .{ .declaration = .{ .declaration = request, .command = .admit, .steps = 1 } });
    for (0..max_declaration_pages) |_| {
        const result = try K.apply(self.arena, self.client, .{ .declaration = .{ .declaration = request, .command = .execute, .steps = 64 } });
        if (try complete(result.declaration.operation)) break;
    } else return error.ActorResourceDeclarationUnresolved;
    // The installer can SET each declared owner role. Inspect through that
    // role, including on reinstallation after worker credentials rotate.
    var reader = self.client;
    if (owner != self.owner) reader.connection.role = owner;
    const known = (try K.apply(self.arena, reader, .{ .observe = request.binding.target })).definition;
    if (known.retired or !std.mem.eql(u8, known.name.slice(), name) or !std.meta.eql(known.spec, Actor.spec)) return error.ActorResourceDefinitionChanged;
    return .{ .definition = known.interpretation.interpretation, .authorization = known.authorization };
}

pub fn log(self: Self, offset: u64, name: []const u8, kind: c.DirectLog.Kind, work_schema: ?c.fuze.TableSchema.Schema) !Log {
    var original = try self.operationBinding(offset);
    const intent: c.DirectLog.Intent = .{ .kind = kind, .namespace = self.namespace, .name = try .init(name), .action = .{ .create = .{
        .owner = self.owner,
        .schema = work_schema orelse Runner.logSchema(original.target.object),
        .configuration = .{ .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 }, .retention = .{ .max_age_ms = null }, .policy = if (kind == .stream) .{ .stream = .{ .compact_key_column = null, .timestamp_column = null } } else .{ .queue = .{ .ordering = if (work_schema != null) .unordered else .key_fifo, .key_column = if (work_schema != null) null else 1, .lease_ms = 300000, .maximum_lease_ms = 300000, .maximum_attempts = 5, .backoff = .{ .initial_ms = 10, .maximum_ms = 1000, .multiplier = 2 }, .dead_letter = null } } },
        .limits = .{ .append_rows = 128, .append_bytes = 1024 * 1024, .claim_rows = 16, .read_rows = 128, .read_bytes = 1024 * 1024, .active_leases = 64, .waiters = 64, .timer_steps = 64 },
    } } };
    original.intent = try intent.digest(self.arena.allocator());
    _ = try c.DirectLogClient.apply(self.arena, self.client, .{ .admit = .{ .intent = intent, .binding = original } });
    const declared = for (0..max_declaration_pages) |_| {
        const result = (try c.DirectLogClient.apply(self.arena, self.client, .{ .operation = .{ .binding = original, .command = .execute, .steps = 64 } })).operation.operation;
        switch (result.phase) {
            .admitted, .initializing => continue,
            .complete => break result.resulting orelse return error.ActorResourceDefinitionChanged,
            .rejected => return rejection(result.reason),
            .cancelled => return error.ActorResourceDeclarationCancelled,
        }
    } else return error.ActorResourceDeclarationUnresolved;
    return .{ .target = .{ .definition = p.Growth.current_definition, .interpretation = declared.stored.declaration.interpretation, .partition = 0 }, .authorization = declared.properties.authorization };
}

pub fn table(self: Self, offset: u64, name: []const u8, columns: []const u8) !Resource {
    const target = try self.object(offset);
    const sql = try std.fmt.allocPrint(self.arena.allocator(), "CREATE TABLE {s} ({s})", .{ name, columns });
    var prepared = try c.DirectTablePreparedDdl.prepare(self.client.allocator, self.client, self.namespace, sql, .transit, null);
    defer prepared.deinit();
    var result = try prepared.bind(self.client.allocator, self.client, self.first_operation + offset, target.object);
    defer result.deinit();
    (try result.table.admit(self.client)).deinit();
    const expected = for (0..max_declaration_pages) |_| {
        const response = try result.table.operation(self.client, .execute, 64);
        defer response.deinit();
        if (try complete(response.value.result.ddl)) break response.value.result.ddl.committed.resulting.interpretation;
    } else return error.ActorResourceDeclarationUnresolved;
    const found = try self.client.call(.{ .lookup = .{ .namespace = self.namespace, .name = name } });
    defer found.deinit();
    const known = found.value.result.lookup orelse return error.ActorResourceDefinitionChanged;
    if (!std.meta.eql(known.interpretation.interpretation, expected)) return error.ActorResourceDefinitionChanged;
    return .{ .definition = expected, .authorization = known.authorization };
}

//! Conditional binary KV records for private transactional consumers. All
//! changes in a batch share one partition decision and one retained receipt.
const std = @import("std");
const c = @import("transit_catalog");
const p = c.protocol;
const d = p.DataLifecycle;
const KV = c.DirectKVClient;
const Actor = @import("Actor.zig");
pub const Row = struct { bytes: ?[]const u8, revision: ?c.fuze.TableRow.Identity, policy_revision: u64 = 0 };

pub fn read(control: d.Definition, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, key: []const u8) !Row {
    try control.validate();
    try client.connection.object(control.object);
    const read_result = try KV.applyObserved(arena, client, .{ .get = .{ .object = control.object, .key = key } });
    if (read_result.result != .value) return error.ActorProgressUnresolved;
    const result = read_result.result.value;
    if (!std.meta.eql(result.interpretation.interpretation, control) or !std.meta.eql(result.spec, Actor.spec) or
        (result.revision == null) != (result.value == null)) return error.InvalidEffectSource;
    const cell = result.value orelse return .{ .bytes = null, .revision = null, .policy_revision = read_result.policy_revision };
    if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidEffectSource;
    return .{ .bytes = cell.value.atom.bytes, .revision = result.revision, .policy_revision = read_result.policy_revision };
}

pub fn put(key: []const u8, row: Row, bytes: []const u8) c.storage.KVPartition.Change {
    return .{ .put = .{ .key = key, .value = .{ .value = .{ .atom = .{ .bytes = bytes } } }, .expect = if (row.revision == null) .absent else .present, .expected_revision = row.revision } };
}

pub fn write(control: d.Definition, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, changes: []const c.storage.KVPartition.Change) !void {
    // Bind the operation to the complete values and expected revisions. Retrying
    // after a lost reply cannot turn an earlier write into a new transition.
    const binding: d.Binding = .{
        .definition = p.Growth.current_definition,
        .identity = .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = 1 },
        .target = control.object,
        .action = .insert,
        .expected_definition = control,
        .expected_data = null,
        .intent = undefined,
    };
    var mutation = try KV.prepareMutation(arena, binding, Actor.spec, changes);
    const digest = try p.Json.hashBounded("transit.station.control-kv.write.v1", .{ control, mutation.binding.intent }, 4096);
    mutation.binding.identity = Actor.operation(client.connection, digest, 0, "write", 0);
    const result = try KV.apply(arena, client, .{ .mutate = mutation });
    if (result != .operation) return error.ActorProgressUnresolved;
    const receipt = result.operation orelse return error.ActorProgressUnresolved;
    if (!std.meta.eql(receipt.binding, mutation.binding) or receipt.outcome.affected != changes.len) return error.ActorProgressUnresolved;
}

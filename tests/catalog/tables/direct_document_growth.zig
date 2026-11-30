//! A bounded directory scan across 139 independently initialized Document
//! collections, their exact retained read receipts and original typed values.
const std = @import("std");
const c = @import("transit_catalog");
const p = c.protocol;
const d = p.DataLifecycle;
const doc = p.DocumentOperation;
const Tree = c.DirectDocumentTree;
const Catalog = c.DirectDocumentTreeClient;
const Data = c.DirectDocumentClient;
const t = std.testing;

const count = 139;
const first_object = 20000;
const columns = [_]c.fuze.TableSchema.Column{.{ .id = 1, .name = "key", .type = .int64, .nullable = false }};
const replica: [16]u8 = @splat(9);
const path = &.{"answer"};
pub const State = struct { first: Tree.Operation };

fn op(client: c.DirectTableClient, index: u64, offset: u64) d.Operation {
    return .{ .scope = client.connection.scope, .principal = client.connection.principal, .operation = 300000 + index * 4 + offset };
}
fn name(index: u64) !c.TableAuthority.Name {
    var buf: [40]u8 = undefined;
    return .init(try std.fmt.bufPrint(&buf, "growing_document_{d}", .{index}));
}
pub fn declaration(client: c.DirectTableClient, role: u64, index: u64) !Tree.Request {
    const object = first_object + index;
    const intent: Tree.Intent = .{ .namespace = 1, .name = try name(index), .action = .{ .create = .{
        .owner = role,
        .schema = .{ .object = object, .revision = 1, .next_column = 2, .columns = &columns, .primary_key = &.{} },
        .configuration = .{ .partitioning = .{ .count = 1, .key_column = 1, .hash = .sha256_64 }, .profile = .causal_crdt, .shredding = .{ .frequent_path_threshold = 8, .max_shredded_columns = 4, .default_collation = .utf8_binary }, .retention = .{ .max_age_ms = null, .merge_window_revisions = null } },
        .limits = .{ .change_bytes = 65536, .operations_per_change = 32, .path_depth = 16, .read_steps = 4096, .read_bytes = 262144, .unresolved_conflicts = 16 },
    } } };
    return .{ .intent = intent, .binding = .{ .definition = p.Growth.current_definition, .identity = op(client, index, 0), .target = .{ .scope = client.connection.scope, .branch = client.connection.branch, .object = object }, .action = .create, .expected_definition = null, .expected_data = null, .intent = try intent.digest(client.allocator) } };
}
pub fn target(definition: Tree.Definition) doc.Target {
    return .{ .partition = .{ .definition = p.Growth.current_definition, .interpretation = definition.stored.declaration.interpretation, .partition = 0 }, .document = @splat(91) };
}
fn pin(client: c.DirectTableClient, index: u64, selected: doc.Target) doc.Read.Request {
    return .{ .target = selected, .operation = op(client, index, 2), .from_revision = 1, .through_revision = 1, .max_steps = 4096, .max_bytes = 65536 };
}
pub fn writeValue(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, index: u64, selected: doc.Target) !void {
    var value: [8]u8 = undefined;
    std.mem.writeInt(i64, &value, @intCast(42 + index), .little);
    var buf: [1024]u8 = undefined;
    const payload = try c.storage.LogicalDocumentChange.encode(.{ .definition = p.Growth.definition_bytes, .document = selected.document, .replica = replica, .epoch = 1, .sequence = 1, .preceding_sequence = 0, .operations = 1 }, &.{.{ .field = path[0], .value = .{ .kind = .signed, .bytes = &value } }}, &buf);
    const mutation: doc.Mutation = .{ .operation = op(client, index, 1), .target = selected, .payload = c.storage.LogBatch.content(payload), .operations = 1, .lineage = .{ .profile = .causal_crdt, .merge_epoch = 1, .base_revision = 0, .parent_revision = null, .replica = .{ .id = replica, .epoch = 1, .sequence = 1, .preceding_sequence = 0 }, .raw_span = null } };
    const accepted = try Data.apply(arena, client, .{ .apply = .{ .work = .{ .mutation = mutation }, .payload = try c.DirectTableProtocol.Binary.encode(arena.allocator(), payload) } });
    try t.expect(accepted == .receipt and accepted.receipt != null and accepted.receipt.? == .mutation);
    const request = pin(client, index, selected);
    const saved = try Data.apply(arena, client, .{ .apply = .{ .work = .{ .read = request }, .payload = null } });
    try saved.receipt.?.read.requireRequest(request);
}

pub fn write(init: std.process.Init, client: c.DirectTableClient, role: u64, checkpoint: []const u8) !State {
    (try client.call(.initialize)).deinit();
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    var first: Tree.Operation = undefined;
    for (0..count) |i| {
        _ = arena.reset(.retain_capacity);
        const requested = try declaration(client, role, i);
        const saved = try Catalog.save(arena.allocator(), client.connection, requested);
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = checkpoint, .data = saved });
        const loaded = try Catalog.load(init.gpa, saved);
        defer loaded.deinit();
        const original = try loaded.value.work.request(arena.allocator());
        const admitted = (try Catalog.apply(&arena, client, .{ .admit = original })).admitted;
        try t.expectEqual(.admitted, admitted.phase);
        const done = (try Catalog.apply(&arena, client, .{ .operation = .{ .binding = admitted.binding, .command = .execute, .steps = 16 } })).operation.operation;
        try t.expectEqual(.complete, done.phase);
        try t.expectEqual(@as(u32, 1), done.initialized);
        try writeValue(&arena, client, i, target(done.resulting.?));
        if (i == 0) first = done;
    }
    return .{ .first = first };
}

pub fn verifyValue(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, index: u64, selected: doc.Target, close: bool) !void {
    const request = pin(client, index, selected);
    const original = try Data.apply(arena, client, .{ .original = .{ .read = request } });
    const receipt = original.receipt.?.read;
    try receipt.requireRequest(request);
    const cursor = (try Data.apply(arena, client, .{ .causal_cursor = .{ .receipt = receipt, .path = path } })).causal_cursor;
    const value = (try Data.apply(arena, client, .{ .causal_page = .{ .receipt = receipt, .path = path, .cursor = cursor } })).causal_page.?;
    try t.expectEqual(.value, value.status);
    try t.expect(value.cursor.complete and value.kind == .signed and value.alternatives == 1 and value.data.len == 8);
    try t.expectEqual(@as(i64, @intCast(42 + index)), std.mem.readInt(i64, value.data.slice()[0..8], .little));
    if (close) {
        const result = try Data.apply(arena, client, .{ .apply = .{ .work = .{ .read_release = .{ .target = selected, .operation = op(client, index, 3), .read = receipt.handle() } }, .payload = null } });
        try t.expect(result.receipt.? == .read_release);
    }
}

pub fn verify(allocator: std.mem.Allocator, client: c.DirectTableClient, state: State, close: bool) !void {
    var scratch: std.heap.ArenaAllocator = .init(allocator);
    defer scratch.deinit();
    var after: ?u64 = null;
    var basis: ?d.Position = null;
    var seen: u64 = 0;
    while (true) {
        _ = scratch.reset(.retain_capacity);
        const page = (try Catalog.apply(&scratch, client, .{ .list = .{ .namespace = 1, .after = after } })).list;
        if (basis) |at| try t.expectEqualDeep(at, page.position);
        basis = page.position;
        for (page.entries) |slot| if (slot) |entry| {
            _ = scratch.reset(.retain_capacity);
            try t.expectEqual(first_object + seen, entry.stored.declaration.interpretation.object.object);
            try t.expectEqualDeep(try name(seen), entry.properties.name);
            const selected = target(entry);
            try verifyValue(&scratch, client, seen, selected, close);
            seen += 1;
        };
        const next = page.next orelse break;
        if (next <= (after orelse 0) or seen > count) return error.InvalidDocumentCursor;
        after = next;
    }
    try t.expectEqual(@as(u64, count), seen);
    inline for (.{ .inspect, .execute }) |command| {
        const result = try Catalog.apply(&scratch, client, .{ .operation = .{ .binding = state.first.binding, .command = command, .steps = 16 } });
        try t.expectEqualDeep(state.first, result.operation.operation);
    }
}

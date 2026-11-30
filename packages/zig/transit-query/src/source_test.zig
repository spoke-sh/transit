const std = @import("std");
const t = std.testing;
const q = @import("root.zig");
const m = q.fuze.Unified;
const Definition = q.SourceDefinition;
fn pageSource(definition: Definition, basis: q.Basis, cursor: q.UnifiedSource.Cursor, data: anytype, current: anytype, allocator: std.mem.Allocator, batch: *q.UnifiedSource.Batch) !void {
    var fields: [Definition.max_columns]q.fuze.Types.Field = undefined;
    const plan: q.fuze.LogicalQuery.Plan = .{ .schema = try (try definition.schema(&fields)).cloneInto(allocator), .source_basis = try basis.fingerprint(), .projection = &.{0} };
    return q.UnifiedSource.page(definition, plan, basis, cursor, data, current, if (definition.source == .table) 17 else null, allocator, batch);
}
test "declared KV decoders retain full values and distinguish malformed bytes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const d = q.Decoder.decode;
    try t.expectEqual(std.math.minInt(i64), (try d(.{ .type = .int64 }, allocator, &.{ 0, 0, 0, 0, 0, 0, 0, 128 })).value.int64);
    try t.expectEqual(std.math.maxInt(u64), (try d(.{ .type = .uint64 }, allocator, &.{ 255, 255, 255, 255, 255, 255, 255, 255 })).value.uint64);
    try t.expectEqual(@as(u64, 1 << 63), @as(u64, @bitCast((try d(.{ .type = .float64 }, allocator, &.{ 0, 0, 0, 0, 0, 0, 0, 128 })).value.float64)));
    try t.expectEqualStrings("🙂", (try d(.{ .type = .utf8 }, allocator, "🙂")).value.utf8);
    try t.expectEqualSlices(u8, &.{ 0, 255 }, (try d(.{ .type = .binary }, allocator, &.{ 0, 255 })).value.binary);
    try t.expect((try d(.{ .type = .utf8 }, allocator, "")).value.utf8.len == 0);
    try t.expect((try d(.{ .type = .boolean }, allocator, &.{0})).value.boolean == false);
    for ([_]m.Type{ .int64, .uint64, .float64, .boolean }) |data_type| try t.expect((try d(.{ .type = data_type }, allocator, "")) == .type_error);
    try t.expect((try d(.{ .type = .utf8 }, allocator, "\xff")) == .type_error);
    try t.expect((try d(.{ .type = .boolean }, allocator, &.{2})) == .type_error);
    try t.expect((try d(.{ .type = .float64 }, allocator, &.{ 0, 0, 0, 0, 0, 0, 240, 127 })) == .type_error);
    try t.expectError(error.UnsupportedDecoder, d(.{ .version = 2, .type = .binary }, allocator, ""));
}
test "UQS1 binds workspace decoders and refuses the retired Document discriminator" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var output: [Definition.max_bytes]u8 = undefined;
    const kv: Definition = .{ .resource = 7, .source = .{ .kv = .{ .prefix = try q.protocol.Value.init("data/"), .key = .{ .type = .binary }, .value = .{ .type = .uint64 } } } };
    const expected = "UQS1" ++ q.catalog.TableMetadata.definition() ++ "\x07\x00\x00\x00\x00\x00\x00\x00\x01\x05data/\x01\x06\x01\x02";
    try t.expectEqualSlices(u8, expected, try kv.encode(&output));
    try t.expectEqualSlices(u8, &try kv.fingerprint(), &try (try Definition.decode(allocator, expected)).fingerprint());
    var fixture = try @import("direct_query_fixture_test.zig").init(t.allocator, .captured, false);
    defer fixture.deinit();
    const prepared = fixture.bundle.sources[0];
    const table: Definition = .{ .resource = prepared.scope.resource, .source = .{ .table = prepared } };
    for ([_]Definition{ kv, table }) |definition| {
        const bytes = try definition.encode(&output);
        const decoded = try Definition.decode(allocator, bytes);
        try t.expectEqualSlices(u8, &try definition.fingerprint(), &try decoded.fingerprint());
        for (0..bytes.len) |length| {
            if (Definition.decode(allocator, bytes[0..length])) |_| return error.AcceptedTruncatedDefinition else |_| {}
        }
        output[bytes.len] = 0;
        try t.expectError(error.InvalidSourceEncoding, Definition.decode(allocator, output[0 .. bytes.len + 1]));
    }
    @memcpy(output[0..expected.len], expected);
    output[44] = 3;
    try t.expectError(error.UnsupportedSource, Definition.decode(allocator, output[0..expected.len]));
    var changed = kv;
    changed.source.kv.value.version = 2;
    try t.expectError(error.UnsupportedDecoder, changed.encode(&output));
}

test "KV adapters page exact cuts and reject source or decoder substitution" {
    const Memory = @import("source_store_test.zig");
    const source = q.UnifiedSource;
    var store: Memory = .{};
    defer store.deinit();
    for (0..40) |index| {
        var turn = try store.capture();
        var key_bytes: [4]u8 = .{ 'a', 'b', 0, @intCast(index) };
        if (index == 0) key_bytes[0] = 'a' - 1;
        if (index == 39) key_bytes[0] = 'a' + 1;
        var value: [8]u8 = undefined;
        std.mem.writeInt(u64, &value, std.math.maxInt(u64) - index, .little);
        try turn.write(try q.protocol.Value.init(&key_bytes), try q.protocol.Value.init(if (index == 3) &.{255} else &value));
        try store.commit(turn);
    }
    const definition: Definition = .{ .resource = 7, .source = .{ .kv = .{ .prefix = try q.protocol.Value.init("ab"), .key = .{ .type = .binary }, .value = .{ .type = .uint64 } } } };
    var data = try store.capture();
    const cut = try source.basis(definition, data.view.revision);
    var cursor: source.Cursor = .{};
    var count: usize = 0;
    var errors: usize = 0;
    while (!cursor.done) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var batch: source.Batch = .{};
        try pageSource(definition, cut, cursor, &data, &data, arena.allocator(), &batch);
        for (batch.engine().rows) |row| {
            count += 1;
            try t.expectEqual(@as(u8, @intCast(count)), row.cells[0].value.atom.bytes[3]);
            if (row.cells[1] == .type_error) errors += 1 else try t.expectEqual(std.math.maxInt(u64) - count, row.cells[1].value.atom.unsigned);
        }
        cursor = batch.next;
        batch.deinit();
    }
    try t.expectEqual(@as(usize, 38), count);
    try t.expectEqual(@as(usize, 1), errors);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var batch: source.Batch = .{};
    var changed = definition;
    changed.source.kv.value.type = .binary;
    try t.expectError(error.SourceChanged, pageSource(changed, cut, .{}, &data, &data, arena.allocator(), &batch));
    store.denied = true;
    try t.expectError(error.AccessDenied, pageSource(definition, cut, .{}, &data, &data, arena.allocator(), &batch));
    store.denied = false;
}

test "independent UQS1 fixtures preserve KV and Table workspace declarations" {
    const Case = struct { kind: []const u8, wire_hex: []const u8, digest: []const u8 };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const fixture = try std.json.parseFromSlice([]const Case, allocator, @embedFile("fixtures/sources.json"), .{});
    for (fixture.value) |item| {
        var bytes: [Definition.max_bytes]u8 = undefined;
        const encoded = try std.fmt.hexToBytes(&bytes, item.wire_hex);
        const definition = try Definition.decode(allocator, encoded);
        try t.expectEqualStrings(item.kind, @tagName(definition.source));
        var expected: [32]u8 = undefined;
        _ = try std.fmt.hexToBytes(&expected, item.digest);
        try t.expectEqualSlices(u8, &expected, &try definition.fingerprint());
    }
}

// Direct Table page, exact-interpretation and predicate checks run against the
// public service in tests/query/tables/direct_table_predicates.zig and direct_captured_query.zig.

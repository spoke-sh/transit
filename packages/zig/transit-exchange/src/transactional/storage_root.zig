//! Private direct-data composition, independent of Station and effect dispatch.
pub const data = @import("transit_data_client");
pub const records = @import("Records.zig");
pub const Publication = @import("Publication.zig");
pub const Store = @import("Store.zig");
pub const Reader = @import("Reader.zig");
pub const Admission = @import("Admission.zig");
pub const Lifecycle = @import("Lifecycle.zig");
pub const Holds = @import("Holds.zig");
pub const Retirement = @import("Retirement.zig");

test {
    _ = Store;
    _ = Admission;
    _ = Lifecycle;
    _ = Holds;
    _ = Retirement;
}

test "private storage keys agree with independent full-width identity fixtures" {
    const std = @import("std");
    const Fixture = struct {
        original: records.Original,
        storage_keys: []const struct { kind: Store.KeyKind, direction: records.Direction, ordinal: u64, key: [32]u8 },
        hold_key: [32]u8,
        storage_token: [16]u8,
    };
    const corpus = try std.json.parseFromSlice(Fixture, std.testing.allocator, @embedFile("fixtures.json"), .{ .ignore_unknown_fields = true });
    defer corpus.deinit();
    for (corpus.value.storage_keys) |vector| {
        try std.testing.expectEqualDeep(vector.key, try Store.manifestKey(corpus.value.original, vector.kind, vector.direction, vector.ordinal));
    }
    const capture = corpus.value.original.capture;
    try std.testing.expectEqualDeep(corpus.value.hold_key, try Store.holdKey(corpus.value.original, .{ .scope = capture.scope, .principal = capture.principal, .operation = 300 }));
    const selected = try Store.key(.{ .scope = capture.scope, .branch = 1, .audience = 1, .principal = capture.principal, .role = null }, @splat(1), capture);
    try std.testing.expectEqualDeep(corpus.value.storage_token, selected.token);
}

test "reader rejects a zero-member seal before descriptor lookup" {
    const std = @import("std");
    const corpus = try std.json.parseFromSlice(struct { original: records.Original }, std.testing.allocator, @embedFile("fixtures.json"), .{ .ignore_unknown_fields = true });
    defer corpus.deinit();
    var head = try Publication.Head.init(corpus.value.original);
    head.request_seal = .{ .capture = head.original.capture, .direction = .request, .coverage = head.request, .witness = .{ .bytes = 1, .sha256 = @splat(1) } };
    // No connection exists: invalid saved input must reject before any I/O.
    var store = Store.init(std.testing.allocator, undefined);
    defer store.deinit();
    const snapshot: Store.Snapshot = .{ .head = head, .position = .{ .partition = 1, .next_lsn = 1 }, .revision = try data.catalog.storage.TableDmlIntent.insertIdentity(head.original.capture, 0) };
    try std.testing.expectError(error.InvalidExchangeCoverage, Reader.prepare(&store, snapshot, .request, 1, @splat(1), 100));
}

test "persisted writer and reader progress require explicit compatibility" {
    const std = @import("std");
    const p = data.catalog.protocol;
    inline for (.{ Store.Progress, Reader.Progress, Lifecycle.Progress, Holds.Progress, Retirement.Progress }) |Progress| {
        const encoded = try p.Json.valueAlloc(std.testing.allocator, Progress.initial);
        defer std.testing.allocator.free(encoded);
        const first = std.mem.indexOfScalar(u8, encoded, ',').?;
        const missing = try std.mem.concat(std.testing.allocator, u8, &.{ "{", encoded[first + 1 ..] });
        defer std.testing.allocator.free(missing);
        try std.testing.expectError(error.MissingField, p.Json.parseFromSliceOwned(Progress, std.testing.allocator, missing));
        const foreign = try std.mem.replaceOwned(u8, std.testing.allocator, encoded, @tagName(p.Growth.current_definition), "foreign");
        defer std.testing.allocator.free(foreign);
        try std.testing.expectError(error.InvalidJsonShape, p.Json.parseFromSliceOwned(Progress, std.testing.allocator, foreign));
    }
}

//! Private direct-data composition, independent of Station and effect dispatch.
pub const data = @import("transit_data_client");
pub const records = @import("Records.zig");
pub const Publication = @import("Publication.zig");
pub const Store = @import("Store.zig");
pub const Reader = @import("Reader.zig");

test {
    _ = Store;
}

test "private storage keys agree with independent full-width identity fixtures" {
    const std = @import("std");
    const Fixture = struct {
        original: records.Original,
        storage_keys: []const struct { kind: Store.KeyKind, direction: records.Direction, ordinal: u64, key: [32]u8 },
        storage_token: [16]u8,
    };
    const corpus = try std.json.parseFromSlice(Fixture, std.testing.allocator, @embedFile("fixtures.json"), .{ .ignore_unknown_fields = true });
    defer corpus.deinit();
    for (corpus.value.storage_keys) |vector| {
        try std.testing.expectEqualDeep(vector.key, try Store.manifestKey(corpus.value.original, vector.kind, vector.direction, vector.ordinal));
    }
    const capture = corpus.value.original.capture;
    const selected = try Store.key(.{ .scope = capture.scope, .branch = 1, .audience = 1, .principal = capture.principal, .role = null }, @splat(1), capture);
    try std.testing.expectEqualDeep(corpus.value.storage_token, selected.token);
}

const std = @import("std");
const t = std.testing;
const Index = @import("index_fixture.zig");
const m = @import("LogicalChange.zig");
const seq = @import("CausalSequence.zig");
const Tree = seq.Sequence(Index);

fn id(rank: u64, ordinal: u16) m.Dot {
    return .{ .replica = @splat(17), .sequence = rank, .ordinal = ordinal };
}
fn text(tree: *Tree, store: *Index.Store, owner: m.Dot, max_bytes: u32, out: []u8) ![]const u8 {
    var cursor: seq.Cursor = .{};
    var end: usize = 0;
    while (true) switch (try tree.read(store, .text, owner, &cursor, max_bytes)) {
        .progress => {},
        .complete => return out[0..end],
        .element => return error.WrongSequenceKind,
        .text => |part| {
            try t.expect(std.unicode.utf8ValidateSlice(part.slice()));
            try t.expect(std.mem.allEqual(u8, part.data[part.len..], 0));
            @memcpy(out[end..][0..part.len], part.slice());
            end += part.len;
        },
    };
}
test "paged text converges under concurrent interior inserts and original-span erasure" {
    const owner = id(1, 0);
    const span = id(2, 0);
    for ([_]bool{ false, true }) |reverse| {
        var store: Index.Store = .{};
        defer store.deinit();
        var tree: Tree = .{ .index = .{}, .limit = 4000 };
        const raw = @as([239]u8, @splat('a')) ++ "🌊yz";
        try tree.insert(&store, .text, owner, 1, span, .{}, raw);
        const original = tree.index;
        try t.expectError(error.InvalidSpanBoundary, tree.insert(&store, .text, owner, 1, id(5, 0), .{ .span = span, .offset = 240 }, "invalid"));
        try t.expectError(error.InvalidSpanBoundary, tree.erase(&store, .text, owner, .{ .span = span, .start = 239, .end = 241 }));
        const siblings = if (reverse) [_]u16{ 0, 1 } else [_]u16{ 1, 0 };
        for (siblings) |ordinal| {
            try tree.insert(&store, .text, owner, 1, id(3, ordinal), .{ .span = span, .offset = 239 }, if (ordinal == 0) "A" else "B");
        }
        const deletion: seq.Range = .{ .span = span, .start = 238, .end = 244 };
        try t.expectError(error.DocumentWrongDependency, tree.erase(&store, .text, id(99, 0), deletion));
        try tree.erase(&store, .text, owner, deletion);
        try tree.erase(&store, .text, owner, deletion);
        var buffer: [512]u8 = undefined;
        try t.expectEqualStrings(@as([238]u8, @splat('a')) ++ "BAz", try text(&tree, &store, owner, 17, &buffer));
        tree.index = original;
        try t.expectEqualStrings(raw, try text(&tree, &store, owner, 240, &buffer));
        try t.expectEqualStrings(raw, try text(&tree, &store, owner, 4, &buffer));
    }
}
test "paged list returns stable element identities and retains descendants of deleted elements" {
    var store: Index.Store = .{};
    defer store.deinit();
    var tree: Tree = .{ .index = .{}, .limit = 300 };
    const owner = id(1, 0);
    const first = id(2, 0);
    const child = id(3, 0);
    const sibling = id(4, 0);
    try tree.insert(&store, .list, owner, 1, first, .{}, "");
    try tree.insert(&store, .list, owner, 1, child, .{ .span = first, .offset = 1 }, "");
    try tree.insert(&store, .list, owner, 1, sibling, .{}, "");
    try tree.erase(&store, .list, owner, .{ .span = first, .start = 0, .end = 1 });
    var cursor: seq.Cursor = .{};
    var seen: usize = 0;
    const expected = [_]m.Dot{ sibling, child };
    while (true) switch (try tree.read(&store, .list, owner, &cursor, 0)) {
        .progress => {},
        .complete => break,
        .element => |value| {
            try t.expect(seen < expected.len);
            try t.expectEqualDeep(expected[seen], value);
            seen += 1;
        },
        .text => return error.WrongSequenceKind,
    };
    try t.expectEqual(expected.len, seen);
    cursor = .{};
    tree.limit = tree.steps;
    try t.expectError(error.DocumentEvaluationBudget, tree.read(&store, .list, owner, &cursor, 0));
}

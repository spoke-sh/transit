const std = @import("std");
const t = std.testing;
const SpanText = @import("SpanText.zig").SpanText;
const SpanKey = @import("SpanText.zig").SpanKey;
const Boundary = @import("SpanText.zig").Boundary;
const Operation = @import("SpanText.zig").Operation;

test "span text supports large spans interior splitting deletes and bounded sequence reads" {
    var doc = SpanText.init(t.allocator);
    defer doc.deinit();

    // Insert a >96-byte span (exceeding the legacy 96-byte scalar limit).
    const base_text =
        "Alpha-Alpha-Alpha-Alpha-Alpha-Alpha-Alpha-Alpha-Alpha-Alpha-" ++
        "Omega-Omega-Omega-Omega-Omega-Omega-Omega-Omega-Omega-Omega-";
    try t.expect(base_text.len > 96);
    const root_key: SpanKey = .{ .sequence = 1, .replica = @splat(10) };
    try t.expectEqual(.applied, try doc.apply(.{
        .insert = .{
            .span = root_key,
            .after = null,
            .utf8 = base_text,
        },
    }));
    // Duplicate apply with identical content returns `.duplicate`.
    try t.expectEqual(.duplicate, try doc.apply(.{
        .insert = .{
            .span = root_key,
            .after = null,
            .utf8 = base_text,
        },
    }));
    // Conflicting reuse of the same SpanKey fails.
    try t.expectError(error.SpanIdentityConflict, doc.apply(.{
        .insert = .{
            .span = root_key,
            .after = null,
            .utf8 = "different",
        },
    }));

    // Insert UTF-8 multibyte text inside `root_key` at byte offset 6 ("Alpha-").
    const mid_key: SpanKey = .{ .sequence = 2, .replica = @splat(20) };
    try t.expectEqual(.applied, try doc.apply(.{
        .insert = .{
            .span = mid_key,
            .after = .{ .span = root_key, .byte_offset = 6 },
            .utf8 = "[Δ-middle]",
        },
    }));

    // Delete bytes 6..12 ("Alpha-") of the original `root_key` span.
    try t.expectEqual(.applied, try doc.apply(.{
        .delete = .{
            .span = root_key,
            .start_byte = 6,
            .end_byte = 12,
        },
    }));

    const materialized = try doc.materializeAlloc(t.allocator);
    defer t.allocator.free(materialized);
    try t.expect(std.mem.startsWith(u8, materialized, "Alpha-[Δ-middle]Alpha-"));

    // Read in bounded steps (1 step at a time, 32-byte buffer) and verify exact reconstruction.
    var reconstructed: std.ArrayListUnmanaged(u8) = .empty;
    defer reconstructed.deinit(t.allocator);
    var piece_idx: usize = 0;
    var byte_in_piece: u32 = 0;
    var buf: [32]u8 = undefined;
    while (true) {
        const step = try doc.readBounded(piece_idx, byte_in_piece, 1, &buf);
        try t.expect(step.steps_taken <= 1);
        try reconstructed.appendSlice(t.allocator, buf[0..step.bytes_written]);
        piece_idx = step.next_piece;
        byte_in_piece = step.next_byte_in_piece;
        if (step.complete) break;
    }
    try t.expectEqualStrings(materialized, reconstructed.items);
}

test "span text converges across all 24 permutations of 4 concurrent operations" {
    const base_key: SpanKey = .{ .sequence = 1, .replica = @splat(1) };
    const base_op: Operation = .{
        .insert = .{
            .span = base_key,
            .after = null,
            .utf8 = "HelloWorld",
        },
    };

    const concurrent_ops = [4]Operation{
        // 0: Insert " Brave" at offset 5 (after "Hello")
        .{
            .insert = .{
                .span = .{ .sequence = 2, .replica = @splat(10) },
                .after = .{ .span = base_key, .byte_offset = 5 },
                .utf8 = " Brave",
            },
        },
        // 1: Concurrent insert " New" also at offset 5 (after "Hello") from higher replica
        .{
            .insert = .{
                .span = .{ .sequence = 2, .replica = @splat(20) },
                .after = .{ .span = base_key, .byte_offset = 5 },
                .utf8 = " New",
            },
        },
        // 2: Insert "!" at offset 10 (after "World")
        .{
            .insert = .{
                .span = .{ .sequence = 3, .replica = @splat(15) },
                .after = .{ .span = base_key, .byte_offset = 10 },
                .utf8 = "!",
            },
        },
        // 3: Delete "loWo" (bytes 3..7 of "HelloWorld")
        .{
            .delete = .{
                .span = base_key,
                .start_byte = 3,
                .end_byte = 7,
            },
        },
    };

    const permutations = [24][4]usize{
        .{ 0, 1, 2, 3 }, .{ 0, 1, 3, 2 }, .{ 0, 2, 1, 3 }, .{ 0, 2, 3, 1 }, .{ 0, 3, 1, 2 }, .{ 0, 3, 2, 1 },
        .{ 1, 0, 2, 3 }, .{ 1, 0, 3, 2 }, .{ 1, 2, 0, 3 }, .{ 1, 2, 3, 0 }, .{ 1, 3, 0, 2 }, .{ 1, 3, 2, 0 },
        .{ 2, 0, 1, 3 }, .{ 2, 0, 3, 1 }, .{ 2, 1, 0, 3 }, .{ 2, 1, 3, 0 }, .{ 2, 3, 0, 1 }, .{ 2, 3, 1, 0 },
        .{ 3, 0, 1, 2 }, .{ 3, 0, 2, 1 }, .{ 3, 1, 0, 2 }, .{ 3, 1, 2, 0 }, .{ 3, 2, 0, 1 }, .{ 3, 2, 1, 0 },
    };

    var expected: ?[]u8 = null;
    defer if (expected) |e| t.allocator.free(e);

    for (permutations) |perm| {
        var doc = SpanText.init(t.allocator);
        defer doc.deinit();
        _ = try doc.apply(base_op);
        for (perm) |idx| {
            _ = try doc.apply(concurrent_ops[idx]);
        }
        const text = try doc.materializeAlloc(t.allocator);
        if (expected == null) {
            expected = text;
            try t.expectEqualStrings("Hel New Braverld!", text);
        } else {
            defer t.allocator.free(text);
            try t.expectEqualStrings(expected.?, text);
        }
    }
}

test "span siblings distinguish full replica bits and ordinals under reordering" {
    const lower: SpanKey = .{ .sequence = 9, .replica = [_]u8{1} ++ @as([15]u8, @splat(0)), .ordinal = 2 };
    const higher: SpanKey = .{ .sequence = 9, .replica = [_]u8{2} ++ @as([15]u8, @splat(0)), .ordinal = 1 };
    var later = higher;
    later.ordinal = 2;
    const inserts = [_]Operation{
        .{ .insert = .{ .span = lower, .after = null, .utf8 = "a" } },
        .{ .insert = .{ .span = higher, .after = null, .utf8 = "b" } },
        .{ .insert = .{ .span = later, .after = null, .utf8 = "c" } },
    };
    for ([_][3]usize{ .{ 0, 1, 2 }, .{ 2, 0, 1 }, .{ 1, 2, 0 } }) |order| {
        var text = SpanText.init(t.allocator);
        defer text.deinit();
        for (order) |i| _ = try text.apply(inserts[i]);
        const rendered = try text.materializeAlloc(t.allocator);
        defer t.allocator.free(rendered);
        try t.expectEqualStrings("cba", rendered);
        _ = try text.apply(.{ .delete = .{ .span = higher, .start_byte = 0, .end_byte = 1 } });
        const deleted = try text.materializeAlloc(t.allocator);
        defer t.allocator.free(deleted);
        try t.expectEqualStrings("ca", deleted);
    }
}

test "failed child insertion preserves the original piece boundary and accepts an exact retry" {
    var backing = std.testing.FailingAllocator.init(t.allocator, .{});
    var text = SpanText.init(backing.allocator());
    defer text.deinit();
    const parent: SpanKey = .{ .sequence = 1, .replica = @splat(8) };
    const child: Operation = .{ .insert = .{ .span = .{ .sequence = 2, .replica = @splat(9) }, .after = .{ .span = parent, .byte_offset = 2 }, .utf8 = "x" } };
    _ = try text.apply(.{ .insert = .{ .span = parent, .after = null, .utf8 = "abcd" } });
    backing.fail_index = backing.alloc_index;
    try t.expectError(error.OutOfMemory, text.apply(child));
    try t.expectEqual(1, text.totalPieceCount());
    const before = try text.materializeAlloc(t.allocator);
    defer t.allocator.free(before);
    try t.expectEqualStrings("abcd", before);
    backing.fail_index = std.math.maxInt(usize);
    try t.expectEqual(.applied, try text.apply(child));
    const after = try text.materializeAlloc(t.allocator);
    defer t.allocator.free(after);
    try t.expectEqualStrings("abxcd", after);
}

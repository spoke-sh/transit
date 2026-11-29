//! Canonical schema-bound payload for a projected exceptional scalar cell.
//! The surrounding relational plan supplies the exact field. Variable scalar
//! values borrow its bytes and the caller owns the bounded alternative array.
const std = @import("std");
const t = @import("Types.zig");
pub const Alternatives = [t.Query.max_conflicts]t.Values.Alternative;

pub fn isExceptional(cell: t.Values.Cell) bool {
    return cell != .value and cell != .null;
}

pub fn state(bytes: []const u8) !t.State {
    if (bytes.len == 0) return error.InvalidRelationalSourceRow;
    return switch (std.enums.fromInt(t.State, bytes[0]) orelse return error.InvalidRelationalSourceRow) {
        .missing => .missing,
        .type_error => .type_error,
        .conflict => .conflict,
        else => error.InvalidRelationalSourceRow,
    };
}

pub fn length(cell: t.Values.Cell, field: t.Field) !usize {
    if (!isExceptional(cell)) return error.InvalidRelationalSourceRow;
    var scratch: [128]u8 = undefined;
    var count: std.Io.Writer.Discarding = .init(&scratch);
    try t.Codec.writeBound(cell, field, &count.writer);
    const n = count.fullCount();
    if (n > (t.Limits{}).value_bytes) return error.RelationalResidentBudget;
    return @intCast(n);
}

pub fn decode(bytes: []const u8, field: t.Field, alternatives: []t.Values.Alternative) !t.Values.Cell {
    _ = try state(bytes);
    var scratch = std.heap.FixedBufferAllocator.init(std.mem.sliceAsBytes(alternatives));
    return t.Codec.decodeBoundBorrowingBytes(scratch.allocator(), field, bytes) catch |err|
        if (err == error.OutOfMemory) error.InvalidRelationalSourceRow else err;
}

test "bounded projected state payloads preserve identities, constraints and source bytes" {
    const field: t.Field = .{ .name = "data", .nullable = true, .optional = true, .type = .json };
    const cases = [_]t.Values.Cell{ .missing, .{ .type_error = .binary }, .{ .conflict = &.{
        .{ .replica = std.math.maxInt(u128), .counter = 1, .ordinal = 17, .value = .{ .value = .{ .json = "{\"n\":9007199254740993}" } } },
        .{ .replica = 3, .counter = 9, .value = .null },
    } } };
    var wire: [128]u8 = undefined;
    var alternatives: Alternatives = undefined;
    for (cases) |value| {
        const bytes = try t.Codec.encodeBound(value, field, &wire);
        try std.testing.expectEqual(bytes.len, try length(value, field));
        try std.testing.expectEqualDeep(value, try decode(bytes, field, &alternatives));
    }
    var required = field;
    required.optional = false;
    try std.testing.expectError(error.MissingRequiredField, decode(&.{0}, required, &alternatives));
    try std.testing.expectError(error.InvalidRelationalSourceRow, decode(&.{1}, field, &alternatives));
}

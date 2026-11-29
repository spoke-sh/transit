//! Shared Arrow representation of exact causal assignment identities.
const std = @import("std");
const a = @import("root.zig").arrow;

pub const replica_type: a.DataType = .{ .fixed_size_binary = .{ .byte_width = 16 } };
pub const ordinal_type: a.DataType = .{ .uint16 = {} };

pub fn encode(allocator: std.mem.Allocator, replicas: []const u128) !a.ArrayRef {
    var builder = try a.FixedSizeBinaryBuilder.init(allocator, 16, replicas.len);
    defer builder.deinit();
    for (replicas) |replica| {
        var bytes: [16]u8 = undefined;
        std.mem.writeInt(u128, &bytes, replica, .big);
        try builder.append(&bytes);
    }
    return builder.finish();
}

pub fn readReplica(data: *const a.ArrayData, index: usize) !u128 {
    if (data.isNull(index)) return error.InvalidArrowResult;
    const bytes = try (a.FixedSizeBinaryArray{ .data = data }).value(index);
    if (bytes.len != 16) return error.InvalidArrowResult;
    return std.mem.readInt(u128, bytes[0..16], .big);
}

pub fn readOrdinal(data: *const a.ArrayData, index: usize) !u16 {
    if (data.isNull(index)) return error.InvalidArrowResult;
    return (a.UInt16Array{ .data = data }).value(index);
}

//! Owned Arrow cells and scalar encodings for C ABI results.
const std = @import("std");
const f = @import("transit_fuze");
pub fn decimal(allocator: std.mem.Allocator, value: anytype) ![]const u8 {
    return std.fmt.allocPrint(allocator, "{d}", .{value});
}
/// Owned logical cells and descriptors from one complete plain IPC segment.
/// Exact scalar bits and recursive states share the neutral logical JSON codec.
pub const ArrowCell = struct { rows: u8, columns: u8, name: []const u8, type: f.Types.Type, value: f.LogicalJson.Cell };
pub fn arrowCellBounded(allocator: std.mem.Allocator, bytes: []const u8, row: u32, column: u32, limit: usize) !ArrowCell {
    if (bytes.len == 0 or bytes.len > limit) return error.InvalidArrowResult;
    var workspace: [f.LogicalArrow.working_bytes]u8 = undefined;
    var metadata = try f.LogicalInspect.infer(allocator, bytes, &workspace);
    defer metadata.deinit();
    const fields = metadata.descriptor.type.structure;
    if (column >= fields.len) return error.InvalidColumn;
    if (row >= metadata.rows) return error.InvalidRow;
    var batch = try f.LogicalInspect.decode(allocator, metadata.descriptor.type, bytes, metadata.rows, &workspace);
    defer batch.deinit();
    return .{ .rows = metadata.rows, .columns = @intCast(fields.len), .name = try allocator.dupe(u8, fields[column].name), .type = try fields[column].type.cloneInto(allocator), .value = try f.LogicalJson.foreignCell(allocator, batch.rows[row].cells[column], fields[column].type) };
}
pub fn hex(allocator: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    const output = try allocator.alloc(u8, bytes.len * 2);
    const digits = "0123456789abcdef";
    for (bytes, 0..) |byte, index| {
        output[index * 2] = digits[byte >> 4];
        output[index * 2 + 1] = digits[byte & 15];
    }
    return output;
}

//! Bounded binary values in signed direct data requests and responses.
const std = @import("std");
/// Canonical padded RFC 4648 base64, never a JSON byte string or number array.
const Binary = @This();
const max_work_bytes = @import("TransitLog.zig").max_payload_bytes;
pub const json_schema_text_bounds = .{ .base64 = 4 * ((max_work_bytes + 2) / 3) };
base64: []const u8,
pub fn encode(allocator: std.mem.Allocator, bytes: []const u8) !Binary {
    if (bytes.len > max_work_bytes) return error.TablePayloadTooLarge;
    const output = try allocator.alloc(u8, std.base64.standard.Encoder.calcSize(bytes.len));
    return .{ .base64 = std.base64.standard.Encoder.encode(output, bytes) };
}
pub fn decode(self: Binary, allocator: std.mem.Allocator, limit: usize) ![]const u8 {
    if (self.base64.len > std.base64.standard.Encoder.calcSize(@min(limit, max_work_bytes))) return error.TablePayloadTooLarge;
    const size = std.base64.standard.Decoder.calcSizeForSlice(self.base64) catch return error.InvalidTableBinary;
    if (size > limit or size > max_work_bytes) return error.TablePayloadTooLarge;
    const output = try allocator.alloc(u8, size);
    errdefer allocator.free(output);
    std.base64.standard.Decoder.decode(output, self.base64) catch return error.InvalidTableBinary;
    // Reject ignored pad bits and alternate spellings before any admission.
    if (output.len > 0) {
        const rem: usize = if (output.len % 3 == 0) 3 else output.len % 3;
        var tail: [4]u8 = undefined;
        if (!std.mem.eql(u8, std.base64.standard.Encoder.encode(&tail, output[output.len - rem ..]), self.base64[self.base64.len - 4 ..])) return error.InvalidTableBinary;
    }
    return output;
}

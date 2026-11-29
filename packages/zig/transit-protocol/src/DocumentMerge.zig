//! Exact publication head and retained inputs to a same-document versioned
//! merge. The canonical bytes are retained as the accepted revision's lineage.
const std = @import("std");
const p = @import("root.zig");
const doc = @import("DocumentOperation.zig");
pub const magic = "DMERGE01";
pub const max_bytes = 32768;
pub const Inputs = struct {
    expected: doc.Cut,
    base: doc.Read.Receipt,
    left: doc.Read.Receipt,
    right: doc.Read.Receipt,

    pub fn validate(self: Inputs) !void {
        try self.expected.validate();
        for ([_]doc.Read.Receipt{ self.base, self.left, self.right }) |pin| {
            try pin.validate();
            if (!std.meta.eql(pin.request.target, self.expected.target) or pin.request.from_revision != pin.through_revision or
                pin.through_revision < self.expected.retained_from or pin.through_revision > self.expected.accepted_revision or
                pin.cut.merge_epoch != self.expected.merge_epoch or pin.request.operation.principal != self.base.request.operation.principal) return error.InvalidDocumentMerge;
        }
        if (self.base.through_revision >= self.left.through_revision or self.left.through_revision >= self.right.through_revision) return error.InvalidDocumentMerge;
    }

    pub fn encode(self: Inputs, out: []u8) ![]const u8 {
        try self.validate();
        if (out.len < 40) return error.InvalidDocumentMerge;
        out[0..8].* = magic.*;
        out[8..40].* = p.Growth.definition_bytes;
        var writer: std.Io.Writer = .fixed(out[40..@min(out.len, max_bytes)]);
        var encoder: std.json.Stringify = .{ .writer = &writer };
        try p.Json.write(self, &encoder);
        return out[0 .. 40 + writer.buffered().len];
    }
    pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) !Inputs {
        if (bytes.len <= 40 or bytes.len > max_bytes or !std.mem.eql(u8, bytes[0..8], magic)) return error.InvalidDocumentMerge;
        if (!std.mem.eql(u8, bytes[8..40], &p.Growth.definition_bytes)) return error.IncompatibleDefinition;
        const parsed = try p.Json.parseFromSlice(Inputs, allocator, bytes[40..]);
        defer parsed.deinit();
        var canonical: [max_bytes]u8 = undefined;
        if (!std.mem.eql(u8, try parsed.value.encode(&canonical), bytes)) return error.InvalidDocumentMerge;
        return parsed.value;
    }
};

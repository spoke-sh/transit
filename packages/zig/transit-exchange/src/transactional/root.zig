//! Internal, offline capture profile. Deliberately separate from the deployed
//! Exchange root: only neutral protocol types enter this compilation unit.
const std = @import("std");
pub const records = @import("Records.zig");
pub const Model = @import("Model.zig");
pub const Publication = @import("Publication.zig");
const p = records.p;

pub const Record = struct {
    definition: p.Growth.Definition,
    body: union(enum) {
        original: records.Original,
        chunk: records.Chunk,
        seal: records.Seal,
        pending: records.Pending,
        hold: records.Hold,
        progress: Model,
        step: Model.Step,
        preparation: Publication.Preparation,
        head: Publication.Head,
        lineage: records.Lineage,
    },

    pub fn validate(self: Record) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        switch (self.body) {
            inline else => |value| try value.validate(),
        }
    }
    pub fn encode(self: Record, output: []u8) ![]const u8 {
        try self.validate();
        var writer: std.Io.Writer = .fixed(output[0..@min(output.len, records.record_bytes)]);
        var json: std.json.Stringify = .{ .writer = &writer };
        try p.Json.write(self, &json);
        return writer.buffered();
    }
    pub fn decode(bytes: []const u8, scratch: []u8) !Record {
        if (bytes.len == 0 or bytes.len > records.record_bytes) return error.InvalidExchangeRecord;
        var fixed: std.heap.FixedBufferAllocator = .init(scratch[0..@min(scratch.len, records.scratch_bytes)]);
        const parsed = try p.Json.parseFromSlice(Record, fixed.allocator(), bytes);
        defer parsed.deinit();
        try parsed.value.validate();
        if (!p.Json.eqlSlice(bytes, parsed.value)) return error.InvalidExchangeRecord;
        // All fields are value types, including the native definition enum.
        return parsed.value;
    }
};

test {
    _ = @import("model_test.zig");
}

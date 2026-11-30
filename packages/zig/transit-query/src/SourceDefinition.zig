//! Owned identities and borrowed declaration arrays. Canonical UQS1 binds every
//! decoder and projection; source definitions never grant access or execution.
const std = @import("std");
const q = @import("root.zig");
const p = q.protocol;
const m = q.fuze.Unified;
const t = q.fuze.Types;
const Self = @This();
pub const max_bytes = 47 + q.TableSource.max_bytes;
pub const max_decoder_bytes = 8192;
pub const max_columns = q.fuze.TableSchema.max_columns;
pub const Kind = enum(u8) { kv = 1, table = 2 };
version: u8 = 1,
resource: u64,
source: union(Kind) {
    kv: struct { prefix: p.Value, key: Decoder, value: Decoder },
    table: q.TableSource,
},
pub const Decoder = struct {
    version: u8 = 1,
    type: m.Type,
    pub fn validate(self: Decoder) !void {
        if (self.version != 1) return error.UnsupportedDecoder;
    }
};
pub fn schema(self: Self, output: *[max_columns]t.Field) !t.Type {
    if (self.version != 1) return error.UnsupportedSource;
    if (self.resource == 0 or self.resource > p.max_counter) return error.InvalidQuerySource;
    const count: usize = switch (self.source) {
        .kv => |kv| blk: {
            try kv.prefix.validate();
            if (kv.prefix.len > p.Growth.key_bytes) return error.InvalidQueryPrefix;
            try kv.key.validate();
            try kv.value.validate();
            output[0] = .{ .name = "key", .type = t.Type.fromQuery(kv.key.type), .nullable = true, .optional = true };
            output[1] = .{ .name = "value", .type = t.Type.fromQuery(kv.value.type), .nullable = true, .optional = true };
            break :blk 2;
        },
        .table => |table| {
            try table.validate();
            if (self.resource != table.scope.resource) return error.InvalidQuerySource;
            return table.row_type;
        },
    };
    const result: t.Type = .{ .structure = output[0..count] };
    try result.validate(.{});
    return result;
}
pub fn kind(self: Self) m.SourceKind {
    return @fromBackingInt(@intCast(@backingInt(std.meta.activeTag(self.source))));
}
pub fn semantics(self: Self) []const q.fuze.ColumnSemantics {
    return if (self.source == .table) self.source.table.semantics else &.{};
}
pub fn collations(self: Self) q.fuze.QueryCollations {
    return if (self.source == .table) self.source.table.collations else .{};
}
pub fn encode(self: Self, output: []u8) ![]const u8 {
    var columns: [max_columns]t.Field = undefined;
    _ = try self.schema(&columns);
    var writer: std.Io.Writer = .fixed(output[0..@min(output.len, max_bytes)]);
    try writer.writeAll("UQS1");
    try writer.writeAll(&q.catalog.TableMetadata.definition());
    try writer.writeInt(u64, self.resource, .little);
    try writer.writeByte(@backingInt(std.meta.activeTag(self.source)));
    switch (self.source) {
        .kv => |kv| {
            try writer.writeByte(@intCast(kv.prefix.len));
            try writer.writeAll(kv.prefix.slice());
            try writer.writeAll(&.{ kv.key.version, @backingInt(kv.key.type), kv.value.version, @backingInt(kv.value.type) });
        },
        .table => |table| {
            var bytes: [q.TableSource.max_bytes]u8 = undefined;
            const encoded = try table.encode(&bytes);
            try writer.writeInt(u16, @intCast(encoded.len), .little);
            try writer.writeAll(encoded);
        },
    }
    if (writer.end > max_bytes or (self.source != .table and writer.end > max_decoder_bytes)) return error.SourceDefinitionTooLarge;
    return writer.buffered();
}
pub fn fingerprint(self: Self) ![32]u8 {
    if (self.source == .table) {
        if (self.version != 1) return error.UnsupportedSource;
        if (self.resource != self.source.table.scope.resource) return error.InvalidQuerySource;
        return self.source.table.fingerprint();
    }
    var bytes: [max_bytes]u8 = undefined;
    const encoded = try self.encode(&bytes);
    return m.sourceFingerprint(encoded);
}
/// Every decoded slice belongs to allocator; use a bounded request arena.
pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) !Self {
    if (bytes.len > max_bytes) return error.SourceDefinitionTooLarge;
    var reader: std.Io.Reader = .fixed(bytes);
    if (!std.mem.eql(u8, try reader.take(4), "UQS1")) return error.InvalidSourceEncoding;
    if (!std.mem.eql(u8, try reader.take(32), &q.catalog.TableMetadata.definition())) return error.IncompatibleDefinition;
    var result: Self = .{ .resource = try reader.takeInt(u64, .little), .source = undefined };
    result.source = switch (try reader.takeByte()) {
        1 => .{ .kv = .{
            .prefix = try p.Value.init(try reader.take(try reader.takeByte())),
            .key = .{ .version = try reader.takeByte(), .type = std.enums.fromInt(m.Type, try reader.takeByte()) orelse return error.UnsupportedDecoder },
            .value = .{ .version = try reader.takeByte(), .type = std.enums.fromInt(m.Type, try reader.takeByte()) orelse return error.UnsupportedDecoder },
        } },
        2 => .{ .table = try q.TableSource.decodeInto(allocator, try reader.take(try reader.takeInt(u16, .little))) },
        else => return error.UnsupportedSource,
    };
    var canonical: [max_bytes]u8 = undefined;
    if (reader.bufferedLen() != 0 or !std.mem.eql(u8, try result.encode(&canonical), bytes)) return error.InvalidSourceEncoding;
    return result;
}

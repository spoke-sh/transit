//! An immutable logical field captured by an ordered read. Only FVL1 crosses
//! the continuation boundary. Recovery checks the native descriptor and cell.
const std = @import("std");
const t = @import("Types.zig");
const a = @import("ApplicationProgram.zig");
const Self = @This();
const max_bytes = 1024 * 1024;

storage: *const opaque {},
const Storage = struct {
    wire: []const u8,
    descriptor: [32]u8,
    state: t.State,
};

fn data(self: Self) *const Storage {
    return @ptrCast(@alignCast(self.storage));
}
pub fn state(self: Self) t.State {
    return self.data().state;
}
pub fn descriptor(self: Self) [32]u8 {
    return self.data().descriptor;
}
pub fn retainedBytes(self: Self) usize {
    return @sizeOf(Storage) + self.data().wire.len;
}
pub fn identity(field: t.Field) ![32]u8 {
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update(&try field.type.fingerprint());
    hash.update(&.{ @intFromBool(field.nullable), @intFromBool(field.optional), @intFromBool(field.max_characters != null) });
    if (field.max_characters) |limit| {
        var buf: [4]u8 = undefined;
        std.mem.writeInt(u32, &buf, limit, .little);
        hash.update(&buf);
    }
    return hash.finalResult();
}
fn init(output: std.mem.Allocator, wire: []const u8, field: t.Field, cell: t.Values.Cell) !Self {
    const fingerprint = try identity(field);
    const item = try output.create(Storage);
    item.* = .{ .wire = wire, .descriptor = fingerprint, .state = std.meta.activeTag(cell) };
    return .{ .storage = @ptrCast(item) };
}
pub fn capture(output: std.mem.Allocator, field: t.Field, cell: t.Values.Cell) !Self {
    try field.type.requireDisclosable();
    try a.Schema.requireType(field.type, 0);
    var scratch: [256]u8 = undefined;
    var count: std.Io.Writer.Discarding = .init(&scratch);
    try t.Codec.write(cell, field, &count.writer);
    if (count.fullCount() > max_bytes) return error.ProgramTooComplex;
    const wire = try output.alloc(u8, @intCast(count.fullCount()));
    errdefer output.free(wire);
    return init(output, try t.Codec.encode(cell, field, wire), field, cell);
}
pub fn decode(self: Self, arena: std.mem.Allocator) !t.Codec.DecodedInto {
    return t.Codec.decodeInto(arena, self.data().wire);
}
pub fn jsonStringify(self: Self, out: *std.json.Stringify) std.Io.Writer.Error!void {
    return (a.Values.Hex{ .bytes = self.data().wire }).jsonStringify(out);
}
pub fn jsonParseFromValue(arena: std.mem.Allocator, input: std.json.Value, options: std.json.ParseOptions) std.json.ParseFromValueError!Self {
    const wire = (try a.Values.Hex.jsonParseFromValue(arena, input, options)).bytes;
    var logical = t.Codec.decode(arena, wire) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.UnexpectedToken;
    defer logical.deinit();
    logical.field.type.requireDisclosable() catch return error.UnexpectedToken;
    a.Schema.requireType(logical.field.type, 0) catch return error.UnexpectedToken;
    return init(arena, wire, logical.field, logical.cell) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.UnexpectedToken;
}

test "explicit capture retains exact five states across application value recovery" {
    const field: t.Field = .{ .name = "note", .type = .int64, .optional = true, .nullable = true };
    const cases = [_]t.Values.Cell{ .missing, .null, .{ .type_error = .utf8 }, .{ .value = .{ .atom = .{ .signed = 7 } } }, .{ .conflict = &.{
        .{ .replica = 1, .counter = 1, .value = .null },
        .{ .replica = 2, .counter = 1, .value = .{ .type_error = .boolean } },
    } } };
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    for (cases) |input| {
        const captured: a.Values.Value = .{ .cell = try capture(alloc, field, input) };
        const json = @import("transit_protocol").Json;
        const wire = try json.valueAlloc(alloc, captured);
        const restored = try json.parseFromSliceOwned(a.Values.Value, std.testing.allocator, wire);
        defer restored.deinit();
        try std.testing.expectEqual(std.meta.activeTag(input), restored.value.cell.state());
        try std.testing.expectEqualDeep(input, (try restored.value.cell.decode(alloc)).cell);
        try restored.value.validate(.{ .kind = .cell, .descriptor = try identity(field) });
        try std.testing.expectError(error.ProgramTypeMismatch, restored.value.validate(.{ .kind = .cell, .descriptor = @splat(0) }));
    }
    var required = field;
    required.optional = false;
    try std.testing.expectError(error.MissingRequiredField, capture(alloc, required, .missing));
    try std.testing.expect(!std.mem.eql(u8, &try identity(field), &try identity(required)));
}

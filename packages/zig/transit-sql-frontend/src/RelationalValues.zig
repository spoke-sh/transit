//! Relational scalar views and explicit ownership of variable-width payloads.
//! Collation affects comparison/hash identity; retained bytes preserve spelling.
const std = @import("std");
const table = @import("TableSchema.zig");
const types = @import("Types.zig");
pub const Special = @import("RelationalState.zig");
const collation = @import("Collation.zig");
pub const Literal = union(enum(u8)) {
    integer: i64 = 1,
    text: []const u8 = 2,
    unsigned: u64 = 3,
    float: f64 = 4,
    decimal: i128 = 5,
    boolean: bool = 6,
    date: i32 = 7,
    time: u64 = 8,
    timestamp: i64 = 9,
    uuid: [16]u8 = 10,
    binary: []const u8 = 11,
    json: []const u8 = 12,
    interval: types.Semantics.Interval = 13,
    exceptional: []const u8 = 14,
};
/// Largest fixed scalar encoding (tag plus decimal/UUID payload).
pub const fixed_bytes = 17;
pub fn supported(kind: types.Type) bool {
    return switch (kind) {
        .boolean, .int8, .int16, .int32, .int64, .uint64, .float64, .decimal, .date, .time, .timestamp, .uuid, .utf8, .binary, .json, .interval => true,
        else => false,
    };
}
pub fn variable(kind: types.Type) bool {
    return kind == .utf8 or kind == .binary or kind == .json;
}
/// Fixed scalar payloads may carry a bounded list of conflict alternatives.
pub fn payloadLimit(kind: types.Type) usize {
    if (variable(kind)) return max_text_bytes;
    if (!supported(kind)) return 0;
    // State/count, then counter/replica/state and at most one 16-byte value.
    return 2 + types.Query.max_conflicts * (8 + 8 + 1 + 16);
}
pub fn requireComparable(kind: types.Type) !void {
    if (kind == .json or kind == .interval) return error.UnsupportedRelationalType;
}
pub fn payload(value: Literal) ?[]const u8 {
    return switch (value) {
        .text, .binary, .json, .exceptional => |bytes| bytes,
        else => null,
    };
}
/// Recognize a variable-width slot before reading its offset and length.
pub fn emptyPayload(tag: u8) ?Literal {
    return switch (std.enums.fromInt(std.meta.Tag(Literal), tag) orelse return null) {
        .text => .{ .text = "" },
        .binary => .{ .binary = "" },
        .json => .{ .json = "" },
        .exceptional => .{ .exceptional = "" },
        else => null,
    };
}
pub fn setPayload(value: *Literal, bytes: []const u8) void {
    switch (value.*) {
        .text => value.text = bytes,
        .binary => value.binary = bytes,
        .json => value.json = bytes,
        .exceptional => value.exceptional = bytes,
        else => unreachable,
    }
}
pub fn encodedLength(value: Value) usize {
    const present = value orelse return 1;
    return 1 + switch (present) {
        .text, .binary, .json, .exceptional => |bytes| 4 + bytes.len,
        .decimal, .uuid, .interval => @as(usize, 16),
        .boolean => @as(usize, 1),
        .date => @as(usize, 4),
        else => @as(usize, 8),
    };
}
pub fn cellBytes(value: types.Values.Cell) !usize {
    switch (value) {
        .missing, .null => return 5,
        .type_error => return 6,
        .conflict => |alternatives| {
            var bytes: usize = 6;
            for (alternatives) |alt| {
                bytes += 17 + switch (alt.value) {
                    .null => @as(usize, 0),
                    .type_error => @as(usize, 1),
                    .value => |v| (try cellBytes(.{ .value = v })) - 5,
                };
            }
            return bytes;
        },
        .value => {},
    }
    if (value == .value and value.value == .json) return 5 + value.value.json.len;
    if (value != .value or value.value != .atom) return error.InvalidRelationalOutput;
    return 5 + @as(usize, switch (value.value.atom) {
        .signed, .unsigned, .float, .time, .timestamp => 8,
        .decimal, .uuid, .interval => 16,
        .boolean => 1,
        .date => 4,
        .bytes => |bytes| bytes.len,
        else => return error.InvalidRelationalOutput,
    });
}
pub const Value = ?Literal;
pub const max_text_bytes = (types.Limits{}).value_bytes;

pub fn payloadLength(values: []const Value) !usize {
    var length: usize = 0;
    for (values) |value| if (value) |present| if (payload(present)) |bytes| {
        if (bytes.len > max_text_bytes - length) return error.RelationalResidentBudget;
        length += bytes.len;
    };
    return length;
}

pub fn ordinary(value: Value) !Value {
    if (value) |v| if (v == .exceptional) return switch (try Special.state(v.exceptional)) {
        .type_error => error.QueryTypeError,
        .conflict => error.QueryConflict,
        .missing => null,
        else => unreachable,
    };
    return value;
}

pub fn materialize(value: Value, field: types.Field, allocator: std.mem.Allocator) !types.Values.Cell {
    if (value) |v| if (v == .exceptional) {
        _ = try Special.state(v.exceptional);
        return types.Codec.decodeBoundBorrowingBytes(allocator, field, v.exceptional);
    };
    return cell(value);
}

pub fn cell(value: Value) !types.Values.Cell {
    const atom = value orelse return .null;
    if (atom == .json) return .{ .value = .{ .json = atom.json } };
    return .{ .value = .{ .atom = switch (atom) {
        .exceptional => return error.InvalidRelationalSourceRow,
        .json => unreachable,
        .integer => |v| .{ .signed = v },
        .text, .binary => |v| .{ .bytes = v },
        inline else => |v, tag| @unionInit(types.Values.Atom, @tagName(tag), v),
    } } };
}
pub fn fromCell(value: types.Values.Cell, column: table.Column) !Value {
    const result: Value = if (value == .null) null else blk: {
        if (value == .value and value.value == .json and column.type == .json) break :blk .{ .json = value.value.json };
        if (value != .value or value.value != .atom) return error.InvalidRelationalSourceRow;
        const atom = value.value.atom;
        try types.Semantics.validate(atom, column.type);
        break :blk switch (column.type) {
            .int8, .int16, .int32, .int64 => .{ .integer = @intCast(atom.signed) },
            .uint64 => .{ .unsigned = @intCast(atom.unsigned) },
            .utf8 => .{ .text = atom.bytes },
            .binary => .{ .binary = atom.bytes },
            .float64 => .{ .float = atom.float },
            .decimal => .{ .decimal = atom.decimal },
            .boolean => .{ .boolean = atom.boolean },
            .date => .{ .date = atom.date },
            .interval => .{ .interval = atom.interval },
            .time => .{ .time = atom.time },
            .timestamp => .{ .timestamp = atom.timestamp },
            .uuid => .{ .uuid = atom.uuid },
            else => return error.UnsupportedRelationalType,
        };
    };
    try validate(result, column);
    return result;
}
pub fn validateLiteral(value: Value, column: table.Column) !void {
    if (value) |v| if (v == .exceptional) return error.InvalidRelationalSourceRow;
    return validate(value, column);
}
pub fn validate(value: Value, column: table.Column) !void {
    if (!supported(column.type)) return error.UnsupportedRelationalType;
    const present = value orelse {
        if (!column.nullable) return error.InvalidRelationalSourceRow;
        return;
    };
    if ((present == .text and column.type != .utf8) or (present == .binary and column.type != .binary)) return error.InvalidRelationalSourceRow;
    if (present == .exceptional) {
        if (present.exceptional.len > max_text_bytes) return error.RelationalResidentBudget;
        var alternatives: Special.Alternatives = undefined;
        _ = try Special.decode(present.exceptional, column.field(), &alternatives);
        return;
    }
    if (present == .json) {
        if (column.type != .json) return error.InvalidRelationalSourceRow;
        try @import("BoundedJson.zig").validate(present.json);
    } else types.Semantics.validate((try cell(value)).value.atom, column.type) catch return error.InvalidRelationalSourceRow;
    if (payload(present)) |bytes| {
        if (bytes.len > max_text_bytes) return error.InvalidRelationalSourceRow;
        if (present == .text) try collation.validateBytes(bytes, column.collation);
    }
}
/// NULL sorts first for group identity; it never establishes a join match.
pub fn order(raw_left: Value, raw_right: Value, column: table.Column) !std.math.Order {
    try requireComparable(column.type);
    const left = try ordinary(raw_left);
    const right = try ordinary(raw_right);
    var nullable = column;
    nullable.nullable = true;
    try validate(left, nullable);
    try validate(right, nullable);
    if (left == null) return if (right == null) .eq else .lt;
    if (right == null) return .gt;
    return collation.compareCell(try cell(left), try cell(right), column.type, column.collation);
}
/// Hash exactly the same canonical bytes used by declared-collation ordering.
/// A fixed hashing buffer avoids materializing an expanded variable-width key.
pub fn hashInto(hash: *std.crypto.hash.sha2.Sha256, value: Value, column: table.Column) !void {
    try requireComparable(column.type);
    var nullable = column;
    nullable.nullable = true;
    try validate(value, nullable);
    var scratch: [256]u8 = undefined;
    var writer: std.Io.Writer.Hashing(std.crypto.hash.sha2.Sha256) = .initHasher(hash.*, &scratch);
    try collation.appendSortKey(&writer.writer, try cell(try ordinary(value)), column.type, column.collation);
    try writer.writer.flush();
    hash.* = writer.hasher;
}

/// The owning vector is moved, never copied and independently released twice.
/// Views can copy the scalar directory while borrowing this buffer's lifetime.
pub const Buffer = struct {
    allocator: ?std.mem.Allocator = null,
    bytes: []u8 = &.{},
    alternatives: []types.Values.Alternative = &.{},

    /// Copy all text into one allocation and retarget the supplied directory.
    /// Failure leaves every input view unchanged. Integers need no allocation.
    pub fn copy(allocator: std.mem.Allocator, values: []Value) !Buffer {
        const length = try payloadLength(values);
        if (length == 0) {
            for (values) |*value| if (value.*) |*present| if (payload(present.*) != null) {
                setPayload(present, "");
            };
            return .{};
        }
        const bytes = try allocator.alloc(u8, length);
        var offset: usize = 0;
        for (values) |*value| if (value.*) |*present| if (payload(present.*)) |source| {
            const destination = bytes[offset..][0..source.len];
            @memcpy(destination, source);
            offset += destination.len;
            setPayload(present, destination);
        };
        return .{ .allocator = allocator, .bytes = bytes };
    }
    pub fn deinit(self: *Buffer) void {
        if (self.allocator) |allocator| {
            allocator.free(self.bytes);
            allocator.free(self.alternatives);
        }
        self.* = .{};
    }

    pub fn copyCells(allocator: std.mem.Allocator, cells: []types.Values.Cell) !Buffer {
        var length: usize = 0;
        var count: usize = 0;
        for (cells) |*item| {
            _ = try cellBytes(item.*);
            if (item.* == .conflict) {
                if (item.conflict.len > types.Query.max_conflicts) return error.InvalidRelationalSourceRow;
                count += item.conflict.len;
                for (item.conflict) |alt| if (alt.value == .value) {
                    var value = alt.value.value;
                    if (valuePayload(&value)) |ref| try addLength(&length, ref.*.len);
                };
            } else if (item.* == .value) {
                if (valuePayload(&item.value)) |ref| try addLength(&length, ref.*.len);
            }
        }
        const alternatives: []types.Values.Alternative = if (count != 0) try allocator.alloc(types.Values.Alternative, count) else &.{};
        errdefer allocator.free(alternatives);
        const bytes: []u8 = if (length != 0) try allocator.alloc(u8, length) else &.{};
        var rest = bytes;
        var unused = alternatives;
        for (cells) |*item| {
            if (item.* == .conflict) {
                const owned = unused[0..item.conflict.len];
                @memcpy(owned, item.conflict);
                unused = unused[owned.len..];
                for (owned) |*alt| if (alt.value == .value) copyPayload(&alt.value.value, &rest);
                item.conflict = owned;
            } else if (item.* == .value) copyPayload(&item.value, &rest);
        }
        return if (length == 0 and count == 0) .{} else .{ .allocator = allocator, .bytes = bytes, .alternatives = alternatives };
    }

    /// Detach the slots from the input frame. Decoded conflict alternatives
    /// borrow their scalar payloads from the same owned bytes as ordinary values.
    pub fn materializeCells(allocator: std.mem.Allocator, slots: []Value, fields: []const types.Field, cells: []types.Values.Cell) !Buffer {
        var result = try copy(allocator, slots);
        errdefer result.deinit();
        var count: usize = 0;
        for (slots) |slot| if (slot) |v| if (v == .exceptional and try Special.state(v.exceptional) == .conflict) {
            if (v.exceptional.len < 2 or v.exceptional[1] > types.Query.max_conflicts) return error.InvalidRelationalSourceRow;
            count += v.exceptional[1];
        };
        if (count != 0) {
            result.alternatives = try allocator.alloc(types.Values.Alternative, count);
            result.allocator = allocator;
        }
        var unused = result.alternatives;
        for (slots, fields, cells) |slot, field, *out| {
            if (slot) |v| if (v == .exceptional) {
                const n = if (try Special.state(v.exceptional) == .conflict) v.exceptional[1] else 0;
                out.* = try Special.decode(v.exceptional, field, unused[0..n]);
                unused = unused[n..];
                continue;
            };
            out.* = try cell(slot);
        }
        return result;
    }

    /// Reserve once and write captured cells directly into the same owned row
    /// buffer as text and JSON. Input slices remain borrowed until this returns.
    pub fn fromCells(allocator: std.mem.Allocator, output: []Value, columns: []const table.Column, cells: []const types.Values.Cell) !Buffer {
        var length: usize = 0;
        for (columns, cells, output) |column, item, *slot| {
            if (!supported(column.type)) continue;
            if (Special.isExceptional(item)) {
                try addLength(&length, try Special.length(item, column.field()));
            } else {
                slot.* = try fromCell(item, column);
                if (slot.*) |v| if (payload(v)) |bytes| try addLength(&length, bytes.len);
            }
        }
        const bytes: []u8 = if (length != 0) try allocator.alloc(u8, length) else &.{};
        errdefer allocator.free(bytes);
        var rest = bytes;
        for (columns, cells, output) |column, item, *slot| {
            if (!supported(column.type)) continue;
            if (Special.isExceptional(item)) {
                const encoded = try types.Codec.encodeBound(item, column.field(), rest);
                slot.* = .{ .exceptional = encoded };
                rest = rest[encoded.len..];
            } else if (slot.*) |*v| if (payload(v.*)) |data| {
                const owned = rest[0..data.len];
                @memcpy(owned, data);
                setPayload(v, owned);
                rest = rest[owned.len..];
            };
        }
        return if (length == 0) .{} else .{ .allocator = allocator, .bytes = bytes };
    }
};

fn addLength(total: *usize, add: usize) !void {
    if (add > max_text_bytes - total.*) return error.RelationalResidentBudget;
    total.* += add;
}
fn valuePayload(value: *types.Values.Value) ?*[]const u8 {
    if (value.* == .json) return &value.json;
    if (value.* == .atom and value.atom == .bytes) return &value.atom.bytes;
    return null;
}
fn copyPayload(value: *types.Values.Value, rest: *[]u8) void {
    if (valuePayload(value)) |ref| {
        const owned = rest.*[0..ref.*.len];
        @memcpy(owned, ref.*);
        ref.* = owned;
        rest.* = rest.*[owned.len..];
    }
}

pub fn write(writer: *std.Io.Writer, value: Value) !void {
    const present = value orelse return writer.writeByte(0);
    try writer.writeByte(@backingInt(std.meta.activeTag(present)));
    switch (present) {
        .text, .binary, .json, .exceptional => |bytes| {
            if (bytes.len > max_text_bytes) return error.InvalidRelationalSourceRow;
            try writer.writeInt(u32, @intCast(bytes.len), .little);
            try writer.writeAll(bytes);
        },
        .interval => |v| {
            try writer.writeInt(i32, v.months, .little);
            try writer.writeInt(i32, v.days, .little);
            try writer.writeInt(i64, v.nanos, .little);
        },
        .float => |number| try writer.writeInt(u64, @bitCast(number), .little),
        .boolean => |flag| try writer.writeByte(@intFromBool(flag)),
        .uuid => |bytes| try writer.writeAll(&bytes),
        inline else => |number| try writer.writeInt(@TypeOf(number), number, .little),
    }
}
/// Returned bytes borrow the record until the caller copies its vector.
pub fn read(reader: *std.Io.Reader) !Value {
    const tag = try reader.takeByte();
    if (tag == 0) return null;
    const kind = std.enums.fromInt(std.meta.Tag(Literal), tag) orelse return error.InvalidRelationalSourceRow;
    return switch (kind) {
        .text, .binary, .json, .exceptional => blk: {
            const length = try reader.takeInt(u32, .little);
            if (length > max_text_bytes) return error.InvalidRelationalSourceRow;
            const bytes = try reader.take(length);
            break :blk switch (kind) {
                .text => .{ .text = bytes },
                .binary => .{ .binary = bytes },
                .json => .{ .json = bytes },
                .exceptional => .{ .exceptional = bytes },
                else => unreachable,
            };
        },
        .interval => .{ .interval = .{ .months = try reader.takeInt(i32, .little), .days = try reader.takeInt(i32, .little), .nanos = try reader.takeInt(i64, .little) } },
        .float => .{ .float = @bitCast(try reader.takeInt(u64, .little)) },
        .boolean => .{ .boolean = switch (try reader.takeByte()) {
            0 => false,
            1 => true,
            else => return error.InvalidRelationalSourceRow,
        } },
        .uuid => .{ .uuid = (try reader.takeArray(16)).* },
        inline else => |field| @unionInit(Literal, @tagName(field), try reader.takeInt(@FieldType(Literal, @tagName(field)), .little)),
    };
}

/// Allocate exactly the encoded length through the query's bounded allocator.
pub fn encodeOwned(allocator: std.mem.Allocator, value: anytype, bound: anytype, maximum: usize) ![]u8 {
    var scratch: [256]u8 = undefined;
    var size: std.Io.Writer.Discarding = .init(&scratch);
    try value.writeTo(bound, &size.writer);
    const length = size.fullCount();
    if (length > maximum) return error.RelationalResidentBudget;
    const bytes = try allocator.alloc(u8, @intCast(length));
    errdefer allocator.free(bytes);
    var writer: std.Io.Writer = .fixed(bytes);
    try value.writeTo(bound, &writer);
    if (writer.end != length) return error.InvalidRelationalEncoding;
    return bytes;
}

/// Verify canonical re-encoding without retaining a second copy of text.
pub fn checkEncoding(bytes: []const u8, value: anytype, bound: anytype) !void {
    var compare: Comparing = .{ .bytes = bytes };
    try value.writeTo(bound, &compare.writer);
    if (compare.offset != bytes.len) return error.InvalidRelationalEncoding;
}
const Comparing = struct {
    bytes: []const u8,
    offset: usize = 0,
    writer: std.Io.Writer = .{ .buffer = &.{}, .vtable = &.{ .drain = drain } },
    fn consume(self: *Comparing, bytes: []const u8) std.Io.Writer.Error!void {
        if (bytes.len > self.bytes.len - self.offset or !std.mem.eql(u8, bytes, self.bytes[self.offset..][0..bytes.len])) return error.WriteFailed;
        self.offset += bytes.len;
    }
    fn drain(writer: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const self: *Comparing = @alignCast(@fieldParentPtr("writer", writer));
        var consumed: usize = 0;
        for (data[0 .. data.len - 1]) |bytes| {
            try self.consume(bytes);
            consumed += bytes.len;
        }
        for (0..splat) |_| {
            const bytes = data[data.len - 1];
            try self.consume(bytes);
            consumed += bytes.len;
        }
        return consumed;
    }
};

test "relational text comparison and streaming hash share declared collation identity" {
    const t = std.testing;
    const variants = [_]table.Collation{ .utf8_binary, .ascii_ci, .ebcdic_cp037, .ebcdic_037_pad, .ebcdic_1047_nopad };
    const values = [_]Value{ null, .{ .text = "" }, .{ .text = "A" }, .{ .text = "a" }, .{ .text = "a " }, .{ .text = "0" }, .{ .text = "\x00" }, .{ .text = "é" } };
    for (variants) |variant| {
        const column: table.Column = .{ .id = 1, .name = "k", .type = .utf8, .nullable = true, .collation = variant };
        for (values) |left| for (values) |right| {
            if (try order(left, right, column) != .eq) continue;
            var a: std.crypto.hash.sha2.Sha256 = .init(.{});
            var b = a;
            try hashInto(&a, left, column);
            try hashInto(&b, right, column);
            try t.expectEqual(a.finalResult(), b.finalResult());
        };
        const ebcdic = variant == .ebcdic_cp037 or variant == .ebcdic_037_pad or variant == .ebcdic_1047_nopad;
        try t.expectEqual(if (variant == .ascii_ci) std.math.Order.eq else if (ebcdic) std.math.Order.gt else std.math.Order.lt, try order(.{ .text = "A" }, .{ .text = "a" }, column));
        try t.expectEqual(if (variant == .ebcdic_037_pad) std.math.Order.eq else std.math.Order.lt, try order(.{ .text = "a" }, .{ .text = "a " }, column));
    }
    // The complete canonical key exceeds the index-key materialization bound.
    const large = try t.allocator.alloc(u8, 32 * 1024);
    defer t.allocator.free(large);
    @memset(large, 'A');
    const column: table.Column = .{ .id = 1, .name = "k", .type = .utf8, .collation = .ascii_ci };
    var upper: std.crypto.hash.sha2.Sha256 = .init(.{});
    try hashInto(&upper, .{ .text = large }, column);
    @memset(large, 'a');
    var lower: std.crypto.hash.sha2.Sha256 = .init(.{});
    try hashInto(&lower, .{ .text = large }, column);
    try t.expectEqual(upper.finalResult(), lower.finalResult());
    try t.expectError(error.InvalidRelationalSourceRow, validate(.{ .integer = 1 }, column));
    var unsupported = column;
    unsupported.collation = .icu_root;
    try t.expectError(error.UnsupportedColumnCollation, validate(.{ .text = "a" }, unsupported));
}

test "relational text ownership survives scratch reuse and allocation failure" {
    const t = std.testing;
    var scratch = [_]u8{ 'A', 'b', 'C' };
    var values = [_]Value{ null, .{ .integer = 19 }, .{ .text = &scratch }, .{ .text = "" } };
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, Buffer.copy(failing.allocator(), &values));
    try t.expectEqual(scratch[0..].ptr, values[2].?.text.ptr);
    var owned = try Buffer.copy(t.allocator, &values);
    defer owned.deinit();
    @memset(&scratch, 'x');
    try t.expectEqualStrings("AbC", values[2].?.text);
    try t.expectEqual(@as(usize, 3), owned.bytes.len);
    var bytes: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&bytes);
    for (values) |value| try write(&writer, value);
    var reader: std.Io.Reader = .fixed(writer.buffered());
    try t.expect(try read(&reader) == null);
    try t.expectEqual(@as(i64, 19), (try read(&reader)).?.integer);
    try t.expectEqualStrings("AbC", (try read(&reader)).?.text);
    try t.expectEqualStrings("", (try read(&reader)).?.text);
    try t.expectEqual(@as(usize, 0), reader.bufferedLen());
}

test "relational scalar keys retain exact types through ordering encoding and owned rows" {
    const t = std.testing;
    const Case = struct { kind: types.Type, low: Literal, high: Literal };
    const cases = [_]Case{
        .{ .kind = .int8, .low = .{ .integer = -128 }, .high = .{ .integer = 127 } },
        .{ .kind = .int16, .low = .{ .integer = -32768 }, .high = .{ .integer = 32767 } },
        .{ .kind = .int32, .low = .{ .integer = -2147483648 }, .high = .{ .integer = 2147483647 } },
        .{ .kind = .boolean, .low = .{ .boolean = false }, .high = .{ .boolean = true } },
        .{ .kind = .uint64, .low = .{ .unsigned = 9223372036854775808 }, .high = .{ .unsigned = std.math.maxInt(u64) } },
        .{ .kind = .float64, .low = .{ .float = -1.25 }, .high = .{ .float = 2.5 } },
        .{ .kind = .{ .decimal = .{ .precision = 38, .scale = 2 } }, .low = .{ .decimal = -9223372036854775809 }, .high = .{ .decimal = 9223372036854775809 } },
        .{ .kind = .date, .low = .{ .date = -1 }, .high = .{ .date = 1 } },
        .{ .kind = .time, .low = .{ .time = 1 }, .high = .{ .time = 86399999999999 } },
        .{ .kind = .{ .timestamp = .utc }, .low = .{ .timestamp = -1 }, .high = .{ .timestamp = 1 } },
        .{ .kind = .uuid, .low = .{ .uuid = @splat(0) }, .high = .{ .uuid = @splat(255) } },
        .{ .kind = .binary, .low = .{ .binary = "\x00\xff" }, .high = .{ .binary = "\xff\x00" } },
    };
    for (cases) |case| {
        const column: table.Column = .{ .id = 1, .name = "k", .type = case.kind, .nullable = true };
        try t.expectEqual(std.math.Order.lt, try order(case.low, case.high, column));
        try t.expectEqual(std.math.Order.lt, try order(null, case.low, column));
        var bytes: [128]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&bytes);
        try write(&writer, case.high);
        var reader: std.Io.Reader = .fixed(writer.buffered());
        const decoded = try read(&reader);
        try t.expectEqual(std.math.Order.eq, try order(case.high, decoded, column));
        try t.expectEqual(std.math.Order.eq, try order(case.high, try fromCell(try cell(decoded), column), column));
        var first: std.crypto.hash.sha2.Sha256 = .init(.{});
        var second = first;
        try hashInto(&first, case.high, column);
        try hashInto(&second, decoded, column);
        try t.expectEqual(first.finalResult(), second.finalResult());
        var owned_values = [_]Value{decoded};
        var owned = try Buffer.copy(t.allocator, &owned_values);
        defer owned.deinit();
        @memset(&bytes, 0);
        try t.expectEqual(std.math.Order.eq, try order(case.high, owned_values[0], column));
    }
    try t.expectError(error.InvalidRelationalSourceRow, validate(.{ .float = std.math.nan(f64) }, .{ .id = 1, .name = "x", .type = .float64 }));
    try t.expectError(error.InvalidRelationalSourceRow, validate(.{ .decimal = 1000 }, .{ .id = 1, .name = "x", .type = .{ .decimal = .{ .precision = 3, .scale = 1 } } }));
    inline for (.{ .{ types.Type.int8, 128 }, .{ types.Type.int16, 32768 }, .{ types.Type.int32, 2147483648 } }) |entry| {
        const column: table.Column = .{ .id = 1, .name = "k", .type = entry[0] };
        try t.expectError(error.InvalidRelationalSourceRow, validate(.{ .integer = entry[1] }, column));
        try t.expectError(error.InvalidRelationalSourceRow, validate(.{ .integer = -entry[1] - 1 }, column));
    }
}

test "ordering an independent key transports exact JSON and interval bytes" {
    const t = std.testing;
    const json: table.Column = .{ .id = 1, .name = "doc", .type = .json, .nullable = true };
    const interval: table.Column = .{ .id = 2, .name = "span", .type = .interval };
    var source = "{\"number\":9007199254740993}".*;
    const span: types.Semantics.Interval = .{ .months = -1, .days = std.math.maxInt(i32), .nanos = std.math.minInt(i64) };
    var cells = [_]types.Values.Cell{ .{ .value = .{ .json = &source } }, .null, .{ .value = .{ .atom = .{ .interval = span } } } };
    var owned = try Buffer.copyCells(t.allocator, &cells);
    defer owned.deinit();
    @memset(&source, 'x');
    var output: [96]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&output);
    for (cells, [_]table.Column{ json, json, interval }) |input, descriptor| try write(&writer, try fromCell(input, descriptor));
    var reader: std.Io.Reader = .fixed(writer.buffered());
    try t.expectEqualStrings("{\"number\":9007199254740993}", (try read(&reader)).?.json);
    try t.expect((try read(&reader)) == null);
    try t.expectEqualDeep(span, (try read(&reader)).?.interval);
    try t.expectError(error.UnsupportedRelationalType, order(null, null, json));
    try t.expectError(error.UnsupportedRelationalType, order(.{ .interval = span }, .{ .interval = span }, interval));
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    try t.expectError(error.UnsupportedRelationalType, hashInto(&hash, null, json));
}

fn ownConflicts(allocator: std.mem.Allocator) !void {
    const column: table.Column = .{ .id = 1, .name = "data", .type = .json, .nullable = true };
    var source_bytes = "{\"x\":1}".*;
    const original: types.Values.Cell = .{ .conflict = &.{
        .{ .replica = 7, .counter = 2, .value = .{ .value = .{ .json = &source_bytes } } },
        .{ .replica = 8, .counter = 2, .value = .{ .type_error = .utf8 } },
    } };
    var slots: [1]Value = .{null};
    var input = try Buffer.fromCells(allocator, &slots, &.{column}, &.{original});
    defer input.deinit();
    @memset(&source_bytes, 0);
    var result: [1]types.Values.Cell = undefined;
    var output = try Buffer.materializeCells(allocator, &slots, &.{column.field()}, &result);
    defer output.deinit();
    @memset(input.bytes, 0);
    var copied = result;
    var clone = try Buffer.copyCells(allocator, &copied);
    defer clone.deinit();
    @memset(output.bytes, 0);
    try std.testing.expectEqualStrings("{\"x\":1}", copied[0].conflict[0].value.value.json);
    try std.testing.expectEqual(@as(u64, 8), copied[0].conflict[1].replica);
    try std.testing.expectEqual(types.Kind.utf8, copied[0].conflict[1].value.type_error);
}

test "relational conflict rows detach every alternative and unwind each allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, ownConflicts, .{});
}

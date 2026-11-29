//! Composable pure-Zig physical codecs (analytical and enterprise/mainframe)
//! with 5-state cell preservation (`value`, `null`, `missing`, `type_error`, `conflict`).
const std = @import("std");
const Types = @import("transit_sql_frontend").Types;
const Values = @import("transit_sql_frontend").Values;
const TableSchema = @import("transit_sql_frontend").TableSchema;
const Ebcdic = @import("transit_sql_frontend").Ebcdic037;
const Collation = @import("transit_sql_frontend").Collation;
const ColumnPredicate = @import("ColumnPredicate.zig");
pub const PlainBuffers = @import("PlainColumnBuffers.zig");

pub const Encoding = TableSchema.Encoding;
pub const page_header_bytes = 41;
const definition = @import("transit_protocol").Growth.definition_bytes;

/// Encode a signed integer/decimal value into COBOL `COMP-3` (Packed Decimal / BCD)
/// with trailing sign nibble `0xC` (positive/zero) or `0xD` (negative).
pub fn encodeComp3(value: i128, byte_len: usize, out: []u8) ![]const u8 {
    if (byte_len == 0 or byte_len > 16 or out.len < byte_len) return error.InvalidComp3Length;
    const negative = value < 0;
    var magnitude: u128 = if (value == std.math.minInt(i128))
        return error.Comp3Overflow
    else
        @intCast(if (negative) -value else value);

    const max_digits = byte_len * 2 - 1;
    var nibbles: [32]u8 = @splat(0);
    var d: usize = 0;
    while (magnitude > 0) : (d += 1) {
        if (d >= max_digits) return error.Comp3Overflow;
        nibbles[d] = @intCast(magnitude % 10);
        magnitude /= 10;
    }

    const sign_nibble: u8 = if (negative) 0x0D else 0x0C;
    for (0..byte_len) |i| {
        const rev_byte = byte_len - 1 - i;
        if (rev_byte == 0) {
            const high_digit = nibbles[0];
            out[i] = (high_digit << 4) | sign_nibble;
        } else {
            const low_idx = rev_byte * 2 - 1;
            const high_idx = rev_byte * 2;
            out[i] = (nibbles[high_idx] << 4) | nibbles[low_idx];
        }
    }
    return out[0..byte_len];
}

/// Decode a COBOL `COMP-3` (Packed Decimal / BCD) byte slice into a 5-state `Values.Cell`.
/// Any non-BCD digit nibble (`> 9`) or invalid sign nibble (`< 0xA`) is captured losslessly
/// as `.{ .type_error = ... }` rather than aborting a scan.
pub fn decodeComp3(bytes: []const u8, expected: Types.Type) Values.Cell {
    const err_cell: Values.Cell = .{ .type_error = Types.Kind.fromTag(expected.tag()) };
    if (bytes.len == 0 or bytes.len > 16) return err_cell;
    var magnitude: u128 = 0;
    for (bytes, 0..) |b, i| {
        const high = b >> 4;
        const low = b & 0x0F;
        if (high > 9) return err_cell;
        magnitude = std.math.mul(u128, magnitude, 10) catch return err_cell;
        magnitude = std.math.add(u128, magnitude, high) catch return err_cell;
        if (i + 1 < bytes.len) {
            if (low > 9) return err_cell;
            magnitude = std.math.mul(u128, magnitude, 10) catch return err_cell;
            magnitude = std.math.add(u128, magnitude, low) catch return err_cell;
        } else {
            // Trailing sign nibble: 0xC, 0xF, 0xA, 0xE = positive; 0xD, 0xB = negative
            const negative = switch (low) {
                0x0C, 0x0F, 0x0A, 0x0E => false,
                0x0D, 0x0B => true,
                else => return err_cell,
            };
            if (magnitude > @as(u128, @intCast(std.math.maxInt(i128)))) return err_cell;
            const signed_val: i128 = if (negative and magnitude > 0) -@as(i128, @intCast(magnitude)) else @intCast(magnitude);
            return numericCellFromSigned(signed_val, expected);
        }
    }
    return err_cell;
}

/// Encode a signed integer/decimal into EBCDIC Zoned Decimal (`DISPLAY` numeric)
/// with trailing overpunched sign (`0xC0..0xC9` positive, `0xD0..0xD9` negative).
pub fn encodeZoned(value: i128, digit_len: usize, out: []u8) ![]const u8 {
    if (digit_len == 0 or digit_len > 31 or out.len < digit_len) return error.InvalidZonedLength;
    const negative = value < 0;
    var magnitude: u128 = if (value == std.math.minInt(i128))
        return error.ZonedOverflow
    else
        @intCast(if (negative) -value else value);

    var i: usize = digit_len;
    while (i > 0) {
        i -= 1;
        const digit: u8 = @intCast(magnitude % 10);
        magnitude /= 10;
        if (i + 1 == digit_len) {
            out[i] = (if (negative) @as(u8, 0xD0) else @as(u8, 0xC0)) | digit;
        } else {
            out[i] = 0xF0 | digit;
        }
    }
    if (magnitude != 0) return error.ZonedOverflow;
    return out[0..digit_len];
}

/// Decode an EBCDIC or ASCII Zoned Decimal byte slice into a 5-state `Values.Cell`.
pub fn decodeZoned(bytes: []const u8, expected: Types.Type) Values.Cell {
    const err_cell: Values.Cell = .{ .type_error = Types.Kind.fromTag(expected.tag()) };
    if (bytes.len == 0 or bytes.len > 31) return err_cell;
    var magnitude: u128 = 0;
    var negative = false;
    for (bytes, 0..) |b, i| {
        const is_edge = (i == 0 or i + 1 == bytes.len);
        const zone = b >> 4;
        const low = b & 0x0F;
        var digit: u8 = 0;
        if (zone == 0x0F and low <= 9) {
            digit = low;
        } else if (is_edge and (zone == 0x0C or zone == 0x0A or zone == 0x0E) and low <= 9) {
            digit = low;
        } else if (is_edge and (zone == 0x0D or zone == 0x0B) and low <= 9) {
            digit = low;
            negative = true;
        } else if (b >= '0' and b <= '9') {
            digit = b - '0';
        } else if (is_edge and b == '{') {
            digit = 0;
        } else if (is_edge and b >= 'A' and b <= 'I') {
            digit = (b - 'A') + 1;
        } else if (is_edge and b == '}') {
            digit = 0;
            negative = true;
        } else if (is_edge and b >= 'J' and b <= 'R') {
            digit = (b - 'J') + 1;
            negative = true;
        } else {
            return err_cell;
        }
        magnitude = std.math.mul(u128, magnitude, 10) catch return err_cell;
        magnitude = std.math.add(u128, magnitude, digit) catch return err_cell;
    }
    if (magnitude > @as(u128, @intCast(std.math.maxInt(i128)))) return err_cell;
    const signed_val: i128 = if (negative and magnitude > 0) -@as(i128, @intCast(magnitude)) else @intCast(magnitude);
    return numericCellFromSigned(signed_val, expected);
}

/// Encode a signed integer/decimal into big-endian `COMP` / `COMP-4` (2, 4, or 8 bytes).
pub fn encodeComp4(value: i128, byte_len: usize, out: []u8) ![]const u8 {
    if (out.len < byte_len) return error.BufferTooSmall;
    switch (byte_len) {
        2 => {
            const v = std.math.cast(i16, value) orelse return error.Comp4Overflow;
            std.mem.writeInt(i16, out[0..2], v, .big);
        },
        4 => {
            const v = std.math.cast(i32, value) orelse return error.Comp4Overflow;
            std.mem.writeInt(i32, out[0..4], v, .big);
        },
        8 => {
            const v = std.math.cast(i64, value) orelse return error.Comp4Overflow;
            std.mem.writeInt(i64, out[0..8], v, .big);
        },
        else => return error.InvalidComp4Length,
    }
    return out[0..byte_len];
}

/// Decode a big-endian `COMP` / `COMP-4` (2, 4, or 8 byte) field into a 5-state `Values.Cell`.
pub fn decodeComp4(bytes: []const u8, expected: Types.Type) Values.Cell {
    const err_cell: Values.Cell = .{ .type_error = Types.Kind.fromTag(expected.tag()) };
    const signed_val: i128 = switch (bytes.len) {
        2 => std.mem.readInt(i16, bytes[0..2], .big),
        4 => std.mem.readInt(i32, bytes[0..4], .big),
        8 => std.mem.readInt(i64, bytes[0..8], .big),
        else => return err_cell,
    };
    return numericCellFromSigned(signed_val, expected);
}

pub const encodeIbmHfp64 = @import("transit_sql_frontend").IbmHfp.encode64;
pub const decodeIbmHfp = @import("transit_sql_frontend").IbmHfp.decode;

/// CP037 -> UTF-8; the output may need twice the source byte length.
pub const decodeEbcdic037 = Ebcdic.decode;
/// UTF-8 -> CP037; invalid UTF-8 and unmappable scalars reject.
pub const encodeEbcdic037 = Ebcdic.encode;

/// Value-dependent physical constraints are checked before Table acceptance,
/// as well as by page writers. Schema validation owns type/codec compatibility.
pub fn validateValue(column: TableSchema.Column, value: Values.Value) !void {
    switch (column.encoding) {
        .ibm_hfp => _ = try encodeIbmHfp64(value.atom.float),
        .ebcdic => try Ebcdic.validate(value.atom.bytes),
        else => {},
    }
}

fn numericCellFromSigned(val: i128, expected: Types.Type) Values.Cell {
    const err_cell: Values.Cell = .{ .type_error = Types.Kind.fromTag(expected.tag()) };
    expected.validate(.{}) catch return err_cell;
    switch (expected) {
        .int8 => {
            if (val < std.math.minInt(i8) or val > std.math.maxInt(i8)) return err_cell;
            return .{ .value = .{ .atom = .{ .signed = val } } };
        },
        .int16 => {
            if (val < std.math.minInt(i16) or val > std.math.maxInt(i16)) return err_cell;
            return .{ .value = .{ .atom = .{ .signed = val } } };
        },
        .int32 => {
            if (val < std.math.minInt(i32) or val > std.math.maxInt(i32)) return err_cell;
            return .{ .value = .{ .atom = .{ .signed = val } } };
        },
        .int64 => {
            if (val < std.math.minInt(i64) or val > std.math.maxInt(i64)) return err_cell;
            return .{ .value = .{ .atom = .{ .signed = val } } };
        },
        .int128 => return .{ .value = .{ .atom = .{ .signed = val } } },
        .decimal => |dec| {
            var max_mag: i128 = 1;
            for (0..dec.precision) |_| max_mag *= 10;
            if (val <= -max_mag or val >= max_mag) return err_cell;
            return .{ .value = .{ .atom = .{ .decimal = val } } };
        },
        else => return err_cell,
    }
}

/// Encode a column slice of 5-state `Values.Cell` into a self-contained physical column page
/// using the column's declared `Encoding` ($\epsilon$).
/// Page wire format:
///   - `magic`: `"TCP1"` (4 bytes)
///   - `definition`: mandatory current shared definition (32 bytes)
///   - `encoding`: `u8` (`@intFromEnum(encoding)`)
///   - `row_count`: `u32`
///   - `tag_stream`: `row_count` bytes (`0 = value`, `1 = null`, `2 = missing`, `3 = type_error`, `4 = conflict`)
///   - `detail_stream`: for `.type_error` (`u8` kind) and `.conflict` (`u16` count + alternatives)
///   - `value_payload`: qualified plain types use aligned Arrow buffers with
///     validity/offsets and zero non-value lanes; other types/codecs encode the
///     `.value` lanes. The owning storage contract defines exact layouts.
pub fn encodeColumnPage(allocator: std.mem.Allocator, column: TableSchema.Column, cells: []const Values.Cell, out: []u8) ![]const u8 {
    try column.validateEncodingAndCollation();
    if (cells.len > 65536) return error.ColumnPageRowLimitExceeded;
    for (cells) |cell| if (cell == .value) {
        try cell.validate(column.field(), .{});
        try validateValue(column, cell.value);
    } else {
        try validatePhysicalCell(column, cell);
    };
    var writer: std.Io.Writer = .fixed(out);
    try writer.writeAll("TCP1");
    try writer.writeAll(&definition);
    try writer.writeByte(@backingInt(column.encoding));
    try writer.writeInt(u32, @intCast(cells.len), .little);

    // 1. Write 5-state tag stream
    var value_count: u32 = 0;
    for (cells) |cell| {
        const tag_byte: u8 = switch (cell) {
            .value => blk: {
                value_count += 1;
                break :blk 0;
            },
            .null => 1,
            .missing => 2,
            .type_error => 3,
            .conflict => 4,
        };
        try writer.writeByte(tag_byte);
    }

    // 2. Write detail stream for type_error and conflict cells
    for (cells) |cell| switch (cell) {
        .type_error => |kind| try writer.writeByte(@backingInt(kind)),
        .conflict => |alts| {
            try writer.writeInt(u16, @intCast(alts.len), .little);
            for (alts) |alt| {
                try writer.writeInt(u64, alt.counter, .little);
                try writer.writeInt(u128, alt.replica, .big);
                try writer.writeInt(u16, alt.ordinal, .little);
                switch (alt.value) {
                    .null => try writer.writeByte(0),
                    .type_error => |kind| {
                        try writer.writeByte(1);
                        try writer.writeByte(@backingInt(kind));
                    },
                    .value => |val| {
                        try writer.writeByte(2);
                        try writeCanonicalValue(&writer, column.type, val);
                    },
                }
            }
        },
        else => {},
    };

    if (column.encoding == .plain and PlainBuffers.supports(column.type)) {
        try PlainBuffers.encode(column.type, cells, &writer);
        return writer.buffered();
    }
    // Recursive/wide plain values need no gathered temporary value array.
    if (column.encoding == .plain) {
        for (cells) |cell| if (cell == .value) try writeCanonicalValue(&writer, column.type, cell.value);
        return writer.buffered();
    }
    // 3. Collect `.value` cells for codec-specific encoding
    const values = try allocator.alloc(Values.Value, value_count);
    defer allocator.free(values);
    var vi: usize = 0;
    for (cells) |cell| if (cell == .value) {
        values[vi] = cell.value;
        vi += 1;
    };

    switch (column.encoding) {
        .plain => unreachable,
        .bitpacked => try encodeBitpackedValues(&writer, column.type, values),
        .rle => try encodeRleValues(&writer, column.type, values),
        .dictionary => try encodeDictionaryValues(allocator, &writer, column.type, values),
        .fsst => try encodeFsstValues(&writer, values),
        .comp_3 => {
            for (values) |val| {
                const num: i128 = switch (val.atom) {
                    .signed => |s| s,
                    .decimal => |d| d,
                    else => return error.IncompatibleColumnEncoding,
                };
                var buf: [16]u8 = undefined;
                const encoded = try encodeComp3(num, 16, &buf);
                try writer.writeAll(encoded);
            }
        },
        .zoned => {
            for (values) |val| {
                const num: i128 = switch (val.atom) {
                    .signed => |s| s,
                    .decimal => |d| d,
                    else => return error.IncompatibleColumnEncoding,
                };
                var buf: [31]u8 = undefined;
                const encoded = try encodeZoned(num, 31, &buf);
                try writer.writeAll(encoded);
            }
        },
        .comp => {
            const width: usize = switch (column.type) {
                .int16 => 2,
                .int32 => 4,
                else => 8,
            };
            for (values) |val| {
                const num: i128 = switch (val.atom) {
                    .signed => |s| s,
                    .decimal => |d| d,
                    else => return error.IncompatibleColumnEncoding,
                };
                var buf: [8]u8 = undefined;
                const encoded = try encodeComp4(num, width, &buf);
                try writer.writeAll(encoded);
            }
        },
        .ibm_hfp => {
            for (values) |val| {
                const hfp = try encodeIbmHfp64(val.atom.float);
                try writer.writeAll(&hfp);
            }
        },
        .ebcdic => {
            for (values) |val| {
                const bytes = val.atom.bytes;
                const count = try std.unicode.utf8CountCodepoints(bytes);
                try writer.writeInt(u32, @intCast(count), .little);
                var iterator = try Ebcdic.Iterator.init(bytes);
                while (try iterator.next()) |byte| try writer.writeByte(byte);
            }
        },
    }
    return writer.buffered();
}

/// Decode every cell into the caller's arena. Encoded bytes can be released
/// immediately. Temporary validation state is reused between logical values.
pub fn decodeColumnPage(arena: std.mem.Allocator, column: TableSchema.Column, bytes: []const u8) ![]Values.Cell {
    return (try decodePage(arena, arena, column, bytes, null)).cells;
}

pub const Selected = struct { row_count: u32, cells: []Values.Cell };

/// Qualified Arrow value buffers plus complete five-state evidence. Values
/// borrow input bytes; only error/conflict metadata is allocated in the arena.
pub const PlainColumn = struct {
    buffers: PlainBuffers.View,
    details: []const Detail,
    const Detail = struct { row: usize, cell: Values.Cell };
    pub fn cell(self: PlainColumn, row: usize) Values.Cell {
        return switch (self.buffers.tags[row]) {
            0 => .{ .value = self.buffers.value(row) },
            1 => .null,
            2 => .missing,
            3, 4 => blk: {
                var lo: usize = 0;
                var hi = self.details.len;
                while (lo < hi) {
                    const mid = lo + (hi - lo) / 2;
                    if (self.details[mid].row < row) lo = mid + 1 else hi = mid;
                }
                std.debug.assert(lo < self.details.len and self.details[lo].row == row);
                break :blk self.details[lo].cell;
            },
            else => unreachable,
        };
    }
};
pub fn borrowPlainColumn(scratch: std.mem.Allocator, arena: std.mem.Allocator, column: TableSchema.Column, bytes: []const u8) !PlainColumn {
    if (column.encoding != .plain or !PlainBuffers.supports(column.type)) return error.UnsupportedPlainColumn;
    var sink: PlainSink = .{ .arena = arena };
    _ = try decodeInto(true, scratch, column, bytes, &sink);
    return .{ .buffers = sink.buffers.?, .details = sink.details };
}
const PlainSink = struct {
    arena: std.mem.Allocator,
    details: []PlainColumn.Detail = &.{},
    count: usize = 0,
    buffers: ?PlainBuffers.View = null,
    fn start(self: *PlainSink, tags: []const u8) !void {
        var count: usize = 0;
        for (tags) |tag| if (tag >= 3) {
            count += 1;
        };
        self.details = try self.arena.alloc(PlainColumn.Detail, count);
    }
    fn destination(_: *const PlainSink, row: usize) ?usize {
        return row;
    }
    fn nonValue(self: *PlainSink, row: usize, value: Values.Cell) !void {
        if (value == .type_error or value == .conflict) {
            self.details[self.count] = .{ .row = row, .cell = value };
            self.count += 1;
        }
    }
    fn acceptPlain(self: *PlainSink, buffers: PlainBuffers.View) void {
        self.buffers = buffers;
    }
};

/// Decode strictly increasing, unique row ordinals. The complete page is still
/// validated, including unselected details, values and trailing bytes. Output
/// owns all selected children/bytes in arena. Scratch owns transient dictionary
/// entries and one reusable value workspace; it retains no result allocations.
pub fn decodeColumnPageSelected(scratch: std.mem.Allocator, arena: std.mem.Allocator, column: TableSchema.Column, bytes: []const u8, rows: []const u32) !Selected {
    return decodePage(scratch, arena, column, bytes, rows);
}

/// Plain pages borrow text, binary and JSON bytes from immutable input. Cell,
/// recursive-child and conflict arrays belong to arena. Both owners must remain
/// alive until the result is released. Other codecs use the owned decoder.
/// Every row is validated, including an unselected suffix or empty selection.
pub fn decodeColumnPageBorrowingBytes(scratch: std.mem.Allocator, arena: std.mem.Allocator, column: TableSchema.Column, bytes: []const u8, rows: ?[]const u32) !Selected {
    if (column.encoding != .plain) return decodePage(scratch, arena, column, bytes, rows);
    var sink: DecodeSink = .{ .arena = arena, .column = column, .rows = rows, .borrow_plain = true };
    const count = try decodeInto(true, scratch, column, bytes, &sink);
    return .{ .row_count = count, .cells = sink.cells };
}

pub const Evaluated = struct {
    outcomes: []ColumnPredicate.Outcome,
    /// Predicate evaluations over physical values (one per dictionary entry or
    /// RLE run), excluding non-value state tags. Not a device-I/O measurement.
    evaluated_values: usize,
    /// Fully validated FSST values compared without allocating decoded payloads.
    streamed_strings: usize,
    materialized_strings: usize,
};

/// Evaluate directly over physical values/codes/runs. The result retains one
/// byte per row, never decoded payloads. Scratch owns dictionary and reusable
/// validation work. All framing and every value are checked before success.
/// Source type errors/conflicts remain row-addressed outcomes, not hidden rows.
pub fn evaluateColumnPage(scratch: std.mem.Allocator, arena: std.mem.Allocator, column: TableSchema.Column, bytes: []const u8, predicate: ColumnPredicate.Predicate) !Evaluated {
    const result = try evaluateColumnPredicates(scratch, arena, column, bytes, &.{predicate});
    return .{ .outcomes = result.outcomes, .evaluated_values = result.evaluated_values, .streamed_strings = result.streamed_strings, .materialized_strings = result.materialized_strings };
}

pub const EvaluatedPredicates = struct {
    /// Predicate-major outcomes. Each predicate retains one byte per row;
    /// no value or literal borrows the decoder's scratch after return.
    outcomes: []ColumnPredicate.Outcome,
    row_count: usize,
    predicate_count: usize,
    /// Physical values visited, independent of the number of predicates.
    evaluated_values: usize,
    streamed_strings: usize,
    materialized_strings: usize,

    pub fn predicate(self: EvaluatedPredicates, index: usize) []ColumnPredicate.Outcome {
        std.debug.assert(index < self.predicate_count);
        return self.outcomes[index * self.row_count ..][0..self.row_count];
    }
};

/// Validate and traverse a page once for all atoms bound to this column.
/// Outcomes preserve each atom independently; the caller composes them in the
/// original instruction order. A dictionary retains only predicate outcomes,
/// and FSST streams all supported atoms together or decodes each value once.
/// The caller frees outcomes and supplies scratch/output allocation budgets.
pub fn evaluateColumnPredicates(scratch: std.mem.Allocator, arena: std.mem.Allocator, column: TableSchema.Column, bytes: []const u8, predicates: []const ColumnPredicate.Predicate) !EvaluatedPredicates {
    if (predicates.len == 0 or predicates.len > ColumnPredicate.Program.max_instructions) return error.InvalidPredicateProgram;
    for (predicates) |predicate| try predicate.validate(column);
    return evaluatePredicates(scratch, arena, column, bytes, predicates, null);
}

/// Prepared literals belong to the request owner, independently of page scratch.
pub fn evaluatePreparedColumnPredicates(scratch: std.mem.Allocator, arena: std.mem.Allocator, column: TableSchema.Column, bytes: []const u8, prepared: []const ColumnPredicate.PreparedPredicate) !EvaluatedPredicates {
    if (prepared.len == 0 or prepared.len > ColumnPredicate.Program.max_instructions) return error.InvalidPredicateProgram;
    var predicates: [ColumnPredicate.Program.max_instructions]ColumnPredicate.Predicate = undefined;
    for (prepared, 0..) |predicate, i| {
        try predicate.validate(column);
        predicates[i] = predicate.predicate;
    }
    return evaluatePredicates(scratch, arena, column, bytes, predicates[0..prepared.len], prepared);
}

fn evaluatePredicates(scratch: std.mem.Allocator, arena: std.mem.Allocator, column: TableSchema.Column, bytes: []const u8, predicates: []const ColumnPredicate.Predicate, prepared: ?[]const ColumnPredicate.PreparedPredicate) !EvaluatedPredicates {
    var sink: PredicateSink = .{ .arena = arena, .column = column, .predicates = predicates, .prepared = prepared };
    errdefer arena.free(sink.outcomes);
    const rows = try decodeInto(false, scratch, column, bytes, &sink);
    return .{ .outcomes = sink.outcomes, .row_count = rows, .predicate_count = predicates.len, .evaluated_values = sink.evaluated_values, .streamed_strings = sink.streamed_strings, .materialized_strings = sink.materialized_strings };
}

fn decodePage(scratch: std.mem.Allocator, arena: std.mem.Allocator, column: TableSchema.Column, bytes: []const u8, rows: ?[]const u32) !Selected {
    var sink: DecodeSink = .{ .arena = arena, .column = column, .rows = rows };
    const count = try decodeInto(false, scratch, column, bytes, &sink);
    return .{ .row_count = count, .cells = sink.cells };
}

fn decodeInto(comptime borrow_plain: bool, scratch: std.mem.Allocator, column: TableSchema.Column, bytes: []const u8, sink: anytype) !u32 {
    try column.validateEncodingAndCollation();
    if (bytes.len < page_header_bytes or !std.mem.eql(u8, bytes[0..4], "TCP1")) return error.InvalidColumnPage;
    if (!std.mem.eql(u8, bytes[4..36], &definition)) return error.IncompatibleDefinition;
    var reader: std.Io.Reader = .fixed(bytes[36..]);
    const encoding = std.enums.fromInt(Encoding, try reader.takeByte()) orelse return error.InvalidColumnPage;
    if (encoding != column.encoding) return error.ColumnEncodingMismatch;
    const row_count = try reader.takeInt(u32, .little);
    if (row_count > 65536) return error.ColumnPageRowLimitExceeded;
    const tags = try reader.take(row_count);
    var value_count: usize = 0;
    for (tags) |tag| switch (tag) {
        0 => value_count += 1,
        1...4 => {},
        else => return error.InvalidColumnPage,
    };
    var temporary = std.heap.ArenaAllocator.init(scratch);
    defer temporary.deinit();
    try sink.start(tags);
    for (tags, 0..) |tag, i| {
        const details = if (borrow_plain and sink.destination(i) != null) sink.arena else temporary.allocator();
        const cell: Values.Cell = switch (tag) {
            0, 1 => .null,
            2 => .missing,
            3 => .{ .type_error = std.enums.fromInt(Types.Kind, try reader.takeByte()) orelse return error.InvalidColumnPage },
            4 => blk: {
                const alt_count = try reader.takeInt(u16, .little);
                if (@as(usize, alt_count) * 17 > reader.end - reader.seek) return error.InvalidColumnPage;
                const alts = try details.alloc(Values.Alternative, alt_count);
                for (alts) |*alt| alt.* = .{
                    .counter = try reader.takeInt(u64, .little),
                    .replica = try reader.takeInt(u128, .big),
                    .ordinal = try reader.takeInt(u16, .little),
                    .value = switch (try reader.takeByte()) {
                        0 => .null,
                        1 => .{ .type_error = std.enums.fromInt(Types.Kind, try reader.takeByte()) orelse return error.InvalidColumnPage },
                        2 => .{ .value = try readCanonicalValue(details, &reader, column.type) },
                        else => return error.InvalidColumnPage,
                    },
                };
                break :blk .{ .conflict = alts };
            },
            else => unreachable,
        };
        if (tag != 0) {
            try validatePhysicalCell(column, cell);
            try sink.nonValue(i, cell);
        }
        _ = temporary.reset(.retain_capacity);
    }

    if (comptime @TypeOf(sink.*) == PlainSink) {
        sink.acceptPlain(try PlainBuffers.read(column, bytes, 36 + reader.seek, tags));
        return row_count;
    } else switch (column.encoding) {
        .plain => {
            if (PlainBuffers.supports(column.type)) {
                const buffers = try PlainBuffers.read(column, bytes, 36 + reader.seek, tags);
                for (tags, 0..) |tag, row| if (tag == 0) {
                    try sink.emit(.{ .value = buffers.value(row) }, 1);
                };
                return row_count;
            }
            var row: usize = 0;
            for (0..value_count) |_| {
                while (tags[row] != 0) row += 1;
                const values = if (borrow_plain and sink.destination(row) != null) sink.arena else temporary.allocator();
                try sink.emit(.{ .value = try readCanonicalValue(values, &reader, column.type) }, 1);
                _ = temporary.reset(.retain_capacity);
                row += 1;
            }
        },
        .bitpacked => try decodeBitpackedValues(&reader, value_count, sink),
        .rle => try decodeRleValues(&temporary, &reader, value_count, sink),
        .dictionary => try decodeDictionaryValues(scratch, &temporary, &reader, value_count, sink),
        .fsst => try decodeFsstValues(&temporary, &reader, value_count, sink),
        .comp_3, .zoned, .comp, .ibm_hfp => for (0..value_count) |_| {
            const cell = switch (column.encoding) {
                .comp_3 => decodeComp3(try reader.take(16), column.type),
                .zoned => decodeZoned(try reader.take(31), column.type),
                .comp => decodeComp4(try reader.take(switch (column.type) {
                    .int16 => @as(usize, 2),
                    .int32 => 4,
                    else => 8,
                }), column.type),
                .ibm_hfp => decodeIbmHfp(try reader.take(8), column.type),
                else => unreachable,
            };
            try sink.emit(cell, 1);
        },
        .ebcdic => for (0..value_count) |_| {
            const len = try reader.takeInt(u32, .little);
            const raw = try reader.take(len);
            const capacity = std.math.mul(usize, len, 2) catch return error.InvalidColumnPage;
            const buffer = try temporary.allocator().alloc(u8, capacity);
            const utf8 = try decodeEbcdic037(raw, buffer);
            try sink.emit(.{ .value = .{ .atom = .{ .bytes = utf8 } } }, 1);
            _ = temporary.reset(.retain_capacity);
        },
    }
    if (reader.seek != reader.end) return error.InvalidColumnPage;
    return row_count;
}

const DecodeSink = struct {
    arena: std.mem.Allocator,
    column: TableSchema.Column,
    rows: ?[]const u32,
    tags: []const u8 = &.{},
    cells: []Values.Cell = &.{},
    next_row: usize = 0,
    borrow_plain: bool = false,

    fn destination(self: *const DecodeSink, row: usize) ?usize {
        const rows = self.rows orelse return row;
        var lo: usize = 0;
        var hi = rows.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (rows[mid] < row) lo = mid + 1 else hi = mid;
        }
        return if (lo < rows.len and rows[lo] == row) lo else null;
    }
    fn start(self: *DecodeSink, tags: []const u8) !void {
        if (self.rows) |rows| for (rows, 0..) |row, i| {
            if (row >= tags.len or (i > 0 and rows[i - 1] >= row)) return error.InvalidColumnSelection;
        };
        self.tags = tags;
        self.cells = try self.arena.alloc(Values.Cell, if (self.rows) |rows| rows.len else tags.len);
    }
    fn nonValue(self: *DecodeSink, row: usize, cell: Values.Cell) !void {
        if (self.destination(row)) |slot| self.cells[slot] = if (self.borrow_plain) cell else try Values.cloneValidated(self.arena, cell);
    }
    const Cached = struct { cell: Values.Cell, owned: bool = false };
    fn prepare(self: *DecodeSink, cell: Values.Cell) !Cached {
        try validatePhysicalCell(self.column, cell);
        return .{ .cell = cell, .owned = self.borrow_plain };
    }
    fn emit(self: *DecodeSink, cell: Values.Cell, repeat: usize) !void {
        var cached = try self.prepare(cell);
        try self.emitCached(&cached, repeat);
    }
    // Selected RLE/dictionary repetitions share one detached owned value.
    fn emitCached(self: *DecodeSink, cached: *Cached, repeat: usize) !void {
        for (0..repeat) |_| {
            while (self.next_row < self.tags.len and self.tags[self.next_row] != 0) self.next_row += 1;
            if (self.next_row == self.tags.len) return error.InvalidColumnPage;
            if (self.destination(self.next_row)) |slot| {
                if (!cached.owned) {
                    cached.cell = try Values.cloneValidated(self.arena, cached.cell);
                    cached.owned = true;
                }
                self.cells[slot] = cached.cell;
            }
            self.next_row += 1;
        }
    }
};

const PredicateSink = struct {
    arena: std.mem.Allocator,
    column: TableSchema.Column,
    predicates: []const ColumnPredicate.Predicate,
    prepared: ?[]const ColumnPredicate.PreparedPredicate = null,
    tags: []const u8 = &.{},
    outcomes: []ColumnPredicate.Outcome = &.{},
    next_row: usize = 0,
    evaluated_values: usize = 0,
    streamed_strings: usize = 0,
    materialized_strings: usize = 0,
    const Cached = [ColumnPredicate.Program.max_instructions]ColumnPredicate.Outcome;
    fn start(self: *PredicateSink, tags: []const u8) !void {
        self.tags = tags;
        self.outcomes = try self.arena.alloc(ColumnPredicate.Outcome, tags.len * self.predicates.len);
    }
    fn nonValue(self: *PredicateSink, row: usize, cell: Values.Cell) !void {
        for (self.predicates, 0..) |predicate, i| self.outcomes[i * self.tags.len + row] = try predicate.evaluate(self.column, cell);
    }
    fn prepare(self: *PredicateSink, cell: Values.Cell) !Cached {
        try validatePhysicalCell(self.column, cell);
        self.evaluated_values += 1;
        var result: Cached = undefined;
        for (self.predicates, 0..) |predicate, i| result[i] = if (self.prepared) |prepared| try prepared[i].evaluate(self.column, cell) else try predicate.evaluate(self.column, cell);
        return result;
    }
    fn emit(self: *PredicateSink, cell: Values.Cell, repeat: usize) !void {
        var cached = try self.prepare(cell);
        try self.emitCached(&cached, repeat);
    }
    fn emitCached(self: *PredicateSink, cached: *Cached, repeat: usize) !void {
        return self.emitOutcomes(cached[0..self.predicates.len], repeat);
    }
    fn emitOutcomes(self: *PredicateSink, cached: []const ColumnPredicate.Outcome, repeat: usize) !void {
        for (0..repeat) |_| {
            while (self.next_row < self.tags.len and self.tags[self.next_row] != 0) self.next_row += 1;
            if (self.next_row == self.tags.len) return error.InvalidColumnPage;
            for (cached, 0..) |outcome, i| self.outcomes[i * self.tags.len + self.next_row] = outcome;
            self.next_row += 1;
        }
    }
};

fn scalarToU64(expected: Types.Type, val: Values.Value) u64 {
    return switch (expected) {
        .boolean => @intFromBool(val.atom.boolean),
        .uint8, .uint16, .uint32, .uint64 => @intCast(val.atom.unsigned),
        .int8, .int16, .int32, .int64 => @bitCast(@as(i64, @intCast(val.atom.signed))),
        .date => @intCast(@as(u32, @bitCast(val.atom.date))),
        .time => val.atom.time,
        .timestamp => @bitCast(val.atom.timestamp),
        else => unreachable,
    };
}

fn u64ToScalarCell(expected: Types.Type, word: u64) !Values.Cell {
    if (expected == .boolean and word > 1) return error.InvalidBitpackedPage;
    return .{ .value = .{ .atom = switch (expected) {
        .boolean => .{ .boolean = word != 0 },
        .uint8, .uint16, .uint32, .uint64 => .{ .unsigned = word },
        .int8, .int16, .int32, .int64 => .{ .signed = @as(i64, @bitCast(word)) },
        .date => .{ .date = @bitCast(@as(u32, @intCast(word))) },
        .time => .{ .time = word },
        .timestamp => .{ .timestamp = @bitCast(word) },
        else => unreachable,
    } } };
}

fn encodeBitpackedValues(writer: *std.Io.Writer, expected: Types.Type, values: []const Values.Value) !void {
    if (values.len == 0) return;
    var min_val: u64 = std.math.maxInt(u64);
    var max_val: u64 = 0;
    for (values) |v| {
        const w = scalarToU64(expected, v);
        min_val = @min(min_val, w);
        max_val = @max(max_val, w);
    }
    const delta = max_val - min_val;
    const bit_width: u8 = if (delta == 0) 0 else @intCast(64 - @clz(delta));
    try writer.writeInt(u64, min_val, .little);
    try writer.writeByte(bit_width);
    if (bit_width == 0) return;

    var bit_acc: u128 = 0;
    var acc_bits: u8 = 0;
    const shift_w: u7 = @intCast(bit_width);
    const mask: u64 = if (bit_width == 64) std.math.maxInt(u64) else (@as(u64, 1) << @intCast(bit_width)) - 1;
    for (values) |v| {
        const offset = (scalarToU64(expected, v) - min_val) & mask;
        bit_acc |= (@as(u128, offset) << @intCast(acc_bits));
        acc_bits += @intCast(shift_w);
        while (acc_bits >= 8) {
            try writer.writeByte(@truncate(bit_acc));
            bit_acc >>= 8;
            acc_bits -= 8;
        }
    }
    if (acc_bits > 0) {
        try writer.writeByte(@truncate(bit_acc));
    }
}

fn decodeBitpackedValues(reader: *std.Io.Reader, count: usize, sink: anytype) !void {
    if (count == 0) return;
    const min_val = try reader.takeInt(u64, .little);
    const bit_width = try reader.takeByte();
    if (bit_width > 64) return error.InvalidBitpackedPage;
    if (bit_width == 0) {
        try sink.emit(try u64ToScalarCell(sink.column.type, min_val), count);
        return;
    }
    var bit_acc: u128 = 0;
    var acc_bits: u8 = 0;
    const mask: u64 = if (bit_width == 64) std.math.maxInt(u64) else (@as(u64, 1) << @intCast(bit_width)) - 1;
    for (0..count) |_| {
        while (acc_bits < bit_width) {
            bit_acc |= (@as(u128, try reader.takeByte()) << @intCast(acc_bits));
            acc_bits += 8;
        }
        const offset: u64 = @as(u64, @truncate(bit_acc)) & mask;
        bit_acc >>= @intCast(bit_width);
        acc_bits -= bit_width;
        const word = std.math.add(u64, min_val, offset) catch return error.InvalidBitpackedPage;
        try sink.emit(try u64ToScalarCell(sink.column.type, word), 1);
    }
}

fn encodeRleValues(writer: *std.Io.Writer, expected: Types.Type, values: []const Values.Value) !void {
    if (values.len == 0) {
        try writer.writeInt(u32, 0, .little);
        return;
    }
    var runs: u32 = 1;
    for (1..values.len) |i| {
        if (!valuesEqual(expected, values[i - 1], values[i])) runs += 1;
    }
    try writer.writeInt(u32, runs, .little);
    var run_start: usize = 0;
    for (1..values.len + 1) |i| {
        if (i == values.len or !valuesEqual(expected, values[run_start], values[i])) {
            try writeCanonicalValue(writer, expected, values[run_start]);
            try writer.writeInt(u32, @intCast(i - run_start), .little);
            run_start = i;
        }
    }
}

fn decodeRleValues(temporary: *std.heap.ArenaAllocator, reader: *std.Io.Reader, count: usize, sink: anytype) !void {
    const runs = try reader.takeInt(u32, .little);
    if (runs > count) return error.InvalidRlePage;
    var pos: usize = 0;
    for (0..runs) |_| {
        const val = try readCanonicalValue(temporary.allocator(), reader, sink.column.type);
        const len = try reader.takeInt(u32, .little);
        if (len == 0 or len > count - pos) return error.InvalidRlePage;
        try sink.emit(.{ .value = val }, len);
        pos += len;
        _ = temporary.reset(.retain_capacity);
    }
    if (pos != count) return error.InvalidRlePage;
}

fn encodeDictionaryValues(allocator: std.mem.Allocator, writer: *std.Io.Writer, expected: Types.Type, values: []const Values.Value) !void {
    var dict = std.ArrayList(Values.Value).empty;
    defer dict.deinit(allocator);
    const codes = try allocator.alloc(u32, values.len);
    defer allocator.free(codes);

    for (values, 0..) |v, i| {
        var found: ?u32 = null;
        for (dict.items, 0..) |dv, di| {
            if (valuesEqual(expected, dv, v)) {
                found = @intCast(di);
                break;
            }
        }
        if (found) |code| {
            codes[i] = code;
        } else {
            const new_code: u32 = @intCast(dict.items.len);
            try dict.append(allocator, v);
            codes[i] = new_code;
        }
    }
    try writer.writeInt(u32, @intCast(dict.items.len), .little);
    for (dict.items) |dv| try writeCanonicalValue(writer, expected, dv);
    for (codes) |code| try writer.writeInt(u32, code, .little);
}

fn decodeDictionaryValues(scratch: std.mem.Allocator, temporary: *std.heap.ArenaAllocator, reader: *std.Io.Reader, count: usize, sink: anytype) !void {
    const dict_len = try reader.takeInt(u32, .little);
    if (dict_len > count) return error.InvalidDictionaryCode;
    if (comptime @TypeOf(sink.*) == PredicateSink) {
        // Reserve only the actual predicate width, not a maximum-sized cache
        // entry per dictionary value. Scalar payloads borrow the encoded page;
        // only outcomes survive evaluation, independent of total text size.
        const width = sink.predicates.len;
        const dict = try scratch.alloc(ColumnPredicate.Outcome, @as(usize, dict_len) * width);
        defer scratch.free(dict);
        for (0..dict_len) |i| {
            const value = try readCanonicalValue(temporary.allocator(), reader, sink.column.type);
            const outcomes = try sink.prepare(.{ .value = value });
            @memcpy(dict[i * width ..][0..width], outcomes[0..width]);
        }
        for (0..count) |_| {
            const code = try reader.takeInt(u32, .little);
            if (code >= dict_len) return error.InvalidDictionaryCode;
            try sink.emitOutcomes(dict[@as(usize, code) * width ..][0..width], 1);
        }
    } else {
        // Projection retains borrowed dictionary values until selected copies
        // detach; unlike predicate outcomes these still need their payloads.
        const dict = try scratch.alloc(@TypeOf(sink.*).Cached, dict_len);
        defer scratch.free(dict);
        for (dict) |*entry| {
            const value = try readCanonicalValue(temporary.allocator(), reader, sink.column.type);
            entry.* = try sink.prepare(.{ .value = value });
        }
        for (0..count) |_| {
            const code = try reader.takeInt(u32, .little);
            if (code >= dict.len) return error.InvalidDictionaryCode;
            try sink.emitCached(&dict[code], 1);
        }
    }
}

/// Fast Static Symbol Table (FSST) string compression: builds a compact symbol table
/// of up to 254 frequent 1-to-8 byte substrings and encodes strings as symbol codes
/// (`0..symbol_count-1`) with `0xFF` literal escape bytes.
fn encodeFsstValues(writer: *std.Io.Writer, values: []const Values.Value) !void {
    var symbols: [254][]const u8 = undefined;
    var symbol_count: u8 = 0;

    // Harvest up to 254 recurring 8-byte, 4-byte, and 2-byte substrings from input values
    inline for (.{ @as(usize, 8), @as(usize, 4), @as(usize, 2) }) |sym_len| {
        for (values) |v| {
            const s = v.atom.bytes;
            var pos: usize = 0;
            while (pos + sym_len <= s.len and symbol_count < 254) : (pos += sym_len) {
                const cand = s[pos .. pos + sym_len];
                var exists = false;
                for (symbols[0..symbol_count]) |existing| {
                    if (std.mem.eql(u8, existing, cand)) {
                        exists = true;
                        break;
                    }
                }
                if (!exists) {
                    symbols[symbol_count] = cand;
                    symbol_count += 1;
                }
            }
        }
    }

    try writer.writeByte(symbol_count);
    for (symbols[0..symbol_count]) |sym| {
        try writer.writeByte(@intCast(sym.len));
        try writer.writeAll(sym);
    }

    for (values) |v| {
        const s = v.atom.bytes;
        try writer.writeInt(u32, @intCast(s.len), .little);
        var token_count: u32 = 0;
        var pos: usize = 0;
        while (pos < s.len) {
            var matched: ?u8 = null;
            for (symbols[0..symbol_count], 0..) |sym, idx| {
                if (pos + sym.len <= s.len and std.mem.eql(u8, s[pos .. pos + sym.len], sym)) {
                    matched = @intCast(idx);
                    pos += sym.len;
                    break;
                }
            }
            if (matched != null) {
                token_count += 1;
            } else {
                token_count += 2; // 0xFF escape + literal byte
                pos += 1;
            }
        }
        try writer.writeInt(u32, token_count, .little);
        pos = 0;
        while (pos < s.len) {
            var matched: ?u8 = null;
            for (symbols[0..symbol_count], 0..) |sym, idx| {
                if (pos + sym.len <= s.len and std.mem.eql(u8, s[pos .. pos + sym.len], sym)) {
                    matched = @intCast(idx);
                    pos += sym.len;
                    break;
                }
            }
            if (matched) |code| {
                try writer.writeByte(code);
            } else {
                try writer.writeByte(0xFF);
                try writer.writeByte(s[pos]);
                pos += 1;
            }
        }
    }
}

fn decodeFsstTokenStream(
    symbols: []const []const u8,
    tokens: []const u8,
    buf: []u8,
) !void {
    var ti: usize = 0;
    var bi: usize = 0;
    while (ti < tokens.len) {
        const tok = tokens[ti];
        ti += 1;
        if (tok == 0xFF) {
            if (ti >= tokens.len or bi >= buf.len) return error.InvalidFsstStream;
            buf[bi] = tokens[ti];
            ti += 1;
            bi += 1;
        } else {
            if (tok >= symbols.len) return error.InvalidFsstStream;
            const sym = symbols[tok];
            if (bi + sym.len > buf.len) return error.InvalidFsstStream;
            @memcpy(buf[bi .. bi + sym.len], sym);
            bi += sym.len;
        }
    }
    if (bi != buf.len) return error.InvalidFsstStream;
}

fn decodeFsstValues(temporary: *std.heap.ArenaAllocator, reader: *std.Io.Reader, count: usize, sink: anytype) !void {
    const symbol_count = try reader.takeByte();
    if (symbol_count > 254) return error.InvalidFsstTable;
    var symbols: [254][]const u8 = undefined;
    for (0..symbol_count) |i| {
        const sym_len = try reader.takeByte();
        if (sym_len == 0 or sym_len > 8) return error.InvalidFsstTable;
        symbols[i] = try reader.take(sym_len);
    }
    var stack_buf: [1024]u8 = undefined;
    for (0..count) |_| {
        const decoded_len = try reader.takeInt(u32, .little);
        const token_len = try reader.takeInt(u32, .little);
        const tokens = try reader.take(token_len);
        if (@as(u64, decoded_len) > @as(u64, token_len) * 8) return error.InvalidFsstStream;
        if (decoded_len > (Types.Limits{}).value_bytes) return error.ValueBudgetExceeded;
        if (comptime @TypeOf(sink.*) == PredicateSink) {
            var cached: PredicateSink.Cached = undefined;
            if (try streamFsstPredicates(symbols[0..symbol_count], tokens, decoded_len, sink.column, sink.predicates, sink.prepared, &cached)) {
                try sink.emitCached(&cached, 1);
                sink.evaluated_values += 1;
                sink.streamed_strings += 1;
                continue;
            }
            sink.materialized_strings += 1;
        }
        const is_predicate_sink = comptime (@TypeOf(sink.*) != DecodeSink);
        const can_use_stack = decoded_len <= stack_buf.len and (is_predicate_sink or !sink.borrow_plain);
        const buf = if (can_use_stack)
            stack_buf[0..decoded_len]
        else
            try temporary.allocator().alloc(u8, decoded_len);
        try decodeFsstTokenStream(symbols[0..symbol_count], tokens, buf);
        try sink.emit(.{ .value = .{ .atom = .{ .bytes = buf } } }, 1);
        if (!can_use_stack) _ = temporary.reset(.retain_capacity);
    }
}

// Physical pages preserve all five states, even when a source will subsequently
// refuse one at its row boundary. Validate conflict structure and payloads before
// a predicate or selection can hide them.
fn validatePhysicalCell(column: TableSchema.Column, cell: Values.Cell) !void {
    var field = column.field();
    field.optional = true;
    field.nullable = true;
    try cell.validate(field, .{});
    if (column.type == .utf8) switch (cell) {
        .value => |value| {
            try Collation.validateBytes(value.atom.bytes, column.collation);
            if (column.max_characters) |maximum| {
                if (try std.unicode.utf8CountCodepoints(value.atom.bytes) > maximum) return error.CharacterLimitExceeded;
            }
        },
        .conflict => |alternatives| for (alternatives) |alternative| {
            if (alternative.value == .value) try Collation.validateBytes(alternative.value.value.atom.bytes, column.collation);
        },
        else => {},
    };
}

/// Compare decoded symbol bytes directly, retaining only a UTF-8 scalar and a
/// lexical decision. Even after a decision is known, consume and validate every
/// token, scalar and decoded-length claim. CP037 and complex patterns use the
/// shared bounded decoder until they have an equivalent streaming kernel.
fn streamFsstPredicates(symbols: []const []const u8, tokens: []const u8, decoded_len: u32, column: TableSchema.Column, predicates: []const ColumnPredicate.Predicate, prepared: ?[]const ColumnPredicate.PreparedPredicate, outcomes: *PredicateSink.Cached) !bool {
    if (column.collation != .none and column.collation != .utf8_binary and column.collation != .ascii_ci) return false;
    var targets: [ColumnPredicate.Program.max_instructions][]const u8 = undefined;
    var orders: [ColumnPredicate.Program.max_instructions]std.math.Order = @splat(.eq);
    for (predicates, 0..) |predicate, i| targets[i] = switch (predicate) {
        .compare => |cmp| if (prepared) |owned| owned[i].comparison.?.weights else cmp.value.bytes,
        .starts_with => |prefix| if (prepared) |owned| owned[i].comparison.?.weights else prefix,
        .all, .state, .null_compare => "",
        else => return false,
    };
    var position: usize = 0;
    var cursor: usize = 0;
    var scalar: [4]u8 = undefined;
    var scalar_len: usize = 0;
    var scalar_need: usize = 0;
    var characters: usize = 0;
    while (cursor < tokens.len) {
        const token = tokens[cursor];
        cursor += 1;
        const chunk = if (token == 0xff) blk: {
            if (cursor == tokens.len) return error.InvalidFsstStream;
            cursor += 1;
            break :blk tokens[cursor - 1 .. cursor];
        } else blk: {
            if (token >= symbols.len) return error.InvalidFsstStream;
            break :blk symbols[token];
        };
        if (chunk.len > decoded_len -| position) return error.InvalidFsstStream;
        for (chunk) |byte| {
            if (column.type == .utf8) {
                if (scalar_len == 0) scalar_need = std.unicode.utf8ByteSequenceLength(byte) catch return error.InvalidUtf8;
                scalar[scalar_len] = byte;
                scalar_len += 1;
                if (scalar_len == scalar_need) {
                    _ = std.unicode.utf8Decode(scalar[0..scalar_len]) catch return error.InvalidUtf8;
                    scalar_len = 0;
                    characters += 1;
                }
            }
            for (targets[0..predicates.len], orders[0..predicates.len]) |target, *order| {
                if (order.* == .eq and position < target.len) {
                    const left = if (column.collation == .ascii_ci) Collation.asciiLower(byte) else byte;
                    const right = if (column.collation == .ascii_ci and prepared == null) Collation.asciiLower(target[position]) else target[position];
                    order.* = std.math.order(left, right);
                }
            }
            position += 1;
        }
    }
    if (position != decoded_len) return error.InvalidFsstStream;
    if (scalar_len != 0) return error.InvalidUtf8;
    if (column.max_characters) |maximum| if (characters > maximum) return error.CharacterLimitExceeded;
    for (predicates, targets[0..predicates.len], orders[0..predicates.len], outcomes[0..predicates.len]) |predicate, target, initial_order, *outcome| {
        const order = if (initial_order == .eq and predicate != .starts_with) std.math.order(position, target.len) else initial_order;
        const selected = switch (predicate) {
            .all => true,
            .state => |state| state == .value,
            .null_compare => {
                outcome.* = .unknown;
                continue;
            },
            .starts_with => order == .eq and position >= target.len,
            .compare => |cmp| switch (cmp.op) {
                .eq => order == .eq,
                .ne => order != .eq,
                .lt => order == .lt,
                .le => order != .gt,
                .gt => order == .gt,
                .ge => order != .lt,
            },
            else => unreachable,
        };
        outcome.* = if (selected) .yes else .no;
    }
    return true;
}

fn valuesEqual(expected: Types.Type, a: Values.Value, b: Values.Value) bool {
    return switch (a) {
        .atom => |la| if (la == .float)
            @as(u64, @bitCast(la.float)) == @as(u64, @bitCast(b.atom.float))
        else
            (Values.atomOrder(la, b.atom, expected) catch return false) == .eq,
        .json => |lj| std.mem.eql(u8, lj, b.json),
        else => false,
    };
}

fn writeCanonicalValue(writer: *std.Io.Writer, expected: Types.Type, val: Values.Value) !void {
    const field: Types.Field = .{ .name = "v", .type = expected, .nullable = true };
    const cell: Values.Cell = .{ .value = val };
    // Column encoders use a fixed segment budget. Encode into that remaining
    // buffer, without imposing a separate 4 KiB limit on each logical value.
    const start = writer.end;
    try writer.writeInt(u32, 0, .little);
    const encoded = try Types.Codec.encodeBound(cell, field, writer.buffer[writer.end..]);
    std.mem.writeInt(u32, writer.buffer[start..][0..4], @intCast(encoded.len), .little);
    writer.end += encoded.len;
}

fn readCanonicalValue(arena: std.mem.Allocator, reader: *std.Io.Reader, expected: Types.Type) !Values.Value {
    const field: Types.Field = .{ .name = "v", .type = expected, .nullable = true };
    const len = try reader.takeInt(u32, .little);
    const slice = try reader.take(len);
    const decoded = try Types.Codec.decodeBoundBorrowingBytes(arena, field, slice);
    if (decoded != .value) return error.InvalidColumnPage;
    return decoded.value;
}

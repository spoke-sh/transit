//! Immutable concrete rows or typed predicate work under an exact definition.
//! Staging is not admission. Binary cells preserve floating-point bit patterns.
const std = @import("std");
const p = @import("transit_protocol");
const d = p.DataLifecycle;
const f = @import("transit_fuze");
const Declaration = @import("TableDeclaration.zig");
const Changes = @import("TableChanges.zig");
const Objects = @import("TransitObjectStore.zig");
pub const max_bytes = @import("TransitLog.zig").max_payload_bytes;
const max_metadata_bytes = 4096;
const header_bytes = 44;

/// The native principal namespace includes zero; row origins reserve zero.
/// Operation claims prevent reuse across targets within a catalog. An ordinal
/// identifies an INSERT row, independently of its key or later UPDATEs.
pub fn insertIdentity(operation: d.Operation, ordinal: u32) !f.TableRow.Identity {
    try operation.validate();
    return .{ .origin = operation.principal + 1, .operation = operation.operation, .ordinal = ordinal };
}

pub const Request = struct {
    binding: d.Binding,
    interpretation: Declaration.Stored,
    changes: []const Changes.Change,
    ingestion: Changes.Ingestion,
    statement: ?f.TableDml.Plan = null,

    pub fn validate(self: Request) !void {
        try self.binding.validate();
        try self.interpretation.validate();
        if (self.interpretation.retired or !std.meta.eql(self.binding.expected_definition, @as(?d.Definition, self.interpretation.interpretation))) return error.InvalidTableMutationIntent;
        if (self.changes.len > Changes.max_changes) return error.TableBatchTooLarge;
        switch (self.binding.action) {
            .insert, .update, .delete, .truncate => {},
            else => return error.UnsupportedTableAction,
        }
        if (self.binding.action == .truncate and self.interpretation.kind != .table) return error.InvalidTableStatementIntent;
        if (self.interpretation.kind == .kv) {
            if (self.binding.action != .insert or self.statement != null or self.changes.len == 0) return error.InvalidKVOperation;
            for (self.changes, 0..) |change, ordinal| switch (change) {
                .put => |value| {
                    if (value.expected_revision) |revision| {
                        try revision.validate();
                        if (value.expect == .absent) return error.InvalidKVOperation;
                    }
                    if (!std.meta.eql(value.row.identity, try insertIdentity(self.binding.identity, @intCast(ordinal)))) return error.InvalidInsertRowIdentity;
                    if (value.row.cells.len != 2) return error.InvalidKVOperation;
                    const key_cell = value.row.cells[0];
                    if (key_cell != .value or key_cell.value != .atom or key_cell.value.atom != .bytes) return error.InvalidKVKey;
                    const key_bytes = key_cell.value.atom.bytes;
                    if (key_bytes.len == 0 or key_bytes.len > @import("KVPartition.zig").max_key_bytes) return error.InvalidKVKey;
                    const cell = value.row.cells[1];
                    if (cell == .value and cell.value == .atom and cell.value.atom == .bytes and cell.value.atom.bytes.len > @import("KVPartition.zig").max_value_bytes) return error.KVValueTooLarge;
                },
                .remove => {},
                else => return error.InvalidKVOperation,
            };
            return;
        }
        if (self.statement) |plan| {
            if (self.changes.len != 0 or self.ingestion != .bulk or self.binding.expected_data == null or
                plan.action == .insert or !std.mem.eql(u8, @tagName(plan.action), @tagName(self.binding.action))) return error.InvalidTableStatementIntent;
            try plan.validate();
            if (!std.mem.eql(u8, &try plan.schema.fingerprint(), &self.interpretation.schema_fingerprint)) return error.TableSchemaChanged;
            return;
        }
        if (self.binding.action == .truncate) return error.InvalidTableStatementIntent;
        for (self.changes) |change| if (change == .put and change.put.expected_revision != null) return error.UnsupportedTableMutationShape;
        for (self.changes, 0..) |change, ordinal| switch (self.binding.action) {
            .insert => {
                if (change != .put or change.put.expect != .absent) return error.UnsupportedTableMutationShape;
                if (!std.meta.eql(change.put.row.identity, try insertIdentity(self.binding.identity, @intCast(ordinal)))) return error.InvalidInsertRowIdentity;
            },
            .update => if (change != .replace and (change != .put or change.put.expect != .present)) return error.UnsupportedTableMutationShape,
            .delete => if (change != .remove) return error.UnsupportedTableMutationShape,
            else => unreachable,
        };
    }
};
const Metadata = struct { binding: d.Binding, interpretation: Declaration.Stored, ingestion: Changes.Ingestion, work: enum { rows, statement }, count: u16 };
pub const Owned = struct {
    allocator: std.mem.Allocator,
    arena: *std.heap.ArenaAllocator,
    declaration: Declaration.Owned,
    decoded: []f.TableRow.Owned,
    statement: ?f.TableDml.Owned = null,
    count: usize = 0,
    request: Request,

    pub fn deinit(self: *Owned) void {
        if (self.statement) |*plan| plan.deinit();
        for (self.decoded[0..self.count]) |*row| row.deinit();
        self.declaration.deinit();
        self.arena.deinit();
        self.allocator.destroy(self.arena);
        self.* = undefined;
    }
};
fn hash(bytes: []const u8) [32]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return digest;
}
pub fn key(content: d.Content, output: *[96]u8) ![]const u8 {
    try content.validate();
    return std.fmt.bufPrint(output, "table-intents/{x}.data", .{&content.sha256});
}

fn encodeWithSchema(allocator: std.mem.Allocator, schema: f.TableSchema.Schema, request: Request, bytes: []u8) ![]const u8 {
    try request.validate();
    var metadata: [max_metadata_bytes]u8 = undefined;
    var metadata_writer: std.Io.Writer = .fixed(&metadata);
    try std.json.Stringify.value(Metadata{ .binding = request.binding, .interpretation = request.interpretation, .ingestion = request.ingestion, .work = if (request.statement != null) .statement else .rows, .count = @intCast(request.changes.len) }, .{}, &metadata_writer);
    bytes[0..8].* = "TDMLREQ1".*;
    bytes[8..40].* = p.Growth.definition_bytes;
    std.mem.writeInt(u32, bytes[40..44], @intCast(metadata_writer.end), .little);
    var writer: std.Io.Writer = .fixed(bytes[header_bytes..]);
    try writer.writeAll(metadata_writer.buffered());
    if (request.statement) |plan| {
        writer.end += (try f.TableDmlCodec.encode(allocator, plan, bytes[header_bytes + writer.end ..])).len;
    }
    for (request.changes) |change| switch (change) {
        .put => |value| {
            try schema.validateWrite(value.row.cells);
            try writer.writeByte(1);
            try writer.writeByte(@backingInt(value.expect));
            try writer.writeByte(@intFromBool(value.expected_revision != null));
            if (value.expected_revision) |revision| try writer.writeAll(&try revision.encode());
            const length_at = header_bytes + writer.end;
            try writer.writeInt(u32, 0, .little);
            const row = try value.row.encode(schema, bytes[header_bytes + writer.end ..]);
            writer.end += row.len;
            std.mem.writeInt(u32, bytes[length_at..][0..4], @intCast(row.len), .little);
        },
        .replace => |value| {
            try schema.validateWrite(value.row.cells);
            if (value.key.len == 0 or value.key.len > f.Collation.max_sort_key_bytes) return error.InvalidTableKey;
            try writer.writeByte(3);
            try writer.writeInt(u32, @intCast(value.key.len), .little);
            try writer.writeAll(value.key);
            const length_at = header_bytes + writer.end;
            try writer.writeInt(u32, 0, .little);
            const row = try value.row.encode(schema, bytes[header_bytes + writer.end ..]);
            writer.end += row.len;
            std.mem.writeInt(u32, bytes[length_at..][0..4], @intCast(row.len), .little);
        },
        .remove => |value| {
            if (value.len == 0 or value.len > f.Collation.max_sort_key_bytes) return error.InvalidTableKey;
            try writer.writeByte(2);
            try writer.writeInt(u32, @intCast(value.len), .little);
            try writer.writeAll(value);
        },
    };
    return bytes[0 .. header_bytes + writer.end];
}

fn encodedSizeBound(schema: f.TableSchema.Schema, request: Request) !usize {
    var total: usize = header_bytes + max_metadata_bytes;
    if (request.statement != null) {
        total += f.TableDmlCodec.max_bytes;
    }
    for (request.changes) |change| switch (change) {
        .put => |value| {
            try schema.validateWrite(value.row.cells);
            total = try std.math.add(usize, total, 7 + @as(usize, if (value.expected_revision != null) f.TableRow.Identity.encoded_bytes else 0) + try value.row.encodedSize(schema));
        },
        .replace => |value| {
            try schema.validateWrite(value.row.cells);
            if (value.key.len == 0 or value.key.len > f.Collation.max_sort_key_bytes) return error.InvalidTableKey;
            total = try std.math.add(usize, total, 9 + value.key.len + try value.row.encodedSize(schema));
        },
        .remove => |value| {
            if (value.len == 0 or value.len > f.Collation.max_sort_key_bytes) return error.InvalidTableKey;
            total = try std.math.add(usize, total, 5 + value.len);
        },
    };
    return @min(max_bytes, total);
}

pub fn expectedContentWithSchema(allocator: std.mem.Allocator, schema: f.TableSchema.Schema, request: Request) !d.Content {
    try request.validate();
    const bound = try encodedSizeBound(schema, request);
    var stack_buf: [16384]u8 = undefined;
    const bytes = if (bound <= stack_buf.len) stack_buf[0..bound] else try allocator.alloc(u8, bound);
    defer if (bound > stack_buf.len) allocator.free(bytes);
    const encoded = try encodeWithSchema(allocator, schema, request, bytes);
    return .{ .bytes = encoded.len, .sha256 = hash(encoded) };
}

pub fn expectedContent(allocator: std.mem.Allocator, objects: Objects.ObjectStore, request: Request) !d.Content {
    try request.validate();
    var declaration = try Declaration.load(allocator, objects, request.interpretation);
    defer declaration.deinit();
    return expectedContentWithSchema(allocator, declaration.schema.schema, request);
}

pub fn stage(allocator: std.mem.Allocator, objects: Objects.ObjectStore, request: Request) !d.Content {
    try request.validate();
    var declaration = try Declaration.load(allocator, objects, request.interpretation);
    defer declaration.deinit();
    const bound = try encodedSizeBound(declaration.schema.schema, request);
    var stack_buf: [16384]u8 = undefined;
    const bytes = if (bound <= stack_buf.len) stack_buf[0..bound] else try allocator.alloc(u8, bound);
    defer if (bound > stack_buf.len) allocator.free(bytes);
    const encoded = try encodeWithSchema(allocator, declaration.schema.schema, request, bytes);
    const content: d.Content = .{ .bytes = encoded.len, .sha256 = hash(encoded) };
    var name: [96]u8 = undefined;
    const stored = try objects.putImmutable(try key(content, &name), encoded, content.sha256);
    if (stored.size != content.bytes or !std.mem.eql(u8, &stored.sha256, &content.sha256)) return error.InvalidTableMutationIntent;
    return content;
}

pub fn load(allocator: std.mem.Allocator, objects: Objects.ObjectStore, content: d.Content) !Owned {
    if (content.bytes < header_bytes or content.bytes > max_bytes) return error.InvalidTableMutationIntent;
    const arena = try allocator.create(std.heap.ArenaAllocator);
    errdefer allocator.destroy(arena);
    arena.* = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const alloc = arena.allocator();
    var name: [96]u8 = undefined;
    const object_key = try key(content, &name);
    const stored = try objects.head(object_key) orelse return error.TableMutationIntentMissing;
    if (stored.size != content.bytes or !std.mem.eql(u8, &stored.sha256, &content.sha256)) return error.InvalidTableMutationIntent;
    const bytes = try alloc.alloc(u8, @intCast(content.bytes));
    if ((try objects.getRange(object_key, 0, @intCast(bytes.len), bytes)).len != bytes.len or !std.mem.eql(u8, &hash(bytes), &content.sha256)) return error.InvalidTableMutationIntent;
    if (!std.mem.eql(u8, bytes[0..8], "TDMLREQ1")) return error.InvalidTableMutationIntent;
    if (!std.mem.eql(u8, bytes[8..40], &p.Growth.definition_bytes)) return error.IncompatibleDefinition;
    const metadata_length = std.mem.readInt(u32, bytes[40..44], .little);
    if (metadata_length > max_metadata_bytes or metadata_length > bytes.len - header_bytes) return error.InvalidTableMutationIntent;
    const parsed = try std.json.parseFromSlice(Metadata, alloc, bytes[header_bytes..][0..metadata_length], .{});
    defer parsed.deinit();
    const meta = parsed.value;
    if (meta.count > Changes.max_changes) return error.InvalidTableMutationIntent;
    var declaration = try Declaration.load(alloc, objects, meta.interpretation);
    errdefer declaration.deinit();
    if (meta.work == .statement) {
        if (meta.count != 0) return error.InvalidTableMutationIntent;
        var plan = try f.TableDmlCodec.decode(alloc, declaration.schema.schema, bytes[header_bytes + metadata_length ..]);
        errdefer plan.deinit();
        const request: Request = .{ .binding = meta.binding, .interpretation = meta.interpretation, .ingestion = meta.ingestion, .changes = &.{}, .statement = plan.plan };
        try request.validate();
        return .{ .allocator = allocator, .arena = arena, .declaration = declaration, .decoded = &.{}, .statement = plan, .request = request };
    }
    const changes = try alloc.alloc(Changes.Change, meta.count);
    const decoded = try alloc.alloc(f.TableRow.Owned, meta.count);
    var count: usize = 0;
    errdefer for (decoded[0..count]) |*row| row.deinit();
    var reader: std.Io.Reader = .fixed(bytes[header_bytes + metadata_length ..]);
    for (changes) |*change| switch (try reader.takeByte()) {
        1 => {
            const expected = std.enums.fromInt(Changes.Expect, try reader.takeByte()) orelse return error.InvalidTableMutationIntent;
            const revision: ?f.TableRow.Identity = switch (try reader.takeByte()) {
                0 => null,
                1 => try f.TableRow.Identity.decode(try reader.takeArray(f.TableRow.Identity.encoded_bytes)),
                else => return error.InvalidTableMutationIntent,
            };
            const length = try reader.takeInt(u32, .little);
            decoded[count] = try f.TableRow.decode(alloc, declaration.schema.schema, try reader.take(length));
            count += 1;
            try declaration.schema.schema.validateWrite(decoded[count - 1].row().cells);
            change.* = .{ .put = .{ .row = decoded[count - 1].row(), .expect = expected, .expected_revision = revision } };
        },
        2 => {
            const length = try reader.takeInt(u32, .little);
            if (length == 0 or length > f.Collation.max_sort_key_bytes) return error.InvalidTableKey;
            change.* = .{ .remove = try reader.take(length) };
        },
        3 => {
            const key_length = try reader.takeInt(u32, .little);
            if (key_length == 0 or key_length > f.Collation.max_sort_key_bytes) return error.InvalidTableKey;
            const old_key = try reader.take(key_length);
            const row_length = try reader.takeInt(u32, .little);
            decoded[count] = try f.TableRow.decode(alloc, declaration.schema.schema, try reader.take(row_length));
            count += 1;
            try declaration.schema.schema.validateWrite(decoded[count - 1].row().cells);
            change.* = .{ .replace = .{ .key = old_key, .row = decoded[count - 1].row() } };
        },
        else => return error.InvalidTableMutationIntent,
    };
    if (reader.bufferedLen() != 0) return error.InvalidTableMutationIntent;
    const request: Request = .{ .binding = meta.binding, .interpretation = meta.interpretation, .changes = changes, .ingestion = meta.ingestion };
    try request.validate();
    return .{ .allocator = allocator, .arena = arena, .declaration = declaration, .decoded = decoded, .count = count, .request = request };
}

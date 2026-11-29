//! Immutable schema and policy interpretation for a declared Document (`DDECL001`).
//! Catalog publication and grants remain independent of staging these bytes.
const std = @import("std");
const p = @import("transit_protocol");
const d = p.DataLifecycle;
const decl = p.DocumentDeclaration;
const f = @import("transit_fuze");
const Objects = @import("TransitObjectStore.zig");

const header_bytes = 104;
pub const max_properties_bytes = 4096;
pub const max_policy_bytes = 4096;
pub const max_bytes = header_bytes + max_properties_bytes + max_policy_bytes + f.TableSchema.max_bytes;
const Policy = struct { configuration: decl.Configuration, limits: decl.Limits };

pub const Definition = struct {
    object: d.Object,
    revision: u64,
    schema: f.TableSchema.Schema,
    configuration: decl.Configuration,
    limits: decl.Limits,
    properties: []const u8,
    retired: bool = false,

    pub fn validate(self: Definition) !void {
        try self.object.validate();
        try self.schema.validate();
        try self.configuration.validate();
        try self.limits.validate();
        if (self.object.branch != 1 or
            self.revision == 0 or
            self.schema.object != self.object.object or
            self.properties.len > max_properties_bytes)
        {
            return error.InvalidDocumentDeclaration;
        }
        if (self.configuration.representation == .tree and self.schema.primary_key.len != 0) return error.UnsupportedDocumentPrimaryKey;
        if (self.configuration.partitioning.key_column) |column| try self.requireKey(column);
    }

    fn requireKey(self: Definition, id: u64) !void {
        const column = self.schema.columns[try self.schema.index(id)];
        if (column.nullable or !f.TableSchema.keyType(column.type)) return error.InvalidDocumentKeyColumn;
    }

    pub fn encode(self: Definition, output: []u8) ![]const u8 {
        try self.validate();
        if (output.len < header_bytes) return error.DocumentDeclarationTooLarge;
        var policy_writer: std.Io.Writer = .fixed(output[header_bytes..][0..@min(max_policy_bytes, output.len - header_bytes)]);
        var policy_encoder: std.json.Stringify = .{ .writer = &policy_writer };
        try p.Json.write(Policy{ .configuration = self.configuration, .limits = self.limits }, &policy_encoder);
        const policy_bytes = policy_writer.buffered().len;
        const at = header_bytes + policy_bytes;
        if (self.properties.len > output.len - at) return error.DocumentDeclarationTooLarge;
        @memcpy(output[at..][0..self.properties.len], self.properties);
        const schema = try self.schema.encode(output[at + self.properties.len ..]);
        output[0..8].* = "DDECL001".*;
        output[8..40].* = p.Growth.definition_bytes;
        var writer: std.Io.Writer = .fixed(output[40..header_bytes]);
        for ([_]u64{ self.object.scope.realm, self.object.scope.resource, self.object.scope.catalog, self.object.branch, self.object.object, self.revision }) |value| {
            try writer.writeInt(u64, value, .big);
        }
        try writer.writeByte(@intFromBool(self.retired));
        try writer.writeInt(u32, @intCast(policy_bytes), .big);
        try writer.writeInt(u32, @intCast(self.properties.len), .big);
        try writer.writeInt(u32, @intCast(schema.len), .big);
        try writer.writeAll(&.{ 0, 0, 0 });
        return output[0 .. at + self.properties.len + schema.len];
    }
};

/// A live partition may skip intermediate catalog revisions. Only appended
/// columns have an initial value for documents accepted under an older schema.
pub fn requireSchemaEvolution(before: f.TableSchema.Schema, after: f.TableSchema.Schema) !void {
    try before.validate();
    try after.validate();
    if (before.revision == after.revision) {
        if (!std.mem.eql(u8, &try before.fingerprint(), &try after.fingerprint())) return error.UnsupportedDocumentSchemaChange;
        return;
    }
    if (after.revision < before.revision or after.columns.len <= before.columns.len) return error.UnsupportedDocumentSchemaChange;
    const additions = after.columns[before.columns.len..];
    if (after.next_column != try std.math.add(u64, before.next_column, additions.len) or
        after.revision - before.revision > additions.len) return error.UnsupportedDocumentSchemaChange;
    var prefix = after;
    prefix.columns = after.columns[0..before.columns.len];
    prefix.next_column = before.next_column;
    prefix.revision = before.revision;
    if (!std.mem.eql(u8, &try prefix.fingerprint(), &try before.fingerprint())) return error.UnsupportedDocumentSchemaChange;
    for (additions, before.next_column..) |column, expected_id| {
        if (column.id != expected_id or (!column.nullable and column.default == null)) return error.UnsupportedDocumentSchemaChange;
        try column.validateCell(column.initial());
    }
}

/// Typed rows store their physical declaration with each accepted value.
pub fn requireRepresentationEvolution(representation: decl.Representation, before: f.TableSchema.Schema, after: f.TableSchema.Schema) !void {
    if (representation != .sql_row) return requireSchemaEvolution(before, after);
    _ = try rowProjection(before, after);
}

pub fn rowProjection(before: f.TableSchema.Schema, after: f.TableSchema.Schema) !f.TableSchemaProjection {
    try before.validate();
    try after.validate();
    if (before.object != after.object or after.revision < before.revision or after.next_column < before.next_column or
        after.next_column - before.next_column > after.revision - before.revision) return error.UnsupportedDocumentSchemaChange;
    const original = try before.fingerprint();
    if (before.revision == after.revision and !std.mem.eql(u8, &original, &try after.fingerprint())) return error.UnsupportedDocumentSchemaChange;
    // Compare retained column definitions without their names. An immutable
    // ADD default supplies values for rows written under any earlier declaration.
    var columns: [f.TableSchema.max_columns]f.TableSchema.Column = undefined;
    @memcpy(columns[0..before.columns.len], before.columns);
    var initials: [f.TableSchema.max_columns]f.TableSchemaProjection.Initial = undefined;
    var count: usize = 0;
    var previous: ?usize = null;
    for (after.columns) |column| {
        const i = before.index(column.id) catch |err| {
            if (err != error.UnknownColumn) return err;
            if (column.id < before.next_column or (!column.nullable and column.default == null)) return error.UnsupportedDocumentSchemaChange;
            initials[count] = .{ .column = column.id, .value = column.initial() };
            count += 1;
            continue;
        };
        if (count != 0 or (previous != null and previous.? >= i)) return error.UnsupportedDocumentSchemaChange;
        previous = i;
        columns[i] = column;
        columns[i].name = before.columns[i].name;
    }
    var retained = before;
    retained.columns = columns[0..before.columns.len];
    retained.primary_key = after.primary_key;
    retained.integrity = after.integrity;
    if (!std.mem.eql(u8, &original, &try retained.fingerprint())) return error.UnsupportedDocumentSchemaChange;
    return f.TableSchemaProjection.init(before, after, initials[0..count]);
}

pub const Stored = struct {
    declaration: decl.Declaration,
    content: d.Content,
    retired: bool,

    pub fn validate(self: Stored) !void {
        try self.declaration.validate();
        try self.content.validate();
        if (self.content.bytes <= header_bytes or
            self.content.bytes > max_bytes or
            self.declaration.schema.bytes > f.TableSchema.max_bytes or
            !std.mem.eql(u8, &self.declaration.interpretation.digest, &self.content.sha256))
        {
            return error.InvalidDocumentDeclaration;
        }
    }
};

pub const Owned = struct {
    allocator: std.mem.Allocator,
    bytes: []u8,
    schema: f.TableSchema.Owned,
    definition: Definition,

    pub fn stored(self: *const Owned) !Stored {
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(self.bytes, &digest, .{});
        const schema_length = std.mem.readInt(u32, self.bytes[97..101], .big);
        var schema_digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(self.bytes[self.bytes.len - schema_length ..], &schema_digest, .{});
        const result: Stored = .{
            .declaration = .{
                .definition = p.Growth.current_definition,
                .interpretation = .{
                    .object = self.definition.object,
                    .revision = self.definition.revision,
                    .digest = digest,
                },
                .schema = .{ .bytes = schema_length, .sha256 = schema_digest },
                .configuration = self.definition.configuration,
                .limits = self.definition.limits,
            },
            .content = .{ .bytes = self.bytes.len, .sha256 = digest },
            .retired = self.definition.retired,
        };
        try result.validate();
        return result;
    }

    pub fn deinit(self: *Owned) void {
        self.schema.deinit();
        self.allocator.free(self.bytes);
        self.* = undefined;
    }
};

pub fn key(content: d.Content, output: *[96]u8) ![]const u8 {
    try content.validate();
    return std.fmt.bufPrint(output, "document-definitions/{x}.data", .{&content.sha256});
}

pub fn prepare(allocator: std.mem.Allocator, definition: Definition) !Owned {
    const buffer = try allocator.alloc(u8, max_bytes);
    defer allocator.free(buffer);
    const bytes = try allocator.dupe(u8, try definition.encode(buffer));
    errdefer allocator.free(bytes);
    const schema = try definition.schema.clone(allocator);
    var owned_definition = definition;
    owned_definition.schema = schema.schema;
    const policy_length = std.mem.readInt(u32, bytes[89..93], .big);
    owned_definition.properties = bytes[header_bytes + policy_length ..][0..definition.properties.len];
    return .{
        .allocator = allocator,
        .bytes = bytes,
        .schema = schema,
        .definition = owned_definition,
    };
}

pub fn stage(objects: Objects.ObjectStore, owned: *const Owned) !Stored {
    const stored = try owned.stored();
    var name: [96]u8 = undefined;
    const accepted = try objects.putImmutable(try key(stored.content, &name), owned.bytes, stored.content.sha256);
    if (accepted.size != stored.content.bytes or !std.mem.eql(u8, &accepted.sha256, &stored.content.sha256)) {
        return error.InvalidDocumentDeclaration;
    }
    return stored;
}

pub fn load(allocator: std.mem.Allocator, objects: Objects.ObjectStore, stored: Stored) !Owned {
    try stored.validate();
    var name: [96]u8 = undefined;
    const object_key = try key(stored.content, &name);
    const metadata = try objects.head(object_key) orelse return error.DocumentDeclarationMissing;
    if (metadata.size != stored.content.bytes or !std.mem.eql(u8, &metadata.sha256, &stored.content.sha256)) {
        return error.InvalidDocumentDeclaration;
    }
    const bytes = try allocator.alloc(u8, @intCast(stored.content.bytes));
    errdefer allocator.free(bytes);
    if ((try objects.getRange(object_key, 0, @intCast(bytes.len), bytes)).len != bytes.len) {
        return error.InvalidDocumentDeclaration;
    }
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    if (!std.mem.eql(u8, &digest, &stored.content.sha256) or !std.mem.eql(u8, bytes[0..8], "DDECL001")) {
        return error.InvalidDocumentDeclaration;
    }
    if (!std.mem.eql(u8, bytes[8..40], &p.Growth.definition_bytes)) return error.IncompatibleDefinition;
    if (bytes[88] > 1 or !std.mem.allEqual(u8, bytes[101..104], 0)) return error.InvalidDocumentDeclaration;
    const policy_length = std.mem.readInt(u32, bytes[89..93], .big);
    const properties_length = std.mem.readInt(u32, bytes[93..97], .big);
    const schema_length = std.mem.readInt(u32, bytes[97..101], .big);
    if (policy_length > max_policy_bytes or
        properties_length > max_properties_bytes or
        schema_length > f.TableSchema.max_bytes or
        @as(u64, header_bytes) + policy_length + properties_length + schema_length != bytes.len)
    {
        return error.InvalidDocumentDeclaration;
    }
    const policy = try p.Json.parseFromSlice(Policy, allocator, bytes[header_bytes..][0..policy_length]);
    defer policy.deinit();
    var canonical: [max_policy_bytes]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&canonical);
    var encoder: std.json.Stringify = .{ .writer = &writer };
    try p.Json.write(policy.value, &encoder);
    if (!std.mem.eql(u8, bytes[header_bytes..][0..policy_length], writer.buffered())) {
        return error.InvalidDocumentDeclaration;
    }
    var schema = try f.TableSchema.decode(allocator, bytes[bytes.len - schema_length ..]);
    errdefer schema.deinit();
    var reader: std.Io.Reader = .fixed(bytes[40..88]);
    const definition: Definition = .{
        .object = .{
            .scope = .{
                .realm = try reader.takeInt(u64, .big),
                .resource = try reader.takeInt(u64, .big),
                .catalog = try reader.takeInt(u64, .big),
            },
            .branch = try reader.takeInt(u64, .big),
            .object = try reader.takeInt(u64, .big),
        },
        .revision = try reader.takeInt(u64, .big),
        .schema = schema.schema,
        .configuration = policy.value.configuration,
        .limits = policy.value.limits,
        .properties = bytes[header_bytes + policy_length ..][0..properties_length],
        .retired = bytes[88] == 1,
    };
    try definition.validate();
    var result: Owned = .{
        .allocator = allocator,
        .bytes = bytes,
        .schema = schema,
        .definition = definition,
    };
    if (!std.meta.eql(stored, try result.stored())) return error.InvalidDocumentDeclaration;
    return result;
}

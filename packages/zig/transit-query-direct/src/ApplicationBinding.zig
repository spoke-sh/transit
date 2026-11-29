//! Immutable resource inputs to an ordered program. Each value reconstructs
//! its native definition; neither a schema nor a saved binding grants access.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const f = q.fuze;
const p = q.protocol;
const d = p.DataLifecycle;
const a = f.ApplicationProgram;
const w = c.DirectTableProtocol;
const Self = @This();

pub const Table = struct {
    stored: c.storage.TableDeclaration.Stored,
    properties: c.DirectCatalog.Properties,
    schema: w.Binary,
};
pub const KV = struct {
    stored: c.storage.TableDeclaration.Stored,
    properties: c.DirectCatalog.Properties,
    spec: c.storage.KVDeclaration.Spec,
};
pub const Sink = struct {
    stored: c.SourceDeclaration.Stored,
    profile: @FieldType(c.SourceDeclaration.Payload, "sink"),

    pub fn declaration(self: Sink) c.SourceDeclaration.Definition {
        return .{ .definition = p.Growth.current_definition, .object = self.stored.interpretation.object, .revision = self.stored.interpretation.revision, .properties = self.stored.properties, .owner = self.stored.owner, .payload = .{ .sink = self.profile } };
    }
};
schema: ?c.TableAuthority.Name = null,
value: union(enum) { table: Table, document: c.DirectDocumentTreeProtocol.Definition, kv: KV, log: c.DirectLogProtocol.Definition, sink: Sink },

pub fn schemaSlice(self: *const Self) ?[]const u8 {
    return if (self.schema) |*s| s.slice() else null;
}

pub fn table(value: w.Definition) Self {
    return .{ .value = .{ .table = .{ .stored = value.interpretation, .schema = value.schema, .properties = .{
        .namespace = value.namespace,
        .authorization = value.authorization,
        .name = value.name,
        .document = value.document,
        .native_binding = value.native_binding,
    } } } };
}
pub fn kv(value: c.DirectKV.Definition) Self {
    return .{ .value = .{ .kv = .{ .stored = value.interpretation, .spec = value.spec, .properties = .{
        .namespace = value.namespace,
        .authorization = value.authorization,
        .name = value.name,
        .native_binding = value.native_binding,
    } } } };
}
pub fn interpretation(self: Self) d.Definition {
    return switch (self.value) {
        inline .table, .kv, .sink => |v| v.stored.interpretation,
        inline .log, .document => |v| v.declaration.stored.declaration.interpretation,
    };
}
pub fn name(self: Self) c.TableAuthority.Name {
    return switch (self.value) {
        inline .table, .kv => |v| v.properties.name,
        inline .log, .document => |v| v.declaration.properties.name,
        .sink => |v| v.stored.properties.name,
    };
}
pub fn namespace(self: Self) u64 {
    return switch (self.value) {
        inline .table, .kv => |v| v.properties.namespace,
        inline .log, .document => |v| v.declaration.properties.namespace,
        .sink => |v| v.stored.properties.namespace,
    };
}
pub fn nativeBinding(self: Self) ?f.NativeBinding.Kind {
    return switch (self.value) {
        inline .table, .kv => |v| v.properties.native_binding,
        .document, .log, .sink => null,
    };
}
pub fn kind(self: Self) @FieldType(a.Types.Resource, "kind") {
    return switch (self.value) {
        .table => .table,
        .document => .document,
        .kv => .kv,
        .log => |v| if (v.declaration.kind() == .queue) .queue else .stream,
        .sink => .sink,
    };
}
pub fn validate(self: Self, allocator: std.mem.Allocator, connection: w.Connection) !void {
    if (self.schema) |s| try s.validate();
    try connection.validate();
    try connection.object(self.interpretation().object);
    switch (self.value) {
        .sink => |v| {
            try v.stored.validate();
            if (v.stored.kind != .sink or !std.meta.eql(v.stored, try v.declaration().stored(allocator)))
                return error.TableDefinitionChanged;
        },
        .table => |v| {
            if (v.stored.kind != .table or v.stored.retired or v.properties.document != null) return error.TableDefinitionChanged;
            const bytes = try v.schema.decode(allocator, f.TableSchema.max_bytes);
            defer allocator.free(bytes);
            var decoded = try f.TableSchema.decode(allocator, bytes);
            defer decoded.deinit();
            if (v.properties.native_binding) |native| try c.NativeBindingSchema.validate(native, decoded.schema, false);
            var buffer: [c.storage.TableDeclaration.max_properties_bytes]u8 = undefined;
            var prepared = try c.storage.TableDeclaration.prepare(allocator, .{
                .kind = .table,
                .object = v.stored.interpretation.object,
                .revision = v.stored.interpretation.revision,
                .schema = decoded.schema,
                .properties = try v.properties.encode(&buffer),
            });
            defer prepared.deinit();
            if (!std.meta.eql(v.stored, try prepared.stored())) return error.TableDefinitionChanged;
        },
        .kv => |v| {
            if (v.stored.kind != .kv or v.stored.retired or v.properties.document != null) return error.TableDefinitionChanged;
            if (v.properties.native_binding) |native| {
                var columns: [2]f.TableSchema.Column = undefined;
                try c.NativeBindingSchema.validate(native, v.spec.schema(v.stored.interpretation.object.object, &columns), true);
            }
            var buffer: [c.storage.TableDeclaration.max_properties_bytes]u8 = undefined;
            var prepared = try c.storage.KVDeclaration.prepare(allocator, .{
                .object = v.stored.interpretation.object,
                .revision = v.stored.interpretation.revision,
                .spec = v.spec,
                .properties = try v.properties.encode(&buffer),
            });
            defer prepared.deinit();
            if (!std.meta.eql(v.stored, try prepared.stored())) return error.TableDefinitionChanged;
        },
        .document => |v| {
            if (v.declaration.stored.retired or v.declaration.stored.declaration.configuration.representation != .sql_row) return error.ProgramResourceKindMismatch;
            try c.DirectDocumentTreeProtocol.validateMetadata(allocator, connection, v);
        },
        .log => |v| {
            if (v.declaration.stored.retired) return error.TableDefinitionChanged;
            try c.DirectLogProtocol.validateMetadata(allocator, connection, v);
        },
    }
}

/// Output owns all names and fields. No row position or lease enters the
/// definition: those are observations of an invocation's actual reads.
pub fn resource(self: Self, output: std.mem.Allocator, connection: w.Connection) !a.Types.Resource {
    try self.validate(output, connection);
    var result: a.Types.Resource = .{
        .schema = if (self.schema) |*s| try output.dupe(u8, s.slice()) else null,
        .name = try output.dupe(u8, self.name().slice()),
        .kind = self.kind(),
        .fields = undefined,
    };
    if (self.value == .sink) {
        result.fields = &.{};
        return result;
    }
    if (self.value == .kv) {
        const spec = self.value.kv.spec;
        if (spec.value_type != .row or spec.nullable) return error.ProgramTypeMismatch;
        result.fields = (try q.ApplicationData.bindField(output, .{ .name = "value", .type = spec.typeOf(), .nullable = false })).fields;
        return result;
    }
    const encoded = switch (self.value) {
        inline .table, .document, .log => |v| v.schema,
        .kv, .sink => unreachable,
    };
    const bytes = try encoded.decode(output, f.TableSchema.max_bytes);
    defer output.free(bytes);
    var decoded = try f.TableSchema.decode(output, bytes);
    defer decoded.deinit();
    const schema = decoded.schema;
    if (schema.columns.len > a.max_arguments) return error.ProgramTooComplex;
    const fields = try output.alloc(a.Types.Field, schema.columns.len);
    for (schema.columns, fields) |column, *field| field.* = .{
        .name = try output.dupe(u8, column.name),
        .value = try q.ApplicationData.bindField(output, column.field()),
    };
    result.fields = fields;
    const keys = try output.alloc([]const u8, schema.primary_key.len);
    for (schema.primary_key, keys) |id, *key| key.* = try output.dupe(u8, schema.columns[try schema.index(id)].name);
    result.key = keys;
    if (result.kind == .table and keys.len == 1) {
        const key = schema.columns[try schema.index(schema.primary_key[0])];
        if (key.type == .int64 and !key.nullable) result.many_order = keys[0];
    }
    return result;
}

/// Required actions are descriptive inputs to the existing dependency owner.
/// Registering them or retaining a binding never caches a permission grant.
/// The current common transaction owner acquires a read cut for write targets
/// too; readiness must expose those native requirements before execution.
pub fn privileges(self: Self, use: a.Types.Use) !u64 {
    if ((use.dispatch and self.kind() != .sink) or ((use.consume or use.observe_time) and self.kind() != .queue)) return error.ProgramResourceKindMismatch;
    if (self.kind() == .sink and (use.read or use.write or use.guard)) return error.ProgramResourceKindMismatch;
    return switch (self.kind()) {
        .document => (if (use.read or use.guard or use.write) @as(u64, c.DocumentAuthority.read) else 0) | (if (use.write) @as(u64, c.DocumentAuthority.mutate) else 0),
        .table => (if (use.read or use.guard or use.write) @as(u64, c.TableAuthority.select) else 0) |
            (if (use.write) @as(u64, c.TableAuthority.insert) else 0),
        .kv => (if (use.read or use.guard or use.write) c.KVAuthority.read |
            @as(u64, if (self.value.kv.properties.native_binding == .secret_references) c.KVAuthority.use_secret else 0) else 0) |
            (if (use.write) @as(u64, c.KVAuthority.write) else 0),
        .queue, .stream => (if (use.read or use.write) @as(u64, c.LogAuthority.read) else 0) |
            (if (use.write) @as(u64, c.LogAuthority.append) else 0) |
            (if (use.consume) @as(u64, c.LogAuthority.acquire | c.LogAuthority.settle) else 0) |
            (if (use.observe_time) @as(u64, c.LogAuthority.inspect) else 0),
        // Retained environments also require current descriptor disclosure.
        .sink => if (use.dispatch) c.SourceAuthority.inspect | c.SourceAuthority.use else 0,
    };
}

/// Resolve the same name and compare its immutable definition through signed
/// public owners. The actual read/write still performs its own current check.
pub fn requireCurrent(self: Self, client: c.DirectTableClient) !void {
    try self.validate(client.allocator, client.connection);
    const response = try client.call(switch (self.kind()) {
        .table => .{ .lookup = .{ .namespace = self.namespace(), .name = self.name().slice() } },
        .document => .{ .document_tree_lookup = .{ .namespace = self.namespace(), .name = self.name().slice() } },
        .kv => .{ .kv_lookup = .{ .namespace = self.namespace(), .name = self.name().slice() } },
        .queue, .stream => .{ .log_lookup = .{ .namespace = self.namespace(), .name = self.name().slice() } },
        .sink => .{ .source = .{ .lookup = .{ .selection = .{ .namespace = self.namespace(), .kind = .sink }, .name = self.name() } } },
    });
    defer response.deinit();
    const current = switch (response.value.result) {
        .lookup => |v| (v orelse return error.TableDefinitionChanged).interpretation.interpretation,
        .document_tree_lookup => |v| (v orelse return error.TableDefinitionChanged).declaration.stored.declaration.interpretation,
        .kv_lookup => |v| (v orelse return error.TableDefinitionChanged).interpretation.interpretation,
        .log_lookup => |v| (v orelse return error.TableDefinitionChanged).declaration.stored.declaration.interpretation,
        .source => |v| blk: {
            if (v != .metadata) return error.InvalidTableResponse;
            const metadata = v.metadata orelse return error.TableDefinitionChanged;
            if (metadata.state.dropped or metadata.dependency_state != .current) return error.TableDefinitionChanged;
            break :blk metadata.state.declaration.interpretation;
        },
        else => return error.InvalidTableResponse,
    };
    if (!std.meta.eql(current, self.interpretation())) return error.TableDefinitionChanged;
}

test "application bindings freeze native definitions independently of changing row positions" {
    const t = std.testing;
    var output: std.heap.ArenaAllocator = .init(t.allocator);
    defer output.deinit();
    const connection: w.Connection = .{ .scope = .{ .realm = 1, .resource = 7, .catalog = 9 }, .branch = 1, .audience = 5, .principal = 17, .role = 3 };
    const spec: c.storage.KVDeclaration.Spec = .{ .value_type = .row, .nullable = false, .fields = &.{.{ .name = "count", .type = .int64, .nullable = false }} };
    const props: c.DirectCatalog.Properties = .{ .namespace = 1, .name = try .init("state"), .authorization = 12 };
    var buffer: [c.storage.TableDeclaration.max_properties_bytes]u8 = undefined;
    var native = try c.storage.KVDeclaration.prepare(t.allocator, .{
        .object = .{ .scope = connection.scope, .branch = connection.branch, .object = 14 },
        .revision = 1,
        .spec = spec,
        .properties = try props.encode(&buffer),
    });
    defer native.deinit();
    var metadata: c.DirectKV.Definition = .{ .interpretation = try native.stored(), .spec = spec, .namespace = 1, .name = props.name, .authorization = 12, .retired = false, .position = .{ .partition = 14, .next_lsn = 2 }, .changed_lsn = 2 };
    const original = kv(metadata);
    metadata.position.next_lsn = 99;
    metadata.changed_lsn = 98;
    try t.expectEqualDeep(original, kv(metadata));
    const bound = try original.resource(output.allocator(), connection);
    try t.expectEqualStrings("state", bound.name);
    try t.expectEqual(.integer, bound.fields[0].value.kind);
    try t.expectEqual(c.KVAuthority.read | c.KVAuthority.write, try original.privileges(.{ .resource = 0, .read = true, .write = true }));
    var forged = original;
    forged.value.kv.properties.name = try .init("other");
    try t.expectError(error.TableDefinitionChanged, forged.validate(t.allocator, connection));
    forged = original;
    forged.value.kv.properties.document = .{ .profile = .versioned };
    try t.expectError(error.TableDefinitionChanged, forged.validate(t.allocator, connection));
}

test "application sink bindings retain exact transport identity and distinct dispatch rights" {
    const t = std.testing;
    var output: std.heap.ArenaAllocator = .init(t.allocator);
    defer output.deinit();
    const connection: w.Connection = .{ .scope = .{ .realm = 1, .resource = 7, .catalog = 9 }, .branch = 1, .audience = 5, .principal = 17, .role = 3 };
    const declaration: c.SourceDeclaration.Definition = .{
        .definition = p.Growth.current_definition,
        .object = .{ .scope = connection.scope, .branch = 1, .object = 14 },
        .revision = 1,
        .properties = .{ .namespace = 1, .authorization = 12, .name = try .init("exchange") },
        .owner = 3,
        .payload = .{ .sink = .{
            .connection = .{ .object = .{ .scope = connection.scope, .branch = 1, .object = 15 }, .revision = 1, .digest = @splat(1) },
            .http = .{ .method = .POST, .path = "/token", .request_encoding = .form, .accept = "application/json", .user_agent = null, .response = .protected_json, .capture = .redacted_metadata, .request_timeout_ms = 5000, .response_max_bytes = 65536, .follow_redirects = false, .max_attempts = 1, .unknown_outcome = .retain },
        } },
    };
    const original: Self = .{ .value = .{ .sink = .{ .stored = try declaration.stored(t.allocator), .profile = declaration.payload.sink } } };
    const resource_ = try original.resource(output.allocator(), connection);
    try t.expectEqual(.sink, resource_.kind);
    try t.expectEqual(0, resource_.fields.len);
    try t.expectEqualStrings("exchange", resource_.name);
    try t.expectEqual(c.SourceAuthority.inspect | c.SourceAuthority.use, try original.privileges(.{ .resource = 0, .dispatch = true }));
    for ([_]a.Types.Use{ .{ .resource = 0, .read = true }, .{ .resource = 0, .write = true }, .{ .resource = 0, .guard = true }, .{ .resource = 0, .consume = true } }) |usage|
        try t.expectError(error.ProgramResourceKindMismatch, original.privileges(usage));
    var changed = original;
    changed.value.sink.profile.http.path = "/replacement";
    try t.expectError(error.TableDefinitionChanged, changed.validate(t.allocator, connection));
    changed = original;
    changed.value.sink.profile.connection.revision += 1;
    try t.expectError(error.TableDefinitionChanged, changed.validate(t.allocator, connection));
    changed = original;
    changed.value.sink.stored.properties.name = try .init("renamed");
    try t.expectError(error.TableDefinitionChanged, changed.validate(t.allocator, connection));
}

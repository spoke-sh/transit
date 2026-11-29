//! Gateway statement lifetime over shared metadata-only compilers. Preparation
//! owns immutable metadata; execution opens a new authorized cut or typed intent.
const std = @import("std");
const g = @import("root.zig");
const c = g.catalog;
const f = g.fuze;
const Self = @This();
allocator: std.mem.Allocator,
text: []const u8,
connection: c.DirectTableProtocol.Connection,
namespace: u64,
dialect: f.Sql.Dialect,
inspection: bool = false,
plan: union(enum) { select: g.direct.DirectTablePrepared, document_select: g.direct.DirectDocumentSelect, dml: c.DirectTablePreparedDml, document_dml: c.DirectDocumentPreparedDml, ddl: c.DirectTablePreparedDdl, document_ddl: c.DirectDocumentPreparedDdl, kv_ddl: c.DirectKVPreparedDdl, kv_write: c.DirectKVPreparedWrite, kv_get: c.DirectKVPreparedGet, log_ddl: c.DirectLogPreparedDdl, log_append: c.DirectLogPreparedAppend, log_consume: c.DirectLogPreparedConsume, log_claim: c.DirectLogPreparedClaim, log_settlement: c.DirectLogPreparedSettlement, log_offset: c.DirectLogPreparedOffset, relational: *g.direct.DirectRelationalCompilation, namespace_change: c.DirectAuthorizationSql.NamespacePlan },
output: ?f.Types.Decoded,
pub const Kind = enum { select, insert, update, delete, truncate, put, get, create, alter, drop, produce, enqueue, consume, claim, ack, nack, extend_lease, commit_offset };
pub fn isWorkload(self: *const Self) bool {
    return self.plan == .log_append or self.plan == .log_consume or self.plan == .log_claim or self.plan == .log_settlement or self.plan == .log_offset;
}
pub fn kind(self: *const Self) Kind {
    return switch (self.plan) {
        .select, .document_select, .relational => .select,
        .kv_get => .get,
        .log_append => |value| if (value.definition.kind() == .stream) .produce else .enqueue,
        .log_consume => .consume,
        .log_offset => .commit_offset,
        .log_claim => .claim,
        .log_settlement => |value| switch (value.compiled.target.kind) {
            .ack => .ack,
            .nack => .nack,
            .extend => .extend_lease,
        },
        .log_ddl => |value| switch (value.compiled.statement.action) {
            .create => .create,
            .alter, .rename => .alter,
            .drop => .drop,
        },
        .kv_ddl => |value| switch (value.compiled.statement.action) {
            .create => .create,
            .rename => .alter,
            .drop => .drop,
        },
        .document_ddl => |value| switch (value.compiled.statement) {
            .create => .create,
            .alter => .alter,
            .drop => .drop,
        },
        .kv_write => |value| switch (value.prepared.target.kind) {
            .put => .put,
            .delete => .delete,
            .get => unreachable,
        },
        .ddl => |value| switch (value.compiled.statement) {
            .create => .create,
            .alter => .alter,
            .drop => .drop,
        },
        .namespace_change => |value| switch (value.action) {
            .create => .create,
            .rename => .alter,
            .drop => .drop,
        },
        inline .dml, .document_dml => |value| switch (value.template.syntax.subject.kind) {
            .insert => .insert,
            .update => .update,
            .delete => .delete,
            .truncate => .truncate,
        },
    };
}
pub fn deinit(self: *Self) void {
    if (self.output) |*output| output.deinit();
    switch (self.plan) {
        .relational => |value| value.deinit(),
        inline else => |*value| value.deinit(),
    }
    self.allocator.free(self.text);
    self.* = undefined;
}
pub fn parameters(self: *const Self) []const f.Types.Type {
    return switch (self.plan) {
        .select => |*value| value.parameterTypes(),
        .document_select => |*value| value.template.parameterTypes(),
        .relational => |value| value.parameterTypes(),
        .dml => |*value| value.parameterTypes(),
        .document_dml => |*value| value.template.parameterTypes(),
        .kv_write => |*value| value.parameterTypes(),
        .kv_get => |*value| value.parameterTypes(),
        .log_append => |*value| value.compiled.parameterTypes(),
        .log_consume => |*value| value.compiled.parameterTypes(),
        .log_claim => |*value| value.compiled.parameterTypes(),
        inline .log_settlement, .log_offset => |*value| value.compiled.parameterTypes(),
        else => &.{},
    };
}
pub fn fields(self: *const Self) []const f.Types.Field {
    return if (self.output) |output| output.type.structure else &.{};
}
/// Bind-time validation has no native input, upload or snapshot. Actual
/// execution independently rechecks rights and immutable source identity.
pub fn checkValues(self: *const Self, allocator: std.mem.Allocator, values: []const ?f.Types.Values.Atom) !void {
    if (values.len != self.parameters().len) return error.WireParameterCountMismatch;
    switch (self.plan) {
        .log_append => |*value| {
            var bound = try value.compiled.bind(allocator, values, null);
            defer bound.deinit();
        },
        .log_offset => |*value| {
            _ = try value.checkValues(allocator, values, null);
        },
        .log_settlement => |*value| {
            _ = try value.checkValues(values, null);
        },
        inline .log_consume, .log_claim => |*value| {
            // Validate routing and the complete body before execution creates
            // an identity. This pure witness is never staged or admitted.
            var bound = try value.freeze(allocator, 1, values, null);
            defer bound.deinit();
        },
        inline .select, .document_select => |*value| {
            const template = &value.template;
            var bound = try template.bind(allocator, template.name, template.descriptor.type, template.basis, values, null);
            defer bound.deinit();
        },
        .relational => |value| {
            var bound = try value.bindValues(allocator, values);
            defer bound.deinit();
        },
        inline .dml, .document_dml => |*value| {
            const template = &value.template;
            var bound = try template.bind(allocator, template.name, template.schema.schema, values, null);
            defer bound.deinit();
        },
        .kv_write => |*value| {
            try value.checkValues(allocator, values);
        },
        .kv_get => |*value| {
            try value.checkValues(allocator, values);
        },
        else => {},
    }
}
/// This profile routes every relational target through the selected database's
/// explicit catalog connection. SQL names never select another configured account.
pub const Profile = enum { native, wire, inspection };
pub fn prepare(allocator: std.mem.Allocator, client: *c.DirectTableClient, namespace: u64, text: []const u8, dialect: f.Sql.Dialect, profile: Profile, options: g.direct.DirectRelationalQuery.Options) !Self {
    return prepareDiagnostic(allocator, client, namespace, text, dialect, profile, options, null, null);
}
pub fn prepareDiagnostic(allocator: std.mem.Allocator, client: *c.DirectTableClient, namespace: u64, text: []const u8, dialect: f.Sql.Dialect, profile: Profile, options: g.direct.DirectRelationalQuery.Options, detail: ?*f.Sql.Binding, wire_failure: ?*g.Type.Failure) !Self {
    if (detail) |value| value.* = .{};
    var location: f.Sql.Location = .{};
    return prepareInner(allocator, client, namespace, text, dialect, profile, options, detail, &location, wire_failure) catch |err| {
        if (detail) |value| if (value.location == null and (location.offset != 0 or location.expected != null)) {
            value.location = location;
        };
        return err;
    };
}
fn prepareInner(allocator: std.mem.Allocator, client: *c.DirectTableClient, namespace: u64, original_text: []const u8, dialect: f.Sql.Dialect, profile: Profile, options: g.direct.DirectRelationalQuery.Options, detail: ?*f.Sql.Binding, location: *f.Sql.Location, wire_failure: ?*g.Type.Failure) !Self {
    const selected_catalog = try g.HistoricalSql.select(original_text, dialect);
    const text = selected_catalog.statement;
    if (selected_catalog.snapshot != null and client.transaction != null) return error.UnsupportedHistoricalTransaction;
    var lexer: f.Sql.Lexer = .{ .text = text, .dialect = dialect, .parameters_enabled = true };
    const first = try lexer.next();
    if (profile == .inspection and !tokenIs(first, "SELECT") and !tokenIs(first, "GET")) return error.UnsupportedGatewayStatement;
    if (first.tag != .word) return error.UnsupportedGatewayStatement;
    if (selected_catalog.snapshot != null and !tokenIs(first, "SELECT")) return error.HistoricalReadOnly;
    const selected_namespace = try selected_catalog.resolveNamespace(client.*, namespace);
    const owned = try allocator.dupe(u8, original_text);
    errdefer allocator.free(owned);
    var plan: @FieldType(Self, "plan") = undefined;
    var declaration = lexer;
    const declaring = tokenIs(first, "CREATE") or tokenIs(first, "ALTER") or tokenIs(first, "DROP");
    const subject = if (declaring) try declaration.next() else first;
    const namespace_change = declaring and tokenIs(subject, "SCHEMA");
    if (namespace_change) {
        if (profile != .native) return error.UnsupportedGatewayStatement;
        plan = .{ .namespace_change = try c.DirectAuthorizationSql.prepareNamespace(client.*, namespace, text, .{}, location) };
    } else if (declaring and (tokenIs(subject, "STREAM") or tokenIs(subject, "QUEUE"))) {
        plan = .{ .log_ddl = try c.DirectLogPreparedDdl.prepare(allocator, client.*, namespace, text, dialect, location) };
    } else if (declaring and tokenIs(subject, "KV")) {
        if (profile != .native and !std.ascii.eqlIgnoreCase(first.text, "CREATE")) return error.UnsupportedGatewayStatement;
        plan = .{ .kv_ddl = try c.DirectKVPreparedDdl.prepare(allocator, client.*, namespace, text, dialect, location) };
    } else if (declaring and tokenIs(subject, "DOCUMENT")) {
        if (profile != .native and !std.ascii.eqlIgnoreCase(first.text, "CREATE")) return error.UnsupportedGatewayStatement;
        plan = .{ .document_ddl = try c.DirectDocumentPreparedDdl.prepare(allocator, client.*, namespace, text, dialect, location) };
    } else if (tokenIs(first, "PUT")) {
        plan = .{ .kv_write = try c.DirectKVPreparedWrite.prepare(allocator, client.*, namespace, text, dialect, location) };
    } else if (tokenIs(first, "GET")) {
        plan = .{ .kv_get = try c.DirectKVPreparedGet.prepare(allocator, client.*, selected_namespace, text, dialect, location) };
    } else if (tokenIs(first, "PRODUCE") or tokenIs(first, "ENQUEUE")) {
        plan = .{ .log_append = try c.DirectLogPreparedAppend.prepare(allocator, client.*, namespace, text, dialect, location) };
    } else if (tokenIs(first, "CONSUME")) {
        plan = .{ .log_consume = try c.DirectLogPreparedConsume.prepare(allocator, client.*, namespace, text, dialect, location) };
    } else if (tokenIs(first, "CLAIM")) {
        plan = .{ .log_claim = try c.DirectLogPreparedClaim.prepare(allocator, client.*, namespace, text, dialect, location) };
    } else if (tokenIs(first, "COMMIT") and tokenIs(try lexer.next(), "OFFSET")) {
        plan = .{ .log_offset = try c.DirectLogPreparedOffset.prepare(allocator, client.*, namespace, text, dialect, location) };
    } else if (tokenIs(first, "ACK") or tokenIs(first, "NACK") or tokenIs(first, "EXTEND")) {
        plan = .{ .log_settlement = try c.DirectLogPreparedSettlement.prepare(allocator, client.*, namespace, text, dialect, location) };
    } else if (std.ascii.eqlIgnoreCase(first.text, "SELECT")) {
        if (try f.RelationalSql.requiredDialect(text, dialect)) {
            var syntax = try f.RelationalSql.parseDialect(allocator, text, location, dialect);
            defer syntax.deinit();
            const clients: [f.Relational.max_sources]c.DirectTableClient = @splat(client.*);
            var selected = options;
            selected.dialect = dialect;
            plan = .{ .relational = try g.direct.DirectRelationalCompilation.prepareProjectedAt(allocator, clients[0..syntax.targets.len], selected_namespace, text, .interactive, selected, location, if (profile == .inspection) .inspect else .read, selected_catalog.snapshot, selected_catalog.projection) };
        } else if (g.direct.DirectTablePrepared.prepareProjectedAt(allocator, client.*, selected_namespace, text, dialect, detail, if (profile == .inspection) .inspect else .read, selected_catalog.snapshot, selected_catalog.projection)) |table| {
            plan = .{ .select = table };
        } else |err| {
            if (selected_catalog.snapshot != null or selected_catalog.projection != null or
                (err != error.TableNotFound and !(client.transaction != null and err == error.UnsupportedCatalogView))) return err;
            const document = g.direct.DirectDocumentSelect.prepare(allocator, client.*, selected_namespace, text, dialect, detail) catch |cause| return if (cause == error.TableNotFound) err else cause;
            plan = .{ .document_select = document };
        }
    } else if (c.DirectTablePreparedDml.recognizes(first.text)) {
        if (std.ascii.eqlIgnoreCase(first.text, "DELETE") and try f.KVWorkloadSql.isDelete(allocator, text, dialect)) {
            plan = .{ .kv_write = try c.DirectKVPreparedWrite.prepare(allocator, client.*, namespace, text, dialect, location) };
        } else {
            if (c.DirectTablePreparedDml.prepare(allocator, client.*, namespace, text, dialect, location)) |table| {
                plan = .{ .dml = table };
            } else |err| switch (err) {
                error.TableNotFound => plan = .{ .document_dml = try c.DirectDocumentPreparedDml.prepare(allocator, client.*, namespace, text, dialect, location) },
                else => return err,
            }
        }
    } else if (std.ascii.eqlIgnoreCase(first.text, "CREATE") or (profile == .native and (std.ascii.eqlIgnoreCase(first.text, "ALTER") or std.ascii.eqlIgnoreCase(first.text, "DROP")))) {
        plan = .{ .ddl = try c.DirectTablePreparedDdl.prepare(allocator, client.*, namespace, text, dialect, location) };
    } else return error.UnsupportedGatewayStatement;
    errdefer switch (plan) {
        .relational => |value| value.deinit(),
        inline else => |*value| value.deinit(),
    };
    var output_fields: [g.Limits.max_parameters]f.Types.Field = undefined;
    var workload_output: ?f.Types.Decoded = switch (plan) {
        inline .log_consume, .log_claim => |*value| try value.compiled.template.outputSchema(allocator),
        else => null,
    };
    defer if (workload_output) |*schema| schema.deinit();
    const output: ?f.Types.Type = switch (plan) {
        inline .select, .document_select => |value| value.output.type,
        .kv_get => |*value| value.outputType(),
        .log_append => |value| if (value.compiled.output) |output| output.type else null,
        .log_consume, .log_claim => workload_output.?.type,
        .log_settlement => |value| if (value.compiled.target.kind == .extend) .{ .structure = &.{.{ .name = "_receipt_handle", .type = .binary }} } else null,
        .relational => |value| try value.plan.outputSchema(&output_fields),
        else => null,
    };
    if (profile == .wire) {
        if (plan == .ddl and plan.ddl.compiled.statement == .create) {
            for (plan.ddl.compiled.statement.create.columns) |column| {
                _ = try g.Type.admit(.{ .name = column.name, .type = column.type, .nullable = column.nullable }, dialect, .declaration, wire_failure);
            }
        }
        if (plan == .document_ddl and plan.document_ddl.compiled.statement == .create) {
            for (plan.document_ddl.compiled.statement.create.table.columns) |column| {
                _ = try g.Type.admit(.{ .name = column.name, .type = column.type, .nullable = column.nullable }, dialect, .declaration, wire_failure);
            }
        }
        if (plan == .kv_ddl and plan.kv_ddl.compiled.statement.action == .create) {
            const spec = plan.kv_ddl.compiled.statement.action.create.spec;
            _ = try g.Type.admit(.{ .name = "value", .type = spec.typeOf(), .nullable = spec.nullable }, dialect, .declaration, wire_failure);
        }
        if (output) |schema| for (schema.structure) |field| {
            _ = try g.Type.admit(field, dialect, .result, wire_failure);
        };
    }
    const target_namespace: u64 = switch (plan) {
        .select => |value| value.binding.namespace,
        .dml => |value| value.binding.namespace,
        .ddl => |value| value.namespace,
        inline .document_select, .document_dml, .document_ddl => |value| value.namespace,
        .kv_ddl => |value| value.namespace,
        .kv_write => |value| value.namespace,
        .kv_get => |value| value.namespace,
        .log_ddl => |value| value.namespace,
        .log_append => |value| value.definition.properties.namespace,
        .log_consume => |value| value.definition.properties.namespace,
        .log_claim => |value| value.definition.properties.namespace,
        .log_settlement => |value| value.definition.properties.namespace,
        .log_offset => |value| value.definition.properties.namespace,
        .relational, .namespace_change => namespace,
    };
    var result: Self = .{ .allocator = allocator, .text = owned, .connection = client.connection, .namespace = target_namespace, .dialect = dialect, .inspection = profile == .inspection, .plan = plan, .output = if (output) |schema| try schema.clone(allocator) else null };
    errdefer if (result.output) |*schema| schema.deinit();
    if (profile == .wire) for (result.parameters(), 1..) |parameter, index| {
        var buffer: [20]u8 = undefined;
        _ = try g.Type.admit(.{ .name = try std.fmt.bufPrint(&buffer, "{d}", .{index}), .type = parameter, .nullable = true }, dialect, .parameter, wire_failure);
    };
    return result;
}
fn tokenIs(token: f.Sql.Token, word: []const u8) bool {
    return token.tag == .word and std.ascii.eqlIgnoreCase(token.text, word);
}
/// Revalidate before disclosing cached descriptors. Data revisions can change;
/// a replacement object, schema, name or connection cannot inherit this handle.
pub fn validate(self: *const Self, client: *c.DirectTableClient) !void {
    if (!std.meta.eql(self.connection, client.connection)) return error.CatalogIdentityConflict;
    if (self.plan == .log_append) return self.plan.log_append.validate(client.*);
    if (self.plan == .log_consume) return self.plan.log_consume.validate(client.*);
    if (self.plan == .log_claim) return self.plan.log_claim.validate(client.*);
    if (self.plan == .log_settlement) return self.plan.log_settlement.validate(client.*);
    if (self.plan == .log_offset) return self.plan.log_offset.validate(client.*);
    if (self.plan == .kv_ddl) return self.plan.kv_ddl.validate(client.*);
    if (self.plan == .document_ddl) return self.plan.document_ddl.validate(client.*);
    if (self.plan == .document_dml) return self.plan.document_dml.validate(client.*);
    if (self.plan == .kv_write) return self.plan.kv_write.validate(client.*);
    if (self.plan == .kv_get) return self.plan.kv_get.validate(client.*);
    const right: c.TableAuthority.Access = switch (self.kind()) {
        .select => if (self.inspection) .inspect else .read,
        .insert => .insert,
        .update => .update,
        .delete => .delete,
        .truncate => .delete,
        .create => .create_table,
        .alter => .alter,
        .drop => .drop,
        .put, .get, .produce, .enqueue, .consume, .claim, .ack, .nack, .extend_lease, .commit_offset => unreachable,
    };
    switch (self.plan) {
        .select => |value| _ = try value.binding.require(client.*, right),
        .document_select => |*value| try value.validate(client.*, self.inspection),
        .dml => |value| _ = try value.binding.require(client.*, right),
        .relational => |value| try value.validate(client.*),
        .namespace_change => |value| try value.validate(client.*, self.namespace, .{}),
        .ddl => |*value| try value.validate(client.*),
        .log_ddl => |*value| try value.validate(client.*),
        .document_dml, .document_ddl, .kv_ddl, .kv_write, .kv_get, .log_append, .log_consume, .log_claim, .log_settlement, .log_offset => unreachable,
    }
}
pub const Write = union(enum) {
    table: c.DirectTableIntent,
    document: c.DirectDocumentIntent,
    document_rows: c.DirectDocumentRowIntent,
    kv: c.DirectKVIntent,
    log: c.DirectLogIntent,
    workload: c.DirectWorkloadIntent,
    name_assertion: c.NameAssertion.Binding,
    document_name_assertion: c.NameAssertion.Binding,
    kv_name_assertion: c.NameAssertion.Binding,
    namespace_change: g.IntentReference.NamespaceChange,
    pub fn deinit(self: *Write) void {
        if (self.* == .table) self.table.deinit();
        if (self.* == .document) self.document.deinit();
        if (self.* == .document_rows) self.document_rows.deinit();
        if (self.* == .kv) self.kv.deinit();
        if (self.* == .log) self.log.deinit();
        if (self.* == .workload) self.workload.deinit();
        self.* = undefined;
    }
    pub fn workBytes(self: *const Write) !u64 {
        return switch (self.*) {
            .table => |value| value.bytes.len,
            inline .document_rows, .document => |value| value.bytes.len,
            .kv => |value| value.bytes.len,
            .log => |value| value.bytes.len,
            .workload => |value| value.bytes.len,
            .name_assertion => |value| (g.IntentReference.Reference{ .name_assertion = value }).workBytes(),
            .document_name_assertion => |value| (g.IntentReference.Reference{ .document_name_assertion = value }).workBytes(),
            .kv_name_assertion => |value| (g.IntentReference.Reference{ .kv_name_assertion = value }).workBytes(),
            .namespace_change => |value| (g.IntentReference.Reference{ .namespace_change = value }).workBytes(),
        };
    }
    /// Staging an inline assertion is pure. Database recovery dispatches only
    /// the complete reference accepted by the Catalog's client-token binding.
    pub fn stage(self: *const Write, client: c.DirectTableClient, namespace: u64, account: [32]u8) !g.IntentReference.Reference {
        return switch (self.*) {
            .table => |*value| .{ .table = try value.stage(client, namespace) },
            .document_rows => |*value| blk: {
                if (value.namespace != namespace) return error.CatalogIdentityConflict;
                break :blk .{ .document_rows = try value.stage(client, account) };
            },
            .document => |*value| blk: {
                if (value.parsed.value.namespace != namespace) return error.CatalogIdentityConflict;
                break :blk .{ .document = try value.stage(client, account) };
            },
            .kv => |*value| blk: {
                if (value.parsed.value.namespace != namespace) return error.CatalogIdentityConflict;
                break :blk .{ .kv = try value.stage(client, account) };
            },
            .log => |*value| blk: {
                if (value.parsed.value.work.namespace != namespace) return error.CatalogIdentityConflict;
                break :blk .{ .log = try value.stage(client, account) };
            },
            .workload => |*value| blk: {
                if (value.parsed.value.source.declaration.properties.namespace != namespace) return error.CatalogIdentityConflict;
                break :blk .{ .workload = try value.stage(client, account) };
            },
            .name_assertion => |value| blk: {
                try value.validate();
                if (!std.meta.eql(value.connection, client.connection) or value.namespace != namespace) return error.CatalogIdentityConflict;
                break :blk .{ .name_assertion = value };
            },
            .document_name_assertion => |value| blk: {
                try value.validate();
                if (!std.meta.eql(value.connection, client.connection) or value.namespace != namespace) return error.CatalogIdentityConflict;
                break :blk .{ .document_name_assertion = value };
            },
            .kv_name_assertion => |value| blk: {
                try value.validate();
                if (!std.meta.eql(value.connection, client.connection) or value.namespace != namespace) return error.CatalogIdentityConflict;
                break :blk .{ .kv_name_assertion = value };
            },
            .namespace_change => |value| blk: {
                try value.validate();
                if (!std.meta.eql(value.binding.connection, client.connection) or value.namespace != namespace) return error.CatalogIdentityConflict;
                break :blk .{ .namespace_change = value };
            },
        };
    }
};
pub fn bindWrite(self: *const Self, allocator: std.mem.Allocator, client: *c.DirectTableClient, values: []const ?f.Types.Values.Atom, operation: u64) !Write {
    var fresh = false;
    return self.bindWritePrepared(allocator, client, values, operation, &fresh);
}
pub fn bindWritePrepared(self: *const Self, allocator: std.mem.Allocator, client: *c.DirectTableClient, values: []const ?f.Types.Values.Atom, operation: u64, fresh_prepared: *bool) !Write {
    const fresh = fresh_prepared.*;
    fresh_prepared.* = false;
    if (operation == 0 or operation > c.protocol.max_counter) return error.InvalidCatalogIdentity;
    if (values.len != self.parameters().len) return error.WireParameterCountMismatch;
    if (self.plan == .log_append) return .{ .workload = try self.plan.log_append.bindPrepared(allocator, client.*, operation, values, null, fresh) };
    if (self.plan == .log_consume) return .{ .workload = try self.plan.log_consume.bindPrepared(allocator, client.*, operation, values, null, fresh) };
    if (self.plan == .log_claim) return .{ .workload = try self.plan.log_claim.bindPrepared(allocator, client.*, operation, values, null, fresh) };
    if (self.plan == .log_offset) return .{ .workload = try self.plan.log_offset.bindPrepared(allocator, client.*, operation, values, null, fresh) };
    if (self.plan == .log_settlement) return .{ .workload = try self.plan.log_settlement.bindPrepared(allocator, client.*, operation, values, null, fresh) };
    if (self.plan == .log_ddl) {
        if (values.len != 0) return error.WireParameterCountMismatch;
        return .{ .log = try self.plan.log_ddl.bindPrepared(allocator, client.*, operation, fresh) };
    }
    if (self.plan == .document_ddl) {
        if (values.len != 0) return error.WireParameterCountMismatch;
        const prepared = &self.plan.document_ddl;
        const result = try prepared.bindPrepared(allocator, client.*, operation, if (prepared.compiled.statement == .create) operation else null, fresh);
        return switch (result) {
            .document => |value| .{ .document = value },
            .name_assertion => |value| .{ .document_name_assertion = value },
        };
    }
    if (self.plan == .kv_ddl) {
        if (values.len != 0) return error.WireParameterCountMismatch;
        const result = try self.plan.kv_ddl.bindPrepared(allocator, client.*, operation, fresh);
        return switch (result) {
            .kv => |value| .{ .kv = value },
            .name_assertion => |value| .{ .kv_name_assertion = value },
        };
    }
    if (self.plan == .kv_write) return .{ .kv = try self.plan.kv_write.bindPrepared(allocator, client.*, values, operation, fresh) };
    if (self.plan == .ddl) {
        if (values.len != 0) return error.WireParameterCountMismatch;
        const prepared = &self.plan.ddl;
        const result = try prepared.bindPrepared(allocator, client.*, operation, if (prepared.compiled.statement == .create) operation else null, fresh);
        return switch (result) {
            .table => |value| .{ .table = value },
            .name_assertion => |value| .{ .name_assertion = value },
        };
    }
    if (self.plan == .document_dml) return .{ .document_rows = try self.plan.document_dml.bind(allocator, client.*, operation, values) };
    if (self.plan == .dml) return .{ .table = try self.plan.dml.bindPrepared(allocator, client.*, operation, values, if (client.transaction != null) .bulk else .point, null, fresh) };
    if (!fresh) try self.validate(client) else if (!std.meta.eql(self.connection, client.connection)) return error.CatalogIdentityConflict;
    if (values.len != 0) return error.WireParameterCountMismatch;
    if (self.plan == .namespace_change) return .{ .namespace_change = .{ .namespace = self.namespace, .binding = try self.plan.namespace_change.bind(operation, operation) } };
    return error.ExpectedGatewayWrite;
}
pub fn openSelect(self: *const Self, allocator: std.mem.Allocator, client: *c.DirectTableClient, values: []const ?f.Types.Values.Atom, snapshot: c.DirectTableProtocol.Snapshot, limits: g.direct.DirectTableQuery.Limits, cancellation: ?*const std.atomic.Value(bool)) !g.direct.DirectTableQuery {
    return self.openSelectValidated(allocator, client, values, snapshot, limits, cancellation, false);
}
pub fn openSelectValidated(self: *const Self, allocator: std.mem.Allocator, client: *c.DirectTableClient, values: []const ?f.Types.Values.Atom, snapshot: c.DirectTableProtocol.Snapshot, limits: g.direct.DirectTableQuery.Limits, cancellation: ?*const std.atomic.Value(bool), validated_binding: bool) !g.direct.DirectTableQuery {
    if (self.inspection or self.plan != .select) return error.ExpectedSingleTableSelect;
    if (validated_binding) {
        if (!std.meta.eql(self.connection, client.connection)) return error.CatalogIdentityConflict;
        return g.direct.DirectTableQuery.openPreparedValidated(allocator, client.*, snapshot, &self.plan.select, values, limits, cancellation, null, .{});
    }
    return g.direct.DirectTableQuery.openPreparedRetained(allocator, client.*, snapshot, &self.plan.select, values, limits, cancellation, null, .{});
}
pub fn openRelational(self: *const Self, allocator: std.mem.Allocator, io: std.Io, directory: std.Io.Dir, name: []const u8, client: *c.DirectTableClient, values: []const ?f.Types.Values.Atom, snapshots: []const c.DirectTableProtocol.Snapshot, options: g.direct.DirectRelationalQuery.Options, cancellation: ?*const std.atomic.Value(bool)) !*g.direct.DirectRelationalQuery {
    if (self.inspection or self.plan != .relational) return error.ExpectedRelationalSelect;
    return g.direct.DirectRelationalQuery.openBoundPreparedRetained(allocator, io, directory, name, client.*, self.plan.relational, values, snapshots, options, cancellation);
}
pub fn openRelationalPins(self: *const Self, allocator: std.mem.Allocator, io: std.Io, directory: std.Io.Dir, name: []const u8, client: *c.DirectTableClient, values: []const ?f.Types.Values.Atom, pins: []const g.direct.DirectRelationalTables.SourcePin, options: g.direct.DirectRelationalQuery.Options, cancellation: ?*const std.atomic.Value(bool)) !*g.direct.DirectRelationalQuery {
    if (self.inspection or self.plan != .relational) return error.ExpectedRelationalSelect;
    return g.direct.DirectRelationalQuery.openBoundPreparedPins(allocator, io, directory, name, client.*, self.plan.relational, values, pins, options, cancellation);
}

test "gateway statements reject transaction controls and multiple commands before authority access" {
    const t = std.testing;
    var client: c.DirectTableClient = undefined;
    const options: g.direct.DirectRelationalQuery.Options = .{ .consistency = .independent_table_snapshots, .budgets = .{ .resident_bytes = 16 * 1024 * 1024, .spill_bytes = 16 * 1024 * 1024, .result_bytes = 1024 * 1024, .output_rows = 1000, .work_steps = 100000, .source_pins = 2 }, .requests = 10000, .spill_work = 10000 };
    for ([_][]const u8{ "BEGIN", "COMMIT", "ROLLBACK", "SAVEPOINT s", "COPY t FROM STDIN", "CREATE SCHEMA app", "ALTER SCHEMA app RENAME TO archive", "DROP SCHEMA app" }) |sql| try t.expectError(error.UnsupportedGatewayStatement, prepare(t.allocator, &client, 1, sql, .transit, .wire, options));
    if (prepare(t.allocator, &client, 1, "CREATE TABLE t (id BIGINT); CREATE TABLE u (id BIGINT)", .transit, .wire, options)) |value| {
        var result = value;
        result.deinit();
        return error.ExpectedMultipleStatementRejection;
    } else |_| {}
}

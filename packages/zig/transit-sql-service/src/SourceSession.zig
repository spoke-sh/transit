//! A SQL source fixes its requester, route and projection. Each operation reads
//! that caller's current identity and the owning source's authorization.
const std = @import("std");
const g = @import("root.zig");
const c = g.catalog;
const f = g.fuze;
const Workspace = @import("WorkspaceSourceSession.zig");
const Revision = g.direct.DirectRevisionSelect;
const Self = @This();
host: *g.Session,
configuration: *const g.Configuration.Source,
fingerprint: [32]u8,
route: union(enum) { workspace: *Workspace, document_revision: c.DirectTableClient },

pub fn bindingFingerprint(allocator: std.mem.Allocator, configured: *const g.Configuration.Source, key: [32]u8) ![32]u8 {
    const encoded = try c.protocol.Json.valueAlloc(allocator, .{ configured.name, configured.database, configured.route, key });
    defer allocator.free(encoded);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(encoded, &digest, .{});
    return digest;
}

pub fn init(host: *g.Session, configured: *const g.Configuration.Source) !*Self {
    const key = try g.wire.readKey(host.allocator, host.io, configured.key_file);
    const fingerprint = try bindingFingerprint(host.allocator, configured, key.public_key.toBytes());
    const self = try host.allocator.create(Self);
    errdefer host.allocator.destroy(self);
    self.* = .{ .host = host, .configuration = configured, .fingerprint = fingerprint, .route = switch (configured.route) {
        .workspace => .{ .workspace = try Workspace.init(host, configured, key) },
        .document_revision => |r| .{ .document_revision = .{ .allocator = host.allocator, .authority = &host.wire, .service = &host.wire, .connection = r.connection, .key = key } },
    } };
    errdefer std.crypto.secureZero(u8, std.mem.asBytes(self));
    if (self.route == .document_revision) _ = try self.currentRequester();
    return self;
}
pub fn deinit(self: *Self) void {
    const allocator = self.host.allocator;
    if (self.route == .workspace) self.route.workspace.deinit();
    std.crypto.secureZero(u8, std.mem.asBytes(self));
    allocator.destroy(self);
}
pub fn workspace(self: *Self) !*Workspace {
    return if (self.route == .workspace) self.route.workspace else error.SqlOperationBindingChanged;
}
pub fn currentRequester(self: *Self) !c.DirectTableClient {
    if (self.route != .document_revision) return error.SqlOperationBindingChanged;
    _ = try self.documentPolicy();
    return self.route.document_revision;
}
fn requesterPolicy(host: *g.Session, client: c.DirectTableClient) !u64 {
    const auth: g.wire.AuthorizationClient = .{ .transport = client.authority, .realm = client.connection.scope.realm, .principal = client.connection.principal, .role = client.connection.role, .key = client.key };
    const response = (try auth.read(.identity)).body.authorization;
    const identity = response.body.identity;
    if (identity.principal != client.connection.principal or identity.login_role != host.credential.login_role) return error.SqlSourceIdentityMismatch;
    return response.revision;
}
/// Reopen a published source directly from the account binding. A status
/// request does not change the selected source of another live result.
pub fn originalRequester(host: *g.Session, name: []const u8, expected: [32]u8) !c.DirectTableClient {
    const configured = try host.account.source(name, host.database);
    if (configured.route != .document_revision) return error.SqlOperationBindingChanged;
    const key = try g.wire.readKey(host.allocator, host.io, configured.key_file);
    if (!std.meta.eql(expected, try bindingFingerprint(host.allocator, configured, key.public_key.toBytes()))) return error.SqlOperationBindingChanged;
    const client: c.DirectTableClient = .{ .allocator = host.allocator, .authority = &host.wire, .service = &host.wire, .connection = configured.route.document_revision.connection, .key = key };
    _ = try requesterPolicy(host, client);
    return client;
}
pub fn current(self: *Self) !void {
    switch (self.route) {
        .workspace => |r| try r.current(),
        .document_revision => _ = try self.currentRequester(),
    }
}
const ContextSource = std.meta.Elem(@FieldType(@FieldType(@FieldType(g.session_protocol.Response, "result"), "context"), "sources"));
pub fn describe(self: *Self) !ContextSource {
    const name = self.configuration.name;
    switch (self.route) {
        .workspace => |r| {
            const current_description = try r.client.describe(r.definition);
            return .{ .name = name, .sql_name = self.configuration.route.workspace.workspace.name, .kind = std.meta.stringToEnum(@FieldType(ContextSource, "kind"), @tagName(r.definition.source)).?, .resource = r.definition.resource, .revision = current_description.resource_revision, .contract = try r.definition.fingerprint() };
        },
        .document_revision => {
            const source = self.configuration.route.document_revision.source;
            const cut = try source.revision.observe(try self.currentRequester());
            return .{ .name = name, .sql_name = source.name, .kind = .document, .resource = cut.target.partition.interpretation.object.scope.resource, .revision = source.revision.revision orelse cut.accepted_revision, .contract = try source.fingerprint() };
        },
    }
}
pub fn metadata(self: *Self) !@typeInfo(@FieldType(g.results.Observation.Metadata, "source")).optional.child {
    const observed = try self.describe();
    const schema = switch (self.route) {
        .workspace => |r| schema: {
            var fields: [g.query.SourceDefinition.max_columns]f.Types.Field = undefined;
            break :schema try (try r.definition.schema(&fields)).fingerprint();
        },
        .document_revision => schema: {
            var decoded = try self.configuration.route.document_revision.source.projection.decode(self.host.allocator);
            defer decoded.deinit();
            break :schema try decoded.type.fingerprint();
        },
    };
    return .{ .resource = observed.resource, .contract = observed.contract, .schema = schema };
}
fn documentPolicy(self: *Self) !u64 {
    const key = try g.wire.readKey(self.host.allocator, self.host.io, self.configuration.key_file);
    const client = self.route.document_revision;
    if (!std.mem.eql(u8, &key.public_key.toBytes(), &client.key.public_key.toBytes())) return error.SqlSourceCredentialChanged;
    return requesterPolicy(self.host, client);
}
pub fn assist(self: *Self, allocator: std.mem.Allocator, request: g.query.Assistance.Request) !g.query.Assistance.Response {
    if (self.route == .workspace) return (try g.query.Workspace.apply(allocator, &self.route.workspace.client, self.configuration.route.workspace.workspace, .{ .assist = request })).assistance;
    const source = self.configuration.route.document_revision.source;
    _ = try self.describe();
    var schema = try source.projection.decode(allocator);
    defer schema.deinit();
    const result = try g.query.Assistance.complete(allocator, source.name, schema.type, request);
    errdefer result.deinit(allocator);
    const policy = try self.documentPolicy();
    const observed = try self.describe();
    return .{ .generation = request.generation, .profile = .direct_document_v1, .coverage = result.coverage, .status = result.status, .resource = observed.resource, .resource_revision = observed.revision, .contract = observed.contract, .policy_revision = try f.NeutralEncoding.decimal(allocator, policy), .range = result.range, .items = result.items };
}
/// Metadata queries describe the declared projection without opening a pin.
pub fn inspection(self: *Self, allocator: std.mem.Allocator, sql: []const u8) ![]const u8 {
    if (self.route == .workspace) {
        const configured = self.configuration.route.workspace.workspace;
        const observed = try g.query.SqlInspection.apply(allocator, &self.route.workspace.client, .{ .scope = .{ .name = configured.name, .source = configured.source, .limits = configured.limits }, .sql = sql });
        return c.protocol.Json.valueAlloc(allocator, observed);
    }
    const source = self.configuration.route.document_revision.source;
    _ = try self.describe();
    var schema = try source.projection.decode(allocator);
    defer schema.deinit();
    var parser = try f.SqlTyped.initDialect(allocator, sql, null, false, self.host.dialect);
    const Details = union(enum) {
        description: @FieldType(g.query.SqlInspection.Details, "description"),
        tables: []const []const u8,
        explanation: g.query.SqlInspection.ExplanationFor(g.direct.DirectTableQuery.Limits),
    };
    const details: Details = if (try parser.takeWord("DESCRIBE")) inspect: {
        const target = try parser.named(.source);
        try parser.finish();
        if (!std.mem.eql(u8, source.name, target)) return error.UnknownSource;
        break :inspect .{ .description = .{ .columns = try g.query.Values.foreignColumns(allocator, schema.type) } };
    } else if (try parser.takeWord("SHOW")) tables: {
        if (!try parser.takeWord("TABLES")) return error.UnsupportedCatalog;
        try parser.finish();
        break :tables .{ .tables = &.{} };
    } else if (try parser.takeWord("EXPLAIN")) plan: {
        const basis = try source.fingerprint();
        var template = try f.LogicalPrepared.initDialect(allocator, sql[parser.lexer.start..], source.name, schema.type, basis, &self.host.compile_binding, self.host.dialect);
        defer template.deinit();
        var compiled = try template.bind(allocator, source.name, schema.type, basis, &.{}, &self.host.compile_binding);
        defer compiled.deinit();
        break :plan .{ .explanation = try g.query.SqlInspection.explain(allocator, compiled.plan, schema.type, source.limits) };
    } else return error.UnsupportedStatement;
    const policy = try self.documentPolicy();
    const observed = try self.describe();
    return c.protocol.Json.valueAlloc(allocator, .{ .version = 1, .scope = "configured_source", .name = observed.sql_name, .resource = observed.resource, .source_kind = "document", .contract = observed.contract, .schema = try schema.type.fingerprint(), .resource_revision = observed.revision, .policy_revision = try f.NeutralEncoding.decimal(allocator, policy), .details = details });
}

pub const Prepared = union(enum) {
    workspace: Workspace.Prepared,
    document_revision: Revision,
    pub fn deinit(self: *Prepared) void {
        switch (self.*) {
            inline else => |*r| r.deinit(),
        }
    }
    pub fn parameters(self: *const Prepared) []const f.Types.Type {
        return switch (self.*) {
            inline else => |*r| r.template.parameterTypes(),
        };
    }
    pub fn fields(self: *const Prepared) []const f.Types.Field {
        return switch (self.*) {
            inline else => |*r| r.output.type.structure,
        };
    }
};
pub fn prepare(self: *Self, sql: []const u8) !Prepared {
    return switch (self.route) {
        .workspace => |r| .{ .workspace = try r.prepare(sql) },
        .document_revision => .{ .document_revision = try Revision.prepare(self.host.allocator, try self.currentRequester(), self.configuration.route.document_revision.source, sql, self.host.dialect, &self.host.compile_binding) },
    };
}
pub fn validate(self: *Self, prepared: *Prepared) !void {
    switch (prepared.*) {
        .workspace => |*r| try (try self.workspace()).validate(r),
        .document_revision => |*r| {
            const client = try self.currentRequester();
            const source = self.configuration.route.document_revision.source;
            try r.validateBinding(client, source);
            const response = try g.direct.DirectDocumentRetention.call(client, .{ .guard = source.revision.target.partition });
            response.deinit();
        },
    }
}
pub fn checkValues(self: *Self, prepared: *Prepared, values: []const ?f.Types.Values.Atom) !void {
    switch (prepared.*) {
        .workspace => |*r| {
            var bound = try (try self.workspace()).bind(r, values);
            bound.deinit();
        },
        .document_revision => |*r| try r.checkValues(self.host.allocator, values, &self.host.compile_binding),
    }
}

pub const RevisionRead = struct {
    session: *Self,
    pin: g.ReadCache.Record,
    query: g.direct.RetainedDocumentQuery,
    batch: ?g.direct.DirectTableQuery.Batch = null,

    fn closePin(session: *Self, pin: g.ReadCache.Record) void {
        const rejection = session.host.wire.last_rejection;
        defer session.host.wire.last_rejection = rejection;
        session.host.runtime.read_pins.?.close(session.route.document_revision, pin) catch |err| {
            session.host.runtime.read_cleanup_failure.store(@intFromError(err), .release);
        };
    }
    pub fn deinit(self: *RevisionRead) void {
        if (self.batch) |*batch| batch.deinit();
        self.query.deinit();
        closePin(self.session, self.pin);
    }
    pub fn next(self: *RevisionRead, maximum: u8) !g.ReadBatch {
        if (self.batch) |*batch| batch.deinit();
        self.batch = null;
        self.batch = try self.query.nextBatch(maximum);
        const batch = &self.batch.?;
        var output: g.ReadBatch = .{ .len = batch.len, .complete = batch.complete };
        for (batch.rows[0..batch.len], output.rows[0..batch.len]) |row, *cells| cells.* = row.?.cells;
        return output;
    }
};
pub const Read = union(enum) {
    workspace: Workspace.Read,
    document_revision: RevisionRead,

    pub fn init(session: *Self, prepared: *Prepared, values: []const ?f.Types.Values.Atom) !Read {
        switch (prepared.*) {
            .workspace => |*r| return .{ .workspace = try Workspace.Read.init(try session.workspace(), r, values) },
            .document_revision => |*r| {
                const client = try session.currentRequester();
                const source = session.configuration.route.document_revision.source;
                try r.validateBinding(client, source);
                const pin = try session.host.runtime.read_pins.?.acquireRevision(client, source.revision);
                errdefer RevisionRead.closePin(session, pin);
                const query = try r.open(client, source, pin.document.?.receipt.?.revision, values, .{});
                return .{ .document_revision = .{ .session = session, .query = query, .pin = pin } };
            },
        }
    }
    pub fn deinit(self: *Read) void {
        switch (self.*) {
            inline else => |*r| r.deinit(),
        }
    }
    pub fn next(self: *Read, maximum: u8) !g.ReadBatch {
        return switch (self.*) {
            inline else => |*r| r.next(maximum),
        };
    }
};

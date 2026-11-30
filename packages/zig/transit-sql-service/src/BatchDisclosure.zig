//! Bounded authority subjects retained with a metadata batch. A prior row check
//! cannot authorize later disclosure or repetition after buffering.
const std = @import("std");
const g = @import("root.zig");
const Self = @This();
pub const Subject = union(enum) {
    connector: g.catalog.protocol.DataLifecycle.Definition,
    table: g.catalog.protocol.DataLifecycle.Definition,
    kv: g.catalog.DirectKV.Definition,
    historical: @FieldType(g.catalog.DirectHistory.Request, "source"),
    log: g.catalog.DirectLog.Definition,
    document: g.catalog.DirectDocumentTree.Definition,
    namespace: g.catalog.TableAuthority.Schema,
    database: g.DatabaseAccount.Binding,
};
subjects: [g.ReadBatch.max_rows]?Subject = @splat(null),
len: u8 = 0,
origins: bool = false,
transaction: ?g.catalog.protocol.Transaction.Handle = null,
transaction_context: ?g.catalog.DirectTransactionRead.Context = null,
workload: ?g.catalog.DirectWorkloadResult.Reference = null,
document: ?g.catalog.protocol.DocumentOperation.Read.Collection.Receipt = null,
document_revision: ?g.catalog.protocol.DocumentOperation.Read.Receipt = null,
kv_prefix: ?g.catalog.DirectTableReader.Basis = null,
pub fn append(self: *Self, subject: ?Subject) !void {
    const value = subject orelse return;
    if (self.len == self.subjects.len) return error.InvalidReadBatch;
    self.subjects[self.len] = value;
    self.len += 1;
}
pub fn validate(self: *const Self, host: *g.Session, prepared: *g.Session.Prepared) !void {
    try host.validate(prepared);
    if (self.document) |receipt| {
        const response = try host.table.call(.{ .document_data = .{ .collection_cursor = receipt } });
        defer response.deinit();
        if (response.value.result.document_data == .recovering) return error.DocumentRecoveryRequired;
    }
    if (self.kv_prefix) |basis| {
        const source = host.source orelse return error.UnknownSqlSource;
        try g.catalog.DirectTableReader.checkPrefix(basis, try source.currentRequester());
    }
    if (self.document_revision) |receipt| {
        const source = host.source orelse return error.UnknownSqlSource;
        const client = try source.currentRequester();
        const response = try g.direct.DirectDocumentRetention.call(client, .{ .cursor = receipt });
        response.deinit();
    }
    if (self.workload) |reference| {
        if (prepared.* != .workload) return error.WorkloadResultConflict;
        const opened = if (prepared.workload.opened_reference) |cached| cached else (try prepared.workload.open(host.table)).reference;
        try reference.requireSame(opened);
    }
    if (self.transaction_context != null and (!std.meta.eql(self.transaction_context, host.table.transaction) or !std.meta.eql(self.transaction, host.transaction.handle))) return error.TransactionReadChanged;
    if (self.origins) {
        const settings = try @import("SessionSettings.zig").client(host);
        if (!try host.freshOn(.settings, g.query.SettingsClient.canSeeOrigins, .{settings})) return error.ConfigurationDenied;
    }
    var historical: [g.ReadBatch.max_rows]g.catalog.DirectTableProtocol.ReadCheck = undefined;
    var count: usize = 0;
    for (self.subjects[0..self.len]) |slot| switch (slot.?) {
        .historical => |input| {
            historical[count] = .{ .historical = input };
            count += 1;
        },
        .connector => |definition| {
            const response = try host.table.call(.{ .source = .{ .inspect = definition } });
            defer response.deinit();
        },
        .table => |definition| {
            _ = try host.table.require(.{ .namespace = host.namespace, .target = definition, .access = .inspect });
        },
        .kv => |definition| {
            if (definition.namespace != host.namespace) return error.CatalogIdentityConflict;
            const response = try host.table.call(.{ .kv = .{ .observe = definition.interpretation.interpretation.object } });
            defer response.deinit();
            if (response.value.result.kv.definition.retired or !std.meta.eql(response.value.result.kv.definition.interpretation, definition.interpretation)) return error.CatalogDefinitionChanged;
        },
        .log => |definition| {
            if (definition.properties.namespace != host.namespace) return error.CatalogIdentityConflict;
            try g.catalog.DirectLogClient.requireCurrent(host.table, definition);
        },
        .document => |definition| {
            if (definition.properties.namespace != host.namespace) return error.CatalogIdentityConflict;
            try g.catalog.DirectDocumentTreeClient.requireCurrent(host.table, definition);
        },
        .namespace => |namespace| {
            const response = try host.table.call(.{ .namespace = namespace.id });
            defer response.deinit();
            if (response.value.result.namespace == null or !std.meta.eql(namespace, response.value.result.namespace.?)) return error.CatalogIdentityConflict;
        },
        .database => |binding| {
            var table = host.table;
            table.connection.scope.resource = binding.resource;
            table.connection.scope.catalog = binding.catalog;
            table.connection.audience = binding.owner;
            table.connection.role = binding.role;
            _ = try table.require(.{ .namespace = null, .target = null, .access = .database });
        },
    };
    if (count != 0) {
        const response = try host.table.call(.{ .check_set = historical[0..count] });
        defer response.deinit();
    }
}

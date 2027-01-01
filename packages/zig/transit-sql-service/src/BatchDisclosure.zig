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
    namespace: g.catalog.TableAuthority.Schema,
    database: g.DatabaseAccount.Binding,
};
subjects: [g.ReadBatch.max_rows]?Subject = @splat(null),
len: u8 = 0,
origins: bool = false,
transaction: ?g.catalog.protocol.Transaction.Handle = null,
transaction_context: ?g.catalog.DirectTransactionRead.Context = null,
workload: ?g.catalog.DirectWorkloadResult.Reference = null,
pub fn append(self: *Self, subject: ?Subject) !void {
    const value = subject orelse return;
    if (self.len == self.subjects.len) return error.InvalidReadBatch;
    self.subjects[self.len] = value;
    self.len += 1;
}
/// Only the active prefix can contain subjects. Release all previous
/// evidence before populating the new batch, including empty batches.
pub fn reset(self: *Self) void {
    @memset(self.subjects[0..self.len], null);
    self.len = 0;
    self.origins = false;
    self.transaction = null;
    self.transaction_context = null;
    self.workload = null;
}

/// A parked cursor owns its own evidence across later pulls.
pub fn retain(self: *Self, source: *const Self) void {
    if (self == source) return;
    self.reset();
    @memcpy(self.subjects[0..source.len], source.subjects[0..source.len]);
    self.len = source.len;
    self.origins = source.origins;
    self.transaction = source.transaction;
    self.transaction_context = source.transaction_context;
    self.workload = source.workload;
}

pub fn validate(self: *const Self, host: *g.Session, prepared: *g.Session.Prepared) !void {
    try host.validate(prepared);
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

test "parked disclosure owns the active prefix across new and empty batches" {
    const t = std.testing;
    const source = try t.allocator.create(Self);
    defer t.allocator.destroy(source);
    const parked = try t.allocator.create(Self);
    defer t.allocator.destroy(parked);
    source.* = .{ .origins = true };
    parked.* = .{};
    const table: Subject = .{ .table = .{
        .object = .{ .scope = .{ .realm = 1, .resource = 2, .catalog = 3 }, .branch = 4, .object = 5 },
        .revision = 6,
        .digest = @splat(7),
    } };
    try source.append(null);
    for (0..source.subjects.len) |_| try source.append(table);
    try t.expectError(error.InvalidReadBatch, source.append(table));
    parked.retain(source);
    source.reset();
    try t.expect(parked.origins and !source.origins);
    try t.expectEqual(parked.subjects.len, parked.len);
    for (parked.subjects, source.subjects) |old, current| {
        try t.expectEqualDeep(table, old.?);
        try t.expect(current == null);
    }
    try source.append(table);
    parked.retain(source);
    try t.expectEqual(1, parked.len);
    try t.expect(!parked.origins);
    try t.expectEqualDeep(table, parked.subjects[0].?);
    for (parked.subjects[1..]) |slot| try t.expect(slot == null);
    source.reset();
    parked.retain(source);
    try t.expectEqual(0, parked.len);
    try t.expect(parked.subjects[0] == null);
}

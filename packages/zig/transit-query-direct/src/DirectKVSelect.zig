//! Prepare a finite SELECT against a named prefix of one declared KV.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const f = q.fuze;
const d = q.protocol.DataLifecycle;
const Self = @This();

pub const Source = struct {
    name: []const u8,
    kv: d.Definition,
    prefix: c.DirectTableProtocol.Binary,
    limits: q.DirectTableQuery.Limits,

    pub fn fingerprint(self: Source) ![32]u8 {
        _ = try c.TableAuthority.Name.init(self.name);
        try self.kv.validate();
        try self.limits.validate();
        _ = try c.DirectKV.Prefix.signedPrefix(self.prefix);
        return q.protocol.Json.hashBounded("transit.query.kv.prefix.source.v1", self, 4096);
    }

    fn observe(self: Source, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !c.DirectKV.Definition {
        try client.connection.object(self.kv.object);
        const reply = try c.DirectKVClient.apply(arena, client, .{ .observe = self.kv.object });
        const current = reply.definition;
        if (current.retired or !std.meta.eql(current.interpretation.interpretation, self.kv)) return error.SourceChanged;
        return current;
    }
};

connection: c.DirectTableProtocol.Connection,
template: f.LogicalPrepared,
output: f.Types.Decoded,

pub fn prepare(allocator: std.mem.Allocator, client: c.DirectTableClient, source: Source, sql: []const u8, dialect: f.Sql.Dialect, detail: ?*f.Sql.Binding) !Self {
    if (client.transaction != null) return error.UnsupportedCapturedSource;
    const basis = try source.fingerprint();
    var scratch = std.heap.ArenaAllocator.init(client.allocator);
    defer scratch.deinit();
    const current = try source.observe(&scratch, client);
    var columns: [2]f.TableSchema.Column = undefined;
    const schema = current.spec.schema(source.kv.object.object, &columns);
    var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
    var template = try f.LogicalPrepared.initDialect(allocator, sql, source.name, try schema.rowType(&fields), basis, detail, dialect);
    errdefer template.deinit();
    return .{ .connection = client.connection, .template = template, .output = try template.outputSchema(allocator) };
}

pub fn deinit(self: *Self) void {
    self.output.deinit();
    self.template.deinit();
    self.* = undefined;
}

pub fn bind(self: *const Self, output: *std.heap.ArenaAllocator, client: c.DirectTableClient, source: Source, job: d.Operation, pin: d.Operation, queue: q.RetainedTableQueue, values: []const ?f.Types.Values.Atom) !q.RetainedTableQueue.BoundSelect {
    try queue.validate();
    try client.connection.owner(job);
    try client.connection.owner(pin);
    if (std.meta.eql(job, pin)) return error.QueryIdentityMismatch;
    if (client.transaction != null or !std.meta.eql(client.connection, self.connection) or !std.meta.eql(try source.fingerprint(), self.template.basis)) return error.SourceChanged;
    var scratch = std.heap.ArenaAllocator.init(client.allocator);
    defer scratch.deinit();
    const current = try source.observe(&scratch, client);
    const observed = try c.DirectKVClient.apply(&scratch, client, .{ .hold = .{ .object = source.kv.object, .owner = pin, .interpretation = source.kv, .expected = current.position } });
    switch (observed.hold.state) {
        .eligible, .held => {},
        .unavailable, .released => return error.SourceChanged,
        .waiting => return error.IncompleteSource,
    }
    var columns: [2]f.TableSchema.Column = undefined;
    const schema = current.spec.schema(source.kv.object.object, &columns);
    var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
    const basis = try q.RetainedTableSelect.Statement.basis(source.kv, current.position, pin);
    var bound = try self.template.instantiate(client.allocator, source.name, try schema.rowType(&fields), self.template.basis, basis, values, null);
    defer bound.deinit();
    bound.plan.collations = .fromTable(schema);
    var bytes: [f.LogicalPlanCodec.max_bytes]u8 = undefined;
    const a = output.allocator();
    const statement: q.RetainedTableSelect.Request = .{
        .name = try a.dupe(u8, source.name),
        .plan = try c.DirectTableProtocol.Binary.encode(a, try f.LogicalPlanCodec.encode(bound.plan, &bytes)),
        .prefix = .{ .base64 = try a.dupe(u8, source.prefix.base64) },
        .limits = source.limits,
    };
    const slot: q.RetainedTableInput.Slot = .{ .definition = q.protocol.Growth.current_definition, .store = queue.store, .upload = queue.upload, .job = job, .source = 0, .request = try statement.commitment(client.allocator) };
    const grant = try slot.admitSelect(client, statement, .{ .source = source.kv, .position = current.position, .executor = queue.connection.principal, .pin = pin });
    return .{ .source_schema = try bound.plan.schema.fingerprint(), .statement = statement, .prepared = .{ .request = .{ .slot = slot, .admission = grant }, .authority = observed.hold.authority } };
}

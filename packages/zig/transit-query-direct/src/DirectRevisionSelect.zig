//! Prepared SELECT over a projected logical Document revision.
const std = @import("std");
const q = @import("root.zig");
const f = q.fuze;
const c = q.catalog;
const Remote = q.DirectDocumentRetention;
const Select = q.RetainedTableSelect;
const Self = @This();

pub const Source = struct {
    name: []const u8,
    revision: Remote.Revision,
    projection: Remote.Projection,
    limits: q.DirectTableQuery.Limits,

    pub fn fingerprint(self: Source) ![32]u8 {
        _ = try c.TableAuthority.Name.init(self.name);
        try self.revision.validate();
        try self.limits.validate();
        return q.protocol.Json.hashBounded("transit.query.document.projection.v1", self, 16384);
    }
};
connection: c.DirectTableProtocol.Connection,
template: f.LogicalPrepared,
output: f.Types.Decoded,

pub fn prepare(allocator: std.mem.Allocator, client: c.DirectTableClient, source: Source, sql: []const u8, dialect: f.Sql.Dialect, detail: ?*f.Sql.Binding) !Self {
    const basis = try source.fingerprint();
    var schema = try source.projection.decode(allocator);
    defer schema.deinit();
    _ = try source.revision.observe(client);
    var template = try f.LogicalPrepared.initDialect(allocator, sql, source.name, schema.type, basis, detail, dialect);
    errdefer template.deinit();
    return .{ .connection = client.connection, .template = template, .output = try template.outputSchema(allocator) };
}

pub fn deinit(self: *Self) void {
    self.output.deinit();
    self.template.deinit();
    self.* = undefined;
}

pub fn validateBinding(self: *const Self, client: c.DirectTableClient, source: Source) !void {
    if (!std.meta.eql(self.connection, client.connection) or !std.meta.eql(self.template.basis, try source.fingerprint())) return error.SourceChanged;
}

pub fn checkValues(self: *const Self, allocator: std.mem.Allocator, values: []const ?f.Types.Values.Atom, detail: ?*f.Sql.Binding) !void {
    var bound = try self.template.bind(allocator, self.template.name, self.template.descriptor.type, self.template.basis, values, detail);
    bound.deinit();
}

/// Materialize the bound plan for a live read or a durable Queue job. The
/// execution basis encloses the exact head and original pin operation.
pub fn statement(self: *const Self, output: *std.heap.ArenaAllocator, client: c.DirectTableClient, source: Source, read: q.protocol.DocumentOperation.Read.Request, values: []const ?f.Types.Values.Atom, detail: ?*f.Sql.Binding) !Select.Request {
    try self.validateBinding(client, source);
    try read.validate();
    try client.connection.owner(read.operation);
    if (!std.meta.eql(read.target, source.revision.target) or read.collection != null or read.from_revision != read.through_revision or
        (source.revision.revision != null and source.revision.revision != read.from_revision) or
        read.max_steps != source.revision.max_steps or read.max_bytes != source.revision.max_bytes) return error.SourceChanged;
    const basis = try Select.Statement.basis(read.target.partition.interpretation, read.expected orelse return error.SourceChanged, read.operation);
    var compiled = try self.template.instantiate(client.allocator, source.name, self.template.descriptor.type, self.template.basis, basis, values, detail);
    defer compiled.deinit();
    var bytes: [f.LogicalPlanCodec.max_bytes]u8 = undefined;
    const allocator = output.allocator();
    return .{ .name = try allocator.dupe(u8, source.name), .plan = try c.DirectTableProtocol.Binary.encode(allocator, try f.LogicalPlanCodec.encode(compiled.plan, &bytes)), .limits = source.limits, .document = .{
        .acquisition = .{ .revision = read },
        .projection = try c.client.LocalEndpoint.clone(allocator, source.projection),
    } };
}

/// The session's durable read slot owns acquisition and release. This engine
/// borrows the resulting receipt and returns owned Fuze batches.
pub fn open(self: *const Self, client: c.DirectTableClient, source: Source, receipt: q.protocol.DocumentOperation.Read.Receipt, values: []const ?f.Types.Values.Atom, compute: q.DirectTableQuery.Compute) !q.RetainedDocumentQuery {
    var arena = std.heap.ArenaAllocator.init(client.allocator);
    defer arena.deinit();
    try receipt.validate();
    const request = try self.statement(&arena, client, source, receipt.request, values, null);
    const basis = try Select.Statement.basis(receipt.request.target.partition.interpretation, receipt.cut.accepted, receipt.request.operation);
    return q.RetainedDocumentQuery.openOriginal(client, .{ .revision = receipt }, request.document.?.projection, request.name, .{ .plan = .{ .bytes = request.plan.?, .binding = basis } }, request.limits, compute);
}

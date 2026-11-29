//! Prepared SQL row operations bind the exact Document definition independently
//! of the current data cut selected when each execution is frozen.
const std = @import("std");
const c = @import("root.zig");
const f = c.fuze;
const p = c.protocol;
const Self = @This();
connection: c.DirectTableProtocol.Connection,
namespace: u64,
definition: c.DirectDocumentTree.Definition,
template: f.TableDmlPrepared,

pub fn prepare(allocator: std.mem.Allocator, client: c.DirectTableClient, namespace: u64, text: []const u8, dialect: f.Sql.Dialect, location: ?*f.Sql.Location) !Self {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const target = try f.TableDml.targetDialect(arena.allocator(), text, location, dialect);
    const resolved = try client.resolveSchema(target.schema_name, namespace);
    const response = try client.call(.{ .document_tree_lookup = .{ .namespace = resolved, .name = target.name } });
    defer response.deinit();
    const metadata = response.value.result.document_tree_lookup orelse return error.TableNotFound;
    const declared = metadata.declaration.stored.declaration;
    if (declared.configuration.representation != .sql_row or declared.configuration.partitioning.count != 1) return error.InvalidDocumentRow;
    var owned = try c.DirectDocumentTreeProtocol.decodeMetadata(allocator, client.connection, metadata);
    defer owned.deinit();
    return .{ .connection = client.connection, .namespace = resolved, .definition = metadata.declaration, .template = try f.TableDmlPrepared.init(allocator, text, target.name, owned.definition.schema, dialect, location) };
}

pub fn deinit(self: *Self) void {
    self.template.deinit();
    self.* = undefined;
}

pub fn validate(self: *const Self, client: c.DirectTableClient) !void {
    if (!std.meta.eql(self.connection, client.connection)) return error.CatalogIdentityConflict;
    const response = try client.call(.{ .document_tree_lookup = .{ .namespace = self.namespace, .name = self.template.name } });
    defer response.deinit();
    const metadata = response.value.result.document_tree_lookup orelse return error.TableNotFound;
    if (!std.meta.eql(metadata.declaration, self.definition)) return error.CatalogDefinitionChanged;
}

pub fn bind(self: *const Self, allocator: std.mem.Allocator, client: c.DirectTableClient, operation: u64, values: []const ?f.Types.Values.Atom) !c.DirectDocumentRowIntent {
    try self.validate(client);
    const target: p.DocumentOperation.Partition = .{ .definition = p.Growth.current_definition, .interpretation = self.definition.stored.declaration.interpretation, .partition = 0 };
    const response = try client.call(.{ .document_data = .{ .guard = target } });
    defer response.deinit();
    if (response.value.result.document_data == .recovering) return error.DocumentRecoveryRequired;
    const guard = response.value.result.document_data.guard;
    var bound = try self.template.bind(allocator, self.template.name, self.template.schema.schema, values, null);
    defer bound.deinit();
    const bytes = try f.TableDmlCodec.encodeAlloc(allocator, bound.plan);
    errdefer allocator.free(bytes);
    const request: c.storage.DocumentRowStatement.Request = .{ .operation = .{ .principal = client.connection.principal, .scope = client.connection.scope, .operation = operation }, .basis = guard, .kind = std.meta.activeTag(bound.plan.action), .plan = c.storage.LogBatch.content(bytes) };
    try request.validate();
    return .{ .allocator = allocator, .connection = client.connection, .namespace = self.namespace, .request = request, .bytes = bytes };
}

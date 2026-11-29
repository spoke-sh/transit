//! Read-only preparation and parameter binding over the direct Table owner.
//! Each bind returns independent frozen work; recovery uses that saved intent.
const std = @import("std");
const c = @import("root.zig");
const f = c.fuze;
const Self = @This();
binding: c.DirectTableBinding,
metadata: c.DirectTableProtocol.Definition = undefined,
template: f.TableDmlPrepared,

pub fn recognizes(keyword: []const u8) bool {
    inline for (comptime std.meta.fieldNames(f.TableDml.Action)) |name| {
        if (std.ascii.eqlIgnoreCase(keyword, name)) return true;
    }
    return false;
}

pub fn right(action: std.meta.Tag(f.TableDml.Action)) c.TableAuthority.Access {
    return switch (action) {
        .insert => .insert,
        .update => .update,
        .delete, .truncate => .delete,
    };
}
pub fn prepare(allocator: std.mem.Allocator, client: c.DirectTableClient, namespace: u64, text: []const u8, dialect: f.Sql.Dialect, location: ?*f.Sql.Location) !Self {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const target = try f.TableDml.targetDialect(arena.allocator(), text, location, dialect);
    const target_namespace = try client.resolveSchema(target.schema_name, namespace);
    const response = try client.call(.{ .lookup = .{ .namespace = target_namespace, .name = target.name } });
    defer response.deinit();
    const metadata = response.value.result.lookup orelse return error.TableNotFound;
    const binding = try c.DirectTableBinding.init(client.connection, metadata);
    _ = try binding.require(client, right(target.kind));
    var schema = try f.TableSchema.decode(allocator, try metadata.schema.decode(arena.allocator(), f.TableSchema.max_bytes));
    defer schema.deinit();
    const template = try f.TableDmlPrepared.init(allocator, text, target.name, schema.schema, dialect, location);
    var stored_metadata = metadata;
    stored_metadata.schema = .{ .base64 = "" };
    return .{ .binding = binding, .metadata = stored_metadata, .template = template };
}
pub fn parameterTypes(self: *const Self) []const f.Types.Type {
    return self.template.parameterTypes();
}
pub fn deinit(self: *Self) void {
    self.template.deinit();
    self.* = undefined;
}
/// New work only. No operation admission or pin acquisition occurs here. The
/// supplied ID and returned complete bytes must survive an uncertain dispatch.
pub fn bind(self: *const Self, allocator: std.mem.Allocator, client: c.DirectTableClient, operation: u64, values: []const ?f.Types.Values.Atom, ingestion: c.storage.TablePartition.Ingestion, location: ?*f.Sql.Location) !c.DirectTableIntent {
    return self.bindPrepared(allocator, client, operation, values, ingestion, location, false);
}
pub fn bindPrepared(self: *const Self, allocator: std.mem.Allocator, client: c.DirectTableClient, operation: u64, values: []const ?f.Types.Values.Atom, ingestion: c.storage.TablePartition.Ingestion, location: ?*f.Sql.Location, fresh_prepared: bool) !c.DirectTableIntent {
    return self.bindTyped(f.Types.Values.Atom, allocator, client, operation, values, ingestion, location, fresh_prepared);
}
/// Bind logical SQL operands while checking the original live Table and write right.
pub fn bindValues(self: *const Self, allocator: std.mem.Allocator, client: c.DirectTableClient, operation: u64, values: []const ?f.Types.Values.Value, ingestion: c.storage.TablePartition.Ingestion, location: ?*f.Sql.Location) !c.DirectTableIntent {
    return self.bindTyped(f.Types.Values.Value, allocator, client, operation, values, ingestion, location, false);
}
fn bindTyped(self: *const Self, comptime Operand: type, allocator: std.mem.Allocator, client: c.DirectTableClient, operation: u64, values: []const ?Operand, ingestion: c.storage.TablePartition.Ingestion, location: ?*f.Sql.Location, fresh_prepared: bool) !c.DirectTableIntent {
    if (operation == 0) return error.InvalidDataOperation;
    if (!std.meta.eql(self.binding.connection, client.connection)) return error.CatalogIdentityConflict;
    var metadata = self.metadata;
    if (!fresh_prepared) {
        const response = try client.call(.{ .lookup = .{ .namespace = self.binding.namespace, .name = self.binding.name.slice() } });
        defer response.deinit();
        metadata = response.value.result.lookup orelse return error.TableNotFound;
        try self.binding.check(client.connection, metadata);
        _ = try self.binding.require(client, right(self.template.syntax.subject.kind));
    }
    const bindPlan = if (Operand == f.Types.Values.Value) f.TableDmlPrepared.bindValues else f.TableDmlPrepared.bind;
    var plan = try bindPlan(&self.template, allocator, self.template.name, self.template.schema.schema, values, location);
    defer plan.deinit();
    return c.DirectTableIntent.fromDml(allocator, client.connection, metadata, operation, plan.plan, ingestion);
}

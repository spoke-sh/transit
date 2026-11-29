//! Read-only SQL preparation captures the exact base or view definition.
//! Each bind creates an independent request for the existing descriptor owner.
const std = @import("std");
const c = @import("root.zig");
const f = c.fuze;
const d = c.protocol.DataLifecycle;
const w = c.DirectTableProtocol;
const Self = @This();
const A = std.mem.Allocator;

arena: std.heap.ArenaAllocator,
connection: w.Connection,
namespace: u64,
name: c.TableAuthority.Name,
action: union(enum) {
    create: struct { owner: u64, source: c.CatalogDefinition.Source, bound: f.ViewDdl.Bound, sql: []const u8 },
    drop: d.Definition,
},

pub fn deinit(self: *Self) void {
    self.arena.deinit();
    self.* = undefined;
}

pub fn prepare(allocator: A, client: c.DirectTableClient, namespace: u64, sql: []const u8) !?Self {
    var memory: std.heap.ArenaAllocator = .init(allocator);
    errdefer memory.deinit();
    const a = memory.allocator();
    const statement = (try f.ViewDdl.parse(a, sql)) orelse {
        memory.deinit();
        return null;
    };
    if (client.transaction != null) return error.UnsupportedTransactionStatement;
    const target = switch (statement) {
        .drop => |name| name,
        .create => |create| create.target,
    };
    const ns = try client.resolveSchema(target.schema, namespace);
    const name = try c.TableAuthority.Name.init(target.name);
    const action: @FieldType(Self, "action") = switch (statement) {
        .create => |create| blk: {
            const owner = (try client.require(.{ .namespace = ns, .target = null, .access = .create_table })).role;
            const base_namespace = try client.resolveSchema(create.source.schema, namespace);
            const found = try client.call(.{ .lookup = .{ .namespace = base_namespace, .name = create.source.name } });
            defer found.deinit();
            const metadata = found.value.result.lookup orelse return error.TableNotFound;
            if (metadata.document != null or metadata.interpretation.kind != .table) return error.InvalidCatalogDependency;
            const binding = try c.DirectTableBinding.init(client.connection, metadata);
            _ = try binding.require(client, .read);
            const source: c.CatalogDefinition.Source = .{
                .properties = .{ .namespace = metadata.namespace, .authorization = metadata.authorization, .name = metadata.name, .document = metadata.document, .native_binding = metadata.native_binding },
                .declaration = metadata.interpretation,
                .schema = .{ .base64 = try a.dupe(u8, metadata.schema.base64) },
            };
            // The plan borrows this decoded type tree. Its allocations share
            // the prepared arena's lifetime.
            const retained = try c.CatalogDefinition.decodeSchema(a, source.schema);
            const bound = try create.bind(a, retained.schema, source.declaration.interpretation.digest);
            break :blk .{ .create = .{ .owner = owner, .source = source, .bound = bound, .sql = try a.dupe(u8, create.select) } };
        },
        .drop => blk: {
            const found = try c.DirectDefinition.call(client, .{ .lookup = .{ .namespace = ns, .name = name } });
            defer found.deinit();
            const current = found.value.result.descriptor.definition orelse return error.CatalogNameNotFound;
            if (current.body != .view or current.retired) return error.CatalogKindMismatch;
            break :blk .{ .drop = (try current.stored(a)).interpretation };
        },
    };
    return .{ .arena = memory, .connection = client.connection, .namespace = ns, .name = name, .action = action };
}

/// Bind a fresh operation or revalidate a prepared handle. Preview checks
/// current role, namespace, dependency rights, exact definitions and conflicts.
pub fn bind(self: *const Self, arena: A, client: c.DirectTableClient, original: [16]u8) !c.DirectDefinition.Request {
    if (client.transaction != null) return error.UnsupportedTransactionStatement;
    if (!std.meta.eql(self.connection, client.connection)) return error.CatalogIdentityConflict;
    const operation = std.mem.readInt(u64, original[8..16], .big) % c.protocol.max_counter + 1;
    const object = std.mem.readInt(u64, original[0..8], .big) % c.protocol.max_counter + 1;
    const expected: ?d.Definition = if (self.action == .drop) self.action.drop else null;
    const intent: c.DirectDefinition.Intent = .{
        .kind = .view,
        .namespace = self.namespace,
        .name = self.name,
        .action = switch (self.action) {
            .drop => .drop,
            .create => |create| blk: {
                const output = try create.bound.schema(object);
                const schema_bytes = try arena.alloc(u8, f.TableSchema.max_bytes);
                const plan_bytes = try arena.alloc(u8, f.LogicalPlanCodec.max_bytes);
                break :blk .{ .create = .{ .owner = create.owner, .payload = .{
                    .schema = try w.Binary.encode(arena, try output.encode(schema_bytes)),
                    .sources = try arena.dupe(c.CatalogDefinition.Source, &.{create.source}),
                    .body = .{ .view = .{ .plan = try w.Binary.encode(arena, try f.LogicalPlanCodec.encode(create.bound.plan, plan_bytes)), .source_text = create.sql } },
                } } };
            },
        },
    };
    const request: c.DirectDefinition.Request = .{ .intent = intent, .binding = .{
        .definition = c.protocol.Growth.current_definition,
        .identity = .{ .scope = self.connection.scope, .principal = self.connection.principal, .operation = operation },
        .target = if (expected) |definition| definition.object else .{ .scope = self.connection.scope, .branch = self.connection.branch, .object = object },
        .action = if (expected != null) .drop else .create,
        .expected_definition = expected,
        .expected_data = null,
        .intent = try intent.digest(arena),
    } };
    const preview = try c.DirectDefinition.call(client, .{ .declaration = .{ .request = request, .command = .preview } });
    defer preview.deinit();
    switch (preview.value.result.descriptor.preview.reason) {
        .none => {},
        .dependency => return error.InvalidCatalogDependency,
        .stale_definition => return error.CatalogDefinitionChanged,
        .object_conflict, .name_conflict => return error.CatalogIdentityConflict,
    }
    return request;
}

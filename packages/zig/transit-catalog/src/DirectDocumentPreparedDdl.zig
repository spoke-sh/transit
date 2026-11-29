//! Shared read-only Document collection DDL preparation. Binding freezes one direct
//! Document declaration operation or conditional name assertion; admission and recovery remain explicit.
const std = @import("std");
const c = @import("root.zig");
const f = c.fuze;
const w = c.DirectTableProtocol;
const Self = @This();

connection: w.Connection,
namespace: u64,
compiled: f.DocumentDdl.Owned,
definition: ?c.DirectDocumentTree.Definition,
policy: ?f.DocumentDdl.Policy,
schema: ?f.TableSchema.Owned,
conditional_intent: [32]u8,
create_owner: ?u64 = null,

pub const Write = union(enum) {
    document: c.DirectDocumentIntent,
    name_assertion: c.NameAssertion.Binding,
    pub fn deinit(self: *Write) void {
        if (self.* == .document) self.document.deinit();
        self.* = undefined;
    }
};

pub fn prepare(allocator: std.mem.Allocator, client: c.DirectTableClient, namespace: u64, text: []const u8, dialect: f.Sql.Dialect, location: ?*f.Sql.Location) !Self {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const target = try f.DocumentDdl.targetDialect(arena.allocator(), text, location, dialect);
    const target_namespace = try client.resolveSchema(target.schema_name, namespace);
    var definition: ?c.DirectDocumentTree.Definition = null;
    var doc_policy: ?f.DocumentDdl.Policy = null;
    var schema: ?f.TableSchema.Owned = null;
    errdefer if (schema) |*value| value.deinit();
    if (target.kind != .create) {
        const response = try client.call(.{ .document_tree_lookup = .{ .namespace = target_namespace, .name = target.name } });
        defer response.deinit();
        if (response.value.result.document_tree_lookup) |metadata| {
            definition = metadata.declaration;
            const config = metadata.declaration.stored.declaration.configuration;
            doc_policy = .{
                .profile = config.profile,
                .representation = config.representation,
                .retention_max_age_ms = config.retention.max_age_ms,
                .merge_window_revisions = config.retention.merge_window_revisions,
            };
            schema = try f.TableSchema.decode(allocator, try metadata.schema.decode(arena.allocator(), f.TableSchema.max_bytes));
        }
    }
    const basis: ?f.DocumentDdl.Basis = if (schema) |value| .{ .schema = value.schema, .policy = doc_policy.? } else null;
    var compiled = try f.DocumentDdl.compileDialect(allocator, text, basis, location, dialect);
    errdefer compiled.deinit();
    var create_owner: ?u64 = null;
    if (target.kind == .create) {
        create_owner = (try client.require(.{ .namespace = target_namespace, .target = null, .access = .create_table })).role;
    } else if (definition) |value| {
        try c.DirectDocumentTreeClient.requireCurrent(client, value);
    }
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update("transit.sql.conditional.document.name.v1\x00");
    hash.update(@tagName(dialect));
    hash.update("\x00");
    hash.update(text);
    return .{
        .connection = client.connection,
        .namespace = target_namespace,
        .compiled = compiled,
        .definition = definition,
        .policy = doc_policy,
        .schema = schema,
        .conditional_intent = hash.finalResult(),
        .create_owner = create_owner,
    };
}

pub fn deinit(self: *Self) void {
    self.compiled.deinit();
    if (self.schema) |*value| value.deinit();
    self.* = undefined;
}

pub fn validate(self: *const Self, client: c.DirectTableClient) !void {
    if (!std.meta.eql(self.connection, client.connection)) return error.CatalogIdentityConflict;
    if (self.compiled.statement == .create) {
        _ = try client.require(.{ .namespace = self.namespace, .target = null, .access = .create_table });
    } else if (self.definition) |definition| {
        try c.DirectDocumentTreeClient.requireCurrent(client, definition);
    } else {
        if (self.compiled.statement != .drop) return error.DocumentNotFound;
        const response = try client.call(.{ .document_tree_lookup = .{ .namespace = self.namespace, .name = self.compiled.statement.drop.name } });
        defer response.deinit();
        if (response.value.result.document_tree_lookup != null) return error.TableDefinitionChanged;
    }
}

fn assertion(self: *const Self, operation: u64, name: []const u8, expected: ?c.protocol.DataLifecycle.Definition) !Write {
    const value: c.NameAssertion.Binding = .{
        .definition = c.protocol.Growth.current_definition,
        .connection = self.connection,
        .operation = operation,
        .namespace = self.namespace,
        .name = try .init(name),
        .action = if (expected != null) .create_if_not_exists else .drop_if_exists,
        .expected = expected,
        .intent = self.conditional_intent,
    };
    try value.validate();
    return .{ .name_assertion = value };
}

pub fn bind(self: *const Self, allocator: std.mem.Allocator, client: c.DirectTableClient, operation: u64, create_object: ?u64) !Write {
    return self.bindPrepared(allocator, client, operation, create_object, false);
}

pub fn bindPrepared(self: *const Self, allocator: std.mem.Allocator, client: c.DirectTableClient, operation: u64, create_object: ?u64, fresh_prepared: bool) !Write {
    if (operation == 0) return error.InvalidDataOperation;
    if ((self.compiled.statement == .create) != (create_object != null)) return error.InvalidDirectCatalogOperation;
    if (create_object) |object| if (object == 0) return error.InvalidDataIdentity;
    if (self.compiled.statement != .create and !fresh_prepared) try self.validate(client) else if (!std.meta.eql(self.connection, client.connection)) return error.CatalogIdentityConflict;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const syntax = self.compiled.statement;
    const object: c.protocol.DataLifecycle.Object = if (self.definition) |value| value.stored.declaration.interpretation.object else .{ .scope = self.connection.scope, .branch = self.connection.branch, .object = create_object orelse 0 };
    var intent: c.DirectDocumentTree.Intent = undefined;
    intent.kind = .document;
    intent.namespace = self.namespace;
    switch (syntax) {
        .create => |create| {
            intent.name = try .init(create.table.name);
            if (create.table.if_not_exists) {
                const response = try client.call(.{ .document_tree_lookup = .{ .namespace = self.namespace, .name = create.table.name } });
                defer response.deinit();
                if (response.value.result.document_tree_lookup) |known| return self.assertion(operation, create.table.name, known.declaration.stored.declaration.interpretation);
            }
            const schema = try create.bind(object.object);
            intent.action = .{ .create = .{
                .schema = schema,
                .owner = self.create_owner.?,
                .configuration = .{
                    .partitioning = .{ .count = 1, .key_column = null, .hash = .sha256_64 },
                    .profile = create.policy.profile,
                    .representation = create.policy.representation,
                    .shredding = .{ .frequent_path_threshold = 8, .max_shredded_columns = 4, .default_collation = .utf8_binary },
                    .retention = .{ .max_age_ms = create.policy.retention_max_age_ms, .merge_window_revisions = create.policy.merge_window_revisions },
                },
                .limits = .{ .change_bytes = 65536, .operations_per_change = 256, .path_depth = 64, .read_steps = 4096, .read_bytes = 262144, .unresolved_conflicts = 256 },
            } };
        },
        .alter, .drop => {
            const existing = self.definition orelse {
                if (syntax == .drop and syntax.drop.if_exists) return self.assertion(operation, syntax.drop.name, null);
                return error.DocumentNotFound;
            };
            intent.name = existing.properties.name;
            switch (syntax) {
                .alter => |alter| switch (alter.table.action) {
                    .columns => |change| {
                        var config = existing.stored.declaration.configuration;
                        if (config.profile != alter.policy.profile) return error.DocumentDeclarationConflict;
                        const before = self.schema.?.schema;
                        const successor = if (change == .integrity and std.mem.eql(u8, &try change.integrity.fingerprint(), &try before.fingerprint()))
                            null
                        else blk: {
                            const columns = try a.create([f.TableSchema.max_columns]f.TableSchema.Column);
                            const after = (try f.TableEvolution.apply(before, change, columns)).after;
                            try c.storage.DocumentDeclaration.requireRepresentationEvolution(config.representation, before, after);
                            break :blk after;
                        };
                        config.retention = .{ .max_age_ms = alter.policy.retention_max_age_ms, .merge_window_revisions = alter.policy.merge_window_revisions };
                        intent.action = .{ .alter = .{ .configuration = config, .limits = existing.stored.declaration.limits, .schema = successor } };
                    },
                    .rename_table => |name| intent.action = .{ .rename = try .init(name) },
                },
                .drop => intent.action = .drop,
                .create => unreachable,
            }
        },
    }
    const work = try c.DirectDocumentTreeProtocol.Ddl.encode(a, .{ .intent = intent, .binding = .{ .definition = c.protocol.Growth.current_definition, .identity = .{ .scope = self.connection.scope, .principal = self.connection.principal, .operation = operation }, .target = object, .action = switch (intent.action) {
        .create => .create,
        .rename => .rename,
        .alter => .alter,
        .drop => .drop,
    }, .expected_definition = if (self.definition) |known| known.stored.declaration.interpretation else null, .expected_data = null, .intent = try intent.digest(a) } });
    const preview = try client.call(.{ .document_tree_preview = work });
    defer preview.deinit();
    if (preview.value.result.document_tree_preview.reason == .stale_definition) return error.CatalogDefinitionChanged;
    return .{ .document = try c.DirectDocumentIntent.create(allocator, self.connection, self.namespace, work) };
}

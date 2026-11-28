//! Syntax and binding for a named single-Table projection. Catalog lookup,
//! declaration authority, stable identities and publication belong to the caller.
const std = @import("std");
const f = @import("root.zig");
const Parser = f.SqlTyped;
const Allocator = std.mem.Allocator;
pub const Create = struct {
    target: Parser.QualifiedName,
    source: Parser.QualifiedName,
    select: []const u8,

    /// All returned data belongs to the caller's arena or its source schema.
    pub fn bind(self: Create, arena: Allocator, source: f.TableSchema.Schema, basis: [32]u8) !Bound {
        try source.validate();
        const fields = try arena.create([f.TableSchema.max_columns]f.Types.Field);
        const input = try source.rowType(fields);
        var parser = try Parser.init(arena, self.select, null);
        var query = try f.TableSelect.syntax(&parser, input);
        try parser.finish();
        try requireProfile(query);
        const semantics = try arena.alloc(f.TableSchema.Semantics, source.columns.len);
        for (semantics, source.columns) |*out, column| out.* = column.semantics;
        query.semantics = semantics;
        var plan = try query.bind(arena, self.source.name, input, basis, null);
        plan.collations = .fromTable(source);
        try plan.validate();
        return .{ .columns = try columnsFor(arena, source, plan), .plan = plan };
    }

    /// Describe a parameterized declaration without creating an executable
    /// definition. Checked predicates may depend on a future specialization.
    pub fn describe(self: Create, arena: Allocator, source: f.TableSchema.Schema, basis: [32]u8) !Shape {
        try source.validate();
        var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
        const input = try source.rowType(&fields);
        var semantics: [f.TableSchema.max_columns]f.TableSchema.Semantics = undefined;
        for (source.columns, semantics[0..source.columns.len]) |column, *out| out.* = column.semantics;
        var prepared = try f.LogicalPrepared.initSemantics(arena, self.select, self.source.name, input, basis, null, .transit, semantics[0..source.columns.len]);
        defer prepared.deinit();
        var projection = prepared.syntax;
        try requireProfile(projection);
        // Preparation checked the entire predicate. Only the direct projection
        // determines column identity, names and physical storage descriptors.
        projection.predicate = null;
        const plan = try projection.bind(arena, self.source.name, input, basis, null);
        const columns = try columnsFor(arena, source, plan);
        for (columns) |*column| column.name = try arena.dupe(u8, column.name);
        return .{ .columns = columns, .ordinals = plan.projection };
    }
};
fn requireProfile(query: f.TableSelect.Syntax) !void {
    if (query.selection.star or query.selection.aggregate != .rows or query.limit != null or query.limit_parameter != null or query.outer != null) return error.UnsupportedCatalogView;
    for (query.selection.items[0..query.selection.count]) |item| if (item.scalar != null) return error.UnsupportedCatalogView;
}
fn columnsFor(arena: Allocator, source: f.TableSchema.Schema, plan: f.LogicalQuery.Plan) ![]f.TableSchema.Column {
    var projected_fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
    const output = try plan.outputSchema(&projected_fields);
    const columns = try arena.alloc(f.TableSchema.Column, plan.projection.len);
    for (columns, plan.projection, output.structure, 1..) |*column, ordinal, field, id| {
        const base = source.columns[ordinal];
        column.* = .{ .id = id, .name = field.name, .type = field.type, .nullable = field.nullable, .max_characters = base.max_characters, .collation = base.collation, .semantics = base.semantics };
    }
    for (columns, 0..) |column, i| for (columns[0..i]) |prior| {
        if (std.mem.eql(u8, prior.name, column.name)) return error.DuplicateColumn;
    };
    return columns;
}
pub const Shape = struct {
    columns: []const f.TableSchema.Column,
    ordinals: []const u8,

    pub fn schema(self: Shape, object: u64) !f.TableSchema.Schema {
        const result: f.TableSchema.Schema = .{ .object = object, .revision = 1, .next_column = self.columns.len + 1, .columns = self.columns };
        try result.validate();
        return result;
    }
};
pub const Bound = struct {
    columns: []const f.TableSchema.Column,
    plan: f.LogicalQuery.Plan,

    pub fn shape(self: Bound) Shape {
        return .{ .columns = self.columns, .ordinals = self.plan.projection };
    }
    pub fn schema(self: Bound, object: u64) !f.TableSchema.Schema {
        return self.shape().schema(object);
    }
};
pub const Statement = union(enum) { create: Create, drop: Parser.QualifiedName };

/// Recognize the two ordinary view commands before looking up a catalog entry.
/// The SELECT projection and predicate are bound after resolving the source.
pub fn parse(arena: Allocator, text: []const u8) !?Statement {
    var parser = try Parser.init(arena, text, null);
    const create = try parser.takeWord("CREATE");
    if (!create and !try parser.takeWord("DROP")) return null;
    if (!try parser.takeWord("VIEW")) return null;
    const target = try parser.qualifiedName();
    if (!create) {
        _ = try parser.takeWord("RESTRICT");
        try parser.finish();
        return .{ .drop = target };
    }
    try parser.requireWord("AS");
    const select = text[parser.lexer.start..];
    const ref = try f.TableSelect.targetReference(arena, select);
    return .{ .create = .{ .target = target, .source = .{ .schema = ref.qualifier, .name = ref.name }, .select = select } };
}

test "view SQL resolves two qualified names and derives independent output descriptors" {
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    const a = memory.allocator();
    const source: f.TableSchema.Schema = .{ .object = 5, .revision = 3, .next_column = 8, .columns = &.{
        .{ .id = 2, .name = "k", .type = .int64, .nullable = false },
        .{ .id = 7, .name = "label", .type = .utf8, .max_characters = 9 },
    } };
    const declaration = (try parse(a, "CREATE VIEW reports.names AS SELECT t.label AS title, t.k FROM data.items AS t WHERE t.k > 1;")).?.create;
    try std.testing.expectEqualStrings("reports", declaration.target.schema.?);
    try std.testing.expectEqualStrings("data", declaration.source.schema.?);
    try std.testing.expectEqualStrings("items", declaration.source.name);
    const bound = try declaration.bind(a, source, @splat(4));
    try std.testing.expectEqualSlices(u8, &.{ 1, 0 }, bound.plan.projection);
    const output = try bound.schema(21);
    try std.testing.expectEqual(@as(u64, 1), output.columns[0].id);
    try std.testing.expectEqualStrings("title", output.columns[0].name);
    try std.testing.expectEqual(@as(?u32, 9), output.columns[0].max_characters);
    try std.testing.expect(!output.columns[1].nullable);
    try std.testing.expectEqualStrings("names", (try parse(a, "DROP VIEW reports.names RESTRICT;")).?.drop.name);
    try std.testing.expectError(error.UnsupportedConstruct, parse(a, "DROP VIEW reports.names CASCADE;"));
    for ([_][]const u8{ "CREATE VIEW x AS SELECT * FROM items", "CREATE VIEW x AS SELECT COUNT(*) FROM items", "CREATE VIEW x AS SELECT label FROM items LIMIT 1" }) |sql| {
        const create = (try parse(a, sql)).?.create;
        try std.testing.expectError(error.UnsupportedCatalogView, create.bind(a, source, @splat(4)));
    }
}

test "parameterized view shape retains the projected source identity while executable DDL requires closed values" {
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    const a = memory.allocator();
    const source: f.TableSchema.Schema = .{ .object = 5, .revision = 3, .next_column = 8, .columns = &.{
        .{ .id = 2, .name = "k", .type = .int64, .nullable = false },
        .{ .id = 7, .name = "label", .type = .utf8, .max_characters = 9 },
    } };
    const declaration = (try parse(a, "CREATE VIEW selected AS SELECT label AS note FROM items WHERE k > $1")).?.create;
    const result = try declaration.describe(a, source, @splat(4));
    try std.testing.expectEqualSlices(u8, &.{1}, result.ordinals);
    try std.testing.expectEqualStrings("note", result.columns[0].name);
    try std.testing.expectEqual(@as(?u32, 9), result.columns[0].max_characters);
    try std.testing.expectError(error.UnboundParameters, declaration.bind(a, source, @splat(4)));
    const invalid = (try parse(a, "CREATE VIEW selected AS SELECT label FROM items WHERE missing_column > $1")).?.create;
    try std.testing.expectError(error.UnknownColumn, invalid.describe(a, source, @splat(4)));
}

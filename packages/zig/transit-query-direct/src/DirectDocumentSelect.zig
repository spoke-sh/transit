//! Prepared Fuze SELECT over one typed Document partition. The session owns
//! the collection receipt or transaction revision for the entire result.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const f = q.fuze;
const p = q.protocol;
const Collection = p.DocumentOperation.Read.Collection;
const Self = @This();

connection: c.DirectTableProtocol.Connection,
namespace: u64,
definition: c.DirectDocumentTree.Definition,
template: f.LogicalPrepared,
output: f.Types.Decoded,

pub fn prepare(allocator: std.mem.Allocator, client: c.DirectTableClient, namespace: u64, text: []const u8, dialect: f.Sql.Dialect, detail: ?*f.Sql.Binding) !Self {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    var location: f.Sql.Location = .{};
    const ref = try f.TableSelect.targetReferenceDialect(arena.allocator(), text, &location, dialect);
    const resolved = try client.resolveSchema(ref.qualifier, namespace);
    const response = try client.call(.{ .document_tree_lookup = .{ .namespace = resolved, .name = ref.name } });
    defer response.deinit();
    const metadata = response.value.result.document_tree_lookup orelse return error.TableNotFound;
    const declared = metadata.declaration.stored.declaration;
    if (declared.configuration.representation != .sql_row or declared.configuration.partitioning.count != 1) return error.InvalidDocumentRow;
    var owned = try c.DirectDocumentTreeProtocol.decodeMetadata(allocator, client.connection, metadata);
    defer owned.deinit();
    const schema = owned.definition.schema;
    var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
    var semantics: [f.TableSchema.max_columns]f.ColumnSemantics = undefined;
    for (schema.columns, 0..) |column, i| semantics[i] = column.semantics;
    var template = try f.LogicalPrepared.initSemantics(allocator, text, ref.name, try schema.rowType(&fields), declared.interpretation.digest, detail, dialect, semantics[0..schema.columns.len]);
    errdefer template.deinit();
    return .{ .connection = client.connection, .namespace = resolved, .definition = metadata.declaration, .output = try template.outputSchema(allocator), .template = template };
}

pub fn deinit(self: *Self) void {
    self.output.deinit();
    self.template.deinit();
    self.* = undefined;
}

fn partition(self: *const Self) p.DocumentOperation.Partition {
    return .{ .definition = p.Growth.current_definition, .interpretation = self.definition.stored.declaration.interpretation, .partition = 0 };
}

pub fn validate(self: *const Self, client: c.DirectTableClient, inspect: bool) !void {
    if (!std.meta.eql(client.connection, self.connection)) return error.CatalogIdentityConflict;
    try c.DirectDocumentTreeClient.requireCurrent(client, self.definition);
    if (!inspect) {
        const response = try client.call(.{ .document_data = .{ .guard = self.partition() } });
        defer response.deinit();
        if (response.value.result.document_data == .recovering) return error.DocumentRecoveryRequired;
    }
}

pub const Read = struct {
    engine: f.BatchExecution.Execution(c.DirectDocumentRows, .selected_prefix),
    private: ?p.Transaction.DocumentReadView,
    row: ?f.LogicalQuery.Row = null,
    bytes: u64 = 0,
    limits: q.DirectTableQuery.Limits,

    pub fn next(self: *Read) !?[]const f.Types.Values.Cell {
        if (self.row) |*row| row.deinit();
        self.row = try self.engine.next();
        const result = self.row orelse return null;
        if (self.engine.emitted > self.limits.rows) return error.QueryResultBudget;
        var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
        const schema = try self.engine.physical.plan.outputSchema(&fields);
        var scratch: [256]u8 = undefined;
        var count: std.Io.Writer.Discarding = .init(&scratch);
        for (result.cells, schema.structure) |cell, field| {
            try count.writer.writeInt(u32, 0, .little);
            try f.Types.Codec.writeBound(cell, field, &count.writer);
        }
        self.bytes = std.math.add(u64, self.bytes, count.fullCount()) catch return error.QueryResultBudget;
        if (self.bytes > self.limits.result_bytes) return error.QueryResultBudget;
        return result.cells;
    }
    pub fn deinit(self: *Read) void {
        if (self.row) |*row| row.deinit();
        self.engine.deinit();
        self.* = undefined;
    }
};

pub fn open(self: *const Self, client: c.DirectTableClient, pin: ?Collection.Receipt, values: []const ?f.Types.Values.Atom, limits: q.DirectTableQuery.Limits, compute: q.DirectTableQuery.Compute) !Read {
    try limits.validate();
    if (!std.meta.eql(client.connection, self.connection)) return error.CatalogIdentityConflict;
    const lookup = try client.call(.{ .document_tree_lookup = .{ .namespace = self.namespace, .name = self.template.name } });
    defer lookup.deinit();
    const metadata = lookup.value.result.document_tree_lookup orelse return error.TableNotFound;
    if (!std.meta.eql(metadata.declaration, self.definition)) return error.CatalogDefinitionChanged;
    var scan = try c.DirectDocumentRows.open(client, metadata, pin, limits.requests);
    errdefer scan.deinit();
    const private = if (client.transaction) |context| blk: {
        const response = try client.call(.{ .document_data = .{ .transaction_observation = self.partition() } });
        defer response.deinit();
        const view = response.value.result.document_data.transaction_observation;
        if (!std.meta.eql(context.revision, view.revision)) return error.TransactionReadChanged;
        break :blk view;
    } else null;
    const basis = if (pin) |receipt| receipt.source.sha256 else blk: {
        const bytes = try p.Json.valueAlloc(client.allocator, private.?);
        defer client.allocator.free(bytes);
        break :blk c.storage.LogBatch.content(bytes).sha256;
    };
    var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
    var bound = try self.template.instantiate(client.allocator, self.template.name, try scan.schema.schema.rowType(&fields), self.template.basis, basis, values, null);
    defer bound.deinit();
    bound.plan.collations = .fromTable(scan.schema.schema);
    var bytes: [f.Types.max_encoding_bytes]u8 = undefined;
    const size = (try self.output.type.encode(&bytes)).len;
    if (size > limits.result_bytes) return error.QueryResultBudget;
    var engine = try @FieldType(Read, "engine").initBudget(scan, bound.plan, compute.limits);
    engine.runner = compute.runner;
    return .{ .engine = engine, .private = private, .bytes = size, .limits = limits };
}

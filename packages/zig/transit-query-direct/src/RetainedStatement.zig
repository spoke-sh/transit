//! An admitted finite SELECT can carry its original SQL or an already bound
//! Fuze plan. A bound plan has no placeholders and is never compiled again.
const std = @import("std");
const q = @import("root.zig");
const f = q.fuze;
const d = q.protocol.DataLifecycle;
pub const Statement = union(enum) {
    sql: []const u8,
    plan: struct { bytes: q.catalog.DirectTableProtocol.Binary, binding: [32]u8 },

    /// Available before the worker acquires the pin. The delegation fixes this
    /// declaration, frontier and original acquisition, including after replacement.
    pub fn basis(source: d.Definition, position: d.Position, pin: d.Operation) ![32]u8 {
        try source.validate();
        try position.validate();
        try pin.validate();
        if (!std.meta.eql(source.object.scope, pin.scope)) return error.QueryIdentityMismatch;
        return q.protocol.Json.hashBounded("transit.query.retained-select.plan-source.v1", .{ source, position, pin }, 2048);
    }

    pub fn compile(self: Statement, allocator: std.mem.Allocator, name: []const u8, schema: f.Types.Type, receipt_basis: [32]u8, semantics: []const f.ColumnSemantics, collations: f.QueryCollations, location: ?*f.Sql.Location) !f.TableSelect.Owned {
        switch (self) {
            .sql => |sql| {
                var compiled = try f.TableSelect.compileSemantics(allocator, sql, name, schema, receipt_basis, location, null, semantics);
                compiled.plan.collations = collations;
                return compiled;
            },
            .plan => |original| {
                const bytes = try original.bytes.decode(allocator, f.LogicalPlanCodec.max_bytes);
                defer allocator.free(bytes);
                var bound = try f.LogicalPlanCodec.decode(allocator, schema, original.binding, bytes);
                errdefer bound.deinit();
                if (!std.meta.eql(bound.plan.collations, collations)) return error.SourceChanged;
                var arena = std.heap.ArenaAllocator.init(allocator);
                errdefer arena.deinit();
                const owned_name = try arena.allocator().dupe(u8, name);
                return .{ .arena = arena, .descriptor = bound.descriptor, .name = owned_name, .plan = bound.plan };
            },
        }
    }
};

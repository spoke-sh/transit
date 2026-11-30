//! Bounded logical pages over exact captured data and independently current
//! authorization. Decoder inputs retain their declared scalar admission profile.
const std = @import("std");
const q = @import("root.zig");
const p = q.protocol;
const f = q.fuze;
const t = f.Types;
const m = f.Unified;
const Def = q.SourceDefinition;
pub const Cursor = struct {
    ordinal: u64 = 0,
    after: ?p.Value = null,
    table_after: ?f.TableRow.Identity = null,
    table_scanned: u64 = 0,
    done: bool = false,
};
pub const Batch = struct {
    pub const Key = union(enum) { kv: p.Value, table: f.TableRow.Identity };
    columns: [Def.max_columns]t.Field = undefined,
    column_count: u8 = 0,
    cells: [f.LogicalArrow.max_rows][Def.max_columns]t.Values.Cell = undefined,
    rows: [f.LogicalArrow.max_rows]f.LogicalArrow.Row = undefined,
    keys: [f.LogicalArrow.max_rows]?Key = @splat(null),
    decoding: [f.LogicalArrow.max_rows][Def.max_columns]?q.Decoder.Failure = @splat(@splat(null)),
    count: u8 = 0,
    next: Cursor = .{},
    basis: q.Basis = undefined,
    binding: [32]u8 = undefined,
    ordinal: u64 = 0,
    table: ?q.TableSource.Page = null,
    pub fn deinit(self: *Batch) void {
        if (self.table) |*page_| page_.deinit();
        self.* = undefined;
    }
    pub fn schema(self: *const Batch) t.Type {
        return .{ .structure = self.columns[0..self.column_count] };
    }
    pub fn engine(self: *Batch) f.LogicalStream.Page {
        if (self.table) |*page_| return page_.engine();
        for (self.rows[0..self.count], self.cells[0..self.count]) |*row, *cells| row.* = .{ .cells = cells[0..self.column_count] };
        return .{ .binding = self.binding, .ordinal = self.ordinal, .rows = self.rows[0..self.count], .end = self.next.done };
    }
};
/// Decoder sources have no Table head. Table capture must resolve its exact head.
pub fn basis(definition: Def, revision: u64) !q.Basis {
    if (definition.source == .table) return error.TableBasisRequired;
    return q.Basis.from(definition, try q.Basis.Cut.native(definition.kind(), definition.resource, revision));
}
pub fn capture(definition: Def, data: anytype, current: anytype, principal: ?u64, allocator: std.mem.Allocator) !q.Basis {
    return captureDiagnostic(definition, data, current, principal, allocator, null);
}
pub fn captureDiagnostic(definition: Def, data: anytype, current: anytype, principal: ?u64, allocator: std.mem.Allocator, diagnostic: ?*?q.SourceWitness) !q.Basis {
    _ = allocator;
    _ = diagnostic;
    if (definition.source == .table) return error.TableBasisRequired;
    try checkCurrent(definition, current, principal);
    if (data.view.resource != definition.resource) return error.SourceChanged;
    return basis(definition, data.view.revision);
}
/// Current rights remain mandatory after the source pin is released. A Table's
/// old metadata is checked only at admission or against its retained data cut.
pub fn checkCurrent(definition: Def, current: anytype, principal: ?u64) !void {
    return checkCurrentDiagnostic(definition, current, principal, null);
}
pub fn checkCurrentDiagnostic(definition: Def, current: anytype, principal: ?u64, diagnostic: ?*?q.SourceWitness) !void {
    _ = principal;
    if (diagnostic) |detail| detail.* = null;
    if (current.view.resource != definition.resource) {
        if (diagnostic) |detail| detail.* = .{ .reason = .resource, .resource = definition.resource, .expected = definition.resource, .actual = current.view.resource };
        return error.SourceChanged;
    }
    switch (definition.source) {
        .kv => {},
        .table => return error.TableBasisRequired,
    }
}
fn logicalCell(expected: m.Type, value: m.Cell, allocator: std.mem.Allocator) !t.Values.Cell {
    return t.Values.fromQuery(allocator, expected, value);
}
/// Call deinit on successful output. Other slices borrow the caller's bounded
/// request arena; any error invalidates the whole page.
pub fn page(definition: Def, plan: f.LogicalQuery.Plan, expected: q.Basis, cursor: Cursor, data: anytype, current: anytype, principal: ?u64, allocator: std.mem.Allocator, output: *Batch) !void {
    if (definition.source == .table) return error.TableBasisRequired;
    if (cursor.done) return error.QueryComplete;
    if (data.view.resource != definition.resource or data.view.revision != try expected.cut.nativeRevision() or !std.meta.eql(expected, try q.Basis.from(definition, expected.cut))) return error.SourceChanged;
    try checkCurrent(definition, current, principal);
    const binding = try expected.fingerprint();
    if (!std.mem.eql(u8, &binding, &plan.source_basis)) return error.SourceChanged;
    output.* = .{ .basis = expected, .binding = binding, .ordinal = cursor.ordinal, .next = cursor };
    errdefer output.deinit();
    const schema = try definition.schema(&output.columns);
    output.column_count = @intCast(schema.structure.len);
    if (definition.source == .table) @memcpy(output.columns[0..output.column_count], schema.structure);
    output.next.ordinal = try std.math.add(u64, cursor.ordinal, 1);
    switch (definition.source) {
        .kv => |kv| {
            const entries = try data.page(cursor.after);
            for (entries.entries) |slot| if (slot) |entry| {
                output.next.after = entry.key;
                if (!std.mem.startsWith(u8, entry.key.slice(), kv.prefix.slice())) {
                    if (std.mem.order(u8, entry.key.slice(), kv.prefix.slice()) == .gt) {
                        output.next.done = true;
                        break;
                    }
                    continue;
                }
                output.cells[output.count][0] = try logicalCell(kv.key.type, try q.Decoder.decodeDiagnostic(kv.key, allocator, entry.key.slice(), &output.decoding[output.count][0]), allocator);
                output.cells[output.count][1] = try logicalCell(kv.value.type, try q.Decoder.decodeDiagnostic(kv.value, allocator, entry.value.slice(), &output.decoding[output.count][1]), allocator);
                output.keys[output.count] = .{ .kv = entry.key };
                output.count += 1;
            };
            if (entries.next == null) output.next.done = true;
        },
        .table => unreachable,
    }
    try checkCurrent(definition, current, principal);
}
/// Direct pages use the separately retained source proof and direct owner. The
/// enclosing computation attaches its native publication guard independently.
pub fn tablePage(definition: Def, plan: f.LogicalQuery.Plan, expected: q.Basis, retained: q.catalog.DirectTableReader.Basis, cursor: Cursor, client: q.catalog.DirectTableClient, allocator: std.mem.Allocator, output: *Batch) !void {
    if (definition.source != .table) return error.InvalidQuerySource;
    if (cursor.done) return error.QueryComplete;
    const table = definition.source.table;
    const captured: q.TableSource.Basis = .{ .declaration = try table.fingerprint(), .schema = try table.row_type.fingerprint(), .retained = retained };
    if (!std.meta.eql(try captured.record(), expected)) return error.SourceChanged;
    const binding = try expected.fingerprint();
    if (!std.mem.eql(u8, &binding, &plan.source_basis)) return error.SourceChanged;
    output.* = .{ .basis = expected, .binding = binding, .ordinal = cursor.ordinal, .next = cursor };
    errdefer output.deinit();
    const schema = try definition.schema(&output.columns);
    output.column_count = @intCast(schema.structure.len);
    @memcpy(output.columns[0..output.column_count], schema.structure);
    output.next.ordinal = try std.math.add(u64, cursor.ordinal, 1);
    output.table = try table.page(allocator, captured, .{ .binding = binding, .ordinal = cursor.ordinal, .scanned = cursor.table_scanned, .after = cursor.table_after, .done = cursor.done }, plan, client);
    const rows = &output.table.?;
    output.count = rows.count;
    output.next.table_after = rows.next.after;
    output.next.table_scanned = rows.next.scanned;
    output.next.done = rows.next.done;
    for (rows.owned[0..rows.count], 0..) |row, index| output.keys[index] = .{ .table = row.?.identity };
}

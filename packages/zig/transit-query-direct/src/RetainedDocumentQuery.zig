//! Finite SELECT over a frozen Document collection or one projected revision.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const f = q.fuze;
const Query = q.DirectTableQuery;
const Remote = q.DirectDocumentRetention;
const Self = @This();
const Statement = @import("RetainedStatement.zig").Statement;

const Scan = struct {
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    receipt: c.DirectDocumentData.ReadReceipt,
    data: union(enum) {
        rows: c.DirectDocumentRows,
        expansion: *q.DirectDocumentProjection.Expansion,
        projection: struct { output: std.heap.ArenaAllocator, cells: []const f.Types.Values.Cell, requests: u64 },
    },
    request_limit: u64,
    complete: bool = false,

    pub fn deinit(self: *Scan) void {
        switch (self.data) {
            .rows => |*rows| rows.deinit(),
            .expansion => |source| source.deinit(),
            .projection => |*value| value.output.deinit(),
        }
        self.* = undefined;
    }
    pub fn batchAvailable(_: *const Scan) usize {
        return 0;
    }
    pub fn nextBorrowed(self: *Scan) !?[]const f.Types.Values.Cell {
        if (self.complete) return null;
        switch (self.data) {
            .rows => |*rows| {
                const value = try rows.nextBorrowed();
                self.complete = value == null;
                return value;
            },
            .expansion => |source| {
                const cells = try source.next();
                self.complete = cells == null;
                return cells;
            },
            .projection => |*value| {
                self.complete = true;
                return value.cells;
            },
        }
    }
    pub fn check(self: *Scan, client: c.DirectTableClient) !void {
        const count = switch (self.data) {
            .rows => |*r| &r.requests,
            .expansion => |source| &source.requests,
            .projection => |*v| &v.requests,
        };
        if (count.* > self.request_limit or self.request_limit - count.* < 2) return error.QueryPageBudget;
        count.* += 2;
        const response = try Remote.call(client, switch (self.receipt) {
            .revision => |r| .{ .cursor = r },
            .collection => |r| .{ .collection_cursor = r },
        });
        response.deinit();
    }
    pub fn validateCurrent(self: *Scan) !void {
        try self.check(self.client);
    }
};

compiled: f.TableSelect.Owned,
execution: f.BatchExecution.Execution(Scan, .selected_prefix),
limits: Query.Limits,
pending_row: ?Query.PreparedRow = null,
result_bytes: u64,
complete: bool = false,
failed: bool = false,

pub fn open(client: c.DirectTableClient, retained: Remote.Retained, projection: ?Remote.Projection, name: []const u8, statement: Statement, limits: Query.Limits, compute: Query.Compute) !Self {
    const grant = client.delegation orelse return error.QueryDenied;
    try grant.allow(.{ .document_data = .{ .retained_source = retained.receipt } });
    return openBound(client, retained.receipt, retained.authority, projection, name, statement, limits, compute);
}

/// The interactive requester already owns this pin. A bound plan must carry
/// the same original operation, declaration and frontier as the signed receipt.
pub fn openOriginal(client: c.DirectTableClient, receipt: c.DirectDocumentData.ReadReceipt, projection: ?Remote.Projection, name: []const u8, statement: Statement, limits: Query.Limits, compute: Query.Compute) !Self {
    const work = receipt.work();
    try requireRequester(client, work);
    if (statement == .plan) {
        const original = try Statement.basis(work.target().interpretation, receipt.position(), work.identity());
        if (!std.mem.eql(u8, &statement.plan.binding, &original)) return error.SourceChanged;
    }
    return openBound(client, receipt, null, projection, name, statement, limits, compute);
}

fn requireRequester(client: c.DirectTableClient, work: c.DirectDocumentData.Work) !void {
    if (client.delegation != null or client.closure != null or client.borrow != null or client.transaction != null) return error.QueryDenied;
    try client.connection.owner(work.identity());
    try client.connection.object(work.target().interpretation.object);
}

fn openBound(client: c.DirectTableClient, receipt: c.DirectDocumentData.ReadReceipt, expected: ?c.DirectReadAuthority, projection: ?Remote.Projection, name: []const u8, statement: Statement, limits: Query.Limits, compute: Query.Compute) !Self {
    try limits.validate();
    const response = try Remote.call(client, .{ .retained_source = receipt });
    defer response.deinit();
    const info = response.value.result.document_data.retained_source;
    if (expected) |authority| if (!std.meta.eql(info.authority, authority)) return error.SourceChanged;
    const retained: Remote.Retained = .{ .receipt = receipt, .authority = info.authority };
    const basis = try retained.sourceFingerprint();
    const allocator = client.allocator;
    var scan: Scan = .{ .allocator = allocator, .client = client, .receipt = receipt, .data = undefined, .request_limit = limits.requests };
    var compiled = switch (receipt) {
        .collection => |r| rows: {
            if (projection != null) return error.InvalidDocumentProjection;
            var frozen = try info.decodeRows(allocator, r);
            defer frozen.deinit();
            const table = frozen.definition.schema;
            var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
            var semantics: [f.TableSchema.max_columns]f.ColumnSemantics = undefined;
            for (table.columns, 0..) |column, i| semantics[i] = column.semantics;
            var plan = try statement.compile(allocator, name, try table.rowType(&fields), basis, semantics[0..table.columns.len], .fromTable(table), null);
            errdefer plan.deinit();
            // Reserve both exchanges already spent reading the frozen declaration.
            scan.data = .{ .rows = try c.DirectDocumentRows.openSchema(client, (try frozen.stored()).declaration, table, r, limits.requests - 2) };
            scan.data.rows.requests += 2;
            scan.data.rows.request_limit = limits.requests;
            break :rows plan;
        },
        .revision => |r| logical: {
            const selection = projection orelse return error.InvalidDocumentProjection;
            var descriptor = try selection.decode(allocator);
            defer descriptor.deinit();
            var plan = try statement.compile(allocator, name, descriptor.type, basis, &.{}, .{}, null);
            errdefer plan.deinit();
            if (selection.expand != null) {
                scan.data = .{ .expansion = try q.DirectDocumentProjection.Expansion.init(allocator, client, r, selection, limits) };
                break :logical plan;
            }
            var output = std.heap.ArenaAllocator.init(allocator);
            errdefer output.deinit();
            var scratch = std.heap.ArenaAllocator.init(allocator);
            defer scratch.deinit();
            const cells = try output.allocator().alloc(f.Types.Values.Cell, selection.selectors.len);
            var requests: u64 = 2;
            var source_bytes: u64 = r.request.max_bytes;
            var result_bytes = limits.result_bytes;
            var steps: u64 = r.request.max_steps;
            for (selection.selectors, descriptor.type.structure, cells) |selector, field, *cell| {
                _ = scratch.reset(.retain_capacity);
                const value = try q.DirectDocumentProjection.read(&output, &scratch, client, .{ .receipt = r, .selector = selector, .field = field }, (limits.requests - requests) / 2, @min(source_bytes, result_bytes), steps);
                source_bytes -= value.bytes;
                result_bytes -= value.encoded_bytes;
                steps -= value.steps;
                requests += value.requests * 2;
                cell.* = value.cell;
            }
            scan.data = .{ .projection = .{ .output = output, .cells = cells, .requests = requests } };
            break :logical plan;
        },
    };
    errdefer compiled.deinit();
    errdefer scan.deinit();
    var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
    var buffer: [f.Types.max_encoding_bytes]u8 = undefined;
    const size = (try (try compiled.plan.outputSchema(&fields)).encode(&buffer)).len;
    if (size > limits.result_bytes) return error.QueryResultBudget;
    var execution = try @FieldType(Self, "execution").initBudget(scan, compiled.plan, compute.limits);
    execution.runner = compute.runner;
    return .{ .compiled = compiled, .execution = execution, .limits = limits, .result_bytes = size };
}

pub fn schema(self: *const Self, fields: *[f.TableSchema.max_columns]f.Types.Field) !f.Types.Type {
    if (self.failed) return error.FailedQuery;
    return self.compiled.plan.outputSchema(fields);
}

/// Check the requester's current key, role and live pin before returning
/// metadata or disclosing an already buffered batch.
pub fn schemaCurrent(self: *Self, requester: c.DirectTableClient, fields: *[f.TableSchema.max_columns]f.Types.Field) !f.Types.Type {
    const scan = &self.execution.scan;
    try requireRequester(requester, scan.receipt.work());
    if (!std.meta.eql(requester.connection, scan.client.connection)) return error.QueryDenied;
    try scan.check(requester);
    return self.schema(fields);
}

pub fn nextBatch(self: *Self, maximum: u8) !Query.Batch {
    if (maximum == 0 or maximum > Query.Batch.max_rows) return error.InvalidQueryBudget;
    if (self.failed) return error.FailedQuery;
    errdefer self.failed = true;
    return Query.pullBatch(self, maximum);
}

pub fn deinit(self: *Self) void {
    if (self.pending_row) |*row| row.row.deinit();
    self.execution.deinit();
    self.compiled.deinit();
    self.* = undefined;
}

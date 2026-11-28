//! Finite execution of an original single-Table SELECT. Delivery is explicitly
//! separate from buffering so the worker can check both signing identities again.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const f = q.fuze;
const Input = q.RetainedTableInput;
const Query = q.DirectTableQuery;
const Self = @This();

pub const Descriptor = struct {
    name: c.TableAuthority.Name,
    statement: q.protocol.DataLifecycle.Content,
    limits: Query.Limits,
    prefix: ?c.DirectTableProtocol.Binary = null,

    pub fn commitment(self: Descriptor, allocator: std.mem.Allocator) !q.protocol.DataLifecycle.Content {
        try self.name.validate();
        try self.limits.validate();
        try self.statement.validate();
        if (self.statement.bytes > f.Sql.max_statement_bytes) return error.InvalidQueryRequest;
        if (self.prefix) |prefix| {
            const digest = try c.DirectKV.Prefix.signedPrefix(prefix);
            const bytes = try q.protocol.Json.valueAllocBounded(allocator, .{ .format = "retained-kv-prefix-select-v1", .name = self.name.slice(), .statement = self.statement, .limits = self.limits, .prefix = digest }, 2048);
            defer allocator.free(bytes);
            return c.storage.LogBatch.content(bytes);
        }
        const bytes = try q.protocol.Json.valueAllocBounded(allocator, .{
            .format = "retained-table-select-v1",
            .name = self.name.slice(),
            .statement = self.statement,
            .limits = self.limits,
        }, 2048);
        defer allocator.free(bytes);
        return c.storage.LogBatch.content(bytes);
    }
};
pub const Request = struct {
    name: []const u8,
    sql: []const u8,
    limits: Query.Limits,
    prefix: ?c.DirectTableProtocol.Binary = null,

    pub fn requireSource(self: Request, grant: c.DirectReadDelegation) !void {
        const prefix: ?[32]u8 = if (self.prefix) |wire| try c.DirectKV.Prefix.signedPrefix(wire) else null;
        if (!std.meta.eql(prefix, grant.binding.kv_prefix)) return error.QueryIdentityMismatch;
    }

    pub fn descriptor(self: Request) !Descriptor {
        if (self.sql.len == 0 or self.sql.len > f.Sql.max_statement_bytes) return error.InvalidQueryRequest;
        return .{ .name = try c.TableAuthority.Name.init(self.name), .statement = c.storage.LogBatch.content(self.sql), .limits = self.limits, .prefix = self.prefix };
    }

    pub fn commitment(self: Request, allocator: std.mem.Allocator) !q.protocol.DataLifecycle.Content {
        return (try self.descriptor()).commitment(allocator);
    }
};

pub const View = struct {
    schema: f.Types.Type,
    batch: *const Query.Batch,
    /// Only present after the original execution has established exhaustion.
    total: ?u64,
};

input: Input,
query: Query,
scratch: std.heap.ArenaAllocator,
buffer: ?Query.Batch = null,
rows: u64 = 0,
sequence: u64 = 0,
disclosed: bool = false,

pub fn open(input: Input, request: Request, compute: Query.Compute) !Self {
    const allocator = input.worker.allocator;
    if (!std.meta.eql(input.slot.request, try request.commitment(allocator))) return error.QueryIdentityMismatch;
    var scratch: std.heap.ArenaAllocator = .init(allocator);
    errdefer scratch.deinit();
    const active = try input.pinned(&scratch);
    var query = try Query.openRetainedSource(allocator, active.client, active.basis.snapshot, request.prefix, request.name, request.sql, request.limits, null, null, compute);
    errdefer query.deinit();
    if (!std.meta.eql(active.basis, query.source())) return error.SourceChanged;
    return .{ .input = input, .query = query, .scratch = scratch };
}

pub fn fill(self: *Self, maximum: u8) !void {
    if (maximum == 0 or maximum > Query.Batch.max_rows) return error.InvalidQueryBudget;
    if (self.buffer) |*batch| {
        if (!self.disclosed) return error.QueryBatchPending;
        if (batch.complete) return;
        batch.deinit();
        self.buffer = null;
        self.sequence += 1;
    }
    self.disclosed = false;
    self.buffer = try self.query.nextBatch(maximum);
    self.rows += self.buffer.?.len;
}

/// The original requester supplies a fresh authenticated reader. Rows and
/// metadata borrow the current batch and schema until the next fill or deinit.
pub fn disclose(self: *Self, viewer: c.DirectTableClient, fields: *[f.TableSchema.max_columns]f.Types.Field) !View {
    const batch = if (self.buffer) |*buffer| buffer else return error.QueryBatchUnavailable;
    if (viewer.delegation != null or viewer.closure != null or viewer.borrow != null or viewer.transaction != null or
        !std.meta.eql(viewer.connection, self.query.execution.scan.client.connection)) return error.QueryDenied;
    _ = self.scratch.reset(.retain_capacity);
    const active = try self.input.pinned(&self.scratch);
    if (!std.meta.eql(active.basis, self.query.source())) return error.SourceChanged;
    var authenticated = viewer;
    authenticated.authority = self.input.worker.authority;
    authenticated.service = self.input.worker.service;
    try self.query.execution.scan.validateCurrent();
    try self.query.execution.scan.reader.check(authenticated);
    const schema = try self.query.schema(fields);
    self.disclosed = true;
    return .{ .schema = schema, .batch = batch, .total = if (batch.complete) self.rows else null };
}

pub fn deinit(self: *Self) void {
    if (self.buffer) |*batch| batch.deinit();
    self.query.deinit();
    self.scratch.deinit();
    self.* = undefined;
}

//! Finite execution of an original single-Table SELECT. Delivery is explicitly
//! separate from buffering so the worker can check both signing identities again.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const f = q.fuze;
const Input = q.RetainedTableInput;
const Query = q.DirectTableQuery;
const Self = @This();
pub const Statement = @import("RetainedStatement.zig").Statement;

pub const Descriptor = struct {
    name: c.TableAuthority.Name,
    statement: q.protocol.DataLifecycle.Content,
    bound_plan: bool = false,
    limits: Query.Limits,
    prefix: ?c.DirectTableProtocol.Binary = null,
    document: ?q.DirectDocumentRetention.Selection = null,
    vector: ?q.DirectRelationalQuery.VectorRequest.Selection = null,

    pub fn jsonStringify(self: Descriptor, out: anytype) !void {
        try out.beginObject();
        inline for (.{ "name", "statement", "limits", "prefix", "document" }) |field| {
            try out.objectField(field);
            try q.protocol.Json.write(@field(self, field), out);
        }
        if (self.bound_plan) {
            try out.objectField("bound_plan");
            try out.write(true);
        }
        if (self.vector) |vector| {
            try out.objectField("vector");
            try q.protocol.Json.write(vector, out);
        }
        try out.endObject();
    }

    pub fn commitment(self: Descriptor, allocator: std.mem.Allocator) !q.protocol.DataLifecycle.Content {
        const selection = try self.sourceCommitment(allocator);
        if (!self.bound_plan) return selection;
        if (self.vector != null or self.statement.bytes > std.base64.standard.Encoder.calcSize(f.LogicalPlanCodec.max_bytes)) return error.InvalidQueryRequest;
        const bytes = try q.protocol.Json.valueAllocBounded(allocator, .{ .format = "retained-bound-select-v1", .selection = selection }, 512);
        defer allocator.free(bytes);
        return c.storage.LogBatch.content(bytes);
    }

    fn sourceCommitment(self: Descriptor, allocator: std.mem.Allocator) !q.protocol.DataLifecycle.Content {
        try self.name.validate();
        try self.limits.validate();
        try self.statement.validate();
        if (self.statement.bytes > f.Sql.max_statement_bytes) return error.InvalidQueryRequest;
        if (self.vector) |vector| {
            if (self.document != null or self.prefix != null or vector.sources.len == 0 or
                !std.mem.eql(u8, self.name.slice(), vector.sources[0].name.slice()) or !std.meta.eql(self.limits, vector.limits())) return error.InvalidQueryRequest;
            return vector.commitment(allocator, self.statement);
        }
        if (self.document) |document| {
            if (self.prefix != null) return error.InvalidQueryRequest;
            try document.validate(allocator);
            const bytes = try q.protocol.Json.valueAllocBounded(allocator, .{ .format = "retained-document-select-v1", .name = self.name.slice(), .statement = self.statement, .limits = self.limits, .document = document }, 6144);
            defer allocator.free(bytes);
            return c.storage.LogBatch.content(bytes);
        }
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
    sql: []const u8 = "",
    plan: ?c.DirectTableProtocol.Binary = null,
    limits: Query.Limits,
    prefix: ?c.DirectTableProtocol.Binary = null,
    document: ?q.DirectDocumentRetention.Selection = null,
    vector: ?q.DirectRelationalQuery.VectorRequest.Selection = null,

    pub fn requireSource(self: Request, grant: c.DirectReadDelegation) !void {
        if (self.vector != null) return error.InvalidRelationalSources;
        if ((self.document != null) != (grant.binding.document != null)) return error.QueryIdentityMismatch;
        if (self.document) |value| try value.acquisition.require(grant);
        const prefix: ?[32]u8 = if (self.prefix) |wire| try c.DirectKV.Prefix.signedPrefix(wire) else null;
        if (!std.meta.eql(prefix, grant.binding.kv_prefix)) return error.QueryIdentityMismatch;
    }

    pub fn body(self: Request) ![]const u8 {
        if (self.plan) |plan| {
            if (self.sql.len != 0 or self.vector != null or plan.base64.len == 0 or
                plan.base64.len > std.base64.standard.Encoder.calcSize(f.LogicalPlanCodec.max_bytes)) return error.InvalidQueryRequest;
            return plan.base64;
        }
        if (self.sql.len == 0 or self.sql.len > f.Sql.max_statement_bytes) return error.InvalidQueryRequest;
        return self.sql;
    }

    pub fn descriptor(self: Request) !Descriptor {
        return .{ .name = try c.TableAuthority.Name.init(self.name), .bound_plan = self.plan != null, .statement = c.storage.LogBatch.content(try self.body()), .limits = self.limits, .prefix = self.prefix, .document = self.document, .vector = self.vector };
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
query: union(enum) { relational: Query, document: q.RetainedDocumentQuery },
fingerprint: [32]u8,
scratch: std.heap.ArenaAllocator,
buffer: ?Query.Batch = null,
rows: u64 = 0,
sequence: u64 = 0,
disclosed: bool = false,

pub fn open(input: Input, request: Request, compute: Query.Compute) !Self {
    if (request.vector != null) return error.InvalidRelationalSources;
    const allocator = input.worker.allocator;
    if (!std.meta.eql(input.slot.request, try request.commitment(allocator))) return error.QueryIdentityMismatch;
    var scratch: std.heap.ArenaAllocator = .init(allocator);
    errdefer scratch.deinit();
    const active = try input.activeSource(&scratch);
    const grant = active.client.delegation.?;
    try request.requireSource(grant);
    const fingerprint = try active.source.fingerprint(grant);
    const statement: Statement = if (request.plan) |plan| .{ .plan = .{ .bytes = plan, .binding = try Statement.basis(grant.binding.interpretation, grant.binding.expected, grant.binding.owner) } } else .{ .sql = request.sql };
    const query: @FieldType(Self, "query") = switch (active.source) {
        .relational => |r| blk: {
            const basis = try r.basis(grant);
            var query = try Query.openRetainedStatement(allocator, active.client, basis.snapshot, request.prefix, request.name, statement, request.limits, null, null, compute);
            errdefer query.deinit();
            if (!std.meta.eql(basis, query.source())) return error.SourceChanged;
            break :blk .{ .relational = query };
        },
        .document => |r| .{ .document = try q.RetainedDocumentQuery.open(active.client, r, request.document.?.projection, request.name, statement, request.limits, compute) },
    };
    return .{ .input = input, .query = query, .fingerprint = fingerprint, .scratch = scratch };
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
    self.buffer = switch (self.query) {
        inline else => |*query| try query.nextBatch(maximum),
    };
    self.rows += self.buffer.?.len;
}

/// The original requester supplies a fresh authenticated reader. Rows and
/// metadata borrow the current batch and schema until the next fill or deinit.
pub fn disclose(self: *Self, viewer: c.DirectTableClient, fields: *[f.TableSchema.max_columns]f.Types.Field) !View {
    const batch = if (self.buffer) |*buffer| buffer else return error.QueryBatchUnavailable;
    const connection = switch (self.query) {
        inline else => |*query| query.execution.scan.client.connection,
    };
    if (viewer.delegation != null or viewer.closure != null or viewer.borrow != null or viewer.transaction != null or
        !std.meta.eql(viewer.connection, connection)) return error.QueryDenied;
    _ = self.scratch.reset(.retain_capacity);
    const active = try self.input.activeSource(&self.scratch);
    if (!std.meta.eql(try active.source.fingerprint(active.client.delegation.?), self.fingerprint)) return error.SourceChanged;
    var authenticated = viewer;
    authenticated.authority = self.input.worker.authority;
    authenticated.service = self.input.worker.service;
    const output_schema = switch (self.query) {
        .relational => |*query| checked: {
            try query.execution.scan.validateCurrent();
            try query.execution.scan.reader.check(authenticated);
            break :checked try query.schema(fields);
        },
        .document => |*query| checked: {
            try query.execution.scan.validateCurrent();
            break :checked try query.schemaCurrent(authenticated, fields);
        },
    };
    self.disclosed = true;
    return .{ .schema = output_schema, .batch = batch, .total = if (batch.complete) self.rows else null };
}

pub fn schema(self: *const Self, fields: *[f.TableSchema.max_columns]f.Types.Field) !f.Types.Type {
    return switch (self.query) {
        inline else => |*query| query.schema(fields),
    };
}

pub fn deinit(self: *Self) void {
    if (self.buffer) |*batch| batch.deinit();
    switch (self.query) {
        inline else => |*query| query.deinit(),
    }
    self.scratch.deinit();
    self.* = undefined;
}

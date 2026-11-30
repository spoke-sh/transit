//! Public requester operations over a registered finite-query result store.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const R = q.RetainedTableResult;
const Access = R.Access;
const Vector = q.RetainedTableInput.Vector;

pub const route = "/query/v1/result";
pub const max_request = 16 * 1024;
pub const max_response = 2 * q.fuze.LogicalArrow.segment_bytes;

pub const Request = struct {
    slot: q.RetainedTableInput.Slot,
    action: Access.Action,
    access: Access,

    pub fn execute(self: Request, registration: q.RetainedTableQueue, reader: *R.Reader, arena: *std.heap.ArenaAllocator) !Response {
        if (!std.meta.eql(self.slot.store, registration.store) or
            !std.meta.eql(self.slot.upload, @as(?q.protocol.DataLifecycle.Definition, registration.upload)) or
            !std.meta.eql(reader.input.worker.connection, registration.connection)) return error.QueryDenied;
        reader.input.slot = self.slot;
        const outcome: Outcome = switch (self.action) {
            .status => .{ .phase = try reader.statusSigned(self.access) },
            .cancel => .{ .phase = try R.cancelSigned(reader.input, self.access, arena) },
            .read => |cursor| page: {
                reader.cursor = cursor;
                const batch = try reader.nextSigned(self.access, arena.allocator());
                break :page .{ .page = .{ .cursor = reader.cursor, .commitments = batch.commitments, .basis = batch.basis, .schema = batch.schema, .rows = batch.rows, .total = batch.total, .arrow = try c.DirectTableProtocol.Binary.encode(arena.allocator(), batch.arrow) } };
            },
        };
        return .{ .context = self.access.guard.subject.signed.claim.context, .outcome = outcome };
    }

    pub fn requireRequester(self: Request, connection: c.DirectTableProtocol.Connection) !void {
        if (!std.meta.eql(self.access.connection, connection)) return error.QueryDenied;
        try self.access.validate(self.slot, self.action);
    }

    /// The caller supplies the trusted result endpoint. A lost cancellation
    /// reply can be resolved by repeating the original bound operation.
    pub fn send(self: Request, endpoint: *c.client.Client) !std.json.Parsed(Response) {
        if (self.access.guard.subject != .signed) return error.QueryDenied;
        const owned = try endpoint.callOwned(Response, route, self, .{ .request_bytes = max_request, .response_bytes = max_response });
        errdefer owned.deinit();
        const reply = owned.value;
        if (!std.mem.eql(u8, &reply.context, &self.access.guard.subject.signed.claim.context) or
            (self.action == .read) != (reply.outcome == .page) or
            (self.action == .cancel and reply.outcome.phase == .running)) return error.InvalidQueryRecord;
        return owned;
    }
};

/// One signed traversal of an original job. Advance only after verifying the
/// authenticated response, cursor chain, Arrow schema and row coverage.
pub const Reader = struct {
    slot: q.RetainedTableInput.Slot,
    sources: Sources,
    cursor: Access.Cursor = .{},

    pub const Sources = union(enum) { single: Access.ReadSource, pair: [2]Access.ReadSource };
    pub const Batch = struct { commitments: ?Vector.Commitments, basis: [32]u8, schema: [32]u8, rows: u8, total: ?u64, arrow: []const u8 };

    /// The caller owns the decoded IPC in output and can reset it after the
    /// batch is consumed. A repeated terminal read still checks current access.
    pub fn next(self: *Reader, caller: c.DirectTableClient, endpoint: *c.client.Client, output: std.mem.Allocator, workspace: []u8) !Batch {
        const proof = switch (self.sources) {
            .single => |source| try Access.read(caller, self.slot, self.cursor, source.authority, source.kind),
            .pair => |pair| try Access.readPair(caller, self.slot, self.cursor, pair),
        };
        const req: Request = .{ .slot = self.slot, .access = proof, .action = .{ .read = self.cursor } };
        const reply = try req.send(endpoint);
        defer reply.deinit();
        const page = reply.value.outcome.page;
        if ((self.sources == .pair) != (page.commitments != null)) return error.QueryIdentityMismatch;
        const bytes = try page.decode(output, workspace, self.slot, self.cursor);
        self.cursor = page.cursor;
        return .{ .commitments = page.commitments, .basis = page.basis, .schema = page.schema, .rows = page.rows, .total = page.total, .arrow = bytes };
    }
};

pub const Page = struct {
    commitments: ?Vector.Commitments = null,
    cursor: Access.Cursor,
    basis: [32]u8,
    schema: [32]u8,
    rows: u8,
    total: ?u64,
    arrow: c.DirectTableProtocol.Binary,

    pub fn jsonStringify(self: Page, out: anytype) !void {
        try out.beginObject();
        inline for (.{ "cursor", "basis", "schema", "rows", "total", "arrow" }) |field| {
            try out.objectField(field);
            try q.protocol.Json.write(@field(self, field), out);
        }
        if (self.commitments) |members| {
            try out.objectField("commitments");
            try q.protocol.Json.write(members, out);
        }
        try out.endObject();
    }

    /// Verify row coverage, the schema of the actual IPC bytes and the page
    /// commitment before advancing the caller's cursor. A terminal repeat has
    /// no IPC and confirms the already verified count and chain.
    pub fn decode(self: Page, allocator: std.mem.Allocator, workspace: []u8, slot: q.RetainedTableInput.Slot, previous: Access.Cursor) ![]const u8 {
        if (self.commitments) |members| if (!std.meta.eql(try Vector.basisOf(slot, members), self.basis)) return error.QueryIdentityMismatch;
        try previous.validate();
        try self.cursor.validate();
        const source: Access.Source = .{ .basis = self.basis, .schema = self.schema };
        if (!std.meta.eql(source, self.cursor.source orelse return error.IncompleteQueryResult)) return error.QueryIdentityMismatch;
        if (previous.source) |expected| if (!std.meta.eql(source, expected)) return error.QueryIdentityMismatch;
        if (self.cursor.done != (self.total != null) or self.rows > q.fuze.LogicalArrow.max_rows or
            (self.total != null and self.total.? != self.cursor.rows)) return error.IncompleteQueryResult;
        if (previous.done) {
            if (!std.meta.eql(self.cursor, previous) or self.rows != 0 or self.arrow.base64.len != 0) return error.IncompleteQueryResult;
            return &.{};
        }
        if (self.cursor.index != try std.math.add(u64, previous.index, 1) or self.cursor.rows != try std.math.add(u64, previous.rows, self.rows) or
            (self.rows == 0 and !self.cursor.done)) return error.IncompleteQueryResult;
        const bytes = try self.arrow.decode(allocator, q.fuze.LogicalArrow.segment_bytes);
        errdefer allocator.free(bytes);
        if (!std.mem.eql(u8, &self.schema, &try q.fuze.LogicalInspect.segment(allocator, bytes, self.rows, workspace))) return error.QueryIdentityMismatch;
        const record: R.Page = .{ .index = previous.index, .first = previous.rows, .rows = self.rows, .terminal = self.cursor.done, .previous = previous.previous, .bytes = c.storage.LogBatch.content(bytes) };
        if (!std.mem.eql(u8, &self.cursor.previous, &try record.digest(slot, self.basis, self.schema))) return error.QueryIdentityMismatch;
        return bytes;
    }
};
pub const Outcome = union(enum) { page: Page, phase: R.Phase };
pub const Response = struct { context: [32]u8, outcome: Outcome };

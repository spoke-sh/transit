//! Worker-owned retained Arrow pages. A revision-conditional KV decision joins
//! the page, its prefix and the original Table input under native authorization.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const p = q.protocol;
const f = q.fuze;
const Input = q.RetainedTableInput;
const Select = q.RetainedTableSelect;
const KV = c.DirectKVClient;
const Content = p.DataLifecycle.Content;
const Change = c.storage.KVPartition.Change;
const domain = "transit.query.retained-result.write.v1";
const max_record = 2 * f.LogicalArrow.segment_bytes;
const zero: [32]u8 = @splat(0);
pub const Phase = enum { running, complete, cancelled };
const Head = struct {
    slot: Input.Slot,
    basis: [32]u8,
    schema: [32]u8,
    page_rows: u8,
    pages: u64,
    rows: u64,
    chain: [32]u8,
    phase: Phase,
};
pub const Page = struct {
    index: u64,
    first: u64,
    rows: u8,
    terminal: bool,
    previous: [32]u8,
    bytes: Content,
    pub fn digest(self: Page, slot: Input.Slot, basis: [32]u8, schema: [32]u8) ![32]u8 {
        return p.Json.hashBounded("transit.query.retained-result.page.v1", .{ slot, basis, schema, self }, 8192);
    }
};
const Record = struct { page: Page, payload: c.DirectTableProtocol.Binary };
fn key(slot: Input.Slot, ordinal: ?u64) ![32]u8 {
    return p.Json.hashBounded("transit.query.retained-result.key.v1", .{ slot.store, slot.job, slot.source, ordinal }, 8192);
}
fn load(input: Input, arena: *std.heap.ArenaAllocator, ordinal: ?u64) !KV.BinaryRow {
    return KV.readBinaryRow(arena, input.worker, input.slot.store, &try key(input.slot, ordinal));
}
fn headOf(input: Input, row: KV.BinaryRow, allocator: std.mem.Allocator) !?Head {
    const bytes = row.bytes orelse return null;
    if (bytes.len > 8192) return error.InvalidQueryRecord;
    const head = (try p.Json.parseFromSliceOwned(Head, allocator, bytes)).value;
    if (!std.meta.eql(head.slot, input.slot) or head.page_rows > q.DirectTableQuery.Batch.max_rows or
        (head.page_rows == 0 and (head.pages != 0 or head.phase != .cancelled)) or (head.pages == 0 and (head.rows != 0 or head.phase == .complete or !std.mem.eql(u8, &head.chain, &zero)))) return error.InvalidQueryRecord;
    return head;
}
/// Private worker status contains no result data or terminal count.
pub fn phase(input: Input, arena: *std.heap.ArenaAllocator) !?Phase {
    const head = (try headOf(input, try load(input, arena, null), arena.allocator())) orelse return null;
    return head.phase;
}

fn mayNeedOriginal(err: anyerror) bool {
    return switch (err) {
        error.Conflict, error.AuthorityUnavailable, error.InvalidTableResponse => true,
        else => false,
    };
}

fn start(input: Input, basis: [32]u8, schema: [32]u8, page_rows: u8) Head {
    return .{ .slot = input.slot, .basis = basis, .schema = schema, .page_rows = page_rows, .pages = 0, .rows = 0, .chain = zero, .phase = .running };
}

pub const Writer = struct {
    select: Select,
    scratch: std.heap.ArenaAllocator,
    write_scratch: std.heap.ArenaAllocator,
    workspace: []u8,
    output: []u8,
    page_rows: u8,
    previous: [32]u8 = zero,
    finished: bool = false,
    pending: ?struct { changes: []const Change, guard: p.Authorization.Guard, digest: [32]u8, terminal: bool } = null,

    pub fn open(input: Input, request: Select.Request, page_rows: u8) !Writer {
        if (page_rows == 0 or page_rows > q.DirectTableQuery.Batch.max_rows) return error.InvalidQueryBudget;
        const allocator = input.worker.allocator;
        var select = try Select.open(input, request, .{});
        errdefer select.deinit();
        var scratch: std.heap.ArenaAllocator = .init(allocator);
        errdefer scratch.deinit();
        const known = try headOf(input, try load(input, &scratch, null), scratch.allocator());
        const width = if (known) |head| blk: {
            if (head.phase == .cancelled) return error.QueryCancelled;
            if (head.page_rows > page_rows) return error.QueryPageBudget;
            break :blk head.page_rows;
        } else page_rows;
        const workspace = try allocator.alloc(u8, f.LogicalArrow.working_bytes);
        errdefer allocator.free(workspace);
        return .{ .select = select, .scratch = scratch, .write_scratch = .init(allocator), .workspace = workspace, .output = try allocator.alloc(u8, f.LogicalArrow.segment_bytes), .page_rows = width };
    }

    /// Prepare is local computation and signed reads. The final KV request
    /// still carries the signed source guard and the input/head revisions.
    pub fn prepare(self: *Writer) !void {
        if (self.finished or self.pending != null) return;
        _ = self.scratch.reset(.retain_capacity);
        const arena = &self.scratch;
        const allocator = arena.allocator();
        const input = self.select.input;
        const original = try input.receipt(arena);
        const keep = try original.keepActive();
        const basis = try original.retained.fingerprint(original.grant);
        if (!std.mem.eql(u8, &basis, &self.select.fingerprint)) return error.SourceChanged;
        if (self.select.buffer == null or self.select.disclosed) try self.select.fill(self.page_rows);
        const batch = self.select.buffer.?;
        var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
        const schema = try self.select.schema(&fields);
        var rows: [q.DirectTableQuery.Batch.max_rows]f.LogicalArrow.Row = undefined;
        for (batch.rows[0..batch.len], rows[0..batch.len]) |item, *row| row.* = .{ .cells = item.?.cells };
        const bytes = try f.LogicalArrow.encode(schema, rows[0..batch.len], self.workspace, self.output);
        const fingerprint = try schema.fingerprint();
        const page: Page = .{ .index = self.select.sequence, .first = self.select.rows - batch.len, .rows = batch.len, .terminal = batch.complete, .previous = self.previous, .bytes = c.storage.LogBatch.content(bytes) };
        const digest = try page.digest(input.slot, basis, fingerprint);
        const head_row = try load(input, arena, null);
        const page_row = try load(input, arena, page.index);
        var head = (try headOf(input, head_row, allocator)) orelse start(input, basis, fingerprint, self.page_rows);
        if (head.phase == .cancelled) return error.QueryCancelled;
        if (head.page_rows != self.page_rows) return error.QueryIdentityMismatch;
        if (!std.mem.eql(u8, &head.basis, &basis) or !std.mem.eql(u8, &head.schema, &fingerprint)) return error.SourceChanged;
        const encoded = try p.Json.valueAllocBounded(allocator, Record{ .page = page, .payload = try .encode(allocator, bytes) }, max_record);
        var changes: []const Change = &.{};
        if (page.index < head.pages) {
            if (!std.mem.eql(u8, page_row.bytes orelse return error.IncompleteQueryResult, encoded) or
                (page.terminal and (page.index + 1 != head.pages or head.phase != .complete or head.rows != self.select.rows or !std.mem.eql(u8, &digest, &head.chain)))) return error.QueryIdentityMismatch;
        } else {
            if (page.index != head.pages or head.phase != .running or head.rows != page.first or !std.mem.eql(u8, &head.chain, &self.previous) or page_row.bytes != null) return error.IncompleteQueryResult;
            head.pages += 1;
            head.rows = self.select.rows;
            head.chain = digest;
            head.phase = if (page.terminal) .complete else .running;
            const head_key = try allocator.create([32]u8);
            head_key.* = try key(input.slot, null);
            const page_key = try allocator.create([32]u8);
            page_key.* = try key(input.slot, page.index);
            const input_key = try allocator.dupe(u8, keep.put.key);
            const owned = try allocator.alloc(Change, 3);
            owned[0] = keep;
            owned[0].put.key = input_key;
            owned[1] = head_row.put(head_key, try p.Json.valueAllocBounded(allocator, head, 8192));
            owned[2] = page_row.put(page_key, encoded);
            changes = owned;
        }
        self.pending = .{ .changes = changes, .guard = try original.executionGuard(), .digest = digest, .terminal = page.terminal };
    }

    pub fn commit(self: *Writer) !bool {
        if (self.finished) return true;
        const candidate = self.pending orelse return error.QueryBatchUnavailable;
        const input = self.select.input;
        if (candidate.changes.len != 0) {
            _ = self.write_scratch.reset(.retain_capacity);
            KV.commitGuardedBinaryRows(&self.write_scratch, input.worker, input.slot.store, domain, candidate.changes, candidate.guard) catch |err| {
                // Failure of an attempted write says nothing about completion.
                // A positively observed cancellation at or before this page
                // rules out its publication. Otherwise preserve the original.
                if (!mayNeedOriginal(err)) return err;
                const known = load(input, &self.write_scratch, null) catch return err;
                const head = (try headOf(input, known, self.write_scratch.allocator())) orelse return err;
                if (head.phase == .cancelled and head.pages <= self.select.sequence) return error.QueryCancelled;
                return err;
            };
        }
        self.select.disclosed = true;
        self.previous = candidate.digest;
        self.finished = candidate.terminal;
        self.pending = null;
        return self.finished;
    }

    pub fn deinit(self: *Writer) void {
        const allocator = self.select.input.worker.allocator;
        allocator.free(self.workspace);
        allocator.free(self.output);
        self.select.deinit();
        self.scratch.deinit();
        self.write_scratch.deinit();
        self.* = undefined;
    }
};

pub const Access = @import("RetainedResultAccess.zig");

/// An authenticated requester can close its job while a page is being prepared.
/// The original database connection right fences this control, independently
/// of the Table SELECT right required to publish another page.
pub fn cancel(input: Input, viewer: c.DirectTableClient, arena: *std.heap.ArenaAllocator) !Phase {
    const description = try viewer.call(.describe);
    defer description.deinit();
    return cancelSigned(input, try Access.cancel(viewer, input.slot, description.value.result.description.authority.database), arena);
}

pub fn cancelSigned(input: Input, access: Access, arena: *std.heap.ArenaAllocator) !Phase {
    try access.check(input.worker.authority, input.slot, .cancel);
    const closing = try input.prepareClose(arena);
    const description = try input.worker.call(.describe);
    defer description.deinit();
    try access.require(closing.grant.binding.connection, try Access.cancelGuard(access.guard.subject, description.value.result.description.authority.database));
    const row = try load(input, arena, null);
    const basis = if (closing.retained) |source| try source.fingerprint(closing.grant) else zero;
    var head = (try headOf(input, row, arena.allocator())) orelse start(input, basis, zero, 0);
    if (head.phase != .running) {
        try access.check(input.worker.authority, input.slot, .cancel);
        return head.phase;
    }
    if (closing.phase == .closed) return error.QueryClosed;
    head.phase = .cancelled;
    const head_key = try key(input.slot, null);
    const put = row.put(&head_key, try p.Json.valueAllocBounded(arena.allocator(), head, 8192));
    var changes: [2]Change = undefined;
    changes[0] = put;
    if (closing.change) |change| changes[1] = change;
    KV.commitGuardedBinaryRows(arena, input.worker, input.slot.store, domain, changes[0..if (closing.change != null) @as(usize, 2) else 1], access.guard) catch |err| {
        if (!mayNeedOriginal(err)) return err;
        const observed = load(input, arena, null) catch return err;
        const actual = (try headOf(input, observed, arena.allocator())) orelse return err;
        if (actual.phase == .running) return err;
        try access.check(input.worker.authority, input.slot, .cancel);
        return actual.phase;
    };
    try access.check(input.worker.authority, input.slot, .cancel);
    return .cancelled;
}

pub const Reader = struct {
    input: Input,
    scratch: std.heap.ArenaAllocator,
    workspace: []u8,
    cursor: Access.Cursor = .{},

    pub const Batch = struct { arrow: []const u8, rows: u8, total: ?u64, basis: [32]u8, schema: [32]u8 };

    pub fn init(input: Input) !Reader {
        const allocator = input.worker.allocator;
        return .{ .input = input, .scratch = .init(allocator), .workspace = try allocator.alloc(u8, f.LogicalArrow.working_bytes) };
    }

    /// Supply an empty reader for a new traversal. Every call authenticates
    /// before exposing progress and again after buffering raw result bytes.
    pub fn next(self: *Reader, viewer: c.DirectTableClient, output: std.mem.Allocator) !Batch {
        _ = self.scratch.reset(.retain_capacity);
        const arena = &self.scratch;
        const input = self.input;
        const original = try input.receipt(arena);
        const source = original.retained;
        const access = switch (source) {
            .relational => |r| try Access.read(viewer, input.slot, self.cursor, r.authority, if (original.grant.binding.kv_prefix == null) .table else .kv),
            .document => |r| try Access.read(viewer, input.slot, self.cursor, r.authority, .document),
        };
        return self.nextSigned(access, output);
    }

    pub fn nextSigned(self: *Reader, access: Access, output: std.mem.Allocator) !Batch {
        const input = self.input;
        const action: Access.Action = .{ .read = self.cursor };
        try access.check(input.worker.authority, input.slot, action);
        _ = self.scratch.reset(.retain_capacity);
        const arena = &self.scratch;
        const original = try input.receipt(arena);
        try access.require(original.grant.binding.connection, try original.retained.guard(original.grant, access.guard.subject));
        const head = (try headOf(input, try load(input, arena, null), arena.allocator())) orelse return error.IncompleteQueryResult;
        if (head.phase == .cancelled) return error.QueryCancelled;
        if (head.phase != .complete) return error.IncompleteQueryResult;
        if (!std.mem.eql(u8, &head.basis, &try original.retained.fingerprint(original.grant))) return error.SourceChanged;
        const source: Access.Source = .{ .basis = head.basis, .schema = head.schema };
        if (self.cursor.source) |expected| if (!std.meta.eql(expected, source)) return error.QueryIdentityMismatch;
        if (self.cursor.done) {
            if (self.cursor.index != head.pages or self.cursor.rows != head.rows or !std.mem.eql(u8, &self.cursor.previous, &head.chain)) return error.IncompleteQueryResult;
            try access.check(input.worker.authority, input.slot, action);
            return .{ .arrow = &.{}, .rows = 0, .total = head.rows, .basis = head.basis, .schema = head.schema };
        }
        const row = try load(input, arena, self.cursor.index);
        const bytes = row.bytes orelse return error.IncompleteQueryResult;
        if (bytes.len > max_record) return error.InvalidQueryRecord;
        const record = (try p.Json.parseFromSliceOwned(Record, arena.allocator(), bytes)).value;
        const page = record.page;
        const arrow = try record.payload.decode(arena.allocator(), f.LogicalArrow.segment_bytes);
        if (self.cursor.index >= head.pages or self.cursor.index != page.index or self.cursor.rows != page.first or !std.mem.eql(u8, &self.cursor.previous, &page.previous) or
            !std.meta.eql(c.storage.LogBatch.content(arrow), page.bytes) or page.rows > f.LogicalArrow.max_rows or (!page.terminal and page.rows == 0) or
            page.terminal != (page.index + 1 == head.pages)) return error.IncompleteQueryResult;
        const schema = try f.LogicalInspect.segment(arena.allocator(), arrow, page.rows, self.workspace);
        if (!std.mem.eql(u8, &schema, &head.schema)) return error.QueryIdentityMismatch;
        const next_rows = try std.math.add(u64, self.cursor.rows, page.rows);
        const digest = try page.digest(input.slot, head.basis, schema);
        if (next_rows > head.rows or (page.terminal and (next_rows != head.rows or !std.mem.eql(u8, &digest, &head.chain)))) return error.IncompleteQueryResult;
        const result = try output.dupe(u8, arrow);
        errdefer output.free(result);
        try access.check(input.worker.authority, input.slot, action);
        self.cursor.source = source;
        self.cursor.index += 1;
        self.cursor.previous = digest;
        self.cursor.rows = next_rows;
        self.cursor.done = page.terminal;
        return .{ .arrow = result, .rows = page.rows, .total = if (self.cursor.done) self.cursor.rows else null, .basis = head.basis, .schema = head.schema };
    }

    pub fn deinit(self: *Reader) void {
        self.input.worker.allocator.free(self.workspace);
        self.scratch.deinit();
        self.* = undefined;
    }
};

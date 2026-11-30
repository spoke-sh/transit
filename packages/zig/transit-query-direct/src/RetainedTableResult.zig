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
pub const Phase = enum { running, complete, cancelled, rejected };
pub const Failure = enum {
    request_budget,
    result_budget,
    resident_budget,
    work_budget,
    document_read_limit,
    document_projection_capacity,
    expansion_missing,
    expansion_null,
    expansion_conflict,
    expansion_type_error,

    /// A failure of this pinned execution can be recovered as a terminal
    /// rejection. Availability, authorization and unverified replies stay retryable.
    pub fn from(err: anyerror) ?Failure {
        return switch (err) {
            error.QueryPageBudget => .request_budget,
            error.QueryResultBudget => .result_budget,
            error.RelationalResidentBudget => .resident_budget,
            error.QueryWorkBudget => .work_budget,
            error.DocumentReadLimitExceeded => .document_read_limit,
            error.DocumentProjectionCapacity => .document_projection_capacity,
            error.QueryExpansionMissing => .expansion_missing,
            error.QueryExpansionNull => .expansion_null,
            error.QueryExpansionConflict => .expansion_conflict,
            error.QueryExpansionTypeError => .expansion_type_error,
            else => null,
        };
    }
};
const MissedPin = struct {
    ordinal: u8,
    observation: union(enum) {
        table: c.DirectTableProtocol.PinState,
        document: c.DirectDocumentData.ReadEligibility,
        kv: struct { owner: d.Operation, expected: d.Position, observation: c.DirectKV.HoldObservation },
    },

    const d = p.DataLifecycle;
    fn validate(self: MissedPin) !void {
        if (self.ordinal >= f.Relational.max_sources) return error.InvalidQueryRecord;
        switch (self.observation) {
            .table => |state| {
                if (state.released or state.handle != null) return error.InvalidQueryRecord;
                try state.interpretation.validate();
                try state.position.validate();
                try state.authority.validate();
            },
            .document => |state| {
                if (state.state != .unavailable) return error.InvalidQueryRecord;
                try state.operation.validate();
                try state.expected.validate();
                try state.authority.validate();
            },
            .kv => |state| {
                if (state.observation.state != .unavailable) return error.InvalidQueryRecord;
                try state.owner.validate();
                try state.expected.validate();
                try state.observation.authority.validate();
            },
        }
    }

    fn policy(self: MissedPin, input: Input, arena: *std.heap.ArenaAllocator) !Input.AdmissionPolicy {
        const member = if (try input.vectorOf(arena)) |vector| blk: {
            if (self.ordinal >= try vector.count(arena)) return error.InvalidQueryRecord;
            break :blk vector.member(self.ordinal);
        } else if (self.ordinal == 0) input else return error.InvalidQueryRecord;
        const original = try member.sourcePolicy(arena);
        const binding = original.grant.binding;
        const valid = switch (self.observation) {
            .table => |o| binding.kv_prefix == null and binding.document == null and
                std.meta.eql(original.authority, o.authority) and missed(binding, o),
            .document => |o| binding.document != null and std.meta.eql(original.authority, o.authority) and
                std.meta.eql(binding.owner, o.operation) and std.meta.eql(binding.expected, o.expected),
            .kv => |o| binding.kv_prefix != null and std.meta.eql(original.authority, o.observation.authority) and
                std.meta.eql(binding.owner, o.owner) and std.meta.eql(binding.expected, o.expected),
        };
        if (!valid) return error.InvalidQueryRecord;
        return input.admissionPolicy(arena);
    }
};

const Head = struct {
    slot: Input.Slot,
    basis: [32]u8,
    schema: [32]u8,
    page_rows: u8,
    pages: u64,
    rows: u64,
    chain: [32]u8,
    phase: Phase,
    missed_pin: ?MissedPin = null,
    failure: ?Failure,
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
        (head.page_rows == 0 and (head.pages != 0 or (head.phase != .cancelled and head.phase != .rejected))) or (head.pages == 0 and (head.rows != 0 or head.phase == .complete or !std.mem.eql(u8, &head.chain, &zero)))) return error.InvalidQueryRecord;
    if ((head.missed_pin != null and head.failure != null) or (head.phase == .rejected) != (head.missed_pin != null or head.failure != null)) return error.InvalidQueryRecord;
    if (head.missed_pin) |pin| {
        if (head.pages != 0 or head.page_rows != 0 or !std.meta.eql(head.basis, zero) or !std.meta.eql(head.schema, zero)) return error.InvalidQueryRecord;
        try pin.validate();
    }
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
    return .{ .slot = input.slot, .basis = basis, .schema = schema, .page_rows = page_rows, .pages = 0, .rows = 0, .chain = zero, .phase = .running, .failure = null };
}

const Evidence = struct {
    commitments: ?Input.Vector.Commitments = null,
    basis: [32]u8,
    connection: c.DirectTableProtocol.Connection,
    guard: p.Authorization.Guard,
    changes: []const Change,
};

fn evidence(input: Input, vector: ?Input.Vector, arena: *std.heap.ArenaAllocator, active: bool) !Evidence {
    if (vector) |sources| {
        const fence = try sources.evidence(arena, active);
        return .{ .commitments = fence.commitments, .basis = fence.basis, .connection = fence.connection, .guard = fence.access.guard, .changes = fence.members };
    }
    const original = try arena.allocator().create(Input.Receipt);
    original.* = try input.receipt(arena);
    const changes = try arena.allocator().alloc(Change, @intFromBool(active));
    if (active) changes[0] = try original.keepActive();
    return .{ .basis = try original.retained.fingerprint(original.grant), .connection = original.grant.binding.connection, .guard = try original.executionGuard(), .changes = changes };
}

const VectorRows = struct {
    query: *q.DirectRelationalQuery,
    buffer: []f.RelationalExecution.Output,
    count: u8 = 0,
    complete: bool = false,

    fn fill(self: *VectorRows, width: u8) !void {
        while (self.count < width and !self.complete) {
            const row = (try self.query.next()) orelse {
                self.complete = true;
                return;
            };
            self.buffer[self.count] = row;
            self.count += 1;
        }
    }

    fn clear(self: *VectorRows) void {
        for (self.buffer[0..self.count]) |*row| row.deinit();
        self.count = 0;
    }

    fn deinit(self: *VectorRows, allocator: std.mem.Allocator) void {
        self.clear();
        allocator.free(self.buffer);
        self.query.deinit();
    }
};

pub const Writer = struct {
    input: Input,
    vector: ?Input.Vector,
    stream: union(enum) { single: *Select, vector: VectorRows },
    sequence: u64 = 0,
    consumed: u64 = 0,
    scratch: std.heap.ArenaAllocator,
    write_scratch: std.heap.ArenaAllocator,
    workspace: []u8,
    output: []u8,
    page_rows: u8,
    previous: [32]u8 = zero,
    finished: bool = false,
    pending: ?struct { changes: []const Change, guard: p.Authorization.Guard, digest: [32]u8, rows: u8, terminal: bool } = null,

    pub fn open(input: Input, request: Select.Request, page_rows: u8) !Writer {
        if (page_rows == 0 or page_rows > q.DirectTableQuery.Batch.max_rows) return error.InvalidQueryBudget;
        const allocator = input.worker.allocator;
        const single = try allocator.create(Select);
        errdefer allocator.destroy(single);
        single.* = try Select.open(input, request, .{});
        errdefer single.deinit();
        return try init(input, null, .{ .single = single }, page_rows);
    }

    pub fn openVector(io: std.Io, directory: std.Io.Dir, spill_name: []const u8, vector: Input.Vector, request: q.DirectRelationalQuery.VectorRequest, page_rows: u8) !Writer {
        if (page_rows == 0 or page_rows > q.DirectTableQuery.Batch.max_rows) return error.InvalidQueryBudget;
        const allocator = vector.first.worker.allocator;
        const query = try q.DirectRelationalQuery.openVector(allocator, io, directory, spill_name, vector, request, null);
        errdefer query.deinit();
        const buffer = try allocator.alloc(f.RelationalExecution.Output, page_rows);
        errdefer allocator.free(buffer);
        return try init(vector.first, vector, .{ .vector = .{ .query = query, .buffer = buffer } }, page_rows);
    }

    fn init(input: Input, vector: ?Input.Vector, stream: @FieldType(Writer, "stream"), page_rows: u8) !Writer {
        const allocator = input.worker.allocator;
        var scratch: std.heap.ArenaAllocator = .init(allocator);
        errdefer scratch.deinit();
        if ((try input.vectorOf(&scratch) != null) != (vector != null)) return error.QueryIdentityMismatch;
        const known = try headOf(input, try load(input, &scratch, null), scratch.allocator());
        const width = if (known) |head| blk: {
            if (head.phase == .cancelled) return error.QueryCancelled;
            if (head.phase == .rejected) return error.QueryRejected;
            if (head.page_rows > page_rows) return error.QueryPageBudget;
            break :blk head.page_rows;
        } else page_rows;
        const workspace = try allocator.alloc(u8, f.LogicalArrow.working_bytes);
        errdefer allocator.free(workspace);
        return .{ .input = input, .vector = vector, .stream = stream, .scratch = scratch, .write_scratch = .init(allocator), .workspace = workspace, .output = try allocator.alloc(u8, f.LogicalArrow.segment_bytes), .page_rows = width };
    }

    /// Prepare is local computation and signed reads. The final KV request
    /// still carries the signed source guard and the input/head revisions.
    pub fn prepare(self: *Writer) !void {
        if (self.finished or self.pending != null) return;
        _ = self.scratch.reset(.retain_capacity);
        const arena = &self.scratch;
        const allocator = arena.allocator();
        const input = self.input;
        const original = try evidence(input, self.vector, arena, true);
        const basis = original.basis;
        var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
        var rows: [q.DirectTableQuery.Batch.max_rows]f.LogicalArrow.Row = undefined;
        var count: u8 = 0;
        var complete = false;
        const schema = switch (self.stream) {
            .single => |select| blk: {
                if (!std.meta.eql(basis, select.fingerprint)) return error.SourceChanged;
                if (select.buffer == null or select.disclosed) try select.fill(self.page_rows);
                const batch = &select.buffer.?;
                count = batch.len;
                complete = batch.complete;
                for (batch.rows[0..count], rows[0..count]) |item, *row| row.* = .{ .cells = item.?.cells };
                break :blk try select.schema(&fields);
            },
            .vector => |*stream| blk: {
                if (!std.meta.eql(basis, stream.query.tables.vector.?.basis)) return error.SourceChanged;
                try stream.fill(self.page_rows);
                count = stream.count;
                complete = stream.complete;
                for (stream.buffer[0..count], rows[0..count]) |*item, *row| row.* = .{ .cells = item.cells[0..item.len] };
                break :blk try stream.query.schema(&fields);
            },
        };
        const bytes = try f.LogicalArrow.encode(schema, rows[0..count], self.workspace, self.output);
        const fingerprint = try schema.fingerprint();
        const page: Page = .{ .index = self.sequence, .first = self.consumed, .rows = count, .terminal = complete, .previous = self.previous, .bytes = c.storage.LogBatch.content(bytes) };
        const total = try std.math.add(u64, self.consumed, count);
        const digest = try page.digest(input.slot, basis, fingerprint);
        const head_row = try load(input, arena, null);
        const page_row = try load(input, arena, page.index);
        var head = (try headOf(input, head_row, allocator)) orelse start(input, basis, fingerprint, self.page_rows);
        if (head.phase == .cancelled) return error.QueryCancelled;
        if (head.phase == .rejected) return error.QueryRejected;
        if (head.page_rows != self.page_rows) return error.QueryIdentityMismatch;
        if (!std.mem.eql(u8, &head.basis, &basis) or !std.mem.eql(u8, &head.schema, &fingerprint)) return error.SourceChanged;
        const encoded = try p.Json.valueAllocBounded(allocator, Record{ .page = page, .payload = try .encode(allocator, bytes) }, max_record);
        var changes: []const Change = &.{};
        if (page.index < head.pages) {
            if (!std.mem.eql(u8, page_row.bytes orelse return error.IncompleteQueryResult, encoded) or
                (page.terminal and (page.index + 1 != head.pages or head.phase != .complete or head.rows != total or !std.mem.eql(u8, &digest, &head.chain)))) return error.QueryIdentityMismatch;
        } else {
            if (page.index != head.pages or head.phase != .running or head.rows != page.first or !std.mem.eql(u8, &head.chain, &self.previous) or page_row.bytes != null) return error.IncompleteQueryResult;
            head.pages += 1;
            head.rows = total;
            head.chain = digest;
            head.phase = if (page.terminal) .complete else .running;
            const head_key = try allocator.create([32]u8);
            head_key.* = try key(input.slot, null);
            const page_key = try allocator.create([32]u8);
            page_key.* = try key(input.slot, page.index);
            const members = original.changes;
            const owned = try allocator.alloc(Change, members.len + 2);
            @memcpy(owned[0..members.len], members);
            owned[members.len] = head_row.put(head_key, try p.Json.valueAllocBounded(allocator, head, 8192));
            owned[members.len + 1] = page_row.put(page_key, encoded);
            changes = owned;
        }
        self.pending = .{ .changes = changes, .guard = original.guard, .digest = digest, .rows = page.rows, .terminal = page.terminal };
    }

    pub fn commit(self: *Writer) !bool {
        if (self.finished) return true;
        const candidate = self.pending orelse return error.QueryBatchUnavailable;
        const input = self.input;
        if (candidate.changes.len != 0) {
            _ = self.write_scratch.reset(.retain_capacity);
            KV.commitGuardedBinaryRows(&self.write_scratch, input.worker, input.slot.store, domain, candidate.changes, candidate.guard) catch |err| {
                // Failure of an attempted write says nothing about completion.
                // A positively observed cancellation at or before this page
                // rules out its publication. Otherwise preserve the original.
                if (!mayNeedOriginal(err)) return err;
                const known = load(input, &self.write_scratch, null) catch return err;
                const head = (try headOf(input, known, self.write_scratch.allocator())) orelse return err;
                if (head.phase == .cancelled and head.pages <= self.sequence) return error.QueryCancelled;
                return err;
            };
        }
        self.consumed += candidate.rows;
        self.sequence += 1;
        switch (self.stream) {
            .single => |select| select.disclosed = true,
            .vector => |*stream| stream.clear(),
        }
        self.previous = candidate.digest;
        self.finished = candidate.terminal;
        self.pending = null;
        return self.finished;
    }

    pub fn deinit(self: *Writer) void {
        const allocator = self.input.worker.allocator;
        allocator.free(self.workspace);
        allocator.free(self.output);
        switch (self.stream) {
            .single => |select| {
                select.deinit();
                allocator.destroy(select);
            },
            .vector => |*stream| stream.deinit(allocator),
        }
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
    const vector = try input.vectorOf(arena);
    const members: []const Change = if (vector) |sources| try sources.prepareClose(arena) else if (closing.change) |*change| @as(*const [1]Change, change)[0..] else &.{};
    const changes = try arena.allocator().alloc(Change, members.len + 1);
    changes[0] = put;
    @memcpy(changes[1..], members);
    KV.commitGuardedBinaryRows(arena, input.worker, input.slot.store, domain, changes, access.guard) catch |err| {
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

/// Commit a deterministic failure against the original program, budgets and
/// signed input cuts. A rejected head keeps its buffered pages private.
pub fn rejectExecution(input: Input, arena: *std.heap.ArenaAllocator, failure: Failure) !Phase {
    const row = try load(input, arena, null);
    const prior = try headOf(input, row, arena.allocator());
    if (prior) |head| if (head.phase != .running) return head.phase;
    const original = try evidence(input, try input.vectorOf(arena), arena, true);
    var head = prior orelse start(input, original.basis, zero, 0);
    if (!std.meta.eql(head.basis, original.basis)) return error.SourceChanged;
    head.phase = .rejected;
    head.failure = failure;
    const head_key = try key(input.slot, null);
    const changes = try arena.allocator().alloc(Change, original.changes.len + 1);
    @memcpy(changes[0..original.changes.len], original.changes);
    changes[original.changes.len] = row.put(&head_key, try p.Json.valueAllocBounded(arena.allocator(), head, 8192));
    try KV.commitGuardedBinaryRows(arena, input.worker, input.slot.store, domain, changes, original.guard);
    return .rejected;
}

/// A failed transport or pin attempt cannot decide the job. Inspect the
/// original pin under its signed grant. An absent handle plus an irreversible
/// change is a witness that even a delayed copy can no longer acquire the cut.
pub fn rejectMissedPin(input: Input, vector: ?Input.Vector, ordinal: usize, arena: *std.heap.ArenaAllocator) !?Phase {
    const member = if (vector) |v| blk: {
        if (ordinal >= try v.count(arena)) return error.InvalidQueryRecord;
        break :blk v.member(ordinal);
    } else if (ordinal == 0) input else return error.InvalidQueryRecord;
    const closing = try member.prepareClose(arena);
    if (closing.phase != .acquiring or closing.retained != null or closing.change == null) return null;
    const grant = closing.grant;
    const binding = grant.binding;
    if (binding.copied_from != null or binding.retention != .snapshot) return null;
    const client = try q.DirectTableRetention.delegatedClient(member.worker, grant);
    const observation: @FieldType(MissedPin, "observation") = if (closing.document) |acquisition| doc: {
        const response = try q.DirectDocumentRetention.call(client, .{ .read_eligibility = .{ .work = acquisition.work(), .expected = binding.expected } });
        defer response.deinit();
        const observed = response.value.result.document_data.read_eligibility;
        if (observed.state != .unavailable) return null;
        break :doc .{ .document = observed };
    } else relational: {
        const response = try client.call(q.DirectTableRetention.statusAction(grant));
        defer response.deinit();
        if (binding.kv_prefix != null) {
            const observed = response.value.result.kv.hold;
            if (observed.state != .unavailable) return null;
            break :relational .{ .kv = .{ .owner = binding.owner, .expected = binding.expected, .observation = observed } };
        }
        const observed = response.value.result.pin_state;
        if (!missed(binding, observed)) return null;
        break :relational .{ .table = observed };
    };
    const witness: MissedPin = .{ .ordinal = @intCast(ordinal), .observation = observation };
    const policy = try witness.policy(input, arena);
    const changes = if (vector) |v| try v.prepareClose(arena) else @as(*const [1]Change, &(closing.change.?))[0..];
    return recordMissed(input, arena, witness, policy.guard, changes);
}

fn recordMissed(input: Input, arena: *std.heap.ArenaAllocator, witness: MissedPin, guard: p.Authorization.Guard, closing: []const Change) !?Phase {
    const row = try load(input, arena, null);
    if (try headOf(input, row, arena.allocator())) |head| return if (head.phase == .running) null else head.phase;
    if (closing.len == 0) return null;
    var head = start(input, zero, zero, 0);
    head.phase = .rejected;
    head.missed_pin = witness;
    const head_key = try key(input.slot, null);
    const changes = try arena.allocator().alloc(Change, closing.len + 1);
    changes[0] = row.put(&head_key, try p.Json.valueAllocBounded(arena.allocator(), head, 8192));
    @memcpy(changes[1..], closing);
    try KV.commitGuardedBinaryRows(arena, input.worker, input.slot.store, domain, changes, guard);
    return .rejected;
}

fn missed(binding: c.DirectReadDelegation.Binding, observed: c.DirectTableProtocol.PinState) bool {
    return observed.handle == null and !observed.released and
        observed.position.partition == binding.expected.partition and
        std.meta.eql(observed.interpretation.object, binding.interpretation.object) and
        (observed.retired or observed.interpretation.revision > binding.interpretation.revision or
            (binding.selection == .exact and observed.position.next_lsn > binding.expected.next_lsn));
}

pub const Reader = struct {
    input: Input,
    scratch: std.heap.ArenaAllocator,
    workspace: []u8,
    cursor: Access.Cursor = .{},

    pub const Batch = struct { commitments: ?Input.Vector.Commitments = null, arrow: []const u8, rows: u8, total: ?u64, basis: [32]u8, schema: [32]u8 };

    pub fn init(input: Input) !Reader {
        const allocator = input.worker.allocator;
        return .{ .input = input, .scratch = .init(allocator), .workspace = try allocator.alloc(u8, f.LogicalArrow.working_bytes) };
    }

    /// Supply an empty reader for a new traversal. Every call authenticates
    /// before exposing progress and again after buffering raw result bytes.
    pub fn next(self: *Reader, viewer: c.DirectTableClient, output: std.mem.Allocator) !Batch {
        _ = self.scratch.reset(.retain_capacity);
        const head = try self.loadHead();
        const required = try self.requirements(head);
        const access = try Access.readGuard(viewer, self.input.slot, self.cursor, required.guard);
        return self.nextSigned(access, output);
    }

    fn loadHead(self: *Reader) !?Head {
        const row = try load(self.input, &self.scratch, null);
        return headOf(self.input, row, self.scratch.allocator());
    }

    fn requirements(self: *Reader, head: ?Head) !Evidence {
        const input = self.input;
        if (head == null or head.?.phase == .cancelled) {
            const policy = try input.admissionPolicy(&self.scratch);
            return .{ .connection = policy.connection, .guard = policy.guard, .basis = zero, .changes = &.{} };
        }
        if (head) |found| if (found.missed_pin) |observed| {
            const policy = try observed.policy(input, &self.scratch);
            return .{ .connection = policy.connection, .guard = policy.guard, .basis = zero, .changes = &.{} };
        };
        const original = try evidence(input, try input.vectorOf(&self.scratch), &self.scratch, false);
        if (head) |found| if (!std.meta.eql(found.basis, original.basis)) return error.SourceChanged;
        return original;
    }

    const Authorized = struct { head: ?Head, commitments: ?Input.Vector.Commitments };
    fn authorizedHead(self: *Reader, access: Access, action: Access.Action) !Authorized {
        try access.check(self.input.worker.authority, self.input.slot, action);
        _ = self.scratch.reset(.retain_capacity);
        const head = try self.loadHead();
        const original = try self.requirements(head);
        var guard = original.guard;
        guard.subject = access.guard.subject;
        try access.require(original.connection, guard);
        return .{ .head = head, .commitments = original.commitments };
    }

    pub const Status = struct { phase: Phase, failure: ?Failure };

    pub fn inspectSigned(self: *Reader, access: Access) !Status {
        const head = (try self.authorizedHead(access, .status)).head;
        try access.check(self.input.worker.authority, self.input.slot, .status);
        return if (head) |found| .{ .phase = found.phase, .failure = found.failure } else .{ .phase = .running, .failure = null };
    }
    pub fn statusSigned(self: *Reader, access: Access) !Phase {
        return (try self.inspectSigned(access)).phase;
    }

    pub fn nextSigned(self: *Reader, access: Access, output: std.mem.Allocator) !Batch {
        const input = self.input;
        const action: Access.Action = .{ .read = self.cursor };
        const arena = &self.scratch;
        const authorized = try self.authorizedHead(access, action);
        const found = authorized.head;
        if (found == null or found.?.phase != .complete) {
            try access.check(input.worker.authority, input.slot, action);
            return switch (if (found) |head| head.phase else Phase.running) {
                .running => error.IncompleteQueryResult,
                .cancelled => error.QueryCancelled,
                .rejected => error.QueryRejected,
                .complete => unreachable,
            };
        }
        const head = found.?;
        const source: Access.Source = .{ .basis = head.basis, .schema = head.schema };
        if (self.cursor.source) |expected| if (!std.meta.eql(expected, source)) return error.QueryIdentityMismatch;
        if (self.cursor.done) {
            if (self.cursor.index != head.pages or self.cursor.rows != head.rows or !std.mem.eql(u8, &self.cursor.previous, &head.chain)) return error.IncompleteQueryResult;
            try access.check(input.worker.authority, input.slot, action);
            return .{ .commitments = authorized.commitments, .arrow = &.{}, .rows = 0, .total = head.rows, .basis = head.basis, .schema = head.schema };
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
        return .{ .commitments = authorized.commitments, .arrow = result, .rows = page.rows, .total = if (self.cursor.done) self.cursor.rows else null, .basis = head.basis, .schema = head.schema };
    }

    pub fn deinit(self: *Reader) void {
        self.input.worker.allocator.free(self.workspace);
        self.scratch.deinit();
        self.* = undefined;
    }
};

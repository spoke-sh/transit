//! One retained Table input in a worker-owned, declared BINARY KV. A host
//! commits eligibility before acquiring the pin, and closing before releasing
//! it. The input receipt carries no authorization to disclose query results.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const d = q.protocol.DataLifecycle;
const KV = c.DirectKVClient;
const Remote = q.DirectTableRetention;
const Document = q.DirectDocumentRetention;
const Grant = c.DirectReadDelegation;
const Input = @This();
const max_record_bytes = 8192;

pub const Slot = struct {
    definition: q.protocol.Growth.Definition,
    store: d.Definition,
    /// Null selects an explicitly supplied request. A resumable upload names
    /// its original requester-owned KV as part of the signed purpose.
    upload: ?d.Definition,
    job: d.Operation,
    source: u32,
    request: d.Content,

    pub fn purpose(self: Slot) ![32]u8 {
        if (self.definition != q.protocol.Growth.current_definition) return error.IncompatibleDefinition;
        try self.store.validate();
        if (self.upload) |upload| {
            try upload.validate();
            if (!std.meta.eql(upload.object.scope, self.store.object.scope) or upload.object.branch != self.store.object.branch or
                std.meta.eql(upload.object, self.store.object)) return error.QueryIdentityMismatch;
        }
        try self.job.validate();
        try self.request.validate();
        if (!std.meta.eql(self.job.scope, self.store.object.scope)) return error.QueryIdentityMismatch;
        return q.protocol.Json.hashBounded("transit.query.retained-table.input.v1", self, max_record_bytes);
    }

    fn key(self: Slot) ![32]u8 {
        return q.protocol.Json.hashBounded("transit.query.retained-table.slot.v1", .{ self.store, self.job, self.source }, max_record_bytes);
    }
};

pub const Phase = enum { acquiring, pinned, closing, closed };
pub const Source = union(enum) {
    relational: Remote.Retained,
    document: Document.Retained,

    pub fn fingerprint(self: Source, grant: Grant) ![32]u8 {
        return switch (self) {
            .relational => |r| if (grant.binding.document == null) (try r.basis(grant)).fingerprint() else error.InvalidQueryRecord,
            .document => |r| r.fingerprint(grant),
        };
    }

    pub fn guard(self: Source, grant: Grant, subject: q.protocol.Authorization.Subject) !q.protocol.Authorization.Guard {
        return switch (self) {
            .relational => |r| r.authority.readGuard(subject, if (grant.binding.kv_prefix == null) .table else .kv),
            .document => |r| r.authority.readGuard(subject, .document),
        };
    }
};

const State = struct {
    slot: Slot,
    grant: Grant,
    document: ?Document.Acquisition = null,
    phase: Phase,
    retained: ?Source = null,
    cleanup: ?Grant.Closure = null,

    fn validate(self: State, allocator: std.mem.Allocator, slot: Slot) !void {
        if (!std.meta.eql(self.slot, slot) or !std.meta.eql(self.grant.binding.purpose, try slot.purpose()) or
            self.grant.binding.connection.principal != slot.job.principal or
            !std.meta.eql(slot.job.scope, self.grant.binding.connection.scope) or
            self.grant.binding.connection.branch != slot.store.object.branch or self.grant.binding.retention != .snapshot) return error.QueryIdentityMismatch;
        try self.grant.validate(allocator);
        if ((self.phase == .acquiring and self.retained != null) or (self.phase == .pinned and self.retained == null) or
            (self.cleanup != null and self.phase != .closing and self.phase != .closed)) return error.InvalidQueryRecord;
        if ((self.document != null) != (self.grant.binding.document != null)) return error.InvalidQueryRecord;
        if (self.document) |acquisition| try acquisition.require(self.grant);
        if (self.retained) |retained| _ = try retained.fingerprint(self.grant);
        if (self.cleanup) |cleanup| _ = try cleanup.proof(self.grant, allocator);
    }
};
const Loaded = struct { row: KV.BinaryRow, state: State };

slot: Slot,
worker: c.DirectTableClient,

fn ownerKey(grant: Grant) ![32]u8 {
    return q.protocol.Json.hashBounded("transit.query.retained-table.pin-owner.v1", grant.binding.owner, max_record_bytes);
}

fn requireWorker(self: Input, grant: Grant) !c.DirectTableClient {
    try self.worker.connection.object(self.slot.store.object);
    return Remote.delegatedClient(self.worker, grant);
}

fn checkCurrent(client: c.DirectTableClient, grant: Grant, document: ?Document.Acquisition) !void {
    const status = if (document) |r| try Document.call(client, .{ .original = r.work() }) else try client.call(Remote.statusAction(grant));
    defer status.deinit();
}

/// A permanent pin-owner claim and the original signed acquisition are one KV
/// decision. Exact repeats return the original phase, including terminal closure.
pub fn prepare(self: Input, arena: *std.heap.ArenaAllocator, grant: Grant) !Phase {
    return self.prepareSource(arena, grant, null);
}

pub fn prepareSource(self: Input, arena: *std.heap.ArenaAllocator, grant: Grant, document: ?Document.Acquisition) !Phase {
    const state: State = .{ .slot = self.slot, .grant = grant, .document = document, .phase = .acquiring };
    try state.validate(arena.allocator(), self.slot);
    const client = try self.requireWorker(grant);
    try checkCurrent(client, grant, document);
    if (try self.load(arena)) |known| {
        if (!std.meta.eql(known.state.grant, grant)) return error.QueryNamespaceInUse;
        return known.state.phase;
    }
    const allocator = arena.allocator();
    const key = try self.slot.key();
    const claim_key = try ownerKey(grant);
    const claim = try KV.readBinaryRow(arena, self.worker, self.slot.store, &claim_key);
    if (claim.bytes != null) return error.QueryNamespaceInUse;
    const identity = try q.protocol.Json.valueAllocBounded(allocator, .{ self.slot, grant.binding.owner }, max_record_bytes);
    const encoded = try q.protocol.Json.valueAllocBounded(allocator, state, max_record_bytes);
    const empty: KV.BinaryRow = .{ .bytes = null, .revision = null };
    try KV.commitBinaryRows(arena, self.worker, self.slot.store, "transit.query.retained-table.write.v1", &.{ empty.put(&key, encoded), claim.put(&claim_key, identity) });
    return .acquiring;
}

fn load(self: Input, arena: *std.heap.ArenaAllocator) !?Loaded {
    _ = try self.slot.purpose();
    const row = try KV.readBinaryRow(arena, self.worker, self.slot.store, &try self.slot.key());
    const bytes = row.bytes orelse return null;
    if (bytes.len > max_record_bytes) return error.InvalidQueryRecord;
    const allocator = arena.allocator();
    const state = (try q.protocol.Json.parseFromSliceOwned(State, allocator, bytes)).value;
    try state.validate(allocator, self.slot);
    _ = try self.requireWorker(state.grant);
    const claim = try KV.readBinaryRow(arena, self.worker, self.slot.store, &try ownerKey(state.grant));
    if (!std.mem.eql(u8, claim.bytes orelse return error.InvalidQueryRecord, try q.protocol.Json.valueAllocBounded(allocator, .{ self.slot, state.grant.binding.owner }, max_record_bytes))) return error.QueryNamespaceInUse;
    return .{ .row = row, .state = state };
}

/// Service inspection performs only current signed reads of the original.
pub fn inspect(self: Input, arena: *std.heap.ArenaAllocator) !?Phase {
    return if (try self.load(arena)) |loaded| loaded.state.phase else null;
}

pub fn admission(self: Input, arena: *std.heap.ArenaAllocator) !Grant {
    return (try self.require(arena)).state.grant;
}

pub fn requireAdmission(self: Input, arena: *std.heap.ArenaAllocator, grant: Grant) !void {
    if (!std.meta.eql(try self.admission(arena), grant)) return error.QueryIdentityMismatch;
}

fn require(self: Input, arena: *std.heap.ArenaAllocator) !Loaded {
    return (try self.load(arena)) orelse error.QueryNotFound;
}

fn save(self: Input, arena: *std.heap.ArenaAllocator, prior: Loaded, state: State) !void {
    try state.validate(arena.allocator(), self.slot);
    const key = try self.slot.key();
    const value = try q.protocol.Json.valueAllocBounded(arena.allocator(), state, max_record_bytes);
    try KV.commitBinaryRows(arena, self.worker, self.slot.store, "transit.query.retained-table.write.v1", &.{prior.row.put(&key, value)});
}

/// A stale worker can repeat the exact acquisition after reply loss. Its
/// revision-conditional write cannot undo a concurrent closing decision.
pub fn acquire(self: Input, arena: *std.heap.ArenaAllocator) !c.DirectTableReader.Basis {
    const active = try self.acquireSource(arena);
    if (active.source != .relational) return error.InvalidQueryRequest;
    return active.source.relational.basis(active.grant);
}

pub fn acquireSource(self: Input, arena: *std.heap.ArenaAllocator) !struct { source: Source, grant: Grant } {
    const prior = try self.require(arena);
    var state = prior.state;
    if (state.phase == .closing or state.phase == .closed) return error.QueryClosed;
    const remote: Remote = .{ .client = self.worker };
    const actual: Source = if (state.document) |r| .{ .document = try Document.pin(try self.requireWorker(state.grant), r) } else .{ .relational = try remote.pin(state.grant) };
    if (state.retained) |known| {
        if (!std.meta.eql(known, actual)) return error.SourceChanged;
    } else {
        state.phase = .pinned;
        state.retained = actual;
        try self.save(arena, prior, state);
    }
    return .{ .source = actual, .grant = state.grant };
}

/// Reopen only a committed active acquisition, preserving its original caller
/// and exact source. This check also fences a cursor buffered before closure.
pub fn pinned(self: Input, arena: *std.heap.ArenaAllocator) !struct { client: c.DirectTableClient, basis: c.DirectTableReader.Basis } {
    const active = try self.activeSource(arena);
    if (active.source != .relational) return error.InvalidQueryRequest;
    return .{ .client = active.client, .basis = try active.source.relational.basis(active.client.delegation.?) };
}

pub fn activeSource(self: Input, arena: *std.heap.ArenaAllocator) !struct { client: c.DirectTableClient, source: Source } {
    const loaded = try self.require(arena);
    if (loaded.state.phase == .acquiring) return error.IncompleteSource;
    if (loaded.state.phase != .pinned) return error.QueryClosed;
    return .{
        .client = try self.requireWorker(loaded.state.grant),
        .source = loaded.state.retained.?,
    };
}

pub const Receipt = struct {
    grant: Grant,
    retained: Source,
    phase: Phase,
    key: [32]u8,
    row: KV.BinaryRow,

    /// The result write repeats this exact revision alongside its own changes.
    /// A concurrent closure must win or lose the same KV partition decision.
    pub fn keepActive(self: *const Receipt) !c.storage.KVPartition.Change {
        if (self.phase != .pinned) return error.QueryClosed;
        return self.row.put(&self.key, self.row.bytes orelse return error.InvalidQueryRecord);
    }

    pub fn executionGuard(self: Receipt) !q.protocol.Authorization.Guard {
        return self.retained.guard(self.grant, .{ .signed = self.grant.proof });
    }
};

pub fn receipt(self: Input, arena: *std.heap.ArenaAllocator) !Receipt {
    const loaded = try self.require(arena);
    return .{ .grant = loaded.state.grant, .retained = loaded.state.retained orelse return error.IncompleteSource, .phase = loaded.state.phase, .key = try self.slot.key(), .row = loaded.row };
}

pub const Closing = struct {
    grant: Grant,
    retained: ?Source,
    phase: Phase,
    change: ?c.storage.KVPartition.Change = null,
};

/// Freeze the closing revision for a combined cancellation and job decision.
/// Keys and bytes in the mutation belong to the caller's arena.
pub fn prepareClose(self: Input, arena: *std.heap.ArenaAllocator) !Closing {
    const prior = try self.require(arena);
    var state = prior.state;
    var result: Closing = .{ .grant = state.grant, .retained = state.retained, .phase = state.phase };
    if (state.phase != .closed and state.phase != .closing) {
        state.phase = .closing;
        try state.validate(arena.allocator(), self.slot);
        const key = try arena.allocator().create([32]u8);
        key.* = try self.slot.key();
        result.change = prior.row.put(key, try q.protocol.Json.valueAllocBounded(arena.allocator(), state, max_record_bytes));
    }
    return result;
}

pub fn beginClose(self: Input, arena: *std.heap.ArenaAllocator) !Phase {
    const closing = try self.prepareClose(arena);
    if (closing.change) |change| {
        try KV.commitBinaryRows(arena, self.worker, self.slot.store, "transit.query.retained-table.write.v1", &.{change});
        return .closing;
    }
    return closing.phase;
}

/// After credential rotation a fresh closure proof can settle only this original.
pub fn authorizeCleanup(self: Input, arena: *std.heap.ArenaAllocator, authorization: Grant.Closure) !void {
    const prior = try self.require(arena);
    var state = prior.state;
    if (state.phase == .closed) return;
    if (state.phase != .closing) return error.QueryActive;
    var client = try self.requireWorker(state.grant);
    client.closure = authorization;
    try checkCurrent(client, state.grant, state.document);
    if (state.cleanup) |saved| {
        if (std.meta.eql(saved, authorization)) return;
        if (authorization.credential_epoch <= saved.credential_epoch) return error.QueryDenied;
    }
    state.cleanup = authorization;
    try self.save(arena, prior, state);
}

pub fn settle(self: Input, arena: *std.heap.ArenaAllocator) !void {
    const prior = try self.require(arena);
    var state = prior.state;
    if (state.phase == .closed) return;
    if (state.phase != .closing) return error.QueryActive;
    if (state.document) |document| {
        var client = try self.requireWorker(state.grant);
        client.closure = state.cleanup;
        try Document.close(client, state.grant, document, if (state.retained) |value| value.document else null);
    } else {
        const handle = if (state.retained) |value| value.relational.handle else null;
        const remote: Remote = .{ .client = self.worker };
        if (state.cleanup) |authorization| try remote.closeAuthorized(state.grant, authorization, handle) else try remote.close(state.grant, handle);
    }
    state.phase = .closed;
    try self.save(arena, prior, state);
}

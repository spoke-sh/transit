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

    pub const Selection = struct {
        source: d.Definition,
        position: d.Position,
        executor: u64,
        pin: d.Operation,
        document_release: ?u64 = null,
    };

    /// Bind the exact observed cut and the statement's full source selection.
    /// Recovery reuses this signature, including the caller's credential epoch.
    pub fn admitSelect(self: Slot, caller: c.DirectTableClient, statement: q.RetainedTableSelect.Request, selection: Selection) !Grant {
        try caller.connection.owner(self.job);
        try caller.connection.owner(selection.pin);
        try caller.connection.object(selection.source.object);
        if (statement.vector != null or caller.transaction != null or std.meta.eql(self.job, selection.pin) or
            (statement.document != null) != (selection.document_release != null) or
            !std.meta.eql(self.request, try statement.commitment(caller.allocator))) return error.QueryIdentityMismatch;
        const document: ?Grant.DocumentGrant = if (statement.document) |doc| bound: {
            const work = doc.acquisition.work();
            const release = selection.document_release.?;
            if (!std.meta.eql(work.identity(), selection.pin) or !std.meta.eql(work.target().interpretation, selection.source) or release == self.job.operation) return error.QueryIdentityMismatch;
            break :bound try Grant.DocumentGrant.init(work, release);
        } else null;
        return Grant.prepare(caller, .{ .definition = self.definition, .connection = caller.connection, .executor = selection.executor, .interpretation = selection.source, .expected = selection.position, .owner = selection.pin, .retention = .snapshot, .purpose = try self.purpose(), .document = document, .kv_prefix = if (statement.prefix) |prefix| try c.DirectKV.Prefix.signedPrefix(prefix) else null });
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
    authority: c.DirectReadAuthority,
    grant: Grant,
    document: ?Document.Acquisition = null,
    phase: Phase,
    retained: ?Source = null,
    cleanup: ?Grant.Closure = null,

    fn validate(self: State, allocator: std.mem.Allocator, slot: Slot) !void {
        if (!std.meta.eql(self.slot, slot)) return error.QueryIdentityMismatch;
        try (Admission{ .grant = self.grant, .document = self.document }).validate(allocator, slot);
        try self.authority.validate();
        if ((self.phase == .acquiring and self.retained != null) or (self.phase == .pinned and self.retained == null) or
            (self.cleanup != null and self.phase != .closing and self.phase != .closed)) return error.InvalidQueryRecord;
        if (self.retained) |retained| {
            _ = try retained.fingerprint(self.grant);
            const authority = switch (retained) {
                inline else => |source| source.authority,
            };
            if (!std.meta.eql(authority, self.authority)) return error.QueryIdentityMismatch;
        }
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
    const original: Admission = .{ .grant = grant, .document = document };
    const state = try self.validateAdmission(arena, original);
    if (try self.load(arena)) |known| {
        if (!std.meta.eql(known.state.grant, grant) or !std.meta.eql(known.state.document, document)) return error.QueryNamespaceInUse;
        return known.state.phase;
    }
    const changes = try self.admissionChanges(arena, state);
    try KV.commitBinaryRows(arena, self.worker, self.slot.store, "transit.query.retained-table.write.v1", &changes);
    return .acquiring;
}

pub const Admission = struct {
    grant: Grant,
    document: ?Document.Acquisition = null,

    fn validate(self: Admission, allocator: std.mem.Allocator, slot: Slot) !void {
        if (!std.meta.eql(self.grant.binding.purpose, try slot.purpose()) or
            self.grant.binding.connection.principal != slot.job.principal or
            !std.meta.eql(slot.job.scope, self.grant.binding.connection.scope) or
            self.grant.binding.connection.branch != slot.store.object.branch or self.grant.binding.retention != .snapshot) return error.QueryIdentityMismatch;
        try self.grant.validate(allocator);
        if ((self.document != null) != (self.grant.binding.document != null)) return error.InvalidQueryRecord;
        if (self.document) |acquisition| try acquisition.require(self.grant);
    }
};

fn validateAdmission(self: Input, arena: *std.heap.ArenaAllocator, original: Admission) !State {
    const grant = original.grant;
    try original.validate(arena.allocator(), self.slot);
    const client = try self.requireWorker(grant);
    const authority = if (original.document) |document| doc: {
        const reply = try Document.call(client, .{ .read_eligibility = .{ .work = document.work(), .expected = grant.binding.expected } });
        defer reply.deinit();
        break :doc reply.value.result.document_data.read_eligibility.authority;
    } else relational: {
        const reply = try client.call(Remote.statusAction(grant));
        defer reply.deinit();
        break :relational if (grant.binding.kv_prefix != null) reply.value.result.kv.hold.authority else reply.value.result.pin_state.authority;
    };
    try authority.validate();
    return .{ .slot = self.slot, .authority = authority, .grant = grant, .document = original.document, .phase = .acquiring };
}

const Change = c.storage.KVPartition.Change;
fn admissionChanges(self: Input, arena: *std.heap.ArenaAllocator, state: State) ![2]Change {
    const allocator = arena.allocator();
    const keys = try allocator.create([2][32]u8);
    keys.* = .{ try self.slot.key(), try ownerKey(state.grant) };
    const claim = try KV.readBinaryRow(arena, self.worker, self.slot.store, &keys[1]);
    if (claim.bytes != null) return error.QueryNamespaceInUse;
    const identity = try q.protocol.Json.valueAllocBounded(allocator, .{ self.slot, state.grant.binding.owner }, max_record_bytes);
    const encoded = try q.protocol.Json.valueAllocBounded(allocator, state, max_record_bytes);
    const empty: KV.BinaryRow = .{ .bytes = null, .revision = null };
    return .{ empty.put(&keys[0], encoded), claim.put(&keys[1], identity) };
}

pub fn vectorOf(self: Input, arena: *std.heap.ArenaAllocator) !?Vector {
    var first = self;
    first.slot.source = 0;
    const vector: Vector = .{ .first = first };
    const row = try KV.readBinaryRow(arena, first.worker, first.slot.store, &try vector.key());
    const bytes = row.bytes orelse return null;
    const manifest = try vector.manifestOf(arena, bytes);
    if (self.slot.source != 0 or manifest.count < 2) return error.QueryIdentityMismatch;
    return vector;
}

/// Record every signed acquisition and permanent pin owner before permitting
/// the first remote pin. Source ordinals follow the bound plan's order. A
/// replacement reads the vector's length and resumes the same individual slots.
pub const Vector = struct {
    first: Input,

    const max_sources = q.fuze.Relational.max_sources;
    const Manifest = struct { first: Slot, count: u32, access: Access };

    pub const Access = struct {
        guard: q.protocol.Authorization.Guard,
        signature: [64]u8,

        fn query(connection: c.DirectTableProtocol.Connection, guard: q.protocol.Authorization.Guard) q.protocol.Growth.Query {
            return .{ .realm = connection.scope.realm, .principal = connection.principal, .kind = .{ .authorization = .{ .role = connection.role, .kind = .{ .check = guard } } } };
        }

        pub fn sign(client: c.DirectTableClient, guard: q.protocol.Authorization.Guard) !Access {
            try guard.validate();
            if (client.delegation != null or client.borrow != null or client.closure != null or client.transaction != null or guard.subject != .signed) return error.QueryDenied;
            const claim = guard.subject.signed.claim;
            if (claim.realm != client.connection.scope.realm or claim.principal != client.connection.principal or
                claim.role != client.connection.role or claim.audience != client.connection.audience) return error.QueryDenied;
            return .{ .guard = guard, .signature = (try q.protocol.Growth.signQuery(query(client.connection, guard), client.key)).signature };
        }

        pub fn check(self: Access, transport: *c.client.Client, connection: c.DirectTableProtocol.Connection) !void {
            const result = try transport.querySigned(.{ .query = query(connection, self.guard), .signature = self.signature });
            if (result.realm != connection.scope.realm or result.body != .authorization or result.body.authorization.body != .check or
                !self.guard.subject.matches(result.body.authorization.body.check)) return error.QueryDenied;
        }
    };

    fn key(self: Vector) ![32]u8 {
        if (self.first.slot.source != 0) return error.InvalidRelationalSources;
        _ = try self.first.slot.purpose();
        return q.protocol.Json.hashBounded("transit.query.retained-vector.v1", .{ self.first.slot.store, self.first.slot.job }, max_record_bytes);
    }

    pub fn member(self: Vector, ordinal: usize) Input {
        var input = self.first;
        input.slot.source = @intCast(ordinal);
        return input;
    }

    fn manifestOf(self: Vector, arena: *std.heap.ArenaAllocator, bytes: []const u8) !Manifest {
        if (bytes.len > max_record_bytes) return error.InvalidQueryRecord;
        const manifest = (try q.protocol.Json.parseFromSliceOwned(Manifest, arena.allocator(), bytes)).value;
        if (!std.meta.eql(manifest.first, self.first.slot)) return error.QueryIdentityMismatch;
        if (manifest.count < 2 or manifest.count > max_sources) return error.InvalidQueryRecord;
        try manifest.access.guard.validate();
        return manifest;
    }

    fn manifestRow(self: Vector, arena: *std.heap.ArenaAllocator) !Manifest {
        const row = try KV.readBinaryRow(arena, self.first.worker, self.first.slot.store, &try self.key());
        return self.manifestOf(arena, row.bytes orelse return error.QueryNotFound);
    }

    pub fn originalAccess(self: Vector, arena: *std.heap.ArenaAllocator) !Access {
        return (try self.manifestRow(arena)).access;
    }

    pub fn count(self: Vector, arena: *std.heap.ArenaAllocator) !usize {
        return (try self.manifestRow(arena)).count;
    }

    pub fn prepare(self: Vector, arena: *std.heap.ArenaAllocator, originals: []const Admission, access: Access) !void {
        if (originals.len < 2 or originals.len > max_sources) return error.InvalidRelationalSources;
        const key_bytes = try self.key();
        const first = self.first;
        const manifest = try KV.readBinaryRow(arena, first.worker, first.slot.store, &key_bytes);
        if (manifest.bytes) |bytes| {
            const previous = try self.manifestOf(arena, bytes);
            if (originals.len != previous.count or !std.meta.eql(previous.access, access)) return error.QueryIdentityMismatch;
            for (originals, 0..) |original, i| {
                const known = (try self.member(i).require(arena)).state;
                if (!std.meta.eql(known.grant, original.grant) or !std.meta.eql(known.document, original.document)) return error.QueryIdentityMismatch;
            }
            return;
        }
        if (access.guard.subject != .signed or !std.meta.eql(access.guard.subject.signed, originals[0].grant.proof)) return error.QueryIdentityMismatch;
        try access.guard.validate();
        try access.check(first.worker.authority, originals[0].grant.binding.connection);
        var changes: [1 + 2 * max_sources]Change = undefined;
        changes[0] = manifest.put(&key_bytes, try q.protocol.Json.valueAllocBounded(arena.allocator(), Manifest{ .first = first.slot, .count = @intCast(originals.len), .access = access }, max_record_bytes));
        for (originals, 0..) |original, i| {
            const binding = original.grant.binding;
            if (!std.meta.eql(binding.connection, originals[0].grant.binding.connection) or
                original.grant.proof.claim.credential_epoch != originals[0].grant.proof.claim.credential_epoch) return error.QueryIdentityMismatch;
            for (originals[0..i]) |earlier| if (std.meta.eql(earlier.grant.binding.owner, binding.owner)) return error.QueryNamespaceInUse;
            const input = self.member(i);
            const state = try input.validateAdmission(arena, original);
            const offset = 1 + 2 * i;
            changes[offset..][0..2].* = try input.admissionChanges(arena, state);
        }
        try KV.commitBinaryRows(arena, first.worker, first.slot.store, "transit.query.retained-vector.admit.v1", changes[0 .. 1 + 2 * originals.len]);
    }

    pub const Commitments = [max_sources][32]u8;

    pub fn basisOf(slot: Slot, commitments: Commitments) ![32]u8 {
        return q.protocol.Json.hashBounded("transit.query.retained-vector.basis.v1", .{ slot, commitments[0..] }, max_record_bytes);
    }

    pub const Fence = struct {
        commitments: Commitments,
        basis: [32]u8,
        access: Access,
        connection: c.DirectTableProtocol.Connection,
        members: []const Change,
    };

    /// A page writer commits the member revision checks with its result. The
    /// signed subject is the same requester and credential epoch for every
    /// admission. The authority must satisfy their combined current privileges.
    pub fn publication(self: Vector, arena: *std.heap.ArenaAllocator) !Fence {
        return self.evidence(arena, true);
    }

    /// A complete result retains its original ordered basis and rights after pin release.
    pub fn evidence(self: Vector, arena: *std.heap.ArenaAllocator, require_active: bool) !Fence {
        const manifest = try self.manifestRow(arena);
        const length = manifest.count;
        const changes = try arena.allocator().alloc(Change, length);
        const receipts = try arena.allocator().alloc(Receipt, length);
        if (length != max_sources) return error.InvalidRelationalSources;
        var cuts: Commitments = undefined;
        var combined: q.protocol.Authorization.Guard = undefined;
        for (receipts, 0..) |*entry, i| {
            entry.* = try self.member(i).receipt(arena);
            if (require_active) changes[i] = try entry.keepActive();
            const grant = entry.grant;
            const first = receipts[0].grant;
            if (!std.meta.eql(first.binding.connection, grant.binding.connection) or
                first.proof.claim.credential_epoch != grant.proof.claim.credential_epoch) return error.QueryIdentityMismatch;
            const guard = try entry.retained.guard(grant, .{ .signed = first.proof });
            combined = if (i == 0) guard else try combined.merge(guard);
            cuts[i] = try entry.retained.fingerprint(grant);
        }
        if (!std.meta.eql(combined, manifest.access.guard)) return error.QueryIdentityMismatch;
        return .{
            .basis = try basisOf(self.first.slot, cuts),
            .commitments = cuts,
            .access = manifest.access,
            .connection = receipts[0].grant.binding.connection,
            .members = if (require_active) changes else &.{},
        };
    }

    /// All slots enter closing before release of any remote acquisition.
    /// A concurrent publisher checking any member revision must observe this decision.
    pub fn beginClose(self: Vector, arena: *std.heap.ArenaAllocator) !void {
        const changes = try self.prepareClose(arena);
        if (changes.len != 0) try KV.commitBinaryRows(arena, self.first.worker, self.first.slot.store, "transit.query.retained-vector.close.v1", changes);
    }

    pub fn prepareClose(self: Vector, arena: *std.heap.ArenaAllocator) ![]const Change {
        const length = try self.count(arena);
        const changes = try arena.allocator().alloc(Change, length);
        var n: usize = 0;
        for (0..length) |i| {
            if ((try self.member(i).prepareClose(arena)).change) |change| {
                changes[n] = change;
                n += 1;
            }
        }
        return changes[0..n];
    }

    pub fn settle(self: Vector, arena: *std.heap.ArenaAllocator) !void {
        const length = try self.count(arena);
        for (0..length) |i| try self.member(i).settle(arena);
    }
};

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

/// The admitted policy objects remain available before acquisition and after
/// cancellation. They carry no rights. Disclosure rechecks a fresh signed guard.
pub const AdmissionPolicy = struct {
    connection: c.DirectTableProtocol.Connection,
    guard: q.protocol.Authorization.Guard,
};

pub const SourcePolicy = struct { grant: Grant, authority: c.DirectReadAuthority };

pub fn sourcePolicy(self: Input, arena: *std.heap.ArenaAllocator) !SourcePolicy {
    const state = (try self.require(arena)).state;
    return .{ .grant = state.grant, .authority = state.authority };
}

pub fn admissionPolicy(self: Input, arena: *std.heap.ArenaAllocator) !AdmissionPolicy {
    const state = try self.sourcePolicy(arena);
    const subject: q.protocol.Authorization.Subject = .{ .signed = state.grant.proof };
    const first = try state.authority.readGuard(subject, kind(state.grant));
    const vector = (try self.vectorOf(arena)) orelse return .{ .connection = state.grant.binding.connection, .guard = first };
    var combined = first;
    for (1..try vector.count(arena)) |i| {
        const other = try vector.member(i).sourcePolicy(arena);
        if (!std.meta.eql(state.grant.binding.connection, other.grant.binding.connection)) return error.QueryIdentityMismatch;
        combined = try combined.merge(try other.authority.readGuard(subject, kind(other.grant)));
    }
    if (!std.meta.eql(combined, (try vector.originalAccess(arena)).guard)) return error.QueryIdentityMismatch;
    return .{ .connection = state.grant.binding.connection, .guard = combined };
}

pub fn kind(grant: Grant) c.DirectReadAuthority.Kind {
    return if (grant.binding.document != null) .document else if (grant.binding.kv_prefix != null) .kv else .table;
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
    document: ?Document.Acquisition,
    retained: ?Source,
    phase: Phase,
    change: ?c.storage.KVPartition.Change = null,
};

/// Freeze the closing revision for a combined cancellation and job decision.
/// Keys and bytes in the mutation belong to the caller's arena.
pub fn prepareClose(self: Input, arena: *std.heap.ArenaAllocator) !Closing {
    const prior = try self.require(arena);
    var state = prior.state;
    var result: Closing = .{ .grant = state.grant, .document = state.document, .retained = state.retained, .phase = state.phase };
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

//! Durable capture lifecycle transitions: committed-Queue E1 effect admission,
//! scheduling ACK, separate claim-read release, native attempt binding,
//! redacted preparation/capture failures and native outcome settlement.
const std = @import("std");
const Store = @import("Store.zig");
const Admission = @import("Admission.zig");
const c = Store.c;
const p = c.protocol;
const d = p.DataLifecycle;
const r = @import("Records.zig");
const KV = c.DirectKVClient;
const Queue = c.DirectQueueClient;
const Token = c.DirectClientToken;
const Self = @This();

pub const original_format = c.DirectRecord.guarded_bit | 0x45584c31;
pub const progress_format = c.DirectRecord.guarded_bit | 0x45584d31;

pub const Auth = struct {
    generation: u64,
    sequence: u64,
};

pub const StoredPending = struct {
    definition: p.Growth.Definition,
    pending: r.Pending,
    admission: c.DirectTableProtocol.Binary,
    claim: p.StreamQueue.ClaimReceipt,
    lease: p.StreamQueue.Lease,
    claim_released: bool,

    pub fn validate(self: StoredPending, allocator: std.mem.Allocator, original: r.Original) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try original.validate();
        try self.pending.validate();
        try r.same(self.pending.capture, original.capture);
        try self.pending.source.record.target.requireSame(original.outbox);
        try r.same(self.pending.source.execution.pid, original.caller);
        try self.claim.validate();
        try self.lease.validate();
        try self.claim.claim.target.requireSame(original.outbox);
        try self.lease.target.requireSame(original.outbox);
        try r.same(self.lease.claim, self.claim.claim.operation);
        const bytes = try self.admission.decode(allocator, c.DirectTableProtocol.max_request_bytes);
        try r.same(self.pending.saved, .{ .bytes = bytes.len, .sha256 = r.digest(bytes) });
        const saved = try Admission.Saved.load(allocator, bytes);
        defer saved.deinit();
        try r.same(saved.value.pid(), original.caller);
        try r.same(saved.value.source(), self.pending.source);
    }
};

pub const AdmitWork = struct {
    pending: r.Pending,
    admission: c.DirectTableProtocol.Binary,
    cursor: p.QueueRead.Cursor,
    claim: p.StreamQueue.ClaimReceipt,
    lease: p.StreamQueue.Lease,
    settle_ack: bool,
    release_claim_read: bool,
};

pub const Request = struct {
    definition: p.Growth.Definition,
    original: r.Original,
    key: Token.Key,
    namespace: u64,
    base: u64,
    work: union(enum) {
        admit: AdmitWork,
        attempt: struct { effect: u64, generation: u64 },
        close_capture: struct { failure: c.DirectTableProtocol.Binary, complete: bool },
        outcome: struct { effect: u64, generation: u64, failure: ?c.DirectTableProtocol.Binary, complete: bool },
    },

    pub fn operation(self: Request, slot: u8) d.Operation {
        std.debug.assert(slot < 32);
        return .{ .scope = self.key.connection.scope, .principal = self.key.connection.principal, .operation = self.base + slot };
    }
    pub fn validate(self: Request, allocator: std.mem.Allocator) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.original.validate();
        try self.key.validate();
        try self.key.connection.object(self.original.metadata.object);
        try c.Model.nativeId(self.namespace);
        _ = try std.math.add(u64, self.base, 31);
        if (self.base == 0 or (self.original.capture.operation >= self.base and self.original.capture.operation - self.base < 32))
            return error.ExchangeConflict;
        try r.same(self.key, try Store.key(self.key.connection, self.key.account, self.operation(0)));
        switch (self.work) {
            .admit => |admit_work| {
                try admit_work.cursor.validate();
                try r.same(admit_work.cursor.receipt, admit_work.claim);
                if (admit_work.cursor.complete()) return error.InvalidEffectSource;
                const stored: StoredPending = .{
                    .definition = p.Growth.current_definition,
                    .pending = admit_work.pending,
                    .admission = admit_work.admission,
                    .claim = admit_work.claim,
                    .lease = admit_work.lease,
                    .claim_released = false,
                };
                try stored.validate(allocator, self.original);
            },
            .attempt => |value| {
                try r.native(value.effect);
                try r.native(value.generation);
            },
            .close_capture => |value| {
                const bytes = try value.failure.decode(allocator, r.record_bytes);
                if (bytes.len == 0) return error.InvalidExchangeWitness;
            },
            .outcome => |value| {
                try r.native(value.effect);
                try r.native(value.generation);
                if (value.failure) |failure| {
                    const bytes = try failure.decode(allocator, r.record_bytes);
                    if (bytes.len == 0) return error.InvalidExchangeWitness;
                }
            },
        }
    }
};

pub const Phase = enum {
    preparing,
    publishing_first,
    admitting,
    preparing_admitted,
    publishing_admitted,
    acking,
    preparing_ack,
    publishing_ack,
    releasing_claim,
    preparing_release,
    publishing_release,
    complete,
};

pub const Progress = struct {
    definition: p.Growth.Definition,
    phase: Phase,
    mutation: ?c.DirectKV.Mutation,
    admitted: ?r.Admitted,
    pub const initial: @This() = .{ .definition = p.Growth.current_definition, .phase = .preparing, .mutation = null, .admitted = null };
};

store: Store,
request: ?Request = null,
token: ?Token.Progress = null,
progress: Progress = Progress.initial,

pub fn init(allocator: std.mem.Allocator, client: c.DirectTableClient) Self {
    return .{ .store = .init(allocator, client) };
}
pub fn deinit(self: *Self) void {
    self.store.deinit();
    self.* = undefined;
}
fn reset(self: *Self) void {
    self.request = null;
    self.token = null;
    self.progress = Progress.initial;
    self.store.reset();
}
fn outboxGuard(request: Request) ?d.Definition {
    return if (request.work == .admit) request.original.outbox.interpretation else null;
}
fn guardBytes(self: *Self, request: Request, bytes: []const u8) ![]const u8 {
    return self.store.guardFor(request.original, outboxGuard(request), bytes);
}
fn unguardBytes(self: *Self, bytes: []const u8, request: ?Request) ![]const u8 {
    return self.store.unguardFor(
        bytes,
        if (request) |req| req.original else null,
        if (request) |req| outboxGuard(req) else null,
    );
}

pub fn stage(self: *Self, request: Request) !Token.Key {
    self.reset();
    try request.validate(self.store.arena.allocator());
    try r.same(request.key.connection, self.store.client.connection);
    const bytes = try self.store.encode(request, Store.max_saved_bytes);
    const guarded = try self.guardBytes(request, bytes);
    _ = try c.DirectOwnedRecord.stage(self.store.client, request.key, request.namespace, request.base, r.digest(bytes), .{ .bytes = 4 * 1024 * 1024 }, original_format, guarded);
    return request.key;
}

fn load(self: *Self, selected: Token.Key) !void {
    self.reset();
    const observed = try self.store.client.call(.{ .client_progress = .{ .inspect = selected } });
    defer observed.deinit();
    self.token = observed.value.result.client_progress.state orelse return error.ExchangeOriginalMissing;
    if (self.token.?.receipt.binding.intent != .external) return error.InvalidExchangeProgress;
    const reference = self.token.?.receipt.binding.intent.external.record;
    if (reference.format != c.DirectOwnedRecord.format) return error.InvalidExchangeProgress;
    const raw = try c.DirectRecord.read(self.store.arena.allocator(), self.store.client, reference);
    const wrapper = (try p.Json.parseFromSlice(c.DirectOwnedRecord.Envelope, self.store.arena.allocator(), raw)).value;
    try wrapper.validate(reference);
    if (wrapper.format != original_format) return error.InvalidExchangeProgress;
    const guarded = try wrapper.bytes.decode(self.store.arena.allocator(), c.DirectRecord.max_bytes);
    const request = (try p.Json.parseFromSlice(Request, self.store.arena.allocator(), try self.unguardBytes(guarded, null))).value;
    try request.validate(self.store.arena.allocator());
    _ = try self.unguardBytes(guarded, request);
    try r.same(request.key, selected);
    self.request = request;
    self.token = try Store.retainOriginal(self.store.client, self.token.?);
    if (self.token.?.record) |progress_ref| {
        if (progress_ref.format != c.DirectProgressRecord.format) return error.InvalidExchangeProgress;
        const progress_raw = try c.DirectRecord.read(self.store.arena.allocator(), self.store.client, progress_ref);
        const envelope = (try p.Json.parseFromSlice(c.DirectProgressRecord.Envelope, self.store.arena.allocator(), progress_raw)).value;
        try envelope.validate(progress_ref);
        if (envelope.advance.format != progress_format) return error.InvalidExchangeProgress;
        const inner = try envelope.advance.bytes.decode(self.store.arena.allocator(), c.DirectRecord.max_bytes);
        self.progress = (try p.Json.parseFromSlice(Progress, self.store.arena.allocator(), try self.unguardBytes(inner, request))).value;
        if (self.progress.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        if (self.progress.admitted) |admitted| try admitted.validate();
        if (self.progress.mutation) |mutation| {
            try mutation.validate(self.store.arena.allocator());
            try r.same(mutation.binding.target, request.original.metadata.object);
            try r.same(mutation.binding.expected_definition, @as(?d.Definition, request.original.metadata));
        }
    }
}

fn checkpoint(self: *Self) !void {
    const request = self.request.?;
    const is_pending = self.progress.phase != .complete;
    const guarded = try self.guardBytes(request, try self.store.encode(self.progress, Store.max_saved_bytes));
    self.token = try c.DirectProgressRecord.advance(self.store.client, .{
        .key = request.key,
        .expected = self.token.?.revision,
        .pending = is_pending,
        .cancel = false,
        .format = progress_format,
        .bytes = try c.DirectTableProtocol.Binary.encode(self.store.arena.allocator(), guarded),
    });
}

fn applySavedMutation(self: *Self, original: r.Original, next_phase: Phase) !void {
    const mutation = self.progress.mutation orelse return error.InvalidExchangeProgress;
    const known = (try KV.apply(&self.store.arena, self.store.client, .{ .operation = mutation.binding })).operation;
    const receipt = known orelse (try KV.apply(&self.store.arena, self.store.client, .{ .mutate = mutation })).operation orelse return error.ExchangePublicationUnresolved;
    try r.same(receipt.binding, mutation.binding);
    try r.same(receipt.resulting.interpretation, original.metadata);
    if (receipt.transaction != null or receipt.outcome.affected != mutation.changes.len) return error.InvalidExchangeProgress;
    self.progress.mutation = null;
    self.progress.phase = next_phase;
    try self.checkpoint();
}

pub fn readPending(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, original: r.Original) !?struct { value: StoredPending, revision: c.fuze.TableRow.Identity } {
    const read = (try KV.apply(arena, client, .{ .get = .{ .object = original.metadata.object, .key = &try Store.manifestKey(original, .pending, .request, 0) } })).value;
    try r.same(read.interpretation.interpretation, original.metadata);
    if (read.value) |cell| {
        if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidExchangeProgress;
        const parsed = (try p.Json.parseFromSlice(StoredPending, arena.allocator(), cell.value.atom.bytes)).value;
        try parsed.validate(arena.allocator(), original);
        return .{ .value = parsed, .revision = read.revision orelse return error.InvalidExchangeProgress };
    }
    return null;
}

pub fn readFailure(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, original: r.Original) !?[]const u8 {
    const state = (try Store.readState(arena, client, original, null)) orelse return null;
    const expected = state.state.model.capture_failure orelse return null;
    const read = (try KV.apply(arena, client, .{ .get = .{ .object = original.metadata.object, .key = &try Store.manifestKey(original, .failure, .request, 0) } })).value;
    try r.same(read.interpretation.interpretation, original.metadata);
    const cell = read.value orelse return error.InvalidExchangeWitness;
    if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidExchangeWitness;
    const bytes = cell.value.atom.bytes;
    try r.same(expected, .{ .bytes = bytes.len, .sha256 = r.digest(bytes) });
    return bytes;
}

fn queryEffect(self: *Self, pid: u64, key: [32]u8, effect_id: u64) !p.Growth.Effect {
    const result = try self.store.client.authority.query(.{
        .realm = self.store.client.connection.scope.realm,
        .principal = self.store.client.connection.principal,
        .kind = .{ .effect_admission = .{ .pid = pid, .key = key } },
    }, self.store.client.key);
    const effect = result.body.effect_admission orelse return error.EffectSourceConflict;
    if (effect.id != effect_id) return error.EffectSourceConflict;
    return effect;
}

pub fn step(self: *Self, selected: Token.Key) !Store.Result {
    return self.stepWithAuth(selected, null);
}

pub fn stepWithAuth(self: *Self, selected: Token.Key, auth: ?Auth) !Store.Result {
    try self.load(selected);
    const request = self.request.?;
    switch (self.progress.phase) {
        .complete => return .complete,
        .preparing => try self.prepareFirst(request),
        .publishing_first => try self.applySavedMutation(request.original, if (request.work == .admit) .admitting else .complete),
        .admitting => {
            const current = (try Store.readState(&self.store.arena, self.store.client, request.original, null)) orelse return error.InvalidExchangeProgress;
            if (current.state.model.completed or current.state.model.retired or current.state.model.acknowledged) {
                self.progress.admitted = current.state.model.admitted;
                self.progress.phase = .releasing_claim;
                try self.checkpoint();
                return .pending;
            }
            if (current.state.model.admitted) |already_admitted| {
                self.progress.admitted = already_admitted;
                self.progress.phase = .acking;
                try self.checkpoint();
                return .pending;
            }
            const admit_work = request.work.admit;
            const raw_saved = try admit_work.admission.decode(self.store.arena.allocator(), c.DirectTableProtocol.max_request_bytes);
            const saved = try Admission.Saved.load(self.store.arena.allocator(), raw_saved);
            defer saved.deinit();
            const existing = try saved.value.inspect(self.store.client.authority, self.store.client.connection.principal, self.store.client.key);
            const effect = if (existing) |found| found else blk: {
                const candidate = if (std.meta.eql(self.store.client.connection, saved.value.connection) and
                    (auth == null or auth.?.generation == saved.value.generation()))
                    saved.value
                else
                    try saved.value.resign(
                        self.store.client.connection,
                        admit_work.cursor,
                        (auth orelse return error.ExchangeAuthRequired).generation,
                        auth.?.sequence,
                        self.store.client.key,
                    );
                const admitted_res = try candidate.admit(&self.store.arena, self.store.client);
                if (admitted_res == .recovering) return .pending;
                if (admitted_res != .effect_admission) return error.InvalidExchangeProgress;
                break :blk admitted_res.effect_admission.effect;
            };
            const binding = try admit_work.pending.source.commitment();
            if (effect.pid != request.original.caller or effect.source == null or !std.meta.eql(effect.source.?, binding))
                return error.EffectSourceConflict;
            const encoded = try self.store.encode(effect, r.record_bytes);
            self.progress.admitted = .{
                .pending = try admit_work.pending.hash(),
                .effect = effect.id,
                .receipt = .{ .bytes = encoded.len, .sha256 = r.digest(encoded) },
            };
            self.progress.phase = .preparing_admitted;
            try self.checkpoint();
        },
        .preparing_admitted => {
            const current = (try Store.readState(&self.store.arena, self.store.client, request.original, null)) orelse return error.InvalidExchangeProgress;
            const admitted = self.progress.admitted orelse return error.InvalidExchangeProgress;
            if (current.state.model.admitted) |existing| {
                try r.same(existing, admitted);
                self.progress.phase = .acking;
                try self.checkpoint();
            } else {
                var updated = current.state;
                updated.model = try current.state.model.apply(.{ .expected_revision = current.state.model.revision, .event = .{ .admitted = admitted } }, "");
                try updated.validate();
                self.progress.mutation = try self.singleStateMutation(request, 2, updated, current.revision);
                self.progress.phase = .publishing_admitted;
                try self.checkpoint();
            }
        },
        .publishing_admitted => try self.applySavedMutation(request.original, .acking),
        .acking => {
            const admit_work = request.work.admit;
            if (!admit_work.settle_ack) {
                self.progress.phase = .releasing_claim;
                try self.checkpoint();
            } else {
                const ack: p.StreamQueue.Settlement = .{ .operation = request.operation(3), .lease = admit_work.lease, .action = .ack };
                const known = try Queue.apply(&self.store.arena, self.store.client, .{ .operation = .{ .settle = ack } });
                if (known == .recovering) return .pending;
                if (known != .operation) return error.InvalidExchangeProgress;
                const settled = if (known.operation) |found| found else blk: {
                    const applied = try Queue.apply(&self.store.arena, self.store.client, .{ .mutate = .{ .work = .{ .settle = ack } } });
                    if (applied == .recovering) return .pending;
                    if (applied != .operation) return error.InvalidExchangeProgress;
                    break :blk applied.operation orelse return error.InvalidExchangeProgress;
                };
                switch (settled) {
                    .settle => |receipt| try receipt.requireSettlement(ack),
                    .closed => |closed| {
                        // A redelivered worker may already hold or have settled a
                        // newer lease epoch after Model.admitted persisted.
                        if (closed.reason != .refused or (closed.reason.refused != .lease_expired and closed.reason.refused != .lease_fenced))
                            return error.InvalidExchangeProgress;
                        self.progress.phase = .releasing_claim;
                        try self.checkpoint();
                        return .pending;
                    },
                    else => return error.InvalidExchangeProgress,
                }
                self.progress.phase = .preparing_ack;
                try self.checkpoint();
            }
        },
        .preparing_ack => {
            const current = (try Store.readState(&self.store.arena, self.store.client, request.original, null)) orelse return error.InvalidExchangeProgress;
            if (current.state.model.acknowledged) {
                self.progress.phase = .releasing_claim;
                try self.checkpoint();
            } else {
                var updated = current.state;
                updated.model = try current.state.model.apply(.{ .expected_revision = current.state.model.revision, .event = .acknowledge }, "");
                try updated.validate();
                self.progress.mutation = try self.singleStateMutation(request, 4, updated, current.revision);
                self.progress.phase = .publishing_ack;
                try self.checkpoint();
            }
        },
        .publishing_ack => try self.applySavedMutation(request.original, .releasing_claim),
        .releasing_claim => {
            const admit_work = request.work.admit;
            if (!admit_work.release_claim_read) {
                self.progress.phase = .complete;
                try self.checkpoint();
            } else {
                const rel: p.QueueRead.Release = .{ .operation = request.operation(5), .claim = admit_work.claim };
                const known = try Queue.apply(&self.store.arena, self.store.client, .{ .operation = .{ .release = rel } });
                if (known == .recovering) return .pending;
                if (known != .operation) return error.InvalidExchangeProgress;
                const released = if (known.operation) |found| found else blk: {
                    const applied = try Queue.apply(&self.store.arena, self.store.client, .{ .mutate = .{ .work = .{ .release = rel } } });
                    if (applied == .recovering) return .pending;
                    if (applied != .operation) return error.InvalidExchangeProgress;
                    break :blk applied.operation orelse return error.InvalidExchangeProgress;
                };
                if (released != .release) return error.InvalidExchangeProgress;
                try released.release.requireRelease(rel);
                self.progress.phase = .preparing_release;
                try self.checkpoint();
            }
        },
        .preparing_release => {
            const pending_row = (try readPending(&self.store.arena, self.store.client, request.original)) orelse return error.InvalidExchangeProgress;
            if (pending_row.value.claim_released) {
                self.progress.phase = .complete;
                try self.checkpoint();
            } else {
                var updated_pending = pending_row.value;
                updated_pending.claim_released = true;
                const pending_key = try self.store.arena.allocator().create([32]u8);
                pending_key.* = try Store.manifestKey(request.original, .pending, .request, 0);
                const changes = [_]c.storage.KVPartition.Change{
                    .{ .put = .{
                        .key = pending_key,
                        .value = .{ .value = .{ .atom = .{ .bytes = try self.store.encode(updated_pending, r.record_bytes) } } },
                        .expect = .any,
                        .expected_revision = pending_row.revision,
                    } },
                };
                self.progress.mutation = try KV.prepareMutation(&self.store.arena, .{
                    .definition = p.Growth.current_definition,
                    .identity = request.operation(6),
                    .target = request.original.metadata.object,
                    .action = .insert,
                    .expected_definition = request.original.metadata,
                    .expected_data = null,
                    .intent = undefined,
                }, Store.spec, &changes);
                self.progress.phase = .publishing_release;
                try self.checkpoint();
            }
        },
        .publishing_release => try self.applySavedMutation(request.original, .complete),
    }
    return if (self.progress.phase == .complete) .complete else .pending;
}

fn singleStateMutation(self: *Self, request: Request, slot: u8, updated: Store.StoredState, expected_revision: c.fuze.TableRow.Identity) !c.DirectKV.Mutation {
    const state_key = try self.store.arena.allocator().create([32]u8);
    state_key.* = try Store.manifestKey(request.original, .state, .request, 0);
    const changes = [_]c.storage.KVPartition.Change{
        .{ .put = .{
            .key = state_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try self.store.encode(updated, r.record_bytes) } } },
            .expect = .any,
            .expected_revision = expected_revision,
        } },
    };
    return KV.prepareMutation(&self.store.arena, .{
        .definition = p.Growth.current_definition,
        .identity = request.operation(slot),
        .target = request.original.metadata.object,
        .action = .insert,
        .expected_definition = request.original.metadata,
        .expected_data = null,
        .intent = undefined,
    }, Store.spec, &changes);
}

fn prepareFirst(self: *Self, request: Request) !void {
    const current = (try Store.readState(&self.store.arena, self.store.client, request.original, null)) orelse return error.InvalidExchangeProgress;
    switch (request.work) {
        .admit => |admit_work| {
            if (current.state.model.completed or current.state.model.retired or current.state.model.acknowledged) {
                self.progress.admitted = current.state.model.admitted;
                self.progress.phase = .releasing_claim;
                try self.checkpoint();
                return;
            }
            const existing_pending = try readPending(&self.store.arena, self.store.client, request.original);
            if (current.state.model.pending) |prior| {
                try r.same(prior, admit_work.pending);
                if (existing_pending != null) {
                    self.progress.phase = .admitting;
                    try self.checkpoint();
                    return;
                }
            }
            var updated = current.state;
            updated.model = try current.state.model.apply(.{ .expected_revision = current.state.model.revision, .event = .{ .pending = admit_work.pending } }, "");
            try updated.validate();
            const stored: StoredPending = .{
                .definition = p.Growth.current_definition,
                .pending = admit_work.pending,
                .admission = admit_work.admission,
                .claim = admit_work.claim,
                .lease = admit_work.lease,
                .claim_released = false,
            };
            const state_key = try self.store.arena.allocator().create([32]u8);
            state_key.* = try Store.manifestKey(request.original, .state, .request, 0);
            const pending_key = try self.store.arena.allocator().create([32]u8);
            pending_key.* = try Store.manifestKey(request.original, .pending, .request, 0);
            const changes = [_]c.storage.KVPartition.Change{
                .{ .put = .{ .key = state_key, .value = .{ .value = .{ .atom = .{ .bytes = try self.store.encode(updated, r.record_bytes) } } }, .expect = .any, .expected_revision = current.revision } },
                .{ .put = .{
                    .key = pending_key,
                    .value = .{ .value = .{ .atom = .{ .bytes = try self.store.encode(stored, r.record_bytes) } } },
                    .expect = if (existing_pending == null) .absent else .any,
                    .expected_revision = if (existing_pending) |row| row.revision else null,
                } },
            };
            self.progress.mutation = try KV.prepareMutation(&self.store.arena, .{
                .definition = p.Growth.current_definition,
                .identity = request.operation(1),
                .target = request.original.metadata.object,
                .action = .insert,
                .expected_definition = request.original.metadata,
                .expected_data = null,
                .intent = undefined,
            }, Store.spec, &changes);
            self.progress.phase = .publishing_first;
            try self.checkpoint();
        },
        .attempt => |value| {
            const head_snap = (try Store.readHead(&self.store.arena, self.store.client, request.original, null)) orelse return error.InvalidExchangeHead;
            if (head_snap.head.prepared != null) return error.ExchangePreparationPending;
            const pending = current.state.model.pending orelse return error.InvalidExchangeProgress;
            const effect = try self.queryEffect(request.original.caller, pending.commitment.key, value.effect);
            if (effect.pid != request.original.caller or effect.source == null or !std.meta.eql(effect.source.?, pending.commitment))
                return error.EffectSourceConflict;
            if (effect.phase != .authorized or effect.attempt == null or effect.executor == null)
                return error.InvalidExchangeAttempt;
            const encoded_effect = try self.store.encode(effect, r.record_bytes);
            const attempt_rec: r.Attempt = .{
                .effect = effect.id,
                .attempt = effect.attempt.?,
                .executor = effect.executor.?,
                .generation = value.generation,
                .receipt = .{ .bytes = encoded_effect.len, .sha256 = r.digest(encoded_effect) },
            };
            if (current.state.model.attempt) |prior| {
                try r.same(prior, attempt_rec);
                if (std.meta.eql(head_snap.head.attempt, @as(?r.Attempt, attempt_rec))) {
                    self.progress.phase = .complete;
                    try self.checkpoint();
                    return;
                }
            }
            var updated_head = head_snap.head;
            updated_head.attempt = attempt_rec;
            updated_head.revision = try std.math.add(u64, updated_head.revision, 1);
            try updated_head.validate();
            var updated_state = current.state;
            updated_state.model = try current.state.model.apply(.{ .expected_revision = current.state.model.revision, .event = .{ .attempt = attempt_rec } }, "");
            try updated_state.validate();
            const head_key = try self.store.arena.allocator().create([32]u8);
            head_key.* = try Store.manifestKey(request.original, .head, .request, 0);
            const state_key = try self.store.arena.allocator().create([32]u8);
            state_key.* = try Store.manifestKey(request.original, .state, .request, 0);
            const changes = [_]c.storage.KVPartition.Change{
                .{ .put = .{ .key = head_key, .value = .{ .value = .{ .atom = .{ .bytes = try self.store.encode(updated_head, r.record_bytes) } } }, .expect = .any, .expected_revision = head_snap.revision } },
                .{ .put = .{ .key = state_key, .value = .{ .value = .{ .atom = .{ .bytes = try self.store.encode(updated_state, r.record_bytes) } } }, .expect = .any, .expected_revision = current.revision } },
            };
            self.progress.mutation = try KV.prepareMutation(&self.store.arena, .{
                .definition = p.Growth.current_definition,
                .identity = request.operation(1),
                .target = request.original.metadata.object,
                .action = .insert,
                .expected_definition = request.original.metadata,
                .expected_data = null,
                .intent = undefined,
            }, Store.spec, &changes);
            self.progress.phase = .publishing_first;
            try self.checkpoint();
        },
        .close_capture => |value| {
            const bytes = try value.failure.decode(self.store.arena.allocator(), r.record_bytes);
            const witness: d.Content = .{ .bytes = bytes.len, .sha256 = r.digest(bytes) };
            var updated = current.state;
            updated.model = try updated.model.apply(.{ .expected_revision = updated.model.revision, .event = .{ .close_capture = witness } }, "");
            if (value.complete) {
                updated.model = try updated.model.apply(.{ .expected_revision = updated.model.revision, .event = .complete }, "");
            }
            try updated.validate();
            const existing_failure = (try KV.apply(&self.store.arena, self.store.client, .{ .get = .{ .object = request.original.metadata.object, .key = &try Store.manifestKey(request.original, .failure, .request, 0) } })).value;
            var changes: [2]c.storage.KVPartition.Change = undefined;
            const state_key = try self.store.arena.allocator().create([32]u8);
            state_key.* = try Store.manifestKey(request.original, .state, .request, 0);
            changes[0] = .{ .put = .{ .key = state_key, .value = .{ .value = .{ .atom = .{ .bytes = try self.store.encode(updated, r.record_bytes) } } }, .expect = .any, .expected_revision = current.revision } };
            var count: usize = 1;
            if (existing_failure.value == null) {
                const failure_key = try self.store.arena.allocator().create([32]u8);
                failure_key.* = try Store.manifestKey(request.original, .failure, .request, 0);
                changes[1] = .{ .put = .{ .key = failure_key, .value = .{ .value = .{ .atom = .{ .bytes = bytes } } }, .expect = .absent } };
                count = 2;
            }
            self.progress.mutation = try KV.prepareMutation(&self.store.arena, .{
                .definition = p.Growth.current_definition,
                .identity = request.operation(1),
                .target = request.original.metadata.object,
                .action = .insert,
                .expected_definition = request.original.metadata,
                .expected_data = null,
                .intent = undefined,
            }, Store.spec, changes[0..count]);
            self.progress.phase = .publishing_first;
            try self.checkpoint();
        },
        .outcome => |value| {
            const pending = current.state.model.pending orelse return error.InvalidExchangeProgress;
            const effect = try self.queryEffect(request.original.caller, pending.commitment.key, value.effect);
            if (effect.pid != request.original.caller or effect.source == null or !std.meta.eql(effect.source.?, pending.commitment))
                return error.EffectSourceConflict;
            const encoded_effect = try self.store.encode(effect, r.record_bytes);
            const effect_receipt: d.Content = .{ .bytes = encoded_effect.len, .sha256 = r.digest(encoded_effect) };
            const outcome_rec: r.Outcome = switch (effect.phase) {
                .observed => blk: {
                    if (effect.result == null) return error.InvalidExchangeOutcome;
                    const attempt = current.state.model.attempt orelse return error.InvalidExchangeOutcome;
                    const seal = current.state.model.response_seal orelse return error.InvalidExchangeOutcome;
                    break :blk .{ .effect = effect.id, .attempt = attempt, .disposition = .observed, .receipt = effect_receipt, .seal = seal };
                },
                .closed_unknown => blk: {
                    if (effect.attempt == null or effect.executor == null) return error.InvalidExchangeOutcome;
                    const attempt = current.state.model.attempt orelse r.Attempt{
                        .effect = effect.id,
                        .attempt = effect.attempt.?,
                        .executor = effect.executor.?,
                        .generation = value.generation,
                        .receipt = effect_receipt,
                    };
                    break :blk .{ .effect = effect.id, .attempt = attempt, .disposition = .closed_unknown, .receipt = effect_receipt, .seal = null };
                },
                .cancelled => blk: {
                    if (effect.attempt != null or current.state.model.attempt != null) return error.InvalidExchangeOutcome;
                    break :blk .{ .effect = effect.id, .attempt = null, .disposition = .cancelled, .receipt = effect_receipt, .seal = null };
                },
                else => return error.ExchangeEffectUnsettled,
            };
            var updated = current.state;
            updated.model = try updated.model.apply(.{ .expected_revision = updated.model.revision, .event = .{ .outcome = outcome_rec } }, "");
            var failure_bytes: ?[]const u8 = null;
            if (updated.model.response_seal == null and updated.model.capture_failure == null) {
                const raw = try (value.failure orelse return error.InvalidExchangeOutcome).decode(self.store.arena.allocator(), r.record_bytes);
                failure_bytes = raw;
                updated.model = try updated.model.apply(.{
                    .expected_revision = updated.model.revision,
                    .event = .{ .close_capture = .{ .bytes = raw.len, .sha256 = r.digest(raw) } },
                }, "");
            }
            if (value.complete) {
                updated.model = try updated.model.apply(.{ .expected_revision = updated.model.revision, .event = .complete }, "");
            }
            try updated.validate();
            var changes: [2]c.storage.KVPartition.Change = undefined;
            const state_key = try self.store.arena.allocator().create([32]u8);
            state_key.* = try Store.manifestKey(request.original, .state, .request, 0);
            changes[0] = .{ .put = .{ .key = state_key, .value = .{ .value = .{ .atom = .{ .bytes = try self.store.encode(updated, r.record_bytes) } } }, .expect = .any, .expected_revision = current.revision } };
            var count: usize = 1;
            if (failure_bytes) |raw| {
                const existing_failure = (try KV.apply(&self.store.arena, self.store.client, .{ .get = .{ .object = request.original.metadata.object, .key = &try Store.manifestKey(request.original, .failure, .request, 0) } })).value;
                if (existing_failure.value == null) {
                    const failure_key = try self.store.arena.allocator().create([32]u8);
                    failure_key.* = try Store.manifestKey(request.original, .failure, .request, 0);
                    changes[1] = .{ .put = .{ .key = failure_key, .value = .{ .value = .{ .atom = .{ .bytes = raw } } }, .expect = .absent } };
                    count = 2;
                }
            }
            self.progress.mutation = try KV.prepareMutation(&self.store.arena, .{
                .definition = p.Growth.current_definition,
                .identity = request.operation(1),
                .target = request.original.metadata.object,
                .action = .insert,
                .expected_definition = request.original.metadata,
                .expected_data = null,
                .intent = undefined,
            }, Store.spec, changes[0..count]);
            self.progress.phase = .publishing_first;
            try self.checkpoint();
        },
    }
}

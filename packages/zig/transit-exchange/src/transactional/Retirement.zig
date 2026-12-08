//! Capture retirement and bounded post-retirement StreamRead pin draining.
//! Closes availability once completed with zero holds, then releases at most
//! eight per-chunk Descriptor.read pins per step without deleting manifests.
const std = @import("std");
const Store = @import("Store.zig");
const c = Store.c;
const p = c.protocol;
const d = p.DataLifecycle;
const r = @import("Records.zig");
const KV = c.DirectKVClient;
const Stream = c.DirectStreamClient;
const Token = c.DirectClientToken;
const Self = @This();

pub const original_format = c.DirectRecord.guarded_bit | 0x45585431;
pub const progress_format = c.DirectRecord.guarded_bit | 0x45585531;
pub const max_releases_per_step: u64 = 8;

pub const Request = struct {
    definition: p.Growth.Definition,
    original: r.Original,
    key: Token.Key,
    namespace: u64,
    base: u64,
    limit: u64,

    pub fn operation(self: Request, slot: u64) !d.Operation {
        if (slot >= self.limit) return error.ExchangeBudget;
        const op_id = try std.math.add(u64, self.base, slot);
        return .{ .scope = self.key.connection.scope, .principal = self.key.connection.principal, .operation = op_id };
    }
    pub fn validate(self: Request) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.original.validate();
        try self.key.validate();
        try self.key.connection.object(self.original.metadata.object);
        try self.key.connection.object(self.original.stream.interpretation.object);
        try c.Model.nativeId(self.namespace);
        if (self.base == 0 or self.limit < 4) return error.InvalidExchangePreparation;
        const end = try std.math.add(u64, self.base, self.limit - 1);
        if (self.original.capture.operation >= self.base and self.original.capture.operation <= end)
            return error.ExchangeConflict;
        try r.same(self.key, try Store.key(self.key.connection, self.key.account, try self.operation(0)));
    }
};

pub const Phase = enum {
    preparing_retire,
    publishing_retire,
    draining_pins,
    publishing_drain,
    complete,
};

pub const Progress = struct {
    definition: p.Growth.Definition,
    phase: Phase,
    next_slot: u64,
    mutation: ?c.DirectKV.Mutation,
    pub const initial: @This() = .{
        .definition = p.Growth.current_definition,
        .phase = .preparing_retire,
        .next_slot = 2,
        .mutation = null,
    };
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

pub fn stage(self: *Self, request: Request) !Token.Key {
    self.reset();
    try request.validate();
    try r.same(request.key.connection, self.store.client.connection);
    const bytes = try self.store.encode(request, Store.max_saved_bytes);
    const guarded = try self.store.guard(request.original, bytes);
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
    const request = (try p.Json.parseFromSlice(Request, self.store.arena.allocator(), try self.store.unguard(guarded, null))).value;
    try request.validate();
    _ = try self.store.unguard(guarded, request.original);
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
        self.progress = (try p.Json.parseFromSlice(Progress, self.store.arena.allocator(), try self.store.unguard(inner, request.original))).value;
        if (self.progress.definition != p.Growth.current_definition or self.progress.next_slot < 2 or self.progress.next_slot > request.limit)
            return error.InvalidExchangeProgress;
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
    const guarded = try self.store.guard(request.original, try self.store.encode(self.progress, Store.max_saved_bytes));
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

fn stateMutation(self: *Self, request: Request, identity: d.Operation, updated: Store.StoredState, expected_revision: c.fuze.TableRow.Identity) !c.DirectKV.Mutation {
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
        .identity = identity,
        .target = request.original.metadata.object,
        .action = .insert,
        .expected_definition = request.original.metadata,
        .expected_data = null,
        .intent = undefined,
    }, Store.spec, &changes);
}

pub fn step(self: *Self, selected: Token.Key) !Store.Result {
    try self.load(selected);
    const request = self.request.?;
    switch (self.progress.phase) {
        .complete => return .complete,
        .preparing_retire => {
            const head_snap = (try Store.readHead(&self.store.arena, self.store.client, request.original, null)) orelse return error.InvalidExchangeHead;
            if (head_snap.head.prepared != null) return error.ExchangePreparationPending;
            const current = (try Store.readState(&self.store.arena, self.store.client, request.original, null)) orelse return error.InvalidExchangeProgress;
            if (current.state.model.retired) {
                self.progress.phase = .draining_pins;
                try self.checkpoint();
            } else {
                var updated = current.state;
                updated.model = try current.state.model.apply(.{ .expected_revision = current.state.model.revision, .event = .retire }, "");
                try updated.validate();
                self.progress.mutation = try self.stateMutation(request, try request.operation(1), updated, current.revision);
                self.progress.phase = .publishing_retire;
                try self.checkpoint();
            }
        },
        .publishing_retire => try self.applySavedMutation(request.original, .draining_pins),
        .draining_pins => {
            const current = (try Store.readState(&self.store.arena, self.store.client, request.original, null)) orelse return error.InvalidExchangeProgress;
            if (!current.state.model.retired) return error.InvalidExchangeProgress;
            var updated = current.state;
            if (updated.cleaned_request == updated.model.request.chunks and updated.cleaned_response == updated.model.response.chunks) {
                self.progress.phase = .complete;
                try self.checkpoint();
                return .complete;
            }
            var released_count: u64 = 0;
            var more_for_caller = false;
            for ([_]r.Direction{ .request, .response }) |direction| {
                const total = if (direction == .request) updated.model.request.chunks else updated.model.response.chunks;
                const cleaned_ptr = if (direction == .request) &updated.cleaned_request else &updated.cleaned_response;
                while (cleaned_ptr.* < total) {
                    const desc = try self.store.descriptor(request.original, direction, cleaned_ptr.*, null);
                    if (desc.read.request.operation.principal != self.store.client.connection.principal) {
                        break;
                    }
                    if (released_count >= max_releases_per_step) {
                        more_for_caller = true;
                        break;
                    }
                    // Slot 3 (chunk_base + 7) of each chunk's reserved [chunk_base, chunk_base+32)
                    // range is owned by the chunk acquirer and unused by Store.
                    const rel_op_id = try std.math.add(u64, desc.read.request.operation.operation, 3);
                    const rel_req: p.StreamRead.Release = .{
                        .target = request.original.stream,
                        .operation = .{
                            .scope = desc.read.request.operation.scope,
                            .principal = desc.read.request.operation.principal,
                            .operation = rel_op_id,
                        },
                        .read = desc.read.handle(),
                    };
                    const result = try Stream.apply(&self.store.arena, self.store.client, .{ .mutate = .{ .work = .{ .release = rel_req } } });
                    if (result == .recovering) return .pending;
                    if (result != .operation) return error.InvalidExchangeProgress;
                    const receipt = result.operation orelse return error.ExchangeReadUnresolved;
                    if (receipt != .release) return error.ExchangeReadUnresolved;
                    try receipt.release.requireRelease(rel_req);
                    cleaned_ptr.* += 1;
                    released_count += 1;
                }
                if (more_for_caller) break;
            }
            if (released_count == 0) {
                self.progress.phase = .complete;
                try self.checkpoint();
                return .complete;
            }
            try updated.validate();
            const slot = self.progress.next_slot;
            const op = try request.operation(slot);
            self.progress.next_slot = slot + 1;
            self.progress.mutation = try self.stateMutation(request, op, updated, current.revision);
            self.progress.phase = .publishing_drain;
            try self.checkpoint();
        },
        .publishing_drain => {
            const current = (try Store.readState(&self.store.arena, self.store.client, request.original, null)) orelse return error.InvalidExchangeProgress;
            _ = current;
            try self.applySavedMutation(request.original, .draining_pins);
            const after = (try Store.readState(&self.store.arena, self.store.client, request.original, null)) orelse return error.InvalidExchangeProgress;
            if (after.state.cleaned_request == after.state.model.request.chunks and after.state.cleaned_response == after.state.model.response.chunks) {
                self.progress.phase = .complete;
                try self.checkpoint();
            }
        },
    }
    return if (self.progress.phase == .complete) .complete else .pending;
}

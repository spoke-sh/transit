//! Durable caller, consumer (SOURCE) and descendant (followup) holds backed by
//! real StreamRead pins and atomic KV updates on StoredState and StoredHold.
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

pub const original_format = c.DirectRecord.guarded_bit | 0x45584831;
pub const progress_format = c.DirectRecord.guarded_bit | 0x45584931;

pub const StoredHold = struct {
    definition: p.Growth.Definition,
    hold: r.Hold,
    from: u64,
    receipt: ?p.StreamRead.Receipt,

    pub fn validate(self: StoredHold, original: r.Original) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try original.validate();
        try self.hold.validate();
        try r.same(self.hold.capture, original.capture);
        try self.hold.cut.target.requireSame(original.stream);
        try self.hold.cut.requireOffset(self.from);
        if (self.from > self.hold.cut.next) return error.InvalidExchangeHold;
        if ((self.hold.phase != .pending) != (self.receipt != null)) return error.InvalidExchangeHold;
        if (self.receipt) |rec| {
            try rec.validate();
            try r.same(rec.request, .{
                .target = original.stream,
                .operation = self.hold.acquire,
                .group = null,
                .from = self.from,
                .until = self.hold.cut.next,
                .timestamp = null,
            });
        }
    }
};

pub const AcquireWork = struct {
    token: d.Operation,
    holder: u64,
    purpose: @FieldType(r.Hold, "purpose"),
    from: u64,
    cut: p.StreamQueue.Cut,
};

pub const FollowupWork = struct {
    parent: r.Original,
    child: r.Original,
    lineage: r.Lineage,
    from: u64,
    cut: p.StreamQueue.Cut,
};

pub const ReleaseWork = struct {
    token: d.Operation,
    holder: u64,
};

pub const Request = struct {
    definition: p.Growth.Definition,
    original: r.Original,
    key: Token.Key,
    namespace: u64,
    base: u64,
    work: union(enum) {
        acquire: AcquireWork,
        followup: FollowupWork,
        release: ReleaseWork,
    },

    pub fn operation(self: Request, slot: u8) d.Operation {
        std.debug.assert(slot < 32);
        return .{ .scope = self.key.connection.scope, .principal = self.key.connection.principal, .operation = self.base + slot };
    }
    pub fn holdToken(self: Request) d.Operation {
        return switch (self.work) {
            .acquire => |w| w.token,
            .followup => |w| w.lineage.hold,
            .release => |w| w.token,
        };
    }
    pub fn validate(self: Request) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.original.validate();
        try self.key.validate();
        try self.key.connection.object(self.original.metadata.object);
        try self.key.connection.object(self.original.stream.interpretation.object);
        try c.Model.nativeId(self.namespace);
        _ = try std.math.add(u64, self.base, 31);
        if (self.base == 0 or (self.original.capture.operation >= self.base and self.original.capture.operation - self.base < 32))
            return error.ExchangeConflict;
        try r.same(self.key, try Store.key(self.key.connection, self.key.account, self.operation(0)));
        switch (self.work) {
            .acquire => |w| {
                try r.scoped(w.token, self.original.capture.scope);
                try r.native(w.holder);
                try w.cut.validate();
                try w.cut.target.requireSame(self.original.stream);
                try w.cut.requireOffset(w.from);
                if (w.from > w.cut.next) return error.InvalidExchangeHold;
                if (w.purpose == .caller) try r.same(w.holder, self.original.caller);
            },
            .followup => |w| {
                try w.lineage.requireChild(self.original, w.parent, w.child);
                try w.cut.validate();
                try w.cut.target.requireSame(self.original.stream);
                try w.cut.requireOffset(w.from);
                if (w.from > w.cut.next) return error.InvalidExchangeHold;
            },
            .release => |w| {
                try r.scoped(w.token, self.original.capture.scope);
                try r.native(w.holder);
            },
        }
    }
};

pub const Phase = enum {
    preparing_first,
    publishing_first,
    stream_work,
    preparing_second,
    publishing_second,
    complete,
};

pub const Progress = struct {
    definition: p.Growth.Definition,
    phase: Phase,
    mutation: ?c.DirectKV.Mutation,
    acquired: ?p.StreamRead.Receipt,
    released: ?p.StreamRead.ReleaseReceipt,
    pub const initial: @This() = .{
        .definition = p.Growth.current_definition,
        .phase = .preparing_first,
        .mutation = null,
        .acquired = null,
        .released = null,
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

pub fn readHold(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, original: r.Original, hold_token: d.Operation) !?struct { value: StoredHold, revision: c.fuze.TableRow.Identity } {
    const read = (try KV.apply(arena, client, .{ .get = .{ .object = original.metadata.object, .key = &try Store.holdKey(original, hold_token) } })).value;
    try r.same(read.interpretation.interpretation, original.metadata);
    if (read.value) |cell| {
        if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidExchangeHold;
        const parsed = (try p.Json.parseFromSlice(StoredHold, arena.allocator(), cell.value.atom.bytes)).value;
        try parsed.validate(original);
        try r.same(parsed.hold.token, hold_token);
        return .{ .value = parsed, .revision = read.revision orelse return error.InvalidExchangeHold };
    }
    return null;
}

pub fn readLineage(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, root_original: r.Original, ordinal: u32) !?r.Lineage {
    const read = (try KV.apply(arena, client, .{ .get = .{ .object = root_original.metadata.object, .key = &try Store.manifestKey(root_original, .lineage, .request, ordinal) } })).value;
    try r.same(read.interpretation.interpretation, root_original.metadata);
    if (read.value) |cell| {
        if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidExchangeLineage;
        const parsed = (try p.Json.parseFromSlice(r.Lineage, arena.allocator(), cell.value.atom.bytes)).value;
        try parsed.validate();
        try r.same(parsed.root, root_original.capture);
        try r.same(parsed.ordinal, ordinal);
        return parsed;
    }
    return null;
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
    if (self.token.?.receipt.binding.intent != .external) return error.InvalidExchangeHold;
    const reference = self.token.?.receipt.binding.intent.external.record;
    if (reference.format != c.DirectOwnedRecord.format) return error.InvalidExchangeHold;
    const raw = try c.DirectRecord.read(self.store.arena.allocator(), self.store.client, reference);
    const wrapper = (try p.Json.parseFromSlice(c.DirectOwnedRecord.Envelope, self.store.arena.allocator(), raw)).value;
    try wrapper.validate(reference);
    if (wrapper.format != original_format) return error.InvalidExchangeHold;
    const guarded = try wrapper.bytes.decode(self.store.arena.allocator(), c.DirectRecord.max_bytes);
    const request = (try p.Json.parseFromSlice(Request, self.store.arena.allocator(), try self.store.unguard(guarded, null))).value;
    try request.validate();
    _ = try self.store.unguard(guarded, request.original);
    try r.same(request.key, selected);
    self.request = request;
    self.token = try Store.retainOriginal(self.store.client, self.token.?);
    if (self.token.?.record) |progress_ref| {
        if (progress_ref.format != c.DirectProgressRecord.format) return error.InvalidExchangeHold;
        const progress_raw = try c.DirectRecord.read(self.store.arena.allocator(), self.store.client, progress_ref);
        const envelope = (try p.Json.parseFromSlice(c.DirectProgressRecord.Envelope, self.store.arena.allocator(), progress_raw)).value;
        try envelope.validate(progress_ref);
        if (envelope.advance.format != progress_format) return error.InvalidExchangeHold;
        const inner = try envelope.advance.bytes.decode(self.store.arena.allocator(), c.DirectRecord.max_bytes);
        self.progress = (try p.Json.parseFromSlice(Progress, self.store.arena.allocator(), try self.store.unguard(inner, request.original))).value;
        if (self.progress.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        if (self.progress.acquired) |rec| try rec.validate();
        if (self.progress.released) |rec| try rec.validate();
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
    const mutation = self.progress.mutation orelse return error.InvalidExchangeHold;
    const known = (try KV.apply(&self.store.arena, self.store.client, .{ .operation = mutation.binding })).operation;
    const receipt = known orelse (try KV.apply(&self.store.arena, self.store.client, .{ .mutate = mutation })).operation orelse return error.ExchangePublicationUnresolved;
    try r.same(receipt.binding, mutation.binding);
    try r.same(receipt.resulting.interpretation, original.metadata);
    if (receipt.transaction != null or receipt.outcome.affected != mutation.changes.len) return error.InvalidExchangeHold;
    self.progress.mutation = null;
    self.progress.phase = next_phase;
    try self.checkpoint();
}

pub fn step(self: *Self, selected: Token.Key) !Store.Result {
    try self.load(selected);
    const request = self.request.?;
    switch (self.progress.phase) {
        .complete => return .complete,
        .preparing_first => try self.prepareFirst(request),
        .publishing_first => try self.applySavedMutation(request.original, .stream_work),
        .stream_work => try self.executeStreamWork(request),
        .preparing_second => try self.prepareSecond(request),
        .publishing_second => try self.applySavedMutation(request.original, .complete),
    }
    return if (self.progress.phase == .complete) .complete else .pending;
}

fn pendingHoldFor(request: Request) struct { hold: r.Hold, from: u64 } {
    return switch (request.work) {
        .acquire => |w| .{
            .hold = .{
                .capture = request.original.capture,
                .token = w.token,
                .holder = w.holder,
                .purpose = w.purpose,
                .cut = w.cut,
                .acquire = request.operation(2),
                .release = null,
                .phase = .pending,
                .acquired = null,
                .released = null,
            },
            .from = w.from,
        },
        .followup => |w| .{
            .hold = .{
                .capture = request.original.capture,
                .token = w.lineage.hold,
                .holder = request.original.caller,
                .purpose = .descendant,
                .cut = w.cut,
                .acquire = request.operation(2),
                .release = null,
                .phase = .pending,
                .acquired = null,
                .released = null,
            },
            .from = w.from,
        },
        .release => unreachable,
    };
}

fn prepareFirst(self: *Self, request: Request) !void {
    const current = (try Store.readState(&self.store.arena, self.store.client, request.original, null)) orelse return error.InvalidExchangeProgress;
    const hold_token = request.holdToken();
    const existing_hold = try readHold(&self.store.arena, self.store.client, request.original, hold_token);
    switch (request.work) {
        .acquire, .followup => {
            const target = pendingHoldFor(request);
            if (existing_hold) |row| {
                if (row.value.hold.phase == .released or row.value.hold.phase == .releasing)
                    return error.ExchangeDependencyReleased;
                var expected_pending = target.hold;
                expected_pending.phase = row.value.hold.phase;
                expected_pending.acquired = row.value.hold.acquired;
                try r.same(row.value.hold, expected_pending);
                try r.same(row.value.from, target.from);
                if (request.work == .followup) {
                    const saved_lineage = (try readLineage(&self.store.arena, self.store.client, request.original, request.work.followup.lineage.ordinal)) orelse return error.InvalidExchangeLineage;
                    try r.same(saved_lineage, request.work.followup.lineage);
                }
                self.progress.phase = if (row.value.hold.phase == .held) .complete else .stream_work;
                try self.checkpoint();
                return;
            }
            if (current.state.model.retired) return error.ExchangeRetired;
            if (request.work == .acquire and request.work.acquire.purpose == .consumer and current.state.model.request_seal == null)
                return error.ExchangeNotSealed;
            var updated = current.state;
            if (request.work == .followup) {
                const flw = request.work.followup;
                if (try readLineage(&self.store.arena, self.store.client, request.original, flw.lineage.ordinal) != null)
                    return error.ExchangeConflict;
                updated.model = try updated.model.apply(.{ .expected_revision = updated.model.revision, .event = .followup }, "");
                if (updated.model.followups != flw.lineage.ordinal) return error.InvalidExchangeLineage;
            }
            updated.model = try updated.model.apply(.{
                .expected_revision = updated.model.revision,
                .event = .{ .hold = .{ .before = null, .after = target.hold } },
            }, "");
            try updated.validate();
            const stored_hold: StoredHold = .{
                .definition = p.Growth.current_definition,
                .hold = target.hold,
                .from = target.from,
                .receipt = null,
            };
            try stored_hold.validate(request.original);
            const state_key = try self.store.arena.allocator().create([32]u8);
            state_key.* = try Store.manifestKey(request.original, .state, .request, 0);
            const hold_key = try self.store.arena.allocator().create([32]u8);
            hold_key.* = try Store.holdKey(request.original, hold_token);
            var changes: [3]c.storage.KVPartition.Change = undefined;
            changes[0] = .{ .put = .{ .key = state_key, .value = .{ .value = .{ .atom = .{ .bytes = try self.store.encode(updated, r.record_bytes) } } }, .expect = .any, .expected_revision = current.revision } };
            changes[1] = .{ .put = .{ .key = hold_key, .value = .{ .value = .{ .atom = .{ .bytes = try self.store.encode(stored_hold, r.record_bytes) } } }, .expect = .absent } };
            var count: usize = 2;
            if (request.work == .followup) {
                const lineage_key = try self.store.arena.allocator().create([32]u8);
                lineage_key.* = try Store.manifestKey(request.original, .lineage, .request, request.work.followup.lineage.ordinal);
                changes[2] = .{ .put = .{ .key = lineage_key, .value = .{ .value = .{ .atom = .{ .bytes = try self.store.encode(request.work.followup.lineage, r.record_bytes) } } }, .expect = .absent } };
                count = 3;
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
        .release => |rel_work| {
            const row = existing_hold orelse return error.ExchangeDependency;
            try r.same(row.value.hold.holder, rel_work.holder);
            if (row.value.hold.acquire.principal != request.key.connection.principal) return error.InvalidStreamRelease;
            const release_op = request.operation(2);
            if (row.value.hold.phase == .released) {
                try r.same(row.value.hold.release, @as(?d.Operation, release_op));
                self.progress.phase = .complete;
                try self.checkpoint();
                return;
            }
            if (row.value.hold.phase == .releasing) {
                try r.same(row.value.hold.release, @as(?d.Operation, release_op));
                self.progress.phase = .stream_work;
                try self.checkpoint();
                return;
            }
            if (row.value.hold.phase != .held) return error.InvalidExchangeHold;
            var releasing_hold = row.value.hold;
            releasing_hold.phase = .releasing;
            releasing_hold.release = release_op;
            var updated = current.state;
            updated.model = try updated.model.apply(.{
                .expected_revision = updated.model.revision,
                .event = .{ .hold = .{ .before = row.value.hold, .after = releasing_hold } },
            }, "");
            try updated.validate();
            var updated_hold = row.value;
            updated_hold.hold = releasing_hold;
            try updated_hold.validate(request.original);
            const state_key = try self.store.arena.allocator().create([32]u8);
            state_key.* = try Store.manifestKey(request.original, .state, .request, 0);
            const hold_key = try self.store.arena.allocator().create([32]u8);
            hold_key.* = try Store.holdKey(request.original, hold_token);
            const changes = [_]c.storage.KVPartition.Change{
                .{ .put = .{ .key = state_key, .value = .{ .value = .{ .atom = .{ .bytes = try self.store.encode(updated, r.record_bytes) } } }, .expect = .any, .expected_revision = current.revision } },
                .{ .put = .{ .key = hold_key, .value = .{ .value = .{ .atom = .{ .bytes = try self.store.encode(updated_hold, r.record_bytes) } } }, .expect = .any, .expected_revision = row.revision } },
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
    }
}

fn executeStreamWork(self: *Self, request: Request) !void {
    switch (request.work) {
        .acquire, .followup => {
            const target = pendingHoldFor(request);
            const read_req: p.StreamRead.Request = .{
                .target = request.original.stream,
                .operation = request.operation(2),
                .group = null,
                .from = target.from,
                .until = target.hold.cut.next,
                .timestamp = null,
            };
            const result = try Stream.apply(&self.store.arena, self.store.client, .{ .mutate = .{ .work = .{ .consume = read_req } } });
            if (result == .recovering) return;
            if (result != .operation) return error.InvalidExchangeHold;
            const receipt = result.operation orelse return error.ExchangeReadUnresolved;
            if (receipt != .consume) return error.ExchangeReadUnresolved;
            try receipt.consume.requireRequest(read_req);
            self.progress.acquired = receipt.consume;
            self.progress.phase = .preparing_second;
            try self.checkpoint();
        },
        .release => {
            const row = (try readHold(&self.store.arena, self.store.client, request.original, request.holdToken())) orelse return error.ExchangeDependency;
            const handle = (row.value.receipt orelse return error.InvalidExchangeHold).handle();
            const rel_req: p.StreamRead.Release = .{
                .target = request.original.stream,
                .operation = request.operation(2),
                .read = handle,
            };
            const result = try Stream.apply(&self.store.arena, self.store.client, .{ .mutate = .{ .work = .{ .release = rel_req } } });
            if (result == .recovering) return;
            if (result != .operation) return error.InvalidExchangeHold;
            const receipt = result.operation orelse return error.ExchangeReadUnresolved;
            if (receipt != .release) return error.ExchangeReadUnresolved;
            try receipt.release.requireRelease(rel_req);
            self.progress.released = receipt.release;
            self.progress.phase = .preparing_second;
            try self.checkpoint();
        },
    }
}

fn prepareSecond(self: *Self, request: Request) !void {
    const current = (try Store.readState(&self.store.arena, self.store.client, request.original, null)) orelse return error.InvalidExchangeProgress;
    const hold_token = request.holdToken();
    const row = (try readHold(&self.store.arena, self.store.client, request.original, hold_token)) orelse return error.InvalidExchangeHold;
    var updated = current.state;
    var updated_hold = row.value;
    switch (request.work) {
        .acquire, .followup => {
            const rec = self.progress.acquired orelse return error.InvalidExchangeHold;
            const encoded_rec = try self.store.encode(rec, r.record_bytes);
            const content: d.Content = .{ .bytes = encoded_rec.len, .sha256 = r.digest(encoded_rec) };
            if (row.value.hold.phase == .held) {
                try r.same(row.value.hold.acquired, @as(?d.Content, content));
                self.progress.phase = .complete;
                try self.checkpoint();
                return;
            }
            if (row.value.hold.phase != .pending) return error.InvalidExchangeHold;
            var next_hold = row.value.hold;
            next_hold.phase = .held;
            next_hold.acquired = content;
            updated.model = try updated.model.apply(.{
                .expected_revision = updated.model.revision,
                .event = .{ .hold = .{ .before = row.value.hold, .after = next_hold } },
            }, "");
            updated_hold.hold = next_hold;
            updated_hold.receipt = rec;
        },
        .release => {
            const rec = self.progress.released orelse return error.InvalidExchangeHold;
            const encoded_rec = try self.store.encode(rec, r.record_bytes);
            const content: d.Content = .{ .bytes = encoded_rec.len, .sha256 = r.digest(encoded_rec) };
            if (row.value.hold.phase == .released) {
                try r.same(row.value.hold.released, @as(?d.Content, content));
                self.progress.phase = .complete;
                try self.checkpoint();
                return;
            }
            if (row.value.hold.phase != .releasing) return error.InvalidExchangeHold;
            var next_hold = row.value.hold;
            next_hold.phase = .released;
            next_hold.released = content;
            updated.model = try updated.model.apply(.{
                .expected_revision = updated.model.revision,
                .event = .{ .hold = .{ .before = row.value.hold, .after = next_hold } },
            }, "");
            updated_hold.hold = next_hold;
        },
    }
    try updated.validate();
    try updated_hold.validate(request.original);
    const state_key = try self.store.arena.allocator().create([32]u8);
    state_key.* = try Store.manifestKey(request.original, .state, .request, 0);
    const hold_key = try self.store.arena.allocator().create([32]u8);
    hold_key.* = try Store.holdKey(request.original, hold_token);
    const changes = [_]c.storage.KVPartition.Change{
        .{ .put = .{ .key = state_key, .value = .{ .value = .{ .atom = .{ .bytes = try self.store.encode(updated, r.record_bytes) } } }, .expect = .any, .expected_revision = current.revision } },
        .{ .put = .{ .key = hold_key, .value = .{ .value = .{ .atom = .{ .bytes = try self.store.encode(updated_hold, r.record_bytes) } } }, .expect = .any, .expected_revision = row.revision } },
    };
    self.progress.mutation = try KV.prepareMutation(&self.store.arena, .{
        .definition = p.Growth.current_definition,
        .identity = request.operation(3),
        .target = request.original.metadata.object,
        .action = .insert,
        .expected_definition = request.original.metadata,
        .expected_data = null,
        .intent = undefined,
    }, Store.spec, &changes);
    self.progress.phase = .publishing_second;
    try self.checkpoint();
}

//! Owned finite capture reads. Reopening starts a new traversal of the same
//! saved cut; it never splices a resumed prefix into an earlier result.
const std = @import("std");
const Store = @import("Store.zig");
const c = Store.c;
const p = c.protocol;
const r = @import("Records.zig");
const d = p.DataLifecycle;
const Token = c.DirectClientToken;
const KV = c.DirectKVClient;
const Stream = c.DirectStreamClient;
const Self = @This();
pub const original_format = c.DirectRecord.guarded_bit | 0x45585231;
pub const progress_format = c.DirectRecord.guarded_bit | 0x45584331;
pub const Saved = struct {
    definition: p.Growth.Definition,
    key: Token.Key,
    namespace: u64,
    base: u64,
    snapshot: Store.Snapshot,
    direction: r.Direction,
    read: p.StreamRead.Request,

    pub fn operation(self: Saved, slot: u8) d.Operation {
        std.debug.assert(slot < 32);
        return .{ .scope = self.key.connection.scope, .principal = self.key.connection.principal, .operation = self.base + slot };
    }
    pub fn validate(self: Saved) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.key.validate();
        try c.Model.nativeId(self.namespace);
        _ = try std.math.add(u64, self.base, 31);
        if (self.base == 0) return error.InvalidExchangeRead;
        try self.snapshot.head.validate();
        try self.snapshot.position.validate();
        try self.snapshot.revision.validate();
        try self.read.validate();
        try r.same(self.key, try Store.key(self.key.connection, self.key.account, self.operation(0)));
        try r.same(self.read.operation, self.operation(1));
        try self.read.target.requireSame(self.snapshot.head.original.stream);
        if (self.snapshot.head.sealed(self.direction) == null or self.read.until == null or self.read.group != null or
            self.read.timestamp != null or self.read.until.? <= self.read.from) return error.InvalidExchangeRead;
    }
};
pub const Progress = struct {
    definition: p.Growth.Definition,
    phase: enum { opening, open, closing, closed },
    read: ?p.StreamRead.Receipt,
    metadata: ?c.storage.TablePartition.SnapshotHandle,
    release: ?p.StreamRead.ReleaseReceipt,
    read_closed: bool,
    metadata_closed: bool,
    pub const initial: @This() = .{ .definition = p.Growth.current_definition, .phase = .opening, .read = null, .metadata = null, .release = null, .read_closed = false, .metadata_closed = false };
};
pub const Page = struct {
    /// Null is an empty bounded traversal page, never an empty captured member.
    member: ?r.Chunk,
    bytes: []const u8,
    complete: bool,
};
store: Store,
saved: Saved,
token: ?Token.Progress = null,
progress: Progress = Progress.initial,
cursor: ?p.StreamRead.Cursor = null,
coverage: r.Coverage,
failed: bool = false,

pub fn prepare(store: *Store, snapshot: Store.Snapshot, direction: r.Direction, namespace: u64, account: [32]u8, base: u64) !Saved {
    try snapshot.head.validate();
    try snapshot.position.validate();
    try snapshot.revision.validate();
    const seal = snapshot.head.sealed(direction) orelse return error.ExchangeNotSealed;
    store.reset();
    if (try Store.readState(&store.arena, store.client, snapshot.head.original, null)) |st| {
        if (st.state.model.retired) return error.ExchangeRetired;
    }
    const first = try store.descriptor(snapshot.head.original, direction, 0, null);
    const last = try store.descriptor(snapshot.head.original, direction, seal.coverage.chunks - 1, null);
    const value: Saved = .{ .definition = p.Growth.current_definition, .key = try Store.key(store.client.connection, account, .{ .scope = store.client.connection.scope, .principal = store.client.connection.principal, .operation = base }), .namespace = namespace, .base = base, .snapshot = snapshot, .direction = direction, .read = .{ .target = snapshot.head.original.stream, .operation = .{ .scope = store.client.connection.scope, .principal = store.client.connection.principal, .operation = try std.math.add(u64, base, 1) }, .group = null, .from = first.chunk.log_offset, .until = try std.math.add(u64, last.chunk.log_offset, 1), .timestamp = null } };
    try value.validate();
    return value;
}
pub fn init(allocator: std.mem.Allocator, client: c.DirectTableClient, saved: Saved) !Self {
    try saved.validate();
    try r.same(saved.key.connection, client.connection);
    return .{ .store = .init(allocator, client), .saved = saved, .coverage = try r.Coverage.initial(saved.snapshot.head.original, saved.direction) };
}
pub fn deinit(self: *Self) void {
    self.store.deinit();
    self.* = undefined;
}
/// Persist before acquisition. The caller also retains Saved until this call
/// resolves, including a reserved original whose bytes are not yet ready.
pub fn stage(self: *Self) !void {
    self.store.reset();
    const bytes = try self.store.encode(self.saved, Store.max_saved_bytes);
    const guarded = try self.store.guard(self.saved.snapshot.head.original, bytes);
    _ = try c.DirectOwnedRecord.stage(self.store.client, self.saved.key, self.saved.namespace, self.saved.base, r.digest(bytes), .{ .bytes = 4 * 1024 * 1024 }, original_format, guarded);
}
fn load(self: *Self) !void {
    self.store.reset();
    const response = try self.store.client.call(.{ .client_progress = .{ .inspect = self.saved.key } });
    defer response.deinit();
    self.token = response.value.result.client_progress.state orelse return error.ExchangeOriginalMissing;
    if (self.token.?.receipt.binding.intent != .external) return error.InvalidExchangeRead;
    const reference = self.token.?.receipt.binding.intent.external.record;
    const wrapper = (try p.Json.parseFromSlice(c.DirectOwnedRecord.Envelope, self.store.arena.allocator(), try c.DirectRecord.read(self.store.arena.allocator(), self.store.client, reference))).value;
    try wrapper.validate(reference);
    if (wrapper.format != original_format) return error.InvalidExchangeRead;
    const original = (try p.Json.parseFromSlice(Saved, self.store.arena.allocator(), try self.store.unguard(try wrapper.bytes.decode(self.store.arena.allocator(), c.DirectRecord.max_bytes), self.saved.snapshot.head.original))).value;
    try original.validate();
    try r.same(original, self.saved);
    self.token = try Store.retainOriginal(self.store.client, self.token.?);
    self.progress = Progress.initial;
    if (self.token.?.record) |record| {
        const envelope = (try p.Json.parseFromSlice(c.DirectProgressRecord.Envelope, self.store.arena.allocator(), try c.DirectRecord.read(self.store.arena.allocator(), self.store.client, record))).value;
        try envelope.validate(record);
        if (envelope.advance.format != progress_format) return error.InvalidExchangeRead;
        self.progress = (try p.Json.parseFromSlice(Progress, self.store.arena.allocator(), try self.store.unguard(try envelope.advance.bytes.decode(self.store.arena.allocator(), c.DirectRecord.max_bytes), self.saved.snapshot.head.original))).value;
        if (self.progress.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        if (self.progress.read) |read| try read.requireRequest(self.saved.read);
        if (self.progress.metadata) |metadata| {
            try metadata.content.validate();
            try r.same(metadata.owner, self.saved.operation(2));
        }
        if (self.progress.release) |released| {
            if (self.progress.read == null) return error.InvalidExchangeRead;
            try released.requireRelease(self.releaseWork());
        }
        if (self.progress.release != null and !self.progress.read_closed) return error.InvalidExchangeRead;
        if (self.progress.phase == .open and (self.progress.metadata == null or self.progress.read == null)) return error.InvalidExchangeRead;
        if (self.progress.phase == .closed and (!self.progress.read_closed or !self.progress.metadata_closed)) return error.InvalidExchangeRead;
    }
}
fn checkpoint(self: *Self) !void {
    const guarded = try self.store.guard(self.saved.snapshot.head.original, try self.store.encode(self.progress, Store.max_saved_bytes));
    self.token = try c.DirectProgressRecord.advance(self.store.client, .{ .key = self.saved.key, .expected = self.token.?.revision, .pending = self.progress.phase != .closed, .cancel = false, .format = progress_format, .bytes = try c.DirectTableProtocol.Binary.encode(self.store.arena.allocator(), guarded) });
}
fn fencedClient(self: *Self) !c.DirectTableClient {
    var result = self.store.client;
    result.lease = try Token.Lease.combine(result.lease, .{ .key = self.saved.key, .revision = self.token.?.revision });
    return result;
}
/// One bounded acquisition step. On uncertainty call again with the same Saved.
pub fn open(self: *Self) !bool {
    if (self.failed) return error.ExchangeReadFailed;
    try self.load();
    if (self.progress.phase == .closing or self.progress.phase == .closed) return error.ExchangeReadClosed;
    if (self.progress.read == null) {
        if (try Store.readState(&self.store.arena, try self.fencedClient(), self.saved.snapshot.head.original, null)) |st| {
            if (st.state.model.retired) return error.ExchangeRetired;
        }
        const acquired = try Stream.apply(&self.store.arena, try self.fencedClient(), .{ .mutate = .{ .work = .{ .consume = self.saved.read } } });
        if (acquired == .recovering) return false;
        if (acquired != .operation) return error.InvalidExchangeRead;
        const result = acquired.operation orelse return error.ExchangeReadUnresolved;
        if (result != .consume) return error.ExchangeReadUnresolved;
        try result.consume.requireRequest(self.saved.read);
        self.progress.read = result.consume;
        try self.checkpoint();
        return false;
    }
    if (self.progress.metadata == null) {
        const found = (try KV.apply(&self.store.arena, try self.fencedClient(), .{ .pin_status = .{ .object = self.saved.snapshot.head.original.metadata.object, .owner = self.saved.operation(2) } })).pin_status;
        if (found.released) return error.ExchangeReadClosed;
        self.progress.metadata = found.handle orelse (try KV.apply(&self.store.arena, try self.fencedClient(), .{ .pin = .{
            .object = self.saved.snapshot.head.original.metadata.object,
            .owner = self.saved.operation(2),
            .expected = self.saved.snapshot.position,
        } })).pin;
        try self.checkpoint();
        return false;
    }
    const original = self.saved.snapshot.head.original;
    const pinned = (try KV.apply(&self.store.arena, try self.fencedClient(), .{ .get = .{
        .object = original.metadata.object,
        .key = &try Store.manifestKey(original, .head, .request, 0),
        .source = self.progress.metadata,
    } })).value;
    try r.same(pinned.interpretation.interpretation, original.metadata);
    try r.same(pinned.revision orelse return error.InvalidExchangeRead, self.saved.snapshot.revision);
    const value = pinned.value orelse return error.InvalidExchangeRead;
    if (value != .value or value.value != .atom or value.value.atom != .bytes) return error.InvalidExchangeRead;
    const head = (try p.Json.parseFromSlice(Store.publication.Head, self.store.arena.allocator(), value.value.atom.bytes)).value;
    try head.validate();
    try r.same(head, self.saved.snapshot.head);
    if (self.progress.phase != .open) {
        if (try Store.readState(&self.store.arena, try self.fencedClient(), original, self.progress.metadata)) |st| {
            if (st.state.model.retired) return error.ExchangeRetired;
        }
        self.progress.phase = .open;
        try self.checkpoint();
    }
    if (self.cursor == null) {
        const opened = try Stream.apply(&self.store.arena, try self.fencedClient(), .{ .cursor = .{
            .target = self.saved.read.target,
            .read = self.progress.read.?.handle(),
        } });
        if (opened == .recovering) return false;
        if (opened != .cursor) return error.InvalidExchangeRead;
        self.cursor = opened.cursor;
    }
    try self.cursor.?.requireReceipt(self.progress.read.?);
    return true;
}
/// Returned bytes belong to output, including across subsequent calls/scratch
/// reuse. Completion requires the seal AND authenticated finite-read exhaustion.
pub fn next(self: *Self, output: std.mem.Allocator) !Page {
    if (self.failed) return error.ExchangeReadFailed;
    errdefer self.failed = true;
    try self.load();
    if (self.progress.phase != .open or self.cursor == null) return error.ExchangeReadClosed;
    const seal = self.saved.snapshot.head.sealed(self.saved.direction).?;
    var next_coverage = self.coverage;
    var result: Page = .{ .member = null, .bytes = &.{}, .complete = false };
    const observed = try Stream.apply(&self.store.arena, try self.fencedClient(), .{ .page = .{ .cursor = self.cursor.?, .limits = .{ .rows = 1, .encoded_bytes = 256 * 1024, .scanned_rows = 32 } } });
    if (observed == .recovering) return error.ExchangeReadUnresolved;
    if (observed != .page) return error.InvalidExchangeRead;
    const page = observed.page;
    try page.cursor.requireReceipt(self.progress.read.?);
    if (page.rows.len > 1) return error.InvalidExchangeRead;
    if (page.rows.len == 1) {
        const row = page.rows[0];
        try r.same(page.source.declaration.stored.declaration.interpretation, self.saved.read.target.interpretation);
        if (self.coverage.chunks >= seal.coverage.chunks) return error.InvalidExchangeCoverage;
        const descriptor = try self.store.descriptor(self.saved.snapshot.head.original, self.saved.direction, self.coverage.chunks, self.progress.metadata);
        if (row.offset > descriptor.chunk.log_offset) return error.ExchangeMemberMissing;
        if (row.offset == descriptor.chunk.log_offset) {
            if (row.tombstone or row.value.cells.len != 2) return error.InvalidExchangeChunk;
            for (row.value.cells) |cell| if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidExchangeChunk;
            try r.same(row.operation, descriptor.chunk.record.operation);
            try r.same(row.value.identity, try c.storage.TableDmlIntent.insertIdentity(descriptor.chunk.record.operation, 0));
            const member = (try p.Json.parseFromSlice(@import("Publication.zig").Preparation, self.store.arena.allocator(), row.value.cells[0].value.atom.bytes)).value;
            try member.requireChunk(descriptor.chunk);
            if (self.saved.direction == .response) try r.same(member.attempt, self.saved.snapshot.head.attempt);
            const bytes = row.value.cells[1].value.atom.bytes;
            next_coverage = try self.coverage.append(self.saved.snapshot.head.original, self.saved.direction, descriptor.chunk, bytes);
            result.member = descriptor.chunk;
            result.bytes = try output.dupe(u8, bytes);
        }
    }
    errdefer if (result.member != null) output.free(result.bytes);
    if (page.cursor.coverage.complete) {
        try seal.require(self.saved.snapshot.head.original, self.saved.direction, next_coverage);
        const witness = (try KV.apply(&self.store.arena, try self.fencedClient(), .{ .get = .{
            .object = self.saved.snapshot.head.original.metadata.object,
            .key = &try Store.manifestKey(self.saved.snapshot.head.original, .witness, self.saved.direction, 0),
            .source = self.progress.metadata,
        } })).value;
        try r.same(witness.interpretation.interpretation, self.saved.snapshot.head.original.metadata);
        const value = witness.value orelse return error.InvalidExchangeWitness;
        if (value != .value or value.value != .atom or value.value.atom != .bytes) return error.InvalidExchangeWitness;
        const bytes = value.value.atom.bytes;
        try r.same(seal.witness, .{ .bytes = bytes.len, .sha256 = r.digest(bytes) });
        result.complete = true;
    }
    // This single guarded read checks both object rights after all buffering,
    // including sparse, explicit-empty and repeated terminal pages.
    _ = try c.DirectRecord.read(self.store.arena.allocator(), try self.fencedClient(), self.token.?.receipt.binding.intent.external.record);
    self.coverage = next_coverage;
    self.cursor = page.cursor;
    return result;
}
fn releaseWork(self: *Self) p.StreamRead.Release {
    return .{ .target = self.saved.read.target, .operation = self.saved.operation(3), .read = self.progress.read.?.handle() };
}
/// Cleanup is explicit and can be resumed independently after denial/failure.
/// Closing fences old acquisition work before checking for missing pins.
pub fn close(self: *Self) !bool {
    try self.load();
    if (self.progress.phase == .closed) return true;
    if (self.progress.phase != .closing) {
        self.progress.phase = .closing;
        try self.checkpoint();
        return false;
    }
    if (!self.progress.read_closed) {
        if (self.progress.read == null) {
            const response = try (try self.fencedClient()).call(.{ .stream = .{ .cancel = .{ .consume = self.saved.read } } });
            defer response.deinit();
            if (response.value.result != .stream) return error.InvalidExchangeRead;
            if (response.value.result.stream == .recovering) return false;
            if (response.value.result.stream != .operation) return error.InvalidExchangeRead;
            const result = response.value.result.stream.operation orelse return error.ExchangeReadUnresolved;
            switch (result) {
                .closed => |closed| {
                    try closed.requireStream(.{ .consume = self.saved.read });
                    self.progress.read_closed = true;
                },
                .consume => |read| {
                    try read.requireRequest(self.saved.read);
                    self.progress.read = read;
                },
                else => return error.ExchangeReadUnresolved,
            }
        } else {
            const observed = try Stream.apply(&self.store.arena, try self.fencedClient(), .{ .mutate = .{ .work = .{ .release = self.releaseWork() } } });
            if (observed == .recovering) return false;
            if (observed != .operation) return error.InvalidExchangeRead;
            const released = observed.operation orelse return error.ExchangeReadUnresolved;
            if (released != .release) return error.ExchangeReadUnresolved;
            try released.release.requireRelease(self.releaseWork());
            self.progress.release = released.release;
            self.progress.read_closed = true;
        }
        try self.checkpoint();
        return false;
    }
    if (!self.progress.metadata_closed) {
        const status = (try KV.apply(&self.store.arena, try self.fencedClient(), .{ .pin_status = .{
            .object = self.saved.snapshot.head.original.metadata.object,
            .owner = self.saved.operation(2),
        } })).pin_status;
        if (status.handle) |handle| {
            if (self.progress.metadata) |known| try r.same(known, handle);
            self.progress.metadata = handle;
            if (!status.released) _ = try KV.apply(&self.store.arena, try self.fencedClient(), .{ .release = .{ .object = self.saved.snapshot.head.original.metadata.object, .source = handle } });
        }
        self.progress.metadata_closed = true;
        try self.checkpoint();
        return false;
    }
    self.progress.phase = .closed;
    try self.checkpoint();
    return true;
}

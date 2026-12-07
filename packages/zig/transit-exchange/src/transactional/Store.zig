//! Bounded explicit capture storage over signed direct database operations.
//! Step is recoverable work, not a scheduler, transport retry or effect permit.
const std = @import("std");
const data = @import("transit_data_client");
pub const c = data.catalog;
const p = c.protocol;
const d = p.DataLifecycle;
const r = @import("Records.zig");
pub const publication = @import("Publication.zig");
const Head = publication.Head;
const KV = c.DirectKVClient;
const Stream = c.DirectStreamClient;
const Tx = data.Transaction;
const Token = c.DirectClientToken;
const Self = @This();
pub const original_format = c.DirectRecord.guarded_bit | 0x45585331;
pub const progress_format = c.DirectRecord.guarded_bit | 0x45585031;
pub const max_saved_bytes = 512 * 1024;
pub const spec: c.storage.KVDeclaration.Spec = .{ .value_type = .binary, .nullable = false };
const columns = [_]c.fuze.TableSchema.Column{
    .{ .id = 1, .name = "member", .type = .binary, .nullable = false },
    .{ .id = 2, .name = "payload", .type = .binary, .nullable = false },
};
pub fn schema(object: u64) c.fuze.TableSchema.Schema {
    return .{ .object = object, .revision = 1, .next_column = 3, .columns = &columns, .primary_key = &.{} };
}
pub const Snapshot = struct { head: Head, revision: c.fuze.TableRow.Identity, position: d.Position };
pub const Request = struct {
    definition: p.Growth.Definition,
    original: r.Original,
    stream: c.DirectLog.Definition,
    key: Token.Key,
    namespace: u64,
    /// Caller reserves the entire [base, base+32) operation range.
    base: u64,
    before: ?Snapshot,
    work: union(enum) { create, append: publication.Preparation, seal: r.Direction },
    bytes: c.DirectTableProtocol.Binary,

    pub fn operation(self: Request, slot: u8) d.Operation {
        std.debug.assert(slot < 32);
        return .{ .scope = self.original.capture.scope, .principal = self.key.connection.principal, .operation = self.base + slot };
    }
    pub fn validate(self: Request, allocator: std.mem.Allocator) !void {
        if (self.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
        try self.original.validate();
        try self.key.validate();
        try self.key.connection.owner(self.original.capture);
        _ = try std.math.add(u64, self.base, 31);
        if (self.base == 0 or (self.original.capture.operation >= self.base and self.original.capture.operation - self.base < 32)) return error.ExchangeConflict;
        try self.stream.validate();
        try r.same(self.stream.stored.declaration.interpretation, self.original.stream.interpretation);
        const config = self.stream.stored.declaration.configuration;
        if (self.stream.kind() != .stream or self.namespace != self.stream.properties.namespace or
            config.retention.max_age_ms != null or config.policy.stream.compact_key_column != null) return error.UnsupportedExchangeStorage;
        if (self.before) |before| {
            try before.head.validate();
            try before.revision.validate();
            try before.position.validate();
            try r.same(before.head.original, self.original);
        }
        const bytes = try self.bytes.decode(allocator, r.chunk_bytes);
        switch (self.work) {
            .create => if (self.before != null or bytes.len != 0) return error.InvalidExchangePreparation,
            .append => |prepared| {
                try r.same(prepared.append, self.operation(4));
                _ = try (self.before orelse return error.InvalidExchangePreparation).head.prepare(prepared, bytes);
            },
            .seal => |direction| {
                _ = try (self.before orelse return error.InvalidExchangePreparation).head.seal(direction, bytes);
            },
        }
    }
};
pub const Descriptor = struct { chunk: r.Chunk, read: p.StreamRead.Receipt };
pub const Progress = struct {
    definition: p.Growth.Definition,
    phase: enum { writing, retaining, finalizing, publishing, complete, aborted },
    /// Exact atomic KV work is saved before publication, then observed by its
    /// original binding after any missing reply.
    publication: ?c.DirectKV.Mutation,
    transaction: ?Tx.State,
    /// Preserve the evaluated batch after the session clears pending work, so
    /// a replacement can distinguish a rejected prefix before settlement.
    batch: ?c.DirectTransactionRequest.StagedBatch,
    appended: ?p.StreamQueue.AppendReceipt,
    retained: ?p.StreamRead.Receipt,
    pub const initial: @This() = .{ .definition = p.Growth.current_definition, .phase = .writing, .publication = null, .transaction = null, .batch = null, .appended = null, .retained = null };
};
pub const Result = enum { pending, complete, aborted };

allocator: std.mem.Allocator,
client: c.DirectTableClient,
arena: std.heap.ArenaAllocator,
/// All pointed-to values below belong to arena for one explicit step.
request: ?Request = null,
token: ?Token.Progress = null,
progress: Progress = Progress.initial,
targets: [2]p.Transaction.Target = undefined,

pub fn init(allocator: std.mem.Allocator, client: c.DirectTableClient) Self {
    return .{ .allocator = allocator, .client = client, .arena = .init(allocator) };
}
pub fn deinit(self: *Self) void {
    self.arena.deinit();
    self.* = undefined;
}
pub fn reset(self: *Self) void {
    self.request = null;
    self.token = null;
    self.progress = Progress.initial;
    _ = self.arena.reset(.retain_capacity);
}
pub fn encode(self: *Self, value: anytype, limit: usize) ![]const u8 {
    return p.Json.valueAllocBounded(self.arena.allocator(), value, limit);
}
pub fn key(connection: c.DirectTableProtocol.Connection, account: [32]u8, operation: d.Operation) !Token.Key {
    try connection.owner(operation);
    const digest = try p.Json.hashBounded("transit.exchange.storage.token.v1", operation, 4096);
    return .{ .definition = p.Growth.current_definition, .connection = connection, .account = account, .token = digest[0..16].* };
}
pub const KeyKind = enum { head, member, witness, state, pending, failure, lineage, staging };
pub fn manifestKey(original: r.Original, kind: KeyKind, direction: r.Direction, ordinal: u64) ![32]u8 {
    return r.hash("transit.exchange.storage.key.v1", .{ .capture = original.capture, .kind = kind, .direction = direction, .ordinal = ordinal });
}
pub fn holdKey(original: r.Original, token: d.Operation) ![32]u8 {
    try original.validate();
    try r.scoped(token, original.capture.scope);
    return r.hash("transit.exchange.storage.hold.v1", .{ .capture = original.capture, .token = token });
}
pub fn snapshot(self: *Self, original: r.Original) !?Snapshot {
    self.reset();
    const read = (try KV.apply(&self.arena, self.client, .{ .get = .{ .object = original.metadata.object, .key = &try manifestKey(original, .head, .request, 0) } })).value;
    try r.same(read.interpretation.interpretation, original.metadata);
    if (read.value) |value| {
        if (value != .value or value.value != .atom or value.value.atom != .bytes) return error.InvalidExchangeHead;
        const head = (try p.Json.parseFromSlice(Head, self.arena.allocator(), value.value.atom.bytes)).value;
        try head.validate();
        try r.same(head.original, original);
        return .{ .head = head, .revision = read.revision orelse return error.InvalidExchangeHead, .position = read.position };
    }
    return null;
}
/// Caller-owned input only; stage persists the complete immutable work before
/// step may submit a data mutation. Repeat stage with exactly these bytes after
/// a reservation/upload failure. Never choose another base on an absent reply.
pub fn stage(self: *Self, request: Request) !Token.Key {
    self.reset();
    try request.validate(self.arena.allocator());
    try request.key.connection.owner(request.operation(0));
    try r.same(request.key, try key(request.key.connection, request.key.account, request.operation(0)));
    try r.same(request.key.connection, self.client.connection);
    try self.requireStorage(request);
    const bytes = try self.encode(request, max_saved_bytes);
    const guarded = try self.guard(request.original, bytes);
    _ = try c.DirectOwnedRecord.stage(self.client, request.key, request.namespace, request.base, r.digest(bytes), .{ .bytes = 4 * 1024 * 1024 }, original_format, guarded);
    return request.key;
}
fn requireStorage(self: *Self, request: Request) !void {
    const response = try self.client.call(.{ .log_lookup = .{ .namespace = request.namespace, .name = request.stream.properties.name.slice() } });
    defer response.deinit();
    const actual = response.value.result.log_lookup orelse return error.CatalogDefinitionChanged;
    try r.same(actual.declaration, request.stream);
    const bytes = try actual.schema.decode(self.arena.allocator(), c.fuze.TableSchema.max_bytes);
    const declared = (try c.fuze.TableSchema.decode(self.arena.allocator(), bytes)).schema;
    if (declared.columns.len != columns.len or declared.primary_key.len != 0 or declared.next_column != 3) return error.UnsupportedExchangeStorage;
    for (declared.columns, columns) |a, b| if (a.id != b.id or a.type != .binary or a.nullable or !std.mem.eql(u8, a.name, b.name)) return error.UnsupportedExchangeStorage;
    const metadata = (try KV.apply(&self.arena, self.client, .{ .observe = request.original.metadata.object })).definition;
    try r.same(metadata.interpretation.interpretation, request.original.metadata);
    if (metadata.namespace != request.namespace or metadata.spec.value_type != .binary or metadata.spec.nullable) return error.UnsupportedExchangeStorage;
}
pub fn guard(self: *Self, original: r.Original, bytes: []const u8) ![]const u8 {
    return c.DirectRecord.encodeGuarded(self.arena.allocator(), self.client.connection, &.{ original.metadata.object, original.stream.interpretation.object }, bytes);
}
pub fn unguard(self: *Self, bytes: []const u8, original: ?r.Original) ![]const u8 {
    const envelope = (try p.Json.parseFromSlice(c.DirectRecord.Guarded, self.arena.allocator(), bytes)).value;
    try envelope.validate(self.client.connection);
    if (original) |value| {
        if (envelope.objects.len != 2) return error.ExchangeConflict;
        try r.same(envelope.objects[0], value.metadata.object);
        try r.same(envelope.objects[1], value.stream.interpretation.object);
    }
    return envelope.payload.decode(self.arena.allocator(), max_saved_bytes);
}
fn load(self: *Self, selected: Token.Key) !void {
    const observed = try self.client.call(.{ .client_progress = .{ .inspect = selected } });
    defer observed.deinit();
    self.token = observed.value.result.client_progress.state orelse return error.ExchangeOriginalMissing;
    if (self.token.?.receipt.binding.intent != .external) return error.InvalidExchangePreparation;
    const original = self.token.?.receipt.binding.intent.external.record;
    if (original.format != c.DirectOwnedRecord.format) return error.InvalidExchangePreparation;
    const bytes = try c.DirectRecord.read(self.arena.allocator(), self.client, original);
    const wrapper = (try p.Json.parseFromSlice(c.DirectOwnedRecord.Envelope, self.arena.allocator(), bytes)).value;
    try wrapper.validate(original);
    if (wrapper.format != original_format) return error.InvalidExchangePreparation;
    const guarded = try wrapper.bytes.decode(self.arena.allocator(), c.DirectRecord.max_bytes);
    const request = (try p.Json.parseFromSlice(Request, self.arena.allocator(), try self.unguard(guarded, null))).value;
    try request.validate(self.arena.allocator());
    _ = try self.unguard(guarded, request.original);
    try r.same(request.key, selected);
    self.request = request;
    self.token = try retainOriginal(self.client, self.token.?);
    if (self.token.?.record) |reference| {
        if (reference.format != c.DirectProgressRecord.format) return error.InvalidExchangeProgress;
        const saved = (try p.Json.parseFromSlice(c.DirectProgressRecord.Envelope, self.arena.allocator(), try c.DirectRecord.read(self.arena.allocator(), self.client, reference))).value;
        try saved.validate(reference);
        if (saved.advance.format != progress_format) return error.InvalidExchangeProgress;
        const value = try saved.advance.bytes.decode(self.arena.allocator(), c.DirectRecord.max_bytes);
        self.progress = (try p.Json.parseFromSlice(Progress, self.arena.allocator(), try self.unguard(value, request.original))).value;
        if (self.progress.definition != p.Growth.current_definition) return error.IncompatibleDefinition;
    }
    if (self.progress.transaction) |transaction_state| {
        try transaction_state.validate();
        const slot: u8 = 1;
        try r.same(transaction_state.begin.operation, request.operation(slot));
        try r.same(transaction_state.settlement, request.operation(slot + 1));
        try r.same(transaction_state.begin.key, try key(self.client.connection, request.key.account, request.operation(slot)));
        if (self.progress.batch) |batch| {
            var original_batch = transaction_state;
            original_batch.batch = batch;
            original_batch.last_statement = 0;
            original_batch.command = null;
            try original_batch.validate();
        }
    }
    if (self.progress.appended) |receipt| {
        if (request.work != .append) return error.InvalidExchangeProgress;
        try receipt.requireAppend((try self.appendWork(request)).work.append);
    }
    if (self.progress.retained) |read| {
        const appended = self.progress.appended orelse return error.InvalidExchangeProgress;
        try read.requireRequest(.{ .target = request.original.stream, .operation = request.operation(5), .group = null, .from = appended.first, .until = appended.next, .timestamp = null });
    }
    if ((self.progress.phase == .retaining or self.progress.phase == .finalizing or self.progress.phase == .publishing) and request.work != .append) return error.InvalidExchangeProgress;
    if ((self.progress.phase == .finalizing or self.progress.phase == .publishing) and self.progress.retained == null) return error.InvalidExchangeProgress;
    if (self.progress.publication) |mutation| {
        if (request.work != .append or self.progress.retained == null or
            (self.progress.phase != .publishing and self.progress.phase != .complete)) return error.InvalidExchangeProgress;
        try mutation.validate(self.arena.allocator());
        try r.same(mutation.binding, (try self.metadataMutation(true)).binding);
    } else if (self.progress.phase == .publishing) return error.InvalidExchangeProgress;
}
fn checkpoint(self: *Self) !void {
    const guarded = try self.guard(self.request.?.original, try self.encode(self.progress, max_saved_bytes));
    const is_pending = self.progress.phase != .complete and self.progress.phase != .aborted;
    self.token = try c.DirectProgressRecord.advance(self.client, .{ .key = self.request.?.key, .expected = self.token.?.revision, .pending = is_pending, .cancel = false, .format = progress_format, .bytes = try c.DirectTableProtocol.Binary.encode(self.arena.allocator(), guarded) });
}
/// The initial storage profile retains originals permanently. Retirement needs
/// an explicit lifetime contract; completion never closes this recovery root.
pub fn retainOriginal(client: c.DirectTableClient, state: Token.Progress) !Token.Progress {
    const original = state.original orelse return error.InvalidExchangePreparation;
    return switch (original.phase) {
        .ready => c.DirectOwnedRecord.call(client, .{ .retain_original = .{ .key = state.receipt.binding.key, .expected = state.revision } }),
        .retained => state,
        else => error.ExchangeOriginalUnresolved,
    };
}
fn journal(raw: *anyopaque, previous: Tx.State, next: Tx.State, event: Tx.Event) !void {
    const self: *Self = @ptrCast(@alignCast(raw));
    const expected = try p.Json.hashBounded("transit.exchange.storage.tx.v1", self.progress.transaction.?, max_saved_bytes);
    try r.same(expected, try p.Json.hashBounded("transit.exchange.storage.tx.v1", previous, max_saved_bytes));
    if (event == .original) {
        // transaction() durably saves the initial state; load() recovers it.
        // Repeating begin observes that same original, without accumulating
        // identical recovery records on every bounded transaction step.
        try r.same(expected, try p.Json.hashBounded("transit.exchange.storage.tx.v1", next, max_saved_bytes));
        return;
    }
    self.progress.transaction = next;
    if (event == .batch) self.progress.batch = next.batch;
    try self.checkpoint();
}
pub fn step(self: *Self, selected: Token.Key) !Result {
    self.reset();
    try self.load(selected);
    const request = self.request.?;
    switch (self.progress.phase) {
        .complete => return .complete,
        .aborted => return .aborted,
        .writing => {
            try self.requireStorage(request);
            const settled = try self.transaction();
            if (settled) |committed| {
                if (!committed) self.progress.phase = .aborted else if (request.work == .append)
                    self.progress.phase = .retaining
                else
                    self.progress.phase = .complete;
                self.progress.transaction = null;
                self.progress.batch = null;
                try self.checkpoint();
            }
        },
        .finalizing => {
            try self.requireStorage(request);
            self.progress.publication = try self.metadataMutation(true);
            self.progress.phase = .publishing;
            try self.checkpoint();
        },
        .publishing => {
            const mutation = self.progress.publication orelse return error.InvalidExchangeProgress;
            // Observe before reapplying so an accepted publication survives a
            // lost reply even if other captures changed this KV meanwhile.
            const known = (try KV.apply(&self.arena, self.client, .{ .operation = mutation.binding })).operation;
            const receipt = known orelse (try KV.apply(&self.arena, self.client, .{ .mutate = mutation })).operation orelse return error.ExchangePublicationUnresolved;
            try r.same(receipt.binding, mutation.binding);
            try r.same(receipt.resulting.interpretation, request.original.metadata);
            if (receipt.transaction != null or receipt.outcome.affected != 2) return error.InvalidExchangeProgress;
            self.progress.phase = .complete;
            try self.checkpoint();
        },
        .retaining => {
            const append = try self.appendWork(request);
            const observed = try Stream.apply(&self.arena, self.client, .{ .operation = .{ .append = append.work.append } });
            if (observed == .recovering) return .pending;
            if (observed != .operation) return error.InvalidExchangeProgress;
            const receipt = observed.operation orelse return error.ExchangeAppendUnresolved;
            if (receipt != .append) return error.ExchangeAppendUnresolved;
            try r.same(receipt.append.append, append.work.append);
            self.progress.appended = receipt.append;
            const read: p.StreamRead.Request = .{ .target = request.original.stream, .operation = request.operation(5), .group = null, .from = receipt.append.first, .until = receipt.append.next, .timestamp = null };
            // The immutable original and verified append determine every byte
            // of this acquisition before dispatch, including after lost replies.
            const retained = try Stream.apply(&self.arena, self.client, .{ .mutate = .{ .work = .{ .consume = read } } });
            if (retained == .recovering) return .pending;
            if (retained != .operation) return error.InvalidExchangeProgress;
            const acquired = retained.operation orelse return error.ExchangeReadUnresolved;
            if (acquired != .consume) return error.ExchangeReadUnresolved;
            try acquired.consume.requireRequest(read);
            self.progress.retained = acquired.consume;
            self.progress.phase = .finalizing;
            try self.checkpoint();
        },
    }
    return switch (self.progress.phase) {
        .complete => .complete,
        .aborted => .aborted,
        else => .pending,
    };
}
fn transaction(self: *Self) !?bool {
    const request = self.request.?;
    const slot: u8 = 1;
    self.targets = .{
        .{ .object = request.original.metadata.object, .kind = .kv, .partition = null },
        .{ .object = request.original.stream.interpretation.object, .kind = .stream, .partition = request.original.stream.partition },
    };
    if (request.work == .append and self.targets[0].order(self.targets[1]) == .gt)
        std.mem.swap(p.Transaction.Target, &self.targets[0], &self.targets[1]);
    if (self.progress.transaction == null) {
        const identity = request.operation(slot);
        self.progress.transaction = .{ .begin = .{
            .key = try key(self.client.connection, request.key.account, identity),
            .operation = identity,
            .fingerprint = try r.hash("transit.exchange.storage.transaction.v1", request.key),
            .namespace = request.namespace,
            .mode = .serializable,
            .deadline = null,
            .execution = null,
            .selection = .{ .explicit_objects = self.targets[0..@as(usize, if (request.work == .append) 2 else 1)] },
            .limits = c.DirectTransaction.default_limits,
            .budget = .{},
        }, .settlement = request.operation(slot + 1) };
        try self.checkpoint();
    }
    var tx = try Tx.borrowed(self.progress.transaction.?, .{ .context = self, .save = journal });
    defer tx.deinit();
    _ = try tx.apply(self.client, .begin);
    const status = (try tx.apply(self.client, .inspect)).status;
    if (status.observation == .decided) {
        if (!status.cleanup_complete) {
            _ = try tx.apply(self.client, .{ .advance = 8 });
            return null;
        }
        return status.observation.decided.outcome == .committed;
    }
    if (!status.acquired) {
        _ = try tx.apply(self.client, .acquire);
        return null;
    }
    if (tx.state.hasPendingWork() or tx.state.command != null) {
        const result = try tx.apply(self.client, .{ .advance = 8 });
        if (result == .checkpoint_failed) return result.checkpoint_failed.cause;
        return null;
    }
    if (tx.state.last_statement != 0) {
        const batch = self.progress.batch orelse return error.InvalidExchangeProgress;
        const summary = try c.DirectTransactionSession.executeBatch(self.client, tx.state.begin.key, batch);
        _ = try tx.apply(self.client, .{ .settle = .{ .command = if (summary.rejection == null) .commit else .abort } });
        return null;
    }
    // A row revision alone cannot authenticate caller-supplied coverage or
    // seals. Bind the entire expected head to the transaction's accepted cut
    // before preparing a batch; ordinary CAS still fences later contention.
    if (!try self.matchesHead(&tx)) {
        _ = try tx.apply(self.client, .{ .settle = .{ .command = .abort } });
        return null;
    }
    const mutation = try self.metadataMutation(false);
    var writes: [2]Tx.Write = undefined;
    writes[0] = .{ .kv = mutation };
    if (request.work == .append) writes[1] = .{ .log = try self.appendWork(request) };
    const result = try tx.apply(self.client, .{ .write_batch = writes[0..@as(usize, if (request.work == .append) 2 else 1)] });
    if (result == .checkpoint_failed) return result.checkpoint_failed.cause;
    return null;
}
fn matchesHead(self: *Self, tx: *Tx) !bool {
    const request = self.request.?;
    const actual = (try tx.read(self.client, &self.arena, .{ .kv = .{
        .object = request.original.metadata.object,
        .key = &try manifestKey(request.original, .head, .request, 0),
        .expected = request.original.metadata,
    } })).kv;
    if (request.work == .create) return actual.value == null and actual.revision == null;
    const expected = request.before.?.head;
    const revision = request.before.?.revision;
    if (!std.meta.eql(actual.revision, @as(?c.fuze.TableRow.Identity, revision))) return false;
    const value = actual.value orelse return false;
    if (value != .value or value.value != .atom or value.value.atom != .bytes) return error.InvalidExchangeHead;
    const head = (try p.Json.parseFromSlice(Head, self.arena.allocator(), value.value.atom.bytes)).value;
    try head.validate();
    return std.meta.eql(head, expected);
}
fn appendWork(self: *Self, request: Request) !@FieldType(Tx.Write, "log") {
    const bytes = try request.bytes.decode(self.arena.allocator(), r.chunk_bytes);
    const member = try self.encode(request.work.append, r.record_bytes);
    const cells = [_]c.fuze.Types.Values.Cell{
        .{ .value = .{ .atom = .{ .bytes = member } } }, .{ .value = .{ .atom = .{ .bytes = bytes } } },
    };
    const buffer = try self.arena.allocator().alloc(u8, 256 * 1024);
    const payload = try c.storage.LogBatch.encode(schema(request.original.stream.interpretation.object.object), request.operation(4), .stream, &.{.{ .cells = &cells }}, buffer);
    return .{ .work = .{ .append = .{ .target = request.original.stream, .operation = request.operation(4), .kind = .stream, .producer = null, .rows = 1, .payload = c.storage.LogBatch.content(payload) } }, .payload = try c.DirectTableProtocol.Binary.encode(self.arena.allocator(), payload) };
}
pub fn descriptor(self: *Self, original: r.Original, direction: r.Direction, ordinal: u64, source: ?c.storage.TablePartition.SnapshotHandle) !Descriptor {
    const value = (try KV.apply(&self.arena, self.client, .{ .get = .{ .object = original.metadata.object, .key = &try manifestKey(original, .member, direction, ordinal), .source = source } })).value;
    try r.same(value.interpretation.interpretation, original.metadata);
    const cell = value.value orelse return error.ExchangeMemberMissing;
    if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidExchangeChunk;
    const encoded = cell.value.atom.bytes;
    const result = (try p.Json.parseFromSlice(Descriptor, self.arena.allocator(), encoded)).value;
    try result.chunk.validate();
    try result.read.validate();
    try r.same(result.chunk.capture, original.capture);
    try r.same(result.chunk.direction, direction);
    try r.same(result.chunk.ordinal, ordinal);
    try result.chunk.record.target.requireSame(original.stream);
    try r.same(result.chunk.cut, result.read.cut);
    if (result.read.request.from != result.chunk.log_offset or result.read.until != result.chunk.log_offset + 1) return error.InvalidExchangeChunk;
    return result;
}
fn metadataMutation(self: *Self, finalizing: bool) !c.DirectKV.Mutation {
    const request = self.request.?;
    const bytes = try request.bytes.decode(self.arena.allocator(), r.chunk_bytes);
    var head: Head = undefined;
    var expected: ?c.fuze.TableRow.Identity = null;
    var descriptor_value: ?Descriptor = null;
    if (request.before) |before| expected = before.revision;
    switch (request.work) {
        .create => head = try Head.init(request.original),
        .append => |prepared| {
            head = try request.before.?.head.prepare(prepared, bytes);
            if (finalizing) {
                const read = self.progress.retained orelse return error.ExchangeReadUnresolved;
                try read.requireRequest(.{ .target = request.original.stream, .operation = request.operation(5), .group = null, .from = self.progress.appended.?.first, .until = self.progress.appended.?.next, .timestamp = null });
                const chunk: r.Chunk = .{ .capture = prepared.capture, .direction = prepared.direction, .ordinal = prepared.ordinal, .kind = prepared.kind, .offset = prepared.offset, .length = prepared.length, .digest = prepared.digest, .record = .{ .target = request.original.stream, .operation = prepared.append, .ordinal = 0 }, .log_offset = self.progress.appended.?.first, .cut = read.cut };
                head = try head.finalize(chunk, bytes);
                descriptor_value = .{ .chunk = chunk, .read = read };
                // The prepared head is put ordinal zero of the original KV
                // statement. Its identity is stable before receipt observation.
                expected = try c.storage.TableDmlIntent.insertIdentity(request.operation(3), 0);
            }
        },
        .seal => |direction| head = try request.before.?.head.seal(direction, bytes),
    }
    const head_bytes = try self.encode(head, r.record_bytes);
    const head_key = try self.arena.allocator().create([32]u8);
    head_key.* = try manifestKey(request.original, .head, .request, 0);
    var changes: [2]c.storage.KVPartition.Change = undefined;
    changes[0] = .{ .put = .{ .key = head_key, .value = .{ .value = .{ .atom = .{ .bytes = head_bytes } } }, .expect = if (expected == null) .absent else .any, .expected_revision = expected } };
    var count: usize = 1;
    if (descriptor_value) |value| {
        const member_key = try self.arena.allocator().create([32]u8);
        member_key.* = try manifestKey(request.original, .member, value.chunk.direction, value.chunk.ordinal);
        changes[1] = .{ .put = .{ .key = member_key, .value = .{ .value = .{ .atom = .{ .bytes = try self.encode(value, r.record_bytes) } } }, .expect = .absent } };
        count = 2;
    } else if (request.work == .seal) {
        const witness_key = try self.arena.allocator().create([32]u8);
        witness_key.* = try manifestKey(request.original, .witness, request.work.seal, 0);
        changes[1] = .{ .put = .{ .key = witness_key, .value = .{ .value = .{ .atom = .{ .bytes = bytes } } }, .expect = .absent } };
        count = 2;
    }
    return KV.prepareMutation(&self.arena, .{ .definition = p.Growth.current_definition, .identity = request.operation(if (finalizing) 6 else 3), .target = request.original.metadata.object, .action = .insert, .expected_definition = request.original.metadata, .expected_data = null, .intent = undefined }, spec, changes[0..count]);
}

/// A bounded view over the catalog's pending directory. Entries retain their
/// original tokens; callers resume only this module's guarded format.
pub fn pending(client: c.DirectTableClient, scope: c.DirectRecord.Scope, after: ?u64) !Token.Page {
    const response = try client.call(.{ .client_progress = .{ .list = .{ .scope = scope, .after = after, .pending = true } } });
    defer response.deinit();
    return response.value.result.client_progress.page;
}

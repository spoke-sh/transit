//! Recover committed outbox admissions through a declared binary KV. Scheduling
//! and native effect authority keep their original independent decisions.
const std = @import("std");
const c = @import("transit_catalog");
const p = c.protocol;
const d = p.DataLifecycle;
const KV = @import("ControlKV.zig");
const Effect = @import("Effect.zig");
const Self = @This();

control: d.Definition,
outbox: p.StreamQueue.Partition,

const Key = [32]u8;
const capacity = 8;
const max_record_bytes = 64 * 1024;
const Row = KV.Row;

pub const Page = struct {
    number: u64,
    keys: [capacity]?Key,
    pub fn next(self: Page) !?u64 {
        return if (self.keys[capacity - 1] != null) try std.math.add(u64, self.number, 1) else null;
    }
};
pub const Original = struct {
    saved: Effect.Saved,
    ack: p.StreamQueue.Settlement,

    pub fn source(self: *const Original) p.EffectAdmission.Source {
        return self.saved.admission.signed.request.command.admit_effect.source;
    }
    fn validate(self: *const Original, store: Self) !void {
        try self.saved.validate();
        try self.ack.validate();
        const selection = self.saved.admission.cursor.receipt;
        const src = self.source();
        try store.outbox.requireSame(src.record.target);
        try store.outbox.requireSame(self.ack.lease.target);
        if (self.ack.action != .ack or self.ack.operation.principal != self.saved.connection.principal or
            !std.meta.eql(self.ack.lease.claim, selection.claim.operation) or
            self.ack.lease.offset != src.offset or self.ack.lease.expires_ms != selection.expires_ms)
            return error.InvalidEffectSource;
    }

    /// Resolve the exact row under current read rights before storing the ACK
    /// or interpreting its connector bytes. The claim alone omits lease epochs.
    pub fn selected(self: *const Original, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient) !c.DirectQueueClient.Row {
        if (!std.meta.eql(self.saved.connection, client.connection)) return error.InvalidEffectSource;
        return selectedRow(arena, client, self.saved.admission.cursor, self.source(), self.ack);
    }
};

fn selectedRow(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, cursor: p.QueueRead.Cursor, source: p.EffectAdmission.Source, ack: p.StreamQueue.Settlement) !c.DirectQueueClient.Row {
    try ack.validate();
    if (ack.action != .ack or ack.operation.principal != client.connection.principal) return error.InvalidEffectSource;
    const response = try c.DirectQueueClient.apply(arena, client, .{ .page = .{
        .cursor = cursor,
        .limits = .{ .rows = 1, .encoded_bytes = c.fuze.TableRow.max_bytes },
    } });
    if (response == .recovering) return error.ActorProgressUnresolved;
    if (response != .page or response.page.rows.len != 1 or !std.meta.eql(
        try response.page.effectSource(0),
        source,
    ) or !std.meta.eql(response.page.rows[0].lease.original, ack.lease)) return error.InvalidEffectSource;
    return response.page.rows[0];
}
pub const Reference = struct { state: d.Definition, id: u64, declaration: [32]u8 };
pub const Entry = struct {
    reference: ?Reference,
    original: Original,
    redelivery: ?p.StreamQueue.Settlement,
    effect: ?u64,
};
const Stored = struct {
    definition: p.Growth.Definition,
    directory: Self,
    value: union(enum) { count: u64, page: Page, entry: Entry },
};

fn rowKey(key: Key) [36]u8 {
    return "EXO1".* ++ key;
}
fn pageKey(number: u64) [12]u8 {
    var key: [12]u8 = undefined;
    key[0..4].* = "EXPg".*;
    std.mem.writeInt(u64, key[4..12], number, .big);
    return key;
}

fn decode(self: Self, allocator: std.mem.Allocator, row: Row, comptime field: std.meta.Tag(@FieldType(Stored, "value"))) !?@FieldType(@FieldType(Stored, "value"), @tagName(field)) {
    const bytes = row.bytes orelse return null;
    if (bytes.len > max_record_bytes) return error.InvalidEffectSource;
    const record = (try p.Json.parseFromSliceOwned(Stored, allocator, bytes)).value;
    if (!p.Json.eqlSlice(bytes, record) or record.definition != p.Growth.current_definition or !std.meta.eql(record.directory, self) or record.value != field)
        return error.InvalidEffectSource;
    return @field(record.value, @tagName(field));
}

fn put(self: Self, allocator: std.mem.Allocator, key: []const u8, row: Row, value: @FieldType(Stored, "value")) !c.storage.KVPartition.Change {
    const bytes = try p.Json.valueAllocBounded(allocator, Stored{ .definition = p.Growth.current_definition, .directory = self, .value = value }, max_record_bytes);
    return KV.put(key, row, bytes);
}

fn readEntry(self: Self, allocator: std.mem.Allocator, row: Row, key: Key) !?Entry {
    const entry = (try self.decode(allocator, row, .entry)) orelse return null;
    try entry.original.validate(self);
    const binding = try entry.original.source().commitment();
    if (!std.meta.eql(key, binding.key) or entry.effect == 0) return error.InvalidEffectSource;
    if (entry.redelivery) |ack| {
        try ack.validate();
        try self.outbox.requireSame(ack.lease.target);
        if (entry.effect == null or ack.action != .ack or ack.lease.offset != entry.original.source().offset or
            ack.lease.epoch <= entry.original.ack.lease.epoch) return error.InvalidEffectSource;
    }
    if (entry.reference) |reference| {
        try reference.state.validate();
        if (entry.effect == null or reference.id == 0 or !std.meta.eql(reference.state.object.scope, self.control.object.scope) or
            reference.state.object.branch != self.control.object.branch) return error.InvalidEffectSource;
    }
    return entry;
}

pub fn lookup(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, key: Key) !?Entry {
    return self.readEntry(arena.allocator(), try KV.read(self.control, arena, client, &rowKey(key)), key);
}

fn readPage(self: Self, allocator: std.mem.Allocator, row: Row, number: u64) !Page {
    const page = (try self.decode(allocator, row, .page)) orelse return .{ .number = number, .keys = @splat(null) };
    if (page.number != number) return error.InvalidEffectSource;
    var end = false;
    for (page.keys) |slot| {
        if (slot == null) end = true else if (end) return error.InvalidEffectSource;
    }
    return page;
}

pub fn pageAt(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, number: u64) !Page {
    const count_row = try KV.read(self.control, arena, client, "EXN1");
    const count = (try self.decode(arena.allocator(), count_row, .count)) orelse 0;
    const expected = if (number < count / capacity) capacity else if (number == count / capacity) count % capacity else 0;
    const page = try self.readPage(arena.allocator(), try KV.read(self.control, arena, client, &pageKey(number)), number);
    var used: usize = 0;
    for (page.keys) |value| if (value != null) {
        used += 1;
    };
    if (used != expected) {
        // Registrations only append. A different count revision can explain a
        // longer page between reads. Retry without advancing the scan cursor.
        const current = try KV.read(self.control, arena, client, "EXN1");
        if (used > expected and !std.meta.eql(current.revision, count_row.revision)) return error.TransactionConflict;
        return error.InvalidEffectSource;
    }
    return page;
}

/// Atomically publish the original, its index slot and the new registration
/// count. On a conditional conflict the caller can retry the same original.
pub fn register(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, original: Original) !Key {
    try original.validate(self);
    if (!std.meta.eql(client.connection, original.saved.connection)) return error.InvalidEffectSource;
    const binding = try original.source().commitment();
    if (try self.lookup(arena, client, binding.key)) |prior| {
        if (!std.meta.eql(binding, try prior.original.source().commitment())) return error.EffectSourceConflict;
        return binding.key;
    }
    _ = try original.selected(arena, client);
    const count_key = "EXN1";
    const count_row = try KV.read(self.control, arena, client, count_key);
    const count = (try self.decode(arena.allocator(), count_row, .count)) orelse 0;
    const slot = count % capacity;
    const number = count / capacity;
    const page_key = pageKey(number);
    const page_row = try KV.read(self.control, arena, client, &page_key);
    var page = try self.readPage(arena.allocator(), page_row, number);
    if (page.keys[slot] != null or (slot > 0 and page.keys[slot - 1] == null)) return error.TransactionConflict;
    page.keys[slot] = binding.key;
    const key = rowKey(binding.key);
    try KV.write(self.control, arena, client, &.{
        try self.put(arena.allocator(), count_key, count_row, .{ .count = try std.math.add(u64, count, 1) }),
        try self.put(arena.allocator(), &page_key, page_row, .{ .page = page }),
        try self.put(arena.allocator(), &key, .{ .bytes = null, .revision = null }, .{ .entry = .{ .original = original, .redelivery = null, .effect = null, .reference = null } }),
    });
    return binding.key;
}

/// Recover native authority separately from the scheduling decision. A null
/// observation permits only the persisted admission to be submitted.
pub fn resolve(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, key: Key) !p.Growth.Effect {
    const path = rowKey(key);
    const row = try KV.read(self.control, arena, client, &path);
    var entry = (try self.readEntry(arena.allocator(), row, key)) orelse return error.InvalidEffectSource;
    const saved = entry.original.saved;
    const effect = (try saved.inspect(client.authority, client.connection.principal, client.key)) orelse blk: {
        if (entry.effect != null) return error.EffectSourceConflict;
        const result = try saved.admit(arena, client);
        if (result == .recovering) return error.ActorProgressUnresolved;
        if (result != .effect_admission) return error.InvalidEffectSource;
        break :blk result.effect_admission.effect;
    };
    if (effect.source == null or effect.id == 0 or effect.pid != entry.original.source().execution.pid or
        !std.meta.eql(effect.source.?, try entry.original.source().commitment())) return error.EffectSourceConflict;
    if (entry.effect) |id| {
        if (id != effect.id) return error.EffectSourceConflict;
    } else {
        entry.effect = effect.id;
        try KV.write(self.control, arena, client, &.{try self.put(arena.allocator(), &path, row, .{ .entry = entry })});
        const current = (try saved.inspect(client.authority, client.connection.principal, client.key)) orelse return error.EffectSourceConflict;
        if (current.id != effect.id) return error.EffectSourceConflict;
        return current;
    }
    return effect;
}

/// The capture owner checks the selected intent and persists its descriptor
/// before linking it here. A replacement then needs only the directory.
pub fn link(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, key: Key, effect: u64, reference: Reference) !void {
    try reference.state.validate();
    try client.connection.object(reference.state.object);
    if (reference.id == 0) return error.InvalidEffectSource;
    const path = rowKey(key);
    const row = try KV.read(self.control, arena, client, &path);
    var entry = (try self.readEntry(arena.allocator(), row, key)) orelse return error.InvalidEffectSource;
    if (entry.effect != effect or effect == 0) return error.InvalidEffectSource;
    if (entry.reference) |prior| {
        if (!std.meta.eql(prior, reference)) return error.EffectSourceConflict;
        return;
    }
    entry.reference = reference;
    try KV.write(self.control, arena, client, &.{try self.put(arena.allocator(), &path, row, .{ .entry = entry })});
}

/// An ACK can be submitted only after the native mapping is discoverable.
pub fn acknowledge(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, key: Key) !p.StreamQueue.SettlementReceipt {
    _ = try self.resolve(arena, client, key);
    const entry = (try self.lookup(arena, client, key)) orelse return error.InvalidEffectSource;
    return settle(arena, client, entry.original.ack);
}

/// Save a new selection before ACKing a redelivered scheduling row. The first
/// signed native admission is immutable even if another lease owner takes over.
pub fn recordRedelivery(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, key: Key, cursor: p.QueueRead.Cursor, ack: p.StreamQueue.Settlement) !void {
    try ack.validate();
    if (ack.action != .ack or ack.operation.principal != client.connection.principal or
        !std.meta.eql(cursor.receipt.claim.operation, ack.lease.claim)) return error.InvalidEffectSource;
    const path = rowKey(key);
    const row = try KV.read(self.control, arena, client, &path);
    var entry = (try self.readEntry(arena.allocator(), row, key)) orelse return error.InvalidEffectSource;
    const previous = entry.redelivery orelse entry.original.ack;
    if (std.meta.eql(previous, ack)) return;
    if (entry.effect == null or ack.lease.epoch <= previous.lease.epoch) return error.InvalidEffectSource;
    _ = try selectedRow(arena, client, cursor, entry.original.source(), ack);
    entry.redelivery = ack;
    try KV.write(self.control, arena, client, &.{try self.put(arena.allocator(), &path, row, .{ .entry = entry })});
}

/// A stale worker can only submit the exact settlement it recovered. A newer
/// epoch in the directory must never silently substitute another worker's lease.
pub fn acknowledgeRedelivery(self: Self, arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, key: Key, ack: p.StreamQueue.Settlement) !p.StreamQueue.SettlementReceipt {
    const entry = (try self.lookup(arena, client, key)) orelse return error.InvalidEffectSource;
    if (entry.redelivery == null or !std.meta.eql(entry.redelivery.?, ack)) return error.InvalidEffectSource;
    _ = try self.resolve(arena, client, key);
    return settle(arena, client, ack);
}

fn settle(arena: *std.heap.ArenaAllocator, client: c.DirectTableClient, ack: p.StreamQueue.Settlement) !p.StreamQueue.SettlementReceipt {
    const result = try c.DirectQueueClient.apply(arena, client, .{ .mutate = .{ .work = .{ .settle = ack } } });
    if (result != .operation or result.operation == null) return error.ActorProgressUnresolved;
    if (result.operation.? == .closed) {
        const closure = result.operation.?.closed;
        try closure.requireQueue(.{ .settle = ack });
        if (closure.reason == .refused) switch (closure.reason.refused) {
            .lease_expired => return error.QueueLeaseExpired,
            .lease_fenced => return error.QueueLeaseFenced,
            else => {},
        };
        return error.QueueSettlementClosed;
    }
    if (result.operation.? != .settle) return error.InvalidEffectSource;
    const receipt = result.operation.?.settle;
    try receipt.requireSettlement(ack);
    return receipt;
}

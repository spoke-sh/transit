//! Paged, permanent terminal receipts. The publishing Table root is the only
//! decision. Index pages prepared before that append convey no authority.
const std = @import("std");
const c = @import("root.zig");
const r = @import("DirectCatalogRecords.zig");
const Store = @import("DirectCatalogStore.zig");
const Token = c.DirectClientToken;
const s = c.storage;
const pages = s.TreeStore.pages;
const Record = s.TablePartitionRecord;
pub const Index = Record.ClientIndex;
const Owner = struct { count: u64, generation: u64, position: u64, digest: [32]u8 };
const Self = @This();

store: *Store,
binding: Token.Binding,
operation_id: u64 = 0,
accepted: ?Token.Receipt = null,
candidate: ?Index = null,

// The exclusive owner has checked the original rights and loaded the exact
// staged request. A terminal decision never consumes a pending reservation.
pub fn reserve(self: *Self, quota: u64) !void {
    if (try self.store.totalTokens() >= quota) return error.ClientTokenCapacity;
    const budget = self.binding.budget;
    const total = (try self.store.clientUsage(self.store.root, self.binding.key)) orelse Token.Usage.initial(budget.limits);
    if (!std.meta.eql(total.limits, budget.limits)) return error.ClientBudgetConflict;
    if (total.operations >= @min(total.limits.operations, c.protocol.max_counter) or total.bytes > total.limits.bytes or
        budget.bytes > total.limits.bytes - total.bytes) return error.ClientTokenCapacity;
    self.operation_id = total.operations + 1;
}

pub fn generation(index: ?Index) u64 {
    return if (index) |root| root.generation else 0;
}

pub fn usage(store: *Store, key: Token.Key) !?Token.Usage {
    const index = store.table_tokens orelse return null;
    const value = try store.tree().get(index.accounts, try Token.usageKey(key)) orelse return null;
    return try r.fromValue(Token.Usage, store.allocator, value);
}

// Bound receipt encoding independently of page size. The first part names
// the exact length, and the remaining parts use domain-separated keys.
fn partKey(digest: [32]u8, part: u8) !pages.Key {
    if (part == 0) return pages.Key.init(&digest);
    return pages.Key.init(&r.hash(&("transit.table.receipt.part.v1\x00".* ++ digest ++ [1]u8{part})));
}

fn stage(store: *Store, receipt: Token.Receipt, digest: [32]u8) !pages.Reference {
    var buffer: [r.max_record_bytes]u8 = undefined;
    var writer: std.Io.Writer = .fixed(buffer[2..]);
    try std.json.Stringify.value(receipt, .{}, &writer);
    std.mem.writeInt(u16, buffer[0..2], @intCast(writer.end + 2), .little);
    var root: ?pages.Reference = if (store.table_tokens) |prior| prior.tokens else null;
    var chunks = std.mem.window(u8, buffer[0 .. writer.end + 2], 2048, 2048);
    var part: u8 = 0;
    while (chunks.next()) |bytes| : (part += 1) {
        const key = try partKey(digest, part);
        if (try store.tree().get(root, key) != null) return error.ClientTokenConflict;
        root = try store.tree().put(root, key, try pages.Value.init(bytes));
    }
    return root.?;
}

pub fn lookup(store: *Store, digest: [32]u8) !?Token.Progress {
    const index = store.table_tokens orelse return null;
    var buffer: [r.max_record_bytes]u8 = undefined;
    var remaining: usize = buffer.len;
    var at: usize = 0;
    var part: u8 = 0;
    while (remaining > 0) : (part += 1) {
        const value = try store.tree().get(index.tokens, try partKey(digest, part)) orelse {
            if (part == 0) return null;
            return error.InvalidClientToken;
        };
        if (part == 0) {
            if (value.len < 2) return error.InvalidClientToken;
            remaining = std.mem.readInt(u16, value.data[0..2], .little);
            if (remaining <= 2 or remaining > buffer.len) return error.InvalidClientToken;
        }
        if (value.len != @min(remaining, value.data.len)) return error.InvalidClientToken;
        @memcpy(buffer[at..][0..value.len], value.slice());
        at += value.len;
        remaining -= value.len;
    }
    const parsed = try std.json.parseFromSlice(Token.Receipt, store.allocator, buffer[2..at], .{});
    defer parsed.deinit();
    const receipt = parsed.value;
    try receipt.validate();
    if (receipt.table_result == null or !receipt.binding.key.connection.matches(store.root.configuration) or
        !std.mem.eql(u8, &digest, &try receipt.binding.key.digest())) return error.InvalidClientToken;
    return Token.Progress.initial(receipt);
}

pub fn byValue(store: *Store, value: pages.Value) !Token.Progress {
    if (value.len != 32) return error.InvalidClientToken;
    return try lookup(store, value.data[0..32].*) orelse error.InvalidClientToken;
}

pub fn prepare(context: *anyopaque, record: *const Record.Record) anyerror!Index {
    const self: *Self = @ptrCast(@alignCast(context));
    const ref = self.binding.intent.table;
    const store = self.store;
    const previous = store.table_tokens;
    const local = record.root.client_index;
    const pos = c.protocol.DataLifecycle.Position{ .partition = record.root.partition, .next_lsn = record.root.next_lsn };
    const result: Token.TableResult = switch (record.action) {
        .mutation => |item| blk: {
            try ref.binding.requireSame(item.binding);
            if (item.transaction != null or !std.meta.eql(item.outcome.position, pos)) return error.InvalidClientToken;
            break :blk .{ .committed = item.outcome };
        },
        .operation => |item| blk: {
            try ref.binding.requireSame(item.binding);
            if (item.phase != .rejected) return error.InvalidClientToken;
            break :blk .{ .rejected = item.reason };
        },
        else => return error.InvalidClientToken,
    };
    const receipt: Token.Receipt = .{ .binding = self.binding, .operation_id = self.operation_id, .table_result = result, .position = pos, .coordination = null };
    try receipt.validate();
    const key = self.binding.key;
    const digest = try key.digest();
    const before = (try usage(store, key)) orelse Token.Usage.initial(self.binding.budget.limits);
    const updated = try before.transition(null, Token.Progress.initial(receipt));
    const next = try std.math.add(u64, generation(previous), 1);
    const local_count = try std.math.add(u64, if (local) |old| old.local_count else 0, 1);
    const owner: Owner = .{ .count = local_count, .generation = next, .position = pos.next_lsn, .digest = digest };
    try checkOwner(store, pos.partition, local);
    const index: Index = .{
        .generation = next,
        .local_count = local_count,
        .next_lsn = pos.next_lsn,
        .tokens = try stage(store, receipt, digest),
        .operations = try store.tree().put(if (previous) |old| old.operations else null, try Token.accountKey(key.scope(), self.operation_id), try pages.Value.init(&digest)),
        .accounts = try store.tree().put(if (previous) |old| old.accounts else null, try Token.usageKey(key), try r.pageValue(updated)),
        .owners = try store.tree().put(if (previous) |old| old.owners else null, try r.idKey(pos.partition), try r.pageValue(owner)),
    };
    try store.index.flush();
    self.accepted = receipt;
    self.candidate = index;
    return index;
}

pub fn checkOwner(store: *Store, partition: u64, local: ?Index) !void {
    const newest = store.table_tokens orelse {
        if (local != null) return error.CatalogHistoryMissing;
        return;
    };
    const value = try store.tree().get(newest.owners, try r.idKey(partition)) orelse {
        if (local != null) return error.CatalogHistoryMissing;
        return;
    };
    const owner = try r.fromValue(Owner, store.allocator, value);
    const head = local orelse return error.CatalogHistoryMissing;
    if (head.local_count != owner.count or head.next_lsn != owner.position or head.generation != owner.generation or
        head.generation > newest.generation) return error.InvalidDirectCatalogHistory;
    const state = try lookup(store, owner.digest) orelse return error.CatalogHistoryMissing;
    if (state.revision.partition != partition or state.revision.next_lsn != owner.position) return error.InvalidDirectCatalogHistory;
}

/// Check every ordered reference, including pages outside the resident cache.
/// Account counters include outstanding split work and retained terminal work.
pub fn verify(store: *Store) !void {
    const root = store.table_tokens orelse return;
    var count: u64 = 0;
    var bytes: u128 = 0;
    var after: ?pages.Key = null;
    while (true) {
        const page = try store.tree().scan(root.operations, after);
        for (page.entries) |slot| {
            const entry = slot orelse break;
            const state = try byValue(store, entry.value);
            const key = state.receipt.binding.key;
            const expected = try Token.accountKey(key.scope(), state.id());
            if (!std.meta.eql(entry.key, expected) or try store.tree().get(store.root.client_operations, expected) != null or
                try store.tree().get(store.root.client_tokens, try pages.Key.init(&try key.digest())) != null) return error.InvalidDirectCatalogHistory;
            const totals = try store.clientUsage(store.root, key) orelse return error.InvalidDirectCatalogHistory;
            if (state.id() > totals.operations or totals.bytes < state.receipt.binding.budget.bytes) return error.InvalidDirectCatalogHistory;
            const owner_value = try store.tree().get(root.owners, try r.idKey(state.revision.partition)) orelse return error.CatalogHistoryMissing;
            const owner = try r.fromValue(Owner, store.allocator, owner_value);
            if (owner.position < state.revision.next_lsn) return error.InvalidDirectCatalogHistory;
            count = try std.math.add(u64, count, 1);
            bytes += state.receipt.binding.budget.bytes;
        }
        after = page.next orelse break;
    }
    if (count != root.generation) return error.CatalogHistoryMissing;

    // Also visit the complete charge directory. Terminal entries can carry
    // neither pending work nor transaction reservations. Use a wide total
    // because each individual account has its own u64 byte allowance.
    after = null;
    while (true) {
        const page = try store.tree().scan(root.accounts, after);
        for (page.entries) |slot| {
            const entry = slot orelse break;
            const charged = try r.fromValue(Token.Usage, store.allocator, entry.value);
            if (charged.operations == 0 or charged.operations > count or charged.bytes > bytes or charged.pending != 0 or
                !std.meta.eql(charged.transactions, Token.TransactionReservations.empty)) return error.InvalidDirectCatalogHistory;
            count -= charged.operations;
            bytes -= charged.bytes;
        }
        after = page.next orelse break;
    }
    if (count != 0 or bytes != 0) return error.CatalogHistoryMissing;
}

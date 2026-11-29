//! Verification and bounded lookup of the Table-owned part of the client directory.
//! The host excludes token admission during discovery and through each decision.
const std = @import("std");
const c = @import("root.zig");
const s = c.storage;
const T = c.DirectClientToken;
const D = c.DirectCatalog;
const routes = s.TableClientRoutes;
const pages = s.TreeStore.pages;
const d = c.protocol.DataLifecycle;

pub const Gate = struct {
    io: std.Io,
    mutex: *std.Io.Mutex,
    shared_reader: bool,
};

pub const Coverage = struct {
    phase: enum { select, verify, complete } = .select,
    cursor: D.ClientRecoveryCursor = .{},
    latest: ?routes.Root = null,
    seen: u64 = 0,
    epoch: ?u64 = null,

    pub fn advance(self: *Coverage, catalog: *D, guard: s.TablePartition.Guard, budget: u8) !bool {
        for (0..budget) |_| if (try self.step(catalog, guard)) return true;
        return false;
    }

    /// Select the latest accepted directory, then compare every routed original
    /// to its two entries. A failed read or fence check preserves the cursor.
    pub fn step(self: *Coverage, catalog: *D, guard: s.TablePartition.Guard) !bool {
        var next = self.*;
        const fence = try guard.acquire(guard.context);
        guard.release(guard.context);
        if (next.epoch) |epoch| {
            if (epoch != fence.writer_epoch) next = .{};
        }
        next.epoch = fence.writer_epoch;
        if (next.phase == .complete and catalog.store.root.routed_count <= next.seen) return true;
        if (next.phase == .complete) next = .{ .epoch = fence.writer_epoch };
        const result = try catalog.recoverClientStep(&next.cursor, if (next.phase == .select) c.protocol.max_counter else 0, guard);
        switch (next.phase) {
            .select => {
                if (result.directory) |root| {
                    if (next.latest == null or next.latest.?.last_id < root.last_id) next.latest = root else if (next.latest.?.last_id == root.last_id) return error.InvalidTableClientOriginal;
                }
                if (result.complete) next.phase = if (next.latest == null) .complete else .verify;
            },
            .verify => {
                if (result.accepted) |accepted| {
                    const binding = try T.Binding.fromTable(accepted.original, accepted.binding);
                    const id = accepted.original.operation_id;
                    const keys = (try binding.tableAdmission(id, null)).keys;
                    const tree = try catalog.routeTree();
                    const root = next.latest.?;
                    const pointer = try tree.get(root.tokens, try pages.Key.init(&keys.token)) orelse return error.InvalidTableClientOriginal;
                    if (!std.meta.eql(try s.TableEvidence.decodeReference(pointer), accepted.content)) return error.InvalidTableClientOriginal;
                    const digest = try tree.get(root.operations, keys.operation) orelse return error.InvalidTableClientOriginal;
                    if (!std.mem.eql(u8, digest.slice(), &keys.token) or try catalog.store.clientTokenIdentity(binding.key) != null or
                        try catalog.store.clientOperation(binding.key.scope(), id) != null) return error.InvalidTableClientOriginal;
                    next.seen += 1;
                }
                if (result.complete) {
                    if (next.seen != next.latest.?.count) return error.InvalidTableClientOriginal;
                    next.phase = .complete;
                }
            },
            .complete => unreachable,
        }
        if (next.phase == .complete) {
            if (catalog.store.root.routed_count > next.seen) return error.InvalidTableClientOriginal;
            const total = try std.math.add(u64, catalog.store.root.client_token_count, next.seen);
            if (next.latest) |root| if (root.last_id - 1 > total) return error.InvalidTableClientOriginal;
        }
        const final = try guard.acquire(guard.context);
        defer guard.release(guard.context);
        if (final.writer_epoch != next.epoch.?) return error.StaleStorageEpoch;
        self.* = next;
        return next.phase == .complete;
    }
};

fn read(catalog: *D, root: routes.Root, digest: [32]u8) !?T.TableCommit {
    const tree = try catalog.routeTree();
    const pointer = try tree.get(root.tokens, try pages.Key.init(&digest)) orelse return null;
    const record = try s.TableEvidence.load(catalog.allocator, catalog.data_objects, pointer);
    const original = (record.client orelse return error.InvalidTableClientOriginal).original;
    const binding = try T.Binding.fromTable(original, record.binding());
    if (original.operation_id > root.last_id or !std.mem.eql(u8, &digest, &try binding.key.digest())) return error.InvalidTableClientOriginal;
    var progress = T.Progress.initial(.{ .binding = binding, .operation_id = original.operation_id, .position = record.position, .coordination = null });
    progress.pending = false;
    try progress.validate();
    return .{ .progress = progress, .outcome = switch (record.evidence) {
        .operation => |op| .{ .rejected = op },
        .receipt => |accepted| .{ .committed = .{ .binding = accepted.receipt.binding, .resulting = accepted.resulting, .outcome = accepted.receipt.outcome, .transaction = accepted.receipt.transaction } },
    } };
}
pub fn decision(catalog: *D, root: ?routes.Root, key: T.Key) !?T.TableCommit {
    const found = try read(catalog, root orelse return null, try key.digest()) orelse return null;
    try found.progress.receipt.binding.key.requireSame(key);
    return found;
}
pub fn find(catalog: *D, root: ?routes.Root, key: T.Key) !?T.Progress {
    return (try decision(catalog, root, key) orelse return null).progress;
}
fn ordered(catalog: *D, root: routes.Root, scope: c.DirectRecord.Scope, id: u64, digest: pages.Value) !T.Progress {
    if (digest.len != 32) return error.InvalidTableClientOriginal;
    const state = (try read(catalog, root, digest.data[0..32].*) orelse return error.InvalidTableClientOriginal).progress;
    if (state.id() != id or !std.meta.eql(state.receipt.binding.key.scope(), scope)) return error.DataIdentityConflict;
    return state;
}
pub fn operation(catalog: *D, entry: ?routes.Root, scope: c.DirectRecord.Scope, id: u64) !?T.Progress {
    const root = entry orelse return null;
    const digest = try (try catalog.routeTree()).get(root.operations, try T.accountKey(scope, id)) orelse return null;
    return try ordered(catalog, root, scope, id, digest);
}

pub fn page(catalog: *D, root: routes.Root, selection: T.Selection, normal: T.Page) !T.Page {
    if (selection.pending) return normal;
    const after = try T.accountKey(selection.scope, selection.after orelse 0);
    const prefix = after.data[0..24];
    const found = try (try catalog.routeTree()).scan(root.operations, after);
    var result: T.Page = .{};
    var left: usize = 0;
    var right: usize = 0;
    for (&result.entries) |*slot| {
        const a = normal.entries[left];
        const candidate = found.entries[right];
        const b = if (candidate) |item| blk: {
            if (item.key.len != 32) return error.InvalidTableClientOriginal;
            if (!std.mem.eql(u8, item.key.data[0..24], prefix)) break :blk null;
            break :blk std.mem.readInt(u64, item.key.data[24..32], .big);
        } else null;
        if (a == null and b == null) return result;
        if (a != null and a.?.id() == b) return error.InvalidTableClientOriginal;
        if (a != null and (b == null or a.?.id() < b.?)) {
            slot.* = a;
            left += 1;
        } else {
            slot.* = try ordered(catalog, root, selection.scope, b.?, candidate.?.value);
            right += 1;
        }
    }
    if ((left < normal.entries.len and normal.entries[left] != null) or normal.next != null or
        (right < found.entries.len and found.entries[right] != null and std.mem.eql(u8, found.entries[right].?.key.data[0..24], prefix)) or
        (right == found.entries.len and found.next != null)) result.next = result.entries[result.entries.len - 1].?.id();
    return result;
}

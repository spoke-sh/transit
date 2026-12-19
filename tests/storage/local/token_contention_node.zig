//! Local node with an observation point inside the directory fence. Only this
//! test executable supplies the probe. The driver owns a private directory and
//! arms it after staging, with maintenance disabled and no other writers.
const std = @import("std");
const node = @import("transit_node");
const backend = @import("transit_backend_local");
const c = @import("transit_catalog");
const Log = c.storage.TransitLog;
const Objects = c.storage.TransitObjectStore;
const Action = c.DirectTableProtocol.Action;
const Probe = @This();
pub const token_contention = Probe;

var io: std.Io = undefined;
var dir: std.Io.Dir = undefined;
var waiting = std.atomic.Value(bool).init(false);
var syncs = std.atomic.Value(u64).init(0);
var puts = std.atomic.Value(u64).init(0);

fn event(comptime fmt: []const u8, args: anytype) void {
    std.debug.print("TOKEN " ++ fmt ++ "\n", args);
}

fn take(name: []const u8) !bool {
    dir.deleteFile(io, name) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    return true;
}

fn pause(comptime label: []const u8) !void {
    event(label, .{});
    for (0..1500) |_| {
        if (try take("release")) return;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    return error.TestBarrierTimeout;
}

fn operation(action: *const Action) ?u64 {
    if (action.* != .client_token) return null;
    return switch (action.client_token) {
        .commit_table => |binding| binding.intent.table.binding.identity.operation,
        .bind => |binding| binding.intent.workload.identity().operation,
        .lookup => null,
    };
}

pub fn contend(lock: *std.Io.RwLock, action: *const Action) !void {
    const id = operation(action) orelse return;
    if (!waiting.load(.acquire)) return;
    if (lock.tryLock(io)) {
        lock.unlock(io);
        return error.UnfencedAdmission;
    }
    event("blocked {d}", .{id});
}

pub fn acquired(action: *const Action) void {
    if (operation(action)) |id| event("acquired {d}", .{id});
}

pub fn published(action: *const Action, recovery: *const c.DirectCatalog.RecoveryState) void {
    if (operation(action)) |id| event("exit {d} {d} {d}", .{ id, recovery.root.next_lsn, if (recovery.table_tokens) |index| index.generation else 0 });
}

pub fn resident(action: *const Action, index: usize) !void {
    if (action.* != .client_token) return;
    if (operation(action)) |id| event("slot {d} {d}", .{ id, index });
    if (action.client_token == .lookup and try take("hold")) try pause("reading");
}

pub fn observed(action: *const Action, catalog: *c.DirectCatalog, index: usize) void {
    if (action.* != .client_token or action.client_token != .lookup) return;
    const key = action.client_token.lookup;
    const store = &catalog.store;
    const usage = (store.clientUsage(store.root, key) catch @panic("unreadable account")) orelse return;
    event("usage {d} {d} {d} {d} {d} {d} {d} {d} {d} {d}", .{
        key.account[0], usage.operations,    usage.bytes,                                               usage.pending,          usage.transactions.count,
        index,          store.root.next_lsn, if (store.table_tokens) |tokens| tokens.generation else 0, syncs.load(.monotonic), puts.load(.monotonic),
    });
}

fn original(context: *anyopaque) *backend.DataStore {
    return @ptrCast(@alignCast(context));
}

fn append(context: *anyopaque, id: u64, expected: ?u64, writer: u64, policy: u64, kind: Log.FrameKind, payload: []const u8) !Log.AppendReceipt {
    event("attempt {d} {d} {s}", .{ id, expected.?, @tagName(kind) });
    if (try take("arm")) {
        waiting.store(true, .release);
        defer waiting.store(false, .release);
        try pause("paused");
    }
    const receipt = try original(context).log().vtable.append(context, id, expected, writer, policy, kind, payload);
    event("append {d} {d} {s}", .{ id, receipt.next_lsn, @tagName(kind) });
    return receipt;
}

fn put(context: *anyopaque, key: []const u8, bytes: []const u8, hash: [32]u8) !Objects.ObjectMeta {
    const meta = try original(context).objects().vtable.putImmutable(context, key, bytes, hash);
    _ = puts.fetchAdd(1, .monotonic);
    return meta;
}

fn batch(context: *anyopaque, items: []const Objects.ImmutablePut, output: []Objects.ObjectMeta) !void {
    try original(context).objects().vtable.putImmutableBatch.?(context, items, output);
    _ = puts.fetchAdd(items.len, .monotonic);
}

// Keep the provider context and every unobserved call unchanged.
pub fn log(store: *backend.DataStore) Log.Log {
    const table = comptime blk: {
        var dummy: backend.DataStore = undefined;
        var vtable = dummy.log().vtable.*;
        vtable.append = append;
        break :blk vtable;
    };
    return .{ .context = store, .vtable = &table };
}

pub fn objects(store: *backend.DataStore) Objects.ObjectStore {
    const table = comptime blk: {
        var dummy: backend.DataStore = undefined;
        var vtable = dummy.objects().vtable.*;
        vtable.putImmutable = put;
        vtable.putImmutableBatch = batch;
        break :blk vtable;
    };
    return .{ .context = store, .vtable = &table };
}

fn sync(context: ?*anyopaque, file: std.Io.File) std.Io.File.SyncError!void {
    try io.vtable.fileSync(context, file);
    _ = syncs.fetchAdd(1, .monotonic);
}

pub fn main(init: std.process.Init) !void {
    io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    dir = try std.Io.Dir.cwd().openDir(io, std.fs.path.dirname(args[1]).?, .{});
    defer dir.close(io);
    var vtable = io.vtable.*;
    vtable.fileSync = sync;
    var modified = init;
    modified.io.vtable = &vtable;
    try node.main(modified);
}

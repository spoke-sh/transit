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
const interruption = @import("append_interruption.zig");
pub const token_contention = Probe;
threadlocal var current: ?u64 = null;

pub fn beforeReopen() void {
    interruption.barrier(.fail_sync);
}

var io: std.Io = undefined;
var dir: std.Io.Dir = undefined;
var waiting = std.atomic.Value(bool).init(false);
var syncs = std.atomic.Value(u64).init(0);
var puts = std.atomic.Value(u64).init(0);

// A formatted stderr line can interleave with the node's structured logs.
// Keep probe records together across workers and reopen at the previous end.
// Use the original I/O so a probe write cannot trigger a WAL interruption.
var trace: std.Io.File = undefined;
var trace_offset: u64 = undefined;
var trace_lock: std.Io.Mutex = .init;

pub fn event(comptime fmt: []const u8, args: anytype) void {
    var buffer: [512]u8 = undefined;
    const line = std.fmt.bufPrint(&buffer, "TOKEN " ++ fmt ++ "\n", args) catch @panic("token event too large");
    trace_lock.lockUncancelable(io);
    defer trace_lock.unlock(io);
    trace.writePositionalAll(io, line, trace_offset) catch @panic("token event write failed");
    trace_offset += line.len;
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
        .commit_table, .bind => |binding| binding.intent.identity().operation,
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
    current = operation(action);
    if (current) |id| event("acquired {d}", .{id});
}

pub fn published(action: *const Action, recovery: *const c.DirectCatalog.RecoveryState) void {
    if (operation(action)) |id| event("exit {d} {d} {d}", .{ id, recovery.root.next_lsn, if (recovery.table_tokens) |index| index.generation else 0 });
}

// Pause the real signed path without substituting a policy observation or
// disabling its ordinary retry logic. The native admin uses another lane.
pub fn buffered(action: *const Action) !void {
    if (decisions and action.* == .client_token and action.client_token == .commit_table and try take("revoke-reset")) {
        event("materialized-reset {d}", .{operation(action).?});
        try pause("buffered");
    }
    if (!capacity or (action.* != .client_token and action.* != .client_progress)) return;
    if (try take("revoke")) {
        const tag = if (action.* == .client_token) @tagName(action.client_token) else @tagName(action.client_progress);
        event("materialized {s}", .{tag});
        try pause("buffered");
    }
}

// The negative startup run has a 1 MiB ordinary parent. Keep its remaining
// bytes charged during the real Catalog recovery, then release on unwind.
pub fn holdStartup(catalog: *c.DirectCatalog) !?[]u8 {
    if (!capacity or !try take("starve")) return null;
    const cached = catalog.store.index.residentBytes();
    const held = try catalog.allocator.alloc(u8, 1024 * 1024 - cached);
    event("pressure {d} {d}", .{ cached, held.len });
    return held;
}

pub fn recoveryFailure(err: anyerror) void {
    if (capacity) event("startup-failure {s}", .{@errorName(err)});
}

// Mark only the disposable resident as requiring reconciliation. The ordinary
// refresh path must rebuild from the same disk files before answering.
pub fn beforeRefresh(action: *const Action, catalog: *c.DirectCatalog) !void {
    if (capacity and action.* == .client_token and action.client_token == .lookup and try take("reconcile")) {
        catalog.store.recovery_required = true;
        event("reconcile", .{});
    }
}

pub fn delivery(bytes: usize) !void {
    if (capacity and try take("deliver")) {
        event("retained {d}", .{bytes});
        try pause("delivering");
    }
}

pub fn resident(action: *const Action, index: usize) !void {
    if (action.* != .client_token) return;
    if (operation(action)) |id| event("slot {d} {d}", .{ id, index });
    if (action.client_token == .lookup and try take("hold")) try pause("reading");
}

// The capacity fixture inspects the same account from the ordinary lookup
// path and a reserved transaction control. Only the test binary reads this
// directory alongside the signed operation. These observations never go on wire.
var capacity = false;
var decisions = false;
pub fn observed(action: *const Action, catalog: *c.DirectCatalog, control: bool, index: usize, residents: anytype) void {
    if (decisions and action.* == .client_progress and action.client_progress == .inspect) {
        const key = action.client_progress.inspect;
        const store = &catalog.store;
        const usage = (store.clientUsage(store.root, key) catch @panic("unreadable account")) orelse return;
        event("inspect {s} {s} {d} {d} {d}", .{
            std.fmt.bytesToHex(key.account, .lower), std.fmt.bytesToHex(key.token, .lower), usage.operations, usage.bytes, usage.pending,
        });
    }
    if (capacity) {
        const selected = switch (action.*) {
            .client_token => |value| if (value == .lookup) value.lookup else return,
            .transaction => |value| if (value == .inspect) value.inspect else return,
            else => return,
        };
        report(catalog, selected, control, index, residents) catch @panic("capacity observation failed");
        return;
    }
    if (action.* != .client_token or action.client_token != .lookup) return;
    const key = action.client_token.lookup;
    const store = &catalog.store;
    const usage = (store.clientUsage(store.root, key) catch @panic("unreadable account")) orelse return;
    event("usage {d} {d} {d} {d} {d} {d} {d} {d} {d} {d}", .{
        key.account[0], usage.operations,    usage.bytes,                                               usage.pending,          usage.transactions.count,
        index,          store.root.next_lsn, if (store.table_tokens) |tokens| tokens.generation else 0, syncs.load(.monotonic), puts.load(.monotonic),
    });
}

fn report(catalog: *c.DirectCatalog, selected: c.DirectClientToken.Key, control: bool, index: usize, residents: anytype) !void {
    const store = &catalog.store;
    var key = selected;
    // Operation 720001 uses token 4 in account 61. A transaction inspection
    // selects that same account even though the transaction key is different.
    if (control) key.token = @splat(4);
    const receipt = try store.clientTokenState(key);
    const usage = (try store.clientUsage(store.root, key)) orelse c.DirectClientToken.Usage.initial(.{});
    const tx = usage.transactions;
    const pool = if (control) &residents.control else &residents.data;
    event("account {d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d}", .{
        key.account[0],                                            key.token[0],                           @intFromBool(control),                                                         index,                    store.root.next_lsn,
        if (store.table_tokens) |tokens| tokens.generation else 0, if (receipt) |state| state.id() else 0, if (receipt) |state| state.receipt.binding.intent.identity().operation else 0, try store.totalTokens(),  usage.operations,
        usage.bytes,                                               usage.pending,                          tx.count,                                                                      tx.resident_bytes,        tx.workspace_bytes,
        tx.participants,                                           tx.statements,                          tx.savepoints,                                                                 pool.used.load(.acquire), pool.peak.load(.acquire),
        pool.limit,
    });
}

fn original(context: *anyopaque) *backend.DataStore {
    return @ptrCast(@alignCast(context));
}

fn append(context: *anyopaque, id: u64, expected: ?u64, writer: u64, policy: u64, kind: Log.FrameKind, payload: []const u8) !Log.AppendReceipt {
    event("attempt {d} {d} {s}", .{ id, expected.?, @tagName(kind) });
    const armed = try take("arm");
    if (armed) {
        waiting.store(true, .release);
        defer waiting.store(false, .release);
        try pause("paused");
        try interruption.begin(current, id, expected);
    }
    defer interruption.end();
    const owner = original(context).log();
    const receipt = owner.vtable.append(context, id, expected, writer, policy, kind, payload) catch |err| {
        if (armed and err == error.InputOutput) {
            try std.testing.expectError(error.WalRecoveryRequired, owner.tail(id));
            event("poisoned", .{});
        }
        return err;
    };
    if (armed) interruption.barrier(.returned);
    event("append {d} {d} {s}", .{ id, receipt.next_lsn, @tagName(kind) });
    return receipt;
}

fn read(context: *anyopaque, allocator: std.mem.Allocator, id: u64, from: u64, count: usize) !Log.Log.OwnedBatch {
    const frames = try original(context).log().read(allocator, id, from, count);
    if (id == 2) for (frames.frames) |frame| {
        if (frame.header.lsn == 2 and frame.header.kind == .row_delta) interruption.barrier(.rebuild);
    };
    return frames;
}

fn put(context: *anyopaque, key: []const u8, bytes: []const u8, hash: [32]u8) !Objects.ObjectMeta {
    const meta = try original(context).objects().vtable.putImmutable(context, key, bytes, hash);
    _ = puts.fetchAdd(1, .monotonic);
    if (decisions) event("puts {d}", .{1});
    return meta;
}

fn batch(context: *anyopaque, items: []const Objects.ImmutablePut, output: []Objects.ObjectMeta) !void {
    try original(context).objects().vtable.putImmutableBatch.?(context, items, output);
    _ = puts.fetchAdd(items.len, .monotonic);
    if (decisions) event("puts {d}", .{items.len});
}

// Keep the provider context and every unobserved call unchanged.
pub fn log(store: *backend.DataStore) Log.Log {
    const table = comptime blk: {
        var dummy: backend.DataStore = undefined;
        var vtable = dummy.log().vtable.*;
        vtable.append = append;
        vtable.read = read;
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
    try interruption.sync(io, context, file);
    _ = syncs.fetchAdd(1, .monotonic);
    if (decisions) event("sync", .{});
}

pub fn main(init: std.process.Init) !void {
    io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 3 and std.mem.eql(u8, args[1], "--inspect-decisions"))
        return @import("table_decisions.zig").inspect(init, args[2]);
    dir = try std.Io.Dir.cwd().openDir(io, std.fs.path.dirname(args[1]).?, .{});
    defer dir.close(io);
    trace = try dir.createFile(io, "token.events", .{ .truncate = false, .permissions = .fromMode(0o600) });
    defer trace.close(io);
    trace_offset = try trace.length(io);
    capacity = try take("capacity");
    decisions = try take("decisions");
    var vtable = io.vtable.*;
    try interruption.install(io, dir, &vtable);
    vtable.fileSync = sync;
    var modified = init;
    modified.io.vtable = &vtable;
    try node.main(modified);
}

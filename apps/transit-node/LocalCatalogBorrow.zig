//! A trusted embedding component borrows the live catalog for a bounded local
//! operation. Signed requests use the ordinary native policy and durable roots.
const std = @import("std");
const c = @import("transit_catalog");
const backend = @import("transit_backend_local");
const Local = @import("Local.zig");
const Policy = @import("LocalCatalogPolicy.zig");
const Self = @This();

local: *Local.Runtime,
host: *Local.TableHost,
journal: Local.Store,
pages: Local.PageStore,
engine: Local.Engine,
control: backend.DataStore,
data: backend.DataStore,
catalog: c.DirectCatalog,
policy: Policy,
proof: c.protocol.Authorization.Proof,
digest: [32]u8,
active: bool = false,

/// The embedding component owns this stable allocation until all users join.
pub fn init(self: *Self, local: *Local.Runtime, proof: c.protocol.Authorization.Proof, digest: [32]u8) !void {
    const host = if (local.table) |*configured| configured else return error.CatalogInitializationRequired;
    self.* = .{ .local = local, .host = host, .journal = .{ .backend = &local.owner }, .pages = try Local.PageStore.init(&local.owner, local.config.resident_pages), .engine = local.engine, .control = .{ .backend = &local.owner, .control = true }, .data = .{ .backend = &local.owner }, .catalog = undefined, .policy = undefined, .proof = proof, .digest = digest };
    errdefer self.pages.deinit();
    self.engine.journal = &self.journal;
    self.engine.page_store = &self.pages;
    // Log frames and immutable pages are released throughout an operation.
    // Charge the live data quota and return each buffer when its reader closes.
    self.control.scratch_allocator = local.admission.allocator(false);
    self.data.scratch_allocator = local.admission.allocator(false);
    self.policy = try Policy.init(&self.engine, host.configuration, proof, digest, null);
}
pub fn deinit(self: *Self) void {
    std.debug.assert(!self.active);
    self.pages.deinit();
    self.* = undefined;
}

pub fn enter(raw: *anyopaque) !void {
    const self: *Self = @ptrCast(@alignCast(raw));
    std.debug.assert(!self.active);
    const io = self.local.init.io;
    try self.host.directory.lock(io);
    errdefer self.host.directory.unlock(io);
    // Any credential or ownership change must pass verification again. The
    // caller's bound role remains exact while it holds the configured original.
    const current = try Policy.init(&self.engine, self.host.configuration, self.proof, self.digest, null);
    if (current.effective_role != self.policy.effective_role) return error.AuthorizationChanged;
    self.policy = current;
    try self.host.recovery_mutex.lock(io);
    const prior = self.host.recovery;
    self.host.recovery_mutex.unlock(io);
    const a = self.local.admission.allocator(false);
    self.catalog = try c.DirectCatalog.init(a, self.host.configuration, self.control.log(), self.control.objects(), self.data.log(), self.data.objects(), self.host.options);
    errdefer self.catalog.deinit();
    try self.catalog.recoverSince(prior);
    self.active = true;
}
pub fn check(raw: *anyopaque) !void {
    const self: *Self = @ptrCast(@alignCast(raw));
    std.debug.assert(self.active);
    _ = try self.policy.check();
}
pub fn leave(raw: *anyopaque) void {
    const self: *Self = @ptrCast(@alignCast(raw));
    std.debug.assert(self.active);
    const io = self.local.init.io;
    defer self.host.directory.unlock(io);
    self.host.recovery_mutex.lockUncancelable(io);
    var changed = false;
    if (self.catalog.recoveryState()) |next| {
        if (next.root.next_lsn > self.host.recovery.root.next_lsn) {
            self.host.recovery = next;
            changed = true;
        }
    } else |_| {}
    self.host.recovery_mutex.unlock(io);
    self.catalog.deinit();
    self.active = false;
    if (changed) self.host.notifyLogs();
}

//! Ordinary SQL view declarations resume the original catalog request. The
//! session token owns the checked dependency, plan and target across retries.
const std = @import("std");
const g = @import("root.zig");
const c = g.catalog;
const p = c.protocol;
const api = g.session_protocol;
const ops = g.SessionOperations;
pub const Prepared = c.DirectPreparedView;
const Saved = struct {
    definition: c.protocol.Growth.Definition,
    connection: c.DirectTableProtocol.Connection,
    request: c.DirectDefinition.Request,
    pub fn validate(self: Saved, allocator: std.mem.Allocator) !void {
        if (self.definition != c.protocol.Growth.current_definition) return error.IncompatibleDefinition;
        try self.connection.validate();
        if (self.request.intent.kind != .view or (self.request.intent.action != .create and self.request.intent.action != .drop)) return error.InvalidCatalogDescriptor;
        try (c.DirectDefinition.Action{ .declaration = .{ .request = self.request, .command = .inspect } }).validate(allocator, self.connection);
    }
    pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) !std.json.Parsed(Saved) {
        const parsed = try c.protocol.Json.parseFromSliceOwned(Saved, allocator, bytes);
        errdefer parsed.deinit();
        try parsed.value.validate(allocator);
        return parsed;
    }
    pub fn requireCaller(self: Saved, caller: c.DirectTableClient) !void {
        try self.validate(caller.allocator);
        if (!std.meta.eql(self.connection, caller.connection)) return error.DataIdentityConflict;
    }
};

fn requireOwner(host: *g.Session) !void {
    if (host.source != null or host.transaction.handle != null) return error.UnsupportedTransactionStatement;
}
pub fn requireProfile(host: *g.Session) !void {
    if (!host.native_profile) return error.UnsupportedStatement;
    try requireOwner(host);
}
pub fn validate(host: *g.Session, prepared: *const Prepared) !void {
    try requireProfile(host);
    var memory: std.heap.ArenaAllocator = .init(host.allocator);
    defer memory.deinit();
    var preview_identity: [16]u8 = undefined;
    try host.io.randomSecure(&preview_identity);
    _ = try prepared.bind(memory.allocator(), host.table, preview_identity);
}
fn read(host: *g.Session, id: u64) !std.json.Parsed(Saved) {
    var reader = try host.observer.source();
    const item = try ops.external(host.runtime.execution, &reader, id);
    if (item.kind != .catalog_view or !std.meta.eql(item.binding(), try host.account.database(host.database))) return error.SqlOperationBindingChanged;
    const bytes = try ops.readInline(&reader, try reader.operation(id), host.allocator);
    defer host.allocator.free(bytes);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    if (!std.mem.eql(u8, &digest, &item.source)) return error.InvalidCatalogDescriptor;
    const saved = try Saved.decode(host.allocator, bytes);
    errdefer saved.deinit();
    try saved.value.requireCaller(host.table);
    return saved;
}
pub fn admit(host: *g.Session, prepared: *const Prepared, token: api.Token, fingerprint: [32]u8) !api.Operation {
    try host.runtime.settings_mutex.lock(host.io);
    defer host.runtime.settings_mutex.unlock(host.io);
    if (try host.fresh(g.ConfigurationOperations.find, .{ host, token, @as(?[32]u8, fingerprint) })) |reference| return status(host, reference.id);
    try requireProfile(host);
    var original: [16]u8 = undefined;
    try host.io.randomSecure(&original);
    var arena: std.heap.ArenaAllocator = .init(host.allocator);
    defer arena.deinit();
    const saved: Saved = .{ .definition = p.Growth.current_definition, .connection = host.table.connection, .request = try prepared.bind(arena.allocator(), host.table, original) };
    const bytes = try p.Json.valueAllocBounded(arena.allocator(), saved, c.CatalogDefinition.max_bytes);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    var reader = try host.observer.source();
    defer host.runtime.notifyExternal();
    const reference = try ops.beginOwned(&reader, .{ .nonce = token, .fingerprint = fingerprint, .kind = .catalog_view, .binding = try host.account.database(host.database), .original = original, .source = digest, .expected_generation = 1, .reservation = @intCast(2 * bytes.len + 8192) }, bytes);
    return status(host, reference.id);
}
pub fn status(host: *g.Session, id: u64) !api.Operation {
    const saved = try read(host, id);
    defer saved.deinit();
    var reader = try host.observer.source();
    const item = try ops.external(host.runtime.execution, &reader, id);
    return .{ .command = if (saved.value.request.intent.action == .create) .create_view else .drop_view, .identity = .{ .account = host.account.execution.account, .id = id, .kind = .catalog_view }, .token = item.nonce, .phase = if (item.phase == .terminal) .terminal else .ready, .outcome = switch (item.summary) {
        .none => null,
        .applied => .applied,
        .rejected => .rejected,
        .cancelled => .cancelled,
        .partial => return error.InvalidCatalogDescriptor,
    }, .owner_operation = item.original };
}
pub fn resumeOperation(host: *g.Session, id: u64) !api.Operation {
    return advance(host, id, false);
}
pub fn cancel(host: *g.Session, id: u64) !api.Operation {
    return advance(host, id, true);
}
fn advance(host: *g.Session, id: u64, cancelling: bool) !api.Operation {
    try requireOwner(host);
    try host.runtime.settings_mutex.lock(host.io);
    defer host.runtime.settings_mutex.unlock(host.io);
    var reader = try host.observer.source();
    if ((try ops.external(host.runtime.execution, &reader, id)).phase == .terminal) return status(host, id);
    const saved = try read(host, id);
    defer saved.deinit();
    try ops.retain(&reader, id);
    const response = try c.DirectDefinition.call(host.table, .{ .declaration = .{
        .request = saved.value.request,
        .command = if (cancelling) .cancel else .accept,
    } });
    defer response.deinit();
    switch (response.value.result.descriptor.observation) {
        .operation => |operation| try ops.complete(&reader, id, switch (operation.phase) {
            .applied => .applied,
            .cancelled => .cancelled,
            .rejected => .rejected,
        }),
        .registration_pending, .not_observed => {},
    }
    host.runtime.notify();
    return status(host, id);
}

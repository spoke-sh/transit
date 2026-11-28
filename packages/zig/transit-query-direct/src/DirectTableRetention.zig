//! Resolve a delegated Table pin, its exact read basis and the original closure.
//! The job owner persists acquisition eligibility before calling this transport.
const std = @import("std");
const q = @import("root.zig");
const c = q.catalog;
const p = q.protocol;
const Grant = c.DirectReadDelegation;
const Handle = c.storage.TablePartition.SnapshotHandle;
const Remote = @This();

client: c.DirectTableClient,

pub fn snapshot(grant: Grant, retained: Handle) !c.DirectTableProtocol.Snapshot {
    try retained.content.validate();
    if (!std.meta.eql(retained.owner, grant.binding.owner)) return error.SourceChanged;
    return .{ .object = grant.binding.interpretation.object, .handle = retained };
}

pub const Retained = struct {
    handle: Handle,
    accepted: p.DataLifecycle.Position,
    authority: c.DirectReadAuthority,
    declaration_bytes: u64,
    schema: [32]u8,
    changed_lsn: u64,
    rows: u64,
    pub fn basis(self: Retained, grant: Grant) !c.DirectTableReader.Basis {
        const result: c.DirectTableReader.Basis = .{
            .snapshot = try snapshot(grant, self.handle),
            .interpretation = .{ .kind = .table, .interpretation = grant.binding.interpretation, .content = .{ .bytes = self.declaration_bytes, .sha256 = grant.binding.interpretation.digest }, .schema_fingerprint = self.schema, .retired = false },
            .accepted = self.accepted,
            .changed_lsn = self.changed_lsn,
            .row_count = self.rows,
            .authority = self.authority,
        };
        try result.interpretation.validate();
        try result.authority.validate();
        try grant.requireSource(result.interpretation.interpretation, result.accepted);
        if (result.changed_lsn > result.accepted.next_lsn) return error.InvalidQueryRecord;
        return result;
    }
};
/// Translate only a checked direct-service rejection. An unavailable or
/// malformed reply preserves uncertainty and the original acquisition intent.
pub fn readFailure(client: c.DirectTableClient, err: anyerror) anyerror {
    if (err == error.AccessDenied) return error.CatalogDenied;
    if (err == error.Conflict or err == error.Rejected) {
        if (client.authority.last_rejection == .StaleAuthorizationCredential) return error.QueryDenied;
        return switch (client.service.last_rejection orelse return err) {
            .Conflict => error.SourceChanged,
            .QueryExpired => error.SourceChanged,
            .HistoryReclaimed => error.TableHistoryGap,
            .StaleAuthorizationCredential => error.QueryDenied,
            else => err,
        };
    }
    return err;
}
pub fn delegated(self: Remote, grant: Grant) !c.DirectTableClient {
    const connection = self.client.connection;
    const original = grant.binding.connection;
    if (self.client.delegation != null or self.client.closure != null or self.client.borrow != null or connection.principal != grant.binding.executor or connection.role != null or
        !std.meta.eql(connection.scope, original.scope) or connection.branch != original.branch or connection.audience != original.audience) return error.QueryDenied;
    var result = self.client;
    result.connection = original;
    result.delegation = grant;
    return result;
}
pub fn pin(self: Remote, grant: Grant) !Retained {
    const client = try self.delegated(grant);
    const acquisition: c.DirectTableProtocol.Acquisition = .{ .object = grant.binding.interpretation.object, .owner = grant.binding.owner, .expected = grant.binding.expected, .selection = grant.binding.selection };
    const response = client.call(if (grant.binding.retention == .history) .{ .retain_history = acquisition } else .{ .pin = acquisition }) catch |err| return readFailure(client, err);
    defer response.deinit();
    const found = client.call(.{ .snapshot = .{ .object = grant.binding.interpretation.object, .handle = response.value.result.pin } }) catch |err| return readFailure(client, err);
    defer found.deinit();
    const value = found.value.result.snapshot;
    try grant.requireSource(value.interpretation.interpretation, value.accepted);
    return .{ .handle = response.value.result.pin, .accepted = value.accepted, .authority = value.authority, .declaration_bytes = value.interpretation.content.bytes, .schema = value.interpretation.schema_fingerprint, .changed_lsn = value.changed_lsn, .rows = value.row_count };
}
pub fn close(self: Remote, grant: Grant, known: ?Handle) !void {
    const client = try self.delegated(grant);
    try client.closeOriginalPin(grant.binding.interpretation.object, grant.binding.owner, grant.binding.expected, known);
}
pub fn closeAuthorized(self: Remote, grant: Grant, authorization: Grant.Closure, known: ?Handle) !void {
    var client = try self.delegated(grant);
    client.closure = authorization;
    try client.closeOriginalPin(grant.binding.interpretation.object, grant.binding.owner, grant.binding.expected, known);
}

/// Bind a configured executor route to an immutable original grant. Callers
/// separately establish committed retention before using this route for work.
pub fn delegatedClient(client: c.DirectTableClient, grant: Grant) !c.DirectTableClient {
    return (Remote{ .client = client }).delegated(grant);
}
/// Borrowed exchange routes never inherit the coordinator's cleanup capability.
pub fn borrowedClient(client: c.DirectTableClient, grant: Grant, borrow: Grant.Borrow) !c.DirectTableClient {
    const connection = client.connection;
    const original = grant.binding.connection;
    if (client.delegation != null or client.closure != null or client.borrow != null or connection.principal != borrow.binding.executor or connection.role != null or
        !std.meta.eql(connection.scope, original.scope) or connection.branch != original.branch or connection.audience != original.audience) return error.QueryDenied;
    var result = client;
    result.connection = original;
    result.delegation = grant;
    result.borrow = borrow;
    return result;
}

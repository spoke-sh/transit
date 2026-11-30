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
            .interpretation = .{ .kind = if (grant.binding.kv_prefix == null) .table else .kv, .interpretation = grant.binding.interpretation, .content = .{ .bytes = self.declaration_bytes, .sha256 = grant.binding.interpretation.digest }, .schema_fingerprint = self.schema, .retired = false },
            .accepted = self.accepted,
            .changed_lsn = self.changed_lsn,
            .row_count = self.rows,
            .kv_prefix = grant.binding.kv_prefix,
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
/// The delegation protocol signs as the executor's login role. A registration
/// can spell that role explicitly. Bind the equality check and every delegated
/// request to the same credential epoch, including across concurrent rotation.
fn executorClient(client: c.DirectTableClient, executor: u64, original: c.DirectTableProtocol.Connection) !c.DirectTableClient {
    const connection = client.connection;
    if (client.delegation != null or client.closure != null or client.borrow != null or connection.principal != executor or
        !std.meta.eql(connection.scope, original.scope) or connection.branch != original.branch or connection.audience != original.audience) return error.QueryDenied;
    var result = client;
    if (connection.role) |selected| {
        const auth: c.client.AuthorizationClient = .{ .transport = client.authority, .realm = connection.scope.realm, .principal = executor, .key = client.key };
        const identity = (try auth.read(.identity)).body.authorization.body.identity;
        if (identity.principal != executor or identity.login_role != selected) return error.QueryDenied;
        const expected_epoch = client.credential_epoch orelse if (client.observed_epoch) |value| value.* else null;
        if (expected_epoch) |epoch| if (epoch != identity.credential_epoch) return error.QueryDenied;
        result.credential_epoch = identity.credential_epoch;
    }
    result.connection = original;
    return result;
}
pub fn delegated(self: Remote, grant: Grant) !c.DirectTableClient {
    var result = try executorClient(self.client, grant.binding.executor, grant.binding.connection);
    result.delegation = grant;
    return result;
}
pub fn statusAction(grant: Grant) c.DirectTableProtocol.Action {
    const binding = grant.binding;
    const object = binding.interpretation.object;
    if (binding.kv_prefix != null) return .{ .kv = .{ .hold = .{ .object = object, .owner = binding.owner, .interpretation = binding.interpretation, .expected = binding.expected } } };
    return .{ .pin_status = .{ .object = object, .owner = binding.owner } };
}

pub fn pin(self: Remote, grant: Grant) !Retained {
    const client = try self.delegated(grant);
    const acquisition: c.DirectTableProtocol.Acquisition = .{ .object = grant.binding.interpretation.object, .owner = grant.binding.owner, .expected = grant.binding.expected, .selection = grant.binding.selection };
    const response = client.call(if (grant.binding.kv_prefix != null) .{ .kv = .{ .pin = .{ .object = acquisition.object, .owner = acquisition.owner, .expected = acquisition.expected } } } else if (grant.binding.retention == .history) .{ .retain_history = acquisition } else .{ .pin = acquisition }) catch |err| return readFailure(client, err);
    defer response.deinit();
    const handle = if (grant.binding.kv_prefix != null) response.value.result.kv.pin else response.value.result.pin;
    const found = client.call(if (grant.binding.kv_prefix != null) .{ .kv = .{ .retained = .{ .object = acquisition.object, .source = handle } } } else .{ .snapshot = .{ .object = acquisition.object, .handle = handle } }) catch |err| return readFailure(client, err);
    defer found.deinit();
    const value = if (grant.binding.kv_prefix != null) found.value.result.kv.retained else found.value.result.snapshot;
    try grant.requireSource(value.interpretation.interpretation, value.accepted);
    return .{ .handle = handle, .accepted = value.accepted, .authority = value.authority, .declaration_bytes = value.interpretation.content.bytes, .schema = value.interpretation.schema_fingerprint, .changed_lsn = value.changed_lsn, .rows = value.row_count };
}
pub fn close(self: Remote, grant: Grant, known: ?Handle) !void {
    const client = try self.delegated(grant);
    try closePin(client, grant, known);
}
pub fn closeAuthorized(self: Remote, grant: Grant, authorization: Grant.Closure, known: ?Handle) !void {
    var client = try self.delegated(grant);
    client.closure = authorization;
    try closePin(client, grant, known);
}

fn closePin(client: c.DirectTableClient, grant: Grant, known: ?Handle) !void {
    const binding = grant.binding;
    const object = binding.interpretation.object;
    if (binding.kv_prefix == null) return client.closeOriginalPin(object, binding.owner, binding.expected, known);
    if (known) |handle| {
        try grant.requirePin(object, handle.owner);
        try handle.content.validate();
    }
    const observed = try client.call(statusAction(grant));
    defer observed.deinit();
    const handle = switch (observed.value.result.kv.hold.state) {
        .unavailable => return if (known == null) {} else error.InvalidKVResponse,
        .released => known orelse return,
        .waiting => return error.IncompleteSource,
        .held => |handle| blk: {
            if (known) |original| if (!std.meta.eql(original, handle)) return error.InvalidKVResponse;
            break :blk handle;
        },
        .eligible => blk: {
            if (known != null) return error.InvalidKVResponse;
            const captured = try client.call(.{ .kv = .{ .pin = .{ .object = object, .owner = binding.owner, .expected = binding.expected } } });
            defer captured.deinit();
            break :blk captured.value.result.kv.pin;
        },
    };
    const release = try client.call(.{ .kv = .{ .release = .{ .object = object, .source = handle } } });
    defer release.deinit();
}

/// Bind a configured executor route to an immutable original grant. Callers
/// separately establish committed retention before using this route for work.
pub fn delegatedClient(client: c.DirectTableClient, grant: Grant) !c.DirectTableClient {
    return (Remote{ .client = client }).delegated(grant);
}
/// Borrowed exchange routes never inherit the coordinator's cleanup capability.
pub fn borrowedClient(client: c.DirectTableClient, grant: Grant, borrow: Grant.Borrow) !c.DirectTableClient {
    var result = try executorClient(client, borrow.binding.executor, grant.binding.connection);
    result.delegation = grant;
    result.borrow = borrow;
    return result;
}

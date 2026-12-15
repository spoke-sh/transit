//! Durable computation-owned pin lifecycle for DirectTable and DirectKV sources:
//! pre-acquisition owner claim (`expect = .absent`), exact original-cut recovery
//! across lost replies and worker replacement, closing-before-release protocol,
//! and rotated-credential `DirectReadDelegation.Closure` cleanup.
const std = @import("std");
const r = @import("Records.zig");
const c = r.c;
const f = r.f;
const p = r.p;
const d = r.d;
const w = r.w;
const KV = c.DirectKVClient;
const Grant = c.DirectReadDelegation;

pub const Snapshot = struct {
    record: r.PinRecord,
    revision: f.TableRow.Identity,
};

fn makeOp(client: c.DirectTableClient, op_id: u64) d.Operation {
    return .{
        .scope = client.connection.scope,
        .principal = client.connection.principal,
        .operation = op_id,
    };
}

fn applyIdempotentMutation(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    changes: []const r.storage.KVPartition.Change,
) !void {
    const mutation = try KV.prepareMutation(arena, .{
        .definition = p.Growth.current_definition,
        .identity = makeOp(client, op_id),
        .target = storage.control_kv.object,
        .action = .insert,
        .expected_definition = storage.control_kv,
        .expected_data = null,
        .intent = undefined,
    }, r.control_spec, changes);
    const known = (try KV.apply(arena, client, .{ .operation = mutation.binding })).operation;
    const receipt = known orelse (try KV.apply(arena, client, .{ .mutate = mutation })).operation orelse return error.QueryPublicationUnresolved;
    if (!std.meta.eql(receipt.binding, mutation.binding) or
        !std.meta.eql(receipt.resulting.interpretation, storage.control_kv))
        return error.InvalidQueryRecord;
}

/// Translates checked direct-service rejections while keeping transport/reply
/// uncertainty retryable so recovery never discards an accepted original pin.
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

/// Returns true when a cleanup error represents temporary unavailability or
/// revoked/stale caller credentials, leaving `phase = .closing` visibly pending.
pub fn cleanupPending(client: c.DirectTableClient, err: anyerror) bool {
    return c.client.Client.unavailable(err) or
        err == error.AccessDenied or
        err == error.CatalogDenied or
        err == error.QueryDenied or
        ((err == error.Conflict or err == error.Rejected) and
            (client.authority.last_rejection == .StaleAuthorizationCredential or
                client.service.last_rejection == .StaleAuthorizationCredential));
}

pub fn delegatedClient(executor_client: c.DirectTableClient, grant: Grant) !c.DirectTableClient {
    const conn = executor_client.connection;
    const orig = grant.binding.connection;
    if (executor_client.delegation != null or
        executor_client.closure != null or
        executor_client.borrow != null or
        conn.principal != grant.binding.executor or
        conn.role != null or
        !std.meta.eql(conn.scope, orig.scope) or
        conn.branch != orig.branch or
        conn.audience != orig.audience)
        return error.QueryDenied;
    var result = executor_client;
    result.connection = orig;
    result.execution = null;
    result.transaction = null;
    result.lease = null;
    result.delegation = grant;
    return result;
}

pub fn inspect(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    job_id: u64,
    source_ordinal: u32,
) !?Snapshot {
    try r.identity(job_id);
    const key = r.jobPinKey(job_id, source_ordinal);
    const read = (try KV.apply(arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = &key,
    } })).value;
    const cell = read.value orelse return null;
    if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidQueryRecord;
    const rec = (try p.Json.parseFromSlice(r.PinRecord, arena.allocator(), cell.value.atom.bytes)).value;
    try rec.validate(arena.allocator());
    if (rec.job_id != job_id or rec.source_ordinal != source_ordinal) return error.InvalidQueryRecord;

    const grant = try rec.decodeDelegation(arena.allocator());
    const owner_key = r.pinOwnerKey(grant.binding.owner);
    const owner_read = (try KV.apply(arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = &owner_key,
    } })).value;
    const owner_cell = owner_read.value orelse return error.InvalidQueryRecord;
    if (owner_cell != .value or owner_cell.value != .atom or owner_cell.value.atom != .bytes) return error.InvalidQueryRecord;
    const claim = (try p.Json.parseFromSlice(r.PinOwnerClaim, arena.allocator(), owner_cell.value.atom.bytes)).value;
    try claim.validate();
    if (!std.meta.eql(claim.owner, grant.binding.owner) or
        claim.job_id != job_id or
        claim.source_ordinal != source_ordinal)
        return error.QueryNamespaceInUse;

    return .{ .record = rec, .revision = read.revision orelse return error.InvalidQueryRecord };
}

/// Commits permanent `pin_owner/<sha256>` (`expect = .absent`) and
/// `job/<id>/pin/<ord>` (`phase = .acquiring`) BEFORE any remote `.pin` or
/// `.capture_pin` call is dispatched.
pub fn prepare(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    job_id: u64,
    source_ordinal: u32,
    kind: r.SourceKind,
    grant: Grant,
) !r.PinRecord {
    try r.identity(job_id);
    try grant.validate(arena.allocator());

    const raw_grant = try grant.encode(arena.allocator());
    const proposed: r.PinRecord = .{
        .definition = p.Growth.current_definition,
        .job_id = job_id,
        .source_ordinal = source_ordinal,
        .kind = kind,
        .phase = .acquiring,
        .delegation = try w.Binary.encode(arena.allocator(), &raw_grant),
    };
    try proposed.validate(arena.allocator());

    if (try inspect(arena, client, storage, job_id, source_ordinal)) |existing| {
        const existing_grant = try existing.record.decodeDelegation(arena.allocator());
        if (existing.record.kind == kind and std.meta.eql(existing_grant, grant)) {
            return existing.record;
        }
        return error.QueryNamespaceInUse;
    }

    const owner_key = try arena.allocator().create([32]u8);
    owner_key.* = r.pinOwnerKey(grant.binding.owner);
    const owner_read = (try KV.apply(arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = owner_key,
    } })).value;
    if (owner_read.value != null) return error.QueryNamespaceInUse;

    const claim: r.PinOwnerClaim = .{
        .definition = p.Growth.current_definition,
        .owner = grant.binding.owner,
        .job_id = job_id,
        .source_ordinal = source_ordinal,
    };
    try claim.validate();

    const pin_key = try arena.allocator().create([32]u8);
    pin_key.* = r.jobPinKey(job_id, source_ordinal);

    const changes = [_]r.storage.KVPartition.Change{
        .{ .put = .{
            .key = owner_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), claim, r.max_record_bytes) } } },
            .expect = .absent,
        } },
        .{ .put = .{
            .key = pin_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), proposed, r.max_record_bytes) } } },
            .expect = .absent,
        } },
    };
    try applyIdempotentMutation(arena, client, storage, op_id, &changes);
    return proposed;
}

/// Acquires (or recovers after a dropped reply / worker restart) the exact
/// original Table or KV snapshot pin without ever re-selecting a newer cut, and
/// persists `RetainedBasis` in `control_kv` before row traversal begins.
pub fn acquire(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    job_id: u64,
    source_ordinal: u32,
    namespace: u64,
    projection: ?c.DirectSchemaProjection.Accepted,
    historical: ?d.Snapshot,
) !r.RetainedBasis {
    const snap = (try inspect(arena, client, storage, job_id, source_ordinal)) orelse return error.QueryNotFound;
    if (snap.record.phase != .acquiring) return error.QueryClosed;
    const grant = try snap.record.decodeDelegation(arena.allocator());
    const delegated = try delegatedClient(client, grant);

    const basis: r.RetainedBasis = switch (snap.record.kind) {
        .table => blk: {
            const acq: w.Acquisition = .{
                .object = grant.binding.interpretation.object,
                .owner = grant.binding.owner,
                .expected = grant.binding.expected,
                .selection = grant.binding.selection,
                .interpretation = if (grant.binding.selection == .current) grant.binding.interpretation else null,
            };
            const pin_resp = delegated.call(.{ .pin = acq }) catch |err| return readFailure(delegated, err);
            defer pin_resp.deinit();
            const handle = pin_resp.value.result.pin;
            const snap_resp = delegated.call(.{ .snapshot = .{
                .object = grant.binding.interpretation.object,
                .handle = handle,
            } }) catch |err| return readFailure(delegated, err);
            defer snap_resp.deinit();
            const source = snap_resp.value.result.snapshot;
            break :blk .{
                .definition = p.Growth.current_definition,
                .kind = .table,
                .object = grant.binding.interpretation.object,
                .namespace = namespace,
                .handle = handle,
                .interpretation = source.interpretation,
                .accepted = source.accepted,
                .changed_lsn = source.changed_lsn,
                .row_count = source.row_count,
                .authority = source.authority,
                .kv_spec = null,
                .projection = projection,
                .historical = historical,
            };
        },
        .kv => blk: {
            if (projection != null or historical != null) return error.InvalidQuerySource;
            const handle = (KV.apply(arena, delegated, .{ .capture_pin = .{
                .object = grant.binding.interpretation.object,
                .owner = grant.binding.owner,
                .expected = grant.binding.expected,
                .selection = grant.binding.selection,
                .interpretation = if (grant.binding.selection == .current) grant.binding.interpretation else null,
            } }) catch |err| return readFailure(delegated, err)).pin;
            const kv_snap = (KV.apply(arena, delegated, .{ .snapshot = .{
                .object = grant.binding.interpretation.object,
                .handle = handle,
            } }) catch |err| return readFailure(delegated, err)).snapshot;
            break :blk .{
                .definition = p.Growth.current_definition,
                .kind = .kv,
                .object = grant.binding.interpretation.object,
                .namespace = namespace,
                .handle = handle,
                .interpretation = kv_snap.interpretation,
                .accepted = kv_snap.position,
                .changed_lsn = kv_snap.changed_lsn,
                .row_count = kv_snap.row_count,
                .authority = kv_snap.authority,
                .kv_spec = kv_snap.spec,
                .projection = null,
                .historical = null,
            };
        },
    };
    try basis.validate();
    try grant.requireSource(basis.interpretation.interpretation, basis.accepted);

    if (snap.record.basis) |known| {
        if (!std.mem.eql(u8, &try known.fingerprint(), &try basis.fingerprint()))
            return error.SourceChanged;
        return known;
    }

    var next = snap.record;
    next.basis = basis;
    try next.validate(arena.allocator());

    const pin_key = try arena.allocator().create([32]u8);
    pin_key.* = r.jobPinKey(job_id, source_ordinal);
    const changes = [_]r.storage.KVPartition.Change{
        .{ .put = .{
            .key = pin_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = snap.revision,
        } },
    };
    try applyIdempotentMutation(arena, client, storage, op_id, &changes);
    return basis;
}

/// Commits `phase = .closing` in `control_kv` BEFORE any remote `.release` /
/// `closeOriginalPin` call is attempted, keeping `RetainedBasis` intact.
pub fn beginClose(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    job_id: u64,
    source_ordinal: u32,
) !r.PinRecord {
    const snap = (try inspect(arena, client, storage, job_id, source_ordinal)) orelse return error.QueryNotFound;
    if (snap.record.phase == .closing or snap.record.phase == .closed) return snap.record;

    var next = snap.record;
    next.phase = .closing;
    try next.validate(arena.allocator());

    const pin_key = try arena.allocator().create([32]u8);
    pin_key.* = r.jobPinKey(job_id, source_ordinal);
    const changes = [_]r.storage.KVPartition.Change{
        .{ .put = .{
            .key = pin_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = snap.revision,
        } },
    };
    try applyIdempotentMutation(arena, client, storage, op_id, &changes);
    return next;
}

/// Records fresh 72-byte `DirectReadDelegation.Closure` permission after caller
/// credential rotation without replacing the query's immutable original grant.
pub fn authorizeCleanup(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    job_id: u64,
    source_ordinal: u32,
    closure: Grant.Closure,
) !r.PinRecord {
    const snap = (try inspect(arena, client, storage, job_id, source_ordinal)) orelse return error.QueryNotFound;
    if (snap.record.phase == .closed) return snap.record;
    if (snap.record.phase != .closing) return error.QueryActive;

    if (try snap.record.decodeClosure(arena.allocator())) |existing| {
        if (std.meta.eql(existing, closure)) return snap.record;
        if (closure.credential_epoch <= existing.credential_epoch) return error.QueryDenied;
    }

    const grant = try snap.record.decodeDelegation(arena.allocator());
    var delegated = try delegatedClient(client, grant);
    delegated.closure = closure;
    switch (snap.record.kind) {
        .table => {
            const resp = delegated.call(.{ .pin_status = .{
                .object = grant.binding.interpretation.object,
                .owner = grant.binding.owner,
            } }) catch |err| return readFailure(delegated, err);
            defer resp.deinit();
        },
        .kv => {
            _ = KV.apply(arena, delegated, .{ .pin_status = .{
                .object = grant.binding.interpretation.object,
                .owner = grant.binding.owner,
            } }) catch |err| return readFailure(delegated, err);
        },
    }

    const encoded_closure = try closure.encode();
    var next = snap.record;
    next.closure = try w.Binary.encode(arena.allocator(), &encoded_closure);
    try next.validate(arena.allocator());

    const pin_key = try arena.allocator().create([32]u8);
    pin_key.* = r.jobPinKey(job_id, source_ordinal);
    const changes = [_]r.storage.KVPartition.Change{
        .{ .put = .{
            .key = pin_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = snap.revision,
        } },
    };
    try applyIdempotentMutation(arena, client, storage, op_id, &changes);
    return next;
}

/// Reconciles remote release of a `.closing` pin via `closeOriginalPin` and
/// advances `phase -> .closed` only after remote release succeeds, keeping
/// `RetainedBasis` permanently stored for post-release result disclosure.
pub fn settle(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    job_id: u64,
    source_ordinal: u32,
) !r.PinRecord {
    const snap = (try inspect(arena, client, storage, job_id, source_ordinal)) orelse return error.QueryNotFound;
    if (snap.record.phase == .closed) return snap.record;
    if (snap.record.phase != .closing) return error.QueryActive;

    const grant = try snap.record.decodeDelegation(arena.allocator());
    var delegated = try delegatedClient(client, grant);
    if (try snap.record.decodeClosure(arena.allocator())) |cl| {
        delegated.closure = cl;
    }
    const known_handle: ?r.storage.TablePartition.SnapshotHandle = if (snap.record.basis) |b| b.handle else null;

    switch (snap.record.kind) {
        .table => {
            delegated.closeOriginalPin(
                grant.binding.interpretation.object,
                grant.binding.owner,
                grant.binding.expected,
                known_handle,
            ) catch |err| return readFailure(delegated, err);
        },
        .kv => {
            KV.closeOriginalPin(
                delegated,
                grant.binding.interpretation.object,
                grant.binding.owner,
                grant.binding.expected,
                known_handle,
            ) catch |err| return readFailure(delegated, err);
        },
    }

    var next = snap.record;
    next.phase = .closed;
    try next.validate(arena.allocator());

    const pin_key = try arena.allocator().create([32]u8);
    pin_key.* = r.jobPinKey(job_id, source_ordinal);
    const changes = [_]r.storage.KVPartition.Change{
        .{ .put = .{
            .key = pin_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = snap.revision,
        } },
    };
    try applyIdempotentMutation(arena, client, storage, op_id, &changes);
    return next;
}

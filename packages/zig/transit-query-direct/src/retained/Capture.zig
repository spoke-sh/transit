//! Resumable direct-data Query job admission, source-pin orchestration, bounded
//! 8-row/8-entry Fuze evaluation, closing-before-release pin protocol, manifest
//! publication, cancellation, retirement StreamRead GC, and ActiveHead recovery.
const std = @import("std");
const r = @import("Records.zig");
const Upload = @import("Upload.zig");
const Pin = @import("Pin.zig");
const Source = @import("Source.zig");
const Result = @import("Result.zig");
const Staging = @import("StreamStaging.zig");
const c = r.c;
const f = r.f;
const p = r.p;
const d = r.d;
const w = r.w;
const KV = c.DirectKVClient;
const Stream = c.DirectStreamClient;

pub const max_releases_per_step: u64 = 8;
pub const relational_steps_per_batch: usize = 24;

pub const StepFault = enum {
    none,
    stop_after_pin_prepare,
    stop_after_pin_acquire,
    stop_after_segment,
    stop_after_closing_before_release,
};

pub const Context = struct {
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    account: [32]u8,
    adapter_budget: usize = r.adapter_memory_bytes,
    arrow_workspace: []u8,
    cancellation: *const f.execution.Cancellation,
    fault: StepFault = .none,
};

pub const StepStatus = enum {
    progress,
    complete,
    closed,
    cleanup_pending,
    paused_fault,
};

pub const JobSnapshot = struct {
    record: r.JobRecord,
    revision: f.TableRow.Identity,
};

pub const CheckpointSnapshot = struct {
    record: r.CheckpointRecord,
    revision: f.TableRow.Identity,
};

fn makeOp(client: c.DirectTableClient, op_id: u64) d.Operation {
    return .{
        .scope = client.connection.scope,
        .principal = client.connection.principal,
        .operation = op_id,
    };
}

fn authClient(client: c.DirectTableClient) c.client.AuthorizationClient {
    return .{
        .transport = client.authority,
        .realm = client.connection.scope.realm,
        .principal = client.connection.principal,
        .role = client.connection.role,
        .key = client.key,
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

pub fn inspectJob(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    job_id: u64,
) !?JobSnapshot {
    try r.identity(job_id);
    const key = r.jobKey(job_id);
    const read = (try KV.apply(arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = &key,
    } })).value;
    const cell = read.value orelse return null;
    if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidQueryRecord;
    const rec = (try p.Json.parseFromSlice(r.JobRecord, arena.allocator(), cell.value.atom.bytes)).value;
    try rec.validate();
    if (rec.job_id != job_id) return error.InvalidQueryRecord;
    return .{ .record = rec, .revision = read.revision orelse return error.InvalidQueryRecord };
}

pub fn inspectCheckpoint(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    job_id: u64,
) !?CheckpointSnapshot {
    try r.identity(job_id);
    const key = r.jobCheckpointKey(job_id);
    const read = (try KV.apply(arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = &key,
    } })).value;
    const cell = read.value orelse return null;
    if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidQueryRecord;
    const rec = (try p.Json.parseFromSlice(r.CheckpointRecord, arena.allocator(), cell.value.atom.bytes)).value;
    try rec.validate();
    if (rec.job_id != job_id) return error.InvalidQueryRecord;
    return .{ .record = rec, .revision = read.revision orelse return error.InvalidQueryRecord };
}

pub fn inspectActiveHead(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
) !struct { head: r.ActiveHead, revision: ?f.TableRow.Identity } {
    const key = r.activeHeadKey();
    const read = (try KV.apply(arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = &key,
    } })).value;
    const cell = read.value orelse return .{ .head = .{ .definition = p.Growth.current_definition }, .revision = null };
    if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidQueryRecord;
    const head = (try p.Json.parseFromSlice(r.ActiveHead, arena.allocator(), cell.value.atom.bytes)).value;
    try head.validate();
    return .{ .head = head, .revision = read.revision orelse return error.InvalidQueryRecord };
}

pub fn inspectActiveNode(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    job_id: u64,
) !?struct { node: r.ActiveNode, revision: f.TableRow.Identity } {
    const key = r.activeNodeKey(job_id);
    const read = (try KV.apply(arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = &key,
    } })).value;
    const cell = read.value orelse return null;
    if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidQueryRecord;
    const node = (try p.Json.parseFromSlice(r.ActiveNode, arena.allocator(), cell.value.atom.bytes)).value;
    try node.validate();
    if (node.job_id != job_id) return error.InvalidQueryRecord;
    return .{ .node = node, .revision = read.revision orelse return error.InvalidQueryRecord };
}

/// Appends changes to link `job_id` at the head of the doubly-linked active
/// recovery directory (`<= 3` KV changes, O(1) independent of job count).
pub fn appendLinkActiveChanges(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    job_id: u64,
    changes: *std.ArrayListUnmanaged(r.storage.KVPartition.Change),
) !void {
    if (try inspectActiveNode(arena, client, storage, job_id) != null) return;
    const head_snap = try inspectActiveHead(arena, client, storage);

    const new_node: r.ActiveNode = .{
        .definition = p.Growth.current_definition,
        .job_id = job_id,
        .prev_job = null,
        .next_job = head_snap.head.head_job,
    };
    try new_node.validate();

    const node_key = try arena.allocator().create([32]u8);
    node_key.* = r.activeNodeKey(job_id);
    try changes.append(arena.allocator(), .{ .put = .{
        .key = node_key,
        .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), new_node, r.max_record_bytes) } } },
        .expect = .absent,
    } });

    if (head_snap.head.head_job) |old_head_id| {
        const old_snap = (try inspectActiveNode(arena, client, storage, old_head_id)) orelse return error.InvalidQueryRecord;
        var updated_old = old_snap.node;
        updated_old.prev_job = job_id;
        try updated_old.validate();
        const old_key = try arena.allocator().create([32]u8);
        old_key.* = r.activeNodeKey(old_head_id);
        try changes.append(arena.allocator(), .{ .put = .{
            .key = old_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), updated_old, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = old_snap.revision,
        } });
    }

    const next_head: r.ActiveHead = .{
        .definition = p.Growth.current_definition,
        .head_job = job_id,
        .count = head_snap.head.count + 1,
    };
    try next_head.validate();
    const head_key = try arena.allocator().create([32]u8);
    head_key.* = r.activeHeadKey();
    if (head_snap.revision) |rev| {
        try changes.append(arena.allocator(), .{ .put = .{
            .key = head_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_head, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = rev,
        } });
    } else {
        try changes.append(arena.allocator(), .{ .put = .{
            .key = head_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_head, r.max_record_bytes) } } },
            .expect = .absent,
        } });
    }
}

pub fn unlinkActive(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    job_id: u64,
) !void {
    const node_snap = (try inspectActiveNode(arena, client, storage, job_id)) orelse return;
    const head_snap = try inspectActiveHead(arena, client, storage);
    if (head_snap.head.count == 0 or head_snap.revision == null) return error.InvalidQueryRecord;

    var changes: std.ArrayListUnmanaged(r.storage.KVPartition.Change) = .empty;

    if (node_snap.node.prev_job) |prev_id| {
        const prev_snap = (try inspectActiveNode(arena, client, storage, prev_id)) orelse return error.InvalidQueryRecord;
        var updated_prev = prev_snap.node;
        updated_prev.next_job = node_snap.node.next_job;
        if (updated_prev.prev_job != null or updated_prev.next_job != null) try updated_prev.validate();
        const prev_key = try arena.allocator().create([32]u8);
        prev_key.* = r.activeNodeKey(prev_id);
        try changes.append(arena.allocator(), .{ .put = .{
            .key = prev_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), updated_prev, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = prev_snap.revision,
        } });
    }

    if (node_snap.node.next_job) |next_id| {
        const next_snap = (try inspectActiveNode(arena, client, storage, next_id)) orelse return error.InvalidQueryRecord;
        var updated_next = next_snap.node;
        updated_next.prev_job = node_snap.node.prev_job;
        if (updated_next.prev_job != null or updated_next.next_job != null) try updated_next.validate();
        const next_key = try arena.allocator().create([32]u8);
        next_key.* = r.activeNodeKey(next_id);
        try changes.append(arena.allocator(), .{ .put = .{
            .key = next_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), updated_next, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = next_snap.revision,
        } });
    }

    const next_head: r.ActiveHead = .{
        .definition = p.Growth.current_definition,
        .head_job = if (head_snap.head.head_job == job_id) node_snap.node.next_job else head_snap.head.head_job,
        .count = head_snap.head.count - 1,
    };
    try next_head.validate();
    const head_key = try arena.allocator().create([32]u8);
    head_key.* = r.activeHeadKey();
    try changes.append(arena.allocator(), .{ .put = .{
        .key = head_key,
        .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_head, r.max_record_bytes) } } },
        .expect = .any,
        .expected_revision = head_snap.revision.?,
    } });

    const node_key = try arena.allocator().create([32]u8);
    node_key.* = r.activeNodeKey(job_id);
    try changes.append(arena.allocator(), .{ .remove = node_key });

    try applyIdempotentMutation(arena, client, storage, op_id, changes.items);
}

/// Lists up to `max_jobs` active job IDs starting from `after_job` (or
/// `ActiveHead` when `after_job == null`) for bounded paged worker recovery.
pub fn listActiveJobs(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    after_job: ?u64,
    output: []u64,
) ![]const u64 {
    var cursor: ?u64 = if (after_job) |prev_id| blk: {
        const snap = (try inspectActiveNode(arena, client, storage, prev_id)) orelse break :blk (try inspectActiveHead(arena, client, storage)).head.head_job;
        break :blk snap.node.next_job;
    } else (try inspectActiveHead(arena, client, storage)).head.head_job;

    var count: usize = 0;
    while (cursor != null and count < output.len) {
        const jid = cursor.?;
        output[count] = jid;
        count += 1;
        const snap = (try inspectActiveNode(arena, client, storage, jid)) orelse break;
        cursor = snap.node.next_job;
    }
    return output[0..count];
}

/// Drains any interrupted `StreamStaging` tokens owned by `(client.connection, account)`.
pub fn recoverPendingStagingTokens(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    account: [32]u8,
) !void {
    var staging = Staging.init(allocator, client);
    defer staging.deinit();

    var after: ?u64 = null;
    for (0..64) |_| {
        const page = try c.DirectClientToken.list(client, account, after, true);
        for (page.entries) |maybe_entry| {
            const prog = maybe_entry orelse continue;
            if (try staging.ownsToken(prog)) {
                _ = try staging.runToCompletion(prog.receipt.binding.key);
            }
        }
        after = page.next orelse break;
    }
}

fn verifyBundleLiveAdmission(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    bundle: r.Bundle,
    policy: r.Policy,
) !void {
    const auth = bundle.authorization orelse return error.InvalidQueryAuthorization;
    if (!policy.allow or
        !std.meta.eql(policy.scope, client.connection.scope) or
        policy.audience != client.connection.audience or
        auth.proof.claim.principal != policy.principal or
        !policy.limits.permits(bundle.limits))
        return error.QueryDenied;

    const native_auth = authClient(client);
    const subject: p.Authorization.Subject = .{ .signed = auth.proof };
    const count = try bundle.target.sourceCount();

    for (0..count) |i| {
        if ((try bundle.target.sourceOrdinal(i)) != i) continue;
        const grant = try bundle.decodeDelegation(arena.allocator(), i);
        const delegated = try Pin.delegatedClient(client, grant);
        switch (bundle.target) {
            .document => return error.UnsupportedDocumentCapture,
            .table, .relational => {
                const resp = delegated.call(.{ .pin_status = .{
                    .object = grant.binding.interpretation.object,
                    .owner = grant.binding.owner,
                } }) catch |err| return Pin.readFailure(delegated, err);
                defer resp.deinit();
                _ = try native_auth.check(try resp.value.result.pin_state.authority.guard(subject));
            },
            .kv => {
                _ = (KV.apply(arena, delegated, .{ .pin_status = .{
                    .object = grant.binding.interpretation.object,
                    .owner = grant.binding.owner,
                } }) catch |err| return Pin.readFailure(delegated, err)).pin_status;
            },
        }
    }
}

/// Admits a sealed or prepared upload as a durable retained Query job, linking
/// it into `ActiveHead` atomically with correlation deduplication and upload
/// slot release. Explicit `.document` targets are refused with `error.UnsupportedDocumentCapture`.
pub fn submit(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    job_id: u64,
    requester: u64,
    upload_id: u64,
    reply: ?r.ReplyTarget,
    adapter_budget_bytes: usize,
) !r.JobRecord {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();

    try storage.requireDeclared(&arena, client);
    try r.identity(job_id);
    try r.identity(requester);
    try r.identity(upload_id);

    if (try inspectJob(&arena, client, storage, job_id)) |existing| {
        if (existing.record.phase != .retired and
            existing.record.requester == requester and
            existing.record.upload_id == upload_id and
            std.meta.eql(existing.record.reply, reply))
        {
            return existing.record;
        }
        return error.QueryNamespaceInUse;
    }

    const j_tomb_key = try arena.allocator().create([32]u8);
    j_tomb_key.* = r.jobTombstoneKey(job_id);
    if ((try KV.apply(&arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = j_tomb_key,
    } })).value.value != null) return error.QueryNamespaceInUse;

    const up_snap = (try Upload.inspect(&arena, client, storage, requester, upload_id)) orelse return error.UploadNotFound;
    if (up_snap.record.phase != .sealed and up_snap.record.phase != .prepared)
        return error.UploadNotSealed;

    var loaded = try Upload.readBundleBounded(allocator, client, storage, requester, upload_id, adapter_budget_bytes);
    defer loaded.arena.deinit();
    const bundle = loaded.bundle;
    if (bundle.target == .document) return error.UnsupportedDocumentCapture;
    if (bundle.requester != requester) return error.QueryDenied;
    try bundle.validate(arena.allocator(), client.connection.audience, storage.control_kv.object);

    const cor_key = try arena.allocator().create([32]u8);
    cor_key.* = r.correlationKey(requester, bundle.correlation);
    if ((try KV.apply(&arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = cor_key,
    } })).value.value != null) return error.CorrelationAlreadyUsed;

    const pol_snap = (try Upload.getPolicy(&arena, client, storage, requester)) orelse return error.QueryDenied;
    try verifyBundleLiveAdmission(&arena, client, bundle, pol_snap.policy);

    const source_count = try bundle.target.sourceCount();
    const unique_pins = try bundle.target.uniquePinCount();
    const initial_cursor: r.ScanCursor = switch (bundle.target) {
        .table => .{ .table = .{} },
        .kv => .{ .kv = .{} },
        .relational => .{ .relational = .{} },
        .document => unreachable,
    };

    const job_rec: r.JobRecord = .{
        .definition = p.Growth.current_definition,
        .job_id = job_id,
        .requester = requester,
        .upload_id = upload_id,
        .bundle_bytes = loaded.total_bytes,
        .bundle_sha256 = loaded.sha256,
        .correlation = bundle.correlation,
        .policy_revision = pol_snap.policy.revision,
        .source_count = source_count,
        .unique_pins = unique_pins,
        .acquired_pins = 0,
        .phase = .admitted,
        .reply = reply,
    };
    try job_rec.validate();

    const ckpt_rec: r.CheckpointRecord = .{
        .definition = p.Growth.current_definition,
        .job_id = job_id,
        .cursor = initial_cursor,
    };
    try ckpt_rec.validate();

    var next_up = up_snap.record;
    next_up.phase = .submitted;
    next_up.job_id = job_id;
    try next_up.validate();

    var changes: std.ArrayListUnmanaged(r.storage.KVPartition.Change) = .empty;
    try changes.append(arena.allocator(), .{ .put = .{
        .key = j_tomb_key,
        .value = .{ .value = .{ .atom = .{ .bytes = "tombstone" } } },
        .expect = .absent,
    } });
    try changes.append(arena.allocator(), .{ .put = .{
        .key = cor_key,
        .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), job_id, 64) } } },
        .expect = .absent,
    } });

    const ckpt_key = try arena.allocator().create([32]u8);
    ckpt_key.* = r.jobCheckpointKey(job_id);
    try changes.append(arena.allocator(), .{ .put = .{
        .key = ckpt_key,
        .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), ckpt_rec, r.max_record_bytes) } } },
        .expect = .absent,
    } });

    const j_key = try arena.allocator().create([32]u8);
    j_key.* = r.jobKey(job_id);
    try changes.append(arena.allocator(), .{ .put = .{
        .key = j_key,
        .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), job_rec, r.max_record_bytes) } } },
        .expect = .absent,
    } });

    const up_key = try arena.allocator().create([32]u8);
    up_key.* = r.uploadKey(requester, upload_id);
    try changes.append(arena.allocator(), .{ .put = .{
        .key = up_key,
        .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_up, r.max_record_bytes) } } },
        .expect = .any,
        .expected_revision = up_snap.revision,
    } });

    const active_key = try arena.allocator().create([32]u8);
    active_key.* = r.uploadActiveKey(requester);
    const active_read = (try KV.apply(&arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = active_key,
    } })).value;
    if (active_read.value) |act_cell| {
        if (act_cell == .value and act_cell.value == .atom and act_cell.value.atom == .bytes) {
            const slot = (try p.Json.parseFromSlice(r.ActiveUploadSlot, arena.allocator(), act_cell.value.atom.bytes)).value;
            if (slot.upload_id == upload_id) {
                try changes.append(arena.allocator(), .{ .remove = active_key });
            }
        }
    }

    try appendLinkActiveChanges(&arena, client, storage, job_id, &changes);
    try applyIdempotentMutation(&arena, client, storage, op_id, changes.items);
    return job_rec;
}

/// Deterministic disjoint operation ID range for internal capture steps of `job_id`.
pub fn stepOpBase(job_id: u64, stage_tag: u16, sub_ordinal: u64) u64 {
    const digest = r.hash("transit.query.direct.step-op.v1", .{
        .job_id = job_id,
        .stage = stage_tag,
        .sub = sub_ordinal,
    }) catch unreachable;
    const prefix: u64 = std.mem.readInt(u32, digest[0..4], .little);
    return (@as(u64, 1) << 47) | (prefix << 8);
}

fn failJobAndBeginPinClosure(
    ctx: *const Context,
    job_snap: JobSnapshot,
    failure: r.Failure,
    op_cursor: *u64,
) !StepStatus {
    var arena: std.heap.ArenaAllocator = .init(ctx.allocator);
    defer arena.deinit();

    try failure.validate();
    const base = op_cursor.*;
    // Transition any existing `.acquiring` pins to `.closing` BEFORE marking
    // the job failed/denied or dispatching remote `.release`!
    for (0..job_snap.record.source_count) |i| {
        if (try Pin.inspect(&arena, ctx.client, ctx.storage, job_snap.record.job_id, @intCast(i))) |p_snap| {
            if (p_snap.record.phase == .acquiring) {
                _ = try Pin.beginClose(&arena, ctx.client, ctx.storage, base + i, job_snap.record.job_id, @intCast(i));
            }
        }
    }

    var next_job = job_snap.record;
    next_job.phase = if (failure.denied()) .denied else .failed;
    next_job.failure = failure;
    try next_job.validate();

    const j_key = try arena.allocator().create([32]u8);
    j_key.* = r.jobKey(job_snap.record.job_id);
    const changes = [_]r.storage.KVPartition.Change{
        .{ .put = .{
            .key = j_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_job, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = job_snap.revision,
        } },
    };
    try applyIdempotentMutation(&arena, ctx.client, ctx.storage, base + job_snap.record.source_count, &changes);
    op_cursor.* = base + @as(u64, job_snap.record.source_count) + 1;

    if (ctx.fault == .stop_after_closing_before_release) return .paused_fault;
    return settleAllPinsAndUnlink(
        ctx,
        job_snap.record.job_id,
        job_snap.record.source_count,
        next_job.reply == null or next_job.reply_sent,
        op_cursor,
        .closed,
    );
}

fn settleAllPinsAndUnlink(
    ctx: *const Context,
    job_id: u64,
    source_count: u8,
    can_unlink: bool,
    op_cursor: *u64,
    done_status: StepStatus,
) !StepStatus {
    var arena: std.heap.ArenaAllocator = .init(ctx.allocator);
    defer arena.deinit();

    const base = op_cursor.*;
    var any_pending = false;
    for (0..source_count) |i| {
        const pin_snap = (try Pin.inspect(&arena, ctx.client, ctx.storage, job_id, @intCast(i))) orelse continue;
        if (pin_snap.record.phase == .closed) continue;
        if (pin_snap.record.phase == .acquiring) {
            _ = try Pin.beginClose(&arena, ctx.client, ctx.storage, base + i * 2, job_id, @intCast(i));
        }
        _ = Pin.settle(&arena, ctx.client, ctx.storage, base + i * 2 + 1, job_id, @intCast(i)) catch |err| {
            if (Pin.cleanupPending(ctx.client, err)) {
                any_pending = true;
                continue;
            }
            return err;
        };
    }

    // Unlink terminal jobs from ActiveHead once any configured reply has been
    // delivered (even if a pin's remote release is blocked on revoked credentials
    // so workers do not spin hot retry loops; explicit `retryCleanup` /
    // `authorizeCleanup` settles `.closing -> .closed`).
    if (can_unlink) {
        try unlinkActive(&arena, ctx.client, ctx.storage, base + @as(u64, source_count) * 2, job_id);
    }
    op_cursor.* = base + @as(u64, source_count) * 2 + 1;
    return if (any_pending) .cleanup_pending else done_status;
}

/// Executes one bounded, crash-recoverable step of `job_id`.
pub fn stepJob(ctx: *const Context, job_id: u64) !StepStatus {
    try recoverPendingStagingTokens(ctx.allocator, ctx.client, ctx.account);

    var arena: std.heap.ArenaAllocator = .init(ctx.allocator);
    defer arena.deinit();

    const job_snap = (try inspectJob(&arena, ctx.client, ctx.storage, job_id)) orelse return error.QueryNotFound;
    const job = job_snap.record;

    if (job.phase.terminal()) {
        var op_cur = stepOpBase(job_id, 900, @backingInt(job.phase));
        const terminal_status: StepStatus = if (job.phase == .complete) .complete else .closed;
        return settleAllPinsAndUnlink(ctx, job_id, job.source_count, job.reply == null or job.reply_sent, &op_cur, terminal_status);
    }

    if (ctx.cancellation.load(.acquire)) {
        const cancelled = try cancel(&arena, ctx.client, ctx.storage, stepOpBase(job_id, 850, 0), job_id);
        var op_cur = stepOpBase(job_id, 851, 0);
        return settleAllPinsAndUnlink(ctx, job_id, job.source_count, cancelled.reply == null or cancelled.reply_sent, &op_cur, .closed);
    }

    var bundle_loaded = Upload.readBundleBounded(
        ctx.allocator,
        ctx.client,
        ctx.storage,
        job.requester,
        job.upload_id,
        ctx.adapter_budget,
    ) catch |err| {
        if (r.Failure.fromError(err, .execution)) |fail| {
            var op_cur = stepOpBase(job_id, 810, 0);
            return failJobAndBeginPinClosure(ctx, job_snap, fail, &op_cur);
        }
        return err;
    };
    defer bundle_loaded.arena.deinit();
    const bundle = bundle_loaded.bundle;

    return stepActiveJob(ctx, &arena, job_snap, bundle) catch |err| {
        if (c.client.Client.unavailable(err)) return err;
        if (r.Failure.fromError(err, .execution)) |fail| {
            var op_cur = stepOpBase(job_id, 820, job.acquired_pins);
            return failJobAndBeginPinClosure(ctx, job_snap, fail, &op_cur);
        }
        return err;
    };
}

fn checkActivePolicyAndAuthority(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    job: r.JobRecord,
    bundle: r.Bundle,
) !void {
    const pol_snap = (try Upload.getPolicy(arena, client, storage, job.requester)) orelse return error.QueryDenied;
    if (!pol_snap.policy.allow or
        pol_snap.policy.revision != job.policy_revision or
        !pol_snap.policy.limits.permits(bundle.limits))
        return error.QueryDenied;

    const auth = bundle.authorization orelse return error.QueryDenied;
    const subject: p.Authorization.Subject = .{ .signed = auth.proof };
    const native_auth = authClient(client);

    for (0..job.acquired_pins) |i| {
        if ((try bundle.target.sourceOrdinal(i)) != i) continue;
        const pin_snap = (try Pin.inspect(arena, client, storage, job.job_id, @intCast(i))) orelse return error.QueryNotFound;
        if (pin_snap.record.basis) |b| {
            try b.checkLiveAuthority(native_auth, subject);
        }
    }
}

fn stepActiveJob(
    ctx: *const Context,
    arena: *std.heap.ArenaAllocator,
    job_snap: JobSnapshot,
    bundle: r.Bundle,
) !StepStatus {
    const job = job_snap.record;
    switch (job.phase) {
        .admitted, .acquiring => {
            try checkActivePolicyAndAuthority(arena, ctx.client, ctx.storage, job, bundle);

            if (job.acquired_pins == job.source_count) {
                var next_job = job;
                next_job.phase = .capturing;
                try next_job.validate();
                const j_key = try arena.allocator().create([32]u8);
                j_key.* = r.jobKey(job.job_id);
                try applyIdempotentMutation(arena, ctx.client, ctx.storage, stepOpBase(job.job_id, 100, job.source_count), &.{
                    .{ .put = .{
                        .key = j_key,
                        .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_job, r.max_record_bytes) } } },
                        .expect = .any,
                        .expected_revision = job_snap.revision,
                    } },
                });
                return .progress;
            }

            const idx: usize = job.acquired_pins;
            const orig_ord = try bundle.target.sourceOrdinal(idx);
            if (orig_ord != idx) {
                // Self-join alias shares the already-acquired pin at `orig_ord`.
                var next_job = job;
                next_job.acquired_pins += 1;
                next_job.phase = if (next_job.acquired_pins == next_job.source_count) .capturing else .admitted;
                try next_job.validate();
                const j_key = try arena.allocator().create([32]u8);
                j_key.* = r.jobKey(job.job_id);
                try applyIdempotentMutation(arena, ctx.client, ctx.storage, stepOpBase(job.job_id, 110, idx), &.{
                    .{ .put = .{
                        .key = j_key,
                        .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_job, r.max_record_bytes) } } },
                        .expect = .any,
                        .expected_revision = job_snap.revision,
                    } },
                });
                return .progress;
            }

            const grant = try bundle.decodeDelegation(arena.allocator(), idx);
            const pin_kind: r.SourceKind = if (bundle.target == .kv) .kv else .table;

            if (try Pin.inspect(arena, ctx.client, ctx.storage, job.job_id, @intCast(idx)) == null) {
                _ = try Pin.prepare(
                    arena,
                    ctx.client,
                    ctx.storage,
                    stepOpBase(job.job_id, 120, idx),
                    job.job_id,
                    @intCast(idx),
                    pin_kind,
                    grant,
                );
                if (job.phase != .acquiring) {
                    var next_job = job;
                    next_job.phase = .acquiring;
                    try next_job.validate();
                    const j_key = try arena.allocator().create([32]u8);
                    j_key.* = r.jobKey(job.job_id);
                    try applyIdempotentMutation(arena, ctx.client, ctx.storage, stepOpBase(job.job_id, 121, idx), &.{
                        .{ .put = .{
                            .key = j_key,
                            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_job, r.max_record_bytes) } } },
                            .expect = .any,
                            .expected_revision = job_snap.revision,
                        } },
                    });
                }
                if (ctx.fault == .stop_after_pin_prepare) return .paused_fault;
                return .progress;
            }

            const target_ns: u64 = switch (bundle.target) {
                .table => |t| t.source.namespace,
                .kv => |k| k.source.namespace,
                .relational => |rel| rel.sources[idx].namespace,
                .document => return error.UnsupportedDocumentCapture,
            };
            const target_proj: ?c.DirectSchemaProjection.Accepted = switch (bundle.target) {
                .table => |t| t.source.projection,
                .relational => |rel| rel.sources[idx].projection,
                else => null,
            };
            const target_hist: ?d.Snapshot = switch (bundle.target) {
                .table => |t| if (t.source.historical) |h| h.snapshot else null,
                .relational => |rel| if (rel.sources[idx].historical) |h| h.snapshot else null,
                else => null,
            };

            const basis = try Pin.acquire(
                arena,
                ctx.client,
                ctx.storage,
                stepOpBase(job.job_id, 130, idx),
                job.job_id,
                @intCast(idx),
                target_ns,
                target_proj,
                target_hist,
            );
            const auth = bundle.authorization.?;
            try basis.checkLiveAuthority(authClient(ctx.client), .{ .signed = auth.proof });

            var next_job = job;
            next_job.acquired_pins += 1;
            next_job.phase = if (next_job.acquired_pins == next_job.source_count) .capturing else .admitted;
            try next_job.validate();
            const j_key = try arena.allocator().create([32]u8);
            j_key.* = r.jobKey(job.job_id);
            try applyIdempotentMutation(arena, ctx.client, ctx.storage, stepOpBase(job.job_id, 131, idx), &.{
                .{ .put = .{
                    .key = j_key,
                    .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_job, r.max_record_bytes) } } },
                    .expect = .any,
                    .expected_revision = job_snap.revision,
                } },
            });
            if (ctx.fault == .stop_after_pin_acquire) return .paused_fault;
            return .progress;
        },
        .capturing => {
            try checkActivePolicyAndAuthority(arena, ctx.client, ctx.storage, job, bundle);
            const ckpt_snap = (try inspectCheckpoint(arena, ctx.client, ctx.storage, job.job_id)) orelse return error.MissingQueryProgress;
            return switch (bundle.target) {
                .document => error.UnsupportedDocumentCapture,
                .table, .kv => stepSingleSourceCapture(ctx, arena, job_snap, ckpt_snap, bundle),
                .relational => stepRelationalCapture(ctx, arena, job_snap, ckpt_snap, bundle),
            };
        },
        .captured => {
            try checkActivePolicyAndAuthority(arena, ctx.client, ctx.storage, job, bundle);
            const ckpt_snap = (try inspectCheckpoint(arena, ctx.client, ctx.storage, job.job_id)) orelse return error.MissingQueryProgress;
            const base = stepOpBase(job.job_id, 600, ckpt_snap.record.segments);

            // 1. Closing-before-release: commit `phase = .closing` on EVERY unique
            // source pin BEFORE publishing the completed manifest or releasing pins!
            var bases = try arena.allocator().alloc(r.RetainedBasis, job.source_count);
            for (0..job.source_count) |i| {
                const pin_ord = try bundle.target.sourceOrdinal(i);
                const p_snap = (try Pin.inspect(arena, ctx.client, ctx.storage, job.job_id, pin_ord)) orelse return error.InvalidQueryRecord;
                bases[i] = p_snap.record.basis orelse return error.IncompleteSource;
                if (pin_ord == i and p_snap.record.phase == .acquiring) {
                    _ = try Pin.beginClose(arena, ctx.client, ctx.storage, base + i, job.job_id, pin_ord);
                }
            }

            if (ctx.fault == .stop_after_closing_before_release) return .paused_fault;

            // 2. Publish immutable ManifestRecord + transition JobRecord -> `.complete`.
            var completed_job = job;
            completed_job.phase = .complete;
            try completed_job.validate();

            const manifest: r.ManifestRecord = .{
                .definition = p.Growth.current_definition,
                .job = completed_job,
                .bases = bases,
                .pages = ckpt_snap.record.pages,
                .segments = ckpt_snap.record.segments,
                .rows = ckpt_snap.record.rows,
                .result_bytes = ckpt_snap.record.result_bytes,
                .chain = ckpt_snap.record.chain,
            };
            try manifest.validate();

            const mf_key = try arena.allocator().create([32]u8);
            mf_key.* = r.jobManifestKey(job.job_id);
            const j_key = try arena.allocator().create([32]u8);
            j_key.* = r.jobKey(job.job_id);

            try applyIdempotentMutation(arena, ctx.client, ctx.storage, base + job.source_count, &.{
                .{ .put = .{
                    .key = mf_key,
                    .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), manifest, r.max_record_bytes) } } },
                    .expect = .absent,
                } },
                .{ .put = .{
                    .key = j_key,
                    .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), completed_job, r.max_record_bytes) } } },
                    .expect = .any,
                    .expected_revision = job_snap.revision,
                } },
            });
            var op_cur = base + @as(u64, job.source_count) + 1;

            // 3. Settle `.closing -> .closed` pins and unlink from ActiveHead if no reply is pending.
            return settleAllPinsAndUnlink(
                ctx,
                job.job_id,
                job.source_count,
                completed_job.reply == null or completed_job.reply_sent,
                &op_cur,
                .complete,
            );
        },
        else => unreachable,
    }
}

fn stepSingleSourceCapture(
    ctx: *const Context,
    arena: *std.heap.ArenaAllocator,
    job_snap: JobSnapshot,
    ckpt_snap: CheckpointSnapshot,
    bundle: r.Bundle,
) !StepStatus {
    const job = job_snap.record;
    const ckpt = ckpt_snap.record;

    if (ckpt.pages >= bundle.limits.pages) {
        var op_cur = stepOpBase(job.job_id, 290, ckpt.pages);
        return failJobAndBeginPinClosure(ctx, job_snap, .{
            .definition = p.Growth.current_definition,
            .code = .budget_exceeded,
            .stage = .execution,
            .dimension = .pages,
            .limit = bundle.limits.pages,
            .observed = ckpt.pages + 1,
        }, &op_cur);
    }

    const pin_snap = (try Pin.inspect(arena, ctx.client, ctx.storage, job.job_id, 0)) orelse return error.QueryNotFound;
    if (pin_snap.record.phase != .acquiring) return error.QueryClosed;
    const basis = pin_snap.record.basis orelse return error.IncompleteSource;
    const grant = try pin_snap.record.decodeDelegation(arena.allocator());
    const delegated = try Pin.delegatedClient(ctx.client, grant);

    var adapter_mem: f.MemoryBudget = .{ .parent = ctx.allocator, .limit = ctx.adapter_budget };
    var bounded_arena: std.heap.ArenaAllocator = .init(adapter_mem.allocator());
    defer bounded_arena.deinit();

    const PlanAndFp = struct {
        plan: f.LogicalQuery.Plan,
        fp: [32]u8,
        fn decode(alloc: std.mem.Allocator, target: r.QueryTarget, b: r.RetainedBasis) !@This() {
            return switch (target) {
                .table => |tbl| blk: {
                    var schema_owned = try tbl.source.decodeSchema(alloc);
                    var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
                    const row_type = try (try schema_owned.schema.rowType(&fields)).cloneInto(alloc);
                    const fp = try b.unifiedBasisFingerprint(try tbl.source.fingerprint(), row_type);
                    const plan = try tbl.decodePlan(alloc, fp);
                    break :blk .{ .plan = plan, .fp = fp };
                },
                .kv => |kv_q| blk: {
                    var fields: [2]f.Types.Field = undefined;
                    const row_type = try kv_q.source.mode.schema(&fields).cloneInto(alloc);
                    const fp = try b.unifiedBasisFingerprint(try kv_q.source.fingerprint(), row_type);
                    const plan = try kv_q.decodePlan(alloc, fp);
                    break :blk .{ .plan = plan, .fp = fp };
                },
                else => unreachable,
            };
        }
    };
    const plan_and_fp = PlanAndFp.decode(bounded_arena.allocator(), bundle.target, basis) catch |err| {
        if (err == error.OutOfMemory and adapter_mem.exhausted) return error.QueryAdapterBudgetExceeded;
        return err;
    };

    const prev_progress: f.LogicalStream.Progress = if (ckpt.stream_progress) |sp| blk: {
        const raw = try sp.decode(arena.allocator(), f.LogicalStream.progress_bytes);
        break :blk try f.LogicalStream.Progress.decode(plan_and_fp.plan, raw);
    } else try f.LogicalStream.Progress.start(plan_and_fp.plan);

    var page: Source.UnifiedPage = (switch (bundle.target) {
        .table => |tbl| Source.readTablePage(&bounded_arena, tbl.source, basis, delegated, plan_and_fp.plan, plan_and_fp.fp, ckpt.cursor.table),
        .kv => |kv_q| Source.readKVPage(&bounded_arena, kv_q.source, basis, delegated, plan_and_fp.plan, plan_and_fp.fp, ckpt.cursor.kv),
        else => unreachable,
    }) catch |err| {
        if (err == error.OutOfMemory and adapter_mem.exhausted) return error.QueryAdapterBudgetExceeded;
        return err;
    };
    defer page.deinit();

    var arrow_output: [f.LogicalArrow.segment_bytes]u8 = undefined;
    var stream_failure: ?f.LogicalStream.Failure = null;
    const step_res = f.LogicalStream.step(
        plan_and_fp.plan,
        prev_progress,
        page.enginePage(),
        ctx.arrow_workspace,
        &arrow_output,
        ctx.cancellation,
        &stream_failure,
    ) catch |err| {
        if (err == error.Cancelled) return err;
        if (r.Failure.fromError(err, .execution)) |base_fail| {
            var fail = base_fail;
            if (stream_failure) |sf| {
                fail.runtime = try Source.captureRuntimeWitness(arena.allocator(), plan_and_fp.plan, &page, sf);
            }
            var op_cur = stepOpBase(job.job_id, 295, ckpt.pages);
            return failJobAndBeginPinClosure(ctx, job_snap, fail, &op_cur);
        }
        return err;
    };

    const next_prog = step_res.progress;
    const prog_bytes = try next_prog.encode(plan_and_fp.plan);

    if (step_res.segment) |seg| {
        if (next_prog.segments > bundle.limits.segments) {
            var op_cur = stepOpBase(job.job_id, 296, ckpt.pages);
            return failJobAndBeginPinClosure(ctx, job_snap, .{
                .definition = p.Growth.current_definition,
                .code = .budget_exceeded,
                .stage = .execution,
                .dimension = .segments,
                .limit = bundle.limits.segments,
                .observed = next_prog.segments,
            }, &op_cur);
        }
        const next_bytes = try std.math.add(u64, ckpt.result_bytes, seg.bytes.len);
        if (next_bytes > bundle.limits.result_bytes) {
            var op_cur = stepOpBase(job.job_id, 297, ckpt.pages);
            return failJobAndBeginPinClosure(ctx, job_snap, .{
                .definition = p.Growth.current_definition,
                .code = .budget_exceeded,
                .stage = .execution,
                .dimension = .result_bytes,
                .limit = bundle.limits.result_bytes,
                .observed = next_bytes,
            }, &op_cur);
        }

        const next_ckpt: r.CheckpointRecord = .{
            .definition = p.Growth.current_definition,
            .job_id = job.job_id,
            .pages = next_prog.pages,
            .segments = next_prog.segments,
            .rows = next_prog.rows,
            .result_bytes = next_bytes,
            .chain = ckpt.chain,
            .stream_progress = try w.Binary.encode(arena.allocator(), &prog_bytes),
            .cursor = page.next_cursor,
        };

        var staging = Staging.init(ctx.allocator, ctx.client);
        defer staging.deinit();

        const seg_base = stepOpBase(job.job_id, 300, ckpt.segments);
        const t_key = try r.tokenKey(ctx.client.connection, ctx.account, makeOp(ctx.client, seg_base));
        _ = try staging.stage(.{
            .definition = p.Growth.current_definition,
            .storage = ctx.storage,
            .key = t_key,
            .base = seg_base,
            .work = .{ .result_segment = .{
                .job_id = job.job_id,
                .ordinal = ckpt.segments,
                .row_start = ckpt.rows,
                .rows = seg.rows,
                .expected_job = job,
                .expected_job_revision = job_snap.revision,
                .expected_checkpoint = ckpt,
                .expected_checkpoint_revision = ckpt_snap.revision,
                .next_checkpoint = next_ckpt,
                .mark_captured = next_prog.finished != null,
            } },
            .payload = try w.Binary.encode(arena.allocator(), seg.bytes),
        });
        const out = try staging.runToCompletion(t_key);
        if (out == .aborted) return .closed;
        if (ctx.fault == .stop_after_segment) return .paused_fault;
        return .progress;
    }

    // Filtered/aggregate page with no emitted Arrow segment yet.
    const next_ckpt: r.CheckpointRecord = .{
        .definition = p.Growth.current_definition,
        .job_id = job.job_id,
        .pages = next_prog.pages,
        .segments = next_prog.segments,
        .rows = next_prog.rows,
        .result_bytes = ckpt.result_bytes,
        .chain = ckpt.chain,
        .stream_progress = try w.Binary.encode(arena.allocator(), &prog_bytes),
        .cursor = page.next_cursor,
    };
    try next_ckpt.validate();

    const c_key = try arena.allocator().create([32]u8);
    c_key.* = r.jobCheckpointKey(job.job_id);
    if (next_prog.finished != null) {
        var next_job = job;
        next_job.phase = .captured;
        try next_job.validate();
        const j_key = try arena.allocator().create([32]u8);
        j_key.* = r.jobKey(job.job_id);
        try applyIdempotentMutation(arena, ctx.client, ctx.storage, stepOpBase(job.job_id, 350, ckpt.pages), &.{
            .{ .put = .{
                .key = c_key,
                .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_ckpt, r.max_record_bytes) } } },
                .expect = .any,
                .expected_revision = ckpt_snap.revision,
            } },
            .{ .put = .{
                .key = j_key,
                .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_job, r.max_record_bytes) } } },
                .expect = .any,
                .expected_revision = job_snap.revision,
            } },
        });
    } else {
        try applyIdempotentMutation(arena, ctx.client, ctx.storage, stepOpBase(job.job_id, 350, ckpt.pages), &.{
            .{ .put = .{
                .key = c_key,
                .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_ckpt, r.max_record_bytes) } } },
                .expect = .any,
                .expected_revision = ckpt_snap.revision,
            } },
        });
    }
    return .progress;
}

fn stepRelationalCapture(
    ctx: *const Context,
    arena: *std.heap.ArenaAllocator,
    job_snap: JobSnapshot,
    ckpt_snap: CheckpointSnapshot,
    bundle: r.Bundle,
) !StepStatus {
    const job = job_snap.record;
    const ckpt = ckpt_snap.record;
    const rel_cur = ckpt.cursor.relational;
    const rel = bundle.target.relational;

    if (rel_cur.steps >= bundle.limits.work_steps) {
        var op_cur = stepOpBase(job.job_id, 490, rel_cur.steps);
        return failJobAndBeginPinClosure(ctx, job_snap, .{
            .definition = p.Growth.current_definition,
            .code = .budget_exceeded,
            .stage = .execution,
            .dimension = .work_steps,
            .limit = bundle.limits.work_steps,
            .observed = rel_cur.steps + 1,
        }, &op_cur);
    }

    const plan = try rel.decodePlan(arena.allocator());
    var bases: [f.Relational.max_sources]r.RetainedBasis = undefined;
    var delegated_clients: [f.Relational.max_sources]c.DirectTableClient = undefined;
    for (0..rel.sources.len) |i| {
        const pin_ord = try rel.sourceOrdinal(i);
        const p_snap = (try Pin.inspect(arena, ctx.client, ctx.storage, job.job_id, pin_ord)) orelse return error.QueryNotFound;
        if (p_snap.record.phase != .acquiring) return error.QueryClosed;
        bases[i] = p_snap.record.basis orelse return error.IncompleteSource;
        const grant = try p_snap.record.decodeDelegation(arena.allocator());
        delegated_clients[i] = try Pin.delegatedClient(ctx.client, grant);
    }

    const max_reads = @min(@as(u64, relational_steps_per_batch * 4), bundle.limits.work_steps - rel_cur.steps + 4);
    var sources = try Source.RelationalSources.open(
        arena.allocator(),
        rel,
        plan,
        bases[0..rel.sources.len],
        delegated_clients[0..rel.sources.len],
        max_reads,
    );
    const bound = sources.bound();

    var node_store = try Source.RelationalNodeStore.init(
        ctx.allocator,
        ctx.client,
        ctx.storage,
        job.job_id,
        rel_cur.next_node_id,
        rel_cur.state_bytes,
        plan.budgets.spill_bytes,
        8 * f.RelationalIndex.max_candidate_records * relational_steps_per_batch,
    );
    defer node_store.deinit();

    const ckpt_buf_len = try f.RelationalCheckpoint.bufferBytes(plan);
    const ckpt_buf = try arena.allocator().alloc(u8, ckpt_buf_len);
    var previous_ckpt: ?f.RelationalCheckpoint = if (rel_cur.checkpoint_id == 0) null else blk: {
        const raw = try Source.readChunkedKVValue(
            ctx.allocator,
            ctx.client,
            ctx.storage,
            job.job_id,
            .checkpoint,
            rel_cur.checkpoint_id,
            ckpt_buf,
        );
        break :blk try f.RelationalCheckpoint.decode(ctx.allocator, bound, raw);
    };
    defer if (previous_ckpt) |*old| old.deinit();

    var groups: Source.RelationalGroups = .{
        .index = try f.RelationalIndex.init(
            arena.allocator(),
            bound,
            if (previous_ckpt) |old| old.root else null,
        ),
        .store = &node_store,
    };
    const Engine = f.RelationalExecution.Execution(*Source.RelationalSources, *Source.RelationalGroups);
    var engine = if (previous_ckpt) |old|
        try Engine.restore(ctx.allocator, bound, &sources, &groups, old)
    else
        try Engine.init(ctx.allocator, bound, &sources, &groups);
    defer engine.deinit();

    var emitted: [f.LogicalArrow.max_rows]?f.RelationalExecution.Output = @splat(null);
    defer for (&emitted) |*slot| if (slot.*) |*out_row| out_row.deinit();
    var arrow_rows: [f.LogicalArrow.max_rows]f.LogicalArrow.Row = undefined;
    var emitted_count: u8 = 0;
    var is_complete = false;
    var steps_taken: u64 = 0;

    while (steps_taken < relational_steps_per_batch and emitted_count < f.LogicalArrow.max_rows) {
        if (ctx.cancellation.load(.acquire)) return error.Cancelled;
        if (rel_cur.steps + steps_taken >= bundle.limits.work_steps) {
            var op_cur = stepOpBase(job.job_id, 491, rel_cur.steps + steps_taken);
            return failJobAndBeginPinClosure(ctx, job_snap, .{
                .definition = p.Growth.current_definition,
                .code = .budget_exceeded,
                .stage = .execution,
                .dimension = .work_steps,
                .limit = bundle.limits.work_steps,
                .observed = rel_cur.steps + steps_taken + 1,
            }, &op_cur);
        }
        steps_taken += 1;
        switch (try engine.step()) {
            .progress => {},
            .row => |out_row| {
                emitted[emitted_count] = out_row;
                arrow_rows[emitted_count] = .{ .cells = emitted[emitted_count].?.cells[0..out_row.len] };
                emitted_count += 1;
            },
            .complete => {
                is_complete = true;
                break;
            },
        }
    }

    try sources.validate(bound);

    const next_rel_ckpt = try engine.checkpoint(groups.index.root);
    const encoded_rel_ckpt = try next_rel_ckpt.encode(bound, ckpt_buf);
    const new_state_bytes = try node_store.totalBytes(encoded_rel_ckpt.len);
    const new_ckpt_id = rel_cur.checkpoint_id + 1;

    var kv_op_cur = stepOpBase(job.job_id, 420, new_ckpt_id * 64);
    try node_store.flushNodes(&kv_op_cur);
    const ckpt_parts = try Source.writeChunkedKVValue(
        ctx.allocator,
        ctx.client,
        ctx.storage,
        &kv_op_cur,
        job.job_id,
        .checkpoint,
        new_ckpt_id,
        encoded_rel_ckpt,
    );

    const next_cursor: r.ScanCursor = .{ .relational = .{
        .checkpoint_id = new_ckpt_id,
        .checkpoint_parts = ckpt_parts,
        .next_node_id = node_store.nextNodeId(),
        .state_bytes = new_state_bytes,
        .steps = rel_cur.steps + steps_taken,
        .done = is_complete,
    } };

    if (emitted_count > 0 or (is_complete and ckpt.segments == 0)) {
        const next_segments = ckpt.segments + 1;
        if (next_segments > bundle.limits.segments) {
            var op_cur = stepOpBase(job.job_id, 492, next_segments);
            return failJobAndBeginPinClosure(ctx, job_snap, .{
                .definition = p.Growth.current_definition,
                .code = .budget_exceeded,
                .stage = .execution,
                .dimension = .segments,
                .limit = bundle.limits.segments,
                .observed = next_segments,
            }, &op_cur);
        }

        var out_fields: [f.Relational.max_outputs]f.Types.Field = undefined;
        const out_schema = try plan.outputSchema(&out_fields);
        var arrow_output: [f.LogicalArrow.segment_bytes]u8 = undefined;
        const arrow_bytes = try f.LogicalArrow.encode(
            out_schema,
            arrow_rows[0..emitted_count],
            ctx.arrow_workspace,
            &arrow_output,
        );

        const next_bytes = try std.math.add(u64, ckpt.result_bytes, arrow_bytes.len);
        if (next_bytes > bundle.limits.result_bytes) {
            var op_cur = stepOpBase(job.job_id, 493, next_segments);
            return failJobAndBeginPinClosure(ctx, job_snap, .{
                .definition = p.Growth.current_definition,
                .code = .budget_exceeded,
                .stage = .execution,
                .dimension = .result_bytes,
                .limit = bundle.limits.result_bytes,
                .observed = next_bytes,
            }, &op_cur);
        }

        const next_ckpt: r.CheckpointRecord = .{
            .definition = p.Growth.current_definition,
            .job_id = job.job_id,
            .pages = ckpt.pages + 1,
            .segments = next_segments,
            .rows = ckpt.rows + emitted_count,
            .result_bytes = next_bytes,
            .chain = ckpt.chain,
            .stream_progress = null,
            .cursor = next_cursor,
        };

        var staging = Staging.init(ctx.allocator, ctx.client);
        defer staging.deinit();

        const seg_base = stepOpBase(job.job_id, 450, ckpt.segments);
        const t_key = try r.tokenKey(ctx.client.connection, ctx.account, makeOp(ctx.client, seg_base));
        _ = try staging.stage(.{
            .definition = p.Growth.current_definition,
            .storage = ctx.storage,
            .key = t_key,
            .base = seg_base,
            .work = .{ .result_segment = .{
                .job_id = job.job_id,
                .ordinal = ckpt.segments,
                .row_start = ckpt.rows,
                .rows = emitted_count,
                .expected_job = job,
                .expected_job_revision = job_snap.revision,
                .expected_checkpoint = ckpt,
                .expected_checkpoint_revision = ckpt_snap.revision,
                .next_checkpoint = next_ckpt,
                .mark_captured = is_complete,
            } },
            .payload = try w.Binary.encode(arena.allocator(), arrow_bytes),
        });
        const out = try staging.runToCompletion(t_key);
        if (out == .aborted) return .closed;
        if (ctx.fault == .stop_after_segment) return .paused_fault;
        return .progress;
    }

    const next_ckpt: r.CheckpointRecord = .{
        .definition = p.Growth.current_definition,
        .job_id = job.job_id,
        .pages = ckpt.pages + 1,
        .segments = ckpt.segments,
        .rows = ckpt.rows,
        .result_bytes = ckpt.result_bytes,
        .chain = ckpt.chain,
        .stream_progress = null,
        .cursor = next_cursor,
    };
    try next_ckpt.validate();

    const c_key = try arena.allocator().create([32]u8);
    c_key.* = r.jobCheckpointKey(job.job_id);
    if (is_complete) {
        var next_job = job;
        next_job.phase = .captured;
        try next_job.validate();
        const j_key = try arena.allocator().create([32]u8);
        j_key.* = r.jobKey(job.job_id);
        try applyIdempotentMutation(arena, ctx.client, ctx.storage, kv_op_cur, &.{
            .{ .put = .{
                .key = c_key,
                .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_ckpt, r.max_record_bytes) } } },
                .expect = .any,
                .expected_revision = ckpt_snap.revision,
            } },
            .{ .put = .{
                .key = j_key,
                .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_job, r.max_record_bytes) } } },
                .expect = .any,
                .expected_revision = job_snap.revision,
            } },
        });
    } else {
        try applyIdempotentMutation(arena, ctx.client, ctx.storage, kv_op_cur, &.{
            .{ .put = .{
                .key = c_key,
                .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next_ckpt, r.max_record_bytes) } } },
                .expect = .any,
                .expected_revision = ckpt_snap.revision,
            } },
        });
    }
    return .progress;
}

/// Cancels an admitted, acquiring, or capturing job, transitioning any active
/// source pins to `.closing` before remote release without fabricating a
/// completed manifest. Refuses if the job is already `.complete` or `.retired`.
pub fn cancel(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    job_id: u64,
) !r.JobRecord {
    const snap = (try inspectJob(arena, client, storage, job_id)) orelse return error.QueryNotFound;
    if (snap.record.phase == .cancelled) return snap.record;
    if (snap.record.phase == .complete or
        snap.record.phase == .denied or
        snap.record.phase == .failed or
        snap.record.phase == .retired or
        snap.record.phase == .captured)
        return error.QueryAlreadyTerminal;

    for (0..snap.record.source_count) |i| {
        if (try Pin.inspect(arena, client, storage, job_id, @intCast(i))) |p_snap| {
            if (p_snap.record.phase == .acquiring) {
                _ = try Pin.beginClose(arena, client, storage, op_id + i, job_id, @intCast(i));
            }
        }
    }

    var next = snap.record;
    next.phase = .cancelled;
    try next.validate();

    const j_key = try arena.allocator().create([32]u8);
    j_key.* = r.jobKey(job_id);
    try applyIdempotentMutation(arena, client, storage, op_id + snap.record.source_count, &.{
        .{ .put = .{
            .key = j_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = snap.revision,
        } },
    });
    return next;
}

/// Explicitly retries settling any `.closing` (or orphaned `.acquiring`) pins
/// for a terminal job, returning `true` when every pin is `.closed`.
pub fn retryCleanup(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    job_id: u64,
) !bool {
    const snap = (try inspectJob(arena, client, storage, job_id)) orelse return error.QueryNotFound;
    if (!snap.record.phase.terminal()) return error.QueryActive;

    var all_closed = true;
    for (0..snap.record.source_count) |i| {
        const p_snap = (try Pin.inspect(arena, client, storage, job_id, @intCast(i))) orelse continue;
        if (p_snap.record.phase == .closed) continue;
        if (p_snap.record.phase == .acquiring) {
            _ = try Pin.beginClose(arena, client, storage, op_id + i * 2, job_id, @intCast(i));
        }
        _ = Pin.settle(arena, client, storage, op_id + i * 2 + 1, job_id, @intCast(i)) catch |err| {
            if (Pin.cleanupPending(client, err)) {
                all_closed = false;
                continue;
            }
            return err;
        };
    }
    if (all_closed) {
        try unlinkActive(arena, client, storage, op_id + @as(u64, snap.record.source_count) * 2, job_id);
    }
    return all_closed;
}

/// Marks a terminal job `.retired` so result disclosure immediately refuses
/// while keeping the permanent job tombstone and failure/completion metadata.
pub fn retire(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    job_id: u64,
) !r.JobRecord {
    const snap = (try inspectJob(arena, client, storage, job_id)) orelse return error.QueryNotFound;
    if (snap.record.phase == .retired) return snap.record;
    if (!snap.record.phase.terminal()) return error.QueryActive;

    var next = snap.record;
    next.phase = .retired;
    try next.validate();

    const j_key = try arena.allocator().create([32]u8);
    j_key.* = r.jobKey(job_id);
    try applyIdempotentMutation(arena, client, storage, op_id, &.{
        .{ .put = .{
            .key = j_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = snap.revision,
        } },
    });
    return next;
}

/// Releases up to 8 retained result-segment `StreamRead` pins per call after
/// `retire` so opted-in `DirectStream` retention reclaims retired `.tseg` files.
pub fn drainRetired(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    job_id: u64,
) !bool {
    const snap = (try inspectJob(arena, client, storage, job_id)) orelse return error.QueryNotFound;
    if (snap.record.phase != .retired) return error.QueryNotRetired;

    const ckpt_snap = (try inspectCheckpoint(arena, client, storage, job_id)) orelse return true;
    const total_segments = ckpt_snap.record.segments;
    if (snap.record.cleaned_segments == total_segments) return true;

    const stream_target = try storage.streamTarget();
    var next = snap.record;
    var released: u64 = 0;

    while (next.cleaned_segments < total_segments and released < max_releases_per_step) {
        const seg = try Result.readSegment(arena, client, storage, job_id, next.cleaned_segments);
        if (seg.read.request.operation.principal != client.connection.principal) {
            return error.StreamReleasePrincipalMismatch;
        }
        const rel_req: p.StreamRead.Release = .{
            .target = stream_target,
            .operation = .{
                .scope = seg.read.request.operation.scope,
                .principal = seg.read.request.operation.principal,
                .operation = try std.math.add(u64, seg.read.request.operation.operation, 15),
            },
            .read = seg.read.handle(),
        };
        const res = try Stream.apply(arena, client, .{ .mutate = .{ .work = .{ .release = rel_req } } });
        if (res == .recovering) return false;
        if (res != .operation) return error.InvalidResultSegment;
        const receipt = res.operation orelse return error.QueryReadUnresolved;
        if (receipt != .release) return error.QueryReadUnresolved;
        try receipt.release.requireRelease(rel_req);
        next.cleaned_segments += 1;
        released += 1;
    }

    try next.validate();
    const j_key = try arena.allocator().create([32]u8);
    j_key.* = r.jobKey(job_id);
    try applyIdempotentMutation(arena, client, storage, op_id, &.{
        .{ .put = .{
            .key = j_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = snap.revision,
        } },
    });
    return next.cleaned_segments == total_segments;
}

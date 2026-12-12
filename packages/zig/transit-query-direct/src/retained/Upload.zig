//! Two-phase chunked request-bundle upload, single-active-slot parking
//! (`prepare`/`activate`), seal verification, cancellation, and StreamRead pin
//! retirement over declared DirectKV + DirectStream storage.
const std = @import("std");
const r = @import("Records.zig");
const Staging = @import("StreamStaging.zig");
const c = r.c;
const f = r.f;
const p = r.p;
const d = r.d;
const w = r.w;
const KV = c.DirectKVClient;
const Stream = c.DirectStreamClient;

pub const max_releases_per_step: u64 = 8;

pub const Snapshot = struct {
    record: r.UploadRecord,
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

pub fn getPolicy(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    requester: u64,
) !?struct { policy: r.Policy, revision: f.TableRow.Identity } {
    try r.identity(requester);
    const key = r.policyKey(requester);
    const read = (try KV.apply(arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = &key,
    } })).value;
    const cell = read.value orelse return null;
    if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidQueryPolicy;
    const pol = (try p.Json.parseFromSlice(r.Policy, arena.allocator(), cell.value.atom.bytes)).value;
    try pol.validate();
    if (pol.requester != requester) return error.InvalidQueryPolicy;
    return .{ .policy = pol, .revision = read.revision orelse return error.InvalidQueryPolicy };
}

pub fn setPolicy(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    proposed: r.Policy,
) !void {
    try storage.validate();
    try proposed.validate();
    const key = try arena.allocator().create([32]u8);
    key.* = r.policyKey(proposed.requester);
    const existing = try getPolicy(arena, client, storage, proposed.requester);
    if (existing) |cur| {
        if (std.meta.eql(cur.policy, proposed)) return;
        if (proposed.revision <= cur.policy.revision) return error.StaleQueryPolicy;
    }
    const encoded = try p.Json.valueAllocBounded(arena.allocator(), proposed, r.max_record_bytes);
    const change: r.storage.KVPartition.Change = if (existing) |cur| .{
        .put = .{
            .key = key,
            .value = .{ .value = .{ .atom = .{ .bytes = encoded } } },
            .expect = .any,
            .expected_revision = cur.revision,
        },
    } else .{
        .put = .{
            .key = key,
            .value = .{ .value = .{ .atom = .{ .bytes = encoded } } },
            .expect = .absent,
        },
    };
    try applyIdempotentMutation(arena, client, storage, op_id, &.{change});
}

pub fn inspect(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    requester: u64,
    upload_id: u64,
) !?Snapshot {
    try r.identity(requester);
    try r.identity(upload_id);
    const key = r.uploadKey(requester, upload_id);
    const read = (try KV.apply(arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = &key,
    } })).value;
    const cell = read.value orelse return null;
    if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidUploadRecord;
    const rec = (try p.Json.parseFromSlice(r.UploadRecord, arena.allocator(), cell.value.atom.bytes)).value;
    try rec.validate();
    if (rec.requester != requester or rec.upload_id != upload_id) return error.InvalidUploadRecord;
    return .{ .record = rec, .revision = read.revision orelse return error.InvalidUploadRecord };
}

fn inspectActiveSlot(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    requester: u64,
) !?struct { slot: r.ActiveUploadSlot, revision: f.TableRow.Identity } {
    const key = r.uploadActiveKey(requester);
    const read = (try KV.apply(arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = &key,
    } })).value;
    const cell = read.value orelse return null;
    if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidUploadRecord;
    const slot = (try p.Json.parseFromSlice(r.ActiveUploadSlot, arena.allocator(), cell.value.atom.bytes)).value;
    try slot.validate();
    if (slot.requester != requester) return error.InvalidUploadRecord;
    return .{ .slot = slot, .revision = read.revision orelse return error.InvalidUploadRecord };
}

pub fn begin(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    requester: u64,
    upload_id: u64,
    total_bytes: u64,
    expected_sha256: [32]u8,
) !r.UploadRecord {
    try storage.requireDeclared(arena, client);
    const proposed: r.UploadRecord = .{
        .definition = p.Growth.current_definition,
        .requester = requester,
        .upload_id = upload_id,
        .total_bytes = total_bytes,
        .expected_sha256 = expected_sha256,
        .phase = .uploading,
    };
    try proposed.validate();

    if (try inspect(arena, client, storage, requester, upload_id)) |existing| {
        if (existing.record.phase == .uploading and
            existing.record.total_bytes == total_bytes and
            std.mem.eql(u8, &existing.record.expected_sha256, &expected_sha256))
            return existing.record;
        return error.QueryNamespaceInUse;
    }

    const tomb_key = try arena.allocator().create([32]u8);
    tomb_key.* = r.uploadTombstoneKey(requester, upload_id);
    const tomb_read = (try KV.apply(arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = tomb_key,
    } })).value;
    if (tomb_read.value != null) return error.QueryNamespaceInUse;

    if (try inspectActiveSlot(arena, client, storage, requester)) |active| {
        if (active.slot.upload_id != upload_id) return error.QueryUploadActive;
    }

    const active_key = try arena.allocator().create([32]u8);
    active_key.* = r.uploadActiveKey(requester);
    const up_key = try arena.allocator().create([32]u8);
    up_key.* = r.uploadKey(requester, upload_id);

    const slot_val: r.ActiveUploadSlot = .{ .definition = p.Growth.current_definition, .requester = requester, .upload_id = upload_id };
    const changes = [_]r.storage.KVPartition.Change{
        .{ .put = .{
            .key = tomb_key,
            .value = .{ .value = .{ .atom = .{ .bytes = "tombstone" } } },
            .expect = .absent,
        } },
        .{ .put = .{
            .key = active_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), slot_val, r.max_record_bytes) } } },
            .expect = .absent,
        } },
        .{ .put = .{
            .key = up_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), proposed, r.max_record_bytes) } } },
            .expect = .absent,
        } },
    };
    try applyIdempotentMutation(arena, client, storage, op_id, &changes);
    return proposed;
}

pub fn inspectPart(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    requester: u64,
    upload_id: u64,
    ordinal: u64,
) !?r.PartDescriptor {
    const key = r.uploadPartKey(requester, upload_id, ordinal);
    const read = (try KV.apply(arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = &key,
    } })).value;
    const cell = read.value orelse return null;
    if (cell != .value or cell.value != .atom or cell.value.atom != .bytes) return error.InvalidUploadChunk;
    const desc = (try p.Json.parseFromSlice(r.PartDescriptor, arena.allocator(), cell.value.atom.bytes)).value;
    try desc.validate(try storage.streamTarget());
    if (desc.requester != requester or desc.upload_id != upload_id or desc.ordinal != ordinal)
        return error.InvalidUploadChunk;
    return desc;
}

/// Uploads one `<= 64 KiB` chunk using two-phase `SOR1`/`CPR1` staging.
/// Duplicate retries with identical bytes return the committed descriptor;
/// retries with changed bytes return `error.UploadChunkConflict`.
pub fn part(
    staging: *Staging,
    storage: r.Storage,
    account: [32]u8,
    base: u64,
    requester: u64,
    upload_id: u64,
    ordinal: u64,
    bytes: []const u8,
) !r.PartDescriptor {
    if (bytes.len == 0 or bytes.len > r.max_chunk_bytes) return error.InvalidUploadChunk;
    var arena: std.heap.ArenaAllocator = .init(staging.allocator);
    defer arena.deinit();

    const snap = (try inspect(&arena, staging.client, storage, requester, upload_id)) orelse return error.UploadNotFound;
    if (ordinal < snap.record.parts) {
        const existing = (try inspectPart(&arena, staging.client, storage, requester, upload_id, ordinal)) orelse return error.InvalidUploadRecord;
        if (existing.bytes == bytes.len and std.mem.eql(u8, &existing.sha256, &r.sha256(bytes))) {
            return existing;
        }
        return error.UploadChunkConflict;
    }
    if (snap.record.phase != .uploading) return error.QueryUploadClosed;
    if (ordinal > snap.record.parts) return error.UploadPartOutOfOrder;
    if (snap.record.written_bytes + bytes.len > snap.record.total_bytes) return error.UploadSizeMismatch;

    const op0: d.Operation = .{
        .scope = staging.client.connection.scope,
        .principal = staging.client.connection.principal,
        .operation = base,
    };
    const t_key = try r.tokenKey(staging.client.connection, account, op0);
    const req: Staging.Request = .{
        .definition = p.Growth.current_definition,
        .storage = storage,
        .key = t_key,
        .base = base,
        .work = .{ .upload_part = .{
            .requester = requester,
            .upload_id = upload_id,
            .ordinal = ordinal,
            .expected_upload = snap.record,
            .expected_revision = snap.revision,
        } },
        .payload = try w.Binary.encode(arena.allocator(), bytes),
    };
    _ = try staging.stage(req);
    const out = try staging.runToCompletion(t_key);
    if (out != .complete) return error.UploadPartAborted;
    return (try inspectPart(&arena, staging.client, storage, requester, upload_id, ordinal)) orelse error.InvalidUploadRecord;
}

pub fn seal(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    requester: u64,
    upload_id: u64,
) !r.UploadRecord {
    const snap = (try inspect(arena, client, storage, requester, upload_id)) orelse return error.UploadNotFound;
    if (snap.record.phase == .sealed) return snap.record;
    if (snap.record.phase != .uploading) return error.QueryUploadClosed;
    if (snap.record.written_bytes != snap.record.total_bytes or snap.record.parts == 0)
        return error.IncompleteUpload;

    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var verified_bytes: u64 = 0;
    var chunk_arena: std.heap.ArenaAllocator = .init(client.allocator);
    defer chunk_arena.deinit();

    for (0..snap.record.parts) |ord| {
        _ = chunk_arena.reset(.retain_capacity);
        const desc = (try inspectPart(&chunk_arena, client, storage, requester, upload_id, ord)) orelse return error.IncompleteUpload;
        const payload = try Staging.readChunkPayload(&chunk_arena, client, desc.read, desc.sha256, desc.bytes);
        hasher.update(payload);
        verified_bytes += payload.len;
    }
    if (verified_bytes != snap.record.total_bytes or
        !std.mem.eql(u8, &hasher.finalResult(), &snap.record.expected_sha256))
        return error.UploadDigestMismatch;

    var next = snap.record;
    next.phase = .sealed;
    try next.validate();

    const up_key = try arena.allocator().create([32]u8);
    up_key.* = r.uploadKey(requester, upload_id);
    const changes = [_]r.storage.KVPartition.Change{
        .{ .put = .{
            .key = up_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = snap.revision,
        } },
    };
    try applyIdempotentMutation(arena, client, storage, op_id, &changes);
    return next;
}

/// Parks a sealed upload and releases the requester's single active upload slot.
pub fn prepare(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    requester: u64,
    upload_id: u64,
) !r.UploadRecord {
    const snap = (try inspect(arena, client, storage, requester, upload_id)) orelse return error.UploadNotFound;
    if (snap.record.phase == .prepared) return snap.record;
    if (snap.record.phase != .sealed) return error.UploadNotSealed;

    var next = snap.record;
    next.phase = .prepared;
    try next.validate();

    const up_key = try arena.allocator().create([32]u8);
    up_key.* = r.uploadKey(requester, upload_id);
    const active_key = try arena.allocator().create([32]u8);
    active_key.* = r.uploadActiveKey(requester);

    if (try inspectActiveSlot(arena, client, storage, requester)) |active| {
        if (active.slot.upload_id == upload_id) {
            const changes = [_]r.storage.KVPartition.Change{
                .{ .put = .{
                    .key = up_key,
                    .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next, r.max_record_bytes) } } },
                    .expect = .any,
                    .expected_revision = snap.revision,
                } },
                .{ .remove = active_key },
            };
            try applyIdempotentMutation(arena, client, storage, op_id, &changes);
            return next;
        }
    }

    const changes = [_]r.storage.KVPartition.Change{
        .{ .put = .{
            .key = up_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = snap.revision,
        } },
    };
    try applyIdempotentMutation(arena, client, storage, op_id, &changes);
    return next;
}

/// Reclaims the requester's single active upload slot for a prepared upload.
pub fn activate(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    requester: u64,
    upload_id: u64,
) !r.UploadRecord {
    const snap = (try inspect(arena, client, storage, requester, upload_id)) orelse return error.UploadNotFound;
    if (snap.record.phase == .sealed) {
        if (try inspectActiveSlot(arena, client, storage, requester)) |active| {
            if (active.slot.upload_id == upload_id) return snap.record;
        }
        return error.QueryUploadActive;
    }
    if (snap.record.phase != .prepared) return error.UploadNotPrepared;

    if (try inspectActiveSlot(arena, client, storage, requester)) |active| {
        if (active.slot.upload_id != upload_id) return error.QueryUploadActive;
    }

    var next = snap.record;
    next.phase = .sealed;
    try next.validate();

    const up_key = try arena.allocator().create([32]u8);
    up_key.* = r.uploadKey(requester, upload_id);
    const active_key = try arena.allocator().create([32]u8);
    active_key.* = r.uploadActiveKey(requester);
    const slot_val: r.ActiveUploadSlot = .{ .definition = p.Growth.current_definition, .requester = requester, .upload_id = upload_id };

    const changes = [_]r.storage.KVPartition.Change{
        .{ .put = .{
            .key = active_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), slot_val, r.max_record_bytes) } } },
            .expect = .absent,
        } },
        .{ .put = .{
            .key = up_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = snap.revision,
        } },
    };
    try applyIdempotentMutation(arena, client, storage, op_id, &changes);
    return next;
}

pub fn cancel(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    requester: u64,
    upload_id: u64,
) !r.UploadRecord {
    const snap = (try inspect(arena, client, storage, requester, upload_id)) orelse return error.UploadNotFound;
    if (snap.record.phase == .cancelled) return snap.record;
    if (snap.record.phase == .submitted or snap.record.phase == .retired) return error.QueryUploadClosed;

    var next = snap.record;
    next.phase = .cancelled;
    try next.validate();

    const up_key = try arena.allocator().create([32]u8);
    up_key.* = r.uploadKey(requester, upload_id);
    const active_key = try arena.allocator().create([32]u8);
    active_key.* = r.uploadActiveKey(requester);

    if (try inspectActiveSlot(arena, client, storage, requester)) |active| {
        if (active.slot.upload_id == upload_id) {
            const changes = [_]r.storage.KVPartition.Change{
                .{ .put = .{
                    .key = up_key,
                    .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next, r.max_record_bytes) } } },
                    .expect = .any,
                    .expected_revision = snap.revision,
                } },
                .{ .remove = active_key },
            };
            try applyIdempotentMutation(arena, client, storage, op_id, &changes);
            return next;
        }
    }

    const changes = [_]r.storage.KVPartition.Change{
        .{ .put = .{
            .key = up_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = snap.revision,
        } },
    };
    try applyIdempotentMutation(arena, client, storage, op_id, &changes);
    return next;
}

pub const LoadedBundle = struct {
    arena: std.heap.ArenaAllocator,
    bundle: r.Bundle,
    sha256: [32]u8,
    total_bytes: u64,
};

/// Reassembles the verified request bytes from `payload_stream` and parses
/// `r.Bundle` inside an explicit `adapter_budget` (`<= 1 MiB` by default),
/// returning `error.QueryAdapterBudgetExceeded` when exhausted.
pub fn readBundleBounded(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    requester: u64,
    upload_id: u64,
    adapter_budget_bytes: usize,
) !LoadedBundle {
    var meta_arena: std.heap.ArenaAllocator = .init(allocator);
    defer meta_arena.deinit();

    const snap = (try inspect(&meta_arena, client, storage, requester, upload_id)) orelse return error.UploadNotFound;
    if (snap.record.phase != .sealed and snap.record.phase != .prepared and snap.record.phase != .submitted)
        return error.UploadNotSealed;

    var memory: f.MemoryBudget = .{ .parent = allocator, .limit = adapter_budget_bytes };
    return readBundleInner(&memory, allocator, client, storage, snap.record) catch |err| {
        if (err == error.OutOfMemory and memory.exhausted) return error.QueryAdapterBudgetExceeded;
        return err;
    };
}

fn readBundleInner(
    memory: *f.MemoryBudget,
    io_allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    upload_rec: r.UploadRecord,
) !LoadedBundle {
    const raw = try memory.allocator().alloc(u8, @intCast(upload_rec.total_bytes));
    defer memory.allocator().free(raw);

    var chunk_arena: std.heap.ArenaAllocator = .init(io_allocator);
    defer chunk_arena.deinit();

    var offset: usize = 0;
    for (0..upload_rec.parts) |ord| {
        _ = chunk_arena.reset(.retain_capacity);
        const desc = (try inspectPart(&chunk_arena, client, storage, upload_rec.requester, upload_rec.upload_id, ord)) orelse return error.IncompleteUpload;
        const payload = try Staging.readChunkPayload(&chunk_arena, client, desc.read, desc.sha256, desc.bytes);
        if (offset + payload.len > raw.len) return error.UploadSizeMismatch;
        @memcpy(raw[offset..][0..payload.len], payload);
        offset += payload.len;
    }
    if (offset != raw.len) return error.IncompleteUpload;
    const digest = r.sha256(raw);
    if (!std.mem.eql(u8, &digest, &upload_rec.expected_sha256)) return error.UploadDigestMismatch;

    // Parse into a budget-checked arena first so adapter_memory_budget is enforced,
    // then clone into an caller-owned ArenaAllocator whose lifetime outlives `memory`.
    {
        var bounded_arena: std.heap.ArenaAllocator = .init(memory.allocator());
        defer bounded_arena.deinit();
        const parsed = try p.Json.parseFromSlice(r.Bundle, bounded_arena.allocator(), raw);
        _ = parsed.value;
    }

    var out_arena: std.heap.ArenaAllocator = .init(io_allocator);
    errdefer out_arena.deinit();
    const owned_raw = try out_arena.allocator().dupe(u8, raw);
    const out_parsed = try p.Json.parseFromSlice(r.Bundle, out_arena.allocator(), owned_raw);
    return .{
        .arena = out_arena,
        .bundle = out_parsed.value,
        .sha256 = digest,
        .total_bytes = upload_rec.total_bytes,
    };
}

pub fn retire(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    requester: u64,
    upload_id: u64,
) !r.UploadRecord {
    const snap = (try inspect(arena, client, storage, requester, upload_id)) orelse return error.UploadNotFound;
    if (snap.record.phase == .retired) return snap.record;
    if (snap.record.phase == .uploading) return error.QueryUploadActive;
    if (snap.record.job_id) |jid| {
        const j_key = r.jobKey(jid);
        const j_read = (try KV.apply(arena, client, .{ .get = .{
            .object = storage.control_kv.object,
            .key = &j_key,
        } })).value;
        if (j_read.value) |j_cell| {
            if (j_cell != .value or j_cell.value != .atom or j_cell.value.atom != .bytes) return error.InvalidQueryRecord;
            const job = (try p.Json.parseFromSlice(r.JobRecord, arena.allocator(), j_cell.value.atom.bytes)).value;
            if (job.phase != .retired and job.phase != .cancelled and job.phase != .denied and job.phase != .failed)
                return error.QueryActive;
        }
    }

    var next = snap.record;
    next.phase = .retired;
    try next.validate();

    const up_key = try arena.allocator().create([32]u8);
    up_key.* = r.uploadKey(requester, upload_id);
    const active_key = try arena.allocator().create([32]u8);
    active_key.* = r.uploadActiveKey(requester);

    if (try inspectActiveSlot(arena, client, storage, requester)) |active| {
        if (active.slot.upload_id == upload_id) {
            const changes = [_]r.storage.KVPartition.Change{
                .{ .put = .{
                    .key = up_key,
                    .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next, r.max_record_bytes) } } },
                    .expect = .any,
                    .expected_revision = snap.revision,
                } },
                .{ .remove = active_key },
            };
            try applyIdempotentMutation(arena, client, storage, op_id, &changes);
            return next;
        }
    }

    const changes = [_]r.storage.KVPartition.Change{
        .{ .put = .{
            .key = up_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = snap.revision,
        } },
    };
    try applyIdempotentMutation(arena, client, storage, op_id, &changes);
    return next;
}

/// Releases up to 8 retained `StreamRead` upload-part pins per call after
/// `retire`, enabling opted-in `DirectStream` segment GC while preserving the
/// permanent upload tombstone. Returns `true` when all parts are drained.
pub fn drainRetired(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    op_id: u64,
    requester: u64,
    upload_id: u64,
) !bool {
    const snap = (try inspect(arena, client, storage, requester, upload_id)) orelse return error.UploadNotFound;
    if (snap.record.phase != .retired) return error.UploadNotRetired;
    if (snap.record.cleaned_parts == snap.record.parts) return true;

    const stream_target = try storage.streamTarget();
    var next = snap.record;
    var released: u64 = 0;

    while (next.cleaned_parts < next.parts and released < max_releases_per_step) {
        const desc = (try inspectPart(arena, client, storage, requester, upload_id, next.cleaned_parts)) orelse return error.InvalidUploadRecord;
        if (desc.read.request.operation.principal != client.connection.principal) {
            return error.StreamReleasePrincipalMismatch;
        }
        const rel_req: p.StreamRead.Release = .{
            .target = stream_target,
            .operation = .{
                .scope = desc.read.request.operation.scope,
                .principal = desc.read.request.operation.principal,
                .operation = try std.math.add(u64, desc.read.request.operation.operation, 15),
            },
            .read = desc.read.handle(),
        };
        const res = try Stream.apply(arena, client, .{ .mutate = .{ .work = .{ .release = rel_req } } });
        if (res == .recovering) return false;
        if (res != .operation) return error.InvalidUploadRecord;
        const receipt = res.operation orelse return error.QueryReadUnresolved;
        if (receipt != .release) return error.QueryReadUnresolved;
        try receipt.release.requireRelease(rel_req);
        next.cleaned_parts += 1;
        released += 1;
    }

    try next.validate();
    const up_key = try arena.allocator().create([32]u8);
    up_key.* = r.uploadKey(requester, upload_id);
    const changes = [_]r.storage.KVPartition.Change{
        .{ .put = .{
            .key = up_key,
            .value = .{ .value = .{ .atom = .{ .bytes = try p.Json.valueAllocBounded(arena.allocator(), next, r.max_record_bytes) } } },
            .expect = .any,
            .expected_revision = snap.revision,
        } },
    };
    try applyIdempotentMutation(arena, client, storage, op_id, &changes);
    return next.cleaned_parts == next.parts;
}

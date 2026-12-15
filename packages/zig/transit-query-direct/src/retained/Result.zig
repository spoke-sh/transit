//! Independent post-release result reader for retained DirectTable, DirectKV,
//! and multi-Table relational Query jobs. Enforces pre- and post-buffer fresh
//! ResultDisclosure + live native source authority across metadata open, empty
//! (`LIMIT 0`), mid-stream row, and terminal (`next == null`) pages, plus full
//! chained SHA-256 segment coverage (`error.InvalidResultCoverage`).
const std = @import("std");
const r = @import("Records.zig");
const Upload = @import("Upload.zig");
const Pin = @import("Pin.zig");
const Staging = @import("StreamStaging.zig");
const c = r.c;
const f = r.f;
const p = r.p;
const d = r.d;
const KV = c.DirectKVClient;

pub const Hook = struct {
    context: *anyopaque,
    after_buffer: *const fn (*anyopaque) anyerror!void,
};

pub const Opened = struct {
    arena: std.heap.ArenaAllocator,
    manifest: r.ManifestRecord,
    manifest_sha256: [32]u8,
    bundle: r.Bundle,
    output_schema: f.Types.Type,

    pub fn deinit(self: *Opened) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

pub const Page = struct {
    arena: std.heap.ArenaAllocator,
    manifest: r.ManifestRecord,
    manifest_sha256: [32]u8,
    arrow: []const u8,
    rows: u8,
    next: ?r.ResultCursor,
    output_schema: f.Types.Type,

    pub fn deinit(self: *Page) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

fn authClient(client: c.DirectTableClient) c.client.AuthorizationClient {
    return .{
        .transport = client.authority,
        .realm = client.connection.scope.realm,
        .principal = client.connection.principal,
        .role = client.connection.role,
        .key = client.key,
    };
}

pub fn readManifest(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    job_id: u64,
) !r.ManifestRecord {
    try r.identity(job_id);
    const key = r.jobManifestKey(job_id);
    const read = (try KV.apply(arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = &key,
    } })).value;
    const cell = read.value orelse return error.ResultUnavailable;
    if (cell != .value or cell.value != .atom or cell.value.atom != .bytes)
        return error.InvalidQueryManifest;
    const manifest = (try p.Json.parseFromSlice(r.ManifestRecord, arena.allocator(), cell.value.atom.bytes)).value;
    try manifest.validate();
    if (manifest.job.job_id != job_id) return error.QueryIdentityMismatch;
    return manifest;
}

pub fn readSegment(
    arena: *std.heap.ArenaAllocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    job_id: u64,
    ordinal: u64,
) !r.SegmentRecord {
    const key = r.jobSegmentKey(job_id, ordinal);
    const read = (try KV.apply(arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = &key,
    } })).value;
    const cell = read.value orelse return error.MissingResultSegment;
    if (cell != .value or cell.value != .atom or cell.value.atom != .bytes)
        return error.InvalidResultSegment;
    const seg = (try p.Json.parseFromSlice(r.SegmentRecord, arena.allocator(), cell.value.atom.bytes)).value;
    try seg.validate(try storage.streamTarget());
    if (seg.job_id != job_id or seg.ordinal != ordinal) return error.InvalidResultSegment;
    return seg;
}

fn deriveOutputSchema(
    allocator: std.mem.Allocator,
    bundle: r.Bundle,
    bases: []const r.RetainedBasis,
) !f.Types.Type {
    switch (bundle.target) {
        .document => return error.UnsupportedDocumentCapture,
        .table => |tbl| {
            var schema_owned = try tbl.source.decodeSchema(allocator);
            var fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
            const row_type = try (try schema_owned.schema.rowType(&fields)).cloneInto(allocator);
            const basis_fp = try bases[0].unifiedBasisFingerprint(try tbl.source.fingerprint(), row_type);
            const plan = try tbl.decodePlan(allocator, basis_fp);
            var out_fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
            return (try plan.outputSchema(&out_fields)).cloneInto(allocator);
        },
        .kv => |kv_q| {
            var fields: [2]f.Types.Field = undefined;
            const row_type = try kv_q.source.mode.schema(&fields).cloneInto(allocator);
            const basis_fp = try bases[0].unifiedBasisFingerprint(try kv_q.source.fingerprint(), row_type);
            const plan = try kv_q.decodePlan(allocator, basis_fp);
            var out_fields: [f.TableSchema.max_columns]f.Types.Field = undefined;
            return (try plan.outputSchema(&out_fields)).cloneInto(allocator);
        },
        .relational => |rel| {
            const plan = try rel.decodePlan(allocator);
            var out_fields: [f.Relational.max_outputs]f.Types.Field = undefined;
            return (try plan.outputSchema(&out_fields)).cloneInto(allocator);
        },
    }
}

fn verifyLiveAuthority(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    selection: r.ResultSelection,
    disclosure: p.Authorization.Subject,
    manifest: r.ManifestRecord,
    bundle: r.Bundle,
) !void {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();

    try selection.validate();
    if (!std.meta.eql(selection.control_kv, storage.control_kv.object) or
        !std.meta.eql(selection.payload_stream, storage.payload_stream.stored.declaration.interpretation.object) or
        selection.audience != client.connection.audience)
        return error.QueryIdentityMismatch;

    const subject = try selection.check(disclosure, client.connection.scope.realm);

    const j_key = r.jobKey(selection.job_id);
    const j_read = (try KV.apply(&arena, client, .{ .get = .{
        .object = storage.control_kv.object,
        .key = &j_key,
    } })).value;
    const j_cell = j_read.value orelse return error.ResultUnavailable;
    if (j_cell != .value or j_cell.value != .atom or j_cell.value.atom != .bytes)
        return error.InvalidQueryRecord;
    const live_job = (try p.Json.parseFromSlice(r.JobRecord, arena.allocator(), j_cell.value.atom.bytes)).value;
    try live_job.validate();
    if (live_job.phase != .complete) return error.ResultUnavailable;
    if (live_job.requester != selection.requester or
        live_job.correlation != selection.correlation or
        !std.mem.eql(u8, &live_job.bundle_sha256, &selection.bundle_sha256) or
        live_job.policy_revision != manifest.job.policy_revision or
        live_job.upload_id != manifest.job.upload_id)
        return error.QueryIdentityMismatch;

    const pol_snap = (try Upload.getPolicy(&arena, client, storage, live_job.requester)) orelse return error.QueryDenied;
    if (!pol_snap.policy.allow or
        pol_snap.policy.revision != live_job.policy_revision or
        !pol_snap.policy.limits.permits(bundle.limits))
        return error.QueryDenied;

    const native_auth = authClient(client);
    const count = try bundle.target.sourceCount();
    if (manifest.bases.len != count) return error.InvalidQueryManifest;

    for (0..count) |i| {
        const pin_ord = try bundle.target.sourceOrdinal(i);
        const pin_snap = (try Pin.inspect(&arena, client, storage, live_job.job_id, pin_ord)) orelse return error.ResultUnavailable;
        const saved_basis = pin_snap.record.basis orelse return error.ResultUnavailable;
        if (!std.mem.eql(u8, &try saved_basis.fingerprint(), &try manifest.bases[i].fingerprint()))
            return error.SourceChanged;
        try saved_basis.checkLiveAuthority(native_auth, subject);
    }
}

pub fn open(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    selection: r.ResultSelection,
    disclosure: p.Authorization.Subject,
) !Opened {
    return openWithHook(allocator, client, storage, selection, disclosure, null);
}

pub fn openWithHook(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    selection: r.ResultSelection,
    disclosure: p.Authorization.Subject,
    hook: ?Hook,
) !Opened {
    try storage.validate();
    var out_arena: std.heap.ArenaAllocator = .init(allocator);
    errdefer out_arena.deinit();

    const manifest = try readManifest(&out_arena, client, storage, selection.job_id);
    const manifest_fp = try manifest.fingerprint();

    var bundle_loaded = try Upload.readBundleBounded(
        allocator,
        client,
        storage,
        manifest.job.requester,
        manifest.job.upload_id,
        r.adapter_memory_bytes,
    );
    defer bundle_loaded.arena.deinit();
    if (!std.mem.eql(u8, &bundle_loaded.sha256, &manifest.job.bundle_sha256))
        return error.QueryIdentityMismatch;

    const bundle_json = try p.Json.valueAllocBounded(out_arena.allocator(), bundle_loaded.bundle, r.max_bundle_bytes);
    const bundle = (try p.Json.parseFromSlice(r.Bundle, out_arena.allocator(), bundle_json)).value;
    try bundle.validate(out_arena.allocator(), client.connection.audience, storage.control_kv.object);

    // Pre-disclosure authority verification.
    try verifyLiveAuthority(allocator, client, storage, selection, disclosure, manifest, bundle);

    const output_schema = try deriveOutputSchema(out_arena.allocator(), bundle, manifest.bases);
    if (manifest.pages > bundle.limits.pages or
        manifest.segments > bundle.limits.segments or
        manifest.result_bytes > bundle.limits.result_bytes)
        return error.InvalidQueryManifest;

    if (hook) |h| try h.after_buffer(h.context);

    // Post-buffer authority verification before disclosing metadata/schema.
    try verifyLiveAuthority(allocator, client, storage, selection, disclosure, manifest, bundle);

    return .{
        .arena = out_arena,
        .manifest = manifest,
        .manifest_sha256 = manifest_fp,
        .bundle = bundle,
        .output_schema = output_schema,
    };
}

pub fn page(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    selection: r.ResultSelection,
    disclosure: p.Authorization.Subject,
    workspace: []u8,
    output_arrow: []u8,
    decoded: *f.LogicalInspect.Batch,
) !Page {
    return pageWithHook(allocator, client, storage, selection, disclosure, workspace, output_arrow, decoded, null);
}

pub fn pageWithHook(
    allocator: std.mem.Allocator,
    client: c.DirectTableClient,
    storage: r.Storage,
    selection: r.ResultSelection,
    disclosure: p.Authorization.Subject,
    workspace: []u8,
    output_arrow: []u8,
    decoded: *f.LogicalInspect.Batch,
    hook: ?Hook,
) !Page {
    // Pre-buffer check runs inside openWithHook(..., null).
    var opened = try openWithHook(allocator, client, storage, selection, disclosure, null);
    defer opened.deinit();

    const manifest = opened.manifest;
    var cur: r.ResultCursor = selection.cursor orelse .{
        .job_id = selection.job_id,
        .manifest_sha256 = opened.manifest_sha256,
    };
    if (cur.job_id != selection.job_id or
        !std.mem.eql(u8, &cur.manifest_sha256, &opened.manifest_sha256) or
        cur.ordinal >= manifest.segments or
        cur.rows > manifest.rows or
        cur.bytes > manifest.result_bytes)
        return error.InvalidQueryCursor;
    if (cur.ordinal == 0 and (cur.rows != 0 or cur.bytes != 0 or !std.mem.eql(u8, &cur.chain, &r.initialChain())))
        return error.InvalidQueryCursor;

    var step_arena: std.heap.ArenaAllocator = .init(allocator);
    defer step_arena.deinit();

    const seg = try readSegment(&step_arena, client, storage, selection.job_id, cur.ordinal);
    if (seg.row_start != cur.rows) return error.InvalidResultSegment;
    if (output_arrow.len < seg.bytes) return error.ArrowBufferTooSmall;

    const stream_bytes = try Staging.readChunkPayload(&step_arena, client, seg.read, seg.arrow_digest, seg.bytes);
    const arrow_slice = output_arrow[0..seg.bytes];
    @memcpy(arrow_slice, stream_bytes);
    errdefer @memset(arrow_slice, 0);

    decoded.* = try f.LogicalInspect.decode(allocator, opened.output_schema, arrow_slice, seg.rows, workspace);
    errdefer decoded.deinit();

    var next_cur = cur;
    next_cur.ordinal = try std.math.add(u64, next_cur.ordinal, 1);
    next_cur.rows = try std.math.add(u64, next_cur.rows, seg.rows);
    next_cur.bytes = try std.math.add(u64, next_cur.bytes, arrow_slice.len);
    next_cur.chain = r.SegmentRecord.computeChain(
        cur.chain,
        selection.job_id,
        seg.ordinal,
        seg.row_start,
        seg.rows,
        seg.bytes,
        seg.arrow_digest,
    );
    if (!std.mem.eql(u8, &next_cur.chain, &seg.chain)) return error.InvalidResultSegment;
    if (next_cur.rows > manifest.rows or next_cur.bytes > manifest.result_bytes)
        return error.InvalidQueryCursor;

    const is_complete = next_cur.ordinal == manifest.segments;
    if (is_complete) {
        try completeCoverage(next_cur, manifest.rows, manifest.result_bytes, manifest.chain);
    }

    if (hook) |h| try h.after_buffer(h.context);

    // Mandatory post-buffer / post-decode authority recheck across empty, row,
    // and terminal (`next == null`) pages before disclosing any row or completion!
    try verifyLiveAuthority(allocator, client, storage, selection, disclosure, manifest, opened.bundle);

    var out_arena: std.heap.ArenaAllocator = .init(allocator);
    errdefer out_arena.deinit();
    const owned_manifest = try cloneManifest(out_arena.allocator(), manifest);
    const owned_schema = try opened.output_schema.cloneInto(out_arena.allocator());

    return .{
        .arena = out_arena,
        .manifest = owned_manifest,
        .manifest_sha256 = opened.manifest_sha256,
        .arrow = arrow_slice,
        .rows = seg.rows,
        .next = if (is_complete) null else next_cur,
        .output_schema = owned_schema,
    };
}

fn cloneManifest(allocator: std.mem.Allocator, manifest: r.ManifestRecord) !r.ManifestRecord {
    const bases = try allocator.dupe(r.RetainedBasis, manifest.bases);
    var copy = manifest;
    copy.bases = bases;
    if (copy.job.failure) |*fail| {
        if (fail.runtime) |*rt| {
            rt.column_name = try allocator.dupe(u8, rt.column_name);
            rt.key_prefix.base64 = try allocator.dupe(u8, rt.key_prefix.base64);
        }
    }
    return copy;
}

pub fn completeCoverage(cursor: r.ResultCursor, expected_rows: u64, expected_bytes: u64, expected_chain: [32]u8) !void {
    if (cursor.rows != expected_rows or
        cursor.bytes != expected_bytes or
        !std.mem.eql(u8, &cursor.chain, &expected_chain))
        return error.InvalidResultCoverage;
}
